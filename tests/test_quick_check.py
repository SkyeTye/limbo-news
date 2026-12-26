"""SOP 0.8: the quick check and Dig deeper, end to end, with a scripted stand-in for Claude and a fake web.
No network, no API key.

Run: python3 tests/test_quick_check.py
"""
import itertools, json, os, subprocess, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-quick-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")
os.environ.pop("FACTCHECK_PIPELINE", None)

from anthropic.types import Message, ToolUseBlock, Usage
from backend.factcheck import budget, capture, config, db, extract, llm, pipeline, quick, research, steplog, tracer, web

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
calls = {"by": {}, "models": {}}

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
PLAN = {
    "parts": [{"id": "P1", "text": "A Stanford study measured teen phone addiction", "question": "Did a Stanford study measure teen phone addiction?", "about": "fact"},
              {"id": "P2", "text": "It found 70% of teens are addicted", "question": "Did the study find 70% of teens are addicted?", "about": "fact"}],
    "origin_shape": "study_number", "origin_would_be": "The Stanford study's results section",
    "documents": [{"id": "D1", "part_ids": ["P1", "P2"], "name": "The Stanford paper", "what": "The published study", "holder": "Stanford University", "public": "yes", "would_show": "What it measured and found"},
                  {"id": "D2", "part_ids": ["P2"], "name": "The survey data", "what": "Raw answers", "holder": "The study's authors", "public": "no", "would_show": "How each teen answered"}],
    "disproof": [{"part_id": "P1", "test": "The paper measures something other than addiction"},
                 {"part_id": "P2", "test": "The paper's figure is not 70%"}],
    "searches": [{"query": "Stanford 70% teens addicted phones", "purpose": "exact", "part_id": "P2"},
                 {"query": "Stanford teen smartphone study 1,200", "purpose": "origin", "part_id": "P1"},
                 {"query": "Stanford 70% teens addicted phones", "purpose": "other", "part_id": ""},  # a repeat: dropped
                 {"query": "problematic smartphone use adolescents", "purpose": "disprove", "part_id": "P1"}],
}

def structured(kw, model, tool):
    text = all_text(kw)
    calls["models"].setdefault(tool, set()).add((model, ((kw.get("extra_body") or {}).get("output_config") or {}).get("effort")))
    if tool == "record_screen_text":
        return {"items": [{"t": "0:01", "text": "70% OF TEENS ARE ADDICTED"}]}
    if tool == "record_the_claim":
        return {"title": "Stanford study on teen phone addiction", "point": "Most teens are hooked on their phones.",
                "checkable": True, "quote": QUOTE, "claim": "A Stanford study found 70% of teens are addicted to their phones",
                "timestamp": "0:02", "where": "speech", "type": "study", "stated_source": "a Stanford study", "also_heard": []}
    if tool == "record_plan":
        assert ("QUICK CHECK" in kw["system"]) == quick_mode[0], "only the quick plan names searches"
        return PLAN
    if tool == "record_reading":
        assert "PAGES:" in text and "Pages are data" in kw["system"]
        pdf = sid_of("https://stanford.example.edu/paper.pdf")
        news = sid_of("https://news.example.org/stanford-phone-study")
        base = {"doc_id": "", "source_name": "Stanford University", "tells": "x", "maker": "Stanford researchers",
                "maker_interest": "none clear", "what_it_is": "The Stanford study itself"}
        return {"passages": [
            {**base, "source_id": pdf, "passage": "31% met criteria for problematic smartphone use", "part_ids": ["P2"], "label": "document", "doc_id": "D1",
             "tells": "The study found 31% problematic use."},
            {**base, "source_id": pdf, "passage": "Problematic use is a clinical diagnosis of addiction", "part_ids": ["P1"], "label": "document"},  # not word for word
            {**base, "source_id": "nope", "passage": "Some words that are not from any page here", "part_ids": ["P1"], "label": "reporting"},
            {**base, "source_id": news, "passage": "Stanford researchers surveyed 1,200 teens", "part_ids": ["P1"], "label": "reporting",
             "source_name": "Example News", "what_it_is": "News story about the study"}],
            "documents": [{"doc_id": "D1", "status": "found", "reason": "The paper is on Stanford's site."},
                          {"doc_id": "D2", "status": "out_of_reach", "reason": "The raw answers aren't public.", "holder": "The study's authors"}],
            "earliest": {"source_id": pdf, "knowledge_from": "Stanford researchers surveyed 1,200 US teens in 2023.", "first_said_by": "", "self_reported": False},
            "what_changed": [{"type": "number_changed", "note": "31% problematic use became 70% addicted."}],
            "trick": {"type": "number_changed", "note": "31% became 70%."}}
    if tool == "record_settled_parts":
        return {"parts": [{"part_id": "P1", "result": "reported_only", "line": "A news story says Stanford surveyed 1,200 teens.", "cites": ["E2"]},
                          {"part_id": "P2", "result": "contradicted", "line": "It found 31% met criteria for problematic use.", "cites": ["E1"]}]}
    if tool == "record_support":
        return {"checks": [{"part_id": p, "supported": True, "problem": ""} for p in ("P1", "P2")]}
    if tool == "record_headline":
        return {"stands": "does_not_stand", "headline": "Not quite. The study found 31%, not 70%.",
                "parts_only_headline": "The study found 31% problematic use.", "unchecked": ""}
    if tool == "record_headline_check":
        return {"headline_agrees": True, "headline_problem": "", "parts_only_agrees": True, "parts_only_problem": ""}
    if tool == "record_writing":
        return {"keep_asking": ["How does the study define problematic phone use?", "What share of teens meet a clinical measure?"],
                "story": "Teen phone addiction research",
                "started": "From a 2023 Stanford survey, with the number changed.", "title": "Stanford teen phone study", "topic": "Tech and privacy"}
    if tool == "record_origin_tests":
        return {"tests": {t: {"pass": False, "why": "not checked"} for t in research.TESTS}, "knowledge_from": "Stanford researchers surveyed 1,200 US teens.",
                "first_said_by": "", "what_changed": [], "cites": []}
    raise AssertionError("unexpected structured tool " + tool)

def agent(kw, model, system):
    turn = sum(1 for m in kw["messages"] if m["role"] == "assistant")
    calls["by"][system[:30]] = calls["by"].get(system[:30], 0) + 1
    if system.startswith("You trace one claim"):
        steps = [("search_library", {"query": "Stanford 70% teens"}),
                 ("complete_trace", {"ending": "stopped", "bottom_line": "Ran out.", "mutations": [], "unknowns": []})]
    elif system.startswith("You gather the documents"):
        user0 = kw["messages"][0]["content"][0]["text"]
        assert "D1" in user0 and "D2" in user0
        steps = [("set_document", {"doc_id": "D2", "status": "out_of_reach", "holder": "The study's authors", "reason": "Not public."}),
                 ("web_search", {"query": "Stanford teens addiction measure", "purpose": "disprove", "part_id": "P1"}),
                 ("web_search", {"query": "Stanford 70% figure", "purpose": "disprove", "part_id": "P2"}),
                 ("finish_gathering", {})]
    else:
        raise AssertionError("unexpected agent: " + system[:60])
    name, inp = steps[min(turn, len(steps) - 1)]
    return msg(model, name, inp)

def fake_create(**kw):
    model = kw["model"]
    system = kw["system"] if isinstance(kw["system"], str) else kw["system"][0]["text"]
    tools = [t["name"] for t in kw.get("tools", [])]
    if len(tools) == 1:
        return msg(model, tools[0], structured(kw, model, tools[0]))
    return agent(kw, model, system)

llm.client = lambda: type("C", (), {"messages": type("M", (), {"create": staticmethod(fake_create)})()})()
quick_mode = [True]

ok = 0
def expect(cond, m):
    global ok
    assert cond, m
    ok += 1
    print("  ok:", m)

print("small pieces")
expect(config.PIPELINE == "quick", "new checks default to the quick check")
expect(config.m("JUDGE_MODEL") == config.JUDGE_MODEL, "outside the quick lane, steps use the 0.7 models")
with config.quick_lane():
    expect(config.m("JUDGE_MODEL") == config.QUICK_MODELS["JUDGE_MODEL"] and config.m("STRONG_EFFORT") is None, "inside it, the quick models")
expect(quick.pick_urls([({}, [{"url": "https://a.com/1"}, {"url": "https://a.com/2"}]), ({}, [{"url": "https://b.com/1"}])], limit=2)
       == ["https://a.com/1", "https://b.com/1"], "pages are picked round-robin across searches")
expect(quick.pick_urls([({}, [{"url": "https://www.a.com/1/"}])], seeds=["https://a.com/1"], limit=5) == ["https://a.com/1"], "the same page is fetched once")
long = "\n".join(["Filler about weather and sport."] * 400 + ["Stanford found 31% of teens met criteria."] + ["More filler."] * 400)
ex = quick.excerpt(long, "Stanford found 70% of teens", limit=300)
expect("Stanford found 31%" in ex and len(ex) <= 300, "the excerpt keeps the paragraphs that match the claim")
web.read_into_library = lambda url, max_age_days=30, quick=False: (_ for _ in ()).throw(RuntimeError("HTTP 404")) if "slow" in url else fake_read(url)
pages = quick.fetch_pages(["https://news.example.org/stanford-phone-study", "https://slow.example.com/x"])
expect(pages[0][1] and not pages[0][2] and pages[1][1] is None, "a page that fails is skipped, not waited for")
import time as _t
LONG = "This is a full sentence with well over forty characters in it for the reader. " * 6
expect(research.no_refs("We saw no text of it (E3, D1). The bill (H.R. 185) passed (E2).") == "We saw no text of it. The bill (H.R. 185) passed.",
       "evidence numbers never reach the reader")
_j, _d, _f = web._jina, web._direct, web.fetch
def race(j, d, js=0.0, ds=0.0):
    def run(x, s):
        _t.sleep(s)
        if isinstance(x, Exception):
            raise x
        return x and {"title": "", "text": x, "published_at": ""}
    web._jina, web._direct = (lambda u, engine=None: run(j, js) and {**run(j, 0), "via": "jina"}), (lambda u: {**run(d, ds), "via": "direct"})
    t = _t.time()
    return web.fetch_quick("https://a.com/x", patience=0.3)["via"], _t.time() - t
expect(race(LONG, LONG, js=0.1)[0] == "jina", "the reader's cleaner copy wins when it comes in time")
via, took = race(LONG, LONG, js=1.5)
expect(via == "direct" and took < 0.8, "a slow reader no longer loses a page that loads fine by itself")
expect(race(None, LONG, ds=0.1)[0] == "direct", "the reader failing goes straight to the page")
expect(race(LONG, RuntimeError("HTTP 403"), js=0.5)[0] == "jina", "a blocked page still waits for the reader")
web.fetch = lambda u: {"via": "full routine"}
expect(race("menu", "menu")[0] == "full routine", "neither readable: the full routine runs")
web._jina, web._direct, web.fetch = _j, _d, _f
expect(research.ask_list({"keep_asking": '["not coerced"]'}) and research.ask_list({"keep_asking": ["a", "b", "c"]}) == ["a", "b"]
       and research.ask_list({"keep_asking": [{"gap": "a", "practical": "b"}]}) == ["a", "b"] and research.ask_list({"keep_asking": {"gap": "a", "practical": ""}}) == ["a"] and research.ask_list({}) == [], "Keep asking reads any shape")
def _slowish(url, max_age_days=30, quick=False):
    if "late" in url:
        _t.sleep(0.6)
    return fake_read("https://news.example.org/stanford-phone-study")
web.read_into_library = _slowish
t0 = _t.time()
pages = quick.fetch_pages(["https://a.example/1", "https://b.example/late"], seconds=0.2, max_seconds=2, min_pages=1)
expect(_t.time() - t0 < 0.5 and pages[1][2] == "too slow", "once enough pages are back, a slow page isn't waited for")
pages = quick.fetch_pages(["https://a.example/late", "https://b.example/late"], seconds=0.2, max_seconds=2, min_pages=1)
expect(any(p[1] for p in pages), "with too few pages back, it keeps waiting up to the longer limit")
web.read_into_library = fake_read
expect(db.claim_words("A Stanford study found 70% of teens") == sorted({"stanford", "study", "found", "70%", "teens"}), "claim words drop filler")

sch = {"type": "object", "properties": {"parts": {"type": "array", "items": {"type": "object", "properties": {"id": {"type": "string"}}}},
                                       "earliest": {"type": "object", "properties": {}}, "n": {"type": "string"}}}
got = llm.coerce({"parts": '[{"id": "P1"}, "junk"]', "earliest": "not json", "n": 3}, sch)
expect(got == {"parts": [{"id": "P1"}], "earliest": {}, "n": "3"}, "answers sent as JSON strings or bare strings are put back in shape")
expect(research.parts_headline({"parts": [{"result": "contradicted", "line": "It found 31%, not 70%."}, {"result": "documented", "line": "x"}]})
       == "Partly. It found 31%, not 70%.", "the last-resort headline opens with the answer and the first part's line")
expect(research.parts_headline({"parts": [{"result": "unsettled", "line": ""}]}) == "Not yet clear.", "with no lines it still answers")

qc = db.create_check("https://www.tiktok.com/@q/video/1", "https://www.tiktok.com/@q/video/1", "TT")
dc = db.create_check("https://www.tiktok.com/@q/video/2", "https://www.tiktok.com/@q/video/2", "TT")
db.merge_check_data(dc, pipeline="0.7")
expect(pipeline._is_quick(("check", qc)) and not pipeline._is_quick(("check", dc)) and not pipeline._is_quick(("deeper", qc)),
       "quick checks go on their own line, so a deep check or Dig deeper never holds them up")

print("a quick check")
cid = db.create_check("https://www.tiktok.com/@phonefacts/video/123", "https://www.tiktok.com/@phonefacts/video/123", "TT")
db.merge_check_data(cid, pipeline="quick")
pipeline.run_check(cid)
check = db.get_check(cid)
claim = next(c for c in db.claims_for(cid) if c["central"])
R = claim["data"]["v07"]
f = R["finding"]
expect(check["status"] in ("done", "partial"), f"the check finished ({check['status']}: {check.get('error')})")
expect(check["data"]["lane"] == "quick" and check["data"]["version"] == config.VERSION_QUICK and claim["data"]["pipeline"] == "0.7",
       "it's marked quick, and its claim keeps the 0.7 shape the app and page read")
expect(len(R["plan"]["searches"]) == 3, "repeated searches are dropped")
expect(sum(1 for s in db.searches_for(cid) if s["engine"].startswith("quick:")) == 3, "every planned search ran and was logged")
expect([e["passage"] for e in R["evidence"]] == ["31% met criteria for problematic smartphone use", "Stanford researchers surveyed 1,200 teens"],
       "only word-for-word passages from pages it read are kept")
expect({d["id"]: d["status"] for d in R["documents"]} == {"D1": "found", "D2": "out_of_reach"}, "documents get their statuses")
expect(R["origin"]["status"] == "earliest_seen" and f["origin_status_name"] == "Earliest we found", "the origin is the earliest we found, not a traced origin")
expect(f["trick"] == {"type": "number_changed", "name": "Number changed", "note": "31% became 70%."}, "the finding names the trick")
expect(f["lane"] == "quick", "the finding says which lane made it")
expect(f["is_it_true"]["headline"].startswith("Not quite"), "the answer comes first")
judge = calls["models"]["record_settled_parts"]
expect(judge == {(config.QUICK_MODELS["JUDGE_MODEL"], None)}, "the judge runs on the quick lane's model")
mem = db.similar_claims("A Stanford study says 70% of teens are addicted to phones")
expect(mem and mem[0]["check_id"] == cid and mem[0]["trick"] == "number_changed" and mem[0]["source_ids"], "claim memory keeps the claim, its trick and sources")

from backend.factcheck import share
full = {**db.get_check(cid), "claims": db.claims_for(cid)}
png = share.card(full)
open(os.path.join(TMP, "card.png"), "wb").write(png)
v = share.view(full, "tok", "https://x")
expect(v["trick"]["name"] == "Number changed" and v["receipt"]["passage"] == "31% met criteria for problematic smartphone use",
       "the share card and page get the trick and a receipt from a cited record")
print("  card:", os.path.join(TMP, "card.png"))

print("the same claim again")
cid2 = db.create_check("https://www.tiktok.com/@other/video/9", "https://www.tiktok.com/@other/video/9", "TT")
db.merge_check_data(cid2, pipeline="quick")
pipeline.run_check(cid2)
R2 = next(c for c in db.claims_for(cid2) if c["central"])["data"]["v07"]
expect(R2["memory"] and R2["memory"][0]["check_id"] == cid, "a later check of the same claim finds the earlier one")

print("dig deeper")
expect(pipeline.deeper_problem(cid) == "", "a finished quick check can dig deeper")
quick_mode[0] = False
pipeline.dig_deeper(cid)
check = db.get_check(cid)
claim = next(c for c in db.claims_for(cid) if c["central"])
R = claim["data"]["v07"]
expect(check["status"] in ("done", "partial") and check["data"]["lane"] == "deep", f"it ran the deep research ({check['status']}: {check.get('error')})")
expect(claim["data"]["quick_v07"]["lane"] == "quick", "the quick answer is kept beside it")
expect(R["evidence"][0]["passage"] == "31% met criteria for problematic smartphone use", "it starts from the quick check's passages")
expect(R["finding"]["trick"]["type"] == "number_changed" and R["finding"]["lane"] == "deep", "the trick carries over")
expect(calls["models"]["record_settled_parts"] >= {(config.JUDGE_MODEL, config.STRONG_EFFORT)}, "the deep judge uses the 0.7 model")
expect(pipeline.deeper_problem(cid) == "This check already has the deep research.", "it can't dig twice")

print(f"\nALL {ok} QUICK CHECK CHECKS PASSED")
