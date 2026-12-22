r"""The vendor-to-auction route: which vendors to visit, what to buy from each, and the shortest order to walk them.

It answers three questions in turn.

1. **What pays?** An item counts when it sells for clearly more than it costs. The sell price is the lowest of the
   price now, the day's median and the week's median, so a spike never counts; then 1c under, less the 5% cut.
2. **How many?** A share of what leaves the auction house in a day, less what you already hold (bags, bank and
   auctions of every character). A recipe is learned once, so it's capped at 2, or at what you sold in the last week.
   The gold expected is scaled by how often *your* listings of it sold, from your own auction letters.
3. **What order?** Vendors become points in world yards. Up to EXACT stops are ordered by trying every order
   (Held-Karp dynamic programming, so the walk is provably the shortest); more than that use nearest neighbour then
   2-opt, as the herb and ore routes do. The walk ends at an auction house. Continents are walked one after the other.

Where vendors come from: any vendor you've visited anywhere (ProfessionLedger saved the price you were shown), then the
three Alliance cities' lists. A vendor in the open world you've never met is left out: the published lists don't say
which faction a vendor serves, and on 22 Dec 2026 two "good buys" turned out to be Horde only.
"""

import csv
import sqlite3
import statistics
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CITIES = {"Darnassus": 1457, "Ironforge": 1455, "Stormwind City": 1453}
HORDE = {1411, 1412, 1420, 1421, 1454, 1456, 1458}    # Durotar, Mulgore, Tirisfal, Silverpine and the three cities
MIN_RECIPE_MOVED = 1       # recipes go one at a time: 22 Dec 2026, a floor of 5 a day hid nine of Granny Finespindle's patterns
MIN_PROFIT, MIN_RETURN, MIN_AUCTIONS, MIN_MOVED = 10, 0.25, 3, 5     # copper each, share of cost, listings, units a day
DEMAND_SHARE, RECIPE_CAP, MAX_ITEMS = 0.25, 2, 12
RECIPES = {"Recipe", "Pattern", "Formula", "Plans", "Schematic", "Manual", "Expert First Aid - Under Wraps"}
EXACT = 11                                                          # stops ordered exactly: 11 takes well under a second
DAY = 86400


####################################################################################################
# Walking
####################################################################################################
def scales(path: Path = ROOT / "data" / "map_scale.tsv") -> dict[int, tuple]:
    """{map: (continent, left, right, top, bottom)} in world yards, from the client's UiMapAssignment table."""
    with open(path, encoding="utf-8") as f:
        return {int(r["map"]): (int(r["continent"]), *(float(r[k]) for k in ("left", "right", "top", "bottom")))
                for r in csv.DictReader(f, delimiter="\t")}


def world(scale: tuple, x: float, y: float) -> tuple[float, float]:
    """Map percent to yards east and south of the world's origin."""
    _, left, right, top, bottom = scale
    return -(left + (right - left) * x / 100), -(top + (bottom - top) * y / 100)


def dist(a: tuple, b: tuple) -> float:
    return ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5


def length(points: list[tuple], order: list[int], ends: list[tuple]) -> float:
    """Yards walked through ``points`` in ``order``, then to the nearest of ``ends`` (none: stop at the last point)."""
    walk = sum(dist(points[a], points[b]) for a, b in zip(order, order[1:]))
    return walk + (min(dist(points[order[-1]], e) for e in ends) if ends and order else 0)


def exact(points: list[tuple], ends: list[tuple]) -> list[int]:
    """The shortest order through every point, starting anywhere and finishing at one of ``ends`` (Held-Karp)."""
    n = len(points)
    best = {(1 << i, i): (0.0, None) for i in range(n)}      # (visited, last) -> (yards, the one before)
    for seen in range(1, 1 << n):
        for last in range(n):
            if (seen, last) not in best:
                continue
            so_far = best[seen, last][0]
            for nxt in range(n):
                if not seen >> nxt & 1:
                    key, d = (seen | 1 << nxt, nxt), so_far + dist(points[last], points[nxt])
                    if key not in best or d < best[key][0]:
                        best[key] = (d, last)
    full = (1 << n) - 1
    last = min(range(n), key=lambda i: best[full, i][0] + (min(dist(points[i], e) for e in ends) if ends else 0))
    order, seen = [], full
    while last is not None:
        order.append(last)
        seen, last = seen & ~(1 << last), best[seen, last][1]
    return order[::-1]


def two_opt(points: list[tuple], ends: list[tuple]) -> list[int]:
    """Nearest neighbour from every start, each improved by 2-opt; the shortest of them."""
    n, found = len(points), []
    for start in range(n):
        order, left = [start], set(range(n)) - {start}
        while left:
            order.append(min(left, key=lambda i: dist(points[order[-1]], points[i])))
            left.remove(order[-1])
        better = True
        while better:
            better = False
            for i in range(n - 1):
                for j in range(i + 1, n):
                    new = order[:i] + order[i:j + 1][::-1] + order[j + 1:]
                    if length(points, new, ends) < length(points, order, ends) - 1e-6:
                        order, better = new, True
        found.append(order)
    return min(found, key=lambda o: length(points, o, ends))


def shortest(points: list[tuple], ends: list[tuple]) -> list[int]:
    if not points:
        return []
    return exact(points, ends) if len(points) <= EXACT else two_opt(points, ends)


####################################################################################################
# What you have and what you've sold
####################################################################################################
def held(db: dict) -> dict[int, int]:
    """Units of each item in every character's bags, bank, mail (as last opened) and unsold auctions."""
    out: dict[int, int] = {}
    for who in (db.get("inventory") or {}).values():
        for place in ("bags", "bank"):
            things = who.get(place) or {}
            for item, v in (things.items() if isinstance(things, dict) else enumerate(things, 1)):
                if isinstance(v, dict):
                    out[int(item)] = out.get(int(item), 0) + int(v.get("count") or 0)
    mail = {}
    for e in db.get("trail") or []:                          # oldest first: the last look at each mailbox stands
        if e.get("mail") and time.time() - (e.get("t") or 0) < 30 * DAY:
            mail[e.get("char")] = e["mail"]
    for things in mail.values():
        for item, n in (things.items() if isinstance(things, dict) else enumerate(things, 1)):
            out[int(item)] = out.get(int(item), 0) + int(n)
    for who in (db.get("auctions") or {}).values():
        if time.time() - (who.get("t") or 0) > 2 * DAY:      # an auction lasts two days at most: older lists are history
            continue
        for a in who.get("list") or []:
            if a.get("status") == 0:
                out[int(a["itemID"])] = out.get(int(a["itemID"]), 0) + int(a.get("quantity") or 1)
    return out


def letters(db: dict) -> dict[str, tuple[int, int, int]]:
    """{item name: (letters saying sold, letters saying expired, units sold in the last 7 days)}, the last 14 days only.

    Two weeks, not all time: over his last 700 letters the all-time rate foretold 68% sold, two weeks 59%, and 54% did.
    """
    out: dict[str, list[int]] = {}
    for s in db.get("sales") or []:
        if time.time() - (s.get("t") or 0) > 14 * DAY:
            continue
        name = str(s.get("item") or "")
        if name.endswith(")") and " (" in name and name[name.rfind("(") + 1:-1].isdigit():
            name = name[:name.rfind(" (")]                   # "Hot Spices (98)": the stack size, not the name
        row = out.setdefault(name, [0, 0, 0])
        if s.get("kind") == "seller":
            row[0] += 1
            if time.time() - (s.get("t") or 0) < 7 * DAY:
                row[2] += int(s.get("count") or 1)
        elif s.get("kind") == "expired":
            row[1] += 1
    return {k: tuple(v) for k, v in out.items()}


def chance(name: str, sold: dict[str, tuple[int, int, int]]) -> float:
    """How often a listing of this sells for you: its own record, leaning on all your listings when it has few."""
    s, e = sum(v[0] for v in sold.values()), sum(v[1] for v in sold.values())
    usual = s / (s + e) if s + e else 0.5
    own = sold.get(name, (0, 0, 0))
    return (own[0] + 3 * usual) / (own[0] + own[1] + 3)


####################################################################################################
# Picking
####################################################################################################
def offers(db: dict, wares: Path, pins: dict[str, dict]) -> list[dict]:
    """Every (item, vendor, cost) you could buy: vendors you've met anywhere, then the Alliance cities' lists."""
    with open(wares, encoding="utf-8") as f:
        rows = [r for r in csv.DictReader(f, delimiter="\t") if r["source"] == "forever"]
    names = {int(r["item_id"]): r["item"] for r in rows}
    batch = {int(r["item_id"]): int(r["batch"] or 1) for r in rows}
    out = {}
    for item, v in (db.get("vendorSeen") or {}).items():
        # an orc alt's vendors are in here too, and the ledger doesn't say who met them
        if isinstance(v, list) and len(v) > 1 and v[1] in pins and int(item) in names \
                and int(pins[v[1]]["map"]) not in HORDE:
            out[int(item), v[1]] = {"id": int(item), "item": names[int(item)], "vendor": v[1], "cost": float(v[0]),
                                    "batch": batch[int(item)], "met": True}
    for r in rows:
        key = int(r["item_id"]), r["vendor"]
        if r["zone"] in CITIES and r["vendor"] in pins and int(pins[r["vendor"]]["map"]) == CITIES[r["zone"]]:
            out.setdefault(key, {"id": key[0], "item": r["item"], "vendor": key[1], "batch": batch[key[0]],
                                 "cost": int(r["price_copper"]) / batch[key[0]], "met": False})
    return list(out.values())


def is_recipe(name: str) -> bool:
    return name in RECIPES or name.split(":")[0] in RECIPES


def pick(goods: list[dict], market: dict[int, dict], have: dict[int, int], sold: dict) -> list[dict]:
    """The offers worth buying, best expected gold first, one vendor (the cheapest) per item."""
    best: dict[int, dict] = {}
    for g in goods:
        m = market.get(g["id"])
        recipe = is_recipe(g["item"])
        if not m or m["moved"] < (MIN_RECIPE_MOVED if recipe else MIN_MOVED):
            continue
        if not recipe and (not m["now"] or m["auctions"] < MIN_AUCTIONS and m["units"] < 10):   # two sellers of 52 is a market
            continue
        seen = [p for p in (m["now"], m["day"], m["week"]) if p]      # a recipe with none listed now has the shelf to itself
        if not seen:
            continue
        sell = min(seen) - 1
        profit = sell * 0.95 - g["cost"]
        if profit < MIN_PROFIT or profit < MIN_RETURN * g["cost"]:
            continue
        want = max(1, min(40, round(m["moved"] * DEMAND_SHARE)))
        if recipe:
            want = min(want, max(RECIPE_CAP if m["moved"] >= MIN_MOVED else 1, sold.get(g["item"], (0, 0, 0))[2]))
        want -= have.get(g["id"], 0)
        if want <= 0:
            continue
        buy = -(-want // g["batch"]) * g["batch"]
        row = {**g, "sell": sell, "profit": profit, "buy": buy, "moved": m["moved"], "listed": m["units"],
               "chance": chance(g["item"], sold)}
        row["gold"] = row["profit"] * buy * row["chance"]
        if g["id"] not in best or g["cost"] < best[g["id"]]["cost"]:
            best[g["id"]] = row
    ranked = sorted(best.values(), key=lambda p: -p["gold"])
    stops = {p["vendor"] for p in ranked[:MAX_ITEMS]}
    return [p for i, p in enumerate(ranked) if i < MAX_ITEMS or p["vendor"] in stops]     # already standing there: no extra walk


def prices(conn: sqlite3.Connection, house: int, ids: list[int]) -> tuple[int, dict[int, dict]]:
    """(snapshot time, {item: now, day and week medians, units leaving a day, auctions, units})."""
    ts = conn.execute("SELECT max(ts) FROM forever_snapshots WHERE house_id = ?", (house,)).fetchone()[0]
    marks = ",".join("?" * len(ids))
    seen: dict[int, list] = {}
    for i, t, p, q, a in conn.execute(
            f"SELECT item_id, ts, min(p10_price), sum(quantity), sum(auctions) FROM forever_snapshots WHERE house_id = ? "
            f"AND ts > ? AND item_id IN ({marks}) GROUP BY item_id, ts ORDER BY ts", (house, ts - 7 * DAY, *ids)):
        seen.setdefault(i, []).append((t, p or 0, q or 0, a or 0))
    out = {}
    for i, rows in seen.items():
        day = [r for r in rows if r[0] > ts - DAY]
        last = rows[-1] if rows[-1][0] == ts else (ts, 0, 0, 0)
        # leaving a day: falls in units between snapshots; cancels and expiries count too, so an upper bound
        out[i] = {"now": last[1], "units": last[2], "auctions": last[3],
                  "day": statistics.median([r[1] for r in day] or [0]), "week": statistics.median(r[1] for r in rows),
                  "moved": sum(max(0, a[2] - b[2]) for a, b in zip(day, day[1:]))}
    return ts, out


####################################################################################################
# The route
####################################################################################################
def build(db: dict, wares: Path, pins_path: Path, market_db: Path, house: int, money) -> dict | None:
    """The Wayfinder run, or None when nothing pays."""
    with open(pins_path, encoding="utf-8") as f:
        pins = {r["vendor"]: r for r in csv.DictReader(f, delimiter="\t")}
    goods = offers(db, wares, pins)
    conn = sqlite3.connect(f"file:{market_db}?mode=ro", uri=True, timeout=60)
    ts, market = prices(conn, house, sorted({g["id"] for g in goods}))
    picks = pick(goods, market, held(db), letters(db))
    if not picks:
        return None
    scale, by_vendor = scales(), {}
    for p in picks:
        by_vendor.setdefault(p["vendor"], []).append(p)
    lands: dict[int, list[str]] = {}
    for v in by_vendor:
        lands.setdefault(scale[int(pins[v]["map"])][0], []).append(v)
    worth = {land: sum(p["gold"] for v in vs for p in by_vendor[v]) for land, vs in lands.items()}
    names = {m: n for n, m in CITIES.items()}
    centre: dict[int, list[tuple]] = {}                       # each city's middle, from its vendors: the auction house end
    for m in names:
        at = [world(scale[m], float(p["x"]), float(p["y"])) for p in pins.values() if int(p["map"]) == m]
        if at:
            centre.setdefault(scale[m][0], []).append(tuple(sum(a[i] for a in at) / len(at) for i in (0, 1)))
    steps, yards = [], 0.0
    for land in sorted(lands, key=worth.get):                # the richer continent last, so you finish where you post
        vs = lands[land]
        points = [world(scale[int(pins[v]["map"])], float(pins[v]["x"]), float(pins[v]["y"])) for v in vs]
        order = shortest(points, centre.get(land, []))
        yards += length(points, order, centre.get(land, []))
        for k in order:
            v, pin = vs[k], pins[vs[k]]
            buys = "; ".join(f"{p['buy']} {p['item']} ({money(p['cost'])} each, posts at {money(p['sell'])})"
                             for p in by_vendor[v])
            steps.append({"id": "v-" + "".join(c for c in v.lower() if c.isalnum()), "map": int(pin["map"]),
                          "x": float(pin["x"]), "y": float(pin["y"]),
                          "title": v + (f", {names[int(pin['map'])]}" if int(pin["map"]) in names else ""),
                          "note": f"Buy {buys}. Expect about {money(sum(p['gold'] for p in by_vendor[v]))}"})
    last = steps[-1]["map"]
    steps.append({"id": "auction", "map": last if last in names else (1455 if scale[last][0] == 0 else 1457), "title": "Any Alliance auction house",
                  "note": "They share one list. Post 1c under the cheapest you see; if it's fallen below what you paid, "
                          "hold it"})
    cost, gain = sum(p["cost"] * p["buy"] for p in picks), sum(p["gold"] for p in picks)
    when = time.strftime("%d %b %H:%M", time.localtime(ts))
    return {"id": "today-vendor", "name": "Today: vendor to AH", "today": True, "steps": steps,
            "about": f"Prices of {when}. About {money(cost)} to buy, about {money(gain)} profit expected after the cut, "
                     f"counting how often your own listings sell. What you already hold is left out. About "
                     f"{yards:.0f} yards between stops, flights aside.",
            "_picks": picks, "_yards": yards}
