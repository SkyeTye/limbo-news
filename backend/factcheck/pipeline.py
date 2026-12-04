"""Runs a fact-check from link to report (Diagram 1). One check at a time;
the claims inside a check are traced in parallel. Progress is written to the
database as it goes, so the phone shows claims first and verdicts as they land."""
import os
import queue
import threading
import traceback
from concurrent.futures import ThreadPoolExecutor

from . import budget, capture, config, db, extract, steplog, tracer, web

steplog.define({
    "daily_limit": ("Within the daily check limit.", "code"),
    "monthly_budget": ("Within the monthly budget.", "code"),
    "has_content": ("There is a video, transcript or caption to check.", "code"),
    "transcript_found": ("A transcript was found or made.", "measured"),
    "frames_found": ("Frames were captured, so on-screen text can be read.", "measured"),
    "checkable": ("The video makes a checkable factual claim, not an opinion, joke or prediction.", "model"),
    "quote_in_text": ("The quote is found word for word in the transcript or caption. On-screen text is checked by eye.", "measured"),
    "claim_25_words": ("The claim is 25 words or fewer.", "measured"),
    "no_em_dash": ("No em dashes in the claim.", "measured"),
})

_q = queue.Queue()
_current = {"id": None}
_lock = threading.Lock()
_started = False
_archive_q = queue.Queue()


def start_worker():
    global _started
    with _lock:
        if _started:
            return
        _started = True
    db.init()
    # Anything left running by a restart is marked so it can be retried.
    for c in db.stale_running_checks():
        db.update_check(c["id"], status="error", step="", error="Interrupted by a server restart. Tap Retry.")
        for cl in db.claims_for(c["id"]):
            if cl["status"] in ("queued", "tracing"):
                db.update_claim(cl["id"], status="failed", bottom_line="Interrupted by a server restart.")
    threading.Thread(target=_worker, daemon=True, name="factcheck-worker").start()
    threading.Thread(target=_archiver, daemon=True, name="factcheck-archiver").start()


def submit(job):
    """job: ('check', check_id) or ('claim', check_id, claim_id)."""
    _q.put(job)


def queue_size():
    return _q.qsize()


def current():
    return _current["id"]


def _worker():
    while True:
        job = _q.get()
        try:
            _current["id"] = job[1]
            if job[0] == "check":
                run_check(job[1])
            elif job[0] == "claim":
                run_single_claim(job[1], job[2])
        except Exception:
            traceback.print_exc()
        finally:
            _current["id"] = None
            _q.task_done()


def _archiver():
    """Ask the Wayback Machine to keep copies of every source in a chain, one at a time."""
    while True:
        sid = _archive_q.get()
        try:
            src = db.get_source(sid)
            if src and not src.get("archive_url"):
                snap = web.wayback_save(src["url"])
                if snap:
                    db.update_source(sid, archive_url=snap)
        except Exception:
            pass


def _archive_chain(claim_id):
    for h in db.hops_for(claim_id):
        _archive_q.put(h["source_id"])


def frames_dir(check_id):
    return os.path.join(config.FILES_DIR, "checks", check_id)


def run_check(check_id):
    """v0.6 flow: capture -> the ONE central claim -> trace it live. No context stage."""
    check = db.get_check(check_id)
    if not check:
        return
    warnings = []

    def step(s):
        db.update_check(check_id, step=s)

    def early(**kw):
        fields = {k: v for k, v in kw.items() if v not in (None, "")}
        if fields:
            db.update_check(check_id, **fields)

    try:
        db.update_check(check_id, status="running", step="Starting", error="")
        models = {"extract": config.EXTRACT_MODEL, "trace": config.TRACE_MODEL,
                  "retry": config.RETRY_MODEL if config.OPUS_RETRY else "off"}
        db.merge_check_data(check_id, version=config.VERSION, models=models)

        # 1 · Intake
        with steplog.step(check_id, "intake", settings={"version": config.VERSION, "models": models,
                                                        "daily_limit": config.DAILY_CHECK_LIMIT,
                                                        "monthly_budget_usd": config.MONTHLY_BUDGET_USD},
                          inp={"url": check["url"], "via": check.get("via", "")}) as st:
            for rid, fn in (("daily_limit", budget.take_check), ("monthly_budget", budget.ensure_ai)):
                try:
                    fn()
                except budget.BudgetError as e:
                    st.rule(rid, False, e.public)
                    raise
                st.rule(rid, True)
            st.out({"platform": check.get("platform", ""), "clean_url": check.get("clean_url", "")})

        # 2 · Capture (the transcript is saved as soon as it exists, so the phone can show it)
        with budget.scope(check_id, "capture"), steplog.step(
                check_id, "capture", inp={"url": check["url"]},
                settings={"max_frames": config.MAX_FRAMES, "max_video_seconds": config.MAX_VIDEO_SECONDS,
                          "post_lookup": bool(config.scrape_key()), "transcriber": bool(config.groq_key())}) as st:
            packet = capture.capture(check["url"], frames_dir(check_id), progress=step, on_update=early)
            frames_meta = [{"t": f["t"], "name": f["name"]} for f in packet["frames"]]
            st.rule("has_content", bool(packet["transcript"] or packet["caption"] or packet["frames"]))
            st.rule("transcript_found", bool(packet["transcript"]), packet.get("transcript_source") or "")
            st.rule("frames_found", bool(packet["frames"]), f"{len(packet['frames'])} frames")
            st.out({**{k: v for k, v in packet.items() if k != "frames"}, "frames": frames_meta})
        warnings += packet["warnings"]
        db.update_check(check_id, creator=packet["creator"], posted_at=packet["posted_at"], caption=packet["caption"],
                        transcript=packet["transcript"], transcript_source=packet["transcript_source"], duration=packet["duration"],
                        title=packet.get("title") or "")
        db.merge_check_data(check_id, frames=frames_meta, stats=packet["stats"], comments=packet["comments"], warnings=warnings)
        if not (packet["transcript"] or packet["caption"] or packet["frames"]):
            raise RuntimeError("Nothing to check: no video, transcript or caption could be fetched. " + " ".join(warnings))

        # 3 · The one central claim
        step("Finding the central claim")
        content, picked = extract.build_content(packet)
        with budget.scope(check_id, "extract"), steplog.step(
                check_id, "find_claim",
                settings={"model": config.EXTRACT_MODEL, "prompt": steplog.save_prompt("claim finder", extract.SYSTEM),
                          "frames_sent": len(picked), "frame_cap": extract.EXTRACT_FRAMES, "max_tokens": 1500},
                inp={"text": content[-1]["text"], "frames": [{"t": f["t"], "name": f.get("name", "")} for f in picked]}) as st:
            extracted = extract.extract(packet, content)
            c = extract.central_claim(packet, extracted)
            _claim_rules(st, extracted, c)
            st.out({"model_answer": extracted, "claim": c})
        db.update_check(check_id, title=extracted.get("title", "") or packet.get("title", ""))
        if not c:
            db.merge_check_data(check_id, no_claim=extracted.get("why_not") or "This video makes no specific factual claim to check.")
            db.merge_check_data(check_id, warnings=warnings)
            db.update_check(check_id, status="done", step="")
            return
        db.add_claim(check_id, 0, quote=c["quote"], claim=c["claim"], timestamp=c.get("timestamp", ""), seconds=c.get("seconds"),
                     where_said=c.get("where", ""), type=c["type"], stated_source=c.get("stated_source", ""),
                     central=1, rank=1, quote_verified=1 if c.get("quote_verified") else 0, status="queued")

        # 5 · Trace, 6 · Compare (watched live on the phone)
        _trace_queued(check_id, packet["transcript"], step)

        final = db.claims_for(check_id)
        failed = any(x["status"] == "failed" for x in final)
        db.merge_check_data(check_id, warnings=warnings)
        db.update_check(check_id, status="partial" if (failed or warnings) else "done", step="")
    except budget.BudgetError as e:
        db.merge_check_data(check_id, warnings=warnings)
        db.update_check(check_id, status="error", step="", error=e.public)
    except Exception as e:
        traceback.print_exc()
        db.merge_check_data(check_id, warnings=warnings)
        db.update_check(check_id, status="error", step="", error=str(e)[:400])
    finally:
        budget.finish(check_id)


def _claim_rules(st, extracted, c):
    """Rules for step 3, recorded for testing. Only 'checkable' changes what happens next."""
    st.rule("checkable", bool(extracted.get("checkable", True)) and bool(c), extracted.get("why_not") or "")
    if not c:
        return
    v = c.get("quote_verified")
    st.rule("quote_in_text", v, "On-screen text: compare with the frames." if v is None else "")
    n = len((c.get("claim") or "").split())
    st.rule("claim_25_words", n <= 25, f"{n} words")
    st.rule("no_em_dash", "\u2014" not in (c.get("claim") or ""))


def _trace_queued(check_id, transcript, step):
    check = db.get_check(check_id)
    queued = [c for c in db.claims_for(check_id) if c["status"] == "queued"]
    if not queued:
        return
    step("Tracing the claim to where it started")

    def one(c):
        try:
            tracer.trace_claim(check, c, transcript, bool(c["central"]))
            _archive_chain(c["id"])
        except budget.BudgetError as e:
            db.update_claim(c["id"], status="failed", bottom_line=e.public)
        except Exception as e:
            traceback.print_exc()
            db.update_claim(c["id"], status="failed", bottom_line=f"The trace failed ({str(e)[:150]}). Tap Retry.")

    with ThreadPoolExecutor(max_workers=max(1, len(queued))) as ex:
        list(ex.map(one, queued))


def run_single_claim(check_id, claim_id):
    """'Check this' on a claim that was not traced the first time."""
    check = db.get_check(check_id)
    claim = db.get_claim(claim_id)
    if not check or not claim:
        return
    try:
        budget.ensure_ai()
        db.update_claim(claim_id, status="queued")
        _trace_queued(check_id, check.get("transcript", ""), lambda s: None)
    except budget.BudgetError as e:
        db.update_claim(claim_id, status="failed", bottom_line=e.public)
    finally:
        budget.finish(check_id)
