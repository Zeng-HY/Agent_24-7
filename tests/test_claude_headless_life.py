import json
import subprocess
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

import app_paths
import chats
import claude_headless as head
from agents.claude import _child_details


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)
    for key, value in [("_ACTIVE_CLIS", set()), ("_ACTIVE_PIDS", set()), ("_ACTIVE_PROCS", {}), ("_NEXT_TURN_CTX", {})]:
        monkeypatch.setattr(head, key, value)


def register(proc):
    head._ACTIVE_PROCS["c"] = proc
    head._ACTIVE_CLIS.add("c")
    head._ACTIVE_PIDS.add(proc.pid)


def test_poll():
    register(SimpleNamespace(pid=123, poll=lambda:None))
    assert head.is_busy_headless(" C ")
    head._ACTIVE_PROCS["c"].poll = lambda:0
    assert not head.is_busy_headless("C")
    assert not any((head._ACTIVE_CLIS, head._ACTIVE_PIDS, head._ACTIVE_PROCS))


def test_inherited_pipe(tmp_path):
    import os
    import signal
    pidfile = tmp_path / "pid"
    script = tmp_path / "parent.py"
    script.write_text("import subprocess,sys\nfrom pathlib import Path\n"
                      "p=subprocess.Popen([sys.executable,'-c','import time;time.sleep(30)'],stdout=sys.stdout)\n"
                      "Path(sys.argv[1]).write_text(str(p.pid))",encoding="utf8")
    with subprocess.Popen([sys.executable, str(script), str(pidfile)], stdout=subprocess.PIPE) as proc:
        try:
            register(proc)
            proc.wait(timeout=5)
            start = time.monotonic()
            assert not head.is_busy_headless("c")
            assert time.monotonic() - start < 1
        finally:
            if pidfile.exists():
                os.kill(int(pidfile.read_text()), signal.SIGTERM)


def enqueue(server, i):
    return head.enqueue_next_turn(server, {}, "c", "tid", str(i), [{"name":"test"}] if i==1 else [], str(i))


def test_queue(monkeypatch):
    finished = threading.Event()
    receipts = []
    def finish(rid, result):
        receipts.append(rid)
        if len(receipts) == 2:
            finished.set()
    server = SimpleNamespace(codex=SimpleNamespace(_finish=finish))
    calls = []
    def send(handler, item, tid, text, images, body, **kw):
        calls.append((text, images, body["request_id"]))
        return {"ok":True}
    monkeypatch.setattr(head,"send_existing_headless",send)
    for i in range(10):
        assert enqueue(server,i) == i+1
    assert enqueue(server,1) == 10
    with pytest.raises(chats.InputNotSubmitted):
        enqueue(server,10)
    for i in range(2,10):
        assert head.cancel_next_turn("c",str(i))
    assert len(json.loads(head._queue_path("c").read_bytes())["items"]) == 2
    head._flush_next_turn("c")
    head._flush_next_turn("c")
    assert finished.wait(2)
    assert calls == [("0\n\n1",[{"name":"test"}],"0")]


def test_restart():
    errors = {}
    server = SimpleNamespace(codex=SimpleNamespace(_finish=errors.__setitem__))
    enqueue(server,0)
    assert head.drop_stale_next_turns(server) == 1
    assert errors["0"]["last_error_code"] == "serve_restarted"
    assert not head._queue_path("c").exists()


def test_child(monkeypatch,tmp_path):
    log=tmp_path/"agent-1.jsonl"
    log.write_text("{}")
    monkeypatch.setattr(chats,"parse_claude",lambda *args, **kwargs:([], {"running":True}))
    assert _child_details(log,(2,1),None,False)[3]["status"]=="stopped"
    assert _child_details(log,(2,1),None,True)[3]["running"]
