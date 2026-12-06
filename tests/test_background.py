"""Check backgrounds: any picture in, a dim glow in the cover's own colors out.

Run: python3 tests/test_background.py
"""
import io, os, sys
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
import numpy as np
from PIL import Image, ImageDraw
from backend.factcheck import background

fails = 0
def expect(ok, what):
    global fails
    print(("  ok: " if ok else "  FAIL: ") + what)
    fails += not ok

def picture(bg, blobs, size=(360, 640)):
    im = Image.new("RGB", size, bg); d = ImageDraw.Draw(im)
    for box, col in blobs:
        d.ellipse(box, fill=col)
    buf = io.BytesIO(); im.save(buf, "JPEG"); return buf.getvalue()

def band_luma(jpeg):
    a = np.asarray(Image.open(io.BytesIO(jpeg)).convert("RGB"), float) / 255
    h = a.shape[0]
    return float((a[int(h * .18):int(h * .78)] @ np.array([.2126, .7152, .0722])).mean())

dark = picture((10, 20, 60), [((40, 380, 330, 600), (240, 120, 40)), ((200, 60, 340, 200), (60, 200, 220))])
white = picture((245, 245, 245), [((20, 100, 340, 140), (30, 30, 30)), ((20, 300, 340, 340), (40, 80, 200))])
gray = picture((128, 128, 128), [((60, 200, 300, 450), (200, 200, 200))])

for name, raw in (("colorful", dark), ("white text post", white), ("gray", gray)):
    jpeg, stops = background.build(raw)
    im = Image.open(io.BytesIO(jpeg))
    expect(im.size == (background.W, background.H), f"{name}: phone-shaped image")
    expect(len(stops) == 8 and stops[0] == background.BASE, f"{name}: an 8-stop palette starting at the base black")
    expect(band_luma(jpeg) < .07 + .09 + .03, f"{name}: the card band stays dark ({band_luma(jpeg):.3f})")

hs = background.hues(Image.open(io.BytesIO(dark)))
expect(hs and any(min(abs(h - 50), 360 - abs(h - 50)) < 40 for h in hs), "colorful: the orange in the cover is in the palette")
expect(background.hues(Image.open(io.BytesIO(gray))) is None, "gray cover: no hues, falls back to the ink hues")

print("\nALL BACKGROUND CHECKS PASSED" if not fails else f"\n{fails} FAILED")
sys.exit(1 if fails else 0)
