import json
import os
import sys
import time
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import claude_headless as headless
from agents.claude import ClaudeAgent


FAKE = r'''
import json
import os
import sys
import threading
from pathlib import Path

flag = "--session-id" if "--session-id" in sys.argv else "--resume"
cli = sys.argv[sys.argv.index(flag) + 1]
directory = Path(cli) / "subagents"

def reply():
    print(json.dumps({"type": "assistant", "message": {"content": "ok"}}), flush=True)
    print(json.dumps({"type": "result", "is_error": False}), flush=True)

def report():
    for meta in directory.glob("*.meta.json"):
        meta.write_text('{"finished":true}')
    reply()

for line in sys.stdin:
    msg = json.loads(line)
    with Path(cli + ".jsonl").open("a", encoding="utf8") as out:
        print(json.dumps(msg), file=out)
    if "BG2" in str(msg):
        directory.mkdir(parents=True, exist_ok=True)
        for i in range(2):
            log = directory / f"agent-{i}.jsonl"
            log.write_text("{}")
            log.with_suffix(".meta.json").write_text("{}")
        timer = threading.Timer(float(os.environ["FAKE_BG_SECONDS"]), report)
        timer.daemon = True
        timer.start()
    reply()
'''


@pytest.fixture
def runner(tmp_path, monkeypatch):
    script = tmp_path / "fake_claude.py"
    script.write_text(FAKE, encoding="utf8")
    original = headless.subprocess.Popen
    spawned = []

    def popen(args, **kwargs):
        proc = original([sys.executable, str(script), *args[1:]], **kwargs)
        spawned.append(proc)
        return proc

    monkeypatch.setattr(headless.subprocess, "Popen", popen)
    monkeypatch.setenv("FAKE_BG_SECONDS", "2")
    monkeypatch.setattr(headless, "KEEP_SWEEP_SECONDS", 0.5)
    monkeypatch.setattr(headless, "_KEEP", [True])

    def start(key="first", message="BG2"):
        proc, errors, exited, result = headless._spawn_turn(
            script, cli_id=key, cwd=str(tmp_path), resume=False,
            user_msg=headless.build_stream_user_message(message), write_index=False,
            keep_open=headless.keep_enabled(), tpath=tmp_path / (key + ".jsonl"))
        assert result.wait(3), errors
        until(lambda: not headless.is_busy_headless(key))
        return proc

    yield SimpleNamespace(start=start, processes=spawned, path=tmp_path)
    for proc in spawned:
        if proc.poll() is None:
            proc.terminate()
        proc.wait(3)


def until(check, timeout=3):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if check():
            return
        time.sleep(.02)
    assert check()


def test_no_children(runner):
    assert runner.start(message="hi").wait(3) == 0
    assert not headless._KEEPERS


def test_children_and_report(runner, monkeypatch):
    proc = runner.start()
    monkeypatch.setattr(headless.chats, "find", lambda *a: {"cli": "first"})
    monkeypatch.setattr(headless.chats, "conv_path", lambda item: runner.path / "first.jsonl")
    assert headless.keeper_fields("local_first") == {"background_tasks": 2, "keeper": True}
    assert proc.poll() is None and not headless.is_busy_headless("first")
    assert proc.wait(10) == 0
    assert headless.open_subagents(runner.path / "first.jsonl") == 0


def test_send_existing(runner, monkeypatch):
    proc = runner.start()
    path = runner.path / "first.jsonl"
    monkeypatch.setattr(headless, "find_claude_exe", lambda: runner.path / "fake.exe")
    monkeypatch.setattr(headless, "can_run_headless", lambda: True)
    monkeypatch.setattr(headless, "desktop_occupied_cli_ids", set)
    monkeypatch.setattr(headless, "_turn_flags", lambda *a: (None, None, None))
    monkeypatch.setattr(headless.chats, "conv_path", lambda item: path)
    result = headless.send_existing_headless(SimpleNamespace(), {"cli": "first", "cwd": str(runner.path),
        "headless": True}, "local_first", "second", [], {})
    assert result["delivered"] and runner.processes == [proc]
    assert "second" in path.read_text()


def test_disabled(runner):
    headless.set_keep_enabled(False)
    assert runner.start().wait(3) == 0


def test_limit(runner, monkeypatch):
    monkeypatch.setenv("FAKE_BG_SECONDS", "60")
    procs = [runner.start(str(i)) for i in range(4)]
    assert procs[0].wait(headless.KEEP_CLOSE_WAIT + 3) == 0
    assert all(p.poll() is None for p in procs[1:])


def test_sweep(runner, monkeypatch):
    monkeypatch.setenv("FAKE_BG_SECONDS", "60")
    proc = runner.start()
    for meta in (runner.path / "first/subagents").glob("*.meta.json"):
        meta.write_text('{"finished":true}')
    assert proc.wait(3) == 0


def test_child_count(tmp_path):
    directory = tmp_path / "session/subagents"
    directory.mkdir(parents=True)
    for name, meta in [("done", '{"finished":true}'), ("old", "{}"), ("broken", "{")]:
        log = directory / ("agent-" + name + ".jsonl")
        log.touch()
        log.with_suffix(".meta.json").write_text(meta)
        if name == "old":
            old = time.time() - 21 * 60
            os.utime(log, (old, old))
    assert headless.open_subagents(tmp_path / "session.jsonl") == 1


def test_stop(runner):
    proc = runner.start()
    assert headless.stop_headless("first")
    proc.wait(3)
    assert "first" not in headless._KEEPERS


def test_keeper_routes(monkeypatch):
    import remote
    save = Mock()
    monkeypatch.setattr(remote, "save_config", save)
    monkeypatch.setattr(headless, "_KEEP", [True])
    handler = SimpleNamespace(cfg={}, _json=lambda data, status=200: (status, data))
    agent = ClaudeAgent()
    assert agent.http_get(handler, "keeper") == (200, {"keep_for_subagents": True})
    assert agent.http_post(handler, "keeper", {"keep_for_subagents": "no"}) == (400, {"error": "开关值无效"})
    assert agent.http_post(handler, "keeper", {"keep_for_subagents": False}) == (200, {"keep_for_subagents": False})
    assert not headless.keep_enabled()
    save.assert_called_once_with({"claude_keep_for_subagents": False})

