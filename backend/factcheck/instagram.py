"""Start a check by sending a post to Limbo's Instagram account in a DM (Instagram API with Instagram Login).

How it works:
- Meta calls POST /api/instagram/webhook for every DM to Limbo's account. The body is signed with the
  app secret (X-Hub-Signature-256), so nobody else can start checks through it.
- A tester links their Instagram once: the app shows a code (Settings > Link Instagram), they DM it to
  Limbo, and their Instagram id is tied to their app invite.
- A shared reel or post (or a pasted TikTok/YouTube/X/Instagram link) from a linked sender starts a 0.7 check.
  The bot answers right away, then DMs the answer and the shared-check link when the check ends.
- Unlinked senders get a short note, unless FACTCHECK_IG_UNLINKED_PER_DAY is above 0 (off by default, so
  strangers can't run up the bill). Linked senders have their own daily limit on top of the global one.

Settings (Railway Variables): IG_APP_SECRET, IG_VERIFY_TOKEN, IG_ACCESS_TOKEN, IG_HANDLE (Limbo's @name, shown in the app).
IG_LOGIN picks Meta's setup: "unified" (default; Unified login: graph.facebook.com, the Meta app secret, a token from
"Generate token") or "instagram" (the older Instagram login: graph.instagram.com, the Instagram app secret, a long-lived
user token refreshed here every week). IG_ACCOUNT_ID is optional: Limbo's account id is learned from the first DM.
Without IG_APP_SECRET and IG_ACCESS_TOKEN the webhook answers 503 and nothing else changes.
"""
import hashlib
import hmac
import json
import os
import re
import secrets
import threading
import time
import traceback
from datetime import datetime, timedelta, timezone

import requests

from . import budget, capture, config, db, share

LOGIN = os.environ.get("IG_LOGIN", "unified").strip().lower()
GRAPH = "https://graph.instagram.com" if LOGIN == "instagram" else "https://graph.facebook.com"
API_VERSION = os.environ.get("IG_API_VERSION", "v27.0")
PER_SENDER_DAY = int(config._num("FACTCHECK_IG_PER_SENDER_DAY", 5))
UNLINKED_PER_DAY = int(config._num("FACTCHECK_IG_UNLINKED_PER_DAY", 0))
LINK_CODE_MINUTES = 30
NOTIFY_EVERY_S = 20

SCHEMA = """
create table if not exists ig_links (
  igsid text primary key,                 -- the sender's Instagram-scoped id (only meaningful to Limbo's account)
  invite_id text not null,
  username text default '',
  created_at text not null
);
create index if not exists ig_links_invite on ig_links(invite_id);
create table if not exists ig_link_codes (
  code text primary key,
  invite_id text not null,
  expires_at text not null
);
create table if not exists ig_messages (     -- every DM handled once (Meta retries deliveries)
  mid text primary key,
  igsid text not null,
  check_id text default '',
  created_at text not null
);
create index if not exists ig_messages_sender on ig_messages(igsid, created_at);
create table if not exists ig_replies (      -- answers owed: DM the result when the check ends
  id integer primary key autoincrement,
  check_id text not null,
  igsid text not null,
  origin text not null,
  created_at text not null,
  sent_at text default ''
);
create table if not exists ig_settings (key text primary key, value text not null);
"""

_ready = False
_lock = threading.Lock()
_started = False


def _now():
    return datetime.now(timezone.utc)


def _iso(d):
    return d.isoformat(timespec="seconds")


def _init():
    global _ready
    if _ready:
        return
    with db.conn() as c:
        c.executescript(SCHEMA)
    _ready = True


def _conn():
    _init()
    return db.conn()


# ---------- settings ----------

def app_secret():
    return os.environ.get("IG_APP_SECRET", "")


def verify_token():
    return os.environ.get("IG_VERIFY_TOKEN", "")


def handle():
    return os.environ.get("IG_HANDLE", "").strip().lstrip("@")


def enabled():
    return bool(app_secret() and access_token())


def _setting(key):
    with _conn() as c:
        r = c.execute("select value from ig_settings where key=?", (key,)).fetchone()
    return r[0] if r else ""


def _set(key, value):
    with _conn() as c:
        c.execute("insert into ig_settings (key, value) values (?,?) on conflict(key) do update set value=excluded.value",
                  (key, value))


def access_token():
    """The refreshed token if we have one for the token in Railway, else the one in Railway."""
    env = os.environ.get("IG_ACCESS_TOKEN", "")
    if not env:
        return ""
    if _setting("token_from") == hashlib.sha256(env.encode()).hexdigest()[:16]:
        return _setting("token") or env
    return env


def refresh_token_if_old():
    """Long-lived tokens last 60 days; refreshing gives 60 more. Done weekly."""
    env = os.environ.get("IG_ACCESS_TOKEN", "")
    if not env or LOGIN != "instagram":  # Unified login tokens aren't refreshed this way
        return
    last = _setting("token_refreshed")
    if last and _now() - datetime.fromisoformat(last) < timedelta(days=7):
        return
    r = requests.get(f"{GRAPH}/refresh_access_token",
                     params={"grant_type": "ig_refresh_token", "access_token": access_token()}, timeout=20)
    tok = (r.json() if r.ok else {}).get("access_token")
    if tok:
        _set("token", tok)
        _set("token_from", hashlib.sha256(env.encode()).hexdigest()[:16])
        _set("token_refreshed", _iso(_now()))
    else:
        print("[instagram] token refresh failed:", r.status_code, r.text[:200])


def account_id():
    """Limbo's own Instagram account id: IG_ACCOUNT_ID, else the one the webhook last delivered to, else "me"."""
    return os.environ.get("IG_ACCOUNT_ID", "").strip() or _setting("account_id") or "me"


def note(key, text):
    """Keep the latest outcome of a step (webhook, send, subscribe) for the status check. Never secrets."""
    try:
        _set("note_" + key, f"{_iso(_now())} {text}"[:400])
    except Exception:
        pass


def status():
    keys = ("webhook", "send", "subscribe", "check")
    with _conn() as c:
        rows = dict(c.execute("select key, value from ig_settings where key in (%s)" % ",".join("?" * len(keys)),
                              tuple("note_" + k for k in keys)).fetchall())
    return {"login": LOGIN, "account_id": account_id(), **{k: rows.get("note_" + k, "") for k in keys}}


def _discover_account():
    """Limbo's Instagram account id from the token, when Railway doesn't give one."""
    tok = access_token()
    try:
        if LOGIN == "instagram":
            r = requests.get(f"{GRAPH}/{API_VERSION}/me", params={"fields": "user_id", "access_token": tok}, timeout=20)
            return str((r.json() or {}).get("user_id") or "") if r.ok else ""
        r = requests.get(f"{GRAPH}/{API_VERSION}/me/assigned_instagram_accounts", params={"access_token": tok}, timeout=20)
        data = (r.json() or {}).get("data") or [] if r.ok else []
        return str((data[0] or {}).get("id") or "") if data else ""
    except (requests.RequestException, ValueError):
        return ""


def subscribe():
    """Ask Meta to send this account's DMs to the webhook (the dashboard's toggle alone may not do it)."""
    acct = account_id()
    if acct == "me":
        acct = _discover_account()
        if acct:
            remember_account(acct)
    if not acct:
        note("subscribe", "failed: couldn't find Limbo's Instagram account id (set IG_ACCOUNT_ID)")
        return False
    try:
        r = requests.post(f"{GRAPH}/{API_VERSION}/{acct}/subscribed_apps",
                          params={"subscribed_fields": "messages", "access_token": access_token()}, timeout=20)
        note("subscribe", f"{'ok' if r.ok else 'failed'} {r.status_code} {r.text[:250]}")
        return r.ok
    except requests.RequestException as e:
        note("subscribe", f"failed: {e}")
        return False


def remember_account(entry_id):
    if entry_id and entry_id.isdigit() and _setting("account_id") != entry_id:
        _set("account_id", entry_id)


# ---------- signatures ----------

def signature_ok(raw, header):
    secret = app_secret()
    if not secret or not header or not header.startswith("sha256="):
        return False
    want = hmac.new(secret.encode(), raw, hashlib.sha256).hexdigest()
    return hmac.compare_digest(header[7:], want)


# ---------- linking ----------

_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"


def new_link_code(invite_id):
    code = "LIMBO-" + "".join(secrets.choice(_CODE_ALPHABET) for _ in range(5))
    exp = _iso(_now() + timedelta(minutes=LINK_CODE_MINUTES))
    with _conn() as c:
        c.execute("delete from ig_link_codes where invite_id=? or expires_at<?", (invite_id, _iso(_now())))
        c.execute("insert into ig_link_codes (code, invite_id, expires_at) values (?,?,?)", (code, invite_id, exp))
    return code


def _code_in(text):
    m = re.search(r"LIMBO[\s-]*([A-Z0-9]{5})\b", (text or "").upper())
    return ("LIMBO-" + m.group(1)) if m else ""


def redeem_link_code(code, igsid, username=""):
    with _conn() as c:
        r = c.execute("select invite_id from ig_link_codes where code=? and expires_at>=?", (code, _iso(_now()))).fetchone()
        if not r:
            return None
        c.execute("delete from ig_link_codes where code=?", (code,))
        c.execute("delete from ig_links where invite_id=?", (r[0],))  # one Instagram per tester
        c.execute("insert into ig_links (igsid, invite_id, username, created_at) values (?,?,?,?) "
                  "on conflict(igsid) do update set invite_id=excluded.invite_id, username=excluded.username",
                  (igsid, r[0], username, _iso(_now())))
        return r[0]


def link_for_invite(invite_id):
    with _conn() as c:
        r = c.execute("select * from ig_links where invite_id=?", (invite_id,)).fetchone()
    return dict(r) if r else None


def link_for_sender(igsid):
    with _conn() as c:
        r = c.execute("select l.*, i.name from ig_links l join app_invites i on i.id=l.invite_id "
                      "where l.igsid=? and i.revoked=0", (igsid,)).fetchone()
    return dict(r) if r else None


def unlink(invite_id):
    with _conn() as c:
        c.execute("delete from ig_links where invite_id=?", (invite_id,))


# ---------- reading a DM ----------

_SHORTCODE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"


def shortcode(media_id):
    """Instagram's link code for a media id (the number before any '_'). '' when it isn't a number."""
    pk = str(media_id or "").split("_")[0]
    if not pk.isdigit():
        return ""
    n, out = int(pk), ""
    while n:
        n, r = divmod(n, 64)
        out = _SHORTCODE[r] + out
    return out


def media_id_of(code):
    """The number a link code was built from (shortcode's inverse)."""
    n = 0
    for ch in code or "":
        i = _SHORTCODE.find(ch)
        if i < 0:
            return ""
        n = n * 64 + i
    return str(n) if n else ""


def graph_media(media_id):
    """Ask Meta for a shared post's own link and its account (ig_post payloads carry only a CDN picture).
    Returns {"permalink", "username"} or {}. Never raises."""
    tok = access_token()
    if not tok or not str(media_id or "").isdigit():
        return {}
    try:
        r = requests.get(f"{GRAPH}/{API_VERSION}/{media_id}", params={"fields": "permalink,username", "access_token": tok},
                         timeout=8)
        note("media", f"{media_id} {r.status_code} {r.text[:200]}")
        return r.json() if r.ok else {}
    except (requests.RequestException, ValueError) as e:
        note("media", f"{media_id} failed: {e}")
        return {}


def _is_ig_post(url):
    u = (url or "").lower()
    return u.startswith("https://www.instagram.com/") and any(k in u for k in ("/reel/", "/reels/", "/p/", "/tv/"))


def read_message(msg):
    """What a DM asks for: {"url", "hint"} for a post to check, {"code"} to link, or {} for anything else."""
    text = msg.get("text") or ""
    code = _code_in(text)
    if code:
        return {"code": code}
    link = capture.clean_url(capture.first_url(text)) if capture.first_url(text) else ""
    for a in msg.get("attachments") or []:
        kind, p = a.get("type") or "", a.get("payload") or {}
        # Meta's payload "url" is often the post's own instagram.com link (seen Dec 13), not a media file:
        # then it is the post to check. reel_video_id is not the post's media id, so a link built from it is wrong.
        page = capture.clean_url(p.get("url") or "") if _is_ig_post(p.get("url")) else ""
        if kind in ("ig_reel", "reel"):
            sc = shortcode(p.get("reel_video_id"))
            hint = {"video_url": "" if page else p.get("url") or "", "caption": (p.get("title") or "")[:6000]}
            return {"url": link or page or (f"https://www.instagram.com/reel/{sc}/" if sc else ""), "hint": hint}
        if kind in ("ig_post", "share"):
            if not page and p.get("ig_post_media_id"):
                got = graph_media(str(p["ig_post_media_id"]).split("_")[0])
                page = capture.clean_url(got["permalink"]) if _is_ig_post(got.get("permalink")) else ""
                if page and got.get("username"):
                    return {"url": link or page, "hint": {"images": [], "caption": (p.get("title") or "")[:6000],
                                                          "creator": "@" + got["username"].lstrip("@")}}
            sc = shortcode(p.get("ig_post_media_id"))
            hint = {"images": [p["url"]] if p.get("url") and not page else [], "caption": (p.get("title") or "")[:6000]}
            return {"url": link or page or (f"https://www.instagram.com/p/{sc}/" if sc else p.get("url") or ""), "hint": hint}
    if link and capture.platform_of(link) in ("IG", "TT", "YT", "X"):
        return {"url": link, "hint": {}}
    return {}


# ---------- sending ----------

def send(igsid, text):
    """One DM back (Meta allows replies within 24 hours of the sender's last message). Never raises."""
    tok = access_token()
    if not tok:
        return False
    body = text.encode("utf-8")[:1000].decode("utf-8", "ignore")
    try:
        r = requests.post(f"{GRAPH}/{API_VERSION}/{account_id()}/messages", headers={"Authorization": f"Bearer {tok}"},
                          json={"recipient": {"id": igsid}, "message": {"text": body}}, timeout=20)
        if not r.ok:
            print("[instagram] send failed:", r.status_code, r.text[:300])
        note("send", f"{'ok' if r.ok else 'failed'} {r.status_code} {'' if r.ok else r.text[:250]}")
        return r.ok
    except requests.RequestException as e:
        print("[instagram] send failed:", e)
        return False


def username_of(igsid):
    tok = access_token()
    try:
        r = requests.get(f"{GRAPH}/{API_VERSION}/{igsid}", params={"fields": "username", "access_token": tok}, timeout=15)
        return (r.json() or {}).get("username", "") if r.ok else ""
    except (requests.RequestException, ValueError):
        return ""


# ---------- handling a delivery ----------

def _sent_today(igsid):
    since = _iso(_now() - timedelta(days=1))
    with _conn() as c:
        return c.execute("select count(*) from ig_messages where igsid=? and check_id!='' and created_at>=?",
                         (igsid, since)).fetchone()[0]


def _first_time(mid, igsid):
    with _conn() as c:
        cur = c.execute("insert or ignore into ig_messages (mid, igsid, created_at) values (?,?,?)", (mid, igsid, _iso(_now())))
        return cur.rowcount == 1


def _mark(mid, check_id):
    with _conn() as c:
        c.execute("update ig_messages set check_id=? where mid=?", (check_id, mid))


def owe_reply(check_id, igsid, origin):
    with _conn() as c:
        if c.execute("select 1 from ig_replies where check_id=? and igsid=? and sent_at=''", (check_id, igsid)).fetchone():
            return  # already owed: one answer per sender
        c.execute("insert into ig_replies (check_id, igsid, origin, created_at) values (?,?,?,?)",
                  (check_id, igsid, origin, _iso(_now())))


def handle_delivery(payload, origin, start_check, reply=None, image=None):
    """Every DM in one webhook delivery. start_check(url, hint, invite_id) -> (check_id, status, message).
    Returns what was done, for tests and logs."""
    reply = reply or send
    done = []
    me = {str(e.get("id")) for e in payload.get("entry") or []}
    for entry in payload.get("entry") or []:
        remember_account(str(entry.get("id") or ""))
        for ev in entry.get("messaging") or []:
            msg = ev.get("message") or {}
            igsid = str((ev.get("sender") or {}).get("id") or "")
            mid = msg.get("mid") or ""
            if not msg or msg.get("is_echo") or msg.get("is_deleted") or not igsid or igsid in me or not mid:
                continue
            if not _first_time(mid, igsid):
                continue
            done.append(_one(msg, mid, igsid, origin, start_check, reply, image))
    return done


def _one(msg, mid, igsid, origin, start_check, reply, image=None):
    ask = read_message(msg)
    link = link_for_sender(igsid)
    if ask.get("code"):
        inv = redeem_link_code(ask["code"], igsid, username_of(igsid))
        if not inv:
            reply(igsid, "That code didn't work. It may have run out. Open Limbo, Settings, Link Instagram for a fresh one.")
            return "bad_code"
        reply(igsid, "Linked. Send me any reel or post and I'll check it. The check shows up in your Limbo app too.")
        return "linked"
    if not ask:
        if link:
            reply(igsid, "Send me a reel, a post, or a video link and I'll check it.")
        else:
            reply(igsid, "Hi, this is Limbo. Checking videos sent here is in private beta. If you have the app, "
                         "go to Settings, Link Instagram, and send me the code it shows.")
        return "ignored"
    if not ask.get("url"):
        reply(igsid, "I couldn't open that one. Try sending its link instead.")
        return "no_url"
    limit = PER_SENDER_DAY if link else UNLINKED_PER_DAY
    if limit <= 0:
        reply(igsid, "Checking videos sent here is in private beta. If you have the Limbo app, go to Settings, "
                     "Link Instagram, and send me the code it shows.")
        return "not_linked"
    if _sent_today(igsid) >= limit:
        reply(igsid, f"That's {limit} checks from you today, the most for now. Send it again tomorrow.")
        return "limit"
    try:
        cid, status, message = start_check(ask["url"], ask.get("hint") or {}, (link or {}).get("invite_id"))
    except budget.BudgetError as e:
        reply(igsid, "Limbo can't start new checks right now (" + e.public + ")")
        return "budget"
    _mark(mid, cid)
    if status in ("done", "partial"):
        if send_answer(igsid, cid, origin, reply=reply, image=image):
            return "already_done"
    if status == "error":
        reply(igsid, "I couldn't check that one. " + message)
        return "error"
    owe_reply(cid, igsid, origin)
    reply(igsid, message)
    return "started"


# ---------- the answer, when a check ends ----------

def open_url(cid, origin):
    return f"{origin}/o/{db.share_token(cid)}"


def send_button(igsid, text, url, title="Open in Limbo"):
    """A short line with one button (Instagram's button template): a link without a preview. Never raises."""
    tok = access_token()
    if not tok or not url:
        return False
    payload = {"template_type": "button", "text": text[:640],
               "buttons": [{"type": "web_url", "url": url, "title": title[:20]}]}
    try:
        r = requests.post(f"{GRAPH}/{API_VERSION}/{account_id()}/messages", headers={"Authorization": f"Bearer {tok}"},
                          json={"recipient": {"id": igsid}, "message": {"attachment": {"type": "template", "payload": payload}}},
                          timeout=20)
        if not r.ok:
            note("send", f"button failed {r.status_code} {r.text[:250]}")
        return r.ok
    except requests.RequestException as e:
        note("send", f"button failed: {e}")
        return False


def answer_text(cid, origin):
    check = db.get_check(cid)
    if not check:
        return ""
    check = {**check, "claims": db.claims_for(cid)}
    got = share.finding_of(check)
    if not got:
        return ""
    _, f = got
    head = ((f.get("is_it_true") or {}).get("headline") or "").strip()
    who = share.handle(check)
    tok = db.share_token(cid)
    lead = f"Checked {who}: " if who else "Checked: "
    return f"{lead}{head}\n\nSee the receipts: {origin}/open/{tok}"


def card_url(cid, origin):
    check = db.get_check(cid)
    if not check or not share.finding_of({**check, "claims": db.claims_for(cid)}):
        return ""
    return f"{origin}/s/{db.share_token(cid)}/card.png"


def send_image(igsid, url):
    """The check's card as a picture in the DM. Never raises."""
    tok = access_token()
    if not tok or not url:
        return False
    try:
        r = requests.post(f"{GRAPH}/{API_VERSION}/{account_id()}/messages", headers={"Authorization": f"Bearer {tok}"},
                          json={"recipient": {"id": igsid},
                                "message": {"attachment": {"type": "image", "payload": {"url": url}}}}, timeout=30)
        if not r.ok:
            note("send", f"image failed {r.status_code} {r.text[:250]}")
        return r.ok
    except requests.RequestException as e:
        note("send", f"image failed: {e}")
        return False


def send_answer(igsid, cid, origin, reply=None, image=None, button=None):
    """Skye's Dec 13 format: the card picture, then one short button that opens the check in the app.
    If the picture or the button can't be sent, the old text answer (headline + link) goes instead."""
    text = answer_text(cid, origin)
    if not text:
        return False
    sent_card = (image or send_image)(igsid, card_url(cid, origin))
    if not ((button or send_button)(igsid, "The full check, with every source.", open_url(cid, origin)) and sent_card):
        (reply or send)(igsid, text)
    return True


def check_note(cid):
    """What capture got for a DM check, for the setup status (no secrets): link, frames, background, warnings."""
    c = db.get_check(cid) or {}
    d = c.get("data") or {}
    note("check", f"{cid} {c.get('status')} url={c.get('url', '')[:80]} frames={len(d.get('frames') or [])} "
                  f"background={bool(d.get('background'))} warnings={'; '.join((d.get('warnings') or [])[:3])[:200]}")


def deliver_owed(reply=None, image=None):
    """DM every answer that is ready. Errors and checks that ended without an answer get a short note."""
    reply = reply or send
    with _conn() as c:
        rows = [dict(r) for r in c.execute("select * from ig_replies where sent_at='' order by id limit 50").fetchall()]
    for r in rows:
        check = db.get_check(r["check_id"])
        status = (check or {}).get("status")
        if status in ("queued", "running"):
            continue
        if check:
            check_note(r["check_id"])
        if status in ("done", "partial"):
            if not send_answer(r["igsid"], r["check_id"], r["origin"], reply=reply, image=image):
                reply(r["igsid"], "Finished, but this one has no answer to share. Open it in the Limbo app.")
        elif check is None:
            reply(r["igsid"], "That check was deleted.")
        else:  # sent or not, never retried forever: the 24-hour window would close anyway
            reply(r["igsid"], "I couldn't check that one. " + ((check or {}).get("error") or "Something went wrong.")[:300])
        with _conn() as c:
            c.execute("update ig_replies set sent_at=? where id=?", (_iso(_now()), r["id"]))


def repair_dm_links():
    """DM checks made before Dec 14 used a wrong link built from reel_video_id, so the post was never found:
    no creator, no cover. Point them at the post's real link (in their dm_media) and fetch its creator and cover."""
    with db.conn() as c:
        rows = [dict(r) for r in c.execute("select id, url, data from checks where data like '%dm_media%'").fetchall()]
    for r in rows:
        try:
            data = json.loads(r["data"] or "{}")
        except ValueError:
            continue
        if data.get("link_repaired"):
            continue
        real = (data.get("dm_media") or {}).get("video_url") or ""
        if not _is_ig_post(real):  # a photo post: ask Meta for the post its wrong link was built from
            code = r["url"].rstrip("/").rsplit("/", 1)[-1]
            real = graph_media(media_id_of(code)).get("permalink") or "" if len(code) < 11 else ""
        if not _is_ig_post(real) or capture.clean_url(real) == r["url"]:
            continue
        real = capture.clean_url(real)
        db.update_check(r["id"], url=real, clean_url=real)
        db.merge_check_data(r["id"], link_repaired=True, dm_media={**data["dm_media"], "video_url": ""})
        try:
            post = capture.lookup(real)
        except Exception:
            continue
        if not post.get("found"):
            continue
        if post.get("handle"):
            db.update_check(r["id"], creator=post["handle"])
        raw = capture.fetch_cover(post["cover_url"], referer=real) if post.get("cover_url") else None
        if raw:
            from . import pipeline
            capture.make_background(raw, pipeline.frames_dir(r["id"]), lambda **kw: db.merge_check_data(r["id"], **kw), cover=True)


def _notifier():
    try:
        subscribe()
    except Exception:
        traceback.print_exc()
    try:
        repair_dm_links()
    except Exception:
        traceback.print_exc()
    while True:
        try:
            deliver_owed()
            refresh_token_if_old()
        except Exception:
            traceback.print_exc()
        time.sleep(NOTIFY_EVERY_S)


def start():
    global _started
    with _lock:
        if _started or not enabled():
            return
        _started = True
    threading.Thread(target=_notifier, daemon=True, name="instagram-notifier").start()


def parse(raw):
    try:
        return json.loads(raw or b"{}")
    except ValueError:
        return {}
