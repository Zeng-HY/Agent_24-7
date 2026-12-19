"""Headless background Claude Code runner via embedded claude.exe stream-json.

Uses Claude Desktop's own bundled `claude-code/<version>/<hash>/claude.exe` with
`CREATE_NO_WINDOW` and `--input-format stream-json --output-format stream-json`
when `claude auth status` reports `loggedIn: true`.

Guarantees:
- Never touches Windows UI Automation, foreground focus, or system clipboard.
- Works even when the Windows desktop is locked.
- Automatically fires Teleply's HTTP hooks in `~/.claude/settings.json` because the
  process runs from `\\Claude\\claude-code\\...\\claude.exe`.
- Writes/updates `local_<cliSessionId>.json` in Teleply's `DATA/claude-headless-sessions`
  so Teleply lists it immediately without colliding with a running Claude Desktop's
  in-memory session map, and supports one-click import into Claude Desktop via
  `claude://resume?session=<cliSessionId>`.
- Checks running `claude.exe --resume=<id>` processes before resuming an existing
  session so two processes never write to the same active desktop tab concurrently.
"""
from __future__ import annotations

import base64
import io
import json
import os
import re
import subprocess
import threading
import time
import uuid
from functools import lru_cache
from pathlib import Path
from typing import Any

import chats
import claude_control
import codex_control

AUTH_CACHE_TTL = 30.0
OCCUPANCY_CACHE_TTL = 1.5
DELIVERY_WAIT_SECONDS = 25.0
CLAUDE_PROJECTLESS = chats.HOME / "Documents" / "Claude"

_EFFORT_TO_CLI = {
    "low": "low",
    "medium": "medium",
    "high": "high",
    "extra": "xhigh",
    "extra high": "xhigh",
    "xhigh": "xhigh",
    "max": "max",
    "ultracode": "max",
}
# "Manual" goes out as "default": the value Claude Desktop itself passes. claude.exe 2.1.341 takes both spellings.
_PERMISSION_TO_CLI = {
    "auto": "auto",
    "manual": "default",
    "default": "default",
    "ask": "default",
    "ask permissions": "default",
    "plan": "plan",
    "plan mode": "plan",
    "acceptedits": "acceptEdits",
    "accept": "acceptEdits",
    "accept_edits": "acceptEdits",
}
_NEW_PERMISSION_TO_CLI = {
    "auto": "auto",
    "manual": "default",
    "default": "default",
    "ask": "default",
    "ask permissions": "default",
    "plan": "plan",
    "plan mode": "plan",
}
_INTERACTIVE_ONLY_COMMANDS = {"/login", "/logout", "/vim", "/terminal-setup", "/theme", "/config", "/doctor", "/bug"}

NATIVE_MODES = [
    {"name": "Auto Recommended Claude handles permission decisions", "type": "MenuItemControl"},
    {"name": "Plan Claude plans before making changes", "type": "MenuItemControl"},
    {"name": "Accept edits Auto-accept file edits", "type": "MenuItemControl"},
    {"name": "Manual Ask before every action", "type": "MenuItemControl"},
]
_MODE_WORD_MAP = {
    "auto": ("auto", "Auto"),
    "plan": ("plan", "Plan"),
    "accept": ("acceptEdits", "Accept edits"),
    "acceptedits": ("acceptEdits", "Accept edits"),
    "manual": ("default", "Manual"),
    "ask": ("default", "Manual"),
    "default": ("default", "Manual"),
}
_EFFORT_STEPS = [
    (0, "low", "Low"),
    (1, "medium", "Medium"),
    (2, "high", "High"),
    (3, "xhigh", "Extra high"),
    (4, "max", "Max"),
]
_UUID_RE = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
_CLI_ID_ARG_RE = re.compile(r"--(?:resume|session-id)(?:=|\s+)(" + _UUID_RE + r")")
OCCUPANCY_UNKNOWN = "?"
# reason -> (the usual wording, the wording for a phone's send while the PC is locked)
_REFUSALS = {
    "terminal_only": ("{cmd} 只能在电脑的 Claude 命令行窗口里用，这里发不了",
                      "{cmd} 只能在电脑的 Claude 命令行窗口里用，这里发不了"),
    "no_record": ("电脑上找不到这段 Claude 对话的记录，这条消息没发出去",
                  "电脑锁屏了，又找不到这段 Claude 对话在电脑上的记录，这条消息没发出去。解锁电脑后再发。"),
    "busy": ("Claude 还在处理上一条消息，这条没发出去。等它答完再发。",
             "Claude 还在处理上一条消息，这条没发出去。等它答完再发。"),
    "no_folder": ("这段 Claude 对话的工作文件夹已经不在了，这条消息没发出去",
                  "电脑锁屏了，这段 Claude 对话的工作文件夹又已经不在了，这条消息没发出去。解锁电脑后再发。"),
    "no_cli": ("电脑上没找到 Claude 的命令行程序，这条消息没发出去",
               "电脑锁屏了，电脑上又没找到 Claude 的命令行程序，这条消息没发出去。解锁电脑后再发。"),
    "not_logged_in": ("电脑上的 Claude 命令行还没登录，这条消息没发出去。在电脑上运行一次 claude auth login 就能用。",
                      "电脑锁屏了，电脑上的 Claude 命令行又还没登录，这条消息没发出去。解锁电脑后再发；在电脑上运行一次 claude auth login，以后锁屏时也能发。"),
    "open_in_window": ("另一个 Claude 进程正在使用这段对话。草稿已保留，请等它释放后再发送。",
                       "电脑锁屏了，另一个 Claude 进程仍在使用这段对话。草稿已保留，释放后再发送。"),
    "previous_worker": ("之前启动的 Claude 后台进程还在使用这段对话。草稿已保留，释放后再发送。",) * 2,
    "detached_worker": ("旧 Claude 后台进程已与启动它的服务断开，仍占用此对话。草稿已保留，请先检查占用。",) * 2,
    "desktop_session": ("Claude 客户端仍在使用此对话。请先在客户端结束这段会话，再回来发送。",) * 2,
    "unknown_window": ("现在查不到这段对话有没有开在电脑的 Claude 窗口里，为了不让两边同时写同一段对话，这条消息没发出去。过一会儿再试。",
                       "电脑锁屏了，又查不到这段对话有没有开在电脑的 Claude 窗口里，这条消息没发出去。解锁电脑后再发，或者现在新建一段对话。"),
}


def _refusal(reason: str, locked: bool = False, tid: str = "", **fields) -> chats.InputNotSubmitted:
    _note(f"Claude 消息没发出去：{reason}{'（锁屏）' if locked else ''}{(' ' + tid[:14]) if tid else ''}")
    return chats.InputNotSubmitted(_REFUSALS[reason][1 if locked else 0].format(**fields))

_LOCK = threading.RLock()
_AUTH_CACHE: tuple[float, str, tuple[bool, int], bool] | None = None
_OCCUPANCY_CACHE: tuple[float, set[str], set[str], bool] | None = None
_OCCUPANCY_KIND: dict[str, str] = {}
_LOG = None
_ACTIVE_PIDS: set[int] = set()
_ACTIVE_CLIS: set[str] = set()
_ACTIVE_PROCS: dict[str, subprocess.Popen] = {}


KEEP_MAX = 3
KEEP_STALE_SECONDS = 1200
KEEP_SWEEP_SECONDS = 30
KEEP_CLOSE_WAIT = 10
_KEEP = [True]
_KEEPERS: dict[str, dict] = {}
_sweeper = None
_DRAINING = threading.Event()


def begin_shutdown():
    """Stop taking new turns. Leave queued drafts on disk for drop_stale_next_turns."""
    with _LOCK:
        _DRAINING.set()


def finish_shutdown():
    """Drain owned streams without detaching the controller's live turns or replaying queued text."""
    while True:
        with _LOCK:
            live = {key: proc for key, proc in _ACTIVE_PROCS.items() if proc.poll() is None}
            if not live:
                return
            idle = [(key, entry) for key, entry in _KEEPERS.items()
                    if key in live and not entry["busy"]]
        for key, entry in idle:
            if not open_subagents(entry.get("tpath")):
                _close_keeper(key, entry, idle_only=True)
        time.sleep(1 if idle else .25)


def keep_enabled() -> bool:
    with _LOCK:
        return _KEEP[0]


def set_keep_enabled(value: bool):
    with _LOCK:
        _KEEP[0] = value


@lru_cache(maxsize=2048)
def _workflow_done(path, stamp, meta_stamp):
    """A workflow may end with a tool result, without an assistant end_turn."""
    try:
        if meta_stamp:
            meta = json.loads(path.with_suffix(".meta.json").read_bytes())
            if isinstance(meta,dict) and meta.get("finished") is True:
                return True
        lines,_ = chats.read_tail(path,32 << 10)
        last = json.loads(lines[-1]) if lines else None
        if not isinstance(last,dict):
            return False
        if last.get("toolEndsTurn") is True:
            return True
        return (last.get("type")=="assistant" and isinstance(last.get("message"),dict)
                and last["message"].get("stop_reason") in ("end_turn","stop_sequence"))
    except (OSError,ValueError):
        return False


def open_subagents(tpath) -> int:
    if not tpath:
        return 0
    directory = Path(tpath).with_suffix("") / "subagents"
    if not directory.is_dir():
        return 0
    cutoff = time.time() - KEEP_STALE_SECONDS
    count = 0
    if (directory / "workflows").is_dir():
        from agents.claude import _child_stamps
        try:
            stamps = {name:(size,mtime) for name,size,mtime in _child_stamps(directory)}
        except OSError:
            stamps = {}
        for name,stamp in stamps.items():
            if (name.startswith("workflows/") and name.endswith(".jsonl")
                    and stamp[1] > cutoff * 1e9
                    and not _workflow_done(directory / name, stamp, stamps.get(name[:-6]+".meta.json"))):
                count += 1
    for log in directory.glob("agent-*.jsonl"):
        try:
            if log.stat().st_mtime < cutoff:
                continue
        except OSError:
            continue
        try:
            meta = json.loads(log.with_suffix(".meta.json").read_bytes())
        except (OSError, ValueError):
            meta = {}
        if not isinstance(meta, dict) or meta.get("finished") is not True:
            count += 1
    return count


def _close_keeper(key, expected=None, idle_only=False):
    with _LOCK:
        entry = _KEEPERS.get(key)
        if not entry or (expected is not None and entry is not expected):
            return
        if idle_only and (entry["busy"] or (key in _NEXT_TURN_CTX and not _DRAINING.is_set())):
            return
        proc = _KEEPERS.pop(key)["proc"]
    try:
        proc.stdin.close()
    except Exception:
        pass

    def reap():
        try:
            proc.wait(timeout=KEEP_CLOSE_WAIT)
        except subprocess.TimeoutExpired:
            proc.terminate()
            try:
                proc.wait(timeout=1.5)
            except subprocess.TimeoutExpired:
                proc.kill()
    threading.Thread(target=reap, daemon=True).start()


def _enforce_limit(keep):
    while True:
        with _LOCK:
            live = [(key, entry) for key, entry in _KEEPERS.items() if entry["proc"].poll() is None]
            if len(live) <= KEEP_MAX:
                return
            candidates = [(k,e) for k,e in live if k != keep and not e["busy"] and k not in _NEXT_TURN_CTX]
            if not candidates:
                return
            key, victim = min(candidates, key=lambda pair: pair[1]["used"])
        _close_keeper(key, victim, idle_only=True)


def _turn_ended(key, proc):
    with _LOCK:
        entry = _KEEPERS.get(key)
        if not entry or entry["proc"] is not proc:
            return
        entry["turn_result"].set()
        entry.update(busy=False, used=time.monotonic(), idle_sweeps=0)
        path = entry["tpath"]
    if open_subagents(path):
        _enforce_limit(key)
    else:
        _close_keeper(key, entry, idle_only=True)
    _flush_next_turn(key)


def _keeper_sweep():
    global _sweeper
    while True:
        time.sleep(KEEP_SWEEP_SECONDS)
        with _LOCK:
            if not _KEEPERS:
                _sweeper = None
                return
            candidates = []
            for key, entry in list(_KEEPERS.items()):
                if entry["proc"].poll() is not None:
                    del _KEEPERS[key]
                elif not entry["busy"]:
                    candidates.append((key, entry, entry["used"], entry["tpath"]))
        for key, entry, used, path in candidates:
            count = open_subagents(path)
            with _LOCK:
                if _KEEPERS.get(key) is not entry or entry["busy"] or entry["used"] != used:
                    continue
                entry["idle_sweeps"] = 0 if count else entry["idle_sweeps"] + 1
                expired = entry["idle_sweeps"] >= 2
            if expired:
                _close_keeper(key, entry, idle_only=True)


def _register_keeper(key, entry):
    global _sweeper
    with _LOCK:
        _KEEPERS[key] = entry
        if _sweeper is None:
            _sweeper = threading.Thread(target=_keeper_sweep, daemon=True)
            _sweeper.start()


def send_to_keeper(cli_id, user_msg, *, expected_flags=None):
    key = cli_id.lower()
    stale_proc = None
    with _LOCK:
        if _DRAINING.is_set():
            raise chats.InputNotSubmitted("遥应正在重启，草稿已保留。请在重连后发送。")
        entry = _KEEPERS.get(key)
        if not entry:
            return None
        proc = entry["proc"]
        if proc.poll() is not None:
            del _KEEPERS[key]
            return None
        if entry["busy"]:
            return None
        if expected_flags is not None and entry.get("flags") != expected_flags:
            del _KEEPERS[key]
            if _ACTIVE_PROCS.get(key) is proc:
                _ACTIVE_PROCS.pop(key, None)
                _ACTIVE_CLIS.discard(key)
                _ACTIVE_PIDS.discard(proc.pid)
            stale_proc = proc
        else:
            result = threading.Event()
            entry.update(turn_result=result, busy=True, used=time.monotonic(), idle_sweeps=0)
            receipt = proc, entry["errors"], entry["exited"], result
    if stale_proc is not None:
        try:
            stale_proc.stdin.close()
        except Exception:
            pass
        try:
            stale_proc.wait(timeout=KEEP_CLOSE_WAIT)
        except subprocess.TimeoutExpired:
            stale_proc.terminate()
            try:
                stale_proc.wait(timeout=1.5)
            except subprocess.TimeoutExpired:
                stale_proc.kill()
        return None
    try:
        proc.stdin.write(json.dumps(user_msg, ensure_ascii=False) + "\n")
        proc.stdin.flush()
    except Exception:
        _close_keeper(key, entry)
        return None
    return receipt


def keeper_fields(tid, *, fresh=False):
    try:
        item = chats.find("claude", tid)
    except chats.ChatError:
        return {"background_tasks": 0, "keeper": False}
    key = str(item.get("cli") or (tid[6:] if tid.startswith("local_") else "")).strip().lower()
    with _LOCK:
        entry = _KEEPERS.get(key)
        alive = bool(entry and entry["proc"].poll() is None)
    fields = {"background_tasks": open_subagents(chats.conv_path({"app": "claude", **item})), "keeper": alive}
    if item.get("headless") is True and key and not alive:
        conflict = occupancy_problem(tid, key, fresh=fresh)
        if conflict:
            fields["session_conflict"] = conflict
    return fields



def reset_caches() -> None:
    global _AUTH_CACHE, _OCCUPANCY_CACHE
    with _LOCK:
        _AUTH_CACHE = None
        _OCCUPANCY_CACHE = None
        _OCCUPANCY_KIND.clear()


def _version_key(exe: Path) -> tuple:
    """Sort key preferring higher semantic version folders, then newer mtime."""
    parts: list[int] = []
    for seg in exe.parts:
        if re.fullmatch(r"\d+(?:\.\d+)+", seg):
            parts = [int(x) for x in seg.split(".")]
    try:
        mtime = exe.stat().st_mtime_ns
    except OSError:
        mtime = 0
    return (tuple(parts), mtime)


def find_claude_exe() -> Path | None:
    """Locate the newest embedded Claude Code `claude.exe` shipped by Claude Desktop."""
    roots: list[Path] = []
    d = chats.APPDATA / "Claude" / "claude-code"
    if d.is_dir():
        roots.append(d)
    packages = chats.LOCALAPPDATA / "Packages"
    if packages.is_dir():
        for pkg in packages.glob("Claude_*"):
            cand = pkg / "LocalCache" / "Roaming" / "Claude" / "claude-code"
            if cand.is_dir():
                roots.append(cand)
    found: list[Path] = []
    seen: set[str] = set()
    for root in roots:
        try:
            for exe in root.rglob("claude.exe"):
                key = str(exe.resolve()).casefold()
                if key not in seen and exe.is_file():
                    seen.add(key)
                    found.append(exe)
        except OSError:
            continue
    if not found:
        return None
    found.sort(key=_version_key, reverse=True)
    return found[0]


def _credentials_stamp() -> tuple[bool, int]:
    cfg_dir = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    cred = cfg_dir / ".credentials.json"
    try:
        st = cred.stat()
        return (True, st.st_mtime_ns)
    except OSError:
        return (False, 0)


def is_logged_in(*, force: bool = False) -> bool:
    """Return True when `claude.exe auth status` reports `loggedIn: true`."""
    global _AUTH_CACHE
    exe = find_claude_exe()
    if exe is None:
        return False
    exe_str = str(exe)
    stamp = _credentials_stamp()
    now = time.monotonic()
    with _LOCK:
        if (
            not force
            and _AUTH_CACHE is not None
            and _AUTH_CACHE[1] == exe_str
            and _AUTH_CACHE[2] == stamp
            and now - _AUTH_CACHE[0] < AUTH_CACHE_TTL
        ):
            return _AUTH_CACHE[3]
    logged = False
    try:
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        proc = subprocess.run(
            [exe_str, "auth", "status"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5.0,
            creationflags=flags,
        )
        raw = (proc.stdout or "").strip()
        if raw.startswith("{"):
            parsed = json.loads(raw)
            logged = bool(isinstance(parsed, dict) and parsed.get("loggedIn") is True)
    except Exception:
        logged = False
    with _LOCK:
        _AUTH_CACHE = (time.monotonic(), exe_str, stamp, logged)
    return logged


def can_run_headless() -> bool:
    """Whether Teleply can spawn headless Claude Code directly without touching the GUI."""
    return is_logged_in()


def desktop_locked() -> bool:
    """True when nobody can use the Claude window now: the PC is locked, or its input desktop cannot be read."""
    return not chats.winctl.input_desktop_ready()


def set_log(write) -> None:
    """The service log's write function (agents/claude.py on_server_init passes it); None turns notes off."""
    global _LOG
    _LOG = write


def _note(text: str) -> None:
    write = _LOG
    if write is None:
        return
    try:
        write(text)
    except Exception:
        pass


def _effort_cli(raw) -> str | None:
    """claude.exe's --effort value for a label or id from Teleply or from Claude Desktop's record; None = no flag."""
    key = str(raw or "").strip().lower()
    if not key:
        return None
    hit = _EFFORT_TO_CLI.get(key)
    if hit is None:
        _note(f"Claude 后台路线：不认识的推理强度「{raw}」，这次没带 --effort")
    return hit


def _claude_config_dir() -> Path:
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")


def _registry_rows() -> tuple[list[tuple[int, str, str]], bool]:
    """Claude Code's own list of live session processes: <config dir>/sessions/<pid>.json.

    Returns ([(pid, cli session id, desktop session id)], readable); ids are lowercase, "" when absent.
    A missing folder counts as not readable (an older Claude Code keeps no such list)."""
    try:
        files = [p for p in (_claude_config_dir() / "sessions").iterdir() if p.suffix == ".json"]
    except OSError:
        return [], False
    rows: list[tuple[int, str, str]] = []
    for path in files:
        try:
            data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
            pid = int(data.get("pid") or 0)
        except (OSError, ValueError, TypeError, AttributeError):
            continue
        cli = str(data.get("sessionId") or "").strip().lower()
        host = str(data.get("hostSessionId") or "").strip().lower()
        if pid > 0 and (cli or host):
            rows.append((pid, cli, host))
    return rows, True


def _scan_claude_processes() -> tuple[list[tuple[int, int, str]], bool]:
    """Every live claude.exe as (pid, parent pid, command line), and whether the scan worked."""
    try:
        import pythoncom
        import win32com.client

        pythoncom.CoInitialize()
        try:
            out: list[tuple[int, int, str]] = []
            wmi = win32com.client.GetObject("winmgmts:")
            rows = wmi.ExecQuery(
                "SELECT ProcessId, ParentProcessId, CommandLine FROM Win32_Process WHERE Name = 'claude.exe'"
            )
            for row in rows:
                try:
                    out.append((int(row.ProcessId or 0), int(row.ParentProcessId or 0),
                                str(getattr(row, "CommandLine", "") or "")))
                except (TypeError, ValueError):
                    continue
            # Drop the COM objects before CoUninitialize, or pywin32 logs "Win32 exception occurred releasing IUnknown".
            row = None
            rows = None
            wmi = None
            return out, True
        finally:
            pythoncom.CoUninitialize()
    except Exception:
        return [], False


def _parent_gone(pid):
    """Only a confirmed missing Windows parent is reported as detached; access denied is unknown."""
    if os.name != "nt" or not pid:
        return False
    try:
        import win32api
        import win32event
        handle = win32api.OpenProcess(0x00100000, False, pid)
        try:
            return win32event.WaitForSingleObject(handle, 0) == win32event.WAIT_OBJECT_0
        finally:
            handle.Close()
    except Exception as exc:
        return getattr(exc, "winerror", None) == 87


def _cli_targets(command):
    # A fork reads its parent's history but writes only the new session, including while kept alive.
    matches = list(_CLI_ID_ARG_RE.finditer(command))
    if "--fork-session" in command.split():
        matches = [m for m in matches if m[0].startswith("--session-id")]
    return {m[1].lower() for m in matches}


def _owner_kind(command, parent, host):
    if host:
        return "desktop_session"
    if all(flag in command for flag in ("--input-format stream-json", "--output-format stream-json",
                                         "--permission-prompts host", "--verbose")):
        return "detached_worker" if _parent_gone(parent) else "previous_worker"
    return "open_in_window"


def _fresh_occupancy():
    global _OCCUPANCY_CACHE
    with _LOCK:
        _OCCUPANCY_CACHE = None
        _OCCUPANCY_KIND.clear()


def occupancy_problem(tid, cli_id, *, fresh=False):
    if fresh:
        _fresh_occupancy()
    occupied = desktop_occupied_cli_ids()
    keys = (str(cli_id).lower(), str(tid).lower())
    if not any(key and key in occupied for key in keys):
        return None
    with _LOCK:
        code = next((_OCCUPANCY_KIND[key] for key in keys if key in _OCCUPANCY_KIND), "open_in_window")
    return {"code":code, "text":_REFUSALS[code][0]}


def desktop_occupancy(*, force: bool = False) -> tuple[set[str], set[str], bool]:
    """Conversations held by a claude.exe that Teleply did not start.

    Returns (cli session ids, desktop session ids, known). known is False when neither source could be read,
    or when a live session process cannot be tied to a conversation: the caller must then not assume "free"."""
    global _OCCUPANCY_CACHE
    now = time.monotonic()
    with _LOCK:
        hit = _OCCUPANCY_CACHE
        if not force and hit is not None and now - hit[0] < OCCUPANCY_CACHE_TTL:
            return set(hit[1]), set(hit[2]), hit[3]
        own_pids = set(_ACTIVE_PIDS)
    me = os.getpid()
    procs, scan_ok = _scan_claude_processes()
    registry, registry_ok = _registry_rows()
    known = scan_ok or registry_ok
    foreign = {pid: cmd for pid, ppid, cmd in procs if pid not in own_pids and ppid != me}
    cli_ids: set[str] = set()
    host_ids: set[str] = set()
    registered: set[int] = set()
    parents = {pid:ppid for pid,ppid,_ in procs}
    kinds = {}
    for pid, cli, host in registry:
        if pid in own_pids or (scan_ok and pid not in foreign):
            continue  # ours, or no longer running
        registered.add(pid)
        reason = _owner_kind(foreign.get(pid,""), parents.get(pid), host)
        for key in (cli, host):
            if key:
                kinds[key] = reason
        if cli:
            cli_ids.add(cli)
        if host:
            host_ids.add(host)
    for pid, cmd in foreign.items():
        found = _cli_targets(cmd)
        for key in found:
            if key not in kinds:
                kinds[key] = _owner_kind(cmd, parents.get(pid), "")
        cli_ids.update(found)
        if not found and pid not in registered and "--input-format" in cmd and "stream-json" in cmd:
            known = False  # a session process nobody can name: do not guess
    with _LOCK:
        _OCCUPANCY_KIND.clear()
        _OCCUPANCY_KIND.update(kinds)
        _OCCUPANCY_CACHE = (time.monotonic(), set(cli_ids), set(host_ids), known)
    return cli_ids, host_ids, known


def desktop_occupied_cli_ids(*, force: bool = False) -> set[str]:
    """What send_existing_headless treats as open elsewhere: cli session ids, desktop session ids, and
    OCCUPANCY_UNKNOWN when it cannot be told."""
    cli_ids, host_ids, known = desktop_occupancy(force=force)
    out = cli_ids | host_ids
    if not known:
        out.add(OCCUPANCY_UNKNOWN)
    return out


NEXT_TURN_MAX = 10
_NEXT_TURN_CTX: dict[str, tuple[Any, dict]] = {}


def _queue_path(key):
    import app_paths
    if not re.fullmatch(r"[a-z0-9_-]{1,128}", key):
        raise chats.InputNotSubmitted("后台会话编号无效")
    return Path(app_paths.DATA) / "claude-queues" / f"next-{key}.json"


def _save_queue(path, data):
    if not data["items"]:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf8")
    os.replace(tmp, path)


def enqueue_next_turn(server, item, cli_id, tid, text, images, request_id, draft_id=""):
    key = cli_id.strip().lower()
    path = _queue_path(key)
    with _LOCK:
        if _DRAINING.is_set():
            raise chats.InputNotSubmitted("遥应正在重启，消息没有排队。请在重连后发送。")
        data = json.loads(path.read_bytes()) if path.exists() else dict(cli_id=key, tid=tid, items=[])
        items = data["items"]
        if not any(row["request_id"] == request_id for row in items):
            if len(items) >= NEXT_TURN_MAX:
                raise chats.InputNotSubmitted("后台会话已排了 10 条，请等这一轮结束")
            items.append(dict(request_id=request_id, draft_id=draft_id, text=text, images=images, at=time.time()))
            _save_queue(path, data)
        _NEXT_TURN_CTX[key] = server, item
        return len(items)


def queue_delivery(server, item, tid, text, images, body, details):
    rid = body["request_id"]
    with _LOCK:
        previous = server.codex._begin(rid, tid, body)
        if previous:
            return previous
        try:
            enqueue_next_turn(server, item, item["cli"], tid, text, images, rid, body.get("draft_id", ""))
        except chats.SendNotSubmitted as exc:
            codex_control.reject_delivery(server.codex, rid, exc)
            raise
        result = {**details, "queued": True, "delivery_state": "queued"}
        server.codex._finish(rid, result)
    is_alive(item["cli"])
    return result


def cancel_next_turn(cli_id, request_id):
    key = cli_id.strip().lower()
    path = _queue_path(key)
    with _LOCK:
        if not path.exists():
            return False
        data = json.loads(path.read_bytes())
        items = [row for row in data["items"] if row["request_id"] != request_id]
        if len(items) == len(data["items"]):
            return False
        _save_queue(path, {**data, "items": items})
        if not items:
            _NEXT_TURN_CTX.pop(key, None)
        return True


def _flush_next_turn(key):
    from types import SimpleNamespace
    with _LOCK:
        if _DRAINING.is_set() or key not in _NEXT_TURN_CTX:
            return
        proc = _ACTIVE_PROCS.get(key)
        if proc is not None and proc.poll() is None and _KEEPERS.get(key, {}).get("busy", True):
            return
        path = _queue_path(key)
        if not path.is_file():
            return
        server, item = _NEXT_TURN_CTX.pop(key)
        data = json.loads(path.read_bytes())
        path.unlink()

    def dispatch():
        rows = data["items"]
        images = [img for row in rows for img in row["images"]]
        text = "\n\n".join(row["text"] for row in rows)
        try:
            result = send_existing_headless(SimpleNamespace(server=server, queued_dispatch=True), item,
                                            data["tid"], text, images[:5],
                                            {"request_id": rows[0]["request_id"], "silent": True},
                                            allow_window_fallback=False)
            used = 0
            for row in rows:
                used += len(row["images"])
                from agents.base import send_details
                receipt = {**result, **send_details(row, "queued", "backend_session")}
                if used > 5 and row["images"]:
                    receipt["last_error_text"] = "只带了前 5 张图片"
                server.codex._finish(row["request_id"], receipt)
        except chats.SendNotSubmitted as exc:
            for row in rows:
                codex_control.reject_delivery(server.codex, row["request_id"], exc)
    threading.Thread(target=dispatch, name="claude-next-" + key[:8], daemon=True).start()


def drop_stale_next_turns(server):
    count = 0
    directory = _queue_path("index").parent
    with _LOCK:
        for path in directory.glob("next-*.json"):
            data = json.loads(path.read_bytes())
            for row in data["items"]:
                server.codex._finish(row["request_id"], dict(ok=False, state="rejected", delivery_state="rejected",
                    request_id=row["request_id"], last_error_code="serve_restarted",
                    last_error_text="遥应重启了，这条没有发出，请重发", retryable=True))
                count += 1
            path.unlink()
    return count


def is_alive(cli_id: str) -> bool:
    key = str(cli_id or "").strip().lower()
    with _LOCK:
        proc = _ACTIVE_PROCS.get(key)
        if proc is not None and proc.poll() is None:
            return True
        _ACTIVE_CLIS.discard(key)
        if proc is not None:
            _ACTIVE_PROCS.pop(key, None)
            _ACTIVE_PIDS.discard(proc.pid)
    _flush_next_turn(key)
    return False


def is_busy_headless(cli_id: str) -> bool:
    if not is_alive(cli_id):
        return False
    with _LOCK:
        return _KEEPERS.get(cli_id.strip().lower(), {}).get("busy", True)



def _turn_owner(key):
    proc = _ACTIVE_PROCS.get(key)
    keeper = _KEEPERS.get(key)
    if not proc or (keeper and not keeper.get("busy", True)):
        return None
    return (id(proc), id(keeper.get("turn_result")) if keeper else 0)


def turn_owner(cli_id):
    with _LOCK:
        return _turn_owner(cli_id.strip().lower())


def stop_headless(cli_id: str, *, expected=None) -> bool:
    """Terminate an active headless `claude.exe` subprocess for `cli_id` without touching any window."""
    key = str(cli_id or "").strip().lower()
    if not key:
        return False
    with _LOCK:
        if expected is not None and _turn_owner(key) != expected:
            raise chats.ChatError("该轮已结束或已切换，没有停止其他任务。")
        proc = _ACTIVE_PROCS.get(key)
        _KEEPERS.pop(key, None)
    if proc is None or proc.poll() is not None:
        return False
    try:
        proc.terminate()
        try:
            proc.wait(timeout=1.5)
        except subprocess.TimeoutExpired:
            proc.kill()
        return True
    except Exception:
        return False


def default_new_models() -> list[dict]:
    """Standard Claude Code models and effort steps for headless creation when desktop UIA catalogs are empty."""
    efforts = [
        {"id": 0, "label": "Low"},
        {"id": 1, "label": "Medium"},
        {"id": 2, "label": "High"},
        {"id": 3, "label": "Extra high"},
        {"id": 4, "label": "Max"},
    ]
    return [
        {"id": "Opus 5.5", "label": "Opus 5.5", "model_id": "claude-opus-5-5", "efforts": efforts, "default_effort": None},
        {"id": "Sonnet 5.5", "label": "Sonnet 5.5", "model_id": "claude-sonnet-5-5", "efforts": efforts[:3], "default_effort": None},
        {"id": "Haiku 4.5", "label": "Haiku 4.5", "model_id": "claude-haiku-4-5", "efforts": [], "default_effort": None},
    ]


def _native_settings_path() -> Path:
    import app_paths
    return Path(app_paths.DATA) / "claude-native-settings.json"


def _load_all_overrides() -> dict[str, dict]:
    p = _native_settings_path()
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
        return raw if isinstance(raw, dict) else {}
    except (OSError, ValueError):
        return {}


def _save_all_overrides(data: dict[str, dict]) -> None:
    p = _native_settings_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    # Keep newest 400 session overrides
    if len(data) > 400:
        keys = sorted(data.keys(), key=lambda k: int((data[k] or {}).get("updated_at") or 0))
        for k in keys[:-400]:
            data.pop(k, None)
    tmp = p.with_suffix(f".json.{uuid.uuid4().hex[:8]}.tmp")
    try:
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(tmp, p)
    except OSError:
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass


def get_session_overrides(tid: str) -> dict[str, Any]:
    if not tid:
        return {}
    with _LOCK:
        row = _load_all_overrides().get(tid)
        return dict(row) if isinstance(row, dict) else {}


def _remember_session_overrides(
    tid: str,
    *,
    model_id: str | None = None,
    effort_cli: str | None = None,
    perm_cli: str | None = None,
) -> None:
    if not tid or not (model_id or effort_cli or perm_cli):
        return
    with _LOCK:
        all_ov = _load_all_overrides()
        entry: dict[str, Any] = dict(all_ov.get(tid) or {})
        entry["updated_at"] = int(time.time() * 1000)
        if model_id:
            entry["model"] = model_id
        if effort_cli:
            entry["effort"] = effort_cli
        if perm_cli:
            mk, ml = _MODE_WORD_MAP.get(perm_cli.lower(), (perm_cli, perm_cli.title()))
            entry["mode"] = mk
            entry["mode_label"] = ml
        all_ov[tid] = entry
        _save_all_overrides(all_ov)


def _drop_session_overrides(tid: str) -> None:
    if not tid:
        return
    with _LOCK:
        all_ov = _load_all_overrides()
        if tid in all_ov:
            all_ov.pop(tid, None)
            _save_all_overrides(all_ov)


def _merged_model_definitions(fallback_catalogs: dict | None = None) -> list[dict]:
    models = [dict(m) for m in default_new_models()]
    seen_labels = {m["label"].lower() for m in models}
    seen_ids = {m["model_id"].lower() for m in models}
    if isinstance(fallback_catalogs, dict):
        for entry in reversed(list(fallback_catalogs.values())):
            if not isinstance(entry, dict) or not isinstance(entry.get("model"), list):
                continue
            for m in entry["model"]:
                if not isinstance(m, dict) or not m.get("name"):
                    continue
                label = claude_control.model_label(str(m["name"]))
                slug = re.sub(r"[^a-z0-9]+", "-", label.lower()).strip("-")
                mid = f"claude-{slug}" if slug else ""
                if label.lower() in seen_labels or (mid and mid.lower() in seen_ids):
                    continue
                seen_labels.add(label.lower())
                if mid:
                    seen_ids.add(mid.lower())
                effs = default_new_models()[0]["efforts"][:3] if "haiku" not in label.lower() else []
                models.append({"id": label, "label": label, "model_id": mid, "efforts": effs, "default_effort": None})
    return models


def _match_model_def(models: list[dict], model_id_or_label: str | None) -> dict:
    raw = str(model_id_or_label or "").strip().lower()
    if raw:
        for m in models:
            if m["model_id"].lower() == raw or m["label"].lower() == raw:
                return m
        for m in models:
            slug = re.sub(r"[^a-z0-9]+", "-", m["label"].lower()).strip("-")
            if slug and slug in raw:
                return m
    return models[0]


def _effort_step_for(model_def: dict, effort_val: Any) -> tuple[int | None, str, str]:
    efforts = model_def.get("efforts") or []
    if not efforts:
        return None, "", ""
    max_step = len(efforts) - 1
    if isinstance(effort_val, (int, float)) and not isinstance(effort_val, bool):
        idx = max(0, min(max_step, int(effort_val)))
        _, key, label = _EFFORT_STEPS[idx]
        return idx, key, label
    raw = str(effort_val or "").strip().lower()
    for idx, key, label in _EFFORT_STEPS[:len(efforts)]:
        if raw in (key, label.lower(), str(idx)):
            return idx, key, label
    if raw in ("extra", "xhigh", "extra high") and max_step >= 3:
        return 3, "xhigh", "Extra high"
    if raw in ("ultracode", "max") and max_step >= 4:
        return 4, "max", "Max"
    # Default step: High (2) when available
    default_idx = min(2, max_step)
    _, key, label = _EFFORT_STEPS[default_idx]
    return default_idx, key, label


def effective_native_state(tid: str, recorded: dict | None, fallback_catalogs: dict | None = None) -> dict[str, Any]:
    rec = dict(recorded or {})
    ov = get_session_overrides(tid)
    models = _merged_model_definitions(fallback_catalogs)
    chosen_model_raw = ov.get("model") or rec.get("model") or "claude-opus-5-5"
    mdef = _match_model_def(models, chosen_model_raw)

    raw_effort = ov.get("effort") if "effort" in ov else rec.get("effort")
    step, eff_key, eff_label = _effort_step_for(mdef, raw_effort)

    raw_mode = str(ov.get("mode") or rec.get("mode") or "default").strip()
    mode_first = raw_mode.split()[0].lower() if raw_mode else "default"
    mode_key, mode_label = _MODE_WORD_MAP.get(mode_first, ("default", "Manual"))

    settings_out = {
        **rec,
        "model": mdef["model_id"],
        **({"effort": eff_key} if eff_key else {}),
        "mode": mode_key,
    }
    return {
        "settings": settings_out,
        "model_id": mdef["model_id"],
        "model_label": mdef["label"],
        "effort_step": step,
        "effort_key": eff_key,
        "effort_label": eff_label,
        "mode": mode_key,
        "mode_label": mode_label,
        "fast": bool(ov.get("fast", False)),
        "has_override": bool(ov),
    }


def build_native_catalog(tid: str, recorded: dict | None, fallback_catalogs: dict | None = None) -> dict[str, Any]:
    models = _merged_model_definitions(fallback_catalogs)
    eff = effective_native_state(tid, recorded, fallback_catalogs)
    mdef = _match_model_def(models, eff["model_id"])
    model_rows = [
        {"name": m["label"], "type": "MenuItemControl", "selected": m["model_id"] == mdef["model_id"]}
        for m in models
    ]
    efforts_list = mdef.get("efforts") or []
    effort_rows: list[dict] = []
    if efforts_list:
        labels_map = {str(i): _EFFORT_STEPS[i][2] for i in range(len(efforts_list))}
        step = eff["effort_step"] if eff["effort_step"] is not None else min(2, len(efforts_list) - 1)
        effort_rows.append({
            "name": "Effort",
            "type": "SliderControl",
            "selected": False,
            "range": {
                "min": 0,
                "max": len(efforts_list) - 1,
                "step": 1,
                "value": step,
                "label": labels_map.get(str(step), "High"),
                "labels": labels_map,
            },
        })
    return {
        "model_id": mdef["model_id"],
        "model": model_rows,
        "effort": effort_rows,
        **({} if effort_rows else {"effort_reason": "当前模型固定推理强度，无需单独调节。"}),
        "fast": [],
        "updated_at": int(time.time() * 1000),
        "cached": False,
        "native": True,
    }


def build_native_menu(tid: str, recorded: dict | None, kind: str, fallback_catalogs: dict | None = None) -> dict[str, Any]:
    eff = effective_native_state(tid, recorded, fallback_catalogs)
    if kind == "mode":
        items = []
        for m in NATIVE_MODES:
            w = m["name"].split()[0].lower()
            mk, _ = _MODE_WORD_MAP.get(w, ("auto", "Auto"))
            items.append({**m, "selected": mk == eff["mode"], "token": f"native:mode:{w}"})
        return {"items": items, "notice": "本机原生模式切换：选好后下条消息直接在后台按所选模式执行，不唤起 Claude 桌面窗口。"}
    cat = build_native_catalog(tid, recorded, fallback_catalogs)
    if kind == "model":
        return {
            "items": [{**m, "token": f"native:model:{m['name']}"} for m in cat["model"]],
            "notice": "本机原生模型切换：选好后下条消息直接在后台使用新模型，无需读取或打开桌面窗口。",
        }
    if kind == "effort":
        return {
            "items": [{**e, "token": "native:effort:slider"} for e in cat["effort"]],
            "notice": "本机原生推理强度设置：选好后下条消息直接在后台生效。",
        }
    return {"items": [], "notice": ""}


def apply_native_setting(
    tid: str,
    recorded: dict | None,
    kind: str,
    name: str = "",
    value: Any = None,
    fallback_catalogs: dict | None = None,
) -> dict[str, Any]:
    if kind not in ("model", "effort", "mode", "fast"):
        raise chats.ChatError("未知设置项")
    models = _merged_model_definitions(fallback_catalogs)
    cur_eff = effective_native_state(tid, recorded, fallback_catalogs)
    with _LOCK:
        all_ov = _load_all_overrides()
        row = dict(all_ov.get(tid) or {})
        row.setdefault("model", cur_eff["model_id"])
        row.setdefault("mode", cur_eff["mode"])
        if cur_eff["effort_key"]:
            row.setdefault("effort", cur_eff["effort_key"])

        if kind == "model":
            picked = _match_model_def(models, name)
            if picked["label"].lower() != claude_control.model_label(name).lower() and picked["model_id"].lower() != str(name).strip().lower():
                raise chats.ChatError(f"未找到模型「{name}」")
            row["model"] = picked["model_id"]
            row["model_label"] = picked["label"]
            step, eff_key, eff_label = _effort_step_for(picked, row.get("effort"))
            if eff_key:
                row["effort"] = eff_key
                row["effort_label"] = eff_label
            else:
                row.pop("effort", None)
                row.pop("effort_label", None)

        elif kind == "effort":
            mdef = _match_model_def(models, row.get("model") or cur_eff["model_id"])
            target_val = value if value is not None else name
            step, eff_key, eff_label = _effort_step_for(mdef, target_val)
            if not eff_key:
                raise chats.ChatError("当前模型不支持调节推理强度")
            row["effort"] = eff_key
            row["effort_label"] = eff_label

        elif kind == "mode":
            raw_target = value if isinstance(value, str) and value.strip() else name
            first = str(raw_target or "").strip().split()[0].lower() if str(raw_target or "").strip() else ""
            if first not in _MODE_WORD_MAP:
                raise chats.ChatError(f"不支持的模式：{raw_target}")
            mk, ml = _MODE_WORD_MAP[first]
            row["mode"] = mk
            row["mode_label"] = ml

        elif kind == "fast":
            row["fast"] = bool(value)

        row["updated_at"] = int(time.time() * 1000)
        all_ov[tid] = row
        _save_all_overrides(all_ov)
    return effective_native_state(tid, recorded, fallback_catalogs)


def projectless_folder() -> str:
    """Allocate a clean local folder for a projectless Claude conversation."""
    day = CLAUDE_PROJECTLESS / time.strftime("%Y-%m-%d")
    for n in range(1, 200):
        path = day / ("new-chat" if n == 1 else f"new-chat-{n}")
        try:
            path.mkdir(parents=True, exist_ok=False)
            return str(path)
        except FileExistsError:
            continue
    raise chats.ChatError("今天的无项目对话文件夹已满，尚未创建对话")


def resolve_cli_settings(
    svc_claude: Any,
    chosen: dict | None,
    permission: str | None,
) -> tuple[str | None, str | None, str | None]:
    """Map Teleply's `(settings, permission)` into `(model_id, effort_level, permission_mode)` for `claude.exe`."""
    model_id: str | None = None
    effort_cli: str | None = None
    perm_cli: str | None = None

    if permission not in (None, ""):
        if not isinstance(permission, str):
            raise chats.InputNotSubmitted("Claude 权限选项无效，尚未发送")
        perm_cli = _NEW_PERMISSION_TO_CLI.get(permission.strip().lower())
        if not perm_cli:
            raise chats.InputNotSubmitted("Claude 权限选项无效，尚未发送")

    if isinstance(chosen, dict):
        raw_model = chosen.get("model")
        raw_effort = chosen.get("effort")
        options_models: list[dict] = []
        if svc_claude is not None and hasattr(svc_claude, "new_options"):
            try:
                options_models = svc_claude.new_options().get("models") or []
            except Exception:
                options_models = []
        matched_model: dict | None = None
        if isinstance(raw_model, str) and raw_model.strip():
            want = raw_model.strip()
            matched_model = next((m for m in options_models if m.get("id") == want or m.get("model_id") == want), None)
            if matched_model and isinstance(matched_model.get("model_id"), str) and matched_model["model_id"]:
                model_id = matched_model["model_id"]
            elif want.startswith("claude-"):
                model_id = want
            elif svc_claude is not None and hasattr(svc_claude, "_model_id"):
                model_id = svc_claude._model_id(want)
            else:
                slug = re.sub(r"[^a-z0-9]+", "-", claude_control.model_label(want).lower()).strip("-")
                model_id = f"claude-{slug}" if slug else None
        if raw_effort not in (None, ""):
            label = ""
            if matched_model:
                hit = next((e for e in (matched_model.get("efforts") or []) if e.get("id") == raw_effort), None)
                if hit and isinstance(hit.get("label"), str):
                    label = hit["label"]
            if not label:
                if isinstance(raw_effort, int) and not isinstance(raw_effort, bool) and 0 <= raw_effort < len(claude_control.EFFORT_LABELS):
                    label = claude_control.EFFORT_LABELS[raw_effort]
                else:
                    label = str(raw_effort)
            effort_cli = _effort_cli(label)
    return model_id, effort_cli, perm_cli


def _encode_image_block(image_meta: dict) -> dict:
    """Convert a Teleply uploaded image metadata dict into a stream-json base64 image block."""
    path = Path(image_meta["path"])
    if not path.is_file():
        raise chats.InputNotSubmitted("图片已移除或不存在，尚未发送")
    from PIL import Image

    with Image.open(path) as img:
        fmt = (img.format or "PNG").upper()
        if fmt == "JPEG":
            mime = "image/jpeg"
            raw = path.read_bytes()
        elif fmt == "WEBP":
            mime = "image/webp"
            raw = path.read_bytes()
        elif fmt == "PNG":
            mime = "image/png"
            raw = path.read_bytes()
        else:
            buf = io.BytesIO()
            img.convert("RGB").save(buf, format="PNG")
            mime = "image/png"
            raw = buf.getvalue()
    return {
        "type": "image",
        "source": {
            "type": "base64",
            "media_type": mime,
            "data": base64.b64encode(raw).decode("ascii"),
        },
    }


def build_stream_user_message(text: str, images: list[dict] | None = None) -> dict:
    """Build one `stream-json` stdin user message carrying optional base64 images and text."""
    content: list[dict] = []
    for image in images or []:
        content.append(_encode_image_block(image))
    if text:
        content.append({"type": "text", "text": text})
    elif not content:
        content.append({"type": "text", "text": ""})
    return {
        "type": "user",
        "message": {
            "role": "user",
            "content": content,
        },
    }


def transcript_path_for(cwd: str, cli_id: str) -> Path:
    slug = re.sub(r"[^A-Za-z0-9]", "-", cwd)
    return chats.CLAUDE_PROJECTS / slug / f"{cli_id}.jsonl"


def _headless_index_dir() -> Path:
    import app_paths
    d = Path(app_paths.DATA) / "claude-headless-sessions"
    d.mkdir(parents=True, exist_ok=True)
    return d


def headless_index_files() -> list[Path]:
    import app_paths
    d = Path(app_paths.DATA) / "claude-headless-sessions"
    if not d.is_dir():
        return []
    try:
        return list(d.glob("local_*.json"))
    except OSError:
        return []


def is_owned_by_desktop(cli_id: str) -> bool:
    """Return True if Claude Desktop's own `claude-code-sessions` folder already tracks `cli_id`."""
    want = str(cli_id or "").strip().lower()
    if not want:
        return False
    roots = chats.claude_index_dirs()
    if not roots:
        return False
    target_name = f"local_{want}.json"
    for root in roots:
        try:
            for p in root.rglob("local_*.json"):
                if p.name.lower() == target_name:
                    return True
                try:
                    meta = json.loads(p.read_text(encoding="utf-8", errors="replace"))
                except (OSError, ValueError):
                    continue
                if isinstance(meta, dict) and str(meta.get("cliSessionId") or "").strip().lower() == want:
                    return True
        except OSError:
            continue
    return False


def open_in_desktop(item: dict) -> bool:
    """Import and open a headless-created Claude session in Claude Desktop via official deep link.

    Returns True when handled via `claude://resume?session=<cli_id>`, or False when the
    session is already tracked by Claude Desktop and should use standard desktop sidebar navigation.
    """
    cli_id = str(item.get("cli") or "").strip()
    if not cli_id:
        sid = str(item.get("id") or "").strip()
        if sid.startswith("local_"):
            cli_id = sid[6:]
    if not cli_id or not re.fullmatch(r"[0-9a-fA-F-]{36}", cli_id):
        return False
    if is_owned_by_desktop(cli_id):
        return False
    os.startfile(f"claude://resume?session={cli_id}")
    return True


def write_session_index(
    cli_id: str,
    *,
    cwd: str,
    title: str,
    model_id: str | None = None,
    permission_mode: str | None = None,
    spawned_from: dict[str, Any] | None = None,
) -> Path | None:
    """Create or update `local_<cli_id>.json` in Teleply's own headless index directory.

    Never writes into Claude Desktop's private `claude-code-sessions` folder while Desktop
    is running, so Claude Desktop's built-in `CliSessionDiscovery` can discover and adopt
    `~/.claude/projects/.../<cli_id>.jsonl` live in its sidebar without `alreadyOwned`
    in-memory mismatches.
    """
    session_id = f"local_{cli_id}"
    now_ms = int(time.time() * 1000)
    target = _headless_index_dir() / f"{session_id}.json"
    if target.is_file():
        try:
            payload = json.loads(target.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            payload = {}
        if not isinstance(payload, dict):
            payload = {}
        payload.setdefault("sessionId", session_id)
        payload.setdefault("cliSessionId", cli_id)
        payload.setdefault("cwd", cwd)
        payload.setdefault("originCwd", cwd)
        payload.setdefault("createdAt", now_ms)
        payload["lastActivityAt"] = now_ms
        if model_id:
            payload["model"] = model_id
        if permission_mode:
            payload["permissionMode"] = permission_mode
        if title and not payload.get("title"):
            payload["title"] = title
        if isinstance(spawned_from, dict) and spawned_from:
            payload["spawnedFrom"] = spawned_from
    else:
        payload = {
            "sessionId": session_id,
            "cliSessionId": cli_id,
            "cwd": cwd,
            "originCwd": cwd,
            "createdAt": now_ms,
            "lastActivityAt": now_ms,
            "model": model_id or "claude-opus-5-5",
            "isArchived": False,
            "title": title or "新对话",
            "permissionMode": permission_mode or "default",
            "interruptedAwaitingPerson": None,
            "indexedAt": now_ms,
            "steeredByRemoteClient": None,
            "alwaysAllowedReasons": [],
            "sessionPermissionUpdates": [],
            "fromCliTranscript": True,
        }
        if isinstance(spawned_from, dict) and spawned_from:
            payload["spawnedFrom"] = spawned_from
    tmp = target.with_suffix(f".json.{uuid.uuid4().hex[:8]}.tmp")
    try:
        tmp.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, target)
        return target
    except OSError:
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass
        return None


def _spawn_turn(
    exe: Path,
    *,
    cli_id: str,
    cwd: str,
    resume: bool,
    user_msg: dict,
    model_id: str | None = None,
    effort_cli: str | None = None,
    perm_cli: str | None = None,
    title: str = "",
    fork_from_cli: str | None = None,
    spawned_from: dict[str, Any] | None = None,
    write_index: bool = True,
    keep_open: bool = False,
    tpath: Path | None = None,
) -> tuple[subprocess.Popen, list[str], threading.Event, threading.Event]:
    args = [
        str(exe),
        "-p",
        "--verbose",
        "--input-format",
        "stream-json",
        "--output-format",
        "stream-json",
        "--permission-prompts",
        "host",
    ]
    if fork_from_cli:
        args.extend(["--resume", fork_from_cli, "--fork-session", "--session-id", cli_id])
        if title:
            args.extend(["--name", title[:80]])
    elif resume:
        args.extend(["--resume", cli_id])
    else:
        args.extend(["--session-id", cli_id])
        if title:
            args.extend(["--name", title[:80]])
    if model_id:
        args.extend(["--model", model_id])
    if effort_cli:
        args.extend(["--effort", effort_cli])
    if perm_cli:
        args.extend(["--permission-mode", perm_cli])

    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    with _LOCK:
        if _DRAINING.is_set():
            raise chats.InputNotSubmitted("遥应正在重启，未启动新任务。请在重连后再发。")
        existing = _ACTIVE_PROCS.get(cli_id.lower())
        if existing and existing.poll() is None:
            raise _refusal("busy")
        proc = subprocess.Popen(
            args, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace",
            creationflags=flags,
        )
        _ACTIVE_PIDS.add(proc.pid)
        _ACTIVE_CLIS.add(cli_id.lower())
        _ACTIVE_PROCS[cli_id.lower()] = proc

    errors: list[str] = []
    exited = threading.Event()
    got_result = threading.Event()

    # stderr is a separate pipe. Leaving it full until stdout EOF can block a long-running child.
    stderr_done = threading.Event()
    def _stderr():
        try:
            if proc.stderr is not None:
                tail = ""
                while chunk := proc.stderr.read(8192):
                    tail = (tail + chunk)[-8192:]
                if tail.strip():
                    errors.append(tail.strip())
        except (OSError, ValueError):
            pass
        finally:
            stderr_done.set()

    def _drain() -> None:
        try:
            if proc.stdout is not None:
                for line in proc.stdout:
                    raw = line.strip()
                    if not raw.startswith("{"):
                        continue
                    try:
                        evt = json.loads(raw)
                    except ValueError:
                        continue
                    if isinstance(evt, dict):
                        if evt.get("is_error") and isinstance(evt.get("result"), str):
                            errors.append(evt["result"])
                        elif evt.get("type") == "result" and not evt.get("is_error"):
                            got_result.set()
                        if keep_open and evt.get("type") == "result":
                            _turn_ended(cli_id.lower(), proc)
            # A closed stream is not evidence that the process has exited.
            proc.wait()
            stderr_done.wait(.3)
            if proc.returncode == 0 and not errors:
                got_result.set()
        except Exception:
            pass
        finally:
            exited.set()
            with _LOCK:
                _ACTIVE_PIDS.discard(proc.pid)
                if _ACTIVE_PROCS.get(cli_id.lower()) is proc:
                    _ACTIVE_CLIS.discard(cli_id.lower())
                    _ACTIVE_PROCS.pop(cli_id.lower(), None)
                if _KEEPERS.get(cli_id.lower(), {}).get("proc") is proc:
                    del _KEEPERS[cli_id.lower()]
            if write_index:
                write_session_index(
                    cli_id,
                    cwd=cwd,
                    title=title,
                    model_id=model_id,
                    permission_mode=perm_cli,
                    spawned_from=spawned_from,
                )
            _flush_next_turn(cli_id.lower())

    try:
        assert proc.stdin is not None
        proc.stdin.write(json.dumps(user_msg, ensure_ascii=False) + "\n")
        proc.stdin.flush()
        if keep_open:
            _register_keeper(cli_id.lower(), dict(proc=proc, busy=True, used=time.monotonic(), tpath=tpath,
                                                 errors=errors, exited=exited, turn_result=got_result, idle_sweeps=0,
                                                 flags=(model_id, effort_cli, perm_cli)))
        else:
            proc.stdin.close()
    except Exception as exc:
        with _LOCK:
            _ACTIVE_PIDS.discard(proc.pid)
            _ACTIVE_CLIS.discard(cli_id.lower())
            if _ACTIVE_PROCS.get(cli_id.lower()) is proc:
                _ACTIVE_PROCS.pop(cli_id.lower(), None)
        try:
            proc.kill()
        except Exception:
            pass
        raise chats.InputNotSubmitted("未能向后台 Claude 进程写入消息，尚未发送") from exc

    threading.Thread(target=_stderr, name=f"claude-stderr-{cli_id[:8]}", daemon=True).start()
    threading.Thread(target=_drain, name=f"claude-headless-{cli_id[:8]}", daemon=True).start()
    return proc, errors, exited, got_result


def delivery_match(path, offset, text):
    match = getattr(chats, "claude_delivery_match", None)
    if match is not None:
        return match(path, offset, text)
    return {"stage": chats.claude_delivery_stage(path, offset, text), "uuid": ""}


def _wait_transcript_delivery(
    path: Path,
    offset: int,
    expected_text: str,
    has_images: bool,
    exited: threading.Event,
    errors: list[str],
    got_result: threading.Event | None = None,
    timeout: float = DELIVERY_WAIT_SECONDS,
) -> bool:
    is_slash = expected_text.lstrip().startswith("/")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.is_file():
            if expected_text:
                stage = delivery_match(path, offset, expected_text)["stage"]
                if stage == "received":
                    return True
                if is_slash and chats.file_size(path) > offset:
                    return True
            elif has_images:
                for raw in chats.read_from(path, offset):
                    try:
                        rec = json.loads(raw)
                    except ValueError:
                        continue
                    if isinstance(rec, dict) and rec.get("type") == "user":
                        return True
        if got_result is not None and got_result.is_set() and not errors:
            return True
        if exited.is_set():
            # Give filesystem one final check right after exit
            if path.is_file() and expected_text and delivery_match(path, offset, expected_text)["stage"] == "received":
                return True
            if is_slash and not errors and (path.is_file() and chats.file_size(path) >= offset):
                return True
            detail = (errors[0].splitlines()[0][:160] if errors else "后台进程提前退出")
            raise chats.InputNotSubmitted(f"后台 Claude 未接收消息（{detail}），尚未发送")
        time.sleep(0.15)
    return False


def run_new_headless(svc: Any, rid: str, data: dict, trace: Any) -> None:
    """Create and send a new Claude conversation completely in the background without touching any GUI window."""
    exe = find_claude_exe()
    if exe is None:
        raise chats.InputNotSubmitted("未找到本机 Claude Code 核心程序，尚未创建对话")
    model_id, effort_cli, perm_cli = resolve_cli_settings(
        getattr(svc, "claude", None),
        data.get("settings"),
        data.get("permission"),
    )
    if perm_cli == "auto" and data.get("permission_confirmed") is not True:
        raise chats.InputNotSubmitted("Claude Auto 模式需要先确认")
    if data.get("projectless") and not data.get("folder"):
        data["folder"] = projectless_folder()
    cwd = data["folder"]
    if not cwd or not Path(cwd).is_dir():
        raise chats.InputNotSubmitted("项目文件夹不存在，尚未创建对话")

    cli_id = data.get("cli_id")
    resume = bool(cli_id and transcript_path_for(cwd, cli_id).is_file())
    if not cli_id:
        cli_id = str(uuid.uuid4())
        data["cli_id"] = cli_id
        data["id"] = f"local_{cli_id}"
        data["title"] = chats.one_line(data.get("text") or "新对话", 60) or "新对话"
        svc._save(rid, "prepared", data, {"message": "正在后台启动 Claude 新对话…"})

    tid = data.get("id") or f"local_{cli_id}"
    images = [svc.bridge.attachment(v, "new:" + rid) for v in (data.get("attachments") or [])]
    user_msg = build_stream_user_message(data["compiled"], images)
    tpath = transcript_path_for(cwd, cli_id)
    offset = chats.file_size(tpath)

    trace.phase("claude_headless_spawn", "后台启动 Claude 会话")
    write_session_index(
        cli_id,
        cwd=cwd,
        title=data.get("title") or "新对话",
        model_id=model_id,
        permission_mode=perm_cli,
    )
    saved_overrides = False
    if model_id or effort_cli or perm_cli:
        _remember_session_overrides(tid, model_id=model_id, effort_cli=effort_cli, perm_cli=perm_cli)
        saved_overrides = True
    svc._save(rid, "dispatching", data, {"message": "已后台提交，正在确认新对话记录…"})
    try:
        _proc, errors, exited, got_result = _spawn_turn(
            exe,
            cli_id=cli_id,
            cwd=cwd,
            resume=resume,
            user_msg=user_msg,
            keep_open=keep_enabled(),
            tpath=tpath,
            model_id=model_id,
            effort_cli=effort_cli,
            perm_cli=perm_cli,
            title=data.get("title") or "新对话",
        )

        trace.phase("claude_record", "等待首条消息记录")
        if not _wait_transcript_delivery(tpath, offset, data["compiled"], bool(images), exited, errors, got_result):
            raise chats.ChatError("尚未在 Claude 记录中确认新对话，请稍后核对；不会重复发送")
    except chats.SendNotSubmitted:
        if saved_overrides and not resume and offset == 0 and not tpath.is_file():
            _drop_session_overrides(tid)
        raise

    trace.phase("receipt", "保存送达回执")
    write_session_index(
        cli_id,
        cwd=cwd,
        title=data.get("title") or "新对话",
        model_id=model_id,
        permission_mode=perm_cli,
    )
    svc._bind(rid, data)
    svc._record_claude(rid, data)


def _turn_flags(tid: str, headless_born: bool) -> tuple[str | None, str | None, str | None]:
    """--model / --effort / --permission-mode for the next turn of an existing conversation.

    What the user picked in Teleply wins. Otherwise a conversation Claude Desktop created keeps what Desktop
    recorded for it (Desktop passes these same values to claude.exe), so a console send does not silently switch
    its model or permission mode. Teleply's own index only holds placeholders, so it is not read."""
    ov = get_session_overrides(tid)
    rec: dict = {}
    if not headless_born:
        try:
            rec = claude_control.settings({"id": tid}) or {}
        except Exception:
            rec = {}
    model_id = str(ov["model"]).strip() if ov.get("model") else None
    if not model_id:
        recorded = str(rec.get("model") or "").strip()
        model_id = recorded if recorded.startswith("claude-") else None
    effort_cli = _effort_cli(ov.get("effort") or rec.get("effort"))
    perm_cli = _PERMISSION_TO_CLI.get(str(ov.get("mode") or rec.get("mode") or "").strip().lower())
    return model_id, effort_cli, perm_cli


def send_existing_headless(
    handler: Any,
    item: dict,
    tid: str,
    text: str,
    images: list[dict],
    body: dict,
    *,
    allow_window_fallback: bool = False,
    locked: bool = False,
) -> dict | None:
    """Send to an existing Claude conversation without the Claude window.

    Returns the delivery result, or None when the caller should use the window route instead. A conversation
    Teleply created (item["headless"]) has no tab in the Claude window, so it never gets None: when the
    windowless route cannot be used, `chats.InputNotSubmitted` says why. For a conversation Claude Desktop
    created, a `silent` request also raises unless `allow_window_fallback` is True. A phone send while `locked` always raises
    `chats.InputNotSubmitted` when the windowless route is unavailable.
    """
    silent = body.get("silent") is True
    headless_born = item.get("headless") is True
    strict = headless_born or locked or (silent and not allow_window_fallback)
    stripped = text.lstrip()
    if stripped.startswith("/"):
        cmd_word = stripped.split()[0].lower()
        if cmd_word in _INTERACTIVE_ONLY_COMMANDS:
            raise _refusal("terminal_only", locked, tid=tid, cmd=cmd_word)
        if not (silent or headless_born or locked):
            return None

    cli_id = str(item.get("cli") or "").strip()
    if not cli_id:
        if strict:
            raise _refusal("no_record", locked, tid=tid)
        return None

    if is_busy_headless(cli_id):
        raise _refusal("busy", locked, tid=tid)

    cwd = str(item.get("cwd") or item.get("origin") or "").strip()
    if not cwd or not Path(cwd).is_dir():
        if strict:
            raise _refusal("no_folder", locked, tid=tid)
        return None

    exe = find_claude_exe()
    if exe is None:
        if strict:
            raise _refusal("no_cli", locked, tid=tid)
        return None

    if not can_run_headless():
        if strict:
            raise _refusal("not_logged_in", locked, tid=tid)
        return None

    # A send must never trust an idle snapshot from before a desktop resume, or reject a just-released one.
    _fresh_occupancy()
    occupied = desktop_occupied_cli_ids()
    if cli_id.lower() in occupied or tid.lower() in occupied:
        if strict:
            with _LOCK:
                reason = _OCCUPANCY_KIND.get(cli_id.lower()) or _OCCUPANCY_KIND.get(tid.lower()) or "open_in_window"
            raise _refusal(reason, locked, tid=tid)
        return None
    if OCCUPANCY_UNKNOWN in occupied and not headless_born:
        # Nobody can tell whether Claude Desktop holds it. One Teleply created is not in a window unless Desktop
        # has adopted it, and then it is no longer "headless" in the list.
        if strict:
            raise _refusal("unknown_window", locked, tid=tid)
        return None

    request_id = str(body.get("request_id", ""))
    recorded = False
    if getattr(handler, 'queued_dispatch', False) is True:
        recorded = True
    elif images or codex_control.recordable(request_id):
        previous = handler.server.codex._begin(request_id, tid, body)
        if previous:
            return previous
        recorded = True

    tpath = chats.conv_path(item) or transcript_path_for(cwd, cli_id)
    offset = chats.file_size(tpath)

    model_id, effort_cli, perm_cli = _turn_flags(tid, headless_born)

    try:
        user_msg = build_stream_user_message(text, images)
        kept = send_to_keeper(cli_id, user_msg, expected_flags=(model_id, effort_cli, perm_cli))
        if kept is None:
            with _LOCK:
                if _KEEPERS.get(cli_id.lower(), {}).get("busy"):
                    raise _refusal("busy", locked, tid=tid)
            kept = _spawn_turn(
                exe,
                cli_id=cli_id,
                cwd=cwd,
                resume=True,
                keep_open=keep_enabled(),
                tpath=tpath,
                user_msg=user_msg,
                model_id=model_id,
                effort_cli=effort_cli,
                perm_cli=perm_cli,
                title=str(item.get("title") or ""),
                write_index=headless_born,
            )
        _proc, errors, exited, got_result = kept
        delivered = _wait_transcript_delivery(tpath, offset, text, bool(images), exited, errors, got_result)
    except chats.SendNotSubmitted as exc:
        if recorded:
            codex_control.reject_delivery(handler.server.codex, request_id, exc)
        raise

    for image in images:
        image["used"] = True
        handler.server.codex._write_meta(image)

    result: dict[str, Any] = {
        "ok": True,
        "pressed": True,
        "offset": offset,
        "delivered": delivered,
        "running": True,
        "text": "已在后台交给 Claude",
        "accepted_at": int(time.time() * 1000),
    }
    if delivered and tpath and text:
        message_id = delivery_match(tpath, offset, text).get("uuid")
        if message_id:
            result["evidence"] = {"source": "conversation_record", "message_id": message_id}
    if body.get("references") or images:
        result["check_text"] = text
    if recorded:
        handler.server.codex._finish(request_id, result)
    return result


def create_sidechat_headless(
    server: Any,
    *,
    parent_item: dict | None,
    parent_id: str,
    cwd: str,
    text: str,
    quote: str = "",
    context: str = "",
    mode: str = "side_chat",
    settings: dict | None = None,
    images: list[dict] | None = None,
) -> dict[str, Any]:
    """Create and send a native Claude SideChat (`btw`) or Fork (`--fork-session`) headlessly."""
    exe = find_claude_exe()
    if exe is None or not can_run_headless():
        raise chats.InputNotSubmitted("未找到已登录的本机 Claude Code 核心程序，尚未创建侧边对话")
    if not cwd or not Path(cwd).is_dir():
        cwd = projectless_folder()

    clean_text = chats.clean_text(text)
    if not clean_text:
        raise chats.InputNotSubmitted("请输入侧边对话内容")

    prompt_text = clean_text
    clean_quote = str(quote or "").strip()
    if clean_quote:
        quoted_lines = "\n".join("> " + line for line in clean_quote[:2400].splitlines())
        prompt_text = f"{quoted_lines}\n\n{clean_text}"

    if context:
        prompt_text = f"{context}\n\n{prompt_text}"

    user_msg = build_stream_user_message(prompt_text, images or [])
    new_cli_id = str(uuid.uuid4())
    new_tid = f"local_{new_cli_id}"
    title = chats.one_line(clean_text, 60) or "侧边提问"

    fork_from_cli: str | None = None
    spawned_from: dict[str, Any] | None = None
    actual_kind = "side_chat"

    if parent_id:
        parent_cli = str((parent_item or {}).get("cli") or (parent_id[6:] if parent_id.startswith("local_") else "")).strip()
        parent_path = chats.conv_path(parent_item) if parent_item else (transcript_path_for(cwd, parent_cli) if parent_cli else None)
        if mode == "fork" and parent_cli and parent_path and Path(parent_path).is_file():
            fork_from_cli = parent_cli
            spawned_from = {"sessionId": parent_id, "sideSession": True, "userFork": True}
            actual_kind = "fork"
        else:
            spawned_from = {"sessionId": parent_id, "btw": True}
            actual_kind = "side_chat"

    model_id, effort_cli, perm_cli = resolve_cli_settings(
        getattr(server, "claude", None),
        settings,
        (settings or {}).get("permission") if isinstance(settings, dict) else None,
    )
    if isinstance(settings, dict) and (settings.get("model") or settings.get("effort") or settings.get("permission")):
        _remember_session_overrides(new_tid, model_id=model_id, effort_cli=effort_cli, perm_cli=perm_cli)

    tpath = transcript_path_for(cwd, new_cli_id)
    offset = chats.file_size(tpath)
    write_session_index(
        new_cli_id,
        cwd=cwd,
        title=title,
        model_id=model_id,
        permission_mode=perm_cli,
        spawned_from=spawned_from,
    )
    _proc, errors, exited, got_result = _spawn_turn(
        exe,
        cli_id=new_cli_id,
        cwd=cwd,
        resume=False,
        user_msg=user_msg,
        keep_open=keep_enabled(),
        tpath=tpath,
        model_id=model_id,
        effort_cli=effort_cli,
        perm_cli=perm_cli,
        title=title,
        fork_from_cli=fork_from_cli,
        spawned_from=spawned_from,
    )
    _wait_transcript_delivery(tpath, offset, prompt_text, bool(images), exited, errors, got_result)
    write_session_index(
        new_cli_id,
        cwd=cwd,
        title=title,
        model_id=model_id,
        permission_mode=perm_cli,
        spawned_from=spawned_from,
    )
    history = getattr(server, "history", None)
    if history is not None and hasattr(history, "invalidate"):
        try:
            history.invalidate()
        except Exception:
            pass
    return {
        "ok": True,
        "app": "claude",
        "id": new_tid,
        "cli": new_cli_id,
        "title": title,
        "cwd": cwd,
        "folder": Path(cwd).name,
        "kind": actual_kind,
        "parent": parent_id,
        "parent_app": "claude",
    }


def _headless_index_source() -> list[Path]:
    return headless_index_files()


# chats.claude_sessions() reads Teleply's own index through this hook (chats.py imports no agent-private module).
chats.claude_extra_index_sources[:] = [
    s for s in chats.claude_extra_index_sources if getattr(s, "__module__", None) != __name__
]
chats.claude_extra_index_sources.append(_headless_index_source)
