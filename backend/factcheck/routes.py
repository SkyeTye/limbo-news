"""Web routes for the fact-checker: the private /check pages and /api/check/*.

Security (basic, as decided 2026-10-30):
- Everything under /check and /api/check needs the password (FACTCHECK_PASSWORD).
- The iPhone Shortcut uses a separate token, derived from the password and never
  shown on screen unless you tap Show, so screen recordings don't leak it.
  Changing the password replaces the token and signs everyone out.
- noindex headers + robots.txt so search engines skip it. Daily check limit in budget.py.
- The iPhone app signs in with an invite code (made under Settings > App testers), traded once
  for a device token sent as "Authorization: Bearer <token>". App tokens can read checks and
  start them; deleting and archiving need an admin invite; Settings and invites need the password.
"""
import hashlib
import hmac
import os
import re
import time
from collections import defaultdict, deque
from datetime import timedelta

from flask import Blueprint, abort, redirect, g, jsonify, make_response, request, send_file, send_from_directory, session

from . import budget, capture, config, db, followup, instagram, pipeline, push, replay, research, rework, share, steplog

bp = Blueprint("factcheck", __name__)
_fails = defaultdict(deque)
_research_queue = None
_storage = None


def register(app, research_queue=None, storage=None):
    global _research_queue, _storage
    _research_queue, _storage = research_queue, storage
    pw = config.password()
    app.secret_key = os.environ.get("SECRET_KEY") or hashlib.sha256(("limbo-session:" + (pw or os.urandom(16).hex())).encode()).hexdigest()
    app.config.update(SESSION_COOKIE_SAMESITE="Lax", SESSION_COOKIE_HTTPONLY=True,
                      SESSION_COOKIE_SECURE=bool(os.environ.get("RAILWAY_ENVIRONMENT") or os.environ.get("RAILWAY_PROJECT_ID")),
                      PERMANENT_SESSION_LIFETIME=timedelta(days=120))
    app.register_blueprint(bp)
    pipeline.start_worker()
    instagram.start()
    push.start()


# ---------- auth ----------

def _fingerprint():
    return hashlib.sha256(("fc:" + config.password()).encode()).hexdigest()[:20]


def ingest_token():
    pw = config.password()
    return hmac.new(pw.encode(), b"factcheck-ingest", hashlib.sha256).hexdigest()[:40] if pw else ""


def _authed():
    if not config.password():
        return False
    if session.get("fc") == _fingerprint():
        return True
    return False


def _token_ok():
    tok = ingest_token()
    got = (request.headers.get("Authorization") or "").replace("Bearer ", "").strip()
    return bool(tok) and hmac.compare_digest(got, tok)


def _app_device():
    """The iPhone app's device for this request's Bearer token, or None. The Shortcut's token is not an app token."""
    if "app_device" not in g:
        got = (request.headers.get("Authorization") or "").replace("Bearer ", "").strip()
        tok = ingest_token()
        g.app_device = None if (not got or (tok and hmac.compare_digest(got, tok))) else db.app_device_for_token(got)
    return g.app_device


def _require():
    """Signed in on the website, or the iPhone app."""
    if not config.password():
        abort(503, "The fact-checker is off until FACTCHECK_PASSWORD is set in Railway.")
    if not (_authed() or _app_device()):
        abort(401)


def _require_admin():
    """Signed in on the website, or the app with an admin invite (deleting and archiving)."""
    _require()
    if not _authed() and not (_app_device() or {}).get("admin"):
        abort(403)


def _require_web():
    """Signed in on the website with the password. Never the app (Settings holds the Shortcut's token)."""
    if not config.password():
        abort(503, "The fact-checker is off until FACTCHECK_PASSWORD is set in Railway.")
    if not _authed():
        abort(401)


def _ip():
    return (request.headers.get("X-Forwarded-For") or request.remote_addr or "").split(",")[0].strip()


@bp.after_request
def _noindex(resp):
    if request.path.startswith(("/check", "/api/check", "/s/")):
        resp.headers["X-Robots-Tag"] = "noindex, nofollow, noarchive"
        resp.headers["Referrer-Policy"] = "no-referrer"
        if request.path.startswith("/api/check"):
            resp.headers["Cache-Control"] = "no-store"
    return resp


@bp.errorhandler(401)
def _e401(e):
    return jsonify({"error": "Sign in first.", "auth": False}), 401


@bp.errorhandler(403)
def _e403(e):
    return jsonify({"error": "Your invite can't do that."}), 403


@bp.route("/robots.txt")
def robots():
    return "User-agent: *\nDisallow: /check\nDisallow: /api/\n", 200, {"Content-Type": "text/plain"}


@bp.route("/api/check/session")
def session_info():
    return jsonify({"configured": bool(config.password()), "authed": _authed()})


@bp.route("/api/check/login", methods=["POST"])
def login():
    if not config.password():
        return jsonify({"error": "Set FACTCHECK_PASSWORD in Railway first."}), 503
    q = _fails[_ip()]
    while q and q[0] < time.time() - 900:
        q.popleft()
    if len(q) >= 8:
        return jsonify({"error": "Too many tries. Wait 15 minutes."}), 429
    pw = ((request.get_json(silent=True) or {}).get("password") or "")
    if not hmac.compare_digest(pw.encode(), config.password().encode()):
        q.append(time.time())
        time.sleep(0.6)
        return jsonify({"error": "Wrong password."}), 401
    session.permanent = True
    session["fc"] = _fingerprint()
    return jsonify({"ok": True})


@bp.route("/api/check/logout", methods=["POST"])
def logout():
    session.pop("fc", None)
    return jsonify({"ok": True})


# ---------- pages ----------

def _frontend():
    return os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "frontend"))


@bp.route("/check")
@bp.route("/check/")
@bp.route("/check/<path:_rest>")
def page(_rest=None):
    return send_from_directory(_frontend(), "check.html")


@bp.route("/check/audit/<cid>")
def audit_page(cid):
    """The audit tool: every step of a check, its rules, and the tool calls under it. Its data needs sign-in."""
    return send_from_directory(_frontend(), "audit.html")


# ---------- API ----------

@bp.route("/api/check", methods=["POST"])
def create():
    if not (_authed() or _token_ok() or (config.password() and _app_device())):
        if not config.password():
            return jsonify({"error": "Set FACTCHECK_PASSWORD in Railway first."}), 503
        return jsonify({"error": "Not signed in (or the Shortcut's Authorization value is wrong)."}), 401
    body = request.get_json(silent=True) or request.form.to_dict() or {}
    raw = capture.first_url(body.get("url") or "") or capture.first_url(body.get("text") or "")
    url = capture.clean_url(raw)
    if not url:
        return jsonify({"error": "That does not look like a link. Share or paste the video link."}), 400
    origin = request.host_url.rstrip("/")
    if request.headers.get("X-Forwarded-Proto") == "https":
        origin = origin.replace("http://", "https://", 1)
    force = bool(body.get("force"))
    want = str(body.get("pipeline") or "")
    # SOP 0.8: a new check is always the quick check. Older app builds still ask for "0.7"; the full research is
    # now Dig deeper, on a finished quick check. "0.7" stays available for "Run again with 0.7" (retry).
    want = "quick" if want in ("0.7", "quick") else ""
    existing = db.find_check_by_url(url)
    if existing and existing["status"] in ("queued", "running"):  # never two runs of the same post at once
        return jsonify({"ok": True, "id": existing["id"], "duplicate": True, "open_url": f"{origin}/check/{existing['id']}",
                        "message": "Already checking this one. Opening it."})
    had = (existing.get("data") or {}).get("pipeline") if existing else None
    # A quick check asked for a video that already has the deep research gets the deep one: it's the fuller answer.
    same_pipeline = not want or (existing and (had == want or (want == "quick" and had == "0.7")))
    if existing and not force and existing["status"] != "error" and same_pipeline:
        return jsonify({"ok": True, "id": existing["id"], "duplicate": True, "open_url": f"{origin}/check/{existing['id']}",
                        "message": "Already checked. Opening it."})
    try:
        budget.ensure_ai()
    except budget.BudgetError as e:
        return jsonify({"error": e.public}), 429
    cid = db.create_check(url, url, capture.platform_of(url), via="share" if body.get("via") == "share" else "app")
    if want:
        db.merge_check_data(cid, pipeline=want)
    if _app_device():  # who started it, for their list and notifications later
        db.merge_check_data(cid, by=_app_device()["invite_id"])
    pipeline.submit(("check", cid))
    return jsonify({"ok": True, "id": cid, "open_url": f"{origin}/check/{cid}",
                    "message": "Checking. The answer shows up in about a minute."})


def _ensure_background(check):
    """Checks from before backgrounds existed get one the first time they're seen, from the cover or a frame.
    Returns True when it made one."""
    data = check.get("data") or {}
    if (data.get("background") and data.get("field")) or check.get("status") in ("queued", "running") or data.get("background_failed"):
        return False
    d = pipeline.frames_dir(check["id"])
    names = [data.get("cover")] if data.get("cover") else []
    frames = [f.get("name") for f in data.get("frames") or [] if f.get("name")]
    if frames:
        names.append(frames[len(frames) // 3])
    for name in names:
        try:
            with open(os.path.join(d, name), "rb") as f:
                raw = f.read()
        except (OSError, TypeError):
            continue
        if capture.make_background(raw, d, lambda **kw: db.merge_check_data(check["id"], **kw), cover=not data.get("cover")):
            return True
    # nothing to build from (no cover, no frames): a stand-in glow, so the page never stays blank
    if not data.get("palette") and capture.make_background(capture.stand_in_picture(check["id"]), d, lambda **kw: db.merge_check_data(check["id"], **kw)):
        return True
    db.merge_check_data(check["id"], background_failed=True)  # don't try again
    return False


@bp.route("/api/checks")
def list_checks():
    _require()
    archived = request.args.get("archived") == "1"
    checks = db.list_checks(archived=archived)
    made = 0
    for c in checks:
        if made < 3 and _ensure_background(c):  # a few per load, so the list stays quick
            made += 1
            c["data"] = (db.get_check(c["id"]) or c).get("data")
        c["topic"] = _topic(c)
    return jsonify({"checks": checks, "archived_count": db.count_archived(),
                    "queue": pipeline.queue_size(), "current": pipeline.current()})


def _topic(c):
    """The finding's topic, else a free keyword guess for older checks."""
    central = c.get("central") or {}
    return central.get("topic") or research.guess_topic(" ".join([c.get("title") or "", central.get("claim") or ""]))


@bp.route("/api/documents")
def list_documents():
    """The app's Documents page: every source the finished checks used, most used first."""
    _require()
    return jsonify({"documents": db.list_documents()})


@bp.route("/api/check/<cid>/archive", methods=["POST"])
def archive(cid):
    _require_admin()
    if not db.get_check(cid):
        abort(404)
    archived = (request.get_json(silent=True) or {}).get("archived", True)
    db.set_archived(cid, bool(archived))
    return jsonify({"ok": True, "archived": bool(archived)})


@bp.route("/api/check/<cid>/cancel", methods=["POST"])
def cancel(cid):
    """Stop a running check. It stops at its next step or paid call, and leaves the list."""
    _require()
    check = db.get_check(cid)
    if not check:
        abort(404)
    if check["status"] not in ("queued", "running"):
        return jsonify({"ok": True, "already": check["status"]})
    budget.cancel(cid)
    db.merge_check_data(cid, cancelled=True)
    db.set_archived(cid, True)
    if check["status"] == "queued":
        db.update_check(cid, status="error", step="", error=budget.CANCELLED)
    else:
        db.update_check(cid, step="Stopping")
    return jsonify({"ok": True})


@bp.route("/api/check/<cid>/live", methods=["POST"])
def live_activity(cid):
    """The app hands over a Live Activity's push token, so it keeps moving while the app is closed."""
    _require()
    device = _app_device()
    if not device:
        abort(403)
    if not db.get_check(cid):
        abort(404)
    b = request.get_json(silent=True) or {}
    token, bundle = str(b.get("token") or "").lower(), str(b.get("bundle") or "")
    if not re.fullmatch(r"[0-9a-f]{32,400}", token) or not push.bundle_ok(bundle):
        return jsonify({"error": "That isn't a Live Activity token."}), 400
    db.live_add(token, cid, device["id"], bundle, bool(b.get("sandbox")))
    return jsonify({"ok": True, "push": push.ready()})  # push false: no Apple key yet, only the open app updates it


@bp.route("/api/check/<cid>", methods=["DELETE"])
def delete(cid):
    _require_admin()
    check = db.get_check(cid)
    if not check:
        abort(404)
    if check["status"] in ("queued", "running"):
        return jsonify({"error": "This check is still running. Archive it, or wait for it to finish."}), 409
    db.delete_check(cid)
    import shutil
    shutil.rmtree(pipeline.frames_dir(cid), ignore_errors=True)
    return jsonify({"ok": True})


def _claim_view(c):
    chain = db.chain_for(c["id"]) if c["status"] not in ("opinion", "unchecked") else []
    return {**c, "chain": chain, "max_depth": len(chain)}


@bp.route("/api/check/<cid>")
def get_check(cid):
    _require()
    check = db.get_check(cid)
    if not check:
        abort(404)
    if _ensure_background(check):
        check = db.get_check(cid)
    claims = [_claim_view(c) for c in db.claims_for(cid)]
    for c in claims:
        (c.get("data") or {}).pop("factchecks_raw", None)
    # The app's "Something went wrong" page offers Finish when the research is saved (a few cents).
    finishable = check["status"] not in ("queued", "running", "done") and not pipeline.finish_problem(cid)
    return jsonify({**check, "claims": claims, "voices": db.voices_for(cid), "second_opinions": db.second_opinions_for(cid),
                    "finishable": finishable})


def _check_with_claims(cid):
    check = db.get_check(cid)
    return {**check, "claims": db.claims_for(cid)} if check else None


@bp.route("/api/check/<cid>/share", methods=["POST"])
def share_check(cid):
    """A public link for one check (the same link every time), and its card image. Only finished 0.7 checks."""
    _require()
    check = _check_with_claims(cid)
    if not check:
        abort(404)
    # "partial" is a finished check that logged a warning along the way: it still has its answer.
    if check["status"] not in ("done", "partial") or not share.finding_of(check):
        return jsonify({"error": "Only a finished check can be shared."}), 409
    tok = db.share_token(cid)
    origin = request.host_url.rstrip("/")
    return jsonify({"ok": True, "url": f"{origin}/s/{tok}", "image": f"{origin}/s/{tok}/card.png"})


def _shared(token):
    cid = db.check_for_share(token) if len(token) < 40 else None
    check = _check_with_claims(cid) if cid else None
    if not check or not share.finding_of(check):
        abort(404)
    return check


# ---------- after a check: search its pages, ask follow-ups (SOP 0.7.8) ----------

def _done_check(cid):
    check = _check_with_claims(cid)
    if not check:
        abort(404)
    if check["status"] in ("queued", "running"):
        abort(409)
    return check


@bp.route("/api/check/<cid>/search")
def search_check(cid):
    """Every sentence in the pages this check read that matches the words, forgiving endings and small typos."""
    _require()
    check = _done_check(cid)
    q = (request.args.get("q") or "").strip()[:200]
    return jsonify(followup.search(check, q))


@bp.route("/api/check/<cid>/followups")
def list_followups(cid):
    _require()
    if not db.get_check(cid):
        abort(404)
    return jsonify({"followups": db.followups_for(cid)})


@bp.route("/api/check/<cid>/followups", methods=["POST"])
def ask_followup(cid):
    """Answer a question from the check's own material (a few seconds). Research waits for a tap."""
    _require()
    check = _done_check(cid)
    q = re.sub(r"\s+", " ", ((request.get_json(silent=True) or {}).get("question") or "")).strip()[:300]
    if len(q) < 3:
        return jsonify({"error": "Ask a question."}), 400
    old = db.followups_for(cid)
    same = next((f for f in old if f["question"].lower() == q.lower() and f["status"] != "error"), None)
    if same:
        return jsonify(same)
    if len(old) >= followup.MAX_QUESTIONS:
        return jsonify({"error": "This check has all the follow-ups it can take."}), 429
    fid = db.add_followup(cid, q)
    return jsonify(followup.answer(check, fid, q))


@bp.route("/api/check/<cid>/followups/<fid>/research", methods=["POST"])
def research_followup(cid, fid):
    """Look into it: a short research round for a question the check didn't answer. Poll the follow-ups for the result."""
    _require()
    _done_check(cid)
    fu = db.get_followup(fid)
    if not fu or fu["check_id"] != cid:
        abort(404)
    if fu["status"] == "researching":
        return jsonify(fu)
    rounds = sum(1 for f in db.followups_for(cid) if f["status"] in ("researching", "done"))
    if rounds >= followup.MAX_RESEARCH:
        return jsonify({"error": "This check has used all its research rounds."}), 429
    followup.start_research(cid, fid)
    return jsonify(db.get_followup(fid))


@bp.route("/s/<token>")
def shared_page(token):
    """Public: anyone with the link sees this one check's findings and sources."""
    check = _shared(token)
    resp = make_response(share.page(check, token, request.host_url.rstrip("/")))
    resp.headers["Content-Type"] = "text/html; charset=utf-8"
    resp.headers["Cache-Control"] = "public, max-age=300"
    return resp


_OPEN_PAGE = """<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>Limbo</title><style>
html,body{margin:0;min-height:100vh;background:#0a090d;color:#f4f1fa;font:16px/1.45 -apple-system,system-ui,sans-serif}
main{position:fixed;inset:auto 0 0 0;padding:28px 24px 40px;opacity:0;transition:opacity .3s}main.show{opacity:1}
a{display:block;border-radius:999px;padding:15px 18px;text-align:center;text-decoration:none;font-weight:600;margin-top:12px}
.app{background:#f4f1fa;color:#0a090d}.web{color:#c9c6d6;border:1px solid #2c2a33}
</style></head><body><main id="m"><a class="app" href="limbo://s/{tok}">Open in the Limbo app</a>
<a class="web" href="/s/{tok}">See it on the web</a></main>
<script>location.replace("limbo://s/{tok}");setTimeout(function(){document.getElementById("m").className="show"},1200)</script>
</body></html>"""


@bp.route("/open/<token>")
@bp.route("/o/<token>")
def open_shared(token):
    """The link a DM answer carries: on an iPhone it opens the check in the app (limbo://s/<token>), with the web page
    one tap away; anywhere else it goes straight to the web page."""
    _shared(token)
    ua = (request.headers.get("User-Agent") or "").lower()
    if not any(k in ua for k in ("iphone", "ipad", "ipod")):
        return redirect(f"/s/{token}")
    resp = make_response(_OPEN_PAGE.replace("{tok}", token))
    resp.headers["Content-Type"] = "text/html; charset=utf-8"
    return resp


@bp.route("/api/app/share/<token>")
def app_shared_check(token):
    """The app turns a shared link (limbo://s/<token>) into the check to open."""
    _require()
    cid = db.check_for_share(token) if len(token) < 40 else None
    if not cid or not db.get_check(cid):
        abort(404)
    return jsonify({"id": cid})


@bp.route("/s/<token>/card.png")
def shared_card(token):
    check = _shared(token)
    resp = make_response(share.card(check))
    resp.headers["Content-Type"] = "image/png"
    resp.headers["Cache-Control"] = "public, max-age=300"
    return resp


@bp.route("/s/<token>/bg.jpg")
def shared_background(token):
    """The check's own glow, for the shared page's background."""
    path = share.background_path(_shared(token))
    if not path:
        abort(404)
    resp = send_file(path, mimetype="image/jpeg", max_age=86400)
    return resp


SHARED_FONTS = {"geist.ttf": "Geist-Regular.ttf", "geist-semibold.ttf": "Geist-SemiBold.ttf",
                "geist-mono.ttf": "GeistMono-Medium.ttf", "archivo.ttf": "Archivo-ExpandedExtraBold.ttf"}


@bp.route("/s/font/<name>")
def shared_font(name):
    """The app's fonts, for the shared page (they ship with the server for the share card)."""
    if name not in SHARED_FONTS:
        abort(404)
    return send_from_directory(share.FONTS, SHARED_FONTS[name], mimetype="font/ttf", max_age=31536000)


@bp.route("/api/check/<cid>/finish", methods=["POST"])
def finish(cid):
    """Finish a check that stopped after its research (usually at the cost cap): only the answer is written."""
    _require()
    problem = pipeline.finish_problem(cid)
    if problem:
        return jsonify({"error": problem}), 404 if problem == "No such check." else 409
    db.update_check(cid, status="queued", step="Waiting to finish", error="")
    pipeline.submit(("finish", cid))
    return jsonify({"ok": True, "id": cid})


@bp.route("/api/check/<cid>/deeper", methods=["POST"])
def dig_deeper(cid):
    """Dig deeper (SOP 0.8): run the full 0.7 research on a quick check, starting from what it already found."""
    _require()
    problem = pipeline.deeper_problem(cid)
    if problem:
        return jsonify({"error": problem}), 404 if problem == "No such check." else 409
    try:
        budget.ensure_ai()
    except budget.BudgetError as e:
        return jsonify({"error": e.public}), 429
    db.update_check(cid, status="queued", step="Waiting to dig deeper", error="")
    pipeline.submit(("deeper", cid))
    return jsonify({"ok": True, "id": cid})


@bp.route("/api/replays")
def replays_list():
    """Step replays run so far (testing): label, step, how many, cost."""
    _require_web()
    return jsonify({"replays": db.replay_labels(), "steps": list(replay.STEPS)})


@bp.route("/api/replays", methods=["POST"])
def replays_start():
    """Replay one model step on saved checks with one change. Body: label, step, checks [ids], and the change:
    model, effort, prompt ("saved" | "current" | full text), edits [[old, new]], input_edits [[old, new]]."""
    _require_web()
    body = request.get_json(silent=True) or {}
    label = re.sub(r"[^a-z0-9_-]", "", (body.get("label") or "").lower())[:40]
    checks = [c for c in body.get("checks") or [] if isinstance(c, str)][:50]
    if not label or not checks:
        return jsonify({"error": "Give a label (letters, numbers, - or _) and at least one check id."}), 400
    try:
        budget.ensure_ai()
        spec = {k: body[k] for k in ("model", "effort", "prompt", "edits", "input_edits") if body.get(k) is not None}
        job = replay.start(label, body.get("step") or "", checks, spec)
    except budget.BudgetError as e:
        return jsonify({"error": e.public}), 429
    except ValueError as e:
        return jsonify({"error": str(e)}), 400
    return jsonify({"ok": True, "label": label, "job": job})


@bp.route("/api/replays/<label>")
def replays_get(label):
    """Old against new for each check in a replay, with cost and time."""
    _require_web()
    return jsonify(replay.results(label))


@bp.route("/api/check/<cid>/retry", methods=["POST"])
def retry(cid):
    _require()
    check = db.get_check(cid)
    if not check:
        abort(404)
    if check["status"] in ("queued", "running"):
        return jsonify({"error": "Already running."}), 409
    # A second tap (or a slow network) must not start a second run: hand back the run already going.
    again = (check.get("data") or {}).get("retried_as")
    newer = db.get_check(again) if again else None
    if not (newer and newer["status"] in ("queued", "running")):
        latest = db.find_check_by_url(check["clean_url"])
        newer = latest if latest and latest["id"] != cid and latest["status"] in ("queued", "running") else None
    if newer:
        return jsonify({"ok": True, "id": newer["id"], "replaces": cid, "duplicate": True})
    body = request.get_json(silent=True) or {}
    want = str(body.get("pipeline") or (check.get("data") or {}).get("pipeline") or "")
    new_id = db.create_check(check["url"], check["clean_url"], check["platform"], via=check.get("via", "app"))
    if want in ("0.7", "quick"):  # "Run again with 0.7": test the new research on a video already checked
        db.merge_check_data(new_id, pipeline=want)
    db.merge_check_data(cid, retried_as=new_id)
    pipeline.submit(("check", new_id))
    db.set_archived(cid, True)  # the new check replaces this one in the list; it stays in the archive
    return jsonify({"ok": True, "id": new_id, "replaces": cid})


@bp.route("/api/check/<cid>/claims/<claim_id>/trace", methods=["POST"])
def trace_one(cid, claim_id):
    _require()
    claim = db.get_claim(claim_id)
    if not claim or claim["check_id"] != cid:
        abort(404)
    if claim["status"] in ("queued", "tracing", "researching"):
        return jsonify({"error": "Already running."}), 409
    if (claim.get("data") or {}).get("pipeline") == "0.7":
        return jsonify({"error": "This check used the 0.7 research. Run the whole check again instead."}), 409
    if claim["status"] in ("failed", "done", "stopped"):
        db.reorder_hops(claim_id, [], [h["id"] for h in db.hops_for(claim_id)])  # start a clean chain
    db.update_claim(claim_id, status="queued", verdict="", ending="", confidence="", bottom_line="")
    db.add_event(cid, claim_id, "check_claim")
    pipeline.submit(("claim", cid, claim_id))
    return jsonify({"ok": True})


@bp.route("/api/check/<cid>/claims/<claim_id>/deeper", methods=["POST"])
def deeper(cid, claim_id):
    _require()
    claim = db.get_claim(claim_id)
    check = db.get_check(cid)
    if not claim or not check or claim["check_id"] != cid:
        abort(404)
    if not (_research_queue and _storage):
        return jsonify({"error": "The deep research pipeline is not available."}), 503
    existing = (claim.get("data") or {}).get("deeper_article")
    if existing:
        return jsonify({"ok": True, "article_id": existing, "url": f"/article/{existing}"})
    chain = db.chain_for(claim_id)
    topic = (f"{claim['claim']} (claim made in a {capture.PLATFORM_NAME.get(check['platform'], 'social')} video by "
             f"{check.get('creator') or 'a creator'}: \"{claim['quote']}\")")
    if chain:
        topic += " Known sources so far: " + "; ".join(h["url"] for h in chain[:6])
    job = _storage.create_job(topic)
    _research_queue.submit(topic, job["id"])
    db.merge_claim_data(claim_id, deeper_article=job["id"])
    db.add_event(cid, claim_id, "deeper")
    return jsonify({"ok": True, "article_id": job["id"], "url": f"/article/{job['id']}"})


@bp.route("/api/check/<cid>/events", methods=["POST"])
def event(cid):
    _require()
    b = request.get_json(silent=True) or {}
    action = str(b.get("action") or "")
    if action not in {"view", "open_receipts", "open_saved", "open_live", "open_archive", "open_file", "open_video", "open_log"}:
        return jsonify({"error": "unknown action"}), 400
    db.add_event(cid, b.get("claim_id") or "", action, b.get("depth") or 0, b.get("max_depth") or 0, b.get("source_id") or "")
    return jsonify({"ok": True})


@bp.route("/api/check/<cid>/audit")
def audit(cid):
    _require()
    return jsonify({"audit": db.audit_for(cid)})


@bp.route("/api/check/<cid>/steps")
def steps(cid):
    """Step records for the audit page: each step with its rules and the tool calls made during it,
    the frozen search results, the prompts the steps ran on, and other checks of the same video to compare."""
    _require()
    check = db.get_check(cid)
    if not check:
        abort(404)
    run = request.args.get("run") or None
    rows = db.steps_for(cid, run=run)
    by_step, loose = defaultdict(list), []
    for e in db.audit_for(cid):
        (by_step[e["step_id"]] if e.get("step_id") else loose).append(e)
    for s in rows:
        s["events"] = by_step.get(s["id"], [])
    versions = [v for s in rows for k, v in (s.get("settings") or {}).items() if k in ("prompt", "tools") and isinstance(v, str)]
    data = check.get("data") or {}
    claims = [{k: c.get(k) for k in ("id", "claim", "quote", "where_said", "timestamp", "status", "ending", "verdict",
                                     "confidence", "bottom_line", "model")} for c in db.claims_for(cid)]
    others = [{"id": o["id"], "status": o["status"], "created_at": o["created_at"], "version": (o.get("data") or {}).get("version", ""),
               "usd": ((o.get("data") or {}).get("cost") or {}).get("usd"), "this": o["id"] == cid}
              for o in db.checks_for_url(check.get("clean_url") or "")]
    resp = jsonify({
        "check": {"id": cid, "url": check.get("url"), "platform": check.get("platform"), "creator": check.get("creator"),
                  "title": check.get("title"), "status": check.get("status"), "error": check.get("error"),
                  "created_at": check.get("created_at"), "version": data.get("version", ""), "models": data.get("models", {}),
                  "cost": data.get("cost", {}), "no_claim": data.get("no_claim", ""), "claims": claims},
        "steps": rows, "unassigned": loose, "searches": db.searches_for(cid), "prompts": db.prompts_get(versions),
        "rules": steplog.RULES, "others": others,
        "finding": [{"claim_id": c["id"], "v07": (c.get("data") or {}).get("v07")} for c in db.claims_for(cid)
                    if (c.get("data") or {}).get("v07")],
    })
    if request.args.get("download"):  # "Download" on the audit page: the whole record as a file to share for review
        resp.headers["Content-Disposition"] = f'attachment; filename="limbo-check-{cid}.json"'
    return resp


@bp.route("/api/check/<cid>/frames/<name>")
def frame(cid, name):
    _require()
    if "/" in name or ".." in name or not name.endswith((".jpg", ".png")):
        abort(404)
    return send_from_directory(pipeline.frames_dir(cid), name, max_age=86400)


@bp.route("/api/check/sources/<sid>")
def source(sid):
    _require()
    s = db.get_source(sid)
    if not s:
        abort(404)
    text = s.pop("full_text", "") or ""
    return jsonify({**s, "text": text[:300_000], "truncated": len(text) > 300_000, "passages": db.passages_for(sid),
                    "has_file": bool(s.get("file_path") and os.path.exists(s["file_path"]))})


@bp.route("/api/check/sources/<sid>/file")
def source_file(sid):
    _require()
    s = db.get_source(sid)
    if not s or not s.get("file_path") or not os.path.exists(s["file_path"]):
        abort(404)
    return send_file(s["file_path"], mimetype="application/pdf")


@bp.route("/api/check/settings")
def settings():
    _require_web()
    origin = request.host_url.rstrip("/")
    if request.headers.get("X-Forwarded-Proto") == "https":
        origin = origin.replace("http://", "https://", 1)
    return jsonify({
        "endpoint": f"{origin}/api/check",
        "token": "Bearer " + ingest_token(),
        "usage": budget.summary(),
        "library": db.library_stats(),
        "rabbit_hole": db.rabbit_hole_stats(),
        "models": {"trace": config.TRACE_MODEL, "retry": config.RETRY_MODEL if config.OPUS_RETRY else "off",
                   "pipeline": config.PIPELINE, "check_cap_usd": config.CHECK_CAP_USD},
        "connections": {
            "claude": bool(config.anthropic_key()),
            "post_lookup": bool(config.scrape_key()),
            "transcripts": bool(config.groq_key()),
            "search": "Brave" if os.environ.get("BRAVE_SEARCH_API_KEY") else "DuckDuckGo (free, rate-limited)",
            "factcheck_api": bool(config.factcheck_api_key()),
            "persistent_storage": config.DATA_DIR_IS_PERSISTENT,
        },
    })


# ---------- iPhone app access ----------

@bp.route("/api/app/redeem", methods=["POST"])
def app_redeem():
    """The app trades a one-time invite code for its device token."""
    if not config.password():
        return jsonify({"error": "The checker isn't set up yet."}), 503
    q = _fails[_ip()]
    while q and q[0] < time.time() - 900:
        q.popleft()
    if len(q) >= 8:
        return jsonify({"error": "Too many tries. Wait 15 minutes."}), 429
    b = request.get_json(silent=True) or {}
    token, inv = db.redeem_invite(str(b.get("code") or ""), str(b.get("device") or ""))
    if not token:
        q.append(time.time())
        time.sleep(0.6)
        return jsonify({"error": "That code doesn't work. It may be used already."}), 401
    return jsonify({"ok": True, "token": token, "name": inv["name"], "admin": bool(inv["admin"])})


@bp.route("/api/app/me")
def app_me():
    _require()
    d = _app_device() or {"name": "Website", "admin": True}
    u = budget.summary()  # testers share the daily check limit, so the app can warn before it runs out
    beta = _is_beta()
    return jsonify({"name": d["name"], "admin": d["admin"], "checks_today": u["today"]["checks"],
                    "daily_limit": u["limits"]["checks_per_day"], "beta": beta, "rework": beta and rework.ON,
                    "flag_categories": rework.FLAG_CATEGORIES if beta else []})


def _is_beta():
    """Beta testers: the website, admin invites (Skye), and invites marked beta."""
    if _authed():
        return True
    d = _app_device() or {}
    return bool(d.get("admin") or d.get("beta"))


def _require_beta():
    _require()
    if not _is_beta():
        abort(403)


@bp.route("/api/check/<cid>/flag", methods=["POST"])
def flag_check(cid):
    """A beta tester flags a check, or one part of it, when something feels off."""
    _require_beta()
    if not db.get_check(cid):
        abort(404)
    body = request.get_json(silent=True) or {}
    cats = [c for c in body.get("categories") or [] if c in rework.FLAG_KEYS]
    note = (body.get("note") or "").strip()[:2000]
    if not cats and not note:
        return jsonify({"error": "Pick what seems wrong, or add a note."}), 400
    d = _app_device() or {}
    fid = db.add_flag(cid, part=(body.get("part") or "")[:200], categories=cats, note=note,
                      device_id=d.get("id", ""), who=d.get("name", "Website"))
    return jsonify({"ok": True, "id": fid})


@bp.route("/api/flags")
def flags_list():
    """Every flag, newest first (or one check's with ?check=)."""
    _require_beta()
    return jsonify({"flags": db.list_flags(request.args.get("check") or None), "categories": rework.FLAG_CATEGORIES})


@bp.route("/api/rework")
def rework_get():
    """The research rework workspace: the cases, the form, and what's been typed so far."""
    _require_beta()
    if not rework.ON:
        return jsonify({"error": "The research rework workspace is off."}), 404
    return jsonify(rework.workspace())


@bp.route("/api/check/<cid>/case-study", methods=["POST"])
def rework_from_check(cid):
    """Turn any check into a research rework case (beta testers, from the check's ⋯ menu)."""
    _require_beta()
    if not rework.ON:
        return jsonify({"error": "The research rework workspace is off."}), 404
    try:
        case_id = rework.case_for_check(cid, who=(_app_device() or {}).get("name", "Website"))
    except KeyError:
        abort(404)
    return jsonify({"ok": True, "id": case_id})


@bp.route("/api/check/<cid>/manual-version", methods=["POST"])
def manual_version(cid):
    """A researcher's hand-made version of a check, shown the way Limbo shows a check.
    Body: {finding, claim_fields?, title?, pin?}. today (default true) dates the original, then the copy, now."""
    _require_web()
    body = request.get_json(silent=True) or {}
    finding = body.get("finding")
    if not isinstance(finding, dict) or not (finding.get("is_it_true") or {}).get("headline"):
        return jsonify({"error": "finding with is_it_true.headline is required"}), 400
    try:
        new = db.copy_check(cid, finding, body.get("claim_fields") or {}, body.get("title"))
    except KeyError:
        abort(404)
    if body.get("today", True):  # the original, then the copy, dated now so both lead the list
        db.date_today(cid)
        time.sleep(1.1)
        db.date_today(new)
    try:  # same video stills and background as the original
        import shutil
        src, dst = pipeline.frames_dir(cid), pipeline.frames_dir(new)
        if os.path.isdir(src) and not os.path.exists(dst):
            shutil.copytree(src, dst)
    except OSError:
        pass
    return jsonify({"ok": True, "id": new})


@bp.route("/api/check/<cid>/today", methods=["POST"])
def date_today(cid):
    """Date a check now, so it shows at the top of the list as today's."""
    _require_web()
    if not db.get_check(cid):
        abort(404)
    db.date_today(cid)
    return jsonify({"ok": True})


@bp.route("/api/rework/<case_id>", methods=["POST"])
def rework_save(case_id):
    """Save some of a case's answers (only the fields sent change). The app calls this as you type."""
    _require_beta()
    if not rework.ON:
        return jsonify({"error": "The research rework workspace is off."}), 404
    try:
        answers, at = rework.save(case_id, (request.get_json(silent=True) or {}).get("answers") or {})
    except KeyError:
        abort(404)
    return jsonify({"ok": True, "updated_at": at})


@bp.route("/api/app/signout", methods=["POST"])
def app_signout():
    d = _app_device()
    if d:
        db.revoke_device(d["id"])
    return jsonify({"ok": True})


@bp.route("/api/app/invites")
def app_invites():
    _require_web()
    return jsonify({"invites": db.list_invites()})


@bp.route("/api/app/invites", methods=["POST"])
def app_invite_create():
    _require_web()
    b = request.get_json(silent=True) or {}
    name = str(b.get("name") or "").strip()
    if not name:
        return jsonify({"error": "Give the tester a name."}), 400
    iid, code = db.create_invite(name, admin=bool(b.get("admin")))
    return jsonify({"ok": True, "id": iid, "code": code})


@bp.route("/api/app/invites/<iid>/revoke", methods=["POST"])
def app_invite_revoke(iid):
    _require_web()
    if not db.revoke_invite(iid):
        abort(404)
    return jsonify({"ok": True})


# ---------- Instagram: send Limbo a post in a DM to check it ----------

def _origin():
    origin = request.host_url.rstrip("/")
    if request.headers.get("X-Forwarded-Proto") == "https" or os.environ.get("RAILWAY_ENVIRONMENT"):
        origin = origin.replace("http://", "https://", 1)
    return origin


def start_from_dm(url, hint, invite_id):
    """A check for a post sent in a DM. Returns (check_id, status, message for the sender)."""
    url = capture.clean_url(url)
    existing = db.find_check_by_url(url)
    if existing and existing["status"] in ("queued", "running"):
        return existing["id"], existing["status"], "Already checking this one. I'll send the answer here when it's done."
    if existing and existing["status"] in ("done", "partial") and share.finding_of(_check_with_claims(existing["id"])):
        return existing["id"], existing["status"], ""
    budget.ensure_ai()
    cid = db.create_check(url, url, capture.platform_of(url), via="instagram")
    db.merge_check_data(cid, pipeline="quick", **({"by": invite_id} if invite_id else {}),
                        **({"dm_media": hint} if hint else {}))
    if (hint or {}).get("creator"):  # Meta told us whose post it is; the lookup may not find it
        db.update_check(cid, creator=hint["creator"])
    pipeline.submit(("check", cid))
    return cid, "queued", "Got it. Checking now. I'll send the answer here in about a minute."


@bp.route("/api/instagram/webhook", methods=["GET"])
def ig_verify():
    """Meta checks the webhook address once, when it's set up in the app dashboard."""
    tok = instagram.verify_token()
    if (request.args.get("hub.mode") == "subscribe" and tok
            and hmac.compare_digest(request.args.get("hub.verify_token") or "", tok)):
        return request.args.get("hub.challenge") or "", 200
    abort(403)


@bp.route("/api/instagram/webhook", methods=["POST"])
def ig_webhook():
    if not instagram.enabled():
        return jsonify({"error": "Instagram isn't set up (IG_APP_SECRET, IG_ACCESS_TOKEN)."}), 503
    raw = request.get_data()
    if not instagram.signature_ok(raw, request.headers.get("X-Hub-Signature-256", "")):
        instagram.note("webhook", "refused: signature didn't match IG_APP_SECRET")
        abort(403)
    payload, origin = instagram.parse(raw), _origin()
    instagram.note("webhook", f"received ({len(raw)} bytes)")

    def work():
        try:
            instagram.handle_delivery(payload, origin, start_from_dm)
        except Exception:
            import traceback
            traceback.print_exc()
    if os.environ.get("IG_WEBHOOK_SYNC") == "1":  # tests
        work()
    else:  # answer Meta right away; the replies go out on their own
        import threading
        threading.Thread(target=work, daemon=True).start()
    return "ok", 200


@bp.route("/api/app/instagram")
def app_instagram():
    """Whether this tester's Instagram is linked, and Limbo's @name to send posts to."""
    _require()
    d = _app_device()
    ln = instagram.link_for_invite(d["invite_id"]) if d else None
    out = {"on": instagram.enabled(), "handle": instagram.handle(), "linked": bool(ln),
           "username": (ln or {}).get("username", "")}
    if _authed() or (d or {}).get("admin"):  # setup status for Skye: last webhook, send and subscribe outcomes
        out["status"] = instagram.status()
    return jsonify(out)


@bp.route("/api/app/instagram/code", methods=["POST"])
def app_instagram_code():
    """A one-time code the tester DMs to Limbo's Instagram, which ties that Instagram to them."""
    _require()
    d = _app_device()
    if not d:
        return jsonify({"error": "Link Instagram from the app."}), 400
    if not instagram.enabled():
        return jsonify({"error": "Instagram isn't set up on the server yet."}), 503
    return jsonify({"ok": True, "code": instagram.new_link_code(d["invite_id"]), "handle": instagram.handle(),
                    "minutes": instagram.LINK_CODE_MINUTES})


@bp.route("/api/app/instagram/unlink", methods=["POST"])
def app_instagram_unlink():
    _require()
    d = _app_device()
    if d:
        instagram.unlink(d["invite_id"])
    return jsonify({"ok": True})
