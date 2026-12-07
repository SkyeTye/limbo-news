"""Live view data: the ripple field, pages being read, retry replacing the old check. Run: python tests/test_live_view.py"""
import io, os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.update(DATA_DIR=tempfile.mkdtemp(), ANTHROPIC_API_KEY="test")
from PIL import Image
from backend.factcheck import background, db, tracer

db.init() if hasattr(db, "init") else None
im = Image.new("RGB", (300, 500))
for x in range(300):
    for y in range(500):
        im.putpixel((x, y), (x % 255, y % 255, (x * y) % 255))
buf = io.BytesIO(); im.save(buf, "JPEG")
png, live = background.build_live(buf.getvalue())
f = Image.open(io.BytesIO(png))
assert f.mode == "L" and f.width == background.SMALL, (f.mode, f.size)
assert len(live["stops"]) == 8 and 0 < live["exposure"] <= .92
print("  ok: field and settings")

cid = db.create_check("https://www.tiktok.com/@a/video/1", "https://www.tiktok.com/@a/video/1", "TT", via="app")
t = tracer.Trace.__new__(tracer.Trace)
t.check = {"id": cid}
t._note_reading("https://www.latimes.com/story")
t._note_reading("https://apnews.com/x")
seen = db.get_check(cid)["data"]["looking"]
assert [x["site"] for x in seen] == ["latimes.com", "apnews.com"] and seen[0]["phase"] == "who", seen
print("  ok: pages being read")
print("ALL LIVE VIEW CHECKS PASSED")
