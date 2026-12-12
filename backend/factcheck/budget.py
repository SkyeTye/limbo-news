"""Spending guard. Every paid call goes through here first, so a bug, a stuck
retry or a runaway shortcut can never run up a bill. Same idea as Content Files.

Limits (Railway env vars): FACTCHECK_DAILY_LIMIT, FACTCHECK_MONTHLY_BUDGET_USD,
FACTCHECK_MONTHLY_LOOKUP_LIMIT. BUDGET_OFF=1 disables the guard (local tests only).
"""
import contextvars
import json
import os
import re
import threading
from contextlib import contextmanager
from datetime import datetime, timezone

from . import config, db, steplog


class BudgetError(Exception):
    def __init__(self, message):
        super().__init__(message)
        self.public = message


def _month():
    return "month-" + datetime.now(timezone.utc).strftime("%Y-%m")


def _day():
    return "day-" + datetime.now(timezone.utc).strftime("%Y-%m-%d")


def _off():
    return os.environ.get("BUDGET_OFF") == "1"


# Dollars per million tokens: input, output, 5-minute cache write, cache read. First match wins.
# List prices checked 2026-12-01 (Sonnet 5.5 cache reads were halved on 2026-10-07).
# Unknown models are priced as the most expensive, so the guard errs safe.
PRICES = [
    (r"haiku-4", 1.00, 5.00, 1.25, 0.10),
    (r"haiku", 0.10, 0.50, 0.125, 0.01),
    (r"sonnet-4", 3.00, 15.00, 3.75, 0.30),
    (r"sonnet", 2.00, 10.00, 2.50, 0.10),
    (r"opus-4", 5.00, 25.00, 6.25, 0.50),
    (r"opus", 4.00, 20.00, 5.00, 0.20),
    (r"fable|mythos", 10.00, 50.00, 12.50, 1.00),
]
FALLBACK = (10.00, 50.00, 12.50, 1.00)
HAIKU_LONG = 100_000  # Haiku 5.5 charges 5x on a prompt over 100K tokens (cache included)
SC_USD_PER_CALL = 47 / 25000  # ScrapeCreators: $47 per 25K credits, about 1 credit a call (estimate)


def _tokens(usage):
    u = usage or {}
    get = (lambda k: getattr(u, k, None) if not isinstance(u, dict) else u.get(k))
    return (get("input_tokens") or 0, get("output_tokens") or 0,
            get("cache_creation_input_tokens") or 0, get("cache_read_input_tokens") or 0)


def claude_cost(model, usage):
    inp, out, cw, cr = _tokens(usage)
    row = next((r for r in PRICES if re.search(r[0], model or "", re.I)), None)
    i, o, w, r = row[1:] if row else FALLBACK
    if row and row[0] == "haiku" and inp + cw + cr > HAIKU_LONG:
        i, o, w, r = i * 5, o * 5, w * 5, r * 5
    return (inp * i + out * o + cw * w + cr * r) / 1e6


# ---------- cost per check ----------
# Each paid call inside `with scope(check_id, stage)` is added to that check's ledger, which is saved
# in checks.data.cost so every check shows what it cost, by stage and model.
_scope = contextvars.ContextVar("factcheck_cost_scope", default=None)
_ledgers = {}
_ledger_lock = threading.Lock()


@contextmanager
def scope(check_id, stage):
    tok = _scope.set((check_id, stage))
    try:
        yield
    finally:
        _scope.reset(tok)


def _note(usd, model="", usage=None, lookups=0):
    steplog.note_cost(usd, model, _tokens(usage) if model else None)  # the current step's own cost (audit page)
    sc = _scope.get()
    if not sc or not sc[0]:
        return
    cid, stage = sc
    try:
        with _ledger_lock:
            led = _ledgers.get(cid)
            if led is None:  # first call, or a claim re-traced later: carry on from what's saved
                saved = ((db.get_check(cid) or {}).get("data") or {}).get("cost") or {}
                led = {"version": config.VERSION, "usd": saved.get("usd", 0.0), "stages": saved.get("stages", {})}
                _ledgers[cid] = led
            st = led["stages"].setdefault(stage, {"usd": 0.0, "calls": 0})
            st["usd"] = round(st["usd"] + usd, 6)
            led["usd"] = round(led["usd"] + usd, 6)
            if model:
                inp, out, cw, cr = _tokens(usage)
                st["calls"] += 1
                st["model"] = model
                for k, v in (("input", inp), ("output", out), ("cache_write", cw), ("cache_read", cr)):
                    st[k] = st.get(k, 0) + v
            if lookups:
                st["lookups"] = st.get("lookups", 0) + lookups
            snap = json.loads(json.dumps(led))
        db.merge_check_data(cid, cost=snap)
    except Exception as e:  # never let bookkeeping break a check
        print("[budget] ledger failed:", e)


def finish(check_id):
    """Drop the in-memory ledger once a check (or a re-trace) is over. The saved copy stays."""
    with _ledger_lock:
        _ledgers.pop(check_id, None)
        _caps.pop(check_id, None)


# ---------- a cap per check (SOP v0.7) ----------
# A 0.7 check stops its paid calls once it has spent its cap, so one runaway check can't eat a test batch.
_caps = {}


def set_cap(check_id, usd):
    if usd and usd > 0:
        _caps[check_id] = float(usd)


def spent(check_id):
    """What this check has cost so far (in-memory ledger, else the saved copy)."""
    with _ledger_lock:
        led = _ledgers.get(check_id)
        if led is not None:
            return led["usd"]
    return ((((db.get_check(check_id) or {}).get("data") or {}).get("cost") or {}).get("usd") or 0.0)


def near_cap(check_id, share=0.85):
    """True when a capped check has used most of its cap (agents are told to wrap up)."""
    cap = _caps.get(check_id)
    return bool(cap) and spent(check_id) >= cap * share


# ---------- cancelling a check ----------
# The person can stop a check. Every paid call (and every step) checks this, so it stops at the next one.
_cancelled = set()
CANCELLED = "Cancelled."


def cancel(check_id):
    _cancelled.add(check_id)


def cancelled(check_id):
    return check_id in _cancelled


def stop_if_cancelled(check_id):
    if check_id in _cancelled:
        raise BudgetError(CANCELLED)


def _ensure_cap():
    sc = _scope.get()
    if sc and sc[0]:
        stop_if_cancelled(sc[0])
    cap = _caps.get(sc[0]) if sc and sc[0] else None
    if cap and spent(sc[0]) >= cap:
        raise BudgetError(f"This check reached its ${cap:.2f} cost cap, so it stopped early. "
                          "Raise " + ("FACTCHECK_QUICK_CAP_USD" if getattr(config._lane, "quick", False) else "FACTCHECK_CHECK_CAP_USD")
                          + " in Railway to allow more.")


def charge_claude(model, usage):
    usd = claude_cost(model, usage)
    record(usd=usd)
    _note(usd, model=model, usage=usage)
    return usd


def groq_cost(seconds):
    return max(10, seconds or 60) / 3600 * 0.04


def ensure_ai():
    _ensure_cap()  # applies even with BUDGET_OFF, so tests exercise it
    if _off():
        return
    m = db.usage_get(_month())
    if m["usd"] >= config.MONTHLY_BUDGET_USD:
        raise BudgetError(f"This month's fact-check budget (${config.MONTHLY_BUDGET_USD:.2f}) is used up. "
                          "Raise FACTCHECK_MONTHLY_BUDGET_USD in Railway to keep going.")


def ensure_lookup():
    if _off():
        return
    m = db.usage_get(_month())
    if m["lookups"] >= config.MONTHLY_LOOKUP_LIMIT:
        raise BudgetError(f"This month's post-lookup limit ({config.MONTHLY_LOOKUP_LIMIT}) is used up. "
                          "Raise FACTCHECK_MONTHLY_LOOKUP_LIMIT in Railway.")


def take_check():
    """Counts one fact-check toward today's limit, refusing when it's reached."""
    if _off():
        return
    d = db.usage_get(_day())
    if d["checks"] >= config.DAILY_CHECK_LIMIT:
        raise BudgetError(f"The daily limit of {config.DAILY_CHECK_LIMIT} fact-checks is reached. It resets at midnight UTC.")
    db.usage_add(_day(), checks=1)


def record(usd=0.0, lookups=0, note=False):
    try:
        if usd or lookups:
            db.usage_add(_month(), usd=usd, lookups=lookups)
    except Exception as e:  # never let bookkeeping break a check
        print("[budget] record failed:", e)
    if note:  # also add to the current check's ledger (Groq, ScrapeCreators)
        _note(usd + lookups * SC_USD_PER_CALL, lookups=lookups)


def summary():
    m, d = db.usage_get(_month()), db.usage_get(_day())
    return {
        "month": {"usd": round(m["usd"], 3), "lookups": m["lookups"]},
        "today": {"checks": d["checks"]},
        "limits": {"usd": config.MONTHLY_BUDGET_USD, "lookups": config.MONTHLY_LOOKUP_LIMIT, "checks_per_day": config.DAILY_CHECK_LIMIT},
    }
