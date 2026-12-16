"""Step replay: re-run one saved model step with one change, saved beside the original.
No network, no API key.

Run: python3 tests/test_replay.py
"""
import os, sys, tempfile, time
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)
TMP = tempfile.mkdtemp(prefix="fc-replay-")
os.environ.update(DATA_DIR=TMP, FACTCHECK_PASSWORD="test-password-123", BUDGET_OFF="1", ANTHROPIC_API_KEY="test")

from backend.factcheck import db, llm, replay, research, steplog

db.init()
calls = []


def fake_structured(model, system, content, tool, schema, max_tokens=4000, effort=None):
    calls.append({"model": model, "system": system, "text": content[-1]["text"], "tool": tool})
    return {"parts": [{"id": "p1", "result": "documented", "line": "new line"}]}


llm.structured = fake_structured

# An original settle step, as a real check records it.
cid = db.create_check("https://example.com/v", "https://example.com/v", "tiktok") if hasattr(db, "create_check") else "chk1"
system = research.SETTLE_SYSTEM.replace("{limit}", "14")
with steplog.step(cid, "settle", claim_id="c1", settings={"model": "claude-sonnet-5-5", "max_tokens": 12000, "line_words": 14,
                                                          "prompt": steplog.save_prompt("judge 0.7", system)},
                  inp={"text": "PART p1: Is the study real?\nSettle each part."}) as st:
    st.out({"model_answer": {"parts": [{"id": "p1", "result": "unsettled", "line": "old line"}]}})

# 1 · Saved prompt, another model, a word swapped in the input
replay.start("judge-opus", "settle", [cid], {"model": "claude-opus-5-5", "input_edits": [["Is the study real?", "Does the study exist?"]]})
for _ in range(50):
    if replay._jobs["judge-opus"].get("ended_at"):
        break
    time.sleep(0.05)
r = replay.results("judge-opus")
assert r["job"]["done"] == 1 and not r["job"]["failed"], r["job"]
row = r["results"][0]
assert row["old"]["output"]["model_answer"]["parts"][0]["line"] == "old line"
assert row["new"]["output"]["model_answer"]["parts"][0]["line"] == "new line"
assert row["new"]["model"] == "claude-opus-5-5" and row["old"]["model"] == "claude-sonnet-5-5"
assert calls[-1]["system"] == system and "Does the study exist?" in calls[-1]["text"] and calls[-1]["tool"] == "record_settled_parts"

# 2 · The original check's records are untouched; the replay sits in its own run
assert [s["name"] for s in db.steps_for(cid, run="main")] == ["settle"]
assert len(db.steps_by_run("replay:judge-opus")) == 1

# 3 · A prompt edit that doesn't match is refused, not silently ignored
try:
    replay.replay_one(cid, replay._original(cid, "settle")[0], {"edits": [["no such words", "x"]]}, "bad")
    raise SystemExit("expected a refusal")
except ValueError as e:
    assert "Not found" in str(e)

# 4 · A label can't be reused, and an unknown step is refused
for args in (("judge-opus", "settle"), ("other", "trace")):
    try:
        replay.start(args[0], args[1], [cid], {})
        raise SystemExit("expected a refusal")
    except ValueError:
        pass

# 5 · Labels list
assert any(l["label"] == "judge-opus" for l in db.replay_labels())
print("replay: all checks passed")
