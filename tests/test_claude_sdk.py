"""Offline protocol tests with a scripted duplex process."""
import json
from pathlib import Path
import queue
import subprocess
import threading

import pytest

import claude_sdk as sdk


MODELS = [dict(value=m, resolvedModel=m + "-1", displayName=m.title(), supportsEffort=True,
               supportedEffortLevels=["low", "high", "xhigh"], supportsFastMode=True) for m in ["default", "opus"]]
CONFIG = dict(models=MODELS, commands=[dict(name="help", argumentHint="topic", builtin=True)])
USAGE = dict(rate_limits_available=True, subscription_type="sample", rate_limits=dict(
    five_hour=dict(utilization=10.6, resets_at="2030-01-01T11:00:00Z"),
    seven_day=dict(utilization_precise=12.1, resets_at="2030-01-05T11:00:00Z")))


class Output:
    """Blocking reader that receives events until EOF."""

    def __init__(self):
        self.lines = queue.Queue()

    def __iter__(self):
        return iter(self.lines.get, None)

    def close(self):
        pass


class Process:
    """Respond to control messages only after they are written."""

    def __init__(self, args, **options):
        self.args = args
        self.options = options
        self.stdin = self
        self.stdout = Output()
        self.messages = []
        self.exited = threading.Event()

    def flush(self):
        pass

    def write(self, line):
        if self.exited.is_set():
            raise BrokenPipeError()
        msg = json.loads(line)
        self.messages.append(msg)
        if msg["type"] == "control_request":
            subtype = msg["request"]["subtype"]
            payload = {"initialize": CONFIG, "get_usage": USAGE}.get(subtype, {})
            self.emit(type="control_response", response=dict(subtype="success", request_id=msg["request_id"], response=payload))
            if subtype == "interrupt":
                self.emit(type="result")

    def emit(self, **event):
        self.stdout.lines.put(json.dumps(event))

    def close(self):
        if not self.exited.is_set():
            self.exited.set()
            self.stdout.lines.put(None)

    kill = close

    def poll(self):
        return 0 if self.exited.is_set() else None

    def wait(self, timeout=None):
        if not self.exited.wait(timeout):
            raise subprocess.TimeoutExpired(self.args, timeout)
        return 0


@pytest.fixture
def lab(monkeypatch, tmp_path):
    processes = []

    def popen(*args, **kw):
        p = Process(*args, **kw)
        processes.append(p)
        return p

    exe = tmp_path / "claude.exe"
    monkeypatch.setattr(sdk.subprocess, "Popen", popen)
    monkeypatch.setattr(sdk, "CLAUDE_USER_HOME", tmp_path / "user")
    monkeypatch.setattr(sdk, "find_claude_exe", lambda: exe)
    opened = []
    manager = sdk.SdkManager(tmp_path, opener=opened.append)
    yield manager, processes, opened
    manager.close()


def test_discovery(monkeypatch, tmp_path):
    monkeypatch.setenv("APPDATA", str(tmp_path))
    monkeypatch.delenv("TELEPLY_CLAUDE_EXE", raising=False)
    for name in ["2.9/claude.exe", "2.10/x64/claude.exe"]:
        path = tmp_path / "Claude/claude-code" / name
        path.parent.mkdir(parents=True)
        path.touch()
    assert sdk.find_claude_exe() == path
    other = tmp_path / "custom.exe"
    other.touch()
    monkeypatch.setenv("TELEPLY_CLAUDE_EXE", str(other))
    assert sdk.find_claude_exe() == other
    monkeypatch.delenv("TELEPLY_CLAUDE_EXE")
    path.unlink()
    assert sdk.find_claude_exe().parent.name == "2.9"


def test_probes(lab, monkeypatch):
    manager, processes, _ = lab
    cfg = manager.probe_config()
    p, = processes
    assert p.options["env"]["CLAUDE_CODE_CONFIG_PROBE"] == "1"
    assert p.options["env"]["CLAUDE_CODE_ENABLE_TELEMETRY"] == "0"
    assert [m["request_id"] for m in p.messages] == ["probe_init", "probe_usage"]
    assert cfg["available"] and not cfg["cached"]
    assert cfg["models"][1]["efforts"][-1]["label"] == "Extra High"
    assert cfg["models"][1]["default_effort"] == "high"
    assert manager.probe_config()["cached"]
    assert manager.probe_commands()["commands"][0]["argument_hint"] == "topic"
    usage = manager.probe_usage()
    assert [w["used_percent"] for w in usage["windows"]] == [11, 12]
    assert usage["subscription_type"] == "sample"
    sdk._cache.clear()
    assert manager.probe_config()["cached"]
    assert len(processes) == 1
    now = sdk.time.time()
    monkeypatch.setattr(sdk.time, "time", lambda: now + 31)
    assert manager.probe_config()["cached"]
    assert manager.probe_usage()["available"]
    assert len(processes) == 2
    monkeypatch.setattr(sdk.time, "time", lambda: now + 332)
    assert not manager.probe_config()["cached"]
    assert len(processes) == 3
    manager.probe_usage(live=True)
    assert len(processes) == 4

    def fail(*args, **kwargs):
        raise OSError("offline")

    monkeypatch.setattr(sdk.subprocess, "Popen", fail)
    assert manager.probe_config(force=True)["reason"] == "offline"
    assert not manager.probe_config(cwd=str(manager.data_dir))["available"]


def test_picture_caption_is_checkable_without_inserting_attachment_ids(lab):
    m, processes, _ = lab
    s = m.create_session(str(m.data_dir), "hello")
    path = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(s['cwd']) / (s['cli'] + ".jsonl")
    path.parent.mkdir(parents=True)
    path.write_bytes(b'{"type":"user","message":{"content":"same words"}}\n')
    image_id = "ab" * 16
    reply = m.send_message(s["id"], "same words", images=[dict(data="YQ==", id=image_id)],
                           attachments=[image_id])
    content = processes[-1].messages[-1]["message"]["content"]
    assert [b["type"] for b in content] == ["image", "text"]
    assert content[-1]["text"] == "same words"
    assert reply["pressed"] and reply["offset"] == path.stat().st_size
    assert not reply.get("delivered")
    import chats
    assert chats.claude_delivery_stage(path, reply["offset"], "same words") == "unknown"


def test_inline_steer_consumed_in_current_turn_does_not_start_a_phantom_turn(lab):
    m, processes, _ = lab
    s = m.create_session(str(m.data_dir), "hello")
    sid = s["id"]
    path = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(s['cwd']) / (s['cli'] + ".jsonl")
    path.parent.mkdir(parents=True)
    path.touch()
    words = "[遥应·挂靠清单 v1]\ncontext\n[/遥应·挂靠清单 v1]\n\nfollow up"
    assert m.send_message(sid, words)["queued"]
    assert m.state(sid)["queued"] == [dict(text="follow up")]
    record = dict(type="attachment", entrypoint="sdk-cli", uuid="wrapper", attachment=dict(
        type="queued_command", prompt=[dict(type="text", text=words)], source_uuid="source",
        rowSource="local", commandMode="prompt", hostsOwnTurn=True))
    with path.open("a", encoding="utf8") as stream:
        stream.write(json.dumps(record) + "\n")
    assert m.state(sid)["queued"] == []
    assert m.state(sid)["running"]
    processes[-1].emit(type="result")
    with m._cv:
        assert m._cv.wait_for(lambda: not m.state(sid)["running"], 2)
    import claude_control
    controller = claude_control.Controller(None, m.data_dir / "models.json", sdk=m)
    plan = controller._delivery_plan(sid, s, None)
    assert plan["route"] == "sdk" and not plan["running"] and plan["enter"] == "send"
    assert not m.send_message(sid, "next")["queued"]
    assert m.has_active_turn(s["cli"])


def test_partial_records_and_two_identical_steers_are_consumed_once(lab):
    m, processes, _ = lab
    s = m.create_session(str(m.data_dir), "hello")
    sid = s["id"]
    path = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(s['cwd']) / (s['cli'] + ".jsonl")
    path.parent.mkdir(parents=True)
    record = dict(type="attachment", entrypoint="sdk-cli", attachment=dict(
        type="queued_command", prompt="same", source_uuid="one",
        rowSource="local", commandMode="prompt", hostsOwnTurn=True))
    path.write_text(json.dumps(record) + "\n", encoding="utf8")
    m.send_message(sid, "same")
    m.send_message(sid, "same")
    with path.open("a", encoding="utf8") as stream:
        stream.write(json.dumps(record))
    assert len(m.state(sid)["queued"]) == 2
    with path.open("a", encoding="utf8") as stream:
        stream.write("\n")
    assert len(m.state(sid)["queued"]) == 1
    assert len(m.state(sid)["queued"]) == 1  # rereading cannot consume the same record twice
    record["attachment"]["source_uuid"] = "two"
    with path.open("a", encoding="utf8") as stream:
        stream.write(json.dumps(record) + "\n")
    processes[-1].emit(type="result")
    with m._cv:
        assert m._cv.wait_for(lambda: not m.state(sid)["running"], 2)


def test_completed_turn_with_stale_worker_does_not_spin_or_stop_the_next_turn(lab):
    m, processes, _ = lab
    s = m.create_session(str(m.data_dir), "hello")
    sid = s["id"]
    path = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(s['cwd']) / (s['cli'] + ".jsonl")
    path.parent.mkdir(parents=True)
    rows = [dict(type="assistant", sessionId=s["cli"], uuid="answer", message=dict(stop_reason="end_turn")),
            dict(type="last-prompt"), dict(type="session-owner"), dict(type="atis-latch"),
            dict(type="api-request-route"),
            dict(type="system", sessionId=s["cli"], subtype="stop_hook_summary", parentUuid="answer")]
    def append(*records):
        with path.open("a", encoding="utf8") as f:
            for row in records:
                f.write(json.dumps(row) + "\n")
    w = m._workers[sid]
    previous_token = w.token
    w.last_activity -= 60
    append(*rows[:-1])
    assert m.state(sid)["running"]  # no end hook yet
    append(rows[-1])
    w.pending["ask"] = dict(tool_name="AskUserQuestion", input={})
    assert m.state(sid)["running"]
    w.pending.clear()
    assert not m.state(sid)["running"] and not m.has_active_turn(s["cli"])
    assert m.state(sid)["stop_token"] is None and m.has_live_cli(s["cli"])
    assert not m.send_message(sid, "follow up")["queued"]
    w.last_activity -= 60
    assert m.state(sid)["running"] and w.token != previous_token
    append(*rows, dict(type="user", sessionId=s["cli"]))
    assert m.state(sid)["running"]
    append(*rows[:-1], dict(rows[-1], parentUuid="wrong"))
    assert m.has_active_turn(s["cli"])
    assert len(processes) == 1 and processes[0].poll() is None


def test_session_lifecycle(lab):
    m, processes, opened = lab
    dispatch = []
    s = m.create_session(str(m.data_dir), "hello", model="Opus", effort="High", fast=True,
                         permission="manual", on_dispatched=lambda: dispatch.append(processes[-1].messages[-1]["type"]))
    sid = s["id"]
    p = processes[-1]
    assert dispatch == ["user"]
    assert "--session-id" in p.args and m.get_session(s["cli"])["model_id"] == "opus-1"
    assert m.owns(sid) and not m.owns(s["cli"]) and not m.owns([])
    assert m.catalog_entries()[0]["backend_managed"]
    assert m.state(sid)["running"]
    with pytest.raises(sdk.SdkBusyError):
        m.adopt_in_desktop(sid)
    assert m.send_message(sid, "queued")["queued"]
    assert m.state(sid)["queued"] == [dict(text="queued")]
    with pytest.raises(sdk.SdkConflictError):
        m.set_setting(sid, "effort", "low", expected_model="old")
    with pytest.raises(sdk.SdkConflictError):
        m.set_setting(sid, "fast", value=False, expected_model="old")
    m.set_setting(sid, "model", "Default")
    m.set_setting(sid, "effort", "Extra High", expected_model="default-1")
    m.set_setting(sid, "fast", value=False)
    m.set_setting(sid, "mode", "Plan")
    assert [msg["request"] for msg in p.messages[-4:]] == [
        dict(subtype="set_model", model="default"), dict(subtype="apply_flag_settings", settings=dict(effortLevel="xhigh")),
        dict(subtype="apply_flag_settings", settings=dict(fastMode=False)), dict(subtype="set_permission_mode", mode="plan")]
    assert m.menu(sid, "mode")["items"][-2]["selected"]
    p.emit(type="result")
    with m._cv:
        assert m._cv.wait_for(lambda: not m.state(sid)["queued"], 2)
    token = m.state(sid)["stop_token"]
    with pytest.raises(sdk.SdkConflictError):
        m.interrupt(sid, "old")
    assert m.interrupt(sid, token)["stopped"]
    p.close()
    with m._cv:
        assert m._cv.wait_for(lambda: sid not in m._workers, 2)
    m.send_message(sid, "resume", images=[dict(data="YQ==", media_type="image/png")])
    resumed = processes[-1]
    assert resumed.args[-8:] == ["--resume", s["cli"], "--model", "default", "--effort", "xhigh", "--permission-mode", "plan"]
    assert resumed.messages[-1]["message"]["content"][0]["type"] == "image"
    resumed.emit(type="result")
    with m._cv:
        assert m._cv.wait_for(lambda: not m.state(sid)["running"], 2)
    path = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(s["cwd"]) / (s["cli"] + ".jsonl")
    path.parent.mkdir(parents=True)
    path.touch()
    adopted = m.adopt_in_desktop(sid, desktop_sessions_fn=lambda: [dict(cli=s["cli"], id="desktop")])
    assert adopted == dict(ok=True, id="desktop", cli=s["cli"], adopted=True)
    assert opened == ["claude://resume?session=" + s["cli"]]
    assert resumed.poll() == 0
    assert sdk.SdkManager(m.data_dir).get_session(sid)["desktop_id"] == "desktop"


@pytest.mark.parametrize("tool,kwargs,expected", [
    ("AskUserQuestion", dict(choice_index=0), dict(behavior="allow")),
    ("Read", dict(allow=True), dict(behavior="allow")),
    ("Read", dict(allow=False), dict(behavior="deny")),
])
def test_prompt(lab, tool, kwargs, expected):
    m, processes, _ = lab
    sid = m.create_session(str(m.data_dir), "hello")["id"]
    p = processes[-1]
    data = dict(questions=[dict(question="Which?", options=[dict(label="First")])]) if tool == "AskUserQuestion" else {}
    p.emit(type="control_request", request_id="ask", request=dict(subtype="can_use_tool", tool_name=tool, input=data))
    with m._cv:
        assert m._cv.wait_for(lambda: m.state(sid)["prompt"], 2)
    with pytest.raises(sdk.SdkConflictError):
        m.answer_prompt(sid, token="old", **kwargs)
    assert m.answer_prompt(sid, token="ask", **kwargs) == dict(ok=True)
    reply = p.messages[-1]["response"]
    assert reply["request_id"] == "ask" and reply["response"]["behavior"] == expected["behavior"]
    if tool == "AskUserQuestion":
        assert reply["response"]["updatedInput"]["answers"] == {"Which?": "First"}
    assert m.state(sid)["prompt"] is None
    m.close()
    assert p.poll() == 0


@pytest.mark.parametrize("permission", ["dontAsk", "bypassPermissions"])
def test_permission_rejection(lab, permission):
    m, processes, _ = lab
    with pytest.raises(sdk.SdkError):
        m.create_session(str(m.data_dir), "hello", permission=permission)
    assert not processes
    sid = m.create_session(str(m.data_dir), "hello")["id"]
    with pytest.raises(sdk.SdkError):
        m.set_setting(sid, "permission", permission)



def test_dispatch_failure_boundaries(lab, monkeypatch):
    m, processes, _ = lab

    def broken(*args, **kwargs):
        raise BrokenPipeError("closed")

    with monkeypatch.context() as patch:
        patch.setattr(Process, "write", broken)
        with pytest.raises(sdk.SdkError) as error:
            m.create_session(str(m.data_dir), "hello")
        assert error.value.not_submitted
        assert not m.catalog_entries()
        assert processes[-1].poll() == 0

    def silent(p, line):
        p.messages.append(json.loads(line))

    monkeypatch.setattr(Process, "write", silent)
    with pytest.raises(sdk.SdkError) as error:
        m.create_session(str(m.data_dir), "hello", timeout=0)
    assert not error.value.not_submitted
    assert processes[-1].messages[-1]["type"] == "user"
    assert len(m.catalog_entries()) == 1


def test_idle_setting_and_choice_token(lab):
    m, processes, _ = lab
    sid = m.create_session(str(m.data_dir), "hello")["id"]
    p = processes[-1]
    p.emit(type="control_request", request_id="perm", request=dict(subtype="can_use_tool", tool_name="Read", input={}))
    with m._cv:
        prompt = m._cv.wait_for(lambda: m.state(sid)["prompt"], 2)
    m.answer_prompt(sid, token=prompt["choices"][1]["token"])
    assert p.messages[-1]["response"]["response"]["behavior"] == "deny"
    m.close()
    assert m.set_setting(sid, "permission", "auto")["mode"] == "auto"
    m.send_message(sid, "after close")
    assert processes[-1].args[-2:] == ["--permission-mode", "auto"]


def test_projectless_scratch_and_native_app_contract(lab, monkeypatch):
    import new_conversations
    m, _, _ = lab
    monkeypatch.setenv("APPDATA", str(m.data_dir / "roaming"))
    created = m.create_session("", "no folder chat", model="Opus", effort="High", fast=True)
    assert new_conversations.CLAUDE_SCRATCH.search(created["cwd"])
    sid = created["id"]
    st = m.state(sid)
    assert st["settings"] == {"model": "opus-1", "effort": "high", "mode": "Ask permissions"}
    assert st["model_label"] == "Opus"
    assert st["effort_label"] == "High"
    assert any(o["name"] == "Plan" for o in st["mode_options"])
    cat = m.catalog(sid)
    assert cat["fast"] == [{"name": "Fast mode", "selected": True}]
    assert cat["fast_info"]["available"] is True
    # Native iOS/Android send value=True alongside name when picking model or effort
    res = m.set_setting(sid, "model", name="Default", value=True, expected_model="opus-1")
    assert res["state"]["model"] == "default"
    assert res["catalog"]["model"][0]["selected"] is True
    res2 = m.set_setting(sid, "effort", name="Extra High", value=True, expected_model="default-1")
    assert res2["state"]["effort"] == "xhigh"


def test_millisecond_timestamps_and_legacy_upgrade(lab):
    import os
    m, processes, _ = lab
    created = m.create_session(str(m.data_dir), "ms check", permission="auto")
    sid, cli = created["id"], created["cli"]
    assert "--permission-mode" in processes[-1].args
    assert processes[-1].args[processes[-1].args.index("--permission-mode") + 1] == "auto"
    assert m.owns_cli(cli) is True
    assert m.has_live_cli(cli) is True
    meta = m.get_session(sid)
    assert meta["app"] == "claude"
    assert meta["folder"] == Path(created["cwd"]).name
    assert meta["created"] >= 100_000_000_000
    assert meta["updated"] >= 100_000_000_000
    m.close()
    assert m.has_live_cli(cli) is False

    # Legacy 10-digit float second timestamps from dev.76 are upgraded to 13-digit ms on load
    legacy_cli = "11111111-2222-3333-4444-555555555555"
    legacy_sid = "sdk_" + legacy_cli
    index_path = m.data_dir / "attachments/claude-sdk-sessions.json"
    disk = json.loads(index_path.read_text(encoding="utf8"))
    disk[legacy_sid] = dict(
        id=legacy_sid, cli=legacy_cli, cwd=str(m.data_dir), origin=str(m.data_dir),
        title="legacy seconds", created=1797084223.125, updated=1797084225.5,
        model="opus", model_id="opus-1", model_label="Opus", effort="max", fast=None,
        permission_mode="auto", desktop_adopted=False, desktop_id=None,
    )
    index_path.write_text(json.dumps(disk), encoding="utf8")
    tpath = sdk.CLAUDE_USER_HOME / "projects" / sdk.encode_cwd(str(m.data_dir)) / (legacy_cli + ".jsonl")
    tpath.parent.mkdir(parents=True, exist_ok=True)
    tpath.write_text('{"type":"user"}\n', encoding="utf8")
    newer_sec = 1797085000.0
    os.utime(tpath, (newer_sec, newer_sec))

    reloaded = sdk.SdkManager(m.data_dir)
    upgraded = reloaded.get_session(legacy_sid)
    assert upgraded["created"] == 1797084223125
    assert upgraded["updated"] == 1797085000000
    persisted = json.loads(index_path.read_text(encoding="utf8"))[legacy_sid]
    assert persisted["created"] == 1797084223125
    assert persisted["updated"] == 1797084225500
