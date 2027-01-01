"""Writes Land.lua: where the ground can be walked on both old continents, for Wayfinder's path search (Path.lua).

Each tile becomes 128 by 128 cells of 4.17 yards:
  0 blocked: too steep to climb, open sea, or a shelf cut off from the country round it;
  1 open;  2 water to swim;  3 a cave mouth, where the ground has a hole;  4 open, beside something blocked.
Cells you can walk between share a country number, so the addon knows at once when there's no way on foot.

What it can't see: buildings, walls, bridges, trees and fences, which are models and not ground.

  uv run --no-project --with numpy --with scipy python tools/terrain/build_land.py OUT [--client DIR]
"""
import argparse
import sys
from pathlib import Path

import numpy as np
from scipy import ndimage

sys.path.insert(0, str(Path(__file__).parent))
from casc import Client  # noqa: E402
from land import iter_chunks, list_tiles, read_ground, slope_of  # noqa: E402,F401

STEEPEST = np.tan(np.radians(50))   # the steepest slope a character walks up
SEA_DEPTH = 50                      # yards of water past which it's open sea
SWIM_DEPTH = 1.5
LEAST_COUNTRY = 6000                # cells; a smaller piece is a ledge or a mountain top
CONTINENTS = {1: "kalimdor", 0: "azeroth"}
N = 128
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


def read_tile(client, number: int) -> np.ndarray:
    """Returns one tile's cells before its neighbours are considered: 0, 1, 2 or 3."""
    heights, holes, water = read_ground(client.read_file(number))
    middle = (heights[:-1, :-1] + heights[1:, 1:]) / 2
    depth = water - middle
    fine_ok = (slope_of(heights) <= STEEPEST) & ~holes | (depth > SWIM_DEPTH)
    four = lambda a: a.reshape(N, 2, N, 2).sum((1, 3))  # noqa: E731
    cells = (four(fine_ok) >= 3).astype(np.uint8)
    cells[(four(depth > SWIM_DEPTH) >= 2) & (cells > 0)] = 2
    cells[four(depth > SEA_DEPTH) >= 2] = 0
    cells[four(holes) >= 2] = 3
    return cells


def build_continent(client, name: str) -> tuple[dict, int]:
    """Returns {tile number: (cells packed, countries)} and how many countries there are."""
    tiles = {k: v[0] for k, v in list_tiles(client, name).items() if client.has_file(v[0])}
    world = np.zeros((64 * N, 64 * N), np.uint8)
    for (r, c), number in tiles.items():
        world[r * N:(r + 1) * N, c * N:(c + 1) * N] = read_tile(client, number)
    open_ = (world == 1) | (world == 2)
    country, count = ndimage.label(open_)
    sizes = np.bincount(country.ravel(), minlength=count + 1)
    keep = np.zeros(count + 1, np.int32)
    big = [i for i in np.argsort(-sizes) if i and sizes[i] >= LEAST_COUNTRY]
    keep[big] = np.arange(1, len(big) + 1)
    country = keep[country]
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
    return out, len(big)


def write_land(client, out: Path) -> None:
    """Writes the addon's data file."""
    lines = [f"-- Where the ground can be walked, from WoW {client.version}'s own map files. Written by",
             "-- tools/terrain/build_land.py on this PC and read by Path.lua; not part of the public addon.",
             "WayfinderLand = { n = 128, lengths = { " + ", ".join(map(str, LENGTHS)) + " }, continents = {"]
    for number, name in CONTINENTS.items():
        tiles, countries = build_continent(client, name)
        lines.append(f"[{number}] = {{")
        for tile, (cells, ids, which) in sorted(tiles.items()):
            extra = f', "{which}"' if which else ""
            lines.append(f'[{tile}] = {{ "{cells}", {{ {", ".join(map(str, ids))} }}{extra} }},')
        lines.append("},")
        print(f"{name}: {len(tiles)} tiles with ground, {countries} countries")
    lines.append("} }")
    out.write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")
    print(f"{out}: {out.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    ask = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ask.add_argument("out", type=Path)
    ask.add_argument("--client", default="G:/World of Warcraft")
    given = ask.parse_args()
    write_land(Client(given.client, "wowf"), given.out)
