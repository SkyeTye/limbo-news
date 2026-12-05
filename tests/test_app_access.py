"""iPhone app access: invite codes, device tokens, and what each kind of sign-in may do.
Run: python tests/test_app_access.py   (no network, no Claude calls)"""
import os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = tempfile.mkdtemp()
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db, pipeline, routes

pipeline.submit = lambda job: None  # don't run checks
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
app = server.app.test_client()
other = server.app.test_client()

expect(web.get("/api/app/invites").status_code == 401, "invites need the password")
web.post("/api/check/login", json={"password": "test-password-123"})
expect(web.post("/api/app/invites", json={}).status_code == 400, "an invite needs a name")
r = web.post("/api/app/invites", json={"name": "Skye", "admin": True}).get_json()
admin_code = r["code"]
expect(len(admin_code) == 9 and admin_code[4] == "-", "codes look like ABCD-EFGH")
t = web.post("/api/app/invites", json={"name": "Tester"}).get_json()
inv = web.get("/api/app/invites").get_json()["invites"]
expect({i["name"] for i in inv} == {"Skye", "Tester"} and all("code" not in i and "code_hash" not in i for i in inv),
       "the list shows testers but never codes or hashes")

bad = app.post("/api/app/redeem", json={"code": "ZZZZ-ZZZZ"})
expect(bad.status_code == 401, "a wrong code is refused")
got = app.post("/api/app/redeem", json={"code": t["code"].lower().replace("-", " "), "device": "iPhone"}).get_json()
expect(got["ok"] and got["name"] == "Tester" and not got["admin"], "a code works in any case and spacing")
again = other.post("/api/app/redeem", json={"code": t["code"]})
expect(again.status_code == 401, "a code works only once")
H = {"Authorization": "Bearer " + got["token"]}

me = app.get("/api/app/me", headers=H).get_json()
expect(me["name"] == "Tester" and me["daily_limit"] > 0 and "checks_today" in me, "the app sees who it is and the daily limit")
expect(app.get("/api/checks", headers=H).status_code == 200, "a tester can list checks")
expect(app.get("/api/checks").status_code == 401, "without the token, no access")
expect(app.get("/api/checks", headers={"Authorization": "Bearer nope-nope-nope-nope-nope"}).status_code == 401, "a made-up token is refused")

c = app.post("/api/check", headers=H, json={"url": "https://www.tiktok.com/@a/video/1", "via": "share"}).get_json()
expect(c["ok"], "a tester can start a check")
tester_id = next(i["id"] for i in inv if i["name"] == "Tester")
expect(db.get_check(c["id"])["data"].get("by") == tester_id, "the check remembers which tester started it")
expect(app.get(f"/api/check/{c['id']}", headers=H).status_code == 200, "a tester can open a check")

expect(app.get("/api/check/settings", headers=H).status_code == 401, "the app can never read Settings (it holds the Shortcut token)")
expect(app.get("/api/app/invites", headers=H).status_code == 401, "the app can't list invites")
expect(app.post("/api/app/invites", headers=H, json={"name": "x"}).status_code == 401, "the app can't make invites")
db.update_check(c["id"], status="done")
expect(app.post(f"/api/check/{c['id']}/archive", headers=H, json={}).status_code == 403, "a tester can't archive")
expect(app.delete(f"/api/check/{c['id']}", headers=H).status_code == 403, "a tester can't delete")

ga = other.post("/api/app/redeem", json={"code": admin_code}).get_json()
HA = {"Authorization": "Bearer " + ga["token"]}
expect(ga["admin"], "an admin invite says so")
expect(other.post(f"/api/check/{c['id']}/archive", headers=HA, json={"archived": False}).status_code == 200, "an admin invite can archive")
expect(other.get("/api/check/settings", headers=HA).status_code == 401, "not even an admin invite can read Settings")

shortcut = {"Authorization": "Bearer " + routes.ingest_token()}
expect(other.get("/api/checks", headers=shortcut).status_code == 401, "the Shortcut token still can't read checks")
expect(other.post("/api/check", headers=shortcut, json={"url": "https://www.tiktok.com/@a/video/2"}).get_json()["ok"],
       "the Shortcut token can still start checks")
expect(web.get("/api/check/settings").status_code == 200, "the website still reads Settings")

tid = next(i["id"] for i in web.get("/api/app/invites").get_json()["invites"] if i["name"] == "Tester")
web.post(f"/api/app/invites/{tid}/revoke")
expect(app.get("/api/checks", headers=H).status_code == 401, "removing a tester signs their app out")
app.post("/api/app/signout", headers=HA)
expect(other.get("/api/checks", headers=HA).status_code == 401, "signing out in the app ends its token")

from backend.factcheck import research
o = {"status": "origin_confirmed", "knowledge_from": "The GBI press release reports it."}
expect(research.who_said_it({**o, "first_said_by": '"'}, {}) == o["knowledge_from"], "a stray quote mark is not shown as who said it first")
expect(research.who_said_it({**o, "first_said_by": "\u201cthe GBI.\u201d"}, {}).endswith("First said in public by the GBI."),
       "a real name is kept, without stray quotes")

web.post("/api/check/login", json={"password": "test-password-123"})
r7 = db.create_check("https://www.tiktok.com/@a/video/9", "https://www.tiktok.com/@a/video/9", "TT")
db.merge_check_data(r7, pipeline="0.7")
db.update_check(r7, status="running")
db.add_claim(r7, 0, quote="q", claim="A claim", status="queued", central=1, data={"stage": "claim", "pipeline": "0.7"})
item = next(x for x in web.get("/api/checks").get_json()["checks"] if x["id"] == r7)
expect(item["central"]["stage"] == "claim", "the list says which stage a 0.7 check is on, for the app's track")

print(f"\nALL {ok} APP ACCESS CHECKS PASSED")
