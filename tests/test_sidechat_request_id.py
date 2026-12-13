from concurrent.futures import ThreadPoolExecutor
import threading
from unittest.mock import Mock

import pytest

import chats
import console_layout as layout


RID = "a" * 32


@pytest.fixture
def create(monkeypatch):
    fake = Mock(return_value={"id": "new"})
    monkeypatch.setattr(layout, "_SIDECHAT_REQUESTS", {})
    monkeypatch.setattr(layout, "_create_console_sidechat", fake)
    return fake


def submit(**fields):
    return layout.create_console_sidechat(None, fields)


def test_optional(create):
    submit()
    submit()
    assert create.call_count == 2


def test_replay_and_conflict(create):
    first = submit(request_id=RID)
    assert submit(request_id=RID) == dict(first, repeated=True)
    with pytest.raises(ValueError, match="^此请求已经提交，不能用同一编号发送不同内容$"):
        submit(request_id=RID, text="different")
    assert create.call_count == 1


@pytest.mark.parametrize("value", ["abc", 123, RID.upper()])
def test_format(create, value):
    with pytest.raises(ValueError, match="^请求编号格式不对，尚未创建侧边对话$"):
        submit(request_id=value)
    create.assert_not_called()


def test_safe_retry(create):
    create.side_effect = [chats.InputNotSubmitted("x"), {"id": "new"}]
    with pytest.raises(chats.InputNotSubmitted, match="^x$"):
        submit(request_id=RID)
    assert submit(request_id=RID) == {"id": "new"}
    assert create.call_count == 2


def test_uncertain(create):
    create.side_effect = TimeoutError("t")
    for _ in range(2):
        with pytest.raises(TimeoutError, match="^t$") as raised:
            submit(request_id=RID)
        assert raised.value is create.side_effect
    assert create.call_count == 1


@pytest.mark.parametrize("timeout", [False, True])
def test_inflight(create, monkeypatch, timeout):
    entered, release = threading.Event(), threading.Event()

    def blocked(*args):
        entered.set()
        assert release.wait(5)
        return {"id": "new"}

    create.side_effect = blocked
    with ThreadPoolExecutor(2) as pool:
        first = pool.submit(submit, request_id=RID)
        assert entered.wait(5)
        if timeout:
            monkeypatch.setattr(layout, "SIDECHAT_REQUEST_WAIT", 0.2)
        waiting = threading.Event()
        done = layout._SIDECHAT_REQUESTS[RID]["done"]
        wait = done.wait

        def observed_wait(seconds):
            waiting.set()
            return wait(seconds)

        monkeypatch.setattr(done, "wait", observed_wait)
        second = pool.submit(submit, request_id=RID)
        try:
            assert waiting.wait(3)
            if timeout:
                with pytest.raises(TimeoutError, match="^上一次同样的请求还在创建，请稍后再看$"):
                    second.result(3)
        finally:
            release.set()
        assert first.result() == {"id": "new"}
        if not timeout:
            assert second.result() == {"id": "new", "repeated": True}
    assert create.call_count == 1


def test_expiry(create, monkeypatch):
    monkeypatch.setattr(layout, "SIDECHAT_REQUEST_TTL", 0)
    for rid in (RID, "b" * 32, RID):
        assert submit(request_id=rid) == {"id": "new"}
    assert create.call_count == 3


def test_replay_cannot_change_images(create):
    submit(request_id=RID, draft_id="b"*32, attachments=["img"])
    with pytest.raises(ValueError, match="不同内容"):
        submit(request_id=RID, draft_id="b"*32, attachments=["other"])
    create.assert_called_once()


def test_ag_to_codex_draft_images(monkeypatch):
    from types import SimpleNamespace
    new = Mock()
    new.folders.return_value = []
    new.status.return_value = {"state": "accepted", "id": "child"}
    server = SimpleNamespace(new_chats=new, console_layout=Mock(), delegations=Mock())
    monkeypatch.setattr(chats, "find", lambda *args: {"title": "主对话"})
    data = dict(parent={"app": "antigravity", "id": "ag-id"}, app="codex", quote="片段",
                text="", draft_id="b"*32, attachments=["img"])
    assert layout.create_console_sidechat(server, data)["id"] == "child"
    new.create_draft.assert_not_called()
    payload = new.submit.call_args.args[0]
    assert payload["request_id"] == "b"*32 and payload["attachments"] == ["img"]
    assert payload["parent"] == data["parent"] and payload["app"] == "codex"
    assert "> 片段" in payload["text"] and "请查看这些图片" in payload["text"]
    for override in ({"draft_id": ""}, {"attachments": ["img"]*2}, {"app": "claude"},
                     {"parent": {"app":"codex", "id":"one"}, "mode":"fork"}):
        with pytest.raises(ValueError):
            layout.create_console_sidechat(server, {**data, **override})
    new.submit.assert_called_once()
