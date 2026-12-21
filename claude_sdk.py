"""Claude stream-json discovery, read-only probes and managed conversations."""
import base64
import copy
from datetime import datetime
import json
import mimetypes
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time
import uuid


class SdkError(RuntimeError):
    """An SDK operation failed."""
    status: int = 400
    code: str = "sdk_error"
    not_submitted: bool = True

    def __init__(self, message, *, code=None, not_submitted=True):
        super().__init__(message)
        self.code = code or type(self).code
        self.not_submitted = not_submitted


class SdkConflictError(SdkError):
    """The caller observed an older session state."""
    status = 409
    code = "conflict"


class SdkBusyError(SdkError):
    """An active turn prevents the operation."""
    status = 409
    code = "busy"


CLAUDE_USER_HOME = Path.home() / ".claude"
PERMISSION_TO_CLI = dict(manual="default", ask="default", default="default",
                         acceptEdits="acceptEdits", plan="plan", auto="auto", dontAsk="dontAsk")
_PERMISSION_ALIASES = {
    "manual": "default",
    "ask": "default",
    "ask permissions": "default",
    "default": "default",
    "acceptedits": "acceptEdits",
    "accept edits": "acceptEdits",
    "accept_edits": "acceptEdits",
    "plan": "plan",
    "plan mode": "plan",
    "auto": "auto",
}
CLI_TO_LABEL = {"default": "Ask permissions", "acceptEdits": "Accept edits", "plan": "Plan",
                "auto": "Auto", "dontAsk": "Don't ask"}
SAFE_NEW_PERMISSION_VALUES = ("manual", "ask", "default", "auto", "plan")


def default_data_dir() -> Path:
    """Locate application storage."""
    root = os.getenv("LOCALAPPDATA") if os.name == "nt" else None
    return (Path(root) if root else Path.home() / ".local/share") / "AgentRemote/Data"


def _scratch_cwd(fallback_root: Path) -> str:
    """Allocate a fresh scratch workspace matching Claude Desktop's No-folder convention."""
    base = Path(os.getenv("APPDATA")) / "Claude" if os.getenv("APPDATA") else fallback_root / "Claude"
    folder = base / "scratch-workspaces" / "teleply" / "local" / f"scratch-{time.strftime('%Y-%m-%d')}-{uuid.uuid4().hex[:6]}"
    folder.mkdir(parents=True, exist_ok=True)
    return str(folder.resolve())


def _effort_display(level: str | None) -> str | None:
    if not level:
        return None
    return {"xhigh": "Extra High", "max": "Max"}.get(level, str(level).capitalize())


def _ms(ts: int | float | None = None) -> int:
    """Return a 13-digit Unix timestamp in milliseconds, upgrading legacy second values."""
    val = time.time() if ts is None else float(ts)
    if val <= 0:
        return 0
    return int(val * 1000) if val < 100_000_000_000 else int(val)


def find_claude_exe() -> Path | None:
    """Prefer the configured binary, then the newest desktop bundle."""
    override = os.getenv("TELEPLY_CLAUDE_EXE")
    if override and Path(override).is_file():
        return Path(override)
    root = os.getenv("APPDATA")
    if root:
        versions = (Path(root) / "Claude/claude-code").glob("*")
        for folder in sorted(versions, key=lambda p: tuple(map(int, re.findall(r"\d+", p.name))), reverse=True):
            for candidate in [folder / "claude.exe", *folder.glob("*/claude.exe")]:
                if candidate.is_file():
                    return candidate
    path = shutil.which("claude.exe") or shutil.which("claude")
    return Path(path) if path else None


def encode_cwd(cwd: str | Path) -> str:
    """Encode a project directory as a Claude transcript directory name."""
    return re.sub("[^A-Za-z0-9]", "-", str(Path(cwd).resolve()))


def find_transcript_path(cli_session_id: str, cwd: str | None = None) -> Path | None:
    """Find a session transcript even if its workspace moved."""
    if not re.fullmatch(r"[\w-]+", cli_session_id):
        return None
    root = CLAUDE_USER_HOME / "projects"
    name = cli_session_id + ".jsonl"
    if cwd:
        candidate = root / encode_cwd(cwd) / name
        if candidate.is_file():
            return candidate
    return next((p for p in root.glob("*/" + name) if p.is_file()), None)


def _record_time_ms(s: dict) -> int:
    """The record's last user or assistant line (12-16: Claude appends lines with no time when a session closes)."""
    path = find_transcript_path(str(s.get("cli") or ""), s.get("cwd"))
    if not path:
        return 0
    try:
        st = path.stat()
    except OSError:
        return 0
    import chats
    return chats.claude_last_message_ms(path, st) or int(st.st_mtime * 1000)


def _public_session(s: dict) -> dict:
    cwd = s.get("cwd") or ""
    created = _ms(s.get("created") or s.get("updated"))
    updated = max(_ms(s.get("updated") or created), _record_time_ms(s))
    return dict(s, app="claude", folder=Path(cwd).name if cwd else "",
                origin=s.get("origin") or cwd, pinned=bool(s.get("pinned", False)),
                created=created, updated=updated, source="backend", backend_managed=True)


def _save(path, obj):
    """Replace JSON atomically on the same volume."""
    path.parent.mkdir(parents=True, exist_ok=True)
    f = tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode="w", encoding="utf8")
    try:
        with f:
            json.dump(obj, f, ensure_ascii=False)
        os.replace(f.name, path)
    finally:
        Path(f.name).unlink(missing_ok=True)


def _read(path):
    """Read a JSON index."""
    try:
        return json.loads(path.read_text(encoding="utf8"))
    except FileNotFoundError:
        return {}


def _spawn(exe, args, cwd, env=None):
    """Start a hidden UTF-8 protocol process."""
    if not exe:
        raise SdkError("找不到 Claude CLI")
    return subprocess.Popen([str(exe), "--output-format", "stream-json", "--verbose", "--input-format",
                             "stream-json", *args], cwd=cwd, env=env, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                            encoding="utf8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))


def _write(proc, message):
    """Flush one complete protocol record."""
    proc.stdin.write(json.dumps(message, ensure_ascii=False) + "\n")
    proc.stdin.flush()


def _request(proc, rid, subtype, **fields):
    """Send a correlated control request."""
    _write(proc, dict(type="control_request", request_id=rid, request=dict(subtype=subtype, **fields)))


def _events(proc):
    """Yield structured events, skipping diagnostic lines."""
    for line in proc.stdout:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            yield event


def _payload(response):
    """Unwrap a successful CLI response."""
    if response.get("subtype") == "error":
        raise SdkError(str(response.get("error", "CLI control request failed")))
    return response.get("response") or {}


def _probe(exe, cwd):
    """Exchange both requests within a single deadline."""
    env = dict(os.environ, CLAUDE_CODE_CONFIG_PROBE="1", CLAUDE_CODE_ENABLE_TELEMETRY="0")
    proc = _spawn(exe, ["--no-session-persistence", "--permission-mode", "default", "--setting-sources",
                        "user,project,local"], cwd, env)
    inbox = queue.Queue()

    def collect():
        try:
            for event in _events(proc):
                if event.get("type") == "control_response":
                    inbox.put(event["response"])
        finally:
            inbox.put(None)

    reader = threading.Thread(target=collect, daemon=True)
    reader.start()
    deadline = time.monotonic() + 12
    results = []
    try:
        for rid, subtype in [("probe_init", "initialize"), ("probe_usage", "get_usage")]:
            _request(proc, rid, subtype)
            while True:
                response = inbox.get(timeout=max(0, deadline - time.monotonic()))
                if response is None:
                    raise SdkError("CLI 提前退出")
                if response.get("request_id") == rid:
                    results.append(response)
                    break
        proc.stdin.close()
        proc.wait(timeout=max(0, deadline - time.monotonic()))
        return results
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        reader.join()
        proc.stdout.close()
        proc.stdin.close()


def _config(raw):
    """Translate initialize metadata to Teleply fields."""
    models = []
    for m in raw.get("models", []):
        levels = m.get("supportedEffortLevels") or []
        efforts = [dict(id=v, label="Extra High" if v == "xhigh" else v.capitalize()) for v in levels]
        value = m.get("value") or m.get("resolvedModel")
        models.append(dict(id=value, value=value, model_id=m.get("resolvedModel") or value,
                           label=m.get("displayName") or value, description=m.get("description") or "",
                           supports_effort=bool(m.get("supportsEffort")), efforts=efforts,
                           default_effort="high" if "high" in levels else levels[len(levels)//2] if levels else None,
                           supports_fast=bool(m.get("supportsFastMode")), supports_auto=bool(m.get("supportsAutoMode")),
                           supports_adaptive_thinking=bool(m.get("supportsAdaptiveThinking"))))
    commands = [dict(name=c["name"], description=c.get("description") or "", argument_hint=c.get("argumentHint") or "",
                     builtin=bool(c.get("builtin"))) for c in raw.get("commands", [])]
    return dict(models=models, commands=commands, account=raw.get("account") or {},
                **{k: raw.get(k) or "" for k in ("fast_mode_state", "fast_mode_disabled_reason", "current_permission_mode")})


def _usage(raw):
    """Normalize quota windows and render local reset times (claude_usage.py, shared with the cache)."""
    import claude_usage
    return claude_usage.from_get_usage(raw)


_cache = {}
_cache_lock = threading.RLock()


def _lookup(kind, fresh, cwd, data_dir, exe):
    """Cache per workspace/binary with independent freshness requirements."""
    path = Path(data_dir or default_data_dir()) / "attachments/claude-sdk-probe.json"
    exe = exe or find_claude_exe()
    key = json.dumps([str(Path(cwd or ".").resolve()), str(exe)])
    with _cache_lock:
        old = _cache.get((path, key))
        if old is None:
            try:
                old = _read(path).get(key, {})
            except (ValueError, OSError):
                old = {}
            _cache[path, key] = old
        ttl = 300 if kind == "config" else 30
        if not fresh and kind in old and time.time() - old["time"] < ttl:
            result = copy.deepcopy(old[kind])
            if kind == "config":
                result["cached"] = True
            return result
        try:
            responses = _probe(exe, cwd)
            entry = {"time": time.time()}
            for field, parse, response in zip(("config", "usage"), (_config, _usage), responses):
                try:
                    raw = _payload(response)
                    available = field == "config" or bool(raw.get("rate_limits_available", raw.get("rate_limits")))
                    item = dict(parse(raw), available=available, reason="" if available else "用量暂不可用")
                except (ValueError, TypeError, KeyError, SdkError) as err:
                    item = dict(parse({}), available=False, reason=str(err))
                if field == "config":
                    item["cached"] = False
                entry[field] = item
            try:
                disk = _read(path)
            except ValueError:
                disk = {}
            disk[key] = entry
            _save(path, disk)
            _cache[path, key] = entry
            return copy.deepcopy(entry[kind])
        except (OSError, ValueError, SdkError, queue.Empty, subprocess.SubprocessError) as err:
            result = copy.deepcopy(old.get(kind, {}))
            if not result:
                result = dict((_config if kind == "config" else _usage)({}), available=False)
            result["reason"] = str(err) or "CLI 探测超时"
            if kind == "config":
                result["cached"] = kind in old
            return result


def probe_config(force: bool = False, *, cwd: str | None = None, data_dir: Path | None = None, exe: Path | None = None) -> dict:
    """Discover supported models, commands and account configuration."""
    return _lookup("config", force, cwd, data_dir, exe)


def probe_commands(force: bool = False, *, cwd: str | None = None, data_dir: Path | None = None, exe: Path | None = None) -> dict:
    """List commands exposed by initialize."""
    config = probe_config(force, cwd=cwd, data_dir=data_dir, exe=exe)
    return {key: config[key] for key in ("available", "commands", "reason")}


def probe_usage(live: bool = False, *, data_dir: Path | None = None, exe: Path | None = None) -> dict:
    """Return backend quota measurements."""
    return _lookup("usage", live, None, data_dir, exe)


def _permission(value, *, for_new: bool = False):
    """Normalize an explicitly allowed permission mode."""
    if not isinstance(value, str):
        raise SdkError("不支持此权限模式")
    key = value.strip()
    mode = PERMISSION_TO_CLI.get(key) or _PERMISSION_ALIASES.get(key.lower())
    allowed = ("default", "plan", "auto") if for_new else ("default", "acceptEdits", "plan", "auto")
    if mode not in allowed:
        raise SdkError("不支持此权限模式")
    return mode


def _match(models, value):
    """Resolve a displayed name, alias or concrete model id."""
    return next((m for m in models if any(str(m[k]).casefold() == str(value).casefold()
                 for k in ("label", "id", "model_id"))), None)


def _effort(model, value):
    """Validate an effort for the current model."""
    for e in (model or {}).get("efforts", []):
        if str(value).casefold() in (e["id"].casefold(), e["label"].casefold()):
            return e["id"]
    raise SdkError("当前模型不支持此推理强度")


def _message(text, images, attachments, cli):
    """Build a user message with inline images and attachment references."""
    blocks = []
    inline_ids = set()
    for image in images or []:
        item = image if isinstance(image, dict) else {"path": str(image)}
        path = item.get("path")
        data = item.get("data") or item.get("base64")
        mime = item.get("media_type") or item.get("mime_type")
        if path and not data:
            mime = mime or mimetypes.guess_type(str(path))[0]
            if mime and mime.startswith("image/"):
                data = base64.b64encode(Path(path).read_bytes()).decode("ascii")
        if data:
            blocks.append(dict(type="image", source=dict(type="base64", media_type=mime or "image/png", data=data)))
            if item.get("id"):
                inline_ids.add(item["id"])
        elif path:
            blocks.append(dict(type="text", text=str(path)))
    for item in attachments or []:
        path = item.get("path") if isinstance(item, dict) else item
        if path and path not in inline_ids:
            blocks.append(dict(type="text", text=str(path)))
    blocks.append(dict(type="text", text=text))
    return dict(type="user", session_id=cli, parent_tool_use_id=None, message=dict(role="user", content=blocks))


class _Worker:
    """Transient state tied to one process lifetime."""

    def __init__(self, proc):
        self.proc = proc
        self.responses = {}
        self.running = False
        self.pending = {}
        self.token = None
        self.revision = 0
        self.queued = []
        self.sent_offset = None
        self.last_activity = 0.0
        self.startup = []
        self.seen_event = False


class SdkManager:
    """Manage persistent session metadata and live stream-json workers."""

    def __init__(self, data_dir: Path | None = None, log=None, exe_finder=None, opener=None):
        self.data_dir = Path(data_dir or default_data_dir())
        self._index = self.data_dir / "attachments/claude-sdk-sessions.json"
        self._sessions = _read(self._index)
        upgraded = False
        for s in list(self._sessions.values()) if isinstance(self._sessions, dict) else []:
            if not isinstance(s, dict):
                continue
            for key in ("created", "updated"):
                raw_ts = s.get(key)
                if isinstance(raw_ts, (int, float)) and 0 < raw_ts < 100_000_000_000:
                    s[key] = _ms(raw_ts)
                    upgraded = True
        if upgraded:
            try:
                _save(self._index, self._sessions)
            except OSError:
                pass
        self._exe_finder = exe_finder
        self._opener = opener or getattr(os, "startfile", None)
        self._workers = {}
        self._cv = threading.Condition()
        self._operations = threading.RLock()

    def owns(self, conv_id: str) -> bool:
        """Check exact catalog membership."""
        with self._cv:
            return isinstance(conv_id, str) and conv_id in self._sessions

    def owns_cli(self, cli_id: str) -> bool:
        """Check whether a CLI session UUID belongs to a non-adopted SDK session."""
        if not isinstance(cli_id, str) or not cli_id:
            return False
        with self._cv:
            s = self._sessions.get("sdk_" + cli_id)
            if s is not None:
                return not bool(s.get("desktop_adopted"))
            return any(r.get("cli") == cli_id and not r.get("desktop_adopted") for r in self._sessions.values())

    def has_live_cli(self, cli_id: str, *, busy_only=False) -> bool:
        """A warm worker owns the session even between turns."""
        if not isinstance(cli_id, str) or not cli_id:
            return False
        with self._cv:
            s = self._sessions.get("sdk_" + cli_id) or next(
                (r for r in self._sessions.values() if r.get("cli") == cli_id), None)
            w = self._workers.get(s["id"]) if s else None
            if busy_only and w:
                self._settle_finished(s, w)
            return bool(w and (not busy_only or w.running) and w.proc.poll() is None)

    def has_active_turn(self, cli_id: str) -> bool:
        return self.has_live_cli(cli_id, busy_only=True)

    def get_session(self, conv_id: str) -> dict | None:
        """Read metadata by catalog or CLI id."""
        if not isinstance(conv_id, str):
            return None
        with self._cv:
            s = self._sessions.get(conv_id) or self._sessions.get("sdk_" + conv_id)
            return copy.deepcopy(_public_session(s)) if s else None

    def _session(self, conv_id):
        """Resolve the mutable session record under the condition lock."""
        sess = (self._sessions.get(conv_id) or self._sessions.get("sdk_" + conv_id)) if isinstance(conv_id, str) else None
        if not sess:
            raise SdkError("找不到会话")
        return sess

    def catalog_entries(self, limit: int = 60) -> list[dict]:
        """List most recently updated sessions."""
        with self._cv:
            rows = [_public_session(s) for s in self._sessions.values()]
        rows.sort(key=lambda s: (-s["updated"], s["id"]))
        return rows[:max(0, limit)]

    def transcript_path(self, item_or_id) -> Path | None:
        """Locate a transcript by catalog item or id."""
        s = item_or_id if isinstance(item_or_id, dict) else self.get_session(item_or_id)
        return find_transcript_path(s["cli"], s.get("cwd")) if s else None

    def _resolve_exe(self):
        return self._exe_finder() if self._exe_finder is not None else find_claude_exe()

    def probe_config(self, force=False, *, cwd=None):
        """Probe configuration using this manager's storage."""
        return probe_config(force, cwd=cwd, data_dir=self.data_dir, exe=self._resolve_exe())

    def probe_commands(self, force=False, *, cwd=None):
        """Probe slash commands."""
        return probe_commands(force, cwd=cwd, data_dir=self.data_dir, exe=self._resolve_exe())

    def probe_usage(self, live=False):
        """Probe rate limits."""
        return probe_usage(live, data_dir=self.data_dir, exe=self._resolve_exe())

    def _start(self, s, resume):
        """Start and initialize a worker, retaining control of its pipes."""
        s["permission_mode"] = _permission(s.get("permission_mode") or "default")
        args = ["--permission-prompt-tool", "stdio", "--resume" if resume else "--session-id", s["cli"]]
        for key, flag in [("model", "--model"), ("effort", "--effort"), ("permission_mode", "--permission-mode")]:
            if s.get(key):
                args.extend([flag, s[key]])
        w = _Worker(_spawn(self._resolve_exe(), args, s["cwd"]))
        self._workers[s["id"]] = w
        threading.Thread(target=self._listen, args=(s, w), daemon=True).start()
        self._begin(w, "initialize")
        if s["fast"] is not None:
            self._begin(w, "apply_flag_settings", settings={"fastMode": s["fast"]})
        return w

    def _begin(self, w, subtype, **fields):
        """Queue startup controls before the first user record."""
        rid = str(uuid.uuid4())
        _request(w.proc, rid, subtype, **fields)
        w.startup.append(rid)

    def _initialized(self, w, timeout):
        """Collect startup acknowledgements under a shared deadline."""
        deadline = time.monotonic() + timeout
        for rid in w.startup:
            self._ack(w, rid, max(0, deadline - time.monotonic()))
        w.startup.clear()

    def _await_creation(self, s, w, timeout):
        """Some CLI builds expose the transcript or a turn event before acknowledging init."""
        deadline = time.monotonic() + timeout
        while True:
            for rid in list(w.startup):
                if rid in w.responses:
                    _payload(w.responses.pop(rid))
                    w.startup.remove(rid)
            if not w.startup or w.seen_event or self.transcript_path(s):
                return
            if w.proc.poll() is not None:
                raise SdkError("CLI 已退出")
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise SdkError("等待会话初始化超时")
            self._cv.wait(min(.2, remaining))

    def _control(self, w, subtype, **fields):
        """Wait for the matching acknowledgement, releasing the reader lock."""
        rid = str(uuid.uuid4())
        _request(w.proc, rid, subtype, **fields)
        return self._ack(w, rid, 8)

    def _ack(self, w, rid, timeout):
        """Consume a response from the reader thread."""
        if not self._cv.wait_for(lambda: rid in w.responses or w.proc.poll() is not None, timeout):
            raise SdkError("等待 CLI 响应超时")
        if rid not in w.responses:
            raise SdkError("CLI 已退出")
        return _payload(w.responses.pop(rid))

    def _listen(self, s, w):
        """Deliver acknowledgements and publish session events."""
        try:
            for event in _events(w.proc):
                with self._cv:
                    if self._workers.get(s["id"]) is w:
                        self._event(s, w, event)
                    self._cv.notify_all()
        finally:
            w.proc.wait()
            with self._cv:
                if self._workers.get(s["id"]) is w:
                    self._workers.pop(s["id"])
                self._cv.notify_all()
            w.proc.stdout.close()
            w.proc.stdin.close()

    def _event(self, s, w, e):
        """Apply one event while holding the session lock."""
        kind = e.get("type")
        if kind in ("system", "assistant", "stream_event", "result", "control_request"):
            w.seen_event = True
            w.last_activity = time.monotonic()
        if kind == "control_response":
            response = e["response"]
            w.responses[response["request_id"]] = response
        elif kind == "control_request" and e["request"].get("subtype") == "can_use_tool":
            w.pending[e["request_id"]] = e["request"]
        elif kind == "result":
            self._retire_inline(s, w)
            w.running = bool(w.queued)
            w.token = str(uuid.uuid4()) if w.running else None
            if w.queued:
                w.queued.pop(0)
                w.revision += 1
            w.pending.clear()
            s["updated"] = _ms()
            _save(self._index, self._sessions)
        elif kind in ("assistant", "stream_event") or (kind == "system" and e.get("subtype") == "init"):
            w.running = True
            model = e.get("model") or (e.get("message") or {}).get("model")
            if model:
                s["model_id"] = model
                s["model"] = s["model"] or model
            if not w.token:
                w.token = str(uuid.uuid4())
                w.revision += 1

    def _settle_finished(self, s, w):
        """A live worker can outlast an answered turn. Only clear a stale
        indicator when the last stop hook confirms this dispatch's end_turn.
        Never interrupt the worker or use elapsed time alone as evidence."""
        if (not w.running or w.pending or w.queued or w.sent_offset is None
                or time.monotonic() - w.last_activity < 5):
            return
        try:
            path = self.transcript_path(s)
            if not path:
                return
            with path.open("rb") as stream:
                size = stream.seek(0, os.SEEK_END)
                if size <= w.sent_offset:
                    return
                stream.seek(max(w.sent_offset, size - 512 * 1024))
                rows = stream.read().splitlines()
            stop = None
            for raw in reversed(rows):
                row = json.loads(raw)
                if not isinstance(row, dict) or row.get("isSidechain"):
                    continue
                if row.get("type") in ("last-prompt", "session-owner", "atis-latch", "api-request-route",
                                       "data-flow-records", "api-request-blob"):
                    continue
                if row.get("sessionId") != s["cli"]:
                    return
                if stop is None:
                    if (row.get("type") != "system" or row.get("subtype") != "stop_hook_summary"
                            or not row.get("parentUuid") or row.get("hookAdditionalContext")):
                        return
                    stop = row["parentUuid"]
                    continue
                if (row.get("type") == "assistant" and row.get("uuid") == stop
                        and isinstance(row.get("message"), dict) and row["message"].get("stop_reason") == "end_turn"
                        and path.stat().st_size == size):
                    w.running = False
                    w.token = None
                return
        except (OSError, ValueError):
            return  # a partial or rotated record does not establish completion

    def _retire_inline(self, s, w):
        """An interjection read inside the active turn produces no second
        result. Consume one pending copy per matching main-session record."""
        if not w.queued:
            return
        import chats
        try:
            path = self.transcript_path(s)
            if path is None:
                return
            with path.open("rb") as stream:
                end = stream.seek(0, os.SEEK_END)
                cursor = stream.seek(min(row["after"] for row in w.queued))
                while w.queued and cursor < end:
                    start = cursor
                    raw = stream.readline()
                    if not raw.endswith(b"\n"):
                        break  # leave a partial record for the next poll
                    cursor = stream.tell()
                    if b'"queued_command"' not in raw:
                        continue
                    try:
                        record = json.loads(raw)
                    except ValueError:
                        continue
                    if not isinstance(record, dict) or not isinstance(record.get("attachment"), dict):
                        continue
                    steer = chats._claude_steer_message(record)
                    if steer:
                        words = steer["text"].removeprefix("[图片] ")
                        for index, row in enumerate(w.queued):
                            if row["after"] <= start and chats.norm(row["text"]) == chats.norm(words):
                                w.queued.pop(index)
                                break
                for row in w.queued:
                    row["after"] = max(row["after"], cursor)
        except OSError:
            pass  # no evidence yet; regular result handling still applies

    def _dispatch(self, s, w, msg, text, offset=0):
        """Track the turn only after writing its message."""
        _write(w.proc, msg)
        w.sent_offset = offset
        w.last_activity = time.monotonic()
        if w.running:
            w.queued.append(dict(text=text, after=offset))
        else:
            w.token = str(uuid.uuid4())
            w.revision += 1
        w.running = True
        s["updated"] = _ms()

    def create_session(self, cwd: str, prompt: str, *, model: str | None = None, effort: str | None = None,
                       fast: bool | None = None, permission: str | None = None, images: list | None = None,
                       attachments: list | None = None, on_dispatched=None, timeout: float = 35.0) -> dict:
        """Create a persistent conversation and dispatch its first turn."""
        cli = str(uuid.uuid4())
        sid = "sdk_" + cli
        mode = _permission(permission if permission not in (None, "") else "default", for_new=True)
        cwd = str(Path(cwd).resolve()) if str(cwd or "").strip() else _scratch_cwd(self.data_dir)
        selected = None
        if model or effort:
            models = self.probe_config(cwd=cwd)["models"]
            selected = _match(models, model or "default")
            if model and not selected:
                raise SdkError("找不到所选模型")
            if effort:
                effort = _effort(selected, effort)
        now = _ms()
        s = dict(id=sid, cli=cli, cwd=cwd, origin=cwd, title=prompt.strip()[:80] or "Claude",
                 created=now, updated=now, model=selected["id"] if selected else "",
                 model_id=selected["model_id"] if selected else "",
                 model_label=selected["label"] if selected else "", effort=effort, fast=fast,
                 permission_mode=mode, desktop_adopted=False, desktop_id=None)
        with self._operations, self._cv:
            submitted = False
            try:
                msg = _message(prompt, images, attachments, cli)
                w = self._start(s, False)
                self._sessions[sid] = s
                _save(self._index, self._sessions)
                self._dispatch(s, w, msg, prompt)
                submitted = True
                if on_dispatched:
                    on_dispatched()
                self._await_creation(s, w, timeout)
            except Exception as err:
                if not submitted:
                    self._stop(sid)
                    self._sessions.pop(sid, None)
                    _save(self._index, self._sessions)
                raise SdkError(str(err), not_submitted=not submitted) from err
        return {k: s[k] for k in ("id", "cli", "title", "cwd")}

    def send_message(self, conv_id: str, text: str, *, images: list | None = None, attachments: list | None = None,
                     intent: str | None = None, expected_turn: str | None = None, timeout: float = 20.0) -> dict:
        """Queue a message or resume an exited session."""
        with self._operations, self._cv:
            s = self._session(conv_id)
            w = self._workers.get(s["id"])
            if w:
                self._settle_finished(s, w)
            if expected_turn and (not w or w.token != expected_turn):
                raise SdkConflictError("当前轮次已改变")
            try:
                msg = _message(text, images, attachments, s["cli"])
                if not w or w.proc.poll() is not None:
                    try:
                        w = self._start(s, True)
                        self._initialized(w, timeout)
                    except (OSError, SdkError):
                        self._stop(s["id"])
                        raise
                # Capture the boundary before writing, even for a warm worker.
                # A previous identical question must never acknowledge this one.
                path = self.transcript_path(s)
                offset = path.stat().st_size if path else 0
                self._dispatch(s, w, msg, text, offset)
            except OSError as err:
                raise SdkError(str(err)) from err
            return dict(ok=True, id=s["id"], queued=bool(w.queued), accepted=True,
                        pressed=True, offset=offset, running=True)

    def state(self, conv_id: str, refresh: bool = False) -> dict:
        """Return the current Teleply conversation state."""
        with self._cv:
            s = self._session(conv_id)
            w = self._workers.get(s["id"])
            if w:
                self._retire_inline(s, w)
                self._settle_finished(s, w)
            running = bool(w and w.running and w.proc.poll() is None)
            prompt = None
            if w and w.pending:
                token, req = next(iter(w.pending.items()))
                tool = req["tool_name"]
                questions = req.get("input", {}).get("questions") or []
                choices = questions[0].get("options", []) if questions else [dict(label="允许"), dict(label="拒绝")]
                prompt = dict(token=token, tool_name=tool, input=copy.deepcopy(req.get("input", {})),
                              title=questions[0]["question"] if questions else tool, questions=copy.deepcopy(questions),
                              choices=[dict(c, name=c["label"], token=f"{token}/{i}") for i, c in enumerate(choices)])
            try:
                mode = _permission(s.get("permission_mode") or "default")
            except SdkError:
                mode = "default"
            mode_label = CLI_TO_LABEL[mode]
            mode_options = [dict(name=label, label=label, value=m)
                            for m, label in CLI_TO_LABEL.items() if m != "dontAsk"]
            model_shown = s.get("model_label") or s["model"]
            queued = []
            if w and w.queued:
                import chats
                queued = [dict(text=chats.split_teleply_blocks(row["text"])[0] or row["text"]) for row in w.queued]
            return dict(available=True, on_screen=False, backend_managed=True, desktop_adopted=s["desktop_adopted"],
                        adoptable=True, model=s["model"], model_id=s["model_id"], model_label=model_shown,
                        recorded_label=model_shown, effort=s["effort"], effort_label=_effort_display(s["effort"]),
                        fast=bool(s["fast"]), fast_state="on" if s["fast"] else "off", mode=mode,
                        mode_label=mode_label, mode_options=mode_options,
                        settings=dict(model=s["model_id"] or s["model"], effort=s["effort"], mode=mode_label),
                        running=running, step="running" if running else "", stop_token=w.token if running else None,
                        stop_revision=w.revision if w else 0, prompt=prompt, queued=queued,
                        actions=[], observed_at=int(time.time() * 1000), cached=False)

    def catalog(self, conv_id: str, fresh: bool = False) -> dict:
        """List currently available settings and selections."""
        s = self.get_session(conv_id)
        if not s:
            raise SdkError("找不到会话")
        conf = self.probe_config(force=fresh, cwd=s["cwd"])
        current = _match(conf["models"], s["model"] or s["model_id"] or "default") or {}
        models = [dict(name=m["label"], id=m["id"], model_id=m["model_id"], description=m["description"],
                       selected=m == current, supports_effort=m["supports_effort"], supports_fast=m["supports_fast"])
                  for m in conf["models"]]
        efforts = [dict(name=e["label"], value=e["id"], raw=e["id"], selected=e["id"] == (s["effort"] or current["default_effort"]))
                   for e in current.get("efforts", [])]
        try:
            current_mode = _permission(s.get("permission_mode") or "default")
        except SdkError:
            current_mode = "default"
        modes = [dict(name=label, value=mode, description="", selected=mode == current_mode)
                 for mode, label in CLI_TO_LABEL.items() if mode != "dontAsk"]
        fast_ok = bool(current.get("supports_fast")) and not conf["fast_mode_disabled_reason"]
        fast_info = dict(available=fast_ok, selected=bool(s["fast"]), state="on" if s["fast"] else "off",
                         reason=conf["fast_mode_disabled_reason"])
        fast_rows = [dict(name="Fast mode", selected=bool(s["fast"]))] if fast_ok else []
        return dict(model=models, effort=efforts, mode=modes, model_id=s["model_id"] or current.get("model_id", ""),
                    backend_managed=True, cached=conf["cached"], updated_at=int(time.time() * 1000),
                    model_reason=conf["reason"], effort_reason=conf["reason"], mode_reason="",
                    fast=fast_rows, fast_info=fast_info)

    def menu(self, conv_id: str, kind: str) -> dict:
        """Expose a single catalog section."""
        return dict(kind=kind, items=self.catalog(conv_id)[kind])

    def set_setting(self, conv_id: str, kind: str, name: str = "", value=None, expected_model: str | None = None) -> dict:
        """Validate and apply a setting before persisting it."""
        with self._operations, self._cv:
            s = self._session(conv_id)
            if kind == "fast":
                chosen = value if isinstance(value, bool) else name
            else:
                chosen = value if (value is not None and not isinstance(value, bool)) else name
            known_models = {x for x in (s["model"], s["model_id"], s.get("model_label")) if x}
            if kind in ("effort", "fast") and expected_model and known_models and expected_model not in known_models:
                raise SdkConflictError("当前模型已改变")
            if kind in ("model", "effort"):
                models = self.probe_config(cwd=s["cwd"])["models"]
            if kind == "model":
                m = _match(models, chosen) or _match(models, name)
                if not m:
                    raise SdkError("找不到所选模型")
                fields = dict(model=m["id"], model_id=m["model_id"], model_label=m["label"])
                subtype, args = "set_model", dict(model=m["id"])
            elif kind == "effort":
                cur_m = _match(models, s["model"] or s["model_id"] or "default")
                level = _effort(cur_m, chosen)
                fields = dict(effort=level)
                subtype, args = "apply_flag_settings", dict(settings=dict(effortLevel=level))
            elif kind == "fast" and isinstance(chosen, bool):
                fields = dict(fast=chosen)
                subtype, args = "apply_flag_settings", dict(settings=dict(fastMode=chosen))
            elif kind in ("mode", "permission"):
                labels = {label: mode for mode, label in CLI_TO_LABEL.items()}
                mode = _permission(labels.get(chosen, chosen))
                fields = dict(permission_mode=mode)
                subtype, args = "set_permission_mode", dict(mode=mode)
            else:
                raise SdkError("设置无效")
            w = self._workers.get(s["id"])
            if w and w.proc.poll() is None:
                self._control(w, subtype, **args)
            s.update(fields, updated=_ms())
            _save(self._index, self._sessions)
            st = self.state(conv_id)
            return {**st, "ok": True, "state": st, "catalog": self.catalog(conv_id)}

    def interrupt(self, conv_id: str, token: str | None = None) -> dict:
        """Interrupt the observed active turn."""
        with self._operations, self._cv:
            s = self._session(conv_id)
            w = self._workers.get(s["id"])
            if not w or not w.running or not token or token != w.token:
                raise SdkConflictError("当前轮次已改变")
            try:
                self._control(w, "interrupt")
            except (OSError, SdkError):
                self._stop(s["id"])
            return dict(ok=True, stopped=True)

    def answer_prompt(self, conv_id: str, *, token: str | None = None, choice_index: int | None = None,
                      answers: dict | list | None = None, text: str | None = None, allow: bool | None = None) -> dict:
        """Answer a pending question or explicit tool permission request."""
        with self._operations, self._cv:
            w = self._workers.get(self._session(conv_id)["id"])
            if not w or not w.pending:
                raise SdkConflictError("没有待答提示")
            rid = token or next(iter(w.pending))
            if rid not in w.pending:
                parent, _, index = rid.rpartition("/")
                if parent not in w.pending or not index.isdecimal():
                    raise SdkConflictError("提示已改变")
                rid, choice_index = parent, int(index)
            req = w.pending[rid]
            data = copy.deepcopy(req.get("input") or {})
            if req["tool_name"] == "AskUserQuestion" and allow is not False:
                qs = data["questions"]
                if isinstance(answers, list):
                    answers = dict(zip((q["question"] for q in qs), answers, strict=True))
                if answers is None:
                    if choice_index is not None and 0 <= choice_index < len(qs[0]["options"]):
                        text = qs[0]["options"][choice_index]["label"]
                    if text is None:
                        raise SdkError("请选择或填写答案")
                    answers = {qs[0]["question"]: text}
                data["answers"] = answers
                allow = True
            elif allow is None:
                if choice_index not in (0, 1):
                    raise SdkError("请选择允许或拒绝")
                allow = choice_index == 0
            decision = dict(behavior="allow", updatedInput=data) if allow else dict(behavior="deny", message=text or "Denied")
            _write(w.proc, dict(type="control_response", response=dict(subtype="success", request_id=rid, response=decision)))
            del w.pending[rid]
            return dict(ok=True)

    def _stop(self, sid):
        """Close stdin, escalating to termination only after a grace period."""
        w = self._workers.pop(sid, None)
        if not w:
            return
        try:
            w.proc.stdin.close()
        except OSError:
            pass
        try:
            w.proc.wait(timeout=1)
        except subprocess.TimeoutExpired:
            w.proc.kill()
            w.proc.wait()

    def adopt_in_desktop(self, conv_id: str, *, desktop_sessions_fn=None, timeout: float = 8.0) -> dict:
        """Release transcript handles and request desktop import."""
        with self._operations, self._cv:
            s = self._session(conv_id)
            if self.state(conv_id)["running"]:
                raise SdkBusyError("这一轮还在跑，等停下来再加入电脑 Claude 列表", code="busy")
            self._stop(s["id"])
            if not self.transcript_path(s):
                raise SdkError("找不到会话记录")
            if not self._opener:
                raise SdkError("无法打开桌面 Claude")
            self._opener("claude://resume?session=" + s["cli"])
            desktop_id = None
            deadline = time.monotonic() + timeout
            while desktop_sessions_fn:
                desktop_id = next((row["id"] for row in desktop_sessions_fn() if row.get("cli") == s["cli"]), None)
                if desktop_id or time.monotonic() >= deadline:
                    break
                self._cv.wait(min(.2, max(0, deadline-time.monotonic())))
            s.update(desktop_adopted=True, desktop_id=desktop_id)
            _save(self._index, self._sessions)
            return dict(ok=True, id=desktop_id or s["id"], cli=s["cli"], adopted=bool(desktop_id))

    def close(self) -> None:
        """Release every worker owned by this manager."""
        with self._operations, self._cv:
            for sid in list(self._workers):
                self._stop(sid)
