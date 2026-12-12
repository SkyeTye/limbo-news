"""Settings for the fact-checker. Everything can be changed with an environment
variable in Railway, without touching code."""
import os

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def _num(name, default):
    try:
        v = float(os.environ.get(name, ""))
        return v if v >= 0 else default
    except ValueError:
        return default


def _flag(name, default=True):
    v = os.environ.get(name)
    if v is None or v == "":
        return default
    return v.strip().lower() not in ("0", "false", "no", "off")


# Storage. On Railway DATA_DIR should point at the persistent volume, or the
# source library is wiped on every deploy.
DATA_DIR = os.environ.get("DATA_DIR") or os.path.join(_REPO_ROOT, "data")
DATA_DIR_IS_PERSISTENT = bool(os.environ.get("DATA_DIR"))
FC_DIR = os.path.join(DATA_DIR, "factcheck")
DB_PATH = os.path.join(FC_DIR, "library.db")
FILES_DIR = os.path.join(FC_DIR, "files")

# Stamped on every check (checks.data.version and data.cost.version), so results can be compared by version.
VERSION = "0.6.1"

# Models. Sonnet traces. Since 0.6.1 (cost levers, research/cost-reduction.md):
#  - Haiku finds the central claim (it still sees the frames; on Haiku they cost about a tenth of a cent),
#  - the one retry for a central claim that ends badly is Sonnet again with double the budget, not Opus.
# Set FACTCHECK_RETRY_MODEL=claude-opus-5-5 or FACTCHECK_EXTRACT_MODEL=claude-sonnet-5-5 in Railway to go back.
TRACE_MODEL = os.environ.get("FACTCHECK_TRACE_MODEL", "claude-sonnet-5-5")
EXTRACT_MODEL = os.environ.get("FACTCHECK_EXTRACT_MODEL", "claude-haiku-5-5")
CONTEXT_MODEL = os.environ.get("FACTCHECK_CONTEXT_MODEL", TRACE_MODEL)
RETRY_MODEL = os.environ.get("FACTCHECK_RETRY_MODEL", TRACE_MODEL)
OPUS_RETRY = _flag("FACTCHECK_OPUS_RETRY", True)  # the retry on/off switch (name kept so Railway settings still work)

# ---------- SOP v0.7 (research/sop-v0.7.md) ----------
# Which research process new checks use: "0.6.1" (Part 1 only) or "0.7" (both parts, 11 steps).
# A check can also ask for one ("pipeline" when it's created), so 0.7 can be tested while 0.6.1 stays live.
VERSION_07 = "0.7.2"
PIPELINE = os.environ.get("FACTCHECK_PIPELINE", "quick")
# The strong baseline: generous budgets and strong models first, then trimmed with tests.
SCREEN_MODEL = os.environ.get("FACTCHECK_SCREEN_MODEL", "claude-haiku-5-5")     # 2 · read on-screen text
FIND_MODEL = os.environ.get("FACTCHECK_FIND_MODEL", "claude-sonnet-5-5")        # 3 · find the claim
PLAN_MODEL = os.environ.get("FACTCHECK_PLAN_MODEL", "claude-opus-5-5")          # 4 · plan before searching
ORIGIN_MODEL = os.environ.get("FACTCHECK_ORIGIN_MODEL", "claude-sonnet-5-5")    # 6 · confirm the origin
GATHER_MODEL = os.environ.get("FACTCHECK_GATHER_MODEL", "claude-sonnet-5-5")    # 7 · gather the documents
JUDGE_MODEL = os.environ.get("FACTCHECK_JUDGE_MODEL", "claude-opus-5-5")        # 8 · settle each part
SUPPORT_MODEL = os.environ.get("FACTCHECK_SUPPORT_MODEL", "claude-sonnet-5-5")  # 8 · support check
POINT_MODEL = os.environ.get("FACTCHECK_POINT_MODEL", "claude-opus-5-5")        # 9 · back to the point
WRITE_MODEL = os.environ.get("FACTCHECK_WRITE_MODEL", "claude-sonnet-5-5")      # 10 · write the finding
STRONG_EFFORT = os.environ.get("FACTCHECK_STRONG_EFFORT", "high")              # Opus defaults to medium; set it
GATHER_READS = int(_num("FACTCHECK_GATHER_READS", 12))
GATHER_SEARCHES = int(_num("FACTCHECK_GATHER_SEARCHES", 18))
CHECK_CAP_USD = _num("FACTCHECK_CHECK_CAP_USD", 1.00)  # one 0.7 check stops its paid steps past this
# Writing the answer (steps 9 to 11) costs a few cents. Once the research is done, the cap moves up by this much at most,
# so a check that spent its cap on research still gets its answer instead of stopping one step short.
FINISH_RESERVE_USD = _num("FACTCHECK_FINISH_RESERVE_USD", 0.20)
# Follow-ups on a finished check (SOP 0.7.8): answered from the check; "Look into it" runs a short research round.
FOLLOWUP_MODEL = os.environ.get("FACTCHECK_FOLLOWUP_MODEL", "claude-sonnet-5-5")
FOLLOWUP_READS = int(_num("FACTCHECK_FOLLOWUP_READS", 6))
FOLLOWUP_SEARCHES = int(_num("FACTCHECK_FOLLOWUP_SEARCHES", 4))
FOLLOWUP_CAP_USD = _num("FACTCHECK_FOLLOWUP_CAP_USD", 0.40)  # one research round wraps up near this

# ---------- SOP 0.8: the quick check (docs/fact-check/sop-v0.8.md) ----------
# The quick lane searches and reads in parallel, in one pass, then thinks once. Dig deeper runs the 0.7 steps.
# "quick" is what new checks use unless a check asks for "0.7" (FACTCHECK_PIPELINE still sets the default).
VERSION_QUICK = "0.8.0"
QUICK_SEARCHES = int(_num("FACTCHECK_QUICK_SEARCHES", 6))      # searches, all run at once
QUICK_PAGES = int(_num("FACTCHECK_QUICK_PAGES", 7))            # pages fetched at once
QUICK_FETCH_SECONDS = _num("FACTCHECK_QUICK_FETCH_SECONDS", 6)   # pages not back by then are skipped...
QUICK_FETCH_MAX_SECONDS = _num("FACTCHECK_QUICK_FETCH_MAX_SECONDS", 15)  # ...unless fewer than QUICK_MIN_PAGES came back
QUICK_MIN_PAGES = int(_num("FACTCHECK_QUICK_MIN_PAGES", 3))
QUICK_PAGE_CHARS = int(_num("FACTCHECK_QUICK_PAGE_CHARS", 3500))  # how much of each page the reader sees
QUICK_CAP_USD = _num("FACTCHECK_QUICK_CAP_USD", 0.15)          # one quick check stops its paid steps past this
QUICK_MODELS = {  # steps shared with 0.7 run on these models in the quick lane
    "PLAN_MODEL": os.environ.get("FACTCHECK_QUICK_PLAN_MODEL", "claude-sonnet-5-5"),
    "READ_MODEL": os.environ.get("FACTCHECK_QUICK_READ_MODEL", "claude-sonnet-5-5"),
    "JUDGE_MODEL": os.environ.get("FACTCHECK_QUICK_JUDGE_MODEL", "claude-sonnet-5-5"),
    "SUPPORT_MODEL": os.environ.get("FACTCHECK_QUICK_SUPPORT_MODEL", "claude-sonnet-5-5"),
    "POINT_MODEL": os.environ.get("FACTCHECK_QUICK_POINT_MODEL", "claude-sonnet-5-5"),
    "WRITE_MODEL": os.environ.get("FACTCHECK_QUICK_WRITE_MODEL", "claude-sonnet-5-5"),
    "STRONG_EFFORT": None,
}

import threading as _threading
from contextlib import contextmanager as _contextmanager
_lane = _threading.local()


def m(name):
    """A model (or effort) setting for the step running now: the quick lane's own when a quick check is running."""
    if getattr(_lane, "quick", False) and name in QUICK_MODELS:
        return QUICK_MODELS[name]
    return globals()[name]


@_contextmanager
def quick_lane():
    prev = getattr(_lane, "quick", False)
    _lane.quick = True
    try:
        yield
    finally:
        _lane.quick = prev


# Budgets per claim. The central claim gets the full budget, claims 2 and 3 get less.
MAX_CLAIMS = 1  # v0.6: one central claim per video
CENTRAL_HOPS = int(_num("FACTCHECK_CENTRAL_HOPS", 6))
CENTRAL_READS = int(_num("FACTCHECK_CENTRAL_READS", 12))
OTHER_HOPS = int(_num("FACTCHECK_OTHER_HOPS", 4))
OTHER_READS = int(_num("FACTCHECK_OTHER_READS", 8))
CONTEXT_READS = int(_num("FACTCHECK_CONTEXT_READS", 6))
PAGE_CHARS = 6000          # how much of a page a tracer sees per read (it can search the rest)
MAX_VIDEO_SECONDS = 15 * 60
MAX_FRAMES = 16

# Spending guard (shared by every paid call in the fact-checker).
DAILY_CHECK_LIMIT = int(_num("FACTCHECK_DAILY_LIMIT", 15))
MONTHLY_BUDGET_USD = _num("FACTCHECK_MONTHLY_BUDGET_USD", 15)
MONTHLY_LOOKUP_LIMIT = int(_num("FACTCHECK_MONTHLY_LOOKUP_LIMIT", 300))

# Keys (all optional except Anthropic; each missing one is reported in Settings).
def anthropic_key():
    return os.environ.get("ANTHROPIC_API_KEY", "")

def scrape_key():
    return os.environ.get("SCRAPECREATORS_API_KEY", "")

def groq_key():
    return os.environ.get("GROQ_API_KEY", "")

def factcheck_api_key():
    return os.environ.get("GOOGLE_FACTCHECK_API_KEY", "")

def password():
    return os.environ.get("FACTCHECK_PASSWORD", "")
