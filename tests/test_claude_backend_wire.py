"""Claude backend wiring, with an in-memory SDK and no Claude process."""
import sys
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
import composer_commands
from agents.claude import ClaudeAgent
from claude_control import Controller


class SdkError(Exception):
    status = 503
    code = "unavailable"
    not_submitted = True


class Busy(SdkError):
    pass


@pytest.fixture
def backend(monkeypatch, tmp_path):
    sdk = Mock()
    sdk.owns.side_effect = lambda tid: tid == "sdk_abc"
    module = SimpleNamespace(SdkError=SdkError, SdkConflictError=Busy, SdkBusyError=Busy,
                             SdkManager=Mock(return_value=sdk), default_data_dir=lambda: tmp_path,
                             find_claude_exe=lambda: "fake")
    monkeypatch.setitem(sys.modules, "claude_sdk", module)
    agent = ClaudeAgent()
    controller = Controller(None, tmp_path / "models.json", sdk=sdk)
    server = SimpleNamespace(claude=controller, usage=SimpleNamespace(), new_chats=SimpleNamespace(),
                             notifier=Mock(), codex=Mock(), claude_reads=[], references=Mock())
    monkeypatch.setattr("claude_hooks.Bridge", lambda *a, **kw: SimpleNamespace())
    agent.on_server_init(server)
    handler = SimpleNamespace(server=server, _json=Mock(), headers={}, _query=lambda: {"id": "sdk_abc"})
    try:
        yield agent, sdk, controller, handler
    finally:
        agent.on_server_close(server)
        sdk.close.assert_called_once()


def test_controls_and_new_options(backend, monkeypatch):
    agent, sdk, ctrl, handler = backend
    model = dict(id="one", label="One", description="desc", efforts=["high"], supports_fast=True)
    sdk.probe_config.return_value = dict(available=True, models=[model])
    options = ctrl.new_options()
    assert options["models"] == [{**model, "model_id": "one", "default_effort": None}]
    assert options["fast"]["state"] == "off"
    assert agent.new_options(handler.server)["models"][0]["efforts"] == [{"id": "high", "label": "high"}]
    assert ctrl.state("sdk_abc", refresh=True) is sdk.state.return_value
    sdk.state.assert_called_once_with("sdk_abc", refresh=True)
    assert ctrl.catalog("sdk_abc", True) is sdk.catalog.return_value
    assert ctrl.menu("sdk_abc", "fast") is sdk.menu.return_value
    assert ctrl.select_setting("sdk_abc", "fast", value=False) is sdk.set_setting.return_value
    sdk.set_setting.assert_called_once_with("sdk_abc", "fast", name="", value=False, expected_model=None)
    with pytest.raises(chats.InputNotSubmitted, match="Fast"):
        ctrl.select_setting("local_abc", "fast")
    monkeypatch.setattr(ctrl, "_desktop_catalog", lambda *args: {"model_id": "one", "model": [{"name": "One", "selected": True}]})
    catalog = ctrl.catalog("local_abc")
    assert catalog["model"] == [{"name": "One", "selected": True, "description": "desc"}]
    assert catalog["effort"][0]["name"] == "high"
    sdk.probe_config.side_effect = SdkError()
    assert ctrl.new_options()["models"] == []


def test_usage_and_commands(backend, monkeypatch):
    agent, sdk, _, handler = backend
    svc = handler.server.usage
    import claude_usage  # 12-14: no reading of this computer's ~/.claude.json, and a fresh probe gap
    monkeypatch.setattr(claude_usage, "from_cache", lambda *a, **kw: None)
    monkeypatch.setattr(claude_usage, "_last_probe", [None])
    sdk.probe_usage.return_value = {"available": True}
    assert agent.read_usage(svc, live=True) == {"available": True}
    sdk.probe_usage.assert_called_once_with(live=True)
    svc.desktop = Mock()
    sdk.probe_usage.return_value = {"available": False}
    assert agent.read_usage(svc) is svc.desktop.run.return_value
    sdk.probe_commands.return_value = {"available": True, "commands": [
        {"name": "review", "description": "Inspect", "argument_hint": "file"},
        {"name": "goal", "description": "Set a goal", "argument_hint": "objective"}]}
    monkeypatch.setattr(agent, "find", lambda tid: {"cwd": "project"})
    refs = SimpleNamespace(skills=lambda *_: [{"name": "review"}, {"name": "local-skill"}])
    rows = agent.commands("sdk_abc", references=refs)
    assert [row["detail"] for row in rows if row["name"] == "review"] == ["审查当前的代码改动"]
    goal = next(row for row in rows if row["name"] == "goal")
    assert goal == dict(name="goal", text="/goal", title="长任务目标", input="目标", scope="内置命令",
                        detail="设一个目标，Claude 停下前先检查做到没有；/goal clear 清除",
                        description="Set a goal", argument_hint="objective")
    assert next(r for r in rows if r["name"] == "review")["argument_hint"] == "file"
    assert any(r["name"] == "local-skill" for r in rows)
    sdk.probe_commands.assert_called_once_with(cwd="project")
    sdk.probe_commands.side_effect = SdkError()
    assert agent.commands("sdk_abc")


def test_create_and_reconcile(backend, monkeypatch):
    agent, sdk, _, handler = backend
    svc = Mock(claude_sdk=handler.server.new_chats.claude_sdk)
    monkeypatch.setattr(chats, "claude_sessions", lambda *a, **kw: [])
    locked = Mock(side_effect=chats.InputNotSubmitted("locked"))
    monkeypatch.setattr(chats, "require_send_desktop", locked)
    data = dict(folder="project", attachments=[], compiled="hello", settings={"effort": "high"})
    agent.prepare_new_submission(svc, "r", data, {"settings": {"fast": False}})
    def create(*args, **kw):
        assert args == ("project", "hello") and kw["fast"] is False
        kw["on_dispatched"]()
        return dict(id="sdk_abc", title="hello", cli="abc")
    sdk.create_session.side_effect = create
    trace = Mock()
    agent.run_new(svc, "r", data, trace)
    assert data["id"] == "sdk_abc"
    assert [c.args[0] for c in trace.phase.call_args_list] == ["claude_backend", "claude_record", "receipt"]
    svc._bind.assert_called_once()
    svc._record_claude.assert_called_once()
    locked.assert_not_called()
    sdk.get_session.return_value = dict(id="sdk_abc", title="hello")
    assert agent.reconcile_new_status(svc, "r", "dispatching", data, {})[0] == "accepted"
    agent.prepare_new_submission(svc, "r", data, {"use_desktop": True})
    with pytest.raises(chats.InputNotSubmitted, match="locked"):
        agent.run_new(svc, "r", data, trace)
    locked.assert_called_once()
    sdk.create_session.assert_called_once()
    monkeypatch.setattr(chats, "require_send_desktop", Mock())
    svc.folders.return_value = []
    svc._find_claude.return_value = {"id": "local_other", "title": "desktop"}
    agent.run_new(svc, "r", data, trace)
    svc.desktop.run.assert_called_once()
    assert data["id"] == "local_other"
    sdk.create_session.assert_called_once()


@pytest.mark.parametrize("text,expected", [
    ("/plan 整理桌面", "整理桌面"),
    ("/plan", None),
    ("/goal 回复 OK 就算完成", "/goal 回复 OK 就算完成"),
])
def test_backend_slash_send(backend, monkeypatch, text, expected):
    agent, sdk, ctrl, handler = backend
    sdk.get_session.return_value = {"id": "sdk_abc"}
    sdk.send_message.return_value = {"accepted": True}
    handler.server.codex._begin.return_value = None
    monkeypatch.setattr(ctrl, "delivery_plan", Mock(return_value=dict(route="idle", running=False, turn=None)))
    agent.http_send(handler, dict(id="sdk_abc", text=text))
    if text.startswith("/plan"):
        sdk.set_setting.assert_called_once_with("sdk_abc", "mode", value="plan")
    else:
        sdk.set_setting.assert_not_called()
    if expected is None:
        response, status = handler._json.call_args.args
        assert status == 409 and response["not_submitted"] is True
        assert response["error"] == composer_commands.CLAUDE_PLAN_ON
        sdk.send_message.assert_not_called()
    else:
        assert handler._json.call_args.args[0]["accepted"]
        sdk.send_message.assert_called_once()
        assert sdk.send_message.call_args.args == ("sdk_abc", expected)


@pytest.mark.parametrize("text", ["/plan 整理桌面", "/plan"])
def test_new_backend_plan(backend, text):
    agent, sdk, _, handler = backend
    svc = Mock(claude_sdk=handler.server.new_chats.claude_sdk)
    data = dict(folder="project", compiled=text, permission="auto", attachments=[])
    sdk.create_session.return_value = dict(id="sdk_abc")
    if text == "/plan":
        with pytest.raises(chats.InputNotSubmitted) as exc:
            agent.run_new(svc, "r", data, Mock())
        assert str(exc.value) == composer_commands.CLAUDE_PLAN_NEEDS_WORDS
        sdk.create_session.assert_not_called()
    else:
        agent.run_new(svc, "r", data, Mock())
        sdk.create_session.assert_called_once()
        assert sdk.create_session.call_args.args == ("project", "整理桌面")
        assert sdk.create_session.call_args.kwargs["permission"] == "plan"


def test_mobile_followup_uses_visible_caption_for_check_and_replay(backend):
    agent, sdk, _, handler = backend
    ledger = handler.server.codex
    ledger._begin.return_value = None
    ledger.attachment.return_value = dict(app="claude", original_size=13, id="a"*32)
    sdk.send_message.return_value = dict(ok=True, queued=True, pressed=True, offset=543, running=True)
    text = "[遥应·挂靠清单 v1]\ncontext\n[/遥应·挂靠清单 v1]\n\ncaption"
    result = agent.chat_send_with_references(handler, dict(id="sdk_abc", text=text, app="claude",
        intent="steer", request_id="a"*32, attachments=["a"*32]))
    assert result["check_text"] == "caption"
    assert result["pressed"] and result["offset"] == 543 and not result.get("delivered")
    assert ledger._finish.call_args.args[1]["check_text"] == "caption"


def test_legacy_choose_uses_only_the_current_sdk_stop_token(backend):
    agent, sdk, ctrl, handler = backend
    sdk.state.return_value = dict(running=True, stop_token="current")
    sdk.interrupt.return_value = dict(ok=True, stopped=True)
    for token in ("old", "", "current"):
        agent.http_legacy_post(handler, "choose", {"id": "sdk_abc", "token": token})
        if token != "current":
            sdk.interrupt.assert_not_called()
    sdk.interrupt.assert_called_once_with("sdk_abc", token="current")
    sdk.answer_prompt.assert_not_called()


def test_send_stop_answer(backend):
    agent, sdk, _, handler = backend
    handler.server.references.compose.return_value = ("composed", [])
    handler.server.codex._begin.return_value = None
    image = {"original_size": 123, "app": "claude"}
    handler.server.codex.attachment.return_value = image
    sdk.send_message.return_value = {"accepted": True}
    agent.http_send(handler, dict(id="sdk_abc", intent="steer", expected_turn="t", references=["r"], attachments=["i"]))
    sdk.send_message.assert_called_once_with("sdk_abc", "composed", images=[image], attachments=["i"],
                                             intent="steer", expected_turn="t")
    assert handler._json.call_args.args[0]["accepted"]
    agent.http_stop(handler, {"id": "sdk_abc", "token": "stop"})
    sdk.interrupt.assert_called_once_with("sdk_abc", token="stop")
    agent.http_answer(handler, {"id": "sdk_abc", "choice_index": 0, "allow": False})
    sdk.answer_prompt.assert_called_once_with("sdk_abc", token=None, choice_index=0, allow=False, answers=None, text=None)


@pytest.mark.parametrize("route", ["http_open", "http_post", "http_legacy_post"])
@pytest.mark.parametrize("error,status", [(None, 200), (Busy, 409), (SdkError, 503)])
def test_adopt(backend, monkeypatch, route, error, status):
    agent, sdk, _, handler = backend
    monkeypatch.setattr(chats, "claude_sessions", lambda limit: [limit])
    def adopt(tid, *, desktop_sessions_fn):
        assert tid == "sdk_abc" and desktop_sessions_fn() == [100000]
        if error:
            raise error("retry")
        return {"ok": True}
    sdk.adopt_in_desktop.side_effect = adopt
    args = [] if route == "http_open" else ["adopt"]
    getattr(agent, route)(handler, *args, {"id": "sdk_abc"})
    expected = ({"ok": True},) if error is None else ({"error": "retry", "code": "busy" if error is Busy else "unavailable"}, status)
    assert handler._json.call_args.args == expected


def test_discovery_and_state(backend, monkeypatch, tmp_path):
    agent, sdk, _, handler = backend
    row = {"id": "sdk_abc", "cli": "abc", "updated": 10}
    sdk.catalog_entries.return_value = [row]
    sdk.get_session.return_value = row
    sdk.transcript_path.return_value = tmp_path / "abc.jsonl"
    desktop = []
    monkeypatch.setattr(chats, "claude_sessions", lambda limit: desktop)
    assert agent.catalog_entries(5)[0]["id"] == agent.find("sdk_abc")["id"] == "sdk_abc"
    desktop.append({**row, "id": "local_other"})
    entries = agent.catalog_entries(5)
    assert len(entries) == 1
    assert entries[0]["id"] == agent.find("sdk_abc")["canonical_id"] == "local_other"
    assert agent.transcript_path(entries[0]) == sdk.transcript_path.return_value
    sdk.state.return_value = {"state": "idle"}
    agent.http_state(handler)
    state = handler._json.call_args.args[0]
    assert state["canonical_id"] == "local_other" and state["desktop_adopted"]
    assert state["capabilities_now"]["settings"] == ["model", "effort", "fast", "mode"]


@pytest.mark.parametrize("submitted", [False, True])
def test_backend_create_error_preserves_dispatch_uncertainty(backend, submitted):
    agent, sdk, _, handler = backend
    error = SdkError("backend unavailable")
    error.not_submitted = not submitted
    sdk.create_session.side_effect = error
    svc = Mock(claude_sdk=handler.server.new_chats.claude_sdk)
    with pytest.raises(SdkError if submitted else chats.InputNotSubmitted):
        agent.run_new(svc, "r", dict(folder="cwd", compiled="hi", attachments=[]), Mock())
    svc.desktop.run.assert_not_called()
    svc._record_claude.assert_not_called()


def test_registry_fresh_instances_list_and_read_sdk_chat(backend, monkeypatch, tmp_path):
    import json
    from agents import registry
    _, sdk, _, _ = backend
    tpath = tmp_path / "abc.jsonl"
    tpath.write_text(
        json.dumps({"type": "user", "timestamp": "2026-12-12T14:00:00Z",
                    "message": {"role": "user", "content": "你好"}}) + "\n"
        + json.dumps({"type": "assistant", "timestamp": "2026-12-12T14:00:02Z",
                      "message": {"role": "assistant", "stop_reason": "end_turn",
                                  "content": [{"type": "text", "text": "已收到"}]}}) + "\n",
        encoding="utf-8",
    )
    row = {"id": "sdk_abc", "cli": "abc", "title": "SDK Chat", "cwd": str(tmp_path),
           "created": 1797084800000, "updated": 1797084802000}
    sdk.catalog_entries.return_value = [row]
    sdk.get_session.return_value = row
    sdk.transcript_path.return_value = tpath
    sdk.state.return_value = {"running": False, "prompt": {"token": "p1", "tool_name": "Bash"}}
    older_desktop = [{"app": "claude", "id": "local_old", "cli": "old", "title": "Old Desktop",
                      "cwd": str(tmp_path), "folder": tmp_path.name, "updated": 1797080000000, "pinned": False}]
    monkeypatch.setattr(chats, "claude_sessions", lambda limit, pending=False: older_desktop)

    fresh_agent = registry.get("claude")
    entries = fresh_agent.catalog_entries(10)
    assert [e["id"] for e in entries] == ["sdk_abc", "local_old"]
    found = chats.find("claude", "sdk_abc")
    assert found["app"] == "claude" and found["id"] == "sdk_abc"
    assert chats.summary(found)["status"] == "waiting"
    conv = chats.conversation("claude", "sdk_abc")
    assert conv["status"] == "waiting"
    assert [m["text"] for m in conv["messages"]] == ["你好", "已收到"]


def test_settings_permission_history_invalidation_and_hook_skip(backend, monkeypatch):
    agent, sdk, _, handler = backend
    history = Mock()
    svc = SimpleNamespace(
        claude_sdk=handler.server.new_chats.claude_sdk,
        history=history,
        bridge=Mock(),
        _save=Mock(),
        _bind=Mock(),
        _record_claude=Mock(),
    )
    monkeypatch.setattr(chats, "claude_sessions", lambda *a, **kw: [])
    for bad in ("bypass", "bypassPermissions", "dontAsk"):
        with pytest.raises(chats.InputNotSubmitted):
            agent.prepare_new_submission(svc, "r", {}, {"settings": {"permission": bad}})

    data = dict(folder="project", attachments=[], compiled="audit", settings={"model": "opus", "effort": "max"})
    selection = {"settings": {"model": "opus", "effort": "max", "permission": "auto"}}
    with pytest.raises(chats.InputNotSubmitted, match="Auto.*确认"):
        agent.prepare_new_submission(svc, "r", data, selection)
    agent.prepare_new_submission(svc, "r", data, {**selection, "permission_confirmed": True})
    assert data["permission"] == "auto"
    sdk.create_session.return_value = dict(id="sdk_abc", title="audit", cli="abc")
    agent.run_new(svc, "r", data, Mock())
    assert sdk.create_session.call_args.kwargs["permission"] == "auto"
    history.invalidate.assert_called_once()
    history.touch.assert_called_once_with("claude", "sdk_abc")

    # Hook events for active SDK CLI sessions return immediate 200 empty body without entering claude_hooks.dispatch
    dispatched = Mock(return_value={"should_not": "run"})
    monkeypatch.setattr("claude_hooks.dispatch", dispatched)
    sdk.has_live_cli.return_value = True
    sdk.owns_cli.return_value = True
    hook_handler = SimpleNamespace(
        server=handler.server,
        cfg={"claude_hook_key": "secret123"},
        headers={},
        _body=lambda: {"hook_event_name": "PermissionRequest", "session_id": "abc", "tool_name": "Bash", "tool_input": {}},
        _send=Mock(),
        _json=Mock(),
        _hung_up=lambda: False,
        log=Mock(),
    )
    agent.handle_hook(hook_handler, "/api/claude/hook/secret123")
    hook_handler._send.assert_called_once_with(200, b"", "application/json")
    dispatched.assert_not_called()
