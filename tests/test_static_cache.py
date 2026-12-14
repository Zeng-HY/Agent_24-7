import http.client
import threading
from types import SimpleNamespace

import pytest

import console_layout
import remote
import static_parts


@pytest.fixture
def http_server(tmp_path):
    server = remote.Server(("127.0.0.1", 0), remote.Handler)
    server.cfg = {"bind": "127.0.0.1", "token": "test", "allowed_logins": []}
    server.owner = SimpleNamespace(login=lambda: "")
    server.log = SimpleNamespace(write=lambda *args: None)
    server.machine = {"name": "test", "apps": ["codex"], "voice": False}
    server.verbose = False
    server.desktop = None
    server.console_layout = console_layout.ConsoleLayoutStore(tmp_path / "layout.json")
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02})
    thread.start()

    def get(path):
        conn = http.client.HTTPConnection(*server.server_address, timeout=5)
        try:
            conn.request("GET", path, headers={"Cookie": "lbr=test"})
            response = conn.getresponse()
            return response.status, response.headers, response.read()
        finally:
            conn.close()

    try:
        yield server, get
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


@pytest.mark.parametrize("installed,path,expected", [
    (True, "/console-ui.js?v={v}", "private, max-age=31536000, immutable"),
    (True, "/theme.js?v={v}", "private, max-age=31536000, immutable"),
    (True, "/theme.js", "no-store"),
    (True, "/theme.js?v=0.0.0", "no-store"),
    (True, "/icon-192.png?v={v}", "no-store"),
    (False, "/theme.js?v={v}", "no-store"),
    (True, "/", "no-store"),
    (True, "/api/status", "no-store"),
])
def test_cache_headers(http_server, monkeypatch, installed, path, expected):
    monkeypatch.setattr(remote, "STATIC_LONG_CACHE", installed)
    status, headers, _ = http_server[1](path.format(v=remote.VERSION))
    assert status == 200
    assert headers.get_all("Cache-Control") == [expected]


def test_checkout_disables_cache():
    assert remote.STATIC_LONG_CACHE is False


def test_console_ui_is_served_joined(http_server):
    status, headers, body = http_server[1]("/console-ui.js")
    assert status == 200
    assert headers["Content-Type"] == "application/javascript; charset=utf-8"
    assert body == static_parts.read(remote.HERE / "static", "console-ui.js")
