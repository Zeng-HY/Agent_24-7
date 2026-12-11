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

        # 1) When occupied by Claude Desktop tab + silent=True -> refuses cleanly without popping window
        with patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless.desktop_occupied_cli_ids", return_value={self.seed_id.lower()}):
            with self.assertRaises(chats.InputNotSubmitted) as ctx:
                agent.chat_send_with_references(handler, {
                    "id": tid,
                    "request_id": "req_occupied_0001",
                    "text": "测试占用拦截",
                    "silent": True,
                })
            self.assertIn("正在电脑上的 Claude 窗口里打开着", str(ctx.exception))
        desktop.send.assert_not_called()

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


if __name__ == "__main__":
    unittest.main()
