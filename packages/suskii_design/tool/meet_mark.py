"""Suskii Meet mark: a heart outline holding two people, in the Suskii gradient.

Transparent background; drawn at 4x and downsampled for clean edges.
Usage: python meet_icon.py OUT.png [size]
"""
import math
import sys

from PIL import Image, ImageChops, ImageDraw

out = sys.argv[1]
size = int(sys.argv[2]) if len(sys.argv) > 2 else 512
S = size * 4


def heart_points(cx, cy, scale, n=720):
    pts = []
    for i in range(n):
        t = 2 * math.pi * i / n
        x = 16 * math.sin(t) ** 3
        y = 13 * math.cos(t) - 5 * math.cos(2 * t) - 2 * math.cos(3 * t) - math.cos(4 * t)
        pts.append((cx + x * scale, cy - y * scale))
    return pts


cx, cy = S / 2, S * 0.47
scale = S * 0.0275

# Heart outline mask.
outline = Image.new("L", (S, S), 0)
ImageDraw.Draw(outline).polygon(heart_points(cx, cy, scale), fill=255)
hole = Image.new("L", (S, S), 0)
ImageDraw.Draw(hole).polygon(heart_points(cx, cy + S * 0.012, scale * 0.82), fill=255)
outline = ImageChops.subtract(outline, hole)

# Two people: heads and shoulders, the right one slightly larger and overlapping.
people = Image.new("L", (S, S), 0)
pd = ImageDraw.Draw(people)


def person(x, y, r):
    pd.ellipse([x - r, y - r, x + r, y + r], fill=255)
    bw, bh = r * 2.0, r * 1.7
    top = y + r * 1.25
    pd.chord([x - bw, top, x + bw, top + bh * 2], 180, 360, fill=255)


gap = int(S * 0.012)
person(cx - S * 0.085, cy + S * 0.0, S * 0.06)
# Cut a gap around the right person so the two read as separate.
cut = Image.new("L", (S, S), 0)
cd = ImageDraw.Draw(cut)
rx, ry, rr = cx + S * 0.07, cy - S * 0.025, S * 0.068
cd.ellipse([rx - rr - gap, ry - rr - gap, rx + rr + gap, ry + rr + gap], fill=255)
bw, bh = rr * 2.0, rr * 1.7
top = ry + rr * 1.25
cd.chord([rx - bw - gap, top - gap, rx + bw + gap, top + bh * 2 + gap], 180, 360, fill=255)
people = ImageChops.subtract(people, cut)
pd = ImageDraw.Draw(people)
person(rx, ry, rr)

# Both figures stand on one flat baseline.
base = Image.new("L", (S, S), 0)
ImageDraw.Draw(base).rectangle([0, 0, S, cy + S * 0.15], fill=255)
people = ImageChops.multiply(people, base)

shape = ImageChops.lighter(outline, people)

# The signature gradient (SColors.gradient): amber at the top to red at the point.
def gradient3(w, h, stops):
    g = Image.new("RGBA", (w, h))
    d = ImageDraw.Draw(g)
    for y in range(h):
        f = y / (h - 1) * (len(stops) - 1)
        i = min(int(f), len(stops) - 2)
        t = f - i
        a, b = stops[i], stops[i + 1]
        d.line([(0, y), (w, y)], fill=tuple(int(a[k] + (b[k] - a[k]) * t) for k in range(3)) + (255,))
    return g


fill = gradient3(S, S, [(0xFF, 0xB5, 0x24), (0xFF, 0x7F, 0x1F), (0xFF, 0x4D, 0x2E)])
mark = Image.new("RGBA", (S, S), (0, 0, 0, 0))
mark.paste(fill, (0, 0), shape)

img = mark.resize((size, size), Image.LANCZOS)
img.save(out, optimize=True)
print(out, img.size)
