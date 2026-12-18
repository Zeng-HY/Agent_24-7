"""Phone remote for Codex and Claude on this PC.

Runs a small web service on this PC. The phone opens one page that lists the Codex and Claude
conversations, shows them, and passes on what you type or say: to Codex through its own channel,
to Claude by filling its message box on the desktop. The page reads the conversations' own files.

Start:   启动遥控.cmd   (or: python remote.py); at login 后台启动遥控.cmd starts it without a window
Expose:  tailscale serve --bg --https=443 http://127.0.0.1:8765
Open on the phone:  https://<this computer's Tailscale name>/   (手机链接.cmd shows it as a QR code)
On another computer: 安装.cmd (setup_machine.py). Each computer runs its own copy; the page switches between them.

Who gets in (10-20): through tailscale serve, the devices of this computer's own Tailscale account and of the
accounts in "allowed_logins" (Tailscale names the account in the request). Without that name (a program on this
computer at 127.0.0.1, Funnel, a tagged device, or bind other than 127.0.0.1) the token: ?t=<token> or the lbr cookie.
The token lives in remote_config.json next to this file, with "name" (this computer, as the phone shows it),
"voice": false on a computer without the microphone, and optionally "apps": ["codex"] to override what is found.
"bark" is the phone's notification address, pasted on the page (notify.py); "ntfy": true when the ntfy app on an
Android phone gets them from this service (ntfy_feed.py), turned on on the page. 遥应's own notifications are set
on the phone: the relay reads /api/notify/push while the account has such a phone (relay_push.py). "phone_files":
the folder files sent up from the phone go into (pc_files.py; 下载\\手机传来的文件 when not set).
Claude Code asks this service before a question card or a permission prompt (claude_hooks.py, 10-27): a hook in
Claude's user settings, put there at start; "claude_hook_key" is the key in its address, "claude_hooks": false takes
the hook out again.
"""

from __future__ import annotations

import argparse
import collections
import gzip
import ipaddress
import json
import delegations
import os
import secrets
import select
import shutil
import socket
import subprocess
import sys
import threading
import time
import traceback
from datetime import datetime
from email.header import decode_header, make_header
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from app_paths import DATA
from urllib.parse import parse_qs, quote, unquote, urlsplit
import file_renders
import file_resources

HERE = Path(__file__).resolve().parent
CONFIG_FILE = DATA / "remote_config.json"
PAGE_FILE = HERE / "remote.html"
LOG_DIR = DATA / "logs"

try:
    import chats  # Codex and Claude conversations: lists from their files, sends through their links
    CHATS_ERROR = ""
except Exception as exc:  # pragma: no cover
    chats = None
    CHATS_ERROR = str(exc).splitlines()[0][:200]

import codex_control
import deepseek_control
import activity
import chat_history
import chat_projects  # the sidebar: conversations by app and project, as the desktop apps group them
import live_events
import claude_control
import composer_references
import composer_commands  # what the box offers after / and how a typed command runs (0.6.6)
import pc_files  # files on this computer attached by their path, and files sent up from the phone (10-20)
import archives  # a left swipe archives a conversation; 设置 → 已归档对话 restores or deletes (10-20)
import console_layout  # desktop central console sidebar groups, docking and manual ordering (12-10)
import console_routes  # /api/console/* 等新接口登记在各自模块里（12-14 D1b）
import digests  # 每个对话的短摘要和摘要文件，@ 引用和交回结论用（12-14 E）
import linked  # 发消息时附挂靠清单（12-14 M）
import usage_limits  # Codex's and Claude's limits and when they reset, and one Codex reset from the phone (11-17)
import new_conversations
import static_parts  # console-ui.js is joined from static/console-ui/ (12-14)
import voice  # the microphone button: recordings from the phone turned into text with VoiceAnywhere's key
import voice_local  # the same button, recognised on this PC while the user talks (SenseVoice + Qwen3-ASR)
import voice_terms  # the voice dictionary: words to listen for and how to spell them
import machines  # this computer's name and apps, and the other computers the page can switch to
from agents import legacy as agent_legacy
from agents import registry as agent_registry  # the list of desktop assistants, one module each
import notify  # a notification on the phone (Bark, ntfy) when a conversation is done
import ntfy_feed  # the ntfy app on an Android phone subscribes to this service for them
import re

from relay_updates import metadata as desktop_metadata
VERSION = desktop_metadata()["version"]

# Static files are cached for a day, so each script's URL carries the service's version and an update is
# fetched at once. remote.html holds no version of its own (it used to, once per script, and drifted);
# the page is served without a cache, so stamp_page fills the version in as it goes out (10-19).
SCRIPT_SRC = re.compile(rb'(<script src="(/[A-Za-z0-9_.\-/]+\.js))(?:\?[^"]*)?"')

# 11-29: a phone request may look at the app list again, but not more often than this per computer. An assistant
# installed after the service started (or one whose data file only appears when it is first used) used to show up
# only after a restart or a page load.
APPS_RECHECK_SECONDS = 30.0


def stamp_page(page: bytes) -> bytes:
    return SCRIPT_SRC.sub(lambda m: m.group(1) + b"?v=" + VERSION.encode("ascii") + b'"', page).replace(b'__TELEPLY_VERSION__', VERSION.encode('ascii'))

DEFAULT_CONFIG = {
    'delegation_infer': False,
    "port": 8765,
    "bind": "127.0.0.1",
    "token": "",
    # Tailscale accounts let in besides this computer's own, e.g. ["someone@example.com"] (Handler._authorized)
    "allowed_logins": [],
    "codex_auto_dismiss_answered_questions": False,
    "codex_dismiss_verified_version": "",
    # files a conversation names may be opened on the phone when they lie in one of these folders
    # (or in the conversation's own working folder); more go in remote_config.json
    "roots": [
        str(Path.home() / "Downloads"),
    ],
}
# Settings of the browser and desktop-window pages, removed 10-12; dropped from remote_config.json on start.
RETIRED_KEYS = ("browser", "profile", "userscripts", "window", "download_dir", "inbox", "urls", "dialog_wait_seconds",
                "chooser_wait_seconds", "question_wait_seconds", "page_pins", "win_presets")
STATIC_CACHE = "private, max-age=31536000, immutable"
# An installed copy has no .git beside remote.py; a checkout or a worktree has one (a folder or a file).
# Only the installed copy lets pages keep versioned files: in a checkout the files change under one version.
STATIC_LONG_CACHE = not (HERE / ".git").exists()

STATIC_FILES = {
    '/agents.js': ('agents.js','application/javascript; charset=utf-8'),
    '/artifact-preview.js': ('artifact-preview.js','application/javascript; charset=utf-8'),
    '/artifact-preview.css': ('artifact-preview.css','text/css; charset=utf-8'),  # served without the token: home-screen icons and the web app manifest
    '/highlight/highlight.min.js': ('highlight/highlight.min.js','application/javascript; charset=utf-8'),
    '/highlight/highlight.r.min.js': ('highlight/highlight.r.min.js','application/javascript; charset=utf-8'),
    '/highlight/highlight.powershell.min.js': ('highlight/highlight.powershell.min.js','application/javascript; charset=utf-8'),
    '/highlight/highlight.latex.min.js': ('highlight/highlight.latex.min.js','application/javascript; charset=utf-8'),
    '/highlight/highlight.dockerfile.min.js': ('highlight/highlight.dockerfile.min.js','application/javascript; charset=utf-8'),
    '/highlight/code-light.css': ('highlight/code-light.css','text/css; charset=utf-8'),
    '/highlight/code-dark.css': ('highlight/code-dark.css','text/css; charset=utf-8'),
    '/markdown-it.min.js': ('markdown-it.min.js','application/javascript; charset=utf-8'),
    '/purify.min.js': ('purify.min.js','application/javascript; charset=utf-8'),
    '/markdown-ui.js': ('markdown-ui.js','application/javascript; charset=utf-8'),
    '/scroll-anchor.js': ('scroll-anchor.js','application/javascript; charset=utf-8'),
    '/message-projection.js': ('message-projection.js','application/javascript; charset=utf-8'),
    "/interaction-ui.js": ("interaction-ui.js", "application/javascript; charset=utf-8"),
    "/interaction.css": ("interaction.css", "text/css; charset=utf-8"),
    "/console-file-menu.js": ("console-file-menu.js", "application/javascript; charset=utf-8"),
    "/console-file-menu.css": ("console-file-menu.css", "text/css; charset=utf-8"),
    "/console-glass.js": ("console-glass.js", "application/javascript; charset=utf-8"),
    "/console-glass.css": ("console-glass.css", "text/css; charset=utf-8"),
    "/console-input.js": ("console-input.js", "application/javascript; charset=utf-8"),
    "/console-composer.css": ("console-composer.css", "text/css; charset=utf-8"),
    "/console-wall.js": ("console-wall.js", "application/javascript; charset=utf-8"),
    "/console-wall.css": ("console-wall.css", "text/css; charset=utf-8"),
    "/console-settings.css": ("console-settings.css", "text/css; charset=utf-8"),
    "/console-settings.js": ("console-settings.js", "application/javascript; charset=utf-8"),
    "/console-mono.css": ("console-mono.css", "text/css; charset=utf-8"),
    "/console-mono-shell.css": ("console-mono-shell.css", "text/css; charset=utf-8"),
    "/relay-ui.css": ("relay-ui.css", "text/css; charset=utf-8"),
    "/linked-ui.css": ("linked-ui.css", "text/css; charset=utf-8"),
    "/console-mono-thread.css": ("console-mono-thread.css", "text/css; charset=utf-8"),
    "/console-mono-composer.css": ("console-mono-composer.css", "text/css; charset=utf-8"),
    "/usage-meter.js": ("usage-meter.js", "application/javascript; charset=utf-8"),
    "/usage-meter.css": ("usage-meter.css", "text/css; charset=utf-8"),
    "/console-mono-menus.css": ("console-mono-menus.css", "text/css; charset=utf-8"),
    "/console-mono-shell.js": ("console-mono-shell.js", "application/javascript; charset=utf-8"),
    "/relay-ui.js": ("relay-ui.js", "application/javascript; charset=utf-8"),
    "/linked-ui.js": ("linked-ui.js", "application/javascript; charset=utf-8"),
    "/thread-marks.js": ("thread-marks.js", "application/javascript; charset=utf-8"),
    "/thread-marks.css": ("thread-marks.css", "text/css; charset=utf-8"),
    "/console-drag.css": ("console-drag.css", "text/css; charset=utf-8"),
    "/console-mono-menus.js": ("console-mono-menus.js", "application/javascript; charset=utf-8"),
    "/console-ui.js": ("console-ui.js", "application/javascript; charset=utf-8"),
    "/console.css": ("console.css", "text/css; charset=utf-8"),
    "/console-preview.js": ("console-preview.js", "application/javascript; charset=utf-8"),
    "/console-preview.css": ("console-preview.css", "text/css; charset=utf-8"),
    "/console-sidechat.js": ("console-sidechat.js", "application/javascript; charset=utf-8"),
    "/console-sidechat.css": ("console-sidechat.css", "text/css; charset=utf-8"),
    "/katex/katex.min.js": ("katex/katex.min.js", "application/javascript; charset=utf-8"),
    "/katex/katex.min.css": ("katex/katex.min.css", "text/css; charset=utf-8"),
    '/deepseek-ui.js': ('deepseek-ui.js','application/javascript; charset=utf-8'),
    "/navigation-ui.js": ("navigation-ui.js", "application/javascript; charset=utf-8"),
    "/claude-ui.js": ("claude-ui.js", "application/javascript; charset=utf-8"),
    "/references-ui.js": ("references-ui.js", "application/javascript; charset=utf-8"),
    "/files-ui.js": ("files-ui.js", "application/javascript; charset=utf-8"),
    "/archive-ui.js": ("archive-ui.js", "application/javascript; charset=utf-8"),
    "/codex-ui.js": ("codex-ui.js", "application/javascript; charset=utf-8"),
    "/new-chat-ui.js": ("new-chat-ui.js", "application/javascript; charset=utf-8"),
    "/workspace-ui.js": ("workspace-ui.js", "application/javascript; charset=utf-8"),
    "/activity-ui.js": ("activity-ui.js", "application/javascript; charset=utf-8"),
    "/generic-ui.js": ("generic-ui.js", "application/javascript; charset=utf-8"),
    "/sidebar-ui.js": ("sidebar-ui.js", "application/javascript; charset=utf-8"),
    "/icons.js": ("icons.js", "application/javascript; charset=utf-8"),
    "/delegation-ui.js": ("delegation-ui.js", "application/javascript; charset=utf-8"),
    "/claude-keeper-ui.js": ("claude-keeper-ui.js", "application/javascript; charset=utf-8"),  # 设置 → Claude 后台进程 (12-14)
    "/reading-ui.js": ("reading-ui.js", "application/javascript; charset=utf-8"),
    "/voice-ui.js": ("voice-ui.js", "application/javascript; charset=utf-8"),
    "/notify-ui.js": ("notify-ui.js", "application/javascript; charset=utf-8"),
    "/apple-touch-icon.png": ("apple-touch-icon.png", "image/png"),
    "/apple-touch-icon-precomposed.png": ("apple-touch-icon.png", "image/png"),
    "/icon-192.png": ("icon-192.png", "image/png"),
    "/icon-512.png": ("icon-512.png", "image/png"),
    "/theme.js": ("theme.js", "application/javascript"),
    "/theme.css": ("theme.css", "text/css"),
    "/favicon.svg": ("favicon.svg", "image/svg+xml"),
    "/favicon-dark.svg": ("favicon-dark.svg", "image/svg+xml"),
    "/favicon.ico": ("favicon.ico", "image/x-icon"),
    "/icon-maskable-512.png": ("icon-maskable-512.png", "image/png"),
    "/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json"),
}
for _kf in (HERE / "static" / "katex" / "fonts").glob("*.woff2"):
    STATIC_FILES[f"/katex/fonts/{_kf.name}"] = (f"katex/fonts/{_kf.name}", "font/woff2")


def load_config() -> dict:
    cfg = dict(DEFAULT_CONFIG)
    changed = not CONFIG_FILE.exists()
    if CONFIG_FILE.exists():
        try:
            loaded = json.loads(CONFIG_FILE.read_text(encoding="utf-8-sig"))
            if isinstance(loaded, dict):
                cfg.update(loaded)
            else:
                changed = True
        except ValueError:
            changed = True  # an empty or half-written file counts as no file; 11-12 the folder was wiped under us
    for key in RETIRED_KEYS:
        changed = cfg.pop(key, None) is not None or changed
    if not cfg.get("token"):
        cfg["token"] = secrets.token_urlsafe(9)
        changed = True
    cfg["roots"] = [str(Path(r)) for r in cfg["roots"] if Path(r).is_dir()]
    if not cfg["roots"]:
        cfg["roots"] = [str(Path.home())]
    if changed:
        save_config(cfg)
    return cfg


def save_config(cfg: dict) -> None:
    CONFIG_FILE.parent.mkdir(parents=True, exist_ok=True)  # the data folder may be gone (11-12)
    CONFIG_FILE.write_text(json.dumps(cfg, ensure_ascii=False, indent=2), encoding="utf-8")


def allowed_logins(cfg: dict) -> list[str]:
    """"allowed_logins" in remote_config.json: the Tailscale accounts let in besides this computer's own."""
    value = cfg.get("allowed_logins") or []
    if isinstance(value, str):
        value = [value]
    return [v.strip() for v in value if isinstance(v, str) and v.strip()] if isinstance(value, list) else []


def loopback(host: str) -> bool:
    """Whether the service listens on this computer only (bind 127.0.0.1, the default)."""
    try:
        return host == "localhost" or ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def header_login(value: str) -> str:
    """The account in a Tailscale-User-Login header. Tailscale writes one that is not plain ASCII as an RFC 2047 word
    (=?utf-8?q?…?=), as it writes the display name in Tailscale-User-Name (seen 10-20)."""
    try:
        return str(make_header(decode_header(value))).strip()
    except Exception:
        return value.strip()


class Log:
    """The service's log, one file a day in logs/ (YYYYMMDD.log): failed sends, voice problems, tracebacks."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self._file = None
        self._day = ""

    def __call__(self, text: str = "") -> None:
        self.write(str(text))

    def write(self, text: str) -> None:
        now = datetime.now()
        try:
            with self.lock:
                if self._file is None or self._day != f"{now:%Y%m%d}":
                    if self._file is not None:
                        self._file.close()
                    LOG_DIR.mkdir(parents=True, exist_ok=True)
                    self._day = f"{now:%Y%m%d}"
                    self._file = (LOG_DIR / f"{self._day}.log").open("a", encoding="utf-8", newline="\n")
                self._file.write(f"{now:%H:%M:%S} {text}\n")
                self._file.flush()
        except Exception:
            pass


# ---------------------------------------------------------------- http


def server_ms_for(handler, started: float) -> int | None:
    """11-27 S3: how long this computer spent, for protocol-2 phones only.

    Old phones (protocol 1) get exactly the answer they got before, so their reading is unchanged.
    """
    try:
        if handler._client_protocol() < 2:
            return None
    except Exception:
        return None
    return max(0, int((time.monotonic() - started) * 1000))


def hook_agent(path: str):
    """The assistant whose hook address this path belongs to, or None (decided by the registry, not by name)."""
    for agent in agent_registry.load():
        prefix = getattr(agent, "hook_path", "")
        if prefix and path.startswith(prefix):
            return agent
    return None


def _activity_target(path, body):
    tid = body.get("id")
    if not isinstance(tid, str) or not tid.strip():
        return None
    if path == "/api/chat/send":
        app = str(body.get("app") or agent_legacy.DEFAULT_APP)
    else:
        if path.startswith("/api/agents/"):
            app, _, sub = path.removeprefix("/api/agents/").partition("/")
        else:
            app, sub = agent_legacy.match_prefix(path) or ("", "")
        if not app or sub not in ("send", "steer"):
            return None
    return app, tid.strip()


class Handler(BaseHTTPRequestHandler):
    server_version = "AgentRemote/" + VERSION
    protocol_version = "HTTP/1.1"  # keep-alive: the phone reuses one connection instead of handshaking each time

    @property
    def log(self) -> Log:
        return self.server.log  # type: ignore[attr-defined]

    @property
    def cfg(self) -> dict:
        return self.server.cfg  # type: ignore[attr-defined]

    @property
    def desktop(self):
        return self.server.desktop  # type: ignore[attr-defined]

    def _chat_call(self, fn, *args, timeout: float = 60) -> None:
        """Run a conversation action (reads directly, window work on the desktop worker) and answer with JSON."""
        if chats is None:
            self._json({"error": "对话功能不可用：" + CHATS_ERROR}, 500)
            return
        try:
            result = fn(*args) if timeout <= 0 else self.desktop.run(fn, *args, timeout=timeout)
        except chats.ChatError as exc:
            extra = {"draft": exc.draft} if getattr(exc, "draft", None) else {}  # what sits in Claude's box (DesktopDraft)
            self._json({"ok": False, "error": str(exc), "text": str(exc),
                        "not_submitted": bool(getattr(exc,'not_submitted',False)),"code":getattr(exc,'code',None), **extra}, 400)
            return
        except TimeoutError:
            self._json({"ok": False, "error": f"超过 {timeout:.0f} 秒没做完"}, 504)
            return
        except Exception as exc:
            self.log.write(traceback.format_exc())
            text = f"{type(exc).__name__}: {str(exc).splitlines()[0][:200] if str(exc) else ''}"
            self._json({"ok": False, "error": text, "text": text}, 500)
            return
        self._json(result if isinstance(result, dict) else {"ok": True, "result": result})

    def _open_codex(self, tid: str) -> None:
        """Backwards-compatible entry point; delegates to CodexAgent.http_open."""
        agent_registry.get(agent_legacy.CODEX).http_open(self, {"id": tid})

    def log_message(self, fmt, *args):
        if self.server.verbose:  # type: ignore[attr-defined]
            super().log_message(fmt, *args)

    def _query(self) -> dict:
        return {k: v[-1] for k, v in parse_qs(urlsplit(self.path).query).items()}

    def _cookie_token(self) -> str:
        for part in self.headers.get("Cookie", "").split(";"):
            k, _, v = part.strip().partition("=")
            if k == "lbr":
                return v
        return ""

    def _token_given(self) -> bool:
        return secrets.compare_digest(self._query().get("t", ""), self.cfg["token"])

    def _visitor(self) -> str | None:
        """The Tailscale account asking, when the request came through tailscale serve from a person's device: serve
        writes Tailscale-User-Login itself and replaces one the client sent (checked 10-20). None without the header
        (a program on this computer, Funnel, a tagged device), and always when the service listens beyond this
        computer (bind other than 127.0.0.1): anyone on that network could write the header, so only the token counts."""
        if not loopback(str(self.cfg.get("bind") or "")):
            return None
        return header_login(self.headers.get("Tailscale-User-Login") or "") or None

    def _authorized(self) -> bool:
        login = self._visitor()
        if login is not None:  # the account decides; a token changes nothing for an account not let in
            allowed = [self.server.owner.login(), *allowed_logins(self.cfg)]  # type: ignore[attr-defined]
            return any(login.casefold() == name.casefold() for name in allowed if name)
        return self._token_given() or secrets.compare_digest(self._cookie_token(), self.cfg["token"])

    def _client_protocol(self) -> int:
        """What the phone says it can read: a header, or protocol=2 where a header cannot be set. Missing is 1."""
        raw = getattr(self, "headers", {}).get("X-Teleply-Protocol") or self._query().get("protocol") or "1"
        try:
            return 2 if int(str(raw)) >= 2 else 1
        except (TypeError, ValueError):
            return 1

    def _app_visible(self, app: str):
        """True: this phone may read it; False: an old phone may not; None: unknown, let the old route say so."""
        try:
            agent = agent_registry.get(app)
        except Exception:
            return None
        if self._client_protocol() >= 2:
            return True
        return bool(agent.manifest()["legacy"])

    def _visible_apps(self) -> list[str]:
        self._recheck_apps_if_due()
        machine = getattr(self.server, "machine", None) or {}
        apps = machine.get("apps") if isinstance(machine, dict) else None
        if apps is None:
            return [a.id for a in agent_registry.load() if a.manifest()["legacy"]] if self._client_protocol() < 2 else agent_registry.ids()
        return [app for app in apps if self._app_visible(app) is True]

    def _refusal(self) -> str:
        """What a refused page says: which account is not let in and how to let it in, or how to get the token."""
        name, login = self.server.machine["name"], self._visitor()  # type: ignore[attr-defined]
        if login is not None and not self.server.owner.login():  # type: ignore[attr-defined]
            # 10-20 the phone was told to add its own account to allowed_logins: the PC had not read its account then
            return (f"这台电脑（{name}）暂时没读到自己登录的是哪个 Tailscale 账号（Tailscale 可能正在启动，或者忙了一下），"
                    "所以先没放行。过十几秒刷新这个页面就好；一直这样的话，看看这台电脑上的 Tailscale 是不是登录着。")
        if login is not None:
            return (f"这台电脑（{name}）只让它自己登录的 Tailscale 账号用，你现在用的账号是 {login}。\n"
                    f"要放行这个账号：在这台电脑的 remote_config.json 里把 \"{login}\" 加进 \"allowed_logins\"，再重启遥控服务。")
        return (f"这台电脑（{name}）的遥控页给登录同一个 Tailscale 账号的设备用：手机先打开 Tailscale，"
                "再扫这台电脑上「手机链接.cmd」显示的二维码。\n"
                "不经 Tailscale 打开（比如在这台电脑上用 127.0.0.1）要在地址后面加 ?t=口令，口令在 remote_config.json 里。")

    def _refuse(self) -> None:
        login = self._visitor()
        self._json({"error": f"这台电脑没放行 Tailscale 账号 {login}" if login is not None else "口令不对"}, 403)

    def _agent_for_unified(self, path: str):
        """Resolve /api/agents/<id>/<subpath> with protocol filtering."""
        rest = path[len("/api/agents/"):]
        agent_id, _, sub = rest.partition("/")
        if not agent_id or not sub:
            self._json({"error": "没有这个接口"}, 404)
            return None, ""
        try:
            agent = agent_registry.get(agent_id)
        except Exception:
            self._json({"error": "没有这个来源"}, 404)
            return None, ""
        if self._client_protocol() < 2 and not agent.manifest().get("legacy"):
            self._json({"error": "没有这个来源"}, 404)
            return None, ""
        return agent, sub

    def _recheck_apps(self) -> None:
        """Which desktop apps this computer has, looked at again each time the page opens (a few folder checks), so an
        app installed after the service started shows on the next load. A new dict, not a change to the shared one."""
        lock = getattr(self.server, "apps_lock", None)
        if lock is None:  # a server that did not start through main(): look as before, with nothing to keep in step
            self._look_at_apps()
            return
        with lock:
            self._look_at_apps()

    def _recheck_apps_if_due(self) -> None:
        """11-29: look at the app list again at most once every APPS_RECHECK_SECONDS, on the phone's own requests.

        /api/agents, /api/chats and /api/chat/projects all come through _visible_apps(); an assistant installed while
        the service runs (or one whose data file only appears when it is first used) used to stay invisible there
        until the service restarted or someone opened the page. detect() is a few folder checks, so 30 s is cheap.
        The lock is taken without waiting: a look already running means this request answers with the list it has.
        """
        lock = getattr(self.server, "apps_lock", None)
        if lock is None:  # a server that did not start through main() (a test): keep the list it was given
            return
        last = getattr(self.server, "apps_checked_at", None)
        if last is not None and time.monotonic() - last < APPS_RECHECK_SECONDS:
            return
        if not lock.acquire(blocking=False):
            return  # another request is looking right now: answer with the old list, as before
        try:
            last = getattr(self.server, "apps_checked_at", None)
            if last is not None and time.monotonic() - last < APPS_RECHECK_SECONDS:
                return  # that request finished the look while this one was taking the lock
            try:
                self._look_at_apps()
            except Exception as exc:
                # Review 11-29: a folder that cannot be read right now (a redirected AppData, a denied folder) must
                # not cost the phone its list, and must not be tried again on every request: keep the list it has,
                # try again in 30 s. The type only, never the message (it can carry a path).
                self.server.apps_checked_at = time.monotonic()  # type: ignore[attr-defined]
                try:
                    self.server.log.write(f"助手：重看名单时出错（{type(exc).__name__}），30 秒后再看")
                except Exception:
                    pass
        finally:
            lock.release()

    def _look_at_apps(self) -> None:
        """Read the app list, put it on the server and note when; a changed list is one log line with ids only.

        The page's own look, the startup look and a phone's timed look all come through here, so all of them say
        when the list was last read and all of them write the line when an assistant appeared or went away."""
        apps = machine_facts(self.cfg)["apps"]
        machine = self.server.machine  # type: ignore[attr-defined]
        old = machine.get("apps") if isinstance(machine, dict) else None
        old = [str(a) for a in old] if isinstance(old, list) else []
        self.server.machine = {**machine, "apps": apps}  # type: ignore[attr-defined]
        self.server.apps_checked_at = time.monotonic()  # type: ignore[attr-defined]
        if set(old) != set(apps):
            appeared = [a for a in apps if a not in old]
            gone = [a for a in old if a not in apps]
            note = "，".join(v for v in ("新出现 " + "、".join(appeared) if appeared else "",
                                         "不见了 " + "、".join(gone) if gone else "") if v)
            now = "、".join(apps) if apps else "（无）"
            try:
                self.server.log.write(f"助手：这台电脑现在有 {now}（{note}）")  # ids only, never names or paths
            except Exception:
                pass  # a log that cannot be written must not cost the phone its answer
        for agent in agent_registry.load():
            agent.on_apps_rechecked(self.server, apps)

    def _send(self, code: int, body: bytes, ctype: str, extra: dict | None = None) -> None:
        headers = dict(extra or {})
        # 11-16: JSON pages compress on the way out (a page of machine output was 17-46 KB, 8-10 KB for the phones).
        # Never the live stream (its own headers), a file (its own sender), a range, or the HTML the relay rewrites;
        # a phone that does not ask for gzip gets the plain body, as before.
        if (ctype.startswith("application/json") and len(body) > 1024
                and "gzip" in (self.headers.get("Accept-Encoding") or "").lower()
                and self.headers.get("Range") is None and "Content-Encoding" not in headers):
            body = gzip.compress(body, 6)
            headers["Content-Encoding"] = "gzip"
            headers["Vary"] = "Accept-Encoding"
        headers.setdefault("Cache-Control", "no-store")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _console_local_quiet(self) -> bool:
        # Relays also connect over loopback, so reject their final-hop marker and other proxy headers.
        # Require the desktop page's exact origin in case a forwarding path omits its marker.
        peer_ip = self.client_address[0] if isinstance(getattr(self, 'client_address', None), tuple) and self.client_address else ''
        if peer_ip not in console_layout.LOOPBACK_IPS:
            return False
        port = self.server.server_address[1]
        origin = self.headers.get("Origin") or ""
        return (not any(self.headers.get(name) for name in console_layout.PROXY_HEADERS)
                and origin in (f"http://127.0.0.1:{port}", f"http://localhost:{port}"))

    def _console_local_only(self) -> bool:
        if self._console_local_quiet():
            return True
        self._json({"error": "这个操作只能在这台电脑的遥应窗口里用"}, 403)
        return False

    def _json(self, obj, code: int = 200, extra: dict | None = None) -> None:
        pending = getattr(self, "_linked_pending", None)
        if pending is not None:
            self._linked_pending = None
            if code == 200 and isinstance(obj, dict) and obj.get("ok") is not False and not obj.get("error"):
                obj = {**obj, "linked": pending["info"]}
                try:
                    linked.get(self.server).commit(pending)
                except Exception as exc:
                    log = getattr(self.server, "log", None)
                    if log is not None:
                        log.write(f"挂靠清单记账失败：{type(exc).__name__}: {exc}")
        target = getattr(self, "_touch_target", None)
        if target is not None:
            self._touch_target = None
            refused = isinstance(obj, dict) and (obj.get("ok") is False or obj.get("error"))
            if code == 200 and not refused:
                try:
                    history = getattr(self.server, "history", None)
                    if history is not None:
                        history.touch(*target)
                except Exception:
                    pass
        self._send(code, json.dumps(obj, ensure_ascii=False).encode("utf-8"), "application/json; charset=utf-8", extra)

    def _body(self) -> dict:
        n = int(self.headers.get("Content-Length") or 0)
        if n > 256 << 10:
            self.close_connection = True
            return {"_bad": "请求过大"}
        if n <= 0:
            return {}
        try:
            data = json.loads(self.rfile.read(n).decode("utf-8"))
            return data if isinstance(data, dict) else {"_bad": "请求体不是 JSON 对象"}
        except Exception:
            return {"_bad": "请求体不是合法的 UTF-8 JSON"}

    def _log_client_timing(self, body: dict) -> None:
        """11-27 S3: the phone's previous round trip and this computer's part of it, numbers only.

        Never reads or compares the phone's clock; network_ms is roundtrip - the server_ms that phone
        received for that earlier request, floored at 0.
        """
        prev = body.get("client_prev") if isinstance(body, dict) else None
        if not isinstance(prev, dict):
            return
        try:
            roundtrip_ms = int(prev.get("roundtrip_ms"))
            server_ms = int(prev.get("server_ms"))
        except (TypeError, ValueError):
            return
        request_id = re.sub(r"[^0-9A-Za-z-]", "", str(prev.get("request_id") or ""))[:8]
        network_ms = max(0, roundtrip_ms - server_ms)
        write = getattr(getattr(self, "log", None), "write", None)
        if not callable(write):
            return
        try:
            write(
                f"phone timing request={request_id} roundtrip_ms={roundtrip_ms} "
                f"server_ms={server_ms} network_ms={network_ms}"
            )
        except Exception:
            pass

    def _hung_up(self) -> bool:
        """Whether the other side closed this connection while its request waits (Claude Code: Stop, its timeout, or
        it ended). It sends nothing more on it before an answer, so anything to read is the end."""
        try:
            ready, _, _ = select.select([self.connection], [], [], 0)
            return bool(ready) and not self.connection.recv(1, socket.MSG_PEEK)
        except OSError:
            return True

    # -- GET

    def do_GET(self) -> None:
        self._guarded("GET", self._get)

    def do_DELETE(self):
        self._guarded("DELETE", self._delete_link)

    def _delete_link(self):
        if not self._authorized():
            self.close_connection=True
            self._refuse()
            return
        if urlsplit(self.path).path != '/api/chats/link':
            self._json({'error':'没有这个接口'},404)
            return
        self._unlink(self._body())

    def _unlink(self,body):
        try:
            child=delegations.endpoint(body) if 'app' in body else delegations.relation_endpoint(body,'child')
            self.server.delegations.unlink(*child)
            self._json({'ok':True,'text':'已移出到顶层列表'})
        except ValueError as exc:self._json({'error':str(exc)},400)

    def do_POST(self) -> None:
        self._guarded("POST", self._post)

    def _guarded(self, method: str, action) -> None:
        """Every request comes through here. An error nothing else caught used to leave the phone with no answer at
        all: BaseHTTPRequestHandler just dropped the connection and relay_agent.py called that 502 (11-12). Now it is
        written into the day's log and answered with 500 (or, once output has started, the connection is closed)."""
        self._touch_target = None
        self._responded = False  # the handler is reused for the next request on a kept-alive connection
        try:
            action()
        except ConnectionError:
            self.close_connection = True  # the phone hung up; there is nobody to answer
        except Exception as exc:
            self._unexpected(method, exc)

    def _unexpected(self, method: str, exc: BaseException) -> None:
        """Write down what was not caught and answer if no byte has gone out yet."""
        try:
            text = traceback.format_exc()
            # Never the query (?t= is the token), the request body or any message text: only method and path.
            token = str(self.cfg.get("token") or "")
            if token:
                text = text.replace(token, "***")
            self.log.write(f"{method} {urlsplit(self.path).path} 出错：\n{text}")
        except Exception:
            pass  # a log that cannot be written must not hide the answer below
        if self._answer_started():
            self.close_connection = True  # a live stream or a download: it cannot become a 500 any more
            return
        try:
            self._json({"error": f"电脑端出错（{type(exc).__name__}），已记入日志"}, 500)
        except Exception:
            self.close_connection = True

    def end_headers(self) -> None:
        """Remember that this request's answer has started: the send_header buffer is empty again after a response,
        so it cannot tell the next request on the same kept-alive connection apart from a stream already under way."""
        self._responded = True
        super().end_headers()

    def _answer_started(self) -> bool:
        """Whether any part of this request's response has gone out. Headers built but not flushed are dropped, so a
        500 still fits; headers already flushed (a stream, a file) mean only the connection can be closed."""
        if getattr(self, "_responded", False):
            return True
        buffer = getattr(self, "_headers_buffer", None)
        if isinstance(buffer, list) and buffer:
            buffer.clear()
        return False

    def _get(self) -> None:
        path = urlsplit(self.path).path
        if path in STATIC_FILES:  # icons and the manifest carry no secrets; the phone fetches them without the cookie
            name, ctype = STATIC_FILES[path]
            if not static_parts.exists(HERE / "static", name):
                self._json({"error": "没有这个文件"}, 404)
                return
            versioned = (STATIC_LONG_CACHE and name.endswith(('.js', '.css'))
                         and parse_qs(urlsplit(self.path).query).get('v') == [VERSION])
            cache = STATIC_CACHE if versioned else "no-store"
            body = static_parts.read(HERE / "static", name)
            self._send(200, body.replace(b'__TELEPLY_VERSION__', VERSION.encode('ascii')) if name == 'manifest.webmanifest' else body, ctype, {"Cache-Control": cache})
            return
        if path in ("/", "/input-diagnostics"):
            if not self._authorized():
                self._send(403, self._refusal().encode("utf-8"), "text/plain; charset=utf-8")
                return
            extra = {}
            if self._token_given():  # the QR code's link; a device let in by its account is not handed the token
                extra["Set-Cookie"] = f"lbr={self.cfg['token']}; Path=/; SameSite=Lax; HttpOnly; Max-Age=31536000"
            page_file = HERE / "static" / "input-diagnostics.html" if path == "/input-diagnostics" else PAGE_FILE
            page = page_file.read_bytes()
            if page_file == PAGE_FILE:  # which computer this is and what it has, before any of the page's scripts run
                self._recheck_apps()
                page = stamp_page(page)  # each script's URL carries this version; the file itself holds none
                # version: the page compares it with what /api/status says later, and reloads itself after an update
                capabilities = agent_legacy.page_capabilities(self.server.machine["apps"])
                agents = agent_registry.manifests_for(self.server.machine["apps"])
                facts = json.dumps({**self.server.machine, "version": VERSION, "agents": agents, **capabilities}, ensure_ascii=False).replace("<", "\\u003c")
                page = page.replace(b"<!--machine-->", f"<script>window.MACHINE={facts};</script>".encode("utf-8"), 1)
            self._send(200, page, "text/html; charset=utf-8", extra)
            return
        if not self._authorized():
            self._refuse()
            return
        if console_routes.dispatch(self, "GET", path):
            return
        if path == "/api/agents":  # the assistants this computer has, each with its manifest
            if self._client_protocol() < 2:
                self._json({"error": "这个地址需要新版客户端"}, 404)
                return
            self._json({"schema": 1, "protocol": 2, "list_apps": "multi",
                        "agents": agent_registry.manifests_for(self._visible_apps())})
            return
        if path.startswith("/api/agents/"):
            agent, sub = self._agent_for_unified(path)
            if agent is not None:
                agent.http_get(self, sub)
            return
        if path == "/api/hello":  # the other computers ask it to find this one (machines.py), through tailscale serve
            # with their account on the request: let in as the page is (10-20; it used to answer anyone)
            self._json({"app": machines.APP, "name": self.server.machine["name"], "version": VERSION})
            return
        # the ntfy app on an Android phone (ntfy_feed.py): /agent-remote/json and the like. Matched on the request as
        # sent, since a server address typed with a slash at its end gives //agent-remote/json
        feed = ntfy_feed.PATH.fullmatch("/" + self.path.split("?", 1)[0].lstrip("/"))
        if feed:
            ntfy_feed.serve(self, self.server.notifier.feed, feed[1], feed[2], self._query())
            return
        if path.startswith("/api/voice") and not self.server.machine["voice"]:
            self._json({"error": "这台电脑没开语音"}, 404)
            return
        if path == "/api/computers":  # this computer and the others on Tailscale, for the switch at the top of the page
            self._json(self.server.computers.listing())
            return
        if path == "/api/notify":  # 设置 → 手机通知: whether an address is set (never the address) and the last outcomes
            self._json(self.server.notifier.public())
            return
        if path == "/api/usage":  # 用量：限额、几点重置；live=1 时实时读（usage_limits.py）
            try:
                live = self._query().get("live") == "1"
                data = (self.server.usage.read(live, include_agents=True)
                        if self._client_protocol() >= 2 else self.server.usage.read(live))
                self._json(data)
            except usage_limits.UsageError as exc:
                self._json({"error": str(exc), "code": exc.code}, exc.status)
            return
        if path == "/api/notify/push":  # the relay reads what happened, for 遥应's own notifications (relay_push.py)
            # 11-01: a relay that stopped reading (or never started) left nothing in this log; one line per change.
            self.log.write("通知：中转开始读通知")
            read_from = time.time()
            try:
                ntfy_feed.relay_stream(self, self.server.notifier.relay, self._query().get("since", "none"))
            finally:
                self.log.write(f"通知：中转停止读通知（读了 {int(time.time() - read_from)} 秒）")
            return
        if path == "/api/voice/status":
            self._json({"local": self.server.local_asr.status(), "cloud": self.server.voice.status()})
            return
        if path == "/api/voice/terms":  # the voice dictionary, to edit on the phone
            self._json(voice_terms.dictionary_state())
            return
        if path == "/api/voice/https-link":  # the microphone needs the https address; the page is already trusted
            host = (self.headers.get("Host") or "").split(":")[0]  # a ts.net address: let in by the account, no token (10-20)
            self._json({"url": f"https://{host}/" if host.endswith(".ts.net") else ""})
            return
        if path == '/api/debug/claude-reads':  # did the phone read Claude's state, and when (it restores a minimised window)
            self._json({'reads': list(self.server.claude_reads)})
            return
        legacy_match = agent_legacy.match_prefix(path)
        if legacy_match is not None:
            agent_registry.get(legacy_match[0]).http_legacy_get(self, legacy_match[1])
            return
        if path=='/api/composer/references':
            q=self._query();app=q.get('app',agent_legacy.DEFAULT_APP)
            if self._app_visible(app) is False:
                self._json({'error':'没有这个来源'},404);return
            try:self._json(self.server.references.search(app,q.get('id',''),q.get('kind','chat'),q.get('query',''),int(q.get('offset','0')),force=q.get('fresh')=='1',scan_id=q.get('scan_id',''),rank=q.get('rank','')))
            except (chats.ChatError,OSError,ValueError,TypeError) as exc:self._json({'error':str(exc)},400)
            return
        if path=='/api/composer/commands':  # 0.6.6: what the box offers after / (composer_commands.py)
            q=self._query();app=q.get('app',agent_legacy.DEFAULT_APP)
            try:agent=agent_registry.get(app)
            except Exception:
                self._json({'error':'没有这个来源'},400);return
            if self._app_visible(app) is False:
                self._json({'error':'没有这个来源'},400);return
            try:
                if agent.home_list and not (app=='codex' and q.get('new')=='1' and not q.get('id')):
                    chats.find(app,q.get('id',''))
                if not agent.can_now('slash_commands',self.server,q.get('id','')):
                    self._json({'items':[]})
                    return
                self._json(composer_commands.catalog(app,q.get('id',''),self.server.references,self.server.deepseek))
            except (chats.ChatError,deepseek_control.DeepSeekError,OSError,ValueError,TypeError) as exc:self._json({'error':str(exc)},400)
            return
        if path in ('/api/files/places','/api/files/list'):  # 电脑上的文件: where to start, and one folder (pc_files.py)
            q=self._query()
            try:
                if path.endswith('/places'):self._json(self.server.files.places(self._conversation_folder(q)))
                else:self._json(self.server.files.listing(q.get('path',''),q.get('sort','name'),q.get('query',''),int(q.get('offset','0') or 0)))
            except pc_files.FileError as exc:self._json({'error':str(exc)},exc.status)
            except (chats.ChatError,OSError,ValueError) as exc:self._json({'error':str(exc)},400)
            return
        if path=='/api/chat/archived':  # 设置 → 已归档对话 (archives.py)
            try:
                out=self.server.archives.archived()
                out['items']=[v for v in out.get('items',[]) if self._app_visible(v.get('app')) is not False]
                out['apps']=[a for a in out.get('apps',[]) if self._app_visible(a) is not False]
                out['deletable']=[a for a in out.get('deletable',[]) if self._app_visible(a) is not False]
                self._json(out)
            except chats.ChatError as exc:self._json({'error':str(exc)},getattr(exc,'status',400))
            return
        if path == '/api/settings/delegation':
            self._json({'delegation_infer':self.cfg.get('delegation_infer') is True})
            return
        if path == '/api/console/layout':
            store = getattr(self.server, 'console_layout', None) or console_layout.ConsoleLayoutStore()
            layout = store.get()
            if self._query().get('rows') == '1':
                try:
                    layout['rows'] = console_layout.layout_rows(layout, self.history.catalog(),
                                                               self._visible_apps(), self.server.tasks.apply_status)
                except chat_history.HistoryError:
                    layout['rows'] = {}
                layout['revision'] = console_layout.layout_revision(layout)
            self._json(layout)
            return
        if path in ('/api/chat/new/state','/api/chat/new/references'):
            try:
                q=self._query()
                self._json(self.server.new_chats.status(q.get('request_id','')) if path.endswith('/state') else self.server.new_chats.search(q))
            except (chats.ChatError,OSError,ValueError,TypeError) as exc:self._json({'error':str(exc)},400)
            return
        if path=='/api/chat/new/options':  # the models and effort steps the new-conversation sheet offers (10-14)
            app=self._query().get('app','')
            if app and self._app_visible(app) is False:
                self._json({'error':'没有这个来源'},404);return
            try:self._json(self.server.new_chats.options(app))
            except chats.ChatError as exc:self._json({'error':str(exc)},400)
            return
        if path in ("/api/events", "/api/chat/search", "/api/chat/message", "/api/chat/files", "/api/chat/diff", "/api/file", "/api/file/text", "/api/file/meta", "/api/file/pdf", "/api/file/thumb", "/api/file/zip", "/api/file/resource"):
            self._reading_get(path)
            return
        if path.startswith("/api/chat") and chats is None:
            self._json({"error": "对话功能不可用：" + CHATS_ERROR}, 500)
            return
        if path == "/api/status":  # the page's connection check (every 2 s); autostart.py asks it too
            try:
                history = getattr(self.server, "history", None)
                revision = history.revision(self._query().get("list") == "1") if history is not None else 0
            except Exception:
                revision = 0
            try:
                layout_rev = self.server.console_layout.revision()
            except Exception:
                layout_rev = 0
            self._json({"ok": True, "ui_version": VERSION, "list_revision": revision, "layout_revision": layout_rev, "chat": {"available": chats is not None,
                                             "error": CHATS_ERROR or (self.desktop.auto_error if self.desktop else "")}})
        elif path == "/api/chats":
            q = self._query()
            limit = max(5, min(100, int(q.get("limit", "40") or 40)))
            try:
                apps = self._visible_apps()  # an app this computer lacks, or an old phone cannot read, lists nothing
                # An old phone's page leaves those out before the page, its cursor and its total are counted, so a
                # page is not shortened by rows it can never see. Protocol 2 has always seen every row here and
                # keeps asking for all of them; the filter below still trims what it may not read.
                grouping=q.get('group_delegated')=='1'
                inbox=q.get('flat')=='1' and q.get('status')=='waiting'
                result=self.history.conversations(q.get("app", "all"),limit,q.get("cursor", ""),q.get("query", ""),q.get('sort','updated'),q.get('status','all'),self.server.tasks.apply_status,
                                                  apps=apps if inbox or grouping or self._client_protocol() < 2 else None,
                                                  **({'flat_waiting':True} if inbox else {'group_delegated':True} if grouping else {}),
                                                  **({'tree_sources':delegations.LEDGER_SOURCES} if q.get('tree')=='ledger' else {}))
                if not inbox:
                    result['items']=[v for v in self.server.tasks.apply_status(result['items']) if v.get('app') in apps]
                self._json(result)
                if self.cfg.get('delegation_infer') is True:
                    self.server.delegations.schedule(self.history.catalog)
            except (chat_history.HistoryError,ValueError,TypeError) as exc:self._json({"error":str(exc)},getattr(exc,"status",400))
        elif path == "/api/chats/children":  # past the first children a row carries (10-20)
            q = self._query();app=q.get("app", "")
            if app and self._app_visible(app) is False:
                self._json({"error": "没有这个来源"}, 404)
            else:
                try:
                    kwargs={}
                    if q.get('group_delegated')=='1':
                        kwargs=dict(group_delegated=True,apps=self._visible_apps(),status_resolver=self.server.tasks.apply_status)
                    if q.get('tree')=='ledger':kwargs['tree_sources']=delegations.LEDGER_SOURCES
                    self._json(self.history.children(app,q.get('id',''),int(q.get('offset') or 0),int(q.get('limit') or 50),**kwargs))
                except (chat_history.HistoryError,ValueError,TypeError) as exc:self._json({"error":str(exc)},getattr(exc,"status",400))
        elif path == "/api/chat":
            q = self._query();app=q.get("app", "")
            if app and self._app_visible(app) is False:
                self._json({"error": "没有这个来源"}, 404);return
            # 11-16: lite=1 is the phones' page: no tool detail or result, which neither phone keeps.
            lite = q.get("lite", "") in ("1", "true")
            try:self._json(self.history.conversation(app,q.get("id", ""),int(q.get("n", "60") or 60),q.get("before", ""),q.get("around", ""),lite=lite))
            except (chat_history.HistoryError,chats.ChatError,ValueError) as exc:self._json({"error":str(exc)},getattr(exc,"status",400))
        elif path == "/api/chat/projects":  # the sidebar's tree; with key=…: more conversations of that project
            q = self._query()
            try:
                # DeepSeek sessions in no workspace go under 其他对话, as in the desktop's Ungrouped (10-20)
                watch = getattr(self.history, "watch", None)  # a stand-in history in the tests has none
                if callable(watch):
                    watch()
                rows = self.history.catalog() + [dict(v, ungrouped=True) for v in self.history.ungrouped()]
                if q.get("key"):
                    app=q.get("app", "")
                    if app and self._app_visible(app) is False:
                        self._json({"error":"没有这个来源"},404)
                    else:
                        self._json(chat_projects.page(rows, app, q["key"],
                                                      int(q.get("offset", "0") or 0), int(q.get("limit", "30") or 30), self._row_status))
                else:  # more=[[app, key, n], …]: projects the phone had opened further with 显示更多
                    more = {(str(a), str(k)): int(n) for a, k, n in json.loads(q.get("more") or "[]")[:50]}
                    tree = chat_projects.tree(rows, self._row_status, more=more)
                    tree["apps"] = [a for a in tree["apps"] if a.get("app") in self._visible_apps()]  # no group for an app this phone cannot read
                    self._json(tree)
            except Exception as exc:  # a locked Codex database, an unreadable state file
                self._json({"error": str(exc)[:200]}, 400)
        elif path == "/api/chat/folders":
            app=self._query().get('app','')
            if app and self._app_visible(app) is False:
                self._json({'folders':[],'items':[]})
            else:
                items=self.server.new_chats.folders(app)
                self._json({'folders':[v['path'] for v in items],'items':items})
        elif path == "/api/chat/options":
            q = self._query()
            self._chat_call(self.desktop.claude_options, q.get("id", ""), q.get("open") == "1", timeout=40)
        else:
            self._json({"error": "没有这个地址"}, 404)

    # -- POST

    def _post(self) -> None:
        path = urlsplit(self.path).path
        hook = hook_agent(path)  # an assistant's own hook address, with its key instead of the phone token
        if hook is not None:
            if self.headers.get("Tailscale-User-Login"):
                self.close_connection = True
                self._json({"error": "口令不对"}, 403)
                return
            hook.handle_hook(self, path)
            return
        if not self._authorized():
            self.close_connection = True
            self._refuse()
            return
        if path.startswith("/api/voice") and not self.server.machine["voice"]:
            self.close_connection = True  # the recording in the body is not read
            self._json({"error": "这台电脑没开语音"}, 404)
            return
        if path.startswith("/api/agents/") and path.endswith("/upload"):
            agent, sub = self._agent_for_unified(path)
            if agent is not None:
                if sub == "upload":
                    agent.http_upload(self)
                else:
                    self._json({"error": "没有这个接口"}, 404)
            return
        if path == "/api/codex/upload":
            self._codex_upload()
            return
        if path == "/api/files/upload":  # a file from the phone, its bytes as the body (pc_files.Files.upload)
            self._files_upload()
            return
        if path == "/api/voice":
            self._voice()
            return
        if path.startswith("/api/voice/stream/"):
            self._voice_stream(path)
            return
        body = self._body()
        if body.get("_bad"):
            self._json({"error": body["_bad"]}, 400)
            return
        headers = getattr(self, "headers", None)
        if headers is not None and headers.get("X-Teleply-Silent") == "1" and "silent" not in body:
            body["silent"] = True
        self._touch_target = _activity_target(path, body)
        self._linked_pending = None
        if self._touch_target is not None:
            try:
                self._linked_pending = linked.get(self.server).prepare(self, path, body)
            except Exception as exc:
                log = getattr(self.server, "log", None)
                if log is not None:
                    log.write(f"挂靠清单没加上：{type(exc).__name__}: {exc}")
        self._log_client_timing(body)
        if console_routes.dispatch(self, "POST", path, body):
            return
        if path.startswith("/api/agents/"):
            agent, sub = self._agent_for_unified(path)
            if agent is not None:
                agent.http_post(self, sub, body)
            return
        if path == '/api/chats/unlink':
            self._unlink(body)
            return
        if path == '/api/chats/link':
            try:
                child=delegations.relation_endpoint(body,'child')
                parent=delegations.relation_endpoint(body,'parent')
                res = self.server.delegations.link(parent, child, 'explicit', body.get('label', ''), replace=True)
                self._json({'ok': True, 'rid': res['rid']})
            except ValueError as exc:self._json({'error':str(exc)},400)
            return
        if path == '/api/settings/delegation':
            enabled=body.get('delegation_infer')
            if not isinstance(enabled,bool):
                self._json({'error':'开关值无效'},400)
                return
            self.cfg['delegation_infer']=enabled
            save_config(self.cfg)
            self._json({'delegation_infer':enabled})
            return
        if path == '/api/chat/resolve':
            try:
                app,tid,ids=body.get('app',agent_legacy.DEFAULT_APP),body.get('id',''),body.get('request_ids')
                try:agent=agent_registry.get(app)
                except Exception:raise chat_history.HistoryError('会话定位请求无效',400) from None
                if self._app_visible(app) is False:
                    self._json({'error':'没有这个来源'},404);return
                if not isinstance(tid,str) or not tid or len(tid)>200:
                    raise chat_history.HistoryError('会话定位请求无效',400)
                if not isinstance(ids,list) or len(ids)>100 or any(not isinstance(v,str) or not v or len(v)>200 for v in ids):
                    raise chat_history.HistoryError('消息定位请求无效',400)
                aliases=agent.resolve_aliases(self.server,tid,ids)
                self._json(self.history.resolve_requests(app,tid,ids,aliases))
            except (chat_history.HistoryError,chats.ChatError,ValueError,OSError) as exc:
                self._json({'error':str(exc)},getattr(exc,'status',400))
            return
        if path == "/api/voice/tidy":  # 整理 for text already recognised on this PC
            context = {k: str(body.get(k, ""))[:200] for k in ("app", "title", "folder")}
            context["existing"] = str(body.get("existing", ""))[-400:]
            try:
                self._json(self.server.voice.tidy_text(str(body.get("text", "")), context))
            except voice.VoiceError as exc:
                self._json({"error": str(exc)}, exc.status if 400 <= exc.status < 600 else 400)
            return
        if path == "/api/usage/codex-reset":  # 用掉一次 Codex 重置: the phone confirmed it, the request id keeps a retry free
            try:
                self._json(self.server.usage.redeem(body))
            except usage_limits.UsageError as exc:
                self._json({"ok": False, "error": str(exc), "text": str(exc), "code": exc.code}, exc.status)
            except Exception:  # never 503: the phones read that as "this computer is offline"
                self.log.write(traceback.format_exc())
                self._json({"error": "电脑端出错，没确认这次用成了没有，请到电脑上的 Codex 里看用量"}, 500)
            return
        if path in ("/api/notify", "/api/notify/ntfy", "/api/notify/test", "/api/notify/automations"):
            # Bark's address (empty: off), ntfy on or off, one to try (on one channel, or on all), 定时任务's setting
            try:
                notifier = self.server.notifier
                if path.endswith("/test"):
                    self._json(notifier.test(str(body.get("channel", ""))))
                elif path.endswith("/ntfy"):
                    self._json(notifier.set_ntfy(body.get("on") is True))
                elif path.endswith("/automations"):
                    self._json(notifier.set_automations(str(body.get("mode", ""))))
                else:
                    self._json(notifier.set_address(str(body.get("address", ""))))
            except notify.NotifyError as exc:
                self._json({"error": str(exc)}, 400)
            return
        if path in ("/api/voice/terms", "/api/voice/terms/entry", "/api/voice/terms/remove", "/api/voice/terms/learn"):
            try:
                if path.endswith("/learn"):
                    self._json(voice_terms.learn(body.get("heard"), body.get("typed"), body.get("dismiss", False)))
                    return
                if path.endswith("/entry"):
                    if "wrong" in body and not isinstance(body["wrong"], list):
                        raise ValueError("常错写法请使用列表")
                    voice_terms.upsert_entry(body.get("word"), category=body.get("category", ""), note=body.get("note", ""),
                                             wrong=body.get("wrong"), reading=body.get("reading", ""), old=body.get("old", ""))
                elif path.endswith("/remove"):
                    voice_terms.remove_entry(body.get("word"))
                else:
                    voice_terms.save_text(body.get("text"))
                self._json(voice_terms.dictionary_state())
            except ValueError as exc:
                self._json({"error": str(exc)}, 400)
            except OSError:
                self._json({"error": "保存词典失败，请检查电脑上的词典文件"}, 500)
            return
        if path == "/api/debug/client":  # the page tells the PC which of its files failed to load (parts-missing)
            try:  # 10-12: the keyboard trace that also came here (viewport_trace.jsonl) was taken out, the jump fixed
                trace = LOG_DIR / "client_events.jsonl"
                if trace.exists() and trace.stat().st_size > 400 << 10:  # keep the newer half
                    data = trace.read_bytes()
                    trace.write_bytes(data[len(data) // 2:].split(b"\n", 1)[-1])
                with trace.open("a", encoding="utf-8") as f:
                    f.write(json.dumps({"time": time.strftime("%Y-%m-%d %H:%M:%S"), **body}, ensure_ascii=False) + "\n")
            except OSError:
                pass
            self._json({"ok": True})
            return
        if path in ('/api/files/image','/api/files/remove'):
            self._files_post(path,body)
            return
        if path == '/api/console/layout':
            store = getattr(self.server, 'console_layout', None) or console_layout.ConsoleLayoutStore()
            try:
                folder = str(body.get('folder') or '').strip()
                known = None
                if folder and not self._console_local_quiet():
                    new_chats = getattr(self.server, 'new_chats', None)
                    known = [f['path'] for f in new_chats.folders()] if new_chats else []
                self._json(store.apply(body, known_folders=known))
            except ValueError as exc:
                self._json({'error': str(exc)}, 400)
            except OSError:
                self._json({'error': '保存侧栏布局失败'}, 500)
            return
        if path in ('/api/console/open-local', '/api/console/resolve-local'):
            if not self._console_local_only():
                return
            peer_ip = self.client_address[0] if isinstance(getattr(self, 'client_address', None), tuple) and self.client_address else ''
            try:
                context = dict(client_ip=peer_ip, headers=self.headers, history=getattr(self.server, 'history', None))
                if path == '/api/console/resolve-local':
                    res = console_layout.resolve_local_target(body, files=getattr(self.server, 'files', None), **context)
                else:
                    res = console_layout.open_local_target(body, **context)
                self._json(res)
            except PermissionError as exc:
                self._json({'error': str(exc)}, 403)
            except FileNotFoundError as exc:
                self._json({'error': str(exc)}, 404)
            except ValueError as exc:
                self._json({'error': str(exc)}, 400)
            except OSError as exc:
                self._json({'error': f'打开失败：{exc}'}, 500)
            return
        if path == '/api/console/preview-binary':
            if not self._console_local_only():
                return
            peer_ip = self.client_address[0] if isinstance(getattr(self, 'client_address', None), tuple) and self.client_address else ''
            try:
                stream_path, mime_type = console_layout.resolve_preview_binary(
                    body,
                    client_ip=peer_ip,
                    headers=self.headers,
                    history=self.history,
                )
                fh = stream_path.open('rb')
            except PermissionError as exc:
                self._json({'error': str(exc)}, 403)
                return
            except FileNotFoundError as exc:
                self._json({'error': str(exc)}, 404)
                return
            except ValueError as exc:
                self._json({'error': str(exc)}, 400)
                return
            except Exception as exc:
                self._json({'error': f'二进制预览失败：{exc}'}, 500)
                return
            with fh:
                try:
                    self.send_response(200)
                    self.send_header('Content-Type', mime_type)
                    self.send_header('Content-Length', str(os.fstat(fh.fileno()).st_size))
                    self.send_header('Cache-Control', 'no-store')
                    self.end_headers()
                    shutil.copyfileobj(fh, self.wfile, 65536)
                except (OSError, ConnectionError):
                    self.close_connection = True
            return
        if path == '/api/console/preview-local':
            if not self._console_local_only():
                return
            peer_ip = self.client_address[0] if isinstance(getattr(self, 'client_address', None), tuple) and self.client_address else ''
            try:
                res = console_layout.preview_local_target(
                    body,
                    client_ip=peer_ip,
                    headers=self.headers,
                    history=self.history,
                )
                self._json(res)
            except PermissionError as exc:
                self._json({'error': str(exc)}, 403)
            except FileNotFoundError as exc:
                self._json({'error': str(exc)}, 404)
            except ValueError as exc:
                self._json({'error': str(exc)}, 400)
            except Exception as exc:
                self._json({'error': f'预览读取失败：{exc}'}, 500)
            return
        if path == '/api/console/sidechat/create':
            try:
                res = console_layout.create_console_sidechat(self.server, body)
                self._json(res)
            except (chats.ChatError, ValueError) as exc:
                self._json({'error': str(exc), 'not_submitted': bool(getattr(exc, 'not_submitted', True))}, 400)
            except TimeoutError as exc:
                self._json({'error': str(exc)}, 504)
            except Exception as exc:
                self.log.write(traceback.format_exc())
                self._json({'error': f'创建侧边对话失败：{exc}'}, 500)
            return
        if path == '/api/chat/rename':
            try:
                app = str(body.get('app', ''))
                if self._app_visible(app) is False:
                    self._json({'error': '没有这个来源'}, 404)
                    return
                tid = str(body.get('id', '')).strip()
                if not tid:
                    raise chats.ChatError('缺少对话编号')
                title = ' '.join(str(body.get('title', '')).split())
                if not title:
                    raise chats.ChatError('名字不能为空')
                if len(title) > 80:
                    raise chats.ChatError('名字最多 80 个字')
                agent = agent_registry.get(app)
                if not agent.can('rename'):
                    raise chats.ChatError('这个助手的对话还不能在遥应里改名')
                result = agent.rename_conv(self.server, tid, title)
                history = getattr(self, 'history', None)
                if hasattr(history, 'invalidate'):
                    history.invalidate()
                if hasattr(history, 'touch'):
                    history.touch(app, tid)
                self._json(result)
            except chats.ChatError as exc:
                self._json({'error': str(exc)}, getattr(exc, 'status', 400))
            except Exception as exc:
                if hasattr(exc, 'status'):
                    self._json({'error': str(exc)}, exc.status)
                else:
                    self.log.write(traceback.format_exc())
                    self._json({'error': f'{type(exc).__name__}: {str(exc)[:200]}'}, 500)
            return
        if path in ('/api/chat/archive','/api/chat/unarchive','/api/chat/delete'):  # a left swipe, 撤销, 已归档对话 (archives.py)
            try:
                archives=self.server.archives
                if path.endswith('/delete'):
                    if body.get('confirmed') is not True:raise chats.ChatError('删除要先在手机上确认')
                    items=body.get('items')
                    if isinstance(items,list) and any(isinstance(v,dict) and self._app_visible(v.get('app','')) is False for v in items):
                        self._json({'error':'没有这个来源'},404);return
                    self._json(archives.delete(items))
                elif path.endswith('/unarchive'):
                    app=str(body.get('app',''))
                    if self._app_visible(app) is False:
                        self._json({'error':'没有这个来源'},404);return
                    self._json(archives.unarchive(app,body.get('id')))
                else:
                    app=str(body.get('app',''))
                    if self._app_visible(app) is False:
                        self._json({'error':'没有这个来源'},404);return
                    self._json(archives.archive(app,body.get('id')))
            except chats.ChatError as exc:self._json({'error':str(exc)},getattr(exc,'status',400))
            except Exception as exc:
                self.log.write(f'归档操作 {path} 出错：\n'+traceback.format_exc())
                self._json({'error':f'{type(exc).__name__}: {str(exc)[:200]}'},500)
            return
        legacy_match = agent_legacy.match_prefix(path)
        if legacy_match is not None:
            agent_registry.get(legacy_match[0]).http_legacy_post(self, legacy_match[1], body)
            return
        if path.startswith("/api/chat") and chats is None:
            self._json({"error": "对话功能不可用：" + CHATS_ERROR}, 500)
            return
        refused = agent_legacy.refused_legacy_chat_route(str(body.get('app', '')), path)
        if refused:
            self._json({'error': refused, 'not_submitted': True}, 400)
            return
        if path == "/api/chat/send":
            self._chat_call(self._send_with_references,body,timeout=60)
        elif path == "/api/chat/check":
            self._chat_call(chats.Desktop.check, str(body.get("app", "")), str(body.get("id", "")),
                            int(body.get("offset") or 0), str(body.get("text", "")), timeout=0)
        elif path == "/api/chat/new_check":
            self._chat_call(chats.Desktop.new_check, int(body.get("started") or 0), str(body.get("text", "")), timeout=0)
        elif path == "/api/chat/enter":
            self._chat_call(self.desktop.press_enter, str(body.get("app", "")), str(body.get("id", "")), timeout=15)
        elif path == "/api/chat/open":
            app = str(body.get("app", ""))
            if self._app_visible(app) is False:
                self._json({"error": "没有这个来源"}, 404)
                return
            try:
                agent = agent_registry.get(app)
            except Exception:
                self._chat_call(self.desktop.open, app, str(body.get("id", "")), timeout=45)
                return
            agent.http_open(self, body)
        elif path == "/api/chat/new":
            app = str(body.get("app", ""))
            if app and self._app_visible(app) is False:
                self._json({"error": "没有这个来源"}, 404)
                return
            try:
                if 'parent' not in body and 'X-Teleply-Parent' in (getattr(self, 'headers', None) or {}):
                    parent_app,_,parent_id=self.headers['X-Teleply-Parent'].partition(':')
                    body['parent']={'app':parent_app,'id':parent_id}
                self._json(self.server.new_chats.submit(body))
            except (chats.ChatError,OSError,ValueError,TypeError) as exc:self._json({'error':str(exc),'not_submitted':True},400)
        elif path == '/api/chat/new/draft':
            self._json(self.server.new_chats.create_draft())
        elif path == '/api/chat/new/prepare':
            self._json({'ok':True,'enabled':False})  # older pages may still request prewarming
        elif path == '/api/chat/new/timing':
            try:self._json(self.server.new_chats.client_timing(body))
            except (chats.ChatError,OSError,ValueError,TypeError,AttributeError) as exc:self._json({'error':str(exc)},400)
        elif path == '/api/chat/new/retry':
            try:self._json(self.server.new_chats.retry(body.get('request_id','')))
            except (chats.ChatError,OSError,ValueError,TypeError) as exc:self._json({'error':str(exc)},400)
        elif path == "/api/chat/press":
            option = body.get("option") if isinstance(body.get("option"), dict) else {}
            self._chat_call(self.desktop.claude_press, str(body.get("id", "")), option, str(body.get("text", "")),
                            bool(body.get("enter")), timeout=40)
        else:
            self._json({"error": "没有这个地址"}, 404)

    def _send_with_references(self,body):
        app=str(body.get('app',''))
        try:agent=agent_registry.get(app)
        except Exception:raise chats.ChatError(f'不认识的应用 {app}') from None
        return agent.chat_send_with_references(self,body)

    def _row_status(self, item: dict) -> str:
        """running / idle / unknown for a row of the sidebar: from the end of its file, or what the desktop last told."""
        row = {"app": item["app"], "id": item["id"], "status": chats.summary(item)["status"]}
        return self.server.tasks.apply_status([row])[0]["status"]

    @property
    def history(self):
        if not hasattr(self.server,"history"):
            self.server.history=chat_history.History(self.cfg.get("roots",[]),self.cfg["token"],delegations=getattr(self.server,'delegations',None))
        return self.server.history

    def _reading_get(self,path):
        q=self._query();app=q.get('app',agent_legacy.DEFAULT_APP);tid=q.get('id','')
        if app and not (str(q.get('file','')).startswith('pc.') and path.startswith('/api/file')):
            if getattr(self,"_app_visible",lambda _app:True)(app) is False:
                self._json({'error':'没有这个来源'},404);return
        try:
            if path=='/api/events':
                with self.server.notifier.watching(app,tid):  # the phone has it open: its turns are not notified
                    live_events.stream(self,self.history,self.server.codex,getattr(self.server,'tasks',None),app,tid,
                                       lite=q.get('lite','') in ('1','true'))
            elif path=='/api/chat/search':self._json(self.history.search(app,tid,q.get('query',''),q.get('cursor','')))
            elif path=='/api/chat/message':self._json(self.history.message(app,tid,q.get('message','')))
            elif path=='/api/chat/files':self._json(self.history.list_files(app,tid,q.get('message')))
            elif path=='/api/chat/diff':self._json(self.history.diff(app,tid,q.get('ref',''),q.get('offset',0)))
            else:
                meta=self.server.files.download_meta(q['file']) if q.get('file','').startswith('pc.') else self.history.file(app,tid,q.get('file',''))
                import office_preview
                if path=='/api/file' and q.get('v') and q['v']!=meta.get('v'):
                    raise chat_history.HistoryError('文件已变化',409)
                if path=='/api/file/thumb':
                    if q.get('v') and q['v']!=meta.get('v'):raise chat_history.HistoryError('文件已变化',409)
                    try:width=int(q.get('w',''))
                    except (TypeError,ValueError):raise file_renders.RenderError('缩略图宽度不支持')
                    self._send(200,file_renders.thumbnail(meta['path'],meta.get('view'),width),'image/webp',
                               {'X-Content-Type-Options':'nosniff'})
                elif path=='/api/file/zip':
                    if q.get('v') and q['v']!=meta.get('v'):raise chat_history.HistoryError('文件已变化',409)
                    if meta.get('view')!='archive' or meta['path'].suffix.lower()!='.zip':
                        raise file_resources.ResourceError('这种压缩包只能下载')
                    self._json(file_resources.zip_entries(meta['path']))
                elif path=='/api/file/resource':
                    target,mime,attachment,size=file_resources.resolve_resource(
                        meta['path'],meta.get('view'),q.get('path',''))
                    with target.open('rb') as source:data=source.read()
                    extra={'X-Content-Type-Options':'nosniff'}
                    if attachment:extra['Content-Disposition']="attachment; filename*=UTF-8''"+quote(target.name)
                    self._send(200,data,mime,extra)
                elif path=='/api/file/meta':self._json({'name':meta['path'].name,'size':meta['size'],'kind':meta['kind'],'state':'updated' if meta.get('updated') else 'current','updated':meta.get('updated',False),'modified':meta.get('mtime'),'v':meta.get('v'),'view':meta.get('view'),'mime':meta.get('mime'),'lang':meta.get('lang')}
                                                     |({'preview':'pdf'} if meta['kind']=='download' and office_preview.offers(meta['path']) else {}))
                elif path=='/api/file/pdf':
                    # Word, Excel and PowerPoint as PDF, made by this computer's Office (10-27); the original stays at /api/file
                    if meta['kind']!='download' or not office_preview.offers(meta['path']):raise chat_history.HistoryError('这个文件不提供 PDF 预览')
                    made=office_preview.pdf(meta['path']);st=made.stat()
                    self._serve_result_file({'path':made,'size':st.st_size,'mtime':st.st_mtime_ns,'kind':'pdf','mime':'application/pdf','name':meta['path'].stem+'.pdf'})
                elif path=='/api/file/text':
                    import file_text
                    try:
                        # _query() drops blank values. An explicitly blank offset is invalid.
                        raw_query = urlsplit(getattr(self, 'path', '')).query
                        params = parse_qs(raw_query, keep_blank_values=True)
                        offset = params.get('offset', [q.get('offset', 0)])[-1]
                        made = file_text.read(meta['path'], offset=int(offset))
                    except ValueError:
                        raise chat_history.HistoryError('这个位置读不了，请从头重新打开文件') from None
                    if made is None:
                        if meta.get('kind')!='text':raise chat_history.HistoryError('这个文件不提供文本预览')
                        raise chat_history.HistoryError('无法按 UTF-8、UTF-16 或 GB18030 预览，请下载原文件')
                    self._json({'text':made['text'],'name':meta['path'].name,'encoding':made['encoding'],
                                'truncated':made['truncated'],'total_size':made['total_size'],
                                'offset':made['offset'],'next_offset':made['next_offset'],
                                'lines':made['lines'],'lang':meta.get('lang'),'line':meta.get('line')})
                else:self._serve_result_file(meta,q.get('download')=='1')
        except (chat_history.HistoryError,pc_files.FileError,chats.ChatError,file_renders.RenderError,file_resources.ResourceError,OSError,ValueError,TypeError) as exc:
            self._json({'error':str(exc)},getattr(exc,'status',400))

    def _serve_result_file(self,meta,download=False):
        size=meta['size'];start=0;end=max(0,size-1);status=200
        requested=self.headers.get('Range')
        if requested:
            match=re.fullmatch(r'bytes=(\d*)-(\d*)',requested)
            if not match or not any(match.groups()) or size==0:
                self._send(416,b'', 'text/plain',{'Content-Range':f'bytes */{size}'});return
            if match[1]:start=int(match[1]);end=min(int(match[2]) if match[2] else size-1,size-1)
            else:start=max(0,size-int(match[2]));end=size-1
            if start>end or start>=size:
                self._send(416,b'', 'text/plain',{'Content-Range':f'bytes */{size}'});return
            status=206
        length=end-start+1 if size else 0
        suffix=(meta.get('ext') or meta['path'].suffix.lstrip('.')).lower()
        executable=suffix in ('html','htm','xhtml','svg','xml','js','mjs')
        view=meta.get('view')
        media=suffix in ('pdf','png','jpg','jpeg','webp','gif','bmp','tif','tiff','heic','heif',
                         'mp3','m4a','aac','wav','flac','ogg','mp4','m4v','mov','webm','mkv')
        inline=not executable and not download and (view in ('image','pdf','audio','video','text','code','markdown','table') or media)
        mime='application/octet-stream' if executable else meta['mime']
        with meta['path'].open('rb') as f:
            opened=os.fstat(f.fileno())
            if opened.st_size!=size or (meta.get('mtime') is not None and opened.st_mtime_ns!=meta['mtime']):
                self._json({'error':'文件已变化，请重新打开后下载'},409);return
            self.send_response(status);self.send_header('Content-Type',mime);self.send_header('Content-Length',str(length));self.send_header('Accept-Ranges','bytes');self.send_header('Cache-Control','no-store');self.send_header('X-Content-Type-Options','nosniff')
            self.send_header('Content-Disposition',('inline' if inline else 'attachment')+"; filename*=UTF-8''"+quote(meta.get('name') or meta['path'].name))
            if status==206:self.send_header('Content-Range',f'bytes {start}-{end}/{size}')
            self.end_headers();f.seek(start)
            try:
                while length:
                    block=f.read(min(65536,length))
                    if not block:break
                    self.wfile.write(block);length-=len(block)
            except (OSError,ConnectionError):self.close_connection=True

    def _deepseek(self,path,body=None):
        sub = path[len('/api/deepseek/'):] if path.startswith('/api/deepseek/') else path
        agent = agent_registry.get(agent_legacy.DEEPSEEK)
        if body is None:
            agent.http_legacy_get(self, sub)
        else:
            agent.http_legacy_post(self, sub, body)

    def _codex_get(self, path):
        sub = path[len('/api/codex/'):] if path.startswith('/api/codex/') else path
        agent_registry.get(agent_legacy.CODEX).http_legacy_get(self, sub)

    def _voice_stream(self, path: str):
        """Recognition on this PC while the user talks: start, small pieces of 16 kHz audio, end."""
        asr, q = self.server.local_asr, self._query()
        try:
            size = int(self.headers.get("Content-Length") or 0)
            if size > 10 * voice_local.RATE * 2:  # more than 10 seconds in one piece
                self.close_connection = True
                raise voice_local.LocalError("这一段录音太大了")
            raw = self.rfile.read(size) if size > 0 else b""
            sid = q.get("sid", "")
            if path == "/api/voice/stream/start":
                if q.get("tidy") == "1":  # connect to the tidy service while the user is still talking
                    threading.Thread(target=self.server.voice.warm, name="voice-warm", daemon=True).start()
                self._json({"sid": asr.start(tidy=q.get("tidy") == "1"), "rate": voice_local.RATE})
            elif path == "/api/voice/stream/chunk":
                self._json(asr.feed(sid, raw))
            elif path == "/api/voice/stream/end":
                result = asr.end(sid)
                tidy_requested = result.pop("tidy_requested")
                if q.get("tidy", "1" if tidy_requested else "0") != "1" and result["text"]:
                    engine = self.server.voice
                    context = {k: q.get(k, "")[:200] for k in ("app", "title", "folder")}
                    result["text"], more = engine.correct(result["text"], engine.settings(), context)
                    result["fixes"].extend(more)
                self._json(result)
            elif path == "/api/voice/stream/cancel":
                asr.cancel(sid)
                self._json({"ok": True})
            elif path == "/api/voice/stream/cloud":  # the same recording, recognised by the cloud service instead
                context = {k: q.get(k, "")[:200] for k in ("app", "title", "folder")}
                context["existing"] = ""
                self._json(self.server.voice.process(asr.wav(sid), "audio/wav", q.get("tidy") == "1", context))
            else:
                self._json({"error": "没有这个接口"}, 404)
        except voice_local.LocalError as exc:
            self._json({"error": str(exc), "local": asr.status()}, 409)
        except voice.VoiceError as exc:
            self._json({"error": str(exc)}, exc.status if 400 <= exc.status < 600 else 400)
        except Exception as exc:
            self.log.write(traceback.format_exc())
            self._json({"error": f"{type(exc).__name__}: {str(exc)[:200]}"}, 500)

    def _voice(self):
        """A recording from the microphone button; answers with the text to put in the message box."""
        try:
            size = int(self.headers.get("Content-Length") or 0)
            if not 0 < size <= voice.MAX_AUDIO_BYTES:
                self.close_connection = True
                raise voice.VoiceError("录音为空或太长", 413)
            audio = self.rfile.read(size)
            if len(audio) != size:
                raise voice.VoiceError("录音上传不完整")
            q = self._query()
            context = {k: q.get(k, "")[:200] for k in ("app", "title", "folder")}
            context["existing"] = unquote(self.headers.get("X-Existing-Text", ""))[-400:]
            self._json(self.server.voice.process(audio, self.headers.get("Content-Type") or "audio/wav",
                                                 q.get("tidy") == "1", context))
        except voice.VoiceError as exc:
            self._json({"error": str(exc)}, exc.status if 400 <= exc.status < 600 else 400)
        except Exception as exc:
            self.log.write(traceback.format_exc())
            self._json({"error": f"{type(exc).__name__}: {str(exc)[:200]}"}, 500)

    def _conversation_folder(self, q: dict) -> str:
        """Where the file sheet starts: the folder picked for a new conversation, or the open one's working folder."""
        if q.get("folder"):
            return q["folder"]
        try:
            return chats._strip_unc(str(chats.find(q.get("app", ""), q.get("id", "")).get("cwd") or ""))
        except Exception:  # a conversation the lists no longer have: the sheet starts at the other places
            return ""

    def _files_upload(self):
        """A file from the phone written to the inbox on this computer; it answers with the reference that attaches it."""
        q = self._query()
        try:
            size = int(self.headers.get("Content-Length") or 0)
            if not 0 < size <= pc_files.MAX_UPLOAD:
                raise pc_files.FileError(f"单个文件最多 {pc_files.MAX_UPLOAD >> 20} MB", 413)
            self._json(self.server.files.upload(q.get("name", "文件"), self.rfile.read, size, q.get("app", ""),
                                                q.get("id", "") or q.get("draft", ""),
                                                source="console" if self._console_local_quiet() else "phone"))
        except pc_files.FileError as exc:
            self.close_connection = True  # what is left of the body is not read
            self._json({"error": str(exc)}, exc.status)
        except (OSError, ValueError) as exc:
            self.close_connection = True
            self._json({"error": f"文件没存下来：{exc}"}, 400)

    def _files_post(self, path: str, body: dict):
        try:
            if path == "/api/files/remove":  # taken off the draft before it went: deleted unless a message carried it
                self._json(self.server.files.remove_upload(body.get("upload")))
                return
            # /api/files/image: a picture on this computer, read into the photo path so the model sees it at once
            name, raw = self.server.files.picture(body.get("ref") if isinstance(body.get("ref"), dict) else {})
            if body.get("draft"):
                self._json(self.server.new_chats.upload(str(body["draft"]), name, raw))
            else:
                self._json(self.server.codex.upload(str(body.get("id", "")), name, raw, str(body.get("app", agent_legacy.DEFAULT_APP))))
        except pc_files.FileError as exc:
            self._json({"error": str(exc)}, exc.status)
        except (codex_control.ControlError, chats.ChatError, OSError, ValueError, TypeError) as exc:
            self._json({"error": str(exc)}, getattr(exc, "status", 400))

    def _codex_upload(self):
        app = self._query().get("app") or agent_legacy.DEFAULT_APP
        try:
            agent = agent_registry.get(app)
        except Exception:
            agent = agent_registry.get(agent_legacy.DEFAULT_APP)
        agent.http_upload(self)

    def _codex_post(self, path, body):
        sub = path[len("/api/codex/"):] if path.startswith("/api/codex/") else path
        agent_registry.get(agent_legacy.CODEX).http_legacy_post(self, sub, body)


# ---------------------------------------------------------------- main


def local_addresses() -> list[str]:
    found = []
    ts = Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Tailscale" / "tailscale.exe"
    for exe in ("tailscale", str(ts)):
        try:
            out = subprocess.run([exe, "ip", "-4"], capture_output=True, text=True, timeout=5).stdout.strip()
            if out:
                found.append(out.splitlines()[0])
                break
        except Exception:
            continue
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip not in found and not ip.startswith("127."):
                found.append(ip)
    except Exception:
        pass
    return found


def machine_facts(cfg: dict) -> dict:
    """What the page is told about this computer (window.MACHINE): its name, its desktop apps, whether it has voice.
    The apps are the ones found here, or "apps" in remote_config.json; none found is an empty list and the page says
    so (it used to pretend Codex and Claude)."""
    apps = cfg.get("apps")
    if not (isinstance(apps, list) and apps):
        apps = machines.installed_apps()
    return {"name": str(cfg.get("name") or socket.gethostname()), "apps": [str(a) for a in apps],
            "voice": cfg.get("voice") is not False}


def start_app_rechecks(server, cfg: dict) -> None:
    """The app list once, when the service starts, plus the clock and lock that limit looking at it again (11-29).

    The startup look counts as the last one, so the first phone request within 30 s answers with this list; a
    changed list is picked up on the next request after that, without a restart or a page load."""
    server.machine = machine_facts(cfg)  # type: ignore[attr-defined]
    server.apps_lock = threading.Lock()  # type: ignore[attr-defined]  one request looks at a time
    server.apps_checked_at = time.monotonic()  # type: ignore[attr-defined]


def hook_settings(cfg: dict, claude: bool, log) -> None:
    """Compatibility wrapper: Claude's own module installs/removes its hook now (agents/claude.py).

    Kept because older code and existing tests call remote.hook_settings; the body lives in the module
    with the rest of Claude's lifecycle, so a new assistant never needs a line here."""
    from agents.claude import hook_settings as apply_claude_hook_settings
    apply_claude_hook_settings(cfg, claude, log)


class Server(ThreadingHTTPServer):
    # Through Tailscale (https) every file of the page arrives on its own connection, all at once. Python's
    # default queue of 5 waiting connections turned the rest away, Tailscale answered those with 502, and that
    # script never ran: no Claude buttons, no microphone (10-11; a burst of 36 lost 5, with 128 none).
    request_queue_size = 128
    daemon_threads = True


def start_agents(server, cfg: dict, log) -> None:
    """Every registered assistant: its pre-start hook, then its init hook (after the notifier exists)."""
    for agent in agent_registry.load():
        agent.on_server_start(cfg, server.machine["apps"], log)
        agent.on_server_init(server)


def close_agents(server) -> None:
    """Every registered assistant closes; one failure never skips the rest."""
    for agent in agent_registry.load():
        try:
            agent.on_server_close(server)
        except Exception:
            pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="手机遥控电脑上 Codex 和 Claude 对话的小服务。")
    parser.add_argument("--port", type=int, help="监听端口（默认看配置，初始 8765）")
    parser.add_argument("--bind", help="监听地址；默认只听本机 127.0.0.1，由 tailscale serve 对外")
    parser.add_argument("--verbose", action="store_true", help="打印每个请求")
    args = parser.parse_args(argv)
    try:
        sys.stdout.reconfigure(errors="replace")
    except Exception:
        pass
    cfg = load_config()
    if args.port:
        cfg["port"] = args.port
    if args.bind:
        cfg["bind"] = args.bind
    log = Log()
    server = Server((cfg["bind"], cfg["port"]), Handler)
    server.log = log  # type: ignore[attr-defined]
    server.cfg = cfg  # type: ignore[attr-defined]
    import claude_headless  # a windowless Claude stays open until its background subagents finish, unless switched off (12-14)
    claude_headless.set_keep_enabled(cfg.get("claude_keep_for_subagents") is not False)
    input_lock = threading.Lock()  # one stream of keys and clicks into the desktop apps at a time
    server.desktop = chats.Desktop(log, input_lock) if chats else None  # type: ignore[attr-defined]
    server.codex = codex_control.Bridge()  # shares the existing desktop owner's IPC connection
    server.codex.log = log.write  # a status read that cannot look up a dismissed card says so instead of failing
    server.deepseek = deepseek_control.bridge()
    server.deepseek.log = log  # "回答：…" lines in the day's file, beside "通知：…"
    server.deepseek.uploads = server.codex
    server.claude = claude_control.Controller(server.desktop)
    server.claude_reads = collections.deque(maxlen=60)  # when the page last read Claude's state, and from what (10-12)
    server.tasks = activity.TaskCenter(server.codex)
    server.delegations = delegations.Delegations()
    server.console_layout = console_layout.ConsoleLayoutStore(relations=server.delegations)  # type: ignore[attr-defined]
    server.history = chat_history.History(cfg.get('roots',[]),cfg['token'],delegations=server.delegations)
    server.files = pc_files.Files(cfg['token'], inbox=cfg.get('phone_files') or None)  # type: ignore[attr-defined]
    server.references = composer_references.References(server.history, files=server.files)
    server.digests = digests.Digests(server.history, relations=server.delegations,
                                     status_resolver=server.tasks.apply_status)
    # 12-14 E: @ candidates rank by relations and groups, and a quoted conversation carries its digest
    server.references.delegations = server.delegations
    server.references.layout = server.console_layout
    server.references.digests = server.digests
    server.references.status_resolver = server.tasks.apply_status
    server.archives = archives.Archives(server.codex, server.history, log.write,  # type: ignore[attr-defined]
                                        apps=lambda: server.machine["apps"], claude=server.claude)
    server.usage = usage_limits.Usage(server.desktop, log.write, apps=lambda: server.machine["apps"])  # type: ignore[attr-defined]
    server.deepseek.references = server.references
    server.codex.references = server.references
    server.new_chats = new_conversations.NewConversations(server.history,server.references,server.codex,server.desktop,delegations=server.delegations)
    server.new_chats.claude = server.claude  # a new Claude conversation's model and effort are picked through its menus
    start_app_rechecks(server, cfg)  # this computer's apps, and when they were last looked at (11-29)
    server.owner = machines.Owner()  # type: ignore[attr-defined]  (this computer's Tailscale account, let in without the token)
    server.computers = machines.Computers(server.machine["name"], DATA / "attachments" / "computers.json")  # type: ignore[attr-defined]
    server.computers.spawn(server.computers.look)  # the first tap on the computer's name need not wait for it
    server.notifier = notify.Notifier(cfg, server.machine["name"], log, lambda: save_config(cfg), bridge=server.codex)  # type: ignore[attr-defined]
    server.notifier.start()
    # Long-lived per-assistant things live here (base.Agent.service/set_service); it must exist before any
    # on_server_init runs.
    server.agent_services = {}  # type: ignore[attr-defined]
    start_agents(server, cfg, log.write)
    if server.machine["voice"]:
        server.voice = voice.Voice(cfg, log)  # type: ignore[attr-defined]
        server.local_asr = voice_local.LocalASR(cfg, log)  # type: ignore[attr-defined]  (loads in the background)
    else:  # "voice": false in remote_config.json: no models loaded, no microphone on the page
        server.voice = server.local_asr = None  # type: ignore[attr-defined]
    if chats is None:
        print(f"对话功能不可用：{CHATS_ERROR}", flush=True)
    server.verbose = args.verbose  # type: ignore[attr-defined]
    token = cfg["token"]
    print(f"遥控服务已启动，监听 {cfg['bind']}:{cfg['port']}", flush=True)
    print(f"本机打开：http://127.0.0.1:{cfg['port']}/?t={token}", flush=True)
    if loopback(cfg["bind"]):
        https_port = machines.page_port(machines.serve_config(timeout=5) or {}, cfg["port"]) or 443
        url = machines.own_url(machines.tailscale_status(), https_port)
        print("手机通过 Tailscale 访问（和这台电脑同一个 Tailscale 账号的设备不用口令；别的账号要写进 allowed_logins）：", flush=True)
        print(f"  {url}" if url else "  （没读到这台电脑的 Tailscale 名字：先装好 Tailscale 并登录）", flush=True)
    else:
        for ip in local_addresses():
            print(f"手机打开：http://{ip}:{cfg['port']}/?t={token}", flush=True)
    print("按 Ctrl+C 结束。", flush=True)
    import backend_lifecycle
    released = backend_lifecycle.watch(server, claude_headless.begin_shutdown)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        claude_headless.begin_shutdown()
        server.server_close()
        if released:
            released()
        close_agents(server)
        server.notifier.close()
        server.tasks.close()
        server.codex.close()
        # Keep the existing pipes serviced only until the last real Claude task finishes.
        # The new server can bind immediately; it will see these sessions as occupied.
        claude_headless.finish_shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
