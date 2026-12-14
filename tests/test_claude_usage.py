import json
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import claude_usage as usage


NOW = 1900000000000
UTIL = dict(five_hour=None, seven_day=dict(utilization=10, resets_at="2030-01-05T07:00:00+00:00"),
            limits=[dict(kind="weekly_all", group="weekly", percent=10, percent_precise=10.4,
                         is_active=True, resets_at="2030-01-05T07:00:00.472526+00:00"),
                    dict(kind="weekly_scoped", group="weekly", percent=0, is_active=False,
                         scope=dict(model=dict(display_name="Fable")))],
            extra_usage=dict(is_enabled=False, utilization=None))


def cache_data(age=60000, owner="acct-test-0001", util=UTIL):
    return dict(oauthAccount=dict(accountUuid="acct-test-0001"), projects={"secret-project": {}},
                cachedUsageUtilization=dict(fetchedAtMs=NOW-age, accountUuid=owner, utilization=util))


def test_weekly():
    rows = usage.windows_from(UTIL)
    assert [(w["name"], w["kind"], w["minutes"], w["used_percent"], w["active"]) for w in rows] == [
        ("每周（全部模型）", "weekly", 10080, 10, True), ("每周（Fable）", "weekly", 10080, 0, False)]
    assert rows[0]["resets_at"] == 1893826800


def test_other_windows():
    rows = usage.windows_from(dict(limits=[
        dict(kind="monthly_x", group="monthly", percent=5, is_active=False),
        dict(kind="five_hour", group="session", percent=62), dict(percent=True), {}]))
    assert [(w["kind"], w["minutes"], w["name"], w["used_percent"]) for w in rows] == [
        ("5h", 300, "5 小时", 62), ("other", 0, "monthly_x", 5)]


def test_legacy():
    rows = usage.windows_from(dict(five_hour=dict(utilization=10.6), seven_day=dict(utilization_precise=12.1)))
    assert [(w["kind"], w["name"], w["used_percent"]) for w in rows] == [("5h", "5 小时", 11), ("weekly", "每周", 12)]


def test_backend():
    assert usage.from_get_usage({}) == dict(source="backend", windows=[], text="", extra_usage=None,
                                            subscription_type="", minimized=False)
    result = usage.from_get_usage(dict(rate_limits=UTIL, subscription_type="max"))
    assert result["text"] == "每周（全部模型） 10%" and result["subscription_type"] == "max"
    assert result["extra_usage"] == {"enabled": False, "used_percent": None}


def test_cache(tmp_path, monkeypatch):
    path = tmp_path / "cache.json"
    path.write_text(json.dumps(cache_data()))
    original = Path.read_text
    calls = []

    def read(path, **kwargs):
        calls.append(path)
        return original(path, **kwargs)

    monkeypatch.setattr(Path, "read_text", read)
    for _ in range(2):
        result = usage.from_cache(path, NOW)
        assert result["available"] and result["source"] == "cache" and result["as_of"] == NOW - 60000
        assert len(result["windows"]) == 2
        for key in ("acct-test-0001", "secret-project", "oauthAccount"):
            assert key not in json.dumps(result)
    assert calls == [path]
    path.write_text(json.dumps(cache_data(age=0), indent=2))
    assert usage.from_cache(path, NOW)["as_of"] == NOW
    assert calls == [path, path]


@pytest.mark.parametrize("data", [None, "{", cache_data(owner="different"), cache_data(age=usage.STALE_MS+1),
                                  cache_data(age=-120000), cache_data(util={})])
def test_invalid(tmp_path, data):
    path = tmp_path / "cache.json"
    if data is not None:
        path.write_text(data if isinstance(data, str) else json.dumps(data))
    assert usage.from_cache(path, NOW) is None


@pytest.fixture
def service(tmp_path, monkeypatch):
    path = tmp_path / "cache.json"
    monkeypatch.setattr(usage, "CACHE_FILE", path)
    monkeypatch.setattr(usage, "_last_probe", [None])
    monkeypatch.setattr(usage.time, "time", lambda: NOW / 1000)
    monkeypatch.setattr(usage.time, "monotonic", lambda: 10)
    return SimpleNamespace(claude_sdk=Mock(), desktop=Mock()), path


def test_fresh(service):
    svc, path = service
    path.write_text(json.dumps(cache_data()))
    assert usage.read(svc, False)["source"] == "cache"
    svc.claude_sdk.probe_usage.assert_not_called()


def test_probe_gap_and_live(service):
    svc, path = service
    path.write_text(json.dumps(cache_data(age=20*60000)))
    probe = svc.claude_sdk.probe_usage
    probe.return_value = {"available": True}
    assert usage.read(svc, False) == probe.return_value
    assert usage.read(svc, False)["source"] == "cache"
    probe.assert_called_once_with(live=False)
    assert usage.read(svc, True) == probe.return_value
    probe.assert_called_with(live=True)


def test_probe_error(service):
    svc, path = service
    path.write_text(json.dumps(cache_data(age=20*60000)))
    svc.claude_sdk.probe_usage.side_effect = OSError()
    assert usage.read(svc, False)["source"] == "cache"


def test_desktop(service):
    svc, _ = service
    svc.claude_sdk.probe_usage.return_value = {"available": False}
    assert usage.read(svc, False) is svc.desktop.run.return_value
    assert usage.read(SimpleNamespace(), False) == {"available": False, "reason": usage.UNAVAILABLE}
