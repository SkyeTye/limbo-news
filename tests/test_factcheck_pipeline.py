"""End-to-end pipeline test with a scripted stand-in for Claude and a fake web.
Uses the real Anthropic SDK message types, the real agent loop, tools, receipt
checks, database and API. No network, no API key.

Run: python3 tests/test_factcheck_pipeline.py   (add --serve to keep the app running on :5077 with the test data)
"""
import itertools, json, os, re, subprocess, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-pipe-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test",
                  FACTCHECK_PIPELINE="0.6.1")  # this file tests the 0.6.1 flow; new checks default to the quick check (SOP 0.8)

import threading, time
from anthropic.types import Message, ToolUseBlock, Usage
SLOW = "--slow" in sys.argv   # serve the app while the check runs slowly, to watch the live view
from backend.factcheck import capture, config, context, db, llm, pipeline, tracer, web

# ---------- fake web ----------
PAGES = {
    "https://dailyviral.example.com/teens-phones": ("Teens are hooked", "Daily Viral",
        "Shocking new numbers. A Stanford study shows 70% of teens are addicted to their phones, [according to researchers](https://news.example.org/stanford-phone-study). Experts are alarmed."),
    "https://news.example.org/stanford-phone-study": ("Study looks at teen phone habits", "Example News",
        "PALO ALTO. Stanford researchers surveyed 1,200 teens and found that 31% met criteria for problematic phone use, a measure the authors call a warning sign rather than a diagnosis. The full paper is [here](https://stanford.example.edu/paper.pdf). Lead author Dr. Ana Ruiz said the results do not show addiction."),
    "https://stanford.example.edu/paper.pdf": ("Problematic smartphone use in US adolescents", "Stanford University",
        "Abstract. In a sample of 1,200 US adolescents surveyed in 2023, 31% met criteria for problematic smartphone use, and 70% reported checking their phone within five minutes of waking. Problematic use is not a clinical diagnosis of addiction."),
    "https://critic.example.com/op-ed": ("Stop calling it addiction", "Example Review",
        "Psychologist Dr. Lee Park wrote that calling everyday phone habits an addiction confuses a common habit with a disorder. Others disagree."),
}
def fake_read(url, max_age_days=30):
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
web.factcheck_leads = lambda q: ([{"url": "https://www.politifact.com/x", "publisher": "PolitiFact", "title": "Mostly False: 70% of teens addicted", "rating": "Mostly False"}],
                                 [{"url": "https://stanford.example.edu/paper.pdf", "link_text": "the study"}])
def fake_search(q, n=5):
    return [{"title": t, "url": u, "snippet": x[:150]} for u, (t, p, x) in PAGES.items() if any(w in x.lower() for w in q.lower().split())][:n]
tracer.web_search = fake_search

# ---------- fake capture (real frames from a generated video) ----------
vid = os.path.join(TMP, "v.mp4")
subprocess.run([capture.ffmpeg_bin(), "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=360x640:d=10", "-pix_fmt", "yuv420p", vid], check=True)
def fake_capture(url, frames_dir, progress=lambda s: None, on_update=lambda **kw: None, hint=None):
    if SLOW: progress("Fetching the post"); time.sleep(2)
    on_update(creator="@phonefacts", posted_at="2026-10-20", caption="Wake up parents #screentime",
              transcript="[0:02] A Stanford study shows 70% of teens are addicted to their phones.\n[0:06] Parents need to wake up.\n[0:08] Screen time has doubled since 2019.")
    if SLOW: time.sleep(3)
    progress("Watching the video")
    frames, _ = capture.extract_frames(vid, 10, frames_dir)
    return {"found": True, "platform": "TT", "creator": "@phonefacts", "title": "", "caption": "Wake up parents #screentime",
            "posted_at": "2026-10-20", "stats": {"views": 120000}, "comments": [], "duration": 10.0, "segments": [],
            "transcript": "[0:02] A Stanford study shows 70% of teens are addicted to their phones.\n[0:06] Parents need to wake up.\n[0:08] Screen time has doubled since 2019.",
            "transcript_source": "platform", "frames": frames, "warnings": []}
pipeline.capture.capture = fake_capture

# ---------- scripted Claude ----------
ids = itertools.count(1)
calls = {"n": 0, "max_breakpoints": 0, "rejections_seen": 0}

def msg(model, name, inp):
    return Message(id=f"msg_{next(ids)}", type="message", role="assistant", model=model,
                   content=[ToolUseBlock(id=f"tu_{next(ids)}", type="tool_use", name=name, input=inp)],
                   stop_reason="tool_use", stop_sequence=None, usage=Usage(input_tokens=2000, output_tokens=300))

def sid_of(url):
    s = db.get_source_by_url(url)
    return s["id"] if s else "missing"

def fake_create(**kw):
    calls["n"] += 1
    if SLOW: time.sleep(2.2)
    model = kw["model"]
    bp = sum(1 for m in kw["messages"] if isinstance(m["content"], list) for b in m["content"] if isinstance(b, dict) and "cache_control" in b)
    calls["max_breakpoints"] = max(calls["max_breakpoints"], bp)
    if any(t["name"] == "record_central_claim" for t in kw.get("tools", [])):
        assert kw.get("tool_choice", {}).get("type") != "tool", "forced tool_choice is rejected by current models"
        imgs = sum(1 for b in kw["messages"][0]["content"] if b.get("type") == "image")
        assert imgs >= 3, "frames were sent to Claude"
        assert imgs <= 10, "at most 10 frames for extraction"
        return msg(model, "record_central_claim", {"title": "Stanford study on teen phone addiction", "checkable": True,
            "quote": "A Stanford study shows 70% of teens are addicted to their phones.", "claim": "A Stanford study found 70% of teens are addicted to their phones",
            "timestamp": "0:02", "where": "speech", "type": "study", "stated_source": "a Stanford study"})
    system = kw["system"][0]["text"]
    user0 = kw["messages"][0]["content"][0]["text"]
    turn = sum(1 for m in kw["messages"] if m["role"] == "assistant")
    last = kw["messages"][-1]["content"]
    if any(isinstance(b, dict) and "REJECTED" in str(b.get("content", "")) for b in last):
        calls["rejections_seen"] += 1
    if system.startswith("You trace one claim"):
        if "Screen time" in user0.split("CLAIM TO TRACE:")[1][:200]:
            steps = [("web_search", {"query": "teen screen time doubled since 2019"}),
                     ("complete_trace", {"ending": "dead_end", "verdict": "no_origin_found", "confidence": "low", "bottom_line": "We could not find where this number comes from.", "video_vs_origin": "", "mutations": [], "unknowns": ["Any source for 'doubled'."]})]
        elif "A FIRST TRACER" in user0:  # the Opus retry continues the chain
            steps = [("read_source", {"url": "https://news.example.org/stanford-phone-study"}),
                     ("record_hop", {"source_id": sid_of("https://news.example.org/stanford-phone-study"), "passage": "Stanford researchers surveyed 1,200 teens and found that 31% met criteria for problematic phone use", "kind": "secondary", "source_type": "news_or_analysis", "source_name": "Src", "compare": "Reports 31% problematic use", "cites": "https://stanford.example.edu/paper.pdf", "mutation": "number_changed", "mutation_note": "Video says 70% addicted; this says 31% problematic use."}),
                     ("read_source", {"url": "https://stanford.example.edu/paper.pdf"}),
                     ("record_hop", {"source_id": sid_of("https://stanford.example.edu/paper.pdf"), "passage": "31% met criteria for problematic smartphone use, and 70% reported checking their phone within five minutes of waking", "kind": "primary", "source_type": "study_or_dataset", "source_name": "Src", "compare": "31% problematic use; 70% check phone soon after waking", "cites": "nothing", "mutation": "other", "mutation_note": "The 70% is about checking phones after waking, not addiction."}),
                     ("complete_trace", {"ending": "origin_found", "verdict": "stretched", "confidence": "high", "bottom_line": "The study is real, but it found 31% problematic use; the 70% is about checking phones after waking.", "video_vs_origin": "Video: 70% addicted. Study: 31% problematic use (not a diagnosis); 70% check their phone within five minutes of waking.", "mutations": [{"type": "number_changed", "note": "31% became 70%"}], "unknowns": []})]
        else:  # first Sonnet pass: one hop, one deliberate misquote, then stops
            steps = [("search_library", {"query": "Stanford 70% teens addicted phones"}),
                     ("factcheck_leads", {"query": "70% teens addicted phones Stanford"}),
                     ("web_search", {"query": "Stanford study 70% teens addicted phones"}),
                     ("read_source", {"url": "https://dailyviral.example.com/teens-phones"}),
                     ("record_hop", {"source_id": sid_of("https://dailyviral.example.com/teens-phones"), "passage": "Stanford proved 70 percent of teens are addicted", "kind": "secondary", "source_name": "Src", "compare": "x", "cites": "y", "mutation": "none", "mutation_note": ""}),
                     ("record_hop", {"source_id": sid_of("https://dailyviral.example.com/teens-phones"), "passage": "A Stanford study shows 70% of teens are addicted to their phones", "kind": "secondary", "source_type": "news_or_analysis", "source_name": "Src", "compare": "Repeats the 70% claim", "cites": "https://news.example.org/stanford-phone-study", "mutation": "none", "mutation_note": ""}),
                     ("complete_trace", {"ending": "stopped", "verdict": "no_origin_found", "confidence": "low", "bottom_line": "Ran out of budget.", "video_vs_origin": "", "mutations": [], "unknowns": []})]
        name, inp = steps[min(turn, len(steps) - 1)]
        return msg(model, name, inp)
    if system.startswith("You add context"):
        raise AssertionError("v0.6 has no context stage")
        central = next(c for c in db.claims_for(cid) if c["central"])
        steps = [("read_source", {"url": "https://critic.example.com/op-ed"}),
                 ("record_voice", {"claim_id": central["id"], "name": "Dr. Lee Park", "affiliation": "psychologist", "stance": "disputes", "quote": "calling everyday phone habits an addiction confuses a common habit with a disorder", "source_id": sid_of("https://critic.example.com/op-ed")}),
                 ("record_voice", {"claim_id": central["id"], "name": "Dr. Ana Ruiz", "affiliation": "Stanford, lead author", "stance": "qualifies", "quote": "Lead author Dr. Ana Ruiz said the results do not show addiction.", "source_id": sid_of("https://news.example.org/stanford-phone-study")}),
                 ("record_second_opinion", {"claim_id": central["id"], "publisher": "PolitiFact", "url": "https://www.politifact.com/x", "rating": "Mostly False", "agrees": "yes", "note": ""}),
                 ("complete_context", {"left_out": ["The study measured 'problematic use', which its authors say is not a diagnosis of addiction.", "The 70% figure is about checking phones after waking."], "bottom_line": "The video turns a real study into a bigger claim than the study makes."})]
        name, inp = steps[min(turn, len(steps) - 1)]
        return msg(model, name, inp)
    raise AssertionError("unexpected call: " + system[:60])

llm.client = lambda: type("C", (), {"messages": type("M", (), {"create": staticmethod(fake_create)})()})()

# ---------- run ----------
if SLOW:
    from backend import server  # importing starts the worker, which flags leftover queued checks; do it first
cid = db.create_check("https://www.tiktok.com/@phonefacts/video/123", "https://www.tiktok.com/@phonefacts/video/123", "TT")
if SLOW:
    for i in range(3):  # a few finished checks for the home list
        other = db.create_check(f"https://www.tiktok.com/@x/video/{i}", f"https://www.tiktok.com/@x/video/{i}", "TT"); db.update_check(other, status="done", title=f"Older check {i + 1}", creator="@someone")
    def later():
        time.sleep(6); pipeline.run_check(cid)
    threading.Thread(target=later, daemon=True).start()
    print("serving slow on http://127.0.0.1:5077  check id:", cid, flush=True)
    server.app.run(host="127.0.0.1", port=5077, debug=False)
    sys.exit(0)
pipeline.run_check(cid)
pipeline._archive_q.queue.clear() if hasattr(pipeline._archive_q, "queue") else None

check = db.get_check(cid)
claims = db.claims_for(cid)
central = next(c for c in claims if c["central"])
chain = db.chain_for(central["id"])
ok = 0
def expect(cond, m):
    global ok
    assert cond, m
    ok += 1
    print("  ok:", m)

print("pipeline")
expect(check["status"] in ("done", "partial"), f"check finished ({check['status']}, error={check['error']!r})")
expect(check["title"].startswith("Stanford study"), "title saved (no thesis in v0.6)")
expect(len(check["data"]["frames"]) >= 5, "frames saved for the report")
expect(central["verdict"] == "stretched" and central["ending"] == "origin_found" and central["confidence"] == "high", "central claim: the retry reached the origin")
expect([a["model"] for a in central["data"]["attempts"]] == [config.TRACE_MODEL, config.RETRY_MODEL], "first pass, then one retry (Sonnet with double budget since 0.6.1)")
expect([h["kind"] for h in chain] == ["secondary", "secondary", "primary"], "chain: viral post -> news story -> study")
expect(chain[1]["mutation"] == "number_changed", "mutation recorded on the hop where it happened")
expect([h["source_type"] for h in chain] == ["news_or_analysis", "news_or_analysis", "study_or_dataset"], "source types recorded on every hop")
expect(calls["rejections_seen"] >= 1, "misquoted passage was rejected and the agent saw the rejection")
expect(central["data"]["factchecks"][0]["rating"] == "Mostly False", "fact-check rating stored for later, not shown to the tracer")
expect(len(claims) == 1 and claims[0]["central"], "one central claim, nothing else extracted")
expect(chain[0]["source_name"] == "Src" and chain[0]["compare"], "each step has a source name and a one-line comparison")
expect(central["data"]["progress"]["steps"], "live activity feed saved")
expect(not db.voices_for(cid) and not db.second_opinions_for(cid), "no context stage (voices / second opinions) in v0.6")
expect(check["transcript"].startswith("[0:02]"), "transcript saved for line-by-line display")
expect(calls["max_breakpoints"] <= 1, "one rolling cache breakpoint in messages")
expect(len(db.audit_for(cid)) >= 10, f"research log has every step ({len(db.audit_for(cid))} entries)")
with db.conn() as c:
    expect(c.execute("select count(*) from citations").fetchone()[0] >= 2, "who-cites-whom edges")
cost = check["data"].get("cost") or {}
st = cost.get("stages", {})
expect(check["data"].get("version") == config.VERSION and cost.get("version") == config.VERSION, f"check stamped with version {config.VERSION}")
expect(check["data"]["models"]["extract"] == config.EXTRACT_MODEL == "claude-haiku-5-5", "Haiku finds the claim")
expect(set(st) >= {"extract", "trace", "retry"} and st["extract"]["model"] == config.EXTRACT_MODEL, f"cost split by stage: {sorted(st)}")
expect(st["extract"]["calls"] >= 1 and st["trace"]["calls"] >= 1 and st["retry"]["calls"] >= 1 and st["trace"]["input"] > 0, "calls and tokens counted per stage")
expect(abs(cost["usd"] - sum(v["usd"] for v in st.values())) < 1e-6 and cost["usd"] > 0, f"total = sum of stages (${cost['usd']:.4f})")

print("step records (audit page)")
steps = db.steps_for(cid)
names = [(x["name"], x["attempt"]) for x in steps]
expect(names == [("intake", 1), ("capture", 1), ("find_claim", 1), ("trace", 1), ("decide_retry", 1), ("trace", 2), ("result", 1)],
       f"one record per step, in order: {[n for n, _ in names]}")
expect(all(x["status"] == "done" and x["ended_at"] for x in steps), "every step finished and was timed")
byname = {(x["name"], x["attempt"]): x for x in steps}
expect(abs(sum(x["usd"] for x in steps) - cost["usd"]) < 1e-6, "step costs add up to the check's cost")
expect(byname[("find_claim", 1)]["settings"]["model"] == config.EXTRACT_MODEL and byname[("find_claim", 1)]["calls"] == 1, "claim finder: model and one call recorded")
expect("TRANSCRIPT" in byname[("find_claim", 1)]["input"]["text"] and byname[("find_claim", 1)]["input"]["frames"], "claim finder: what it saw is saved (text and frame list)")
expect({r["id"] for r in byname[("find_claim", 1)]["rules"]} >= {"checkable", "quote_in_text", "claim_25_words"}, "claim finder: its rules are recorded")
t1, t2 = byname[("trace", 1)], byname[("trace", 2)]
expect(t1["settings"]["model"] == config.TRACE_MODEL and t2["settings"]["read_limit"] == 2 * t1["settings"]["read_limit"], "trace settings: model and budgets per attempt")
expect("CLAIM TO TRACE" in t1["input"]["prompt"] and "A FIRST TRACER ALREADY WORKED ON THIS" in t2["input"]["prompt"], "trace prompts saved in full")
prompts = db.prompts_get([t1["settings"]["prompt"], t1["settings"]["tools"]])
expect(prompts[t1["settings"]["prompt"]]["text"] == tracer.SYSTEM, "the tracer's prompt is kept by version")
receipts = [r for x in (t1, t2) for r in x["rules"] if r["id"] == "receipt_word_for_word"]
expect(any(r["ok"] is False for r in receipts) and any(r["ok"] is True for r in receipts), "receipt check: passes and the rejection are both recorded")
ev_ids = {e["id"] for e in db.audit_for(cid) if e.get("step_id") in (t1["id"], t2["id"])}
expect(all(r.get("audit_id") in ev_ids for x in (t1, t2) for r in x["rules"] if r.get("audit_id")), "each tool-call rule points at its logged call")
expect(any(e["tool"] == "model_turn" for e in db.audit_for(cid)), "model turns logged with their tokens")
expect(t2["output"]["result"]["verdict"] == "stretched" and len(t2["output"]["chain"]) == 3, "trace output: verdict and chain")
dr = byname[("decide_retry", 1)]
expect(dr["output"]["retry"] is True and any(r["ok"] is False for r in dr["rules"]), "retry decision: the failed rule that started the retry")
expect(byname[("result", 1)]["output"]["used"] == "retry", "result: the retry's answer was used")
srch = db.searches_for(cid)
expect(srch and all(x["step_id"] in (t1["id"], t2["id"]) for x in srch) and any(x["engine"] == "factcheck_leads" for x in srch), f"search results frozen per step ({len(srch)})")
expect(all(len(e["result"]) <= db.AUDIT_CHARS for e in db.audit_for(cid)), "tool results kept in full (up to 100,000 characters)")

print("audit page + API")
os.environ.pop("SLOW", None)
from backend import server
cl = server.app.test_client()
expect(cl.get(f"/api/check/{cid}/steps").status_code == 401, "steps API needs sign-in")
cl.post("/api/check/login", json={"password": "test-password-123"})
r = cl.get(f"/api/check/{cid}/steps").get_json()
expect(len(r["steps"]) == 7 and all("events" in x for x in r["steps"]) and sum(len(x["events"]) for x in r["steps"]) == len(db.audit_for(cid)),
       "steps API: every logged call sits under its step")
expect(r["rules"]["receipt_word_for_word"]["by"] == "code" and r["rules"]["checkable"]["by"] == "model", "steps API: rules in plain words, with who checks them")
expect(r["prompts"] and r["others"] and r["others"][0]["this"], "steps API: prompts and other checks of the same video")
page = cl.get(f"/check/audit/{cid}")
expect(page.status_code == 200 and b"Audit" in page.data and b"/steps" in page.data, "audit page served at /check/audit/<id>")
expect(b"\xe2\x80\x94" not in page.data, "no em dashes in the audit page")
expect(cl.get(f"/check/{cid}").data.startswith(b"<!DOCTYPE html>") and b"check.js" in cl.get(f"/check/{cid}").data, "check page still served")
old_id = db.create_check("https://www.tiktok.com/@old/video/1", "https://www.tiktok.com/@old/video/1", "TT")
db.audit(old_id, "", "tracer:x:1", "web_search", {"query": "q"}, "- result")
r2 = cl.get(f"/api/check/{old_id}/steps").get_json()
expect(r2["steps"] == [] and len(r2["unassigned"]) == 1, "older checks without step records still show their research log")

print(f"\nALL {ok} PIPELINE CHECKS PASSED · {calls['n']} scripted Claude calls")

if "--serve" in sys.argv:
    from backend import server
    print("serving on http://127.0.0.1:5077  check id:", cid)
    server.app.run(host="127.0.0.1", port=5077, debug=False)
