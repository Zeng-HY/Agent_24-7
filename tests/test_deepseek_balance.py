from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import deepseek_balance as ds


@pytest.fixture
def reader(monkeypatch):
    now = [0]
    client = Mock()
    bridge = SimpleNamespace(client=client)
    monkeypatch.setattr(ds, "_cache", {"at": None, "good": None, "result": None})
    monkeypatch.setattr(ds.time, "monotonic", lambda: now[0])
    return bridge, now


@pytest.mark.parametrize("value, reason", [
    (None, "DeepSeek 没有登录开放平台账号，读不到余额"),
    ({"status": "failed"}, "DeepSeek 余额暂时读不到"),
])
def test_unavailable(reader, value, reason):
    bridge, _ = reader
    bridge.client.call.return_value = value
    result = ds.read(bridge)
    assert result["available"] is False and result["reason"] == reason
    bridge.client.call.assert_called_once_with("account/getBalance", {"client": ds.client_meta()})


def test_wallets_and_stale(reader):
    bridge, now = reader
    bridge.client.call.return_value = {
        "status": "ready", "value": [{"currency": "CNY", "balance": n} for n in ("12.345", "1e3", 12)],
        "bonusWallets": [{"currency": "CNY", "balance": "0"}, {"currency": "USD", "balance": "5"}]}
    good = ds.read(bridge)
    assert good["available"]
    assert good["wallets"] == [{"kind": "normal", "currency": "CNY", "balance": "12.345"},
                               {"kind": "bonus", "currency": "USD", "balance": "5"}]
    bridge.client.call.side_effect = ds.DeepSeekError("offline")
    now[0] = 301
    assert ds.read(bridge) == {**good, "stale": True}


def test_cache(reader):
    bridge, now = reader
    bridge.client.call.side_effect = OSError("offline\nsecond line")
    for tick, live, calls in [(0, False, 1), (100, False, 1), (301, False, 2),
                              (311, True, 2), (341, True, 3)]:
        now[0] = tick
        result = ds.read(bridge, live)
        assert result["reason"] == "offline" and not result["available"]
        assert bridge.client.call.call_count == calls
