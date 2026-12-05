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
                         ("carousel", carousel, ["https://cdn.example.com/1.jpg", "https://cdn.example.com/3.jpg"]),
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

print(f"\nall {ok} checks passed")
