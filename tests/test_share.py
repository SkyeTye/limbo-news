"""Share links and the share card, plus the part results in the check list.
Run: python tests/test_share.py   (no network, no Claude calls)"""
import io, os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = tempfile.mkdtemp()
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from PIL import Image
from backend.factcheck import db, pipeline, share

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

cid = db.create_check("https://www.tiktok.com/@a/video/1", "https://www.tiktok.com/@a/video/1", "TT")
db.update_check(cid, status="done", creator="newsguy")
finding = {"who_said_it": "A House vote record <b>shows</b> it.",
           "is_it_true": {"headline": "The vote happened. The refusal didn't.", "stands": "partly", "parts": [
               {"part_id": "p1", "question": "Did the House pass it 419-4?", "result": "documented", "line": "The roll call shows 419-4."},
               {"part_id": "p2", "question": "Did the White House refuse to sign?", "result": "contradicted", "line": "He says he hasn't decided."},
               {"part_id": "p3", "question": "Is it stuck?", "result": "contradicted", "line": "It went to the Senate."}]},
           "how_we_know": [{"name": "Clerk of the House", "url": "https://clerk.house.gov/Votes/2026123", "date": "2026-11-20",
                            "passage": "Yeas 419, Nays 4"}, {"name": "Bad", "url": "javascript:alert(1)"}],
           "what_would_settle_it": [], "keep_asking": []}
db.add_claim(cid, 0, claim="The House passed it 419-4 and the White House won't sign it.", central=1, status="done", quote="",
             data={"pipeline": "0.7", "stage": "done", "v07": {"finding": finding}})
db.merge_check_data(cid, pipeline="0.7", palette=[[0, "#111111"], [.2, "#222222"], [.4, "#333333"], [.6, "#444444"], [.8, "#ffc04d"]])

row = next(c for c in web.get("/api/checks").get_json()["checks"] if c["id"] == cid)
expect(row["central"]["parts"] == ["documented", "contradicted", "contradicted"], "the list carries each part's result")
expect(row["central"]["headline"].startswith("The vote happened"), "the list still carries the headline")

expect(share.parts_line(finding["is_it_true"]["parts"]) == "3 parts checked: 1 confirmed, 2 not true.", "the parts line reads plainly")
expect(share.platform(db.get_check(cid)) == "TikTok", "the platform reads as its name")
expect(share.accent(db.get_check(cid)) == "#ffc04d", "the accent is the palette's fifth color")

expect(anon.post(f"/api/check/{cid}/share").status_code == 401, "sharing needs a sign-in")
r = web.post(f"/api/check/{cid}/share").get_json()
expect(r["ok"] and "/s/" in r["url"] and r["image"].endswith("/card.png"), "sharing returns a link and an image")
expect(cid not in r["url"], "the link does not show the check's id")
expect(web.post(f"/api/check/{cid}/share").get_json()["url"] == r["url"], "the same check keeps the same link")

path = r["url"].split("localhost", 1)[1]
p = anon.get(path)
body = p.get_data(as_text=True)
expect(p.status_code == 200 and "The vote happened" in body, "anyone with the link sees the page")
expect("og:image" in body and "/card.png" in body, "the page has a preview image for messages")
expect("<b>shows</b>" not in body and "&lt;b&gt;" in body, "text from the check is escaped")
expect("javascript:" not in body, "only web links are shown")
expect("noindex" in p.headers.get("X-Robots-Tag", ""), "search engines skip shared pages")
expect('id="answer"' in body and 'id="sources"' in body and "Search the sources" in body and "Is it true?" in body,
       "the page has the answer, its sections and source search")
expect(anon.get("/s/font/archivo.ttf").status_code == 200, "the page's fonts load")
expect(anon.get("/s/font/..%2Fdb.py").status_code == 404 and anon.get("/s/font/other.ttf").status_code == 404, "only the listed fonts are served")
expect(anon.get("/css/shared.css").status_code == 200 and anon.get("/js/shared.js").status_code == 200, "the page's style and script load")
expect(share.verdict_color({"data": {"palette": [[0, "#141414"], [.5, "#4057da"]]}}).startswith("#"), "the verdict takes a color from the glow")
expect(share.verdict_color({"data": {}}) == "#f0e2ff", "without a glow the verdict is near white")
expect(len(share.glow({"data": {}})) == 4 and len(share.glow({"data": {"palette": [[i / 7, "#%02x2040" % (i * 30)] for i in range(8)]}})) == 4,
       "the header glow always has four colors")

img = anon.get(path + "/card.png")
expect(img.status_code == 200 and img.mimetype == "image/png", "the card is a PNG")
im = Image.open(io.BytesIO(img.data))
expect(im.size[0] == 1080 and im.size[1] >= 1350, "the card is the whole picture, 4:5 at 1080 wide")
im.save(os.path.join(TMP, "card.png"))

expect(anon.get("/s/nope-nope").status_code == 404, "a made-up link finds nothing")
running = db.create_check("https://www.tiktok.com/@a/video/2", "https://www.tiktok.com/@a/video/2", "tiktok")
expect(web.post(f"/api/check/{running}/share").status_code == 409, "an unfinished check can't be shared")
db.update_check(cid, status="partial")
expect(web.post(f"/api/check/{cid}/share").get_json().get("url") == r["url"], "a finished check with a warning can still be shared")
db.update_check(cid, status="done")

# Older checks get a background the first time they're seen
old = db.create_check("https://www.tiktok.com/@a/video/3", "https://www.tiktok.com/@a/video/3", "tiktok")
os.makedirs(pipeline.frames_dir(old), exist_ok=True)
pic = Image.new("RGB", (400, 700), (30, 40, 90))
for x in range(150, 260):
    for y in range(200, 400):
        pic.putpixel((x, y), (240, 180, 60))
pic.save(os.path.join(pipeline.frames_dir(old), "f003.jpg"))
db.update_check(old, status="done")
db.merge_check_data(old, frames=[{"t": 1, "name": "f003.jpg"}])
data = web.get(f"/api/check/{old}").get_json()["data"]
expect(data.get("background") == "background.jpg" and len(data.get("palette") or []) == 8, "an old check gets a background and palette")
expect(data.get("cover") == "cover.jpg", "and a cover from its frame")
bare = db.create_check("https://www.tiktok.com/@a/video/4", "https://www.tiktok.com/@a/video/4", "tiktok")
db.update_check(bare, status="error")
web.get("/api/checks")
d = db.get_check(bare)["data"]
expect(d.get("background") == "background.jpg" and not d.get("cover"), "a check with no picture gets a stand-in glow, no cover")

print(f"\n{ok} passed. Card: {TMP}/card.png")
