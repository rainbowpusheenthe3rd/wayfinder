r"""Today's runs for Wayfinder: a fun route from your quest log and a vendor-to-AH route, written to Today.lua.

Run after each logout: the wayfinder-today scheduled task runs it every 15 minutes with ``--auto`` (pythonw, so
no window), and wayfinder-today-now builds both routes on demand.

* **Fun.** ProfessionLedger saves the quest log at every logout and /reload, with where each quest points now (the
  game's own quest map pins; Quests.lua). Claude Code, run headless (``claude -p``) with web search and fetch only,
  no file, shell or edit tools, picks and orders the quests that are most fun and says why. This script checks
  its answer (every quest must be in your log; extra stops need a map, and coordinates only from Warcraft Wiki) and
  takes each quest's coordinates from the saved pins, so none are guessed. A failed or invalid answer keeps the
  last fun route. With ``--auto`` it runs only when the quest log has changed, WoW isn't running, and at least
  MIN_GAP has passed since the last.
* **Vendor to AH.** Darnassus vendors' wares (ProfessionLedger data/vendor_wares.tsv, per batch with the batch
  size) against the latest Darnassus auction house snapshot (house 119, from wow-market's hourly collector of
  Blizzard's Game Data API). An item makes the list when it sells for clearly more than it costs: the sell price is
  the lower of the cheapest-10% price now and its median over the last day, less 1c to undercut and the 5% cut.
  The cost is the price you've seen at that merchant (reputation discount included) or the list price. Demand is
  what leaves the AH a day (drops in quantity listed between hourly snapshots: sales, cancels and expiries); you
  buy a quarter of that, recipes at most 2. Vendor map pins (data/vendor_pins.tsv) are from wow-professions.com's
  WoW Forever NPC pages.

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
import shutil
import sqlite3
import statistics
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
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
STATE_DIR = Path(r"D:\wow_addons\.today")          # outside every repo: state, the last answers and the log
CHAR, REALM_KEY, HOUSE, CITY, CITY_MAP = "Chalice", "Chalice-", 119, "Darnassus", 1457
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)   # run from pythonw by the task: no console flashes
MIN_GAP = 20 * 60          # seconds between fun routes
CLAUDE_TIMEOUT = 15 * 60   # seconds
MIN_PROFIT, MIN_RETURN, MIN_AUCTIONS, MAX_ITEMS = 10, 0.25, 3, 6   # copper each, share of cost, listings, items
MIN_MOVED, DEMAND_SHARE = 5, 0.25   # at least this many leave the AH a day; buy this share of a day's leaving
RECIPES = {"Recipe", "Pattern", "Formula", "Plans", "Schematic", "Manual"}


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


def keeps_hand_route(run: dict | None, snap: dict) -> bool:
    """Whether a route chosen by hand (``"hand": True``) still has at least two of its quests in the log."""
    if not (run or {}).get("hand"):
        return False
    ids = {f"q{q['id']}" for q in snap.get("list") or []}
    return sum(s["id"] in ids for s in run["steps"]) >= 2


def game_running() -> bool:
    """Whether a Wow.exe is running (Forever or retail)."""
    out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq Wow.exe", "/NH"], capture_output=True, text=True,
                         creationflags=NO_WINDOW)
    return "Wow.exe" in out.stdout


####################################################################################################
# Vendor to AH
####################################################################################################
def vendor_run(db: dict) -> dict | None:
    """The Darnassus vendor-to-AH run from the latest snapshot, or None when nothing pays."""
    with open(LEDGER_DATA, encoding="utf-8") as f:
        wares = [r for r in csv.DictReader(f, delimiter="\t") if r["zone"] == CITY and r["source"] == "forever"]
    with open(PINS, encoding="utf-8") as f:
        pins = {r["vendor"]: r for r in csv.DictReader(f, delimiter="\t") if int(r["map"]) == CITY_MAP}
    seen = db.get("vendorSeen") or {}
    conn = sqlite3.connect(f"file:{MARKET_DB}?mode=ro", uri=True, timeout=60)
    ts = conn.execute("SELECT max(ts) FROM forever_snapshots WHERE house_id = ?", (HOUSE,)).fetchone()[0]
    ids = sorted({int(r["item_id"]) for r in wares})
    marks = ",".join("?" * len(ids))
    now = {i: (p, q, a) for i, p, q, a in conn.execute(
        f"SELECT item_id, min(p10_price), sum(quantity), sum(auctions) FROM forever_snapshots "
        f"WHERE house_id = ? AND ts = ? AND item_id IN ({marks}) GROUP BY item_id", (HOUSE, ts, *ids))}
    day, series = {}, {}
    for i, t, p, q in conn.execute(
            f"SELECT item_id, ts, min(p10_price), sum(quantity) FROM forever_snapshots WHERE house_id = ? AND ts > ? "
            f"AND item_id IN ({marks}) GROUP BY item_id, ts ORDER BY ts", (HOUSE, ts - 86400, *ids)):
        if p and p > 0:
            day.setdefault(i, []).append(p)
        series.setdefault(i, []).append(q or 0)
    # leaving the AH per day: the drops in quantity listed between hourly snapshots (sales, and also cancels and
    # expiries, so an upper bound); an item that never leaves isn't selling, whatever its price
    gone = {i: sum(max(0, a - b) for a, b in zip(qs, qs[1:])) for i, qs in series.items()}
    picks = []
    for r in wares:
        i, vendor = int(r["item_id"]), r["vendor"]
        if i not in now or vendor not in pins or not now[i][0]:
            continue
        p10, qty, auctions = now[i]
        s = seen.get(i) or seen.get(str(i))
        cost = s[0] if isinstance(s, list) and len(s) > 1 and s[1] == vendor else int(r["price_copper"]) / int(r["batch"] or 1)
        sell = min(p10, statistics.median(day.get(i, [p10]))) - 1
        profit = sell * 0.95 - cost
        moved = gone.get(i, 0)
        if auctions < MIN_AUCTIONS or profit < MIN_PROFIT or profit < MIN_RETURN * cost or moved < MIN_MOVED:
            continue
        batch = int(r["batch"] or 1)
        buy = max(1, min(40, round(moved * DEMAND_SHARE)))   # a share of what leaves in a day, so you aren't the glut
        if r["item"].split(":")[0] in RECIPES:   # learned once: few buyers, however many listings move
            buy = min(buy, 2)
        buy = -(-buy // batch) * batch
        picks.append({"id": i, "item": r["item"], "vendor": vendor, "cost": cost, "sell": sell, "profit": profit,
                      "buy": buy, "qty": qty, "moved": moved})
    best = {}
    for p in picks:   # one vendor per item: the cheapest
        if p["id"] not in best or p["cost"] < best[p["id"]]["cost"]:
            best[p["id"]] = p
    picks = sorted(best.values(), key=lambda p: -p["profit"] * p["buy"])[:MAX_ITEMS]
    if not picks:
        return None
    steps, by_vendor = [], {}
    for p in picks:
        by_vendor.setdefault(p["vendor"], []).append(p)
    for vendor, items in by_vendor.items():
        pin = pins[vendor]
        buys = "; ".join(f"{p['buy']} {p['item']} ({money(p['cost'])} each)" for p in items)
        slug = "".join(ch for ch in vendor.lower() if ch.isalnum())
        steps.append({"id": "v-" + slug, "map": CITY_MAP, "x": float(pin["x"]), "y": float(pin["y"]),
                      "title": f"{vendor}, {CITY}", "note": "Buy " + buys})
    posts = "; ".join(f"{p['item']} at {money(p['sell'])} ({p['qty']} listed, about {p['moved']} leave a day)"
                      for p in picks)
    steps.append({"id": "darn-auction", "map": CITY_MAP, "title": f"Auction House, {CITY}",
                  "note": "Post 1c under the cheapest you see. Snapshot prices: " + posts
                  + ". If one has fallen below what you paid, hold it"})
    cost = sum(p["cost"] * p["buy"] for p in picks)
    gain = sum(p["profit"] * p["buy"] for p in picks)
    when = datetime.fromtimestamp(ts).strftime("%d %b %H:%M")
    return {"id": "today-vendor", "name": "Today: vendor to AH", "char": CHAR, "today": True,
            "about": (f"Darnassus vendors against the Darnassus auction house snapshot of {when}: about "
                      f"{money(cost)} to buy, about {money(gain)} back after the 5% cut if it all sells at these prices. "
                      "Sell prices are the lower of now and the day's median, so a spike doesn't count. The AH step "
                      "uses your map pin, or /wf here there once."),
            "steps": steps}


####################################################################################################
# Fun
####################################################################################################
PROMPT = """You plan a fun play session in World of Warcraft: Forever (classic-era rules, Alliance) for Chalice, a
night elf druid (level {level}, last seen in {zone}, mostly Restoration, likes healing groups, roleplay realm).
Below is her quest log as JSON: each quest's id, title, level, zone header, whether it is complete, its objectives,
and place [uiMapID, x, y] where the game's map pin points now (objective area, or the hand-in if complete).

Pick an ordered route of 6 to 12 stops for one evening, emphasis on FUN: story chains and their payoffs, dungeon
quests worth a group, notable rewards, memorable or beautiful places, hand-ins that are on the way. Skip tedious
kill-ten-rats quests unless they're on the way or unlock something good. Keep travel sensible: group by zone.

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
  {{"map": 1437, "x": 10.5, "y": 60.1, "title": "Menethil Harbor flight master", "note": "..."}}]}}

Quest log:
{log}
"""


def ask_claude(snap: dict) -> dict:
    """Claude Code's fun route for this quest log, as parsed JSON."""
    claude = shutil.which("claude") or shutil.which(str(Path.home() / "AppData" / "Roaming" / "npm" / "claude.cmd"))
    if not claude:
        raise RuntimeError("claude not on PATH")
    quests = [{k: q.get(k) for k in ("id", "title", "level", "header", "complete", "objectives", "place")}
              for q in snap.get("list") or []]
    prompt = PROMPT.format(level=snap.get("level"), zone=snap.get("zone"), log=json.dumps(quests, indent=1))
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


def fun_run(plan: dict, snap: dict) -> dict:
    """Check Claude's plan against the quest log and build the run, coordinates from the saved quest pins.

    Raises:
        ValueError: the plan names a quest not in the log, an extra stop without a map, or bad coordinates.
    """
    quests = {q["id"]: q for q in snap.get("list") or []}
    steps, extra, seen = [], 0, set()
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
            elif isinstance(s.get("map"), int):
                step["map"] = s["map"]
            else:
                continue   # nowhere to point: leave it out rather than guess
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

    h = quest_hash(snap) if snap else None
    due = (not a.no_fun and h and (not a.auto or (h != state.get("quest_hash")
           and time.time() - state.get("fun_at", 0) >= MIN_GAP and not game_running()
           and not keeps_hand_route(runs.get("today-fun"), snap))))
    if due:
        try:
            f = fun_run(ask_claude(snap), snap)
            runs["today-fun"], changed = f, True
            state["stamp"] = datetime.now().strftime("%Y-%m-%dT%H:%M")
            log(f"fun route: {len(f['steps'])} stops")
        except Exception as e:
            log(f"fun route failed, keeping the last: {e!r}")
        state["quest_hash"], state["fun_at"] = h, time.time()   # a failure isn't retried until the log changes

    order = [runs[k] for k in ("today-fun", "today-vendor") if k in runs]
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
