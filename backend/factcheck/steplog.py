"""Step records, for testing and the audit page (SOP v0.7, "Built for testing").

Every step of a check writes one record: its settings (model, prompt version,
budgets), what went in, what came out, each rule with pass or fail, tokens,
cost and time. Tool calls made during a step (searches, reads, passages tried)
are logged in the audit table with the step's id, so the audit page can show
them under their step.

Recording never changes what a check does, and a failure to record never
breaks a check.
"""
import contextvars
import hashlib
import json
import time
from contextlib import contextmanager

from . import db

_current = contextvars.ContextVar("factcheck_step", default=None)


def prompt_version(text):
    """Short fingerprint of a prompt, so runs made with different prompts can be told apart."""
    return hashlib.sha1((text or "").encode("utf-8")).hexdigest()[:8]


class Step:
    def __init__(self, check_id, name, claim_id="", attempt=1, run="main", settings=None, inp=None):
        self.check_id, self.name, self.claim_id, self.attempt, self.run = check_id, name, claim_id or "", attempt, run
        self.settings = dict(settings or {})
        self.input = inp
        self.output = None
        self.rules = []
        self.cost = {"usd": 0.0, "calls": 0, "input": 0, "output": 0, "cache_write": 0, "cache_read": 0, "models": []}
        self.error = ""
        self.t0 = time.time()
        self.id = None
        try:
            self.id = db.step_start(check_id, name, claim_id=self.claim_id, attempt=attempt, run=run,
                                    settings=self.settings, inp=inp)
        except Exception as e:  # never let bookkeeping break a check
            print("[steplog] start failed:", e)

    def rule(self, rule_id, ok, detail="", by=None, audit_id=None):
        """ok: True (pass), False (fail) or None (not applicable). by: see RULES below."""
        entry = {"id": rule_id, "ok": ok, "detail": (detail or "")[:400], "by": by or RULES.get(rule_id, {}).get("by", "code")}
        if audit_id:
            entry["audit_id"] = audit_id
        self.rules.append(entry)
        return entry

    def out(self, value):
        self.output = value

    def add_cost(self, usd, model="", tokens=None):
        c = self.cost
        c["usd"] = round(c["usd"] + (usd or 0), 6)
        if model:
            c["calls"] += 1
            if model not in c["models"]:
                c["models"].append(model)
        if tokens:
            for k, v in zip(("input", "output", "cache_write", "cache_read"), tokens):
                c[k] += v or 0

    def finish(self, status):
        if self.id is None:
            return
        try:
            db.step_finish(self.id, status=status, output=self.output, rules=self.rules, cost=self.cost,
                           error=self.error, ms=int((time.time() - self.t0) * 1000), settings=self.settings)
        except Exception as e:
            print("[steplog] finish failed:", e)


@contextmanager
def step(check_id, name, claim_id="", attempt=1, run="main", settings=None, inp=None):
    s = Step(check_id, name, claim_id=claim_id, attempt=attempt, run=run, settings=settings, inp=inp)
    tok = _current.set(s)
    status = "done"
    try:
        yield s
    except Exception as e:
        status = "failed"
        s.error = (getattr(e, "public", None) or str(e))[:500]
        raise
    finally:
        _current.reset(tok)
        s.finish(status)


def current():
    return _current.get()


def current_id():
    s = _current.get()
    return s.id if s else None


def note_cost(usd, model="", tokens=None):
    """Called by budget for every paid call, so each step knows its own cost."""
    s = _current.get()
    if s:
        try:
            s.add_cost(usd, model, tokens)
        except Exception as e:
            print("[steplog] cost failed:", e)


def save_prompt(name, text):
    """Keep a copy of a prompt under its version, so the audit page can show the exact rules a step ran on."""
    v = prompt_version(text)
    try:
        db.save_prompt(v, name, text)
    except Exception as e:
        print("[steplog] prompt failed:", e)
    return v


# ---------- the rules, in plain words (shown on the audit page) ----------
# by: "code" = enforced by code (the step is refused or redone), "model" = the model's own call,
#     "measured" = checked afterwards for testing, not enforced.
RULES = {}


def define(rules):
    """rules: {rule_id: (text, by)}"""
    for rid, (text, by) in rules.items():
        RULES[rid] = {"text": text, "by": by}


def jsonable(value, limit=200_000):
    """A JSON string of value, cut to limit characters (big texts stay readable, not unbounded)."""
    try:
        text = json.dumps(value, ensure_ascii=False, default=str)
    except Exception:
        text = json.dumps(str(value))
    if len(text) > limit:
        text = json.dumps({"truncated": True, "chars": len(text), "head": text[:limit]}, ensure_ascii=False)
    return text
