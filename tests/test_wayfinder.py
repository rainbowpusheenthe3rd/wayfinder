from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]


def test_wayfinder_harness():
    """The tour, the mode toggle, quest stops, gather tint, the three fold levels, the guide by race and its class tint, the map pin coming down near the spot, and missing or secret APIs, stubbed."""
    lua51 = pytest.importorskip("lupa.lua51")
    run = lua51.LuaRuntime().eval("function(p, d) return assert(loadfile(p))(d) end")
    assert run(str(ROOT / "tests/lua/wayfinder_harness.lua"), str(ROOT)) == 140
