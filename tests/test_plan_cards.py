import json

import pytest

import app_paths
import chats
import deepseek_stream
from agents import antigravity


@pytest.fixture(autouse=True)
def isolated_data(monkeypatch, tmp_path):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)


def plan_call():
    return {"name": "update_steps", "args": {"steps": [
        {"title": "第一步", "status": "done"}, {"title": "第二步", "status": "in_progress"},
        {"title": "第三步", "status": "pending"}]}}


@pytest.mark.parametrize("cut,has_full", [(False, False), (True, True), (True, False)])
def test_antigravity_steps(cut, has_full, tmp_path, monkeypatch):
    rec = {"type": "PLANNER_RESPONSE", "step_index": 3, "tool_calls": [plan_call()]}
    full = tmp_path / "transcript_full.jsonl"
    monkeypatch.setattr(antigravity, "_full_path", lambda _: full)
    if has_full:
        full.write_text(json.dumps(rec) + "\n", encoding="utf8")
    if cut:
        rec.update(truncated_fields=["tool_calls"], tool_calls=[{"name": "update_steps", "args": "..."}])
    card, = antigravity._records_one(rec)
    antigravity._fill_cut([card], "sample")
    assert card["role"] == "plan"
    if cut and not has_full:
        assert card["text"] == "清单（内容被截断）"
        assert card["items"] == []
    else:
        assert card["text"] == "计划 1/3：第二步"
        assert [i["status"] for i in card["items"]] == ["completed", "in_progress", "pending"]


@pytest.mark.parametrize("status,extra,valid", [("pending", {}, True), ("blocked", {}, False),
                                               ("completed", {"other": True}, False)])
def test_codex_steps(status, extra, valid, tmp_path):
    args = {"explanation": "private", "plan": [{"step": "private step", "status": status}], **extra}
    payload = {"type": "function_call", "name": "functions.update_plan", "arguments": json.dumps(args)}
    rows, _ = chats.parse_codex([json.dumps({"type": "response_item", "payload": payload}).encode()])
    assert rows[0]["role"] == ("plan" if valid else "tool")
    path = tmp_path / "plan-adapters.json"
    assert path.exists() == valid
    if valid:
        raw = path.read_text(encoding="utf8")
        assert "private" not in raw
        entry = json.loads(raw)["codex"]
        assert entry["fields"] == ["explanation", "plan[].status", "plan[].step"]
        assert entry["matched"] and isinstance(entry["first_seen"], int)


@pytest.mark.parametrize("status,valid", [("doing", True), ("wip", False)])
def test_deepseek_call_and_result(status, valid, tmp_path):
    args = {"todos": [{"content": "private", "status": status}]}
    events = [{"type": "tool/call", "data": {"callId": "x", "name": "todo_write", "arguments": args}},
              {"type": "tool/result", "data": {"callId": "x"}}]
    row, = deepseek_stream.public_messages([{"event": e} for e in events])
    assert row["role"] == ("plan" if valid else "tool")
    if valid:
        assert row["items"] == [{"text": "private", "status": "in_progress"}]
        entry = json.loads((tmp_path / "plan-adapters.json").read_text())["deepseek"]
        assert entry["fields"] == ["todos[].content", "todos[].status"]


def test_claude_plan_unchanged():
    rows = [{"content": "a", "status": "completed"}, {"content": "b", "status": "pending"}]
    assert chats._claude_plan({"name": "TodoWrite", "input": {"todos": rows}}) == {
        "role": "plan", "items": [{"text": "a", "status": "completed"}, {"text": "b", "status": "pending"}],
        "text": "计划 1/2：a；b"}



@pytest.mark.parametrize("status,intent,expected,mode,reason,caption", [
    ("running", "auto", None, "next_invocation", "no_steer_support", "Antigravity 运行中不能插话，它下一步会读到这条"),
    ("running", "after_turn", None, "next_invocation", "no_steer_support", "Antigravity 运行中不能插话，它下一步会读到这条"),
    ("idle", "auto", None, "send", "", ""),
    ("idle", "send", "previous", "send", "turn_ended", "这一轮已结束，已作为新消息发送"),
    ("idle", "queue", None, "send", "after_turn_idle", ""),
])
def test_antigravity_modes_and_receipts(monkeypatch, status, intent, expected, mode, reason, caption):
    agent = antigravity.AGENT()
    monkeypatch.setattr(agent, "_find", lambda *a, **kw: {"status": status, "id": "sample"})
    monkeypatch.setattr(antigravity, "_waiting_cards", lambda _: [])
    monkeypatch.setattr(antigravity, "_hub", lambda _: True)
    monkeypatch.setattr(antigravity, "_records", lambda _: [])
    sent = []
    monkeypatch.setattr(antigravity, "_send_user_message", lambda *a, **kw: sent.append(kw["strategy"]))
    body = {"intent": intent, "request_id": "attempt", "draft_id": "draft", "id": "sample", "text": "正文"}
    if expected:
        body["expected_turn"] = expected
    assert agent.state("sample")["modes_now"]["enter"] == mode
    first = agent.send(body)
    assert (first["delivered_as"], first["reason_code"], first["text"], first["draft_id"]) == (mode, reason, caption, "draft")
    assert agent.send(body) == first
    assert sent == ["next_invocation" if status == "running" else "direct"]
