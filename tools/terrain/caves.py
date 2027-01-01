"""The floors under the ground: caves, mines, dens and cities, as nodes you can walk between, with their real heights.

A model that needs a hole in the ground (a WMO overlapping one) gets its floor worked out the way Recast does it
(Mononen, github.com/recastnavigation): its solid triangles become columns of small blocks; a floor is a block with a
gentle slope and room to stand above it; neighbouring floors join when the step between them is small. Nodes are then
spread about SPACING yards apart, away from the walls first, and joined where their patches of floor touch.

What it can't see: loose objects inside (crates, carts, pillars that are doodads), doors that are shut, and water.
"""
import pickle
import struct
import zlib
from pathlib import Path

import numpy as np
from scipy import ndimage, sparse
from scipy.sparse import csgraph

from land import CELL, CELLS, TILE, iter_chunks

FLOOR_CELL = 0.75      # yards across a column
BLOCK = 0.5            # yards up a block
HEADROOM = 2.0         # yards of room to stand
STEP = 1.0             # the highest step between two columns, in yards
FLATTEST = np.cos(np.radians(50))
SPACING = 6.0          # yards between nodes
LEAST_FLOOR = 60       # columns; less is a shelf or a table top
MIDDLE = 32 * TILE
DEEP = 4.0             # yards under the ground before a place counts as underground


def read_solid(client, number: int) -> np.ndarray:
    """Returns a model's solid triangles, (n, 3, 3), in its own yards."""
    groups, count = [], 0
    for name, body in iter_chunks(client.read_file(number)):
        if name == b"GFID":
            groups = np.frombuffer(body, "<u4").tolist()
        elif name == b"MOHD":
            count = struct.unpack("<I", body[4:8])[0]
    out = []
    for group in groups[:count]:
        if not group or not client.has_file(group):
            continue
        body = next((d for n, d in iter_chunks(client.read_file(group)) if n == b"MOGP"), None)
        if body is None:
            continue
        places = corners = flags = None
        for name, d in iter_chunks(body, 68):
            if name == b"MOVT":
                places = np.frombuffer(d, "<f4").reshape(-1, 3)
            elif name in (b"MOVI", b"MOVX"):
                corners = np.frombuffer(d, "<u2" if name == b"MOVI" else "<u4").reshape(-1, 3)
            elif name == b"MOPY":
                flags = np.frombuffer(d, "u1").reshape(-1, 2)[:, 0].astype(int)
            elif name == b"MPY2":
                flags = np.frombuffer(d, "<u2").reshape(-1, 2)[:, 0].astype(int)
        if places is None or corners is None:
            continue
        if flags is not None and len(flags) == len(corners):
            corners = corners[(flags & 0x08 > 0) | (flags & 0x24 == 0x20)]   # collides, or drawn and not a detail
        out.append(places[corners])
    return np.concatenate(out) if out else np.zeros((0, 3, 3), np.float32)


def fill_blocks(solid: np.ndarray):
    """Returns (corner, blocks, gentle): the blocks the triangles pass through, and whether you can stand on each."""
    low = solid.min((0, 1)) - 1
    normal = np.cross(solid[:, 1] - solid[:, 0], solid[:, 2] - solid[:, 0])
    size = np.linalg.norm(normal, axis=1)
    solid, normal, size = solid[size > 1e-6], normal[size > 1e-6], size[size > 1e-6]
    gentle = normal[:, 2] / size >= FLATTEST   # facing up: the underside of a ceiling isn't a floor
    edge = np.linalg.norm(solid - np.roll(solid, 1, 1), axis=2).max(1)
    parts = np.ceil(edge / 0.35).astype(int).clip(1, 4000)
    scale = np.array([FLOOR_CELL, FLOOR_CELL, BLOCK])
    found = []
    for n in np.unique(parts):
        i, j = np.nonzero(np.add.outer(np.arange(n + 1), np.arange(n + 1)) <= n)
        these = np.nonzero(parts == n)[0]
        for some in np.array_split(these, max(1, len(these) * len(i) // 2_000_000)):
            a, b, c = solid[some, 0, None], solid[some, 1, None], solid[some, 2, None]
            p = a + (b - a) * (i / n)[:, None] + (c - a) * (j / n)[:, None]
            q = np.floor((p - low) / scale).astype(np.int32)
            q = q.astype(np.int64)
            key = ((q[..., 0] << 32 | q[..., 1] << 16 | q[..., 2]) << 1 | gentle[some, None]).ravel()
            found.append(np.unique(key))
    key = np.unique(np.concatenate(found))
    blocks = np.stack([key >> 33, key >> 17 & 0xFFFF, key >> 1 & 0xFFFF, key & 1], 1)
    same = np.r_[False, (blocks[1:, :3] == blocks[:-1, :3]).all(1)]   # the gentle one of a pair sorts last
    last = np.r_[~same[1:], True]
    return low, blocks[last, :3], blocks[last, 3].astype(bool)


def make_floor(solid: np.ndarray):
    """Returns (places, graph): each standing column's place, (n, 3), and the sparse yards between neighbours."""
    low, b, gentle = fill_blocks(solid)
    wide, deep = b[:, 0].max() + 2, b[:, 1].max() + 2
    column = b[:, 0].astype(np.int64) * deep + b[:, 1]
    above = np.r_[np.where(column[1:] == column[:-1], b[1:, 2] - b[:-1, 2], 9999), 9999]
    stand = gentle & (above > HEADROOM / BLOCK)
    f, column, room = b[stand], column[stand], above[stand]
    order = np.r_[0, np.cumsum(column[1:] != column[:-1])] if len(f) else np.zeros(0, int)
    level = np.arange(len(f)) - np.r_[0, np.nonzero(np.diff(order))[0] + 1][order] if len(f) else order
    table = np.full((wide + 1, deep + 1, (level.max() if len(f) else 0) + 1), -1, np.int32)
    table[f[:, 0], f[:, 1], level] = np.arange(len(f))
    links = {}
    for d in ((1, 0), (0, 1), (-1, 0), (0, -1)):
        beside = table[f[:, 0] + d[0], f[:, 1] + d[1]]
        rise = np.where(beside >= 0, np.abs(f[beside, 2] - f[:, 2:3]), 9999)
        pick = rise.argmin(1)
        best = rise[np.arange(len(f)), pick]
        other = beside[np.arange(len(f)), pick]
        ceiling = np.minimum(f[:, 2] + room, f[other, 2] + room[other]) - np.maximum(f[:, 2], f[other, 2])
        links[d] = np.where((best <= STEP / BLOCK) & (ceiling > HEADROOM / BLOCK), other, -1)
    places = low + (f + [0.5, 0.5, 1]) * [FLOOR_CELL, FLOOR_CELL, BLOCK]
    i = np.concatenate([np.nonzero(v >= 0)[0] for v in links.values()] or [[]])
    j = np.concatenate([v[v >= 0] for v in links.values()] or [[]])
    for a in ((1, 0), (-1, 0)):
        for c in ((0, 1), (0, -1)):   # a corner, only where both ways round it are open
            one, two = links[a], links[c]
            x = np.where(one >= 0, links[c][one], -1)
            y = np.where(two >= 0, links[a][two], -2)
            good = np.nonzero((x == y) & (x >= 0))[0]
            i, j = np.r_[i, good], np.r_[j, x[good]]
    i, j = i.astype(int), j.astype(int)
    walls = np.min([v for v in links.values()], axis=0) < 0
    graph = sparse.csr_matrix((np.linalg.norm(places[i] - places[j], axis=1), (i, j)), (len(f), len(f)))
    graph = graph.maximum(graph.T)
    return places, graph, walls


def spread_nodes(places, graph, walls):
    """Returns (nodes, edges, owner): the columns chosen as nodes, pairs of nodes, and each column's node."""
    count, piece = csgraph.connected_components(graph, False)
    sizes = np.bincount(piece, minlength=count)
    keep = np.nonzero(sizes[piece] >= LEAST_FLOOR)[0]
    places, graph, walls = places[keep], graph[keep][:, keep], walls[keep]
    if not len(keep):
        return places, np.zeros(0, int), np.zeros((0, 2), int), np.zeros(0, int)
    apart = csgraph.dijkstra(graph, False, np.nonzero(walls)[0], min_only=True, limit=6) if walls.any() else np.full(len(places), 9.)
    apart = np.minimum(np.where(np.isfinite(apart), apart, 6), 4)
    a = graph.tocoo()
    close = np.maximum(0, 2 - np.minimum(apart[a.row], apart[a.col]))
    weighed = sparse.csr_matrix((a.data * (1 + 0.4 * close), (a.row, a.col)), graph.shape)
    free, nodes = np.ones(len(places), bool), []
    begins, beside, spots = graph.indptr.tolist(), graph.indices.tolist(), places.tolist()
    for i in np.lexsort((places[:, 0], places[:, 1], -np.round(apart))):
        if free[i]:
            nodes.append(i)
            x, y, z = spots[i]
            seen, edge = {i}, [i]
            while edge:   # the floor within SPACING yards that you can walk to
                k = edge.pop()
                for m in beside[begins[k]:begins[k + 1]]:
                    if m not in seen and (spots[m][0] - x) ** 2 + (spots[m][1] - y) ** 2 + (spots[m][2] - z) ** 2 <= SPACING ** 2:
                        seen.add(m)
                        edge.append(m)
            free[list(seen)] = False
    nodes = np.array(nodes)
    _, _, source = csgraph.dijkstra(weighed, False, nodes, min_only=True, return_predecessors=True)
    number = np.full(len(places), -1)
    number[nodes] = np.arange(len(nodes))
    owner = number[source]
    pair = np.sort(np.c_[owner[a.row], owner[a.col]], 1)
    edges = np.unique(pair[pair[:, 0] != pair[:, 1]], axis=0)
    return places, nodes, edges, owner


def find_floor(client, number: int, cache: Path):
    """Returns (places, nodes, edges, owner) for a model, kept in the cache folder between runs."""
    kept = cache / f"{number}.floor"
    if kept.exists():
        return pickle.loads(zlib.decompress(kept.read_bytes()))
    solid = read_solid(client, number)
    floor = spread_nodes(*make_floor(solid)) if len(solid) else None
    cache.mkdir(parents=True, exist_ok=True)
    kept.write_bytes(zlib.compress(pickle.dumps(floor), 3))
    return floor


def place_model(spot: tuple, places: np.ndarray) -> np.ndarray:
    """Moves a model's places to the world: x north, y west, z up."""
    x, up, y, tilt, turn, roll = spot[2:8]
    scale = spot[17] / 1024 if spot[14] & 4 and len(spot) > 17 and spot[17] else 1.0
    a, b, c = np.radians([roll, tilt, turn + 180])
    rx = np.array([[1, 0, 0], [0, np.cos(a), -np.sin(a)], [0, np.sin(a), np.cos(a)]])
    ry = np.array([[np.cos(b), 0, np.sin(b)], [0, 1, 0], [-np.sin(b), 0, np.cos(b)]])
    rz = np.array([[np.cos(c), -np.sin(c), 0], [np.sin(c), np.cos(c), 0], [0, 0, 1]])
    return places * scale @ (rz @ ry @ rx).T + [MIDDLE - y, MIDDLE - x, up]


def find_holed(client, tiles: dict, holes: dict) -> list:
    """Returns the placed models that overlap a hole in the ground, as the client's own placement entries."""
    placed = {}
    for _, objects in tiles.values():
        if objects and client.has_file(objects):
            for name, body in iter_chunks(client.read_file(objects)):
                if name == b"MODF":
                    for i in range(0, len(body) - 63, 64):
                        entry = struct.unpack("<II12f4H", body[i:i + 64])
                        placed[entry[1]] = entry
    out = []
    for e in placed.values():
        west, east, north, south = e[8] / CELL, e[11] / CELL + 1, e[10] / CELL, e[13] / CELL + 1
        for (r, c), hole in holes.items():
            a = slice(max(0, int(north) - r * CELLS), max(0, int(south) + 1 - r * CELLS))
            b = slice(max(0, int(west) - c * CELLS), max(0, int(east) + 1 - c * CELLS))
            if hole[a, b].any():
                out.append(e)
                break
    return out


class Ground:
    """The ground's height and holes at any world place."""

    def __init__(self, heights: dict, holes: dict):
        self.heights, self.holes = heights, holes

    def measure(self, x: np.ndarray, y: np.ndarray):
        """Returns (height, solid) at world places; height is minus infinity off the map."""
        row, col = (MIDDLE - x) / CELL, (MIDDLE - y) / CELL
        tile = np.floor(row / CELLS).astype(int) * 64 + np.floor(col / CELLS).astype(int)
        height, solid = np.full(len(x), -np.inf), np.zeros(len(x), bool)
        for t in np.unique(tile):
            key = (int(t) // 64, int(t) % 64)
            if key not in self.heights:
                continue
            at = tile == t
            r, c = row[at] - key[0] * CELLS, col[at] - key[1] * CELLS
            i, j = r.astype(int).clip(0, CELLS - 1), c.astype(int).clip(0, CELLS - 1)
            u, v, h = r - i, c - j, self.heights[key]
            height[at] = ((h[i, j] * (1 - v) + h[i, j + 1] * v) * (1 - u) + (h[i + 1, j] * (1 - v) + h[i + 1, j + 1] * v) * u)
            solid[at] = ~self.holes[key][i, j] if key in self.holes else True
        return height, solid


def find_mouths(places, owner, ground: Ground, open_cells: np.ndarray, cell: float) -> dict:
    """Returns {node: (row, column)}: nodes whose floor meets open ground, and the grid cell it meets."""
    best = {}
    for off in ((0, 0), (2, 0), (-2, 0), (0, 2), (0, -2)):
        x, y = places[:, 0] + off[0], places[:, 1] + off[1]
        height, solid = ground.measure(x, y)
        gap = np.abs(places[:, 2] - height)
        row, col = np.floor((MIDDLE - x) / cell).astype(int), np.floor((MIDDLE - y) / cell).astype(int)
        inside = (row >= 0) & (col >= 0) & (row < open_cells.shape[0]) & (col < open_cells.shape[1])
        good = np.nonzero(solid & (gap < 1.5) & inside)[0]
        good = good[open_cells[row[good], col[good]]]
        for i in good:
            score = gap[i] + abs(off[0]) + abs(off[1])
            if owner[i] not in best or score < best[owner[i]][0]:
                best[int(owner[i])] = (score, int(row[i]), int(col[i]))
    return {n: (r, c) for n, (_, r, c) in best.items()}
