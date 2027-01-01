"""The daily fun run: when one is due, and what a plan may contain."""
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import today  # noqa: E402


def at(text: str) -> float:
    return datetime.strptime(text, "%Y-%m-%d %H:%M").timestamp()


SNAP = {"level": 41, "list": [{"id": 1, "title": "One", "place": [1440, 10, 20]}, {"id": 2, "title": "Two", "place": [1440, 30, 40]}]}
RUN = {"id": "today-fun", "steps": [{"id": "q1"}, {"id": "q2"}]}
MADE = {"fun_at": at("2027-01-01 09:00"), "quest_hash": today.quest_hash(SNAP), "stamp": "2027-01-01T09:00"}


def test_one_run_a_day_and_after_midnight_is_the_same_evening():
    assert not today.fun_due(MADE, RUN, SNAP, at("2027-01-01 22:00"))
    assert not today.fun_due(MADE, RUN, SNAP, at("2027-01-02 00:30"))
    assert today.fun_due(MADE, RUN, SNAP, at("2027-01-02 08:00"))
    assert today.fun_due({}, None, SNAP, at("2027-01-01 22:00"))


def test_a_played_run_is_replaced_the_same_day():
    played = {"level": 41, "list": SNAP["list"][:1]}
    assert today.fun_due(MADE, RUN, played, at("2027-01-01 22:00"))
    assert not today.fun_due(MADE, RUN, played, at("2027-01-01 09:10"))


def test_a_hand_run_holds_for_two_days_or_until_played():
    hand = {**RUN, "hand": True}
    old = {**MADE, "fun_at": at("2026-12-29 09:00"), "stamp": "2027-01-01T14:35"}
    assert not today.fun_due(old, hand, SNAP, at("2027-01-03 09:00"))
    assert today.fun_due(old, hand, SNAP, at("2027-01-03 15:00"))
    assert today.fun_due(old, hand, {"list": []}, at("2027-01-01 23:00"))


def test_a_failure_is_tried_again_after_an_hour_three_times_a_day():
    now = at("2027-01-02 12:00")
    state = {**MADE, "fails": {"day": "2027-01-02", "n": 1, "at": now - 600}}
    assert not today.fun_due(state, RUN, SNAP, now)
    assert today.fun_due(state, RUN, SNAP, now + 3600)
    state["fails"]["n"] = 3
    assert not today.fun_due(state, RUN, SNAP, now + 7200)
    assert today.fun_due(state, RUN, SNAP, at("2027-01-03 08:00"))


def test_a_dungeon_stop_takes_its_facts_from_the_file(tmp_path):
    db = tmp_path / "m.db"
    conn = sqlite3.connect(db)
    conn.execute("CREATE TABLE forever_snapshots (house_id, ts, item_id, p10_price, quantity, auctions)")
    conn.execute("INSERT INTO forever_snapshots VALUES (119, 1000, 273141, 200000, 2, 2)")
    conn.commit()
    conn.close()
    doors = {"Blackfathom Deeps": (1440, 1.5, 2.5)}
    d = today.paying_dungeons(41, doors, market_db=db)
    assert list(d) == ["Blackfathom Deeps"]                                    # the only one with a price
    assert today.paying_dungeons(20, doors, market_db=db) == {}
    plan = {"steps": [{"quest": 1}, {"dungeon": "Blackfathom Deeps", "x": 99, "note": "A drowned temple."}]}
    stop = today.fun_run(plan, SNAP, d)["steps"][1]
    assert (stop["map"], stop["x"], stop["y"]) == (1440, 1.5, 2.5)
    assert stop["note"] == "A drowned temple. Gelihast drops Blueprint: Fishing Rack about 7 times in 100 (about 20g at auction)."
    with pytest.raises(ValueError):
        today.fun_run({"steps": [{"quest": 1}, {"dungeon": "Elsewhere"}]}, SNAP, d)
    with pytest.raises(ValueError):
        today.fun_run({"steps": plan["steps"] + plan["steps"][1:]}, SNAP, d)


def test_a_dungeon_quest_without_a_place_goes_to_the_entrance():
    snap = {"list": [*SNAP["list"], {"id": 3, "title": "Deep", "header": "Uldaman"}, {"id": 4, "title": "Lost", "header": "Nowhere"}]}
    doors = {"Uldaman": (1418, 5.0, 6.0)}
    stop = today.fun_run({"steps": [{"quest": 1}, {"quest": 3}]}, snap, {}, doors)["steps"][1]
    assert (stop["map"], stop["x"], stop["y"]) == (1418, 5.0, 6.0)
    with pytest.raises(ValueError):                                            # never dropped without a word
        today.fun_run({"steps": [{"quest": 1}, {"quest": 2}, {"quest": 4}]}, snap, {}, doors)


def test_entrances_are_read_from_the_atlas(tmp_path, monkeypatch):
    monkeypatch.setattr(today, "log", print)
    (tmp_path / "data").mkdir()
    (tmp_path / "data/dungeons.lua").write_text('    [7] = {"Old Hall",{1,2},12,{{12, 41.5, 6}}}, -- note\n    [8] = {"Gone",nil,99,{{99, 1, 2}}},\n')
    (tmp_path / "UiMapAssignment.csv").write_text("UiMapID,AreaID\n1429,12\n")
    assert today.dungeon_entrances(tmp_path) == {"Old Hall": (1429, 41.5, 6.0)}
    assert today.dungeon_entrances(tmp_path / "none") == {}


def test_quest_zones_come_from_the_atlas(tmp_path, monkeypatch):
    monkeypatch.setattr(today, "log", print)
    (tmp_path / "world.py").write_text(
        "def build():\n    return ({5: {'ends': [{'at': {'Desolace': []}}], 'foes': [{'at': {'Badlands': []}}], 'things': []}},)\n")
    assert today.quest_zones([5, 6], tmp_path) == {5: {"hand_in_zones": ["Desolace"], "objective_zones": ["Badlands"]}}
    assert today.quest_zones([5], tmp_path / "none") == {}
