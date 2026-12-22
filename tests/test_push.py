"""Live Activity updates: what is sent, when, and when it stops.
Run: python tests/test_push.py   (no network, no Claude calls)"""
import base64, json, os, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature

os.environ.update(DATA_DIR=tempfile.mkdtemp(), FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")
for k in ("APNS_KEY", "APNS_KEY_ID", "APNS_TEAM_ID"):
    os.environ.pop(k, None)

from backend.factcheck import db, pipeline, push

pipeline.submit = lambda job: None
push.start = lambda: None  # the test turns the crank itself
from backend import server


def expect(cond, m):
    if not cond:
        print("FAIL:", m)
        sys.exit(1)
    print("  ok:", m)


calls, answers = [], []


def fake_post(url, headers, body):
    calls.append((url, headers, json.loads(body)["aps"]))
    return answers.pop(0) if answers else (200, "")


push._post = fake_post
web = server.app.test_client()
web.post("/api/check/login", json={"password": "test-password-123"})
_, code = db.create_invite("Phone")
tok, _ = db.redeem_invite(code, "iPhone")
phone = server.app.test_client()
H = {"Authorization": "Bearer " + tok}
LIVE = {"token": "ab" * 40, "bundle": "com.skyetye.limbo.dev", "sandbox": True}

cid = web.post("/api/check", json={"url": "https://www.tiktok.com/@a/video/1", "pipeline": "quick"}).get_json()["id"]
expect(server.app.test_client().post(f"/api/check/{cid}/live", json=LIVE).status_code == 401, "a stranger can't register an activity")
expect(phone.post(f"/api/check/{cid}/live", json={**LIVE, "token": "../x"}, headers=H).status_code == 400, "a malformed token is refused")
expect(phone.post(f"/api/check/{cid}/live", json={**LIVE, "bundle": "com.other"}, headers=H).status_code == 400, "another app's bundle is refused")
r = phone.post(f"/api/check/{cid}/live", json=LIVE, headers=H).get_json()
expect(r["ok"] and r["push"] is False, "the app registers, and hears that push isn't set up yet")

key = ec.generate_private_key(ec.SECP256R1())
pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
os.environ.update(APNS_KEY=pem.replace("\n", "\\n"), APNS_KEY_ID="KEY1234567", APNS_TEAM_ID="TEAM123456")
expect(push.ready(), "ready once the three variables are set")

t = time.time()
db.update_check(cid, status="running", step="Finding the claim")
push.tick(t)
url, h, aps = calls[-1]
expect(url.startswith("https://api.sandbox.push.apple.com/3/device/abab"), "an Xcode build goes to Apple's sandbox")
expect(h["apns-topic"] == "com.skyetye.limbo.dev.push-type.liveactivity" and h["apns-push-type"] == "liveactivity", "Live Activity topic and type")
expect(set(aps["content-state"]) >= {"stage", "detail", "claim", "verdict", "palette"}, "every key the app needs is there")
expect(aps["content-state"]["stage"] == 0 and aps["content-state"]["detail"] == "Picking out the main claim", "stage 1 of 3 in the app's words")
head, body, sig = h["authorization"].split(" ")[1].split(".")
raw = base64.urlsafe_b64decode(sig + "==")
key.public_key().verify(encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big")),
                        f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256()))
expect(json.loads(base64.urlsafe_b64decode(body + "=="))["iss"] == "TEAM123456", "the token is signed by the key, for the team")

n = len(calls)
push.tick(t + 2)
expect(len(calls) == n, "nothing changed, nothing sent")
push.tick(t + push.HEARTBEAT + 1)
expect(len(calls) == n + 1 and calls[-1][1]["apns-priority"] == "5", "a long step gets a quiet heartbeat")
t += push.HEARTBEAT + 1

claim = db.add_claim(cid, 0, quote="q", claim="The moon is cheese.", central=1, rank=1, status="queued", data={"stage": "true", "pipeline": "0.7"})
db.update_check(cid, step="Settling each part")
push.tick(t + 2)
s = calls[-1][2]["content-state"]
expect(s["stage"] == 2 and s["claim"] == "The moon is cheese." and calls[-1][1]["apns-priority"] == "10", "a new stage goes out at once")
expect(web.get("/api/checks").get_json()["checks"][0]["central"]["stage"] == "true", "the Checks list gives a quick check's real stage too")

# Trouble at Apple's end: wait, then try again
db.update_check(cid, step="Writing the answer")
answers.append((503, "ServiceUnavailable"))
push.tick(t + 4)
n = len(calls)
push.tick(t + 6)
expect(len(calls) == n, "after a failure it waits")
push.tick(t + 12)
expect(len(calls) == n + 1 and calls[-1][2]["content-state"]["detail"] == "Writing up what we found", "then sends the latest")

db.merge_claim_data(claim, stage="done", v07={"finding": {"is_it_true": {"headline": "It's rock."}}})
db.update_check(cid, status="partial", step="")
push.tick(t + 14)
aps = calls[-1][2]
expect(aps["event"] == "update" and aps["content-state"]["stage"] == 3 and aps["content-state"]["verdict"] == "It's rock.", "the answer arrives")
expect(aps["alert"]["body"] == "It's rock." and "stale-date" not in aps, "with an alert, and it never goes stale")
expect(web.get("/api/checks").get_json()["checks"][0]["central"]["headline"] == "It's rock.", "the Checks list gives a quick check's headline too")
n = len(calls)
push.tick(t + 16)
expect(len(calls) == n, "the alert is sent once")
push.tick(t + 14 + push.END_AFTER)
expect(calls[-1][2]["event"] == "end" and not db.live_all(), "then the activity ends and is forgotten")

# Cancelled: gone at once, no alert
c2 = web.post("/api/check", json={"url": "https://www.tiktok.com/@a/video/2"}).get_json()["id"]
phone.post(f"/api/check/{c2}/live", json={**LIVE, "token": "cd" * 40, "sandbox": False}, headers=H)
answers.append((400, "BadDeviceToken"))
push.tick(t)
expect([c[0].split("/3/")[0] for c in calls[-2:]] == [push.HOSTS[0], push.HOSTS[1]] and db.live_all()[0]["sandbox"] == 1,
       "a token from the other side is retried there, and remembered")
web.post(f"/api/check/{c2}/cancel")
push.tick(t + 2)
aps = calls[-1][2]
expect(aps["event"] == "end" and aps["dismissal-date"] < t + 2 and "alert" not in aps and not db.live_all(), "a cancelled check leaves the phone at once")

# A phone that swiped it away
c3 = web.post("/api/check", json={"url": "https://www.tiktok.com/@a/video/3"}).get_json()["id"]
phone.post(f"/api/check/{c3}/live", json={**LIVE, "token": "ef" * 40}, headers=H)
answers.append((410, "Unregistered"))
push.tick(t)
expect(not db.live_all(), "an activity the person dismissed is forgotten")

big = {"stage": 2, "detail": "d", "claim": "\u00e9" * 300, "verdict": "", "palette": ["#ffffff"] * 10, "orb": "x" * 3300}
expect(len(push.payload(big)) <= push.MAX_PAYLOAD and b'"orb"' not in push.payload(big), "too big for Apple: the picture is dropped, not the update")
print("All push tests passed.")
