import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

import console_layout as layout


class ResolveTests(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / "中文 空格 (v1) # %23.txt"
        self.path.touch()
        self.local = dict(client_ip="127.0.0.1", headers={})

    def test_uri_relative_and_literal(self):
        for args in (dict(href=self.path.as_uri() + "#L42C8"),
                     dict(href=self.path.as_uri().split("/")[-1] + ":42:8"),
                     dict(href=str(self.path), literal=True)):
            meta = layout.resolve_local_target({**args, "cwd": str(self.root)}, **self.local)
            self.assertEqual(meta["path"], str(self.path))
            self.assertEqual(meta["relative"], self.path.name)

    def test_owner_missing_and_reveal(self):
        body = dict(app="antigravity", id="chat", file_id="id", href="wrong.txt", cwd=str(self.root))
        history = SimpleNamespace(files={("antigravity", "chat", "id"): {"path": self.path}})
        explorer = Mock()
        args = dict(**self.local, history=history)
        with patch("os.startfile") as opener, patch("subprocess.Popen") as process:
            self.assertEqual(layout.resolve_local_target(body, **args)["path"], str(self.path))
            opener.assert_not_called()
            process.assert_not_called()
        layout.open_local_target({**body, "mode": "reveal"}, revealer=explorer, **args)
        explorer.assert_called_once_with(self.path)
        for action in (layout.open_local_target, layout.resolve_local_target):
            with self.assertRaises(FileNotFoundError):
                action({**body, "id": "wrong", "href": str(self.root)}, **args)
        self.path.unlink()
        self.assertTrue(layout.resolve_local_target(body, **args)["missing"])

    def test_restrictions_before_disclosure(self):
        for args in (dict(client_ip="10.0.0.1", headers={}),
                     dict(client_ip="127.0.0.1", headers={"X-AgentRemote-Relay": "1"})):
            with self.assertRaises(PermissionError):
                layout.resolve_local_target({"href": str(self.root)}, **args)
        env = self.root / ".env"
        env.write_text("A=1\n", encoding="utf-8")
        meta = layout.resolve_local_target({"href": str(env)}, **self.local)
        self.assertIs(meta["can_open"], True)
        self.assertEqual(meta["open_with"], "notepad")
        with self.assertRaises(PermissionError):
            layout.resolve_local_target({"href": str(self.path) + ":secret", "literal": True}, **self.local)
        with self.assertRaises(ValueError):
            layout.resolve_local_target({"href": "file://server/share/a.txt"}, **self.local)
        self.assertTrue(layout.resolve_local_target({"href": str(self.root)}, **self.local)["folder"])

    def test_local_open_dispatch(self):
        for name, content, mode, expected in (
            (".env", b"A=1\n", "open", "notepad"),
            ("blob.bin", b"a\x00b", "open", "reveal"),
            ("notes.md", b"# Notes", "open", "file"),
            (".env", b"A=1\n", "reveal", "reveal"),
            ("big.log2", b"a" * (3 * 1024 * 1024), "open", "reveal"),
        ):
            path = self.root / name
            path.write_bytes(content)
            calls = Mock()
            result = layout.open_local_target({"href": str(path), "mode": mode}, **self.local,
                                              notepad=calls.notepad, opener=calls.file, revealer=calls.reveal)
            self.assertEqual(result["opened"], expected)
            getattr(calls, expected).assert_called_once_with(path if expected == "reveal" else str(path))
            self.assertEqual(len(calls.mock_calls), 1)
            if expected == "notepad":
                self.assertEqual(result["text"], "已用记事本打开「.env」")

    def test_same_name_and_project_boundary(self):
        sibling = self.root / "sibling"
        sibling.mkdir()
        duplicate = sibling / self.path.name
        duplicate.touch()
        meta = layout.resolve_local_target({"href": duplicate.as_uri(), "project": str(self.root / "project")},
                                           **self.local)
        self.assertEqual(meta["path"], str(duplicate))
        self.assertIsNone(meta["relative"])
        self.assertIsNone(layout.resolve_local_target({"href": duplicate.as_uri(), "cwd": str(sibling),
                                                        "project": ""}, **self.local)["relative"])


    def test_shell_selects_exact_child_and_parent_on_worker(self):
        import os
        if os.name != 'nt':
            self.skipTest("Windows Shell")
        from concurrent.futures import ThreadPoolExecutor
        from win32com.shell import shell
        directory = self.root / 'ECI Trados' / '中文目录, (V1)'
        directory.mkdir(parents=True)
        doc = directory / '报告, 许可 (日期：20250612) # %23.sdlxliff'
        doc.touch()
        for target in (doc, directory):
            with self.subTest(target=target), patch.object(shell, "SHOpenFolderAndSelectItems") as show:
                with ThreadPoolExecutor(max_workers=1) as workers:
                    result = workers.submit(layout.open_local_target,
                                            {"href": target.as_uri(), "mode": "reveal"}, **self.local).result()
                self.assertEqual(result["opened"], "reveal")
                show.assert_called_once()
                parent, children, flags = show.call_args.args
                self.assertEqual(flags, 0)
                self.assertEqual(len(children), 1)
                self.assertEqual(Path(shell.SHGetPathFromIDListW(parent)),target.parent)
                self.assertEqual(Path(shell.SHGetPathFromIDListW(parent+children[0])),target)

    def test_selection_error_opens_only_containing_directory(self):
        folder = self.root / "目录, 有空格"
        folder.mkdir()
        file = folder / "script.cmd"
        file.touch()
        explorer, opener = Mock(), Mock()
        result = layout.open_local_target(
            {"href":file.as_uri(), "mode":"reveal"}, **self.local,
            opener=opener, explorer_runner=explorer, revealer=Mock(side_effect=OSError("shell")))
        explorer.assert_called_once_with(["explorer.exe",str(folder)])
        opener.assert_not_called()
        self.assertEqual(result["opened"], "folder")
        self.assertEqual(result["path"],str(folder))
        self.assertIn("未能选中",result["text"])
