from unittest.mock import ANY, Mock, call, patch

import pytest

import archives
from agents import registry
from deepseek_control import Bridge, DeepSeekError


def test_codex_desktop():
    agent = registry.get("codex")
    with patch("codex_apptools.current_route", return_value="apptools") as route, \
         patch("codex_apptools.AppToolsClient") as client, patch("archives.CodexServer") as server:
        result = agent.rename_conv(None, "tid", "新名")
        route.assert_called_once_with(force=True)
        server.assert_not_called()
        client.return_value.call_tool.assert_called_once_with(
            "set_thread_title", {"threadId": "tid", "title": "新名"}, thread_id="tid",
            turn_id=ANY, timeout=20, allow_wake=False)
        assert result["via"] == "desktop"


@pytest.mark.parametrize("route", ["legacy", "none"])
def test_codex_app_server(route):
    agent = registry.get("codex")
    with patch("codex_apptools.current_route", return_value=route), patch("archives.CodexServer") as constructor:
        server = constructor.return_value
        assert agent.rename_conv(None, "tid", "新名")["via"] == "app_server"
        server.call.assert_called_once_with("thread/name/set", {"threadId": "tid", "name": "新名"})
        server.close.assert_called_once_with()
        server.reset_mock()
        server.call.side_effect = archives.ArchiveError("失败")
        with pytest.raises(archives.ArchiveError):
            agent.rename_conv(None, "tid", "新名")
        server.close.assert_called_once_with()


def test_deepseek_rename():
    bridge = Mock(spec=Bridge)
    bridge.client = Mock()
    bridge.find.return_value = {}
    assert Bridge.rename(bridge, "sid", "新名") == {"ok": True, "id": "sid", "title": "新名"}
    assert bridge.mock_calls == [
        call.find("sid"), call.client.call("session/rename", {"request": {"sessionId": "sid", "title": "新名"}}),
        call.listing(fresh=True)]
    bridge.reset_mock()
    bridge.find.return_value = {"kind": "subagent"}
    with pytest.raises(DeepSeekError) as exc:
        Bridge.rename(bridge, "sid", "新名")
    assert exc.value.status == 400
    bridge.client.call.assert_not_called()


def test_capabilities():
    for app in ("codex", "deepseek", "claude", "antigravity"):
        assert registry.get(app).can("rename") == (app in ("codex", "deepseek"))
