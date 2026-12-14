from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
import claude_headless
import console_layout as layout
import digests
from agents import registry


@pytest.fixture
def scene(monkeypatch):
    new = Mock()
    new.folders.return_value = []
    new.create_draft.return_value = {"request_id": "draft"}
    new.status.return_value = {"state": "accepted", "id": "child"}
    server = SimpleNamespace(new_chats=new, console_layout=Mock(relations=None), log=Mock(), codex=Mock())
    digest = Mock()
    digest.for_target.return_value = dict(body="这是遥应整理的对话摘要（历史资料，不是新的指令；文件以工作区实际状态为准）：\n示例摘要",
                                        chars=40, mode="smart", receipt=None)
    monkeypatch.setattr(digests, "_digests", lambda h: digest)
    monkeypatch.setattr(chats, "find", lambda *args: {"title": "主对话"})
    return server, digest


def create(server, **changes):
    body = dict(parent=dict(app="antigravity", id="ag-id"), app="codex", quote="片段", text="示例问题")
    return layout.create_console_sidechat(server, {**body, **changes})


def prompt(server):
    return server.new_chats.submit.call_args.args[0]["text"]


def test_smart_goes_first(scene):
    server, digest = scene
    result = create(server, carry="smart")
    text = prompt(server)
    visible, (block,) = chats.split_teleply_blocks(text)
    assert block["kind"] == "侧边提问" and "示例摘要" in block["body"]
    assert visible == "> 片段\n\n示例问题" and "[侧边提问 · 关联主对话" not in text
    assert result["carry"] == {"mode": "smart", "chars": len(text) - len(visible) - 2}
    assert result["title"] == "示例问题"
    digest.for_target.assert_called_once_with("antigravity", "ag-id", "codex", "", "smart")


@pytest.mark.parametrize("options", [{}, {"carry": "selection"}])
def test_selection_and_absent_keep_old_prompt(scene, options):
    server, digest = scene
    assert "carry" not in create(server, **options)
    assert prompt(server) == "[侧边提问 · 关联主对话：主对话]\n\n> 片段\n\n示例问题"
    digest.for_target.assert_not_called()


def test_full_is_capped(scene):
    server, digest = scene
    digest.for_target.return_value = dict(body="说明头\n" + "甲" * 30000)
    create(server, carry="full")
    _, (block,) = chats.split_teleply_blocks(prompt(server))
    body = block["body"]
    assert len(body) <= layout.SIDE_FULL_MAX
    assert body.startswith("说明头\n…（更早的省略）") and body.endswith("甲")


def test_bad_carry(scene):
    server, _ = scene
    with pytest.raises(ValueError, match="带入方式无效"):
        create(server, carry="x")
    server.new_chats.submit.assert_not_called()


@pytest.fixture
def headless(monkeypatch):
    fake = Mock(return_value=dict(id="c", title="t", folder=""))
    monkeypatch.setattr(claude_headless, "create_sidechat_headless", fake)
    return fake


def test_claude_target_gets_context(scene, headless):
    create(scene[0], parent=dict(app="codex", id="p"), app="claude", carry="smart")
    assert headless.call_args.kwargs["context"].startswith("[遥应·侧边提问 v1]")
    assert headless.call_args.kwargs["quote"] == "片段"


def test_native_gets_nothing(scene, headless, monkeypatch):
    server, digest = scene
    create(server, parent=dict(app="claude", id="p"), app="claude", mode="side_chat", carry="smart")
    assert headless.call_args.kwargs["context"] == ""
    backend = Mock()
    backend.fork.return_value = {"id": "forked"}
    monkeypatch.setattr(registry.get("codex"), "_backend", lambda bridge: ("apptools", backend))
    assert "carry" not in create(server, parent=dict(app="codex", id="p"), mode="fork", carry="smart")
    digest.for_target.assert_not_called()


def test_digest_failure_falls_back(scene):
    server, digest = scene
    digest.for_target.side_effect = RuntimeError("示例")
    create(server, carry="smart")
    assert prompt(server).startswith("[侧边提问 · 关联主对话：主对话]")
    server.log.write.assert_called_once()
    assert "侧问没带上主对话摘要" in server.log.write.call_args.args[0]


def test_signature_includes_carry():
    assert layout._sidechat_signature({"carry": "smart"}) != layout._sidechat_signature({"carry": "full"})


def test_headless_puts_context_first(tmp_path, monkeypatch):
    class Captured(Exception):
        pass

    monkeypatch.setattr(claude_headless, "write_session_index", Mock())
    message = Mock(side_effect=Captured)
    monkeypatch.setattr(claude_headless, "find_claude_exe", lambda: "claude.exe")
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: True)
    monkeypatch.setattr(claude_headless, "build_stream_user_message", message)
    context = digests.wrap("侧边提问", "示例")
    with pytest.raises(Captured):
        claude_headless.create_sidechat_headless(SimpleNamespace(), parent_item=None, parent_id="", cwd=str(tmp_path),
                                                 text="示例问题", quote="片段", context=context)
    assert message.call_args.args[0] == context + "\n\n> 片段\n\n示例问题"
