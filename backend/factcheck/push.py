"""Keeps the iPhone's Live Activity (lock screen and Dynamic Island) moving while the app is closed.

The app starts the activity and sends its push token to POST /api/check/<id>/live. One background thread compares
each check with what its phone last heard, and sends Apple only the changes. When the check finishes, the phone gets
the answer with an alert, and the activity ends a few seconds later.

Railway variables, from Apple Developer > Keys (a key with Apple Push Notifications on):
  APNS_KEY      the whole text of the .p8 file
  APNS_KEY_ID   the key's 10-character ID
  APNS_TEAM_ID  the team's 10-character ID
Without them nothing is sent, and the activity only updates while the app is open.
"""
import base64
import io
import json
import os
import threading
import time
from datetime import datetime, timezone

from . import db

HOSTS = {0: "https://api.push.apple.com", 1: "https://api.sandbox.push.apple.com"}
BUNDLES = ("com.skyetye.limbo", "com.skyetye.limbo.dev")
TICK = 2.0             # seconds between looks at the running checks
HEARTBEAT = 180        # resend the same state this often, so a long step doesn't look like a lost connection
STALE_AFTER = 420      # with nothing for this long, the phone shows "Open Limbo to see it"
END_AFTER = 10         # the finished answer stays in the Dynamic Island this long
KEEP_ON_LOCK = 600     # and on the lock screen this long after
GIVE_UP = 8 * 3600     # iOS ends a Live Activity after 8 hours anyway
MAX_PAYLOAD = 4096     # Apple's limit

# The first line the app shows for each step (NowWords in Models.swift). A step missing here shows its own name.
SAY = {
    "": "Getting started",
    "Starting": "Getting the check ready",
    "Fetching the post": "Opening the post",
    "Looking at the photos": "Looking at each photo",
    "Transcribing the audio": "Listening to the audio",
    "Reading the text on screen": "Reading the words on screen",
    "Finding the claim": "Picking out the main claim",
    "Finding the central claim": "Picking out the main claim",
    "Tracing who said it": "Following the story back",
    "Tracing the claim to where it started": "Following the story back",
    "Confirming where it started": "Checking the starting point",
    "Gathering the documents": "Looking for the records",
    "Settling each part": "Weighing each part",
    "Writing the answer": "Writing up what we found",
    "Final checks": "Double-checking the answer",
    "Stopping": "Stopping the check",
}
STAGES = {"claim": 0, "who": 1, "true": 2, "answer": 2, "done": 2, "stopped": 2}

_sent = {}  # token -> {"state", "at", "done_at"}: what each phone last heard. Lost on a restart, which only resends.
_orbs = {}  # check id -> the small round picture, base64
_jwt = {"token": "", "at": 0.0}
_client = None
_started = False
_lock = threading.Lock()


def _env(name):
    return (os.environ.get(name) or "").strip()


def ready():
    return all(_env(n) for n in ("APNS_KEY", "APNS_KEY_ID", "APNS_TEAM_ID"))


def bundle_ok(bundle):
    return bundle in BUNDLES


# ---------- what the phone shows ----------

def _orb(check):
    """The middle of the check's glow as a tiny JPEG, cut the same way the app does it (LiveCheck.orb)."""
    cid, name = check["id"], (check.get("data") or {}).get("background")
    if cid in _orbs or not name:
        return _orbs.get(cid)
    try:
        from PIL import Image
        from . import pipeline
        im = Image.open(os.path.join(pipeline.frames_dir(cid), os.path.basename(name))).convert("RGB")
        side = min(im.width, im.height * 0.5)
        left, top = (im.width - side) / 2, im.height * 0.18
        im = im.crop((int(left), int(top), int(left + side), int(top + side))).resize((40, 40))
        out = io.BytesIO()
        im.save(out, "JPEG", quality=60)
        _orbs[cid] = base64.b64encode(out.getvalue()).decode() if out.tell() < 2500 else None
    except Exception:
        _orbs[cid] = None
    return _orbs[cid]


def state_for(check, claims):
    """The activity's content. Every key the app's ContentState has must be here, or iOS drops the update."""
    data = check.get("data") or {}
    central = next((c for c in claims if c.get("central")), None) \
        or next((c for c in claims if c.get("status") not in ("opinion", "unchecked")), None)
    cdata = (central or {}).get("data") or {}
    running = check["status"] in ("queued", "running")
    verdict = ""
    if running:
        stage = STAGES.get(cdata.get("stage"))
        if stage is None:
            stage = {"researching": 2, "tracing": 1}.get((central or {}).get("status"), 0)
        step = (check.get("step") or "").strip()
        detail = "Waiting for a free spot" if check["status"] == "queued" else SAY.get(step, step)
    else:
        stage = 3
        headline = (((cdata.get("v07") or {}).get("finding") or {}).get("is_it_true") or {}).get("headline") or ""
        verdict = "Check stopped" if check["status"] == "error" else ("Nothing to check" if data.get("no_claim") else headline)
        detail = verdict or "Done"
    state = {"stage": stage, "detail": detail[:160], "claim": ((central or {}).get("claim") or "")[:300],
             "verdict": verdict[:200], "palette": list(data.get("palette") or [])[:10]}
    orb = _orb(check)
    if orb:
        state["orb"] = orb
    return state


def payload(state, event="update", alert=False, now=None):
    now = int(now or time.time())
    aps = {"timestamp": now, "event": event, "content-state": state}
    if event == "end":
        aps["dismissal-date"] = now + KEEP_ON_LOCK
    elif state["stage"] < 3:
        aps["stale-date"] = now + STALE_AFTER
    if alert:
        aps["alert"] = {"title": "Check stopped" if state["verdict"] == "Check stopped" else "Check finished", "body": state["verdict"] or state["claim"] or "Tap to read it."}
        aps["sound"] = "default"
    body = json.dumps({"aps": aps}, ensure_ascii=False).encode()
    if len(body) > MAX_PAYLOAD and "orb" in state:
        return payload({k: v for k, v in state.items() if k != "orb"}, event, alert, now)
    return body


# ---------- Apple ----------

def _token():
    """Apple wants the same signed token reused for 20 to 60 minutes."""
    if _jwt["token"] and time.time() - _jwt["at"] < 45 * 60:
        return _jwt["token"]
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

    def b64(raw):
        return base64.urlsafe_b64encode(raw).rstrip(b"=")
    key = serialization.load_pem_private_key(_env("APNS_KEY").replace("\\n", "\n").encode(), password=None)
    head = b64(json.dumps({"alg": "ES256", "kid": _env("APNS_KEY_ID")}).encode())
    body = b64(json.dumps({"iss": _env("APNS_TEAM_ID"), "iat": int(time.time())}).encode())
    r, s = decode_dss_signature(key.sign(head + b"." + body, ec.ECDSA(hashes.SHA256())))
    _jwt.update(token=(head + b"." + body + b"." + b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))).decode(), at=time.time())
    return _jwt["token"]


def _post(url, headers, body):
    """Returns (status, Apple's reason)."""
    global _client
    if _client is None:
        import httpx
        _client = httpx.Client(http2=True, timeout=10)
    r = _client.post(url, headers=headers, content=body)
    try:
        return r.status_code, (r.json() or {}).get("reason", "") if r.content else ""
    except ValueError:
        return r.status_code, ""


def send(row, body, urgent):
    """Send one update. True when Apple took it. A token Apple says is finished is forgotten."""
    sandbox = row["sandbox"]
    for host in (sandbox, 1 - sandbox):  # a token only works on the side its build came from: try the other once
        status, reason = _post(f"{HOSTS[host]}/3/device/{row['token']}", {
            "authorization": "bearer " + _token(), "apns-push-type": "liveactivity",
            "apns-topic": row["bundle"] + ".push-type.liveactivity", "apns-priority": "10" if urgent else "5",
            "apns-expiration": str(int(time.time()) + 600)}, body)
        if status == 200:
            if host != sandbox:
                db.live_set_sandbox(row["token"], host)
            return True
        if reason not in ("BadDeviceToken", "BadEnvironmentKeyInToken"):
            break
    print(f"[push] Apple answered {status} {reason} for check {row['check_id']}")
    if reason in ("ExpiredProviderToken", "InvalidProviderToken"):
        _jwt["token"] = ""
    if status == 410 or reason in ("BadDeviceToken", "DeviceTokenNotForTopic"):
        _forget(row)
    return False


# ---------- the loop ----------

def _forget(row):
    db.live_remove(row["token"])
    _sent.pop(row["token"], None)


def _age(row, now):
    try:
        return now - datetime.fromisoformat(row["created_at"]).replace(tzinfo=timezone.utc).timestamp()
    except ValueError:
        return GIVE_UP + 1


def tick(now=None):
    """Bring every phone up to date. Only what changed is sent."""
    now = now or time.time()
    rows = db.live_all()
    for cid in set(_orbs) - {r["check_id"] for r in rows}:
        _orbs.pop(cid, None)
    for row in rows:
        try:
            _tick_one(row, now)
        except Exception as e:  # one phone's trouble never stops the others
            print(f"[push] check {row['check_id']}: {type(e).__name__}: {str(e)[:200]}")


def _tick_one(row, now):
    check = db.get_check(row["check_id"])
    if not check or _age(row, now) > GIVE_UP:
        return _forget(row)
    last = _sent.get(row["token"]) or {}
    if now < last.get("retry_at", 0):
        return
    if (check.get("data") or {}).get("cancelled"):  # the person stopped it: gone at once, no alert
        state = state_for(check, [])
        body = json.dumps({"aps": {"timestamp": int(now), "event": "end", "content-state": state, "dismissal-date": int(now) - 1}}).encode()
        if send(row, body, True):
            return _forget(row)
        return _failed(row, last, now)
    state = state_for(check, db.claims_for(check["id"]))
    if last.get("done_at"):
        if now - last["done_at"] >= END_AFTER:
            if send(row, payload(state, "end", now=now), True):
                return _forget(row)
            return _failed(row, last, now)
        return
    before = last.get("state") or {}
    if state == before and now - last["at"] < HEARTBEAT:
        return
    done = state["stage"] >= 3
    # Apple rations urgent updates, so only the ones that matter are: a new stage, the claim, the answer.
    urgent = done or any(state[k] != before.get(k) for k in ("stage", "claim"))
    if send(row, payload(state, alert=done, now=now), urgent):
        _sent[row["token"]] = {"state": state, "at": now, "done_at": now if done else 0}
    else:
        _failed(row, last, now)


def _failed(row, last, now):
    """Try again, waiting longer each time, and give up after about ten minutes."""
    if not any(r["token"] == row["token"] for r in db.live_all()):
        return
    fails = last.get("fails", 0) + 1
    if fails > 7:
        return _forget(row)
    _sent[row["token"]] = {"at": 0, **last, "fails": fails, "retry_at": now + min(5 * 2 ** (fails - 1), 300)}


def start():
    global _started
    with _lock:
        if _started:
            return
        _started = True
    print("[push] Live Activity updates are " + ("on" if ready() else "off (no APNS_KEY, APNS_KEY_ID and APNS_TEAM_ID)"))
    threading.Thread(target=_loop, daemon=True, name="factcheck-push").start()


def _loop():
    while True:
        time.sleep(TICK)
        try:
            if ready():
                tick()
        except Exception as e:
            print(f"[push] {type(e).__name__}: {str(e)[:200]}")
