"""Claude backend wiring, with an in-memory SDK and no Claude process."""
import sys
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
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
    sdk.probe_usage.return_value = {"available": True}
    assert agent.read_usage(svc, live=True) == {"available": True}
    sdk.probe_usage.assert_called_once_with(live=True)
    svc.desktop = Mock()
    sdk.probe_usage.return_value = {"available": False}
    assert agent.read_usage(svc) is svc.desktop.run.return_value
    sdk.probe_commands.return_value = {"available": True, "commands": [
        {"name": "review", "description": "Inspect", "argument_hint": "file"}]}
    monkeypatch.setattr(agent, "find", lambda tid: {"cwd": "project"})
    refs = SimpleNamespace(skills=lambda *_: [{"name": "review"}, {"name": "local-skill"}])
    rows = agent.commands("sdk_abc", references=refs)
    assert [row["detail"] for row in rows if row["name"] == "review"] == ["Inspect"]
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
