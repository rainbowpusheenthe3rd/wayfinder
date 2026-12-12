r"""Draw tusk.tga: the orc's guide, a boar tusk that turns to point the way (12 Dec 2026).

It replaces the first bone, whose shaft and round knuckles read as something else in game. A tusk tapers to a tip,
so it points by its own shape: a curved ivory crescent, wide at the bottom where a red leather wrap binds it, sharp
at the top, which is the end that points (up, as the arrow's). Drawn at four times the size and shrunk, so the edges
are smooth. 128 x 128, 32-bit with alpha.

  uv run --no-project --with pillow python tools/tusk_texture.py
"""
import math
from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[1] / "tusk.tga"
S = 128
K = 4                                  # supersampling
IVORY = (238, 228, 200, 255)
SHADE = (196, 178, 140, 255)
RIM = (40, 30, 22, 255)
WRAP = (150, 40, 28, 255)
WRAP_D = (95, 24, 16, 255)


def outline(n=80):
    """The tusk's outline: a crescent from a wide base to a point, curving a little to the left as it rises.

    Args:
        n: points along each side.

    Returns:
        A list of (x, y) points at the supersampled size, clockwise.
    """
    c = S * K / 2
    base, tip = 110 * K, 14 * K
    left, right = [], []
    for i in range(n + 1):
        t = i / n                                         # 0 at the base, 1 at the tip
        y = base + (tip - base) * t
        bend = -30 * K * math.sin(t * math.pi / 2) ** 1.4  # the curve
        half = 23 * K * (1 - t) ** 0.75                   # wide base, tapering to the point
        left.append((c + bend - half, y))
        right.append((c + bend + half * 0.85, y))
    return left + right[::-1]


def grown(pts, g):
    """The outline pushed out from its own centre by g pixels, for the dark rim drawn underneath."""
    cx = sum(p[0] for p in pts) / len(pts)
    cy = sum(p[1] for p in pts) / len(pts)
    out = []
    for x, y in pts:
        dx, dy = x - cx, y - cy
        r = math.hypot(dx, dy) or 1
        out.append((x + dx / r * g, y + dy / r * g))
    return out


def main():
    big = Image.new("RGBA", (S * K, S * K), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    pts = outline()
    d.polygon(grown(pts, 3 * K), fill=RIM)
    d.polygon(pts, fill=IVORY)
    c = S * K / 2
    for i in range(60):                                   # a shaded inner edge along the curve's inside
        t = i / 60
        y = 110 * K + (14 * K - 110 * K) * t
        bend = -30 * K * math.sin(t * math.pi / 2) ** 1.4
        half = 23 * K * (1 - t) ** 0.75
        d.ellipse((c + bend - half + 1 * K, y - 1.5 * K, c + bend - half + 5 * K, y + 1.5 * K), fill=SHADE)
    for k, y in enumerate((92 * K, 100 * K)):              # the leather wrap round the base
        d.rounded_rectangle((c - 21 * K, y, c + 18 * K, y + 6 * K), radius=2 * K, fill=WRAP if k == 0 else WRAP_D,
                            outline=RIM, width=1 * K)
    img = big.resize((S, S), Image.LANCZOS)
    img.save(OUT)
    print(OUT)


if __name__ == "__main__":
    main()
