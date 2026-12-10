"""Stage 3 · Find the central claim (and Stage 4 · Triage, now trivial).

Since v0.6 the tool checks ONE claim per video: the single, central, checkable
claim the video rests on. In testing, the "top 3" claims were nearly always the
same claim from different lines, with the same root sources. The transcript is
shown to the viewer as-is, line by line, so no other claims are written up."""
import re

from . import config, llm
from .capture import PLATFORM_NAME, stamp

CLAIM_TYPES = ["statistic", "quote", "event", "study", "causal", "clip", "comparison", "other"]

SYSTEM = """You are the first step of a fact-checking tool. You read a short social video (still frames, transcript, caption) and find the ONE central, checkable claim it rests on. You do not judge whether it is true.

Rules:
- Use only what the frames, transcript and caption show. Never guess. Never add facts.
- Pick the single factual claim the video's message depends on most, that can be checked against sources (a number, an event, a quote, a study, a funding link, a clip's origin). Not an opinion, a value judgment, a joke or a prediction.
- If several lines say versions of the same thing, it is one claim: pick the most specific version (the one with the number, the name, the source).
- "quote" is the creator's exact words from the transcript, from on-screen text visible in a frame, or from the caption. Do not paraphrase in "quote".
- "claim" is a plain, specific, checkable restatement of the quote, 25 words or fewer, with names, numbers, places and dates filled in from context.
- "stated_source" is what the creator says it comes from ("a Harvard study", "Effort News"), or "" if they name nothing.
- If the video makes no checkable factual claim at all, set checkable to false and say why in why_not (one short sentence).
- Write plainly. No em dashes."""

SCHEMA = {
    "type": "object",
    "properties": {
        "title": {"type": "string", "description": "Concrete label for the video, max 8 words"},
        "checkable": {"type": "boolean"},
        "why_not": {"type": "string", "description": "Only when checkable is false"},
        "quote": {"type": "string"},
        "claim": {"type": "string"},
        "timestamp": {"type": "string", "description": "m:ss where it is said or shown, '' if only in the caption"},
        "where": {"type": "string", "enum": ["speech", "on_screen", "caption"]},
        "type": {"type": "string", "enum": CLAIM_TYPES},
        "stated_source": {"type": "string"},
    },
    "required": ["title", "checkable", "quote", "claim", "timestamp", "where", "type", "stated_source"],
}

EXTRACT_FRAMES = 10  # fewer images = faster answer; on-screen text still gets read


def _norm(s):
    s = (s or "").lower()
    s = s.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"')
    return re.sub(r"[^a-z0-9%$.]+", " ", s).strip()


def _secs(ts):
    try:
        p = [float(x) for x in str(ts).strip().split(":")]
        return p[0] * 3600 + p[1] * 60 + p[2] if len(p) == 3 else p[0] * 60 + p[1] if len(p) == 2 else None
    except ValueError:
        return None


def _pick_frames(frames, n):
    if len(frames) <= n:
        return frames
    return [frames[round(i * (len(frames) - 1) / (n - 1))] for i in range(n)]


def build_content(packet):
    """What the model sees: the picked frames, then the text. Returns (content blocks, the picked frames)."""
    kind = "photo post" if packet.get("photos") else "video"
    lines = [f"A {PLATFORM_NAME.get(packet['platform'], 'social')} {kind} by {packet.get('creator') or 'an unknown creator'}"
             + (f", posted {packet['posted_at']}" if packet.get("posted_at") else "")
             + (f", {stamp(packet['duration'])} long." if packet.get("duration") else ".")]
    content = []
    # No speech means the message is in the pictures: send every frame (at most MAX_FRAMES), not a sample.
    cap = EXTRACT_FRAMES if (packet.get("transcript") or "").strip() else config.MAX_FRAMES
    frames = _pick_frames(packet.get("frames") or [], cap)
    if frames and packet.get("photos"):
        lines.append(f"This is a photo post, not a video. You are given its {len(frames)} pictures, in order, labeled 0:00, 0:01 and so on by position. "
                     "Text in the pictures counts as on-screen text.")
    elif frames:
        lines.append(f"You are given {len(frames)} still frames from the video, in order, each labeled with its timestamp.")
    else:
        lines.append("You cannot see the video, only its text.")
    if frames:
        content += llm.images_content(frames, stamp)
    lines += ["", "TRANSCRIPT\n" + (packet.get("transcript") or "(none available: the video may have no speech)"),
              "", "CAPTION\n" + (packet.get("caption") or "(none)"), "\nFind the one central, checkable claim."]
    content.append({"type": "text", "text": "\n".join(lines)})
    return content, frames


def extract(packet, content=None):
    if content is None:
        content, _ = build_content(packet)
    return llm.structured(config.EXTRACT_MODEL, SYSTEM, content, "record_central_claim", SCHEMA, max_tokens=1500)


def central_claim(packet, extracted):
    """Return the claim dict to trace, or None when the video makes no checkable claim."""
    q = (extracted.get("quote") or "").strip()
    if not extracted.get("checkable", True) or not q or not (extracted.get("claim") or "").strip():
        return None
    # Transcript lines start with [m:ss] marks; drop them so a quote that runs across two lines still matches.
    text = re.sub(r"\[\d{1,2}(?::\d{2}){1,2}\]", " ", packet.get("transcript", "") or "")
    haystack = _norm(" ".join([text, packet.get("caption", "") or ""]))
    verified = _norm(q) in haystack if extracted.get("where") != "on_screen" else None
    return {
        "quote": q, "claim": extracted["claim"].strip(), "timestamp": extracted.get("timestamp", ""),
        "seconds": _secs(extracted.get("timestamp")), "where": extracted.get("where", "speech"),
        "type": extracted.get("type", "other"), "stated_source": extracted.get("stated_source", ""),
        "quote_verified": verified, "central": True, "rank": 1, "status": "queued",
    }


# ======================================================================
# SOP v0.7 · Step 2 (read on-screen text) and Step 3 (find the claim)
# research/sop-v0.7.md. Used only when a check runs the 0.7 pipeline.
# ======================================================================

SCREEN_SYSTEM = """You read the text shown in still frames from a social video. Copy every piece of text on screen exactly as written: burned-in captions, headlines, screenshots of posts or articles, chart titles and numbers, signs, names. Keep spelling, numbers and line order.

Rules:
- Do not describe pictures. Do not add anything that is not written on screen.
- Skip the app's own interface (like, share, follow buttons, the username bar).
- If the same text stays on screen across several frames, list it once, at the first frame it appears.
- "t" is the frame's label exactly as given (like 0:04).
- If no frame has text, return an empty list."""

SCREEN_SCHEMA = {
    "type": "object",
    "properties": {"items": {"type": "array", "items": {"type": "object", "properties": {
        "t": {"type": "string", "description": "The frame's label, m:ss"},
        "text": {"type": "string", "description": "The text exactly as shown"}}, "required": ["t", "text"]}}},
    "required": ["items"],
}


def read_screen(frames):
    """Step 2.5: the text on every still, with its time mark. Returns [{'t': 'm:ss', 'text': ...}]."""
    if not frames:
        return []
    content = llm.images_content(frames, stamp) + [{"type": "text", "text": f"{len(frames)} frames, in order. Copy the text on screen."}]
    out = llm.structured(config.SCREEN_MODEL, SCREEN_SYSTEM, content, "record_screen_text", SCREEN_SCHEMA, max_tokens=3000)
    items = []
    for it in out.get("items") or []:
        text = (it.get("text") or "").strip()
        if text and not any(text == x["text"] for x in items):
            items.append({"t": str(it.get("t") or "").strip(), "text": text})
    return items


def screen_lines(items):
    return "\n".join(f"[{x['t']}] {x['text']}" for x in items or [])


SYSTEM_07 = """You are step 3 of a fact-checking tool. You read a short social video (still frames, the text read from them, the transcript, the caption) and find what it says. You do not judge whether anything is true.

Do this in order:
1. Read the speech and the on-screen text first, then the caption.
2. Write the point: what a viewer would repeat to a friend after watching, in one sentence.
3. Pick the one claim the point rests on most.
4. Record that claim: the exact quote, a plain restatement, the stated source, where it was said, and the time mark.
5. List other separate checkable claims as also_heard, in plain words, up to 5. They are not researched.

What counts as the claim:
- A checkable fact the message rests on: a number, an event, a quote, a study, a funding link, a clip's origin.
- Not an opinion, a value judgment, a joke or a prediction. What someone has said or done so far ("X refuses to sign", "X won't commit to Y") is checkable, not a prediction.
- If several lines say versions of the same thing, it is one claim. The most specific version wins (the one with the number, the name or the source).
- Background the message builds on ("it passed the House") is not the claim when the point is something else ("but he won't sign it"). List it in also_heard.

Rules:
- Speech and on-screen text outrank the caption. A headline on screen is the message most viewers take away: when it says something stronger or different from the caption, the claim comes from the headline. Take the claim from the caption only when the video has neither, or the video points to it ("link in caption", "see caption").
- "quote" is one continuous stretch of the creator's exact words, copied from the transcript, the on-screen text or the caption. Never join pieces with "..." or "…". Never fix grammar or spelling. Leave out time marks like [0:12].
- "claim" says the same thing as the quote in plain words, 25 words or fewer, with names, numbers, places and dates filled in from the video. Not stronger, not weaker, not narrower. Keep the creator's hedges ("might", "may", "some"). Write it for a beginner: an acronym or agency gets its full name ("the Georgia Bureau of Investigation", not "GBI"). That never changes the meaning.
- "stated_source" is what the creator says it comes from ("a Harvard study", "Effort News"), or "" if they name nothing.
- "where" is speech, on_screen or caption. "timestamp" is the m:ss where it is said or shown, "" if only in the caption.
- If the video makes no checkable factual claim, set checkable to false and say why in why_not (one short sentence). Still write the point.
- Use only what the video shows. Never add facts from memory.
- Write plainly. No em dashes."""

SCHEMA_07 = {
    "type": "object",
    "properties": {
        "title": {"type": "string", "description": "Concrete label for the video, max 8 words"},
        "point": {"type": "string", "description": "What a viewer would repeat to a friend, one sentence"},
        "checkable": {"type": "boolean"},
        "why_not": {"type": "string", "description": "Only when checkable is false"},
        "quote": {"type": "string"},
        "claim": {"type": "string"},
        "timestamp": {"type": "string"},
        "where": {"type": "string", "enum": ["speech", "on_screen", "caption"]},
        "type": {"type": "string", "enum": CLAIM_TYPES},
        "stated_source": {"type": "string"},
        "also_heard": {"type": "array", "items": {"type": "string"}},
    },
    "required": ["title", "point", "checkable", "quote", "claim", "timestamp", "where", "type", "stated_source", "also_heard"],
}


def build_content_07(packet, screen):
    """Like build_content, plus the on-screen text read in step 2, as its own block."""
    content, frames = build_content(packet)
    text = content[-1]["text"].replace("\nFind the one central, checkable claim.", "")
    text += "\n\nON-SCREEN TEXT (read from the stills, with time marks)\n" + (screen_lines(screen) or "(none)")
    text += "\n\nFind the point and the one claim it rests on."
    content[-1] = {"type": "text", "text": text}
    return content, frames


STITCH = re.compile(r"\.\.\.|…")


def quote_found(packet, screen, quote):
    """Where the quote appears word for word: 'transcript', 'caption', 'on_screen', or '' (time marks ignored)."""
    q = _norm(quote)
    if not q:
        return ""
    transcript = re.sub(r"\[\d{1,2}(?::\d{2}){1,2}\]", " ", packet.get("transcript", "") or "")
    for where, text in (("transcript", transcript), ("caption", packet.get("caption", "") or ""),
                        ("on_screen", " ".join(x["text"] for x in screen or []))):
        if q in _norm(text):
            return where
    return ""


def extract_07(packet, screen, content):
    """Step 3. Returns (model answer, where the quote was found, tries). One redo when the quote isn't found word for word."""
    out = llm.structured(config.FIND_MODEL, SYSTEM_07, content, "record_the_claim", SCHEMA_07, max_tokens=2500)
    tries = 1
    q = (out.get("quote") or "").strip()
    found = quote_found(packet, screen, q) if not STITCH.search(q) else ""
    if out.get("checkable", True) and q and not found:
        problem = ("it joins pieces with an ellipsis" if STITCH.search(q)
                   else "those words are not in the transcript, the on-screen text or the caption")
        redo = content + [{"type": "text", "text": f"Your quote was: \"{q}\". It can't be used because {problem}. "
                                                   "Copy one continuous stretch of the creator's exact words and answer again."}]
        out = llm.structured(config.FIND_MODEL, SYSTEM_07, redo, "record_the_claim", SCHEMA_07, max_tokens=2500)
        tries = 2
        q = (out.get("quote") or "").strip()
        found = quote_found(packet, screen, q) if not STITCH.search(q) else ""
    return out, found, tries


def central_claim_07(extracted, found):
    q = (extracted.get("quote") or "").strip()
    if not extracted.get("checkable", True) or not q or not (extracted.get("claim") or "").strip():
        return None
    return {
        "quote": q, "claim": extracted["claim"].strip(), "timestamp": extracted.get("timestamp", ""),
        "seconds": _secs(extracted.get("timestamp")), "where": extracted.get("where", "speech"),
        "type": extracted.get("type", "other"), "stated_source": extracted.get("stated_source", ""),
        "quote_verified": bool(found), "found_in": found, "central": True, "rank": 1, "status": "queued",
    }
