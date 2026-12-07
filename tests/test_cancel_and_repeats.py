"""Cancelling a check, and never two runs of the same post at once.
Run: python tests/test_cancel_and_repeats.py   (no network, no Claude calls)"""
import os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.update(DATA_DIR=tempfile.mkdtemp(), FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import budget, db, pipeline

submitted = []
pipeline.submit = lambda job: submitted.append(job)  # don't run checks
from backend import server


def expect(cond, m):
    if not cond:
        print("FAIL:", m)
        sys.exit(1)
    print("  ok:", m)


web = server.app.test_client()
web.post("/api/check/login", json={"password": "test-password-123"})
url = "https://www.tiktok.com/@a/video/123"

# Starting the same post twice while it runs opens the running one
a = web.post("/api/check", json={"url": url, "pipeline": "0.7"}).get_json()["id"]
db.update_check(a, status="running")
b = web.post("/api/check", json={"url": url, "pipeline": "0.7", "force": True}).get_json()
expect(b["id"] == a and b.get("duplicate"), "a second start of a running post opens the running check")

# Run it again, tapped three times, starts one run
db.update_check(a, status="error", error="boom")
ids = {web.post(f"/api/check/{a}/retry", json={"pipeline": "0.7"}).get_json()["id"] for _ in range(3)}
expect(len(ids) == 1 and a not in ids, "three taps on Run it again start one new check")
new = ids.pop()
expect(db.get_check(a)["archived"] == 1 and db.get_check(a)["data"]["retried_as"] == new, "the old check is archived and points to the new one")

# Cancel a queued check: it stops at once and leaves the list
expect(web.post(f"/api/check/{new}/cancel").get_json()["ok"], "cancel answers ok")
c = db.get_check(new)
expect(c["status"] == "error" and c["error"] == budget.CANCELLED and c["archived"] == 1, "a queued check is stopped and archived")
expect(budget.cancelled(new), "the running pipeline will see the cancel")
try:
    with budget.scope(new, "x"):
        budget.ensure_ai()
    expect(False, "paid calls refuse after a cancel")
except budget.BudgetError as e:
    expect(e.public == budget.CANCELLED, "paid calls refuse after a cancel")

# A cancelled run that had a claim ends quietly, not as a partial check
cid = db.create_check(url + "9", url + "9", "TT", via="app")
claim = db.add_claim(cid, 0, quote="q", claim="c", central=1, rank=1, status="tracing", data={})
pipeline._stop_07(cid, claim, [], budget.CANCELLED)
expect(db.get_check(cid)["status"] == "error" and db.get_claim(claim)["status"] == "stopped", "a cancelled run ends as cancelled")

expect(web.post(f"/api/check/{a}/cancel").get_json().get("already") == "error", "cancelling a finished check changes nothing")
print("ALL CANCEL AND REPEAT CHECKS PASSED")
