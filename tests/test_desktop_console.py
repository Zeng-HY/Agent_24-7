import json
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import chats
import claude_control
import claude_headless
import console_layout
import relay_controller
import remote
import static_parts
from agents.claude import ClaudeAgent


class DesktopConsoleBackendTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.work = self.root / "proj"
        self.work.mkdir()
        self.cli_id = "22222222-3333-4444-5555-666666666666"
        self.tid = f"local_{self.cli_id}"
        self.tpath = self.root / f"{self.cli_id}.jsonl"
        self.tpath.write_text(
            json.dumps({
                "type": "user",
                "uuid": "u1",
                "timestamp": "2026-12-10T09:00:00.000Z",
                "sessionId": self.cli_id,
                "cwd": str(self.work),
                "message": {"role": "user", "content": [{"type": "text", "text": "测试静默状态"}]},
            }, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    def tearDown(self):
        self.temp.cleanup()

    def test_standalone_console_launcher_is_gone(self):
        root = Path(relay_controller.__file__).resolve().parent
        for name in ('desktop_console.py', '打开中控台.cmd'):
            self.assertFalse((root / name).exists())
        for name in ('relay_desktop.py', 'relay_controller.py'):
            source = (root / name).read_text(encoding='utf-8')
            self.assertNotIn('desktop_console', source)
            self.assertNotIn('--console', source)

    def test_open_console_without_embedded_console_only_shows_the_window(self):
        c = relay_controller.DesktopController.__new__(relay_controller.DesktopController)
        c.shell = None
        c.window = Mock()
        c.stop = threading.Event()
        c.cfg = {'port': 8765, 'token': 't'}
        with patch.object(relay_controller.subprocess, 'Popen') as popen, \
             patch.object(relay_controller.webbrowser, 'open') as browser, \
             patch.object(relay_controller.desktop, 'backend') as backend, \
             patch.object(relay_controller.desktop, 'healthy', return_value=False):
            c.open_console()
            for fn in (popen, browser, backend):
                fn.assert_not_called()
            c.window.show.assert_called_once_with()

    def test_open_console_with_embedded_console_switches_the_page(self):
        c = relay_controller.DesktopController.__new__(relay_controller.DesktopController)
        c.shell = Mock(enable_console=True)
        c.window = Mock()
        c.step = 0
        c.page = 'status'
        c.settings_open = True
        c.nav_history = ['status']
        c.ensure_local_backend = Mock()
        c.open_console()
        self.assertEqual(c.page, 'console')
        self.assertFalse(c.settings_open)
        self.assertEqual(c.nav_history, [])
        for fn in (c.shell.console_view, c.ensure_local_backend, c.window.show, c.shell.restore_if_minimized):
            fn.assert_called_once_with()

    def test_quiet_state_never_touches_desktop_uia_or_unminimizes(self):
        desktop = Mock()
        desktop._claude_unminimize.side_effect = AssertionError("Must never unminimize Claude Desktop")
        desktop.run.side_effect = AssertionError("Must never run desktop UIA in silent mode")
        ctrl = claude_control.Controller(desktop)

        fake_item = {
            "app": "claude",
            "id": self.tid,
            "cli": self.cli_id,
            "cwd": str(self.work),
            "folder": self.work.name,
            "title": "静默测试会话",
            "path": self.tpath,
        }
        with patch("chats.find", return_value=fake_item), \
             patch("chats.conv_path", return_value=self.tpath), \
             patch("claude_control.settings", return_value={"model": "claude-opus-5-5", "effort": "high", "mode": "auto"}), \
             patch("claude_headless.turn_owner", return_value=(101, 42)), \
             patch("claude_headless.is_busy_headless", return_value=True):
            st = ctrl.state(self.tid, fresh=True, silent=True)

        desktop._claude_unminimize.assert_not_called()
        desktop.run.assert_not_called()
        self.assertTrue(st["available"])
        self.assertFalse(st["on_screen"])
        self.assertTrue(st["running"])
        self.assertIn("stop_token", st)

        with patch("chats.find", return_value=fake_item), \
             patch("chats.conv_path", return_value=self.tpath), \
             patch("claude_control.settings", return_value={"model": "claude-opus-5-5"}), \
             patch("claude_headless.stop_headless", return_value=True) as stop_mock, \
             patch("claude_headless.is_busy_headless", return_value=False):
            res = ctrl.choose(self.tid, st["stop_token"])
        stop_mock.assert_called_once_with(self.cli_id, expected=(101, 42))
        self.assertTrue(res["ok"])
        self.assertTrue(res["killed"])
        desktop.run.assert_not_called()

    def test_claude_agent_new_options_falls_back_to_headless_models_when_logged_in(self):
        agent = ClaudeAgent()
        svc = SimpleNamespace(claude=Mock())
        svc.claude.new_options.return_value = {
            "models": [],
            "note": "还没从电脑读到",
            "permissions": {"options": [{"value": "auto", "name": "Auto"}]},
        }
        with patch("claude_headless.can_run_headless", return_value=True):
            opts = agent.new_options(svc)
        self.assertGreaterEqual(len(opts["models"]), 3)
        self.assertEqual(opts["models"][0]["model_id"], "claude-opus-5-5")
        self.assertEqual(opts["note"], "")

    def test_relay_controller_exposes_open_console_action(self):
        self.assertIn("open-console", relay_controller.ACTIONS)
        self.assertEqual(relay_controller.local_action("agentremote-action://open-console"), "open-console")

    def test_static_console_assets_registered_and_stamped(self):
        self.assertIn("/console.css", remote.STATIC_FILES)
        self.assertIn("/console-ui.js", remote.STATIC_FILES)
        raw_html = (remote.HERE / "remote.html").read_bytes()
        stamped = remote.stamp_page(raw_html).decode("utf-8")
        self.assertIn("/console.css?v=", stamped)
        self.assertIn("/console-ui.js?v=", stamped)

    def test_console_layout_store_groups_cross_agent_docking_and_cycle_guard(self):
        store_path = self.root / "console-layout.json"
        store = console_layout.ConsoleLayoutStore(store_path)

        created = store.apply({
            "action": "create_group",
            "name": "遥应中控台工作组",
            "color": "green",
            "folder": str(self.root),
            "items": ["claude:local_1"],
            "metas": {"claude:local_1": {"app": "claude", "id": "local_1", "title": "Claude 方案会话", "folder": "agent_remote"}},
        })
        gid = created["created_group_id"]
        self.assertEqual(created["groups"][0]["name"], "遥应中控台工作组")
        self.assertEqual(created["groups"][0]["items"], ["claude:local_1"])

        # Add Codex & Antigravity chats at specific manual positions (cross-agent mixed grouping)
        store.apply({
            "action": "move_item",
            "key": "codex:cx_1",
            "target_kind": "group",
            "target_id": gid,
            "index": 0,
            "meta": {"app": "codex", "id": "cx_1", "title": "Codex 核查会话"},
        })
        st = store.apply({
            "action": "move_item",
            "key": "antigravity:ag_1",
            "target_kind": "group",
            "target_id": gid,
            "index": 1,
            "meta": {"app": "antigravity", "id": "ag_1", "title": "Antigravity 实现会话"},
        })
        self.assertEqual(st["groups"][0]["items"], ["codex:cx_1", "antigravity:ag_1", "claude:local_1"])

        # Hierarchical docking: dock DeepSeek chat under Claude chat
        st = store.apply({
            "action": "move_item",
            "key": "deepseek:ds_1",
            "target_kind": "parent",
            "target_id": "claude:local_1",
            "meta": {"app": "deepseek", "id": "ds_1", "title": "DeepSeek 术语提取"},
        })
        self.assertEqual(st["docked"]["deepseek:ds_1"], "claude:local_1")

        # Cycle prevention: docking parent under its own child must be rejected
        with self.assertRaises(ValueError):
            store.apply({
                "action": "move_item",
                "key": "claude:local_1",
                "target_kind": "parent",
                "target_id": "deepseek:ds_1",
            })
        with self.assertRaises(ValueError):
            store.apply({
                "action": "move_item",
                "key": "claude:local_1",
                "target_kind": "parent",
                "target_id": "claude:local_1",
            })

        # Reload from disk and verify full persistence + dissolve group retains conversations safely
        reloaded = console_layout.ConsoleLayoutStore(store_path).get()
        self.assertEqual(reloaded["groups"][0]["items"], ["codex:cx_1", "antigravity:ag_1", "claude:local_1"])
        self.assertEqual(reloaded["docked"]["deepseek:ds_1"], "claude:local_1")

        after_dissolve = store.apply({"action": "delete_group", "group_id": gid})
        self.assertEqual(after_dissolve["groups"], [])
        self.assertEqual(after_dissolve["docked"]["deepseek:ds_1"], "claude:local_1")

    def test_claude_native_silent_model_effort_mode_switch_and_headless_cli_flags(self):
        desktop = Mock()
        desktop._claude_unminimize.side_effect = AssertionError("Must never unminimize Claude")
        desktop.run.side_effect = AssertionError("Must never invoke desktop UIA in silent console mode")
        ctrl = claude_control.Controller(desktop)

        fake_item = {
            "app": "claude",
            "id": self.tid,
            "cli": self.cli_id,
            "cwd": str(self.work),
            "folder": self.work.name,
            "title": "原生模型切换测试",
            "path": self.tpath,
        }
        settings_file = self.root / "claude-native-settings.json"
        with patch("claude_headless._native_settings_path", return_value=settings_file), \
             patch("chats.find", return_value=fake_item), \
             patch("chats.conv_path", return_value=self.tpath), \
             patch("claude_control.settings", return_value={"model": "claude-opus-5-5", "effort": "high", "mode": "auto"}):
            # 1) Reading catalog & menu in silent mode never calls desktop.run
            cat = ctrl.catalog(self.tid, fresh=True, silent=True)
            self.assertTrue(cat["native"])
            self.assertGreaterEqual(len(cat["model"]), 3)
            desktop.run.assert_not_called()

            # 2) Switching model -> Sonnet 5.5, effort -> Medium (step 1), mode -> Plan in silent mode
            r_model = ctrl.select_setting(self.tid, "model", "Sonnet 5.5", silent=True)
            self.assertTrue(r_model["ok"])
            self.assertEqual(r_model["state"]["model_label"], "Sonnet 5.5")

            r_eff = ctrl.select_setting(self.tid, "effort", "Effort", value=1, silent=True)
            self.assertTrue(r_eff["ok"])
            self.assertEqual(r_eff["state"]["effort_label"], "Medium")

            r_mode = ctrl.select_setting(self.tid, "mode", "Plan Claude plans before making changes", silent=True)
            self.assertTrue(r_mode["ok"])
            self.assertEqual(r_mode["state"]["mode_label"], "Plan")
            self.assertEqual(r_mode["state"]["settings"]["mode"], "plan")
            desktop.run.assert_not_called()

            # 3) Next message + slash skill execution passes --model, --effort, --permission-mode to claude.exe
            captured_spawn = {}
            def fake_spawn(exe, **kwargs):
                captured_spawn.update(kwargs)
                done = threading.Event()
                done.set()
                return Mock(returncode=0), [], done, done

            fake_handler = SimpleNamespace(server=SimpleNamespace(codex=Mock()))
            with patch("claude_headless.can_run_headless", return_value=True), \
                 patch("claude_headless.desktop_occupied_cli_ids", return_value=set()), \
                 patch("claude_headless.find_claude_exe", return_value=Path("C:/fake/claude.exe")), \
                 patch("claude_headless._spawn_turn", side_effect=fake_spawn):
                send_res = claude_headless.send_existing_headless(
                    fake_handler, fake_item, self.tid, "/write-clear-chinese 润色这段结论", [], {"silent": True}
                )
            self.assertIsNotNone(send_res)
            self.assertTrue(send_res["delivered"])
            self.assertEqual(captured_spawn["model_id"], "claude-sonnet-5-5")
            self.assertEqual(captured_spawn["effort_cli"], "medium")
            self.assertEqual(captured_spawn["perm_cli"], "plan")

    def test_open_local_target_loopback_guard_folder_file_and_runnable_safety(self):
        doc_file = self.work / "report.pdf"
        doc_file.write_bytes(b"%PDF-1.4")
        script_file = self.work / "danger.bat"
        script_file.write_text("@echo off\n", encoding="utf-8")

        opened_files = []
        explorer_calls = []

        # 1) Remote IP or proxied header must be blocked
        with self.assertRaises(PermissionError):
            console_layout.open_local_target(
                {"href": str(doc_file)}, client_ip="100.64.0.9", headers={},
                opener=opened_files.append, explorer_runner=explorer_calls.append,
            )
        with self.assertRaises(PermissionError):
            console_layout.open_local_target(
                {"href": str(doc_file)}, client_ip="127.0.0.1", headers={"Tailscale-User-Login": "u@example.com"},
                opener=opened_files.append, explorer_runner=explorer_calls.append,
            )

        # 2) Folder opens directly in Windows Explorer
        r_dir = console_layout.open_local_target(
            {"href": self.work.as_uri()}, client_ip="127.0.0.1", headers={},
            opener=opened_files.append, explorer_runner=explorer_calls.append,
        )
        self.assertEqual(r_dir["opened"], "folder")
        self.assertEqual(explorer_calls[-1], ["explorer.exe", str(self.work.resolve())])

        # 3) Safe document opens in default desktop viewer
        r_doc = console_layout.open_local_target(
            {"href": "report.pdf#L12", "cwd": str(self.work)}, client_ip="127.0.0.1", headers={},
            opener=opened_files.append, explorer_runner=explorer_calls.append,
        )
        self.assertEqual(r_doc["opened"], "file")
        self.assertEqual(opened_files[-1], str(doc_file.resolve()))

        # 4) Executable/script (.bat) NEVER executes; opens as plain text in Notepad
        before_open_count = len(opened_files)
        notepad_calls = []
        r_bat = console_layout.open_local_target(
            {"href": str(script_file)}, client_ip="127.0.0.1", headers={},
            notepad=notepad_calls.append, opener=opened_files.append, revealer=explorer_calls.append,
        )
        self.assertEqual(r_bat["opened"], "notepad")
        self.assertEqual(len(opened_files), before_open_count)
        self.assertEqual(notepad_calls, [str(script_file.resolve())])

    def test_html_reads_past_two_mib_without_relaxing_text_limits(self):
        def read(path):
            return console_layout.preview_local_target({"href":str(path)}, client_ip="127.0.0.1", headers={})
        report = self.work / "screens.html"
        source = self.work / "large.txt"
        payload = b"<script>" + b"a" * (2 << 20) + b"</script><img src='end.png'>"
        report.write_bytes(payload)
        source.write_bytes(payload)
        html = read(report)
        self.assertEqual(html["view"], "html")
        self.assertFalse(html["truncated"])
        self.assertTrue(html["text"].endswith("<img src='end.png'>"))
        self.assertTrue(read(source)["truncated"])
        with report.open("wb") as stream:
            stream.truncate((32 << 20) + 1)
        self.assertEqual(read(report)["kind"], "download")

    def test_preview_local_target_markdown_code_folder_and_sensitive_guard(self):
        md_file = self.work / "spec.md"
        md_file.write_text("# Design Spec\n\nFormula $a^2 + b^2 = c^2$.\n", encoding="utf-8")
        py_file = self.work / "worker.py"
        py_file.write_text("\n".join(f"line_{i} = {i}" for i in range(1, 25)) + "\n", encoding="utf-8")
        env_file = self.work / ".env"
        env_file.write_text("SECRET_KEY=top-secret\n", encoding="utf-8")

        # 1) Reject non-loopback or proxy-forwarded preview calls
        with self.assertRaises(PermissionError):
            console_layout.preview_local_target({"href": str(md_file)}, client_ip="100.64.0.9", headers={})
        with self.assertRaises(PermissionError):
            console_layout.preview_local_target({"href": str(md_file)}, client_ip="127.0.0.1", headers={"X-Forwarded-For": "1.2.3.4"})

        # 2) Local console can preview .env
        preview = console_layout.preview_local_target({"href": str(env_file)}, client_ip="127.0.0.1", headers={})
        self.assertIn("SECRET_KEY=top-secret", preview["text"])

        # 3) Folder directory listing includes .env and lists spec.md & worker.py
        folder_res = console_layout.preview_local_target({"href": str(self.work)}, client_ip="127.0.0.1", headers={})
        self.assertTrue(folder_res["ok"])
        self.assertEqual(folder_res["view"], "folder")
        entry_names = [e["name"] for e in folder_res["entries"]]
        self.assertIn("spec.md", entry_names)
        self.assertIn("worker.py", entry_names)
        self.assertIn(".env", entry_names)

        # 4) Markdown preview & Python code preview with #L12 line anchor
        md_res = console_layout.preview_local_target({"href": f"file:///{str(md_file).replace(chr(92), '/')}"}, client_ip="127.0.0.1", headers={})
        self.assertEqual(md_res["view"], "markdown")
        self.assertIn("Formula $a^2 + b^2 = c^2$", md_res["text"])

        py_res = console_layout.preview_local_target({"href": "worker.py#L12", "cwd": str(self.work)}, client_ip="127.0.0.1", headers={})
        self.assertEqual(py_res["view"], "code")
        self.assertEqual(py_res["line"], 12)
        self.assertIn("line_12 = 12", py_res["text"])

    def test_create_console_sidechat_claude_native_btw_and_fork(self):
        fake_parent = {
            "app": "claude",
            "id": self.tid,
            "cli": self.cli_id,
            "cwd": str(self.work),
            "folder": self.work.name,
            "title": "主方案对话",
            "path": self.tpath,
        }
        idx_dir = self.root / "headless_idx"
        idx_dir.mkdir()
        spawned_calls = []

        def fake_spawn(exe, *, cli_id, cwd, resume, user_msg, model_id=None, effort_cli=None, perm_cli=None, title="", fork_from_cli=None, spawned_from=None, keep_open=False, tpath=None):
            spawned_calls.append({
                "cli_id": cli_id,
                "resume": resume,
                "fork_from_cli": fork_from_cli,
                "spawned_from": spawned_from,
                "text": user_msg["message"]["content"][0]["text"],
            })
            claude_headless.write_session_index(cli_id, cwd=cwd, title=title, model_id=model_id, permission_mode=perm_cli, spawned_from=spawned_from)
            done = threading.Event()
            done.set()
            return Mock(pid=77777), [], done, done

        server = SimpleNamespace(
            claude=None,
            console_layout=console_layout.ConsoleLayoutStore(self.root / "layout.json"),
            delegations=Mock(),
            history=Mock(),
        )
        with patch("chats.find", return_value=fake_parent), \
             patch("chats.conv_path", return_value=self.tpath), \
             patch("claude_headless.find_claude_exe", return_value=Path("C:/fake/claude.exe")), \
             patch("claude_headless.can_run_headless", return_value=True), \
             patch("claude_headless._headless_index_dir", return_value=idx_dir), \
             patch("claude_headless._spawn_turn", side_effect=fake_spawn):
            # 1) Native Claude SideChat (btw: True)
            r_side = console_layout.create_console_sidechat(server, {
                "parent": {"app": "claude", "id": self.tid, "title": "主方案对话", "cwd": str(self.work)},
                "app": "claude",
                "mode": "side_chat",
                "text": "顺便问下这段接口的参数含义？",
                "quote": "open_local_target(body, client_ip=...)",
            })
            self.assertTrue(r_side["ok"])
            self.assertEqual(r_side["kind"], "side_chat")
            self.assertEqual(spawned_calls[-1]["fork_from_cli"], None)
            self.assertEqual(spawned_calls[-1]["spawned_from"], {"sessionId": self.tid, "btw": True})
            self.assertIn("> open_local_target", spawned_calls[-1]["text"])

            # Verify written index JSON carries spawnedFrom so Claude Desktop & _claude_lineage recognize it as side_chat
            idx_json = json.loads((idx_dir / f"{r_side['id']}.json").read_text(encoding="utf-8"))
            self.assertEqual(idx_json["spawnedFrom"], {"sessionId": self.tid, "btw": True})

            # 2) Native Claude Fork (--fork-session)
            r_fork = console_layout.create_console_sidechat(server, {
                "parent": {"app": "claude", "id": self.tid, "title": "主方案对话", "cwd": str(self.work)},
                "app": "claude",
                "mode": "fork",
                "text": "基于前文分叉出一版简化方案",
            })
            self.assertTrue(r_fork["ok"])
            self.assertEqual(r_fork["kind"], "fork")
            self.assertEqual(spawned_calls[-1]["fork_from_cli"], self.cli_id)
            self.assertEqual(spawned_calls[-1]["spawned_from"], {"sessionId": self.tid, "sideSession": True, "userFork": True})


class DesktopConsoleBrowserTests(unittest.TestCase):
    """End-to-end headless Chromium verification of Phase 2 & Phase 3 two-pane console, 4-agent switcher, custom groups & drag-and-drop."""

    def test_two_pane_console_grouping_drag_drop_and_four_agent_switching_in_chromium(self):
        self.check_console(glass=False)

    def test_glass_console_in_chromium(self):
        self.check_console(glass=True)

    def test_mono_desktop_default_and_theme_switching(self):
        self.check_console(glass=None)

    def check_console(self, *, glass):
        mono = glass is None
        try:
            from playwright.sync_api import sync_playwright
        except Exception as exc:
            self.skipTest(f"Playwright unavailable: {exc}")

        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        layout_store = console_layout.ConsoleLayoutStore(Path(temp_dir.name) / "console-layout.json")

        token = "test-console-token-123"
        recorded_silent_headers: list[tuple[str, str]] = []

        from agents import registry as agent_registry
        all_ids = ["codex", "claude", "deepseek", "antigravity"]
        manifests = agent_registry.manifests_for(all_ids)
        caps = remote.agent_legacy.page_capabilities(all_ids)
        machine_facts = {
            "name": "测试工作站",
            "apps": all_ids,
            "voice": False,
            "version": remote.VERSION,
            "agents": manifests,
            **caps,
        }

        sample_chats = [
            {"app": "codex", "id": "cx-1", "title": "Codex 代码核查会话", "folder": "agent_remote", "cwd": "D:\\Work\\agent_remote", "status": "idle", "updated": 1796890000000, "preview": "已完成管道静默验证"},
            {"app": "claude", "id": "local_22222222-3333-4444-5555-666666666666", "title": "Claude 方案撰写会话", "folder": "agent_remote", "cwd": "D:\\Work\\agent_remote", "status": "idle", "updated": 1796889000000, "preview": "设计规范已更新"},
            {"app": "deepseek", "id": "ds-1", "title": "DeepSeek 批量提取会话", "folder": "translation", "cwd": "D:\\Work\\sample_docs", "status": "running", "updated": 1796888000000, "preview": "正在处理第 3 批"},
            {"app": "antigravity", "id": "ag-1", "title": "Antigravity 中控台开发", "folder": "Work", "cwd": "D:\\Work", "status": "idle", "updated": 1796887000000, "preview": "双栏布局已就绪"},
        ]

        class FixtureHandler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def _send_bytes(self, code: int, data: bytes, ctype: str):
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _send_json(self, obj, code: int = 200):
                self._send_bytes(code, json.dumps(obj, ensure_ascii=False).encode("utf-8"), "application/json; charset=utf-8")

            def do_GET(self):
                sp = urlsplit(self.path)
                path = sp.path
                q = {k: v[-1] for k, v in parse_qs(sp.query).items()}
                if path.startswith("/api/"):
                    recorded_silent_headers.append((path, self.headers.get("X-Teleply-Silent") or ""))
                if path in remote.STATIC_FILES:
                    fname, ctype = remote.STATIC_FILES[path]
                    raw = static_parts.read(remote.HERE / "static", fname)
                    if fname == "manifest.webmanifest":
                        raw = raw.replace(b"__TELEPLY_VERSION__", remote.VERSION.encode("ascii"))
                    self._send_bytes(200, raw, ctype)
                    return
                if path == "/":
                    page = remote.stamp_page((remote.HERE / "remote.html").read_bytes())
                    facts = json.dumps(machine_facts, ensure_ascii=False).replace("<", "\\u003c")
                    page = page.replace(b"<!--machine-->", f"<script>window.MACHINE={facts};</script>".encode("utf-8"), 1)
                    self._send_bytes(200, page, "text/html; charset=utf-8")
                    return
                if path == "/api/console/layout":
                    self._send_json(layout_store.get())
                    return
                if path == "/api/status":
                    self._send_json({"ok": True, "ui_version": remote.VERSION, "chat": {"available": True, "error": ""}})
                    return
                if path == "/api/chats":
                    app = q.get("app", "all")
                    wanted = None if not app or app == "all" else set(app.split(","))
                    items = [c for c in sample_chats if wanted is None or c["app"] in wanted]
                    self._send_json({"items": items, "total": len(items), "has_more": False, "next_cursor": ""})
                    return
                if path == "/api/composer/commands":
                    self._send_json({
                        "items": [
                            {"name": "compact", "text": "/compact", "title": "压缩上下文", "detail": "压缩早期对话", "scope": "内置命令"},
                            {"name": "write-clear-chinese", "text": "/write-clear-chinese", "title": "", "detail": "清晰自然中文写作与改写", "scope": "个人技能"},
                        ]
                    })
                    return
                if path == "/api/chat":
                    app, cid = q.get("app", ""), q.get("id", "")
                    hit = next((c for c in sample_chats if c["app"] == app and c["id"] == cid), sample_chats[0])
                    rich_md = (
                        "> [!IMPORTANT]\n"
                        "> English prose renders in Source Serif 4 while keeping `inline_code($HOME)` and \\$100 intact.\n\n"
                        "本机服务地址：http://127.0.0.1:8776/ ，项目目录：[agent_remote](file:///D:/Work/agent_remote)，规范文档：[spec.md](file:///D:/Work/agent_remote/spec.md)，密钥文件：[.env](file:///D:/Work/agent_remote/.env)。\n"
                        "行内公式 $E = mc^2$ 与独立公式：\n\n"
                        "$$\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}$$"
                    )
                    self._send_json({
                        "app": hit["app"],
                        "id": hit["id"],
                        "title": hit["title"],
                        "folder": hit["folder"],
                        "cwd": hit["cwd"],
                        "status": hit["status"],
                        "messages": [
                            {"id": "m1", "role": "user", "text": "你好，测试消息", "time": "2026-12-10T09:00:00Z"},
                            {
                                "id": "m2",
                                "role": "assistant",
                                "text": rich_md,
                                "time": "2026-12-10T09:00:02Z",
                                "files": [],
                                "file_notes": [
                                    {"href": "file:///D:/Work/agent_remote/.env", "reason": "denied", "text": "出于安全，遥应不让手机读这个文件（可能含密钥或登录信息）"},
                                    {"href": "file:///D:/Work/agent_remote", "reason": "folder", "text": "这是文件夹，可以在「电脑上的文件」里看"}
                                ],
                            },
                        ],
                        "has_more": False,
                        "has_newer": False,
                        "next_cursor": "",
                        "runtime": {"model": "test-model", "context_state": "none"},
                    })
                    return
                if path == "/api/chat/projects":
                    self._send_json({
                        "apps": [
                            {"app": "codex", "name": "Codex", "projects": [{"key": "p1", "name": "agent_remote", "folder": "D:\\Work\\agent_remote", "count": 1, "items": [sample_chats[0]]}]},
                            {"app": "claude", "name": "Claude", "projects": [{"key": "p2", "name": "agent_remote", "folder": "D:\\Work\\agent_remote", "count": 1, "items": [sample_chats[1]]}]},
                        ]
                    })
                    return
                if path == "/api/chat/folders":
                    self._send_json({
                        "folders": ["D:\\Work\\agent_remote", "D:\\Work\\sample_docs"],
                        "items": [
                            {"path": "D:\\Work\\agent_remote", "name": "agent_remote", "sources": ["codex", "claude"]},
                            {"path": "D:\\Work\\sample_docs", "name": "sample_docs", "sources": ["claude", "deepseek"]},
                        ],
                    })
                    return
                if path == "/api/chat/new/options" or path.endswith("/options"):
                    self._send_json({
                        "models": [{"id": "m-default", "label": "主力模型", "efforts": [{"id": "high", "label": "高"}], "default_effort": "high"}],
                        "note": "",
                        "permissions": {"default_label": "默认权限", "options": [{"value": "auto", "name": "Auto", "description": "自动执行"}]},
                    })
                    return
                if path in ("/api/codex/state", "/api/claude/state", "/api/deepseek/state") or path.endswith("/state"):
                    self._send_json({"available": True, "on_screen": False, "running": False, "settings": {"model": "m-default"}, "actions": [], "questions": []})
                    return
                if path == "/api/events":
                    self._send_bytes(200, b"", "text/event-stream")
                    return
                self._send_json({"ok": True})

            def do_POST(self):
                sp = urlsplit(self.path)
                recorded_silent_headers.append((sp.path, self.headers.get("X-Teleply-Silent") or ""))
                length = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(length) if length else b"{}"
                if sp.path == "/api/console/layout":
                    body = json.loads(raw.decode("utf-8") or "{}")
                    self._send_json(layout_store.apply(body))
                    return
                if sp.path == "/api/console/preview-local":
                    body = json.loads(raw.decode("utf-8") or "{}")
                    href = str(body.get("href") or "")
                    if href.endswith("spec.md"):
                        self._send_json({
                            "ok": True,
                            "name": "spec.md",
                            "path": "D:\\Work\\agent_remote\\spec.md",
                            "ext": "md",
                            "size": 256,
                            "modified": 1796890000000,
                            "kind": "text",
                            "view": "markdown",
                            "text": "# 右侧内置预览规范\n\n支持公式 $\\alpha + \\beta = \\gamma$ 与代码：\n\n```python\nok = True\n```",
                            "truncated": False,
                            "total_size": 256,
                        })
                    else:
                        self._send_json({
                            "ok": True,
                            "kind": "folder",
                            "view": "folder",
                            "name": "agent_remote",
                            "path": "D:\\Work\\agent_remote",
                            "entries": [
                                {"name": "spec.md", "path": "D:\\Work\\agent_remote\\spec.md", "is_dir": False, "ext": "md", "size": 256, "modified": 1796890000000},
                            ],
                        })
                    return
                if sp.path == "/api/console/sidechat/create":
                    body = json.loads(raw.decode("utf-8") or "{}")
                    side_chat_row = {
                        "app": body.get("app") or "claude",
                        "id": "local_sidechat_001",
                        "title": (body.get("text") or "侧边提问")[:40],
                        "folder": "agent_remote",
                        "cwd": "D:\\Work\\agent_remote",
                        "status": "idle",
                        "updated": 1796895000000,
                        "preview": "这是来自右侧并排 SideChat 的回复",
                        "kind": body.get("mode") or "side_chat",
                        "parent": (body.get("parent") or {}).get("id") or "",
                    }
                    sample_chats.insert(0, side_chat_row)
                    self._send_json({"ok": True, **side_chat_row})
                    return
                if sp.path == "/api/chat/new/draft":
                    self._send_json({"request_id": "draft-req-001"})
                    return
                self._send_json({"ok": True, "text": "已处理"})

        server = ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        port = server.server_address[1]
        base_url = f"http://127.0.0.1:{port}/?t={token}&console=1"

        page_errors: list[str] = []
        try:
            with sync_playwright() as p:
                browser = None
                last_err = None
                for launch_kwargs in (
                    {"channel": "msedge", "headless": True},
                    {"channel": "chrome", "headless": True},
                    {"headless": True},
                ):
                    try:
                        browser = p.chromium.launch(**launch_kwargs)
                        break
                    except Exception as exc:
                        last_err = exc
                if browser is None:
                    self.skipTest(f"No Chromium/Edge executable available: {last_err}")
                context = browser.new_context(viewport={"width": 1360, "height": 860})
                # Test the two legacy preferences explicitly. Mono is the new default.
                if not mono:
                    skin = "glass" if glass else "classic"
                    context.add_init_script(f"localStorage.setItem('teleply.console.skin','{skin}')")
                page = context.new_page()
                page.on("pageerror", lambda err: page_errors.append(str(err)))

                page.goto(base_url, wait_until="networkidle")
                page.wait_for_function("() => window.consoleUI && window.consoleUI.isDesktop()")

                # 1) All modules in pageParts must load cleanly with status === 'ready'
                bad_parts = page.evaluate("() => window.pageParts.snapshot().filter(r => r.status !== 'ready')")
                self.assertEqual(bad_parts, [], f"Unready pageParts: {bad_parts}")
                self.assertEqual(page_errors, [], f"JS page errors: {page_errors}")

                if mono:
                    self.assertEqual(page.get_attribute("html","data-console-design"), "mono")
                    self.assertEqual(page.locator("#consoleSidebar .mono-agents .mono-agent").count(), 4)
                    self.assertTrue(page.locator("#consoleSidebar .chips").is_hidden())

                # 2) Two-pane layout + single-row filter chips (no awkward 2-row wrapping!)
                layout_metrics = page.evaluate("""() => {
                    const chips = [...document.querySelectorAll('#consoleSidebar .chips .chip')];
                    const chipTops = new Set(chips.map(c => Math.round(c.getBoundingClientRect().top)));
                    return {
                        consoleAttr: document.documentElement.dataset.console,
                        stage: document.documentElement.dataset.consoleStage,
                        sidebarWidth: document.getElementById('consoleSidebar').getBoundingClientRect().width,
                        mainWidth: document.getElementById('consoleMain').getBoundingClientRect().width,
                        newApps: [...document.querySelectorAll('#newSheet .new-apps button')].map(b => b.dataset.app),
                        chipRowCount: chipTops.size,
                        footerText: document.getElementById('serviceStatus').textContent,
                    };
                }""")
                self.assertEqual(layout_metrics["consoleAttr"], "1")
                self.assertEqual(layout_metrics["stage"], "new")
                if glass or mono:
                    self.assertAlmostEqual(layout_metrics["sidebarWidth"], 286 if mono else 252, delta=1)
                    self.assertEqual(page.locator("#consoleAgentStrip button").count(), 4)
                else:
                    self.assertGreaterEqual(layout_metrics["sidebarWidth"], 280)
                self.assertGreater(layout_metrics["mainWidth"], 700)
                self.assertEqual(layout_metrics["newApps"], ["codex", "claude", "deepseek", "antigravity"])
                self.assertEqual(layout_metrics["chipRowCount"], 1, "Filter chips must fit cleanly on one single row")
                self.assertEqual("本机服务在线", layout_metrics["footerText"])
                self.assertIn("测试工作站",page.locator("#appSubtitle").text_content())

                # 2b) Zero-Jitter Hover Test: hovering row 0 or row 1 must move neighboring rows by 0.00px!
                page.wait_for_function("() => document.querySelectorAll('#convList .console-conv-row').length >= 4")
                before_positions = page.evaluate("""() =>
                    [...document.querySelectorAll('#convList .console-conv-row')].map(n => {
                        const r = n.getBoundingClientRect();
                        return {key: n.dataset.key, top: r.top, height: r.height};
                    })
                """)
                row0_box = page.locator('#convList .console-conv-row').nth(0).bounding_box()
                page.mouse.move(row0_box["x"] + 40, row0_box["y"] + 16)
                page.wait_for_timeout(140)
                hover_positions = page.evaluate("""() =>
                    [...document.querySelectorAll('#convList .console-conv-row')].map(n => {
                        const r = n.getBoundingClientRect();
                        return {key: n.dataset.key, top: r.top, height: r.height};
                    })
                """)
                self.assertEqual(before_positions, hover_positions, "Hovering a row must cause 0.00px shift on neighboring rows")
                page.mouse.move(700, 100)

                if mono:
                    # 2c) Mono: one row of agents; a click shows only that agent, a second click shows all again (12-14 U3-2 glue)
                    codex = '#consoleSidebar .mono-agent[data-app="codex"]'
                    page.click('.mono-filter-toggle')
                    page.click(codex)
                    page.wait_for_function("""() => {
                        const keys = [...document.querySelectorAll('#convList .console-conv-row')].map(n => n.dataset.key);
                        return keys.length > 0 && keys.every(k => k.startsWith('codex:'));
                    }""")
                    self.assertEqual(page.get_attribute(codex, "aria-pressed"), "true")
                    page.click(codex)
                    page.wait_for_function("() => document.querySelectorAll('#convList .console-conv-row').length === 4")
                else:
                    # 2c) Multi-Select Source Filter Chips: select Codex + Claude + Antigravity (excluding DeepSeek!)
                    page.click('#consoleSidebar .chip[data-app="codex"]')
                    page.click('#consoleSidebar .chip[data-app="claude"]')
                    page.click('#consoleSidebar .chip[data-app="antigravity"]')
                    page.wait_for_function("""() => {
                        const keys = [...document.querySelectorAll('#convList .console-conv-row')].map(n => n.dataset.key);
                        return keys.length === 3 && !keys.includes('deepseek:ds-1');
                    }""")
                    multi_state = page.evaluate("""() => ({
                        activeChips: [...document.querySelectorAll('#consoleSidebar .chip.on')].map(b => b.dataset.app),
                        shownApps: [...document.querySelectorAll('#convList .console-conv-row')].map(n => n.dataset.key.split(':')[0]),
                    })""")
                    self.assertEqual(multi_state["activeChips"], ["codex", "claude", "antigravity"])
                    self.assertNotIn("deepseek", multi_state["shownApps"])
                    # Click "全部" to restore all 4
                    page.click('#consoleSidebar .chip[data-app="all"]')
                    page.wait_for_function("() => document.querySelectorAll('#convList .console-conv-row').length === 4")

                # 3) Draft preservation while switching across all 4 agents in the right-pane New Chat stage
                page.fill("#newText", "请帮我核查这段多智能体中控台逻辑")
                for target_app in ("claude", "deepseek", "antigravity", "codex"):
                    page.click(f'#newSheet .new-apps button[data-app="{target_app}"]')
                    checked = page.get_attribute(f'#newSheet .new-apps button[data-app="{target_app}"]', "aria-checked")
                    self.assertEqual(checked, "true")
                    self.assertEqual(page.input_value("#newText"), "请帮我核查这段多智能体中控台逻辑")

                if mono:
                    page.click("#newModelChoice")
                    self.assertLessEqual(page.locator("#newModelSheet .box").bounding_box()["width"], 271)
                    self.assertFalse(page.locator("#newModelDone").is_visible())
                    page.keyboard.press("Escape")
                    self.assertEqual(page.get_attribute("html","data-console-stage"), "new")
                    for design in ("glass", "classic", "mono"):
                        page.evaluate("openSheet('settingsSheet')")
                        page.select_option('select[name=consoleDesign]', design)
                        page.keyboard.press("Escape")
                        page.wait_for_function("skin => document.documentElement.dataset.consoleDesign === skin", arg=design)
                        self.assertEqual(page.input_value("#newText"), "请帮我核查这段多智能体中控台逻辑")
                    self.assertEqual(page.locator("#consoleAgentStrip").count(), 1)
                    self.assertEqual(page.locator(".mono-theme").count(), 1)
                    page.click(".mono-theme")
                    self.assertEqual(page.get_attribute("html","data-theme"), "dark")
                    page.click(".mono-theme")

                # 4) Phase 3: Create a Custom Group via UI Dialog ("遥应核心开发")
                if mono:
                    page.click("#consoleViewMoreBtn")
                    page.click("#monoViewMenu button:has-text('新建分组…')")
                else:
                    page.click("#consoleNewGroupBtn")
                page.wait_for_selector("#consoleGroupDialog[open]")
                page.fill("#consoleGroupNameInput", "遥应核心开发")
                page.click("#consoleGroupSaveBtn")
                page.wait_for_selector(".console-custom-group .console-group-title")
                self.assertEqual(page.text_content(".console-custom-group .console-group-title"), "遥应核心开发")

                # 5) Phase 3: Mouse Drag-and-Drop cross-agent conversations (Codex & Antigravity) into Custom Group!
                def drag_to(src_sel: str, dst_sel: str, dst_y_ratio: float = 0.5):
                    src_box = page.locator(src_sel).bounding_box()
                    dst_box = page.locator(dst_sel).bounding_box()
                    assert src_box and dst_box, f"Missing box: {src_sel}={src_box}, {dst_sel}={dst_box}"
                    sx = src_box["x"] + src_box["width"] * 0.45
                    sy = src_box["y"] + src_box["height"] * 0.5
                    dx = dst_box["x"] + dst_box["width"] * 0.45
                    dy = dst_box["y"] + dst_box["height"] * dst_y_ratio
                    page.mouse.move(sx, sy)
                    page.mouse.down()
                    page.mouse.move(sx + 10, sy + 10, steps=3)
                    page.mouse.move(dx, dy, steps=8)
                    page.mouse.up()

                drag_to('#convList .conv[data-key="codex:cx-1"]', '.console-custom-group .console-group-head')
                page.wait_for_function("() => document.querySelectorAll('.console-custom-group .conv[data-key=\"codex:cx-1\"]').length === 1")

                drag_to('#convList .conv[data-key="antigravity:ag-1"]', '.console-custom-group .conv[data-key="codex:cx-1"]', dst_y_ratio=0.12)
                page.wait_for_function("""() => {
                    const keys = [...document.querySelectorAll('.console-custom-group .console-group-body > .conv')].map(n => n.dataset.key);
                    return keys.length === 2 && keys[0] === 'antigravity:ag-1' && keys[1] === 'codex:cx-1';
                }""")

                # 6) Phase 3: Mouse Drag-and-Drop Hierarchical Docking (dock DeepSeek chat onto middle of Claude chat!)
                claude_sel = '#convList .conv[data-key="claude:local_22222222-3333-4444-5555-666666666666"]'
                page.keyboard.down('Shift')
                drag_to('#convList .conv[data-key="deepseek:ds-1"]', claude_sel, dst_y_ratio=0.5)
                page.keyboard.up('Shift')
                if mono:
                    page.locator(claude_sel + ' .console-branch-pill').click()
                page.wait_for_function("() => document.querySelectorAll('.console-children-rail .conv[data-key=\"deepseek:ds-1\"]').length === 1")

                # 7) Reload page and verify custom group, manual drag order, and hierarchical docking all persisted on backend!
                page.reload(wait_until="networkidle")
                page.wait_for_function("() => window.consoleUI && window.consoleUI.isDesktop()")
                persisted = page.evaluate("""() => ({
                    groupTitle: document.querySelector('.console-custom-group .console-group-title')?.textContent,
                    groupKeys: [...document.querySelectorAll('.console-custom-group .console-group-body > .conv')].map(n => n.dataset.key),
                    dockedKeys: [...document.querySelectorAll('.console-children-rail .conv[data-manual-docked=\"1\"]')].map(n => n.dataset.key),
                })""")
                self.assertEqual(persisted["groupTitle"], "遥应核心开发")
                self.assertEqual(persisted["groupKeys"], ["antigravity:ag-1", "codex:cx-1"])
                self.assertEqual(persisted["dockedKeys"], ["deepseek:ds-1"])

                # 8) Click Claude conversation -> loads in-place on right, switch to Antigravity with @chat reference
                page.click(claude_sel)
                page.wait_for_function("() => document.documentElement.dataset.consoleStage === 'chat'")
                chat_state = page.evaluate("""() => ({
                    curApp: cur?.app,
                    title: document.getElementById('cvTitle').textContent,
                    sidebarInert: document.getElementById('consoleSidebar').inert,
                    agentPillText: document.getElementById('cvAgentSwitch').textContent,
                })""")
                self.assertEqual(chat_state["curApp"], "claude")
                self.assertEqual(chat_state["title"], "Claude 方案撰写会话")
                self.assertFalse(chat_state["sidebarInert"])
                self.assertIn("Claude", chat_state["agentPillText"])

                # 8b) Verify the sans UI prose font (no serif since 12-14 U1b), offline KaTeX math, [!IMPORTANT] callout, and NO phone-only notes!
                page.wait_for_selector("#cvMsgs .bub.assistant .reply-text .tp-math-inline .katex")
                prose_check = page.evaluate("""() => {
                    const reply = document.querySelector('#cvMsgs .bub.assistant .reply-text');
                    return {
                        fontFamily: reply ? getComputedStyle(reply).fontFamily : '',
                        hasInlineMath: !!reply?.querySelector('.tp-math-inline .katex'),
                        hasBlockMath: !!reply?.querySelector('.tp-math-block .katex-display'),
                        hasCallout: !!reply?.querySelector('blockquote.tp-callout.tp-callout-important .tp-callout-title'),
                        hasPhoneWebWarning: !!document.querySelector('#cvMsgs .web-local-note'),
                        hasPhoneFolderWarning: !!document.querySelector('#cvMsgs .file-note-short'),
                        hasEnvLocalOpen: !!reply?.querySelector('a.inline-file.is-local-open[data-console-href$=".env"]'),
                        hasFolderPill: !!reply?.querySelector('a.inline-file.is-folder'),
                        rawText: reply?.textContent || '',
                    };
                }""")
                self.assertIn("Segoe UI Variable Text", prose_check["fontFamily"])
                self.assertNotIn("Source Serif", prose_check["fontFamily"])
                self.assertTrue(prose_check["hasInlineMath"], "Inline KaTeX $E = mc^2$ must render")
                self.assertTrue(prose_check["hasBlockMath"], "Display KaTeX $$...$$ must render")
                self.assertTrue(prose_check["hasCallout"], "> [!IMPORTANT] callout must render")
                self.assertFalse(prose_check["hasPhoneWebWarning"], "Must NOT show 电脑本机网址，手机打不开 on PC console")
                self.assertFalse(prose_check["hasPhoneFolderWarning"], "Must NOT show 手机文件夹限制 chip on PC console")
                self.assertTrue(prose_check["hasEnvLocalOpen"])
                self.assertTrue(prose_check["hasFolderPill"], "Folder link must render as clickable folder pill")
                self.assertIn("$HOME", prose_check["rawText"])
                self.assertIn("$100", prose_check["rawText"])

                # 8c) Slash Command & Local Skill Autocomplete (/write -> /write-clear-chinese)
                page.click("#cvText")
                page.fill("#cvText", "/write")
                page.wait_for_selector("#referenceSuggestions:not([hidden]) [role=option]")
                page.press("#cvText", "Tab")
                self.assertEqual(page.input_value("#cvText"), "/write-clear-chinese ")

                # 8d) 3-Column Docked File & Markdown Preview + Live SideChat alongside main conversation!
                page.click('#cvMsgs a.inline-file:has-text("spec.md")')
                page.wait_for_selector('#consoleAuxPane .cprev-markdown .katex')
                preview_state = page.evaluate("""() => ({
                    auxOpen: document.documentElement.dataset.consoleAux === '1',
                    noModalDialog: !document.querySelector('dialog.artifact-panel[open]'),
                    tabCount: document.querySelectorAll('#consoleAuxPane .console-aux-tab').length,
                    mdHeading: document.querySelector('#consoleAuxPane .cprev-markdown h1')?.textContent || '',
                    fontFamily: getComputedStyle(document.querySelector('#consoleAuxPane .cprev-markdown')).fontFamily,
                    mainCurStillClaude: cur?.id === 'local_22222222-3333-4444-5555-666666666666',
                })""")
                self.assertTrue(preview_state["auxOpen"])
                self.assertTrue(preview_state["noModalDialog"], "Must preview docked in 3rd column instead of blocking modal dialog")
                self.assertEqual(preview_state["tabCount"], 1)
                self.assertEqual(preview_state["mdHeading"], "右侧内置预览规范")
                self.assertIn("Segoe UI Variable Text", preview_state["fontFamily"])
                self.assertNotIn("Source Serif", preview_state["fontFamily"])
                self.assertTrue(preview_state["mainCurStillClaude"])

                # Open SideChat as 2nd tab in #consoleAuxPane while main chat stays untouched in center
                page.click("#cvOpenSideChat")
                page.wait_for_selector("#consoleAuxPane .console-aux-panel.is-active .cside textarea")
                page.fill("#consoleAuxPane .console-aux-panel.is-active .cside textarea", "顺便帮我核查这段接口的边界条件")
                page.click("#consoleAuxPane .console-aux-panel.is-active .cside .cside-send")
                page.wait_for_selector("#consoleAuxPane .console-aux-panel.is-active .cside-msgs .cside-reply")
                sidechat_state = page.evaluate("""() => ({
                    tabCount: document.querySelectorAll('#consoleAuxPane .console-aux-tab').length,
                    tabLabels: [...document.querySelectorAll('#consoleAuxPane .console-aux-tab-label')].map(n => n.textContent),
                    mainCurUnchanged: cur?.id === 'local_22222222-3333-4444-5555-666666666666',
                    sideReplyHasMath: !!document.querySelector('#consoleAuxPane .console-aux-panel.is-active .cside-reply .katex'),
                })""")
                self.assertEqual(sidechat_state["tabCount"], 2)
                self.assertIn("spec.md", sidechat_state["tabLabels"])
                self.assertTrue(sidechat_state["mainCurUnchanged"], "SideChat must never hijack center main conversation cur!")
                self.assertTrue(sidechat_state["sideReplyHasMath"])

                # 8e) Verify no "电脑上打开" mobile button on desktop, unified branch pill/popover, & click-outside dismissal!
                page.click('button[aria-label="对话菜单"]')
                page.wait_for_selector("#convMenu.is-open")
                menu_audit = page.evaluate("""() => ({
                    convOpenHidden: document.getElementById('convOpenBtn')?.hidden === true
                        || getComputedStyle(document.getElementById('convOpenBtn')).display === 'none',
                    noTopVendorBtn: !document.querySelector('.cv-console-tools button[aria-label="在电脑原厂应用中打开"]'),
                })""")
                self.assertTrue(menu_audit["convOpenHidden"], "Mobile '电脑上打开' item must be hidden on PC console")
                self.assertTrue(menu_audit["noTopVendorBtn"], "Top toolbar must not expose '在电脑原厂应用中打开' button")
                # Click outside #convMenu -> must dismiss immediately!
                page.mouse.click(90, 260)
                page.wait_for_function("() => !overlays.length")

                # Open #cvBranchesPill -> categorized popover opens -> click outside dismisses!
                page.wait_for_selector("#cvBranchesPill:not([hidden])")
                page.click("#cvBranchesPill")
                page.wait_for_selector("#consoleBranchesPopover.is-open")
                branch_pop_text = page.text_content("#consoleBranchesPopover") or ""
                self.assertIn("侧边", branch_pop_text)
                page.mouse.click(90, 260)
                page.wait_for_function("() => !overlays.length")

                # Open #cvAgentSwitch -> click outside dismisses cleanly, then reopen to switch!
                page.click("#cvAgentSwitch")
                page.wait_for_selector("#agentSwitchMenu.is-open")
                page.mouse.click(90, 260)
                page.wait_for_function("() => !overlays.length")

                # Verify new SideChat launcher uses custom capsule pickers (zero raw <select> dropdowns!)
                page.click('#consoleAuxPane button[aria-label="新增侧边对话标签页"]')
                page.wait_for_selector('#consoleAuxPane .console-aux-panel.is-active .cside-launch-card')
                raw_selects = page.evaluate("() => document.querySelectorAll('#consoleAuxPane .cside select').length")
                self.assertEqual(raw_selects, 0, "SideChat launcher must use custom capsule dropdowns, zero raw <select>")

                page.fill("#cvText", "接着上面的设计规范继续推进")
                page.click("#cvAgentSwitch")
                page.wait_for_selector("#agentSwitchMenu.is-open")
                page.locator("#agentSwitchMenu .agent-switch-item", has_text="换成 Antigravity 接着做").click()
                page.locator("#relayCard", has_text="交给 Antigravity 接着做").wait_for()
                page.keyboard.press("Escape")
                page.locator("#relayCard").wait_for(state="hidden")
                self.assertEqual(page.input_value("#cvText"), "接着上面的设计规范继续推进")

                # 9) Every fetch /api/ call carried X-Teleply-Silent: 1, and failed Codex/Claude state never exposes 电脑上打开 or calls /open
                self.assertTrue(len(recorded_silent_headers) > 0)
                non_silent = [p for p, h in recorded_silent_headers if h != "1" and p != "/api/events"]
                self.assertEqual(non_silent, [], f"Requests missing X-Teleply-Silent: {non_silent}")

                open_calls = []
                page.route("**/api/chat/open*", lambda r, req: (open_calls.append(req.url), r.fulfill(status=200, content_type="application/json", body='{"ok":true}')))
                page.route("**/api/codex/state*", lambda r, req: r.fulfill(status=503, content_type="application/json", body='{"error":"bridge busy"}'))
                page.click('#convList .console-conv-row[data-key="codex:cx-1"]')
                page.wait_for_function("() => document.getElementById('modelChoice')?.textContent.includes('重试读取')")
                self.assertNotIn("电脑上打开", page.locator("#modelChoice").inner_text())
                page.click("#modelChoice")
                page.wait_for_timeout(120)
                self.assertEqual(open_calls, [], "Desktop Codex recovery button must retry state read, never call /api/chat/open")
                page.unroute("**/api/codex/state*")
                page.unroute("**/api/chat/open*")

                # 10) Dark mode theme & Codex dark logo contrast check
                dark_check = page.evaluate("""() => {
                    document.documentElement.dataset.theme = 'dark';
                    const codexMark = document.querySelector('#newSheet .new-apps button[data-app="codex"] .mark.codex');
                    return {
                        sidebarBg: getComputedStyle(document.getElementById('consoleSidebar')).backgroundColor,
                        mainBg: getComputedStyle(document.getElementById('consoleMain')).backgroundColor,
                        codexColor: codexMark ? getComputedStyle(codexMark).color : '',
                    };
                }""")
                if mono:
                    self.assertEqual(page.evaluate("getComputedStyle(document.body).backgroundImage"), "none")
                    self.assertIn("24, 24, 23", dark_check["sidebarBg"])
                    self.assertIn("31, 31, 30", dark_check["mainBg"])
                    self.assertAlmostEqual(page.locator("#convView .cv-top").bounding_box()["height"], 52, delta=1)
                    self.assertIn("favicon-dark.svg", page.locator(".console-brand-mark").evaluate("n=>getComputedStyle(n).backgroundImage"))
                elif glass:
                    self.assertIn("radial-gradient", page.evaluate("getComputedStyle(document.body).backgroundImage"))
                    # 12-14 U1b: no large-area blur any more (it kept the GPU busy); the glass look is the gradient and the sheets
                    self.assertEqual(page.evaluate("getComputedStyle(document.querySelector('#consoleSidebar')).backdropFilter"), "none")
                else:
                    self.assertIn("20, 20, 20", dark_check["sidebarBg"])
                    self.assertIn("0, 0, 0", dark_check["mainBg"])
                self.assertIn("243, 244, 246", dark_check["codexColor"])

                # 11) The console follows the address (?console=1) alone: a narrow window stays in it, without errors
                page.set_viewport_size({"width": 390, "height": 844})
                page.wait_for_timeout(300)
                self.assertTrue(page.evaluate("() => window.consoleUI.isDesktop()"))
                self.assertEqual(page_errors, [])

                browser.close()
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
