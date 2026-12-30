"""Manual (hand-researched) version of a check, pinned beside the original. No network.

Run: python3 tests/test_manual_version.py
"""
import os, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-manual-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db
from backend.server import app  # noqa: E402

db.init()
client = app.test_client()
old = db.create_check("https://x.com/a/1", "https://x.com/a/1", "x")
orig = db.create_check("https://www.instagram.com/reel/E", "https://www.instagram.com/reel/E", "IG")
db.update_check(orig, status="partial", title="EpiPens", data={"pipeline": "quick", "cover": "c.jpg"})
db.add_claim(orig, 0, quote="good for 2.5 years", claim="EpiPens last 2.5 years", central=1, status="done",
             data={"pipeline": "0.7", "v07": {"finding": {"is_it_true": {"headline": "Old"}}, "plan": {"x": 1}}})
newer = db.create_check("https://x.com/a/2", "https://x.com/a/2", "x")
for i, x in enumerate([old, orig, newer]):  # distinct, older dates
    db.update_check(x, created_at=f"2026-01-0{i+1}T00:00:00+00:00")

finding = {"title": "Manual", "is_it_true": {"headline": "Mine.", "stands": "partly", "parts": []}, "how_we_know": []}
assert client.post(f"/api/check/{orig}/manual-version", json={"finding": finding}).status_code == 401
assert client.post("/api/check/login", json={"password": "test-password-123"}).status_code == 200
assert client.post(f"/api/check/{orig}/manual-version", json={"finding": {}}).status_code == 400
assert client.post("/api/check/nope/manual-version", json={"finding": finding}).status_code == 404
r = client.post(f"/api/check/{orig}/manual-version", json={"finding": finding, "title": "Your research: EpiPens",
                                                         "claim_fields": {"claim": "Combined claim"}})
assert r.status_code == 200, r.get_json()
new = r.get_json()["id"]

ids = [c["id"] for c in client.get("/api/checks").get_json()["checks"]]
assert ids[:2] == [new, orig] and set(ids[2:]) == {old, newer}, (ids, new, orig, [(c["id"], c["created_at"]) for c in client.get("/api/checks").get_json()["checks"]])
c = client.get(f"/api/check/{new}").get_json()
assert c["title"] == "Your research: EpiPens" and c["status"] == "done" and c["data"]["manual_of"] == orig
cl = c["claims"][0]
assert cl["claim"] == "Combined claim" and cl["data"]["v07"]["finding"]["is_it_true"]["headline"] == "Mine."
assert cl["data"]["v07"]["plan"] == {"x": 1}  # the rest of the record is kept
assert db.find_check_by_url("https://www.instagram.com/reel/E")["id"] == orig  # url lookups still find the original
o = client.get(f"/api/check/{orig}").get_json()
assert o["claims"][0]["data"]["v07"]["finding"]["is_it_true"]["headline"] == "Old"  # original untouched

assert client.post(f"/api/check/{old}/today").status_code == 200
ids = [c["id"] for c in client.get("/api/checks").get_json()["checks"]]
assert ids[0] == old
print("manual version: all passed")
