"""Share a check: a 9:16 card image and a public page behind a random token.

Design: the share card is the app's verdict card (VerdictCard in CheckView.swift), drawn on the
check's own glow: handle, claim, "Is it true?" with the trick, the headline in the verdict color,
LIMBO and the number of sources. Change both together so the shared picture matches the app.

card(check) -> PNG bytes. page(check, token, origin) -> HTML. Only 0.7 checks have a card.
"""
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


RECEIPT_ORDER = {"document": 0, "own_words": 1, "reporting": 2, "claim": 3}


def receipt(f, max_words=40):
    """The one receipt the card shows (SOP 0.8): a passage a part's line cites, a record before a story about it."""
    cited = {c for p in (f.get("is_it_true") or {}).get("parts") or [] for c in p.get("cites") or []}
    rows = [h for h in f.get("how_we_know") or [] if h.get("passage") and len(h["passage"].split()) <= max_words
            and not _looks_like_code(h.get("passage"))]
    if not rows:
        return None
    rows.sort(key=lambda h: (h.get("ref") not in cited, RECEIPT_ORDER.get(h.get("label"), 4)))
    h = rows[0]
    return {"ref": h.get("ref", ""), "name": h.get("name") or h.get("title") or "", "passage": h["passage"].strip(),
            "url": h.get("url", ""), "label": h.get("label", ""), "kind_name": LABEL_NAME.get(h.get("label"), "")}


def _tracked(d, xy, text, font, fill, tracking):
    """Text with letter spacing, as SwiftUI's .tracking() draws it. Returns the width drawn."""
    x, y = xy
    for ch in text:
        d.text((x, y), ch, font=font, fill=fill, anchor="ls")
        x += d.textlength(ch, font=font) + tracking
    return x - xy[0] - tracking


def _tracked_width(d, text, font, tracking):
    return sum(d.textlength(ch, font=font) for ch in text) + tracking * max(0, len(text) - 1)


def card(check):
    """The app's verdict card (VerdictCard's front, CheckView.swift), drawn on the check's own glow, so the picture
    people share is the card they saw. Same words, fonts, sizes, colors and order; sizes are app points times S."""
    got = finding_of(check)
    if not got:
        return None
    claim, f = got
    iit = f["is_it_true"]
    im = _background(check)
    # the check page's ink wash over the glow
    im = Image.blend(im, Image.new("RGB", (W, H), INK), .18)

    label_c, quote_c = _rgb("#a5a1b8"), _rgb("#dcd8e6")
    verdict = _rgb(verdict_color(check))
    pad, cw = 22 * S, W - 2 * 20 * S          # the card sits 20pt from the edges, like the app page
    inner = cw - 2 * pad
    mono = _font("GeistMono-Medium.ttf", 11 * S)
    quote_f = _font("Geist-Regular.ttf", 17 * S)
    head = iit["headline"].strip()
    size = 32 if len(head) <= 40 else 26 if len(head) <= 70 else 23   # CheckView.headlineSize
    hf = _font("Archivo-SemiExpandedExtraBold.ttf", size * S)
    small = _font("Geist-Regular.ttf", round(12.5 * S))
    tk = (f.get("trick") or {}).get("name") or ""
    tf = _font("GeistMono-Medium.ttf", round(10.5 * S))

    probe = ImageDraw.Draw(im)
    q_lines = _wrap(probe, f"\u201c{claim.get('claim', '').strip()}\u201d", quote_f, inner, max_lines=7)
    h_lines = _wrap(probe, head, hf, inner, 6)
    q_lh, h_lh = round(17 * S * 1.18) + 2 * S, round(size * S * 1.12)
    content = (11 * S + 8 * S + q_lh * len(q_lines) + 28 * S + 14 * S + 10 * S + h_lh * len(h_lines) + 18 * S + 11 * S)
    ch = max(440 * S, content + 2 * pad)
    x0, y0 = 20 * S, (H - ch) // 2

    # the card: see-through, a soft scrim inside (black .38 top, .10 at 45%, .42 bottom), a faint white edge
    a = Image.new("L", (1, ch))
    for y in range(ch):
        t = y / max(1, ch - 1)
        v = .38 + (.10 - .38) * t / .45 if t < .45 else .10 + (.42 - .10) * (t - .45) / .55
        a.putpixel((0, y), round(v * 255))
    mask = Image.new("L", (cw, ch), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, cw - 1, ch - 1), radius=22 * S, fill=255)
    from PIL import ImageChops
    shade = ImageChops.multiply(a.resize((cw, ch)), mask)
    region = im.crop((x0, y0, x0 + cw, y0 + ch))
    region = Image.composite(Image.new("RGB", (cw, ch), (0, 0, 0)), region, shade)
    im.paste(region, (x0, y0))
    over = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(over).rounded_rectangle((x0, y0, x0 + cw - 1, y0 + ch - 1), radius=22 * S,
                                           outline=(255, 255, 255, 31), width=S)
    im = Image.alpha_composite(im.convert("RGBA"), over).convert("RGB")
    d = ImageDraw.Draw(im)

    x, y = x0 + pad, y0 + pad
    who = handle(check) or "The claim"
    y += 11 * S
    _tracked(d, (x, y), who.upper(), mono, label_c, 1.2 * S)
    y += 8 * S
    for line in q_lines:
        y += q_lh
        d.text((x, y - 4 * S), line, font=quote_f, fill=quote_c, anchor="ls")

    # bottom up: footer, headline, "Is it true?"
    yb = y0 + ch - pad
    _tracked(d, (x, yb), "LIMBO", mono, label_c, 1.6 * S)
    n = len(f.get("how_we_know") or [])
    right = "See the full check" + (f" \u00b7 {n} source{'s' if n != 1 else ''}" if n else "")
    d.text((x0 + cw - pad, yb), right, font=small, fill=label_c, anchor="rs")
    yb -= 11 * S + 18 * S
    for line in reversed(h_lines):
        d.text((x, yb), line, font=hf, fill=verdict, anchor="ls")
        yb -= h_lh
    yb -= 10 * S - h_lh + round(size * S * .78)
    w = _tracked(d, (x, yb), "IS IT TRUE?", mono, label_c, 1.2 * S)
    if tk and (f.get("trick") or {}).get("type") != "other":  # the trick, beside "Is it true?"
        label = tk.upper()
        tw = _tracked_width(d, label, tf, 1.1 * S)
        cx = x + w + 8 * S
        d.rounded_rectangle((cx, yb - 13 * S, cx + tw + 16 * S, yb + 5 * S), radius=9 * S,
                            outline=tuple(round(c * .7 + 0 * .3) for c in verdict), width=S)
        _tracked(d, (cx + 8 * S, yb), label, tf, verdict, 1.1 * S)

    out = io.BytesIO()
    im.save(out, "PNG", optimize=True)
    return out.getvalue()


LABEL_NAME = {"document": "A document", "own_words": "In their own words", "reporting": "Reporting", "claim": "A claim"}
RESULT = {"documented": ("Confirmed", "#a6f0b4"), "contradicted": ("Not true", "#ffaaa5"),
          "reported_only": ("Only reported", "#bcd6ff"), "unsettled": ("Not settled", "#ffd59a"),
          "nothing_found": ("Nothing found", "#b5b1c6")}
DOC_STATUS = {"found": ("Found", "#a6f0b4"), "out_of_reach": ("Out of reach", "#ffd59a"),
              "doesnt_exist": ("Doesn't exist", "#b5b1c6"), "not_found": ("Not found", "#b5b1c6")}
SOURCE_COLOR = {"document": "#c9c2ff", "own_words": "#a6f0b4", "reporting": "#bcd6ff"}
_env = None


def verdict_color(check):
    """The verdict's color, as in the app (CheckLook.verdict): the background's most colorful hue in
    the body of its gradient, made bright and close to white."""
    import colorsys
    data = check.get("data") or {}
    stops = [s for s in ((data.get("ripple") or {}).get("stops") or []) if isinstance(s, list) and len(s) == 2]
    hexes = [h for p, h in stops if .25 <= (p or 0) <= .85] or [s[1] for s in data.get("palette") or [] if len(s) == 2]
    best = None
    for h in hexes:
        h = (h or "").lstrip("#")
        if len(h) != 6:
            continue
        r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
        hue, sat, val = colorsys.rgb_to_hsv(r, g, b)
        if sat * val > (best[1] if best else .08):
            best = (hue, sat * val)
    if not best:
        return "#f0e2ff"
    return "#%02x%02x%02x" % tuple(round(c * 255) for c in colorsys.hsv_to_rgb(best[0], .30, 1.0))


def glow(check):
    """Four colors from the body of the check's gradient, darkest first, for the page's header glow.
    The web page draws the glow with CSS gradients so it stays sharp at any size."""
    data = check.get("data") or {}
    stops = [s for s in ((data.get("ripple") or {}).get("stops") or []) if isinstance(s, list) and len(s) == 2]
    stops = stops or [s for s in data.get("palette") or [] if isinstance(s, list) and len(s) == 2]
    body = [h for p, h in sorted(stops) if .2 <= (p or 0) <= .9 and len((h or "").lstrip("#")) == 6]
    if len(body) < 4:
        return ["#1d1430", "#3a2a55", "#7a4fb0", "#d9a2ff"]
    pick = [body[round(i * (len(body) - 1) / 3)] for i in range(4)]
    return ["#" + h.lstrip("#") for h in pick]


def _tally(parts):
    """How the parts came out, counted: [{"n": 2, "word": "Not true", "color": ..., "first": 1}]."""
    out = {}
    for i, p in enumerate(parts, 1):
        out.setdefault(p["word"], {"n": 0, "word": p["word"], "color": p["color"], "first": i})["n"] += 1
    return list(out.values())


def _year(d):
    d = (d or "").strip()
    return d[:4] if d[:4].isdigit() else d


def _day(iso):
    """'2026-10-20' -> 'Oct 20, 2026'."""
    import datetime
    try:
        d = datetime.date.fromisoformat((iso or "")[:10])
    except ValueError:
        return ""
    return f"{d:%b} {d.day}, {d.year}"


def _looks_like_code(s):
    s = s or ""
    return s.count("{") + s.count(";") + s.count("=") > 6


def view(check, token, origin):
    """Everything the public page shows, in plain fields. The page and its script read only this."""
    claim, f = finding_of(check)
    iit = f["is_it_true"]
    parts = []
    for p in iit.get("parts") or []:
        word, color = RESULT.get(p.get("result"), ("Checked", "#b5b1c6"))
        parts.append({"id": p.get("part_id", ""), "question": p.get("question", ""), "line": p.get("line", ""),
                      "word": word, "color": color, "cites": p.get("cites") or []})
    sources = []
    for h in f.get("how_we_know") or []:
        url = h.get("url") or ""
        if not url.startswith(("http://", "https://")) or _looks_like_code(h.get("passage")):
            continue
        kind = h.get("label") or "claim"
        sources.append({"ref": h.get("ref", ""), "name": h.get("name") or h.get("title") or url, "title": h.get("title", ""),
                        "url": url, "date": _year(h.get("date")), "kind": kind, "kind_name": LABEL_NAME.get(kind, ""),
                        "color": SOURCE_COLOR.get(kind, "#b5b1c6"), "passage": h.get("passage", ""), "tells": h.get("tells", ""),
                        "maker": h.get("maker", ""), "stake": h.get("maker_interest", "") if h.get("maker_interest") not in ("none clear", "") else "",
                        "trail": h.get("from") == "trace"})
    settle = []
    for d in f.get("what_would_settle_it") or []:
        word, color = DOC_STATUS.get(d.get("status"), ("Looked for", "#b5b1c6"))
        settle.append({"name": d.get("name", ""), "would_show": d.get("would_show", ""), "reason": d.get("reason", ""),
                       "holder": d.get("holder", ""), "how_to_get": d.get("how_to_get", ""), "word": word, "color": color,
                       "status": d.get("status", "")})
    trail = [s for s in sources if s["trail"]]
    who = (f.get("who_said_it") or "").strip()
    started = (f.get("started") or "").strip() or (who.split(". ")[0].rstrip(".") + "." if who else "")
    posted = _day(check.get("posted_at") or check.get("created_at") or "")
    return {
        "token": token, "origin": origin, "url": f"{origin}/s/{token}", "card": f"{origin}/s/{token}/card.png",
        "background": f"{origin}/s/{token}/bg.jpg" if (check.get("data") or {}).get("background") else "",
        "handle": handle(check), "platform": platform(check), "posted": posted, "post_url": check.get("url") or "",
        "claim": (claim.get("claim") or "").strip(), "headline": iit["headline"].strip(),
        "headline_size": "l" if len(iit["headline"]) <= 40 else "m" if len(iit["headline"]) <= 70 else "s",
        "parts_line": parts_line(iit.get("parts") or []), "parts": parts, "tally": _tally(parts),
        "verdict_color": verdict_color(check), "accent": accent(check), "glow": glow(check),
        "started": started, "who": who, "trail": trail, "origin_source": trail[-1] if trail else None,
        "changed": [c.get("note", "") for c in f.get("what_changed") or [] if c.get("note")],
        "settle": settle, "sources": sources, "keep_asking": [q for q in f.get("keep_asking") or [] if q],
        # SOP 0.8: the trick behind the claim, and the one receipt the card leads with
        "trick": (f.get("trick") or {}) if (f.get("trick") or {}).get("type") not in (None, "", "other") else {},
        "receipt": receipt(f), "lane": f.get("lane") or "deep", "origin_status_name": f.get("origin_status_name", ""),
    }


def page(check, token, origin):
    """The public page a shared link opens: the same Verdict and Evidence as the app, for phone and desktop."""
    global _env
    if _env is None:
        from jinja2 import Environment, FileSystemLoader, select_autoescape
        _env = Environment(loader=FileSystemLoader(os.path.join(os.path.dirname(os.path.abspath(__file__)), "templates")),
                           autoescape=select_autoescape(["html"]))
    return _env.get_template("shared_check.html").render(v=view(check, token, origin))


def background_path(check):
    name = (check.get("data") or {}).get("background")
    path = os.path.join(pipeline.frames_dir(check["id"]), name) if name else ""
    return path if path and os.path.exists(path) else None
