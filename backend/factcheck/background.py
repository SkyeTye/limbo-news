"""A check's background: its cover image turned into a dim, grainy gradient-map glow.

Design: Wrapped-style "ripple" (design canvas, Dec 2026). Same recipe for every check, so no
hand work: only the thumbnail changes the result.

  1. Shrink the cover to a 72 px wide tone field and blur it: shapes only, no detail.
  2. Keep the brightest share of the frame as a solid shape, then blur it hard into a glow.
  3. Fold the glow into soft rings (the ripple).
  4. Keep the band where cards and text sit dark (the calm band), and shrink the lit area
     until that band stays within a brightness budget (the dim guard).
  5. Map the tone through a palette pulled from the cover's own colors, add film grain.

build(image_bytes) -> (jpeg_bytes, palette) or raises. Runs in ~50 ms; callers treat failure
as "no background" and the app falls back to its neutral ink glow.
"""
import io
import math

import numpy as np
from PIL import Image

W, H = 585, 1266          # 1.5x of a 390x844 phone screen; the app scales it to cover
SMALL = 72
BASE = "#141414"


# ---------- colour ----------

def _lin(c): return np.where(c <= .04045, c / 12.92, ((c + .055) / 1.055) ** 2.4)
def _srgb(c): return np.where(c <= .0031308, 12.92 * c, 1.055 * np.clip(c, 0, None) ** (1 / 2.4) - .055)


def _to_oklab(rgb):
    M1 = np.array([[.4122214708, .5363325363, .0514459929], [.2119034982, .6806995451, .1073969566], [.0883024619, .2817188376, .6299787005]])
    M2 = np.array([[.2104542553, .7936177850, -.0040720468], [1.9779984951, -2.4285922050, .4505937099], [.0259040371, .7827717662, -.8086757660]])
    return np.cbrt(_lin(rgb) @ M1.T) @ M2.T


def _lch(L, C, h):
    """OKLCH to sRGB, lowering chroma until it fits."""
    M2i = np.array([[1, .3963377774, .2158037573], [1, -.1055613458, -.0638541728], [1, -.0894841775, -1.2914855480]])
    M1i = np.array([[4.0767416621, -3.3077115913, .2309699292], [-1.2684380046, 2.6097574011, -.3413193965], [-.0041960863, -.7034186147, 1.7076147010]])
    for _ in range(40):
        lab = np.array([L, C * math.cos(math.radians(h)), C * math.sin(math.radians(h))])
        rgb = _srgb(((lab @ M2i.T) ** 3) @ M1i.T)
        if (rgb >= -.001).all() and (rgb <= 1.001).all():
            break
        C *= .93
    return np.clip(rgb, 0, 1)


def _hex(rgb): return "#%02x%02x%02x" % tuple(int(round(v * 255)) for v in rgb)
def _rgb(h): return np.array([int(h[i:i + 2], 16) for i in (1, 3, 5)], float) / 255
def _gap(a, b): return min(abs(a - b), 360 - abs(a - b))


def hues(img, n=3, min_gap=40):
    """Up to three hues from the cover, most common first, at least min_gap apart.
    Too few distinct hues: the nearest rotations of the main hue. A gray cover: None."""
    im = img.convert("RGB")
    im.thumbnail((96, 96))
    lab = _to_oklab(np.asarray(im, float).reshape(-1, 3) / 255)
    chroma = np.hypot(lab[:, 1], lab[:, 2])
    keep = chroma > .04
    if keep.sum() < 30:
        return None
    X, w = lab[keep], chroma[keep]
    rng = np.random.default_rng(1)
    k = min(6, len(X))
    C = X[rng.choice(len(X), k, replace=False, p=w / w.sum())]
    for _ in range(25):
        a = ((X[:, None] - C[None]) ** 2).sum(-1).argmin(1)
        for j in range(k):
            m = a == j
            if m.any():
                C[j] = (X[m] * w[m, None]).sum(0) / w[m].sum()
    weight = np.array([w[a == j].sum() for j in range(k)])
    picked = []
    for j in np.argsort(-weight):
        if weight[j] < .04 * weight.sum():
            continue
        h = math.degrees(math.atan2(C[j, 2], C[j, 1])) % 360
        if all(_gap(h, p) >= min_gap for p in picked):
            picked.append(h)
        if len(picked) == n:
            break
    while len(picked) < n:
        rot = [(picked[0] + d) % 360 for d in (45, -45, 90, -90, 135, -135)]
        picked.append(next(h for h in rot if min(_gap(h, p) for p in picked) >= min_gap))
    return picked


def palette(img):
    """Gradient stops pulled from the cover, rebuilt at fixed lightness so every check is equally dim.
    The dark end takes the hue that stays rich when dark (farthest from yellow)."""
    hs = hues(img) or [292, 250, 160]
    a = max(hs, key=lambda h: _gap(h, 95))
    rest = sorted([h for h in hs if h != a], key=lambda h: (h - a) % 360)
    span = lambda s: sum((s[i + 1] - s[i]) % 360 for i in range(len(s) - 1))
    spanb = lambda s: sum((s[i] - s[i + 1]) % 360 for i in range(len(s) - 1))
    a, b, c = [a] + rest if span([a] + rest) <= spanb([a] + rest[::-1]) else [a] + rest[::-1]
    return [(0, BASE), (.2, _hex(_lch(.3, .11, a))), (.38, _hex(_lch(.52, .2, a))), (.52, _hex(_lch(.66, .19, b))),
            (.64, _hex(_lch(.76, .16, b))), (.75, _hex(_lch(.82, .14, c))), (.88, _hex(_lch(.9, .08, c))), (1, _hex(_lch(.96, .03, c)))]


def _lut(stops, n=1024):
    pos = np.array([p for p, _ in stops])
    cols = np.array([_rgb(c) for _, c in stops])
    x = np.linspace(0, 1, n)
    i = np.clip(np.searchsorted(pos, x, side="right") - 1, 0, len(pos) - 2)
    f = (x - pos[i]) / (pos[i + 1] - pos[i])
    f = f * f * (3 - 2 * f)
    return cols[i] * (1 - f)[:, None] + cols[i + 1] * f[:, None]


# ---------- shape ----------

def _blur(a, sig):
    r = max(1, int(sig * 3))
    k = np.exp(-np.arange(-r, r + 1) ** 2 / (2 * sig * sig))
    k /= k.sum()
    p = np.pad(a, ((r, r), (r, r)), mode="reflect")
    p = np.apply_along_axis(lambda v: np.convolve(v, k, "valid"), 1, p)
    return np.apply_along_axis(lambda v: np.convolve(v, k, "valid"), 0, p)


def _smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def _field(img):
    sh = round(SMALL * H / W)
    s = max(SMALL / img.width, sh / img.height)
    im = img.convert("RGB").resize((max(1, round(img.width * s)), max(1, round(img.height * s))), Image.BICUBIC)
    x, y = (im.width - SMALL) // 2, int((im.height - sh) * .4)
    a = np.asarray(im.crop((x, y, x + SMALL, y + sh)), float) / 255
    L = _blur(a @ np.array([.2126, .7152, .0722]), .025 * SMALL)
    lo, hi = np.percentile(L, 2), np.percentile(L, 98)
    return np.clip((L - lo) / max(hi - lo, 1e-3), 0, 1)


def _hill(t, cov):
    th = np.quantile(t, 1 - cov)
    m = _smooth(th - .06, th + .06, t)
    h = _blur(m, .16 * SMALL)
    return np.clip(h / max(np.quantile(h, .998), 1e-3), 0, 1)


def _ripple(t, cov, rings=2.6, phase=0.0):
    u = _hill(t, cov)
    band = (.5 - .5 * np.cos(2 * math.pi * rings * u + phase)) ** 1.3
    return band * (.25 + .75 * u) * _smooth(0, .3, u)


def _up(a):
    return np.array(Image.fromarray(a.astype(np.float32), "F").resize((W, H), Image.BICUBIC))


def build(image_bytes, cov=.26, ceiling=.76, calm=.6, budget=.07, grain=.045, seed=7):
    img = Image.open(io.BytesIO(image_bytes))
    img.load()
    stops = palette(img)
    lut = _lut(stops)
    n = len(lut) - 1
    base = lut[0]
    luma = lambda c: c @ np.array([.2126, .7152, .0722])
    t = _field(img)
    y = np.linspace(0, 1, t.shape[0])[:, None]
    zone = slice(int(H * .18), int(H * .78))
    e = .92
    for _ in range(24):
        T = _ripple(t, cov) * (1 - calm * _smooth(.12, .3, y) * _smooth(.78, .6, y))
        small = lut[(np.clip(T * ceiling, 0, 1) * n).astype(int)]
        small = np.stack([_blur(small[..., i], 1.2) for i in range(3)], -1)
        rgb = base + (np.stack([_up(small[..., i]) for i in range(3)], -1) - base) * e
        if luma(rgb[zone]).mean() - luma(base) <= budget:
            break
        if cov > .1:
            cov *= .87
        elif e > .72:
            e *= .94
        elif calm < .95:
            calm = min(.95, calm + .1)
        else:
            break
    rng = np.random.default_rng(seed)
    out = rgb + (rng.normal(0, 1, (H, W)) * grain)[..., None] + rng.normal(0, grain * .25, (H, W, 3))
    buf = io.BytesIO()
    Image.fromarray((np.clip(out, 0, 1) * 255).astype(np.uint8)).save(buf, "JPEG", quality=82, optimize=True)
    return buf.getvalue(), [c for _, c in stops]


def build_live(image_bytes, cov=.26, ceiling=.76, calm=.6, budget=.07, grain=.045, seed=7):
    """What the app needs to draw the moving ripple itself (Round 3): the shape field the rings follow,
    as a small grayscale PNG, and the settings the still background used. The phone turns the rings."""
    img = Image.open(io.BytesIO(image_bytes))
    img.load()
    stops = palette(img)
    lut = _lut(stops)
    n = len(lut) - 1
    base = lut[0]
    luma = lambda c: c @ np.array([.2126, .7152, .0722])
    t = _field(img)
    y = np.linspace(0, 1, t.shape[0])[:, None]
    e = .92
    for _ in range(24):  # the same guard as build(), on the small field
        T = _ripple(t, cov) * (1 - calm * _smooth(.12, .3, y) * _smooth(.78, .6, y))
        rgb = base + (lut[(np.clip(T * ceiling, 0, 1) * n).astype(int)] - base) * e
        zone = rgb[int(len(y) * .18):int(len(y) * .78)]
        if luma(zone).mean() - luma(base) <= budget:
            break
        if cov > .1:
            cov *= .87
        elif e > .72:
            e *= .94
        elif calm < .95:
            calm = min(.95, calm + .1)
        else:
            break
    u = _hill(t, cov)
    buf = io.BytesIO()
    Image.fromarray((u * 255).astype(np.uint8), "L").save(buf, "PNG", optimize=True)
    return buf.getvalue(), {"stops": [[p, c] for p, c in stops], "exposure": round(e, 3), "calm": round(calm, 3),
                            "ceiling": ceiling, "rings": 2.6, "grain": grain}
