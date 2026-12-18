from __future__ import annotations

import io
import json
import re
import subprocess
import threading
import uuid
from pathlib import Path
from types import SimpleNamespace

import pytest

import chats
import codex_apptools
import codex_control
import codex_hooks
import codex_session as cs
import composer_commands
import deepseek_control
import relay_agent
import relay_gateway
import relay_service
import relay_transport
import remote
from agents import registry
from agents.antigravity import AntigravityAgent
from agents.codex import CodexAgent
from archives import CodexRefused, CodexServer
from codex_apptools import AppToolsBridge, AppToolsError

ROOT = Path(__file__).resolve().parents[1]
ANDROID_DIR = ROOT / "apps/android/app/src/main/java/com/pocketagentdesk/teleply"
IOS_MODEL_DIR = ROOT / "apps/ios/TeleplyCore/Sources/TeleplyModel"
IOS_STATE_DIR = ROOT / "apps/ios/TeleplyCore/Sources/TeleplyState"
IOS_APP_DIR = ROOT / "apps/ios/Teleply"

MODELS = [
    dict(id="astra", name="Astra", efforts=["high", "persistent"], default_effort="high", service_tiers=[], images=True),
    dict(id="older", name="Older", efforts=["medium"], default_effort="medium", service_tiers=[], images=True),
    dict(
        id="no-default-high",
        name="NoDefaultHigh",
        efforts=["medium", "persistent"],
        default_effort=None,
        service_tiers=[],
        images=True,
    ),
]


def _req(tid: str, text: str, **extra) -> dict:
    return dict(id=tid, text=text, request_id=uuid.uuid4().hex, intent="auto", **extra)


@pytest.fixture
def codex_apptools_env(tmp_path, monkeypatch):
    """Offline synthetic Codex AppToolsBridge + fake CodexServer peer."""
    tid = "audit-codex-thread-1"
    rollout = tmp_path / "rollout.jsonl"
    rollout.write_text(
        json.dumps(dict(type="turn_context", payload=dict(model="astra", effort="high"))) + "\n",
        encoding="utf-8",
    )
    monkeypatch.setattr(cs, "available", lambda: True)
    monkeypatch.setattr(codex_apptools, "current_route", lambda **_: "apptools")
    monkeypatch.setattr(chats, "find", lambda *_: dict(id=tid, app="codex", path=str(rollout)))
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))
    monkeypatch.setattr(CodexServer, "__init__", lambda self: None)
    monkeypatch.setattr(CodexServer, "close", lambda self: None)

    class FakePeer:
        def __init__(self):
            self.status = "idle"
            self.calls: list[tuple[str, dict]] = []
            self.goal: dict | None = {"objective": "清理回归测试", "status": "active"}

        def read_thread(self, *args, **kwargs):
            return dict(thread=dict(id=tid, status={"type": self.status}))

    peer = FakePeer()

    def fake_call(self, method, params, timeout=30):
        peer.calls.append((method, params))
        if method == "thread/resume":
            return dict(thread=dict(id=tid, status=dict(type=peer.status)))
        if method == "thread/goal/get":
            return dict(goal=peer.goal)
        if method == "thread/goal/clear":
            peer.goal = None
            return {}
        if method == "thread/goal/set":
            peer.goal = {
                "objective": params.get("objective", (peer.goal or {}).get("objective", "")),
                "status": params.get("status", "active"),
            }
            return {}
        if method == "turn/interrupt":
            return {}
        if method == "turn/steer":
            return {}
        if method == "thread/compact/start":
            self._notify("turn/started", dict(threadId=tid, turn=dict(id="turn-compact-1")))
            return {}
        if method == "turn/start":
            self._notify("turn/started", dict(threadId=tid, turn=dict(id="turn-native-1")))
            self._notify("item/started", dict(threadId=tid, item=dict(id="msg-native-1", type="userMessage")))
            return dict(turn=dict(id="turn-native-1"))
        raise AssertionError(f"Unexpected RPC method: {method}")

    monkeypatch.setattr(cs.Session, "call", fake_call)
    legacy = codex_control.Bridge()
    legacy.data_root = tmp_path / "attachments"
    bridge = AppToolsBridge(
        legacy,
        client=peer,
        data_dir=tmp_path / "data",
        enable_background_drain=False,
        enable_background_watch=False,
    )
    yield bridge, tid, peer, rollout
    active = bridge.native.current(tid)
    if active:
        active.terminal.set()
        active.released.wait(2)
    bridge.close()


class _DummyHandler:
    """Minimal offline HTTP handler double for invoking agent/remote handlers directly."""

    def __init__(self, path: str = "/", headers: dict | None = None, server=None):
        self.path = path
        self.headers = headers or {"X-Teleply-Protocol": "2", "X-Teleply-Client": "audit/1"}
        self.server = server or SimpleNamespace(references=None, deepseek=None, codex=None, agents={})
        self.log = SimpleNamespace(write=lambda *_a, **_kw: None)
        self.responses: list[tuple[int, dict]] = []

    def _client_protocol(self):
        return 2

    def _query(self) -> dict[str, str]:
        from urllib.parse import parse_qs, urlsplit

        return {k: v[-1] for k, v in parse_qs(urlsplit(self.path).query).items()}

    def _json(self, payload: dict, status: int = 200) -> None:
        self.responses.append((status, payload))

    def _app_visible(self, _app: str) -> bool:
        return True


# ---------------------------------------------------------------------------
# 1. composer/commands, capabilities_now & mobile_actions contract
# ---------------------------------------------------------------------------


def test_codex_commands_matrix_by_route_and_availability(monkeypatch):
    agent = CodexAgent()
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))

    monkeypatch.setattr(codex_apptools, "current_route", lambda **_: "apptools")
    monkeypatch.setattr(cs, "available", lambda: True)
    items = agent.commands("t1")
    assert [it["name"] for it in items] == ["compact", "plan", "goal", "persistent"]
    for it in items:
        assert set(it.keys()) == {"name", "text", "title", "detail", "input", "scope"}
        assert not it["name"].startswith("/")
        assert it["text"] == "/" + it["name"]

    # Without any persistent-capable model in catalog, persistent command is omitted.
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=[MODELS[1]]))
    assert [it["name"] for it in agent.commands("t1")] == ["compact", "plan", "goal"]

    # Without codex app-server CLI available on apptools, no slash commands are advertised.
    monkeypatch.setattr(cs, "available", lambda: False)
    assert agent.commands("t1") == []

    # Legacy route still advertises compact only.
    monkeypatch.setattr(codex_apptools, "current_route", lambda: "legacy")
    assert [it["name"] for it in agent.commands("t1")] == ["compact"]

    # Route none advertises no commands.
    monkeypatch.setattr(codex_apptools, "current_route", lambda: "none")
    assert agent.commands("t1") == []


def test_composer_commands_endpoint_respects_subagent_slash_commands(monkeypatch):
    monkeypatch.setattr(codex_apptools, "current_route", lambda **_: "apptools")
    monkeypatch.setattr(cs, "available", lambda: True)
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))
    monkeypatch.setattr(chats, "find", lambda app, tid: {"id": tid, "app": app})
    monkeypatch.setattr("agents.codex._subagents", lambda: {"subagent-1"})

    handler = _DummyHandler(path="/api/composer/commands?app=codex&id=subagent-1")
    # Verify capabilities_now explicitly disables slash_commands on subagent
    assert registry.get("codex").can_now("slash_commands", handler.server, "subagent-1") is False

    # Invoke remote.Handler GET branch for /api/composer/commands
    handler._authorized = lambda: True
    remote.Handler._get(handler)
    assert handler.responses, "Expected JSON response from /api/composer/commands"
    status, payload = handler.responses[-1]
    assert status == 200
    assert payload["items"] == []


def test_codex_status_emits_mobile_actions_contract(codex_apptools_env):
    bridge, tid, _peer, _rollout = codex_apptools_env
    st = bridge.status(tid, fresh=True)
    ma = st.get("mobile_actions")
    assert isinstance(ma, dict)
    assert set(ma.keys()) >= {"commands", "managed", "goal_known", "goal"}
    assert set(ma["commands"]) >= {"compact", "plan", "goal", "persistent"}
    assert ma["managed"] is True
    assert isinstance(ma["goal_known"], bool)
    assert ma["goal"] is None or (
        isinstance(ma["goal"], dict) and ma["goal"].get("status") in ("active", "paused", "complete")
    )


def test_codex_capabilities_now_native_turn_send_modes_matches_queue(codex_apptools_env, monkeypatch):
    bridge, tid, _peer, _rollout = codex_apptools_env
    monkeypatch.setattr(codex_hooks, "read_trust_status", lambda: "disabled")
    bridge.send_planned(_req(tid, "/plan 设计方案"))
    assert bridge.native.current(tid) is not None

    legacy_wrapper = SimpleNamespace(_apptools_bridge=bridge)
    server = SimpleNamespace(codex=legacy_wrapper)
    agent = CodexAgent()
    caps_now = agent.capabilities_now(server, tid)["capabilities"]
    assert caps_now["queue"] is False
    assert "queue" not in caps_now["send_modes"]

    handler = _DummyHandler(server=server)
    attached = agent.attach_capabilities_now(handler, tid, bridge.status(tid, fresh=True))
    assert attached["modes_now"]["queue"] is False


# ---------------------------------------------------------------------------
# 2. Codex native commands, persistent/goal merge, plan card, legacy compat
# ---------------------------------------------------------------------------


def test_codex_standalone_commands_require_client_request_id_idle_and_no_extras(codex_apptools_env):
    bridge, tid, peer, _rollout = codex_apptools_env

    # Missing / invalid request_id is rejected; server never generates one for Codex.
    for bad_rid in ("", "short", "bad id with spaces"):
        with pytest.raises(AppToolsError) as exc:
            bridge.send_planned(dict(id=tid, text="/compact", request_id=bad_rid, intent="auto"))
        assert exc.value.not_submitted is True

    # Attachments, references, and extra text rejected on standalone commands.
    for bad_req in (
        _req(tid, "/compact extra"),
        _req(tid, "/compact", attachments=["att-1"]),
        _req(tid, "/compact", references=[{"kind": "chat", "id": "c2"}]),
        _req(tid, "/goal status", attachments=["att-1"]),
        _req(tid, "/goal pause", references=[{"kind": "file", "id": "f1"}]),
    ):
        with pytest.raises(AppToolsError) as exc:
            bridge.send_planned(bad_req)
        assert exc.value.not_submitted is True

    # Busy thread refuses standalone /compact and /goal status.
    peer.status = "active"
    for busy_cmd in ("/compact", "/goal status"):
        with pytest.raises(AppToolsError) as exc:
            bridge.send_planned(_req(tid, busy_cmd,settings=dict(model="older",effort="medium")))
        assert exc.value.code == "thread_busy"
        assert exc.value.not_submitted is True
    assert peer.calls == []

    # Idle /compact returns intent="command", /plan <task> returns intent="start".
    peer.status = "idle"
    res_compact = bridge.send_planned(_req(tid, "/compact"))
    assert res_compact["intent"] == "command"
    assert res_compact["command"] == "/compact"
    assert bridge.status(tid)["compacting"] is True
    session = bridge.native.current(tid)
    session._notify("turn/completed", dict(threadId=tid, turn=dict(id="turn-compact-1", status="completed")))
    assert session.released.wait(2)

    res_plan = bridge.send_planned(_req(tid, "/plan 整理测试计划"))
    assert res_plan["intent"] == "start"


def test_codex_goal_subcommands_blocked_on_persistent_model(codex_apptools_env):
    bridge, tid, peer, _rollout = codex_apptools_env
    # Default model in rollout is 'astra' which supports 'persistent'.
    for sub in ("/goal status", "/goal pause", "/goal resume", "/goal clear"):
        with pytest.raises(AppToolsError) as exc:
            bridge.send_planned(_req(tid, sub, settings=dict(model="astra", effort="high", mode="default")))
        assert exc.value.not_submitted is True
    assert not any(m.startswith("thread/goal/") for m, _ in peer.calls)


def test_codex_goal_pause_resume_clear_requires_existing_goal(codex_apptools_env):
    bridge, tid, peer, _rollout = codex_apptools_env
    peer.goal = None
    for sub in ("/goal pause", "/goal resume", "/goal clear"):
        with pytest.raises(AppToolsError) as exc:
            bridge.send_planned(_req(tid, sub, settings=dict(model="older", effort="medium", mode="default")))
        assert exc.value.not_submitted is True
    assert not any(m == "thread/goal/set" for m, _ in peer.calls)


def test_codex_synchronous_goal_command_releases_live_owner_immediately(codex_apptools_env, monkeypatch):
    bridge, tid, _peer, _rollout = codex_apptools_env
    deferred: list[threading.Thread] = []
    real_thread = threading.Thread

    class DeferredThread:
        def __init__(self, target=None, args=(), daemon=None, name=None):
            self._t = real_thread(target=target, args=args, daemon=daemon, name=name)

        def start(self):
            # Simulate OS thread scheduler not having executed _retire yet when submit() returns
            deferred.append(self._t)

    monkeypatch.setattr(cs.threading, "Thread", DeferredThread)
    try:
        res = bridge.send_planned(_req(tid, "/goal status", settings=dict(model="older", effort="medium")))
        assert res["intent"] == "command"
        # Immediately after submit() returns, thread must NOT appear running/managed!
        st = bridge.status(tid, fresh=True)
        assert st["running"] is False
        assert not st.get("managed")
        # Immediate next command must NOT fail with thread_busy!
        res2 = bridge.send_planned(_req(tid, "/goal status", settings=dict(model="older", effort="medium")))
        assert res2["intent"] == "command"
    finally:
        for t in deferred:
            t.start()
            t.join(timeout=2)


def test_codex_plan_settings_clears_persistent_and_uses_valid_fallback_effort(codex_apptools_env):
    bridge, tid, peer, _rollout = codex_apptools_env

    # Case A: UI sets settings={mode:'plan', effort:'persistent'} without /plan slash prefix
    bridge.send_planned(
        _req(tid, "请先出计划", settings=dict(model="astra", mode="plan", effort="persistent"))
    )
    _, start_params = peer.calls[-1]
    assert start_params["collaborationMode"]["mode"] == "plan"
    assert start_params["effort"] != "persistent"
    assert start_params["effort"] == "high"

    # End turn and test Case B: model with efforts=['medium', 'persistent'] and default_effort=None
    sess = bridge.native.current(tid)
    sess._notify("turn/completed", dict(threadId=tid, turn=dict(id="turn-native-1", status="completed")))
    assert sess.released.wait(2)

    bridge.send_planned(
        _req(tid, "/plan 检查无默认档模型", settings=dict(model="no-default-high", effort="persistent"))
    )
    _, start_params_b = peer.calls[-1]
    assert start_params_b["collaborationMode"]["mode"] == "plan"
    assert start_params_b["effort"] == "medium"


def test_codex_apptools_plan_card_and_plan_id_execution(codex_apptools_env):
    bridge, tid, peer, rollout = codex_apptools_env
    # Append a completed turn containing a real Codex native Plan item (matching chats.py:1150)
    lines = [
        dict(type="turn_context", payload=dict(model="astra", effort="high")),
        dict(type="event_msg", payload=dict(type="task_started", turn_id="turn-plan-1")),
        dict(
            type="event_msg",
            payload=dict(
                type="item_completed",
                turn_id="turn-plan-1",
                item=dict(type="Plan", id="plan-item-1", text="1. 修改协议\n2. 补齐测试"),
            ),
        ),
        dict(type="event_msg", payload=dict(type="task_complete", turn_id="turn-plan-1")),
    ]
    rollout.write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in lines) + "\n", encoding="utf-8")

    st = bridge.status(tid, fresh=True)
    assert st["plan"] is not None
    assert st["plan"]["id"] and st["plan"]["turn_id"]=="turn-plan-1"
    assert st["plan"]["ready"] is True

    res = bridge.send_planned(
        _req(
            tid,
            "请执行这份计划。",
            plan_id=st["plan"]["id"],
            settings=dict(model="astra", effort="high", mode="default"),
        )
    )
    assert res["accepted"] is True
    assert peer.calls[-1][0] == "turn/start"
    assert peer.calls[-1][1]["collaborationMode"]["mode"] == "default"


def test_codex_legacy_validate_settings_tolerates_managed_flag(monkeypatch):
    monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))
    legacy = codex_control.Bridge()
    state = {"latestModel": "astra", "latestReasoningEffort": "high", "latestCollaborationMode": {"mode": "default"}}
    # static/codex-ui.js:232,296 sets managed: false in settings
    desired = legacy.validate_settings(
        {"model": "astra", "effort": "high", "mode": "default", "service_tier": None, "managed": False},
        state,
        False,
    )
    assert desired["model"] == "astra"
    assert desired["mode"] == "default"


def test_codex_apptools_receipt_recognizes_dispatching_goal_command(codex_apptools_env, monkeypatch):
    bridge, tid, _peer, _rollout = codex_apptools_env
    rid = uuid.uuid4().hex
    req = dict(id=tid, text="/goal status", request_id=rid, intent="auto")
    bridge.legacy._begin(rid, tid, req)

    called_transcript = False

    def spy_find_delegation(*args, **kwargs):
        nonlocal called_transcript
        called_transcript = True
        return None

    monkeypatch.setattr(codex_apptools, "find_delegation_delivery", spy_find_delegation)
    rec = bridge.receipt(tid, rid)
    assert rec["state"] == "dispatching"
    assert called_transcript is False


def test_codex_compact_completion_notice_race_window(codex_apptools_env, monkeypatch):
    bridge, tid, _peer, _rollout = codex_apptools_env
    retire_gate = threading.Event()
    real_retire = bridge.native._retire

    def delayed_retire(t, s):
        retire_gate.wait(2)
        return real_retire(t, s)

    monkeypatch.setattr(bridge.native, "_retire", delayed_retire)
    bridge.send_planned(_req(tid, "/compact"))
    session = bridge.native.current(tid)
    assert session is not None
    session._notify("turn/completed", dict(threadId=tid, turn=dict(id="turn-compact-1", status="completed")))
    # At this moment terminal is set, _retire hasn't moved notice to self.notes yet.
    st = bridge.status(tid, fresh=False)
    retire_gate.set()
    session.released.wait(2)
    # Must either still show compacting OR already carry native_notice — never idle without notice!
    assert st.get("compacting") is True or bool(st.get("native_notice"))


# ---------------------------------------------------------------------------
# 3. Stop regressions across Codex, Claude, DeepSeek, Antigravity
# ---------------------------------------------------------------------------


def test_codex_http_stop_refused_returns_not_submitted_true(codex_apptools_env):
    bridge, tid, _peer, _rollout = codex_apptools_env
    bridge.send_planned(_req(tid, "/plan 测试停止回执"))
    wrapper = SimpleNamespace(_apptools_bridge=bridge)
    handler = _DummyHandler(server=SimpleNamespace(codex=wrapper))
    agent = CodexAgent()
    agent.http_stop(handler, {"id": tid, "turn_id": "wrong-turn-id", "operation_id": uuid.uuid4().hex})
    assert handler.responses
    status, payload = handler.responses[-1]
    assert status == 409
    assert payload["not_submitted"] is True


def test_codex_legacy_stop_requires_matching_turn_id(tmp_path, monkeypatch):
    legacy = codex_control.Bridge()
    legacy.data_root = tmp_path / "attachments"
    tid = "legacy-thread-1"
    monkeypatch.setattr(chats, "require_send_desktop", lambda: None)
    monkeypatch.setattr(
        legacy,
        "snapshot",
        lambda _tid, _fresh=True: (
            {"id": tid},
            "win-1",
            {"turns": [{"turnId": "turn-real", "status": "inProgress"}]},
        ),
    )
    calls = []

    class FakePipe:
        def call(self, method, params, owner, timeout):
            calls.append((method, params))
            return {"result": {}}

    monkeypatch.setattr(legacy, "_pipe", lambda: FakePipe())

    with pytest.raises(codex_control.ControlError):
        legacy.stop_turn({"id": tid, "turn_id": "turn-wrong", "operation_id": uuid.uuid4().hex})
    assert calls == []

    res = legacy.stop_turn({"id": tid, "turn_id": "turn-real", "operation_id": uuid.uuid4().hex})
    assert res["accepted"] is True
    assert calls[0][0] == "thread-follower-interrupt-turn"


def test_claude_sdk_stop_rejects_missing_token():
    import claude_sdk

    mgr = claude_sdk.SdkManager.__new__(claude_sdk.SdkManager)
    mgr._operations = threading.RLock()
    mgr._cv = threading.Condition()
    mgr._session = lambda sid: {"id":sid}
    worker = SimpleNamespace(running=True, token="real-turn-token", interrupt=lambda: True)
    mgr._workers = {"claude-sdk-1": worker}

    with pytest.raises(claude_sdk.SdkConflictError):
        mgr.interrupt("claude-sdk-1", token=None)


def test_deepseek_legacy_send_blocks_slash_command_while_running():
    bridge = deepseek_control.Bridge.__new__(deepseek_control.Bridge)
    bridge.find = lambda sid: {"id": sid}
    bridge.commands = lambda sid: [{"name": "compact", "title": "压缩上下文"}]
    bridge.state = lambda sid: {"running": True, "turn_id": "ds-turn-1", "available": True}
    executed = []
    bridge.once = lambda rid,sid,body,operation:operation()
    bridge.client = SimpleNamespace(call=lambda method,params:executed.append((method,params)) or {})

    with pytest.raises(deepseek_control.DeepSeekError) as exc:
        bridge.send({"id": "ds-1", "request_id": uuid.uuid4().hex, "text": "/compact"}, route_intent=False)
    assert exc.value.status == 409
    assert exc.value.not_submitted is True
    assert executed == []


def test_deepseek_stop_rejects_missing_or_mismatched_turn():
    bridge = deepseek_control.Bridge.__new__(deepseek_control.Bridge)
    cancelled = []
    bridge.client = SimpleNamespace(call=lambda method, params: cancelled.append((method, params)) or {"ok": True})

    bridge.state = lambda sid: {"running": True, "turn_id": "ds-turn-1"}
    with pytest.raises(deepseek_control.DeepSeekError):
        bridge.stop("ds-1", None)
    with pytest.raises(deepseek_control.DeepSeekError):
        bridge.stop("ds-1", "ds-turn-wrong")
    assert cancelled == []

    bridge.state = lambda sid: {"running": False, "turn_id": "ds-turn-1"}
    with pytest.raises(deepseek_control.DeepSeekError):
        bridge.stop("ds-1", "ds-turn-1")
    assert cancelled == []

    bridge.state = lambda sid: {"running": True, "turn_id": "ds-turn-1"}
    bridge.stop("ds-1", "ds-turn-1")
    assert cancelled == [("session/cancel", {"request": {"sessionId": "ds-1"}})]


def test_antigravity_stop_rejects_missing_turn_id(monkeypatch):
    import agents.antigravity as ag

    agent = AntigravityAgent()
    monkeypatch.setattr(ag, "_hub", lambda _timeout=0: object())
    monkeypatch.setattr(agent, "_find", lambda cid, fresh=True: {"id": cid, "status": "running", "turn_started": 1700000100})
    rpc_calls = []
    monkeypatch.setattr(ag, "_rpc", lambda method, params, timeout=30: rpc_calls.append((method, params)) or {})

    with pytest.raises(ag.ControlError) as exc:
        agent.stop({"id": "ag-conv-1"})
    assert exc.value.status == 409
    assert rpc_calls == []


def test_antigravity_unknown_slash_command_refused(monkeypatch):
    import agents.antigravity as ag

    agent = AntigravityAgent()
    monkeypatch.setattr(agent, "_find", lambda cid, fresh=True: {"id": cid, "status": "idle", "turn_started": 0})
    monkeypatch.setattr(ag, "_slash_plan", lambda cid, text: None)
    for cmd in ("/compact", "/goal 任务", "/plan 任务"):
        with pytest.raises(ag.ControlError) as exc:
            agent.send({"id": "ag-conv-1", "text": cmd, "request_id": uuid.uuid4().hex})
        assert exc.value.status == 409
        assert "未能确认 Antigravity 支持这条命令" in str(exc.value)


# ---------------------------------------------------------------------------
# 4. Relay proxy whitelist & header forwarding
# ---------------------------------------------------------------------------


def test_relay_wss_passes_composer_commands_and_protocol_headers():
    import relay_targets
    from urllib.parse import urlsplit

    assert "X-Teleply-Protocol" in relay_transport.REQUEST_HEADERS
    assert "X-Teleply-Client" in relay_transport.REQUEST_HEADERS

    blocked_prefixes = ("/account", "/relay/", "/tunnel/", "/device-auth/")
    for path in (
        "/api/composer/commands?app=codex&id=t1",
        "/api/agents/codex/state?id=t1",
        "/api/agents/codex/send",
        "/api/agents/codex/stop",
        "/api/agents/codex/receipt?id=t1&request_id=abc",
        "/api/codex/send",
        "/api/codex/stop",
    ):
        cleaned = relay_targets.clean_target(path)
        assert not urlsplit(cleaned).path.startswith(blocked_prefixes), f"{path} unexpectedly blocked"

    forwarded = relay_agent.local_headers(
        {
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-Teleply-Protocol": "2",
            "X-Teleply-Client": "ios/0.9.0",
            "Cookie": "secret=should-not-forward",
        },
        8765,
        "local-tok",
    )
    assert forwarded["X-Teleply-Protocol"] == "2"
    assert forwarded["X-Teleply-Client"] == "ios/0.9.0"
    assert forwarded["Cookie"] == "lbr=local-tok"
    assert forwarded["X-AgentRemote-Relay"] == "1"


def test_relay_legacy_frp_gateway_forwards_protocol_headers():
    source = (ROOT / "relay_gateway.py").read_text(encoding="utf-8")
    assert "X-Teleply-Protocol" in source
    assert "X-Teleply-Client" in source


# ---------------------------------------------------------------------------
# 5. Three-client contract checks (Mobile Web, Android, iOS)
# ---------------------------------------------------------------------------
