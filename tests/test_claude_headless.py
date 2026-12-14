import base64
import io
import json
import sys
import tempfile
import threading
import unittest
import uuid
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import chats
import claude_headless
from codex_control import Bridge
from composer_references import References
from new_conversations import NewConversations


class FakePopen:
    """Simulates headless `claude.exe -p --input-format stream-json --output-format stream-json`."""

    def __init__(self, args, *, cwd, stdin, stdout, stderr, text, encoding, errors, creationflags, write_transcript=True, fail_early=False):
        self.args = list(args)
        self.cwd = cwd
        self.creationflags = creationflags
        self.pid = 98765
        self._stdin_buf = io.StringIO()
        self._out_lines: list[str] = []
        self._err_text = ""
        self._write_transcript = write_transcript
        self._fail_early = fail_early
        self._closed = threading.Event()

        class _Stdin:
            def __init__(self, outer):
                self._outer = outer

            def write(self, s):
                self._outer._stdin_buf.write(s)
                return len(s)

            def flush(self):
                pass

            def close(self):
                self._outer._on_stdin_close()

        self.stdin = _Stdin(self)
        self.stdout = None
        self.stderr = io.StringIO("")

    def _on_stdin_close(self):
        raw = self._stdin_buf.getvalue().strip()
        cli_id = ""
        for idx, a in enumerate(self.args):
            if a in ("--session-id", "--resume") and idx + 1 < len(self.args):
                cli_id = self.args[idx + 1]
        if self._fail_early:
            self.stdout = io.StringIO(json.dumps({"type": "result", "is_error": True, "result": "Not logged in"}) + "\n")
            self._closed.set()
            return
        if self._write_transcript and cli_id and raw:
            msg = json.loads(raw)
            tpath = claude_headless.transcript_path_for(self.cwd, cli_id)
            tpath.parent.mkdir(parents=True, exist_ok=True)
            rec = {
                "type": "user",
                "uuid": "u-1",
                "timestamp": "2026-12-10T08:20:00.000Z",
                "sessionId": cli_id,
                "cwd": self.cwd,
                "message": msg["message"],
            }
            with tpath.open("a", encoding="utf-8") as f:
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")
        self.stdout = io.StringIO(json.dumps({"type": "result", "is_error": False, "session_id": cli_id}) + "\n")
        self._closed.set()

    def wait(self, timeout=None):
        self._closed.wait(timeout)
        return 1 if self._fail_early else 0

    def kill(self):
        self._closed.set()


class ClaudeHeadlessTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.appdata = self.root / "appdata"
        self.localappdata = self.root / "localappdata"
        self.home = self.root / "home"
        self.projects_dir = self.home / ".claude" / "projects"
        self.index_scope = self.appdata / "Claude" / "claude-code-sessions" / "acct-1" / "org-1"
        self.exe_old = self.appdata / "Claude" / "claude-code" / "2.1.337" / "aaa" / "claude.exe"
        self.exe_new = self.appdata / "Claude" / "claude-code" / "2.1.341" / "bbb" / "claude.exe"
        for p in (self.projects_dir, self.index_scope, self.exe_old.parent, self.exe_new.parent):
            p.mkdir(parents=True, exist_ok=True)
        self.exe_old.write_bytes(b"old")
        self.exe_new.write_bytes(b"new")
        # Seed one existing session index so _find_target_scope_dir finds acct-1/org-1
        seed_id = "11111111-2222-3333-4444-555555555555"
        self.work = self.root / "workspace"
        self.work.mkdir()
        (self.index_scope / f"local_{seed_id}.json").write_text(
            json.dumps({
                "sessionId": f"local_{seed_id}",
                "cliSessionId": seed_id,
                "cwd": str(self.work),
                "originCwd": str(self.work),
                "title": "已有对话",
                "lastActivityAt": 1000,
                "isArchived": False,
            }),
            encoding="utf-8",
        )
        self.seed_id = seed_id
        import app_paths
        self.data_dir = self.root / "teleply_data"
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.patches = [
            patch.object(app_paths, "DATA", self.data_dir),
            patch.object(chats, "APPDATA", self.appdata),
            patch.object(chats, "LOCALAPPDATA", self.localappdata),
            patch.object(chats, "HOME", self.home),
            patch.object(chats, "CLAUDE_PROJECTS", self.projects_dir),
            patch.object(claude_headless, "CLAUDE_PROJECTLESS", self.home / "Documents" / "Claude"),
            # FakePopen answers only when stdin closes; keeping the process open is tested in test_claude_keeper.py (12-14)
            patch.object(claude_headless, "_KEEP", [False]),
        ]
        for p in self.patches:
            p.start()
        chats._index_cache.clear()
        chats._transcript_cache.clear()
        claude_headless.reset_caches()

    def tearDown(self):
        claude_headless.reset_caches()
        for p in reversed(self.patches):
            p.stop()
        self.temp.cleanup()

    def test_find_claude_exe_picks_newest_semantic_version(self):
        found = claude_headless.find_claude_exe()
        self.assertEqual(found, self.exe_new)

    def test_auth_status_caching_and_credential_stamp_invalidation(self):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            logged = len(calls) > 1
            return SimpleNamespace(stdout=json.dumps({"loggedIn": logged}), returncode=0)

        cfg_dir = self.home / ".claude"
        cred = cfg_dir / ".credentials.json"
        with patch.dict("os.environ", {"CLAUDE_CONFIG_DIR": str(cfg_dir)}), \
             patch("claude_headless.subprocess.run", side_effect=fake_run):
            self.assertFalse(claude_headless.is_logged_in())
            self.assertFalse(claude_headless.is_logged_in())
            self.assertEqual(len(calls), 1)
            # Writing .credentials.json invalidates cache immediately
            cred.write_text("{}", encoding="utf-8")
            self.assertTrue(claude_headless.is_logged_in())
            self.assertEqual(len(calls), 2)

    def test_headless_new_conversation_with_image_model_effort_permission_never_touches_desktop(self):
        from PIL import Image

        history = SimpleNamespace(catalog=lambda: [{"app": "claude", "id": f"local_{self.seed_id}", "cwd": str(self.work), "folder": self.work.name, "updated": 1}])
        refs = References(history, self.home)
        bridge = Bridge()
        bridge.data_root = self.root / "images"
        bridge.data_root.mkdir()
        desktop = Mock()
        desktop.run.side_effect = AssertionError("Desktop UIA must never be called in headless mode")
        svc = NewConversations(history, refs, bridge, desktop, self.root / "db")
        svc.claude = Mock()
        svc.claude.new_options.return_value = {
            "models": [{
                "id": "Opus 5.5",
                "label": "Opus 5.5",
                "model_id": "claude-opus-5-5",
                "efforts": [{"id": 0, "label": "Low"}, {"id": 2, "label": "High"}, {"id": 4, "label": "Max"}],
                "default_effort": None,
            }],
            "note": "",
            "permissions": {"options": [{"value": "auto", "name": "Auto", "description": "", "confirm": True}]},
        }

        rid = svc.create_draft()["request_id"]
        img_buf = io.BytesIO()
        Image.new("RGB", (6, 4), "blue").save(img_buf, format="PNG")
        uploaded = svc.upload(rid, "chart.png", img_buf.getvalue())

        spawned: list[FakePopen] = []

        def popen_factory(args, **kwargs):
            proc = FakePopen(args, **kwargs)
            spawned.append(proc)
            return proc

        with patch("new_conversations.threading.Thread"):
            svc.submit({
                "request_id": rid,
                "app": "claude",
                "folder": str(self.work),
                "text": "请后台静默检查这张图",
                "attachments": [uploaded["id"]],
                "references": [],
                "settings": {"model": "Opus 5.5", "effort": 4},
                "permission": "auto",
                "permission_confirmed": True,
                "silent": True,
            })

        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.subprocess.Popen", side_effect=popen_factory), \
             patch("new_conversations.chats.require_send_desktop", side_effect=chats.InputNotSubmitted("锁屏中")):
            svc._run(rid)

        desktop.run.assert_not_called()
        st = svc.status(rid)
        self.assertEqual(st["state"], "accepted", st)
        self.assertTrue(st["id"].startswith("local_"))
        self.assertEqual(len(spawned), 1)
        cmd = spawned[0].args
        self.assertIn("--model", cmd)
        self.assertEqual(cmd[cmd.index("--model") + 1], "claude-opus-5-5")
        self.assertEqual(cmd[cmd.index("--effort") + 1], "max")
        self.assertEqual(cmd[cmd.index("--permission-mode") + 1], "auto")
        # Verify base64 image went over stdin stream-json (no clipboard)
        sent_payload = json.loads(spawned[0]._stdin_buf.getvalue())
        blocks = sent_payload["message"]["content"]
        self.assertEqual([b["type"] for b in blocks], ["image", "text"])
        self.assertEqual(blocks[0]["source"]["media_type"], "image/png")
        self.assertTrue(base64.b64decode(blocks[0]["source"]["data"]).startswith(b"\x89PNG"))
        # Verify session index was written for Claude Desktop & Teleply listing
        listed_ids = [s["id"] for s in chats.claude_sessions(20)]
        self.assertIn(st["id"], listed_ids)

    def test_headless_existing_send_and_desktop_occupancy_guard(self):
        from agents.claude import ClaudeAgent

        agent = ClaudeAgent()
        bridge = Bridge()
        bridge.data_root = self.root / "images2"
        bridge.data_root.mkdir()
        desktop = Mock()
        desktop.send.side_effect = AssertionError("Desktop UIA send must not be called")
        handler = SimpleNamespace(
            desktop=desktop,
            server=SimpleNamespace(
                codex=bridge,
                claude=None,
                references=References(SimpleNamespace(catalog=lambda: []), self.home),
            ),
            headers={},
        )
        tid = f"local_{self.seed_id}"

        # 1) Open in the Claude window (by cli id, by desktop session id) or occupancy unknown, console send:
        #    the windowless route steps aside and the message goes through the window, with no error
        for n, occupied in enumerate(({self.seed_id.lower()}, {tid.lower()}, {claude_headless.OCCUPANCY_UNKNOWN})):
            window = self._window_desktop()
            handler.desktop = window
            with patch("claude_headless.can_run_headless", return_value=True), \
                 patch("claude_headless.desktop_occupied_cli_ids", return_value=occupied), \
                 patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
                res = agent.chat_send_with_references(handler, {
                    "id": tid,
                    "request_id": f"req_occupied_{n:04d}",
                    "text": "测试占用时退回窗口",
                    "silent": True,
                })
            self.assertTrue(res["ok"])
            window.send.assert_called_once_with("claude", tid, "测试占用时退回窗口")
        handler.desktop = desktop

        # 2) When not occupied -> resumes headlessly via --resume <cli_id> and delivers to transcript
        spawned: list[FakePopen] = []
        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.desktop_occupied_cli_ids", return_value=set()), \
             patch("claude_headless.subprocess.Popen", side_effect=lambda a, **kw: (spawned.append(FakePopen(a, **kw)) or spawned[-1])):
            res = agent.chat_send_with_references(handler, {
                "id": tid,
                "request_id": "req_headless_0002",
                "text": "后台静默续接测试",
                "silent": True,
            })
        desktop.send.assert_not_called()
        self.assertTrue(res["ok"])
        self.assertTrue(res["delivered"])
        self.assertIn("--resume", spawned[0].args)
        self.assertEqual(spawned[0].args[spawned[0].args.index("--resume") + 1], self.seed_id)
        tpath = claude_headless.transcript_path_for(str(self.work), self.seed_id)
        self.assertEqual(chats.claude_delivery_stage(tpath, 0, "后台静默续接测试"), "received")
        self._join_drain()
        self.assertEqual(self._teleply_index_files(), [])

    def test_desktop_open_imports_headless_session_via_deeplink(self):
        from agents.claude import ClaudeAgent

        agent = ClaudeAgent()
        desktop = Mock()
        headless_cli = str(uuid.uuid4())
        headless_item = {"app": "claude", "id": f"local_{headless_cli}", "cli": headless_cli, "title": "后台新建会话"}

        with patch("claude_headless.os.startfile") as startfile:
            agent.desktop_open(desktop, headless_item)
        startfile.assert_called_once_with(f"claude://resume?session={headless_cli}")
        desktop._claude_open.assert_not_called()

        owned_item = {"app": "claude", "id": f"local_{self.seed_id}", "cli": self.seed_id, "cwd": str(self.work), "title": "桌面已有会话"}
        with patch("claude_headless.os.startfile") as startfile:
            agent.desktop_open(desktop, owned_item)
        startfile.assert_not_called()
        desktop._claude_open.assert_called_once()

    # ---- 12-11 route choice, list de-duplication, occupancy (batch 0, claude lane) ----

    def _handler(self, desktop, name):
        bridge = Bridge()
        bridge.data_root = self.root / name
        bridge.data_root.mkdir()
        return SimpleNamespace(
            desktop=desktop,
            server=SimpleNamespace(
                codex=bridge,
                claude=None,
                references=References(SimpleNamespace(catalog=lambda: []), self.home),
            ),
            headers={},
        )

    @staticmethod
    def _window_desktop():
        desktop = Mock()
        desktop.send.return_value = {"ok": True, "pressed": True, "offset": 0, "text": "已发送"}
        return desktop

    @staticmethod
    def _no_window_desktop():
        desktop = Mock()
        desktop.send.side_effect = AssertionError("the Claude window must not be used here")
        return desktop

    def _seed_desktop(self, session_id, cli_id, **extra):
        data = {"sessionId": session_id, "cliSessionId": cli_id, "cwd": str(self.work), "originCwd": str(self.work),
                "title": "桌面版对话", "lastActivityAt": 2000, "isArchived": False, **extra}
        (self.index_scope / f"{session_id}.json").write_text(json.dumps(data), encoding="utf-8")
        return session_id

    def _seed_teleply(self, cli_id, **extra):
        claude_headless.write_session_index(cli_id, cwd=str(self.work), title="遥应建的对话", **extra)
        return f"local_{cli_id}"

    def _teleply_index_files(self):
        folder = self.data_dir / "claude-headless-sessions"
        return sorted(p.name for p in folder.glob("local_*.json")) if folder.is_dir() else []

    @staticmethod
    def _join_drain():
        for thread in list(threading.enumerate()):
            if thread.name.startswith("claude-headless-"):
                thread.join(5)

    @staticmethod
    def _popen(spawned):
        return lambda args, **kw: (spawned.append(FakePopen(args, **kw)) or spawned[-1])

    _NO_CLAUDE_EXE = AssertionError("claude.exe must not be started here")

    def test_phone_send_to_desktop_conversation_uses_window_route(self):
        from agents.claude import ClaudeAgent

        desktop = self._window_desktop()
        handler = self._handler(desktop, "img-phone")
        tid = f"local_{self.seed_id}"
        with patch("claude_headless.can_run_headless", return_value=True) as logged_in, \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            res = ClaudeAgent().chat_send_with_references(
                handler, {"id": tid, "request_id": "req_phone_0001", "text": "手机来的"})
        self.assertTrue(res["ok"])
        desktop.send.assert_called_once_with("claude", tid, "手机来的")
        logged_in.assert_not_called()

    def test_console_send_falls_back_to_window_when_cli_not_logged_in(self):
        from agents.claude import ClaudeAgent

        desktop = self._window_desktop()
        handler = self._handler(desktop, "img-nologin")
        tid = f"local_{self.seed_id}"
        with patch("claude_headless.can_run_headless", return_value=False), \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            res = ClaudeAgent().chat_send_with_references(
                handler, {"id": tid, "request_id": "req_nologin_0001", "text": "中控台来的", "silent": True})
        self.assertTrue(res["ok"])
        desktop.send.assert_called_once_with("claude", tid, "中控台来的")

    def test_console_send_to_desktop_conversation_writes_no_second_index(self):
        from agents.claude import ClaudeAgent

        cli = "aaaaaaaa-1111-2222-3333-444444444444"
        tid = self._seed_desktop("local_bbbbbbbb-1111-2222-3333-444444444444", cli)
        handler = self._handler(self._no_window_desktop(), "img-noindex")
        spawned: list[FakePopen] = []
        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.desktop_occupied_cli_ids", return_value=set()), \
             patch("claude_headless.subprocess.Popen", side_effect=self._popen(spawned)):
            res = ClaudeAgent().chat_send_with_references(
                handler, {"id": tid, "request_id": "req_noindex_0001", "text": "不该多出一条", "silent": True})
        self._join_drain()
        self.assertTrue(res["delivered"])
        self.assertEqual(spawned[0].args[spawned[0].args.index("--resume") + 1], cli)
        self.assertEqual(self._teleply_index_files(), [])
        rows = [s for s in chats.claude_sessions(50) if s["cli"] == cli]
        self.assertEqual([r["id"] for r in rows], [tid])
        self.assertNotIn("headless", rows[0])

    def test_phone_send_to_teleply_conversation_stays_windowless(self):
        from agents.claude import ClaudeAgent

        cli = "cccccccc-1111-2222-3333-444444444444"
        tid = self._seed_teleply(cli)
        item = next(s for s in chats.claude_sessions(50) if s["id"] == tid)
        self.assertIs(item.get("headless"), True)
        seed_item = next(s for s in chats.claude_sessions(50) if s["id"] == f"local_{self.seed_id}")
        self.assertNotIn("headless", seed_item)
        desktop = self._no_window_desktop()
        handler = self._handler(desktop, "img-teleply")
        spawned: list[FakePopen] = []
        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.desktop_occupied_cli_ids", return_value=set()), \
             patch("claude_headless.subprocess.Popen", side_effect=self._popen(spawned)):
            res = ClaudeAgent().chat_send_with_references(
                handler, {"id": tid, "request_id": "req_teleply_0001", "text": "手机发给遥应建的对话"})
        self._join_drain()
        self.assertTrue(res["delivered"])
        self.assertEqual(spawned[0].args[spawned[0].args.index("--resume") + 1], cli)
        desktop.send.assert_not_called()
        self.assertEqual(self._teleply_index_files(), [f"local_{cli}.json"])

    def test_teleply_conversation_reports_error_when_cli_not_logged_in(self):
        from agents.claude import ClaudeAgent

        tid = self._seed_teleply("dddddddd-1111-2222-3333-444444444444")
        desktop = self._no_window_desktop()
        handler = self._handler(desktop, "img-teleply-nologin")
        for n, extra in enumerate(({}, {"silent": True})):
            with patch("claude_headless.can_run_headless", return_value=False), \
                 patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
                with self.assertRaises(chats.InputNotSubmitted) as ctx:
                    ClaudeAgent().chat_send_with_references(
                        handler, {"id": tid, "request_id": f"req_tp_nologin_{n:04d}", "text": "发不出去", **extra})
            self.assertIn("电脑上的 Claude 命令行还没登录，这条消息没发出去。在电脑上运行一次 claude auth login 就能用。", str(ctx.exception))
        desktop.send.assert_not_called()

    def test_sessions_hide_teleply_twin_of_desktop_conversation(self):
        cli = "eeeeeeee-1111-2222-3333-444444444444"
        tid = self._seed_desktop("local_ffffffff-1111-2222-3333-444444444444", cli)
        self._seed_teleply(cli)  # the second entry an early dev.74 build left behind
        rows = [s for s in chats.claude_sessions(50) if s["cli"] == cli]
        self.assertEqual([r["id"] for r in rows], [tid])
        self.assertNotIn("headless", rows[0])
        archived_cli = "99999999-1111-2222-3333-444444444444"
        self._seed_desktop("local_88888888-1111-2222-3333-444444444444", archived_cli, isArchived=True)
        self._seed_teleply(archived_cli)
        self.assertEqual([s for s in chats.claude_sessions(50) if s["cli"] == archived_cli], [])

    def test_teleply_index_source_registered_once(self):
        mine = [s for s in chats.claude_extra_index_sources if getattr(s, "__module__", "") == "claude_headless"]
        self.assertEqual(len(mine), 1)
        self.assertNotIn("import claude_headless", Path(chats.__file__).read_text(encoding="utf-8"))

    def test_desktop_occupancy_cases(self):
        def uid(n):
            return f"{n:08x}-0000-0000-0000-000000000000"

        sj = " --output-format stream-json --input-format stream-json"
        cases = [
            ("no id flag, the registry names it",
             [(10, 1, "claude.exe" + sj)], True, [(10, uid(1), "local_" + uid(9))], True, set(),
             ({uid(1)}, {"local_" + uid(9)}, True)),
            ("--session-id only, no registry folder",
             [(11, 1, "claude.exe --session-id " + uid(2).upper() + sj)], True, [], False, set(),
             ({uid(2)}, set(), True)),
            ("--resume=ID form",
             [(12, 1, "claude.exe --resume=" + uid(3) + sj)], True, [], True, set(),
             ({uid(3)}, set(), True)),
            ("registry entry of a process that is gone",
             [], True, [(13, uid(4), "")], True, set(),
             (set(), set(), True)),
            ("scan failed, registry readable: every entry counts",
             [], False, [(14, uid(5), "local_" + uid(5))], True, set(),
             ({uid(5)}, {"local_" + uid(5)}, True)),
            ("both failed: unknown",
             [], False, [], False, set(),
             (set(), set(), False)),
            ("Teleply's own process and its own child are skipped",
             [(20, 7, "claude.exe -p --resume " + uid(6) + sj), (21, 500, "claude.exe -p --resume " + uid(7) + sj)], True,
             [(20, uid(6), ""), (21, uid(7), "")], True, {20},
             (set(), set(), True)),
            ("a session process nobody can name: unknown",
             [(30, 1, "claude.exe" + sj)], True, [], True, set(),
             (set(), set(), False)),
            ("the app's helper processes do not count",
             [(31, 1, "claude.exe --type=renderer --lang=zh-CN")], True, [], False, set(),
             (set(), set(), True)),
        ]
        for name, procs, scan_ok, registry, registry_ok, own, want in cases:
            with self.subTest(name):
                with claude_headless._LOCK:
                    claude_headless._ACTIVE_PIDS.clear()
                    claude_headless._ACTIVE_PIDS.update(own)
                try:
                    with patch("claude_headless._scan_claude_processes", return_value=(procs, scan_ok)), \
                         patch("claude_headless._registry_rows", return_value=(registry, registry_ok)), \
                         patch("claude_headless.os.getpid", return_value=500):
                        got = claude_headless.desktop_occupancy(force=True)
                        merged = claude_headless.desktop_occupied_cli_ids(force=True)
                finally:
                    with claude_headless._LOCK:
                        claude_headless._ACTIVE_PIDS.clear()
                self.assertEqual(got, want)
                self.assertEqual(merged - {claude_headless.OCCUPANCY_UNKNOWN}, want[0] | want[1])
                self.assertEqual(claude_headless.OCCUPANCY_UNKNOWN in merged, not want[2])

    def test_registry_rows_reads_claude_session_registry(self):
        cfg = self.root / "claude-cfg"
        with patch.dict("os.environ", {"CLAUDE_CONFIG_DIR": str(cfg)}):
            self.assertEqual(claude_headless._registry_rows(), ([], False))
            sessions = cfg / "sessions"
            sessions.mkdir(parents=True)
            (sessions / "4242.json").write_text(json.dumps({
                "pid": 4242,
                "sessionId": "ABCDEF01-0000-0000-0000-000000000000",
                "hostSessionId": "local_12345678-0000-0000-0000-000000000000",
            }), encoding="utf-8")
            (sessions / "broken.json").write_text("{not json", encoding="utf-8")
            (sessions / "list.json").write_text("[1, 2]", encoding="utf-8")
            (sessions / "nopid.json").write_text(json.dumps({"sessionId": "x"}), encoding="utf-8")
            self.assertEqual(claude_headless._registry_rows(), (
                [(4242, "abcdef01-0000-0000-0000-000000000000", "local_12345678-0000-0000-0000-000000000000")], True))

    def test_turn_flags_follow_desktop_record_and_teleply_choice(self):
        cli = "abababab-1111-2222-3333-444444444444"
        tid = self._seed_desktop("local_cdcdcdcd-1111-2222-3333-444444444444", cli,
                                 model="claude-opus-5", effort="medium", permissionMode="default")
        self.assertEqual(claude_headless._turn_flags(tid, False), ("claude-opus-5", "medium", "default"))
        # A conversation Teleply created: its own index only holds placeholders, nothing is replayed from it
        self.assertEqual(claude_headless._turn_flags(tid, True), (None, None, None))
        # What the user picked in Teleply wins, key by key
        (self.data_dir / "claude-native-settings.json").write_text(
            json.dumps({tid: {"model": "claude-sonnet-5-5", "mode": "plan"}}), encoding="utf-8")
        self.assertEqual(claude_headless._turn_flags(tid, False), ("claude-sonnet-5-5", "medium", "plan"))
        # Values claude.exe would not take from us are left out
        odd = self._seed_desktop("local_efefefef-1111-2222-3333-444444444444", "12121212-1111-2222-3333-444444444444",
                                 model="opus", effort="turbo", permissionMode="bypassPermissions")
        self.assertEqual(claude_headless._turn_flags(odd, False), (None, None, None))

    def test_effort_and_permission_names_for_claude_exe(self):
        lines: list[str] = []
        claude_headless.set_log(lines.append)
        self.addCleanup(claude_headless.set_log, None)
        self.assertEqual(claude_headless._effort_cli("Extra high"), "xhigh")
        self.assertEqual(claude_headless._effort_cli("max"), "max")
        self.assertEqual(lines, [])
        self.assertIsNone(claude_headless._effort_cli("Ultra"))
        self.assertEqual(len(lines), 1)
        self.assertIn("不认识的推理强度「Ultra」", lines[0])
        self.assertIsNone(claude_headless._effort_cli(""))
        self.assertEqual(len(lines), 1)
        # "default" is what Claude Desktop passes for its Manual mode (claude.exe 2.1.341 takes "manual" as well)
        for word in ("manual", "default", "ask"):
            self.assertEqual(claude_headless._PERMISSION_TO_CLI[word], "default")
        self.assertEqual(claude_headless.resolve_cli_settings(None, None, "manual")[2], "default")

    def test_teleply_side_chat_open_to_phone_and_console(self):
        from agents.claude import ClaudeAgent

        desktop = self._no_window_desktop()
        handler = self._handler(desktop, "btw-send")
        for index, options in enumerate(({}, {"silent": True})):
            cli = str(uuid.uuid4())
            tid = self._seed_teleply(cli, spawned_from={"sessionId": f"local_{self.seed_id}", "btw": True})
            spawned = []
            with patch("claude_headless.can_run_headless", return_value=True), patch(
                "claude_headless.subprocess.Popen", side_effect=self._popen(spawned)
            ):
                res = ClaudeAgent().chat_send_with_references(
                    handler, dict(id=tid, request_id=f"req_btw_000{index}", text="侧问", **options))
                self._join_drain()
            self.assertTrue(res["delivered"])
            self.assertEqual(spawned[0].args[spawned[0].args.index("--resume") + 1], cli)
            desktop.send.assert_not_called()

    def test_desktop_side_chat_read_only_for_phone(self):
        from agents.claude import ClaudeAgent

        tid = self._seed_desktop("local_9a9a9a9a-1111-2222-3333-444444444444",
                                 "9b9b9b9b-1111-2222-3333-444444444444",
                                 spawnedFrom={"sessionId": f"local_{self.seed_id}", "btw": True})
        handler = self._handler(self._no_window_desktop(), "readonly")
        lines = []
        claude_headless.set_log(lines.append)
        self.addCleanup(claude_headless.set_log, None)
        with self.assertRaisesRegex(chats.InputNotSubmitted, "这是 Claude 侧边对话"):
            ClaudeAgent().chat_send_with_references(handler, dict(id=tid, text="侧问"))
        self.assertIn("Claude 消息没发出去：btw_readonly " + tid[:14], lines)

    def test_side_chat_capabilities_by_origin(self):
        from agents.claude import ClaudeAgent, readonly_child, _BTW_READONLY_NOTE

        handler = self._handler(self._no_window_desktop(), "caps")
        parent = {"sessionId": f"local_{self.seed_id}", "btw": True}
        tid = self._seed_teleply(str(uuid.uuid4()), spawned_from=parent)
        desktop = self._seed_desktop(f"local_{uuid.uuid4()}", str(uuid.uuid4()), spawnedFrom=parent)
        self.assertIsNone(ClaudeAgent().capabilities_now(handler, tid))
        self.assertEqual(ClaudeAgent().capabilities_now(handler, desktop), readonly_child(_BTW_READONLY_NOTE))

    def test_console_send_queued_while_side_chat_busy(self):
        from agents.claude import ClaudeAgent

        key = str(uuid.uuid4())
        tid = self._seed_teleply(key, spawned_from={"sessionId": f"local_{self.seed_id}", "btw": True})
        handler = self._handler(self._no_window_desktop(), "busy-side")
        proc = SimpleNamespace(pid=123, poll=lambda: None)
        body = dict(id=tid, request_id="req_btwq_0001", text="第二条", silent=True)
        lines = []
        claude_headless.set_log(lines.append)
        self.addCleanup(claude_headless.set_log, None)
        with patch.multiple(claude_headless, _ACTIVE_CLIS={key}, _ACTIVE_PROCS={key: proc},
                            _ACTIVE_PIDS={proc.pid}, _NEXT_TURN_CTX={}), patch(
            "claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE
        ):
            res = ClaudeAgent().chat_send_with_references(handler, body)
            self.assertEqual(res["delivered_as"], "queued")
            self.assertEqual(res["reason_code"], "backend_session")
            with self.assertRaisesRegex(chats.InputNotSubmitted, "Claude 还在处理上一条消息，这条没发出去。等它答完再发。"):
                ClaudeAgent().chat_send_with_references(handler, {**body, "request_id": ""})
        items = json.loads((self.data_dir / "claude-queues" / f"next-{key}.json").read_bytes())["items"]
        self.assertEqual([item["text"] for item in items], ["第二条"])
        self.assertIn("Claude 消息没发出去：busy " + tid[:14], lines)

    def test_refusal_is_logged(self):
        from agents.claude import ClaudeAgent

        tid = self._seed_teleply(str(uuid.uuid4()))
        handler = self._handler(self._no_window_desktop(), "login")
        lines = []
        claude_headless.set_log(lines.append)
        self.addCleanup(claude_headless.set_log, None)
        with patch("claude_headless.can_run_headless", return_value=False), self.assertRaisesRegex(
            chats.InputNotSubmitted, "还没登录"
        ):
            ClaudeAgent().chat_send_with_references(handler, dict(id=tid, text="示例", silent=True))
        self.assertIn("Claude 消息没发出去：not_logged_in " + tid[:14], lines)

    def test_desktop_side_chat_never_uses_window_route(self):
        from agents.claude import ClaudeAgent

        cli = "56565656-1111-2222-3333-444444444444"
        tid = self._seed_desktop("local_78787878-1111-2222-3333-444444444444", cli,
                                 spawnedFrom={"sessionId": f"local_{self.seed_id}", "btw": True})
        desktop = self._no_window_desktop()
        handler = self._handler(desktop, "img-desktop-btw")
        # Console send, CLI not logged in: there is no window to fall back to, so the reason is reported
        with patch("claude_headless.can_run_headless", return_value=False), \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            with self.assertRaises(chats.InputNotSubmitted) as ctx:
                ClaudeAgent().chat_send_with_references(
                    handler, {"id": tid, "request_id": "req_dbtw_0001", "text": "中控台发给侧边对话", "silent": True})
        self.assertIn("电脑上的 Claude 命令行还没登录，这条消息没发出去。在电脑上运行一次 claude auth login 就能用。", str(ctx.exception))
        # Console send that wants a draft replaced: only the window can do that, and a side chat has no window
        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            with self.assertRaises(chats.InputNotSubmitted) as ctx:
                ClaudeAgent().chat_send_with_references(
                    handler, {"id": tid, "request_id": "req_dbtw_0002", "text": "带草稿的", "silent": True,
                              "replace_draft": "旧草稿"})
        self.assertIn("这是 Claude 侧边对话", str(ctx.exception))
        desktop.send.assert_not_called()

    def test_phone_send_queued_while_teleply_turn_is_running(self):
        from agents.claude import ClaudeAgent
        from claude_control import Controller

        desktop = self._window_desktop()
        handler = self._handler(desktop, "img-busy")
        handler.server.claude = Controller(desktop, catalog_path=self.root / "models.json")
        handler._json = Mock()
        agent = ClaudeAgent()
        key = self.seed_id.lower()
        proc = SimpleNamespace(pid=123, poll=lambda: None)
        body = {"id": f"local_{self.seed_id}", "request_id": "req_busy_0001", "text": "手机来的"}

        with patch.multiple(claude_headless, _ACTIVE_CLIS={key}, _ACTIVE_PROCS={key: proc},
                            _ACTIVE_PIDS={proc.pid}, _NEXT_TURN_CTX={}), \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            agent.http_send(handler, body)
            reply, = handler._json.call_args.args
            self.assertTrue(reply["ok"])
            self.assertEqual(reply["delivered_as"], "queued")
            self.assertEqual(reply["reason_code"], "backend_session")
            self.assertEqual(reply["text"], "这个后台会话不能插话，已排到本轮结束后")
            queue = self.data_dir / "claude-queues" / f"next-{key}.json"
            items = json.loads(queue.read_bytes())["items"]
            self.assertEqual([item["text"] for item in items], ["手机来的"])
            desktop.send.assert_not_called()

        with patch.multiple(claude_headless, _ACTIVE_CLIS={key}, _ACTIVE_PROCS={},
                            _ACTIVE_PIDS=set(), _NEXT_TURN_CTX={}), \
             patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
            handler._json.reset_mock()
            agent.http_send(handler, {**body, "request_id": "req_busy_0002"})
            reply, = handler._json.call_args.args
            self.assertNotIn("Claude 还在处理上一条消息，这条没发出去。等它答完再发。", str(reply))
            self.assertEqual(reply["delivered_as"], "send")
            desktop.send.assert_called_once()

    def test_console_next_step_button_windowless_or_window(self):
        import claude_control

        desktop = Mock()
        desktop.run.return_value = {"ok": True, "text": "已在电脑上点了「继续」"}
        ctrl = claude_control.Controller(desktop)
        box = {"tool_id": "tool-1", "ask": "", "actions": [{"label": "继续", "message": "请继续"}]}
        plain = {"app": "claude", "id": f"local_{self.seed_id}", "cli": self.seed_id, "cwd": str(self.work),
                 "title": "已有对话"}
        side = {**plain, "spawned_from": {"sessionId": "local_parent", "btw": True}}
        delivered = {"ok": True, "delivered": True}
        for name, item, sent, may_fall_back in (
            ("sent without the window", plain, delivered, True),
            ("windowless route not possible: the window route takes over", plain, None, True),
            ("a side chat may not fall back to the window", side, delivered, False),
        ):
            with self.subTest(name):
                desktop.run.reset_mock()
                with patch("chats.find", return_value=item), \
                     patch("chats.claude_open_next", return_value=box), \
                     patch("claude_headless.send_existing_headless", return_value=sent) as send:
                    res = ctrl.next_step(item["id"], "tool-1", 0, "继续", silent=True, handler=object())
                send.assert_called_once()
                self.assertIs(send.call_args.kwargs["allow_window_fallback"], may_fall_back)
                if sent is None:
                    desktop.run.assert_called_once()
                    self.assertEqual(res, desktop.run.return_value)
                else:
                    self.assertEqual(res["text"], "已在后台发送「继续」")
                    desktop.run.assert_not_called()

    def test_new_conversation_route_choice(self):
        from agents.claude import ClaudeAgent

        reached_window = chats.InputNotSubmitted("到窗口路线了")
        for name, data, logged_in, expect_headless in (
            ("phone, CLI logged in", {"attachments": []}, True, False),
            ("console, CLI not logged in", {"attachments": [], "silent": True}, False, False),
            ("console, CLI logged in", {"attachments": [], "silent": True}, True, True),
        ):
            with self.subTest(name):
                with patch("claude_headless.can_run_headless", return_value=logged_in) as asked, \
                     patch("claude_headless.run_new_headless") as headless, \
                     patch("new_conversations.chats.require_send_desktop", side_effect=reached_window):
                    if expect_headless:
                        ClaudeAgent().run_new(Mock(), "rid-1", data, Mock())
                        headless.assert_called_once()
                    else:
                        with self.assertRaises(chats.InputNotSubmitted) as ctx:
                            ClaudeAgent().run_new(Mock(), "rid-1", data, Mock())
                        self.assertIn("到窗口路线了", str(ctx.exception))
                        headless.assert_not_called()
                    if "silent" not in data:
                        asked.assert_not_called()

    def test_direct_silent_call_keeps_strict_errors(self):
        item = next(s for s in chats.claude_sessions(50) if s["id"] == f"local_{self.seed_id}")
        handler = self._handler(self._no_window_desktop(), "img-strict")
        tid = item["id"]
        for occupied, words in (
            ({self.seed_id.lower()}, "这段对话正开在电脑的 Claude 窗口里，这条消息没发出去。先在 Claude 窗口里关掉这段对话再发，或者分叉出一段新对话。"),
            ({tid.lower()}, "这段对话正开在电脑的 Claude 窗口里，这条消息没发出去。先在 Claude 窗口里关掉这段对话再发，或者分叉出一段新对话。"),
            ({claude_headless.OCCUPANCY_UNKNOWN}, "现在查不到这段对话有没有开在电脑的 Claude 窗口里，为了不让两边同时写同一段对话，这条消息没发出去。过一会儿再试。"),
        ):
            with patch("claude_headless.can_run_headless", return_value=True), \
                 patch("claude_headless.desktop_occupied_cli_ids", return_value=occupied), \
                 patch("claude_headless.subprocess.Popen", side_effect=self._NO_CLAUDE_EXE):
                with self.assertRaises(chats.InputNotSubmitted) as ctx:
                    claude_headless.send_existing_headless(handler, item, tid, "直接调用", [], {"silent": True})
            self.assertIn(words, str(ctx.exception))
        with patch("claude_headless.can_run_headless", return_value=False):
            with self.assertRaises(chats.InputNotSubmitted) as ctx:
                claude_headless.send_existing_headless(handler, item, tid, "直接调用", [], {"silent": True})
        self.assertIn("电脑上的 Claude 命令行还没登录，这条消息没发出去。在电脑上运行一次 claude auth login 就能用。", str(ctx.exception))
        # Without silent a direct caller is told to use the window route, as before
        with patch("claude_headless.can_run_headless", return_value=False):
            self.assertIsNone(claude_headless.send_existing_headless(handler, item, tid, "直接调用", [], {}))


if __name__ == "__main__":
    unittest.main()
