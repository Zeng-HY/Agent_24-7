"""Use a fake stdio peer and loopback page to exercise native commands without any AI calls."""

import json
import threading
import uuid

import pytest
from playwright.sync_api import expect

import chats
import codex_control
import codex_session as cs
from agents import registry
from codex_apptools import AppToolsBridge, AppToolsError
from archives import CodexServer, CodexRefused
from test_wave101_catalog import harness, edge

MODELS = [
    dict(id="astra", name="Astra", efforts=["high", "persistent"], default_effort="high"),
    dict(id="older", name="Older", efforts=["medium"], default_effort="medium"),
]


@pytest.fixture
def bridge(tmp_path, monkeypatch):
    tid = "test-conversation"
    path = tmp_path / "rollout.jsonl"
    path.write_text(json.dumps(dict(type="turn_context", payload=dict(model="astra", effort="high"))) + "\n")
    monkeypatch.setattr(cs, "available", lambda: True)
    monkeypatch.setattr(chats, "find", lambda *_: dict(id=tid, app="codex", path=str(path)))
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))
    monkeypatch.setattr(CodexServer, "__init__", lambda self: None)
    monkeypatch.setattr(CodexServer, "close", lambda self: None)

    class Server:
        status = "idle"
        calls = []

        def read_thread(self, *a, **kw):
            return dict(thread=dict(id=tid, status={"type": self.status}))

    peer = Server()

    def call(self, method, params, timeout=30):
        peer.calls.append((method, params))
        assert params["threadId"] == tid
        if method == "thread/resume":
            return dict(thread=dict(id=tid, status=dict(type=peer.status)))
        if method == "turn/interrupt":
            assert params["turnId"] == "actual"
            return {}
        if method == "thread/goal/set":
            return {}
        if method == "thread/goal/get":
            return dict(goal={"objective": "测试目标"})
        if method == "turn/steer":
            return {}
        assert method in ("turn/start", "thread/compact/start")
        self._notify("turn/started", dict(threadId=tid, turn=dict(id="actual")))
        if method == "turn/start":
            self._notify("item/started", dict(threadId=tid, item=dict(id="msg1", type="userMessage")))
            return dict(turn=dict(id="actual"))
        return {}

    monkeypatch.setattr(cs.Session, "call", call)
    legacy = codex_control.Bridge()
    legacy.data_root = tmp_path / "attachments"
    b = AppToolsBridge(
        legacy,
        client=peer,
        data_dir=tmp_path / "data",
        enable_background_drain=False,
        enable_background_watch=False,
    )
    yield b, tid, peer
    x = b.native.current(tid)
    if x:
        x.terminal.set()
        x.released.wait(2)
    b.close()


def body(tid, text, **kw):
    return dict(id=tid, text=text, request_id=uuid.uuid4().hex, intent="auto", **kw)


def test_compact_native_ack_not_completion_or_message(bridge):
    b, tid, peer = bridge
    request = body(tid, "/compact")
    assert b.send_planned(request)["intent"] == "command"
    assert b.send_planned(request)["accepted"]
    assert [x[0] for x in peer.calls] == ["thread/resume", "thread/compact/start"]
    assert b.status(tid)["compacting"]
    assert b.receipt(tid, request["request_id"])["state"] == "accepted"
    session = b.native.current(tid)
    with pytest.raises(CodexRefused):
        b.stop_turn(dict(id=tid, turn_id="wrong"))
    assert not b.stop_turn(dict(id=tid, turn_id="actual"))["ended"]
    assert b.status(tid)["running"]
    session._notify("turn/completed", dict(threadId=tid, turn=dict(id="other", status="completed")))
    assert not session.terminal.is_set()
    session._notify("turn/completed", dict(threadId=tid, turn=dict(id="actual", status="interrupted")))
    assert session.released.wait(2)
    assert session.completed == "interrupted"


@pytest.mark.parametrize(
    "cmd,settings,mode,effort",
    [
        ("/plan ", "astra", "plan", "high"),
        ("/persistent ", "astra", "default", "persistent"),
        ("/goal ", "astra", "default", "persistent"),
        ("/goal ", "older", "default", "medium"),
        ("", "astra", "default", "high"),
    ],
)
def test_native_dispatch_and_commands(bridge, cmd, settings, mode, effort):
    b, tid, peer = bridge
    req = body(
        tid,
        cmd + "示例",
        settings=dict(model=settings, managed=True, effort="high" if settings == "astra" else "medium"),
    )
    r = b.send_planned(req)
    assert r["accepted"] and r["evidence"]["message_id"] == "msg1"
    method, p = peer.calls[-1]
    assert method == "turn/start"
    assert p["collaborationMode"]["mode"] == mode
    assert p["effort"] == effort and p["input"][0]["text"] == "示例"
    if settings == "older":
        assert peer.calls[1][0] == "thread/goal/set"
    assert b.native.state(tid)["active_turn_id"] == "actual"
    b.send_planned(body(tid, "补充", expected_turn="actual"))
    assert peer.calls[-1][0] == "turn/steer"


def test_unavailable_and_busy_never_fall_back_to_literal_prompt(bridge):
    b, tid, peer = bridge
    for req in [
        body(tid, "/compact words"),
        body(tid, "/compact", references=[{"kind": "chat"}]),
        body(tid, "/persistent t", settings=dict(model="older", effort="medium")),
        body(tid, "/compact", attachments=["foo"]),
    ]:
        with pytest.raises(AppToolsError) as exc:
            b.send_planned(req)
        assert exc.value.not_submitted
    peer.status = "active"
    with pytest.raises(AppToolsError) as exc:
        b.send_planned(body(tid, "/compact"))
    assert exc.value.code == "thread_busy"
    assert peer.calls == []


def test_goal_status_and_menu(bridge, monkeypatch):
    import codex_apptools

    monkeypatch.setattr(codex_apptools, "current_route", lambda: "apptools")
    b, tid, peer = bridge
    assert [v["name"] for v in registry.get("codex").commands(tid)] == [
        "compact",
        "plan",
        "goal",
        "persistent",
    ]
    assert "测试目标" in b.send_planned(body(tid, "/goal status",settings=dict(model="older",effort="medium")))["text"]
    assert peer.calls[-1][0] == "thread/goal/get"


def test_native_modes_and_bare_commands_are_draft_actions(harness):
    page = harness.page
    settings = {"model": "astra", "effort": "high", "mode": "default"}
    snapshot = dict(
        available=True,
        route="apptools",
        running=False,
        status="idle",
        settings=settings,
        catalog=dict(models=MODELS),
        questions=[],
        capabilities_now={"settings": ["model", "mode", "effort"]},
    )
    page.route("**/state?**", lambda r: r.fulfill(json=snapshot))
    sends = []

    def send(route):
        sends.append(route.request.post_data_json)
        route.fulfill(
            json=dict(ok=True, accepted=True, intent="command", command="/compact", text="已开始压缩")
        )

    page.route("**/agents/codex/send", send)
    harness.open_chat("codex", "cx-1")
    page.locator("#modeChoice").click(timeout=8000)
    expect(page.locator("#modeRows button")).to_have_count(4)
    page.locator("#modeRows button").filter(has_text="后台执行").click()
    expect(page.locator("#modeChoice")).to_have_text("后台执行")
    field = page.locator("#cvText")
    for cmd, label in [("/plan ", "计划模式"), ("/goal ", "持续模式"), ("/persistent ", "持续模式")]:
        field.fill(cmd)
        field.press("Enter")
        expect(field).to_have_value("")
        expect(page.locator("#modeChoice")).to_have_text(label)
    assert not sends
    field.fill("/compact ")
    field.press("Enter")
    expect(field).to_have_value("")
    page.wait_for_function("!sending && !pendingSends.has(chatKey(cur))", timeout=5000)
    assert len(sends) == 1 and sends[0]["text"] == "/compact"
    assert not page.evaluate(
        "JSON.parse(localStorage.getItem('lbr_outbox_v1')||'[]').some(x=>x.text==='/compact')"
    )
    assert not harness.errors
