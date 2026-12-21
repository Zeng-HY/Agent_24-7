"""Claude Code desktop: files, UI Automation and its hook."""

from __future__ import annotations

from datetime import datetime
from functools import lru_cache
import difflib
import json
import secrets
import traceback

import chats
import composer_commands
import claude_headless  # registers Teleply's own session index with chats.claude_sessions()
import claude_hooks
import codex_control
import tool_images
import claude_context
import claude_usage

from .base import rejected_send, Agent, NotFound, make_manifest, attach_children, child_row, paginate_children, readonly_child


def hook_settings(cfg: dict, claude: bool, log) -> None:
    """Claude Code's hook to this service in Claude's user settings (claude_hooks.py), kept to this port and key; taken
    out again with "claude_hooks": false in remote_config.json. A computer without Claude is left alone."""
    import secrets
    import traceback

    import claude_hooks
    try:
        if cfg.get("claude_hooks") is False:
            claude_hooks.remove(log)
        elif claude:
            if not cfg.get("claude_hook_key"):
                cfg["claude_hook_key"] = secrets.token_urlsafe(18)
                import remote
                remote.save_config(cfg)
            claude_hooks.install(f"http://127.0.0.1:{cfg['port']}{claude_hooks.PATH}{cfg['claude_hook_key']}", log)
    except Exception:
        log("Claude 的 hook 设置没改成\n" + traceback.format_exc())


CLAUDE_STEPS = {
    "Bash": "run",
    "PowerShell": "run",
    "Edit": "edit",
    "Write": "edit",
    "MultiEdit": "edit",
    "NotebookEdit": "edit",
    "Read": "read",
    "Grep": "read",
    "Glob": "read",
    "WebSearch": "search",
    "WebFetch": "search",
}


_CHILD_MARK = "::subagent::"
_BTW_READONLY_NOTE = "这是 Claude 侧边对话，目前支持查看记录，发消息或停止请到电脑端操作"


def _claude_lineage(item: dict) -> tuple[str, str]:
    """Return (parent_id, kind) for a Claude side chat / fork / task sideSession, else ('', '')."""
    if item.get("lineage_detached"):
        return "", ""
    tid = item.get("id") or ""
    sf = item.get("spawned_from")
    fk = str(item.get("forked_from") or "").strip()
    if isinstance(sf, dict):
        parent = str(sf.get("sessionId") or fk or "").strip()
        if not parent or parent == tid:
            return "", ""
        if sf.get("btw"):
            return parent, "side_chat"
        if sf.get("sideSession"):
            kind = "fork" if (sf.get("userFork") or sf.get("handOff")) else "side_session"
            return parent, kind
    return "", ""


def _resolve_root(tid: str, all_ids: set[str], parents: dict[str, str]) -> str | None:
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


def _is_btw_session(conv_id: str) -> bool:
    if not conv_id:
        return False
    for item in chats.claude_sessions(100000):
        if item["id"] == conv_id:
            sf = item.get("spawned_from")
            return isinstance(sf, dict) and bool(sf.get("btw"))
    return False


def _btw_kind(conv_id: str) -> str:
    """Identify the origin of a side chat, or return an empty string for ordinary chats."""
    if not _is_btw_session(conv_id):
        return ""
    item = next((s for s in chats.claude_sessions(100000) if s["id"] == conv_id), None)
    return "teleply" if item is not None and item.get("headless") is True else "desktop"


def _refuse(tid: str, reason: str, text: str) -> chats.InputNotSubmitted:
    claude_headless._note(f"Claude 消息没发出去：{reason} {tid[:14]}")
    return chats.InputNotSubmitted(text)


@lru_cache(maxsize=4096)
def _child_details(path, log_stamp, meta_stamp, owner_alive: bool | None = None):
    try:
        meta = json.loads(path.with_suffix(".meta.json").read_bytes()) if meta_stamp else {}
    except (ValueError, OSError):
        meta = {}
    if not isinstance(meta, dict):
        meta = {}
    title = next((v.strip() for v in (meta.get("description"), meta.get("agentType"))
                  if isinstance(v, str) and v.strip()), "")
    if not title:
        with path.open("rb") as stream:
            for raw in stream:
                try:
                    record = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(record, dict) and record.get("type") == "user":
                    message = record.get("message")
                    content = message.get("content") if isinstance(message, dict) else None
                    if isinstance(content, (str, list)):
                        text = ClaudeAgent._claude_text(content).strip()
                        if text:
                            title = text.splitlines()[0][:80]
                            break
    phase = meta.get("workflowPhase")
    if isinstance(phase, str) and phase.strip():
        title = phase.strip()[:60] + " · " + (title or "子智能体")
    state = {"running": False}
    if meta.get("finished") is not True:
        # Workflow tool results can explicitly end a worker without an assistant end_turn.
        lines, _ = chats.read_tail(path, 32 << 10)
        try:
            last = json.loads(lines[-1]) if lines else {}
        except ValueError:
            last = {}
        if not isinstance(last, dict) or last.get("toolEndsTurn") is not True:
            _, state = chats.parse_claude(lines, include_sidechain=True)
            if isinstance(last, dict) and last.get("type") == "api-request":
                state = {"running": True}
    if owner_alive is False and state.get("running"):
        state = {**state, "running": False, "status": "stopped"}
    return path, log_stamp[1], title or "子智能体", state


def _child_stamps(root):
    """Claude writes flat agents and workflows/wf_*/agent-* under this session only."""
    import stat
    import re
    def safe(info):
        return not (stat.S_ISLNK(info.st_mode) or
                    getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)

    if not safe(root.parent.lstat()) or not safe(root.lstat()):
        return ()
    directories = [root]
    workflows = root / "workflows"
    if workflows.is_dir() and safe(workflows.lstat()):
        for sub in workflows.iterdir():
            if not re.fullmatch(r"wf_[a-zA-Z0-9_-]+", sub.name):
                continue
            try:
                info = sub.lstat()
                if safe(info) and stat.S_ISDIR(info.st_mode):
                    directories.append(sub)
            except OSError:
                continue
    stamps = []
    for directory in directories:
        try:
            import os
            prefix = "" if directory == root else directory.relative_to(root).as_posix() + "/"
            with os.scandir(directory) as entries:
                for entry in entries:
                    if not re.fullmatch(r"agent-[a-zA-Z0-9_-]+[.](jsonl|meta[.]json)",entry.name):
                        continue
                    try:
                        info = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    if safe(info) and stat.S_ISREG(info.st_mode) and info.st_size:
                        stamps.append((prefix + entry.name, info.st_size, info.st_mtime_ns))
        except OSError:
            continue
    return tuple(sorted(stamps))


@lru_cache(maxsize=1024)
def _child_files(directory, directory_mtime, signature, owner_alive=None):
    stamps = {name: (size, mtime) for name, size, mtime in signature}
    files = []
    for name, stamp in stamps.items():
        if name.endswith(".jsonl"):
            path = directory / name
            try:
                files.append(_child_details(path, stamp, stamps.get(name[:-6] + ".meta.json"), owner_alive))
            except OSError:
                continue
    return files


def _own_turn_running(tid: str) -> bool:
    """True while a windowless turn Teleply itself started is running in this conversation."""
    try:
        item = chats.find("claude", tid)
    except chats.ChatError:
        return False
    cli_id = str(item.get("cli") or (tid[6:] if tid.startswith("local_") else "")).strip()
    return bool(cli_id and claude_headless.is_busy_headless(cli_id))


def _use_quiet_state(tid: str) -> bool:
    """Use native quiet state while a windowless turn runs or for headless-only sessions without a desktop tab."""
    try:
        item = chats.find("claude", tid)
    except chats.ChatError:
        return False
    cli_id = str(item.get("cli") or (tid[6:] if tid.startswith("local_") else "")).strip()
    busy = bool(cli_id and claude_headless.is_busy_headless(cli_id))
    return busy or item.get("headless") is True


_NEW_PERMISSION_ALIASES = {
    "manual": "manual",
    "default": "manual",
    "ask": "ask",
    "ask permissions": "ask",
    "auto": "auto",
    "plan": "plan",
    "plan mode": "plan",
}


def _normalize_new_permission(value) -> str | None:
    if not isinstance(value, str):
        return None
    return _NEW_PERMISSION_ALIASES.get(value.strip().lower())


def _merge_new_permissions(raw_perms, *, include_standard: bool) -> dict:
    from claude_control import new_permissions
    base = new_permissions([])
    std_by_val = {opt["value"]: opt for opt in base["options"]}
    perms = dict(raw_perms) if isinstance(raw_perms, dict) else {}
    existing = perms.get("options") if isinstance(perms.get("options"), list) else []
    merged: list[dict] = []
    seen: set[str] = set()
    for opt in existing:
        if not isinstance(opt, dict):
            continue
        val = _normalize_new_permission(opt.get("value"))
        if val is None:
            continue
        if include_standard and val == "ask":
            val = "manual"
        if val in seen:
            continue
        seen.add(val)
        std = std_by_val.get("manual" if val == "ask" else val, {})
        raw_name = str(opt.get("name") or "").strip()
        if include_standard and val == "manual" and raw_name.lower() in ("", "ask", "ask permissions", "default"):
            name = std.get("name", "Manual")
        else:
            name = raw_name or (val.title() if val == "ask" else std.get("name", val.title()))
        merged.append({
            "value": val,
            "name": name,
            "description": opt.get("description") if opt.get("description") is not None else std.get("description", ""),
            "confirm": val == "auto",
        })
    if include_standard or not merged:
        for val in ("auto", "manual", "plan"):
            if val not in seen:
                merged.append(dict(std_by_val[val]))
    return {
        **base,
        **{k: v for k, v in perms.items() if k != "options" and v not in (None, "")},
        "options": merged,
    }


_ACTIVE_SDK = None




class ClaudeAgent(Agent):
    id = "claude"
    supports_queue_cancel = True
    hook_path = claude_hooks.PATH
    home_list = True
    new_requires_desktop = False
    _own_sdk = None

    @property
    def _sdk(self):
        return self._own_sdk if self._own_sdk is not None else _ACTIVE_SDK

    @_sdk.setter
    def _sdk(self, value):
        self._own_sdk = value

    def _sdk_from_server(self, source):
        server = vars(source).get("server", source) if hasattr(source, "__dict__") else source
        services = vars(server).get("agent_services") if hasattr(server, "__dict__") else None
        entry = services.get(self.id) if isinstance(services, dict) else None
        if isinstance(entry, dict):
            return entry.get("sdk")
        return vars(server).get("claude_sdk") if hasattr(server, "__dict__") else None

    def _owned_sdk(self, source, tid):
        sdk = self._sdk_from_server(source)
        return sdk if sdk is not None and sdk.owns(tid) is True else None

    @staticmethod
    def _sdk_row(row):
        from pathlib import Path
        cwd = row.get("cwd") or ""
        folder = row.get("folder") if row.get("folder") is not None else (Path(cwd).name if cwd else "")
        updated = row.get("updated") or 0
        created = row.get("created") if row.get("created") is not None else updated
        return dict(row, app="claude", cwd=cwd, folder=folder, origin=row.get("origin") or cwd,
                    pinned=bool(row.get("pinned", False)), created=created, updated=updated,
                    backend_managed=True)

    @staticmethod
    def _desktop_match(rows, item):
        cli = item.get("cli") or item["id"].removeprefix("sdk_")
        return next((row for row in rows if row["id"].startswith("local_") and row.get("cli") == cli), None)

    @staticmethod
    def _adopted(row, item):
        return dict(row, backend_managed=True, desktop_adopted=True, canonical_id=row["id"], sdk_id=item["id"])

    requires_running_state = False
    relative_links = True
    mark_next_open = True
    has_skills = True
    archive_order = 30
    new_requires_desktop = False
    desktop_process = chats.CLAUDE_PROCESS
    desktop_send_text = "已提交，等待对话记录确认"
    delivery_markers = (b"enqueue", b'"user"', b'"queued_command"')

    def build_manifest(self) -> dict:
        return make_manifest(
            ident="claude",
            zh="Claude",
            en="Claude",
            order=20,
            color="#D97757",
            icon={"kind": "builtin", "key": "claude"},
            legacy=True,
            min_protocol=1,
            capabilities={
                "list": True,
                "read": True,
                "search": True,
                "open": True,
                "stop": True,
                "queue": False,
                "steer": True,
                "approve": True,
                "answer": True,
                "new": True,
                "new_projectless": True,
                "new_permission": False,
                "new_permission_options": True,
                "archive": True,
                "restore": True,
                "delete": False,
                "usage": True,
                "waiting": True,
                "attachments": True,
                "slash_commands": True,
                "settings": ["model", "effort", "permission", "mode"],
                "delivery_modes_running": ['steer', 'queue'],
                "images_in": ['send', 'steer', 'queue'],
                "switch_target": True,
                "can_read_local_files": True,
                "background_tasks": True,
                "checklist": 'TodoWrite',
                "send_modes": ["send", "steer"],
                "statuses": ["running", "waiting", "idle", "unknown"],
            },
            params={"state_timeout_s": 20, "new_timeout_s": 70, "refresh_ms": 5000},
            ui={"card_layout": "claude.v1", "waiting_text": "等待你处理"},
            sources={"catalog": "json-index", "transcript": "jsonl", "control": "hook+ui-automation", "live": "file-poll"},
        )

    def _children(self, item):
        path = self.transcript_path(item)
        if path is None:
            # A headless session can create workflow records before its parent log is flushed.
            import re
            cli = str(item.get("cli") or "")
            cwd = item.get("origin") or item.get("cwd")
            if not cwd or not re.fullmatch(r"[a-zA-Z0-9_-]+", cli):
                return []
            path = chats.CLAUDE_PROJECTS / re.sub(r"[^A-Za-z0-9]", "-", cwd) / (cli + ".jsonl")
        directory = path.with_suffix("") / "subagents"
        if not directory.is_dir():
            return []
        try:
            signature = _child_stamps(directory)
            if not signature:
                return []
            controller = getattr(getattr(self, "_server", None), "claude", None)
            owner_alive = controller.delivery_plan(item["id"], item)["running"] if controller else None
            files = _child_files(directory, directory.stat().st_mtime_ns, signature, owner_alive)
        except OSError:
            return []
        kids = []
        for file, mtime, title, state in files:
            child_id = (file.relative_to(directory).parent / file.stem[6:]).as_posix()
            kids.append(dict(app=self.id, id=item["id"] + _CHILD_MARK + child_id,
                             parent=item["id"], title=title, kind="subagent", readable=True,
                             cwd=item.get("cwd", ""), folder=item.get("folder", ""),
                             updated=mtime // 1000000, status=state.get("status") or chats._status(state, mtime / 1e9),
                             _child_file=file))
        return kids

    def capabilities_now(self, server, conv_id):
        if _CHILD_MARK in (conv_id or ""):
            return readonly_child()
        if self._owned_sdk(server, conv_id):
            return {"capabilities": {"backend_managed": True, "adopt_desktop": True,
                                     "settings": ["model", "effort", "fast", "mode"]}}
        if conv_id and _btw_kind(conv_id) == "desktop":
            return readonly_child(_BTW_READONLY_NOTE)
        return None

    def find(self, conv_id: str) -> dict:
        parent, marker, _ = conv_id.partition(_CHILD_MARK)
        rows = chats.claude_sessions(100000)
        item = next((s for s in rows if s["id"] == parent), None)
        if self._sdk is not None and self._sdk.owns(parent):
            managed = self._sdk.get_session(parent)
            if managed:
                desktop = self._desktop_match(rows, managed)
                item = self._adopted(desktop, managed) if desktop else self._sdk_row(managed)
        if marker and item:
            item = next((kid for kid in self._children(item) if kid["id"] == conv_id), None)
        if item is None:
            raise NotFound("找不到这个对话（可能已归档或删掉了）")
        return item

    def transcript_path(self, item: dict):
        if item.get("backend_managed") and self._sdk is not None:
            path = self._sdk.transcript_path(item)
            if path:
                return path
        return item.get("_child_file") or chats.claude_transcript(item)

    def parse_lines(self, lines, context=None, parsed=None):
        child = _CHILD_MARK in ((context or {}).get("thread_id") or "")
        return chats.parse_claude(lines, context, parsed, include_sidechain=child)

    def parse_for_item(self, item, lines):
        return chats.parse_claude(lines, include_sidechain=item.get("kind") == "subagent")

    def record_uuid(self, raw: bytes) -> str:
        return chats.record_uuid(raw)

    def step_of(self, name: str, argument: str = "") -> str:
        return CLAUDE_STEPS.get((name or "").rsplit(".", 1)[-1]) or ""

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
            content = (rec.get("message") or {}).get("content")
            blocks = content if isinstance(content, list) else []
            if rec.get("type") == "user" and not rec.get("isSidechain") and not rec.get("isMeta"):
                text = chats._join_text(content).strip()
                if text and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in blocks):
                    action = ""
            elif rec.get("type") == "assistant":
                for block in blocks:
                    if isinstance(block, dict) and block.get("type") == "tool_use":
                        step = self.step_of(str(block.get("name") or ""))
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
            if kind == "assistant" and not rec.get("isSidechain") and not rec.get("isMeta"):
                model = (rec.get("message") or {}).get("model")
                if model and model != "<synthetic>":
                    out.update(model=model, model_time=ts)
                    usage = (rec.get("message") or {}).get("usage") or {}
                    parts = [usage.get(k, 0) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")]
                    if all(isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 for v in parts) and any(parts):
                        out.update(used_tokens=sum(parts), usage_time=ts, context_state="partial", source="last_request")
            elif kind == "system" and rec.get("subtype") == "compact_boundary":
                after = (rec.get("compactMetadata") or {}).get("postTokens")
                if isinstance(after, int) and not isinstance(after, bool) and after >= 0:
                    out.update(used_tokens=after, usage_time=ts, context_state="partial", source="compact")
                else:
                    out.update(used_tokens=None, usage_time=ts, context_state="waiting")
        return claude_context.apply(out)  # 12-14: the share needs the model's window (claude_context.py)

    def runtime_complete(self, out: dict) -> bool:
        return bool(out.get("model"))

    def enrich_activity(self, record: dict, messages: list[dict], context: dict, ts: str):
        import activity_records
        blocks = (record.get("message") or {}).get("content")
        blocks = blocks if isinstance(blocks, list) else []
        pending = context.setdefault("activity_tools", {})
        for block in blocks:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_use":
                args = block.get("input") or {}
                name = block.get("name", "")
                if name.endswith("ccd_turn__wrap_up") and str(args.get("ask") or "").strip():
                    context.setdefault("activity_asks", set()).add(block.get("id"))
                if name in ("Edit", "Write", "Read", "Bash", "Grep", "Glob"):
                    m = next((m for m in messages if m["role"] == "tool" and not m.get("source_id") and m["text"].startswith(name + "：")), None)
                    if m is None:
                        continue
                    m["source_id"] = block.get("id")
                    m["tool_status"] = "running"
                    m["detail"] = str(args.get("command") or args.get("file_path") or args.get("pattern") or "")[:16000]
                    if name in ("Edit", "Write") and isinstance(args.get("file_path"), str):
                        m["current_file"] = args["file_path"]
                    m["activity_title"] = {
                        "Edit": "修改文件", "Write": "写入文件", "Read": "读取文件",
                        "Bash": "运行命令", "Grep": "搜索内容", "Glob": "查找文件",
                    }[name]
                    if name in ("Edit", "Write", "Read"):
                        m["activity_title"] += " · " + str(args.get("file_path") or "").replace("\\", "/").rsplit("/", 1)[-1]
                    m["_changes"] = []
                    if name == "Edit" and all(isinstance(args.get(k), str) for k in ("file_path", "old_string", "new_string")):
                        patch = "\n".join(difflib.unified_diff(
                            args["old_string"].splitlines(), args["new_string"].splitlines(),
                            fromfile=args["file_path"], tofile=args["file_path"], lineterm=""))
                        c = activity_records.change(args["file_path"], patch, scope="fragment")
                        if c:
                            m["_changes"].append(c)
                    if name == "Write":
                        m["change_notice"] = "该记录没有保存修改前内容"
                    pending[block.get("id")] = m
            elif block.get("type") == "tool_result":
                m = pending.get(block.get("tool_use_id"))
                if m:
                    m["tool_status"] = "failed" if block.get("is_error") else "completed"
                    if block.get("is_error"):
                        m["_changes"] = []
                    m["result"], m["images"] = tool_images.claude_result(block.get("content"))
                    from urllib.parse import urlencode
                    for image in m["images"]:
                        query = urlencode({"id": context.get("thread_id", ""), "image": image["id"]})
                        image["url"] = "/api/agents/claude/tool-image?" + query
                        image["thumbnail"] = image["url"] + "&thumb=1"
        kind = record.get("type")
        text = ""
        if isinstance(blocks, list):
            text = "\n".join(str(b.get("text") or "") for b in blocks
                             if isinstance(b, dict) and b.get("type") == "text").strip()
        if isinstance((record.get("message") or {}).get("content"), str):
            text = str(record["message"]["content"]).strip()
        current = context.get("activity_turn")
        clocks = context.setdefault("activity_turns", {})
        if chats._teleply_hook_stop(record):
            if current in clocks:
                clocks[current].update(status="stopped", ended_at=activity_records.milliseconds(ts))
            return context.get("activity_turn")
        if kind == "user" and not record.get("isSidechain") and not record.get("isMeta"):
            tool_results = [b for b in blocks if isinstance(b, dict) and b.get("type") == "tool_result"]
            asks = context.setdefault("activity_asks", set())
            if any(b.get("tool_use_id") in asks for b in tool_results):
                if current in clocks:
                    clocks[current].update(status="completed", ended_at=activity_records.milliseconds(ts))
            elif text.startswith("[Request interrupted"):
                if current in clocks:
                    clocks[current].update(status="stopped", ended_at=activity_records.milliseconds(ts))
            elif text and not record.get("isCompactSummary"):
                context["activity_turn"] = "user:" + str(record.get("uuid") or ts)
                clocks[context["activity_turn"]] = {"status": "running", "started_at": activity_records.milliseconds(ts), "pauses": []}
        elif kind == "assistant" and current in clocks:
            message = record.get("message") or {}
            if record.get("isApiErrorMessage"):
                clocks[current].update(status="failed", ended_at=activity_records.milliseconds(ts))
            elif message.get("stop_reason") not in (None, "tool_use"):
                clocks[current].update(status="completed", ended_at=activity_records.milliseconds(ts))
        return context.get("activity_turn")

    def catalog_entries(self, limit: int) -> list[dict]:
        all_sessions = chats.claude_sessions(100000)
        if self._sdk is not None:
            desktop = {r["cli"]: r for r in all_sessions if r.get("cli") and r["id"].startswith("local_")}
            merged = {r["id"]: r for r in all_sessions}
            for row in self._sdk.catalog_entries(max(limit, 100000)):
                match = desktop.get(row.get("cli") or row["id"].removeprefix("sdk_"))
                if match:
                    merged[match["id"]] = self._adopted(match, row)
                else:
                    merged[row["id"]] = self._sdk_row(row)
            all_sessions = list(merged.values())
        all_ids = {item["id"] for item in all_sessions}
        parents: dict[str, str] = {}
        kinds: dict[str, str] = {}
        for item in all_sessions:
            parent, kind = _claude_lineage(item)
            if parent:
                parents[item["id"]] = parent
                kinds[item["id"]] = kind
        roots = []
        grouped: dict[str, list[dict]] = {}
        for item in all_sessions:
            tid = item["id"]
            root = _resolve_root(tid, all_ids, parents)
            if root is None:
                roots.append(item)
            else:
                st = chats.summary_for(self, item)["status"]
                kid = dict(
                    app=self.id,
                    id=tid,
                    title=chats.one_line(item.get("title") or "（无标题）", 120),
                    cwd=item.get("cwd") or "",
                    folder=item.get("folder") or "",
                    updated=item.get("updated") or 0,
                    kind=kinds.get(tid, "side_session"),
                    parent=root,
                    readable=True,
                    status=st,
                )
                grouped.setdefault(root, []).append(kid)
                for sub in self._children(item):
                    grouped.setdefault(root, []).append(dict(sub, parent=root))
        items = []
        for item in roots:
            kids = [child_row(k) for k in grouped.get(item["id"], [])] + [child_row(k) for k in self._children(item)]
            items.append(attach_children(dict(item), kids))
        return sorted(items, key=lambda item: (-item["updated"], item["id"]))[:limit]

    def children(self, tid, offset=0, limit=50):
        for row in self.catalog_entries(100000):
            if row["id"] == tid:
                return paginate_children(row.get("children", []), offset, limit)
        item = self.find(tid)
        kids = self._children(item) if item.get("kind") != "subagent" else []
        kids.sort(key=lambda kid: (-kid["updated"], kid["id"]))
        return paginate_children(kids, offset, limit)

    def _overlay_sdk_status(self, tid: str, info: dict) -> dict:
        sdk = self._sdk
        if sdk is not None and isinstance(tid, str) and sdk.owns(tid) is True:
            try:
                st = sdk.state(tid)
            except Exception:
                st = None
            if isinstance(st, dict):
                if st.get("prompt"):
                    return {**info, "status": "waiting"}
                if st.get("running"):
                    return {**info, "status": "running"}
        return info

    def catalog_waiting(self, item: dict) -> bool:
        return self._overlay_sdk_status(item["id"], item).get("status") == "waiting"

    def summary(self, item: dict) -> dict:
        return self._overlay_sdk_status(item.get("id", ""), chats.summary_for(self, item))

    def read(self, conv_id: str, *, limit: int = 60, before: str = "",
             around: str = "", lite: bool = False) -> dict:
        return self._overlay_sdk_status(conv_id, chats.conversation_for(self, conv_id, limit))

    def project_group(self, item: dict):
        import chat_projects
        key, name = chat_projects.claude_group(item)
        return key, name, ""

    def new_folder(self, group: dict) -> str:
        import chat_projects
        if group["key"] == chat_projects.OTHER_KEY:
            return ""
        item = group["items"][0][0]
        return chat_projects._strip(item.get("origin") or item.get("cwd"))

    def absolute_links(self, text: str, cwd: str) -> str:
        from message_files import absolute_links
        return absolute_links(text, cwd)

    def presented_files(self, message: dict, item: dict) -> list[str] | None:
        paths = message.get("_presented_files")
        return list(paths) if paths else None

    def attach_presented(self, messages: list[dict]) -> None:
        """SendUserFile belongs under the first answer after it in the same turn (handoff §3.1). A line of thinking
        (phase commentary) is not that answer: the phones give it no file strip. Each call's files and caption also
        go along as one group, so the answer can show them above its words the way the desktop does (dev.57)."""
        for index, message in enumerate(messages):
            paths = message.get("_presented_files") if message.get("role") == "tool" else None
            if not paths:
                continue
            target = None
            for later in messages[index + 1:]:
                if later.get("role") == "user":
                    break
                if later.get("role") != "assistant" or later.get("phase") == "commentary":
                    continue
                before, after = message.get("activity_turn"), later.get("activity_turn")
                if before is None or after is None or before == after:
                    target = later
                    break
            if target is None:
                continue  # no answer yet: it stays on the tool row
            keep = target.setdefault("_presented_files", [])
            for path in paths:
                if path not in keep:
                    keep.append(path)
            target.setdefault("_presented_groups", []).append(
                {"files": list(paths), "caption": message.get("_presented_caption") or ""})
            message.pop("_presented_files", None)
            message.pop("_presented_caption", None)

    def mark_open_next(self, messages: list[dict]) -> None:
        chats.mark_open_next(messages)

    def detect(self) -> bool:
        import machines

        def package(prefix: str) -> bool:
            packages = machines.LOCALAPPDATA / "Packages"
            return packages.is_dir() and any(packages.glob(prefix + "_*"))

        return (package("Claude")
                or (machines.LOCALAPPDATA / "AnthropicClaude").is_dir()
                or (machines.APPDATA / "Claude").is_dir())

    # -- commands, references, usage, archives

    def commands(self, conv_id: str, *, references=None, deepseek=None) -> list:
        import re
        rows = [composer_commands.item(**v) for v in composer_commands.CLAUDE]
        if self._sdk is not None:
            try:
                try:
                    cwd = self.find(conv_id).get("cwd") if conv_id else None
                except NotFound:
                    cwd = None
                probe = self._sdk.probe_commands(cwd=cwd)
                if probe.get("available"):
                    by_name = {row["name"]: row for row in rows}
                    for command in probe.get("commands", []):
                        name = command["name"].lstrip("/")
                        hint = command.get("argument_hint") or ""
                        description = command.get("description") or ""
                        seed = next((row for row in rows if row["name"] == name), None)
                        by_name[name] = {**(seed or composer_commands.item(name, detail=description, input=hint)),
                                         "argument_hint": hint, "description": description}
                    rows = list(by_name.values())
            except Exception:
                pass
        taken = {v["name"] for v in rows}
        if references is not None:
            skills = (references.skills(self.id, conv_id) if hasattr(references, "skills")
                      else references.list_all(self.id, conv_id, "skill"))
            for skill in skills:
                name = skill["name"]
                if name in taken or not re.fullmatch(r"[A-Za-z][\w:.-]{0,63}", name):
                    continue
                taken.add(name)
                rows.append(composer_commands.item(
                    name, detail=composer_commands.one_line(skill.get("description")),
                    scope=skill.get("scope") or "",
                ))
        return rows

    def skill_roots(self, home, cwd: str, read_config, warnings: list, warn_fn) -> tuple[list, set]:
        from pathlib import Path
        roots = [
            (home / ".claude/skills", "个人技能", False),
            (home / ".claude/commands", "个人命令", True),
        ]
        installed = read_config(home / ".claude/plugins/installed_plugins.json").get("plugins", {})
        enabled = read_config(home / ".claude/settings.json").get("enabledPlugins", {})
        if not isinstance(installed, dict) or not isinstance(enabled, dict):
            raise ValueError("Invalid Claude plugin configuration")
        for key, entries in installed.items():
            if enabled.get(key) is not True:
                continue
            if not isinstance(entries, list):
                raise ValueError("Invalid installed plugin entries")
            for entry in entries:
                if not isinstance(entry, dict):
                    raise ValueError("Invalid installed plugin entry")
                if entry.get("scope") == "project" and str(entry.get("projectPath", "")).casefold() != str(cwd).casefold():
                    continue
                if entry.get("installPath"):
                    roots.append((Path(entry["installPath"]) / "skills", key.split("@")[0], False))
        current = Path(cwd) if cwd else None
        for parent in ([current, *current.parents] if current and current.is_absolute() else [])[:12]:
            if parent == home:
                break
            roots.insert(0, (parent / ".claude/skills", "项目技能 · " + parent.name, False))
            roots.insert(0, (parent / ".claude/commands", "项目技能 · " + parent.name, True))
        return roots, set()

    def read_usage(self, svc, live: bool = False) -> dict:
        # 12-14: Claude Code's own last reading first, claude.exe at most once in five minutes, then the window
        return claude_usage.read(svc, live)

    def archive_available(self, svc) -> bool:
        return svc.claude is not None

    def archive_conv(self, svc, conv_id: str) -> None:
        svc.claude.session_actions.change(conv_id, True)

    def unarchive_conv(self, svc, conv_id: str) -> None:
        svc.claude.session_actions.change(conv_id, False)

    def archived_list(self, svc) -> list[dict]:
        import claude_archive
        return claude_archive.archived()

    # -- notify hooks

    @staticmethod
    def _claude_text(content) -> str:
        if isinstance(content, str):
            return content
        return "\n".join(b.get("text", "") for b in content or [] if isinstance(b, dict) and b.get("type") == "text")

    def notify_turn_end(self, lines: list[bytes]) -> dict | None:
        end = None
        asks = {}
        seen = set()
        for raw in lines:
            try:
                rec = json.loads(raw)
            except ValueError:
                continue
            uuid = rec.get("uuid")
            if isinstance(uuid, str) and uuid:
                if uuid in seen:
                    continue
                seen.add(uuid)
            kind = rec.get("type")
            if chats._teleply_hook_stop(rec):
                ts = rec.get("timestamp") or ""
                end = {"state": "stopped", "key": rec.get("uuid") or ts, "time": ts, "text": ""}
                continue
            if kind not in ("user", "assistant") or rec.get("isSidechain") or rec.get("isMeta"):
                continue
            ts = rec.get("timestamp") or ""
            message = rec.get("message") or {}
            content = message.get("content") if isinstance(message.get("content"), list) else []
            if kind == "user":
                box = next(
                    (asks[b["tool_use_id"]] for b in content
                     if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in asks),
                    None,
                )
                if box:
                    end = {"state": "done", "key": box["tool_id"], "time": ts, "text": box["ask"], "asks": True}
                    continue
                stopped = self._claude_text(message.get("content")).lstrip().startswith("[Request interrupted")
                end = {"state": "stopped" if stopped else "running", "key": rec.get("uuid") or ts, "time": ts, "text": ""}
                continue
            for block in content:
                box = chats._claude_next(block) if isinstance(block, dict) and block.get("type") == "tool_use" else None
                if box and box["ask"]:
                    asks[block.get("id")] = box
            key = message.get("id") or rec.get("uuid") or ts
            if message.get("stop_reason") in (None, "tool_use"):
                end = {"state": "running", "key": key, "time": ts, "text": ""}
                continue
            text = self._claude_text(message.get("content")).strip()
            if end and end["key"] == key and end["state"] in ("done", "failed"):
                end["text"] = (end["text"] + "\n" + text).strip()
            else:
                end = {"state": "failed" if rec.get("isApiErrorMessage") else "done", "key": key, "time": ts, "text": text}
        return end

    def notify_step(self, name: str, argument: str = "") -> str | None:
        return CLAUDE_STEPS.get((name or "").strip())

    def notify_scan_record(self, scan: dict, rec: dict) -> None:
        uuid = rec.get("uuid")
        if isinstance(uuid, str) and uuid:
            seen = scan.setdefault("uuids", set())
            if uuid in seen:
                return
            seen.add(uuid)
        kind = rec.get("type")
        if chats._teleply_hook_stop(rec):
            ts = rec.get("timestamp") or ""
            if ts:
                scan["latest"] = ts
            scan.update(state="stopped", ended=ts, action="")
            return
        if kind not in ("user", "assistant") or rec.get("isSidechain") or rec.get("isMeta"):
            return
        ts = rec.get("timestamp") or ""
        if ts:
            scan["latest"] = ts
        message = rec.get("message") or {}
        content = message.get("content")
        blocks = content if isinstance(content, list) else []
        if kind == "user":
            tool_results = [b for b in blocks if isinstance(b, dict) and b.get("type") == "tool_result"]
            if tool_results:
                asked = any(b.get("tool_use_id") in scan["asks"] for b in tool_results)
                if asked and scan["state"] == "running":
                    scan.update(state="done", ended=ts, action="")
                return
            text = self._claude_text(content).strip()
            if not text or rec.get("isCompactSummary"):
                return
            if chats._COMMAND_OUTPUT.search(text) and not chats.clean_claude_user(text):
                if scan["state"] == "running":
                    scan.update(state="stopped", ended=ts, action="")
                return
            if text.startswith("[Request interrupted"):
                scan.update(state="stopped", ended=ts, action="")
                return
            scan.update(state="running", started=ts, ended="", key=rec.get("uuid") or ts, text="", action="")
            return
        key = message.get("id") or rec.get("uuid") or ts
        if key != scan.get("answer_id"):
            scan["answer_id"], scan["text"] = key, ""
        for block in blocks:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_use":
                box = chats._claude_next(block)
                if box and box.get("ask"):
                    scan["asks"].add(block.get("id"))
                step = self.notify_step(str(block.get("name") or ""))
                if step and scan["state"] == "running":
                    scan["action"] = step
            elif block.get("type") == "text" and (block.get("text") or "").strip():
                scan["text"] = (scan.get("text", "") + "\n" + block["text"].strip()).strip()
        if rec.get("isApiErrorMessage"):
            scan.update(state="failed", ended=ts, key=key, action="")
            return
        stop = message.get("stop_reason")
        if stop in (None, "tool_use"):
            if scan["state"] is None:
                scan["state"] = "running"
            return
        scan.update(state="done", ended=ts, key=key, action="")
        scan["last_kind"] = "assistant"

    def notify_conversations(self, limit: int) -> tuple[list[dict], list[dict]]:
        import notify
        rows = notify.chats.claude_sessions(limit)
        if self._sdk is not None:
            known_cli = {r.get("cli") for r in rows if r.get("cli")}
            extra = [self._sdk_row(r) for r in self._sdk.catalog_entries(limit)
                     if (r.get("cli") or r["id"].removeprefix("sdk_")) not in known_cli]
            if extra:
                rows = sorted([*rows, *extra], key=lambda x: -x["updated"])[:limit]
        return rows, []

    # -- new conversation hooks

    @staticmethod
    def _sdk_has_exe(sdk) -> bool:
        if sdk is None:
            return False
        finder = vars(sdk).get("_exe_finder") if hasattr(sdk, "__dict__") else None
        if callable(finder):
            return bool(finder())
        import claude_sdk
        return bool(claude_sdk.find_claude_exe())

    def _has_backend_runtime(self, svc) -> bool:
        sdk = vars(svc).get("claude_sdk") if hasattr(svc, "__dict__") else None
        if sdk is None:
            ctrl = vars(svc).get("claude") if hasattr(svc, "__dict__") else None
            sdk = vars(ctrl).get("sdk") if hasattr(ctrl, "__dict__") else None
        return self._sdk_has_exe(sdk)

    def new_options(self, svc) -> dict:
        import claude_headless
        from claude_control import new_permissions
        ctrl = vars(svc).get("claude") if hasattr(svc, "__dict__") else getattr(svc, "claude", None)
        if ctrl:
            options = ctrl.new_options()
            models = [{**m, "efforts": [{"id": e, "label": e} if isinstance(e, str) else e
                                         for e in m.get("efforts", [])]} for m in options.get("models", [])]
            res = {**options, "models": models}
        else:
            res = {
                "models": [], "note": "Claude 的模型列表暂时读不到", "permissions": new_permissions([])
            }
        headless_fallback = False
        if not res.get("models") and claude_headless.can_run_headless():
            res = {**res, "models": claude_headless.default_new_models(), "note": ""}
            headless_fallback = True
        backend = self._has_backend_runtime(svc) or headless_fallback
        if backend or "permissions" in res:
            res["permissions"] = _merge_new_permissions(res.get("permissions"), include_standard=backend)
        # The SDK labels its default alias "Default (recommended)" and provides its resolved model ID.
        default = next((m for m in res["models"] if m["id"] == "default"), {})
        resolved = default.get("model_id")
        model = next((m for m in res["models"] if m["id"] != "default" and resolved
                      and resolved in (m["id"], m.get("model_id"))), None)
        return self._with_default_model(res, model["id"] if model else None)

    def validate_new_permission(self, permission: str, confirmed: bool) -> None:
        norm = _normalize_new_permission(permission)
        if norm is None:
            raise chats.InputNotSubmitted("Claude 权限选项已变化，请重新选择")
        if norm == "auto" and confirmed is not True:
            raise chats.InputNotSubmitted("Claude Auto 模式需要先确认")

    def _match_offered_permission(self, svc, norm: str) -> str | None:
        perms = self.new_options(svc).get("permissions")
        options = perms.get("options") if isinstance(perms, dict) and isinstance(perms.get("options"), list) else []
        offered: list[str] = []
        for option in options:
            if isinstance(option, dict):
                val = _normalize_new_permission(option.get("value"))
                if val and val not in offered:
                    offered.append(val)
        if norm in offered:
            return norm
        if norm == "manual" and "ask" in offered:
            return "ask"
        if norm == "ask" and "manual" in offered:
            return "manual"
        return None

    def prepare_new_submission(self, svc, rid: str, data: dict, body: dict) -> None:
        import new_conversations
        raw_settings = body.get("settings") if isinstance(body.get("settings"), dict) else {}
        fast = body.get("fast", raw_settings.get("fast"))
        if fast is not None:
            data["fast"] = bool(fast)
        if body.get("use_desktop") is True:
            data["use_desktop"] = True
        if body.get("permission") not in (None, ""):
            raw_perm = body.get("permission")
            confirmed = body.get("permission_confirmed") is True
            self.validate_new_permission(raw_perm, confirmed)
            norm = _normalize_new_permission(raw_perm)
            matched = self._match_offered_permission(svc, norm)
            if not matched:
                raise chats.InputNotSubmitted("Claude 权限选项已变化，请重新选择")
            data.update(permission=matched, permission_confirmed=confirmed)
        elif raw_settings.get("permission") not in (None, ""):
            s_perm = raw_settings.get("permission")
            norm = _normalize_new_permission(s_perm)
            if norm is None:
                raise chats.InputNotSubmitted("Claude 权限选项无效，请重新选择")
            if norm == "auto" and body.get("permission_confirmed") is not True:
                raise chats.InputNotSubmitted("Claude Auto 模式需要先确认")
            ctrl = vars(svc).get("claude") if hasattr(svc, "__dict__") else getattr(svc, "claude", None)
            matched = self._match_offered_permission(svc, norm) if ctrl is not None else ("manual" if norm == "ask" else norm)
            if not matched:
                raise chats.InputNotSubmitted("Claude 权限选项已变化，请重新选择")
            data["permission"] = matched
            if "permission_confirmed" in body:
                data["permission_confirmed"] = body.get("permission_confirmed") is True
        data["known_ids"] = [v["id"] for v in new_conversations.chats.claude_sessions(1000000, pending=True)]

    def run_new(self, svc, rid: str, data: dict, trace) -> None:
        from pathlib import Path
        import claude_headless
        import new_conversations
        silent = data.get("silent") is True or (data.get("submitted") or {}).get("silent") is True
        raw_perm = data.get("permission")
        if raw_perm not in (None, ""):
            norm_perm = _normalize_new_permission(raw_perm)
            if norm_perm is None:
                raise chats.InputNotSubmitted("Claude 权限选项无效，请重新选择")
            if norm_perm == "auto" and data.get("permission_confirmed") is not True:
                # Legacy saved jobs may combine an Auto selection with /plan.
                if composer_commands.plan_words(data.get("compiled") or "") is None:
                    raise chats.InputNotSubmitted("Claude Auto 模式需要先确认")
                norm_perm = "plan"
            data["permission"] = norm_perm

        def dispatched():
            svc._save(rid, "dispatching", data, {"message": "已提交，正在核对新对话…"})

        sdk = vars(svc).get("claude_sdk") if hasattr(svc, "__dict__") else None
        if not silent and sdk is not None and not data.get("use_desktop"):
            if self._sdk_has_exe(sdk):
                images = [svc.bridge.attachment(v, "new:" + rid) for v in data.get("attachments", ())]
                return self._create_backend(sdk, svc, rid, data, trace, images, dispatched)
        locked = not silent and claude_headless.desktop_locked()
        if (silent or locked) and claude_headless.can_run_headless():
            claude_headless.run_new_headless(svc, rid, data, trace)
            return
        new_conversations.chats.require_send_desktop()
        images = [svc.bridge.attachment(v, "new:" + rid) for v in data["attachments"]]
        name = Path(data["folder"]).name.casefold()
        unique = bool(data["folder"]) and sum(Path(v["path"]).name.casefold() == name for v in svc.folders()) == 1
        chosen = data.get("settings") or {}
        permission = data.get("permission")
        def prepare_page(hwnd):
            if svc.claude is None:
                raise chats.InputNotSubmitted("Claude 新建页无法核对设置，首条消息未发送")
            if permission:
                svc.claude.apply_new(hwnd, chosen.get("model"), chosen.get("effort"), permission)
            else:
                svc.claude.apply_new(hwnd, chosen["model"], chosen.get("effort"))
        prepare = prepare_page if chosen or permission else None
        trace.phase("desktop_queue", "等待桌面操作")
        extra = (prepare,) if prepare else ()
        svc.desktop.run(
            svc.desktop.new_claude, data["folder"], data["compiled"], images,
            dispatched, unique, trace.phase, *extra, timeout=70 if prepare else 50,
        )
        trace.phase("claude_record", "等待首条消息记录")
        deadline = new_conversations.time.monotonic() + 35
        item = None
        while new_conversations.time.monotonic() < deadline:
            item = svc._find_claude(data)
            if item:
                break
            new_conversations.time.sleep(0.5)
        if not item:
            raise new_conversations.chats.ChatError("尚未在 Claude 记录中确认新对话，请核对电脑；不会重复发送")
        trace.phase("receipt", "保存送达回执")
        data.update(id=item["id"], title=item["title"])
        svc._bind(rid, data)
        svc._record_claude(rid, data)

    def _create_backend(self, sdk, svc, rid, data, trace, images, dispatched):
        import claude_sdk
        chosen = data.get("settings") or {}
        trace.phase("claude_backend", "通过 Claude 后端新建对话")
        words = composer_commands.plan_words(data["compiled"])
        permission = data.get("permission")
        if words is not None:
            if not words:
                raise chats.InputNotSubmitted(composer_commands.CLAUDE_PLAN_NEEDS_WORDS)
            data["compiled"] = words
            permission = "plan"
        try:
            item = sdk.create_session(data["folder"], data["compiled"], model=chosen.get("model"),
                                      effort=chosen.get("effort"), fast=data.get("fast"),
                                      permission=permission, images=images,
                                      attachments=data["attachments"], on_dispatched=dispatched)
        except claude_sdk.SdkError as exc:
            if exc.not_submitted:
                raise chats.InputNotSubmitted(str(exc)) from exc
            raise
        trace.phase("claude_record", "核对后端会话")
        data.update(id=item["id"], title=item.get("title", ""), cli=item.get("cli"))
        svc._save(rid, "dispatching", data, {"message": "正在保存首条消息回执"})
        trace.phase("receipt", "保存送达回执")
        svc._bind(rid, data)
        svc._record_claude(rid, data)
        history = vars(svc).get("history") if hasattr(svc, "__dict__") else None
        if history is not None:
            if hasattr(history, "invalidate"):
                history.invalidate()
            if hasattr(history, "touch"):
                history.touch(self.id, item["id"])

    def reconcile_new_status(self, svc, rid: str, state: str, data: dict, result: dict) -> tuple[str, dict]:
        if state in ("dispatching", "unconfirmed"):
            sdk = getattr(svc, "claude_sdk", None)
            tid = data.get("id") or ("sdk_" + data["cli"] if data.get("cli") else "")
            if tid.startswith("sdk_"):
                item = sdk.get_session(tid) if sdk is not None else None
                if not item and data.get("cli"):
                    item = self._desktop_match(chats.claude_sessions(100000), data)
            else:
                item = svc._find_claude(data)
                if not item and data.get("cli_id") and data.get("folder"):
                    import claude_headless
                    tpath = claude_headless.transcript_path_for(data["folder"], data["cli_id"])
                    if tpath.is_file() and svc._holds(tpath, data.get("compiled") or ""):
                        item = {"id": data.get("id") or f"local_{data['cli_id']}", "title": data.get("title") or "新对话"}
            if item:
                data.update(id=item["id"], title=item.get("title", ""))
                state, result = "accepted", {"message": "首条消息已送达"}
                svc._bind(rid, data)
                svc._record_claude(rid, data)
                svc._save(rid, state, data, result)
        return state, result

    # -- desktop, lifecycle & delivery hooks

    def is_our_delivery(self, rec: dict, want: str) -> bool:
        teleply = chats._teleply_hook_text(rec)
        if teleply:
            cleaned, _ = chats._extract_codex_images(teleply)
            return want in chats.norm(cleaned)
        steered = chats._claude_steer_message(rec)
        if steered:
            return want in chats.norm(steered["text"])
        if rec.get("type") == "queue-operation" and rec.get("operation") == "enqueue":
            return want in chats.norm(chats._join_text(rec.get("content")))
        if rec.get("type") == "user":
            return want in chats.norm(chats._join_text((rec.get("message") or {}).get("content")))
        return False

    def desktop_send(self, desktop, item: dict, text: str, images=None, replace=None) -> None:
        desktop._send_claude(item, text, images, replace)

    def desktop_check(self, item: dict, offset: int, text: str) -> dict:
        match = claude_headless.delivery_match(chats.conv_path(item), int(offset), text)
        stage = match["stage"]
        if match.get("uuid"):
            return {"delivered": stage == "received", "queued": stage == "queued", "stage": stage,
                    "evidence": {"source": "conversation_record", "message_id": match["uuid"]}}
        return {"delivered": stage == "received", "queued": stage == "queued", "stage": stage}

    @staticmethod
    def steer_receipt(result: dict) -> dict:
        """11-24: a steer says where its words can be looked for, as a queued message does.

        The phone keeps looking in the record (chat/check) only for a send the computer said it pressed, with the
        offset and words noted then. A steer's answer carried the offset and the words but not that, so a 补充 sent
        while Claude ran stayed 送达状态待确认 for good, and 核对 had nothing to ask."""
        if isinstance(result, dict) and "offset" in result:
            result.setdefault("pressed", True)
            result.setdefault("running", True)
        return result

    def desktop_open(self, desktop, item: dict) -> None:
        import claude_headless
        if claude_headless.open_in_desktop(item):
            return
        desktop._claude_open(item, [item["title"], self.conversation_title(item)])

    def conversation_title(self, item: dict) -> str:
        import json
        import chats
        path = chats.conv_path(item)
        if path is None:
            return ""
        lines, _ = chats.read_tail(path, 256 << 10)
        for raw in reversed(lines):
            if b"custom-title" in raw[:80]:
                try:
                    return json.loads(raw).get("customTitle") or ""
                except ValueError:
                    continue
        return ""

    @staticmethod
    def _hook_bridge(handler):
        """The hook bridge when Teleply's Claude hooks are enabled for this server (not when the user turned them off)."""
        import claude_hooks
        controller = getattr(handler.server, "claude", None)
        hooks = getattr(controller, "hooks", None) if controller is not None else None
        return hooks if isinstance(hooks, claude_hooks.Bridge) else None

    def _hook_running(self, handler, item: dict | None) -> bool:
        """Hooks are active on this conversation and the turn is still running. The controller also looks at the
        record, so a Stop hook that was missed (remote down, manual PC stop) does not keep messages waiting forever."""
        hooks = self._hook_bridge(handler)
        if hooks is None or item is None:
            return False
        status = getattr(getattr(handler.server, "claude", None), "_hook_status", None)
        if callable(status):
            try:
                hs = status(item)
            except Exception:
                hs = None
            if hs is not None:
                return bool(hs.get("running"))
        return bool(hooks.is_running(item["id"]))

    def _queue_images(self, handler, tid: str, images: list) -> list[str]:
        """Store queued/steered pictures under claude-images for Claude's Read tool; returns their [附图] lines."""
        import claude_hooks
        hooks = self._hook_bridge(handler)
        lines = []
        for image in images:
            path = claude_hooks.store_claude_image(hooks.images_root, tid, image)
            lines.append(claude_hooks.image_line(path))
        return lines

    def _hook_queue_send(self, handler, item: dict, tid: str, text: str, images: list, body: dict, *, planned=False):
        """A phone message sent while Claude runs, with hooks active: Teleply keeps it and the Stop hook hands it over.
        Returns the send result, or None for the old desktop path (idle, hooks inactive, or a slash command)."""
        import time
        hooks = self._hook_bridge(handler)
        if hooks is None or not text or text.lstrip().startswith("/") or not self._hook_running(handler, item):
            return None
        if not planned and body.get("desktop_intent") == "queue":
            current = handler.server.claude._hook_status(item)
            if (not current or not current.get("running") or not body.get("expected_turn")
                    or current.get("anchor") != body["expected_turn"]):
                raise chats.InputNotSubmitted("当前轮次已变化，消息未排队")
        base = text
        offset = chats.file_size(chats.conv_path(item))
        request_id = str(body.get("request_id", ""))
        recorded = False
        if images or codex_control.recordable(request_id):
            # 11-26: every Claude send keeps a delivery record, words or pictures. The phone's 核对 reads it (so a
            # message that did arrive is never reported as 没收到), and a resend of the same number gets this result
            # back instead of reaching Claude twice. A picture send always began its record, before its pictures.
            previous = handler.server.codex._begin(request_id, tid, body)
            if previous:
                return previous
            recorded = True
        try:
            if images:
                try:
                    lines = self._queue_images(handler, tid, images)
                except (OSError, KeyError, ValueError) as exc:
                    raise chats.InputNotSubmitted("图片已移除或不存在，尚未发送") from exc
                text = f"{base}\n\n" + "\n".join(lines) if base else "\n".join(lines)
            _, duplicate = hooks.enqueue_message(tid, text, base, request_id)
        except chats.SendNotSubmitted as exc:
            if recorded:
                codex_control.reject_delivery(handler.server.codex, request_id, exc)  # recorded, then refused, no submit
            raise
        except ValueError as exc:  # the queue already has this number for another message: nothing was handed over
            if recorded:
                codex_control.reject_delivery(handler.server.codex, request_id, exc)
            raise chats.ChatError("请求编号已用于其他消息") from exc
        if duplicate:  # a retry of something already handed over: let the receipt look at the recent record too
            offset = max(0, offset - (1 << 20))
        result = {"ok": True, "pressed": True, "offset": offset, "running": True,
                  "check_text": base, "text": "已交给遥应，等这一轮结束", "queued": True,
                  "accepted_at": int(time.time() * 1000)}
        for image in images:
            image["used"] = True
            handler.server.codex._write_meta(image)
        if recorded:
            handler.server.codex._finish(request_id, result)
        return result

    def on_server_start(self, cfg: dict, apps: list[str], log) -> None:
        hook_settings(cfg, self.id in apps, log)

    def uninstall(self, log) -> bool:
        # False from remove() means "nothing of ours was there", not a failure: the old switch exited 0 too.
        claude_hooks.remove(log)
        return True

    def on_server_init(self, server) -> None:
        import threading

        import claude_hooks
        log = getattr(getattr(server, "log", None), "write", lambda _t: None)
        claude_headless.set_log(log)
        self._server = server
        claude_headless.drop_stale_next_turns(server)
        tool_images.prune()
        bridge = claude_hooks.Bridge(
            log,
            notify=server.notifier.asking,
            changed=lambda tid: server.claude.cache.pop(tid, None),
        )
        # The old attribute names stay (tests and the rest of the service read them); the module sets them now.
        server.claude_hooks = bridge
        controller = getattr(server, "claude", None)
        if controller is not None:
            controller.hooks = None if (getattr(server, "cfg", {}) or {}).get("claude_hooks") is False else bridge
        # 11-26: 插话 (send_steer) keeps a delivery record too, so 核对 can answer for it as for any other send.
        if controller is not None:
            controller.deliveries = getattr(server, "codex", None)
        try:
            import claude_sdk
        except ImportError:
            self.set_service(server, bridge)
        else:
            global _ACTIVE_SDK
            from claude_control import Controller
            sdk = claude_sdk.SdkManager(data_dir=claude_sdk.default_data_dir(),
                                        log=getattr(getattr(server, "log", None), "write", None))
            _ACTIVE_SDK = sdk
            self._sdk = sdk
            self.set_service(server, {"sdk": sdk})
            if isinstance(controller, Controller):
                controller.sdk = sdk
            for service in (getattr(server, "usage", None), getattr(server, "new_chats", None)):
                if service is not None:
                    service.claude_sdk = sdk
        # Warm-up comes after the bridge exists and is reachable through server.claude_hooks.
        if hasattr(bridge, "refresh_sessions"):
            addr = getattr(server, "server_address", None)
            if isinstance(addr, tuple) and len(addr) >= 2 and addr[1]:
                bridge.server_port = int(addr[1])
            threading.Thread(target=bridge.refresh_sessions, name="claude-hook-warm", daemon=True).start()

    def on_server_close(self, server):
        global _ACTIVE_SDK
        if getattr(self, "_server", None) is server:
            self._server = None
        sdk = self._sdk_from_server(server)
        if sdk is not None:
            try:
                sdk.close()
            finally:
                self.set_service(server, {})
                if sdk is self._own_sdk:
                    self._own_sdk = None
                if sdk is _ACTIVE_SDK:
                    _ACTIVE_SDK = None

    def handle_hook(self, handler, path: str) -> None:
        """A hook request from Claude Code on this computer (claude_hooks.py). Let in by the hook key in the address
        (remote_config.json "claude_hook_key"), never through Tailscale; held open until the phone answers. Anything
        else than a decision is an empty 200, which Claude Code reads as no decision."""
        key = str(handler.cfg.get("claude_hook_key") or "")
        if not key or not secrets.compare_digest(path[len(claude_hooks.PATH):], key) or handler.headers.get("Tailscale-User-Login"):
            handler.close_connection = True
            handler._json({"error": "口令不对"}, 403)
            return
        body = handler._body()
        sdk = self._sdk_from_server(handler) or self._sdk
        cli_id = str(body.get("session_id") or "") if not body.get("_bad") else ""
        if sdk is not None and cli_id:
            live = getattr(sdk, "has_live_cli", lambda _c: False)(cli_id) is True
            owned = live or (
                getattr(sdk, "owns_cli", lambda _c: False)(cli_id) is True
                and self._desktop_match(chats.claude_sessions(100000), {"id": "sdk_" + cli_id, "cli": cli_id}) is None
            )
            if owned:
                handler._send(200, b"", "application/json")
                return
        reply = None
        if not body.get("_bad"):
            try:
                peer = handler.client_address[1] if isinstance(getattr(handler, "client_address", None), tuple) and len(handler.client_address) >= 2 else 0
                port = handler.server.server_address[1] if isinstance(getattr(handler.server, "server_address", None), tuple) and len(handler.server.server_address) >= 2 else 0
                reply = claude_hooks.dispatch(handler.server.claude_hooks, body, handler._hung_up, peer, port)  # type: ignore[attr-defined]
            except Exception:
                handler.log.write(traceback.format_exc())
        handler._send(200, json.dumps(reply, ensure_ascii=False).encode("utf-8") if reply else b"", "application/json")

    def _with_server_ms(self, handler, started: float, result):
        """11-27 S3: protocol-2 answers say how long this computer spent; old phones see no change."""
        import remote
        ms = remote.server_ms_for(handler, started)
        if ms is None or not isinstance(result, dict):
            return result
        return {**result, "server_ms": ms}

    def chat_send_with_references(self, handler, body: dict, plan=None) -> dict:
        import time
        started = time.monotonic()
        tid = str(body.get("id", ""))
        text = str(body.get("text", ""))
        images = []
        if body.get("attachments"):
            ids = body["attachments"]
            if (not isinstance(ids, list) or len(ids) > 5
                    or any(not isinstance(v, str) for v in ids) or len(set(ids)) != len(ids)):
                raise chats.InputNotSubmitted("图片请求无效，尚未发送")
            images = [handler.server.codex.attachment(v, tid) for v in ids]
            if any(v.get("app", "codex") != "claude" for v in images) or sum(v["original_size"] for v in images) > 50 << 20:
                raise chats.InputNotSubmitted("图片不属于此 Claude 会话或超过大小限制，尚未发送")
            if not text.strip():
                text = "请查看这些图片。"
        if body.get("references"):
            text, _ = handler.server.references.compose(self.id, tid, text, body["references"])
        sdk_tid = tid
        sdk = self._owned_sdk(handler, tid)
        hooks = None if sdk is not None else self._hook_bridge(handler)
        if plan is not None:
            from agents.base import send_details, choose_send
            from claude_control import TurnEnded
            route = plan["route"]
            rid = body.get("request_id", "")
            ledger = handler.server.codex
            details = choose_send(body, plan["running"], plan["turn"])
            item = plan["item"]
            if route == "headless":
                details = send_details(body, "queued", "backend_session")
                return claude_headless.queue_delivery(handler.server, item, tid, text, images, body, details)
            if route == "hook" and details["delivered_as"] == "steer":
                display = text
                if images:
                    text += "\n\n" + "\n".join(self._queue_images(handler, tid, images))
                try:
                    result = handler.server.claude.send_steer(tid, text, plan["turn"], rid, display=display,
                                                              silent=True, body=body)
                except TurnEnded:
                    details = send_details(body, "send", "turn_ended")
                    text = display
                else:
                    if result.get("reason_code") == "turn_changed":
                        details = send_details(body, "steer", "turn_changed")
                    result = {**self.steer_receipt(result), **details, "check_text": display}
                    for image in images:
                        image["used"] = True
                        ledger._write_meta(image)
                    if codex_control.recordable(rid):
                        ledger._finish(rid, result)
                    return self._with_server_ms(handler, started, result)
            elif route == "hook":
                queued = self._hook_queue_send(handler, item, tid, text, images, body, planned=True)
                if queued is not None:
                    result = {**queued, **details, "delivery_state": "queued"}
                    if codex_control.recordable(rid):
                        ledger._finish(rid, result)
                    return self._with_server_ms(handler, started, result)
                details = send_details(body, "send", "after_turn_idle")
            elif route == "sdk":
                if sdk is None:
                    sdk = self._sdk_from_server(handler)
                    managed = sdk.get_session(item["cli"]) if sdk else None
                    if not managed:
                        raise chats.InputNotSubmitted("后台 Claude 会话暂时无法定位，请重新打开对话")
                    sdk_tid = managed["id"]
                if plan["running"]:
                    details = send_details(body, "queued", "backend_session")
        requested = body.get("desktop_intent") if plan is None else None
        if requested and requested not in ("send", "queue"):
            raise chats.InputNotSubmitted("此请求需要使用独立的插话入口")
        if plan is None and hooks is not None and text and not text.lstrip().startswith("/") and hooks.is_active(tid):
            item = chats.find(self.id, tid)
            if self._hook_running(handler, item):
                if requested == "send":
                    raise chats.InputNotSubmitted("Claude 已开始新一轮，消息未发送")
                queued = self._hook_queue_send(handler, item, tid, text, images, body)
                if queued is not None:
                    return self._with_server_ms(handler, started, queued)
        if requested == "queue":
            # A queue request must never fall through to an immediate idle send.
            raise chats.InputNotSubmitted("当前轮次已结束或不支持排队")
        if sdk is None:
            silent = body.get("silent") is True
            btw = _btw_kind(tid)
            if btw == "desktop" and not silent:
                raise _refuse(tid, "btw_readonly", _BTW_READONLY_NOTE)
            try:
                target_item = chats.find(self.id, tid)
            except chats.ChatError:
                if silent:
                    raise
                target_item = None
            headless_born = target_item is not None and target_item.get("headless") is True
            no_draft = not isinstance(body.get("replace_draft"), str)
            # locked: a phone's send while nobody can use the Claude window. Only then do phones use the windowless route;
            # with the desktop usable they keep the window route.
            locked = (not silent and not headless_born and target_item is not None and no_draft
                      and claude_headless.desktop_locked())
            busy_cli = str((target_item or {}).get("cli") or "")
            if (headless_born and busy_cli and codex_control.recordable(str(body.get("request_id", "")))
                    and claude_headless.is_busy_headless(busy_cli)):
                from agents.base import send_details
                queued = claude_headless.queue_delivery(handler.server, target_item, tid, text, images, body,
                                                        send_details(body, "queued", "backend_session"))
                return self._with_server_ms(handler, started, queued)
            if headless_born or locked or (silent and target_item is not None and no_draft):
                headless_res = claude_headless.send_existing_headless(
                    handler, target_item, tid, text, images, body, allow_window_fallback=not btw, locked=locked
                )
                if headless_res is not None:
                    if plan is not None:
                        headless_res.update(details)
                        if codex_control.recordable(rid):
                            ledger._finish(rid, headless_res)
                    return self._with_server_ms(handler, started, headless_res)
            if btw:
                # The Claude window has no tab for a side chat, so nothing below (the window route) may run for it.
                raise _refuse(tid, "btw_window", _BTW_READONLY_NOTE)
            if target_item is not None and claude_headless.is_busy_headless(str(target_item.get("cli") or "")):
                # Teleply's own windowless turn is still writing this conversation: the window must not start a second
                # writer. (No login check here: this only reads Teleply's own list of running turns.)
                raise _refuse(tid, "busy_window", "Claude 还在处理上一条消息，这条没发出去。等它答完再发。")
        # 11-26: every Claude send keeps a delivery record, words or pictures. The phone's 核对 reads it (so a message
        # that did arrive is never reported as 没收到), and a resend of the same number gets the first result back
        # instead of reaching Claude twice. A picture send always began its record, as before; a word-only send does
        # when the phone gave it a number the record can take (an old client's send without one still goes).
        request_id = str(body.get("request_id", ""))
        recorded = False
        if images or codex_control.recordable(request_id):
            previous = handler.server.codex._begin(request_id, tid, body)
            if previous:
                return self._with_server_ms(handler, started, previous)
            recorded = True
        if images and sdk is None:
            for image in images:
                image["used"] = True
                handler.server.codex._write_meta(image)
        replace = {"replace": body["replace_draft"][:chats.DRAFT_SHOWN]} if isinstance(body.get("replace_draft"), str) else {}
        try:
            if sdk is not None:
                result = sdk.send_message(sdk_tid, text, images=images, attachments=body.get("attachments"),
                                          intent=None if plan else body.get("intent"), expected_turn=None if plan else body.get("expected_turn") or body.get("turn_id"))
            elif images:
                result = handler.desktop.send(self.id, tid, text, images, **replace)
            else:
                result = handler.desktop.send(self.id, tid, text, **replace)
        except chats.SendNotSubmitted as exc:  # a draft in the box, the wrong window, no Send: nothing was submitted
            if recorded:
                codex_control.reject_delivery(handler.server.codex, request_id, exc)
            raise
        except Exception as exc:
            if recorded and sdk is not None and getattr(exc, "not_submitted", False):
                codex_control.reject_delivery(handler.server.codex, request_id, exc)
            raise
        if plan is not None:
            result.update(details)
            if details["delivered_as"] == "queued":
                result["delivery_state"] = "queued"
        result["accepted_at"] = int(time.time() * 1000)
        if sdk is not None:
            server_obj = vars(handler).get("server") if hasattr(handler, "__dict__") else None
            history = vars(server_obj).get("history") if hasattr(server_obj, "__dict__") else None
            if history is not None and hasattr(history, "touch"):
                history.touch(self.id, tid)
        for image in images:
            image["used"] = True
            handler.server.codex._write_meta(image)
        if sdk is not None and result.get("pressed"):
            # iOS uses these words both to check the transcript and to collapse
            # the local bubble. Context is shown separately from the caption.
            result["check_text"] = chats.split_teleply_blocks(text)[0] or text
        elif body.get("references") or images:
            result["check_text"] = text
        if recorded:
            handler.server.codex._finish(request_id, result)
        return self._with_server_ms(handler, started, result)

    def _upload_for_chat(self, handler, tid: str, name: str, raw: bytes) -> dict:
        return handler.server.codex.upload(tid, name, raw, self.id)

    # -- HTTP action handlers (shared by /api/agents/claude/* and /api/claude/*)

    def _run_claude_post(self, handler, path_label: str, fn, body=None) -> None:
        import traceback
        import claude_control
        try:
            handler._json(fn())
        except Exception as exc:
            if not isinstance(exc, chats.ChatError) and not hasattr(exc, "status"):
                handler.log.write(f"Claude 操作 {path_label} 出错：\n" + traceback.format_exc())
            handler._json(
                {
                    **(rejected_send(body, exc) if body is not None and getattr(exc, "not_submitted", False) else {}),
                    "error": str(exc) if hasattr(exc, "status") else claude_control.plain_error(exc),
                    "not_submitted": bool(getattr(exc, "not_submitted", False)),
                    "code": getattr(exc, "code", None),
                    **({"reason_code": exc.reason_code} if getattr(exc, "reason_code", "") else {}),
                },
                getattr(exc, "status", 409),
            )

    def http_state(self, handler) -> None:
        import time
        try:
            q = handler._query()
            tid = q.get("id", "")
            ua = handler.headers.get("User-Agent") or ""
            handler.server.claude_reads.append({
                "time": time.strftime("%H:%M:%S"),
                "id": tid[-6:],
                "fresh": q.get("fresh") == "1",
                "from": "iPhone" if "iPhone" in ua else "Android" if "Android" in ua else "other",
            })
            silent = q.get("silent") == "1" or handler.headers.get("X-Teleply-Silent") == "1"
            extra = {}
            sdk = self._owned_sdk(handler, tid)
            if sdk is not None:
                item = sdk.get_session(tid) or {"id": tid}
                match = self._desktop_match(chats.claude_sessions(100000), item)
                if match:
                    extra.update(canonical_id=match["id"], desktop_adopted=True)
                extra["capabilities_now"] = self._now_capabilities(self.capabilities_now(handler.server, tid))
                quiet = False
            else:
                quiet = silent or _use_quiet_state(tid)
            if sdk is not None:
                plan = handler.server.claude.delivery_plan(tid, self._sdk_row(item))
                extra["modes_now"] = plan["modes_now"]
            payload = {
                **handler.server.claude.state(tid, q.get("fresh") == "1", silent=quiet),
                **extra,
                "images": handler.server.codex.message_images(tid),
                # 12-07: claude/catalog without fresh never opens the desktop's menus, so phones may read it ahead.
                "catalog_quiet": True,
            }
            payload.update(claude_headless.keeper_fields(tid, fresh=q.get("fresh") == "1" and sdk is None))
            if sdk is not None or payload.get("running"):
                payload.pop("session_conflict", None)
            handler._json(self.attach_capabilities_now(handler, tid, payload))
        except Exception as exc:
            handler._json({"error": str(exc)}, getattr(exc, "status", 400))

    def http_receipt(self, handler) -> None:
        q = handler._query()
        tid, rid = q.get("id", ""), q.get("request_id", "")
        bridge = getattr(handler.server, "codex", None)
        if bridge is not None and rid:
            try:
                rec = bridge.receipt(tid, rid)
                # 11-26 P1/8.1: "missing": true means the computer's record reads and holds no such request (the phone
                # then says 电脑没收到). It travels with state "unknown", which the old condition already let through.
                if isinstance(rec, dict) and rec.get("state") and rec.get("state") != "unknown":
                    handler._json(rec)
                    return
                if isinstance(rec, dict) and rec.get("missing"):
                    handler._json({**rec, "id": tid, "request_id": rid})
                    return
            except Exception:
                pass
        handler._json({"state": "unknown", "id": tid, "request_id": rid})

    def _plan_command(self, sdk, tid: str, body: dict) -> dict:
        words = composer_commands.plan_words(str(body.get("text", "")))
        if words is None:
            return body
        sdk.set_setting(tid, "mode", value="plan")
        if not words and not body.get("attachments") and not body.get("references"):
            raise chats.InputNotSubmitted(composer_commands.CLAUDE_PLAN_ON)
        return {**body, "text": words}

    def http_send(self, handler, body: dict) -> None:
        tid = str(body.get("id") or "")
        if _CHILD_MARK in tid:
            exc = chats.InputNotSubmitted("这是子智能体记录，请回到主对话操作")
            handler._json({**rejected_send(body, exc), "error": str(exc), "not_submitted": True}, 409)
            return
        def run():
            silent = body.get("silent") is True or handler.headers.get("X-Teleply-Silent") == "1"
            if not silent and _btw_kind(tid) == "desktop":
                raise _refuse(tid, "btw_readonly", _BTW_READONLY_NOTE)
            rid = body.get("request_id")
            ledger = handler.server.codex
            if codex_control.recordable(rid):
                locations = ledger.delivery_locations(tid, [rid])
                if isinstance(locations, dict) and rid in locations:
                    return ledger._begin(rid, tid, body)
            sdk = self._owned_sdk(handler, tid)
            if sdk:
                managed = sdk.get_session(tid)
                if not isinstance(managed, dict):
                    return self.chat_send_with_references(handler, body)
                item = self._sdk_row(managed)
                send_body = self._plan_command(sdk, tid, body)
            else:
                item = chats.find(self.id, tid)
                send_body = body
            intent = "after_turn" if send_body.get("intent") in ("after_turn", "queue") else "auto"
            plan = handler.server.claude.delivery_plan(tid, item, intent, bool(send_body.get("attachments")))
            if not isinstance(plan, dict):
                steer = send_body.get("intent") == "steer" and send_body.get("expected_turn")
                plan = {"route": "hook" if steer else "idle", "running": bool(steer), "turn": steer or None}
            payload = {**send_body, "request_id": secrets.token_hex(16)} if not rid and plan["running"] else send_body
            return self.chat_send_with_references(handler, payload, {**plan, "item": item})
        self._run_claude_post(handler, "send", run, body=body)

    def http_stop(self, handler, body: dict) -> None:
        tid = str(body.get("id", ""))
        if sdk := self._owned_sdk(handler, tid):
            self._run_claude_post(handler, "stop", lambda: sdk.interrupt(tid, token=body.get("token")))
            return
        silent = body.get("silent") is True or handler.headers.get("X-Teleply-Silent") == "1"
        if body.get("token"):
            self._run_claude_post(
                handler, "/api/claude/choose",
                lambda: handler.server.claude.choose(str(body.get("id", "")), str(body.get("token", "")), None, silent=silent),
            )
            return
        if isinstance(body.get("option"), dict):
            if silent:
                handler._json({"error": "后台静默模式不支持直接点选原厂窗口按钮"}, 409)
                return
            handler._chat_call(
                handler.desktop.claude_press, str(body.get("id", "")), body["option"],
                str(body.get("text", "")), bool(body.get("enter")), timeout=40,
            )
            return
        handler._json({"error": "停止 Claude 需要当前桌面令牌（token）"}, 400)

    def http_queue(self, handler, body: dict) -> None:
        if body.get("action") == "cancel":
            tid = body.get("id", "")
            rid = body.get("request_id", "")
            bridge = handler.server.codex
            row = bridge.delivery_locations(tid, [rid]).get(rid, {})
            if row.get("state") == "queued" and (row.get("reason_code") == "after_turn" or self._owned_sdk(handler, tid)):
                return handler._json({"reason_code": "cancel_unsupported"}, 400)
            try:
                item = chats.find(self.id, tid)
            except chats.ChatError:
                return handler._json({"reason_code": "already_sent"}, 409)
            if item.get("cli") and claude_headless.cancel_next_turn(item["cli"], rid):
                handler.server.codex._finish(rid, {"ok": True, "state": "cancelled", "delivery_state": "cancelled"})
                return handler._json({"ok": True, "state": "cancelled"})
            return handler._json({"reason_code": "already_sent"}, 409)
        handler._json({"error": "这个助手还没有队列", "code": "unsupported"}, 400)

    def pending_source(self, handler, conv_id: str) -> dict:
        """12-14 P: the state http_state shows, read fresh, so the card ids match and its tokens are new."""
        silent = handler.headers.get("X-Teleply-Silent") == "1"
        quiet = self._owned_sdk(handler, conv_id) is None and (silent or _own_turn_running(conv_id))
        return handler.server.claude.state(conv_id, True, silent=quiet)

    def http_answer(self, handler, body: dict) -> None:
        if "pending_id" in body:  # 12-14 P: a card from pending[] (pending_cards.py) turned into the native answer below
            return self.http_answer_pending(handler, body)
        tid = str(body.get("id", ""))
        if sdk := self._owned_sdk(handler, tid):
            self._run_claude_post(handler, "answer", lambda: sdk.answer_prompt(
                tid, token=body.get("token"), choice_index=body.get("choice_index", body.get("index")),
                answers=body.get("answers"), text=body.get("text"), allow=body.get("allow")))
            return
        silent = body.get("silent") is True or handler.headers.get("X-Teleply-Silent") == "1"
        if body.get("token"):
            self._run_claude_post(
                handler, "/api/claude/choose",
                lambda: handler.server.claude.choose(tid, str(body.get("token", "")), body.get("value"), silent=silent),
            )
        elif "tool_id" in body:
            self._run_claude_post(
                handler, "/api/claude/next",
                lambda: handler.server.claude.next_step(tid, str(body.get("tool_id", "")), int(body.get("index", -1)), str(body.get("label", "")), silent=silent, handler=handler),
            )
        elif "title" in body and "button" in body:
            self._run_claude_post(
                handler, "/api/claude/task",
                lambda: handler.server.claude.task_step(tid, str(body.get("title", "")), str(body.get("button", "")), silent=silent),
            )
        elif isinstance(body.get("option"), dict):
            if silent:
                handler._json({"error": "后台静默模式不支持直接点选原厂窗口按钮"}, 409)
                return
            handler._chat_call(
                handler.desktop.claude_press, tid, body["option"],
                str(body.get("text", "")), bool(body.get("enter")), timeout=40,
            )
        else:
            handler._json({"error": "缺少回答所需的令牌或选项"}, 400)

    def http_open(self, handler, body: dict) -> None:
        if self._owned_sdk(handler, str(body.get("id", ""))):
            return self.http_adopt(handler, body)
        handler._chat_call(handler.desktop.open, self.id, str(body.get("id", "")), timeout=45)

    def http_adopt(self, handler, body):
        tid = str(body.get("id", ""))
        sdk = self._owned_sdk(handler, tid)
        if sdk is None:
            handler._json({"error": "找不到托管会话"}, 404)
            return
        import claude_sdk
        try:
            handler._json(sdk.adopt_in_desktop(tid, desktop_sessions_fn=lambda: chats.claude_sessions(100000)))
        except claude_sdk.SdkBusyError as exc:
            handler._json({"error": str(exc), "code": "busy"}, 409)
        except claude_sdk.SdkError as exc:
            handler._json({"error": str(exc), "code": exc.code}, exc.status)

    def http_post(self, handler, sub, body):
        if sub == "keeper":
            value = body.get("keep_for_subagents")
            if not isinstance(value, bool):
                return handler._json({"error": "开关值无效"}, 400)
            import remote
            handler.cfg["claude_keep_for_subagents"] = value
            remote.save_config(handler.cfg)
            claude_headless.set_keep_enabled(value)
            return handler._json({"keep_for_subagents": value})
        if sub == "adopt":
            return self.http_adopt(handler, body)
        return super().http_post(handler, sub, body)

    def http_get(self, handler, sub):
        if sub == "keeper":
            return handler._json({"keep_for_subagents": claude_headless.keep_enabled()})
        if sub != "tool-image":
            return super().http_get(handler, sub)
        import console_layout
        from chat_history import HistoryError
        import mimetypes
        import os
        import re
        q = handler._query()
        ident = q.get("image", "")
        if not re.fullmatch(r"[0-9a-f]{32}", ident):
            return handler._json({"error": "图片不属于这个对话"}, 403)
        try:
            _, entry = handler.server.history.transcript(self.id, q.get("id", ""))
        except (chats.ChatError, HistoryError):
            return handler._json({"error": "图片不属于这个对话"}, 403)
        with entry.lock:
            allowed = any(img.get("id") == ident for msg in entry.messages for img in msg.get("images") or [])
        if not allowed:
            return handler._json({"error": "图片不属于这个对话"}, 403)
        directory = tool_images.ROOT / ident
        thumb = q.get("thumb") == "1"
        try:
            path = directory / "thumb.webp" if thumb else next(directory.glob("image.*"))
            if not thumb and any(h in handler.headers for h in console_layout.PROXY_HEADERS):
                if path.stat().st_size > tool_images.RELAY_LIMIT:
                    return handler._json({"reason_code": "too_large_for_relay"}, 413)
            os.utime(directory)
            raw = path.read_bytes()
        except (StopIteration, FileNotFoundError):
            return handler._json({"error": "图片缓存已清理"}, 404)
        handler._send(200, raw, "image/webp" if path.suffix == ".webp" else mimetypes.guess_type(path.name)[0] or "application/octet-stream",
                      {"X-Content-Type-Options": "nosniff"})

    def _match_deliveries(self, bridge, tid, ids=None):
        """Find the record line of each delivery still waiting for one. A conversation that cannot be found (archived,
        deleted, a record not written yet) leaves the ledger as it is: reading its history must not fail over this."""
        match = getattr(bridge, "match_claude_deliveries", None)
        if not getattr(chats, "claude_delivery_match", None) or match is None:
            return
        try:
            item = chats.find(self.id, tid)
            match(tid, chats.conv_path(item), ids)
        except (chats.ChatError, OSError, ValueError):
            pass

    def resolve_aliases(self, server, tid, ids):
        self._match_deliveries(server.codex, tid, set(ids))
        return server.codex.delivery_locations(tid, ids)

    def message_request_ids(self, tid):
        bridge = getattr(getattr(self, "_server", None), "codex", None)
        if bridge is None:
            return {}
        self._match_deliveries(bridge, tid)
        return {row["message_id"]: rid for rid, row in bridge.delivery_locations(tid).items() if row.get("message_id")}

    def http_legacy_get(self, handler, sub: str) -> None:
        if sub == "state":
            self.http_state(handler)
            return
        handler._json({"error": "没有这个地址"}, 404)

    def http_legacy_post(self, handler, sub: str, body: dict) -> None:
        if sub == "adopt":
            return self.http_adopt(handler, body)
        if sub == "steer":
            return self.http_send(handler, {**body, "intent": "auto"})
        path = "/api/claude/" + sub
        silent = body.get("silent") is True or handler.headers.get("X-Teleply-Silent") == "1"
        def run():
            tid = str(body.get("id", ""))
            if sub == "menu":
                return handler.server.claude.menu(tid, str(body.get("kind", "")), silent=silent)
            if sub == "catalog":
                return handler.server.claude.catalog(tid, bool(body.get("fresh")), silent=silent)
            if sub == "setting":
                return handler.server.claude.select_setting(
                    tid, str(body.get("kind", "")), str(body.get("name", "")),
                    body.get("value"), body.get("expected_model"), silent=silent,
                )
            if sub == "choose":
                token = str(body.get("token", ""))
                sdk = self._owned_sdk(handler, tid)
                if sdk is not None and token:
                    # Existing iOS builds send Stop to choose, using the live SDK
                    # token. interrupt checks it again under the worker lock.
                    state = sdk.state(tid)
                    if state.get("running") and token == state.get("stop_token"):
                        return sdk.interrupt(tid, token=token)
                return handler.server.claude.choose(tid, token, body.get("value"), silent=silent)
            if sub == "close-menu":
                return handler.server.claude.close_menu(tid, silent=silent)
            if sub == "next":
                return handler.server.claude.next_step(tid, str(body.get("tool_id", "")), int(body.get("index", -1)), str(body.get("label", "")), silent=silent, handler=handler)
            if sub == "task":
                return handler.server.claude.task_step(tid, str(body.get("title", "")), str(body.get("button", "")), silent=silent)
            raise chats.ChatError("没有这个操作")
        self._run_claude_post(handler, path, run)


AGENT = ClaudeAgent
