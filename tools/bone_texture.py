r"""Draw bone.tga: the orc's folded-away guide, a bone that turns to point the way (12 Dec 2026).

A bone stands upright, bone-white with a dark rim, and a red war-paint chevron on its upper half marks the end that
points. Drawn at four times the size and shrunk, so the edges are smooth. 128 x 128, 32-bit with alpha.

  uv run --no-project --with pillow python tools/bone_texture.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[1] / "bone.tga"
S = 128
K = 4                                  # supersampling
BONE = (236, 226, 200, 255)
RIM = (40, 30, 22, 255)
PAINT = (178, 34, 26, 235)


def draw(d, grow, fill):
    """Draws the bone's outline grown by `grow` pixels (at the supersampled size) in one colour.

    Args:
        d: the ImageDraw to draw on.
        grow: how far past the bone's own edge to draw (the rim is the bone drawn larger, underneath).
        fill: an RGBA colour.
    """
    c = S * K / 2
    shaft_w, top, bottom, knob = 13 * K, 24 * K, 104 * K, 13 * K
    d.rounded_rectangle((c - shaft_w / 2 - grow, top - grow, c + shaft_w / 2 + grow, bottom + grow),
                        radius=6 * K, fill=fill)
    for y in (top, bottom):                                   # two knuckles at each end
        for dx in (-9 * K, 9 * K):
            d.ellipse((c + dx - knob - grow, y - knob - grow, c + dx + knob + grow, y + knob + grow), fill=fill)


def main():
    big = Image.new("RGBA", (S * K, S * K), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    draw(d, 3 * K, RIM)
    draw(d, 0, BONE)
    c = S * K / 2
    for y0 in (40 * K, 52 * K):                               # the war-paint chevron, pointing up the bone
        d.line([(c - 6 * K, y0 + 6 * K), (c, y0), (c + 6 * K, y0 + 6 * K)], fill=PAINT, width=3 * K, joint="curve")
    img = big.resize((S, S), Image.LANCZOS)
    img.save(OUT)
    print(OUT)


if __name__ == "__main__":
    main()
