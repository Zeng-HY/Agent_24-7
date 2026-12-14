import json
from pathlib import Path

import pytest

import claude_context as context


@pytest.fixture
def catalog(tmp_path):
    config = dict(models=[
        dict(id="claude-test-1", runtime=dict(max_input_tokens=300000)),
        dict(id="claude-haiku-4-5-20251001", runtime=dict(max_input_tokens=200000))],
        provider_alias_targets={"opus": {"default": "claude-test-1"}})
    (tmp_path / "x-cc.json").write_text(json.dumps({"catalog": {"config": config}}), encoding="utf-8")
    return tmp_path


def test_suffix(catalog):
    assert context.window_for("claude-opus-5-5[1m]", catalog) == (1000000, "suffix")


@pytest.mark.parametrize("bad_file", [False, True])
def test_catalog(catalog, bad_file):
    if bad_file:
        (catalog / "y-cc.json").write_text("{")
    for model in ("claude-test-1", "opus"):
        assert context.window_for(model, catalog) == (300000, "catalog")
    assert context.window_for("claude-haiku-4-5", catalog) == (200000, "catalog")


def test_table(tmp_path):
    for model in ("claude-opus-5-5", "claude-fable-5-2", "claude-opus-4-7"):
        assert context.window_for(model, tmp_path) == (1000000, "table")
    for model in ("claude-opus-4-6", "claude-opus-50", "gpt-5"):
        assert context.window_for(model, tmp_path) == (200000, "default")


def test_cache(catalog, monkeypatch):
    path = catalog / "x-cc.json"
    modified = path.read_text().replace("300000", "4000000")
    calls = []
    original = Path.read_text

    def read(path, **kwargs):
        calls.append(path)
        return original(path, **kwargs)

    monkeypatch.setattr(Path, "read_text", read)
    for _ in range(2):
        assert context.window_for("opus", catalog) == (300000, "catalog")
    assert calls == [path]
    path.write_text(modified)
    assert context.window_for("opus", catalog) == (4000000, "catalog")
    assert calls == [path, path]


def test_context(tmp_path):
    assert context.context_of("claude-opus-5-5", 158379, tmp_path) == dict(
        context_window=1000000, percent=16, window_source="table")


def test_apply(catalog):
    base = dict(model="claude-haiku-4-5-20251001", used_tokens=167000, context_state="partial")
    out = base.copy()
    assert context.apply(out, catalog) is out
    assert out == dict(base, percent=84, context_window=200000, window_source="catalog", context_state="available")
    for out in (dict(base, used_tokens=None), dict(base, used_tokens=True), dict(base, context_state="waiting"),
                {"used_tokens": 1, "context_state": "partial"}):
        before = out.copy()
        assert context.apply(out, catalog) is out and out == before
