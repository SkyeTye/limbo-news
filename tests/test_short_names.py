"""Creator names and short wording. Run: python tests/test_short_names.py   (no network)"""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.update(DATA_DIR=tempfile.mkdtemp(), ANTHROPIC_API_KEY="test")
from backend.factcheck import capture, research

ok = 0
def expect(cond, m):
    global ok
    if not cond:
        print("FAIL:", m); sys.exit(1)
    ok += 1; print("  ok:", m)

expect(capture._handle_of("https://www.tiktok.com/@flocknews/video/7436", {"uploader_id": "7436060211927368747"}) == "flocknews",
       "the link's @name wins over a number")
expect(capture._handle_of("https://vm.tiktok.com/ZMabc/", {"uploader_id": "7436060211927368747", "uploader": "flocknews"}) == "flocknews",
       "a bare account number is never the name")
expect(capture._handle_of("https://vm.tiktok.com/ZMabc/", {"uploader_id": "7436060211927368747", "channel": "Flock News"}) == "",
       "no name at all beats a number or a display name with spaces")
long_q = {"parts": [{"id": "P1", "question": "Did a review conducted by the county sheriff's office find that he searched the system more than 60 times?"}],
          "documents": [{"id": "D1", "name": "The full internal audit log of license plate searches", "would_show": "x"}]}
probs = research.wording_problems(long_q)
expect(len(probs) == 2 and "Cut it to 12" in probs[0] and "Cut it to 6" in probs[1], "long questions and document names are sent back")
expect(not research.wording_problems({"parts": [{"id": "P1", "question": "Did a sheriff's review find 60 searches?"}],
                                      "documents": [{"id": "D1", "name": "The sheriff's search audit", "would_show": "How many searches he ran."}]}),
       "short ones pass")
print(f"\n{ok} passed")
