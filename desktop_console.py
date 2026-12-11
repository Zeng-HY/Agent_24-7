"""Desktop Central Console launcher for Teleply.

Ensures a local `remote.py` backend with the latest console assets is running on `127.0.0.1`
(reusing port 8765 or 8776 immediately when already warm, or starting a detached background
sidecar on 8776 so an installed `G:/AgentRemote` phone service on 8765 is never disrupted),
and opens/activates a single visible WebView2 desktop window (or `--browser` tab).
"""
from __future__ import annotations

import argparse
import json
import os
import socket
import subprocess
import sys
import time
import webbrowser
from pathlib import Path
from urllib.parse import quote
from urllib.request import ProxyHandler, Request, build_opener

if "AR_DATA_DIR" not in os.environ:
    local_app = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    os.environ["AR_DATA_DIR"] = str(Path(local_app) / "AgentRemote" / "Data")

from app_paths import ASSETS, DATA
import remote

HERE = Path(__file__).resolve().parent
WINDOW_TITLE = "遥应 · 电脑中控台"
SIDECAR_PORT_FILE = DATA / "console-sidecar.json"


def _probe_console_port(port: int, token: str) -> bool:
    """Return True if `127.0.0.1:<port>` is a running Teleply server serving all current console assets."""
    if not port or port <= 0:
        return False
    opener = build_opener(ProxyHandler({}))
    try:
        req = Request(f"http://127.0.0.1:{port}/api/status", headers={"Cookie": f"lbr={token}"})
        with opener.open(req, timeout=1.5) as resp:
            if not resp.headers.get("Server", "").startswith("AgentRemote/"):
                return False
            data = json.load(resp)
            if data.get("ok") is not True:
                return False
        for asset in ("/console-ui.js", "/katex/katex.min.js", "/console-preview.js", "/console-sidechat.js"):
            js_req = Request(f"http://127.0.0.1:{port}{asset}")
            with opener.open(js_req, timeout=1.5) as js_resp:
                if js_resp.status != 200:
                    return False
        return True
    except Exception:
        return False


def _port_in_use(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        return sock.connect_ex(("127.0.0.1", port)) == 0


def _pick_free_port(preferred: int = 8776) -> int:
    if not _port_in_use(preferred):
        return preferred
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _saved_sidecar_port() -> int | None:
    try:
        raw = json.loads(SIDECAR_PORT_FILE.read_text(encoding="utf-8"))
        p = int(raw.get("port") or 0)
        return p if 1 <= p <= 65535 else None
    except Exception:
        return None


def _record_sidecar_port(port: int, pid: int) -> None:
    try:
        DATA.mkdir(parents=True, exist_ok=True)
        SIDECAR_PORT_FILE.write_text(
            json.dumps({"port": port, "pid": pid, "updated_at": int(time.time() * 1000)}),
            encoding="utf-8",
        )
    except OSError:
        pass


def ensure_console_server(cfg: dict | None = None) -> tuple[str, subprocess.Popen | None]:
    """Return `(console_url, spawned_process_or_None)`, reusing any warm local server immediately."""
    cfg = dict(cfg or remote.load_config())
    token = str(cfg.get("token") or "")
    cfg_port = int(cfg.get("port") or 8765)

    # 1) Probe configured port, standard 8776 sidecar port, and any last recorded sidecar port first!
    candidates: list[int] = []
    for p in (cfg_port, 8776, _saved_sidecar_port() or 0):
        if p and p not in candidates:
            candidates.append(p)

    for port in candidates:
        if _probe_console_port(port, token):
            url = f"http://127.0.0.1:{port}/?t={quote(token)}&console=1"
            return url, None

    # 2) Spawn a persistent detached background sidecar so future launches open in <100ms
    target_port = cfg_port if not _port_in_use(cfg_port) else _pick_free_port(8776)
    env = os.environ.copy()
    env["AR_DATA_DIR"] = str(DATA)
    if getattr(sys, "frozen", False):
        cmd = [sys.executable, "--serve"]
    else:
        py_exe = Path(sys.executable)
        pyw = py_exe.with_name("pythonw.exe")
        runner = str(pyw if pyw.is_file() else py_exe)
        cmd = [runner, str(HERE / "remote.py"), "--bind", "127.0.0.1", "--port", str(target_port)]

    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "DETACHED_PROCESS", 0)
    proc = subprocess.Popen(
        cmd,
        cwd=str(HERE),
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=flags,
        close_fds=True,
    )
    deadline = time.monotonic() + 12.0
    while time.monotonic() < deadline:
        if _probe_console_port(target_port, token):
            _record_sidecar_port(target_port, proc.pid)
            url = f"http://127.0.0.1:{target_port}/?t={quote(token)}&console=1"
            return url, proc
        if proc.poll() is not None:
            break
        time.sleep(0.15)

    if proc.poll() is None:
        proc.terminate()
    raise RuntimeError("电脑中控台本地服务启动失败")


def _prefers_dark() -> bool:
    if os.name != "nt":
        return False
    try:
        import winreg
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        ) as key:
            return winreg.QueryValueEx(key, "AppsUseLightTheme")[0] == 0
    except OSError:
        return False


def _activate_existing_window() -> bool:
    """If a healthy visible `遥应 · 电脑中控台` window is already open, bring it to the front and return True."""
    if os.name != "nt":
        return False
    try:
        import ctypes
        user32 = ctypes.windll.user32
        hwnd = user32.FindWindowW(None, WINDOW_TITLE)
        if not hwnd:
            return False
        # Check if the window actually hosts an active WebView2 child window (not a broken empty grey form)
        child = user32.GetWindow(hwnd, 5)  # GW_CHILD
        if not child:
            # Stale empty shell window without WebView2 child: close it so a clean window can open
            WM_CLOSE = 0x0010
            user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
            time.sleep(0.25)
            return False
        SW_RESTORE = 9
        SW_SHOWNORMAL = 1
        if user32.IsIconic(hwnd):
            user32.ShowWindow(hwnd, SW_RESTORE)
        elif not user32.IsWindowVisible(hwnd):
            user32.ShowWindow(hwnd, SW_SHOWNORMAL)
        user32.SetForegroundWindow(hwnd)
        return True
    except Exception:
        return False


def _force_window_visible() -> None:
    """Ensure the newly created window is visible and focused even if parent shell passed SW_HIDE."""
    if os.name != "nt":
        return
    try:
        import ctypes
        user32 = ctypes.windll.user32
        for _ in range(30):
            hwnd = user32.FindWindowW(None, WINDOW_TITLE)
            if hwnd:
                user32.ShowWindow(hwnd, 1)  # SW_SHOWNORMAL
                user32.SetForegroundWindow(hwnd)
                return
            time.sleep(0.1)
    except Exception:
        pass


def _pick_webview_storage_dir() -> Path:
    """Return a clean, unlocked WebView2 UserDataFolder partitioned by host exe name (`python` vs `pythonw`)."""
    exe_tag = Path(sys.executable).stem.lower() or "app"
    primary = DATA / f"console-webview-{exe_tag}"
    lockfile = primary / "EBWebView" / "lockfile"
    if lockfile.exists():
        try:
            # Probe if lockfile is held exclusively by another process
            with open(lockfile, "a+b"):
                pass
        except OSError:
            return DATA / f"console-webview-{exe_tag}-{os.getpid()}"
    return primary


def open_in_browser(cfg: dict | None = None) -> str:
    url, _proc = ensure_console_server(cfg)
    webbrowser.open(url)
    return url


def run_window(cfg: dict | None = None) -> int:
    url, _proc = ensure_console_server(cfg)
    if _activate_existing_window():
        return 0
    try:
        import webview
    except Exception:
        webbrowser.open(url)
        return 0

    if os.name == "nt":
        try:
            import ctypes
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("AgentRemote.Console")
        except Exception:
            pass

    bg = "#000000" if _prefers_dark() else "#f4f5f7"
    webview.settings["ALLOW_FILE_URLS"] = False
    webview.settings["OPEN_EXTERNAL_LINKS_IN_BROWSER"] = True
    window = webview.create_window(
        WINDOW_TITLE,
        url=url,
        width=1420,
        height=880,
        min_size=(960, 620),
        background_color=bg,
    )
    window.events.shown += lambda: _force_window_visible()
    icon_path = ASSETS / "static" / "app.ico"
    storage_dir = _pick_webview_storage_dir()
    webview.start(
        func=_force_window_visible,
        gui="edgechromium",
        private_mode=False,
        storage_path=str(storage_dir),
        debug=False,
        icon=str(icon_path) if icon_path.is_file() else None,
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="打开遥应电脑端统一中控台")
    parser.add_argument("--browser", action="store_true", help="在默认浏览器中打开中控台")
    parser.add_argument("--print-url", action="store_true", help="确保后台服务就绪并输出中控台地址")
    args = parser.parse_args(argv)
    if args.print_url:
        url, _ = ensure_console_server()
        print(url)
        return 0
    if args.browser:
        open_in_browser()
        return 0
    return run_window()


if __name__ == "__main__":
    raise SystemExit(main())
