"""Isolated restart tests. No real Claude conversations or Windows process discovery."""

import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from unittest.mock import Mock
import pytest
from playwright.sync_api import expect
import backend_lifecycle as lifecycle
import claude_headless as head
from test_claude_keeper import runner  # noqa: F401
from test_wave101_catalog import harness, edge  # noqa: F401

SID = "4195bbf1-54c9-41ca-9d82-29d6c3840701"
FORK = "fb86e389-65fd-4432-8f70-948eb859c57b"
TID = "local_" + SID
CLI = (
    "claude.exe -p --verbose --input-format stream-json --output-format stream-json --permission-prompts host --resume "
    + SID
)


@pytest.fixture
def guard(monkeypatch):
    for name, val in [
        ("_ACTIVE_PROCS", {}),
        ("_ACTIVE_CLIS", set()),
        ("_ACTIVE_PIDS", set()),
        ("_DRAINING", threading.Event()),
        ("_KEEPERS", {}),
        ("_NEXT_TURN_CTX", {}),
        ("_OCCUPANCY_CACHE", None),
        ("_OCCUPANCY_KIND", {}),
        ("_sweeper", None),
    ]:
        monkeypatch.setattr(head, name, val)
    monkeypatch.setattr(head, "_parent_gone", lambda pid: pid == 990)
    monkeypatch.setattr(head, "_registry_rows", lambda: ([], True))
    return head


def test_distinguish_detached_and_active_owner_with_fresh_recheck(guard, monkeypatch):
    live = [(301, 990, CLI)]
    monkeypatch.setattr(head, "_scan_claude_processes", lambda: (live[:], True))
    assert head.occupancy_problem(TID, SID)["code"] == "detached_worker"
    live[0] = (301, 991, CLI)
    assert head.occupancy_problem(TID, SID, fresh=True)["code"] == "previous_worker"
    live.clear()
    assert head.occupancy_problem(TID, SID, fresh=True) is None
    live.append((302, 1, "claude.exe --resume " + SID))
    assert head.occupancy_problem(TID, SID, fresh=True)["code"] == "open_in_window"
    monkeypatch.setattr(head, "_registry_rows", lambda: ([(302, SID, TID)], True))
    assert head.occupancy_problem(TID, SID, fresh=True)["code"] == "desktop_session"
    head._ACTIVE_PIDS.add(302)
    assert head.occupancy_problem(TID, SID, fresh=True) is None


def test_fork_reading_parent_is_not_its_writer(guard, monkeypatch):
    monkeypatch.setattr(
        head,
        "_scan_claude_processes",
        lambda: ([(123, 990, CLI + " --fork-session --session-id " + FORK)], True),
    )
    assert head.occupancy_problem(TID, SID) is None
    assert head.occupancy_problem("local_" + FORK, FORK)["code"] == "detached_worker"


def test_active_workers_do_not_get_evicted_by_keeper_limit(guard, monkeypatch):
    procs = [Mock() for _ in range(4)]
    for i, proc in enumerate(procs):
        proc.poll.return_value = None
        head._KEEPERS[str(i)] = dict(proc=proc, busy=True, used=i)
    monkeypatch.setattr(head, "KEEP_MAX", 3)
    head._enforce_limit("3")
    assert len(head._KEEPERS) == 4
    for proc in procs:
        proc.stdin.close.assert_not_called()
        proc.terminate.assert_not_called()


def test_shutdown_drains_background_work_without_dispatching_queue(guard, runner, monkeypatch):
    proc = runner.start()
    flushed = Mock()
    monkeypatch.setattr(head, "send_existing_headless", flushed)
    head._NEXT_TURN_CTX["first"] = (object(), {})
    head.begin_shutdown()
    finished = threading.Event()

    def finish():
        head.finish_shutdown()
        finished.set()

    threading.Thread(target=finish, daemon=True).start()
    assert not finished.wait(0.25)
    assert proc.poll() is None
    assert finished.wait(8)
    assert proc.poll() == 0
    flushed.assert_not_called()
    assert "first" in head._NEXT_TURN_CTX


def test_busy_worker_finishes_its_own_turn_and_new_sends_are_refused(guard):
    proc = Mock()
    proc.poll.return_value = None
    proc.wait.return_value = 0
    proc.stdin.close.side_effect = lambda: setattr(proc.poll, "return_value", 0)
    head._ACTIVE_PROCS["other"] = proc
    head._KEEPERS["other"] = dict(proc=proc, busy=True, tpath=None, turn_result=threading.Event())
    head.begin_shutdown()
    with pytest.raises(head.chats.InputNotSubmitted):
        head.send_to_keeper("other", {})
    th = threading.Thread(target=head.finish_shutdown, daemon=True)
    th.start()
    time.sleep(0.1)
    assert th.is_alive()
    proc.stdin.close.assert_not_called()
    head._turn_ended("other", proc)
    th.join(2)
    assert not th.is_alive()
    proc.stdin.close.assert_called_once()
    proc.terminate.assert_not_called()


@pytest.mark.skipif(os.name != "nt", reason="real Windows event handshake")
def test_real_parent_signal_releases_listener_while_child_can_finish(tmp_path):
    env = dict(os.environ)
    pair = lifecycle.prepare(env)
    assert pair
    code = """import time,sys
from pathlib import Path
import backend_lifecycle as lc
from threading import Event
stop,closing=Event(),Event()
class Local:
    def shutdown(self): stop.set()
signal=lc.watch(Local(),closing.set)
assert signal
print('ready',flush=True)
assert stop.wait(12) and closing.is_set()
signal()
time.sleep(0.45)
Path(sys.argv[1]).write_text('done')
"""
    target = tmp_path / "completion.txt"
    proc = subprocess.Popen(
        [sys.executable, "-B", "-c", code, str(target)],
        env=env,
        stdout=subprocess.PIPE,
        cwd=Path(lifecycle.__file__).parent,
        text=True,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    try:
        proc._teleply_shutdown = pair
        assert proc.stdout.readline().strip() == "ready"
        lifecycle.stop(proc)
        assert proc.wait(7) == 0 and target.read_text() == "done"
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(4)


def test_composer_keeps_draft_and_only_rechecks_on_request(harness):
    page = harness.page
    sent = []
    busy = dict(code="detached_worker", text="旧 Claude 后台进程仍占用此对话。草稿已保留。")
    state = dict(
        available=True,
        running=False,
        settings=dict(model="claude-opus"),
        status="idle",
        actions=[],
        queued=[],
    )

    def send(route):
        sent.append(route.request.post_data_json)
        route.fulfill(json=dict(ok=True, accepted=True, delivery_state="accepted", delivered_as="send"))

    page.route("**/api/claude/state?**", lambda r: r.fulfill(json=state))
    page.route("**/api/agents/claude/send", send)
    harness.open_chat("claude", "cl-1")
    field = page.locator("#cvText")
    field.fill("请保留这条草稿")
    page.evaluate(
        "referencesUI.addChat(cur, {app:'codex', id:'cx-2', title:'对照材料', folder:'test', updated:1})"
    )
    state["session_conflict"] = busy
    page.evaluate("() => consoleInput.main(null)")
    expect(page.locator("#claudeOwnership")).to_contain_text("旧 Claude")
    for _ in range(2):
        page.evaluate("() => consoleInput.main(null)")
    assert sent == []
    expect(field).to_have_value("请保留这条草稿")
    assert page.evaluate("referencesUI.snapshot(cur).length") == 1
    assert not page.evaluate("JSON.parse(localStorage.getItem('lbr_outbox_v1')||'[]').some(r=>r.id==='cl-1')")
    page.locator("#claudeOwnership button").click()
    expect(page.locator("#claudeOwnership button")).to_be_enabled()
    del state["session_conflict"]
    page.locator("#claudeOwnership button").click()
    expect(page.locator("#claudeOwnership")).to_be_hidden()
    assert not sent
    expect(field).to_have_value("请保留这条草稿")
    page.evaluate("() => consoleInput.main(null)")
    assert len(sent) == 1 and sent[0]["text"] == "请保留这条草稿" and len(sent[0]["references"]) == 1
    assert not harness.errors


def test_nested_workflow_holds_owner_until_terminal_marker(tmp_path):
    root = tmp_path / "session" / "subagents" / "workflows" / "wf_test"
    root.mkdir(parents=True)
    worker = root / "agent-worker.jsonl"
    worker.write_text('{"type":"api-request"}\n')
    parent = tmp_path / "session.jsonl"
    assert head.open_subagents(parent) == 1
    with worker.open("a") as f:
        f.write('{"type":"user","toolEndsTurn":true}\n')
    assert head.open_subagents(parent) == 0
    with worker.open("a") as f:
        f.write('{"type":"api-request"}\n')
    assert head.open_subagents(parent) == 1
    worker.with_suffix(".meta.json").write_text('{"finished":true}')
    assert head.open_subagents(parent) == 0


@pytest.mark.skipif(os.name != "nt", reason="Windows controller death")
def test_controller_crash_drains_child_without_a_stop_call(tmp_path):
    # Only synthetic Python processes. The simulated service has no network endpoint.
    final = tmp_path / "closed.txt"
    worker = """from pathlib import Path
import backend_lifecycle as lc
import threading,sys
quit=threading.Event()
closed=threading.Event()
class Local:
    def shutdown(self):quit.set()
ack=lc.watch(Local(),closed.set)
assert ack
print('ready',flush=True)
if quit.wait(9) and closed.is_set():
    ack()
    Path(sys.argv[1]).write_text('released')
"""
    parent = """import os,sys,subprocess
import backend_lifecycle as lc
env=dict(os.environ)
pair=lc.prepare(env)
assert pair
child=subprocess.Popen([sys.executable,'-B','-c',sys.argv[1],sys.argv[2]],env=env,text=True,stdout=subprocess.PIPE,creationflags=subprocess.CREATE_NO_WINDOW)
assert child.stdout.readline().strip()=='ready'
"""
    subprocess.run(
        [sys.executable, "-B", "-c", parent, worker, str(final)],
        check=True,
        timeout=15,
        cwd=Path(lifecycle.__file__).parent,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    end = time.monotonic() + 10
    while not final.exists() and time.monotonic() < end:
        time.sleep(0.05)
    assert final.read_text() == "released"


def test_noisy_child_cannot_stall_before_result(tmp_path, guard, monkeypatch):
    script = tmp_path / "worker.py"
    script.write_text(
        "import sys,json\nline=sys.stdin.readline()\nsys.stderr.write('d'*250000)\nsys.stderr.flush()\n"
        "print(json.dumps({'type':'result','is_error':False}),flush=True)\nsys.stdin.read()\n"
    )
    popen = subprocess.Popen
    monkeypatch.setattr(
        head.subprocess, "Popen", lambda args, **kw: popen([sys.executable, str(script)], **kw)
    )
    proc, errors, exited, done = head._spawn_turn(
        script,
        cli_id="noisy",
        cwd=str(tmp_path),
        resume=False,
        keep_open=True,
        tpath=tmp_path / "noisy.jsonl",
        user_msg={"id": 1},
        write_index=False,
    )
    try:
        assert done.wait(5)
        assert exited.wait(5) and proc.poll() == 0
        assert len(errors) == 1 and len(errors[0]) == 8192
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(5)
