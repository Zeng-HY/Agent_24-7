"""Test isolation: never probe the host PC's live Codex named pipes or ~/.codex during tests."""
from __future__ import annotations

import pytest


@pytest.fixture(autouse=True)
def _isolate_codex_pipes(monkeypatch, tmp_path):
    import codex_apptools
    import codex_hooks

    monkeypatch.setattr(codex_apptools, "_list_pipes", lambda: ["codex-ipc"])
    codex_apptools.reset_route_cache()
    codex_hooks.reset_trust_cache()
    codex_apptools.set_default_data_dir_override(tmp_path / "isolated-codex-data")
    codex_hooks.set_default_codex_home_override(tmp_path / "isolated-codex-home")
    yield
    codex_apptools.reset_route_cache()
    codex_hooks.reset_trust_cache()
    codex_apptools.set_default_data_dir_override(None)
    codex_hooks.set_default_codex_home_override(None)


@pytest.fixture(autouse=True)
def _isolate_antigravity_home(monkeypatch, tmp_path):
    """Antigravity is really installed on this PC: tests read an empty folder, never its conversations."""
    import machines
    from agents import antigravity

    monkeypatch.setattr(machines, "HOME", tmp_path / "isolated-antigravity-home")
    antigravity.reset()
    yield
    antigravity.reset()


@pytest.fixture(autouse=True)
def _desktop_unlocked(monkeypatch):
    """Tests never depend on whether this PC happens to be locked while they run."""
    import claude_headless
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: False)
