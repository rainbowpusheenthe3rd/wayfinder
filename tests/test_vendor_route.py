"""The vendor route: the order is truly the shortest, and nothing is bought that you hold, can't reach or won't sell."""
import itertools
import random
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import vendor_route as v  # noqa: E402


def test_exact_matches_brute_force():
    rng = random.Random(4)
    for _ in range(12):
        pts = [(rng.random() * 100, rng.random() * 100) for _ in range(6)]
        ends = [(rng.random() * 100, rng.random() * 100) for _ in range(2)]
        best = min(v.length(pts, list(o), ends) for o in itertools.permutations(range(6)))
        assert abs(v.length(pts, v.exact(pts, ends), ends) - best) < 1e-6


def test_two_opt_visits_all_and_is_close_to_exact():
    rng = random.Random(7)
    pts = [(rng.random() * 100, rng.random() * 100) for _ in range(9)]
    order = v.two_opt(pts, [])
    assert sorted(order) == list(range(9))
    assert v.length(pts, order, []) <= 1.15 * v.length(pts, v.exact(pts, []), [])


def test_map_scale_puts_the_cities_on_the_right_continents():
    s = v.scales()
    assert s[1455][0] == s[1453][0] == 0 and s[1457][0] == 1
    ironforge, stormwind = (v.world(s[m], 50, 50) for m in (1455, 1453))
    assert ironforge[1] < stormwind[1]                       # Ironforge is north of Stormwind
    assert 700 < v.dist(v.world(s[1455], 0, 50), v.world(s[1455], 100, 50)) < 900


M = {1: {"now": 1000, "day": 900, "week": 800, "units": 9, "auctions": 9, "moved": 100}}
G = {"id": 1, "item": "Rune Thread", "vendor": "A", "cost": 400, "batch": 1, "met": True}


def test_a_spike_doesnt_set_the_price():
    assert v.pick([G], M, {}, {})[0]["sell"] == 799


def test_what_you_hold_is_taken_off():
    assert v.pick([G], M, {1: 10}, {})[0]["buy"] == 15
    assert v.pick([G], M, {1: 25}, {}) == []


def test_recipes_are_capped_unless_you_sell_more():
    g = {**G, "item": "Manual: Heavy Silk Bandage"}
    assert v.pick([g], M, {}, {})[0]["buy"] == 2
    assert v.pick([g], M, {}, {g["item"]: (6, 2, 6)})[0]["buy"] == 6


def test_cheapest_vendor_wins():
    assert v.pick([G, {**G, "vendor": "B", "cost": 300}], M, {}, {})[0]["vendor"] == "B"


def test_your_own_record_moves_the_chance():
    sold = {"Chef's Knife": (0, 6, 0), "Rune Thread": (6, 0, 6)}
    assert v.chance("Chef's Knife", sold) < 0.2 < 0.8 < v.chance("Rune Thread", sold)


def test_letters_drop_the_stack_size_and_old_auctions_are_not_held():
    db = {"sales": [{"item": "Hot Spices (98)", "kind": "expired", "t": time.time()}],
          "auctions": {"a": {"t": time.time() - 9 * v.DAY, "list": [{"itemID": 5, "quantity": 3, "status": 0}]}}}
    assert v.letters(db)["Hot Spices"][1] == 1 and v.held(db) == {}


def test_a_horde_vendor_is_never_offered(tmp_path):
    wares = tmp_path / "w.tsv"
    wares.write_text("item_id\titem\tvendor\tzone\tprice_copper\tbatch\tsource\n"
                     "9\tRecipe: Scorpid Surprise\tGrimtak\tDurotar\t140\t1\tforever\n", encoding="utf-8")
    pins = {"Grimtak": {"map": "1411", "x": "51", "y": "42"}}
    assert v.offers({"vendorSeen": {9: [140, "Grimtak", "Durotar", 1]}}, wares, pins) == []


def test_mail_counts_as_held_from_the_last_look():
    # 22 Dec 2026: 38 First Aid books sat in the mail while the route said to buy more
    now = time.time()
    db = {"inventory": {"a": {"bags": {5: {"count": 8}}}},
          "trail": [{"char": "a", "t": now - 90, "mail": {5: 40}}, {"char": "a", "t": now - 60, "mail": {5: 38}}, {"char": "a", "t": now}]}
    assert v.held(db) == {5: 46}


def test_slow_recipes_count_and_a_stop_sells_all_it_can():
    # 22 Dec 2026: the route sent him to Granny Finespindle for one pattern of ten worth having
    good = lambda i, item, who: {"id": i, "item": item, "vendor": who, "cost": 100.0, "batch": 1, "met": True}  # noqa: E731
    row = lambda now, moved, auctions=1: {"now": now, "day": 9000, "week": 9000, "moved": moved, "auctions": auctions, "units": 1}  # noqa: E731
    goods = [good(i, f"Pattern: {i}", "Granny") for i in range(1, v.MAX_ITEMS + 5)]
    goods += [good(90, "Thread", "Granny"), good(91, "Pattern: still", "Granny"), good(92, "Pattern: far", "Elsewhere")]
    market = {g["id"]: row(8000, 2) for g in goods}
    market[1], market[91], market[92] = row(0, 1, 0), row(8000, 0), row(500, 1)
    got = {p["id"]: p for p in v.pick(goods, market, {}, {})}
    assert set(got) == set(range(1, v.MAX_ITEMS + 5))          # none listed is fine; thread too slow; nobody takes 91; 92 isn't worth a walk
    assert got[1]["sell"] == 8999 and got[2]["buy"] == 1
