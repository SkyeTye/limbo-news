"""The research rework workspace (Dec 2026): a temporary part of the app for beta testers.

- Flags: a beta tester taps "Flag something off" on a check and picks what seems wrong.
- Workspace: Skye's own research on the rework cases, one form per case, saved as he types.

Turn the workspace off for good with FACTCHECK_REWORK=0 in Railway. Flags stay on for beta testers.
"""
from . import config, db

ON = config._flag("FACTCHECK_REWORK", True)

# What a tester can say feels off. Short, plain, and the same for a whole check or one part of it.
FLAG_CATEGORIES = [
    {"key": "wrong_claim", "label": "Checked the wrong claim"},
    {"key": "wrong_origin", "label": "Where it started looks wrong"},
    {"key": "wrong_answer", "label": "The answer looks wrong"},
    {"key": "weak_sources", "label": "Sources are weak or missing"},
    {"key": "not_settled", "label": "Left unsettled, but it can be"},
    {"key": "confusing", "label": "Hard to understand"},
    {"key": "other", "label": "Something else"},
]
FLAG_KEYS = {c["key"] for c in FLAG_CATEGORIES}

# The hand-research form, one per case. Kept here so the prompts can change without an app update.
FIELDS = [
    {"key": "claim", "label": "The claim",
     "prompt": "The one checkable thing the video rests on, in your words."},
    {"key": "started", "label": "Where it started",
     "prompt": "The earliest source you found: name, link, date. Is it the real origin, or just the earliest you could find?"},
    {"key": "changed", "label": "What changed on the way",
     "prompt": "A number, the scope, a dropped hedge, the wrong speaker, old news as new. Or: nothing changed."},
    {"key": "documents", "label": "Settling documents",
     "prompt": "Each document that would settle it. Found: the link. Not found or out of reach: who holds it."},
    {"key": "answer", "label": "Your answer",
     "prompt": "One or two sentences. Open with Yes, No, Partly or Not yet clear."},
    {"key": "unsettled", "label": "What you couldn't settle",
     "prompt": "Anything left open, and why: too early, out of reach, sources conflict, or not checkable."},
    {"key": "origin_settles", "label": "Does where it started answer it?",
     "prompt": "Yes, partly or no. If yes, which part does the origin settle by itself?"},
    {"key": "time", "label": "Time and the key search",
     "prompt": "Roughly how long it took, and the one search or step that cracked it."},
    {"key": "followups", "label": "Your follow-up questions",
     "prompt": "What would you ask next after this check? One question per line. These get compared with Limbo's own Keep asking questions."},
    {"key": "notes", "label": "Notes",
     "prompt": "Anything else: what surprised you, what Limbo should learn from this case."},
]
FIELD_KEYS = {f["key"] for f in FIELDS}

# The proposed cases (phase plan, Dec 16). Skye vetoes any that don't fit; edit this list to swap one.
CASES = [
    {"id": "court", "type": "Court ruling", "title": "Lagarde guilty of €400M fraud", "checks": ["ea4035eb"],
     "why": "The ruling is the origin and settles it; the label may have drifted on the way."},
    {"id": "study", "type": "Study number", "title": "EpiPens good 2.5 years past expiry", "checks": ["ba7c4ebf"],
     "why": "\"According to the science\": trace it to the study itself."},
    {"id": "self_reported", "type": "Self-reported figure", "title": "Nick Shirley's $440M fraud", "checks": ["65e1eec8"],
     "why": "Our known failure case. Tests the stop rule."},
    {"id": "quote", "type": "Quote", "title": "Sam Altman: \"perfect surveillance state\"", "checks": ["c75a9451"],
     "why": "Find the full recording. Check for clipping."},
    {"id": "clip", "type": "Clip of an event", "title": "Epstein's former island burned down", "checks": ["bda1a172"],
     "why": "Footage date and who filmed it."},
    {"id": "developing", "type": "Developing story", "title": "Section 702 about to expire", "checks": ["23ba4a4c"],
     "why": "Parts that can't be settled yet."},
    {"id": "personal", "type": "Personal story", "title": "Tick bite allergy death", "checks": ["e2bbff97"],
     "why": "A real case that's easy to read as typical."},
    # Kept as "documented" so answers already typed stay with it; it turned out to be a many-claims video (Dec 26).
    {"id": "documented", "type": "Many claims: a speech", "title": "Presidential address: 4.3% GDP growth and more", "checks": ["e8120038"],
     "why": "One speaker, claim after claim, none standing out. Which to check: the 4.3%, the message they serve, or a scorecard?"},
    {"id": "documented_rail", "type": "Widely documented", "title": "California high-speed rail now $231 billion", "checks": ["eaa1a135"],
     "why": "Official cost estimates are public. Go straight to the record; don't over-research."},
    {"id": "product", "type": "Product capability", "title": "Vizio TV tracks with ACR off", "checks": ["f93eb80c"],
     "why": "The creator's own test as firsthand evidence."},
    {"id": "mutated", "type": "Mutated across creators", "title": "AI labs cracked RSA encryption",
     "checks": ["6c5d4b05", "2746e4f8", "f54630fb"], "why": "A rumor credited to the Guardian, checked three times."},
    {"id": "dependent_parts", "type": "Parts that depend on each other", "title": "LA lost track of $2.4B in homeless spending",
     "checks": ["2c8c967d"], "why": "Who lost track of it only matters if the $2.4B audit finding holds. What happens to part 2 if part 1 fails?"},
    {"id": "many_claims", "type": "Many claims: a roundup", "title": "A reel packed with small claims", "checks": [],
     "url": "https://www.instagram.com/reel/DhC3p2GInTd/",
     "why": "No single claim stands out. Which one did the viewer mean, and should Limbo check one, all, or let them pick?"},
]


def _check_id(prefix):
    """Cases name checks by their first 8 characters, as the plan doc does."""
    with db.conn() as c:
        r = c.execute("select id from checks where id like ? order by created_at limit 1", (prefix + "%",)).fetchone()
    return r["id"] if r else ""


def all_cases():
    """The planned cases, then any a beta tester made from a check, oldest first."""
    added = [{"id": r["id"], "type": "Added from a check", "title": r["title"] or "A check", "checks": [r["check_id"]],
              "why": f"Made a case study by {r['who'] or 'a tester'}."} for r in db.rework_cases_added()]
    return CASES + added


def case_for_check(check_id, who=""):
    """Turn any check into a case study. Returns the case id (the same one if it already is a case)."""
    for case in CASES:
        if any(check_id.startswith(p) for p in case["checks"]):
            return case["id"]
    ch = db.get_check(check_id)
    if not ch:
        raise KeyError(check_id)
    title = (ch.get("title") or ((ch.get("data") or {}).get("finding") or {}).get("title") or "").strip()
    case_id = "chk-" + check_id
    db.add_rework_case(case_id, check_id, title=title[:120], who=who)
    return case_id


def workspace():
    saved = db.rework_answers()
    cases = []
    for case in all_cases():
        checks = []
        for p in case["checks"]:
            cid = _check_id(p)
            ch = db.get_check(cid) if cid else None
            if ch:
                checks.append({"id": cid, "url": ch.get("clean_url") or ch.get("url") or "", "creator": ch.get("creator") or "",
                               "platform": ch.get("platform") or ""})
        if case.get("url"):  # a case with no check yet: links to Limbo's check of it as soon as one exists
            from .capture import clean_url
            ch = db.find_check_by_url(clean_url(case["url"]))
            checks.append({"id": ch["id"] if ch else "", "url": case["url"], "creator": (ch or {}).get("creator") or "",
                           "platform": "instagram"})
        s = saved.get(case["id"]) or {}
        answers = {k: v for k, v in (s.get("answers") or {}).items() if k in FIELD_KEYS}
        cases.append({**{k: case[k] for k in ("id", "type", "title", "why")}, "checks": checks, "answers": answers,
                      "filled": sum(1 for f in FIELDS if (answers.get(f["key"]) or "").strip()),
                      "updated_at": s.get("updated_at", "")})
    return {"on": ON, "fields": FIELDS, "cases": cases}


def save(case_id, answers):
    if case_id not in {c["id"] for c in all_cases()}:
        raise KeyError(case_id)
    clean = {k: str(v)[:20000] for k, v in (answers or {}).items() if k in FIELD_KEYS}
    return db.save_rework_answers(case_id, clean)
