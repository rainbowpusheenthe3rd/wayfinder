"""The way on foot: round walls, through gaps, never across a cut corner, to a cave's mouth, in slices; and, where this PC
has the real land, Luke's mountain of 1 January 2027."""
import math
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
REAL = Path("D:/wow_addons/.today/land/Land.lua")
CELL = 1600 / 3 / 128
lua51 = pytest.importorskip("lupa.lua51")


def load(land: str):
    """A Lua state with Path.lua and a land; returns (lua, Path)."""
    lua = lua51.LuaRuntime(unpack_returned_tuples=True)
    lua.execute("clock = 0 function GetTime() return clock end ns = {}")
    lua.execute(land)
    lua.eval("function(p) assert(loadfile(p))('Wayfinder', ns) end")(str(ROOT / "Path.lua"))
    return lua, lua.eval("ns.Path")


def small_land(rows: list[str]) -> str:
    """A land of one tile (row 0, column 0) whose top left holds the picture; everything else is blocked."""
    lengths = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 16, 32, 64, 256, 1024, 8192]
    flat = "".join(r.ljust(128, "0") for r in rows).ljust(128 * 128, "0")
    packed = "".join(chr(35 + int(v)) for v in flat)
    return ("WayfinderLand = { n = 128, lengths = {%s}, continents = { [1] = { [0] = { \"%s\", { 1 } } } } }"
            % (",".join(map(str, lengths)), packed))


def middle(r: int, c: int) -> tuple[float, float]:
    """The world place of a cell's middle."""
    return (32 * 128 - r - 0.5) * CELL, (32 * 128 - c - 0.5) * CELL


def walk(lua, path, cont, start, goal, most=6000, speed=5.0):
    """Follows the guide like a player who walks where it points; returns (places, last kind, steps without a guide)."""
    x, y = start
    seen, kind, blind = [(x, y)], None, 0
    for _ in range(most):
        lua.execute("clock = clock + 0.7")
        got = path.Toward(cont, x, y, *goal)
        if not isinstance(got, tuple):
            if kind or blind > 400:
                break
            blind += 1
            continue
        ax, ay, _, kind, _ = got
        d = math.hypot(ax - x, ay - y) or 1
        x, y = x + (ax - x) / d * min(speed, d), y + (ay - y) / d * min(speed, d)
        seen.append((x, y))
    return seen, kind, blind


def test_goes_round_a_wall():
    """A wall with one gap at the bottom: the way goes through the gap and never into the wall."""
    rows = ["1" * 20 + "0" + "1" * 20] * 30 + ["1" * 41] * 3
    lua, path = load(small_land(rows))
    seen, kind, _ = walk(lua, path, 1, middle(2, 2), middle(2, 38))
    assert kind == "there" and math.dist(seen[-1], middle(2, 38)) < 30
    for x, y in seen:
        r, c = path.Cell(x, y)
        assert path.Kind(1, r, c) == 1, (r, c)


def test_never_cuts_a_corner():
    """Two blocks touching at a corner are a wall."""
    lua, path = load(small_land(["10", "01"]))
    lua.globals().path = path
    assert lua.eval("coroutine.wrap(function() return path.Search(1, 0, { [8193] = true }, 1, 1) or 'no way' end)()") == "no way"


def test_under_a_hill_by_the_cave():
    """A place inside blocked ground is reached at the cave mouth, and from there the guide points straight."""
    rows = ["1" * 40] * 4 + ["1" * 10 + "0" * 20 + "1" * 10] * 12 + ["1" * 10 + "0" * 9 + "33" + "0" * 9 + "1" * 10] * 2 + ["1" * 40] * 6
    lua, path = load(small_land(rows))
    seen, kind, _ = walk(lua, path, 1, middle(1, 20), middle(10, 20))
    assert kind == "cave" and math.dist(seen[-1], middle(18, 19)) < 30, seen[-1]
    assert path.Toward(1, *seen[-1], *middle(10, 20)) is None


def test_the_trail_is_the_way():
    """The dots to draw start near you, go round the wall and end at the step, evenly spaced and no more than asked for."""
    rows = ["1" * 60] * 20 + ["0" * 50 + "1" * 10] * 2 + ["1" * 60] * 20
    lua, path = load(small_land(rows))
    a, b = middle(5, 5), middle(35, 5)
    for _ in range(200):
        if isinstance(path.Toward(1, *a, *b), tuple):
            break
    dots = [(d[1], d[2]) for d in path.Trail(60, 12).values()]
    assert 20 < len(dots) <= 60 and dots[-1] == b and math.dist(dots[0], a) < 25, (len(dots), dots[0], dots[-1])
    gaps = [math.dist(p, q) for p, q in zip(dots, dots[1:-1])]
    assert min(gaps) >= 8 and max(gaps) < 22, (min(gaps), max(gaps))
    assert min(d[1] for d in dots) < middle(0, 48)[1], "it goes round the end of the wall"


def test_a_camp_on_a_shelf():
    """A camp on ground too steep to walk is reached from beside it, not through a hole in the hill far away."""
    rows = (["1" * 90] * 4 + ["1" * 10 + "0" * 11 + "1" * 69] * 9 + ["1" * 90] * 6 + ["1" * 84 + "33" + "1" * 4] * 2
            + ["1" * 90] * 6)
    lua, path = load(small_land(rows))
    seen, kind, _ = walk(lua, path, 1, middle(1, 60), middle(8, 15))
    assert kind == "there" and math.dist(seen[-1], middle(8, 15)) < 35, (seen[-1], kind)
    lua, path = load(small_land(rows))
    seen, kind, _ = walk(lua, path, 1, middle(8, 15), middle(1, 60))
    assert math.dist(seen[-1], middle(1, 60)) < 20, (seen[-1], kind)


def test_straight_without_land():
    """No land, indoors, or off the map: nothing to say, so the arrow points straight."""
    lua, path = load("")
    assert path.Toward(1, 0, 0, 100, 100) is None
    lua, path = load(small_land(["1" * 40] * 40))
    assert path.Toward(1, 0, 0, 100, 100) is None
    lua.execute("function IsIndoors() return true end")
    assert path.Toward(1, *middle(2, 2), *middle(30, 30)) is None


def letters(number: int, count: int) -> str:
    """A whole number in the land's own letters."""
    codes = [number // 90 ** k % 90 for k in range(count - 1, -1, -1)]
    return "".join(chr(35 + c + (c >= 57)) for c in codes)


def cave_land(rows: list[str], nodes: list, edges: list, doors: list) -> str:
    """A small land with one cave: nodes as (row, column, height, deep), edges and doors as (node, row, column)."""
    spots = [middle(r, c) for r, c, _, _ in nodes]
    x0, y0, z0 = min(x for x, _ in spots), min(y for _, y in spots), min(n[2] for n in nodes)
    packed = "".join(letters(round((x - x0) * 4), 2) + letters(round((y - y0) * 4), 2)
                     + letters(round((n[2] - z0) * 4) * 2 + n[3], 2) for (x, y), n in zip(spots, nodes))
    links = "".join(letters(len(to), 1) + "".join(letters(j, 3) for j in to)
                    for i in range(1, len(nodes) + 1) for to in [[max(e) for e in edges if min(e) == i]])
    out = "".join(letters(n, 3) + letters(r, 2) + letters(c, 2) for n, r, c in doors)
    box = (x0, y0, z0, max(x for x, _ in spots), max(y for _, y in spots))
    return small_land(rows) + (" WayfinderLand.caves = { [1] = { { {%s}, '%s', '%s', '%s', 1 } } }"
                               % (",".join(map(str, box)), packed.replace("'", "\\'"), links.replace("'", "\\'"), out.replace("'", "\\'")))


def den():
    """Open ground all over, with a cave under it: in at the west end, along, and back on itself."""
    nodes = [(10, 4 + 2 * i, -3.0 * min(i, 5), int(i > 1)) for i in range(12)]
    return load(cave_land(["1" * 40] * 30, nodes, [(i, i + 1) for i in range(1, 12)], [(1, 10, 3)]))


def test_into_a_cave_not_onto_its_roof():
    """Standing right over the spot, the guide leads away to the mouth, then in along the floor."""
    lua, path = den()
    goal = middle(10, 26)
    lua.execute("clock = 1")
    x, y, rest, kind, whole = path.Toward(1, *goal, *goal)
    assert kind == "cave" and y > goal[1] and rest > 80 and whole > 170, (kind, rest, whole)
    seen, _, _ = walk(lua, path, 1, goal, middle(10, 3), most=40)
    lua.execute("function IsIndoors() return true end")
    got = path.Toward(1, *middle(10, 8), *goal)
    assert got[3] == "inside" and got[1] < middle(10, 8)[1] and got[2] < 90, got


def test_out_of_a_cave():
    """In the cave with a step outside: to the way out first, though the step is overhead."""
    lua, path = den()
    lua.execute("clock = 1 function IsIndoors() return true end")
    got = path.Toward(1, *middle(10, 26), *middle(20, 26))
    assert got[3] == "out" and got[1] > middle(10, 26)[1], got


def test_says_up_and_down():
    """In the cave the floor ahead and the end are measured from where you stand; on open ground nothing is said."""
    lua, path = den()
    lua.execute("clock = 1 function IsIndoors() return true end")
    path.Toward(1, *middle(10, 8), *middle(10, 26))
    ahead, whole = path.Rise()
    assert -10 < whole <= ahead <= -5, (ahead, whole)
    path.Toward(1, *middle(10, 26), *middle(20, 26))
    ahead, whole = path.Rise()
    assert abs(ahead) < 1 and whole > 10, (ahead, whole)
    lua, path = den()
    lua.execute("clock = 1")
    path.Toward(1, *middle(20, 20), *middle(10, 20), True)
    assert path.Rise() is None


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def test_down_to_the_raven_claw():
    """2 January 2027, 11:36, Ban'ethil Barrow Den at 44.1, 59.5: it's down all the way, to about 37 yards below."""
    def at(x, y):
        return 11831.25 - y * 33.9375, 3814.58 - x * 50.9166
    lua, path = load(REAL.read_text())
    lua.execute("function IsIndoors() return true end")
    for _ in range(400):
        if isinstance(path.Toward(1, *at(44.1, 59.5), *at(45.65, 57.44)), tuple):
            break
    ahead, whole = path.Rise()
    assert ahead < -2 and -45 < whole < -30, (ahead, whole)
    heights = [d[3] for d in path.Trail(60, 12).values()]
    assert path.Floor() - heights[-1] > 30 and path.Floor() - heights[0] < 6, heights


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def test_the_floor_is_kept_through_a_reload():
    """11:39 the same day, at 45.1, 57.6, on the walkway over the chest: 111 yards round, not 26 along the floor below."""
    def far(height):
        lua, path = load(REAL.read_text())
        lua.execute("function IsIndoors() return true end")
        path.Floor(height)
        for _ in range(400):
            got = path.Toward(1, 11831.25 - 57.6 * 33.9375, 3814.58 - 45.1 * 50.9166, 11831.25 - 57.44 * 33.9375, 3814.58 - 45.65 * 50.9166)
            if isinstance(got, tuple):
                return got[2]
    assert far(None) < 40 and 100 < far(1276) < 125


def test_a_step_said_to_be_above():
    """A step marked above is on the hill, and the cave under it is ignored."""
    lua, path = den()
    lua.execute("clock = 1")
    got = path.Toward(1, *middle(20, 20), *middle(10, 20), True)
    assert got[3] == "there" and got[2] < 60, got


def dun(x: float, y: float) -> tuple[float, float]:
    """Dun Morogh's map coordinates as a world place."""
    return -3877.08 - y * 32.833, 1802.08 - x * 49.25


def follow(lua, path, cont, start, goal, floors, most=900):
    """Walks where the guide points, indoors whenever the nearest way point is underground; returns (length, kinds, end)."""
    (x, y), length, kinds, nothing = start, 0, [], 0
    lua.execute("indoors = false function IsIndoors() return indoors end")
    lua.globals().indoors = floors
    for _ in range(most):
        lua.execute("clock = clock + 0.3")
        got = path.Toward(cont, x, y, *goal)
        if not isinstance(got, tuple):
            nothing += 1
            if kinds or nothing > 400:
                break
            continue
        ax, ay, _, kind, _ = got
        if not kinds or kinds[-1] != kind:
            kinds.append(kind)
        d = math.hypot(ax - x, ay - y) or 1
        step = min(4.0, d)
        x, y, length = x + (ax - x) / d * step, y + (ay - y) / d * step, length + step
        lua.globals().indoors = kind in ("inside", "out")
    return length, kinds, (x, y)


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def test_the_grizzled_den():
    """1 January 2027, 22:37: on the den's roof, over Frosthowl. In at the mouth, along to him; then out to the next stop."""
    lua, path = load(REAL.read_text())
    length, kinds, end = follow(lua, path, 0, dun(39.3, 48.9), dun(39.33, 48.79), False)
    assert kinds == ["cave", "inside"] and math.dist(end, dun(39.33, 48.79)) < 20, (kinds, end)
    assert 800 < length < 1200, length
    length, kinds, end = follow(lua, path, 0, dun(39.9, 48.7), dun(42.0, 38.5), True)
    assert kinds == ["out", "there"] and math.dist(end, dun(42.0, 38.5)) < 30, (kinds, end, length)


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def iron(x: float, y: float) -> tuple[float, float]:
    """The world place of a spot on Ironforge's map."""
    return -4569.24 - y * 5.276, -713.59 - x * 7.906


@pytest.mark.skipif(not REAL.exists(), reason="needs the map made from the game's files")
def test_out_of_ironforge():
    """The game calls Ironforge outdoors: the guide still leads out by the gate, not through the mountain."""
    lua, path = load(REAL.read_text())
    lua.execute("function IsIndoors() return false end C_Map = { GetBestMapForUnit = function() return 1455 end }")
    for spot in ((44.6, 83.8), (39.5, 57.5), (25, 74)):
        for _ in range(600):
            way = path.Toward(0, *iron(*spot), *dun(63.1, 49.9))
            if isinstance(way, tuple):
                break
        assert isinstance(way, tuple) and way[3] == "out" and 1200 < way[4] < 2400, (spot, way)


def test_up_the_narrow_path_to_farsen():
    """The camp over the quarry is reached by its own path, which a stricter look at the slopes had lost."""
    lua, path = load(REAL.read_text())
    length, kinds, end = follow(lua, path, 0, dun(63.3, 57.7), dun(64.87, 58.47), False)
    assert kinds == ["there"] and length < 130 and math.dist(end, dun(64.87, 58.47)) < 25, (length, kinds, end)


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def test_the_mountain_by_the_pools():
    """From the Pools of Arlithrien to a place in the den: round the west and north of the mountain, in at the mouth and along."""
    lua, path = load(REAL.read_text())
    tel = lambda x, y: (11831.25 - y * 33.9375, 3814.58 - x * 50.9166)  # noqa: E731
    seen, kind, blind = walk(lua, path, 1, tel(42.8, 67.6), tel(45.3, 62.0))
    assert any(math.dist(p, tel(44.0, 58.1)) < 40 for p in seen), "in by the mouth"
    assert kind == "inside" and math.dist(seen[-1], tel(45.3, 62.0)) < 30
    mouth = next(i for i, p in enumerate(seen) if math.dist(p, tel(44.0, 58.1)) < 20)
    length = sum(math.dist(a, b) for a, b in zip(seen[:mouth], seen[1:mouth + 1]))
    assert 600 < length < 850, length
    assert blind < 60
    for x, y in seen[:mouth - 4]:
        assert path.Kind(1, *path.Cell(x, y)) not in (0, 3), (x, y)


if __name__ == "__main__":
    sys.exit(pytest.main([__file__]))
