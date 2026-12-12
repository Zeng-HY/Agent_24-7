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
