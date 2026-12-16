"""Step replay (SOP "Built for testing"): re-run one model step of saved checks with one change.

A replay reads what a step saw the first time (its saved input text, the prompt it ran on, its model) and
calls the model again with one change: another model, another prompt, or a few words swapped in the prompt
or the input. Nothing before the step runs again, so a replay costs only that step's model call, and no
search or page fetch is repeated. The check itself is never touched: each replay is saved as a step record
with run "replay:<label>", next to the original, so the two can be compared.

Covered: the model-only steps (find the claim, plan, quick read, settle, support check, headline, headline
check, write). The tool-using steps (trace, gather) need the frozen web and come later.
"""
import os
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from . import budget, db, llm, steplog

_lock = threading.Lock()
_jobs = {}  # label -> {"total", "done", "failed", "started_at", "ended_at"}


def _steps():
    """step name -> (tool name, schema, the code's current prompt, default max_tokens). Imported late: no import cycle."""
    from . import extract as ex, quick as qk, research as rs
    return {
        "find_claim": ("record_the_claim", ex.SCHEMA_07, ex.SYSTEM_07, 2500),
        "plan": ("record_plan", None, None, 12000),  # quick or deep plan: picked from the prompt's name
        "quick_read": ("record_reading", qk.READ_SCHEMA, qk.READ_SYSTEM, 6000),
        "settle": ("record_settled_parts", rs.SETTLE_SCHEMA, rs.SETTLE_SYSTEM, 12000),
        "support_check": ("record_support", rs.SUPPORT_SCHEMA, rs.SUPPORT_SYSTEM, 3000),
        "point": ("record_headline", rs.POINT_SCHEMA, rs.POINT_SYSTEM, 8000),
        "headline_check": ("record_headline_check", rs.HEADCHECK_SCHEMA, rs.HEADCHECK_SYSTEM, 2000),
        "write": ("record_writing", rs.WRITE_SCHEMA, rs.WRITE_SYSTEM, 2000),
    }


STEPS = ("find_claim", "plan", "quick_read", "settle", "support_check", "point", "headline_check", "write")


def _original(check_id, step):
    """The step as it first ran on this check: run "main", first attempt, finished. One per claim."""
    seen, out = set(), []
    for s in db.steps_for(check_id, run="main"):
        if s["name"] != step or s["status"] != "done" or s["claim_id"] in seen:
            continue
        if not isinstance(s.get("input"), dict) or not s["input"].get("text"):
            continue
        seen.add(s["claim_id"])
        out.append(s)
    return out


def _swap(text, edits):
    """edits: [[old, new], ...]. Every old must be found, so a typo can't silently replay the baseline."""
    for old, new in edits or []:
        if old not in text:
            raise ValueError(f"Not found, so not swapped: {old[:80]!r}")
        text = text.replace(old, new)
    return text


def _prompt(orig, spec):
    """The prompt a replay runs on: the one the step saw ("saved", the default), the code's prompt now ("current"),
    or full text. Returns (system, tool, schema, max_tokens)."""
    tool, schema, current, max_tokens = _steps()[orig["name"]]
    settings = orig.get("settings") or {}
    saved = db.prompts_get([settings.get("prompt")]).get(settings.get("prompt")) or {}
    if orig["name"] == "plan":
        from . import research as rs
        current, schema = rs._plan_prompt("quick" in (saved.get("name") or ""))
    if orig["name"] == "find_claim" and saved.get("name") == "claim finder":  # checks from before 0.7
        from . import extract as ex
        tool, schema, current = "record_central_claim", ex.SCHEMA, ex.SYSTEM
    which = spec.get("prompt") or "saved"
    if which == "saved":
        if not saved.get("text"):
            raise ValueError("The prompt this step ran on wasn't saved.")
        system = saved["text"]
    elif which == "current":
        system = current.replace("{limit}", str(settings.get("line_words", ""))).replace("{hw}", str(settings.get("headline_words", "")))
    else:
        system = which
    return _swap(system, spec.get("edits")), tool, schema, int(settings.get("max_tokens") or max_tokens)


def _frames(check_id, orig):
    """The claim finder also saw the video's frames. Sent again when they're still on disk; noted when not."""
    names = [f.get("name") for f in (orig["input"].get("frames") or []) if f.get("name")]
    if not names:
        return [], ""
    from .pipeline import frames_dir
    from .extract import stamp
    d, frames = frames_dir(check_id), []
    for f in orig["input"]["frames"]:
        p = os.path.join(d, f.get("name") or "")
        if os.path.exists(p):
            with open(p, "rb") as fh:
                frames.append({"t": f.get("t", 0), "jpeg": fh.read()})
    note = "" if len(frames) == len(names) else f"{len(names) - len(frames)} of {len(names)} frames no longer on disk; replayed without them."
    return llm.images_content(frames, stamp), note


def replay_one(check_id, orig, spec, label):
    """Run one replay and save it as a step record. Returns its summary."""
    system, tool, schema, max_tokens = _prompt(orig, spec)
    settings = dict(orig.get("settings") or {})
    model = spec.get("model") or settings.get("model")
    effort = spec.get("effort", settings.get("effort"))
    text = _swap(orig["input"]["text"], spec.get("input_edits"))
    content, note = (_frames(check_id, orig) if orig["name"] == "find_claim" else ([], ""))
    content = content + [{"type": "text", "text": text}]
    new_settings = {**settings, "model": model, "effort": effort, "max_tokens": max_tokens,
                    "prompt": steplog.save_prompt(f"replay {label}: {orig['name']}", system),
                    "replay_of": orig["id"], "change": {k: v for k, v in spec.items() if k != "checks"}}
    # budget.scope with no check: counted in the month's spend, never against the check's own cap
    with budget.scope("", "replay"), steplog.step(check_id, orig["name"], claim_id=orig["claim_id"], run=f"replay:{label}",
                                                  settings=new_settings, inp={"text": text, "frames_note": note}) as st:
        out = llm.structured(model, system, content, tool, schema, max_tokens=max_tokens, effort=effort)
        if note:
            st.rule("replay_frames", False, note, by="code")
        st.out({"model_answer": out})
    return {"step_id": st.id, "claim_id": orig["claim_id"], "usd": st.cost["usd"]}


def start(label, step, checks, spec):
    """Replay `step` on each check in the background. spec: model, effort, prompt ("saved" | "current" | text),
    edits [[old, new]] on the prompt, input_edits [[old, new]] on the input."""
    if step not in STEPS:
        raise ValueError(f"Step must be one of: {', '.join(STEPS)}")
    with _lock:
        if label in _jobs and not _jobs[label].get("ended_at"):
            raise ValueError("A replay with this label is still running.")
        if db.steps_by_run(f"replay:{label}"):
            raise ValueError("This label was used already. Pick a new one.")
        work = [(cid, o) for cid in checks for o in _original(cid, step)]
        missing = [cid for cid in checks if not any(c == cid for c, _ in work)]
        _jobs[label] = {"step": step, "total": len(work), "done": 0, "failed": [], "missing": missing,
                        "started_at": time.time(), "ended_at": None}

    def one(item):
        cid, orig = item
        try:
            replay_one(cid, orig, spec, label)
        except Exception as e:
            _jobs[label]["failed"].append({"check_id": cid, "error": str(e)[:300]})
        finally:
            _jobs[label]["done"] += 1

    def run():
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(one, work))
        _jobs[label]["ended_at"] = time.time()

    threading.Thread(target=run, daemon=True).start()
    return dict(_jobs[label])


def results(label):
    """Old against new for every replay under this label, with cost and time."""
    rows = db.steps_by_run(f"replay:{label}")
    originals = {r["id"]: r for r in db.steps_by_ids([(r.get("settings") or {}).get("replay_of") for r in rows])}
    out = []
    for r in rows:
        o = originals.get((r.get("settings") or {}).get("replay_of")) or {}
        out.append({"check_id": r["check_id"], "claim_id": r["claim_id"], "step": r["name"], "status": r["status"],
                    "error": r.get("error", ""),
                    "old": {"output": o.get("output"), "model": (o.get("settings") or {}).get("model"),
                            "usd": o.get("usd"), "ms": o.get("ms"), "rules": o.get("rules")},
                    "new": {"output": r.get("output"), "model": (r.get("settings") or {}).get("model"),
                            "usd": r.get("usd"), "ms": r.get("ms"), "rules": r.get("rules")}})
    job = dict(_jobs.get(label) or {})
    return {"label": label, "job": job, "usd": round(sum(r.get("usd") or 0 for r in rows), 4), "results": out}
