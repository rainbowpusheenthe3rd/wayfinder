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
        ax, ay, _, kind = got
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
    assert lua.eval("coroutine.wrap(function() return path.Search(1, 0, 0, 1, 1) or 'no way' end)()") == "no way"


def test_under_a_hill_by_the_cave():
    """A place inside blocked ground is reached at the cave mouth, and from there the guide points straight."""
    rows = ["1" * 40] * 4 + ["1" * 10 + "0" * 20 + "1" * 10] * 12 + ["1" * 10 + "0" * 9 + "33" + "0" * 9 + "1" * 10] * 2 + ["1" * 40] * 6
    lua, path = load(small_land(rows))
    seen, kind, _ = walk(lua, path, 1, middle(1, 20), middle(10, 20))
    assert kind == "cave" and math.dist(seen[-1], middle(18, 19)) < 30, seen[-1]
    assert path.Toward(1, *seen[-1], *middle(10, 20)) is None


def test_straight_without_land():
    """No land, indoors, or off the map: nothing to say, so the arrow points straight."""
    lua, path = load("")
    assert path.Toward(1, 0, 0, 100, 100) is None
    lua, path = load(small_land(["1" * 40] * 40))
    assert path.Toward(1, 0, 0, 100, 100) is None
    lua.execute("function IsIndoors() return true end")
    assert path.Toward(1, *middle(2, 2), *middle(30, 30)) is None


@pytest.mark.skipif(not REAL.exists(), reason="the real land is built on Luke's PC only")
def test_the_mountain_by_the_pools():
    """From the Pools of Arlithrien to a place under the mountain: round the west and north of the mountain to the den's mouth."""
    lua, path = load(REAL.read_text())
    tel = lambda x, y: (11831.25 - y * 33.9375, 3814.58 - x * 50.9166)  # noqa: E731
    seen, kind, blind = walk(lua, path, 1, tel(42.8, 67.6), tel(45.3, 62.0))
    assert kind == "cave" and math.dist(seen[-1], tel(44.0, 58.1)) < 40
    length = sum(math.dist(a, b) for a, b in zip(seen, seen[1:]))
    assert 600 < length < 850, length
    assert blind < 60
    for x, y in seen:
        assert path.Kind(1, *path.Cell(x, y)) not in (0, 3), (x, y)


if __name__ == "__main__":
    sys.exit(pytest.main([__file__]))
