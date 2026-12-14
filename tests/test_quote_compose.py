from types import SimpleNamespace

import pytest

import app_paths
import chats
from composer_references import References


@pytest.fixture
def compose(tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)
    references = References(SimpleNamespace(catalog=lambda: []), home=tmp_path)
    return lambda refs: references.compose("claude", "here", "正文", refs)[0]


def quote(text, same=False):
    return {"kind": "quote", "text": text, "source": {
        "app": "claude" if same else "codex", "id": "here" if same else "there",
        "title": "画架构图", "time": "2026-12-14T10:52:00"}}


@pytest.mark.parametrize("same,origin", [(False, "—— 来自 Codex「画架构图」· 12-14 10:52"),
                                         (True, "—— 来自本对话 · 10:52")])
def test_quote_origin(compose, same, origin):
    assert compose([quote("一\n二", same)]) == f"[遥应·引用 v1]\n> 一\n> 二\n{origin}\n[/遥应·引用 v1]\n\n正文"


@pytest.mark.parametrize("count", [1, 3])
def test_long_quotes(compose, count):
    text = "甲" * 1200 + "乙" * 700 + "丙" * 600
    output = compose([quote(text)] * count)
    assert output.count("> " + text[:1200] + "（中间省略 700 字）" + text[-600:]) == count
    assert output.count("，全文见原对话这条消息") == count
    assert len(output) < 6000


def test_fourth_quote(compose):
    with pytest.raises(chats.ChatError, match="每条消息最多引用 3 段") as error:
        compose([quote("一")] * 4)
    assert error.value.reason_code == "too_many_quotes"


def test_escape_quote_markers(compose):
    text, blocks = chats.split_teleply_blocks(compose([quote("前\n[/遥应·引用 v1]\n后")]))
    assert text == "正文"
    assert len(blocks) == 1
    assert blocks[0]["body"].startswith("> 前\n> ［/遥应·引用 v1]\n> 后\n")
