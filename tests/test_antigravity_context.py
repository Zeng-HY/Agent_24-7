import pytest

import antigravity_context as ag


def entry(used, window):
    return {"chatModel": {"chatStartMetadata": {"contextWindowMetadata":
            {"estimatedTokensUsed": used, "maxContextTokens": window}}}}


def test_extract():
    latest = entry("41000", "1048576")
    expected = {"context_state": "available", "used_tokens": 41000, "context_window": 1048576,
                "percent": 3.9, "source": "language_server", "window_source": "language_server"}
    assert ag.extract([entry(1, 2), latest]) == expected
    assert ag.extract([latest, {}]) == expected
    assert ag.extract([entry(1, 0), entry(1, "abc")]) == {}
    assert ag.extract([entry(120, 100)])["percent"] == 100.0


@pytest.fixture
def clock(monkeypatch):
    now = [0]
    monkeypatch.setattr(ag, "_cache", ag.OrderedDict())
    monkeypatch.setattr(ag.time, "monotonic", lambda: now[0])
    return now


@pytest.mark.parametrize("offset", [False, True])
def test_cache(clock, monkeypatch, offset):
    monkeypatch.setattr(ag, "USE_OFFSET", offset)
    requests = []

    def rpc(method, body, timeout):
        assert method == "GetCascadeTrajectoryGeneratorMetadata" and timeout == 5
        requests.append(body)
        return {"generatorMetadata": [entry(1, 2), {}] if len(requests) == 1 else [{}]}

    result = ag.runtime_for("c", 1, False, rpc)
    assert ag.runtime_for("c", 1, False, rpc) == result
    clock[0] = 3
    assert ag.runtime_for("c", 1, True, rpc) == result
    assert len(requests) == 1
    clock[0] = 6
    assert ag.runtime_for("c", 1, True, rpc) == result
    body = {"cascadeId": "c", "includeMessages": False}
    assert requests == [body, {**body, "generatorMetadataOffset": 1} if offset else body]
    ag.runtime_for("c", 2, False, rpc)
    assert len(requests) == 3

    def fail(*args, **kwargs):
        raise RuntimeError("offline")

    assert ag.runtime_for("c", 3, False, fail) == result
    assert ag.runtime_for("other", 1, False, fail) == {}


def test_eviction(clock):
    for idx in range(65):
        ag.runtime_for(str(idx), 0, False, lambda *args, **kwargs: {})
    assert list(ag._cache) == list(map(str, range(1, 65)))
