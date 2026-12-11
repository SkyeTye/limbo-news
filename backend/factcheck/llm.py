"""Claude calls for the fact-checker: one-shot structured calls and a tool-using
agent loop with budgets, prompt caching and cost tracking."""
import copy
import json
import time

import anthropic

from . import budget, config

_client = None


def client():
    global _client
    if _client is None:
        _client = anthropic.Anthropic(api_key=config.anthropic_key(), max_retries=2)
    return _client


def create(**kwargs):
    """messages.create with backoff on overload/rate limits, plus cost recording."""
    budget.ensure_ai()
    last = None
    for attempt in range(5):
        try:
            resp = client().messages.create(**kwargs)
            budget.charge_claude(resp.model or kwargs.get("model"), resp.usage)
            return resp
        except anthropic.APIStatusError as e:
            last = e
            if e.status_code in (429, 500, 502, 503, 529) and attempt < 4:
                time.sleep(8 * (2 ** attempt))
                continue
            raise
        except anthropic.APIConnectionError as e:
            last = e
            if attempt < 4:
                time.sleep(5 * (attempt + 1))
                continue
            raise
    raise last


def _effort(effort):
    """Effort (low, medium, high) for models that take it. Sent as extra_body so any SDK version passes it through."""
    return {"extra_body": {"output_config": {"effort": effort}}} if effort else {}


def coerce(value, schema):
    """Models sometimes send a nested list or object as a JSON string, or a list item as a bare string.
    Make the answer match the schema's shape, so the steps can call .get() on what they expect to be objects."""
    t = (schema or {}).get("type")
    if t in ("object", "array") and isinstance(value, str):
        try:
            value = json.loads(value)
        except (ValueError, TypeError):
            return {} if t == "object" else ([] if not value.strip() else [value])
    if t == "object":
        if not isinstance(value, dict):
            return {}
        props = schema.get("properties") or {}
        return {k: coerce(v, props[k]) if k in props else v for k, v in value.items()}
    if t == "array":
        if not isinstance(value, list):
            value = [value] if value not in (None, "") else []
        items = schema.get("items") or {}
        out = [coerce(v, items) for v in value]
        if items.get("type") == "object":  # an item that can't be read as an object is dropped, not passed on
            out = [v for v in out if v]
        return out
    if t == "string" and value is not None and not isinstance(value, str):
        return value if isinstance(value, (dict, list)) else str(value)
    return value


def structured(model, system, content, tool_name, schema, max_tokens=4000, effort=None):
    """Have Claude answer by calling one tool; return that tool's input.
    Newer models reject a forced tool_choice, so the tool is offered with
    tool_choice auto and Claude is told (and if needed, reminded) to call it."""
    tools = [{"name": tool_name, "description": "Record your answer. You must call this exactly once.", "input_schema": schema}]
    sys_text = system + f"\n\nAnswer only by calling the {tool_name} tool."
    messages = [{"role": "user", "content": content}]
    for attempt in range(3):
        resp = create(model=model, max_tokens=max_tokens, system=sys_text, tools=tools,
                      tool_choice={"type": "auto"}, messages=messages, **_effort(effort))
        for b in resp.content:
            if b.type == "tool_use" and b.name == tool_name:
                return coerce(b.input, schema)
        messages = messages + [
            {"role": "assistant", "content": [b.model_dump(exclude_none=True) for b in resp.content] or [{"type": "text", "text": "(no answer)"}]},
            {"role": "user", "content": [{"type": "text", "text": f"Call the {tool_name} tool now with your answer."}]},
        ]
    raise RuntimeError("Claude did not return a structured answer")


def _mark_cache(messages):
    """Keep exactly one rolling cache breakpoint: the last block of the last message."""
    for m in messages:
        if isinstance(m["content"], list):
            for b in m["content"]:
                if isinstance(b, dict):
                    b.pop("cache_control", None)
    last = messages[-1]
    if isinstance(last["content"], list) and last["content"]:
        blk = last["content"][-1]
        if isinstance(blk, dict):
            blk["cache_control"] = {"type": "ephemeral"}


def run_agent(model, system, user_prompt, tools, handle_tool, finish_tool, max_turns=30, nudge_at=6, max_tokens=6000, on_turn=None,
              on_response=None, effort=None, wrap_up=None):
    """Generic loop. handle_tool(name, input) -> (result_text, finished_payload_or_None).
    Stops when the finish tool is accepted, or after max_turns (returns None).
    on_response(turn, resp), if given, sees each model reply (for the step log); it can never stop the loop.
    wrap_up(), if given, returns a note to add after the tool results (e.g. the cost cap is near), or None."""
    messages = [{"role": "user", "content": [{"type": "text", "text": user_prompt}]}]
    sys_blocks = [{"type": "text", "text": system, "cache_control": {"type": "ephemeral"}}]
    for turn in range(max_turns):
        _mark_cache(messages)
        resp = create(model=model, max_tokens=max_tokens, system=sys_blocks, tools=tools, messages=messages, **_effort(effort))
        if on_turn:
            on_turn(turn)
        if on_response:
            try:
                on_response(turn, resp)
            except Exception as e:  # logging must never break a trace
                print("[llm] on_response failed:", e)
        assistant = [b.model_dump(exclude_none=True) for b in resp.content]
        messages.append({"role": "assistant", "content": assistant})
        results, finished = [], None
        for b in resp.content:
            if b.type != "tool_use":
                continue
            try:
                text, payload = handle_tool(b.name, b.input or {})
            except Exception as e:  # a tool bug should not kill the trace
                text, payload = f"ERROR: {e}", None
            results.append({"type": "tool_result", "tool_use_id": b.id, "content": str(text)})
            if payload is not None:
                finished = payload
        if finished is not None:
            return finished
        if not results:
            # The model stopped talking without finishing. Ask it to finish.
            messages.append({"role": "user", "content": [{"type": "text", "text": f"Call {finish_tool} now with what you have."}]})
            continue
        left = max_turns - turn - 1
        note = None
        if wrap_up:
            try:
                note = wrap_up()
            except Exception as e:
                print("[llm] wrap_up failed:", e)
        if note:
            results.append({"type": "text", "text": note})
        elif left <= nudge_at:
            results.append({"type": "text", "text": f"About {left} turns left. Record any hop you have verified, then call {finish_tool}."})
        messages.append({"role": "user", "content": results})
    return None


def images_content(frames, label_fn):
    """frames: [{'t': seconds, 'jpeg': bytes}] -> Claude image blocks, each preceded by its timestamp."""
    import base64
    out = []
    for f in frames:
        out.append({"type": "text", "text": f"Frame at {label_fn(f['t'])}"})
        out.append({"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": base64.b64encode(f["jpeg"]).decode()}})
    return out
