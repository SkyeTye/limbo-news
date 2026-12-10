"""Photo posts: their pictures become frames, so on-screen text gets read (no network).
Run: python3 tests/test_photo_posts.py"""
import os, sys, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-photo-")
os.environ["DATA_DIR"] = TMP
os.environ["BUDGET_OFF"] = "1"
os.environ.pop("ANTHROPIC_API_KEY", None)

from backend.factcheck import capture, extract
ok = 0
def check(cond, msg):
    global ok
    assert cond, msg
    ok += 1
    print("  ok:", msg)

print("instagram photo post")
single = {"post": {"data": {"xdt_shortcode_media": {"id": "1", "is_video": False, "display_url": "https://cdn.example.com/a.jpg",
          "owner": {"username": "breakingpoint360"}, "edge_media_to_caption": {"edges": [{"node": {"text": "Caption here"}}]}}}}}
carousel = {"post": {"data": {"xdt_shortcode_media": {"id": "2", "is_video": False, "display_url": "https://cdn.example.com/cover.jpg",
            "edge_sidecar_to_children": {"edges": [{"node": {"display_url": "https://cdn.example.com/1.jpg", "is_video": False}},
                                                   {"node": {"display_url": "https://cdn.example.com/2.jpg", "is_video": True, "video_url": "x"}},
                                                   {"node": {"display_url": "https://cdn.example.com/3.jpg", "is_video": False}}]}}}}}
reel = {"post": {"data": {"xdt_shortcode_media": {"id": "3", "is_video": True, "display_url": "https://cdn.example.com/r.jpg",
        "video_url": "https://cdn.example.com/r.mp4"}}}}
real_settle = capture._settle
for name, data, want in [("single", single, ["https://cdn.example.com/a.jpg"]),
                         ("carousel", carousel, ["https://cdn.example.com/1.jpg", "https://cdn.example.com/2.jpg", "https://cdn.example.com/3.jpg"]),
                         ("carousel_media", {"post": {"data": {"xdt_shortcode_media": {"id": "4", "carousel_media": [
                             {"image_versions2": {"candidates": [{"url": "https://cdn.example.com/c1.jpg"}]}},
                             {"image_versions2": {"candidates": [{"url": "https://cdn.example.com/c2.jpg"}]}}]}}}},
                          ["https://cdn.example.com/c1.jpg", "https://cdn.example.com/c2.jpg"]),
                         ("reel", reel, [])]:
    capture._settle = lambda tasks, d=data: (d, {})
    got = capture._instagram("https://www.instagram.com/p/X")
    check(got["images"] == want, f"{name}: images {want}")
capture._settle = real_settle

print("tiktok slideshow")
tt = {"post": {"aweme_detail": {"aweme_id": "9", "desc": "slides", "video": {"play_addr": {"url_list": ["https://v.example.com/v.mp4"]}},
      "image_post_info": {"images": [{"display_image": {"url_list": ["https://i.example.com/1.jpg"]}},
                                     {"display_image": {"url_list": ["https://i.example.com/2.jpg"]}}]}}}}
capture._settle = lambda tasks: (tt, {})
got = capture._tiktok("https://www.tiktok.com/@a/photo/9")
capture._settle = real_settle
check(got["images"] == ["https://i.example.com/1.jpg", "https://i.example.com/2.jpg"] and got["video_url"] == "", "slideshow images, no video")

print("pictures become frames")
src = os.path.join(TMP, "src.png")
code, _ = capture._run([capture.ffmpeg_bin(), "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=blue:s=2000x1000",
                        "-frames:v", "1", "-y", src], 30)
check(code == 0 and os.path.exists(src), "made a test picture")

class Resp:
    ok = True
    headers = {"content-type": "image/png"}
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def iter_content(self, n):
        with open(src, "rb") as f:
            yield f.read()
real_get = capture.requests.get
capture.requests.get = lambda *a, **k: Resp()
out_dir = os.path.join(TMP, "frames")
os.makedirs(out_dir)
tmp = tempfile.mkdtemp(dir=TMP)
frames = capture.fetch_images(["https://cdn.example.com/1.jpg", "http://not-https.example.com/2.jpg", "https://cdn.example.com/3.jpg"], out_dir, tmp)
check(len(frames) == 2, "two https pictures fetched, the http one skipped")
check(frames[0]["t"] == 0.0 and frames[1]["t"] == 2.0 and frames[0]["jpeg"][:2] == b"\xff\xd8", "frames are JPEG, labeled by position")
check(all(os.path.exists(os.path.join(out_dir, f["name"])) for f in frames), "frames saved for the app's stamp")
w = capture._run([capture.ffmpeg_bin(), "-hide_banner", "-i", os.path.join(out_dir, frames[0]["name"])], 30)[1]
check("1568x784" in w, "scaled to at most 1568 px a side")

print("capture uses them")
capture.config.scrape_key = lambda: "test"
capture.lookup = lambda url: {"found": True, "handle": "@b", "caption": "cap", "images": ["https://cdn.example.com/1.jpg"],
                              "video_url": "", "segments": [], "comments": [], "errors": {}}
capture.ytdlp_fetch = lambda *a: (_ for _ in ()).throw(AssertionError("yt-dlp should not run for a photo post"))
packet = capture.capture("https://www.instagram.com/p/X", os.path.join(TMP, "frames2"))
check(len(packet["frames"]) == 1 and packet["photos"] is True, "photo post gives frames and photos=True")
capture.requests.get = real_get

content, picked = extract.build_content(packet)
text = content[-1]["text"]
check("photo post by @b" in text and "Text in the pictures counts as on-screen text" in text, "claim step is told it's a photo post")
check(any(b.get("type") == "image" for b in content), "the picture is sent to the claim step")

print("no video to download: read the cover")
capture.requests.get = lambda *a, **k: Resp()
capture.lookup = lambda url: {"found": True, "handle": "@b", "caption": "cap", "images": [], "cover_url": "https://cdn.example.com/c.jpg",
                              "video_url": "https://cdn.example.com/v.mp4", "segments": [], "comments": [], "errors": {}}
capture.download = lambda *a, **k: (_ for _ in ()).throw(RuntimeError("403"))
capture.ytdlp_fetch = lambda *a: (_ for _ in ()).throw(RuntimeError("login required"))
packet = capture.capture("https://www.instagram.com/reel/X", os.path.join(TMP, "frames3"))
check(len(packet["frames"]) == 1 and packet["photos"], "the cover becomes a frame when the video can't be had")
check(any("cover picture" in w for w in packet["warnings"]), "and the check says so")
capture.requests.get = real_get

print("heic-style fallback: Pillow decodes what ffmpeg can't")
bad = os.path.join(TMP, "pic.bin")
from PIL import Image
Image.new("RGB", (40, 20), "red").save(bad, "PNG")
real_run = capture._run
capture._run = lambda *a, **k: (1, "unsupported")
out = os.path.join(TMP, "pic.jpg")
check(capture.to_jpeg(bad, out) and open(out, "rb").read(2) == b"\xff\xd8", "Pillow fallback writes a JPEG")
capture._run = real_run

print("no speech: every frame goes to the claim step")
many = [{"t": float(i), "name": f"f{i}", "jpeg": b"\xff\xd8"} for i in range(16)]
_, picked = extract.build_content({"platform": "IG", "frames": many, "transcript": "", "caption": ""})
check(len(picked) == 16, "16 of 16 frames sent when there is no transcript")
_, picked = extract.build_content({"platform": "IG", "frames": many, "transcript": "[0:01] hi", "caption": ""})
check(len(picked) == extract.EXTRACT_FRAMES, "a sample when there is speech")

print("text-on-screen video: denser, sharper frames")
vid = os.path.join(TMP, "cards.mp4")
code, _ = capture._run([capture.ffmpeg_bin(), "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=gray:s=1280x720:d=6",
    "-vf", "drawtext=text='%{eif\\:floor(t/2)\\:d}':fontsize=60:x=100:y=100", "-y", vid], 60)
if code == 0:
    fr, _ = capture.extract_frames(vid, 6.0, os.path.join(TMP, "d"), text_mode=True)
    w = capture._run([capture.ffmpeg_bin(), "-hide_banner", "-i", os.path.join(TMP, "d", fr[0]["name"])], 30)[1]
    check("960x540" in w, "text mode frames are 960 px wide")
else:
    print("  (skipped: this ffmpeg has no drawtext)")

print(f"\nall {ok} checks passed")
