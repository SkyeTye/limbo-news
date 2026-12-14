"""Instagram DMs start checks: signatures, linking codes, limits, and the answer sent back.
Run: python tests/test_instagram.py   (no network, no Claude calls)"""
import hashlib, hmac, json, os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = tempfile.mkdtemp()
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test",
                  IG_APP_SECRET="s3cret", IG_VERIFY_TOKEN="verify-me", IG_ACCESS_TOKEN="tok", IG_HANDLE="@limbo.checks",
                  IG_WEBHOOK_SYNC="1")

from backend.factcheck import capture, db, instagram, pipeline

submitted = []
pipeline.submit = lambda job: submitted.append(job)
sent = []
instagram.send = lambda igsid, text: sent.append((igsid, text)) or True
cards, buttons = [], []
instagram.send_image = lambda igsid, url: cards.append((igsid, url)) or True
instagram.send_button = lambda igsid, text, url, title="Open in Limbo": buttons.append((igsid, url)) or True
instagram.username_of = lambda igsid: "skye.t"
instagram.start = lambda: None
from backend import server

ok = 0


def expect(cond, m):
    global ok
    if not cond:
        print("FAIL:", m)
        sys.exit(1)
    ok += 1
    print("  ok:", m)


client = server.app.test_client()
web = server.app.test_client()
web.post("/api/check/login", json={"password": "test-password-123"})
code = web.post("/api/app/invites", json={"name": "Skye"}).get_json()["code"]
token = client.post("/api/app/redeem", json={"code": code}).get_json()["token"]
H = {"Authorization": "Bearer " + token}

# media id -> link code
expect(len(instagram.shortcode("3001234567890123456_123")) == 11,
       "a media id becomes an 11-letter link code")
expect(instagram.shortcode("abc") == "", "a non-number id gives no link code")

# webhook verification
r = client.get("/api/instagram/webhook?hub.mode=subscribe&hub.verify_token=verify-me&hub.challenge=42")
expect(r.status_code == 200 and r.data == b"42", "Meta's setup check gets its challenge back")
expect(client.get("/api/instagram/webhook?hub.mode=subscribe&hub.verify_token=nope&hub.challenge=42").status_code == 403,
       "a wrong verify token is refused")

n = [0]


def dm(msg, sender="777", sign=True):
    n[0] += 1
    body = json.dumps({"object": "instagram", "entry": [{"id": "999", "time": 1, "messaging": [
        {"sender": {"id": sender}, "recipient": {"id": "999"}, "timestamp": 1, "message": {"mid": f"m{n[0]}", **msg}}]}]}).encode()
    sig = "sha256=" + hmac.new(b"s3cret", body, hashlib.sha256).hexdigest()
    return client.post("/api/instagram/webhook", data=body, content_type="application/json",
                       headers={"X-Hub-Signature-256": sig if sign else "sha256=bad"})


reel = {"attachments": [{"type": "ig_reel", "payload": {"reel_video_id": "3001234567890123456", "title": "They lied about X",
                                                       "url": "https://lookaside.fbsbx.com/ig_messaging_cdn/?asset_id=1"}}]}

expect(dm(reel, sign=False).status_code == 403, "an unsigned delivery is refused")
expect("refused" in instagram.status()["webhook"], "and the status says why")
expect(not submitted, "and starts nothing")

dm(reel)
expect(not submitted and "private beta" in sent[-1][1], "an unlinked sender gets the beta note, no check")

# linking from the app
st = client.get("/api/app/instagram", headers=H).get_json()
expect(st["on"] and not st["linked"] and st["handle"] == "limbo.checks", "the app sees Instagram on, not linked, and Limbo's @name")
c = client.post("/api/app/instagram/code", headers=H).get_json()["code"]
expect(c.startswith("LIMBO-") and len(c) == 11, "the app gets a LIMBO-XXXXX code")
dm({"text": "LIMBO-ZZZZZ"})
expect("didn't work" in sent[-1][1], "a wrong code is refused")
dm({"text": "  " + c.lower().replace("-", " ") + " "})
expect(sent[-1][1].startswith("Linked"), "the code works typed loosely")
st = client.get("/api/app/instagram", headers=H).get_json()
expect(st["linked"] and st["username"] == "skye.t", "the app now shows the linked @name")

expect(instagram.account_id() == "999", "Limbo's account id is learned from the delivery")
expect(instagram.GRAPH == "https://graph.facebook.com", "Unified login talks to graph.facebook.com by default")

expect(instagram.status()["webhook"].split(" ", 1)[1].startswith("received"), "the status shows the last webhook")

# a reel from a linked sender
before = len(sent)
dm(reel)
expect(len(submitted) == 1 and "Checking now" in sent[-1][1], "a linked sender's reel starts a check and gets a reply")
cid = submitted[-1][1]
chk = db.get_check(cid)
expect(chk["url"].startswith("https://www.instagram.com/reel/") and chk["via"] == "instagram", "the check points at the reel's link")
d = chk["data"]
expect(d["pipeline"] == "quick" and d["by"] and d["dm_media"]["video_url"].startswith("https://lookaside"), "quick check, tied to the tester, with the DM's video")

dm(reel)
expect(len(submitted) == 1 and "Already checking" in sent[-1][1], "the same reel again doesn't start a second run")

# Meta retries the same message: handled once
body = json.dumps({"entry": [{"id": "999", "messaging": [{"sender": {"id": "777"}, "message": {"mid": "fixed", "text": "hi"}}]}]}).encode()
sig = "sha256=" + hmac.new(b"s3cret", body, hashlib.sha256).hexdigest()
for _ in range(2):
    client.post("/api/instagram/webhook", data=body, content_type="application/json", headers={"X-Hub-Signature-256": sig})
expect(sum(1 for s in sent if "Send me a reel" in s[1]) == 1, "a retried delivery is answered once")

# echoes of our own messages are ignored
k = len(sent)
dm({"text": "hello", "is_echo": True})
expect(len(sent) == k, "our own messages are ignored")

# a pasted TikTok link works too
dm({"text": "is this real? https://www.tiktok.com/@someone/video/7400000000000000000?lang=en"})
expect(len(submitted) == 2 and db.get_check(submitted[-1][1])["platform"] == "TT", "a pasted TikTok link starts a check")

# the answer goes back when the check ends
instagram.deliver_owed(reply=lambda i, t: sent.append((i, t)))
k = len(sent)
db.update_check(cid, status="done", creator="someone")
cl = db.add_claim(cid, 0, quote="q", claim="c", central=1)
db.merge_claim_data(cl, v07={"finding": {"is_it_true": {"headline": "Partly. The number is real, the cause isn't."}}})
instagram.deliver_owed(reply=lambda i, t: sent.append((i, t)))
expect(len(sent) == k and cards and cards[-1][1].endswith("/card.png") and buttons and "/o/" in buttons[-1][1],
       "a finished check DMs just the card and a button that opens the app")
tok = buttons[-1][1].split("/o/")[1]
r = client.get(f"/o/{tok}", headers={"User-Agent": "Mozilla/5.0 (Macintosh)"})
expect(r.status_code == 302 and r.headers["Location"].endswith(f"/s/{tok}"), "on a computer the link goes to the web page")
r = client.get(f"/o/{tok}", headers={"User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 27_2)"})
expect(r.status_code == 200 and f"limbo://s/{tok}".encode() in r.data, "on an iPhone it opens the app")
expect(client.get(f"/api/app/share/{tok}", headers=H).get_json()["id"] == cid, "the app turns the link into the check")
expect(client.get(f"/api/app/share/{tok}").status_code in (401, 403), "only for signed-in apps")
instagram.deliver_owed(reply=lambda i, t: sent.append((i, t)))
expect(len(sent) == k and len(buttons) == 1, "and only once")
db.update_check(submitted[-1][1], status="error", error="The video is private.")
instagram.deliver_owed(reply=lambda i, t: sent.append((i, t)))
expect("couldn't check" in sent[-1][1] and "private" in sent[-1][1], "a failed check says why")

dm(reel)
expect(len(submitted) == 2 and len(buttons) == 2, "a reel already checked gets its answer straight away")

instagram.send_button = lambda *a, **k: False
k = len(sent)
dm(reel)
expect("Partly." in sent[-1][1] and "/open/" in sent[-1][1], "if the button can't be sent, the text answer goes instead")
instagram.send_button = lambda igsid, text, url, title="Open in Limbo": buttons.append((igsid, url)) or True

# Meta's payload url is the post's own link: that is the post to check
got = instagram.read_message({"attachments": [{"type": "ig_reel", "payload": {
    "reel_video_id": "1234", "title": "cap", "url": "https://www.instagram.com/reel/DgZTGcthLx0/?igsh=x"}}]})
expect(got["url"] == "https://www.instagram.com/reel/DgZTGcthLx0" or got["url"].startswith("https://www.instagram.com/reel/DgZTGcthLx0"),
       "a reel's own link in the payload is the post checked")
expect(not got["hint"]["video_url"], "and isn't downloaded as a video file")

# a shared photo post: Meta is asked for its own link and account
real_gm = instagram.graph_media
instagram.graph_media = lambda mid: {"permalink": "https://www.instagram.com/p/DgQQQQQQQQQ/", "username": "signalnews"} if mid == "18136055707832105" else {}
got = instagram.read_message({"attachments": [{"type": "ig_post", "payload": {
    "ig_post_media_id": "18136055707832105", "title": "cap", "url": "https://lookaside.fbsbx.com/ig_messaging_cdn/?asset_id=1"}}]})
expect(got["url"].startswith("https://www.instagram.com/p/DgQQQQQQQQQ") and got["hint"]["creator"] == "@signalnews",
       "a shared photo post gets its real link and creator from Meta")
expect(instagram.media_id_of(instagram.shortcode("18136055707832105")) == "18136055707832105", "link codes turn back into ids")

# daily limit per sender
instagram.PER_SENDER_DAY = 2
dm({"text": "https://www.tiktok.com/@a/video/7400000000000000001"})
expect(len(submitted) == 2 and "checks from you today" in sent[-1][1], "a sender past the daily limit is told to wait")

# unlink
client.post("/api/app/instagram/unlink", headers=H)
expect(not client.get("/api/app/instagram", headers=H).get_json()["linked"], "unlinking works")

# the DM's file is used when the lookup finds nothing
calls = {}
capture.lookup = lambda url: {"found": False, "segments": [], "comments": [], "errors": {"post": "not found"}}
capture.ytdlp_fetch = lambda url, tmp: (_ for _ in ()).throw(RuntimeError("no network in tests"))
capture.download = lambda u, tmp, referer="": calls.setdefault("video", u) and (_ for _ in ()).throw(RuntimeError("stop here"))
os.environ["SCRAPECREATORS_API_KEY"] = "x"
seen = {}
pkt = capture.capture("https://www.instagram.com/reel/ABC/", os.path.join(TMP, "f"), on_update=lambda **kw: seen.update(kw),
                      hint={"video_url": "https://lookaside.fbsbx.com/v", "caption": "They lied about X"})
expect(calls.get("video") == "https://lookaside.fbsbx.com/v", "a failed lookup falls back to the video in the DM")
expect(pkt["caption"] == "They lied about X" and seen.get("caption") == "They lied about X", "and to its caption")
expect(not any("lookup failed" in w for w in pkt["warnings"]), "without a lookup warning")
expect(seen.get("background") == "background.jpg", "a check with nothing to look at still gets a glow")

# old DM checks with a wrong link are pointed at the real post and get its creator
bad = db.create_check("https://www.instagram.com/reel/BAmtAEHgD9/", "https://www.instagram.com/reel/BAmtAEHgD9/", "IG")
db.merge_check_data(bad, dm_media={"video_url": "https://www.instagram.com/reel/DgZTGcthLx0/", "caption": "c"})
capture.lookup = lambda url: {"found": True, "handle": "@ladwp_watch", "cover_url": ""}
instagram.repair_dm_links()
fixed = db.get_check(bad)
expect(fixed["url"].startswith("https://www.instagram.com/reel/DgZTGcthLx0") and fixed["creator"] == "@ladwp_watch",
       "an old DM check gets its real link and creator")

post = db.create_check("https://www.instagram.com/p/" + instagram.shortcode("18136055707832105"), "x", "IG")
db.merge_check_data(post, dm_media={"images": ["https://lookaside.fbsbx.com/x"], "caption": "c"})
capture.lookup = lambda url: {"found": True, "handle": "@signalnews", "cover_url": ""}
instagram.repair_dm_links()
expect(db.get_check(post)["creator"] == "@signalnews", "an old photo-post DM check is repaired too")
instagram.graph_media = real_gm

print(f"\n{ok} checks passed")
