"""Synthetic end-to-end tests for dev.104 Claude new-session permissions.

Covers capability declaration, options discovery, API intake & confirmation,
CLI/SDK/desktop-window launch mapping (--permission-mode manual/auto/default/plan),
disk persistence, Turn 1 & Turn 2+ retention, control-state display, and
cross-conversation isolation without invoking any real Claude CLI or touching
real user configuration.
"""
from __future__ import annotations

import io
import json
import queue
import subprocess
import sys
import threading
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import app_paths
import chats
import claude_control
import claude_headless
import claude_sdk
import new_conversations
from agents.claude import ClaudeAgent
from codex_control import Bridge
from composer_references import References
from new_conversations import NewConversations


MODELS = [
    dict(
        value="opus",
        resolvedModel="claude-opus-5-5",
        displayName="Opus 5.5",
        description="Deep reasoning",
        supportsEffort=True,
        supportedEffortLevels=["low", "medium", "high", "xhigh", "max"],
        supportsFastMode=True,
    ),
]
SDK_CONFIG = dict(models=MODELS, commands=[], current_permission_mode="default")
SDK_USAGE = dict(rate_limits_available=False)


class _Output:
    def __init__(self):
        self.lines: queue.Queue = queue.Queue()

    def __iter__(self):
        return iter(self.lines.get, None)

    def close(self):
        pass


class _FakeSdkProcess:
    """Offline duplex process simulating claude.exe stream-json SDK mode."""

    def __init__(self, args, **options):
        self.args = list(args)
        self.options = options
        self.stdin = self
        self.stdout = _Output()
        self.messages: list[dict] = []
        self.exited = threading.Event()
        self.pid = 70000 + len(self.args)

    def flush(self):
        pass

    def write(self, line: str):
        if self.exited.is_set():
            raise BrokenPipeError()
        msg = json.loads(line)
        self.messages.append(msg)
        if msg.get("type") == "control_request":
            subtype = msg["request"]["subtype"]
            payload = {"initialize": SDK_CONFIG, "get_usage": SDK_USAGE}.get(subtype, {})
            self.emit(
                type="control_response",
                response=dict(subtype="success", request_id=msg["request_id"], response=payload),
            )
        elif msg.get("type") == "user":
            cli = ""
            for flag in ("--session-id", "--resume"):
                if flag in self.args:
                    cli = self.args[self.args.index(flag) + 1]
                    break
            tpath = claude_sdk.CLAUDE_USER_HOME / "projects" / claude_sdk.encode_cwd(self.options["cwd"]) / f"{cli}.jsonl"
            tpath.parent.mkdir(parents=True, exist_ok=True)
            rec = {
                "type": "user",
                "uuid": f"u-{len(self.messages)}",
                "timestamp": "2026-12-20T00:30:00.000Z",
                "sessionId": cli,
                "cwd": self.options["cwd"],
                "message": msg["message"],
            }
            with tpath.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
            self.emit(type="system", subtype="init", model="claude-opus-5-5")
            self.emit(type="result", is_error=False, session_id=cli)

    def emit(self, **event):
        self.stdout.lines.put(json.dumps(event))

    def close(self):
        if not self.exited.is_set():
            self.exited.set()
            self.stdout.lines.put(None)

    kill = close
    terminate = close

    def poll(self):
        return 0 if self.exited.is_set() else None

    def wait(self, timeout=None):
        if not self.exited.wait(timeout):
            raise subprocess.TimeoutExpired(self.args, timeout)
        return 0


class _FakeHeadlessProcess:
    """Offline process simulating `claude.exe -p --input-format stream-json --output-format stream-json`."""

    _next_pid = 81000

    def __init__(self, args, *, cwd, stdin, stdout, stderr, text, encoding, errors, creationflags, keep_alive=False):
        type(self)._next_pid += 1
        self.pid = type(self)._next_pid
        self.args = list(args)
        self.cwd = cwd
        self.creationflags = creationflags
        self._keep_alive = keep_alive
        self._closed = threading.Event()
        self._out = _Output()
        self.stdout = self._out
        self.stderr = io.StringIO("")
        self.written: list[dict] = []
        outer = self

        class _Stdin:
            def write(self, s):
                outer._on_write(s)
                return len(s)

            def flush(self):
                pass

            def close(self):
                outer._finish()

        self.stdin = _Stdin()

    def _cli_id(self) -> str:
        for idx, arg in enumerate(self.args):
            if arg in ("--session-id", "--resume") and idx + 1 < len(self.args):
                return self.args[idx + 1]
        return ""

    def _on_write(self, raw: str):
        for line in raw.splitlines():
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            self.written.append(msg)
            cli = self._cli_id()
            if cli:
                tpath = claude_headless.transcript_path_for(self.cwd, cli)
                tpath.parent.mkdir(parents=True, exist_ok=True)
                rec = {
                    "type": "user",
                    "uuid": f"hu-{len(self.written)}",
                    "timestamp": "2026-12-20T00:35:00.000Z",
                    "sessionId": cli,
                    "cwd": self.cwd,
                    "message": msg["message"],
                }
                with tpath.open("a", encoding="utf-8") as fh:
                    fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
            self._out.lines.put(json.dumps({"type": "result", "is_error": False, "session_id": cli}))
            if not self._keep_alive:
                self._finish()

    def _finish(self):
        if not self._closed.is_set():
            self._closed.set()
            self._out.lines.put(None)

    def poll(self):
        return 0 if self._closed.is_set() else None

    def wait(self, timeout=None):
        if not self._closed.wait(timeout):
            raise subprocess.TimeoutExpired(self.args, timeout)
        return 0

    def terminate(self):
        self._finish()

    kill = terminate


def _flag_value(args: list[str], flag: str) -> str | None:
    if flag not in args:
        return None
    idx = args.index(flag)
    return args[idx + 1] if idx + 1 < len(args) else None


@pytest.fixture
def env(tmp_path, monkeypatch):
    home = tmp_path / "home"
    appdata = tmp_path / "appdata"
    localappdata = tmp_path / "localappdata"
    data_dir = tmp_path / "teleply_data"
    work = tmp_path / "project"
    for folder in (home / ".claude" / "projects", appdata / "Claude", localappdata, data_dir, work):
        folder.mkdir(parents=True, exist_ok=True)

    fake_exe = appdata / "Claude" / "claude-code" / "2.1.350" / "bin" / "claude.exe"
    fake_exe.parent.mkdir(parents=True, exist_ok=True)
    fake_exe.write_bytes(b"fake-claude")

    monkeypatch.setattr(app_paths, "DATA", data_dir)
    monkeypatch.setattr(chats, "HOME", home)
    monkeypatch.setattr(chats, "APPDATA", appdata)
    monkeypatch.setattr(chats, "LOCALAPPDATA", localappdata)
    monkeypatch.setattr(chats, "CLAUDE_PROJECTS", home / ".claude" / "projects")
    monkeypatch.setattr(chats, "CODEX_HOME", home / ".codex")
    monkeypatch.setattr(claude_sdk, "CLAUDE_USER_HOME", home / ".claude")
    monkeypatch.setattr(claude_sdk, "find_claude_exe", lambda: fake_exe)
    monkeypatch.setattr(claude_headless, "CLAUDE_PROJECTLESS", home / "Documents" / "Claude")
    monkeypatch.setattr(claude_headless, "find_claude_exe", lambda: fake_exe)
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: True)
    monkeypatch.setattr(claude_headless, "desktop_locked", lambda: False)
    monkeypatch.setattr(claude_headless, "desktop_occupied_cli_ids", lambda force=False: set())
    monkeypatch.setattr(claude_headless, "_KEEP", [False])
    monkeypatch.setattr(claude_headless, "_KEEPERS", {})
    monkeypatch.setattr(claude_headless, "_ACTIVE_PIDS", set())
    monkeypatch.setattr(claude_headless, "_ACTIVE_CLIS", set())
    monkeypatch.setattr(claude_headless, "_ACTIVE_PROCS", {})
    monkeypatch.setattr(claude_headless, "_NEXT_TURN_CTX", {})
    monkeypatch.setattr(claude_control, "DATA", data_dir)
    chats._index_cache.clear()
    chats._transcript_cache.clear()
    claude_headless.reset_caches()
    claude_sdk._cache.clear()

    sdk_procs: list[_FakeSdkProcess] = []
    headless_procs: list[_FakeHeadlessProcess] = []

    def routed_popen(args, **kw):
        if "-p" in args and "--permission-prompts" in args:
            proc = _FakeHeadlessProcess(args, **kw)
            headless_procs.append(proc)
            return proc
        proc = _FakeSdkProcess(args, **kw)
        sdk_procs.append(proc)
        return proc

    monkeypatch.setattr(subprocess, "Popen", routed_popen)

    history = SimpleNamespace(
        catalog=lambda: [{"app": "claude", "id": "seed", "cwd": str(work), "folder": work.name, "updated": 1}],
        invalidate=Mock(),
        touch=Mock(),
    )
    refs = References(history, home)
    bridge = Bridge()
    bridge.data_root = tmp_path / "images"
    bridge.data_root.mkdir()
    desktop = Mock()
    desktop.run.side_effect = AssertionError("Desktop UIA must not be called unless window route is tested")

    sdk_mgr = claude_sdk.SdkManager(data_dir=data_dir, exe_finder=lambda: fake_exe)
    ctrl = claude_control.Controller(desktop, catalog_path=data_dir / "attachments" / "claude-catalog.json", sdk=sdk_mgr)
    svc = NewConversations(history, refs, bridge, desktop, tmp_path / "new-db")
    svc.claude = ctrl
    svc.claude_sdk = sdk_mgr

    agent = ClaudeAgent()
    agent._sdk = sdk_mgr
    server = SimpleNamespace(
        claude=ctrl,
        codex=bridge,
        history=history,
        references=refs,
        claude_reads=[],
        agent_services={"claude": {"sdk": sdk_mgr}},
        new_chats=svc,
    )

    try:
        yield SimpleNamespace(
            tmp=tmp_path,
            home=home,
            data_dir=data_dir,
            work=work,
            exe=fake_exe,
            sdk=sdk_mgr,
            ctrl=ctrl,
            svc=svc,
            agent=agent,
            server=server,
            desktop=desktop,
            bridge=bridge,
            sdk_procs=sdk_procs,
            headless_procs=headless_procs,
        )
    finally:
        sdk_mgr.close()
        bridge.close()
        for t in list(threading.enumerate()):
            if t.name.startswith(("claude-headless-", "claude-stderr-")):
                t.join(2)
        claude_headless.reset_caches()


def _submit_and_run(svc: NewConversations, work: Path, monkeypatch, **extra):
    rid = svc.create_draft()["request_id"]
    body = {
        "request_id": rid,
        "app": "claude",
        "folder": str(work),
        "text": extra.pop("text", "请帮我核查这段逻辑"),
        "attachments": [],
        "references": [],
        **extra,
    }
    with monkeypatch.context() as mp:
        mp.setattr(new_conversations, "threading", SimpleNamespace(Thread=Mock(), RLock=threading.RLock))
        svc.submit(body)
    svc._run(rid)
    return rid, svc.status(rid)


# ---------------------------------------------------------------------------
# 1. Capability declaration & options discovery
# ---------------------------------------------------------------------------

def test_capabilities_and_options_always_offer_safe_auto_manual_plan(env, monkeypatch):
    caps = env.agent.manifest()["capabilities"]
    assert caps["new"] is True
    assert caps["new_permission_options"] is True
    assert caps["new_permission"] is False
    assert "permission" in caps["settings"] and "mode" in caps["settings"]

    # Even if cached desktop modes are empty, partial, legacy ("Ask permissions"), or contain unsafe entries,
    # backend options always expose Auto (confirm=True), Manual (confirm=False), Plan (confirm=False).
    for stale_modes in (
        [],
        [{"name": "Plan mode"}],
        [{"name": "Ask permissions"}, {"name": "Plan mode"}],
        [{"name": "Bypass permissions"}, {"name": "Skip all approvals"}, {"name": "Plan"}],
    ):
        env.ctrl.modes = list(stale_modes)
        opts = env.svc.options("claude")
        perms = opts["permissions"]["options"]
        by_val = {o["value"]: o for o in perms}
        assert set(by_val) == {"auto", "manual", "plan"}, perms
        assert by_val["auto"]["confirm"] is True
        assert by_val["manual"]["confirm"] is False
        assert by_val["plan"]["confirm"] is False
        assert by_val["manual"]["name"] == "Manual"
        assert by_val["auto"]["name"] == "Auto"
        assert by_val["plan"]["name"] == "Plan"

    # Without controller (svc.claude = None), options still expose the safe 3-mode set.
    env.svc.claude = None
    fallback = env.svc.options("claude")["permissions"]["options"]
    assert [(o["value"], o["confirm"]) for o in fallback] == [
        ("auto", True),
        ("manual", False),
        ("plan", False),
    ]

    # Window-only mode (no SDK, headless unavailable) respects desktop-observed safe options & strips unsafe ones.
    env.svc.claude = env.ctrl
    env.svc.claude_sdk = None
    env.ctrl.sdk = None
    env.ctrl.modes = [{"name": "Ask permissions"}, {"name": "Plan mode"}, {"name": "Bypass"}]
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: False)
    desktop_only = env.svc.options("claude")["permissions"]["options"]
    assert [(o["value"], o["confirm"]) for o in desktop_only] == [("ask", False), ("plan", False)]


# ---------------------------------------------------------------------------
# 2. API intake, aliases, confirmation enforcement & unsafe rejection
# ---------------------------------------------------------------------------

def test_intake_confirmation_and_unsafe_rejection(env, monkeypatch):
    monkeypatch.setattr(new_conversations, "threading", SimpleNamespace(Thread=Mock(), RLock=threading.RLock))

    def base_body():
        return {
            "request_id": env.svc.create_draft()["request_id"],
            "app": "claude",
            "folder": str(env.work),
            "text": "hello",
            "attachments": [],
            "references": [],
        }

    # Auto MUST require boolean True confirmation — both top-level and nested in settings.permission.
    for payload in (
        {"permission": "auto"},
        {"permission": "auto", "permission_confirmed": False},
        {"permission": "auto", "permission_confirmed": "true"},
        {"permission": "auto", "permission_confirmed": 1},
        {"permission": "Auto", "permission_confirmed": False},
        {"settings": {"permission": "auto"}},
        {"settings": {"permission": "auto"}, "permission_confirmed": False},
        {"settings": {"permission": "auto"}, "permission_confirmed": "true"},
    ):
        body = {**base_body(), **payload}
        with pytest.raises(chats.InputNotSubmitted, match="Auto.*确认"):
            env.svc.submit(body)
        assert env.svc._read(body["request_id"])[0] == "draft"

    # Unsafe / skip-authorization modes are ALWAYS rejected, even with permission_confirmed=True.
    for bad in ("bypass", "bypassPermissions", "dontAsk", "skip", "Skip all approvals", "acceptEdits", 123):
        for payload in (
            {"permission": bad, "permission_confirmed": True},
            {"settings": {"permission": bad}, "permission_confirmed": True},
        ):
            body = {**base_body(), **payload}
            with pytest.raises(chats.InputNotSubmitted):
                env.svc.submit(body)
            assert env.svc._read(body["request_id"])[0] == "draft"

    # Manual / default / ask / plan require NO secondary confirmation (omitted or False), top-level or nested.
    for payload, expected in (
        ({"permission": "manual"}, "manual"),
        ({"permission": "Manual", "permission_confirmed": False}, "manual"),
        ({"permission": "default", "permission_confirmed": False}, "manual"),
        ({"permission": "ask", "permission_confirmed": False}, "manual"),
        ({"permission": "Ask permissions", "permission_confirmed": False}, "manual"),
        ({"permission": "plan"}, "plan"),
        ({"permission": "Plan", "permission_confirmed": False}, "plan"),
        ({"settings": {"permission": "manual"}, "permission_confirmed": False}, "manual"),
        ({"settings": {"permission": "default"}, "permission_confirmed": False}, "manual"),
        ({"settings": {"permission": "plan"}, "permission_confirmed": False}, "plan"),
        ({"permission": "auto", "permission_confirmed": True}, "auto"),
        ({"settings": {"permission": "auto"}, "permission_confirmed": True}, "auto"),
    ):
        body = {**base_body(), **payload}
        env.svc.submit(body)
        state, data, _, _ = env.svc._read(body["request_id"])
        assert state == "creating"
        assert data["permission"] == expected
        assert data["permission_confirmed"] is (expected == "auto")

    # Idempotency: re-submitting same request_id with changed permission_confirmed raises ChatError.
    body = {**base_body(), "settings": {"permission": "auto"}, "permission_confirmed": True}
    env.svc.submit(body)
    assert env.svc.submit(body)["state"] == "creating"
    with pytest.raises(chats.ChatError):
        env.svc.submit({**body, "permission_confirmed": False})


# ---------------------------------------------------------------------------
# 3. SDK route: CLI args, persistence, Turn 2+ resume, control state, isolation
# ---------------------------------------------------------------------------

def test_sdk_route_full_lifecycle_and_isolation(env, monkeypatch):
    cases = [
        ("manual", False, "default", "Ask permissions"),
        ("default", False, "default", "Ask permissions"),
        ("auto", True, "auto", "Auto"),
        ("plan", False, "plan", "Plan"),
        (None, False, "default", "Ask permissions"),
    ]
    created: list[tuple[str, str, str, str]] = []

    for idx, (perm_in, confirmed, expected_cli, expected_label) in enumerate(cases):
        before = len(env.sdk_procs)
        extra = {}
        if perm_in is not None:
            extra["permission"] = perm_in
            extra["permission_confirmed"] = confirmed
        _, st = _submit_and_run(env.svc, env.work, monkeypatch, text=f"sdk-case-{idx}", **extra)
        assert st["state"] == "accepted", st
        sid = st["id"]
        assert sid.startswith("sdk_")

        # Turn 1 CLI launch args
        spawned = [p for p in env.sdk_procs[before:] if "--session-id" in p.args]
        assert len(spawned) == 1
        args = spawned[0].args
        assert _flag_value(args, "--permission-prompt-tool") == "stdio"
        assert _flag_value(args, "--permission-mode") == expected_cli
        assert "--dangerously-skip-permissions" not in args

        # Persisted on disk in claude-sdk-sessions.json
        index = json.loads((env.data_dir / "attachments" / "claude-sdk-sessions.json").read_text(encoding="utf-8"))
        assert index[sid]["permission_mode"] == expected_cli

        # Control state & catalog display (both sdk.state and HTTP handler)
        ctrl_state = env.ctrl.state(sid)
        assert ctrl_state["mode"] == expected_cli
        assert ctrl_state["mode_label"] == expected_label
        assert ctrl_state["settings"]["mode"] == expected_label
        selected_modes = [m["value"] for m in env.ctrl.catalog(sid)["mode"] if m["selected"]]
        assert selected_modes == [expected_cli]

        replies = []
        handler = SimpleNamespace(
            server=env.server,
            headers={},
            _query=lambda sid=sid: {"id": sid},
            _json=lambda payload, status=200: replies.append((status, payload)),
        )
        env.agent.http_state(handler)
        assert replies[-1][0] == 200
        assert replies[-1][1]["mode"] == expected_cli
        assert replies[-1][1]["mode_label"] == expected_label

        created.append((sid, index[sid]["cli"], expected_cli, expected_label))

    # Simulate service restart: reload SdkManager from disk, resume every session on Turn 2,
    # and confirm each session keeps its OWN permission mode without cross-talk.
    env.sdk.close()
    reloaded = claude_sdk.SdkManager(data_dir=env.data_dir, exe_finder=lambda: env.exe)
    try:
        for sid, cli, expected_cli, expected_label in created:
            assert reloaded.state(sid)["mode"] == expected_cli
            assert reloaded.state(sid)["mode_label"] == expected_label
            before = len(env.sdk_procs)
            reloaded.send_message(sid, "follow-up turn")
            resumed = [p for p in env.sdk_procs[before:] if "--resume" in p.args]
            assert len(resumed) == 1
            assert _flag_value(resumed[0].args, "--resume") == cli
            assert _flag_value(resumed[0].args, "--permission-mode") == expected_cli
            assert "--dangerously-skip-permissions" not in resumed[0].args

        # Case-insensitive mode switching via set_setting only mutates the target session.
        target_sid = created[0][0]
        other_sid = created[2][0]  # auto
        reloaded.set_setting(target_sid, "mode", "Plan")
        assert reloaded.state(target_sid)["mode"] == "plan"
        assert reloaded.state(other_sid)["mode"] == "auto"
        reloaded.set_setting(target_sid, "mode", "Manual")
        assert reloaded.state(target_sid)["mode"] == "default"
        with pytest.raises(claude_sdk.SdkError):
            reloaded.set_setting(target_sid, "mode", "bypassPermissions")

        # Tampered unsafe permission_mode on disk is refused before process spawn.
        reloaded._sessions[target_sid]["permission_mode"] = "bypassPermissions"
        reloaded._stop(target_sid)
        before = len(env.sdk_procs)
        with pytest.raises(claude_sdk.SdkError):
            reloaded.send_message(target_sid, "should refuse")
        assert len(env.sdk_procs) == before
    finally:
        reloaded.close()

    # User's real/synthetic ~/.claude/settings.json was never touched.
    assert not (env.home / ".claude" / "settings.json").exists()


# ---------------------------------------------------------------------------
# 4. Headless CLI route: CLI args, disk persistence, Turn 2+ retention,
#    keeper flag change, control state, and cross-conversation isolation
# ---------------------------------------------------------------------------

def test_headless_cli_route_full_lifecycle_and_isolation(env, monkeypatch):
    cases = [
        ("manual", False, "default", "Manual"),
        ("default", False, "default", "Manual"),
        ("auto", True, "auto", "Auto"),
        ("plan", False, "plan", "Plan"),
        (None, False, None, "Manual"),
    ]
    created: list[tuple[str, str, str | None, str]] = []

    for idx, (perm_in, confirmed, expected_cli, expected_label) in enumerate(cases):
        before = len(env.headless_procs)
        extra = {"silent": True}
        if perm_in is not None:
            extra["permission"] = perm_in
            extra["permission_confirmed"] = confirmed
        _, st = _submit_and_run(env.svc, env.work, monkeypatch, text=f"headless-case-{idx}", **extra)
        assert st["state"] == "accepted", st
        tid = st["id"]
        assert tid.startswith("local_")
        cli = tid[6:]

        # Turn 1 CLI flags
        assert len(env.headless_procs) == before + 1
        args = env.headless_procs[-1].args
        assert _flag_value(args, "--session-id") == cli
        assert _flag_value(args, "--permission-prompts") == "host"
        assert _flag_value(args, "--permission-mode") == expected_cli
        assert "--dangerously-skip-permissions" not in args

        # Wait for drain thread to finish writing session index
        for t in list(threading.enumerate()):
            if t.name.startswith("claude-headless-"):
                t.join(2)

        # Disk persistence: headless session index & per-session native overrides
        idx_file = env.data_dir / "claude-headless-sessions" / f"{tid}.json"
        idx_data = json.loads(idx_file.read_text(encoding="utf-8"))
        assert idx_data["permissionMode"] == (expected_cli or "default")

        ov = claude_headless.get_session_overrides(tid)
        if expected_cli is None:
            assert "mode" not in ov
        else:
            assert ov["mode"] == expected_cli
            assert ov["mode_label"] == expected_label

        # Control state (both silent=True and non-silent http_state for headless-born session)
        qstate = env.ctrl.state(tid, fresh=True, silent=True)
        assert qstate["mode_label"] == expected_label
        assert qstate["settings"]["mode"] == (expected_cli or "default")

        replies = []
        handler = SimpleNamespace(
            server=env.server,
            headers={},
            _query=lambda tid=tid: {"id": tid},
            _json=lambda payload, status=200: replies.append((status, payload)),
        )
        env.agent.http_state(handler)
        assert replies[-1][0] == 200
        assert replies[-1][1]["mode_label"] == expected_label
        assert replies[-1][1]["settings"]["mode"] == (expected_cli or "default")

        created.append((tid, cli, expected_cli, expected_label))

    # Turn 2 on EVERY headless conversation retains its exact permission mode and never bleeds into others.
    send_handler = SimpleNamespace(desktop=env.desktop, server=env.server, headers={})
    for idx, (tid, cli, expected_cli, expected_label) in enumerate(created):
        before = len(env.headless_procs)
        res = env.agent.chat_send_with_references(
            send_handler,
            {"id": tid, "request_id": f"turn2_{idx:04d}", "text": f"headless-turn2-{idx}"},
        )
        assert res["ok"] and res["delivered"]
        assert len(env.headless_procs) == before + 1
        args = env.headless_procs[-1].args
        assert _flag_value(args, "--resume") == cli
        assert _flag_value(args, "--permission-mode") == expected_cli
        assert "--dangerously-skip-permissions" not in args
        for t in list(threading.enumerate()):
            if t.name.startswith("claude-headless-"):
                t.join(2)

    # Direct defense-in-depth check on run_new_headless: unconfirmed auto & unsafe modes are refused before spawn.
    before = len(env.headless_procs)
    for bad_data in (
        {"folder": str(env.work), "compiled": "hi", "permission": "auto", "permission_confirmed": False},
        {"folder": str(env.work), "compiled": "hi", "permission": "auto"},
        {"folder": str(env.work), "compiled": "hi", "permission": "bypassPermissions"},
        {"folder": str(env.work), "compiled": "hi", "permission": "dontAsk"},
        {"folder": str(env.work), "compiled": "hi", "permission": "acceptEdits"},
    ):
        with pytest.raises(chats.InputNotSubmitted):
            claude_headless.run_new_headless(env.svc, "rid-bad", dict(bad_data), Mock())
    assert len(env.headless_procs) == before
    assert not (env.home / ".claude" / "settings.json").exists()


def test_headless_keeper_respawns_when_mode_changes_between_turns(env, monkeypatch):
    # Enable keeper and spawn Turn 1 in plan mode with an open background subagent so keeper stays alive.
    monkeypatch.setattr(claude_headless, "_KEEP", [True])
    monkeypatch.setattr(claude_headless, "KEEP_SWEEP_SECONDS", 0.05)
    spawned: list[_FakeHeadlessProcess] = []

    def keep_popen(args, **kw):
        if "-p" in args and "--permission-prompts" in args:
            proc = _FakeHeadlessProcess(args, keep_alive=True, **kw)
            spawned.append(proc)
            return proc
        return _FakeSdkProcess(args, **kw)

    monkeypatch.setattr(subprocess, "Popen", keep_popen)
    monkeypatch.setattr(claude_headless, "open_subagents", lambda _path: 1)

    _, st = _submit_and_run(env.svc, env.work, monkeypatch, text="start in plan", permission="plan", silent=True)
    assert st["state"] == "accepted"
    tid = st["id"]
    cli = tid[6:]
    assert len(spawned) == 1
    assert _flag_value(spawned[0].args, "--permission-mode") == "plan"

    # Wait until keeper marks turn idle (busy=False)
    deadline = claude_headless.time.monotonic() + 2
    while claude_headless.is_busy_headless(cli) and claude_headless.time.monotonic() < deadline:
        claude_headless.time.sleep(0.02)
    assert not claude_headless.is_busy_headless(cli)

    # Turn 2 with unchanged mode reuses the same keeper process.
    send_handler = SimpleNamespace(desktop=env.desktop, server=env.server, headers={})
    res2 = env.agent.chat_send_with_references(send_handler, {"id": tid, "request_id": "keep_same_01", "text": "same mode"})
    assert res2["delivered"] and len(spawned) == 1
    deadline = claude_headless.time.monotonic() + 2
    while claude_headless.is_busy_headless(cli) and claude_headless.time.monotonic() < deadline:
        claude_headless.time.sleep(0.02)

    # Switch mode to Auto via native control (passing value="auto" as well as name) -> Turn 3 MUST respawn with --permission-mode auto.
    env.ctrl.select_setting(tid, "mode", "", value="auto", silent=True)
    assert env.ctrl.state(tid, silent=True)["mode_label"] == "Auto"
    res3 = env.agent.chat_send_with_references(send_handler, {"id": tid, "request_id": "keep_new_02", "text": "now auto"})
    assert res3["delivered"]
    assert len(spawned) == 2
    assert spawned[0].poll() == 0
    assert _flag_value(spawned[1].args, "--resume") == cli
    assert _flag_value(spawned[1].args, "--permission-mode") == "auto"

    for p in spawned:
        p.terminate()
    with claude_headless._LOCK:
        claude_headless._KEEPERS.clear()
        sweeper = claude_headless._sweeper
    if sweeper is not None:
        sweeper.join(2)


# ---------------------------------------------------------------------------
# 5. Desktop window route: normalized permission passed to apply_new & verified
# ---------------------------------------------------------------------------

def test_desktop_window_route_applies_normalized_permissions(env, monkeypatch):
    monkeypatch.setattr(chats, "require_send_desktop", lambda: None)

    for perm_in, confirmed, expected_arg in (
        ("manual", False, "manual"),
        ("default", False, "manual"),
        ("plan", False, "plan"),
        ("auto", True, "auto"),
    ):
        applied = []
        monkeypatch.setattr(env.ctrl, "apply_new", lambda hwnd, m=None, e=None, p=None: applied.append((hwnd, m, e, p)))

        def fake_desktop_run(fn, *args, timeout=None):
            # prepare_page is passed as the 7th positional arg to desktop.new_claude
            assert len(args) == 7 and callable(args[6])
            args[6](42)
            raise chats.InputNotSubmitted("stop-before-real-ui")

        env.desktop.run.side_effect = fake_desktop_run
        _, st = _submit_and_run(
            env.svc,
            env.work,
            monkeypatch,
            text=f"window-{perm_in}",
            use_desktop=True,
            permission=perm_in,
            permission_confirmed=confirmed,
        )
        assert st["state"] == "failed" and st["not_submitted"] is True
        assert applied == [(42, None, None, expected_arg)]

    # Legacy desktop-only menu offering only Ask permissions maps submitted "manual"/"default" -> "ask" for apply_new.
    env.svc.claude_sdk = None
    env.ctrl.sdk = None
    env.ctrl.modes = [{"name": "Ask permissions"}, {"name": "Plan mode"}]
    monkeypatch.setattr(claude_headless, "can_run_headless", lambda: False)
    applied = []
    monkeypatch.setattr(env.ctrl, "apply_new", lambda hwnd, m=None, e=None, p=None: applied.append((hwnd, m, e, p)))
    env.desktop.run.side_effect = lambda fn, *args, timeout=None: (args[6](77), (_ for _ in ()).throw(chats.InputNotSubmitted("done")))
    _submit_and_run(env.svc, env.work, monkeypatch, text="window-ask", use_desktop=True, permission="default", permission_confirmed=False)
    assert applied == [(77, None, None, "ask")]

    # No permission and no model/effort: prepare_page is omitted (no extra arg to desktop.new_claude).
    captured_arg_count = []
    def fake_plain_run(fn, *args, timeout=None):
        captured_arg_count.append(len(args))
        raise chats.InputNotSubmitted("done")
    env.desktop.run.side_effect = fake_plain_run
    _submit_and_run(env.svc, env.work, monkeypatch, text="window-plain", use_desktop=True)
    assert captured_arg_count == [6]
