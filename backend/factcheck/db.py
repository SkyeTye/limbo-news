"""The fact-checker's database: checks, claims, the provenance chains, and the
source library (every page any agent reads, with its full text).

SQLite on the Railway volume. One connection per call, WAL mode, so the
background threads and the web requests can share it safely.
"""
import hashlib
import json
import os
import re
import sqlite3
import threading
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone

from . import config

_init_lock = threading.Lock()
_ready = False

SCHEMA = """
create table if not exists checks (
  id text primary key,
  url text not null,
  clean_url text not null,
  platform text,
  status text not null default 'queued',   -- queued | running | done | partial | error
  step text default '',
  error text default '',
  via text default 'app',
  creator text default '',
  posted_at text default '',
  title text default '',
  caption text default '',
  transcript text default '',
  transcript_source text default '',
  duration real default 0,
  thesis text default '',
  data text default '{}',                  -- warnings, frames, stats, context, cost
  created_at text not null,
  updated_at text not null
);
create index if not exists checks_clean_url on checks(clean_url);

create table if not exists claims (
  id text primary key,
  check_id text not null,
  idx integer not null,
  quote text not null,
  claim text default '',
  timestamp text default '',
  seconds real,
  where_said text default '',
  type text default '',
  stated_source text default '',
  central integer default 0,
  rank integer default 0,
  quote_verified integer default 0,
  status text not null default 'unchecked', -- unchecked | queued | tracing | done | stopped | failed | opinion
  ending text default '',                   -- origin_found | unsupported_assertion | circular | dead_end | stopped
  verdict text default '',
  confidence text default '',
  bottom_line text default '',
  model text default '',
  data text default '{}',                   -- mutations, unknowns, fact-check leads, attempts, deeper article id
  created_at text not null,
  updated_at text not null
);
create index if not exists claims_check on claims(check_id);

create table if not exists sources (
  id text primary key,
  url text not null unique,
  final_url text default '',
  title text default '',
  publisher text default '',
  author text default '',
  published_at text default '',
  kind text default '',                     -- primary | secondary | unsupported | factcheck | unknown
  full_text text default '',
  content_hash text default '',
  previous_hash text default '',
  archive_url text default '',
  file_path text default '',
  fetched_via text default '',
  first_read text not null,
  last_read text not null,
  read_count integer default 1
);

create table if not exists passages (
  id integer primary key autoincrement,
  source_id text not null,
  text text not null,
  location integer default -1,              -- character offset in the saved text
  created_at text not null
);
create index if not exists passages_source on passages(source_id);

create table if not exists hops (
  id integer primary key autoincrement,
  claim_id text not null,
  position integer not null,                -- 1 = closest to the video, last = the origin
  source_id text not null,
  passage_id integer,
  kind text default '',                     -- primary | secondary | unsupported
  says text default '',
  cites text default '',
  mutation text default 'none',
  mutation_note text default '',
  source_type text default '',
  compare text default '',
  paraphrase text default '',
  source_name text default '',
  attempt integer default 1,
  dropped integer default 0,
  created_at text not null
);
create index if not exists hops_claim on hops(claim_id);

create table if not exists citations (
  from_source text not null,
  to_source text not null,
  context text default '',
  created_at text not null,
  primary key (from_source, to_source)
);

create table if not exists voices (
  id integer primary key autoincrement,
  check_id text not null,
  claim_id text default '',
  name text default '',
  affiliation text default '',
  stance text default '',                   -- supports | disputes | qualifies
  quote text default '',
  source_id text default '',
  passage_id integer,
  created_at text not null
);

create table if not exists second_opinions (
  id integer primary key autoincrement,
  check_id text not null,
  claim_id text default '',
  publisher text default '',
  url text default '',
  rating text default '',
  agrees text default '',                   -- yes | no | partly
  note text default '',
  created_at text not null
);

create table if not exists events (
  id integer primary key autoincrement,
  check_id text not null,
  claim_id text default '',
  action text not null,
  depth integer default 0,
  max_depth integer default 0,
  source_id text default '',
  at text not null
);
create index if not exists events_check on events(check_id);

create table if not exists usage (
  key text primary key,
  usd real default 0,
  checks integer default 0,
  lookups integer default 0
);

create table if not exists audit (
  id integer primary key autoincrement,
  check_id text not null,
  claim_id text default '',
  agent text default '',
  tool text default '',
  input text default '',
  result text default '',
  at text not null
);
create index if not exists audit_check on audit(check_id);
-- Step records (SOP v0.7 "Built for testing"): one row per step of a check, read by the audit page.
create table if not exists steps (
  id integer primary key autoincrement,
  check_id text not null,
  run text not null default 'main',
  claim_id text default '',
  name text not null,
  attempt integer default 1,
  status text default 'running',     -- running | done | failed
  settings text default '{}',        -- model, prompt version, budgets
  input text default '',
  output text default '',
  rules text default '[]',           -- [{id, ok, detail, by, audit_id?}]
  usd real default 0,
  calls integer default 0,
  input_tokens integer default 0,
  output_tokens integer default 0,
  cache_write integer default 0,
  cache_read integer default 0,
  error text default '',
  started_at text not null,
  ended_at text default '',
  ms integer default 0
);
create index if not exists steps_check on steps(check_id);
-- Every web search's results, so a step can be replayed on exactly what it saw.
create table if not exists searches (
  id integer primary key autoincrement,
  check_id text default '',
  step_id integer,
  query text not null,
  engine text default '',
  results text default '[]',
  at text not null
);
create index if not exists searches_check on searches(check_id);
create index if not exists searches_query on searches(query);
-- Each prompt a step ran on, kept by version, so a step's exact rules can be shown and replayed.
create table if not exists prompts (
  version text primary key,
  name text default '',
  text text not null,
  first_seen text not null
);
-- iPhone app access: invite codes Skye makes, each traded once for a device token.
-- Only hashes are stored, so a copy of the database can't be used to sign in.
create table if not exists app_invites (
  id text primary key,
  name text not null,
  code_hash text not null unique,
  admin integer default 0,
  created_at text not null,
  redeemed_at text default '',
  revoked integer default 0
);
-- Beta testers flag a check, or one part of it, when something feels off (research rework, Dec 2026).
create table if not exists flags (
  id integer primary key autoincrement,
  check_id text not null,
  part text default '',
  categories text default '[]',
  note text default '',
  device_id text default '',
  who text default '',
  created_at text not null
);
create index if not exists flags_check on flags(check_id);
-- Skye's own research on the rework cases, saved as he types. Dropped when the rework phase ends.
create table if not exists rework_answers (
  case_id text primary key,
  answers text default '{}',
  updated_at text not null
);
-- Cases a beta tester made from any check (⋯ > Make it a case study).
create table if not exists rework_cases (
  id text primary key,
  check_id text not null,
  title text default '',
  who text default '',
  created_at text not null
);
create table if not exists app_devices (
  id text primary key,
  invite_id text not null,
  token_hash text not null unique,
  device text default '',
  created_at text not null,
  last_seen text default '',
  revoked integer default 0
);
-- Live Activities (lock screen, Dynamic Island) to keep updated by push while their check runs. See push.py.
create table if not exists live_activities (
  token text primary key,                  -- the activity's own push token, from the phone
  check_id text not null,
  device_id text default '',
  bundle text not null,
  sandbox integer default 0,               -- 1: a build from Xcode, 0: TestFlight or the App Store
  created_at text not null
);
-- Follow-up questions on a finished check (SOP 0.7.8): answered from the check, researched further only on request.
create table if not exists followups (
  id text primary key,
  check_id text not null,
  question text not null,
  status text default 'answering',          -- answering | answered | researching | done | error
  answered integer default 0,               -- the check (or the research round) answers it
  answer text default '',
  cites text default '[]',                  -- [{ref, name, url, source_id, passage, location}]
  evidence text default '[]',               -- passages the research round recorded (F1..)
  research_hint text default '',
  error text default '',
  progress text default '',
  created_at text not null,
  updated_at text not null
);
create index if not exists followups_check on followups(check_id);
-- Share links: a random token stands in for the check's id, so a shared link can't be walked to other checks.
create table if not exists share_links (
  token text primary key,
  check_id text not null unique,
  created_at text not null
);
-- Claim memory (SOP 0.8): one row per finished check's claim, so the same claim isn't researched from zero,
-- and later, so the branches of a claim (where it started, how it changed) can be drawn.
create table if not exists claim_memory (
  id integer primary key autoincrement,
  check_id text not null unique,
  claim text not null,
  words text default '',                    -- the claim's key words, lowercased, for matching
  origin_name text default '',
  origin_url text default '',
  origin_date text default '',
  origin_status text default '',
  trick text default '',
  changed text default '[]',                -- [{type, note}]: how the video's version differs
  source_ids text default '[]',             -- the sources its passages came from
  video_url text default '',
  creator text default '',
  created_at text not null
);
"""

FTS = """
create virtual table if not exists sources_fts using fts5(source_id unindexed, title, body);
create virtual table if not exists claims_fts using fts5(claim_id unindexed, body);
"""


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def new_id(n=10):
    return uuid.uuid4().hex[:n]


def _connect():
    os.makedirs(config.FC_DIR, exist_ok=True)
    con = sqlite3.connect(config.DB_PATH, timeout=30)
    con.row_factory = sqlite3.Row
    con.execute("pragma journal_mode=wal")
    con.execute("pragma foreign_keys=on")
    return con


def init():
    global _ready
    with _init_lock:
        if _ready:
            return
        con = _connect()
        try:
            con.executescript(SCHEMA)
            try:
                con.executescript(FTS)
            except sqlite3.OperationalError:
                pass  # sqlite without FTS5: search falls back to LIKE
            # Columns added after the first deploy (databases created earlier lack them).
            for table, col, decl in [("hops", "source_type", "text default ''"), ("hops", "compare", "text default ''"),
                                     ("hops", "paraphrase", "text default ''"), ("hops", "source_name", "text default ''"),
                                     ("checks", "archived", "integer default 0"), ("audit", "step_id", "integer"),
                                     ("app_invites", "beta", "integer default 0"), ("checks", "pinned_at", "text")]:
                cols = {r[1] for r in con.execute(f"pragma table_info({table})").fetchall()}
                if col not in cols:
                    con.execute(f"alter table {table} add column {col} {decl}")
            con.commit()
        finally:
            con.close()
        os.makedirs(config.FILES_DIR, exist_ok=True)
        _ready = True


@contextmanager
def conn():
    init()
    con = _connect()
    try:
        yield con
        con.commit()
    finally:
        con.close()


def _has_fts(con):
    return bool(con.execute("select 1 from sqlite_master where name='sources_fts'").fetchone())


def row(r):
    if r is None:
        return None
    d = dict(r)
    if "data" in d:
        try:
            d["data"] = json.loads(d["data"] or "{}")
        except ValueError:
            d["data"] = {}
    return d


# ---------- checks ----------

def create_check(url, clean_url, platform, via="app"):
    cid = new_id(8)
    t = now()
    with conn() as c:
        c.execute("insert into checks (id, url, clean_url, platform, via, created_at, updated_at) values (?,?,?,?,?,?,?)",
                  (cid, url, clean_url, platform, via, t, t))
    return cid


def pin_check(cid, on=True):
    """Pinned checks sit at the top of the list, newest pin first."""
    with conn() as c:
        at = datetime.now(timezone.utc).isoformat(timespec="microseconds") if on else None
        c.execute("update checks set pinned_at=? where id=?", (at, cid))


def copy_check(cid, finding, claim_fields=None, title=None):
    """A copy of a check whose central claim shows a hand-written finding (a researcher's manual version).
    Same video, frames and background; its own id, marked data.manual_of. Returns the new id."""
    src = get_check(cid)
    if not src:
        raise KeyError(cid)
    new = new_id(8)
    t = now()
    data = dict(src.get("data") or {})
    data.update(manual_of=cid)
    cols = [k for k in src.keys() if k not in ("id", "data", "created_at", "updated_at", "pinned_at")]
    vals = [src[k] for k in cols]
    with conn() as c:
        c.execute(f"insert into checks (id, data, created_at, updated_at, {', '.join(cols)}) values (?,?,?,?,{', '.join('?' for _ in cols)})",
                  (new, json.dumps(data, ensure_ascii=False), t, t, *vals))
        c.execute("update checks set clean_url=?, via='manual', status='done', title=? where id=?",
                  (src["clean_url"] + "#manual", title or src.get("title") or "", new))
    claims = claims_for(cid)
    central = next((x for x in claims if x.get("central")), claims[0] if claims else None)
    if central:
        f = {k: v for k, v in central.items() if v is not None and k not in ("id", "check_id", "idx", "created_at", "updated_at", "data")}
        f.update(claim_fields or {})
        cd = dict(central.get("data") or {})
        v07 = dict(cd.get("v07") or {})
        v07["finding"] = finding
        cd.update(v07=v07, stage="done", manual=True)
        f["status"] = "done"
        add_claim(new, central.get("idx") or 0, data=cd, **f)
    return new


def find_check_by_url(clean_url):
    with conn() as c:
        return row(c.execute("select * from checks where clean_url=? order by created_at desc limit 1", (clean_url,)).fetchone())


def get_check(cid):
    with conn() as c:
        return row(c.execute("select * from checks where id=?", (cid,)).fetchone())


def update_check(cid, **fields):
    if not fields:
        return
    if "data" in fields and isinstance(fields["data"], dict):
        fields["data"] = json.dumps(fields["data"], ensure_ascii=False)
    fields["updated_at"] = now()
    cols = ", ".join(f"{k}=?" for k in fields)
    with conn() as c:
        c.execute(f"update checks set {cols} where id=?", (*fields.values(), cid))


def merge_check_data(cid, **patch):
    """Merge keys into checks.data (read-modify-write under one connection)."""
    with conn() as c:
        r = c.execute("select data from checks where id=?", (cid,)).fetchone()
        data = json.loads((r["data"] if r else None) or "{}")
        data.update(patch)
        c.execute("update checks set data=?, updated_at=? where id=?", (json.dumps(data, ensure_ascii=False), now(), cid))
        return data


def list_checks(limit=100, archived=False):
    with conn() as c:
        rows = c.execute("select * from checks where coalesce(archived,0)=? order by pinned_at is null, pinned_at desc, created_at desc limit ?", (1 if archived else 0, limit)).fetchall()
        out = []
        for r in rows:
            d = row(r)
            central = c.execute("select verdict, confidence, status, claim from claims where check_id=? and status not in ('opinion','unchecked') order by central desc, rank asc limit 1", (d["id"],)).fetchone()
            d["central"] = dict(central) if central else None
            if d["central"] and (d.get("data") or {}).get("pipeline") in ("0.7", "quick"):  # no verdict in these: show the headline
                try:
                    h = c.execute("select json_extract(data, '$.v07.finding.is_it_true.headline'), json_extract(data, '$.stage') "
                                  "from claims where check_id=? order by central desc, rank asc limit 1", (d["id"],)).fetchone()
                    d["central"]["headline"] = (h[0] if h else "") or ""
                    d["central"]["stage"] = (h[1] if h else "") or ""  # the app's progress track: claim, who, true, answer, done
                    p = c.execute("select json_extract(data, '$.v07.finding.is_it_true.parts') from claims where check_id=? "
                                  "order by central desc, rank asc limit 1", (d["id"],)).fetchone()
                    d["central"]["parts"] = [x.get("result", "") for x in json.loads(p[0] or "[]")] if p and p[0] else []
                    t = c.execute("select json_extract(data, '$.v07.finding.topic') from claims where check_id=? "
                                  "order by central desc, rank asc limit 1", (d["id"],)).fetchone()
                    d["central"]["topic"] = (t[0] if t else "") or ""
                    ti = c.execute("select json_extract(data, '$.v07.finding.title') from claims where check_id=? "
                                   "order by central desc, rank asc limit 1", (d["id"],)).fetchone()
                    d["central"]["title"] = (ti[0] if ti else "") or ""
                    # For the app's Home page: the trick it named and what's still worth asking.
                    x = c.execute("select json_extract(data, '$.v07.finding.trick'), json_extract(data, '$.v07.finding.keep_asking') "
                                  "from claims where check_id=? order by central desc, rank asc limit 1", (d["id"],)).fetchone()
                    trick = json.loads(x[0]) if x and x[0] else {}
                    d["central"]["trick"] = trick.get("name", "") if isinstance(trick, dict) and trick.get("type") not in (None, "", "other") else ""
                    d["central"]["keep_asking"] = (json.loads(x[1]) if x and x[1] else [])[:3]
                except (sqlite3.OperationalError, ValueError):
                    d["central"]["headline"] = ""
            d.pop("transcript", None)
            out.append(d)
        return out


def list_documents(limit=400):
    """Every document the finished checks used (their "How we know" sources), one entry per page,
    with the checks that used it and what each quoted. Most used first, then newest."""
    docs = {}
    with conn() as c:
        rows = c.execute("select k.id, k.created_at, k.title, cl.claim, json_extract(cl.data, '$.v07.finding.title'), "
                         "json_extract(cl.data, '$.v07.finding.how_we_know') from checks k join claims cl on cl.check_id = k.id "
                         "where coalesce(k.archived,0)=0 and k.status in ('done','partial') "
                         "and json_extract(cl.data, '$.v07.finding.how_we_know') is not null "
                         "order by k.created_at desc").fetchall()
    for cid, created, ktitle, claim, ftitle, how in rows:
        try:
            items = json.loads(how or "[]")
        except ValueError:
            continue
        for h in items:
            url = (h.get("url") or "").strip()
            key = h.get("source_id") or url
            if not key:
                continue
            d = docs.setdefault(key, {"source_id": h.get("source_id") or "", "url": url, "name": h.get("name") or "",
                                      "title": h.get("title") or "", "label": h.get("label") or "", "what": h.get("what") or "",
                                      "date": h.get("date") or "", "last_used": created, "checks": [], "passages": []})
            d["what"] = d["what"] or h.get("what") or ""
            if not any(x["id"] == cid for x in d["checks"]):
                d["checks"].append({"id": cid, "title": ftitle or ktitle or claim or ""})
            if h.get("passage") and len(d["passages"]) < 12:
                d["passages"].append({"check_id": cid, "ref": h.get("ref") or "", "passage": h["passage"],
                                      "tells": h.get("tells") or "", "maker": h.get("maker") or ""})
    out = sorted(docs.values(), key=lambda d: d["last_used"] or "", reverse=True)
    out.sort(key=lambda d: len(d["checks"]), reverse=True)
    return out[:limit]


def count_archived():
    with conn() as c:
        return c.execute("select count(*) from checks where coalesce(archived,0)=1").fetchone()[0]


def set_archived(cid, archived=True):
    with conn() as c:
        c.execute("update checks set archived=?, updated_at=? where id=?", (1 if archived else 0, now(), cid))


def delete_check(cid):
    """Deletes a check and its chains. The source library (sources, passages, who-cites-whom) is kept."""
    with conn() as c:
        claim_ids = [r[0] for r in c.execute("select id from claims where check_id=?", (cid,)).fetchall()]
        for clid in claim_ids:
            c.execute("delete from hops where claim_id=?", (clid,))
            try:
                c.execute("delete from claims_fts where claim_id=?", (clid,))
            except sqlite3.OperationalError:
                pass
        for table in ("claims", "voices", "second_opinions", "events", "audit"):
            c.execute(f"delete from {table} where check_id=?", (cid,))
        c.execute("delete from checks where id=?", (cid,))


def stale_running_checks():
    with conn() as c:
        return [row(r) for r in c.execute("select * from checks where status in ('queued','running')").fetchall()]


# ---------- claims ----------

def add_claim(check_id, idx, **f):
    cid = new_id(10)
    t = now()
    data = f.pop("data", {}) or {}
    cols = ["id", "check_id", "idx", "created_at", "updated_at", "data"] + list(f.keys())
    vals = [cid, check_id, idx, t, t, json.dumps(data, ensure_ascii=False)] + list(f.values())
    with conn() as c:
        c.execute(f"insert into claims ({', '.join(cols)}) values ({', '.join('?' for _ in cols)})", vals)
        if _has_fts(c):
            c.execute("insert into claims_fts (claim_id, body) values (?,?)", (cid, f"{f.get('claim','')} {f.get('quote','')}"))
    return cid


def get_claim(claim_id):
    with conn() as c:
        return row(c.execute("select * from claims where id=?", (claim_id,)).fetchone())


def claims_for(check_id):
    with conn() as c:
        return [row(r) for r in c.execute("select * from claims where check_id=? order by central desc, rank asc, idx asc", (check_id,)).fetchall()]


def update_claim(claim_id, **fields):
    if "data" in fields and isinstance(fields["data"], dict):
        fields["data"] = json.dumps(fields["data"], ensure_ascii=False)
    fields["updated_at"] = now()
    cols = ", ".join(f"{k}=?" for k in fields)
    with conn() as c:
        c.execute(f"update claims set {cols} where id=?", (*fields.values(), claim_id))


def merge_claim_data(claim_id, **patch):
    with conn() as c:
        r = c.execute("select data from claims where id=?", (claim_id,)).fetchone()
        data = json.loads((r["data"] if r else None) or "{}")
        data.update(patch)
        c.execute("update claims set data=?, updated_at=? where id=?", (json.dumps(data, ensure_ascii=False), now(), claim_id))
        return data


def search_past_claims(query, exclude_check=None, limit=5):
    """Claims traced before (in other checks) that look like this one."""
    q = _fts_query(query)
    if not q:
        return []
    with conn() as c:
        if _has_fts(c):
            rows = c.execute(
                "select cl.* from claims_fts f join claims cl on cl.id=f.claim_id "
                "where claims_fts match ? and cl.status in ('done','stopped') and (? is null or cl.check_id != ?) "
                "order by rank limit ?", (q, exclude_check, exclude_check, limit)).fetchall()
        else:
            like = f"%{query[:60]}%"
            rows = c.execute("select * from claims where claim like ? and status in ('done','stopped') limit ?", (like, limit)).fetchall()
        return [row(r) for r in rows]


# ---------- sources (the library) ----------

def normalize_url(url):
    u = (url or "").strip()
    u = re.sub(r"#.*$", "", u)
    u = re.sub(r"[?&](utm_[^=&]+|fbclid|gclid|mc_cid|mc_eid|ref|ref_src)=[^&]*", "", u)
    u = u.replace("?&", "?").rstrip("?&")
    return u.rstrip("/")


def text_hash(text):
    return hashlib.sha256((text or "").encode("utf-8", "ignore")).hexdigest()[:24]


def save_source(url, full_text, title="", final_url="", fetched_via="", archive_url="", publisher="", published_at="", file_path=""):
    """Insert or refresh a source. Returns (source_id, changed_since_last_read)."""
    key = normalize_url(url)
    h = text_hash(full_text)
    t = now()
    with conn() as c:
        r = c.execute("select id, content_hash from sources where url=?", (key,)).fetchone()
        if r:
            changed = bool(full_text) and r["content_hash"] and r["content_hash"] != h
            if full_text:
                c.execute("""update sources set full_text=?, content_hash=?, previous_hash=case when ? then content_hash else previous_hash end,
                             title=coalesce(nullif(?,''), title), final_url=coalesce(nullif(?,''), final_url),
                             fetched_via=?, archive_url=coalesce(nullif(?,''), archive_url),
                             publisher=coalesce(nullif(?,''), publisher), published_at=coalesce(nullif(?,''), published_at),
                             file_path=coalesce(nullif(?,''), file_path),
                             last_read=?, read_count=read_count+1 where id=?""",
                          (full_text, h, 1 if changed else 0, title, final_url, fetched_via, archive_url, publisher, published_at, file_path, t, r["id"]))
                if _has_fts(c):
                    c.execute("delete from sources_fts where source_id=?", (r["id"],))
                    c.execute("insert into sources_fts (source_id, title, body) values (?,?,?)", (r["id"], title, full_text))
            return r["id"], bool(changed)
        sid = new_id(10)
        c.execute("""insert into sources (id, url, final_url, title, publisher, published_at, full_text, content_hash, archive_url,
                     file_path, fetched_via, first_read, last_read) values (?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                  (sid, key, final_url, title, publisher, published_at, full_text, h, archive_url, file_path, fetched_via, t, t))
        if _has_fts(c):
            c.execute("insert into sources_fts (source_id, title, body) values (?,?,?)", (sid, title, full_text))
        return sid, False


def get_source(sid):
    with conn() as c:
        return row(c.execute("select * from sources where id=?", (sid,)).fetchone())


def get_source_by_url(url):
    with conn() as c:
        return row(c.execute("select * from sources where url=?", (normalize_url(url),)).fetchone())


def update_source(sid, **fields):
    cols = ", ".join(f"{k}=?" for k in fields)
    with conn() as c:
        c.execute(f"update sources set {cols} where id=?", (*fields.values(), sid))


def _fts_query(text):
    words = re.findall(r"[A-Za-z0-9][A-Za-z0-9'\-]{2,}", text or "")
    stop = {"the", "and", "for", "that", "this", "with", "from", "are", "was", "were", "has", "have", "had", "not", "but", "its", "their", "they", "said", "says", "about", "into", "than", "then", "there", "what", "when", "which", "who", "will", "would", "been", "being", "more", "most", "over", "also", "just", "very"}
    words = [w for w in words if w.lower() not in stop][:12]
    return " OR ".join(f'"{w}"' for w in words)


def search_sources(query, limit=8):
    q = _fts_query(query)
    if not q:
        return []
    with conn() as c:
        if _has_fts(c):
            rows = c.execute(
                "select s.id, s.url, s.title, s.publisher, s.published_at, s.kind, s.last_read, snippet(sources_fts, 2, '[', ']', ' … ', 24) as snip "
                "from sources_fts f join sources s on s.id=f.source_id where sources_fts match ? order by rank limit ?",
                (q, limit)).fetchall()
            return [dict(r) for r in rows]
        like = f"%{query[:60]}%"
        rows = c.execute("select id, url, title, publisher, published_at, kind, last_read, substr(full_text,1,200) as snip from sources where full_text like ? limit ?", (like, limit)).fetchall()
        return [dict(r) for r in rows]


def add_passage(source_id, text, location):
    with conn() as c:
        r = c.execute("select id from passages where source_id=? and text=?", (source_id, text)).fetchone()
        if r:
            return r["id"]
        cur = c.execute("insert into passages (source_id, text, location, created_at) values (?,?,?,?)", (source_id, text, location, now()))
        return cur.lastrowid


def passages_for(source_id):
    with conn() as c:
        return [dict(r) for r in c.execute("select * from passages where source_id=?", (source_id,)).fetchall()]


def add_citation(from_source, to_source, context=""):
    if not from_source or not to_source or from_source == to_source:
        return
    with conn() as c:
        c.execute("insert or ignore into citations (from_source, to_source, context, created_at) values (?,?,?,?)",
                  (from_source, to_source, context[:500], now()))


# ---------- hops ----------

def add_hop(claim_id, source_id, passage_id, kind, says, cites, mutation, mutation_note, attempt=1, source_type="",
            compare="", paraphrase="", source_name=""):
    with conn() as c:
        pos = (c.execute("select coalesce(max(position),0) from hops where claim_id=? and dropped=0", (claim_id,)).fetchone()[0] or 0) + 1
        cur = c.execute("""insert into hops (claim_id, position, source_id, passage_id, kind, says, cites, mutation, mutation_note, attempt,
                           source_type, compare, paraphrase, source_name, created_at)
                           values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                        (claim_id, pos, source_id, passage_id, kind, says, cites, mutation, mutation_note, attempt,
                         source_type, compare, paraphrase, source_name, now()))
        return cur.lastrowid, pos


def hops_for(claim_id, include_dropped=False):
    with conn() as c:
        q = "select * from hops where claim_id=?" + ("" if include_dropped else " and dropped=0") + " order by position"
        return [dict(r) for r in c.execute(q, (claim_id,)).fetchall()]


def reorder_hops(claim_id, ordered_ids, drop_ids=()):
    with conn() as c:
        for hid in drop_ids or ():
            c.execute("update hops set dropped=1 where id=? and claim_id=?", (hid, claim_id))
        live = [h["id"] for h in c.execute("select id from hops where claim_id=? and dropped=0 order by position", (claim_id,)).fetchall()]
        order = [h for h in ordered_ids if h in live] + [h for h in live if h not in ordered_ids]
        for i, hid in enumerate(order, 1):
            c.execute("update hops set position=? where id=?", (i, hid))


def set_chain(claim_id, ordered_ids):
    """Make exactly these hops the live chain, in this order (used to keep the first trace when it ended better)."""
    with conn() as c:
        c.execute("update hops set dropped=1 where claim_id=?", (claim_id,))
        for i, hid in enumerate(ordered_ids, 1):
            c.execute("update hops set dropped=0, position=? where id=? and claim_id=?", (i, hid, claim_id))


def chain_for(claim_id):
    """Hops with their source and passage attached, ready for the report."""
    with conn() as c:
        rows = c.execute("""
          select h.*, s.url, s.title, s.publisher, s.author, s.published_at, s.archive_url, s.final_url, s.content_hash, s.previous_hash, s.fetched_via,
                 p.text as passage, p.location as passage_location
          from hops h join sources s on s.id=h.source_id left join passages p on p.id=h.passage_id
          where h.claim_id=? and h.dropped=0 order by h.position""", (claim_id,)).fetchall()
        return [dict(r) for r in rows]


# ---------- context ----------

def add_voice(check_id, claim_id, name, affiliation, stance, quote, source_id, passage_id):
    with conn() as c:
        c.execute("""insert into voices (check_id, claim_id, name, affiliation, stance, quote, source_id, passage_id, created_at)
                     values (?,?,?,?,?,?,?,?,?)""", (check_id, claim_id, name, affiliation, stance, quote, source_id, passage_id, now()))


def voices_for(check_id):
    with conn() as c:
        return [dict(r) for r in c.execute("""select v.*, s.url, s.title, s.publisher from voices v left join sources s on s.id=v.source_id
                                             where v.check_id=? order by v.id""", (check_id,)).fetchall()]


def add_second_opinion(check_id, claim_id, publisher, url, rating, agrees, note):
    with conn() as c:
        c.execute("""insert into second_opinions (check_id, claim_id, publisher, url, rating, agrees, note, created_at)
                     values (?,?,?,?,?,?,?,?)""", (check_id, claim_id, publisher, url, rating, agrees, note, now()))


def second_opinions_for(check_id):
    with conn() as c:
        return [dict(r) for r in c.execute("select * from second_opinions where check_id=? order by id", (check_id,)).fetchall()]


def clear_context(check_id):
    with conn() as c:
        c.execute("delete from voices where check_id=?", (check_id,))
        c.execute("delete from second_opinions where check_id=?", (check_id,))


# ---------- audit log + rabbit hole events ----------

AUDIT_CHARS = 100_000  # per field; tool results are page views of about 6,000 characters


def audit(check_id, claim_id, agent, tool, inp, result, step_id=None):
    """Log one tool call (or model turn) in full. Returns its row id, or None."""
    try:
        with conn() as c:
            cur = c.execute("insert into audit (check_id, claim_id, agent, tool, input, result, at, step_id) values (?,?,?,?,?,?,?,?)",
                            (check_id, claim_id or "", agent, tool, json.dumps(inp, ensure_ascii=False, default=str)[:AUDIT_CHARS],
                             str(result)[:AUDIT_CHARS], now(), step_id))
            return cur.lastrowid
    except Exception:
        return None


def audit_for(check_id):
    with conn() as c:
        return [dict(r) for r in c.execute("select * from audit where check_id=? order by id", (check_id,)).fetchall()]


def add_event(check_id, claim_id, action, depth=0, max_depth=0, source_id=""):
    with conn() as c:
        c.execute("insert into events (check_id, claim_id, action, depth, max_depth, source_id, at) values (?,?,?,?,?,?,?)",
                  (check_id, claim_id or "", action[:40], int(depth or 0), int(max_depth or 0), source_id or "", now()))


def rabbit_hole_stats():
    """The success metric: how far down the chain people go."""
    with conn() as c:
        total = c.execute("select count(*) from checks where status in ('done','partial')").fetchone()[0]
        viewed = c.execute("select count(distinct check_id) from events where action='view'").fetchone()[0]
        opened = c.execute("select count(distinct check_id) from events where action like 'open_%'").fetchone()[0]
        origin = c.execute("select count(distinct check_id) from events where action like 'open_%' and depth>0 and depth>=max_depth").fetchone()[0]
        original_doc = c.execute("select count(distinct check_id) from events where action in ('open_live','open_saved','open_archive') and depth>0 and depth>=max_depth").fetchone()[0]
        avg = c.execute("select avg(d) from (select max(depth) d from events where action like 'open_%' group by check_id)").fetchone()[0]
        return {"checks": total, "viewed": viewed, "opened_any_receipt": opened,
                "reached_origin": origin, "opened_origin_document": original_doc,
                "avg_max_depth": round(avg or 0, 2)}


# ---------- usage ----------

def usage_add(key, usd=0.0, checks=0, lookups=0):
    with conn() as c:
        c.execute("""insert into usage (key, usd, checks, lookups) values (?,?,?,?)
                     on conflict(key) do update set usd=usd+excluded.usd, checks=checks+excluded.checks, lookups=lookups+excluded.lookups""",
                  (key, usd, checks, lookups))


def usage_get(key):
    with conn() as c:
        r = c.execute("select * from usage where key=?", (key,)).fetchone()
        return dict(r) if r else {"key": key, "usd": 0.0, "checks": 0, "lookups": 0}


def library_stats():
    with conn() as c:
        return {
            "sources": c.execute("select count(*) from sources").fetchone()[0],
            "passages": c.execute("select count(*) from passages").fetchone()[0],
            "citations": c.execute("select count(*) from citations").fetchone()[0],
            "claims_traced": c.execute("select count(*) from claims where status in ('done','stopped')").fetchone()[0],
            "checks": c.execute("select count(*) from checks").fetchone()[0],
        }


# ---------- step records + frozen searches (SOP v0.7, built for testing) ----------

def _dump(value, limit=200_000):
    if value is None:
        return ""
    try:
        text = json.dumps(value, ensure_ascii=False, default=str)
    except Exception:
        text = json.dumps(str(value))
    if len(text) > limit:
        text = json.dumps({"truncated": True, "chars": len(text), "head": text[:limit]}, ensure_ascii=False)
    return text


def _load(text, default=None):
    if not text:
        return default
    try:
        return json.loads(text)
    except ValueError:
        return text


def step_start(check_id, name, claim_id="", attempt=1, run="main", settings=None, inp=None):
    with conn() as c:
        cur = c.execute("insert into steps (check_id, run, claim_id, name, attempt, status, settings, input, started_at) "
                        "values (?,?,?,?,?,?,?,?,?)",
                        (check_id, run, claim_id or "", name, attempt, "running", _dump(settings or {}), _dump(inp), now()))
        return cur.lastrowid


def step_finish(step_id, status="done", output=None, rules=None, cost=None, error="", ms=0, settings=None):
    cost = cost or {}
    fields = {"status": status, "output": _dump(output), "rules": _dump(rules or []), "usd": cost.get("usd", 0.0),
              "calls": cost.get("calls", 0), "input_tokens": cost.get("input", 0), "output_tokens": cost.get("output", 0),
              "cache_write": cost.get("cache_write", 0), "cache_read": cost.get("cache_read", 0), "error": error or "",
              "ended_at": now(), "ms": ms}
    if settings is not None:
        fields["settings"] = _dump(settings)
    cols = ", ".join(f"{k}=?" for k in fields)
    with conn() as c:
        c.execute(f"update steps set {cols} where id=?", (*fields.values(), step_id))


def steps_for(check_id, run=None):
    q, args = "select * from steps where check_id=?", [check_id]
    if run:
        q, args = q + " and run=?", args + [run]
    with conn() as c:
        rows = [dict(r) for r in c.execute(q + " order by id", args).fetchall()]
    for r in rows:
        for k, d in (("settings", {}), ("input", None), ("output", None), ("rules", [])):
            r[k] = _load(r.get(k), d)
    return rows


def _steps_rows(q, args):
    with conn() as c:
        rows = [dict(r) for r in c.execute(q, args).fetchall()]
    for r in rows:
        for k, d in (("settings", {}), ("input", None), ("output", None), ("rules", [])):
            r[k] = _load(r.get(k), d)
    return rows


def steps_by_run(run):
    """Every step record of one run across checks (replays: run "replay:<label>")."""
    return _steps_rows("select * from steps where run=? order by id", [run])


def steps_by_ids(ids):
    ids = [i for i in set(ids or []) if i]
    if not ids:
        return []
    return _steps_rows(f"select * from steps where id in ({','.join('?' * len(ids))})", ids)


def replay_labels():
    with conn() as c:
        return [dict(r) for r in c.execute("select substr(run, 8) as label, name as step, count(*) as n, round(sum(usd), 4) as usd, "
                                           "min(started_at) as started_at from steps where run like 'replay:%' "
                                           "group by run, name order by min(id) desc").fetchall()]


def save_search(check_id, query, results, engine="", step_id=None):
    try:
        with conn() as c:
            c.execute("insert into searches (check_id, step_id, query, engine, results, at) values (?,?,?,?,?,?)",
                      (check_id or "", step_id, query, engine, _dump(results), now()))
    except Exception:
        pass


def searches_for(check_id):
    with conn() as c:
        rows = [dict(r) for r in c.execute("select * from searches where check_id=? order by id", (check_id,)).fetchall()]
    for r in rows:
        r["results"] = _load(r.get("results"), [])
    return rows


def checks_for_url(clean_url, limit=30):
    """Every check of the same video, newest first (the audit page compares them)."""
    with conn() as c:
        return [row(r) for r in c.execute("select id, status, created_at, updated_at, data from checks where clean_url=? "
                                          "order by created_at desc limit ?", (clean_url, limit)).fetchall()]


def save_prompt(version, name, text):
    with conn() as c:
        c.execute("insert or ignore into prompts (version, name, text, first_seen) values (?,?,?,?)", (version, name, text, now()))


def prompts_get(versions):
    versions = [v for v in set(versions or []) if v]
    if not versions:
        return {}
    with conn() as c:
        rows = c.execute(f"select version, name, text from prompts where version in ({','.join('?' * len(versions))})", versions).fetchall()
    return {r["version"]: {"name": r["name"], "text": r["text"]} for r in rows}


# ---------- iPhone app access ----------

_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O, 1/I/L


def _hash(secret):
    return hashlib.sha256(("limbo-app:" + secret).encode()).hexdigest()


def _norm_code(code):
    return re.sub(r"[^A-Z0-9]", "", (code or "").upper())


def create_invite(name, admin=False):
    """Returns (invite_id, code). The code is shown once; only its hash is kept."""
    import secrets
    raw = "".join(secrets.choice(_CODE_ALPHABET) for _ in range(8))
    iid = new_id(8)
    with conn() as c:
        c.execute("insert into app_invites (id, name, code_hash, admin, created_at) values (?,?,?,?,?)",
                  (iid, (name or "Tester").strip()[:60], _hash(raw), 1 if admin else 0, now()))
    return iid, raw[:4] + "-" + raw[4:]


def redeem_invite(code, device=""):
    """Trade an unused invite code for a device token. Returns (token, invite) or (None, None)."""
    import secrets
    h = _hash(_norm_code(code))
    with conn() as c:
        inv = c.execute("select * from app_invites where code_hash=? and revoked=0 and coalesce(redeemed_at,'')=''", (h,)).fetchone()
        if not inv:
            return None, None
        token = secrets.token_urlsafe(32)
        t = now()
        cur = c.execute("update app_invites set redeemed_at=? where id=? and coalesce(redeemed_at,'')=''", (t, inv["id"]))
        if cur.rowcount != 1:  # someone redeemed it a moment ago
            return None, None
        c.execute("insert into app_devices (id, invite_id, token_hash, device, created_at, last_seen) values (?,?,?,?,?,?)",
                  (new_id(10), inv["id"], _hash(token), (device or "")[:80], t, t))
        return token, dict(inv)


def app_device_for_token(token):
    """The device and its invite for a token, or None if unknown or revoked."""
    if not token or len(token) < 20:
        return None
    with conn() as c:
        r = c.execute("select d.id, d.invite_id, d.device, d.last_seen, i.name, i.admin, i.beta from app_devices d "
                      "join app_invites i on i.id=d.invite_id where d.token_hash=? and d.revoked=0 and i.revoked=0",
                      (_hash(token),)).fetchone()
        if not r:
            return None
        d = dict(r)
        t = now()
        if (d.get("last_seen") or "")[:13] != t[:13]:  # at most one write an hour
            c.execute("update app_devices set last_seen=? where id=?", (t, d["id"]))
        d["admin"] = bool(d["admin"])
        return d


def live_add(token, check_id, device_id, bundle, sandbox):
    with conn() as c:
        c.execute("insert or replace into live_activities (token, check_id, device_id, bundle, sandbox, created_at) values (?,?,?,?,?,?)",
                  (token, check_id, device_id or "", bundle, 1 if sandbox else 0, now()))


def live_all():
    with conn() as c:
        return [dict(r) for r in c.execute("select * from live_activities").fetchall()]


def live_remove(token):
    with conn() as c:
        c.execute("delete from live_activities where token=?", (token,))


def live_set_sandbox(token, sandbox):
    with conn() as c:
        c.execute("update live_activities set sandbox=? where token=?", (1 if sandbox else 0, token))


def list_invites():
    with conn() as c:
        rows = c.execute("select i.id, i.name, i.admin, i.created_at, i.redeemed_at, i.revoked, "
                         "max(d.last_seen) as last_seen, max(d.device) as device from app_invites i "
                         "left join app_devices d on d.invite_id=i.id group by i.id order by i.created_at desc").fetchall()
        return [{**dict(r), "admin": bool(r["admin"]), "revoked": bool(r["revoked"])} for r in rows]


def revoke_invite(invite_id):
    with conn() as c:
        n = c.execute("update app_invites set revoked=1 where id=?", (invite_id,)).rowcount
        c.execute("update app_devices set revoked=1 where invite_id=?", (invite_id,))
        return n == 1


def revoke_device(device_id):
    with conn() as c:
        c.execute("update app_devices set revoked=1 where id=?", (device_id,))


def share_token(cid):
    """The check's share token, made the first time it is shared."""
    import secrets
    with conn() as c:
        r = c.execute("select token from share_links where check_id=?", (cid,)).fetchone()
        if r:
            return r[0]
        tok = secrets.token_urlsafe(9)
        c.execute("insert into share_links (token, check_id, created_at) values (?,?,?)", (tok, cid, now()))
        return tok


def check_for_share(token):
    with conn() as c:
        r = c.execute("select check_id from share_links where token=?", (token,)).fetchone()
    return r[0] if r else None


# ---------- follow-ups ----------

def _followup_row(r):
    if not r:
        return None
    d = dict(r)
    for k in ("cites", "evidence"):
        try:
            d[k] = json.loads(d.get(k) or "[]")
        except ValueError:
            d[k] = []
    d["answered"] = bool(d.get("answered"))
    return d


def add_followup(check_id, question):
    fid = new_id(12)
    t = now()
    with conn() as c:
        c.execute("insert into followups (id, check_id, question, status, created_at, updated_at) values (?,?,?,?,?,?)",
                  (fid, check_id, question, "answering", t, t))
    return fid


def update_followup(fid, **fields):
    for k in ("cites", "evidence"):
        if k in fields and not isinstance(fields[k], str):
            fields[k] = json.dumps(fields[k], ensure_ascii=False)
    if "answered" in fields:
        fields["answered"] = 1 if fields["answered"] else 0
    fields["updated_at"] = now()
    cols = ", ".join(f"{k}=?" for k in fields)
    with conn() as c:
        c.execute(f"update followups set {cols} where id=?", (*fields.values(), fid))


def get_followup(fid):
    with conn() as c:
        return _followup_row(c.execute("select * from followups where id=?", (fid,)).fetchone())


def followups_for(check_id):
    with conn() as c:
        return [_followup_row(r) for r in c.execute("select * from followups where check_id=? order by created_at", (check_id,)).fetchall()]


def read_urls_for(check_id):
    """Every page the check's agents opened with read_source, in order (from the audit log)."""
    with conn() as c:
        rows = c.execute("select input from audit where check_id=? and tool='read_source' order by id", (check_id,)).fetchall()
    urls = []
    for r in rows:
        try:
            u = (json.loads(r["input"] or "{}") or {}).get("url") or ""
        except ValueError:
            u = ""
        if u and u not in urls:
            urls.append(u)
    return urls


# ---------- claim memory (SOP 0.8) ----------

_STOP = set("the a an and or of to in on for is are was were be been it its this that with by as at from has have had not no "
            "but they their them he she his her we our you your i about over than more most just".split())


def claim_words(text):
    import re as _re
    return sorted({w for w in _re.findall(r"[a-z0-9$%][a-z0-9$%.,']*", (text or "").lower().replace(",", "")) if w not in _STOP and len(w) > 1})


def remember_claim(check_id, claim, origin_name="", origin_url="", origin_date="", origin_status="", trick="", changed=None,
                   source_ids=None, video_url="", creator=""):
    with conn() as c:
        c.execute("insert or replace into claim_memory (check_id, claim, words, origin_name, origin_url, origin_date, origin_status, trick,"
                  " changed, source_ids, video_url, creator, created_at) values (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                  (check_id, claim, " ".join(claim_words(claim)), origin_name, origin_url, origin_date, origin_status, trick,
                   _dump(changed or []), _dump(source_ids or []), video_url, creator, now()))


def similar_claims(text, min_overlap=0.6, limit=3, exclude_check=""):
    """Earlier checks of (nearly) the same claim: most of the key words match."""
    mine = set(claim_words(text))
    if not mine:
        return []
    with conn() as c:
        rows = [dict(r) for r in c.execute("select * from claim_memory where check_id != ? order by id desc limit 2000",
                                           (exclude_check,)).fetchall()]
    out = []
    for r in rows:
        theirs = set((r.get("words") or "").split())
        if not theirs:
            continue
        overlap = len(mine & theirs) / max(len(mine), len(theirs))
        if overlap >= min_overlap:
            r["changed"], r["source_ids"], r["overlap"] = _load(r.get("changed"), []), _load(r.get("source_ids"), []), round(overlap, 2)
            out.append(r)
    return sorted(out, key=lambda r: -r["overlap"])[:limit]


# ---------- beta flags + the research rework workspace ----------

def add_flag(check_id, part="", categories=(), note="", device_id="", who=""):
    with conn() as c:
        cur = c.execute("insert into flags (check_id, part, categories, note, device_id, who, created_at) values (?,?,?,?,?,?,?)",
                        (check_id, part or "", _dump(list(categories)), note or "", device_id or "", who or "", now()))
        return cur.lastrowid


def list_flags(check_id=None, limit=500):
    q, args = "select * from flags", []
    if check_id:
        q, args = q + " where check_id=?", [check_id]
    with conn() as c:
        rows = [dict(r) for r in c.execute(q + " order by id desc limit ?", args + [limit]).fetchall()]
    for r in rows:
        r["categories"] = _load(r.get("categories"), [])
    return rows


def rework_answers():
    with conn() as c:
        rows = c.execute("select case_id, answers, updated_at from rework_answers").fetchall()
    return {r["case_id"]: {"answers": _load(r["answers"], {}) or {}, "updated_at": r["updated_at"]} for r in rows}


def save_rework_answers(case_id, answers):
    """Merge: only the fields sent change, so two quick saves never wipe each other."""
    with conn() as c:
        r = c.execute("select answers from rework_answers where case_id=?", (case_id,)).fetchone()
        merged = {**((_load(r["answers"], {}) or {}) if r else {}), **answers}
        t = now()
        c.execute("insert into rework_answers (case_id, answers, updated_at) values (?,?,?) "
                  "on conflict(case_id) do update set answers=excluded.answers, updated_at=excluded.updated_at",
                  (case_id, _dump(merged), t))
    return merged, t


def rework_cases_added():
    with conn() as c:
        return [dict(r) for r in c.execute("select * from rework_cases order by created_at").fetchall()]


def add_rework_case(case_id, check_id, title="", who=""):
    """Idempotent: one case per check."""
    with conn() as c:
        c.execute("insert or ignore into rework_cases (id, check_id, title, who, created_at) values (?,?,?,?,?)",
                  (case_id, check_id, title or "", who or "", now()))
