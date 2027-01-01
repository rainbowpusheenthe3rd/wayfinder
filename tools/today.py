r"""Today's runs for Wayfinder: a fun route from your quest log and a vendor-to-AH route, written to Today.lua.

Run after each logout: the wayfinder-today scheduled task runs it every 15 minutes with ``--auto`` (pythonw, so
no window), and wayfinder-today-now builds both routes on demand.

* **Fun.** ProfessionLedger saves the quest log at every logout and /reload, with where each quest points now (the
  game's own quest map pins; Quests.lua). Claude Code, run headless (``claude -p``) with web search and fetch only,
  no file, shell or edit tools, picks and orders the quests that are most fun and says why. This script checks
  its answer (every quest must be in your log; extra stops need a map, and coordinates only from Warcraft Wiki) and
  takes each quest's coordinates from the saved pins, so none are guessed. A failed or invalid answer keeps the
  last fun route. With ``--auto`` and WoW closed it makes one a day, and another once fewer than two of a run's quests
  are left. A run made by hand holds for HAND_DAYS. A failure is tried again after RETRY_GAP, MAX_FAILS times a day
  (fun_due).
* **One stop that can pay.** Bosses in data/paying_dungeons.tsv drop blueprints that sell. Claude may choose one of
  those dungeons; the drop chance and today's price on the stop come from the file and the auction snapshot, never
  from Claude. Entrances, here and for dungeon quests the game can't place, come from the quest atlas on this PC.
* **Vendor to AH.** Vendors in Darnassus, Ironforge and Stormwind, and any vendor you've met elsewhere, against the
  latest snapshot of your auction house (house 119, one list for every Alliance city; wow-market's hourly collector).
  What pays, how many to buy given what you hold and how your own listings sell, and the shortest order to walk:
  vendor_route.py. Vendor map pins (data/vendor_pins.tsv) are from wow-professions.com's WoW Forever NPC pages; map
  scales (data/map_scale.tsv) are the client's UiMapAssignment table.

Today.lua puts these runs first in Wayfinder's list. Its stamp changes only when a new fun route is written, and
Wayfinder switches to the fun run once per stamp (Wayfinder.lua), so hourly vendor updates never pull you off a run.

Usage:
    uv run --no-project python tools/today.py [--auto] [--no-fun] [--dry-run]
"""

import argparse
import csv
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vendor_route  # noqa: E402
from luadata import load_assignments  # noqa: E402

####################################################################################################
# Paths and settings
####################################################################################################
ROOT = Path(__file__).resolve().parents[1]
WOW = Path(r"G:\World of Warcraft\_forever_")
OUT = WOW / "Interface" / "AddOns" / "Wayfinder" / "Today.lua"
LEDGER_DATA = Path(r"D:\wow_addons\ProfessionLedger\data\vendor_wares.tsv")
MARKET_DB = Path(r"S:\wowmarket\wowmarket.db")
PINS = ROOT / "data" / "vendor_pins.tsv"
DUNGEONS = ROOT / "data" / "paying_dungeons.tsv"
ATLAS = Path(r"D:\wow_addons\_atlas")               # the quest atlas: dungeon entrances, never copied into this repo
STATE_DIR = Path(r"D:\wow_addons\.today")          # outside every repo: state, the last answers and the log
SENT = STATE_DIR / "sent.json"                     # places picked out for one character, by hand: see sent_runs
CHAR, REALM_KEY, HOUSE = "Chalice", "Chalice-", 119
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)   # run from pythonw by the task: no console flashes
MIN_GAP = 20 * 60          # seconds between fun routes
RETRY_GAP = 60 * 60        # seconds before a failed fun route is tried again
MAX_FAILS = 3              # failures in one play day before waiting for the next
HAND_DAYS = 2              # how long an unplayed run made by hand holds off the daily one
DAY_STARTS = 5             # hour: play after midnight belongs to the evening before
KEEP_RECENT = 5            # past runs Claude is shown, so it doesn't repeat them
CLAUDE_TIMEOUT = 15 * 60   # seconds


def log(msg: str) -> None:
    """Print a line and append it to the log in STATE_DIR."""
    line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {msg}"
    print(line)
    STATE_DIR.mkdir(exist_ok=True)
    with open(STATE_DIR / "today.log", "a", encoding="utf-8") as f:
        f.write(line + "\n")


def money(c: float) -> str:
    """Copper as the game writes it: 1g 2s 3c, or a fraction under a copper."""
    if 0 < c < 0.995:
        return f"{c:.2g}c"
    c = round(c)
    g, s, cc = c // 10000, c // 100 % 100, c % 100
    return f"{g}g {s}s {cc}c" if g else f"{s}s {cc}c" if s else f"{cc}c"


####################################################################################################
# Lua out
####################################################################################################
def to_lua(v, indent: str = "") -> str:
    """A Python value as a Lua literal (dicts as tables with string keys, lists as arrays)."""
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
    inner = indent + "    "
    if isinstance(v, list):
        return "{\n" + "".join(f"{inner}{to_lua(x, inner)},\n" for x in v) + indent + "}"
    return "{\n" + "".join(f'{inner}["{k}"] = {to_lua(x, inner)},\n' for k, x in v.items() if x is not None) + indent + "}"


def sent_runs(path: Path = SENT) -> list[dict]:
    """The runs in sent.json: places picked out by hand for one character.

    Each has an ``id`` starting "sent-", the ``char`` it is for, a ``once`` stamp (Wayfinder switches that character to it
    once per stamp) and ``steps``. Delete a run from the file to stop offering it.

    Raises:
        ValueError: a run lacks one of those.
    """
    if not path.exists():
        return []
    runs = json.loads(path.read_text(encoding="utf-8"))
    for r in runs:
        if not (str(r.get("id", "")).startswith("sent-") and r.get("char") and r.get("once") and r.get("steps")):
            raise ValueError(f"bad run in {path.name}: {r.get('id')}")
    return runs


def write_today(runs: list[dict], stamp: str, path: Path) -> None:
    """Write Today.lua: today's runs first in Wayfinder's list, and the stamp of the fun route."""
    text = ("-- Today's runs, written by Wayfinder tools/today.py on " + datetime.now().strftime("%Y-%m-%d %H:%M")
            + ". /reload or log in to load.\nlocal _, ns = ...\nns.RUNS = ns.RUNS or {}\n"
            + f"ns.TODAY = {{ stamp = {to_lua(stamp)}, start = \"today-fun\" }}\n"
            + "local today = " + to_lua(runs) + "\n"
            + "for i = #today, 1, -1 do table.insert(ns.RUNS, 1, today[i]) end\n")
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text, encoding="utf-8", newline="\n")
    tmp.replace(path)


####################################################################################################
# Saved data
####################################################################################################
def ledger() -> dict:
    """ProfessionLedgerDB from the account's SavedVariables."""
    files = sorted((WOW / "WTF" / "Account").glob("*/SavedVariables/ProfessionLedger.lua"),
                   key=lambda f: f.stat().st_mtime)   # the account played last
    if not files:
        raise FileNotFoundError("no ProfessionLedger SavedVariables yet: log in, then log out")
    text = files[-1].read_text(encoding="utf-8", errors="replace")
    return load_assignments(text).get("ProfessionLedgerDB", {})


def quest_hash(snap: dict) -> str:
    """A hash of what the route depends on: which quests, done or not, and their objectives' progress."""
    key = [(q.get("id"), bool(q.get("complete")), [bool(o[1]) for o in q.get("objectives") or [] if len(o) > 1],
            bool(q.get("place")))   # a quest gaining a place (first logout with places saved) counts too
           for q in snap.get("list") or []]
    return hashlib.sha1(json.dumps(sorted(key, key=str)).encode()).hexdigest()


def quests_left(run: dict, snap: dict) -> int:
    """How many of a run's quest stops are still in the quest log."""
    ids = {f"q{q['id']}" for q in snap.get("list") or []}
    return sum(s["id"] in ids for s in run["steps"])


def play_day(when: float) -> str:
    """The evening a time belongs to, as YYYY-MM-DD: days turn at DAY_STARTS, not midnight."""
    return (datetime.fromtimestamp(when) - timedelta(hours=DAY_STARTS)).strftime("%Y-%m-%d")


def fun_due(state: dict, run: dict | None, snap: dict, now: float) -> bool:
    """Whether the scheduled task should make a fun route now (WoW closed is checked by the caller).

    Args:
        state: state.json: ``fun_at`` and ``quest_hash`` of the last one made, its ``stamp``, and ``fails``.
        run: The fun run on offer, if any.
        snap: The saved quest log.
        now: Seconds since the epoch.
    """
    fails = state.get("fails") or {}
    if fails.get("day") == play_day(now) and (fails["n"] >= MAX_FAILS or now - fails["at"] < RETRY_GAP):
        return False
    if not run:
        return True
    left = quests_left(run, snap)
    if run.get("hand") and left >= 2:
        try:
            made = datetime.strptime(state.get("stamp", ""), "%Y-%m-%dT%H:%M").timestamp()
        except ValueError:   # no date to go by: leave it alone
            return False
        if now - made < HAND_DAYS * 86400:
            return False
    if now - state.get("fun_at", 0) < MIN_GAP:
        return False
    return play_day(now) != play_day(state.get("fun_at", 0)) or (left < 2 and quest_hash(snap) != state.get("quest_hash"))


def game_running() -> bool:
    """Whether a Wow.exe is running (Forever or retail)."""
    out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq Wow.exe", "/NH"], capture_output=True, text=True,
                         creationflags=NO_WINDOW)
    return "Wow.exe" in out.stdout


####################################################################################################
# Vendor to AH
####################################################################################################
def vendor_run(db: dict) -> dict | None:
    """Vendors in every Alliance city and any you've met elsewhere, in the shortest order (vendor_route.py)."""
    run = vendor_route.build(db, LEDGER_DATA, PINS, MARKET_DB, HOUSE, money)
    return {k: v for k, v in run.items() if not k.startswith("_")} if run else None


####################################################################################################
# Fun
####################################################################################################
def dungeon_entrances(atlas: Path = ATLAS) -> dict[str, tuple[int, float, float]]:
    """{dungeon: (uiMapID, x, y)} of each entrance, from the quest atlas; empty if the atlas isn't there."""
    try:
        text = (atlas / "data" / "dungeons.lua").read_text(encoding="utf-8")
        with open(atlas / "UiMapAssignment.csv", encoding="utf-8-sig", newline="") as f:
            maps: dict[int, int] = {}
            for row in csv.DictReader(f):
                maps.setdefault(int(row["AreaID"]), int(row["UiMapID"]))
    except OSError as e:
        log(f"no dungeon entrances: {e!r}")
        return {}
    out: dict[str, tuple[int, float, float]] = {}
    for name, area, x, y in re.findall(r'^\s*\[\d+\] = \{"([^"]+)",.*?\{\{(\d+), ([\d.]+), ([\d.]+)\}', text, re.M):
        if int(area) in maps:
            out.setdefault(name, (maps[int(area)], float(x), float(y)))
    return out


ZONES_CODE = """import json, sys
sys.path.insert(0, sys.argv[2])
import world
quests = world.build()[0]
at = lambda rows: sorted({z for r in rows for z in r["at"]})
print(json.dumps({i: {"hand_in_zones": at(quests[int(i)]["ends"]),
                      "objective_zones": at(quests[int(i)]["foes"] + quests[int(i)]["things"])}
                  for i in sys.argv[3:] if int(i) in quests}))
"""


def quest_zones(ids: list[int], atlas: Path = ATLAS) -> dict[int, dict]:
    """{quest id: hand_in_zones and objective_zones} from the quest atlas, run apart as it takes its folder as an argument.

    The saved place is only the next step from where she logged out, so it can't say where a far-off quest ends.
    Empty if the atlas can't be read.
    """
    out = subprocess.run([sys.executable, "-B", "-c", ZONES_CODE, str(atlas / "data"), str(atlas), *map(str, ids)],
                         capture_output=True, text=True, encoding="utf-8", timeout=120, creationflags=NO_WINDOW)
    if out.returncode:
        log(f"no quest zones: {out.stderr[-200:]!r}")
        return {}
    return {int(i): z for i, z in json.loads(out.stdout).items()}


def paying_dungeons(level: int, entrances: dict[str, tuple], path: Path = DUNGEONS,
                    market_db: Path = MARKET_DB) -> dict[str, dict]:
    """Dungeons at or under this level whose bosses drop a blueprint on sale now, by name.

    Returns:
        {dungeon: map, x, y, levels, and drops: boss, blueprint, chance_pct and price in copper}. A blueprint with none
        listed is left out, as its price is unknown; so is a dungeon without an entrance.
    """
    with open(path, encoding="utf-8", newline="") as f:
        rows = list(csv.DictReader((line for line in f if not line.startswith("#")), delimiter="\t"))
    rows = [r for r in rows if int(r["level_min"]) <= level and r["dungeon"] in entrances]
    conn = sqlite3.connect(f"file:{market_db}?mode=ro", uri=True, timeout=60)
    try:
        _, market = vendor_route.prices(conn, HOUSE, [int(r["item"]) for r in rows])
    finally:
        conn.close()
    out: dict[str, dict] = {}
    for r in rows:
        m = market.get(int(r["item"]))
        if not m or not m["now"]:
            continue
        ui_map, x, y = entrances[r["dungeon"]]
        d = out.setdefault(r["dungeon"], {"map": ui_map, "x": x, "y": y,
                                          "levels": [int(r["level_min"]), int(r["level_max"])], "drops": []})
        d["drops"].append({"boss": r["boss"], "blueprint": r["blueprint"], "chance_pct": float(r["chance_pct"]),
                           "price": min(m["now"], m["week"])})   # a spike doesn't set the price
    return out


def drop_note(dungeon: dict) -> str:
    """What a dungeon's bosses can drop, how often and what it sells for, in plain words."""
    return " ".join(f"{d['boss']} drops Blueprint: {d['blueprint']} about {d['chance_pct']:.0f} times in 100 "
                    f"(about {max(1, round(d['price'] / 10000))}g at auction)." for d in dungeon["drops"])


PROMPT = """You plan a fun play session in World of Warcraft: Forever (classic-era rules, Alliance) for Chalice, a
night elf druid (level {level}, last seen in {zone}, mostly Restoration, likes healing groups, roleplay realm).
She plays in the evening, for two or three hours.
Below is her quest log as JSON: each quest's id, title, level, zone header, whether it is complete, its objectives,
and place [uiMapID, x, y] where the game's map pin points now (objective area, or the hand-in if complete). A place
outside the quest's own zone is often the boat or road towards it, not the objective. hand_in_zones and
objective_zones say where the quest is really handed in and done: trust them over the header, the place and the wiki.
An empty list means unknown, so don't state a zone for it.

Pick an ordered route of 6 to 12 stops for one evening, emphasis on FUN: story chains and their payoffs, dungeon
quests worth a group, notable rewards, memorable or beautiful places, hand-ins that are on the way. Skip tedious
kill-ten-rats quests unless they're on the way or unlock something good. Keep travel sensible: group by zone.

What her player enjoys: stories with a meaning and their endings, night elf, moon and nature places, old ruins, sea
and sky, exploring somewhere new, healing a group, finished quests handed in on the way, and one journey whose places
belong together. What bores them: killing at random, and crossing the world back and forth for one errand. Never
mention the burning of Teldrassil. Never give away a story, in the notes or in "about": don't say what or who will be
found, what someone turns out to be, what they'll say, or what comes after. Say where to go and what to do there.

Recent runs, newest first. Don't make the same run again; carrying on with an unfinished one is fine if you say so:
{recent}

Dungeons that can pay, with the levels they're meant for. Include at most one, and only if it suits the journey, as
{{"dungeon": "its name exactly", "note": "why it's worth seeing"}}. The entrance, drop chance and price are added
for you, so don't write them. Don't say she can clear it alone: nobody has tested that.
{dungeons}

Rules:
- Quest stops use only quest ids from the log. Prefer quests that have a place; for one without, add "map" (its
  zone's uiMapID) so it can still be pointed at.
- You may add up to 4 extra stops (a chain's next giver, a dungeon entrance, a flight master) with map (a classic
  uiMapID, e.g. Teldrassil 1438, Darkshore 1439, Ashenvale 1440, Wetlands 1437, Loch Modan 1432, Ironforge 1455,
  Darnassus 1457, Stormwind 1453). Give x and y only if you found them on warcraft.wiki.gg; otherwise leave them out.
- Facts about quests (chains, rewards, dungeons) from warcraft.wiki.gg only, never Wowhead. Don't invent.
- A chain quest's log entry is the only part she has. Never say which part of a chain it is unless the wiki page for
  that quest id says so, never send her to a later part, and never offer its final reward as if it were close. A
  quest with complete true needs only its hand-in.
- Notes are one or two plain sentences: what to do there and why it's fun. No hype words, no exclamation marks.

Answer with one JSON object and nothing else:
{{"about": "two sentences on the plan", "steps": [{{"quest": 123, "note": "..."}},
  {{"map": 1437, "x": 10.5, "y": 60.1, "title": "Menethil Harbor flight master", "note": "..."}},
  {{"dungeon": "Blackfathom Deeps", "note": "..."}}]}}

Quest log:
{log}
"""


def ask_claude(snap: dict, dungeons: dict[str, dict], recent: list[dict]) -> dict:
    """Claude Code's fun route for this quest log, as parsed JSON."""
    claude = shutil.which("claude") or shutil.which(str(Path.home() / "AppData" / "Roaming" / "npm" / "claude.cmd"))
    if not claude:
        raise RuntimeError("claude not on PATH")
    quests = [{k: q.get(k) for k in ("id", "title", "level", "header", "complete", "objectives", "place")}
              for q in snap.get("list") or []]
    zones = quest_zones([q["id"] for q in quests])
    quests = [{**q, **zones.get(q["id"], {})} for q in quests]
    prompt = PROMPT.format(level=snap.get("level"), zone=snap.get("zone"), log=json.dumps(quests, indent=1),
                           recent="\n".join(f"- {r['day']}: {', '.join(r['titles'])}" for r in recent) or "- none",
                           dungeons="\n".join(f"- {n}: levels {d['levels'][0]} to {d['levels'][1]}"
                                              for n, d in dungeons.items()) or "- none")
    STATE_DIR.mkdir(exist_ok=True)
    out = subprocess.run([claude, "-p", "--output-format", "json", "--max-turns", "30",
                          "--allowedTools", "WebSearch,WebFetch",
                          "--disallowedTools", "Bash,Edit,Write,Read,NotebookEdit,Agent,PowerShell"],
                         input=prompt, capture_output=True, text=True, encoding="utf-8", timeout=CLAUDE_TIMEOUT,
                         cwd=STATE_DIR, creationflags=NO_WINDOW,
                         env={k: v for k, v in os.environ.items() if k != "CLAUDECODE"})
    (STATE_DIR / "last_answer.json").write_text(out.stdout, encoding="utf-8")
    if out.returncode:
        raise RuntimeError(f"claude exit {out.returncode}: {out.stderr[-500:]}")
    text = json.loads(out.stdout).get("result", "")
    start, end = text.find("{"), text.rfind("}")
    if start < 0:
        raise ValueError("no JSON in the answer")
    return json.loads(text[start:end + 1])


def fun_run(plan: dict, snap: dict, dungeons: dict[str, dict] | None = None,
            entrances: dict[str, tuple] | None = None) -> dict:
    """Check Claude's plan against the quest log and build the run, coordinates from the saved quest pins.

    Raises:
        ValueError: the plan names a quest not in the log, an extra stop without a map, bad coordinates, or a
            dungeon that wasn't offered, or a quest has nowhere to point (leaving it out would make "about" untrue).
    """
    quests = {q["id"]: q for q in snap.get("list") or []}
    steps, extra, seen, paying = [], 0, set(), 0
    for s in plan.get("steps") or []:
        note = str(s.get("note") or "")[:300]
        if "quest" in s:
            q = quests.get(s["quest"])
            if not q:
                raise ValueError(f"quest {s['quest']} is not in the log")
            if s["quest"] in seen:
                continue
            seen.add(s["quest"])
            place = q.get("place")
            step = {"id": f"q{q['id']}", "title": ("Turn in: " if q.get("complete") else "") + q["title"], "note": note}
            if place and len(place) == 3:
                step.update(map=int(place[0]), x=float(place[1]), y=float(place[2]))
            elif q.get("header") in (entrances or {}):   # a dungeon quest: its entrance
                ui_map, x, y = entrances[q["header"]]
                step.update(map=ui_map, x=x, y=y)
            elif isinstance(s.get("map"), int):
                step["map"] = s["map"]
            else:
                raise ValueError(f"nowhere to point for quest {q['id']}, {q['title']}")
        elif "dungeon" in s:
            d = (dungeons or {}).get(s["dungeon"])
            paying += 1
            if not d or paying > 1:
                raise ValueError(f"dungeon {s['dungeon']!r} wasn't offered, or is a second one")
            step = {"id": "pays", "map": d["map"], "x": d["x"], "y": d["y"], "title": s["dungeon"],
                    "note": f"{note} {drop_note(d)}".strip()}
        else:
            extra += 1
            if extra > 4 or not isinstance(s.get("map"), int) or not s.get("title"):
                raise ValueError(f"bad extra stop: {s}")
            step = {"id": f"x{extra}", "map": s["map"], "title": str(s["title"])[:80], "note": note}
            if "x" in s or "y" in s:
                if not all(isinstance(s.get(k), (int, float)) and 0 <= s[k] <= 100 for k in ("x", "y")):
                    raise ValueError(f"bad coordinates: {s}")
                step.update(x=float(s["x"]), y=float(s["y"]))
            else:   # no coordinates: Wayfinder's default text for that is the trainer runs' "drop a map pin"
                step["hint"] = f"Go to {step['title']}"
        steps.append(step)
    if len(steps) < 2:
        raise ValueError("fewer than two stops")
    return {"id": "today-fun", "name": "Today: fun", "char": CHAR, "today": True,
            "about": str(plan.get("about") or "")[:500] + " Picked by Claude from your quest log at your last logout; "
                     "quest places are the game's own map pins.", "steps": steps}


####################################################################################################
# Main
####################################################################################################
def main() -> None:
    """Build what's due and write Today.lua."""
    ap = argparse.ArgumentParser()
    ap.add_argument("--auto", action="store_true", help="only what has changed (the scheduled task)")
    ap.add_argument("--no-fun", action="store_true", help="vendor route only")
    ap.add_argument("--dry-run", action="store_true", help="print, don't write Today.lua")
    a = ap.parse_args()
    state_path = STATE_DIR / "state.json"
    state = json.loads(state_path.read_text(encoding="utf-8")) if state_path.exists() else {}
    db = ledger()
    snap = (db.get("quests") or {}).get(REALM_KEY) or {}
    runs = {r["id"]: r for r in state.get("runs", [])}
    changed = False

    try:
        v = vendor_run(db)
        if v and v != runs.get("today-vendor"):
            runs["today-vendor"], changed = v, True
            log(f"vendor route: {len(v['steps'])} stops")
    except Exception as e:   # a locked or missing database keeps the last route
        log(f"vendor route failed: {e!r}")

    now = time.time()
    due = bool(snap) and not a.no_fun and (not a.auto or (fun_due(state, runs.get("today-fun"), snap, now)
                                                         and not game_running()))
    if due:
        try:
            entrances = dungeon_entrances()
            try:
                dungeons = paying_dungeons(snap.get("level") or 1, entrances)
            except (sqlite3.Error, OSError) as e:   # no prices: a run without a paying stop
                log(f"no dungeon prices: {e!r}")
                dungeons = {}
            recent = state.get("recent", [])
            f = fun_run(ask_claude(snap, dungeons, recent), snap, dungeons, entrances)
            runs["today-fun"], changed = f, True
            state["stamp"] = datetime.now().strftime("%Y-%m-%dT%H:%M")
            state["recent"] = [{"day": play_day(now), "titles": [s["title"] for s in f["steps"]]}, *recent][:KEEP_RECENT]
            state["quest_hash"], state["fun_at"] = quest_hash(snap), now
            state.pop("fails", None)
            log(f"fun route: {len(f['steps'])} stops")
        except Exception as e:
            old = state.get("fails") or {}
            n = old["n"] + 1 if old.get("day") == play_day(now) else 1
            state["fails"] = {"day": play_day(now), "n": n, "at": now}
            log(f"fun route failed ({n} of {MAX_FAILS} today), keeping the last: {e!r}")

    order = [runs[k] for k in ("today-fun", "today-vendor") if k in runs]
    before = [r for r in state.get("runs", []) if r["id"].startswith("sent-")]
    try:
        sent = sent_runs()
    except (ValueError, OSError) as e:   # a slip in the file keeps the last good ones
        log(f"sent.json: {e!r}")
        sent = before
    changed = changed or sent != before
    order += sent
    if a.dry_run:
        print(json.dumps(order, indent=1))
        return
    if changed or not OUT.exists():
        write_today(order, state.get("stamp", "none"), OUT)
        log(f"wrote {OUT}")
    state["runs"] = order
    STATE_DIR.mkdir(exist_ok=True)
    state_path.write_text(json.dumps(state, indent=1), encoding="utf-8")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:   # under pythonw nothing shows an uncaught error: put it in the log
        log(f"failed: {e!r}")
        raise
