"""Share a check: a 9:16 card image and a public page behind a random token.

Design: Wrapped-style share card (design canvas, Dec 2026, Round 5). The card shows the post's
handle and claim, the headline in the check's accent color, how the parts came out, and the
number of sources. No thumbnail: the background is the check's own glow.

card(check) -> PNG bytes. page(check, token, origin) -> HTML. Only 0.7 checks have a card.
"""
import html
import io
import os

from PIL import Image, ImageDraw, ImageFont

from . import pipeline

FONTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fonts")
W, H, S = 1080, 1920, 3          # drawn at 3x of the 360x640 design
INK = (10, 9, 13)
DEFAULT_ACCENT = "#d9a2ff"
PART_WORD = {"documented": "confirmed", "contradicted": "not true", "reported_only": "only reported",
             "unsettled": "not settled", "nothing_found": "nothing found"}
PLATFORM = {"TT": "TikTok", "IG": "Instagram", "YT": "YouTube", "X": "X"}  # capture.platform_of codes


def _font(name, px):
    return ImageFont.truetype(os.path.join(FONTS, name), px)


def _rgb(h):
    h = (h or "").lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) if len(h) == 6 else _rgb(DEFAULT_ACCENT)


def finding_of(check):
    """The central claim's 0.7 finding, or None."""
    for c in check.get("claims") or []:
        f = ((c.get("data") or {}).get("v07") or {}).get("finding")
        if f and (f.get("is_it_true") or {}).get("headline"):
            return c, f
    return None


def accent(check):
    pal = (check.get("data") or {}).get("palette") or []
    try:
        return pal[4][1]
    except (IndexError, TypeError, KeyError):
        return DEFAULT_ACCENT


def handle(check):
    who = (check.get("creator") or "").strip()
    return ("@" + who.lstrip("@")) if who else ""


def platform(check):
    return PLATFORM.get((check.get("platform") or "").upper(), "")


def parts_line(parts):
    """'3 parts checked: 1 confirmed, 2 not true.'"""
    if not parts:
        return ""
    counts = {}
    for p in parts:
        w = PART_WORD.get(p.get("result"), "")
        if w:
            counts[w] = counts.get(w, 0) + 1
    order = [w for w in PART_WORD.values() if w in counts]
    n = len(parts)
    return f"{n} part{'s' if n != 1 else ''} checked: " + ", ".join(f"{counts[w]} {w}" for w in order) + "."


def _wrap(draw, text, font, width, max_lines=None):
    words, lines, cur = text.split(), [], ""
    for w in words:
        t = (cur + " " + w).strip()
        if draw.textlength(t, font=font) <= width or not cur:
            cur = t
        else:
            lines.append(cur)
            cur = w
    if cur:
        lines.append(cur)
    if max_lines and len(lines) > max_lines:
        lines = lines[:max_lines]
        while lines[-1] and draw.textlength(lines[-1] + "…", font=font) > width:
            lines[-1] = lines[-1].rsplit(" ", 1)[0] if " " in lines[-1] else lines[-1][:-1]
        lines[-1] += "…"
    return lines


def _background(check):
    name = (check.get("data") or {}).get("background")
    im = None
    if name:
        try:
            im = Image.open(os.path.join(pipeline.frames_dir(check["id"]), name)).convert("RGB")
        except OSError:
            im = None
    if im is None:  # the neutral ink glow
        im = Image.new("RGB", (W, H), INK)
        glow = Image.new("L", (W, H), 0)
        ImageDraw.Draw(glow).ellipse((W * .1, H * .15, W * .9, H * .6), fill=70)
        from PIL import ImageFilter
        im.paste(_rgb("#3a2a55"), mask=glow.filter(ImageFilter.GaussianBlur(220)))
        return im
    r = max(W / im.width, H / im.height)
    im = im.resize((round(im.width * r), round(im.height * r)), Image.LANCZOS)
    x, y = (im.width - W) // 2, (im.height - H) // 2
    return im.crop((x, y, x + W, y + H))


def _scrim(im):
    """Ink gradient: .55 at the top, .25 at 40%, .7 at the bottom."""
    a = Image.new("L", (1, H))
    for y in range(H):
        t = y / (H - 1)
        v = .55 + (.25 - .55) * t / .4 if t < .4 else .25 + (.7 - .25) * (t - .4) / .6
        a.putpixel((0, y), round(v * 255))
    ink = Image.new("RGB", (W, H), INK)
    return Image.composite(ink, im, a.resize((W, H)))


def card(check):
    got = finding_of(check)
    if not got:
        return None
    claim, f = got
    iit = f["is_it_true"]
    im = _scrim(_background(check))
    d = ImageDraw.Draw(im)
    pad, width = 28 * S, W - 56 * S
    acc = _rgb(accent(check))

    mono = _font("GeistMono-Medium.ttf", 11 * S)
    top = " · ".join(x for x in (handle(check), platform(check).upper()) if x)
    y = 34 * S
    if top:
        d.text((pad, y), top, font=mono, fill=(207, 203, 217))
        y += 26 * S
    body = _font("Geist-Regular.ttf", 16 * S)
    for line in _wrap(d, f"“{claim.get('claim', '').strip()}”", body, width, max_lines=5):
        d.text((pad, y), line, font=body, fill=(220, 216, 230))
        y += round(16 * S * 1.35)

    # Bottom up: footer, parts line, headline
    yb = H - 34 * S
    small = _font("GeistMono-Medium.ttf", 11 * S)
    n = len(f.get("how_we_know") or [])
    right = (f"{n} SOURCE{'S' if n != 1 else ''} · " if n else "") + "SEE THE CHECK ›"
    logo = _font("Archivo-ExpandedExtraBold.ttf", 18 * S)
    d.text((pad, yb), "LIMBO", font=logo, fill=(244, 241, 250), anchor="ls")
    d.text((W - pad, yb - 2 * S), right, font=small, fill=(207, 203, 217), anchor="rs")
    yb -= 30 * S
    d.line((pad, yb, W - pad, yb), fill=(80, 76, 92), width=S)
    yb -= 22 * S

    pl = parts_line(iit.get("parts") or [])
    if pl:
        sm = _font("Geist-Regular.ttf", 14 * S)
        lines = _wrap(d, pl, sm, width, 2)
        for line in reversed(lines):
            d.text((pad, yb), line, font=sm, fill=(201, 198, 214), anchor="ls")
            yb -= round(14 * S * 1.4)
        yb -= 10 * S

    head = iit["headline"].strip()
    size = 36 if len(head) <= 40 else 31 if len(head) <= 70 else 27
    hf = _font("Archivo-ExpandedExtraBold.ttf", size * S)
    lines = _wrap(d, head, hf, width, 6)
    lh = round(size * S * 1.06)
    for line in reversed(lines):
        d.text((pad, yb), line, font=hf, fill=acc, anchor="ls")
        yb -= lh

    out = io.BytesIO()
    im.save(out, "PNG", optimize=True)
    return out.getvalue()


def page(check, token, origin):
    """The public page a shared link opens: the card, the parts and the sources. Plain HTML, no scripts."""
    got = finding_of(check)
    claim, f = got
    iit = f["is_it_true"]
    e = html.escape
    acc = e(accent(check))
    img = f"{origin}/s/{token}/card.png"
    title = e(iit["headline"])
    parts = "".join(
        f"<li><b>{e(p.get('question', ''))}</b> <span class=chip>{e(PART_WORD.get(p.get('result'), '').capitalize())}</span>"
        f"<p>{e(p.get('line', ''))}</p></li>" for p in iit.get("parts") or [])
    sources = "".join(
        f"<li><a href=\"{e(s.get('url', ''))}\" rel=\"noopener nofollow\">{e(s.get('name') or s.get('title') or s.get('url', ''))}</a>"
        + (f" <span class=dim>{e(s.get('date', '')[:4])}</span>" if s.get("date") else "")
        + (f"<q>{e(s.get('passage', ''))}</q>" if s.get("passage") else "") + "</li>"
        for s in f.get("how_we_know") or [] if (s.get("url") or "").startswith(("http://", "https://")))
    who = e(f.get("who_said_it") or "")
    meta = " · ".join(e(x) for x in (handle(check), platform(check)) if x)
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow"><title>{title}</title>
<meta property="og:title" content="{title}"><meta property="og:description" content="{e(parts_line(iit.get('parts') or []))}">
<meta property="og:image" content="{e(img)}"><meta property="og:image:width" content="1080"><meta property="og:image:height" content="1920">
<meta name="twitter:card" content="summary_large_image"><meta name="twitter:image" content="{e(img)}">
<style>
body{{margin:0;background:#0a090d;color:#dcd8e6;font:16px/1.45 -apple-system,system-ui,sans-serif}}
main{{max-width:560px;margin:0 auto;padding:28px 20px 60px}}
.meta{{font:12px ui-monospace,monospace;color:#a5a1b8;letter-spacing:.04em}}
h1{{color:{acc};font-size:30px;line-height:1.08;margin:10px 0 18px;font-weight:800}}
.claim{{color:#cfcbd9}} .card{{background:#141218;border:1px solid #ffffff12;border-radius:18px;padding:18px;margin:18px 0}}
.label{{font:11px ui-monospace,monospace;color:#a5a1b8;letter-spacing:.08em;margin:0 0 10px}}
ul{{list-style:none;margin:0;padding:0}} li{{padding:12px 0;border-top:1px solid #ffffff12}} li:first-child{{border-top:0;padding-top:0}}
li p{{margin:6px 0 0;color:#c9c6d6}} .chip{{font-size:12px;background:#ffffff14;border-radius:8px;padding:2px 7px;margin-left:6px}}
a{{color:#f4f1fa}} q{{display:block;margin-top:6px;padding-left:10px;border-left:2px solid #c9c2ff;color:#c9c6d6}} q:before,q:after{{content:""}}
.dim{{color:#8d89a0}} img{{width:100%;border-radius:18px;display:block}} footer{{margin-top:28px;color:#8d89a0;font-size:13px}}
</style></head><body><main>
<div class=meta>{meta}</div>
<p class=claim>“{e(claim.get('claim', ''))}”</p>
<h1>{title}</h1>
<div class=card><p class=label>IS IT TRUE</p><ul>{parts}</ul></div>
{f'<div class=card><p class=label>WHERE IT COMES FROM</p><p>{who}</p></div>' if who else ''}
{f'<div class=card><p class=label>THE SOURCES</p><ul>{sources}</ul></div>' if sources else ''}
<img src="{e(img)}" alt="Share card: {title}">
<footer>Checked with Limbo. Every source is linked so you can read it yourself.</footer>
</main></body></html>"""
