"""Codex desktop: its own mark, files and local channel."""

from __future__ import annotations

from pathlib import Path
from datetime import datetime
import difflib
import json
import sqlite3
from contextlib import closing
from functools import lru_cache
import re

import chats

from .base import Agent, NotFound, make_manifest, attach_children, paginate_children, readonly_child, root_parent

CODEX_NEW_PERMISSION = False
PERMISSION_NOTE = "对话里的权限跟着电脑上 Codex 的设置走"
# Display name, description, sandbox, approvalPolicy.
NEW_PERMISSIONS = {
    "read-only": ("只读", "只允许读取文件", "read-only", "on-request"),
    "workspace": ("可以改项目里的文件", "允许在项目内写入文件", "workspace-write", "on-request"),
    "full": ("完全权限", "允许访问项目外的文件，运行命令时无需批准", "danger-full-access", "never"),
}


def thread_permission_params(data):
    permission = data.get("permission")
    if not permission:
        return {}
    validate_permission(permission, data.get("permission_confirmed"))
    _, _, sandbox, approval = NEW_PERMISSIONS[permission]
    return {"sandbox": sandbox, "approvalPolicy": approval}


def validate_permission(permission, confirmed):
    if not CODEX_NEW_PERMISSION:
        raise chats.InputNotSubmitted("Codex 尚未开放新建权限选项")
    if not isinstance(permission, str) or permission not in NEW_PERMISSIONS:
        raise chats.InputNotSubmitted("Codex 权限选项已变化，请重新选择")
    if permission == "full" and confirmed is not True:
        raise chats.InputNotSubmitted("完全权限需要先确认")


# 12-15: plugin (MCP) calls are shown one row each, like the native app's 「已使用 Chrome 集成」 steps. Names by MCP
# server; any other server shows under its own name.
PLUGIN_NAMES = {"cua_repl": "Chrome 集成", "gmail_mail": "Gmail"}


def _plugin_server(payload) -> str:
    namespace = str(payload.get("namespace") or "")
    return namespace[5:].strip("_") if namespace.startswith("mcp__") else ""


def _plugin_title(arguments) -> str:
    if isinstance(arguments, str):
        try:
            arguments = json.loads(arguments)
        except ValueError:
            return ""
    if isinstance(arguments, dict) and isinstance(arguments.get("title"), str):
        return arguments["title"]
    return ""


def _plugin_label(server: str, title: str) -> str:
    name = PLUGIN_NAMES.get(server) or server or "插件"
    title = " ".join(title.split())[:200]
    return f"{name} · {title}" if title else f"使用 {name}"


def _command_summary(payload):
    """Describe a command without forwarding the program, tool output or credentials."""
    name = str(payload.get("name") or "").rsplit(".", 1)[-1]
    if name == "view_image":
        return "查看图片"
    if name not in ("exec", "exec_command", "shell", "shell_command", "apply_patch", "write_stdin", "wait"):
        return ""
    if name in ("wait", "write_stdin"):
        return "等待任务返回"
    raw = payload.get("arguments") or payload.get("input") or ""
    if isinstance(raw, str):
        try:
            obj = json.loads(raw)
        except ValueError:
            obj = None
    else:
        obj = raw
    if isinstance(obj, dict):
        cmd = obj.get("cmd") or obj.get("command") or ""
        if isinstance(cmd, list):
            cmd = cmd[-1] if cmd else ""
    else:
        cmd = str(raw)
    cmd = str(cmd)[:12000]
    if name == "apply_patch" or "*** Begin Patch" in cmd or "tools.apply_patch(" in cmd:
        return "编辑文件"
    if "tools.web__run" in cmd:
        return "查询资料"
    if "view_image(" in cmd:
        return "查看图片"
    if re.search(r'\bsky\.|\bget_window_state\b|\bactivate_window\b', cmd):
        return "检查桌面窗口"
    if "pytest" in cmd:
        return "运行测试"
    if "tools.write_stdin" in cmd:
        return "检查命令进度"
    if "tools.exec_command" in cmd or "eval(load(" in cmd:
        fallback = "运行脚本"
    else:
        fallback = "调用工具"
    # Only publish allowlisted operation names and source basenames. Never
    # execute the wrapper or send arbitrary JS, shell arguments or stdout.
    parts = re.findall(r'(?i)(?<![\w.-])(Get-Content|Get-ChildItem|Select-String|Get-Process|Get-FileHash|Test-Path|git\s+(?:status|diff|log|show)|rg|pytest|python(?:\.exe)?|node\s+--check|node|Start-Process|Invoke-RestMethod|pyinstaller|ISCC)(?![\w.-])', cmd)
    ops = list(dict.fromkeys(parts))[:3]
    source = re.search(r'(?i)(?<![\w.-])([\w.-]{1,65}\.(?:py|js|css|html|md|tsx?|swift|kt|cs|rs|sh|ps1|go))\b', cmd)
    if ops:
        return ' · '.join(ops) + ('  ' + source[1] if source else '')
    return fallback if name == "exec" else "运行脚本"


def _command_activity(payload, messages, context, ts):
    calls = context.setdefault("public_command_calls", {})
    kind = payload.get("type")
    call = payload.get("call_id")
    if not isinstance(call, str) or not call:
        return
    if kind in ("function_call", "custom_tool_call"):
        server = _plugin_server(payload) if kind == "function_call" else ""
        if server:
            if call in calls:
                return
            label = _plugin_label(server, _plugin_title(payload.get("arguments")))
            row = dict(role="tool", source_id="mcp:" + call, time=ts, text=label,
                       activity_title=label, tool_status="running")
            calls[call] = row
            messages.append(row)
            return
        label = _command_summary(payload)
        if not label or call in calls:
            return
        row = dict(role="tool", source_id="exec:" + call, time=ts, text=label,
                   activity_title=label, tool_status="running")
        if str(payload.get("name") or "").rsplit(".", 1)[-1] in {"view_image","exec","wait"}:
            row["_may_have_pictures"] = True
        calls[call] = row
        messages.append(row)
    elif kind in ("function_call_output", "custom_tool_call_output"):
        row = calls.pop(call, None)
        if row is None:
            return
        out = payload.get("output")
        code = out.get("exit_code") if isinstance(out, dict) else None
        if isinstance(out, str):
            hit = re.search(r'(?i)(?:process exited with code|exit code:|exit_code["\x27]?\s*:)\s*(-?\d+)', out[:1800])
            if hit:
                code = int(hit[1])
        row["tool_status"] = "failed" if code not in (None, 0, "0") or payload.get("status") == "failed" else "completed"
        if code is not None:
            row["result"] = "退出码 " + str(code)[:12]
        if (row.pop("_may_have_pictures", False) and row["tool_status"] == "completed"
                and isinstance(out, list) and context.get("_record_span")):
            from tool_images import returned_images
            count = sum(1 for _ in returned_images(out))
            if count:
                row["_picture_span"] = context["_record_span"]
                row["tool_image_count"] = count


def _plugin_completed(item, messages, context, ts):
    call = item.get("id")
    status = str(item.get("status") or "").lower()
    result = item.get("result")
    if status == "failed" or (isinstance(result, dict) and result.get("isError") is True):
        status = "failed"
    elif status != "completed":
        status = "unknown"

    calls = context.get("public_command_calls", {})
    if isinstance(call, str) and call and call in calls:
        calls.pop(call)["tool_status"] = status
        return
    label = _plugin_label(str(item.get("server") or ""), _plugin_title(item.get("arguments")))
    source = call if isinstance(call, str) and call else ts
    messages.append(dict(role="tool", source_id="mcp:" + source, time=ts, text=label,
                         activity_title=label, tool_status=status))


CODEX_STEPS = {
    "exec": "run",
    "shell": "run",
    "exec_command": "run",
    "apply_patch": "edit",
    "web_search": "search",
    "search": "search",
    "js": "run",
}

# 11-24: one thread per automation run, its source 'automation'; kept apart from the conversations a person talks in so
# that however many tasks run they never push those out of the newest LIMIT.
AUTOMATION_WHERE = "coalesce(thread_source, '') = 'automation'"
AUTOMATION_LIMIT = 10
# 11-24: the 定时任务 setting and the words it uses; the shared notifier only carries the value around.
AUTOMATION_MODES = {"codex": "跟 Codex 一样", "failed": "只推失败的", "off": "不推"}
AUTOMATION_DEFAULT = "codex"
AUTOMATION_OFF = "off"
AUTOMATION_LABEL = "Codex 定时任务"
_AUTOMATION_ID = re.compile(r"^[ \t]*Automation ID:[ \t]*([A-Za-z0-9_-]{1,80})[ \t]*$", re.M)
_AUTOMATION_NAME = re.compile(r"^[ \t]*Automation:[ \t]*(.+?)[ \t]*$", re.M)
_HEARTBEAT_ID = re.compile(r"<automation_id>\s*([^<]{1,80}?)\s*</automation_id>")


def heartbeat_input(text: str) -> str | None:
    """The heartbeat block a turn's input is, or None. Codex's own test: the whole text, trimmed, starts with
    <heartbeat> and ends with </heartbeat>, and holds <current_time_iso> and <instructions> (11-24 night)."""
    value = (text or "").strip()
    if not value.startswith("<heartbeat>") or not value.endswith("</heartbeat>"):
        return None
    if "<current_time_iso>" not in value or "<instructions>" not in value:
        return None
    return value


def output_text(value) -> str:
    """A tool output's words: the string itself, or the output inside the JSON envelope Codex wraps it in."""
    if isinstance(value, dict):
        value = value.get("output")
    if not isinstance(value, str):
        return ""
    stripped = value.strip()
    if stripped.startswith("{"):
        try:
            inner = json.loads(stripped)
        except ValueError:
            return value
        if isinstance(inner, dict):
            for key in ("output", "content", "text"):
                if isinstance(inner.get(key), str):
                    return inner[key]
    return value


@lru_cache(maxsize=1)
def _subagent_rows(db, stamp):
    with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=2)) as con:
        con.row_factory = sqlite3.Row
        columns = {r[1] for r in con.execute("pragma table_info(threads)")}
        if not {"thread_source", "source"} <= columns:
            return {}
        fields = ("id", "source", "agent_path", "agent_nickname", "title", "name", "agent_role",
                  "rollout_path", "cwd", "updated_at_ms", "updated_at")
        selected = ", ".join(k for k in fields if k in columns)
        sql = f"select {selected} from threads where archived=0 and thread_source='subagent' and source!='exec'"
        return {row["id"]: dict(row) for row in con.execute(sql)}


def _subagents():
    db = chats.codex_db()
    if db is None:
        return {}
    try:
        stamp = []
        for file in (db, Path(str(db) + "-wal")):
            try:
                stat = file.stat()
                stamp.append((stat.st_size, stat.st_mtime_ns))
            except FileNotFoundError:
                stamp.append(None)
        return _subagent_rows(db, tuple(stamp))
    except (OSError, sqlite3.Error):
        return {}


@lru_cache(maxsize=4096)
def _rollout_state(path, size, modified):
    lines, _ = chats.read_tail(path, 256 << 10)
    return chats.parse_codex(lines)[1]


_FORKED_FROM_RE = re.compile(rb'"forked_from_id"\s*:\s*"([A-Za-z0-9_-]{1,128})"')


@lru_cache(maxsize=4096)
def _rollout_fork_parent(path, size, modified) -> str:
    try:
        with open(path, "rb") as f:
            head = f.readline(4096)
            if not head:
                return ""
            m = _FORKED_FROM_RE.search(head)
            if m:
                return m.group(1).decode("ascii", errors="ignore").strip()
            if not head.endswith(b"\n"):
                rest = f.readline(512 * 1024)
                if b"forked_from_id" not in rest:
                    return ""
                m = _FORKED_FROM_RE.search(head + rest)
                return m.group(1).decode("ascii", errors="ignore").strip() if m else ""
        return ""
    except OSError:
        return ""


def _fork_parent_of_path(raw_path: str) -> str:
    if not raw_path:
        return ""
    try:
        path = Path(chats._strip_unc(raw_path))
        stat = path.stat()
        return _rollout_fork_parent(path, stat.st_size, stat.st_mtime_ns)
    except OSError:
        return ""


def _resolve_root(tid: str, all_ids: set[str], parents: dict[str, str]) -> str | None:
    """Walk parent links within all_ids; returns root ancestor id, or None if tid itself is a root/orphan/cycle."""
    seen = {tid}
    cur = parents.get(tid)
    last_valid = None
    while cur and cur in all_ids and cur not in seen:
        seen.add(cur)
        last_valid = cur
        cur = parents.get(cur)
    if cur and cur in seen:
        return None
    return last_valid


def _child_status(row):
    try:
        if not row.get("rollout_path"):
            return "unknown"
        path = Path(chats._strip_unc(row["rollout_path"]))
        stat = path.stat()
        state = _rollout_state(path, stat.st_size, stat.st_mtime_ns)
        return chats._status(state, stat.st_mtime)
    except OSError:
        return "unknown"


def configured_model():
    """Desktop defaults for empty threads, before the first turn_context is written."""
    import tomllib
    try:
        config = tomllib.loads((chats.CODEX_HOME / "config.toml").read_text("utf-8-sig"))
        profile = config.get("profiles", {}).get(config.get("profile"), {})
        return (profile.get("model", config.get("model")),
                profile.get("model_reasoning_effort", config.get("model_reasoning_effort")))
    except (OSError, ValueError, TypeError, AttributeError):
        return None, None


class CodexAgent(Agent):
    id = "codex"
    supports_queue_cancel = True
    helpers = (("deploy/windows/TeleplyCodexHook.cs", "TeleplyCodexHook.exe"),)
    home_list = True
    requires_running_state = True
    dedupe_twins = True
    assign_turn_id = True
    final_answer_plan = True
    desktop_tasks = True
    has_skills = True
    can_reset_usage = True
    archive_order = 10
    new_requires_desktop = False
    desktop_process = chats.CODEX_PROCESS
    desktop_send_text = "已按回车，等对话记录确认"
    delivery_markers = (b"UserMessage", b"user_message", b"codex_delegation", b"hook_prompt", b"HookPrompt")
    automations = True  # 11-24: some of this assistant's conversations are automation runs
    automation_modes = AUTOMATION_MODES
    automation_default = AUTOMATION_DEFAULT
    automation_off = AUTOMATION_OFF
    automation_label = AUTOMATION_LABEL

    def build_manifest(self) -> dict:
        caps = {
            "list": True,
            "read": True,
            "search": True,
            "open": True,
            "stop": True,
            "kill_command": True,
            "queue": True,
            "steer": True,
            "approve": True,
            "answer": True,
            "new": True,
            "new_projectless": True,
            "new_permission": False,
            "fork": True,
            "archive": True,
            "rename": True,
            "restore": True,
            "delete": True,
            "usage": True,
            "waiting": True,
            "attachments": True,
            "slash_commands": True,
            "settings": ["model", "effort", "mode"],
            "delivery_modes_running": ['steer', 'queue'],
            "images_in": ['send', 'steer', 'queue'],
            "switch_target": True,
            "can_read_local_files": True,
            "background_tasks": False,
            "checklist": 'update_plan',
            "send_modes": ["send", "steer", "queue"],
            "statuses": ["running", "waiting", "idle", "unknown"],
        }
        sources = {"catalog": "sqlite", "transcript": "jsonl", "control": "ipc", "live": "pipe+file"}
        manifest = make_manifest(
            ident="codex",
            zh="Codex",
            en="Codex",
            order=10,
            color="#1E222A",
            color_dark="#FFFFFF",
            icon={"kind": "builtin", "key": "codex"},
            legacy=True,
            min_protocol=1,
            capabilities=caps,
            params={"refresh_ms": 2500},
            ui={"card_layout": "codex.v1", "waiting_text": "等你处理"},
            sources=sources,
        )

        if CODEX_NEW_PERMISSION:
            manifest["capabilities"]["new_permission_options"] = True
        else:
            manifest["capabilities"].pop("new_permission_options", None)
        return manifest

    def capabilities_now(self, server, conv_id: str) -> dict | None:
        if conv_id and conv_id in _subagents():
            result = readonly_child()
            result["capabilities"]["kill_command"] = False
            result["notes"]["permission"] = PERMISSION_NOTE
            result["notes"]["kill_command"] = result["notes"]["stop"]
            return result
        import codex_apptools
        import codex_hooks

        route = codex_apptools.current_route()
        if route == "legacy":
            base_caps = self.manifest()["capabilities"]
            caps = {
                **base_caps,
                "fork": False,
                "settings": list(base_caps["settings"]),
                "send_modes": list(base_caps["send_modes"]),
                "statuses": list(base_caps["statuses"]),
            }
            return {"capabilities": caps, "notes": {"permission": PERMISSION_NOTE, "fork": "老版 Codex 管道不支持从手机分叉对话"}}
        if route == "apptools":
            trust = codex_hooks.read_trust_status()
            hooks_trusted = trust == "enabled"
            can_fork = True
            bridge = getattr(server, "codex", None) if server is not None else None
            apptools = getattr(bridge, "_apptools_bridge", None) if bridge is not None else None
            hooks = getattr(apptools, "hooks", None)
            event_trust = getattr(hooks, "is_event_trusted", None)
            can_approve = hooks_trusted or (callable(event_trust) and event_trust("PermissionRequest") is True)
            can_answer = hooks_trusted or (callable(event_trust) and event_trust("PreToolUse") is True)
            if apptools is not None and getattr(apptools.client,"supports_fork",lambda:False)() is False:
                can_fork = False
            import codex_session
            runtime = codex_session.available()
            owned = bool(apptools and isinstance(getattr(apptools,"native",None),codex_session.NativeTurns) and apptools.native.current(conv_id))
            caps = {
                "list": True,
                "read": True,
                "search": True,
                "open": True,
                "stop": bool(hooks_trusted or owned),
                "kill_command": bool(hooks_trusted),
                "queue": not owned,
                "steer": True,
                "approve": bool(can_approve or owned),
                "answer": bool(can_answer or owned),
                "new": True,
                "new_projectless": True,
                "new_permission": False,
                **({"new_permission_options": True} if CODEX_NEW_PERMISSION else {}),
                "fork": can_fork,
                "archive": True,
                "rename": True,
                "restore": True,
                "delete": True,
                "usage": True,
                "waiting": True,
                "attachments": True,
                "slash_commands": runtime,
                "settings": ["model", "effort"] + (["mode"] if runtime else []),
                "send_modes": ["send", "steer"] if owned else ["send", "steer", "queue"],
                "statuses": ["running", "waiting", "idle", "unknown"],
            }
            notes = {
                "permission": PERMISSION_NOTE,
                **({} if runtime else {"mode": "未找到本机 Codex App Server", "slash_commands": "未找到本机 Codex App Server"}),
            }
            if not can_fork:
                notes["fork"] = "电脑上的 Codex 暂未开放分叉工具"
            if not hooks_trusted and not owned:
                hook_reason = (
                    codex_hooks.TRUST_HINT
                    if trust == "pending_trust"
                    else "遥应的 Codex 钩子还没装上，手机暂时不能批准、停止、回答"
                )
                notes["stop"] = hook_reason
                notes["kill_command"] = hook_reason
                if not can_approve:
                    notes["approve"] = hook_reason
                if not can_answer:
                    notes["answer"] = hook_reason
            return {"capabilities": caps, "notes": notes}
        caps = {
            "list": True,
            "read": True,
            "search": True,
            "open": True,
            "stop": False,
            "kill_command": False,
            "queue": False,
            "steer": False,
            "approve": False,
            "answer": False,
            "new": True,
            "new_projectless": True,
            "new_permission": False,
            "fork": False,
            "archive": True,
            "rename": True,
            "restore": True,
            "delete": True,
            "usage": True,
            "waiting": False,
            "attachments": False,
            "slash_commands": False,
            "settings": [],
            "send_modes": [],
            "statuses": ["running", "waiting", "idle", "unknown"],
        }
        reason = codex_apptools.NOT_RUNNING_REASON
        notes = {
            "permission": PERMISSION_NOTE,
            "send": reason,
            "steer": reason,
            "queue": reason,
            "stop": reason,
            "kill_command": reason,
            "approve": reason,
            "answer": reason,
            "attachments": reason,
            "fork": reason,
        }
        return {"capabilities": caps, "notes": notes}

    def find(self, conv_id: str) -> dict:
        item = chats.codex_thread(conv_id)
        if item is None:
            raise NotFound("找不到这个对话（可能已归档或删掉了）")
        return item

    def transcript_path(self, item: dict):
        path = Path(item["path"]) if item.get("path") else None
        return path if path is not None and path.is_file() else None

    def parse_lines(self, lines, context=None, parsed=None):
        return chats.parse_codex(lines, context, parsed)

    def parse_for_item(self, item: dict, lines: list[bytes]) -> tuple[list[dict], dict]:
        return chats.parse_codex(lines, thread_id=str(item.get("id") or ""))

    def skip_record(self, raw: bytes) -> bool:
        return (b"event_msg" not in raw[:160] and b"response_item" not in raw[:160]
                and b'"compacted"' not in raw[:160])

    def step_of(self, name: str, argument: str = "") -> str:
        action = CODEX_STEPS.get((name or "").rsplit(".", 1)[-1])
        if name == "exec":
            text = (argument or "").lower()
            if "apply_patch" in text or "*** begin patch" in text:
                return "edit"
            if "web_search" in text or "search_query" in text or "web.run" in text:
                return "search"
        return action or ""

    def tail_step(self, path, started: int = 0) -> str:
        try:
            lines, _ = chats.read_tail(path, 256 << 10)
        except OSError:
            return ""
        action = ""
        for raw in lines:
            try:
                rec = json.loads(raw)
            except (ValueError, UnicodeError):
                continue
            ts = rec.get("timestamp") or ""
            try:
                at = int(datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp())
            except (ValueError, AttributeError):
                at = 0
            if started and at and at < started:
                continue
            payload = rec.get("payload") or {}
            event = payload.get("type") if rec.get("type") == "event_msg" else None
            if event == "task_started":
                action = ""
            elif rec.get("type") == "response_item" and payload.get("type") in ("function_call", "custom_tool_call"):
                step = self.step_of(str(payload.get("name") or ""), str(payload.get("input") or ""))
                if step:
                    action = step
        return action

    def parse_runtime(self, lines: list[bytes]) -> dict:
        out = super().parse_runtime(lines)
        for raw in lines:
            try:
                rec = json.loads(raw)
            except (ValueError, UnicodeError):
                continue
            ts, kind = rec.get("timestamp"), rec.get("type")
            payload = rec.get("payload") or {}
            event = payload.get("type") if kind == "event_msg" else None
            if event == "task_started":
                out["turn_time"] = ts
            if kind == "turn_context":
                settings = (payload.get("collaboration_mode") or {}).get("settings") or {}
                model = payload.get("model") or settings.get("model")
                if out["model"] and model != out["model"]:
                    out.update(used_tokens=None, context_window=None, percent=None, usage_time=None,
                               context_state="waiting")
                out.update(model=model, effort=payload.get("effort") or payload.get("reasoning_effort")
                           or settings.get("reasoning_effort"), model_time=ts, model_turn_id=payload.get("turn_id"))
            if kind == "compacted" or event == "context_compacted":
                out.update(used_tokens=None, context_window=None, percent=None, usage_time=None,
                           context_state="waiting")
            if event == "token_count":
                info = payload.get("info") or {}
                used = (info.get("last_token_usage") or {}).get("total_tokens")
                window = info.get("model_context_window")
                if isinstance(used, int) and not isinstance(used, bool) and used >= 0 and isinstance(window, int) and window > 0:
                    out.update(used_tokens=used, context_window=window, percent=round(used / window * 100, 1),
                               usage_time=ts, context_state="available")
        return out

    def runtime_complete(self, out: dict) -> bool:
        return bool(out.get("model") and out.get("context_state") != "unavailable")

    def enrich_activity(self, record: dict, messages: list[dict], context: dict, ts: str):
        import activity_records
        p = record.get("payload") or {}
        kind = p.get("type")
        current = context.get("activity_turn")
        if record.get("type") == "response_item" and current:
            _command_activity(p, messages, context, ts)
            timing = context.get("activity_turns", {}).get(current, {})
            if kind == "function_call" and str(p.get("name", "")).split(".")[-1] == "request_user_input":
                context.setdefault("activity_waits", {})[p.get("call_id")] = current
                timing.setdefault("paused_at", activity_records.milliseconds(ts))
            elif kind == "function_call_output":
                waiting = context.setdefault("activity_waits", {}).pop(p.get("call_id"), None)
                if waiting:
                    clock = context["activity_turns"][waiting]
                    start = clock.pop("paused_at", None)
                    end = activity_records.milliseconds(ts)
                    if start is not None and end is not None:
                        clock["paused_ms"] = clock.get("paused_ms", 0) + max(0, end - start)
                        clock.setdefault("pauses", []).append([start, end])
            return current
        if kind in ("task_started", "task_complete", "turn_aborted"):
            for pending in context.pop("public_command_calls", {}).values():
                pending["tool_status"] = "unknown"
        if kind == "task_started":
            context["activity_turn"] = p.get("turn_id") or "start:" + ts
            context.setdefault("activity_turns", {})[context["activity_turn"]] = {
                "status": "running", "started_at": activity_records.milliseconds(ts), "pauses": []}
        turn = context.get("activity_turn")
        if kind in ("task_complete", "turn_aborted") and turn:
            context["activity_turns"][turn].update(
                status="stopped" if kind == "turn_aborted" else "completed",
                ended_at=activity_records.milliseconds(ts))
        item = p.get("item") or {}
        if kind == "item_completed" and item.get("type") in ("FileChange", "fileChange"):
            changes = []
            source_changes = item.get("changes") or []
            if isinstance(source_changes, dict):
                source_changes = [dict(value, path=path) for path, value in source_changes.items() if isinstance(value, dict)]
            for row in source_changes:
                if not isinstance(row, dict):
                    continue
                k = row.get("kind", "modify")
                k = k.get("type", "modify") if isinstance(k, dict) else row.get("type", k)
                patch = row.get("diff") or row.get("unified_diff")
                if k in ("add", "delete") and isinstance(row.get("content"), str):
                    content = row["content"].splitlines()
                    patch = "\n".join(difflib.unified_diff(
                        [] if k == "add" else content, content if k == "add" else [],
                        fromfile="/dev/null" if k == "add" else row["path"],
                        tofile=row["path"] if k == "add" else "/dev/null", lineterm=""))
                c = activity_records.change(row.get("path"), patch, k)
                if c and isinstance(row.get("move_path"), str):
                    c.update(kind="rename", destination=row["move_path"])
                if c:
                    changes.append(c)
            succeeded = str(item.get("status", "")).lower() in ("completed", "success", "succeeded")
            messages.append({
                "role": "tool", "text": "修改文件", "time": ts, "source_id": item.get("id"),
                "tool_status": "completed" if succeeded else "failed" if item.get("status") == "failed" else "unknown",
                "_changes": changes,
            })
        if kind == "item_completed" and item.get("type") == "McpToolCall":
            _plugin_completed(item, messages, context, ts)
        if kind == "item_completed" and item.get("type") == "CommandExecution":
            for m in messages:
                if m["role"] == "tool":
                    command = item.get("command")
                    m["detail"] = (command if isinstance(command, str) else json.dumps(command, ensure_ascii=False))[:16000]
                    m["result"] = str(item.get("aggregated_output") or "")[:16000]
                    m["tool_status"] = "failed" if item.get("exit_code", item.get("exitCode", 0)) not in (0, None) else "completed"
                    if (item.get("exit_code", item.get("exitCode")) == 1 and isinstance(command, str)
                            and re.match(r"^\s*(?:rg|ripgrep)\s", command)
                            and not re.search(r"[;&|<>\r\n`]", command) and not m["result"].strip()):
                        m["tool_status"] = "no_matches"
                        m["result"] = "搜索完成，没有匹配项"
        return turn

    def runtime(self, path) -> dict:
        return chats.runtime_info("codex", path)

    def catalog_entries(self, limit: int) -> list[dict]:
        import codex_apptools
        all_threads = chats.codex_threads(1000000)
        all_ids = {item["id"] for item in all_threads}
        fork_links = codex_apptools.load_fork_links()
        branch_parents: dict[str, str] = {}
        branch_kinds: dict[str, str] = {}
        for item in all_threads:
            tid = item["id"]
            ap = item.get("attached_parent") or ""
            if ap and ap != tid:
                branch_parents[tid] = ap
                branch_kinds[tid] = "side_chat"
                continue
            fp = fork_links.get(tid) or _fork_parent_of_path(item.get("path") or "")
            if fp and fp != tid:
                branch_parents[tid] = fp
                branch_kinds[tid] = "fork"

        tops = []
        grouped: dict[str, list[dict]] = {}
        for item in all_threads:
            tid = item["id"]
            root = _resolve_root(tid, all_ids, branch_parents)
            if root is None:
                tops.append(item)
            else:
                kid = dict(
                    app=self.id,
                    id=tid,
                    title=chats.one_line(item.get("title") or "（无标题）", 120),
                    cwd=item.get("cwd") or "",
                    folder=item.get("folder") or "",
                    updated=item.get("updated") or 0,
                    kind=branch_kinds.get(tid, "fork"),
                    parent=root,
                    readable=True,
                    status=_child_status({"rollout_path": item.get("path") or ""}),
                )
                grouped.setdefault(root, []).append(kid)

        roots = {item["id"] for item in tops}
        rows = _subagents()
        sub_parents = dict(branch_parents)
        for tid, row in rows.items():
            try:
                p = json.loads(row["source"])["subagent"]["thread_spawn"]["parent_thread_id"]
                if isinstance(p, str) and p:
                    sub_parents[tid] = p
            except (KeyError, ValueError, TypeError):
                continue
        for tid, row in rows.items():
            root = root_parent(tid, roots, sub_parents)
            if not root:
                continue
            path = (row.get("agent_path") or "").rstrip("/").rsplit("/", 1)[-1]
            title = " · ".join(v for v in (path, row.get("agent_nickname")) if v)
            title = title or row.get("title") or row.get("name") or row.get("agent_role") or "子智能体"
            cwd = chats._strip_unc(row.get("cwd") or "")
            kid = dict(app=self.id, id=tid, title=chats.one_line(title, 120),
                       cwd=cwd, folder=Path(cwd).name,
                       updated=row.get("updated_at_ms") or (row.get("updated_at") or 0) * 1000,
                       kind="subagent", parent=root, readable=True, status=_child_status(row))
            grouped.setdefault(root, []).append(kid)
        items = [attach_children(dict(item), grouped.get(item["id"], [])) for item in tops]
        return sorted(items, key=lambda item: (-item["updated"], item["id"]))[:limit]

    def children(self, tid, offset=0, limit=50):
        for row in self.catalog_entries(1000000):
            if row["id"] == tid:
                return paginate_children(row.get("children", []), offset, limit)
        raise NotFound("找不到这个对话，请刷新列表")

    def summary(self, item: dict) -> dict:
        return chats.summary_for(self, item)

    def read(self, conv_id: str, *, limit: int = 60, before: str = "",
             around: str = "", lite: bool = False) -> dict:
        return chats.conversation_for(self, conv_id, limit)

    def final_answer(self, message: dict) -> bool:
        return message.get("role") == "assistant" and message.get("phase") == "final_answer"

    def twins(self, a: dict, b: dict) -> bool:
        return chats.codex_twins(a, b)

    def project_group(self, item: dict):
        import chat_projects
        layout = chat_projects.codex_layout()
        placed = chat_projects.codex_group(item, layout)
        if placed is None:
            return None
        key, place = placed
        name = chat_projects.OTHER_NAME if key == chat_projects.OTHER_KEY else layout[0][key]["name"]
        return key, name, place

    def new_folder(self, group: dict) -> str:
        import chat_projects
        if group["key"] == chat_projects.OTHER_KEY:
            return ""
        roots = chat_projects.codex_layout()[0].get(group["key"], {}).get("roots") or []
        return roots[0] if roots else ""

    def _apptools_for(self, bridge):
        import codex_apptools
        existing = getattr(bridge, "_apptools_bridge", None)
        if existing is None:
            hooks = getattr(bridge, "_codex_hooks", None)
            existing = codex_apptools.AppToolsBridge(bridge, hooks=hooks)
            try:
                bridge._apptools_bridge = existing
            except Exception:
                pass
        elif existing.hooks is None and getattr(bridge, "_codex_hooks", None) is not None:
            existing.hooks = bridge._codex_hooks
        hooks = existing.hooks
        if hooks is not None and getattr(hooks, "auto_install_enabled", False) and not getattr(hooks, "installed_once", False):
            try:
                hooks.ensure_installed()
            except Exception:
                pass
        return existing

    def on_server_init(self, server) -> None:
        import codex_apptools
        import codex_hooks

        cfg = getattr(server, "cfg", {}) or {}
        apps = (getattr(server, "machine", {}) or {}).get("apps") or []
        log = getattr(getattr(server, "log", None), "write", lambda _t: None)
        bridge = getattr(server, "codex", None)
        if bridge is None:
            return
        import codex_question_dismiss
        bridge.dismiss_manager = codex_question_dismiss.DismissManager(
            bridge, enabled=cfg.get("codex_auto_dismiss_answered_questions", False),
            verified_version=cfg.get("codex_dismiss_verified_version", ""), log=log)
        apptools = self._apptools_for(bridge)

        def on_waiting(tid: str, card: dict) -> None:
            notifier = getattr(server, "notifier", None)
            if notifier is None:
                return
            try:
                item = chats.find(self.id, tid)
                what = str(card.get("question") or "Codex 在等你处理")[:90]
                notifier.asking(item, what)
            except Exception:
                pass

        hooks = codex_hooks.CodexHookServer(
            pop_queued=apptools.pop_queued_for_stop_hook,
            has_queued=apptools.queues.has_any,
            on_change=lambda tid: apptools._status_cache.pop(tid, None),
            on_waiting=on_waiting,
            on_env=getattr(getattr(server, 'delegations', None), 'record_env_link', None),
            log=log,
        )
        bridge._codex_hooks = hooks
        apptools.hooks = hooks
        try:
            if cfg.get("codex_hooks") is False:
                hooks.enabled = False
                codex_hooks.remove_hooks(log=log)
            elif self.id in apps:
                hooks.auto_install_enabled = True
                hooks.start()
                if codex_apptools.current_route() == "apptools":
                    hooks.ensure_installed()
        except Exception as exc:
            log(f"Codex 钩子初始化未完成：{exc}")

    def on_server_close(self, server) -> None:
        bridge = getattr(server, "codex", None)
        if bridge is None:
            return
        for attr in ("_apptools_bridge", "_codex_hooks"):
            obj = getattr(bridge, attr, None)
            if obj is not None:
                try:
                    obj.close()
                except Exception:
                    pass

    def uninstall(self, log) -> bool:
        import codex_hooks
        # False from remove_hooks() means "nothing of ours was there", not a failure: the old switch exited 0 too.
        codex_hooks.remove_hooks(log=log)
        return True

    def status_hint(self, cfg: dict) -> str:
        """Pending trust on the app-tools route: the one thing the user must do on this PC. Cached reads."""
        if cfg.get("codex_hooks") is False:
            return ""
        try:
            import codex_apptools
            if codex_apptools.current_route() != "apptools":
                return ""
            import codex_hooks
            if codex_hooks.read_trust_status() == "pending_trust":
                return codex_hooks.TRUST_HINT
        except Exception:
            pass
        return ""

    def wait_update(self, bridge, tid: str, timeout: float) -> bool:
        route, backend = self._backend(bridge)
        if route == "apptools" and getattr(backend, "hooks", None) is not None:
            backend.hooks.wait_change(tid, timeout)
            return True
        return False

    def _backend(self, bridge, *, force_route: bool = False):
        import codex_apptools
        route = codex_apptools.current_route(force=force_route)
        if route == "legacy":
            return "legacy", bridge
        if route == "apptools":
            return "apptools", self._apptools_for(bridge)
        return "none", bridge

    def watch(self, bridge, tid: str):
        route, _ = self._backend(bridge)
        if route != "legacy":
            return None
        try:
            return bridge.watch(tid)
        except Exception:
            return None

    def control(self, bridge, tid: str):
        route, backend = self._backend(bridge)
        if route == "none":
            return self._not_running_state(bridge, tid)
        return backend.status(tid)

    def _not_running_state(self, bridge, tid: str) -> dict:
        import codex_apptools
        import codex_control
        images = bridge.message_images(tid)
        by_req = codex_apptools.read_request_source_map(tid)
        if by_req:
            images = [
                {**row, "message_id": by_req[row["request_id"]]}
                if row.get("request_id") in by_req and not row.get("message_id")
                else row
                for row in images
            ]
        return {
            "available": False,
            "route": "none",
            "reason": codex_apptools.NOT_RUNNING_REASON,
            "questions": [],
            "plan": None,
            "catalog": codex_control.catalog(),
            "images": images,
        }

    def message_request_ids(self, tid: str) -> dict[str, str]:
        import codex_apptools
        return codex_apptools.read_source_request_map(tid)

    def merge_live(self, page: dict, entry, state, previous=None, lite: bool = False, public=None):
        import live_events
        return live_events.merge_live_messages(page, entry, state, previous, lite, public)

    def detect(self) -> bool:
        import machines

        def package(prefix: str) -> bool:
            packages = machines.LOCALAPPDATA / "Packages"
            return packages.is_dir() and any(packages.glob(prefix + "_*"))

        return package("OpenAI.Codex") or (machines.LOCALAPPDATA / "OpenAI" / "Codex").is_dir()

    # -- commands, references, usage, archives

    def commands(self, conv_id: str, *, references=None, deepseek=None) -> list:
        import codex_apptools
        import composer_commands
        import codex_control, codex_session
        route=codex_apptools.current_route()
        if route=='legacy':
            return [composer_commands.item(**v) for v in composer_commands.CODEX]
        if route!='apptools' or not codex_session.available():return []
        rows=[composer_commands.item(**composer_commands.COMPACT),
              composer_commands.item('plan','计划模式','先制定计划，确认后执行','任务'),
              composer_commands.item('goal','长任务目标','支持持续模式的模型会开启 Persistent，其他模型使用原生目标','目标')]
        if any('persistent' in m.get('efforts',[]) for m in codex_control.catalog()['models']):
            rows.append(composer_commands.item('persistent','持续模式','需要支持 Persistent 的模型，适合长任务','任务'))
        return rows

    def skill_roots(self, home, cwd: str, read_config, warnings: list, warn_fn) -> tuple[list, set]:
        import stat
        disabled = set()
        conf = read_config(home / ".codex/config.toml")
        skills = conf.get("skills", {})
        plugins = conf.get("plugins", {})
        if not isinstance(skills, dict) or not isinstance(plugins, dict):
            raise ValueError("Invalid skill/plugin configuration")
        rows = skills.get("config", [])
        if not isinstance(rows, list):
            raise ValueError("Invalid skill configuration")
        for row in rows:
            if not isinstance(row, dict):
                raise ValueError("Invalid skill rule")
            if row.get("enabled") is False and row.get("path"):
                disabled.add(str(Path(row["path"]).resolve()).casefold())
        roots = [
            (home / ".codex/skills", "个人技能", False),
            (home / ".codex/skills/.system", "内置技能", False),
            (home / ".agents/skills", "个人技能", False),
        ]
        for key, value in plugins.items():
            if not isinstance(value, dict):
                raise ValueError("Invalid plugin rule")
            if value.get("enabled") is not True or "@" not in key:
                continue
            plugin, market = key.rsplit("@", 1)
            base = home / ".codex/plugins/cache" / market / plugin
            try:
                versions = [p for p in base.iterdir() if re.fullmatch(r"\d+(?:\.\d+)*", p.name)]
                if not versions:
                    raise ValueError("No supported numeric plugin version")
                selected = max(versions, key=lambda p: tuple(map(int, p.name.split("."))))
                root = selected / "skills"
                if not stat.S_ISDIR(selected.stat().st_mode):
                    raise ValueError("Plugin version is not a directory")
                roots.append((root, plugin, False))
            except (OSError, ValueError) as exc:
                warn_fn(warnings, plugin, exc)
        current = Path(cwd) if cwd else None
        for parent in ([current, *current.parents] if current and current.is_absolute() else [])[:12]:
            if parent == home:
                break
            for name in (".agents/skills", ".codex/skills"):
                roots.insert(0, (parent / name, "项目技能 · " + parent.name, False))
        return roots, disabled

    def format_skills(self, skills: list[dict], *, native: bool = True) -> tuple[str, list[dict]]:
        if not native:
            lines = [f"请使用以下技能：{s['name']}（说明文件：{s['path']}）" for s in skills]
            return "\n".join(lines), []
        names = " ".join("$" + s["name"] for s in skills)
        native_items = [{"type": "skill", "name": s["name"], "path": s["path"]} for s in skills]
        return names, native_items

    def read_usage(self, svc, live: bool = False) -> dict:
        return svc._codex(bool(live))

    def redeem_usage(self, svc, body: dict) -> dict:
        import time
        import usage_limits
        with usage_limits._LOCK:
            cached = svc._cache[1] if svc._cache and svc._cache[1].get("source") == "live" else None
        result = usage_limits.codex_redeem(
            body.get("request_id"), body.get("credit_id"), svc.server_factory,
            data_dir=svc.data_dir, log=svc.log, cached=cached,
        )
        if result.get("usage"):
            with usage_limits._LOCK:
                svc._cache = (time.monotonic(), result["usage"])
        return result

    def rename_conv(self, svc, conv_id: str, title: str) -> dict:
        import uuid
        import archives
        import codex_apptools

        if codex_apptools.current_route(force=True) == "apptools":
            codex_apptools.AppToolsClient().call_tool(
                "set_thread_title", {"threadId": conv_id, "title": title}, thread_id=conv_id,
                turn_id=f"teleply-title-{uuid.uuid4()}", timeout=20, allow_wake=False)
            via = "desktop"
        else:
            server = archives.CodexServer()
            try:
                server.call("thread/name/set", {"threadId": conv_id, "name": title})
            finally:
                server.close()
            via = "app_server"
        return {"ok": True, "app": self.id, "id": conv_id, "title": title, "via": via}

    def archive_conv(self, svc, conv_id: str) -> None:
        import archives
        item = chats.find(self.id, conv_id)
        if chats.summary(item).get("status") == "running":
            raise archives.ArchiveError("这个对话正在运行，先停止这一轮再归档")
        with svc.lock, svc.server() as server:
            try:
                server.call("thread/archive", {"threadId": conv_id})
            except archives.CodexRefused as exc:
                if any(w in str(exc).lower() for w in archives.WRITER):
                    raise archives.ArchiveError(
                        "电脑上的 Codex 正开着这个对话（或刚开过），这段记录被它占着，现在归档不了。"
                        "过几分钟再试，或者在电脑上归档。"
                    ) from None
                raise archives.ArchiveError("Codex 没有归档：" + str(exc)) from None
        svc._tell_desktop("thread-archived", 2, conv_id)

    def unarchive_conv(self, svc, conv_id: str) -> None:
        import archives
        row = archives.codex_row(conv_id)
        if row is None:
            raise archives.ArchiveError("找不到这个 Codex 对话（可能已经删掉了）", 404)
        if row["archived"]:
            with svc.lock, svc.server() as server:
                try:
                    server.call("thread/unarchive", {"threadId": conv_id}, 60)
                except archives.CodexRefused as exc:
                    raise archives.ArchiveError("Codex 没有恢复：" + str(exc)) from None
            svc._tell_desktop("thread-unarchived", 1, conv_id)

    def archived_list(self, svc) -> list[dict]:
        import archives
        return [dict(v, can_delete=True) for v in archives.codex_rows("archived = 1")]

    def prepare_delete(self, conv_id: str) -> dict | None:
        import archives
        row = archives.codex_row(conv_id)
        if row is None:
            return {"app": self.id, "id": conv_id, "ok": True, "gone": True}
        if not row["archived"]:
            return {"app": self.id, "id": conv_id, "ok": False, "error": "只能删除已归档的对话"}
        return None

    def delete_convs(self, svc, conv_ids: list[str]) -> list[dict]:
        import archives
        results = []
        if conv_ids:
            with svc.lock, svc.server() as server:
                for tid in conv_ids:
                    try:
                        server.call("thread/delete", {"threadId": tid}, 60)
                        results.append({"app": self.id, "id": tid, "ok": True})
                    except archives.CodexRefused as exc:
                        results.append({"app": self.id, "id": tid, "ok": False, "error": str(exc)[:160]})
            for r in results:
                if r.get("ok") and not r.get("gone"):
                    svc._tell_desktop("thread-archived", 2, r["id"])
                    svc.log(f"手机上删除了 Codex 对话 {r['id']}")
        return results

    # -- notify hooks

    def notify_turn_end(self, lines: list[bytes]) -> dict | None:
        states = {"task_started": "running", "task_complete": "done", "turn_aborted": "stopped"}
        end = None
        for raw in lines:
            if b"event_msg" not in raw[:160]:
                continue
            try:
                rec = json.loads(raw)
            except ValueError:
                continue
            payload = rec.get("payload") or {}
            state = states.get(payload.get("type"))
            if state:
                ts = rec.get("timestamp") or ""
                end = {
                    "state": state,
                    "key": payload.get("turn_id") or ts,
                    "time": ts,
                    "text": chats.codex_answer(payload.get("last_agent_message") or ""),
                }
        return end

    def notify_step(self, name: str, argument: str = "") -> str | None:
        name = (name or "").strip()
        action = CODEX_STEPS.get(name)
        if name == "exec":
            text = (argument or "").lower()
            if "apply_patch" in text or "*** begin patch" in text:
                return "edit"
            if "web_search" in text or "search_query" in text or "web.run" in text:
                return "search"
            return "run"
        return action

    def notify_scan_record(self, scan: dict, rec: dict) -> None:
        kind = rec.get("type")
        payload = rec.get("payload") or {}
        ts = rec.get("timestamp") or ""
        if ts:
            scan["latest"] = ts
        event = payload.get("type") if kind == "event_msg" else None
        if event == "task_started":
            # 11-24 night: every turn starts clean. The record on this PC writes task_started before this turn's user
            # input (or heartbeat block), so a user's own turn after a heartbeat never counts as one.
            scan.update(state="running", started=ts, ended="", key=payload.get("turn_id") or ts, text="", action="",
                        raw_text="", abort_reason="", heartbeat=False, error=False,
                        automation_id="", automation_name="")
        elif event == "error":  # Codex marks the turn failed with this event; stream_error is only a reconnect hint
            scan["error"] = True
        elif event in ("task_complete", "turn_aborted"):
            raw = (payload.get("last_agent_message") or "") if event == "task_complete" else ""
            scan.update(
                state="stopped" if event == "turn_aborted" else "done",
                ended=ts,
                key=payload.get("turn_id") or scan["key"] or ts,
                text=chats.codex_answer(raw) if event == "task_complete" else scan["text"],
                raw_text=raw,
                abort_reason=(payload.get("reason") or "") if event == "turn_aborted" else "",
                action="",
            )
        elif event == "item_completed" and (payload.get("item") or {}).get("type") == "UserMessage":
            self._scan_automation(scan, chats._join_text((payload.get("item") or {}).get("content")))
        elif event == "item_completed" and (payload.get("item") or {}).get("type") in (
                "FunctionCallOutput", "CustomToolCallOutput"):
            self._scan_automation(scan, output_text((payload.get("item") or {}).get("output")))
        elif kind == "response_item":
            ptype = payload.get("type")
            if ptype in ("function_call", "custom_tool_call"):
                step = self.notify_step(str(payload.get("name") or ""), str(payload.get("input") or ""))
                if step:
                    scan["action"] = step
            elif ptype == "message" and payload.get("role") in ("user", "developer"):
                self._scan_automation(scan, chats._join_text(payload.get("content")))
            elif ptype in ("function_call_output", "custom_tool_call_output"):
                # Model-made heartbeat tasks arrive as a tool's output, not as a user message (11-24 night)
                self._scan_automation(scan, output_text(payload.get("output")))
            elif ptype == "item_completed" and (payload.get("item") or {}).get("type") == "CommandExecution":
                scan["action"] = "run"

    def _scan_automation(self, scan: dict, text: str) -> None:
        """This turn's automation input (11-24 night): a heartbeat block, or the Automation ID/name lines a cron run
        puts at the top of its user message. Both are whole texts, never searched inside other words."""
        block = heartbeat_input(text)
        if block is not None:
            scan["heartbeat"] = True
            found = _HEARTBEAT_ID.search(block)
            scan["automation_id"] = found.group(1).strip() if found else ""
            return
        ids = _AUTOMATION_ID.findall(text or "")
        names = _AUTOMATION_NAME.findall(text or "")
        if ids:
            scan["automation_id"] = ids[-1]
        if names:
            scan["automation_name"] = chats.one_line(names[-1], 80)

    def notify_decision(self, raw: str, heartbeat: bool, task: bool, failed: bool, mode: str,
                        automation_id: str) -> dict:
        """Codex's own rule for a phone notice (11-24 night): a heartbeat block or bare DONT_NOTIFY in the answer,
        the skip marks, and failed_runs_only from the task's automation.toml when the setting is 跟 Codex 一样."""
        import notify
        failed_only = False
        if task:
            if mode == "failed":
                failed_only = True
            elif mode == "codex":
                failed_only = notify.automation_failed_runs_only(automation_id, chats.CODEX_HOME)
        return notify.notice_decision(raw, heartbeat=heartbeat, task=task, failed=failed,
                                      failed_only=failed_only, off=(task and mode == "off"))

    def notify_conversations(self, limit: int, automations: str = "codex") -> tuple[list[dict], list[dict]]:
        """The conversations the phone hears about. 11-24: automations too, unless off; they are looked up
        separately (the newest ten) so that a pile of them never squeezes out the conversations a person had."""
        import sqlite3
        import notify
        try:
            rows = notify.chats._codex_rows(notify.CODEX_WHERE, (), limit)
        except sqlite3.Error:
            try:
                rows = notify.chats.codex_threads(limit)
            except sqlite3.Error:
                rows = []
        rows = list(rows)
        if automations != "off":
            try:
                extra = notify.chats._codex_rows(AUTOMATION_WHERE, (), AUTOMATION_LIMIT)
            except sqlite3.Error:
                extra = []
            known = {row.get("id") for row in rows}
            for row in extra:
                if row.get("id") in known:  # never twice (the two queries cannot overlap in the database)
                    continue
                item = dict(row)
                item["automation"] = True
                rows.append(item)
        return rows, []

    def notify_check_approvals(self, notifier, item: dict, conv: tuple, title: str, found) -> bool:
        import codex_apptools
        route = codex_apptools.current_route()
        if route == "legacy":
            return notifier._codex_approvals(item, conv, title, found)
        if route != "apptools":
            return False
        bridge = getattr(notifier, "bridge", None)
        hooks = getattr(bridge, "_codex_hooks", None) if bridge is not None else None
        if hooks is None:
            return False
        cards = hooks.pending_cards(item["id"])
        if cards:
            key = "pending:" + ",".join(sorted(str(v["request_id"]) for v in cards))
            previous = notifier.running.get(conv) or {}
            since = int(previous.get("since") or notifier.clock())
            notifier.running.pop(conv, None)
            notifier.waiting[conv] = {"since": since, "title": title, "item": item}
            if notifier.reported_approvals.get(conv) != key:
                notifier.reported_approvals[conv] = key
                source = "记录" if previous.get("source") == "记录" else "电脑注意到"
                notifier._tell(found, item, {
                    "state": "done", "key": key, "time": "", "asks": True,
                    "text": "Codex 在等你处理，请打开对话查看。",
                    "started": since, "ended": int(notifier.clock()),
                    "started_source": source,
                })
            return True
        if notifier.reported_approvals.pop(conv, None) is not None:
            notifier.waiting.pop(conv, None)
            notifier.running.pop(conv, None)
            notifier.reported_running.discard(conv)
        return False

    # -- new conversation hooks

    def new_options(self, svc) -> dict:
        import new_conversations
        result = {
            "models": [
                {
                    "id": m["id"],
                    "label": m["name"],
                    "efforts": [{"id": e, "label": e} for e in m["efforts"]],
                    "default_effort": m.get("default_effort"),
                }
                for m in new_conversations.codex_control.catalog()["models"]
            ],
            "note": "",
        }

        if CODEX_NEW_PERMISSION:
            result["permissions"] = {
                "options": [dict(value=value, name=name, description=description, confirm=value == "full")
                            for value, (name, description, _, _) in NEW_PERMISSIONS.items()],
                "default_label": "跟电脑上 Codex 的设置", "note": "",
            }
        return self._with_default_model(result, *configured_model())

    def validate_new_permission(self, permission: str, confirmed: bool) -> None:
        if not CODEX_NEW_PERMISSION:
            return super().validate_new_permission(permission, confirmed)
        validate_permission(permission, confirmed)

    def prepare_new_submission(self, svc, rid: str, data: dict, body: dict) -> None:
        if permission := body.get("permission"):
            data.update(permission=permission, permission_confirmed=body.get("permission_confirmed") is True)
        if data.get("projectless"):
            data["folder"] = svc._projectless_folder()

    def run_new(self, svc, rid: str, data: dict, trace) -> None:
        import codex_apptools
        import new_conversations
        route = codex_apptools.current_route()
        if route == "none":
            raise new_conversations.chats.SendNotSubmitted(codex_apptools.NOT_RUNNING_REASON)
        if route == "legacy":
            new_conversations.chats.require_send_desktop()
        if not data.get("id"):
            svc._empty_codex(rid, data)
        svc._save(
            rid,
            "prepared",
            data,
            {"message": "正在后台准备新对话…" if route == "apptools" else "正在连接桌面端的新对话…"},
        )
        if route == "apptools":
            apptools = self._apptools_for(svc.bridge)
            trace.phase("desktop_owner", "后台确认新对话记录")
            deadline = new_conversations.time.monotonic() + new_conversations.TAKEOVER_SECONDS
            while True:
                try:
                    apptools.client.read_thread(data["id"], include_turns=False)
                    break
                except codex_apptools.AppToolsError as exc:
                    if exc.code in ("unauthorized", "protocol_incompatible", "codex_not_running", "window_not_ready"):
                        raise new_conversations.chats.InputNotSubmitted(str(exc)) from exc
                    if new_conversations.time.monotonic() >= deadline:
                        raise new_conversations.chats.InputNotSubmitted(
                            f"新对话已创建，后台 {new_conversations.TAKEOVER_SECONDS} 秒内未能读取该对话；请稍后发送保留的草稿"
                        ) from exc
                    new_conversations.time.sleep(0.3)
                except Exception as exc:
                    if new_conversations.time.monotonic() >= deadline:
                        raise new_conversations.chats.InputNotSubmitted(
                            f"新对话已创建，后台 {new_conversations.TAKEOVER_SECONDS} 秒内未能读取该对话；请稍后发送保留的草稿"
                        ) from exc
                    new_conversations.time.sleep(0.3)
            settings = {}
            if data.get("settings"):
                settings = svc._picked({"model": data.get("default_model"), "effort": data.get("default_effort"),
                                        "mode": "default", "service_tier": None}, data["settings"])
            submitted_settings = (data.get("submitted") or {}).get("settings")
            if (
                codex_apptools._is_plan_mode_requested(data.get("settings"))
                or codex_apptools._is_plan_mode_requested(submitted_settings)
            ):
                settings = {**settings, "mode": "plan"}
            trace.phase("bind", "准备首条消息与附件")
            svc._bind(rid, data)
            svc._save(rid, "dispatching", data, {"message": "正在提交首条消息…"})
            answer = apptools.send(
                {
                    "id": data["id"],
                    "request_id": rid,
                    "text": data["text"],
                    "attachments": data["attachments"],
                    "references": data["references"],
                    "settings": settings or None,
                },
                timing=trace.phase,
            )
            if not (answer.get("accepted") or answer.get("delivered")):
                raise new_conversations.chats.ChatError(answer.get("text") or answer.get("message") or "首条消息结果尚未确认")
            if codex_apptools.PLAN_MODE_IGNORED_NOTE in str(answer.get("text") or ""):
                data["accepted_message"] = str(answer["text"])
            return
        trace.phase("desktop_open", "在桌面打开新对话")
        new_conversations.chats.require_send_desktop()
        new_conversations.os.startfile("codex://threads/" + data["id"])
        trace.phase("desktop_owner", "等待桌面接管对话")
        deadline = new_conversations.time.monotonic() + new_conversations.TAKEOVER_SECONDS
        reopen = new_conversations.time.monotonic() + new_conversations.REOPEN_SECONDS
        while True:
            try:
                owner, snapshot = svc.bridge._pipe().snapshot(data["id"], 5, timing=trace.phase)
                if snapshot.get("id") == data["id"]:
                    break
            except Exception:
                now = new_conversations.time.monotonic()
                if now >= deadline:
                    raise new_conversations.chats.InputNotSubmitted(
                        f"新对话已创建，桌面端 {new_conversations.TAKEOVER_SECONDS} 秒内没有接管；请打开该对话后发送保留的草稿"
                    )
                if now >= reopen:
                    trace.phase("desktop_reopen", "再次在桌面打开新对话")
                    new_conversations.chats.require_send_desktop()
                    new_conversations.os.startfile("codex://threads/" + data["id"])
                    reopen = now + new_conversations.REOPEN_SECONDS
                new_conversations.time.sleep(0.5)
        settings = svc._desktop_settings(data, snapshot, trace)
        if data.get("settings"):
            settings = svc._picked(settings, data["settings"])
        trace.phase("bind", "准备首条消息与附件")
        svc._bind(rid, data)
        svc._save(rid, "dispatching", data, {"message": "正在提交首条消息…"})
        answer = svc.bridge.send(
            {
                "id": data["id"],
                "request_id": rid,
                "text": data["text"],
                "attachments": data["attachments"],
                "references": data["references"],
                "settings": settings,
            },
            timing=trace.phase,
        )
        if not (answer.get("accepted") or answer.get("delivered")):
            raise new_conversations.chats.ChatError(answer.get("text") or answer.get("message") or "首条消息结果尚未确认")

    def reconcile_new_status(self, svc, rid: str, state: str, data: dict, result: dict) -> tuple[str, dict]:
        if data.get("id") and state in ("dispatching", "unconfirmed") and svc._codex_accepted(rid, data):
            state, result = "accepted", {"message": "首条消息已送达"}
            svc._save(rid, state, data, result)
        return state, result

    def handle_new_error(self, svc, rid: str, state: str, data: dict, trace, exc: Exception) -> tuple[bool, bool]:
        if state == "dispatching" and data.get("id") and svc._late_receipt(rid, data, trace):
            trace.finish()
            svc._save(rid, "accepted", data, {"message": "首条消息已送达"})
            svc._log(data, trace, f"送达（Codex 先回了「{str(exc)[:80]}」，记录里随后有了这条消息）")
            return True, False
        safe = isinstance(exc, chats.SendNotSubmitted) and state != "dispatching"
        if state == "dispatching" and data.get("id"):
            try:
                safe = svc.bridge.receipt(data["id"], rid).get("state") == "unknown"
            except Exception:
                pass
        return False, safe

    def check_new_retry(self, svc, data: dict) -> None:
        if data.get("projectless") and not Path(data["folder"]).is_dir():
            raise chats.ChatError("无项目对话的文件夹已不在，请重新新建")

    # -- desktop & delivery hooks

    def is_our_delivery(self, rec: dict, want: str) -> bool:
        payload = rec.get("payload") or {}
        if payload.get("type") == "item_completed":
            item = payload.get("item") or {}
            if item.get("type") == "UserMessage":
                raw_text, _ = chats._unwrap_hook_prompt(chats._join_text(item.get("content")))
                return want in chats.norm(raw_text)
            if item.get("type") == "HookPrompt":
                return want in chats.norm(chats._hook_prompt_item_text(item))
            if item.get("type") == "FunctionCallOutput":
                raw_text = chats._codex_delegation_raw_text(item)
                if raw_text and want in chats.norm(raw_text):
                    return True
        if payload.get("type") == "user_message":
            raw_text, _ = chats._unwrap_hook_prompt(payload.get("message") or "")
            return want in chats.norm(raw_text)
        return False

    def desktop_send(self, desktop, item: dict, text: str, images=None, replace=None) -> None:
        desktop._send_codex(item, text)

    def desktop_open(self, desktop, item: dict) -> None:
        import os
        os.startfile(f"codex://threads/{item['id']}")
        desktop._front(chats.CODEX_PROCESS, 6.0)

    def resolve_aliases(self, server, tid: str, ids: list[str]) -> dict:
        route, backend = self._backend(server.codex)
        if route == "apptools":
            return backend.delivery_locations(tid, ids)
        return server.codex.delivery_locations(tid, ids)

    def chat_send_with_references(self, handler, body: dict) -> dict:
        raise chats.InputNotSubmitted("页面版本已过期，请刷新后通过 Codex 控制通道发送；草稿已保留")

    def _upload_for_chat(self, handler, tid: str, name: str, raw: bytes) -> dict:
        return handler.server.codex.upload(tid, name, raw, self.id)

    # -- HTTP action handlers (shared by /api/agents/codex/* and /api/codex/*)

    def _run_codex_get(self, handler, fn) -> None:
        import codex_control
        try:
            fn()
        except (codex_control.ControlError, chats.ChatError, OSError) as exc:
            handler._json({"error": str(exc)}, getattr(exc, "status", 400))

    def _run_codex_post(self, handler, body: dict, fn, *, require_running: bool = True, sending=False) -> None:
        import traceback
        import codex_apptools
        import codex_control
        route, backend = self._backend(handler.server.codex)
        try:
            if require_running and route == "none":
                raise codex_apptools.AppToolsError(
                    codex_apptools.NOT_RUNNING_REASON, 409, code="codex_not_running", not_submitted=True
                )
            handler._json(fn(backend))
        except (codex_control.ControlError, chats.ChatError, OSError, ValueError, TypeError) as exc:
            from archives import CodexRefused
            not_submitted = isinstance(exc, CodexRefused) or bool(getattr(exc, "not_submitted", False))
            if isinstance(exc, codex_control.ControlError) and not hasattr(exc,"not_submitted") and body.get("request_id"):
                try:
                    not_submitted = backend.receipt(str(body.get("id", "")), str(body["request_id"]))["state"] in ("unknown", "rejected")
                except Exception:
                    pass
            from .base import rejected_send
            handler._json(
                {**(rejected_send(body, exc) if not_submitted and sending else {}),
                 "error": str(exc), "not_submitted": not_submitted, "code": getattr(exc, "code", None),
                 **({"reason_code": exc.reason_code} if getattr(exc, "reason_code", "") else {})},
                getattr(exc, "status", 400),
            )
        except Exception:
            handler.log.write(traceback.format_exc())
            handler._json({"error": "Codex 操作结果未确认，请检查对话；不会自动重试"}, 500)

    def attach_capabilities_now(self, handler, conv_id, data):
        data = super().attach_capabilities_now(handler, conv_id, data)
        # App Tools async questions are answered through the active conversation.
        # They do not rely on a PreToolUse hook and confer no approval capability.
        if (isinstance(data, dict) and data.get("route") == "apptools"
                and (data.get("capabilities_now") or {}).get("send_modes")
                and any(q.get("kind") == "async" and q.get("status") == "pending" and q.get("answerable")
                        for q in data.get("questions") or [] if isinstance(q, dict))):
            data["capabilities_now"] = {**data["capabilities_now"], "answer": True}
            data["capability_notes"] = {k:v for k,v in (data.get("capability_notes") or {}).items() if k != "answer"}
            if data.get("running") and not any(q.get("kind") != "async" and q.get("status") == "pending"
                                               for q in data["questions"]):
                data["modes_now"] = {**data["modes_now"], "enter": "steer"}
        return data

    def http_state(self, handler) -> None:
        q = handler._query()
        def run():
            tid = q.get("id", "")
            route, backend = self._backend(handler.server.codex)
            if route == "none":
                data = self._not_running_state(handler.server.codex, tid)
            else:
                data = backend.status(tid, fresh=q.get("fresh") == "1")
            if hasattr(handler.server, "tasks"):
                handler.server.tasks.observe(tid, data)
            handler._json(self.attach_capabilities_now(handler, tid, data))
        self._run_codex_get(handler, run)

    def http_receipt(self, handler) -> None:
        q = handler._query()
        def run():
            tid, rid = q.get("id", ""), q.get("request_id", "")
            route, backend = self._backend(handler.server.codex)
            if route == "apptools":
                handler._json(backend.receipt(tid, rid))
            else:
                handler._json(handler.server.codex.receipt(tid, rid))
        self._run_codex_get(handler, run)

    def _with_server_ms(self, handler, started: float, result):
        """11-27 S3: protocol-2 answers say how long this computer spent; old phones see no change."""
        import remote
        ms = remote.server_ms_for(handler, started)
        if ms is None or not isinstance(result, dict):
            return result
        return {**result, "server_ms": ms}

    def http_send(self, handler, body: dict) -> None:
        import time
        started = time.monotonic()
        def run(bridge):
            if hasattr(type(bridge), "send_planned"):
                result = bridge.send_planned(body)
            else:
                result = bridge.send(body)
            result["accepted_at"] = int(time.time() * 1000)
            return self._with_server_ms(handler, started, result)
        self._run_codex_post(handler, body, run, sending=True)

    def http_stop(self, handler, body: dict) -> None:
        payload = body
        if "turn_id" not in body and body.get("expected_turn"):
            payload = {**body, "turn_id": body["expected_turn"]}
        self._run_codex_post(handler, payload, lambda bridge: bridge.stop_turn(payload))

    def http_queue(self, handler, body: dict) -> None:
        import time
        if body.get("action") == "cancel" and not body.get("message_id"):
            import uuid
            import codex_control
            _, backend = self._backend(handler.server.codex)
            try:
                backend.queue_action({**body, "request_id": uuid.uuid4().hex, "message_id": body.get("request_id")})
            except codex_control.ControlError as exc:
                if exc.code == "queue_item_missing" or "已离开队列" in str(exc):
                    return handler._json({"reason_code": "already_sent"}, 409)
                return handler._json({"error": str(exc)}, exc.status)
            return handler._json({"ok": True, "state": "cancelled"})
        payload = body
        if "message_id" not in body and body.get("item_id"):
            action_map = {"steer": "promote", "remove": "delete"}
            payload = {
                **body,
                "message_id": body["item_id"],
                "action": action_map.get(body.get("action"), body.get("action")),
            }
        started = time.monotonic()
        self._run_codex_post(
            handler, payload,
            lambda bridge: self._with_server_ms(handler, started, bridge.queue_action(payload)),
        )

    def http_kill_command(self, handler, body: dict) -> None:
        """11-27 S2: end only the running command; the turn goes on and the phone's steer goes in next."""
        import codex_apptools
        import time

        started = time.monotonic()

        def run(_bridge):
            tid = str(body.get("id", ""))
            bridge = getattr(handler.server, "codex", None)
            hooks = getattr(bridge, "_codex_hooks", None)
            if hooks is None or not getattr(hooks, "is_trusted", lambda: False)():
                raise codex_apptools.AppToolsError(
                    "请在电脑上结束命令（在 Codex 设置 → Hooks 信任遥应钩子后，才能从手机结束命令）",
                    409,
                    code="hooks_not_trusted",
                    not_submitted=True,
                )
            try:
                item = chats.find("codex", tid)
            except chats.ChatError as exc:
                raise codex_apptools.AppToolsError(
                    "找不到这个对话（可能已归档或删掉了）", 404, code="thread_not_found", not_submitted=True
                ) from exc
            path = Path(item["path"]) if isinstance(item, dict) and item.get("path") else None
            state = codex_apptools.latest_turn_state(path)
            command = codex_apptools.command_state(state, hooks, tid)
            if command is None:
                raise codex_apptools.AppToolsError(
                    "Codex 现在没有正在跑的命令，这一轮照常继续",
                    409,
                    code="no_running_command",
                    not_submitted=True,
                )
            if not command.get("can_kill"):
                raise codex_apptools.AppToolsError(
                    "手机现在结束不了这条命令（可能是沙盒里跑的）；等它自己结束，或在电脑上停止",
                    409,
                    code="command_not_killable",
                    not_submitted=True,
                )
            result = hooks.kill_command(tid, turn_id=str(body.get("turn_id") or ""))
            if not result.get("killed"):
                raise codex_apptools.AppToolsError(
                    str(result.get("text") or "没找到这条命令的进程，可能已经结束了；请刷新后看看"),
                    409,
                    code="command_not_found",
                    not_submitted=True,
                )
            return self._with_server_ms(handler, started, result)

        self._run_codex_post(handler, body, run)

    def http_fork(self, handler, body: dict) -> None:
        import codex_apptools
        import codex_control
        try:
            route, backend = self._backend(handler.server.codex)
            if route == "legacy":
                handler._json({"error": "老版 Codex 管道不支持从手机分叉对话", "code": "unsupported", "not_submitted": True}, 400)
                return
            if route != "apptools":
                handler._json({"error": codex_apptools.NOT_RUNNING_REASON, "code": "codex_not_running", "not_submitted": True}, 409)
                return
            result = backend.fork(body)
            history = getattr(getattr(handler, "server", None), "history", None)
            if history is not None:
                history.invalidate()
            handler._json(result)
        except (codex_control.ControlError, chats.ChatError) as exc:
            handler._json(
                {"error": str(exc), "code": getattr(exc, "code", "") or None,
                 "not_submitted": bool(getattr(exc, "not_submitted", False))},
                getattr(exc, "status", 400),
            )

    def http_post(self, handler, sub: str, body: dict) -> None:
        if sub == "tool-image":
            if handler._console_local_only():
                from tool_images import serve_record_image
                serve_record_image(handler, self.id, body)
            return
        if sub == "kill-command":
            self.http_kill_command(handler, body)
            return
        if sub == "fork":
            self.http_fork(handler, body)
            return
        super().http_post(handler, sub, body)

    def pending_source(self, handler, conv_id: str) -> dict:
        route, backend = self._backend(handler.server.codex)
        if route == "none":
            return self._not_running_state(handler.server.codex, conv_id)
        return backend.status(conv_id, fresh=True)

    def http_answer(self, handler, body: dict) -> None:
        if "pending_id" in body:
            return self.http_answer_pending(handler, body)
        self._run_codex_post(handler, body, lambda bridge: bridge.answer(body))

    def http_open(self, handler, body: dict) -> None:
        import traceback
        import codex_control
        tid = str(body.get("id", ""))
        try:
            handler.desktop.run(handler.desktop.open, self.id, tid, timeout=45)
            route, backend = self._backend(handler.server.codex, force_route=True)
            if route == "apptools":
                result = backend.confirm_open(tid)
            else:
                result = handler.server.codex.confirm_open(tid)
        except (chats.ChatError, codex_control.ControlError) as exc:
            handler._json({"ok": False, "error": str(exc), "text": str(exc),
                           "code": getattr(exc, "code", None) or None}, 400)
            return
        except TimeoutError:
            handler._json({"ok": False, "error": "超过 45 秒没做完"}, 504)
            return
        except Exception as exc:
            handler.log.write(traceback.format_exc())
            text = f"{type(exc).__name__}: {str(exc).splitlines()[0][:200] if str(exc) else ''}"
            handler._json({"ok": False, "error": text, "text": text}, 500)
            return
        handler._json(result if isinstance(result, dict) else {"ok": True, "result": result})

    def http_legacy_get(self, handler, sub: str) -> None:
        import codex_control
        if sub == "state":
            self.http_state(handler)
            return
        if sub == "receipt":
            self.http_receipt(handler)
            return
        q = handler._query()
        bridge = handler.server.codex
        def run():
            if sub == "image":
                meta = bridge.attachment(q.get("id", ""))
                file = bridge.data_root / meta["id"] / ("thumb.png" if q.get("thumb") == "1" else "image.png")
                handler._send(200, file.read_bytes(), "image/png", {"X-Content-Type-Options": "nosniff"})
            elif sub == "attachments":
                items = []
                for ident in q.get("ids", "").split(",")[:5]:
                    try:
                        items.append(bridge.public_attachment(bridge.attachment(ident, q.get("id", ""))))
                    except codex_control.ControlError:
                        continue
                handler._json({"items": items})
            else:
                handler._json({"error": "没有这个接口"}, 404)
        self._run_codex_get(handler, run)

    def http_legacy_post(self, handler, sub: str, body: dict) -> None:
        import codex_control
        if sub == "send":
            self.http_send(handler, body)
        elif sub == "stop":
            self.http_stop(handler, body)
        elif sub == "kill-command":
            self.http_kill_command(handler, body)
        elif sub == "answer":
            self.http_answer(handler, body)
        elif sub == "queue-action":
            self.http_queue(handler, body)
        elif sub == "remove-attachment":
            self._run_codex_post(
                handler, body,
                lambda _bridge: handler.server.codex.remove_attachment(str(body.get("id", "")), str(body.get("attachment", ""))),
                require_running=False,
            )
        else:
            def _missing(_bridge):
                raise codex_control.ControlError("没有这个接口", 404)
            self._run_codex_post(handler, body, _missing, require_running=False)


AGENT = CodexAgent
