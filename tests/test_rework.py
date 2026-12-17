"""Beta flags and the research rework workspace. No network, no API key.

Run: python3 tests/test_rework.py
"""
import os, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-rework-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db, rework
from backend.server import app  # noqa: E402

db.init()
client = app.test_client()
cid = db.create_check("https://www.tiktok.com/@a/video/1", "https://www.tiktok.com/@a/video/1", "tiktok")

# Not signed in: nothing
assert client.get("/api/rework").status_code == 401
assert client.post(f"/api/check/{cid}/flag", json={"categories": ["wrong_claim"]}).status_code == 401

# Website sign-in counts as a beta tester
assert client.post("/api/check/login", json={"password": "test-password-123"}).status_code == 200
me = client.get("/api/app/me").get_json()
assert me["beta"] and me["rework"] and any(c["key"] == "wrong_origin" for c in me["flag_categories"])

# Flags: unknown categories dropped, empty refused
r = client.post(f"/api/check/{cid}/flag", json={"categories": ["wrong_origin", "made_up"], "part": "Where it started", "note": "Too early"})
assert r.status_code == 200, r.get_json()
assert client.post(f"/api/check/{cid}/flag", json={"categories": ["made_up"]}).status_code == 400
f = client.get(f"/api/flags?check={cid}").get_json()["flags"]
assert len(f) == 1 and f[0]["categories"] == ["wrong_origin"] and f[0]["part"] == "Where it started"

# Workspace: cases + form, saves merge field by field
w = client.get("/api/rework").get_json()
assert len(w["cases"]) == len(rework.CASES) and w["fields"][0]["key"] == "claim"
assert client.post("/api/rework/court", json={"answers": {"claim": "Lagarde was convicted"}}).status_code == 200
assert client.post("/api/rework/court", json={"answers": {"answer": "Partly.", "junk": "x"}}).status_code == 200
case = next(c for c in client.get("/api/rework").get_json()["cases"] if c["id"] == "court")
assert case["answers"] == {"claim": "Lagarde was convicted", "answer": "Partly."} and case["filled"] == 2 and case["updated_at"]
assert client.post("/api/rework/nope", json={"answers": {"claim": "x"}}).status_code == 404

# Off switch
rework.ON = False
assert client.get("/api/rework").status_code == 404
assert client.get("/api/app/me").get_json()["rework"] is False
print("rework: all checks passed")

# Any check can become a case study, once
rework.ON = True
r = client.post(f"/api/check/{cid}/case-study").get_json()
assert r["ok"] and r["id"] == "chk-" + cid, r
assert client.post(f"/api/check/{cid}/case-study").get_json()["id"] == r["id"]
w = client.get("/api/rework").get_json()
added = [c for c in w["cases"] if c["id"] == r["id"]]
assert len(added) == 1 and added[0]["checks"][0]["id"] == cid and added[0]["type"] == "Added from a check"
assert client.post(f"/api/rework/{r['id']}", json={"answers": {"followups": "Who paid for it?"}}).status_code == 200
assert client.post("/api/check/nope/case-study").status_code == 404
print("rework: case study from a check passed")
