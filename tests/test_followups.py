"""Search a check's pages, and follow-up questions answered from the check (SOP 0.7.8).
Run: python tests/test_followups.py   (no network, no Claude calls)"""
import os, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = tempfile.mkdtemp()
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db, followup, llm, pipeline, tracer

pipeline.submit = lambda job: None
from backend import server

ok = 0


def expect(cond, m):
    global ok
    if not cond:
        print("FAIL:", m)
        sys.exit(1)
    ok += 1
    print("  ok:", m)


web = server.app.test_client()
anon = server.app.test_client()
web.post("/api/check/login", json={"password": "test-password-123"})

# A finished check that read three pages: one in its chain, one with a recorded passage, one only read.
cid = db.create_check("https://www.tiktok.com/@a/video/9", "https://www.tiktok.com/@a/video/9", "tiktok")
db.update_check(cid, status="done")
policy = ("Clear Channel Outdoor uses anonymized mobile location data to estimate audiences. "
          "The billboards themselves do not contain cameras or collect any data from passing phones. "
          "Advertisers receive aggregated reports about how many people were tracked near a board.")
story = "Reporters found the company was tracking phones near billboards in 2016. Critics called it creepy."
other = "Nothing about billboards here. This page is about the Café Müller in Berlin and its opening hours."
s1, _ = db.save_source("https://clearchannel.example/privacy", policy, title="Privacy policy", publisher="Clear Channel")
s2, _ = db.save_source("https://news.example/billboards", story, title="Billboards are watching", publisher="Example News")
s3, _ = db.save_source("https://cafe.example/", other, title="Café", publisher="Cafe")
db.audit(cid, "", "gather", "read_source", {"url": "https://cafe.example/"}, "ok")
db.audit(cid, "", "gather", "read_source", {"url": "https://clearchannel.example/privacy"}, "ok")
finding = {"who_said_it": "Example News reported it first.", "started": "Example News, 2016.",
           "is_it_true": {"headline": "Partly. The tracking is real, but the billboard isn't what does it.", "parts": [
               {"part_id": "P1", "question": "Does the billboard track you?", "result": "contradicted", "result_name": "Contradicted",
                "line": "The policy says the boards collect nothing."}]},
           "how_we_know": [{"ref": "E1", "name": "Clear Channel", "url": "https://clearchannel.example/privacy", "source_id": s1,
                            "label": "document", "passage": "The billboards themselves do not contain cameras or collect any data from passing phones."},
                           {"ref": "S1", "name": "Example News", "url": "https://news.example/billboards", "source_id": s2,
                            "label": "reporting", "passage": "Reporters found the company was tracking phones near billboards in 2016."}],
           "what_would_settle_it": [{"id": "D1", "name": "Clear Channel privacy policy", "status": "found", "status_name": "Found",
                                     "reason": "Read on the company's site."}]}
db.add_claim(cid, 0, claim="Billboards are tracking your phone.", central=1, status="done", quote="",
             data={"pipeline": "0.7", "stage": "done", "v07": {"finding": finding, "evidence": [{"id": "E1", "source_id": s1}]}})

check = {**db.get_check(cid), "claims": db.claims_for(cid)}
expect(set(followup.check_source_ids(check)) == {s1, s3}, "the pages a check read come from its passages and its read log")


def hits(q):
    r = web.get(f"/api/check/{cid}/search", query_string={"q": q}).get_json()
    return r, [x["sentence"] for x in r["results"]]


r, s = hits("cameras")
expect(r["results"] and "cameras" in s[0] and r["results"][0]["ref"] == "E1", "a word finds its sentence, with the source's ref")
expect(r["results"][0]["location"] == policy.index("The billboards themselves"), "a result says where in the page it sits")
r, s = hits("track")
expect(any("tracked near a board" in x for x in s), "word endings are forgiven (track finds tracked)")
r, s = hits("camras")
expect(any("cameras" in x for x in s), "a small typo is forgiven")
r, s = hits("cafe muller")
expect(any("Müller" in x for x in s), "accents don't matter")
r, s = hits("billboard cameras")
expect(not r["partial"] and len(s) == 1, "every word must match, when some sentence has them all")
r, s = hits("billboard xylophone")
expect(r["partial"] and s, "with no sentence matching every word, the best partial matches come back, marked")
expect(anon.get(f"/api/check/{cid}/search?q=x").status_code == 401, "search needs a sign-in")
running = db.create_check("https://www.tiktok.com/@a/video/10", "https://www.tiktok.com/@a/video/10", "tiktok")
db.update_check(running, status="running")
expect(web.get(f"/api/check/{running}/search?q=x").status_code == 409, "a running check can't be searched yet")

# Follow-ups answered from the check
seen = {}


def fake_structured(model, system, content, tool, schema, max_tokens=4000, effort=None):
    seen["content"], seen["system"] = content, system
    if "weather" in content:
        return {"answer": "This check doesn't cover the weather.", "answered": False, "cites": [], "off_topic": True, "research_question": ""}
    if "fined" in content:
        return {"answer": "The check didn't look for fines. A court record would answer it.", "answered": False, "cites": [],
                "off_topic": False, "research_question": "Clear Channel fined for location tracking"}
    return {"answer": "No. Clear Channel's policy says the boards have no cameras — the data comes from phone apps.",
            "answered": True, "cites": ["E1", "P1", "Z9"], "off_topic": False, "research_question": ""}


llm.structured = fake_structured
a = web.post(f"/api/check/{cid}/followups", json={"question": "Do the billboards have cameras?"}).get_json()
expect(a["status"] == "answered" and a["answered"], "a follow-up is answered from the check")
expect("—" not in a["answer"], "the answer has no em dashes")
expect([c["ref"] for c in a["cites"]] == ["E1", "P1"], "only real refs are kept as citations")
expect(a["cites"][0]["source_id"] == s1 and a["cites"][0]["location"] >= 0, "a citation knows its page and where the words are")
expect("P1" in seen["content"] and "cameras" in seen["content"], "the answerer sees matching sentences from the pages read")
expect("Use only what is shown" in seen["system"], "the answerer is told to use only the check")
again = web.post(f"/api/check/{cid}/followups", json={"question": "do the billboards have cameras?"}).get_json()
expect(again["id"] == a["id"], "asking the same question again returns the saved answer")
w = web.post(f"/api/check/{cid}/followups", json={"question": "What's the weather?"}).get_json()
expect(not w["answered"] and not w["research_hint"], "an off-topic question gets no research offer")
f = web.post(f"/api/check/{cid}/followups", json={"question": "Was the company ever fined?"}).get_json()
expect(not f["answered"] and f["research_hint"], "an unanswered question offers research")
expect(web.post(f"/api/check/{cid}/followups", json={"question": "x"}).status_code == 400, "an empty question is refused")
lst = web.get(f"/api/check/{cid}/followups").get_json()["followups"]
expect([x["question"] for x in lst][0] == "Do the billboards have cameras?" and len(lst) == 3, "follow-ups are saved with the check")

# Look into it: the research round records exact words and answers from them
fines = "In 2019 regulators fined Clear Channel $1 million for selling location data without consent, the agency said."
s4, _ = db.save_source("https://agency.example/fine", fines, title="Fine", publisher="Agency")


def fake_agent(model, system, prompt, tools, handle, finish, max_turns=30, **kw):
    names = {t["name"] for t in tools}
    expect(names == {"read_source", "find_in_source", "archive_lookup", "web_search", "record_passage", "finish_research"},
           "the research round has only its own tools")
    expect("ERROR" in handle("set_document", {})[0], "tools from the main research are refused")
    bad = handle("record_passage", {"source_id": s4, "passage": "regulators fined Clear Channel ten million dollars for it", "label": "document",
                                    "source_name": "Agency", "tells": "x"})[0]
    expect(bad.startswith("REJECTED by the receipt check"), "words not on the page are rejected")
    good = handle("record_passage", {"source_id": s4, "passage": "regulators fined Clear Channel $1 million for selling location data without consent",
                                     "label": "document", "source_name": "Agency", "tells": "A regulator fined the company in 2019."})[0]
    expect(good.startswith("Recorded as R1"), "exact words are recorded")
    long = handle("finish_research", {"answer": "word " * 80, "answered": True, "cites": []})
    expect(long[1] is None, "an over-long answer is sent back")
    return {"answer": "Yes. A regulator fined Clear Channel $1 million in 2019 for selling location data.", "answered": True,
            "cites": ["R1", "E1"]}


llm.run_agent = fake_agent
import threading
real_thread = threading.Thread


class Now:
    def __init__(self, target, args, **kw):
        self.t, self.a = target, args

    def start(self):
        self.t(*self.a)


followup.threading.Thread = Now
res = web.post(f"/api/check/{cid}/followups/{f['id']}/research").get_json()
done = db.get_followup(f["id"])
expect(done["status"] == "done" and done["answered"], "Look into it runs a research round and answers")
expect(done["evidence"][0]["id"] == "R1" and done["evidence"][0]["location"] == fines.index("regulators"), "what it found is kept with the question")
expect([c["ref"] for c in done["cites"]] == ["R1", "E1"], "the answer cites what the round found")
expect(s4 in followup.check_source_ids({**db.get_check(cid), "claims": db.claims_for(cid)}), "pages the round found join the check's search")
_, s = hits("consent")
expect(any("without consent" in x for x in s), "and can be searched")
expect(web.post(f"/api/check/{cid}/followups/nope/research").status_code == 404, "an unknown follow-up is not found")

# A restart leaves no round stuck
db.update_followup(w["id"], status="researching")
followup.interrupted()
expect(db.get_followup(w["id"])["status"] == "error", "a restart marks a running round as interrupted")

print(f"\n{ok} checks passed")
