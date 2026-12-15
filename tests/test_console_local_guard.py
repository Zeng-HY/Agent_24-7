from __future__ import annotations

import asyncio
import base64
import http.client
import json
import sys
import tempfile
import threading
import types
import unittest
from pathlib import Path
from unittest.mock import patch

from aiohttp import ClientSession, ClientTimeout, web

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import console_layout
import relay_agent
import relay_gateway
import remote
from relay_agent import Agent
from relay_identity import Identity
from relay_service import COOKIE, Service


async def wait_until(predicate, timeout=8):
    deadline = asyncio.get_running_loop().time() + timeout
    while asyncio.get_running_loop().time() < deadline:
        if predicate():
            return True
        await asyncio.sleep(0.05)
    return predicate()


class _RecordingHandler(remote.Handler):
    def log_message(self, format, *args):  # noqa: A002
        return

    def do_GET(self):
        self.server.seen_headers.append({k.lower(): v for k, v in self.headers.items()})
        super().do_GET()


ERROR = "这个操作只能在这台电脑的遥应窗口里用"
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC")


def fake_openers(case):
    for name, module, attr in (("opened", console_layout.os, "startfile"),
                               ("revealed", console_layout, "_select_in_explorer"),
                               ("explorer", console_layout.subprocess, "Popen")):
        stub = patch.object(module, attr, create=True)
        setattr(case, name, stub.start())
        case.addCleanup(stub.stop)


def make_files(directory):
    root = Path(directory)
    pdf, md, png = (root / name for name in ("a.pdf", "a.md", "a.png"))
    pdf.touch()
    md.write_text("preview", encoding="utf-8")
    png.write_bytes(PNG)
    return {"open-local": {"path": str(pdf)}, "preview-local": {"href": str(md)},
            "preview-binary": {"path": str(png)}}


class HeaderMarkTests(unittest.TestCase):
    def test_agent_headers_carry_the_relay_mark(self):
        sent = {"Accept": "*/*", "X-Teleply-Client": "ios/1.0.3", "X-Forwarded-For": "9.9.9.9",
                "X-AgentRemote-Relay": "0", "Origin": "http://127.0.0.1:1", "User-Agent": 5}
        self.assertEqual(relay_agent.local_headers(sent, 8765, "tok"),
                         {"Accept": "*/*", "X-Teleply-Client": "ios/1.0.3", "Host": "127.0.0.1:8765",
                          "Cookie": "lbr=tok", "X-AgentRemote-Relay": "1"})

    def test_gateway_upstream_carries_the_relay_mark(self):
        server = types.SimpleNamespace(backend_port=8765, backend_token="tok")
        self.assertEqual(relay_gateway.Handler.upstream(types.SimpleNamespace(server=server)),
                         (8765, {"Host": "127.0.0.1:8765", "Cookie": "lbr=tok",
                                 "Connection": "close", "X-AgentRemote-Relay": "1"}))


class OpenAllowListTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def open_file(self, name, content=b""):
        path = self.root / name
        path.write_bytes(content)
        opened, revealed, noted = [], [], []
        # Notepad is faked too: the real one would open a window on the desktop for every case (12-15).
        result = console_layout.open_local_target(
            {"path": str(path)}, client_ip="127.0.0.1", headers={},
            opener=opened.append, revealer=revealed.append, notepad=noted.append)
        self.assertEqual(noted, [str(path)] if result["opened"] == "notepad" else [])
        return result["opened"], opened, revealed

    def test_only_listed_document_types_open(self):
        for name in ("a.pdf", "a.md", "A.PNG", "a.docx"):
            with self.subTest(name=name):
                self.assertEqual(self.open_file(name), ("file", [str(self.root / name)], []))

    def test_everything_else_is_only_revealed(self):
        # Not a listed type and not plain text: shown in Explorer, never handed to the program it belongs to.
        for name in ("a.py", "a.html", "a.lnk", "a.svg", "a.xlsm", "a.zip", "a.bat", "README"):
            with self.subTest(name=name):
                self.assertEqual(self.open_file(name, b"PK\x03\x04\x00\x00"), ("reveal", [], [self.root / name]))

    def test_plain_text_of_other_types_opens_in_notepad(self):
        # 12-15 (console only): a script or a file of no known type that is plain text opens as text in Notepad;
        # it is never run and never handed to its own program.
        for name in ("a.py", "a.html", "a.svg", "a.bat", "README"):
            with self.subTest(name=name):
                self.assertEqual(self.open_file(name, b"echo hi\n"), ("notepad", [], []))
        self.assertEqual(len(console_layout.OPENABLE_EXTS), 42)
        self.assertEqual(console_layout.LOOPBACK_IPS, ("127.0.0.1", "::1"))
        self.assertFalse(hasattr(console_layout, "RUNNABLE_EXTS"))

    def test_binary_preview_needs_a_loopback_caller(self):
        path = self.root / "a.png"
        path.write_bytes(PNG)
        for ip in ("", "100.64.0.9"):
            with self.subTest(ip=ip), self.assertRaises(PermissionError):
                console_layout.resolve_preview_binary({"path": str(path)}, client_ip=ip, headers={})
        self.assertEqual(console_layout.resolve_preview_binary({"path": str(path)}, client_ip="127.0.0.1", headers={}),
                         (path, "image/png"))


class LocalRouteTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.paths = make_files(tmp.name)
        self.root = Path(tmp.name)
        fake_openers(self)
        server = remote.Server(("127.0.0.1", 0), remote.Handler)
        self.port = server.server_address[1]
        self.origin = f"http://127.0.0.1:{self.port}"
        server.cfg = {"bind": "127.0.0.1", "token": "local-secret", "allowed_logins": []}
        server.machine = {"name": "测试电脑", "apps": ["codex", "claude", "deepseek"], "voice": False}
        server.owner = types.SimpleNamespace(login=lambda: "")
        server.log = types.SimpleNamespace(write=lambda *args, **kwargs: None)
        server.verbose = False
        server.console_layout = console_layout.ConsoleLayoutStore(self.root / "console-layout.json")
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 5)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

    def post(self, route, headers, body=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=8)
        try:
            conn.request("POST", "/api/console/" + route,
                         json.dumps(self.paths[route] if body is None else body),
                         {"Content-Type": "application/json", "Cookie": "lbr=local-secret", **headers})
            response = conn.getresponse()
            return response.status, response.headers, response.read()
        finally:
            conn.close()

    def test_refused_without_the_local_proof(self):
        for route in self.paths:
            for headers in ({}, {"Origin": self.origin, "X-AgentRemote-Relay": "1"},
                            {"Origin": self.origin, "X-Forwarded-For": "1.2.3.4"},
                            {"Origin": self.origin, "X-Real-IP": "1.2.3.4"},
                            {"Origin": "https://app.pocketagentdesk.com"},
                            {"Origin": f"http://127.0.0.1:{self.port + 1}"}, {"Origin": "null"}):
                with self.subTest(route=route, headers=headers):
                    status, _, data = self.post(route, headers)
                    self.assertEqual(status, 403)
                    self.assertEqual(json.loads(data)["error"], ERROR)
        self.opened.assert_not_called()
        self.revealed.assert_not_called()
        self.explorer.assert_not_called()

    def test_allowed_from_this_computers_own_page(self):
        for route in self.paths:
            for origin in (self.origin, f"http://localhost:{self.port}"):
                with self.subTest(route=route, origin=origin):
                    self.assertEqual(self.post(route, {"Origin": origin})[0], 200)

    def test_binary_preview_streams_the_file_and_errors_stay_json(self):
        headers = {"Origin": self.origin}
        status, received, data = self.post("preview-binary", headers)
        self.assertEqual(status, 200)
        self.assertEqual(received["Content-Type"], "image/png")
        self.assertEqual(int(received["Content-Length"]), len(PNG))
        self.assertEqual(data, PNG)
        for name, expected in (("missing.png", 404), ("a.md", 400)):
            with self.subTest(name=name):
                status, _, data = self.post("preview-binary", headers, {"path": str(self.root / name)})
                self.assertEqual(status, expected)
                error = json.loads(data)["error"]
                self.assertTrue(error)
                if expected == 400:
                    self.assertEqual(error, "此文件不支持二进制流式预览")

    def test_open_over_http_follows_the_allow_list(self):
        headers = {"Origin": self.origin}
        status, _, data = self.post("open-local", headers)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["opened"], "file")
        self.opened.assert_called_once_with(str(self.root / "a.pdf"))
        script = self.root / "a.py"
        script.write_text("print(1)\n", encoding="utf-8")
        status, _, data = self.post("open-local", headers, {"path": str(script)})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["opened"], "notepad")
        self.explorer.assert_called_once_with([console_layout.NOTEPAD, str(script)])
        archive = self.root / "a.zip"
        archive.write_bytes(b"PK\x03\x04\x00\x00")
        status, _, data = self.post("open-local", headers, {"path": str(archive)})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["opened"], "reveal")
        self.opened.assert_called_once_with(str(self.root / "a.pdf"))

    def test_layout_route_is_not_local_only(self):
        self.assertEqual(self.post("layout", {}, {"action": "sync_meta", "meta": {}})[0], 200)


class ThroughRelayTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        fake_openers(self)
        self.paths = make_files(self.tmp.name)
        self.runners = []
        self.runs = []

        # Local remote.py HTTP server on a random loopback port.
        self.local_token = "local-secret"
        self.local_server = remote.Server(("127.0.0.1", 0), _RecordingHandler)
        self.local_server.cfg = {"bind": "127.0.0.1", "token": self.local_token, "allowed_logins": []}
        self.local_server.machine = {"name": "测试电脑", "apps": ["codex", "claude", "deepseek"], "voice": False}
        self.local_server.owner = types.SimpleNamespace(login=lambda: "")
        self.local_server.log = types.SimpleNamespace(write=lambda *args, **kwargs: None)
        self.local_server.verbose = False
        self.local_server.console_layout = console_layout.ConsoleLayoutStore(Path(self.tmp.name) / "console-layout.json")
        self.local_server.seen_headers = []
        self.local_port = self.local_server.server_address[1]
        self.local_thread = threading.Thread(target=self.local_server.serve_forever, daemon=True)
        self.local_thread.start()

        # Relay service + relay_agent tunnel connected to the local remote.py server.
        self.store = Identity(Path(self.tmp.name) / "state.sqlite3")
        self.service = Service("https://relay.test", self.store, types.SimpleNamespace(send=lambda *args: None))
        runner = web.AppRunner(self.service.app, access_log=None)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        self.runners.append(runner)
        port = site._server.sockets[0].getsockname()[1]
        self.origin = f"http://127.0.0.1:{port}"
        self.service.origin = self.origin
        self.service.authority = f"127.0.0.1:{port}"
        self.client = ClientSession(timeout=ClientTimeout(total=20))

        await asyncio.to_thread(self.store.register, "alice", "password-for-alice", self.store.grant("invite"))
        self.token = await asyncio.to_thread(self.store.login, "alice", "password-for-alice")
        self.key = "a" * 43
        self.device = self.store.approve(self.token, self.store.start_authorization(self.key, "alice"))

        self.agent = Agent(self.origin, self.key, self.local_port, self.local_token, test_http=True)
        self.runs.append(asyncio.create_task(self.agent.run()))
        self.assertTrue(await wait_until(lambda: self.device in self.service.hub.connections))

    async def asyncTearDown(self):
        for task in self.runs:
            task.cancel()
        await asyncio.gather(*self.runs, return_exceptions=True)
        await self.client.close()
        for runner in reversed(self.runners):
            await runner.cleanup()
        self.local_server.shutdown()
        self.local_server.server_close()
        self.local_thread.join(timeout=5)
        self.tmp.cleanup()

    def _auth_headers(self, extra=None):
        headers = {"Cookie": f"{COOKIE}={self.token}", "Origin": self.origin}
        if extra:
            headers.update(extra)
        return headers

    async def test_phone_through_the_relay_is_refused_on_all_three(self):
        for route, body in self.paths.items():
            with self.subTest(route=route):
                url = f"{self.origin}/d/{self.device}/api/console/{route}"
                async with self.client.post(url, json=body, headers=self._auth_headers()) as response:
                    self.assertEqual(response.status, 403)
                    self.assertEqual((await response.json())["error"], ERROR)
        self.opened.assert_not_called()
        self.revealed.assert_not_called()
        self.explorer.assert_not_called()

    async def test_layout_still_reaches_the_computer_through_the_relay(self):
        url = f"{self.origin}/d/{self.device}/api/console/layout"
        async with self.client.post(url, json={"action": "sync_meta", "meta": {}},
                                    headers=self._auth_headers()) as response:
            self.assertEqual(response.status, 200)

    async def test_requests_through_the_relay_arrive_marked(self):
        url = f"{self.origin}/d/{self.device}/api/agents"
        async with self.client.get(url, headers=self._auth_headers({"X-Teleply-Protocol": "2"})) as response:
            self.assertEqual(response.status, 200)
        received = self.local_server.seen_headers[-1]
        self.assertEqual(received.get("x-agentremote-relay"), "1")
        self.assertNotIn("origin", received)
