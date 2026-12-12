"""The app's Home and Documents pages: trick and keep-asking in the check list, /api/documents, and finishable.
Run: python tests/test_home_documents.py   (no network, no Claude calls)"""
import os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = tempfile.mkdtemp()
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db, pipeline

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


def make(title, how, trick=None, keep=None):
    cid = db.create_check("https://www.tiktok.com/@a/video/" + title, "https://www.tiktok.com/@a/video/" + title, "TT")
    db.update_check(cid, status="done")
    finding = {"title": title, "is_it_true": {"headline": "Yes.", "parts": []}, "how_we_know": how,
               "trick": trick or {"type": "other", "name": ""}, "keep_asking": keep or []}
    db.add_claim(cid, 0, claim="A claim " + title, central=1, status="done", quote="",
                 data={"pipeline": "0.7", "stage": "done", "v07": {"finding": finding}})
    db.merge_check_data(cid, pipeline="0.7")
    return cid


clerk = {"name": "Clerk of the House", "url": "https://clerk.house.gov/1", "source_id": "s1", "label": "record", "passage": "Yeas 419"}
a = make("Vote", [clerk, {"name": "AP", "url": "https://apnews.com/x", "source_id": "s2", "passage": "It passed."}],
         trick={"type": "number_changed", "name": "Number changed"}, keep=["Who wrote it?", "When?", "Why?", "Four?"])
b = make("Vote again", [dict(clerk, passage="Nays 4")])

rows = {c["id"]: c for c in web.get("/api/checks").get_json()["checks"]}
expect(rows[a]["central"]["trick"] == "Number changed", "the list names the trick")
expect(rows[b]["central"]["trick"] == "", "an 'other' trick stays blank")
expect(rows[a]["central"]["keep_asking"] == ["Who wrote it?", "When?", "Why?"], "the list carries up to 3 keep-asking questions")

expect(anon.get("/api/documents").status_code == 401, "documents need a sign-in")
docs = web.get("/api/documents").get_json()["documents"]
expect(len(docs) == 2, "one entry per document")
expect(docs[0]["source_id"] == "s1" and len(docs[0]["checks"]) == 2, "the most used document comes first, with both checks")
expect({p["passage"] for p in docs[0]["passages"]} == {"Yeas 419", "Nays 4"}, "it keeps what each check quoted")

db.update_check(b, status="error", error="Stopped early: cost cap")
expect(web.get(f"/api/check/{a}").get_json()["finishable"] is False, "a done check isn't finishable")
expect(web.get(f"/api/check/{b}").get_json()["finishable"] in (True, False), "a stopped check says whether it can be finished")
docs = web.get("/api/documents").get_json()["documents"]
expect(len(docs[0]["checks"]) == 1, "a stopped check's sources leave the Documents page")

print(f"{ok} passed")
