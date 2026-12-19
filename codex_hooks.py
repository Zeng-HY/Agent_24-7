"""Codex 26.1117+ local hook server, hooks.json installer, trust status reader, and safe command stop.

Handles PreToolUse, PermissionRequest, and Stop events forwarded by TeleplyCodexHook.exe over a
current-user-only Windows named pipe (\\\\.\\pipe\\teleply-codex-hooks-<username>).
- Fast path: returns empty ({} for Stop) in <1 ms when a conversation is not managed by the phone.
- Approval (PermissionRequest): held for the phone while the phone is watching (or began the turn)
  OR while nobody is at the PC (no keyboard/mouse input for AWAY_SECONDS, via GetLastInputInfo).
  It keeps waiting until the phone answers, the person touches the keyboard/mouse (the desktop dialog
  appears at once), the turn is stopped, or 60 s before Codex's own hook timeout; never auto-approves.
- Question (PreToolUse request_user_input): waits up to 120 s while watching; denies the tool call
  with the user's phone answers in permissionDecisionReason so Codex continues without a desktop card.
- Stop: sets a per-thread deny flag for all subsequent PreToolUse calls AND, under Full Access,
  terminates ONLY the matching user-owned pwsh.exe spawned by codex.exe for the active command.
- Queue handoff (Stop): pops the next queued phone message when stop_hook_active is false.
- Installation: edits only Teleply's 3 entries in ~/.codex/hooks.json (preserving all user hooks);
  never writes config.toml (trust status is read-only from config.toml).
"""
from __future__ import annotations

import getpass
import hashlib
import json
import os
import re
import secrets
import struct
import sys
import threading
import time
import tomllib
from pathlib import Path
from typing import Any, Callable

from app_paths import ASSETS
import chats
import codex_control

HOOK_EXE_NAME = "TeleplyCodexHook.exe"
# The hook timeout Codex allows (seconds). Codex has no "infinite": 24 hours is "keep waiting".
PERMISSION_HOOK_TIMEOUT_SECONDS = 86400.0
HOOK_EVENTS: tuple[tuple[str, int], ...] = (
    ("PreToolUse", 150),
    ("PermissionRequest", int(PERMISSION_HOOK_TIMEOUT_SECONDS)),
    ("Stop", 10),
)
# Codex writes snake_case event names in config.toml [hooks.state.'<path>:<event>:<gi>:<hi>'],
# while earlier/manual configs may use PascalCase; recognize both.
HOOK_STATE_EVENT_NAMES: dict[str, tuple[str, ...]] = {
    "PreToolUse": ("pre_tool_use", "PreToolUse"),
    "PermissionRequest": ("permission_request", "PermissionRequest"),
    "Stop": ("stop", "Stop"),
}
_EVENT_ALIASES: dict[str, str] = {
    "pretooluse": "PreToolUse",
    "pre_tool_use": "PreToolUse",
    "permissionrequest": "PermissionRequest",
    "permission_request": "PermissionRequest",
    "stop": "Stop",
}
TRUST_HINT = "在 Codex 设置 → Hooks 里打开并信任 3 个遥应钩子，手机才能批准、停止、回答"
NOT_INSTALLED_HINT = "遥应的 Codex 钩子还没装上，手机暂时不能批准、停止、回答"
DISABLED_HINT = "已关闭遥应 Codex 钩子，请在电脑上批准或回答"

WATCH_WINDOW_SECONDS = 20.0
# How long without keyboard/mouse input counts as "nobody is at this PC" (11-24 night: 2 minutes).
AWAY_SECONDS = 120.0
# No cap of our own: hold almost as long as Codex lets the hook run, and give the last 60 s back so
# the desktop dialog always appears before Codex kills the hook.
APPROVAL_SAFETY_MARGIN_SECONDS = 60.0
APPROVAL_HOLD_SECONDS = PERMISSION_HOOK_TIMEOUT_SECONDS - APPROVAL_SAFETY_MARGIN_SECONDS
HOLD_POLL_SECONDS = 1.0
QUESTION_TIMEOUT_SECONDS = 120.0
DELIVERY_CONFIRM_TIMEOUT_SECONDS = 3.0
TRUST_CACHE_TTL = 2.0
MAX_FRAME_BYTES = 4 << 20
MAX_PROGRESS_EVENTS = 20

STOP_DENY_REASON = "用户在手机上按了停止。不要再调用任何工具，用一句话结束这一轮。"
APPROVAL_DENY_MESSAGE = "用户在手机上拒绝了这次操作。"

_CODEX_HOME_OVERRIDE: Path | None = None
_TRUST_CACHE_LOCK = threading.Lock()
_TRUST_CACHE: dict[str, tuple[float, str]] = {}
_TRUST_CACHE_EPOCH = 0

_HOOK_STEPS = {
    "bash": "run",
    "exec": "run",
    "shell": "run",
    "exec_command": "run",
    "powershell": "run",
    "apply_patch": "edit",
    "edit": "edit",
    "write": "edit",
    "web_search": "search",
    "search": "search",
    "view_image": "read",
    "read": "read",
}


def _normalize_event_name(raw: Any) -> str:
    text = str(raw or "").strip()
    return _EVENT_ALIASES.get(text.lower(), text)


def set_default_codex_home_override(path: Path | None) -> None:
    """Test-only hook to ensure tests never read or write the real user's ~/.codex."""
    global _CODEX_HOME_OVERRIDE
    _CODEX_HOME_OVERRIDE = Path(path) if path is not None else None


def default_codex_home() -> Path:
    if _CODEX_HOME_OVERRIDE is not None:
        return _CODEX_HOME_OVERRIDE
    env_home = str(os.environ.get("CODEX_HOME") or "").strip()
    if env_home:
        return Path(env_home)
    return Path.home() / ".codex"


def _sanitize_user(raw: str | None) -> str:
    text = str(raw or "").strip()
    if not text:
        return "user"
    safe = "".join(ch if (ch.isascii() and (ch.isalnum() or ch in "._-")) else "_" for ch in text)
    return safe or "user"


def default_pipe_name(username: str | None = None) -> str:
    user = username or os.environ.get("USERNAME") or getpass.getuser()
    return r"\\.\pipe\teleply-codex-hooks-" + _sanitize_user(user)


def hook_executable() -> Path | None:
    """Locate TeleplyCodexHook.exe next to the installed exe (or in build/ when running from source)."""
    candidates: list[Path] = []
    if getattr(sys, "frozen", False):
        candidates.append(Path(sys.executable).resolve().parent / HOOK_EXE_NAME)
        candidates.append(ASSETS / HOOK_EXE_NAME)
    else:
        candidates.append(ASSETS / "build" / HOOK_EXE_NAME)
        candidates.append(ASSETS / HOOK_EXE_NAME)
    for path in candidates:
        if path.is_file():
            return path.resolve()
    return None


# ---------------------------------------------------------------- is anyone at this PC?
#
# Windows reports the last keyboard/mouse input as a 32-bit tick count (GetLastInputInfo().dwTime),
# the same clock as GetTickCount(). The difference & 0xFFFFFFFF is the idle time in milliseconds, and
# the same wrap-safe subtraction tells later whether new input came after a hold began. Wrapped in a
# replaceable function so tests never depend on the real keyboard.


def windows_input_ticks() -> tuple[int, int] | None:
    """(GetTickCount(), last keyboard/mouse input tick), or None when Windows will not say."""
    try:
        import ctypes

        class _LastInputInfo(ctypes.Structure):
            _fields_ = [("cbSize", ctypes.c_uint), ("dwTime", ctypes.c_uint32)]

        info = _LastInputInfo(ctypes.sizeof(_LastInputInfo), 0)
        if not ctypes.windll.user32.GetLastInputInfo(ctypes.byref(info)):
            return None
        now_tick = int(ctypes.windll.kernel32.GetTickCount())
        return now_tick, int(info.dwTime)
    except Exception:
        return None


def idle_seconds(ticks: tuple[int, int] | None) -> float | None:
    """Milliseconds without input from one (now, last input) pair, as seconds; None when unknown."""
    if not ticks:
        return None
    try:
        now_tick, last_tick = int(ticks[0]), int(ticks[1])
    except (TypeError, ValueError, IndexError):
        return None
    return ((now_tick - last_tick) & 0xFFFFFFFF) / 1000.0


# 12-17: input does not always mean "the person is at Codex". In 遥应's own console the hand on the mouse is on its way
# to the card's 「允许一次」, and handing the approval back on that input took the card away before the click landed.
# So the hold also asks which program owns the window in front.
_USER32 = None


def windows_foreground_pid() -> int | None:
    """Process id of the window in front (GetForegroundWindow), or None when Windows will not say."""
    global _USER32
    try:
        import ctypes
        from ctypes import wintypes

        if _USER32 is None:
            user32 = ctypes.WinDLL("user32")
            user32.GetForegroundWindow.restype = wintypes.HWND
            user32.GetForegroundWindow.argtypes = ()
            user32.GetWindowThreadProcessId.restype = wintypes.DWORD
            user32.GetWindowThreadProcessId.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.DWORD))
            _USER32 = user32
        hwnd = _USER32.GetForegroundWindow()
        if not hwnd:
            return None
        pid = wintypes.DWORD(0)
        _USER32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        return int(pid.value) or None
    except Exception:
        return None


# ---------------------------------------------------------------- hooks.json & config.toml (read-only)


def is_teleply_handler(handler: Any) -> bool:
    if not isinstance(handler, dict):
        return False
    for key in ("command", "commandWindows"):
        val = handler.get(key)
        if isinstance(val, str) and HOOK_EXE_NAME.lower() in val.lower():
            return True
    return False


def desired_handler(exe_path: Path | str, event: str, timeout: int) -> dict[str, Any]:
    return {
        "type": "command",
        "command": f'"{Path(exe_path)}" {event}',
        "timeout": int(timeout),
    }


def _read_hooks_json(path: Path, log: Callable[[str], None] | None) -> dict[str, Any] | None:
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8-sig") or "{}")
    except (OSError, ValueError) as exc:
        if callable(log):
            log(f"Codex hooks.json 读不懂，未改动（{path}）：{exc}")
        return None
    if not isinstance(data, dict):
        if callable(log):
            log(f"Codex hooks.json 格式异常，未改动（{path}）")
        return None
    hooks = data.get("hooks")
    if hooks is not None and not isinstance(hooks, dict):
        if callable(log):
            log(f"Codex hooks.json 的 hooks 字段不是对象，未改动（{path}）")
        return None
    return data


def _write_hooks_json(path: Path, data: dict[str, Any], original: bytes | None) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    backup = path.with_name(path.name + ".before-teleply")
    if original is not None and not backup.exists():
        backup.write_bytes(original)
    tmp = path.with_name(path.name + ".teleply-tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def _find_teleply_coords(data: dict[str, Any]) -> dict[str, list[tuple[int, int, dict[str, Any], Any]]]:
    """Return event -> [(group_idx, hook_idx, handler, matcher), ...] for all Teleply handlers."""
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        return {}
    found: dict[str, list[tuple[int, int, dict[str, Any], Any]]] = {}
    for event, groups in hooks.items():
        if not isinstance(groups, list):
            continue
        matches: list[tuple[int, int, dict[str, Any], Any]] = []
        for gi, group in enumerate(groups):
            if not isinstance(group, dict):
                continue
            handlers = group.get("hooks")
            if not isinstance(handlers, list):
                continue
            for hi, handler in enumerate(handlers):
                if is_teleply_handler(handler):
                    matches.append((gi, hi, handler, group.get("matcher")))
        if matches:
            found[str(event)] = matches
    return found


def _strip_teleply(data: dict[str, Any]) -> bool:
    """Remove only Teleply handlers in-place; preserve all user hooks. Returns True if anything changed."""
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        return False
    changed = False
    for event in list(hooks.keys()):
        groups = hooks.get(event)
        if not isinstance(groups, list):
            continue
        new_groups = []
        for group in groups:
            if not isinstance(group, dict):
                new_groups.append(group)
                continue
            handlers = group.get("hooks")
            if isinstance(handlers, list) and any(is_teleply_handler(h) for h in handlers):
                kept = [h for h in handlers if not is_teleply_handler(h)]
                changed = True
                if kept:
                    new_groups.append({**group, "hooks": kept})
            else:
                new_groups.append(group)
        if new_groups:
            hooks[event] = new_groups
        else:
            if event in hooks and groups:
                changed = True
            hooks.pop(event, None)
    if not hooks and "hooks" in data:
        del data["hooks"]
    return changed


def install_hooks(
    exe_path: Path | str,
    *,
    codex_home: Path | None = None,
    log: Callable[[str], None] = print,
) -> bool:
    """Add or update Teleply's 3 entries in hooks.json while preserving every existing user hook.

    Never writes config.toml. Returns True if hooks.json was written.
    """
    home = Path(codex_home) if codex_home is not None else default_codex_home()
    path = home / "hooks.json"
    data = _read_hooks_json(path, log)
    if data is None:
        return False

    desired = {event: desired_handler(exe_path, event, timeout) for event, timeout in HOOK_EVENTS}
    existing = _find_teleply_coords(data)
    already_exact = (
        set(existing.keys()) == set(desired.keys())
        and all(
            len(existing[ev]) == 1
            and existing[ev][0][2] == desired[ev]
            and existing[ev][0][3] == "*"
            for ev in desired
        )
    )
    if already_exact:
        return False

    original = path.read_bytes() if path.exists() and not existing else None
    _strip_teleply(data)
    hooks = data.setdefault("hooks", {})
    for event, timeout in HOOK_EVENTS:
        groups = hooks.setdefault(event, [])
        if not isinstance(groups, list):
            if callable(log):
                log(f"Codex hooks.json 的 {event} 字段不是列表，未改动（{path}）")
            return False
        groups.append({"matcher": "*", "hooks": [desired[event]]})
    _write_hooks_json(path, data, original)
    reset_trust_cache()
    if callable(log):
        log(f"已将遥应的 3 条 Codex 钩子写入 {path}（原有用户钩子保持不变）")
    return True


def remove_hooks(*, codex_home: Path | None = None, log: Callable[[str], None] = print) -> bool:
    """Remove only Teleply's entries from hooks.json while preserving all user hooks.

    Never touches config.toml. Returns True if hooks.json was written.
    """
    home = Path(codex_home) if codex_home is not None else default_codex_home()
    path = home / "hooks.json"
    if not path.exists():
        return False
    data = _read_hooks_json(path, log)
    if not data:
        return False
    if not _strip_teleply(data):
        return False
    _write_hooks_json(path, data, None)
    reset_trust_cache()
    if callable(log):
        log(f"已从 {path} 移除遥应的 Codex 钩子")
    return True


def _trust_cache_key(home: Path) -> str:
    try:
        return str(home.resolve()).casefold()
    except OSError:
        return str(home).casefold()


def reset_trust_cache() -> None:
    """Clear the 2-second read_trust_status cache (used after hook edits and in tests)."""
    global _TRUST_CACHE_EPOCH
    with _TRUST_CACHE_LOCK:
        _TRUST_CACHE.clear()
        _TRUST_CACHE_EPOCH += 1


def _norm_state_path(raw_path: str) -> str:
    text = str(raw_path or "").strip().replace("/", "\\")
    if text.upper().startswith("\\\\?\\UNC\\"):
        text = "\\\\" + text[8:]
    elif text.startswith("\\\\?\\"):
        text = text[4:]
    if text.startswith("\\\\"):
        text = "\\\\" + re.sub(r"\\{2,}", r"\\", text[2:])
    else:
        text = re.sub(r"\\{2,}", r"\\", text)
    return text.casefold()


def _norm_state_key(key: str) -> str:
    """Normalize '<path>:<event>:<group_idx>:<hook_idx>' across slashes, case, and \\\\?\\ prefix."""
    text = str(key or "").strip()
    parts = text.rsplit(":", 3)
    if len(parts) == 4:
        path_part, event_part, gi_part, hi_part = parts
        return f"{_norm_state_path(path_part)}:{event_part.strip().casefold()}:{gi_part.strip()}:{hi_part.strip()}"
    return _norm_state_path(text)


def _canonical_json(value: Any) -> str:
    """Compact JSON with sorted keys: the form Codex hashes (serde_json canonical_json)."""
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def _hook_event_label(event: str) -> str:
    return (HOOK_STATE_EVENT_NAMES.get(event) or (str(event).strip().casefold(),))[0]


def _identity_hash(event_name: str, body: dict[str, Any], matcher: Any) -> str:
    identity: dict[str, Any] = {"event_name": event_name, "hooks": [body]}
    if isinstance(matcher, str) and matcher:
        identity["matcher"] = matcher
    return "sha256:" + hashlib.sha256(_canonical_json(identity).encode("utf-8")).hexdigest()


def _command_handler_body(handler: Any) -> tuple[str, int, Any] | None:
    """(command, timeout seconds, async value) of one command handler; None for anything else."""
    if not isinstance(handler, dict):
        return None
    htype = handler.get("type")
    if htype not in (None, "", "command"):
        return None
    command = handler.get("command")
    if not isinstance(command, str) or not command.strip():
        command = handler.get("commandWindows")
    if not isinstance(command, str) or not command.strip():
        return None
    try:
        timeout = max(1, int(handler.get("timeout", 600)))
    except (TypeError, ValueError):
        timeout = 600
    return command, timeout, handler.get("async")


def command_hook_trusted_hash(event: str, handler: Any, matcher: Any = None) -> str | None:
    """The exact `trusted_hash` Codex writes for this hook in hooks.json; None for a non-command handler.

    Codex stores `sha256:<hex>` over the canonical JSON of the normalized hook identity
    `{"event_name", "matcher"?, "hooks": [{type, command, timeout, async}]}`. The recipe reproduces the
    digests published by two independent Codex integrators (codex-rs `command_hook_hash`), which are
    checked in tests, so a hash that no longer matches means the hook changed after it was trusted.
    """
    body_parts = _command_handler_body(handler)
    if body_parts is None:
        return None
    command, timeout, handler_async = body_parts
    body: dict[str, Any] = {"type": "command", "command": command, "timeout": timeout,
                            "async": bool(handler_async)}
    return _identity_hash(_hook_event_label(event), body, matcher)


def command_hook_trusted_hashes(event: str, handler: Any, matcher: Any = None) -> set[str]:
    """Every `trusted_hash` Codex could have written for this handler (empty set when not a command hook).

    Codex writes a stale hash after hooks.json changes, and then refuses to run the hook: the phone must
    show its existing "go trust the hooks" hint instead of offering buttons that do nothing. Shapes with
    and without `matcher`/`async` are accepted so a Codex version that folds either key out of the
    identity does not lock the phone out for good; any real change (command, timeout, matcher) alters
    every shape, so a stale hash still reads as untrusted.
    """
    body_parts = _command_handler_body(handler)
    if body_parts is None:
        return set()
    command, timeout, handler_async = body_parts
    event_name = _hook_event_label(event)
    matchers: list[Any] = []
    if isinstance(matcher, str) and matcher:
        matchers.append(matcher)
    matchers.append(None)  # a version that drops the matcher from the identity
    hashes: set[str] = set()
    for matcher_value in matchers:
        with_async = {"type": "command", "command": command, "timeout": timeout,
                      "async": bool(handler_async)}
        hashes.add(_identity_hash(event_name, with_async, matcher_value))
        if "async" in handler:
            without_async = {"type": "command", "command": command, "timeout": timeout}
            hashes.add(_identity_hash(event_name, without_async, matcher_value))
    return hashes


def _load_hooks_json_dict(home: Path) -> tuple[Path, dict[str, Any] | None]:
    hooks_path = home / "hooks.json"
    if not hooks_path.is_file():
        return hooks_path, None
    try:
        hooks_data = json.loads(hooks_path.read_text(encoding="utf-8-sig") or "{}")
    except (OSError, ValueError):
        return hooks_path, None
    if not isinstance(hooks_data, dict):
        return hooks_path, None
    return hooks_path, hooks_data


def _load_config_toml_dict(home: Path) -> dict[str, Any] | None:
    cfg_path = home / "config.toml"
    if not cfg_path.is_file():
        return None
    try:
        cfg_data = tomllib.loads(cfg_path.read_text(encoding="utf-8-sig"))
    except (OSError, UnicodeError, ValueError):
        return None
    return cfg_data if isinstance(cfg_data, dict) else None


def _config_disables_hooks(cfg_data: dict[str, Any]) -> bool:
    features = cfg_data.get("features")
    if isinstance(features, dict) and features.get("codex_hooks") is False:
        return True
    hooks_cfg = cfg_data.get("hooks")
    if isinstance(hooks_cfg, dict) and hooks_cfg.get("enabled") is False:
        return True
    return False


def _path_candidates(hooks_path: Path) -> set[str]:
    out = {str(hooks_path), os.path.abspath(str(hooks_path)), os.path.normpath(str(hooks_path))}
    try:
        out.add(str(hooks_path.resolve()))
    except OSError:
        pass
    return out


def _coord_is_trusted(
    event: str,
    coord: tuple[int, int, dict[str, Any], Any],
    norm_state: dict[str, dict[str, Any]],
    path_candidates: set[str],
) -> bool:
    gi, hi, handler, matcher = coord
    event_names = HOOK_STATE_EVENT_NAMES.get(event, (event,))
    matched = None
    for p_str in path_candidates:
        for ev_name in event_names:
            candidate_key = _norm_state_key(f"{p_str}:{ev_name}:{gi}:{hi}")
            if candidate_key in norm_state:
                matched = norm_state[candidate_key]
                break
        if matched is not None:
            break
    if matched is None:
        return False
    # Codex omits `enabled` when trusted (only writes `trusted_hash`); explicit `enabled = false` disables it.
    if matched.get("enabled") is False or matched.get("disabled") is True or matched.get("trusted") is False:
        return False
    trusted_hash = matched.get("trusted_hash")
    if not isinstance(trusted_hash, str) or not trusted_hash.strip():
        return False
    # Codex writes `sha256:<hex>` over the handler it trusted. When the handler in hooks.json changed
    # (this release raises PermissionRequest's timeout to a full day), that hash is stale: Codex
    # wants the hooks trusted again, so the phone must say so instead of offering dead buttons.
    stored = trusted_hash.strip()
    if stored.lower().startswith("sha256:"):
        expected = command_hook_trusted_hashes(event, handler, matcher)
        if not expected or stored.lower() not in expected:
            return False
    return True


def _read_events_trust_uncached(home: Path, events: tuple[str, ...]) -> str:
    hooks_path, hooks_data = _load_hooks_json_dict(home)
    if hooks_data is None:
        return "not_installed"

    coords = _find_teleply_coords(hooks_data)
    if not all(event in coords and coords[event] for event in events):
        return "not_installed"

    cfg_data = _load_config_toml_dict(home)
    if cfg_data is None or _config_disables_hooks(cfg_data):
        return "pending_trust"

    state = (cfg_data.get("hooks") or {}).get("state") if isinstance(cfg_data.get("hooks"), dict) else None
    if not isinstance(state, dict):
        return "pending_trust"

    norm_state = {_norm_state_key(str(k)): v for k, v in state.items() if isinstance(v, dict)}
    path_candidates = _path_candidates(hooks_path)
    for event in events:
        if not any(_coord_is_trusted(event, coord, norm_state, path_candidates) for coord in coords[event]):
            return "pending_trust"
    return "enabled"


def _read_trust_status_uncached(home: Path) -> str:
    return _read_events_trust_uncached(home, tuple(event for event, _ in HOOK_EVENTS))


def read_event_trust_status(event: str, *, codex_home: Path | None = None) -> str:
    """Fresh read-only trust check for a single Teleply hook event ('not_installed' | 'pending_trust' | 'enabled')."""
    canonical = _normalize_event_name(event)
    if canonical not in HOOK_STATE_EVENT_NAMES:
        return "not_installed"
    home = Path(codex_home) if codex_home is not None else default_codex_home()
    return _read_events_trust_uncached(home, (canonical,))


def read_trust_status(
    *,
    codex_home: Path | None = None,
    force: bool = False,
    clock: Callable[[], float] = time.monotonic,
) -> str:
    """Read-only check of Teleply hooks status: 'not_installed' | 'pending_trust' | 'enabled' (cached 2 s)."""
    home = Path(codex_home) if codex_home is not None else default_codex_home()
    key = _trust_cache_key(home)
    now = clock()
    if not force:
        with _TRUST_CACHE_LOCK:
            cached = _TRUST_CACHE.get(key)
            if cached is not None and now - cached[0] < TRUST_CACHE_TTL:
                return cached[1]
    result = _read_trust_status_uncached(home)
    with _TRUST_CACHE_LOCK:
        _TRUST_CACHE[key] = (clock(), result)
        if len(_TRUST_CACHE) > 32:
            _TRUST_CACHE.pop(next(iter(_TRUST_CACHE)))
    return result


# ---------------------------------------------------------------- safe immediate command stop


def _normalize_cmd(text: str) -> str:
    return re.sub(r"\s+", " ", str(text or "").replace("\r\n", "\n")).strip()


def _short_user(owner: str) -> str:
    text = str(owner or "").strip()
    if "\\" in text:
        text = text.rsplit("\\", 1)[-1]
    return text.casefold()


def _default_list_processes() -> list[dict[str, Any]]:
    """List local processes with PID, PPID, Name, CommandLine, and Owner via WMI."""
    out: list[dict[str, Any]] = []
    try:
        import pythoncom
        import win32com.client

        pythoncom.CoInitialize()
        try:
            wmi = win32com.client.GetObject("winmgmts:")
            rows = wmi.ExecQuery("SELECT ProcessId, ParentProcessId, Name, CommandLine FROM Win32_Process")
            for proc in rows:
                name = str(getattr(proc, "Name", "") or "")
                low = name.lower()
                # Only query owner on pwsh.exe (saves time); keep codex.exe / parents for ancestor chain.
                owner = ""
                if low == "pwsh.exe":
                    try:
                        res = proc.ExecMethod_("GetOwner")
                        user = getattr(res, "User", "") or ""
                        domain = getattr(res, "Domain", "") or ""
                        owner = f"{domain}\\{user}" if domain and user else str(user)
                    except Exception:
                        owner = ""
                out.append({
                    "pid": int(getattr(proc, "ProcessId", 0) or 0),
                    "ppid": int(getattr(proc, "ParentProcessId", 0) or 0),
                    "name": name,
                    "cmdline": str(getattr(proc, "CommandLine", "") or ""),
                    "owner": owner,
                })
        finally:
            pythoncom.CoUninitialize()
    except Exception:
        return []
    return out


def _default_kill_process(pid: int) -> bool:
    """Terminate one specific PID with Win32 TerminateProcess (no shell spawn)."""
    try:
        import ctypes

        PROCESS_TERMINATE = 0x0001
        handle = ctypes.windll.kernel32.OpenProcess(PROCESS_TERMINATE, False, int(pid))
        if not handle:
            return False
        try:
            return bool(ctypes.windll.kernel32.TerminateProcess(handle, 1))
        finally:
            ctypes.windll.kernel32.CloseHandle(handle)
    except Exception:
        return False


def _has_codex_ancestor(pid: int, by_pid: dict[int, dict[str, Any]]) -> bool:
    seen: set[int] = {pid}
    cur = by_pid.get(pid)
    for _ in range(10):
        if not cur:
            return False
        ppid = int(cur.get("ppid") or 0)
        if not ppid or ppid in seen:
            return False
        seen.add(ppid)
        parent = by_pid.get(ppid)
        if not parent:
            return False
        if str(parent.get("name") or "").lower() == "codex.exe":
            return True
        cur = parent
    return False


def kill_running_command(
    command: str,
    *,
    list_processes: Callable[[], list[dict[str, Any]]] | None = None,
    kill_process: Callable[[int], Any] | None = None,
    current_user: str | None = None,
    log: Callable[[str], None] | None = None,
) -> list[int]:
    """Terminate ONLY the current user's codex-primary-runtime pwsh.exe running [command] under codex.exe.

    Never touches codex.exe, ChatGPT.exe, sandbox accounts (CodexSandboxOffline), or unrelated pwsh.exe.
    """
    raw_cmd = str(command or "").strip()
    norm_cmd = _normalize_cmd(raw_cmd)
    if not norm_cmd:
        return []
    want_user = _short_user(current_user or os.environ.get("USERNAME") or getpass.getuser())
    if not want_user:
        return []

    procs = (list_processes or _default_list_processes)()
    if not procs:
        return []
    by_pid = {int(p["pid"]): p for p in procs if isinstance(p, dict) and p.get("pid")}

    killer = kill_process or _default_kill_process
    killed: list[int] = []
    candidates = []
    for proc in procs:
        if not isinstance(proc, dict):
            continue
        pid = int(proc.get("pid") or 0)
        name = str(proc.get("name") or "").lower()
        if not pid or name != "pwsh.exe":
            continue
        cmdline = str(proc.get("cmdline") or "")
        if "codex-primary-runtime" not in cmdline.lower():
            continue
        # Never kill on a substring match or when parallel workers run identical commands.
        parts = re.split(r"\s-(?:command|c)\s+", cmdline, maxsplit=1, flags=re.I)
        if len(parts) != 2:
            continue
        script = parts[1].strip()
        if script.startswith('"') and script.endswith('"'):
            script = script[1:-1]
        if not (script == raw_cmd or script.endswith("\n" + raw_cmd)):
            continue
        owner = _short_user(str(proc.get("owner") or ""))
        if not owner or owner != want_user or owner == "codexsandboxoffline":
            continue
        if not _has_codex_ancestor(pid, by_pid):
            continue
        candidates.append(pid)
    if len(candidates) != 1:
        return []
    for pid in candidates:
        try:
            if killer(pid) is not False:
                killed.append(pid)
                if callable(log):
                    log(f"手机停止 Codex：已结束当前命令进程 pwsh.exe (PID {pid})")
        except Exception:
            continue
    return killed


# ---------------------------------------------------------------- pending cards & hook server


def _tool_step(tool_name: str, tool_input: Any) -> str:
    low = (tool_name or "").rsplit(".", 1)[-1].lower()
    if low in _HOOK_STEPS:
        return _HOOK_STEPS[low]
    if "patch" in low or "edit" in low or "write" in low:
        return "edit"
    if "search" in low:
        return "search"
    if "image" in low or "read" in low:
        return "read"
    if "bash" in low or "exec" in low or "shell" in low or "command" in low:
        return "run"
    return ""


_PATCH_FILE_RE = re.compile(r"^\*\*\*\s+(?:(?:Update|Add|Delete)\s+File|Move\s+to):\s*(.+?)\s*$", re.M)


def _parse_tool_input(tool_input: Any) -> Any:
    if isinstance(tool_input, str):
        stripped = tool_input.strip()
        if stripped.startswith("{") and stripped.endswith("}"):
            try:
                parsed = json.loads(stripped)
                if isinstance(parsed, dict):
                    return parsed
            except ValueError:
                pass
    return tool_input


def _command_text(tool_input: Any) -> str:
    parsed = _parse_tool_input(tool_input)
    if isinstance(parsed, dict):
        for key in ("command", "cmd", "script"):
            val = parsed.get(key)
            if isinstance(val, str) and val.strip():
                return val.strip()
            if isinstance(val, list) and val:
                return " ".join(str(v) for v in val if v is not None).strip()
    return ""


def _extract_patch_files(text: Any) -> list[str]:
    if not isinstance(text, str) or "*** " not in text:
        return []
    out: list[str] = []
    for match in _PATCH_FILE_RE.findall(text):
        path = str(match or "").strip()
        if path and path not in out:
            out.append(path)
    return out


def _extract_files(tool_input: Any) -> list[str]:
    parsed = _parse_tool_input(tool_input)
    files: list[str] = []

    def add(val: Any) -> None:
        if isinstance(val, str):
            text = val.strip()
            if text and text not in files:
                files.append(text)

    if isinstance(parsed, str):
        for path in _extract_patch_files(parsed):
            add(path)
        return files
    if not isinstance(parsed, dict):
        return files

    for key in ("path", "file_path", "filePath", "filepath", "target_file", "destination"):
        add(parsed.get(key))
    for key in ("paths", "files"):
        items = parsed.get(key)
        if isinstance(items, list):
            for entry in items:
                if isinstance(entry, str):
                    add(entry)
                elif isinstance(entry, dict):
                    add(entry.get("path") or entry.get("file_path") or entry.get("filePath"))
    changes = parsed.get("changes")
    if isinstance(changes, dict):
        for path in changes.keys():
            add(path)
    elif isinstance(changes, list):
        for entry in changes:
            if isinstance(entry, dict):
                add(entry.get("path") or entry.get("file_path") or entry.get("filePath"))
            elif isinstance(entry, str):
                add(entry)
    for key in ("patch", "input", "diff"):
        for path in _extract_patch_files(parsed.get(key)):
            add(path)
    return files


def _permission_reason(data: dict[str, Any] | None, tool_input: Any, cmd: str) -> str:
    parsed = _parse_tool_input(tool_input)
    candidates: list[Any] = []
    if isinstance(data, dict):
        candidates.extend((data.get("reason"), data.get("message")))
    if isinstance(parsed, dict):
        candidates.extend((parsed.get("reason"), parsed.get("description")))
    for val in candidates:
        if isinstance(val, str):
            text = val.strip()
            if text and text != cmd:
                return text[:2000]
    return ""


def _permission_cwd(data: dict[str, Any] | None, tool_input: Any) -> str:
    parsed = _parse_tool_input(tool_input)
    for source, keys in ((data, ("cwd",)), (parsed, ("workdir", "cwd"))):
        if isinstance(source, dict):
            for key in keys:
                val = source.get(key)
                if isinstance(val, str) and val.strip():
                    return val.strip()[:600]
    return ""


def _describe_permission(
    tool_name: str,
    tool_input: Any,
    data: dict[str, Any] | None = None,
) -> tuple[str, str, str, list[str], str]:
    """Return (approval_type, header, command, files, prompt) for a PermissionRequest hook."""
    parsed = _parse_tool_input(tool_input)
    base_low = (tool_name or "").rsplit(".", 1)[-1].lower()
    cmd = _command_text(parsed)
    files = _extract_files(parsed)
    reason = _permission_reason(data, parsed, cmd)

    if cmd or base_low in (
        "bash", "exec", "shell", "shell_command", "exec_command",
        "command_execution", "local_shell", "powershell", "pwsh",
    ):
        body = cmd or f"运行工具 {tool_name}"
        prompt = "\n\n".join(v for v in (reason, body) if v)
        return "command", "Codex 想运行命令", cmd, [], prompt
    if base_low in ("apply_patch", "edit", "edit_file", "write", "write_file", "patch") or files:
        body = "\n".join(files) if files else f"修改文件（{tool_name}）"
        prompt = "\n\n".join(v for v in (reason, body) if v)
        return "file", "Codex 想改文件", "", files, prompt

    summary = ""
    if isinstance(parsed, dict) and parsed:
        summary = json.dumps(parsed, ensure_ascii=False)
        if len(summary) > 500:
            summary = summary[:500] + "…"
    elif isinstance(parsed, str) and parsed.strip():
        summary = parsed.strip()[:500]
    short_tool = tool_name.split("__")[-1] if "__" in tool_name else tool_name
    header = f"Codex 想调用工具 {short_tool}" if short_tool else "Codex 请求批准"
    base = f"{tool_name}\n\n{summary}".strip() if summary else tool_name or "请确认是否允许此次操作"
    prompt = "\n\n".join(v for v in (reason, base) if v)
    return "tool", header, "", [], prompt


def _normalize_questions(tool_input: Any) -> list[dict[str, Any]]:
    tool_input = _parse_tool_input(tool_input)
    if not isinstance(tool_input, dict):
        return []
    raw_qs = tool_input.get("questions")
    if not isinstance(raw_qs, list) or not raw_qs:
        return []
    out: list[dict[str, Any]] = []
    for idx, q in enumerate(raw_qs):
        if not isinstance(q, dict):
            continue
        qid = str(q.get("id") or f"q{idx + 1}")
        question = str(q.get("question") or "").strip()
        if not question:
            continue
        options = []
        for opt in q.get("options") or []:
            if isinstance(opt, dict) and isinstance(opt.get("label"), str):
                options.append({
                    "label": opt["label"],
                    "description": str(opt.get("description") or ""),
                })
        out.append({
            "id": qid,
            "header": str(q.get("header") or ""),
            "question": question,
            "options": options,
            "isOther": bool(q.get("isOther", True)),
            "isMultiple": bool(q.get("isMultiple", q.get("multiSelect", False))),
            "isSecret": bool(q.get("isSecret", False)),
        })
    return out


def _card_revision(answers: dict[str, Any]) -> str:
    return hashlib.sha256(json.dumps(answers, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:16]


def _approval_card_revision(card: dict[str, Any]) -> str:
    return _card_revision({
        "id": card.get("id") or "",
        "turn_id": card.get("turn_id") or "",
        "approval_type": card.get("approval_type") or "",
        "tool_name": card.get("tool_name") or "",
        "reason": card.get("reason") or "",
        "command": card.get("command") or "",
        "cwd": card.get("cwd") or "",
        "files": card.get("files") or [],
        "choices": card.get("choices") or [],
    })


def _question_card_revision(card: dict[str, Any]) -> str:
    return _card_revision({
        "id": card.get("id") or "",
        "turn_id": card.get("turn_id") or "",
        "questions": card.get("questions") or [],
    })


def _answer_fingerprint(body: dict[str, Any]) -> str:
    return hashlib.sha256(
        json.dumps(
            {
                "question_id": body.get("question_id"),
                "answers": body.get("answers"),
                "decision": body.get("decision"),
                "answer_revision": body.get("answer_revision"),
                "turn_id": body.get("turn_id"),
                "expected_turn": body.get("expected_turn"),
            },
            sort_keys=True,
            ensure_ascii=False,
        ).encode("utf-8")
    ).hexdigest()


def _control_error(
    message: str,
    status: int = 409,
    code: str = "",
    *,
    not_submitted: bool = True,
) -> codex_control.ControlError:
    exc = codex_control.ControlError(message, status=status, code=code)
    exc.not_submitted = not_submitted
    return exc


def _is_pipe_disconnected(handle) -> bool:
    try:
        import pywintypes
        import win32pipe

        win32pipe.PeekNamedPipe(handle, 0)
        return False
    except pywintypes.error as exc:
        # 109=ERROR_BROKEN_PIPE, 232=ERROR_NO_DATA, 233=ERROR_PIPE_NOT_CONNECTED
        return exc.winerror in (109, 232, 233)
    except Exception:
        return False


class _PendingHook:
    def __init__(
        self,
        *,
        tid: str,
        kind: str,
        card: dict[str, Any],
        tool_use_id: str = "",
        pipe_closed: Callable[[], bool] | None = None,
        needs_pipe_confirm: bool = False,
    ) -> None:
        self.tid = tid
        self.kind = kind  # "approval" | "native"
        self.card = card
        self.tool_use_id = tool_use_id
        self.pipe_closed = pipe_closed
        self.needs_pipe_confirm = needs_pipe_confirm
        self.done = threading.Event()
        self.delivered_event = threading.Event()
        self.delivered: bool | None = None
        self.delivery_error: str = ""
        self.decision: str | None = None           # "allow" | "deny" (for approval)
        self.answers: dict[str, list[str]] | None = None  # for request_user_input
        self.cancelled = False

    def mark_delivered(self, ok: bool, error: str = "") -> None:
        if self.delivered is None:
            self.delivered = bool(ok)
            self.delivery_error = error
        self.delivered_event.set()


def _current_user_security_attributes():
    import ntsecuritycon
    import win32api
    import win32security

    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32security.TOKEN_QUERY)
    try:
        user_sid = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
    finally:
        token.Close()
    sd = win32security.SECURITY_DESCRIPTOR()
    dacl = win32security.ACL()
    access = getattr(ntsecuritycon, "FILE_ALL_ACCESS", 0x001F01FF)
    dacl.AddAccessAllowedAce(win32security.ACL_REVISION, access, user_sid)
    sd.SetSecurityDescriptorDacl(1, dacl, 0)
    sa = win32security.SECURITY_ATTRIBUTES()
    sa.SECURITY_DESCRIPTOR = sd
    return sa


def _read_pipe_exact(handle, count: int) -> bytes | None:
    import pywintypes
    import win32event
    import win32file

    buf = bytearray()
    while len(buf) < count:
        ov = pywintypes.OVERLAPPED()
        ov.hEvent = win32event.CreateEvent(None, True, False, None)
        read_buf = win32file.AllocateReadBuffer(count - len(buf))
        try:
            try:
                rc, _ = win32file.ReadFile(handle, read_buf, ov)
                if rc not in (0, 997):  # 0=completed, 997=ERROR_IO_PENDING
                    return None
            except pywintypes.error as exc:
                if exc.winerror != 997:
                    return None
            got = win32file.GetOverlappedResult(handle, ov, True)
            if got <= 0:
                return None
            buf.extend(bytes(read_buf[:got]))
        except Exception:
            return None
        finally:
            ov.hEvent.Close()
    return bytes(buf)


def _write_pipe_all(handle, data: bytes) -> bool:
    import pywintypes
    import win32event
    import win32file

    ov = pywintypes.OVERLAPPED()
    ov.hEvent = win32event.CreateEvent(None, True, False, None)
    try:
        try:
            win32file.WriteFile(handle, data, ov)
        except pywintypes.error as exc:
            if exc.winerror != 997:
                return False
        win32file.GetOverlappedResult(handle, ov, True)
        return True
    except Exception:
        return False
    finally:
        ov.hEvent.Close()


class CodexHookServer:
    """In-process hook coordinator and Windows named-pipe server for Codex 26.1117+."""

    def __init__(
        self,
        *,
        pipe_name: str | None = None,
        codex_home: Path | None = None,
        pop_queued: Callable[[str], dict[str, Any] | None] | None = None,
        has_queued: Callable[[str], bool] | None = None,
        on_env: Callable[[str, str, dict], None] | None = None,
        on_change: Callable[[str], None] | None = None,
        on_waiting: Callable[[str, dict[str, Any]], None] | None = None,
        on_progress: Callable[[str, dict[str, Any]], None] | None = None,
        list_processes: Callable[[], list[dict[str, Any]]] | None = None,
        kill_process: Callable[[int], Any] | None = None,
        current_user: str | None = None,
        clock: Callable[[], float] = time.monotonic,
        approval_timeout: float = APPROVAL_HOLD_SECONDS,
        hook_timeout: float = PERMISSION_HOOK_TIMEOUT_SECONDS,
        approval_margin: float = APPROVAL_SAFETY_MARGIN_SECONDS,
        away_seconds: float = AWAY_SECONDS,
        input_ticks: Callable[[], tuple[int, int] | None] | None = None,
        foreground_pid: Callable[[], int | None] | None = None,
        own_pids: set[int] | frozenset[int] | None = None,
        hold_poll: float = HOLD_POLL_SECONDS,
        question_timeout: float = QUESTION_TIMEOUT_SECONDS,
        watch_window: float = WATCH_WINDOW_SECONDS,
        log: Callable[[str], None] | None = None,
    ) -> None:
        self.pipe_name = pipe_name or default_pipe_name()
        self.codex_home = Path(codex_home) if codex_home is not None else None
        self._pop_queued = pop_queued
        self._has_queued = has_queued
        self._on_env = on_env
        self._env_seen = set()
        self._on_change = on_change
        self._on_waiting = on_waiting
        self._on_progress = on_progress
        self._list_processes = list_processes
        self._kill_process = kill_process
        self._current_user = current_user
        self._clock = clock
        self._input_ticks = input_ticks or windows_input_ticks
        self._foreground_pid = foreground_pid or windows_foreground_pid
        # 遥应's windows: this process, or the desktop app that started it (the installed app runs this server in its
        # `--serve` child, and the console window in the parent).
        self._own_pids = frozenset(own_pids) if own_pids is not None else frozenset({os.getpid(), os.getppid()})
        self.approval_timeout = approval_timeout
        self.hook_timeout = hook_timeout
        self.approval_margin = approval_margin
        self.away_seconds = away_seconds
        self.hold_poll = max(0.01, float(hold_poll))
        self.question_timeout = question_timeout
        self.delivery_confirm_timeout = DELIVERY_CONFIRM_TIMEOUT_SECONDS
        self.watch_window = watch_window
        self.log = log

        self.enabled = True
        self.auto_install_enabled = False
        self.installed_once = False

        self._lock = threading.RLock()
        self._last_view: dict[str, float] = {}
        self._phone_turns: set[str] = set()
        self._stop_flags: dict[str, tuple[str, float]] = {}
        self._active_commands: dict[str, dict[str, Any]] = {}
        self._pending: dict[str, _PendingHook] = {}
        self._answered_requests: dict[str, tuple[str, str, dict[str, Any]]] = {}
        self._inflight_requests: dict[str, tuple[str, str, threading.Event, dict[str, Any]]] = {}
        self._progress: dict[str, list[dict[str, Any]]] = {}
        self._waiters: dict[str, list[threading.Event]] = {}
        self._trust_cache: tuple[int, float, str] | None = None

        self._stop_event = threading.Event()
        self._win_stop_event = None
        self._accept_thread: threading.Thread | None = None

    def _log(self, text: str) -> None:
        if callable(self.log):
            try:
                self.log(text)
            except Exception:
                pass

    def _notify_change(self, tid: str) -> None:
        with self._lock:
            waiters = list(self._waiters.get(tid) or [])
        for ev in waiters:
            ev.set()
        if callable(self._on_change):
            try:
                self._on_change(tid)
            except Exception:
                pass

    # -- lifecycle & installation

    def start(self) -> None:
        with self._lock:
            if self._accept_thread is not None and self._accept_thread.is_alive():
                return
            self._stop_event.clear()
            import win32event
            self._win_stop_event = win32event.CreateEvent(None, True, False, None)
            self._accept_thread = threading.Thread(
                target=self._accept_loop, name="codex-hook-pipe-server", daemon=True
            )
            self._accept_thread.start()

    def close(self) -> None:
        self._stop_event.set()
        with self._lock:
            for pending in list(self._pending.values()):
                pending.cancelled = True
                pending.done.set()
                pending.mark_delivered(False, "server_closed")
            for waiters in self._waiters.values():
                for ev in waiters:
                    ev.set()
        if self._win_stop_event is not None:
            try:
                import win32event
                win32event.SetEvent(self._win_stop_event)
            except Exception:
                pass
        thread = self._accept_thread
        if thread is not None and thread.is_alive() and thread is not threading.current_thread():
            thread.join(timeout=3.0)
        if self._win_stop_event is not None:
            try:
                self._win_stop_event.Close()
            except Exception:
                pass
            self._win_stop_event = None

    def ensure_installed(self, exe_path: Path | str | None = None) -> bool:
        if not self.enabled:
            return False
        exe = Path(exe_path) if exe_path is not None else hook_executable()
        if exe is None or not exe.is_file():
            return False
        written = install_hooks(exe, codex_home=self.codex_home, log=self._log)
        self.installed_once = True
        self._trust_cache = None
        return written

    def trust_status(self, *, fresh: bool = False) -> str:
        if not self.enabled:
            return "not_installed"
        now = self._clock()
        with _TRUST_CACHE_LOCK:
            epoch = _TRUST_CACHE_EPOCH
        cached = self._trust_cache
        if (
            not fresh
            and cached is not None
            and len(cached) == 3
            and cached[0] == epoch
            and now - cached[1] < TRUST_CACHE_TTL
        ):
            return cached[2]
        status = read_trust_status(codex_home=self.codex_home, force=True)
        self._trust_cache = (epoch, now, status)
        return status

    def is_trusted(self, *, fresh: bool = False) -> bool:
        return self.trust_status(fresh=fresh) == "enabled"

    def is_event_trusted(self, event: str, *, fresh: bool = False) -> bool:
        if not self.enabled:
            return False
        if not fresh and self.is_trusted(fresh=False):
            return True
        return read_event_trust_status(event, codex_home=self.codex_home) == "enabled"

    def has_pending(self, tid: str, qid: str) -> bool:
        with self._lock:
            pending = self._pending.get(qid)
            return pending is not None and pending.tid == tid and not pending.done.is_set()

    # -- phone activity & observation

    def note_phone_viewing(self, tid: str) -> None:
        if tid:
            with self._lock:
                self._last_view[tid] = self._clock()

    def note_phone_turn(self, tid: str) -> None:
        if tid:
            with self._lock:
                self._phone_turns.add(tid)
                self._stop_flags.pop(tid, None)

    def is_watching(self, tid: str) -> bool:
        if not tid:
            return False
        now = self._clock()
        with self._lock:
            if tid in self._phone_turns:
                return True
            last = self._last_view.get(tid)
            return last is not None and (now - last) <= self.watch_window

    # -- is anyone at this PC? (11-24 night: hold approvals for a phone when the desk is empty)

    def desktop_input_ticks(self) -> tuple[int, int] | None:
        """(now tick, last keyboard/mouse input tick) from the replaceable reader; None when unknown."""
        try:
            ticks = self._input_ticks()
        except Exception:
            return None
        if not isinstance(ticks, (tuple, list)) or len(ticks) != 2:
            return None
        return int(ticks[0]), int(ticks[1])

    def is_desktop_away(self) -> bool:
        """True when nobody touched the keyboard/mouse for away_seconds; False when Windows cannot say."""
        idle = idle_seconds(self.desktop_input_ticks())
        return idle is not None and idle >= self.away_seconds

    def is_teleply_in_front(self) -> bool:
        """True when the window in front is 遥应's own (its console); False for any other program or when unknown."""
        try:
            pid = self._foreground_pid()
        except Exception:
            return False
        return bool(pid) and pid in self._own_pids

    def desktop_input_since(self, start: tuple[int, int] | None) -> bool:
        """True when keyboard/mouse input came after [start] (the ticks taken when a hold began)."""
        if start is None:
            return False
        current = self.desktop_input_ticks()
        if current is None:
            return False
        delta = (current[1] - start[1]) & 0xFFFFFFFF
        return 0 < delta < 0x80000000

    def _approval_hold_limit(self) -> float:
        """Seconds to hold one PermissionRequest: never past the hook timeout minus the safety margin."""
        return max(0.0, min(float(self.approval_timeout), float(self.hook_timeout) - float(self.approval_margin)))

    def wait_change(self, tid: str, timeout: float) -> bool:
        ev = threading.Event()
        with self._lock:
            self._waiters.setdefault(tid, []).append(ev)
        try:
            return ev.wait(timeout)
        finally:
            with self._lock:
                items = self._waiters.get(tid)
                if items and ev in items:
                    items.remove(ev)
                    if not items:
                        self._waiters.pop(tid, None)

    def latest_progress(self, tid: str) -> dict[str, Any] | None:
        with self._lock:
            items = self._progress.get(tid)
            return dict(items[-1]) if items else None

    def latest_progress_step(self, tid: str) -> str:
        latest = self.latest_progress(tid)
        if not latest or latest.get("event") == "Stop":
            return ""
        return str(latest.get("step") or "")

    def progress_history(self, tid: str) -> list[dict[str, Any]]:
        with self._lock:
            return [dict(v) for v in self._progress.get(tid, [])]

    def pending_cards(self, tid: str) -> list[dict[str, Any]]:
        pruned = False
        with self._lock:
            out = []
            for cid, item in list(self._pending.items()):
                if item.tid != tid or item.done.is_set():
                    continue
                if callable(item.pipe_closed) and item.pipe_closed():
                    item.cancelled = True
                    item.done.set()
                    item.mark_delivered(False, "hook_disconnected")
                    self._pending.pop(cid, None)
                    pruned = True
                    continue
                out.append(dict(item.card))
        if pruned:
            self._notify_change(tid)
        return out

    def _cancel_stale_pending(
        self,
        tid: str,
        *,
        keep_turn_id: str = "",
        match_turn_id: str = "",
        reason: str = "turn_ended",
    ) -> bool:
        changed = False
        with self._lock:
            for cid, pending in list(self._pending.items()):
                if pending.tid != tid or pending.done.is_set():
                    continue
                card_turn = str(pending.card.get("turn_id") or "")
                should_cancel = False
                if keep_turn_id:
                    should_cancel = bool(card_turn and card_turn != keep_turn_id)
                elif match_turn_id:
                    should_cancel = card_turn in ("", match_turn_id)
                else:
                    should_cancel = True
                if should_cancel:
                    pending.cancelled = True
                    pending.done.set()
                    pending.mark_delivered(False, reason)
                    self._pending.pop(cid, None)
                    changed = True
        return changed

    # -- phone actions (stop, approve, answer)

    def _stopping(self, tid, turn_id):
        entry = self._stop_flags.get(tid)
        if not entry:
            return False
        expected, deadline = entry
        if self._clock() > deadline or (expected and turn_id and expected != turn_id):
            self._stop_flags.pop(tid, None)
            return False
        return True

    def request_stop(self, tid: str, *, turn_id: str = "") -> dict[str, Any]:
        with self._lock:
            active_cmd = dict(self._active_commands[tid]) if tid in self._active_commands else None
            if turn_id and active_cmd and active_cmd.get("turn_id") != turn_id:
                active_cmd = None
            self._stop_flags[tid] = (turn_id or (active_cmd or {}).get("turn_id", ""), self._clock() + 600)
            # Unblock any waiting approval/question on this thread
            for pending in list(self._pending.values()):
                if (pending.tid == tid and not pending.done.is_set() and
                        (not turn_id or pending.card.get("turn_id") in (None, "", turn_id))):
                    pending.cancelled = True
                    pending.done.set()
                    pending.mark_delivered(False, "turn_stopped")
        killed: list[int] = []
        if active_cmd and active_cmd.get("command"):
            killed = kill_running_command(
                active_cmd["command"],
                list_processes=self._list_processes,
                kill_process=self._kill_process,
                current_user=self._current_user,
                log=self._log,
            )
        self._notify_change(tid)
        return {
            "ok": True,
            "accepted": True,
            "turn_id": turn_id or (active_cmd.get("turn_id") if active_cmd else ""),
            "killed": bool(killed),
            "killed_pids": killed,
            "text": "已结束当前命令并请求停止" if killed else "已请求停止，等待当前步骤结束后停下",
        }

    def kill_command(self, tid: str, *, turn_id: str = "") -> dict[str, Any]:
        """End ONLY the running command; this turn continues and the phone's words go in right after."""
        with self._lock:
            active_cmd = dict(self._active_commands[tid]) if tid in self._active_commands else None
        killed: list[int] = []
        if active_cmd and active_cmd.get("command"):
            killed = kill_running_command(
                active_cmd["command"],
                list_processes=self._list_processes,
                kill_process=self._kill_process,
                current_user=self._current_user,
                log=self._log,
            )
        return {
            "ok": bool(killed),
            "killed": bool(killed),
            "killed_pids": killed,
            "turn_id": turn_id or (active_cmd.get("turn_id") if active_cmd else ""),
            "text": (
                "已结束当前命令，这一轮继续；你的话马上交给 Codex"
                if killed
                else "没找到这条命令的进程，可能已经结束了；请刷新后看看"
            ),
        }

    def submit_answer(self, tid: str, body: dict[str, Any]) -> dict[str, Any]:
        if not isinstance(body, dict):
            raise _control_error("答复内容格式无效", 400, code="invalid_answer", not_submitted=True)
        body_tid = str(body.get("id") or "").strip()
        if body_tid and body_tid != tid:
            raise _control_error("对话编号不匹配，请刷新后再审批", 409, code="thread_mismatch", not_submitted=True)
        qid = str(body.get("question_id") or "")
        rid = str(body.get("request_id") or "").strip()
        raw_answers = body.get("answers")
        fingerprint = _answer_fingerprint(body)

        inflight_wait: tuple[threading.Event, dict[str, Any]] | None = None
        inflight_state: dict[str, Any] | None = None
        inflight_event: threading.Event | None = None
        pending: _PendingHook | None = None
        response: dict[str, Any] | None = None
        pruned_disconnected = False

        with self._lock:
            if rid:
                answered = self._answered_requests.get(rid)
                if answered is not None:
                    prev_tid, prev_fp, prev_res = answered
                    if prev_tid != tid or prev_fp != fingerprint:
                        raise _control_error("请求编号已用于其他内容", 409, code="request_id_conflict", not_submitted=True)
                    return dict(prev_res)
                inflight = self._inflight_requests.get(rid)
                if inflight is not None:
                    inf_tid, inf_fp, inf_ev, inf_box = inflight
                    if inf_tid != tid or inf_fp != fingerprint:
                        raise _control_error("请求编号已用于其他内容", 409, code="request_id_conflict", not_submitted=True)
                    inflight_wait = (inf_ev, inf_box)

            if inflight_wait is None:
                pending = self._pending.get(qid)
                if pending is None or pending.tid != tid or pending.done.is_set():
                    raise _control_error("这个问题已回答或已失效，请刷新", 409, code="pending_expired", not_submitted=True)
                if callable(pending.pipe_closed) and pending.pipe_closed():
                    pending.cancelled = True
                    pending.done.set()
                    pending.mark_delivered(False, "hook_disconnected")
                    self._pending.pop(qid, None)
                    pruned_disconnected = True
                else:
                    card_turn = str(pending.card.get("turn_id") or "")
                    expected_turn = str(body.get("turn_id") or body.get("expected_turn") or "").strip()
                    if expected_turn and card_turn and expected_turn != card_turn:
                        raise _control_error("当前轮次已变化，请刷新后再审批", 409, code="turn_changed", not_submitted=True)
                    expected_rev = pending.card.get("answer_revision") or _card_revision({})
                    if "answer_revision" in body and body.get("answer_revision") != expected_rev:
                        raise _control_error("答案已在其他设备更新，请刷新核对后再修改", 409, code="revision_mismatch", not_submitted=True)

                    if pending.kind == "approval":
                        if pending.card.get("answerable") is False:
                            raise _control_error("这一项需要在电脑上的 Codex 里处理", 409, code="answer_in_vendor_app", not_submitted=True)
                        decision = self._parse_approval_decision(raw_answers, body)
                        pending.decision = decision
                        response = {
                            "ok": True,
                            "accepted": True,
                            "delivery_state": "accepted",
                            "request_id": rid,
                            "text": "已允许本次操作" if decision == "allow" else "已拒绝本次操作",
                            "evidence": {"source": "codex_hook_approval"},
                        }
                    else:
                        qs = pending.card.get("questions") or []
                        answers = raw_answers if isinstance(raw_answers, dict) else None
                        if answers is None or set(answers.keys()) != {str(q["id"]) for q in qs}:
                            raise _control_error("请回答所有问题", 400, code="invalid_answer", not_submitted=True)
                        cleaned_answers: dict[str, list[str]] = {}
                        for q in qs:
                            vals = answers.get(str(q["id"]))
                            if (
                                not isinstance(vals, list)
                                or not vals
                                or any(not isinstance(v, str) or not v.strip() or len(v) > 8000 for v in vals)
                            ):
                                raise _control_error("答案不能为空或过长", 400, code="invalid_answer", not_submitted=True)
                            if not q.get("isMultiple") and len(vals) != 1:
                                raise _control_error("这个问题只允许选择一项", 400, code="invalid_answer", not_submitted=True)
                            cleaned_answers[str(q["id"])] = [v.strip() for v in vals]
                        pending.answers = cleaned_answers
                        response = {
                            "ok": True,
                            "accepted": True,
                            "delivery_state": "accepted",
                            "request_id": rid,
                            "text": "答案已交给 Codex",
                            "evidence": {"source": "codex_hook_answer"},
                        }

                    if rid:
                        inflight_event = threading.Event()
                        inflight_state = {}
                        self._inflight_requests[rid] = (tid, fingerprint, inflight_event, inflight_state)
                    pending.done.set()

        if pruned_disconnected:
            self._notify_change(tid)
            raise _control_error(
                "Codex 审批连接已断开，请刷新并检查电脑上的 Codex",
                409,
                code="hook_disconnected",
                not_submitted=True,
            )

        if inflight_wait is not None:
            wait_ev, box = inflight_wait
            wait_ev.wait(max(0.5, float(self.delivery_confirm_timeout) + 1.0))
            if "error" in box:
                raise box["error"]
            if "result" in box:
                return dict(box["result"])
            raise _control_error(
                "上次答复结果仍待核对，请刷新检查电脑上的 Codex",
                409,
                code="answer_unconfirmed",
                not_submitted=False,
            )

        assert pending is not None and response is not None
        delivery_err: codex_control.ControlError | None = None
        try:
            if pending.needs_pipe_confirm:
                confirmed = pending.delivered_event.wait(max(0.1, float(self.delivery_confirm_timeout)))
                if not confirmed:
                    delivery_err = _control_error(
                        "Codex 钩子回复超时，审批结果未确认，请刷新核对；不会自动重试",
                        504,
                        code="hook_confirm_timeout",
                        not_submitted=False,
                    )
                elif pending.delivered is not True:
                    delivery_err = _control_error(
                        "Codex 审批连接已断开，此次审批未确认送达，请刷新并检查电脑上的 Codex",
                        409,
                        code=pending.delivery_error or "hook_disconnected",
                        not_submitted=False,
                    )
            if delivery_err is not None:
                if inflight_state is not None:
                    inflight_state["error"] = delivery_err
                raise delivery_err
            if rid:
                with self._lock:
                    self._answered_requests[rid] = (tid, fingerprint, dict(response))
                    if len(self._answered_requests) > 256:
                        self._answered_requests.pop(next(iter(self._answered_requests)))
            if inflight_state is not None:
                inflight_state["result"] = dict(response)
            self._notify_change(tid)
            return response
        finally:
            if rid and inflight_event is not None:
                with self._lock:
                    cur = self._inflight_requests.get(rid)
                    if cur is not None and cur[2] is inflight_event:
                        self._inflight_requests.pop(rid, None)
                inflight_event.set()

    def _parse_approval_decision(self, answers: Any, body: dict[str, Any]) -> str:
        raw = None
        if answers is not None and not isinstance(answers, dict):
            raise _control_error("请选择「允许一次」或「拒绝」", 400, code="invalid_decision", not_submitted=True)
        if isinstance(answers, dict) and answers:
            if set(answers.keys()) != {"decision"}:
                raise _control_error("请选择「允许一次」或「拒绝」", 400, code="invalid_decision", not_submitted=True)
            vals = answers.get("decision")
            if isinstance(vals, list) and len(vals) == 1 and isinstance(vals[0], str):
                raw = vals[0].strip()
        elif isinstance(body.get("decision"), str):
            raw = body["decision"].strip()
        if raw in ("允许一次", "accept", "allow"):
            return "allow"
        if raw in ("拒绝", "decline", "deny"):
            return "deny"
        raise _control_error("请选择「允许一次」或「拒绝」", 400, code="invalid_decision", not_submitted=True)

    # -- hook event core

    def _record_progress(self, tid: str, event: str, payload: dict[str, Any]) -> None:
        tool_name = str(payload.get("tool_name") or "")
        tool_input = payload.get("tool_input")
        cmd = _command_text(tool_input)
        step = "" if event == "Stop" else _tool_step(tool_name, tool_input)
        rec = {
            "event": event,
            "tool": tool_name,
            "command": cmd[:80],
            "step": step,
            "turn_id": str(payload.get("turn_id") or ""),
            "time": int(time.time() * 1000),
        }
        with self._lock:
            items = self._progress.setdefault(tid, [])
            items.append(rec)
            if len(items) > MAX_PROGRESS_EVENTS:
                del items[:-MAX_PROGRESS_EVENTS]
        self._notify_change(tid)
        if callable(self._on_progress):
            try:
                self._on_progress(tid, rec)
            except Exception:
                pass

    def _record_env(self, payload, env):
        if not self._on_env or not isinstance(env, dict):
            return
        for field in ('thread_id', 'session_id'):
            value = payload.get(field)
            if isinstance(value, str) and 0 < len(value.strip()) <= 256:
                tid = value.strip()
                break
        else:
            return
        allowed = ('ANTIGRAVITY_CONVERSATION_ID', 'DSH_SESSION_ID', 'CLAUDE_SESSION_ID', 'TELEPLY_PARENT_CONVERSATION')
        parents = {k: env[k].strip() for k in allowed if isinstance(env.get(k), str) and env[k].strip()}
        if not parents:
            return
        with self._lock:
            if tid in self._env_seen:
                return
            self._env_seen.add(tid)
        try:
            self._on_env('codex', tid, parents)
        except Exception:
            with self._lock:
                self._env_seen.discard(tid)

    def handle_event(self, event_name: str, payload: dict[str, Any] | None) -> str:
        """Process one Codex hook event and return the exact stdout string to print."""
        return self._handle_event_internal(event_name, payload)

    def _handle_event_internal(
        self,
        event_name: str,
        payload: dict[str, Any] | None,
        *,
        pipe_closed: Callable[[], bool] | None = None,
        needs_pipe_confirm: bool = False,
        created_pending: list[_PendingHook] | None = None,
    ) -> str:
        data = payload if isinstance(payload, dict) else {}
        event = _normalize_event_name(event_name or data.get("hook_event_name") or "")
        is_stop = event.lower() == "stop"

        if not self.enabled:
            return "{}" if is_stop else ""

        tid = str(data.get("session_id") or data.get("thread_id") or "").strip()
        if not tid:
            return "{}" if is_stop else ""

        turn_id = str(data.get("turn_id") or "").strip()
        watching = self.is_watching(tid)
        with self._lock:
            has_stop = self._stopping(tid, turn_id)
        has_queue = bool(callable(self._has_queued) and self._has_queued(tid))

        # An approval on a PC nobody is sitting at still belongs to the phone: hold it there. Every
        # other event keeps the instant empty reply when the phone is not looking.
        if event == "PermissionRequest" and not watching and not has_stop and self.is_desktop_away():
            self._log("Codex 批准：电脑前没人，先把这次批准交给手机，一直等")
            return self._handle_permission_request(
                tid,
                turn_id,
                data,
                watching=False,
                away=True,
                pipe_closed=pipe_closed,
                needs_pipe_confirm=needs_pipe_confirm,
                created_pending=created_pending,
            )
        # 12-17: the person is in 遥应's console (even on another conversation): the card waits there, with buttons.
        if event == "PermissionRequest" and not watching and not has_stop and self.is_teleply_in_front():
            self._log("Codex 批准：遥应窗口在最前面，批准框留在遥应里")
            return self._handle_permission_request(
                tid,
                turn_id,
                data,
                watching=False,
                console=True,
                pipe_closed=pipe_closed,
                needs_pipe_confirm=needs_pipe_confirm,
                created_pending=created_pending,
            )
        # Fast path: thread is not watched, not stopped, and has no queued messages -> instant empty.
        if not watching and not has_stop and not has_queue:
            return "{}" if is_stop else ""

        if event == "PreToolUse":
            return self._handle_pre_tool_use(
                tid,
                turn_id,
                data,
                watching=watching,
                pipe_closed=pipe_closed,
                needs_pipe_confirm=needs_pipe_confirm,
                created_pending=created_pending,
            )
        if event == "PermissionRequest":
            return self._handle_permission_request(
                tid,
                turn_id,
                data,
                watching=watching,
                pipe_closed=pipe_closed,
                needs_pipe_confirm=needs_pipe_confirm,
                created_pending=created_pending,
            )
        if is_stop:
            return self._handle_stop(tid, data)
        return ""

    def _handle_pre_tool_use(
        self,
        tid: str,
        turn_id: str,
        data: dict[str, Any],
        *,
        watching: bool,
        pipe_closed: Callable[[], bool] | None = None,
        needs_pipe_confirm: bool = False,
        created_pending: list[_PendingHook] | None = None,
    ) -> str:
        tool_name = str(data.get("tool_name") or "")
        tool_input = data.get("tool_input")

        if turn_id and self._cancel_stale_pending(tid, keep_turn_id=turn_id, reason="turn_changed"):
            self._notify_change(tid)

        if watching:
            self._record_progress(tid, "PreToolUse", data)

        with self._lock:
            if self._stopping(tid, turn_id):
                return json.dumps({
                    "hookSpecificOutput": {
                        "hookEventName": "PreToolUse",
                        "permissionDecision": "deny",
                        "permissionDecisionReason": STOP_DENY_REASON,
                    }
                }, ensure_ascii=False)

        # Intercept request_user_input when phone is watching
        if tool_name.rsplit(".", 1)[-1] == "request_user_input":
            if not watching:
                return ""
            questions = _normalize_questions(tool_input)
            if not questions:
                return ""
            req_id = secrets.token_hex(8)
            card_id = f"native:{turn_id or 'active'}:{req_id}"
            card = {
                "id": card_id,
                "request_id": req_id,
                "kind": "native",
                "turn_id": turn_id or None,
                "questions": questions,
                "status": "pending",
                "editable": False,
            }
            card["answer_revision"] = _question_card_revision(card)
            tool_use_id = str(data.get("tool_use_id") or data.get("call_id") or "").strip()
            pending = _PendingHook(
                tid=tid,
                kind="native",
                card=card,
                tool_use_id=tool_use_id,
                pipe_closed=pipe_closed,
                needs_pipe_confirm=needs_pipe_confirm,
            )
            if created_pending is not None:
                created_pending.append(pending)
            with self._lock:
                self._pending[card_id] = pending
            self._notify_change(tid)
            if callable(self._on_waiting):
                try:
                    self._on_waiting(tid, card)
                except Exception:
                    pass
            deadline = time.monotonic() + float(self.question_timeout)
            answered = False
            cancel_reason = "timeout"
            try:
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        break
                    if pending.done.wait(min(self.hold_poll, remaining)):
                        answered = True
                        break
                    if callable(pipe_closed) and pipe_closed():
                        cancel_reason = "hook_disconnected"
                        break
            finally:
                with self._lock:
                    if pending.done.is_set() and not pending.cancelled and pending.answers:
                        answered = True
                    else:
                        pending.cancelled = True
                        pending.done.set()
                        pending.mark_delivered(False, cancel_reason)
                    self._pending.pop(card_id, None)
                self._notify_change(tid)
            if not answered or pending.cancelled or not pending.answers:
                return ""
            if not pending.needs_pipe_confirm:
                pending.mark_delivered(True)
            parts = []
            for q in questions:
                qid = str(q["id"])
                vals = pending.answers.get(qid) or []
                parts.append(f"{qid}={'、'.join(vals)}")
            reason = f"用户在手机上回答了：{'；'.join(parts)}。按这个继续，不要再问。"
            return json.dumps({
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason,
                }
            }, ensure_ascii=False)

        # Record running command so immediate stop can locate its pwsh.exe under Full Access
        cmd = _command_text(tool_input)
        if cmd:
            with self._lock:
                self._active_commands[tid] = {
                    "command": cmd,
                    "started_at": self._clock(),
                    "turn_id": turn_id,
                    "permission_mode": str(data.get("permission_mode") or ""),
                }
        return ""

    def _handle_permission_request(
        self,
        tid: str,
        turn_id: str,
        data: dict[str, Any],
        *,
        watching: bool,
        away: bool = False,
        console: bool = False,
        pipe_closed: Callable[[], bool] | None = None,
        needs_pipe_confirm: bool = False,
        created_pending: list[_PendingHook] | None = None,
    ) -> str:
        """Hold one approval for the phone or 遥应's console: while one watches, while the PC's desk is empty, or
        while 遥应's own window is in front.

        Waiting ends on an answer from 遥应, on new keyboard/mouse input at the PC while another program's window is
        in front (the desktop dialog comes out at once; input into 遥应's own window keeps the card here, 12-17),
        when the hook pipe disconnects, when the turn is stopped, or APPROVAL_SAFETY_MARGIN_SECONDS before Codex's
        hook timeout. Nothing here ever answers on its own.
        """
        with self._lock:
            if self._stopping(tid, turn_id):
                return json.dumps({
                    "hookSpecificOutput": {
                        "hookEventName": "PermissionRequest",
                        "decision": {"behavior": "deny", "message": "用户在手机上已停止这一轮。"},
                    }
                }, ensure_ascii=False)
        if not watching and not away and not console:
            return ""
        if turn_id and self._cancel_stale_pending(tid, keep_turn_id=turn_id, reason="turn_changed"):
            self._notify_change(tid)
        tool_name = str(data.get("tool_name") or "")
        tool_input = data.get("tool_input")
        tool_use_id = str(data.get("tool_use_id") or data.get("call_id") or "").strip()
        if tool_use_id:
            with self._lock:
                for cid, existing in list(self._pending.items()):
                    if existing.tid == tid and existing.kind == "approval" and existing.tool_use_id == tool_use_id and not existing.done.is_set():
                        if callable(existing.pipe_closed) and existing.pipe_closed():
                            existing.cancelled = True
                            existing.done.set()
                            existing.mark_delivered(False, "hook_disconnected")
                            self._pending.pop(cid, None)
                        else:
                            self._log("Codex 批准：收到重复的同一 tool_use_id 审批请求，忽略重复项")
                            return ""

        approval_type, header, cmd, files, prompt = _describe_permission(tool_name, tool_input, data)
        reason = _permission_reason(data, tool_input, cmd)
        cwd = _permission_cwd(data, tool_input)
        req_id = secrets.token_hex(8)
        card_id = f"approval:{turn_id or 'active'}:{req_id}"
        card: dict[str, Any] = {
            "id": card_id,
            "request_id": req_id,
            "kind": "approval",
            "turn_id": turn_id or None,
            "status": "pending",
            "approval_type": approval_type,
            "tool_name": tool_name,
            "reason": reason,
            "command": cmd,
            "cwd": cwd,
            "files": files,
            "answerable": True,
            "question": prompt,
            "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
            "questions": [{
                "id": "decision",
                "header": header,
                "question": prompt,
                "options": [{"label": "允许一次"}, {"label": "拒绝"}],
                "isOther": False,
            }],
            "editable": False,
        }
        card["answer_revision"] = _approval_card_revision(card)
        hold_start = self.desktop_input_ticks()
        pending = _PendingHook(
            tid=tid,
            kind="approval",
            card=card,
            tool_use_id=tool_use_id,
            pipe_closed=pipe_closed,
            needs_pipe_confirm=needs_pipe_confirm,
        )
        if created_pending is not None:
            created_pending.append(pending)
        with self._lock:
            self._pending[card_id] = pending
        self._notify_change(tid)
        if callable(self._on_waiting):
            try:
                self._on_waiting(tid, card)
            except Exception:
                pass
        # The hold is timed on the real clock (the thread really waits); self._clock only decides watching.
        deadline = time.monotonic() + self._approval_hold_limit()
        answered = False
        cancel_reason = "timeout"
        try:
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    cancel_reason = "timeout"
                    break
                if pending.done.wait(min(self.hold_poll, remaining)):
                    answered = True
                    break
                if callable(pipe_closed) and pipe_closed():
                    cancel_reason = "hook_disconnected"
                    self._log("Codex 批准：钩子管道已断开，取消等待中的批准卡片")
                    break
                if self.desktop_input_since(hold_start):
                    if self.is_teleply_in_front():
                        # 12-17: the input went to 遥应's own window, on its way to the card's buttons: keep it here,
                        # and from now on count only input that comes after this.
                        hold_start = self.desktop_input_ticks() or hold_start
                        continue
                    cancel_reason = "desktop_takeover"
                    self._log("Codex 批准：电脑前有人在别的窗口动了键盘鼠标，马上把批准框交回 Codex")
                    break
        finally:
            with self._lock:
                if pending.done.is_set() and not pending.cancelled and pending.decision in ("allow", "deny"):
                    answered = True
                else:
                    pending.cancelled = True
                    pending.done.set()
                    pending.mark_delivered(False, cancel_reason)
                self._pending.pop(card_id, None)
            self._notify_change(tid)
        # Never auto-approve: only explicit "allow" or "deny" from phone produces a decision.
        if not answered or pending.cancelled or pending.decision not in ("allow", "deny"):
            return ""
        if not pending.needs_pipe_confirm:
            pending.mark_delivered(True)
        decision_body: dict[str, Any] = {"behavior": pending.decision}
        if pending.decision == "deny":
            decision_body["message"] = APPROVAL_DENY_MESSAGE
        return json.dumps({
            "hookSpecificOutput": {
                "hookEventName": "PermissionRequest",
                "decision": decision_body,
            }
        }, ensure_ascii=False)

    def _handle_stop(self, tid: str, data: dict[str, Any]) -> str:
        turn_id = str(data.get("turn_id") or "").strip()
        with self._lock:
            stopped = self._stopping(tid, turn_id)
            self._stop_flags.pop(tid, None)
            self._active_commands.pop(tid, None)
            self._phone_turns.discard(tid)
        if self._cancel_stale_pending(tid, match_turn_id=turn_id, reason="turn_ended"):
            self._notify_change(tid)
        self._record_progress(tid, "Stop", data)

        if stopped or data.get("stop_hook_active") is True:
            return "{}"
        if callable(self._pop_queued):
            try:
                next_item = self._pop_queued(tid)
            except Exception:
                next_item = None
            if isinstance(next_item, dict) and str(next_item.get("prompt") or "").strip():
                with self._lock:
                    self._phone_turns.add(tid)
                return json.dumps(
                    {"decision": "block", "reason": str(next_item["prompt"])},
                    ensure_ascii=False,
                )
        return "{}"

    # -- Windows named pipe accept & client threads

    def _accept_loop(self) -> None:
        import pywintypes
        import win32event
        import win32file
        import win32pipe

        try:
            sa = _current_user_security_attributes()
        except Exception as exc:
            self._log(f"Codex 钩子管道安全描述符创建失败：{exc}")
            return

        while not self._stop_event.is_set():
            try:
                handle = win32pipe.CreateNamedPipe(
                    self.pipe_name,
                    win32pipe.PIPE_ACCESS_DUPLEX | win32file.FILE_FLAG_OVERLAPPED,
                    win32pipe.PIPE_TYPE_BYTE | win32pipe.PIPE_READMODE_BYTE | win32pipe.PIPE_WAIT,
                    win32pipe.PIPE_UNLIMITED_INSTANCES,
                    65536,
                    65536,
                    0,
                    sa,
                )
            except Exception as exc:
                self._log(f"Codex 钩子管道创建失败：{exc}")
                self._stop_event.wait(1.0)
                continue

            ov = pywintypes.OVERLAPPED()
            ov.hEvent = win32event.CreateEvent(None, True, False, None)
            connected = False
            try:
                rc = win32pipe.ConnectNamedPipe(handle, ov)
                if rc in (0, 535):  # 0=completed, 535=ERROR_PIPE_CONNECTED
                    connected = True
                elif rc == 997:  # ERROR_IO_PENDING
                    wait_rc = win32event.WaitForMultipleObjects(
                        [ov.hEvent, self._win_stop_event], False, win32event.INFINITE
                    )
                    if wait_rc == win32event.WAIT_OBJECT_0:
                        connected = True
            except pywintypes.error as exc:
                if exc.winerror == 535:  # ERROR_PIPE_CONNECTED
                    connected = True
                elif exc.winerror == 997:  # ERROR_IO_PENDING
                    wait_rc = win32event.WaitForMultipleObjects(
                        [ov.hEvent, self._win_stop_event], False, win32event.INFINITE
                    )
                    if wait_rc == win32event.WAIT_OBJECT_0:
                        connected = True
                else:
                    connected = False
            finally:
                ov.hEvent.Close()

            if not connected or self._stop_event.is_set():
                try:
                    win32file.CloseHandle(handle)
                except Exception:
                    pass
                continue

            threading.Thread(
                target=self._serve_client, args=(handle,), name="codex-hook-client", daemon=True
            ).start()

    def _serve_client(self, handle) -> None:
        import win32file
        import win32pipe

        active_pending: list[_PendingHook] = []
        wrote_ok = False
        try:
            header = _read_pipe_exact(handle, 4)
            if not header:
                return
            length = struct.unpack("<I", header)[0]
            if not 0 < length <= MAX_FRAME_BYTES:
                return
            body = _read_pipe_exact(handle, length)
            if not body:
                return
            try:
                req = json.loads(body.decode("utf-8"))
            except (ValueError, UnicodeError):
                req = {}
            event = str(req.get("event") or "") if isinstance(req, dict) else ""
            payload = req.get("payload") if isinstance(req, dict) and isinstance(req.get("payload"), dict) else {}
            self._record_env(payload, req.get('env') if isinstance(req, dict) else None)
            stdout_text = self._handle_event_internal(
                event,
                payload,
                pipe_closed=lambda: _is_pipe_disconnected(handle),
                needs_pipe_confirm=True,
                created_pending=active_pending,
            )
            resp = json.dumps({"stdout": stdout_text}, ensure_ascii=False).encode("utf-8")
            wrote_ok = _write_pipe_all(handle, struct.pack("<I", len(resp)) + resp)
            for pending in active_pending:
                pending.mark_delivered(wrote_ok, "" if wrote_ok else "hook_disconnected")
            if wrote_ok:
                try:
                    win32file.FlushFileBuffers(handle)
                except Exception:
                    pass
        except Exception:
            wrote_ok = False
        finally:
            for pending in active_pending:
                pending.mark_delivered(wrote_ok, "" if wrote_ok else "hook_disconnected")
            try:
                win32pipe.DisconnectNamedPipe(handle)
            except Exception:
                pass
            try:
                win32file.CloseHandle(handle)
            except Exception:
                pass
