import threading
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import claude_headless
import codex_control
from test_sidechat_carry import scene, headless, create


def side(server, **options):
    return create(server, parent=dict(app="claude", id="p"), app="claude", **options)


def test_claude_side_chat_carries_summary(scene, headless):
    server, digest = scene
    result = side(server, mode="side_chat", carry="smart")
    assert headless.call_args.kwargs["context"].startswith("[遥应·侧边提问 v1]")
    digest.for_target.assert_called_once_with("claude", "p", "claude", "", "smart")
    assert result["carry"]["mode"] == "smart"


def test_claude_side_chat_without_carry(scene, headless):
    server, digest = scene
    assert "carry" not in side(server)
    assert headless.call_args.kwargs["context"] == ""
    digest.for_target.assert_not_called()


def test_claude_fork_stays_native(scene, headless):
    server, digest = scene
    side(server, mode="fork", carry="smart")
    assert headless.call_args.kwargs["context"] == ""
    digest.for_target.assert_not_called()


def test_claude_side_chat_first_images(scene, headless):
    server, _ = scene
    server.codex.attachment.side_effect = lambda ident, owner: dict(id=ident, path="示例.png", original_size=10)
    side(server, draft_id="a"*32, attachments=["b"*32])
    server.codex.attachment.assert_called_once_with("b"*32, "new:" + "a"*32)
    assert [m["id"] for m in headless.call_args.kwargs["images"]] == ["b"*32]
    assert server.codex._write_meta.call_args.args[0]["used"] is True


def test_claude_fork_images_refused(scene, headless):
    with pytest.raises(ValueError, match="此侧聊方式暂不支持首条附图"):
        side(scene[0], mode="fork", draft_id="a"*32, attachments=["b"*32])
    headless.assert_not_called()


def test_missing_image_stops_creation(scene, headless):
    server, _ = scene
    server.codex.attachment.side_effect = codex_control.ControlError("图片已移除或不存在", 404)
    with pytest.raises(ValueError, match="图片已移除或不存在，侧边对话没有创建"):
        side(server, draft_id="a"*32, attachments=["b"*32])
    headless.assert_not_called()


def test_too_large_images(scene, headless):
    server, _ = scene
    server.codex.attachment.return_value = dict(original_size=30 << 20)
    with pytest.raises(ValueError, match="图片合计不能超过 50 MB"):
        side(server, draft_id="a"*32, attachments=["b"*32, "c"*32])
    headless.assert_not_called()


@pytest.fixture
def launch(monkeypatch, tmp_path):
    monkeypatch.setattr(claude_headless, "find_claude_exe", lambda: "claude.exe")
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: True)
    monkeypatch.setattr(claude_headless, "transcript_path_for", lambda *args: tmp_path / "transcript")
    monkeypatch.setattr(claude_headless, "write_session_index", Mock())
    return lambda images: claude_headless.create_sidechat_headless(
        SimpleNamespace(), parent_item=None, parent_id="", cwd=str(tmp_path), text="示例", images=images)


def test_headless_builds_image_message_first(launch, monkeypatch):
    class Captured(Exception):
        pass

    message = Mock(side_effect=Captured)
    monkeypatch.setattr(claude_headless, "build_stream_user_message", message)
    with pytest.raises(Captured):
        launch([{"path": "x"}])
    assert message.call_args.args[1] == [{"path": "x"}]
    claude_headless.write_session_index.assert_not_called()


def test_headless_waits_with_images(launch, monkeypatch):
    monkeypatch.setattr(claude_headless, "build_stream_user_message", Mock(return_value={}))
    monkeypatch.setattr(claude_headless, "_spawn_turn", Mock(return_value=(None, [], threading.Event(), None)))
    wait = Mock()
    monkeypatch.setattr(claude_headless, "_wait_transcript_delivery", wait)
    launch([{"path": "x"}])
    assert wait.call_args.args[3] is True
    launch([])
    assert wait.call_args.args[3] is False
