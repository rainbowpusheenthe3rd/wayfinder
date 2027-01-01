"""Reads files by number out of an installed World of Warcraft client (its CASC store). Read only, standard library.

The store: .build.info names the build; the build's config names two tables, `encoding` (content key to stored key)
and `root` (file number to content key); the .idx files say where each stored key sits in the data.NNN archives; and
each stored file is a BLTE container of zlib or plain pieces. Format notes: wowdev.wiki/CASC and wowdev.wiki/TACT.
"""
import struct
import zlib
from pathlib import Path

LOCALE_EN = 0x2 | 0x200          # enUS, enGB
LOW_VIOLENCE = 0x80
NO_NAMES = 0x10000000


def unpack_blte(blob: bytes) -> bytes:
    """Returns the plain contents of a BLTE container; encrypted pieces come back as zeros."""
    if blob[:4] != b"BLTE":
        raise ValueError("not a BLTE container")
    head = struct.unpack(">I", blob[4:8])[0]
    if head == 0:
        pieces, at = [(len(blob) - 8, None)], 8
    else:
        count = int.from_bytes(blob[9:12], "big")
        pieces = [struct.unpack(">II", blob[12 + 24 * i:20 + 24 * i]) for i in range(count)]
        at = head
    out = []
    for size, plain in pieces:
        mode, body = blob[at:at + 1], blob[at + 1:at + size]
        at += size
        if mode == b"N":
            out.append(body)
        elif mode == b"Z":
            out.append(zlib.decompress(body))
        elif mode == b"F":
            out.append(unpack_blte(body))
        else:
            out.append(b"\0" * (plain or 0))
    return b"".join(out)


class Client:
    """One installed client, opened for reading.

    Args:
        folder: the World of Warcraft folder, holding .build.info and Data.
        product: the product code in .build.info, such as "wowf" for Forever.
    """

    def __init__(self, folder: str, product: str):
        self.data = Path(folder) / "Data"
        rows = [line.split("|") for line in (Path(folder) / ".build.info").read_text().splitlines() if line]
        names = [c.split("!")[0] for c in rows[0]]
        info = next(r for r in (dict(zip(names, row)) for row in rows[1:]) if r["Product"] == product)
        self.version = info["Version"]
        key = info["Build Key"]
        text = (self.data / "config" / key[:2] / key[2:4] / key).read_text()
        config = {k.strip(): v.split() for k, _, v in (line.partition("=") for line in text.splitlines()) if v}
        self._index = self._read_index()
        self._encoding = self._read_encoding(self._stored(bytes.fromhex(config["encoding"][1])))
        self._root = self._read_root(self._by_content(bytes.fromhex(config["root"][0])))

    def _read_index(self) -> dict:
        newest = {}
        for f in (self.data / "data").glob("*.idx"):
            bucket = f.name[:2]
            if bucket not in newest or f.name > newest[bucket].name:
                newest[bucket] = f
        index = {}
        for f in newest.values():
            b = f.read_bytes()
            size = struct.unpack("<I", b[32:36])[0]
            for at in range(40, 40 + size - 17, 18):
                index.setdefault(b[at:at + 9], (int.from_bytes(b[at + 9:at + 14], "big"),
                                                int.from_bytes(b[at + 14:at + 18], "little")))
        return index

    def _stored(self, key: bytes) -> bytes:
        place, size = self._index[key[:9]]
        with open(self.data / "data" / f"data.{place >> 30:03d}", "rb") as f:
            f.seek((place & 0x3FFFFFFF) + 30)
            return unpack_blte(f.read(size - 30))

    @staticmethod
    def _read_encoding(b: bytes) -> dict:
        page = struct.unpack(">H", b[5:7])[0] * 1024
        pages = struct.unpack(">I", b[9:13])[0]
        start = 22 + struct.unpack(">I", b[18:22])[0] + pages * 32
        table = {}
        for p in range(pages):
            at = start + p * page
            end = at + page
            while at + 22 < end and b[at]:
                n = b[at]
                table[b[at + 6:at + 22]] = b[at + 22:at + 38]
                at += 22 + 16 * n
        return table

    def _by_content(self, key: bytes) -> bytes:
        return self._stored(self._encoding[key])

    @staticmethod
    def _read_root(b: bytes) -> dict:
        magic, a, version = struct.unpack("<4sII", b[:12])
        if magic != b"TSFM":
            raise ValueError("unknown root table")
        at, version = (a, version) if a < 100 else (12, 0)
        table = {}
        while at + 12 <= len(b):
            if version >= 2:
                count, locale, f1, f2, f3 = struct.unpack("<IIIIB", b[at:at + 17])
                flags = f1 | f2 | (f3 << 17)
                at += 17
            else:
                count, flags, locale = struct.unpack("<III", b[at:at + 12])
                at += 12
            deltas = struct.unpack(f"<{count}i", b[at:at + 4 * count])
            at += 4 * count
            if locale & LOCALE_EN and not flags & LOW_VIOLENCE:
                n = -1
                for i, d in enumerate(deltas):
                    n += d + 1
                    table.setdefault(n, b[at + 16 * i:at + 16 * i + 16])
            at += 16 * count
            if not flags & NO_NAMES:
                at += 8 * count
        return table

    def has_file(self, number: int) -> bool:
        """Whether the build lists this file and this PC holds it."""
        stored = self._encoding.get(self._root.get(number, b""))
        return stored is not None and stored[:9] in self._index

    def read_file(self, number: int) -> bytes:
        """Returns a file's contents by its number (FileDataID)."""
        return self._by_content(self._root[number])
