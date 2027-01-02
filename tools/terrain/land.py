"""The shape of the ground, from the client's map tiles: heights, holes and water on a fine grid.

World x grows north and y grows west, in yards. A tile is 533 1/3 yards square, 16 by 16 chunks; a chunk carries 9 by 9
corner heights with 8 by 8 more at the middle of each square. Here each tile becomes 256 by 256 cells of 2.08 yards, row
0 in the north and column 0 in the west. Format: wowdev.wiki/ADT/v18.
"""
import struct

import numpy as np

TILE = 1600 / 3
CELLS = 256
CELL = TILE / CELLS
WDT = {"kalimdor": 782779, "azeroth": 775971}


def iter_chunks(b: bytes, at: int = 0, end: int | None = None):
    """Yields (name, body) for each chunk of a map file."""
    end = len(b) if end is None else end
    while at + 8 <= end:
        name, size = b[at:at + 4][::-1], struct.unpack("<I", b[at + 4:at + 8])[0]
        yield name, b[at + 8:at + 8 + size]
        at += 8 + size


def list_tiles(client, continent: str) -> dict:
    """Returns {(row, column): (ground file, objects file)} for a continent's tiles."""
    maid = next(body for name, body in iter_chunks(client.read_file(WDT[continent])) if name == b"MAID")
    ids = np.frombuffer(maid, "<u4").reshape(64, 64, 8)
    return {(r, c): (int(ids[r, c, 0]), int(ids[r, c, 1])) for r, c in zip(*np.nonzero(ids[:, :, 0]))}


def read_ground(b: bytes):
    """Returns a tile's ground.

    Args:
        b: the tile's root ADT file.

    Returns:
        heights, 257 by 257 corner heights in yards; holes, 256 by 256 booleans where there is no ground; water, 256 by
        256 surface heights, minus infinity where dry.
    """
    heights = np.full((CELLS + 1, CELLS + 1), -500.0, np.float32)
    holes = np.zeros((CELLS, CELLS), bool)
    water = np.full((CELLS, CELLS), -np.inf, np.float32)
    for name, body in iter_chunks(b):
        if name == b"MCNK":
            flags, cx, cy = struct.unpack("<3I", body[:12])
            base = struct.unpack("<f", body[0x70:0x74])[0]
            mcvt = next((d for n, d in iter_chunks(body, 128) if n == b"MCVT"), None)
            if mcvt is None:
                continue
            v = np.frombuffer(mcvt[:580], "<f4") + base
            rows = np.arange(9)[:, None] * 17
            outer = v[rows + np.arange(9)]
            inner = v[rows[:8] + 9 + np.arange(8)]
            h = np.empty((17, 17), np.float32)
            h[::2, ::2] = outer
            h[1::2, 1::2] = inner
            h[::2, 1::2] = (outer[:, 1:] + outer[:, :-1]) / 2
            h[1::2, ::2] = (outer[1:] + outer[:-1]) / 2
            heights[cy * 16:cy * 16 + 17, cx * 16:cx * 16 + 17] = h
            if flags & 0x10000:
                bits = np.unpackbits(np.frombuffer(body[0x14:0x1C], "u1"), bitorder="little").reshape(8, 8)
            else:
                low = struct.unpack("<H", body[0x3C:0x3E])[0]
                bits = np.array([[low >> (r * 4 + c) & 1 for c in range(4)] for r in range(4)]).repeat(2, 0).repeat(2, 1)
            holes[cy * 16:cy * 16 + 16, cx * 16:cx * 16 + 16] = bits.repeat(2, 0).repeat(2, 1).astype(bool)
        elif name == b"MH2O":
            _read_water(body, water)
    return heights, holes, water


def _read_water(b: bytes, water: np.ndarray) -> None:
    for i in range(256):
        place, layers, _ = struct.unpack("<3I", b[i * 12:i * 12 + 12])
        for k in range(layers if place else 0):
            _, form, low, high, x, y, w, h, bitmap, data = struct.unpack("<HHffBBBBII", b[place + 24 * k:place + 24 * k + 24])
            if form >= 42 or form == 2:
                x, y, w, h = (0, 0, 8, 8) if form == 2 else (x, y, w, h)
            n = w * h
            there = (np.unpackbits(np.frombuffer(b[bitmap:bitmap + (n + 7) // 8], "u1"), bitorder="little")[:n].reshape(h, w)
                     if bitmap else np.ones((h, w), "u1"))
            r, c = (i // 16) * 16 + y * 2, (i % 16) * 16 + x * 2
            spot = water[r:r + 2 * h, c:c + 2 * w]
            level = np.where(there.repeat(2, 0).repeat(2, 1) > 0, high if high > -1e5 else low, -np.inf)
            np.maximum(spot, level, out=spot)


def slope_of(heights: np.ndarray) -> np.ndarray:
    """Steepness, as rise over run, of the four triangles the game draws each square of ground with.

    Args:
        heights: a tile's 257 by 257 heights, as read_ground gives them: corners on even places, middles on odd ones.

    Returns:
        128 by 128 by 4: each square's north, east, south and west triangle, which meet at its middle.
    """
    corner, middle = heights[::2, ::2], heights[1::2, 1::2]
    nw, ne, sw, se = corner[:-1, :-1], corner[:-1, 1:], corner[1:, :-1], corner[1:, 1:]
    square = 2 * CELL
    return np.stack([np.hypot((b - a) / square, (middle - (a + b) / 2) / (square / 2))
                     for a, b in ((nw, ne), (ne, se), (sw, se), (nw, sw))], -1)
