"""Synthetic tests for desktop dev.104 Codex approval backend fixes.

Covers:
1. Native Codex desktop trusted Hook PermissionRequest approvals, card fields,
   answer_revision, target/turn consistency, duplicate/disconnect confirmation,
   and untrusted-hooks hints/misjudgments.
2. Teleply App Server managed Session command & file approvals, availableDecisions
   safety (never widening permissions), target/turn consistency, expiration,
   idempotent ledger receipts, and disconnect confirmation.
3. End-to-end pending_cards contract translation for both approval paths.
"""
from __future__ import annotations

import json
import os
import secrets
import struct
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import pywintypes
import win32file

import chats
import codex_apptools as ca
import codex_control as cc
import codex_hooks as ch
import codex_session as cs
import pending_cards
from archives import ArchiveError, CodexRefused

TID = "019d8f44-9000-7000-8000-desk10400001"
OTHER_TID = "019d8f44-9000-7000-8000-desk10400002"
TS1 = "2026-12-20T00:10:00Z"


class _FakeAppToolsClient:
    def __init__(self, status: dict | None = None) -> None:
        self.pipe_status = status or {"type": "active", "activeFlags": []}

    def read_thread(self, tid: str, include_turns: bool = False, turn_id: str | None = None) -> dict:
        return {"thread": {"id": tid, "status": dict(self.pipe_status)}}


class _SyntheticSession(cs.Session):
    """In-memory Session with no subprocess for synthetic App Server approval tests."""

    def __init__(
        self,
        tid: str,
        *,
        turn: str = "turn-srv-1",
        invalidate=None,
        fail_write: bool = False,
    ) -> None:
        self.tid = tid
        self.operation = "turn"
        self.settings = {"mode": "default", "model": "gpt-5.4", "effort": "medium"}
        self.invalidate = invalidate or (lambda: None)
        self.started = time.time()
        self.turn = turn
        self.dispatched = True
        self.completed = None
        self.error = None
        self.notice_id = "notice-synth"
        self.plan = None
        self.goal_active = False
        self.stop_requested = False
        self.closing = False
        self.settling = None
        self.pending = {}
        self.guard = threading.Lock()
        self.terminal = threading.Event()
        self.released = threading.Event()
        self.writes: list[dict] = []
        self.fail_write = fail_write

    def _write(self, obj: dict) -> None:
        if self.fail_write:
            raise ArchiveError("synthetic pipe broken", 409)
        self.writes.append(dict(obj))

    def close(self) -> None:
        self.closing = True
        self.terminal.set()
        self.released.set()


def _make_bridge(
    root: Path,
    *,
    hooks=None,
    pipe_status: dict | None = None,
    turn_id: str = "turn-1",
) -> tuple[ca.AppToolsBridge, _FakeAppToolsClient, Path]:
    rollout = root / f"rollout-{TID}.jsonl"
    rollout.write_text(
        json.dumps({"timestamp": TS1, "type": "event_msg", "payload": {"type": "task_started", "turn_id": turn_id}})
        + "\n",
        encoding="utf-8",
    )
    legacy = cc.Bridge()
    legacy.data_root = root / "control"
    client = _FakeAppToolsClient(status=pipe_status)
    bridge = ca.AppToolsBridge(
        legacy,
        client=client,
        data_dir=root / "data",
        hooks=hooks,
        enable_background_drain=False,
        enable_background_watch=False,
    )
    return bridge, client, rollout


def _write_trusted_config(codex_home: Path, events: tuple[str, ...]) -> None:
    hp = codex_home / "hooks.json"
    data = json.loads(hp.read_text(encoding="utf-8"))
    key_map = {
        "PreToolUse": "pre_tool_use",
        "PermissionRequest": "permission_request",
        "Stop": "stop",
    }
    lines: list[str] = []
    for ev in events:
        groups = data["hooks"][ev]
        handler = groups[0]["hooks"][0]
        matcher = groups[0].get("matcher")
        hval = sorted(ch.command_hook_trusted_hashes(ev, handler, matcher))[0]
        lines.append(f"[hooks.state.'{hp}:{key_map[ev]}:0:0']")
        lines.append(f'trusted_hash = "{hval}"')
    (codex_home / "config.toml").write_text("\n".join(lines) + "\n", encoding="utf-8")


def _open_pipe(pipe_name: str, timeout: float = 2.0):
    deadline = time.monotonic() + timeout
    while True:
        try:
            return win32file.CreateFile(
                pipe_name,
                win32file.GENERIC_READ | win32file.GENERIC_WRITE,
                0,
                None,
                win32file.OPEN_EXISTING,
                0,
                None,
            )
        except pywintypes.error:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.02)


def _send_pipe_frame(handle, obj: dict) -> None:
    raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
    win32file.WriteFile(handle, struct.pack("<I", len(raw)) + raw)


def _recv_pipe_frame(handle) -> dict:
    def _read_exact(n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            _rc, chunk = win32file.ReadFile(handle, n - len(buf))
            if not chunk:
                break
            buf.extend(chunk)
        return bytes(buf)

    hdr = _read_exact(4)
    size = struct.unpack("<I", hdr)[0]
    body = _read_exact(size)
    return json.loads(body.decode("utf-8"))


def _wait_for_cards(server: ch.CodexHookServer, tid: str, count: int = 1, timeout: float = 3.0) -> list[dict]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        cards = server.pending_cards(tid)
        if len(cards) >= count:
            return cards
        time.sleep(0.02)
    return server.pending_cards(tid)


class TestDesk104NativeHookApproval(unittest.TestCase):
    def setUp(self) -> None:
        ch.reset_trust_cache()

    def tearDown(self) -> None:
        ch.reset_trust_cache()

    def test_real_card_fields_revision_and_strict_choices(self) -> None:
        server = ch.CodexHookServer(
            pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
            approval_timeout=5.0,
            hook_timeout=10.0,
            approval_margin=1.0,
            input_ticks=lambda: (1000, 1000),
            foreground_pid=lambda: 0,
        )
        server.note_phone_viewing(TID)

        # 1) Command approval with list cmd, workdir -> cwd, reason, unique answer_revision
        out1: list[str] = []
        t1 = threading.Thread(
            target=lambda: out1.append(
                server.handle_event(
                    "permission_request",
                    {
                        "thread_id": TID,
                        "turn_id": "t-cmd-1",
                        "tool_name": "exec_command",
                        "tool_use_id": "call-cmd-1",
                        "reason": "运行测试套件",
                        "tool_input": {"cmd": ["pytest", "-q", "tests/test_ok.py"], "workdir": r"D:\demo\repo"},
                    },
                )
            )
        )
        t1.start()
        cards = _wait_for_cards(server, TID)
        self.assertEqual(len(cards), 1)
        cmd_card = cards[0]
        self.assertEqual(cmd_card["kind"], "approval")
        self.assertEqual(cmd_card["approval_type"], "command")
        self.assertEqual(cmd_card["command"], "pytest -q tests/test_ok.py")
        self.assertEqual(cmd_card["cwd"], r"D:\demo\repo")
        self.assertEqual(cmd_card["reason"], "运行测试套件")
        self.assertEqual(cmd_card["tool_name"], "exec_command")
        self.assertEqual(cmd_card["questions"][0]["header"], "Codex 想运行命令")
        self.assertEqual([c["id"] for c in cmd_card["choices"]], ["accept", "decline"])
        self.assertNotEqual(cmd_card["answer_revision"], ch._card_revision({}))

        # Reject invalid/widening decisions, wrong revision, empty revision, wrong turn, wrong thread
        for bad_body, expected_code in (
            ({"id": OTHER_TID, "question_id": cmd_card["id"], "answers": {"decision": ["允许一次"]}}, "thread_mismatch"),
            ({"id": TID, "question_id": cmd_card["id"], "turn_id": "wrong-turn", "answers": {"decision": ["允许一次"]}}, "turn_changed"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": "stale-rev", "answers": {"decision": ["允许一次"]}}, "revision_mismatch"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": "", "answers": {"decision": ["允许一次"]}}, "revision_mismatch"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": None, "answers": {"decision": ["允许一次"]}}, "revision_mismatch"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": cmd_card["answer_revision"], "answers": {"decision": ["acceptForSession"]}}, "invalid_decision"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": cmd_card["answer_revision"], "answers": {"decision": ["允许一次"], "extra": ["x"]}}, "invalid_decision"),
            ({"id": TID, "question_id": cmd_card["id"], "answer_revision": cmd_card["answer_revision"], "answers": "允许一次"}, "invalid_decision"),
        ):
            with self.assertRaises(cc.ControlError) as err:
                server.submit_answer(TID, bad_body)
            self.assertEqual(err.exception.code, expected_code, bad_body)
            self.assertTrue(getattr(err.exception, "not_submitted", False))

        # Card is still pending and unaffected by rejected attempts
        self.assertEqual(len(server.pending_cards(TID)), 1)

        # Duplicate hook call with same tool_use_id is ignored (never auto-approves or duplicates card)
        dup_reply = server.handle_event(
            "PermissionRequest",
            {
                "session_id": TID,
                "turn_id": "t-cmd-1",
                "tool_name": "exec_command",
                "tool_use_id": "call-cmd-1",
                "tool_input": {"cmd": ["pytest", "-q", "tests/test_ok.py"]},
            },
        )
        self.assertEqual(dup_reply, "")
        self.assertEqual(len(server.pending_cards(TID)), 1)

        # Explicit user allow succeeds and produces strict PermissionRequest schema
        good_body = {
            "id": TID,
            "request_id": "desk104-hook-cmd-0001",
            "question_id": cmd_card["id"],
            "turn_id": "t-cmd-1",
            "answer_revision": cmd_card["answer_revision"],
            "answers": {"decision": ["允许一次"]},
        }
        res = server.submit_answer(TID, good_body)
        t1.join(timeout=3.0)
        self.assertTrue(res["ok"])
        parsed_out = json.loads(out1[0])
        self.assertEqual(
            parsed_out,
            {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}},
        )

        # Duplicate request_id replays idempotently; conflicting request_id is rejected
        self.assertEqual(server.submit_answer(TID, dict(good_body)), res)
        with self.assertRaises(cc.ControlError) as conflict:
            server.submit_answer(TID, {**good_body, "answers": {"decision": ["拒绝"]}})
        self.assertEqual(conflict.exception.code, "request_id_conflict")

        # 2) apply_patch file approval extracts paths and gets a distinct answer_revision
        out2: list[str] = []
        patch_text = "*** Begin Patch\n*** Update File: src/app.py\n*** Add File: src/new.py\n*** End Patch\n"
        t2 = threading.Thread(
            target=lambda: out2.append(
                server.handle_event(
                    "PermissionRequest",
                    {
                        "session_id": TID,
                        "turn_id": "t-file-2",
                        "tool_name": "apply_patch",
                        "tool_input": {"input": patch_text},
                    },
                )
            )
        )
        t2.start()
        file_cards = _wait_for_cards(server, TID)
        self.assertEqual(len(file_cards), 1)
        file_card = file_cards[0]
        self.assertEqual(file_card["approval_type"], "file")
        self.assertEqual(file_card["files"], ["src/app.py", "src/new.py"])
        self.assertEqual(file_card["questions"][0]["header"], "Codex 想改文件")
        self.assertNotEqual(file_card["answer_revision"], cmd_card["answer_revision"])

        server.submit_answer(
            TID,
            {
                "id": TID,
                "request_id": "desk104-hook-file-0001",
                "question_id": file_card["id"],
                "answer_revision": file_card["answer_revision"],
                "answers": {"decision": ["拒绝"]},
            },
        )
        t2.join(timeout=3.0)
        deny_out = json.loads(out2[0])
        self.assertEqual(deny_out["hookSpecificOutput"]["hookEventName"], "PermissionRequest")
        self.assertEqual(deny_out["hookSpecificOutput"]["decision"]["behavior"], "deny")

    def test_stale_turn_cancelled_and_stop_fires_even_after_watch_expires(self) -> None:
        now = [100.0]
        server = ch.CodexHookServer(
            pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
            watch_window=5.0,
            approval_timeout=5.0,
            hook_timeout=10.0,
            approval_margin=1.0,
            clock=lambda: now[0],
            input_ticks=lambda: (1000, 1000),
            foreground_pid=lambda: 0,
        )
        server.note_phone_viewing(TID)
        out_old: list[str] = []
        t_old = threading.Thread(
            target=lambda: out_old.append(
                server.handle_event(
                    "PermissionRequest",
                    {"session_id": TID, "turn_id": "turn-old", "tool_name": "Bash", "tool_input": {"command": "dir"}},
                )
            )
        )
        t_old.start()
        cards = _wait_for_cards(server, TID)
        self.assertEqual(len(cards), 1)

        # Stop event cancels stale pending card without approving
        self.assertEqual(server.handle_event("Stop", {"session_id": TID, "turn_id": "turn-old"}), "{}")
        t_old.join(timeout=3.0)
        self.assertEqual(out_old, [""])
        self.assertEqual(server.pending_cards(TID), [])

        # Watch window expires, but stop flag still denies PermissionRequest
        server.request_stop(TID, turn_id="turn-stop")
        now[0] = 500.0
        self.assertFalse(server.is_watching(TID))
        stopped_reply = server.handle_event(
            "PermissionRequest",
            {"session_id": TID, "turn_id": "turn-stop", "tool_name": "Bash", "tool_input": {"command": "echo x"}},
        )
        parsed = json.loads(stopped_reply)
        self.assertEqual(parsed["hookSpecificOutput"]["decision"]["behavior"], "deny")

    def test_named_pipe_disconnect_prunes_card_and_confirms_live_delivery(self) -> None:
        pipe_name = r"\\.\pipe\teleply-desk104-test-" + secrets.token_hex(6)
        server = ch.CodexHookServer(
            pipe_name=pipe_name,
            approval_timeout=5.0,
            hook_timeout=10.0,
            approval_margin=1.0,
            hold_poll=0.05,
            input_ticks=lambda: (1000, 1000),
            foreground_pid=lambda: 0,
        )
        server.delivery_confirm_timeout = 2.0
        server.start()
        try:
            server.note_phone_viewing(TID)
            # 1) Client connects, sends PermissionRequest, then disconnects before answer
            h_drop = _open_pipe(pipe_name)
            _send_pipe_frame(
                h_drop,
                {
                    "event": "PermissionRequest",
                    "payload": {
                        "session_id": TID,
                        "turn_id": "t-pipe-1",
                        "tool_name": "Bash",
                        "tool_input": {"command": "echo drop"},
                    },
                },
            )
            cards = _wait_for_cards(server, TID)
            self.assertEqual(len(cards), 1)
            dropped_id = cards[0]["id"]
            dropped_rev = cards[0]["answer_revision"]

            # Client dies/closes pipe
            win32file.CloseHandle(h_drop)
            deadline = time.monotonic() + 2.0
            while server.pending_cards(TID) and time.monotonic() < deadline:
                time.sleep(0.03)
            self.assertEqual(server.pending_cards(TID), [])
            with self.assertRaises(cc.ControlError) as err:
                server.submit_answer(
                    TID,
                    {
                        "id": TID,
                        "request_id": "desk104-pipe-drop-0001",
                        "question_id": dropped_id,
                        "answer_revision": dropped_rev,
                        "answers": {"decision": ["允许一次"]},
                    },
                )
            self.assertIn(err.exception.code, ("pending_expired", "hook_disconnected"))
            self.assertTrue(getattr(err.exception, "not_submitted", False))

            # 2) Live pipe client receives confirmed reply on explicit approval
            h_live = _open_pipe(pipe_name)
            try:
                _send_pipe_frame(
                    h_live,
                    {
                        "event": "PermissionRequest",
                        "payload": {
                            "session_id": TID,
                            "turn_id": "t-pipe-2",
                            "tool_name": "Bash",
                            "tool_input": {"command": "echo ok"},
                        },
                    },
                )
                live_cards = _wait_for_cards(server, TID)
                self.assertEqual(len(live_cards), 1)
                card = live_cards[0]

                res = server.submit_answer(
                    TID,
                    {
                        "id": TID,
                        "request_id": "desk104-pipe-live-0001",
                        "question_id": card["id"],
                        "answer_revision": card["answer_revision"],
                        "answers": {"decision": ["允许一次"]},
                    },
                )
                self.assertTrue(res["ok"])
                frame = _recv_pipe_frame(h_live)
                reply = json.loads(frame["stdout"])
                self.assertEqual(reply["hookSpecificOutput"]["decision"]["behavior"], "allow")
            finally:
                win32file.CloseHandle(h_live)

            # 3) Concurrent double-click with same request_id deduplicates cleanly
            h_dup = _open_pipe(pipe_name)
            try:
                _send_pipe_frame(
                    h_dup,
                    {
                        "event": "PermissionRequest",
                        "payload": {
                            "session_id": TID,
                            "turn_id": "t-pipe-3",
                            "tool_name": "Bash",
                            "tool_input": {"command": "echo concurrent"},
                        },
                    },
                )
                dup_cards = _wait_for_cards(server, TID)
                self.assertEqual(len(dup_cards), 1)
                card3 = dup_cards[0]
                body3 = {
                    "id": TID,
                    "request_id": "desk104-pipe-race-0001",
                    "question_id": card3["id"],
                    "answer_revision": card3["answer_revision"],
                    "answers": {"decision": ["拒绝"]},
                }
                barrier = threading.Barrier(2)
                results: list[dict] = []
                errors: list[Exception] = []

                def _worker() -> None:
                    barrier.wait()
                    try:
                        results.append(server.submit_answer(TID, dict(body3)))
                    except Exception as exc:
                        errors.append(exc)

                th_a = threading.Thread(target=_worker)
                th_b = threading.Thread(target=_worker)
                th_a.start()
                th_b.start()
                th_a.join(timeout=3.0)
                th_b.join(timeout=3.0)
                self.assertEqual(errors, [])
                self.assertEqual(len(results), 2)
                self.assertEqual(results[0], results[1])
                frame3 = _recv_pipe_frame(h_dup)
                reply3 = json.loads(frame3["stdout"])
                self.assertEqual(reply3["hookSpecificOutput"]["decision"]["behavior"], "deny")
            finally:
                win32file.CloseHandle(h_dup)
        finally:
            server.close()

    def test_trust_misjudgments_cache_reset_and_per_event_trust(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_home = root / "codex_home"
            fake_home.mkdir()
            exe = root / "TeleplyCodexHook.exe"
            ch.install_hooks(exe, codex_home=fake_home, log=lambda _t: None)

            # CODEX_HOME environment variable is honored by default_codex_home()
            with patch.object(ch, "_CODEX_HOME_OVERRIDE", None), patch.dict(
                os.environ, {"CODEX_HOME": str(fake_home)}
            ):
                self.assertEqual(ch.default_codex_home(), fake_home)

            # Trust all 3 hooks with exact sha256: hashes -> enabled
            _write_trusted_config(fake_home, ("PreToolUse", "PermissionRequest", "Stop"))
            ch.reset_trust_cache()
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "enabled")

            # Global feature/hooks disable flags must NOT falsely read as enabled
            base_cfg = (fake_home / "config.toml").read_text(encoding="utf-8")
            (fake_home / "config.toml").write_text("[features]\ncodex_hooks = false\n" + base_cfg, encoding="utf-8")
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "pending_trust")

            (fake_home / "config.toml").write_text("[hooks]\nenabled = false\n" + base_cfg, encoding="utf-8")
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "pending_trust")

            # Entry-level trusted = false or disabled = true or empty sha256: must NOT read as enabled
            hp = fake_home / "hooks.json"
            (fake_home / "config.toml").write_text(
                base_cfg + f"\n[hooks.state.'{hp}:permission_request:0:0']\ntrusted = false\n",
                encoding="utf-8",
            )
            # Rebuild cleanly without duplicate table header
            (fake_home / "config.toml").write_text(
                f"[hooks.state.'{hp}:pre_tool_use:0:0']\ntrusted_hash = \"h1\"\n"
                f"[hooks.state.'{hp}:permission_request:0:0']\ntrusted = false\ntrusted_hash = \"h2\"\n"
                f"[hooks.state.'{hp}:stop:0:0']\ntrusted_hash = \"h3\"\n",
                encoding="utf-8",
            )
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "pending_trust")

            (fake_home / "config.toml").write_text(
                f"[hooks.state.'{hp}:pre_tool_use:0:0']\ntrusted_hash = \"h1\"\n"
                f"[hooks.state.'{hp}:permission_request:0:0']\ntrusted_hash = \"sha256:\"\n"
                f"[hooks.state.'{hp}:stop:0:0']\ntrusted_hash = \"h3\"\n",
                encoding="utf-8",
            )
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "pending_trust")

            # commandWindows handler verifies sha256 against commandWindows body
            hooks_doc = json.loads(hp.read_text(encoding="utf-8"))
            pr_handler = hooks_doc["hooks"]["PermissionRequest"][0]["hooks"][0]
            win_cmd = pr_handler.pop("command")
            pr_handler["commandWindows"] = win_cmd
            hp.write_text(json.dumps(hooks_doc, ensure_ascii=False, indent=2), encoding="utf-8")
            (fake_home / "config.toml").write_text(
                f"[hooks.state.'{hp}:pre_tool_use:0:0']\ntrusted_hash = \"h1\"\n"
                f"[hooks.state.'{hp}:permission_request:0:0']\ntrusted_hash = \"sha256:0000\"\n"
                f"[hooks.state.'{hp}:stop:0:0']\ntrusted_hash = \"h3\"\n",
                encoding="utf-8",
            )
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "pending_trust")
            _write_trusted_config(fake_home, ("PreToolUse", "PermissionRequest", "Stop"))
            self.assertEqual(ch.read_trust_status(codex_home=fake_home, force=True), "enabled")

            # Restore standard hooks.json and test reset_trust_cache + fresh answer() + per-event trust
            ch.install_hooks(exe, codex_home=fake_home, log=lambda _t: None)
            (fake_home / "config.toml").write_text("", encoding="utf-8")
            hooks = ch.CodexHookServer(
                pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
                codex_home=fake_home,
                approval_timeout=5.0,
                hook_timeout=10.0,
                approval_margin=1.0,
                input_ticks=lambda: (1000, 1000),
                foreground_pid=lambda: 0,
            )
            self.assertEqual(hooks.trust_status(), "pending_trust")

            # Trust ONLY PermissionRequest; reset_trust_cache invalidates CodexHookServer._trust_cache
            _write_trusted_config(fake_home, ("PermissionRequest",))
            ch.reset_trust_cache()
            self.assertEqual(hooks.trust_status(), "pending_trust")
            self.assertTrue(hooks.is_event_trusted("PermissionRequest"))
            self.assertFalse(hooks.is_event_trusted("PreToolUse"))

            bridge, _client, rollout = _make_bridge(
                root,
                hooks=hooks,
                pipe_status={"type": "active", "activeFlags": ["waitingOnApproval", "waitingOnUserInput"]},
            )
            with patch.object(chats, "find", return_value={"id": TID, "path": str(rollout)}):
                qs = bridge._build_questions(TID, "turn-1", ["waitingOnApproval", "waitingOnUserInput"])
                by_req = {q["request_id"]: q for q in qs}
                # PermissionRequest IS trusted -> approval placeholder does NOT falsely blame hooks
                self.assertEqual(by_req["desktop-approval"]["kind"], "approval")
                self.assertNotIn("打开并信任 3 个遥应钩子", by_req["desktop-approval"]["question"])
                # PreToolUse is NOT trusted -> user input placeholder has kind=native AND shows trust hint
                self.assertEqual(by_req["desktop-question"]["kind"], "native")
                self.assertIn("打开并信任 3 个遥应钩子", by_req["desktop-question"]["question"])
                # pending_cards renders waitingOnUserInput placeholder as kind=question, NOT approval
                p_cards = pending_cards.cards_for("codex", TID, {"questions": qs})
                self.assertEqual([c["kind"] for c in p_cards], ["approval", "question"])

                # Trusted PermissionRequest allows live approval card even while Stop is untrusted
                hooks.note_phone_viewing(TID)
                out: list[str] = []
                th = threading.Thread(
                    target=lambda: out.append(
                        hooks.handle_event(
                            "PermissionRequest",
                            {"session_id": TID, "turn_id": "turn-1", "tool_name": "Bash", "tool_input": {"command": "dir"}},
                        )
                    )
                )
                th.start()
                live = _wait_for_cards(hooks, TID)
                self.assertEqual(len(live), 1)
                ans_body = {
                    "id": TID,
                    "request_id": "desk104-partial-trust-001",
                    "question_id": live[0]["id"],
                    "answer_revision": live[0]["answer_revision"],
                    "answers": {"decision": ["允许一次"]},
                }
                res = bridge.answer(ans_body)
                th.join(timeout=3.0)
                self.assertTrue(res["ok"])
                self.assertEqual(json.loads(out[0])["hookSpecificOutput"]["decision"]["behavior"], "allow")
                # Persisted in delivery ledger and replays idempotently even after hook memory resets
                hooks._answered_requests.clear()
                self.assertEqual(bridge.answer(dict(ans_body)), res)
                self.assertEqual(bridge.receipt(TID, "desk104-partial-trust-001")["state"], "accepted")

                # Desktop placeholder card rejects cleanly with answer_in_vendor_app when PermissionRequest is trusted
                with self.assertRaises(ca.AppToolsError) as desk_err:
                    bridge.answer(
                        {
                            "id": TID,
                            "request_id": "desk104-placeholder-001",
                            "question_id": "approval:turn-1:desktop",
                            "answers": {"decision": ["允许一次"]},
                        }
                    )
                self.assertEqual(desk_err.exception.code, "answer_in_vendor_app")
                self.assertTrue(desk_err.exception.not_submitted)

                # Untrusted PreToolUse card is still rejected with hooks_not_trusted
                with self.assertRaises(ca.AppToolsError) as pre_err:
                    bridge.answer(
                        {
                            "id": TID,
                            "request_id": "desk104-untrusted-q-001",
                            "question_id": "native:turn-1:abc",
                            "answers": {"q1": ["A"]},
                        }
                    )
                self.assertEqual(pre_err.exception.code, "hooks_not_trusted")
                self.assertTrue(pre_err.exception.not_submitted)

    def test_fresh_trust_check_not_blocked_by_stale_cache_and_unconfirmed_hook_disconnect(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_home = root / "codex_home"
            fake_home.mkdir()
            exe = root / "TeleplyCodexHook.exe"
            ch.install_hooks(exe, codex_home=fake_home, log=lambda _t: None)
            (fake_home / "config.toml").write_text("", encoding="utf-8")

            hooks = ch.CodexHookServer(
                pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
                codex_home=fake_home,
                approval_timeout=5.0,
                hook_timeout=10.0,
                approval_margin=1.0,
                input_ticks=lambda: (1000, 1000),
                foreground_pid=lambda: 0,
            )
            hooks.delivery_confirm_timeout = 0.15
            # Populate 2s cache with pending_trust
            self.assertEqual(hooks.trust_status(), "pending_trust")
            # User trusts hooks immediately WITHOUT waiting 2s or resetting cache
            _write_trusted_config(fake_home, ("PreToolUse", "PermissionRequest", "Stop"))

            bridge, _client, rollout = _make_bridge(root, hooks=hooks)
            with patch.object(chats, "find", return_value={"id": TID, "path": str(rollout)}):
                # Inject a pending hook whose pipe confirm will never arrive (simulating mid-write timeout)
                card = {
                    "id": "approval:turn-1:timeout1",
                    "request_id": "timeout1",
                    "kind": "approval",
                    "turn_id": "turn-1",
                    "status": "pending",
                    "approval_type": "command",
                    "command": "echo hi",
                    "cwd": "",
                    "reason": "",
                    "files": [],
                    "answerable": True,
                    "question": "echo hi",
                    "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
                    "questions": [{"id": "decision", "header": "Codex 想运行命令", "question": "echo hi", "options": [{"label": "允许一次"}, {"label": "拒绝"}], "isOther": False}],
                    "answer_revision": "rev-timeout-0001",
                }
                hooks._pending[card["id"]] = ch._PendingHook(
                    tid=TID,
                    kind="approval",
                    card=card,
                    needs_pipe_confirm=True,
                )
                body = {
                    "id": TID,
                    "request_id": "desk104-confirm-to-0001",
                    "question_id": card["id"],
                    "answer_revision": card["answer_revision"],
                    "answers": {"decision": ["允许一次"]},
                }
                # Fresh trust check succeeds (no false hooks_not_trusted), then mid-write confirm times out
                with self.assertRaises(ca.AppToolsError) as err:
                    bridge.answer(body)
                self.assertEqual(err.exception.code, "hook_confirm_timeout")
                self.assertFalse(err.exception.not_submitted)
                self.assertEqual(bridge.receipt(TID, "desk104-confirm-to-0001")["state"], "dispatching")

                # Retrying same request_id or a new request_id for the same question_id is blocked as unconfirmed
                with self.assertRaises(ca.AppToolsError) as retry1:
                    bridge.answer(dict(body))
                self.assertEqual(retry1.exception.code, "answer_unconfirmed")
                self.assertFalse(retry1.exception.not_submitted)

                with self.assertRaises(ca.AppToolsError) as retry2:
                    bridge.answer({**body, "request_id": "desk104-confirm-to-0002"})
                self.assertEqual(retry2.exception.code, "answer_unconfirmed")
                self.assertFalse(retry2.exception.not_submitted)

    def test_not_installed_and_disabled_hook_hints(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            empty_home = root / "empty_codex_home"
            empty_home.mkdir()
            hooks = ch.CodexHookServer(
                pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
                codex_home=empty_home,
            )
            hooks.enabled = True
            bridge, _client, rollout = _make_bridge(root, hooks=hooks)
            with patch.object(chats, "find", return_value={"id": TID, "path": str(rollout)}):
                qs = bridge._build_questions(TID, "turn-1", ["waitingOnApproval"])
                self.assertIn("还没装上", qs[0]["question"])
                with self.assertRaises(ca.AppToolsError) as err:
                    bridge.answer({"id": TID, "question_id": "approval:turn-1:abc", "answers": {"decision": ["允许一次"]}})
                self.assertEqual(err.exception.code, "hooks_not_trusted")
                self.assertIn("还没装上", str(err.exception))

                hooks.enabled = False
                qs_dis = bridge._build_questions(TID, "turn-1", ["waitingOnApproval"])
                self.assertIn("已关闭", qs_dis[0]["question"])
                with self.assertRaises(ca.AppToolsError) as dis_err:
                    bridge.answer({"id": TID, "question_id": "approval:turn-1:abc", "answers": {"decision": ["允许一次"]}})
                self.assertEqual(dis_err.exception.code, "hooks_not_trusted")
                self.assertIn("已关闭", str(dis_err.exception))


class TestDesk104AppServerApproval(unittest.TestCase):
    def test_command_and_file_approvals_end_to_end_with_pending_cards(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bridge, _client, rollout = _make_bridge(root, hooks=None)
            session = _SyntheticSession(TID, turn="turn-srv-1", invalidate=lambda: bridge._status_cache.pop(TID, None))
            bridge.native.live[TID] = session

            # 1) Command approval with list command + networkApprovalContext
            session._request(
                {
                    "id": 101,
                    "method": "item/commandExecution/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-srv-1",
                        "itemId": "item-cmd-1",
                        "approvalId": "appr-cmd-1",
                        "command": ["curl", "-I", "https://example.com"],
                        "cwd": r"D:\demo\work",
                        "reason": "检查健康接口",
                        "networkApprovalContext": {"protocol": "https", "host": "example.com"},
                    },
                }
            )
            # Duplicate rpc_id or duplicate approvalId does NOT duplicate card
            session._request(
                {
                    "id": 101,
                    "method": "item/commandExecution/requestApproval",
                    "params": {"threadId": TID, "turnId": "turn-srv-1", "approvalId": "appr-cmd-1", "command": "curl"},
                }
            )
            session._request(
                {
                    "id": 102,
                    "method": "item/commandExecution/requestApproval",
                    "params": {"threadId": TID, "turnId": "turn-srv-1", "approvalId": "appr-cmd-1", "command": "curl"},
                }
            )
            # Wrong threadId / wrong turnId are rejected with -32601 and never added
            session._request(
                {
                    "id": 103,
                    "method": "item/commandExecution/requestApproval",
                    "params": {"threadId": OTHER_TID, "turnId": "turn-srv-1", "command": "rm -rf /"},
                }
            )
            session._request(
                {
                    "id": 104,
                    "method": "item/commandExecution/requestApproval",
                    "params": {"threadId": TID, "turnId": "turn-other", "command": "echo wrong"},
                }
            )
            # item/permissions/requestApproval refuses extra permissions immediately
            session._request(
                {
                    "id": 105,
                    "method": "item/permissions/requestApproval",
                    "params": {"threadId": TID, "turnId": "turn-srv-1"},
                }
            )
            self.assertEqual(len(session.pending), 1)
            self.assertEqual(session.writes[0]["id"], 103)
            self.assertIn("error", session.writes[0])
            self.assertEqual(session.writes[1]["id"], 104)
            self.assertIn("error", session.writes[1])
            self.assertEqual(session.writes[2], {"id": 105, "result": {"permissions": {}, "scope": "turn"}})

            state = bridge.status(TID, fresh=True)
            self.assertEqual(state["status"], "waiting")
            self.assertEqual(len(state["questions"]), 1)
            cmd_card = state["questions"][0]
            self.assertEqual(cmd_card["approval_type"], "command")
            self.assertEqual(cmd_card["command"], "curl -I https://example.com")
            self.assertEqual(cmd_card["cwd"], r"D:\demo\work")
            self.assertIn("https://example.com", cmd_card["reason"])
            self.assertEqual(cmd_card["questions"][0]["header"], "Codex 想运行命令")

            # Translate through pending_cards and submit via AppToolsBridge.answer
            p_cards = pending_cards.cards_for("codex", TID, state)
            self.assertEqual(len(p_cards), 1)
            pair = pending_cards.find("codex", TID, state, p_cards[0]["id"])
            assert pair is not None
            norm = pending_cards.normalize_answers(pair[0], {"option_key": "1"})
            native_body = pending_cards.native_answer("codex", TID, pair[0], pair[1], norm, "desk104-srv-cmd-0001")
            res = bridge.answer(native_body)
            self.assertTrue(res["ok"])
            self.assertEqual(session.writes[-1], {"id": 101, "result": {"decision": "accept"}})
            self.assertEqual(len(session.pending), 0)

            # 2) File approval with changes + grantRoot
            session._request(
                {
                    "id": 201,
                    "method": "item/fileChange/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-srv-1",
                        "itemId": "item-file-1",
                        "grantRoot": r"D:\demo\work",
                        "reason": "更新配置文件",
                        "changes": {"src/a.py": {"kind": "update"}, "src/b.py": {"kind": "add"}},
                    },
                }
            )
            state2 = bridge.status(TID, fresh=True)
            file_card = state2["questions"][0]
            self.assertEqual(file_card["approval_type"], "file")
            self.assertEqual(file_card["files"], ["src/a.py", "src/b.py"])
            self.assertEqual(file_card["cwd"], r"D:\demo\work")
            self.assertEqual(file_card["grant_root"], r"D:\demo\work")
            self.assertIn(r"D:\demo\work", file_card["reason"])
            self.assertEqual(file_card["questions"][0]["header"], "Codex 想改文件")

            # Wrong thread id, non-dict answers, extra keys, wrong turn_id, wrong answer_revision rejected without removing card
            for bad_payload in (
                {
                    "id": OTHER_TID,
                    "request_id": "desk104-srv-file-bad0",
                    "question_id": file_card["id"],
                    "answer_revision": file_card["answer_revision"],
                    "answers": {"decision": ["拒绝"]},
                },
                {
                    "id": TID,
                    "request_id": "desk104-srv-file-bad1",
                    "question_id": file_card["id"],
                    "turn_id": "turn-wrong",
                    "answer_revision": file_card["answer_revision"],
                    "answers": {"decision": ["拒绝"]},
                },
                {
                    "id": TID,
                    "request_id": "desk104-srv-file-bad2",
                    "question_id": file_card["id"],
                    "answer_revision": "stale-rev",
                    "answers": {"decision": ["拒绝"]},
                },
                {
                    "id": TID,
                    "request_id": "desk104-srv-file-bad3",
                    "question_id": file_card["id"],
                    "answer_revision": file_card["answer_revision"],
                    "answers": {"decision": ["拒绝"], "extra": ["1"]},
                },
                {
                    "id": TID,
                    "request_id": "desk104-srv-file-bad4",
                    "question_id": file_card["id"],
                    "answer_revision": file_card["answer_revision"],
                    "answers": ["拒绝"],
                },
            ):
                if bad_payload["id"] == OTHER_TID:
                    with self.assertRaises(CodexRefused):
                        session.answer(bad_payload)
                    continue
                with self.assertRaises(ca.AppToolsError) as bad_err:
                    bridge.answer(bad_payload)
                self.assertEqual(bad_err.exception.code, "answer_refused")
                self.assertTrue(bad_err.exception.not_submitted)

            # CommandActions fallback when command is omitted
            session._request(
                {
                    "id": 202,
                    "method": "item/commandExecution/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-srv-1",
                        "commandActions": [{"type": "read", "path": "README.md"}, {"type": "run", "command": "pytest -q"}],
                    },
                }
            )
            act_card = next(
                v[1] for v in session.pending.values() if v[0] == 202
            )
            self.assertEqual(act_card["command"], "README.md ; pytest -q")
            session.pending.pop(act_card["id"], None)

            # Valid file deny
            file_body = {
                "id": TID,
                "request_id": "desk104-srv-file-0001",
                "question_id": file_card["id"],
                "turn_id": "turn-srv-1",
                "answer_revision": file_card["answer_revision"],
                "answers": {"decision": ["拒绝"]},
            }
            res_file = bridge.answer(file_body)
            self.assertTrue(res_file["ok"])
            self.assertEqual(session.writes[-1], {"id": 201, "result": {"decision": "decline"}})

            # After session retires, idempotent retry replays from ledger; new server: card gives pending_expired (NEVER hooks_not_trusted)
            session.close()
            del bridge.native.live[TID]
            self.assertEqual(bridge.answer(dict(file_body)), res_file)
            self.assertEqual(bridge.receipt(TID, "desk104-srv-file-0001")["state"], "accepted")

            with self.assertRaises(ca.AppToolsError) as conflict:
                bridge.answer({**file_body, "answers": {"decision": ["允许一次"]}})
            self.assertEqual(conflict.exception.code, "request_id_conflict")

            with self.assertRaises(ca.AppToolsError) as expired:
                bridge.answer(
                    {
                        "id": TID,
                        "request_id": "desk104-srv-expired-01",
                        "question_id": "server:already-gone",
                        "answers": {"decision": ["允许一次"]},
                    }
                )
            self.assertEqual(expired.exception.code, "pending_expired")
            self.assertTrue(expired.exception.not_submitted)

    def test_available_decisions_never_widens_permissions(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bridge, _client, _rollout = _make_bridge(root, hooks=None)
            session = _SyntheticSession(TID, turn="turn-avail-1")
            bridge.native.live[TID] = session

            # 1) Decline-only cannot accept
            session._request(
                {
                    "id": 301,
                    "method": "item/commandExecution/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-avail-1",
                        "command": "rm -rf build",
                        "availableDecisions": ["decline"],
                    },
                }
            )
            card_decline = next(iter(session.pending.values()))[1]
            self.assertEqual([c["id"] for c in card_decline["choices"]], ["decline"])
            with self.assertRaises(ca.AppToolsError) as err:
                bridge.answer(
                    {
                        "id": TID,
                        "request_id": "desk104-avail-0001",
                        "question_id": card_decline["id"],
                        "answer_revision": card_decline["answer_revision"],
                        "answers": {"decision": ["允许一次"]},
                    }
                )
            self.assertEqual(err.exception.code, "answer_refused")
            self.assertEqual(session.writes, [])
            bridge.answer(
                {
                    "id": TID,
                    "request_id": "desk104-avail-0002",
                    "question_id": card_decline["id"],
                    "answer_revision": card_decline["answer_revision"],
                    "answers": {"decision": ["拒绝"]},
                }
            )
            self.assertEqual(session.writes[-1], {"id": 301, "result": {"decision": "decline"}})

            # 2) ["accept", "cancel"] exposes "取消本轮" -> "cancel" and rejects "拒绝"
            session._request(
                {
                    "id": 302,
                    "method": "item/commandExecution/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-avail-1",
                        "command": "npm test",
                        "availableDecisions": ["accept", "cancel"],
                    },
                }
            )
            card_cancel = next(iter(session.pending.values()))[1]
            self.assertEqual(
                card_cancel["choices"],
                [{"id": "accept", "label": "允许一次"}, {"id": "cancel", "label": "取消本轮"}],
            )
            with self.assertRaises(ca.AppToolsError):
                bridge.answer(
                    {
                        "id": TID,
                        "request_id": "desk104-avail-0003",
                        "question_id": card_cancel["id"],
                        "answer_revision": card_cancel["answer_revision"],
                        "answers": {"decision": ["拒绝"]},
                    }
                )
            bridge.answer(
                {
                    "id": TID,
                    "request_id": "desk104-avail-0004",
                    "question_id": card_cancel["id"],
                    "answer_revision": card_cancel["answer_revision"],
                    "answers": {"decision": ["取消本轮"]},
                }
            )
            self.assertEqual(session.writes[-1], {"id": 302, "result": {"decision": "cancel"}})

            # 3) Widening-only decisions (acceptForSession / amendment dicts) fail closed: answerable=False
            session._request(
                {
                    "id": 303,
                    "method": "item/commandExecution/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-avail-1",
                        "command": "git push",
                        "availableDecisions": [
                            "acceptForSession",
                            {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": ["git", "push"]}},
                        ],
                    },
                }
            )
            card_wide = next(iter(session.pending.values()))[1]
            self.assertFalse(card_wide["answerable"])
            self.assertEqual(card_wide["choices"], [])
            self.assertEqual(card_wide["questions"], [])
            with self.assertRaises(ca.AppToolsError) as wide_err:
                bridge.answer(
                    {
                        "id": TID,
                        "request_id": "desk104-avail-0005",
                        "question_id": card_wide["id"],
                        "answer_revision": card_wide["answer_revision"],
                        "answers": {"decision": ["acceptForSession"]},
                    }
                )
            self.assertEqual(wide_err.exception.code, "answer_refused")
            self.assertTrue(wide_err.exception.not_submitted)
            # Never wrote acceptForSession
            self.assertEqual(len(session.writes), 2)

    def test_app_server_disconnect_records_dispatching_and_filters_stale_hook_cards(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            hooks = ch.CodexHookServer(
                pipe_name=r"\\.\pipe\unused-" + secrets.token_hex(4),
                input_ticks=lambda: (1000, 1000),
                foreground_pid=lambda: 0,
            )
            # Inject one stale-turn hook card and one matching-turn hook card
            stale_card = {
                "id": "approval:turn-old:h1",
                "request_id": "h1",
                "kind": "approval",
                "turn_id": "turn-old",
                "status": "pending",
                "question": "old",
            }
            same_card = {
                "id": "approval:turn-srv-9:h2",
                "request_id": "h2",
                "kind": "approval",
                "turn_id": "turn-srv-9",
                "status": "pending",
                "question": "same",
            }
            hooks._pending[stale_card["id"]] = ch._PendingHook(tid=TID, kind="approval", card=stale_card)
            hooks._pending[same_card["id"]] = ch._PendingHook(tid=TID, kind="approval", card=same_card)

            bridge, _client, _rollout = _make_bridge(root, hooks=hooks)
            session = _SyntheticSession(TID, turn="turn-srv-9", fail_write=True)
            bridge.native.live[TID] = session

            session._request(
                {
                    "id": 401,
                    "method": "item/fileChange/requestApproval",
                    "params": {
                        "threadId": TID,
                        "turnId": "turn-srv-9",
                        "grantRoot": r"D:\demo\only-root",
                    },
                }
            )
            st = bridge.status(TID, fresh=True)
            ids = [q["id"] for q in st["questions"]]
            # Stale-turn hook card filtered out while managed session is active
            self.assertNotIn("approval:turn-old:h1", ids)
            self.assertIn("approval:turn-srv-9:h2", ids)
            srv_card = next(q for q in st["questions"] if q["id"].startswith("server:"))
            self.assertIn(r"D:\demo\only-root", srv_card["question"])

            # Disconnect during _write removes pending entry, marks dispatching, blocks blind retry
            body = {
                "id": TID,
                "request_id": "desk104-srv-disc-0001",
                "question_id": srv_card["id"],
                "answer_revision": srv_card["answer_revision"],
                "answers": {"decision": ["允许一次"]},
            }
            with self.assertRaises(ca.AppToolsError) as err:
                bridge.answer(body)
            self.assertEqual(err.exception.code, "session_disconnected")
            self.assertFalse(err.exception.not_submitted)
            self.assertEqual(len(session.pending), 0)
            self.assertEqual(bridge.receipt(TID, "desk104-srv-disc-0001")["state"], "dispatching")

            with self.assertRaises(ca.AppToolsError) as retry_err:
                bridge.answer(dict(body))
            self.assertEqual(retry_err.exception.code, "answer_unconfirmed")
            self.assertFalse(retry_err.exception.not_submitted)

            with self.assertRaises(ca.AppToolsError) as retry_new_rid:
                bridge.answer({**body, "request_id": "desk104-srv-disc-0002"})
            self.assertEqual(retry_new_rid.exception.code, "answer_unconfirmed")
            self.assertFalse(retry_new_rid.exception.not_submitted)


if __name__ == "__main__":
    unittest.main()
