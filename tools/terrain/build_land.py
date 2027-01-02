"""Writes Land.lua: where the ground can be walked on both old continents, for Wayfinder's path search (Path.lua).

Each tile becomes 128 by 128 cells of 4.17 yards:
  0 blocked: too steep to climb, open sea, or a shelf cut off from the country round it;
  1 open;  2 water to swim;  3 a cave mouth, where the ground has a hole;  4 open, beside something blocked.
Cells you can walk between share a country number, so the addon knows at once when there's no way on foot.

Caves, mines, dens and cities that sit in a hole in the ground come from caves.py as nodes with heights, joined to the
cells where their floor meets the ground. Countries that a cave joins count as one.

What it can't see: other buildings, walls, bridges, trees and fences, which are models and not ground.

  uv run --no-project --with numpy --with scipy python tools/terrain/build_land.py OUT [--client DIR]
"""
import argparse
import sys
from pathlib import Path

import numpy as np
from scipy import ndimage, sparse
from scipy.sparse import csgraph

sys.path.insert(0, str(Path(__file__).parent))
from casc import Client  # noqa: E402
from caves import DEEP, Ground, find_floor, find_holed, find_mouths, place_model  # noqa: E402
from land import iter_chunks, list_tiles, read_ground, slope_of  # noqa: E402,F401

STEEPEST = np.tan(np.radians(50))   # the steepest slope a character walks up
SEA_DEPTH = 50                      # yards of water past which it's open sea
SWIM_DEPTH = 1.5
LEAST_COUNTRY = 6000                # cells; a smaller piece is a ledge or a mountain top
CONTINENTS = {1: "kalimdor", 0: "azeroth"}
N = 128
CELL = 1600 / 3 / N
LENGTHS = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 16, 32, 64, 256, 1024, 8192]


def letter_of(code: int) -> str:
    """One printable letter for a code from 0 to 89, leaving out the quote and the backslash."""
    return chr(35 + code + (code >= 57))


def pack_cells(cells: np.ndarray) -> str:
    """Packs small numbers (0 to 4), row by row, as runs: each letter is a value and a length."""
    flat = cells.ravel()
    starts = np.concatenate(([0], np.nonzero(np.diff(flat))[0] + 1, [flat.size]))
    out = []
    for value, length in zip(flat[starts[:-1]].tolist(), np.diff(starts).tolist()):
        for k in range(len(LENGTHS) - 1, -1, -1):
            while length >= LENGTHS[k]:
                out.append(letter_of(value + 5 * k))
                length -= LENGTHS[k]
    return "".join(out)


def find_walkable(sides: np.ndarray) -> np.ndarray:
    """Which cells of a continent can be walked.

    A cell counts when three of its four triangles can be climbed. One with two that touch counts as well, so narrow
    paths aren't lost, but only where that joins it to no neighbour you couldn't really step over to. (2 Jan 2027: the
    way up to a camp was lost. On 4,800 walks in Dun Morogh this came within 5% of walking the triangles themselves.)

    Args:
        sides: a bit for each triangle that can be climbed: 1 north, 2 east, 4 south, 8 west.

    Returns:
        a boolean for each cell.
    """
    count = np.unpackbits(sides[..., None], axis=-1).sum(-1, dtype=np.uint8)
    walk = count >= 3
    two = (count == 2) & (sides != 5) & (sides != 10)

    def lies(near):
        """Cells with a walkable neighbour that there's no way to step over to."""
        bad = np.zeros_like(near)
        for bit, back, axis, step in ((1, 4, 0, 1), (4, 1, 0, -1), (2, 8, 1, -1), (8, 2, 1, 1)):
            bad |= np.roll(near, step, axis) & ~((sides & bit > 0) & (np.roll(sides, step, axis) & back > 0))
        return bad

    walk = walk | two & ~lies(walk | two)
    place = (np.arange(sides.shape[0])[:, None] + 2 * np.arange(sides.shape[1])) % 5
    for turn in range(5):                       # never two neighbours in one turn, so each sees the last one's answer
        walk |= two & ~walk & (place == turn) & ~lies(walk)
    return walk


def read_tile(client, number: int):
    """Returns one tile's cells before its slopes are judged (0, 2 or 3), its climbable sides, its heights and holes."""
    heights, holes, water = read_ground(client.read_file(number))
    middle = (heights[:-1, :-1] + heights[1:, 1:]) / 2
    depth = water - middle
    four = lambda a: a.reshape(N, 2, N, 2).sum((1, 3))  # noqa: E731
    swim, sea, holed = four(depth > SWIM_DEPTH) >= 2, four(depth > SEA_DEPTH) >= 2, four(holes) >= 2
    climb = (slope_of(heights) <= STEEPEST) | swim[..., None]
    sides = (climb * np.array([1, 2, 4, 8], np.uint8)).sum(-1, dtype=np.uint8)
    sides[sea | holed] = 0
    return np.where(holed, 3, np.where(swim & ~sea, 2, 0)).astype(np.uint8), sides, heights, holes


def letters_of(number: int, count: int) -> str:
    """A whole number as count letters, 90 to the letter, biggest first."""
    return "".join(letter_of(number // 90 ** k % 90) for k in range(count - 1, -1, -1))


def join_caves(client, tiles: dict, heights: dict, holes: dict, open_: np.ndarray, country: np.ndarray, cache: Path):
    """Returns (caves, same): each cave's nodes, edges and mouths, and pairs of countries a cave joins.

    A piece of floor that no open ground leads to is left out: the far side of a shut door, or the top of a shelf.
    """
    ground, caves, same = Ground(heights, holes), [], []
    for spot in find_holed(client, tiles, holes):
        floor = find_floor(client, spot[0], cache)
        if floor is None or not len(floor[1]):
            continue
        places, nodes, edges, owner = floor
        places = place_model(spot, places)
        mouths = find_mouths(places, owner, ground, open_, CELL)
        if not mouths:
            continue
        graph = sparse.coo_matrix((np.ones(len(edges)), (edges[:, 0], edges[:, 1])), (len(nodes),) * 2)
        _, piece = csgraph.connected_components(graph, False)
        for p in sorted({int(piece[n]) for n in mouths}):
            mine = np.nonzero(piece == p)[0]
            number = {int(n): i for i, n in enumerate(mine, 1)}
            at = places[nodes[mine]]
            height, _ = ground.measure(at[:, 0], at[:, 1])
            doors = [(number[n], r, c) for n, (r, c) in sorted(mouths.items()) if n in number]
            lands = sorted({int(country[r, c]) for _, r, c in doors})
            same += [(lands[0], other) for other in lands[1:]]
            pairs = [(number[a], number[b]) for a, b in edges.tolist() if a in number]
            caves.append({"model": spot[0], "at": at, "deep": height - at[:, 2] > DEEP, "pairs": pairs,
                          "doors": doors, "land": lands[0]})
    return caves, same


def pack_cave(cave: dict, country: int) -> str:
    """One cave as a Lua table: origin, nodes, edges, doors, country, and the box round it."""
    low, high = cave["at"].min(0), cave["at"].max(0)
    beside = {}
    for a, b in cave["pairs"]:
        beside.setdefault(min(a, b), []).append(max(a, b))
    nodes, edges = [], []
    for i, (place, deep) in enumerate(zip(cave["at"], cave["deep"]), 1):
        x, y, z = np.round((place - low) * 4).astype(int).tolist()
        nodes.append(letters_of(x, 2) + letters_of(y, 2) + letters_of(min(z, 4049) * 2 + int(deep), 2))
        others = beside.get(i, [])[:89]
        edges.append(letter_of(len(others)) + "".join(letters_of(j, 3) for j in others))
    doors = "".join(letters_of(n, 3) + letters_of(r, 2) + letters_of(c, 2) for n, r, c in cave["doors"])
    numbers = ",".join(f"{v:.2f}" for v in (*low, high[0], high[1]))
    return f'{{ {{{numbers}}}, "{"".join(nodes)}", "{"".join(edges)}", "{doors}", {country} }}'


def build_continent(client, name: str, cache: Path) -> tuple[dict, int, list]:
    """Returns {tile number: (cells packed, countries)}, how many countries there are, and the caves packed."""
    tiles = {k: v[0] for k, v in list_tiles(client, name).items() if client.has_file(v[0])}
    world = np.zeros((64 * N, 64 * N), np.uint8)
    sides = np.zeros_like(world)
    heights, holes = {}, {}
    for (r, c), number in tiles.items():
        here = slice(r * N, (r + 1) * N), slice(c * N, (c + 1) * N)
        world[here], sides[here], heights[r, c], hole = read_tile(client, number)
        if hole.any():
            holes[r, c] = hole
    world[find_walkable(sides) & (world == 0)] = 1
    open_ = (world == 1) | (world == 2)
    country, count = ndimage.label(open_)
    caves, same = join_caves(client, list_tiles(client, name), heights, holes, open_, country, cache)
    a, b = np.array(same or [(0, 0)]).T
    joined = csgraph.connected_components(sparse.coo_matrix((np.ones(len(a)), (a, b)), (count + 1,) * 2), False)[1]
    joined[0] = -1
    renumber = np.unique(joined, return_inverse=True)[1]           # 0 stays the blocked cells
    country, count = renumber[country], int(renumber.max())
    sizes = np.bincount(country.ravel(), minlength=count + 1)
    keep = np.zeros(count + 1, np.int32)
    big = [i for i in np.argsort(-sizes) if i and sizes[i] >= LEAST_COUNTRY]
    keep[big] = np.arange(1, len(big) + 1)
    country = keep[country]
    packed = [pack_cave(cave, int(keep[renumber[cave["land"]]])) for cave in caves if keep[renumber[cave["land"]]]]
    world[(country == 0) & open_] = 0
    beside = ndimage.binary_dilation((world == 0) | (world == 3), np.ones((3, 3), bool))
    world[beside & (world == 1)] = 4
    out = {}
    for r, c in tiles:
        cells = world[r * N:(r + 1) * N, c * N:(c + 1) * N]
        if not cells.any():
            continue
        here = country[r * N:(r + 1) * N, c * N:(c + 1) * N]
        ids = [int(i) for i in np.unique(here) if i]
        which = None
        if len(ids) > 1:
            ids = sorted(ids, key=lambda i: -(here == i).sum())[:4]
            local = np.zeros_like(here, np.uint8)
            for n, i in enumerate(ids, 1):
                local[here == i] = n
            which = pack_cells(local)
        out[r * 64 + c] = (pack_cells(cells), ids, which)
    return out, len(big), packed


def write_land(client, out: Path) -> None:
    """Writes the addon's data file."""
    lines = [f"-- Where the ground can be walked, from WoW {client.version}'s own map files. Written by",
             "-- tools/terrain/build_land.py on this PC and read by Path.lua; not part of the public addon.",
             "WayfinderLand = { n = 128, lengths = { " + ", ".join(map(str, LENGTHS)) + " }, continents = {"]
    caves = {}
    for number, name in CONTINENTS.items():
        tiles, countries, packed = build_continent(client, name, out.parent / "floors")
        caves[number] = packed
        lines.append(f"[{number}] = {{")
        for tile, (cells, ids, which) in sorted(tiles.items()):
            extra = f', "{which}"' if which else ""
            lines.append(f'[{tile}] = {{ "{cells}", {{ {", ".join(map(str, ids))} }}{extra} }},')
        lines.append("},")
        print(f"{name}: {len(tiles)} tiles with ground, {countries} countries, {len(packed)} caves")
    lines.append("}, caves = {")
    for number, packed in caves.items():
        lines += [f"[{number}] = {{", *(f"{cave}," for cave in packed), "},"]
    lines.append("} }")
    out.write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")
    print(f"{out}: {out.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    ask = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ask.add_argument("out", type=Path)
    ask.add_argument("--client", default="G:/World of Warcraft")
    given = ask.parse_args()
    write_land(Client(given.client, "wowf"), given.out)
