"""SOP v0.7 end to end, with a scripted stand-in for Claude and a fake web.
Real SDK message types, agent loops, tools, receipt checks, database and API.
No network, no API key.

Run: python3 tests/test_factcheck_v07.py   (add --serve to look at the result on :5078)
"""
import itertools, json, os, subprocess, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-v07-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")
os.environ.pop("FACTCHECK_PIPELINE", None)

from anthropic.types import Message, ToolUseBlock, Usage
from backend.factcheck import budget, capture, config, db, extract, llm, pipeline, research, steplog, tracer, web

# ---------- fake web ----------
PAGES = {
    "https://dailyviral.example.com/teens-phones": ("Teens are hooked", "Daily Viral",
        "Shocking new numbers. A Stanford study shows 70% of teens are addicted to their phones, [according to researchers](https://news.example.org/stanford-phone-study). Experts are alarmed."),
    "https://news.example.org/stanford-phone-study": ("Study looks at teen phone habits", "Example News",
        "PALO ALTO. Stanford researchers surveyed 1,200 teens and found that 31% met criteria for problematic phone use, a measure the authors call a warning sign rather than a diagnosis. The full paper is [here](https://stanford.example.edu/paper.pdf). Lead author Dr. Ana Ruiz said the results do not show addiction."),
    "https://stanford.example.edu/paper.pdf": ("Problematic smartphone use in US adolescents", "Stanford University",
        "Abstract. In a sample of 1,200 US adolescents surveyed in 2023, 31% met criteria for problematic smartphone use, and 70% reported checking their phone within five minutes of waking. Problematic use is not a clinical diagnosis of addiction."),
    "https://www.politifact.com/x": ("Mostly False: 70% of teens addicted", "PolitiFact",
        "PolitiFact rated the claim that 70% of teens are addicted to their phones Mostly False after reviewing the study and its methods."),
    "https://blog.example.com/screen-time": ("Screens everywhere", "Example Blog",
        "Screen time has doubled since 2019, experts say, and parents should worry about what that means for sleep and school."),
}
def fake_read(url, max_age_days=30, quick=False):
    existing = db.get_source_by_url(url)
    if existing and existing.get("full_text"):
        return existing, True
    if url not in PAGES:
        raise RuntimeError("HTTP 404")
    title, pub, text = PAGES[url]
    sid, _ = db.save_source(url, text, title=title, publisher=pub, fetched_via="fake")
    return db.get_source(sid), False
web.read_into_library = fake_read
web.wayback_lookup = lambda url: None
web.wayback_save = lambda url: "https://web.archive.org/web/2026/" + url
web.factcheck_leads = lambda q: ([], [])
searched = []
def fake_search(q, n=5, before=""):
    searched.append((q, before))
    if before:
        return []  # nothing earlier
    return [{"title": t, "url": u, "snippet": x[:150]} for u, (t, p, x) in PAGES.items() if any(w in x.lower() for w in q.lower().split())][:n]
tracer.web_search = fake_search

# ---------- fake capture ----------
vid = os.path.join(TMP, "v.mp4")
subprocess.run([capture.ffmpeg_bin(), "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=360x640:d=10", "-pix_fmt", "yuv420p", vid], check=True)
TRANSCRIPT = "[0:02] A Stanford study shows 70% of teens\n[0:04] are addicted to their phones.\n[0:06] Parents need to wake up.\n[0:08] Screen time has doubled since 2019."
def fake_capture(url, frames_dir, progress=lambda s: None, on_update=lambda **kw: None, hint=None):
    on_update(creator="@phonefacts", posted_at="2026-10-20", caption="Wake up parents #screentime", transcript=TRANSCRIPT)
    frames, _ = capture.extract_frames(vid, 10, frames_dir)
    return {"found": True, "platform": "TT", "creator": "@phonefacts", "title": "", "caption": "Wake up parents #screentime",
            "posted_at": "2026-10-20", "stats": {"views": 120000}, "comments": [], "duration": 10.0, "segments": [],
            "transcript": TRANSCRIPT, "transcript_source": "platform", "frames": frames, "warnings": []}
pipeline.capture.capture = fake_capture

# ---------- scripted Claude ----------
ids = itertools.count(1)
calls = {"n": 0, "by": {}, "efforts": {}, "inputs": {}}

def msg(model, name, inp):
    return Message(id=f"msg_{next(ids)}", type="message", role="assistant", model=model,
                   content=[ToolUseBlock(id=f"tu_{next(ids)}", type="tool_use", name=name, input=inp)],
                   stop_reason="tool_use", stop_sequence=None, usage=Usage(input_tokens=2000, output_tokens=300))

def sid_of(url):
    s = db.get_source_by_url(url)
    return s["id"] if s else "missing"

def all_text(kw):
    out = []
    for m in kw["messages"]:
        for b in (m["content"] if isinstance(m["content"], list) else [{"type": "text", "text": m["content"]}]):
            if isinstance(b, dict):
                out.append(str(b.get("text") or b.get("content") or ""))
    return "\n".join(out)

QUOTE = "A Stanford study shows 70% of teens are addicted to their phones."
PLAN_FULL = {
    "parts": [{"id": "P1", "text": "A Stanford study measured teen phone addiction", "question": "Did a Stanford study measure teen phone addiction?", "about": "fact"},
              {"id": "P2", "text": "It found 70% of teens are addicted", "question": "Did the study find 70% of teens are addicted?", "about": "fact"}],
    "origin_shape": "study_number", "origin_would_be": "The Stanford study's results section",
    "documents": [{"id": "D1", "part_ids": ["P1", "P2"], "name": "The Stanford paper", "what": "The published study", "holder": "Stanford University", "public": "yes", "would_show": "What it measured and found"},
                  {"id": "D2", "part_ids": ["P2"], "name": "The survey data", "what": "Raw answers", "holder": "The study's authors", "public": "no", "would_show": "How each teen answered"},
                  {"id": "D3", "part_ids": ["P1"], "name": "Stanford's press release", "what": "The university's announcement", "holder": "Stanford", "public": "yes", "would_show": "How Stanford described it"}],
    "disproof": [{"part_id": "P1", "test": "The paper measures something other than addiction"},
                 {"part_id": "P2", "test": "The paper's figure is not 70%, or 70% describes something else"}],
}

def structured(kw, model, tool):
    text = all_text(kw)
    calls["inputs"].setdefault(tool, []).append(text)
    if tool == "record_screen_text":
        imgs = sum(1 for b in kw["messages"][0]["content"] if b.get("type") == "image")
        assert imgs >= 5, "every still goes to the screen reader"
        return {"items": [{"t": "0:01", "text": "70% OF TEENS ARE ADDICTED"}, {"t": "0:03", "text": "70% OF TEENS ARE ADDICTED"}]}
    if tool == "record_the_claim":
        assert "ON-SCREEN TEXT" in text and "70% OF TEENS ARE ADDICTED" in text, "the claim finder sees the on-screen text"
        first = "can't be used because" not in text
        q = "A Stanford study shows 70% of teens... addicted to their phones." if first else QUOTE
        return {"title": "Stanford study on teen phone addiction", "point": "Most teens are hooked on their phones and parents should act.",
                "checkable": True, "quote": q, "claim": "A Stanford study found 70% of teens are addicted to their phones",
                "timestamp": "0:02", "where": "speech", "type": "study", "stated_source": "a Stanford study",
                "also_heard": ["Screen time has doubled since 2019."]}
    if tool == "record_plan":
        if "Fix these problems" not in text:
            return {**PLAN_FULL, "disproof": PLAN_FULL["disproof"][:1]}  # P2 has no disproof test: the code sends it back
        return PLAN_FULL
    if tool == "record_origin_tests":
        return {"tests": {t: {"pass": True, "why": "ok"} for t in research.TESTS},
                "knowledge_from": "Stanford researchers surveyed 1,200 US teens in 2023 and reported the results in their paper.",
                "first_said_by": "", "what_changed": [{"type": "number_changed", "note": "31% problematic use became 70% addicted."}], "cites": [3, 99]}
    if tool == "record_settled_parts":
        long = "Shorten them" not in text
        return {"parts": [
            {"part_id": "P1", "result": "contradicted", "line": "The study measured problematic use, which it says is not addiction.", "cites": ["E2"]},
            {"part_id": "P2", "result": "contradicted",
             "line": ("It found that 31% of the teens it surveyed met its criteria for problematic smartphone use, which is a different thing entirely."
                      if long else "It found 31% met criteria for problematic use."), "cites": ["E1"]}]}
    if tool == "record_support":
        return {"checks": [{"part_id": p, "supported": "UNSUPPORTED" not in line, "problem": "" if "UNSUPPORTED" not in line else "Says more than E1.",
                            "fixed_line": {"UNSUPPORTED says more.": "", "UNSUPPORTED but fixable.": "News says so.",
                                           "UNSUPPORTED twice.": "Still UNSUPPORTED."}.get(line, "")}
                           for p, line in __import__("re").findall(r'PART (\w+): "([^"]*)"', text)]}
    if tool == "record_headline":
        return {"stands": "does_not_stand", "headline": "The study is real. It found 31%, not 70% addicted.",
                "parts_only_headline": "The study found 31% problematic use, not addiction.", "unchecked": ""}
    if tool == "record_headline_check":
        return {"headline_agrees": True, "headline_problem": "", "parts_only_agrees": True, "parts_only_problem": ""}
    if tool == "record_writing":
        return {"keep_asking": ["What share of teens \u2014 by a clinical measure \u2014 are addicted?",
                                "How often does your teen check their phone right after waking?"]}
    raise AssertionError("unexpected structured tool " + tool)

def hop_ids(claim_text):
    c = next(c for ch in db.list_checks() for c in db.claims_for(ch["id"]) if claim_text in c["claim"])
    return [h["id"] for h in db.hops_for(c["id"])]

def agent(kw, model, system):
    user0 = kw["messages"][0]["content"][0]["text"]
    turn = sum(1 for m in kw["messages"] if m["role"] == "assistant")
    calls["inputs"].setdefault(system[:30], []).append(user0)
    if system.startswith("You trace one claim") and "Part 1" in system:
        if "Screen time" in user0.split("CLAIM TO TRACE:")[1][:200]:
            if "A FIRST TRACER" not in user0:
                steps = [("web_search", {"query": "screen time doubled since 2019"}),
                         ("read_source", {"url": "https://blog.example.com/screen-time"}),
                         ("record_hop", {"source_id": sid_of("https://blog.example.com/screen-time"), "passage": "Screen time has doubled since 2019, experts say",
                                         "kind": "unsupported", "source_type": "news_or_analysis", "source_name": "Example Blog", "compare": "Same claim, cites nothing", "cites": "nothing", "mutation": "none"}),
                         ("complete_trace", {"ending": "unsupported_assertion", "bottom_line": "It starts with a blog that cites nothing.", "mutations": [], "unknowns": []}),
                         ("complete_trace", {"ending": "unsupported_assertion", "bottom_line": "It starts with a blog that cites nothing.", "mutations": [], "unknowns": []})]
            else:
                steps = [("web_search", {"query": "screen time 2019 data"}),
                         ("complete_trace", {"ending": "stopped", "bottom_line": "Ran out.", "mutations": [], "unknowns": [], "drop_hop_ids": hop_ids("Screen time")})]
        else:
            assert "THESIS" not in user0 and "hooked on their phones" not in user0, "the tracer never sees the point"
            assert "ORIGIN SHAPE: A number credited to a study" in user0, "the tracer gets the origin shape"
            steps = [("search_library", {"query": "Stanford 70% teens addicted phones"}),
                     ("web_search", {"query": "Stanford study 70% teens addicted phones"}),
                     ("read_source", {"url": "https://dailyviral.example.com/teens-phones"}),
                     ("record_hop", {"source_id": sid_of("https://dailyviral.example.com/teens-phones"), "passage": "A Stanford study shows 70% of teens are addicted to their phones",
                                     "kind": "secondary", "source_type": "news_or_analysis", "source_name": "Daily Viral", "compare": "Same 70% claim", "cites": "https://news.example.org/stanford-phone-study", "mutation": "none"}),
                     ("read_source", {"url": "https://news.example.org/stanford-phone-study"}),
                     ("record_hop", {"source_id": sid_of("https://news.example.org/stanford-phone-study"), "passage": "Stanford researchers surveyed 1,200 teens and found that 31% met criteria for problematic phone use",
                                     "kind": "secondary", "source_type": "news_or_analysis", "source_name": "Example News", "compare": "31% problematic use, not 70% addicted", "cites": "https://stanford.example.edu/paper.pdf", "mutation": "number_changed"}),
                     ("read_source", {"url": "https://stanford.example.edu/paper.pdf"}),
                     ("record_hop", {"source_id": sid_of("https://stanford.example.edu/paper.pdf"), "passage": "In a sample of 1,200 US adolescents surveyed in 2023, 31% met criteria for problematic smartphone use",
                                     "kind": "primary", "source_type": "study_or_dataset", "source_name": "Stanford University", "compare": "The study's own figure: 31%", "cites": "nothing", "mutation": "none"}),
                     ("complete_trace", {"ending": "origin_found", "bottom_line": "It starts with a 2023 Stanford survey of 1,200 teens.", "mutations": [], "unknowns": []}),
                     ("search_earlier", {"query": "1,200 adolescents 31% problematic smartphone use", "before": "2023-01-01"}),
                     ("complete_trace", {"ending": "origin_found", "bottom_line": "It starts with a 2023 Stanford survey of 1,200 teens.", "mutations": [], "unknowns": []})]
        name, inp = steps[min(turn, len(steps) - 1)]
        return msg(model, name, inp)
    if system.startswith("You gather the documents"):
        assert "hooked on their phones" not in user0, "the gatherer never sees the point"
        pdf, news, pf = (sid_of(u) for u in ("https://stanford.example.edu/paper.pdf", "https://news.example.org/stanford-phone-study", "https://www.politifact.com/x"))
        rp = lambda **k: ("record_passage", {"part_ids": ["P1"], "doc_id": "", "source_name": "Stanford University", "tells": "x", "maker": "Stanford researchers", "maker_interest": "none clear", **k})
        steps = [rp(source_id=pdf, passage="31% met criteria for problematic smartphone use", part_ids=["P2"], label="document", doc_id="D1", tells="The study's figure is 31% problematic use.", what_it_is="The Stanford study itself."),
                 rp(source_id=pdf, passage="Problematic use is not a clinical diagnosis of addiction.", label="document", doc_id="D1", tells="It says this is not addiction."),
                 rp(source_id=pdf, passage="Problematic use is a clinical diagnosis of addiction", label="document", doc_id="D1"),
                 ("read_source", {"url": "https://www.politifact.com/x"}),
                 rp(source_id=pf, passage="PolitiFact rated the claim that 70% of teens are addicted", label="document"),
                 rp(source_id=news, passage="Lead author Dr. Ana Ruiz said the results do not show addiction.", label="reporting", source_name="Example News", tells="The lead author says it doesn't show addiction \u2014 per a news story."),
                 ("web_search", {"query": "Stanford teen phone survey raw data", "purpose": "find", "part_id": "P2"}),
                 ("set_document", {"doc_id": "D1", "status": "found", "where_found": "issuer", "reason": "The paper is on Stanford's own site."}),
                 ("set_document", {"doc_id": "D2", "status": "out_of_reach", "holder": "The study's authors", "how_to_get": "Email the lead author to ask for the data.", "reason": "The raw answers aren't published."}),
                 ("set_document", {"doc_id": "D3", "status": "doesnt_exist", "reason": "No press release."}),
                 ("set_document", {"doc_id": "D3", "status": "not_found", "reason": "No press release turned up."}),
                 ("set_document", {"doc_id": "D3", "status": "not_found", "reason": "No press release turned up.", "searched": "Stanford's news site for the teen phone study"}),
                 ("finish_gathering", {}),
                 ("web_search", {"query": "Stanford teen phone study addiction measure", "purpose": "disprove", "part_id": "P1"}),
                 ("web_search", {"query": "Stanford teens 70% phones figure", "purpose": "disprove", "part_id": "P2"}),
                 ("web_search", {"query": "teen smartphone overuse research", "purpose": "other_framing", "part_id": "P1"}),
                 ("finish_gathering", {})]
        name, inp = steps[min(turn, len(steps) - 1)]
        return msg(model, name, inp)
    raise AssertionError("unexpected agent: " + system[:60])

def fake_create(**kw):
    calls["n"] += 1
    model = kw["model"]
    system = kw["system"] if isinstance(kw["system"], str) else kw["system"][0]["text"]
    tools = [t["name"] for t in kw.get("tools", [])]
    assert kw.get("tool_choice", {}).get("type") != "tool", "forced tool_choice is rejected by current models"
    key = tools[0] if len(tools) == 1 else system[:30]
    calls["by"][key] = calls["by"].get(key, 0) + 1
    calls["efforts"].setdefault(key, set()).add((model, ((kw.get("extra_body") or {}).get("output_config") or {}).get("effort")))
    if len(tools) == 1:
        return msg(model, tools[0], structured(kw, model, tools[0]))
    return agent(kw, model, system)

llm.client = lambda: type("C", (), {"messages": type("M", (), {"create": staticmethod(fake_create)})()})()

ok = 0
def expect(cond, m):
    global ok
    assert cond, m
    ok += 1
    print("  ok:", m)

# ---------- unit checks ----------
print("small pieces")
expect(tracer._split_terms('["P1", "P2"]') == ["P1", "P2"], "part ids sent as a JSON string are read")
pk = {"transcript": TRANSCRIPT, "caption": "Wake up parents #screentime"}
expect(extract.quote_found(pk, [], "70% of teens are addicted to their phones") == "transcript", "a quote that runs across two transcript lines is found (time marks ignored)")
expect(extract.quote_found(pk, [{"t": "0:01", "text": "70% OF TEENS ARE ADDICTED"}], "70% of teens are addicted") == "transcript", "transcript is checked first")
expect(extract.quote_found(pk, [{"t": "0:01", "text": "NEW STUDY: 7 IN 10 TEENS HOOKED"}], "7 in 10 teens hooked") == "on_screen", "on-screen text counts")
expect(extract.quote_found(pk, [], "teens are addicted to phones everywhere") == "", "words not in the video are not found")
expect(bool(extract.STITCH.search("one thing... another")) and bool(extract.STITCH.search("one … two")), "stitched quotes are caught")
expect(research.no_dash("Real \u2014 but not typical") == "Real, but not typical", "em dashes become commas in our own text")
expect(research.line_limit(1) == 28 and research.line_limit(2) == 14 and research.line_limit(3) == 9, "line limits keep Is it true at 42 words")

R = {"plan": {"parts": [{"id": "P1", "question": "q1", "about": "fact"}, {"id": "P2", "question": "q2", "about": "said"},
                        {"id": "P3", "question": "q3", "about": "fact"}], "disproof": []},
     "documents": [{"id": "D1", "part_ids": ["P3"], "name": "d", "status": "not_found", "reason": "r"}],
     "evidence": [{"id": "E1", "label": "reporting", "part_ids": ["P1"], "doc_id": "", "passage": "p", "name": "News"},
                  {"id": "E2", "label": "own_words", "part_ids": ["P2"], "doc_id": "", "passage": "p", "name": "Mayor"}]}
cid0 = db.create_check("https://example.com/unit", "https://example.com/unit", "WEB")
with steplog.step(cid0, "settle") as st:
    out = research.apply_settle_rules(st, R, {"parts": [
        {"part_id": "P1", "result": "documented", "line": "News says so.", "cites": ["E1"]},
        {"part_id": "P2", "result": "documented", "line": "The mayor said it.", "cites": ["E2"]},
        {"part_id": "P3", "result": "documented", "line": "Made up.", "cites": ["E9"]}]})
by = {p["part_id"]: p for p in out}
expect(by["P1"]["result"] == "reported_only", "Documented on reporting alone becomes Reported only")
expect(by["P2"]["result"] == "documented", "own words settle a part about what was said")
expect(by["P3"]["line"] == "" and by["P3"]["result"] == "nothing_found", "a line citing nothing real is removed")
R["parts"] = [{"part_id": "P1", "question": "q1", "about": "fact", "result": "reported_only", "line": "UNSUPPORTED says more.", "cites": ["E1"]},
              {"part_id": "P2", "question": "q2", "about": "said", "result": "documented", "line": "The mayor said it.", "cites": ["E2"]}]
cl0 = db.add_claim(cid0, 0, quote="q", claim="c", central=1, status="done")
research.support_check({"id": cid0}, {"id": cl0}, R)
expect(R["parts"][0]["line"] == "" and R["parts"][0]["result"] == "unsettled" and R["parts"][0]["removed_line"], "the support check removes an unsupported line, not softens it")
expect(R["parts"][1]["line"] == "The mayor said it." and R["parts"][1]["supported"], "a supported line stays")
for bad, res, want_line, want in [("UNSUPPORTED but fixable.", "reported_only", "News says so.", "reported_only"),
                                  ("UNSUPPORTED but fixable.", "documented", "News says so.", "reported_only"),
                                  ("UNSUPPORTED but fixable.", "contradicted", "News says so.", "unsettled"),
                                  ("UNSUPPORTED twice.", "reported_only", "", "unsettled")]:
    R["parts"] = [{"part_id": "P1", "question": "q1", "about": "fact", "result": res, "line": bad, "cites": ["E1"]}]
    research.support_check({"id": cid0}, {"id": cl0}, R)
    got = R["parts"][0]
    expect(got["line"] == want_line and got["result"] == want and bool(got["cites"]) == bool(want_line),
           f"unsupported {res} line, correction {'passes' if want_line else 'fails too'}: {want}, never raised")

capcid = db.create_check("https://example.com/cap", "https://example.com/cap", "WEB")
budget.set_cap(capcid, 0.01)  # Sonnet calls here cost $0.007 each
with budget.scope(capcid, "x"):
    llm.structured(config.FIND_MODEL, "You x", [{"type": "text", "text": "x"}], "record_headline_check", research.HEADCHECK_SCHEMA)
    llm.structured(config.FIND_MODEL, "You x", [{"type": "text", "text": "x"}], "record_headline_check", research.HEADCHECK_SCHEMA)
    try:
        llm.structured(config.FIND_MODEL, "You x", [{"type": "text", "text": "x"}], "record_headline_check", research.HEADCHECK_SCHEMA)
        capped = False
    except budget.BudgetError as e:
        capped = "cost cap" in e.public
budget.finish(capcid)
expect(capped, "a check stops its paid calls at its cost cap")

# ---------- the full check ----------
print("0.7 check, end to end")
cid = db.create_check("https://www.tiktok.com/@phonefacts/video/123", "https://www.tiktok.com/@phonefacts/video/123", "TT")
db.merge_check_data(cid, pipeline="0.7")
pipeline.run_check(cid)
check = db.get_check(cid)
claims = db.claims_for(cid)
claim = claims[0]
v = claim["data"]["v07"]
f = v["finding"]
expect(check["status"] == "done", f"check finished clean ({check['status']}, error={check['error']!r}, warnings={check['data'].get('warnings')})")
expect(check["data"]["version"] == config.VERSION_07 and check["data"]["pipeline"] == "0.7", "stamped 0.7")
expect(check["data"]["screen_text"] == [{"t": "0:01", "text": "70% OF TEENS ARE ADDICTED"}], "on-screen text saved once with its time mark")
expect(check["data"]["point"].startswith("Most teens") and check["data"]["also_heard"] == ["Screen time has doubled since 2019."], "the point and also heard are saved")
expect(claim["quote"] == QUOTE and claim["quote_verified"] == 1 and calls["by"]["record_the_claim"] == 2, "a stitched quote is sent back once, then found word for word")
expect(len(claims) == 1 and claim["status"] == "done" and claim["data"]["stage"] == "done", "one claim, done")

plan = v["plan"]
expect([p["id"] for p in plan["parts"]] == ["P1", "P2"] and calls["by"]["record_plan"] == 2, "plan: a part with no disproof test is sent back once")
expect(calls["inputs"]["record_plan"][0].count("EXACT WORDS") == 1 and "Parents need to wake up" not in calls["inputs"]["record_plan"][0]
       and "hooked" not in calls["inputs"]["record_plan"][0], "the planner sees only the quote and the plain claim")

chain = db.chain_for(claim["id"])
expect([h["kind"] for h in chain] == ["secondary", "secondary", "primary"], "chain: viral post, news story, the study")
expect(any(b for q, b in searched if b == "2023-01-01"), "the tracer searched for anything earlier before calling the origin")
o = v["origin"]
expect(o["status"] == "origin_confirmed" and not o["failed"] and o["cites"] == [3], "origin confirmed: four tests passed, primary bottom, earlier search logged (bad cites dropped)")
expect(o["what_changed"][0]["type"] == "number_changed" and f["who_said_it"].startswith("Stanford researchers"), "who said it and what changed")

docs = {d["id"]: d for d in v["documents"]}
expect(docs["D1"]["status"] == "found" and docs["D2"]["status"] == "out_of_reach" and docs["D3"]["status"] == "not_found", "every planned document has a status")
expect(docs["D3"]["searched"] and docs["D2"]["how_to_get"], "Not found says what was searched; Out of reach says how to get it")
ev = {e["id"]: e for e in v["evidence"]}
expect(list(ev) == ["E1", "E2", "E3"] and ev["E3"]["label"] == "reporting", "three passages recorded; the misquote and the fact-check-as-document were refused")
expect("\u2014" not in ev["E3"]["tells"], "no em dash in our notes")

parts = {p["part_id"]: p for p in f["is_it_true"]["parts"]}
expect(parts["P1"]["result"] == "contradicted" and parts["P2"]["result"] == "contradicted", "each part settled")
expect(parts["P2"]["line"] == "It found 31% met criteria for problematic use." and calls["by"]["record_settled_parts"] == 2, "a line over its word limit is sent back once")
expect(f["is_it_true"]["headline"] == "The study is real. It found 31%, not 70% addicted.", "headline shown (it agrees with every part)")
expect(research.is_it_true_words(f) <= 40, f"Is it true is {research.is_it_true_words(f)} words")
expect([h["ref"] for h in f["how_we_know"]] == ["S1", "S2", "S3", "E1", "E2", "E3"], "How we know lists the chain and every passage")
expect([h["label"] for h in f["how_we_know"]][:3] == ["reporting", "reporting", "document"], "chain steps get source labels")
expect(f["how_we_know"][3]["what"] == "The Stanford study itself", "each passage says in a few words what its source is")
expect(f["how_we_know"][4]["what"] == "", "a passage recorded without it has none")
expect(len(f["what_would_settle_it"]) == 3 and f["what_would_settle_it"][1]["status_name"] == "Out of reach", "What would settle it shows each document")
expect("what_you_can_do" not in f and calls["by"]["record_writing"] == 1, "no 'What you can do' (SOP 0.7.2); the writer only writes Keep asking")
expect(research.unexplained_acronyms("The GBI says 60 searches. The FBI wasn't involved.") == ["GBI", "FBI"]
       and research.unexplained_acronyms("The Georgia Bureau of Investigation (GBI) says so. The GBI audit isn't public.") == []
       and research.unexplained_acronyms("Act II passed the US House.") == [], "acronyms a beginner wouldn't know are caught")
expect(all(p.endswith(research.BEGINNER) for p in (research.PLAN_SYSTEM, research.ORIGIN_SYSTEM, research.GATHER_SYSTEM,
                                                   research.SETTLE_SYSTEM, research.POINT_SYSTEM, research.WRITE_SYSTEM)),
       "every prompt that writes words the reader sees has the beginner rule")
expect(len(f["keep_asking"]) == 2 and "\u2014" not in json.dumps(f["keep_asking"], ensure_ascii=False), "two Keep asking questions, em dashes removed")
expect(claim["verdict"] == "" and claim["ending"] == "origin_found", "no true/false verdict")

print("rules the code enforces")
judge_in = calls["inputs"]["record_settled_parts"][0]
expect("PART P1" in judge_in and "Shocking" not in judge_in and "hooked" not in judge_in and "@phonefacts" not in judge_in,
       "the judge sees only questions, passages and statuses: no articles, no point, no creator")
point_in = calls["inputs"]["record_headline"][0]
expect("Most teens are hooked" in point_in, "the point comes back only in Step 9")
for key in ("record_plan", "record_settled_parts", "record_headline"):
    expect(calls["efforts"][key] == {(config.PLAN_MODEL if key == "record_plan" else config.JUDGE_MODEL if key == "record_settled_parts" else config.POINT_MODEL, "high")},
           f"{key}: Opus with effort high")
expect(calls["efforts"]["record_the_claim"] == {(config.FIND_MODEL, None)} and calls["efforts"]["record_screen_text"] == {(config.SCREEN_MODEL, None)},
       "Sonnet finds the claim, Haiku reads the screen")

steps = db.steps_for(cid)
names = [(s["name"], s["attempt"]) for s in steps]
expect(names == [("intake", 1), ("capture", 1), ("read_screen", 1), ("find_claim", 1), ("plan", 1), ("trace", 1), ("decide_retry", 1),
                 ("keep_better", 1), ("confirm_origin", 1), ("gather_docs", 1), ("settle", 1), ("support_check", 1), ("point", 1),
                 ("headline_check", 1), ("write", 1), ("final_checks", 1)], f"every step recorded in order: {[n for n, _ in names]}")
expect(all(s["status"] == "done" for s in steps), "every step finished")
rules = {}
for s in steps:
    for r in s["rules"]:
        rules.setdefault(r["id"], []).append(r["ok"])
for rid in ("plan_before_search", "earlier_search_first", "gather_passage_word_for_word", "no_factcheck_document", "doesnt_exist_needs_holder",
            "not_found_says_what", "line_length", "line_supported", "headline_agrees_with_parts", "final_lines_cited", "quote_found_word_for_word",
            "disproof_search_run", "origin_confirmed_needs", "judge_sees_evidence_only"):
    expect(rid in rules, f"rule recorded: {rid} {rules.get(rid)}")
expect(False in rules["gather_passage_word_for_word"] and True in rules["gather_passage_word_for_word"], "receipt check: the pass and the rejection are both recorded")
expect(rules["earlier_search_first"] == [False], "pushed back once to search earlier dates")
expect(all(r in steplog.RULES for r in rules), f"every recorded rule has plain words: {[r for r in rules if r not in steplog.RULES]}")
cost = check["data"]["cost"]
expect(abs(sum(s["usd"] for s in steps) - cost["usd"]) < 1e-6, f"step costs add up to the check's cost (${cost['usd']:.3f})")
expect(set(cost["stages"]) >= {"screen", "extract", "plan", "trace", "origin", "gather", "settle", "support", "point", "point_check", "write"},
       f"cost split by stage: {sorted(cost['stages'])}")
gath = next(s for s in steps if s["name"] == "gather_docs")
expect(any(e["tool"] == "record_passage" for e in db.audit_for(cid) if e["step_id"] == gath["id"]), "the gatherer's calls are logged under its step")
expect({x["engine"] for x in db.searches_for(cid)} >= {"gather:find", "gather:disprove", "gather:other_framing"}, "searches frozen with their purpose")

print("retry keeps the better ending")
cidb = db.create_check("https://www.tiktok.com/@x/video/9", "https://www.tiktok.com/@x/video/9", "TT")
clb = db.add_claim(cidb, 0, quote="Screen time has doubled since 2019.", claim="Screen time has doubled since 2019", central=1, status="queued")
res, earlier, attempts = tracer.trace_claim_07(db.get_check(cidb), db.get_claim(clb), TRANSCRIPT, "A number with no source.")
chain_b = db.chain_for(clb)
expect([a["result"]["ending"] for a in attempts] == ["unsupported_assertion", "stopped"], "the first ended at an article, so it retried")
expect(res["ending"] == "unsupported_assertion" and len(chain_b) == 1 and chain_b[0]["source_name"] == "Example Blog",
       "the retry ended worse, so the first chain was put back")
kb = next(s for s in db.steps_for(cidb) if s["name"] == "keep_better")
expect(kb["output"]["used"] == "first", "keep_better says which trace was kept")

print("routes")
from backend import server
cl = server.app.test_client()
cl.post("/api/check/login", json={"password": "test-password-123"})
r = cl.get(f"/api/check/{cid}").get_json()
item = next(x for x in cl.get("/api/checks").get_json()["checks"] if x["id"] == cid)
expect(item["central"]["headline"] == f["is_it_true"]["headline"], "the home list shows the 0.7 headline (there is no verdict)")
expect(r["claims"][0]["data"]["v07"]["finding"]["is_it_true"]["headline"], "the check API returns the finding")
old = db.create_check("https://www.tiktok.com/@old/video/5", "https://www.tiktok.com/@old/video/5", "TT")
db.update_check(old, status="done")
pipeline.submit = lambda job: None  # don't run it
d = cl.post("/api/check", json={"url": "https://www.tiktok.com/@old/video/5"}).get_json()
expect(d.get("duplicate"), "the same video without 0.7 is a duplicate")
d = cl.post("/api/check", json={"url": "https://www.tiktok.com/@old/video/5", "pipeline": "0.7"}).get_json()
expect(not d.get("duplicate") and db.get_check(d["id"])["data"]["pipeline"] == "quick",
       "older app builds asking for 0.7 get the quick check (SOP 0.8: the full research is Dig deeper)")
d = cl.post(f"/api/check/{old}/retry", json={"pipeline": "0.7"}).get_json()
expect(db.get_check(d["id"])["data"]["pipeline"] == "0.7", "Run again with 0.7")
db.update_check(d["id"], status="done")  # a retry while the last one still runs would just reopen it
d = cl.post(f"/api/check/{old}/retry", json={}).get_json()
expect(not (db.get_check(d["id"])["data"] or {}).get("pipeline"), "a plain retry keeps the old research")
expect(cl.post(f"/api/check/{cid}/claims/{claim['id']}/trace").status_code == 409, "re-tracing one claim is refused on 0.7 checks")
js = cl.get("/js/check.js").data.decode()
expect("Run again with 0.7 (test)" in js and "renderV07" in js, "check page: Run again with 0.7 and the finding")
s = cl.get(f"/api/check/{cid}/steps").get_json()
expect(len(s["steps"]) == len(steps) and s["rules"]["line_supported"]["by"] == "code", "audit API serves the 0.7 steps and rules")
dl = cl.get(f"/api/check/{cid}/steps?download=1")
expect("attachment" in dl.headers.get("Content-Disposition", "") and dl.get_json()["finding"][0]["v07"]["finding"], "Download gives the whole record as a file, finding included")
page = cl.get(f"/check/audit/{cid}").data
expect(b"read_screen" in page and b"keep_better" in page and b"headline_check" in page, "audit page names the new steps")
for p in ("/js/check.js", "/css/check.css"):
    expect("\u2014" not in cl.get(p).data.decode(), f"no em dashes in {p}")
prompts = [research.PLAN_SYSTEM, research.ORIGIN_SYSTEM, research.GATHER_SYSTEM, research.SETTLE_SYSTEM, research.SUPPORT_SYSTEM,
           research.POINT_SYSTEM, research.HEADCHECK_SYSTEM, research.WRITE_SYSTEM, extract.SYSTEM_07, extract.SCREEN_SYSTEM, tracer.SYSTEM_07]
expect(not any("\u2014" in p for p in prompts), "no em dashes in any 0.7 prompt")

print("finishing a check that stopped at its cost cap")
before_steps = len(db.steps_for(cid))
v_saved = dict(v); v_saved.pop("finding", None); v_saved.pop("point", None)
db.merge_claim_data(claim["id"], v07=v_saved, stage="stopped")
db.update_claim(claim["id"], status="stopped")
db.merge_check_data(cid, warnings=["Stopped early: This check reached its $1.00 cost cap, so it stopped early."])
db.update_check(cid, status="partial", error="This check reached its $1.00 cost cap, so it stopped early.")
searches_before = len(searched)
expect(pipeline.finish_problem(cid) == "", "a check stopped after its research can be finished")
r = cl.post(f"/api/check/{cid}/finish")
expect(r.status_code == 200 and db.get_check(cid)["status"] == "queued", "finish is queued")
pipeline.finish_check_07(cid)  # what the worker runs
check = db.get_check(cid)
claim = db.claims_for(cid)[0]
expect(check["status"] == "done" and not check["error"] and not check["data"]["warnings"], f"finished clean ({check['status']}, {check['error']!r})")
expect(claim["status"] == "done" and claim["data"]["v07"]["finding"]["is_it_true"]["headline"], "the finding is written")
new = [s["name"] for s in db.steps_for(cid)][before_steps:]
expect(new[:3] == ["point", "headline_check", "write"] and "trace" not in new and "gather_docs" not in new and len(searched) == searches_before,
       f"only steps 9 to 11 ran again, nothing searched: {new}")
expect(cl.post(f"/api/check/{cid}/finish").status_code == 409, "a finished check can't be finished again")
budget.set_cap(cid, 1.0)
budget._ledgers[cid] = {"version": "", "usd": 0.99, "stages": {}}
budget.set_cap(cid, max(config.CHECK_CAP_USD, budget.spent(cid) + config.FINISH_RESERVE_USD))
expect(abs(budget._caps[cid] - 1.19) < 1e-9, "after the research, the cap moves up just enough to write the answer")
budget.finish(cid)

if os.environ.get("V07_DUMP"):  # the check as the page gets it, for a screenshot harness
    with open(os.environ["V07_DUMP"], "w") as fh:
        json.dump(cl.get(f"/api/check/{cid}").get_json(), fh)

print(f"\nALL {ok} V0.7 CHECKS PASSED · {calls['n']} scripted Claude calls")

if "--serve" in sys.argv:
    print("serving on http://127.0.0.1:5078  check id:", cid)
    server.app.run(host="127.0.0.1", port=5078, debug=False)
