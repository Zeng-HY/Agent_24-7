from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
import claude_headless
from agents import claude


EXPECTED = {
    "terminal_only": ("/login 只能在电脑的 Claude 命令行窗口里用，这里发不了",
                      "/login 只能在电脑的 Claude 命令行窗口里用，这里发不了"),
    "no_record": ("电脑上找不到这段 Claude 对话的记录，这条消息没发出去",
                  "电脑锁屏了，又找不到这段 Claude 对话在电脑上的记录，这条消息没发出去。解锁电脑后再发。"),
    "busy": ("Claude 还在处理上一条消息，这条没发出去。等它答完再发。",
             "Claude 还在处理上一条消息，这条没发出去。等它答完再发。"),
    "no_folder": ("这段 Claude 对话的工作文件夹已经不在了，这条消息没发出去",
                  "电脑锁屏了，这段 Claude 对话的工作文件夹又已经不在了，这条消息没发出去。解锁电脑后再发。"),
    "no_cli": ("电脑上没找到 Claude 的命令行程序，这条消息没发出去",
               "电脑锁屏了，电脑上又没找到 Claude 的命令行程序，这条消息没发出去。解锁电脑后再发。"),
    "not_logged_in": ("电脑上的 Claude 命令行还没登录，这条消息没发出去。在电脑上运行一次 claude auth login 就能用。",
                      "电脑锁屏了，电脑上的 Claude 命令行又还没登录，这条消息没发出去。解锁电脑后再发；在电脑上运行一次 claude auth login，以后锁屏时也能发。"),
    "open_in_window": ("这段对话正开在电脑的 Claude 窗口里，这条消息没发出去。先在 Claude 窗口里关掉这段对话再发，或者分叉出一段新对话。",
                       "电脑锁屏了，这段对话又正开在电脑的 Claude 窗口里，这条消息没发出去。解锁电脑后再发，或者现在新建一段对话。"),
    "unknown_window": ("现在查不到这段对话有没有开在电脑的 Claude 窗口里，为了不让两边同时写同一段对话，这条消息没发出去。过一会儿再试。",
                       "电脑锁屏了，又查不到这段对话有没有开在电脑的 Claude 窗口里，这条消息没发出去。解锁电脑后再发，或者现在新建一段对话。"),
}


@pytest.fixture
def route(monkeypatch, tmp_path):
    item = {"id": "local_desktop", "cli": "test-cli", "cwd": str(tmp_path)}
    desktop = Mock()
    desktop.send.return_value = {"ok": True}
    handler = SimpleNamespace(desktop=desktop, headers={}, server=SimpleNamespace(claude=None))
    monkeypatch.setattr(chats, "find", lambda app, tid: item)
    monkeypatch.setattr(claude, "_is_btw_session", lambda tid: False)
    monkeypatch.setattr(chats, "conv_path", lambda entry: tmp_path / "transcript.jsonl")
    monkeypatch.setattr(claude_headless, "find_claude_exe", lambda: tmp_path / "fake.exe")
    login = Mock(return_value=True)
    occupied = Mock(return_value=set())
    spawn = Mock(return_value=(None, [], None, None))
    monkeypatch.setattr(claude_headless, "can_run_headless", login)
    monkeypatch.setattr(claude_headless, "desktop_occupied_cli_ids", occupied)
    monkeypatch.setattr(claude_headless, "_spawn_turn", spawn)
    monkeypatch.setattr(claude_headless, "_turn_flags", lambda *args: (None, None, None))
    monkeypatch.setattr(claude_headless, "_wait_transcript_delivery", lambda *args: True)
    headless = Mock(wraps=claude_headless.send_existing_headless)
    monkeypatch.setattr(claude_headless, "send_existing_headless", headless)

    def send(text="测试消息", **body):
        return claude.ClaudeAgent().chat_send_with_references(handler, {"id": item["id"], "text": text, **body})

    return SimpleNamespace(send=send, desktop=desktop, item=item, spawn=spawn, headless=headless,
                           occupied=occupied, login=login)


def test_k1_unlocked_phone_uses_window(route):
    assert route.send()["ok"]
    route.desktop.send.assert_called_once()
    route.headless.assert_not_called()


@pytest.mark.parametrize("text", ["测试消息", "/compact"], ids=["K2", "K7"])
def test_locked_phone_resumes_cli(route, monkeypatch, text):
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: True)
    assert route.send(text)["ok"]
    route.spawn.assert_called_once()
    assert route.spawn.call_args.kwargs["resume"] is True
    assert route.spawn.call_args.kwargs["cli_id"] == route.item["cli"]
    route.desktop.send.assert_not_called()


@pytest.mark.parametrize("reason,locked", [
    pytest.param("open_in_window", True, id="K3"),
    pytest.param("not_logged_in", True, id="K4"),
    pytest.param("unknown_window", True, id="K5"),
    pytest.param("terminal_only", True, id="K8"),
    pytest.param("open_in_window", False, id="K10"),
])
def test_phone_refusals(route, monkeypatch, reason, locked):
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: locked)
    if not locked:
        route.item["headless"] = True
    if reason == "open_in_window":
        route.occupied.return_value = {route.item["cli"]}
    elif reason == "unknown_window":
        route.occupied.return_value = {claude_headless.OCCUPANCY_UNKNOWN}
    elif reason == "not_logged_in":
        route.login.return_value = False
    with pytest.raises(chats.InputNotSubmitted) as error:
        route.send("/login" if reason == "terminal_only" else "测试消息")
    assert str(error.value) == EXPECTED[reason][int(locked)]
    route.desktop.send.assert_not_called()
    route.spawn.assert_not_called()


def test_k6_replace_draft_requires_window(route, monkeypatch):
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: True)
    refusal = chats.SendNotSubmitted("电脑已锁屏")
    route.desktop.send.side_effect = refusal
    with pytest.raises(chats.SendNotSubmitted) as error:
        route.send(replace_draft="旧草稿")
    assert error.value is refusal
    route.desktop.send.assert_called_once_with("claude", route.item["id"], "测试消息", replace="旧草稿")
    route.headless.assert_not_called()


def test_k9_console_falls_back_to_occupied_window(route):
    route.occupied.return_value = {route.item["cli"]}
    assert route.send(silent=True)["ok"]
    route.headless.assert_called_once()
    route.desktop.send.assert_called_once()
    route.spawn.assert_not_called()


@pytest.mark.parametrize("locked,logged_in,silent,headless", [
    pytest.param(True, True, False, True, id="K11"),
    pytest.param(True, False, False, False, id="K12"),
    pytest.param(False, True, False, False, id="K13"),
    pytest.param(False, True, True, True, id="K14"),
])
def test_new_conversation(monkeypatch, locked, logged_in, silent, headless):
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: locked)
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: logged_in)
    run = Mock()
    refusal = chats.SendNotSubmitted("窗口路线")
    window = Mock(side_effect=refusal)
    monkeypatch.setattr(claude_headless, "run_new_headless", run)
    monkeypatch.setattr(chats, "require_send_desktop", window)
    args = (Mock(), "rid", {"silent": True} if silent else {}, Mock())
    if headless:
        claude.ClaudeAgent().run_new(*args)
        run.assert_called_once_with(*args)
        window.assert_not_called()
    else:
        with pytest.raises(chats.SendNotSubmitted) as error:
            claude.ClaudeAgent().run_new(*args)
        assert error.value is refusal
        window.assert_called_once()
        run.assert_not_called()


@pytest.mark.parametrize("locked", [True, False])
@pytest.mark.parametrize("busy", [True, False])
@pytest.mark.parametrize("silent", [True, False])
def test_k15_state(monkeypatch, locked, busy, silent):
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: locked)
    monkeypatch.setattr(chats, "find", lambda app, tid: {"cli": "cli-id"})
    running = Mock(return_value=busy)
    monkeypatch.setattr(claude_headless, "is_busy_headless", running)
    agent = claude.ClaudeAgent()
    monkeypatch.setattr(agent, "attach_capabilities_now", lambda handler, tid, state: state)
    handler = Mock(headers={})
    handler._query.return_value = {"id": "local_session", "silent": "1" if silent else "0"}
    handler.server.claude.state.return_value = {}
    agent.http_state(handler)
    handler.server.claude.state.assert_called_once_with("local_session", False, silent=silent or busy)
    if not silent:
        running.assert_called_once_with("cli-id")


def test_k15_missing_session(monkeypatch):
    monkeypatch.setattr(chats, "find", Mock(side_effect=chats.ChatError("未找到对话")))
    assert claude._own_turn_running("local_missing") is False


@pytest.mark.parametrize("reason", EXPECTED)
def test_k16_refusals(reason):
    usual, locked = EXPECTED[reason]
    assert str(claude_headless._refusal(reason, cmd="/login")) == usual
    assert str(claude_headless._refusal(reason, True, cmd="/login")) == locked
    if reason not in {"terminal_only", "busy"}:
        assert locked.startswith("电脑锁屏了，")


def test_k17_desktop_unlocked_by_default():
    assert claude_headless.desktop_locked() is False
