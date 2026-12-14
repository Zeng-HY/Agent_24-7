import json
import pytest

import app_paths
import chats


def block(kind, body="历史资料"):
    return f"[遥应·{kind} v1]\n{body}\n[/遥应·{kind} v1]"


@pytest.mark.parametrize("kinds", [["挂靠清单"], ["引用", "交回结论"]])
def test_leading_blocks(kinds):
    msg = " \n" + "\n\n".join(block(k) for k in kinds) + "\n\n正文"
    assert chats.split_teleply_blocks(msg) == ("正文", [
        {"kind": k, "version": 1, "body": "历史资料"} for k in kinds])


@pytest.mark.parametrize("msg", ["  [遥应·引用 v1]\n未闭合", "正文\n" + block("引用"), block("别的")])
def test_keep_original(msg):
    assert chats.split_teleply_blocks(msg) == (msg, [])


@pytest.mark.parametrize("hook", [True, False])
def test_claude_user_identity_and_delivery(hook, tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)
    words = block("引用") + "\n正文"
    rec = ({"type": "attachment", "uuid": "attachment-id", "attachment": {
        "type": "hook_additional_context", "content": [chats._TELEPLY_STEER_PREFIX + words]}}
        if hook else {"type": "user", "uuid": "user-id", "message": {"content": words}})
    raw = json.dumps(rec).encode() + b"\n"
    path = tmp_path / "sample.jsonl"
    path.write_bytes(raw)
    rows, _ = chats.parse_claude([raw])
    assert rows[0]["source_id"] == rec["uuid"]
    assert rows[0]["text"] == "正文"
    assert rows[0]["teleply_context"] == [{"kind": "引用", "version": 1, "body": "历史资料"}]
    assert chats.claude_delivery_match(path, 0, words) == {"stage": "received", "uuid": rec["uuid"]}
    assert chats.claude_delivery_match(path, 0, "missing") == {
        "stage": chats.claude_delivery_stage(path, 0, "missing"), "uuid": ""}



def test_codex_user_message():
    rec = {"type": "event_msg", "payload": {"type": "user_message", "message": block("引用") + "\n正文"}}
    rows, _ = chats.parse_codex([json.dumps(rec).encode()])
    assert rows[0]["text"] == "正文"
    assert rows[0]["teleply_context"][0]["kind"] == "引用"


def test_deepseek_user_message():
    import deepseek_stream
    message = {"source": {"kind": "user"}, "content": [{"type": "text", "text": block("引用") + "\n正文"}]}
    row, = deepseek_stream.public_messages([{"event": {"type": "user/message", "data": {"message": message}}}])
    assert row["text"] == "正文"
    assert row["teleply_context"][0]["kind"] == "引用"


@pytest.mark.parametrize("kind", ["hook", "user", "queue"])
def test_claude_delivery_with_leading_block(kind, tmp_path, monkeypatch):
    # The page checks the words it sent; the record has Teleply's manifest in front of them.
    monkeypatch.setattr(app_paths, "DATA", tmp_path)
    sent = block("挂靠清单") + "\n\n正文"
    rec = {"hook": {"type": "attachment", "uuid": "a-1", "attachment": {
               "type": "hook_additional_context", "content": [chats._TELEPLY_STEER_PREFIX + sent]}},
           "user": {"type": "user", "uuid": "u-1", "message": {"content": sent}},
           "queue": {"type": "queue-operation", "operation": "enqueue", "uuid": "q-1", "content": sent}}[kind]
    path = tmp_path / "sample.jsonl"
    path.write_bytes(json.dumps(rec).encode() + b"\n")
    stage = "queued" if kind == "queue" else "received"
    assert chats.claude_delivery_match(path, 0, "正文") == {"stage": stage, "uuid": rec["uuid"]}
    assert chats.claude_delivery_match(path, 0, sent) == {"stage": stage, "uuid": rec["uuid"]}
    assert chats.claude_delivery_match(path, 0, "别的话")["stage"] == "unknown"
