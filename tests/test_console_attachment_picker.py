"""Exercise shell navigation and callbacks without showing a Windows dialog."""
import json
import sys
from types import SimpleNamespace
from unittest.mock import Mock
from urllib.parse import urlencode

import pytest

import relay_shell


@pytest.fixture
def picker(monkeypatch):
    shell = relay_shell.Shell.__new__(relay_shell.Shell)
    shell.c = SimpleNamespace(cfg={"port": 12345})
    shell.console_showing = True
    shell.disposed = False
    shell.form = object()
    shell.begin_invoke = lambda callback: callback()
    core = Mock(Source="http://127.0.0.1:12345/?console=1&embedded=1")
    dialog = Mock()
    monkeypatch.setitem(sys.modules, "AgentRemoteChrome", SimpleNamespace(AttachmentPicker=dialog))
    return shell, core, dialog


def choose(shell, core, kind, token="a" * 32):
    params = urlencode(dict(request=token, folder="D:/项目 A"))
    event = SimpleNamespace(Uri=f"agentremote-action://choose-{kind}?{params}", Cancel=False)
    shell._console_nav(core, event)
    assert event.Cancel


def result(core):
    script = core.ExecuteScriptAsync.call_args.args[0]
    assert script.startswith("window.filesUI?.pickerResult(")
    return json.loads(script.split("(", 1)[1][:-1])


@pytest.mark.parametrize("kind,paths", [("files", ["D:/项目 A/图.png", "D:/项目 A/草稿.md"]),
                                         ("folder", ["D:/项目 A"]), ("folder", [])])
def test_picker_returns_selection_or_cancel(picker, kind, paths, monkeypatch):
    shell, core, dialog = picker
    monkeypatch.setattr("file_policy.inspect", lambda path, fresh: ("folder", None))
    dialog.Choose.return_value = paths
    choose(shell, core, kind)
    dialog.Choose.assert_called_once_with(shell.form, kind == "folder", "D:/项目 A")
    assert result(core) == dict(request="a" * 32, paths=paths, error="")
    assert not shell._picker_open


def test_window_switch_releases_pending_picker(picker):
    shell, core, dialog = picker
    shell.console_showing = False
    choose(shell, core, "folder")
    dialog.Choose.assert_not_called()
    assert result(core)["error"] and result(core)["paths"] == []


def test_picker_rejects_invalid_source_and_token(picker):
    shell, core, dialog = picker
    choose(shell, core, "files", "bad")
    core.Source = "http://127.0.0.1:12345/?console=1"
    choose(shell, core, "files")
    dialog.Choose.assert_not_called()
    core.ExecuteScriptAsync.assert_not_called()


class Objects(list):
    Count = property(len)


def drop_event(core, objects=()):
    return SimpleNamespace(Source=core.Source, WebMessageAsJson=json.dumps(dict(type="attach-paths", request="b"*32)),
                           AdditionalObjects=Objects(objects))


def test_drop_paths(picker):
    shell, core, _ = picker
    paths = ["D:/项目 A/清单.xlsx", "", "D:/项目 A"]
    shell._console_message(core, drop_event(core, [SimpleNamespace(Path=p) if p else object() for p in paths]))
    script = core.ExecuteScriptAsync.call_args.args[0]
    assert script.startswith("window.filesUI?.dropResult(")
    assert json.loads(script.split("(", 1)[1][:-1]) == dict(request="b"*32, paths=paths)


@pytest.mark.parametrize("change", ["source", "type", "request", "json"])
def test_drop_rejects_invalid_event(picker, change):
    shell, core, _ = picker
    event = drop_event(core)
    if change == "source":
        event.Source = "http://127.0.0.1:9/?console=1&embedded=1"
    elif change == "json":
        event.WebMessageAsJson = "{"
    else:
        data = json.loads(event.WebMessageAsJson)
        data[change] = "other" if change == "type" else "b"*31
        event.WebMessageAsJson = json.dumps(data)
    shell._console_message(core, event)
    core.ExecuteScriptAsync.assert_not_called()


def test_drop_limit(picker):
    shell, core, _ = picker
    shell._console_message(core, drop_event(core, [object()]*30))
    script = core.ExecuteScriptAsync.call_args.args[0]
    assert len(json.loads(script.split("(", 1)[1][:-1])["paths"]) == 25


def test_console_registers_message_handler(picker, monkeypatch):
    shell, core, _ = picker

    class Event(list):
        def __iadd__(self, handler):
            self.append(handler)
            return self

    for name in ("Microsoft", "Microsoft.Web", "Microsoft.Web.WebView2", "Microsoft.Web.WebView2.Core"):
        monkeypatch.setitem(sys.modules, name, SimpleNamespace(CoreWebView2WebResourceContext=SimpleNamespace(All=0)))
    for name in ("WebResourceRequested", "NavigationCompleted", "NavigationStarting", "NewWindowRequested", "WebMessageReceived"):
        setattr(core, name, Event())
    core.Settings = SimpleNamespace()
    shell.console = SimpleNamespace(CoreWebView2=core)
    shell.console_ready = Mock()
    shell.console_url = ""
    shell._init_console(None, SimpleNamespace(IsSuccess=True))
    assert core.Settings.IsWebMessageEnabled is True
    assert core.WebMessageReceived == [shell._console_message]
