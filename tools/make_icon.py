"""Draws the Macro Polo app icon: the compass crosshair from the website's icon, with a dumbbell in place of the fork.

Run: py tools/make_icon.py  (writes App/Assets.xcassets/AppIcon.appiconset/icon-1024.png)
"""
import math
from pathlib import Path

from PIL import Image, ImageDraw

SIZE, SS = 1024, 4                      # draw 4x larger, then shrink, for smooth edges
S = SIZE * SS
NAVY, WHITE, PINK, RING = (11, 31, 75), (255, 255, 255), (230, 32, 110), (120, 140, 190)
OUT = Path(__file__).resolve().parent.parent / "App/Assets.xcassets/AppIcon.appiconset/icon-1024.png"

img = Image.new("RGB", (S, S), NAVY)
d = ImageDraw.Draw(img)
c = S / 2
u = S / 180                             # the website icon is 180 px; keep its proportions

# Outer ring and the four compass ticks.
r, w = 62 * u, 7 * u
d.ellipse([c - r, c - r, c + r, c + r], outline=WHITE, width=round(w))
for a in range(4):
    ang = a * math.pi / 2
    x0, y0 = c + math.cos(ang) * (r - 2 * u), c + math.sin(ang) * (r - 2 * u)
    x1, y1 = c + math.cos(ang) * (r + 18 * u), c + math.sin(ang) * (r + 18 * u)
    d.line([x0, y0, x1, y1], fill=WHITE, width=round(w))
# Faint inner ring.
ri = 46 * u
d.ellipse([c - ri, c - ri, c + ri, c + ri], outline=RING, width=round(2.2 * u))


def rot(points, ang):
    ca, sa = math.cos(ang), math.sin(ang)
    return [(c + x * ca - y * sa, c + x * sa + y * ca) for x, y in points]


def rect(x0, y0, x1, y1, ang, rad):
    """A rounded rectangle centred on the icon, turned by ang."""
    pts = []
    for cx, cy, a0 in [(x1 - rad, y0 + rad, -90), (x1 - rad, y1 - rad, 0), (x0 + rad, y1 - rad, 90), (x0 + rad, y0 + rad, 180)]:
        for k in range(10):
            t = math.radians(a0 + k * 9)
            pts.append((cx + rad * math.cos(t), cy + rad * math.sin(t)))
    d.polygon(rot(pts, ang), fill=PINK)


# Dumbbell on the diagonal, bottom-left to top-right.
ang = -math.pi / 4
rect(-33 * u, -3 * u, 33 * u, 3 * u, ang, 2 * u)          # bar
for s in (-1, 1):
    rect(s * 24 * u - 4.5 * u, -15 * u, s * 24 * u + 4.5 * u, 15 * u, ang, 3 * u)   # big plates
    rect(s * 33 * u - 3.5 * u, -9.5 * u, s * 33 * u + 3.5 * u, 9.5 * u, ang, 2.5 * u)  # small plates

OUT.parent.mkdir(parents=True, exist_ok=True)
img.resize((SIZE, SIZE), Image.LANCZOS).save(OUT)
print("wrote", OUT)
