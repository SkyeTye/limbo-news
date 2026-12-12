"""Runs a fact-check from link to report (Diagram 1). One check at a time;
the claims inside a check are traced in parallel. Progress is written to the
database as it goes, so the phone shows claims first and verdicts as they land."""
import os
import queue
import threading
import contextlib
import traceback
from concurrent.futures import ThreadPoolExecutor

from . import budget, capture, config, db, extract, research, steplog, tracer, web
from . import quick as qk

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
    # 0.7
    "check_cap": ("This check stays under its cost cap.", "code"),
    "screen_read": ("The text on every still was read and saved with its time mark.", "measured"),
    "point_written": ("The point is written (one sentence) and held back from the research.", "measured"),
    "quote_found_word_for_word": ("The quote is found word for word in the transcript, caption or on-screen text (time marks ignored).", "code"),
    "quote_not_stitched": ("The quote is one continuous stretch, never stitched with '...'.", "code"),
    "speech_before_caption": ("Speech and on-screen text outrank the caption.", "model"),
})

# Two lines, each one job at a time: quick checks never wait behind a deep (0.7) check or a Dig deeper.
_q = queue.Queue()        # deep: 0.7 checks, Dig deeper, single claims
_quick_q = queue.Queue()  # quick checks, and finishing a quick check
_current = {"id": None}
_quick_current = {"id": None}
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
    try:
        from . import followup
        followup.interrupted()
    except Exception as e:
        print("[followup] restart cleanup failed:", e)
    threading.Thread(target=_worker, daemon=True, name="factcheck-worker").start()
    threading.Thread(target=_worker, args=(_quick_q, _quick_current), daemon=True, name="factcheck-quick-worker").start()
    threading.Thread(target=_archiver, daemon=True, name="factcheck-archiver").start()


def _is_quick(job):
    if job[0] not in ("check", "finish"):
        return False
    try:
        data = (db.get_check(job[1]) or {}).get("data") or {}
    except Exception:
        return False
    if job[0] == "finish":
        return data.get("lane") == "quick"
    return pipeline_of({"data": data}) == "quick"


def submit(job):
    """job: ('check', check_id) or ('claim', check_id, claim_id)."""
    (_quick_q if _is_quick(job) else _q).put(job)


def queue_size():
    return _q.qsize() + _quick_q.qsize()


def current():
    return _quick_current["id"] or _current["id"]


def _worker(q=None, cur=None):
    q = _q if q is None else q
    cur = _current if cur is None else cur
    while True:
        job = q.get()
        try:
            cur["id"] = job[1]
            if job[0] == "check":
                run_check(job[1])
            elif job[0] == "claim":
                run_single_claim(job[1], job[2])
            elif job[0] == "finish":
                finish_check_07(job[1])
            elif job[0] == "deeper":
                dig_deeper(job[1])
        except Exception:
            traceback.print_exc()
        finally:
            cur["id"] = None
            q.task_done()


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


def pipeline_of(check):
    """Which research process a check runs: what it asked for when created, else the server default."""
    return str(((check or {}).get("data") or {}).get("pipeline") or config.PIPELINE)


def run_check(check_id):
    """v0.6 flow: capture -> the ONE central claim -> trace it live. No context stage."""
    check = db.get_check(check_id)
    if not check:
        return
    if pipeline_of(check) == "0.7":
        return run_check_07(check_id)
    if pipeline_of(check) == "quick":
        with config.quick_lane():
            return run_check_07(check_id, quick=True)
    warnings = []

    def step(s):
        budget.stop_if_cancelled(check_id)
        db.update_check(check_id, step=s)

    def early(**kw):
        look = {k: kw.pop(k) for k in ("cover", "background", "palette", "field", "ripple") if kw.get(k)}
        if look:  # the cover and the check's glow live in data, beside the frames
            db.merge_check_data(check_id, **look)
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
            packet = capture.capture(check["url"], frames_dir(check_id), progress=step, on_update=early,
                                     hint=(check.get("data") or {}).get("dm_media"))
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


# ======================================================================
# SOP v0.7: the 11 steps (research/sop-v0.7.md)
# ======================================================================

def _models_07():
    return {"screen": config.SCREEN_MODEL, "find": config.FIND_MODEL, "plan": config.PLAN_MODEL, "trace": config.TRACE_MODEL,
            "retry": config.RETRY_MODEL if config.OPUS_RETRY else "off", "origin": config.ORIGIN_MODEL,
            "gather": config.GATHER_MODEL, "judge": config.JUDGE_MODEL, "support": config.SUPPORT_MODEL,
            "point": config.POINT_MODEL, "write": config.WRITE_MODEL, "effort": config.STRONG_EFFORT}


def run_check_07(check_id, quick=False):
    """quick (SOP 0.8): the same steps 1 to 4, then the quick research (quick.py) instead of steps 5 to 7."""
    check = db.get_check(check_id)
    warnings = []
    claim_id = None

    def step(s):
        budget.stop_if_cancelled(check_id)
        db.update_check(check_id, step=s)

    def early(**kw):
        look = {k: kw.pop(k) for k in ("cover", "background", "palette", "field", "ripple") if kw.get(k)}
        if look:  # the cover and the check's glow live in data, beside the frames
            db.merge_check_data(check_id, **look)
        fields = {k: v for k, v in kw.items() if v not in (None, "")}
        if fields:
            db.update_check(check_id, **fields)

    def stage(name):  # what the phone shows: claim, who, true, answer, done
        if claim_id:
            db.merge_claim_data(claim_id, stage=name)

    try:
        budget.stop_if_cancelled(check_id)  # cancelled while it waited in line
        db.update_check(check_id, status="running", step="Starting", error="")
        models = _models_07()
        version = config.VERSION_QUICK if quick else config.VERSION_07
        db.merge_check_data(check_id, version=version, pipeline="quick" if quick else "0.7", lane="quick" if quick else "deep",
                            models=models)
        budget.set_cap(check_id, config.QUICK_CAP_USD if quick else config.CHECK_CAP_USD)

        # 1 · Intake
        with steplog.step(check_id, "intake", settings={"version": version, "pipeline": "quick" if quick else "0.7", "models": models,
                                                        "daily_limit": config.DAILY_CHECK_LIMIT, "check_cap_usd": config.CHECK_CAP_USD,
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

        # 2 · Capture
        with budget.scope(check_id, "capture"), steplog.step(
                check_id, "capture", inp={"url": check["url"]},
                settings={"max_frames": config.MAX_FRAMES, "max_video_seconds": config.MAX_VIDEO_SECONDS,
                          "post_lookup": bool(config.scrape_key()), "transcriber": bool(config.groq_key())}) as st:
            packet = capture.capture(check["url"], frames_dir(check_id), progress=step, on_update=early,
                                     hint=(check.get("data") or {}).get("dm_media"))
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

        # 2 · Capture, part 5: the text on every still
        screen = []
        if packet["frames"]:
            step("Reading the text on screen")
            with budget.scope(check_id, "screen"), steplog.step(
                    check_id, "read_screen", settings={"model": config.SCREEN_MODEL, "frames": len(packet["frames"]),
                                                       "prompt": steplog.save_prompt("screen reader 0.7", extract.SCREEN_SYSTEM)},
                    inp={"frames": frames_meta}) as st:
                try:
                    screen = extract.read_screen(packet["frames"])
                    st.rule("screen_read", True, f"{len(screen)} pieces of text")
                except budget.BudgetError:
                    raise
                except Exception as e:  # a blurry or failed read is a warning, not the end of the check
                    warnings.append(f"The on-screen text could not be read ({str(e)[:120]}).")
                    st.rule("screen_read", False, str(e)[:200])
                st.out(screen)
            db.merge_check_data(check_id, screen_text=screen, warnings=warnings)

        # 3 · Find the claim
        step("Finding the claim")
        content, picked = extract.build_content_07(packet, screen)
        with budget.scope(check_id, "extract"), steplog.step(
                check_id, "find_claim",
                settings={"model": config.FIND_MODEL, "prompt": steplog.save_prompt("claim finder 0.7", extract.SYSTEM_07),
                          "frames_sent": len(picked), "frame_cap": extract.EXTRACT_FRAMES, "max_tokens": 2500},
                inp={"text": content[-1]["text"], "frames": [{"t": f["t"], "name": f.get("name", "")} for f in picked]}) as st:
            extracted, found, tries = extract.extract_07(packet, screen, content)
            c = extract.central_claim_07(extracted, found)
            st.rule("checkable", bool(extracted.get("checkable", True)) and bool(c), extracted.get("why_not") or "")
            st.rule("point_written", bool((extracted.get("point") or "").strip()))
            if c:
                st.rule("quote_not_stitched", not extract.STITCH.search(c["quote"]))
                st.rule("quote_found_word_for_word", bool(found), f"in the {found}" + (", after one redo" if tries > 1 else "")
                        if found else "Not found after one redo.")
                st.rule("speech_before_caption", c["where"] != "caption" or not (packet["transcript"] or screen), c["where"])
                n = len((c.get("claim") or "").split())
                st.rule("claim_25_words", n <= 25, f"{n} words")
                st.rule("no_em_dash", "\u2014" not in (c.get("claim") or ""))
            st.out({"model_answer": extracted, "claim": c, "quote_found_in": found, "tries": tries})
        db.update_check(check_id, title=extracted.get("title", "") or packet.get("title", ""))
        db.merge_check_data(check_id, point=(extracted.get("point") or "").strip(), also_heard=extracted.get("also_heard") or [])
        if not c:
            db.merge_check_data(check_id, no_claim=extracted.get("why_not") or "This video makes no specific factual claim to check.",
                                warnings=warnings)
            db.update_check(check_id, status="done", step="")
            return
        if not found:
            warnings.append("The quote could not be found word for word in the transcript, the on-screen text or the caption.")
        claim_id = db.add_claim(check_id, 0, quote=c["quote"], claim=research.no_dash(c["claim"]), timestamp=c.get("timestamp", ""),
                                seconds=c.get("seconds"), where_said=c.get("where", ""), type=c["type"],
                                stated_source=c.get("stated_source", ""), central=1, rank=1,
                                quote_verified=1 if found else 0, status="queued", data={"stage": "claim", "pipeline": "0.7"})
        claim = db.get_claim(claim_id)
        R = {"pipeline": "0.7", "lane": "quick" if quick else "deep"}

        def save():
            db.merge_claim_data(claim_id, v07=R)

        # 4 · Plan before searching
        step("Planning the research")
        plan = research.plan_claim(check_id, claim, quick=quick)
        R.update(plan=plan, documents=[dict(d) for d in plan["documents"]], evidence=[])
        save()

        if quick:  # SOP 0.8: search and read at once, then the judge and the answer
            stage("true")
            qk.research(check, claim, R, save, step)
            # The research is paid for: the cap now only stops runaway spending, never the answer (judge to writer, ~$0.05).
            budget.set_cap(check_id, max(config.QUICK_CAP_USD, budget.spent(check_id) + config.FINISH_RESERVE_USD))
            db.update_claim(claim_id, status="researching")
            step("Settling each part")
            research.settle(check, claim, R)
            save()
            _answer_07(check, claim, R, R["trace"], extracted.get("point"), warnings, step, stage, save)
            qk.remember(db.get_check(check_id), claim, R)
            return

        # 5 · Trace to the origin, 6 · Confirm the origin
        stage("who")
        step("Tracing who said it")
        if plan["origin_shape"] == "documented_fact":
            with steplog.step(check_id, "trace", claim_id=claim_id, settings={"pipeline": "0.7"}) as st:
                st.out({"skipped": True, "why": "A widely documented fact has no single origin, so the research goes straight to Part 2."})
            trace_result, earlier = {"ending": "", "bottom_line": ""}, []
        else:
            trace_result, earlier, attempts = tracer.trace_claim_07(check, claim, packet["transcript"], research.shape_text(plan))
            _archive_chain(claim_id)
        R["trace"] = {"ending": trace_result.get("ending", ""), "bottom_line": trace_result.get("bottom_line", ""),
                      "unknowns": trace_result.get("unknowns", [])}
        step("Confirming where it started")
        R["origin"] = research.confirm_origin(check, claim, plan, trace_result, earlier)
        db.update_claim(claim_id, status="researching")
        save()

        # 7 · Gather the settling documents, 8 · Settle each part
        stage("true")
        step("Gathering the documents")
        research.gather(check, claim, R, R["origin"], save)
        step("Settling each part")
        research.settle(check, claim, R)
        save()

        # 9 to 11 · Write the answer
        _answer_07(check, claim, R, trace_result, extracted.get("point"), warnings, step, stage, save)
        qk.remember(db.get_check(check_id), claim, R)
    except budget.BudgetError as e:
        _stop_07(check_id, claim_id, warnings, e.public)
    except Exception as e:
        traceback.print_exc()
        _stop_07(check_id, claim_id, warnings, str(e)[:400])
    finally:
        budget.finish(check_id)


def _answer_07(check, claim, R, trace_result, point, warnings, step, stage, save):
    """Steps 9 to 11, once the research is done. Also how a check stopped at its cap is finished (finish_check_07)."""
    # 9 · Back to the point, 10 · Write the finding, 11 · Final checks
    check_id, claim_id = check["id"], claim["id"]
    budget.set_cap(check_id, max(config.CHECK_CAP_USD, budget.spent(check_id) + config.FINISH_RESERVE_USD))
    stage("answer")
    step("Writing the answer")
    research.back_to_point(check, claim, R, point)
    research.write_finding(check, claim, R, R["origin"], trace_result)
    save()
    step("Final checks")
    fix, other, ids = research.final_checks(check, claim, R)
    if fix:  # one re-run of the step that caused it
        research.write_finding(check, claim, R, R["origin"], trace_result, attempt=2, fix=fix)
        fix, other, ids = research.final_checks(check, claim, R, attempt=2)
    for sid in ids:
        _archive_q.put(sid)
    problems = fix + other
    warnings += [f"Final checks: {p}" for p in problems]
    save()
    stage("done")
    db.update_claim(claim_id, status="done")
    db.merge_check_data(check_id, warnings=warnings)
    db.update_check(check_id, status="partial" if (problems or warnings) else "done", step="")


def _finishable_07(check_id):
    """The 0.7 claim and its saved research, when a check stopped after the research was done. Else (None, None)."""
    check = db.get_check(check_id)
    claims = [c for c in db.claims_for(check_id) if (c.get("data") or {}).get("pipeline") == "0.7"] if check else []
    claim = next((c for c in claims if c.get("central")), claims[0] if claims else None)
    R = ((claim or {}).get("data") or {}).get("v07") or {}
    if not claim or not R.get("parts") or not R.get("origin"):
        return None, None
    return claim, R


def finish_problem(check_id):
    """Why a check can't be finished, or "" when it can."""
    check = db.get_check(check_id)
    if not check:
        return "No such check."
    if check["status"] in ("queued", "running"):
        return "Already running."
    if check["status"] == "done":
        return "This check is already finished."
    if _finishable_07(check_id)[0] is None:
        return "This check stopped before its research was done, so it can't be finished. Run it again instead."
    return ""


def finish_check_07(check_id):
    """Finish a 0.7 check that stopped (usually at its cost cap) after the research: run steps 9 to 11 from what was saved.
    Nothing is searched or read again, so it costs a few cents."""
    check = db.get_check(check_id)
    claim, R = _finishable_07(check_id)
    if not claim:
        return
    warnings = [w for w in ((check.get("data") or {}).get("warnings") or []) if not w.startswith("Stopped early:")]

    def step(s):
        budget.stop_if_cancelled(check_id)
        db.update_check(check_id, step=s)

    def stage(name):
        db.merge_claim_data(claim["id"], stage=name)

    def save():
        db.merge_claim_data(claim["id"], v07=R)

    trace_result = dict(R.get("trace") or {})
    db.update_check(check_id, status="running", step="Writing the answer", error="")
    db.update_claim(claim["id"], status="researching")
    try:
        with (config.quick_lane() if R.get("lane") == "quick" else contextlib.nullcontext()):
            _answer_07(check, claim, R, trace_result, (check.get("data") or {}).get("point"), warnings, step, stage, save)
    except budget.BudgetError as e:
        _stop_07(check_id, claim["id"], warnings, e.public)
    except Exception as e:
        traceback.print_exc()
        _stop_07(check_id, claim["id"], warnings, str(e)[:400])
    finally:
        budget.finish(check_id)


def _stop_07(check_id, claim_id, warnings, reason):
    """A 0.7 check that stops partway keeps what it found. With a claim it's partial, without one it's an error."""
    if reason == budget.CANCELLED:  # the person stopped it: it leaves the list, nothing more to show
        if claim_id:
            db.update_claim(claim_id, status="stopped")
            db.merge_claim_data(claim_id, stage="stopped", stopped=reason)
        db.update_check(check_id, status="error", step="", error=reason)
        return
    if claim_id:
        warnings = warnings + [f"Stopped early: {reason}"]
        claim = db.get_claim(claim_id) or {}
        if claim.get("status") in ("queued", "tracing", "researching"):
            db.update_claim(claim_id, status="stopped" if claim.get("ending") else "failed",
                            bottom_line=claim.get("bottom_line") or reason[:200])
        db.merge_claim_data(claim_id, stage="stopped", stopped=reason)
        db.merge_check_data(check_id, warnings=warnings)
        db.update_check(check_id, status="partial", step="", error=reason)
    else:
        db.merge_check_data(check_id, warnings=warnings)
        db.update_check(check_id, status="error", step="", error=reason)


# ======================================================================
# SOP 0.8: Dig deeper. The 0.7 research on a quick check's claim, seeded with what the quick check found.
# ======================================================================

def deeper_problem(check_id):
    """Why a check can't dig deeper, or "" when it can."""
    check = db.get_check(check_id)
    if not check:
        return "No such check."
    if check["status"] in ("queued", "running"):
        return "Already running."
    claim, R = _finishable_07(check_id)
    if not claim:
        return "This check has no finished research to dig into. Run it again instead."
    if R.get("lane") != "quick":
        return "This check already has the deep research."
    return ""


def dig_deeper(check_id):
    """Steps 5 to 11 of 0.7 on the same claim. The quick plan is kept (it was made before any search). Passages the quick
    check recorded stay; documents it found stay found; the rest are looked for again. Pages it read are in the library,
    so reading them again is free. The quick answer is kept beside the new one (data.quick_v07)."""
    check = db.get_check(check_id)
    claim, quickR = _finishable_07(check_id)
    if not claim:
        return
    claim_id = claim["id"]
    warnings = [w for w in ((check.get("data") or {}).get("warnings") or []) if not w.startswith("Stopped early:")]
    R = {"pipeline": "0.7", "lane": "deep", "plan": quickR["plan"], "evidence": [dict(e) for e in quickR.get("evidence") or []],
         "documents": [dict(d) if d.get("status") == "found" else {**d, "status": "not_looked", "reason": "", "searched": ""}
                       for d in quickR.get("documents") or []],
         "seeded_from": "quick", "memory": quickR.get("memory") or []}

    def step(s):
        budget.stop_if_cancelled(check_id)
        db.update_check(check_id, step=s)

    def stage(name):
        db.merge_claim_data(claim_id, stage=name)

    def save():
        db.merge_claim_data(claim_id, v07=R)

    try:
        db.merge_claim_data(claim_id, quick_v07=quickR)
        db.update_check(check_id, status="running", step="Digging deeper", error="")
        db.update_claim(claim_id, status="tracing")
        db.merge_check_data(check_id, lane="deep", version=config.VERSION_07)
        budget.set_cap(check_id, budget.spent(check_id) + config.CHECK_CAP_USD)
        save()
        stage("who")
        step("Tracing who said it")
        if R["plan"]["origin_shape"] == "documented_fact":
            trace_result, earlier = {"ending": "", "bottom_line": ""}, []
        else:
            trace_result, earlier, _attempts = tracer.trace_claim_07(check, claim, check.get("transcript") or "",
                                                                     research.shape_text(R["plan"]))
            _archive_chain(claim_id)
        R["trace"] = {"ending": trace_result.get("ending", ""), "bottom_line": trace_result.get("bottom_line", ""),
                      "unknowns": trace_result.get("unknowns", [])}
        step("Confirming where it started")
        R["origin"] = research.confirm_origin(check, claim, R["plan"], trace_result, earlier)
        if (quickR.get("trick") or {}).get("type") not in (None, "", "other"):
            R["trick"] = quickR["trick"]
        db.update_claim(claim_id, status="researching")
        save()
        stage("true")
        step("Gathering the documents")
        research.gather(check, claim, R, R["origin"], save)
        step("Settling each part")
        research.settle(check, claim, R)
        save()
        _answer_07(check, claim, R, trace_result, (check.get("data") or {}).get("point"), warnings, step, stage, save)
        qk.remember(db.get_check(check_id), claim, R)
    except budget.BudgetError as e:
        _stop_07(check_id, claim_id, warnings, e.public)
    except Exception as e:
        traceback.print_exc()
        _stop_07(check_id, claim_id, warnings, str(e)[:400])
    finally:
        budget.finish(check_id)
