"""What one desktop assistant must answer for the rest of 遥应.

A new assistant is one module under this package plus one line in registry.py.
The module says what it is (manifest) and whether it is installed (detect); the
operations are filled in as the rest of the service learns to use them.
"""

from __future__ import annotations

import uuid
from typing import Any

import pending_cards


class AgentError(Exception):
    """A request the agent could not carry out; the web layer turns it into JSON."""


class Unsupported(AgentError):
    """The agent does not offer this operation (see capabilities in its manifest)."""


class NotFound(AgentError):
    """The conversation is not in this agent's records."""


class UnknownAgent(AgentError):
    """No such assistant on this computer."""


# All capabilities start false: a manifest only claims what its module really does.
CAPABILITIES: dict[str, Any] = {
    "list": False,
    "read": False,
    "search": False,
    "open": False,
    "stop": False,
    "queue": False,
    "steer": False,
    "approve": False,
    "answer": False,
    "new": False,
    "new_projectless": False,
    "new_permission": False,
    "new_permission_options": False,
    "new_attachments": False,
    "fork": False,
    "archive": False,
    "restore": False,
    "delete": False,
    "rename": False,  # 12-15: 在遥应里改对话名，只用助手原生的改名
    "usage": False,
    "balance": False,  # 12-14: a pay-as-you-go wallet the console meter reads (GET /api/agents/<id>/balance)
    "waiting": False,
    "attachments": False,
    "slash_commands": False,
    "settings": [],
    "delivery_modes_running": [],
    "images_in": ["send"],
    "switch_target": False,
    "can_read_local_files": False,
    "background_tasks": False,
    "checklist": None,
    "send_modes": [],
    "statuses": ["running", "waiting", "idle", "unknown"],
}

PARAMS: dict[str, Any] = {
    "state_timeout_s": 40,
    "send_timeout_s": 60,
    "open_timeout_s": 45,
    "new_timeout_s": 60,
    "refresh_ms": 2500,
    "max_images": 5,
    "max_image_bytes": 50 * 1024 * 1024,
    "max_text": 20000,
}


def rejected_send(body, exc):
    return {"ok": False, "state": "rejected", "request_id": body.get("request_id", ""),
            "draft_id": body.get("draft_id", ""), "last_error_code": getattr(exc, "code", "") or type(exc).__name__,
            "last_error_text": str(exc).partition("\n")[0][:120], "retryable": bool(getattr(exc, "retryable", True))}


def send_details(body, delivered_as, reason="", name=""):
    labels = {
        "turn_ended": "这一轮已结束，已作为新消息发送",
        "turn_changed": "插进了新的一轮",
        "backend_session": "这个后台会话不能插话，已排到本轮结束后",
        "no_steer_support": "Antigravity 运行中不能插话，它下一步会读到这条",
        "waiting_approval": f"{name}在等你批准，这条排在批准之后",
        "after_turn": "已排到本轮结束后",
        "after_turn_idle": "",
        "steer_images_unsupported": "图片要等这一轮结束后发",
        "": "插话" if delivered_as == "steer" else "",
    }
    return {"ok": True, "request_id": body.get("request_id", ""), "draft_id": body.get("draft_id", ""),
            "delivered_as": delivered_as, "reason_code": reason, "text": labels[reason]}


def choose_send(body, running, turn=None, waiting=False, name=""):
    intent = body.get("intent", "auto")
    after = intent in ("queue", "after_turn")
    if waiting:
        return send_details(body, "queued", "waiting_approval", name)
    if running:
        if after:
            return send_details(body, "queued", "after_turn")
        changed = turn and body.get("expected_turn") and body["expected_turn"] != turn
        return send_details(body, "steer", "turn_changed" if changed else "")
    ended = body.get("expected_turn") or intent == "steer"
    return send_details(body, "send", "after_turn_idle" if after else "turn_ended" if ended else "")


def make_manifest(
    *,
    ident: str,
    zh: str,
    en: str,
    order: int,
    color: str,
    color_dark: str | None = None,
    icon: dict | None = None,
    legacy: bool = True,
    min_protocol: int = 1,
    capabilities: dict | None = None,
    params: dict | None = None,
    ui: dict | None = None,
    sources: dict | None = None,
) -> dict:
    """One manifest with the defaults every client can rely on."""
    caps = dict(CAPABILITIES)
    caps.update(capabilities or {})
    limits = dict(PARAMS)
    limits.update(params or {})
    return {
        "schema": 1,
        "id": ident,
        "name": {"zh": zh, "en": en},
        "order": int(order),
        "color": color,
        "color_dark": color_dark or color,
        "icon": icon or {"kind": "builtin", "key": ident},
        "legacy": bool(legacy),
        "min_protocol": int(min_protocol),
        "capabilities": caps,
        "params": limits,
        "ui": ui or {"card_layout": "generic.v1", "waiting_text": "等待你处理"},
        "sources": sources or {},
    }


BRANCH_KINDS = ("side_chat", "fork", "side_session")


def child_sort_key(row: dict) -> tuple:
    return (0 if row.get("kind") in BRANCH_KINDS else 1, -(row.get("updated") or 0), row.get("id") or "")


def child_row(item: dict) -> dict:
    keys = ("app", "id", "title", "folder", "cwd", "updated", "status", "kind", "parent")
    row = {key: item.get(key) for key in keys}
    if item.get("parent_title"):
        row["parent_title"] = item["parent_title"]
    if "readable" in item:
        row["readable"] = bool(item["readable"])
    return row


def paginate_children(kids, offset, limit):
    offset = max(0, int(offset))
    limit = max(1, min(100, int(limit)))
    return {"items": [child_row(k) for k in kids[offset:offset + limit]],
            "total": len(kids), "offset": offset}


def attach_children(parent, kids):
    if kids:
        kids.sort(key=child_sort_key)
        parent["children"] = kids
        newest = max((k.get("updated") or 0) for k in kids)
        parent["updated"] = max(parent.get("updated") or 0, newest)
    return parent


def root_parent(tid, roots, parents):
    seen = {tid}
    for _ in range(12):
        tid = parents.get(tid)
        if not tid or tid in seen:
            break
        if tid in roots:
            return tid
        seen.add(tid)
    return None


def readonly_child(reason: str | None = None):
    text = reason or "这是子智能体记录，请回到主对话操作"
    caps = dict(send_modes=[], settings=[], approve=False, stop=False, answer=False,
                queue=False, steer=False, open=False, fork=False, archive=False, restore=False, delete=False,
                attachments=False, slash_commands=False)
    return {"capabilities": caps, "notes": {key: text for key in (*caps, "send")}}


class Agent:
    """The questions one assistant answers. Unimplemented ones raise Unsupported."""

    id = ""
    # Prefix of the HTTP address this assistant's own hooks arrive on; "" means it has none.
    # remote._post() checks this before the phone token, so the hook's own key must be checked in
    # handle_hook().
    hook_path: str = ""
    # Small programs packaged next to AgentRemote.exe: (source path from the repo root, exe file name).
    # deploy/windows/agent_helpers.py compiles these and writes the installer include from this list.
    helpers: tuple[tuple[str, str], ...] = ()
    # Reading hooks the shared transcript reader asks about.
    home_list = False            # appears in chats.list_conversations (the old home list)
    requires_running_state = True  # a transcript without a running flag cannot be called idle
    dedupe_twins = False         # two records of one answer (Codex)
    relative_links = False       # rewrite relative file links against the working folder (Claude)
    mark_next_open = False       # mark the next-step box seen after reading (Claude)
    assign_turn_id = False       # put the current turn id on every message (Codex)
    final_answer_plan = False    # Codex's plan is a final answer; Claude's is a separate message
    desktop_tasks = False        # desktop IPC task summary tracking (Codex)
    has_skills = False           # supports skill discovery in composer_references
    can_reset_usage = False      # supports usage reset credit redemption (Codex)
    archive_order: int | None = None  # display order in archived list (defaults to manifest order)
    notify_uses_file = True      # notify watches transcript file by default
    new_requires_desktop = True  # new chat needs unlocked desktop unless API-driven
    new_folder_list_own_only = False  # context() searches only this agent's workspace list
    new_managed = True           # /api/agents/<id>/create goes through NewConversations ledger
    desktop_process = ""         # Windows desktop process name for press_enter
    desktop_send_text = "已按回车，等对话记录确认"
    delivery_markers: tuple[bytes, ...] = ()

    def __init__(self) -> None:
        self._manifest = self.build_manifest()
        # 说明书里没写 skills 的，按类属性 has_skills 补；模块自己在 build_manifest 里写了的以模块为准。
        caps = self._manifest.get("capabilities")
        if isinstance(caps, dict) and "skills" not in caps:
            caps["skills"] = bool(self.has_skills)

    def build_manifest(self) -> dict:
        raise NotImplementedError

    def manifest(self) -> dict:
        return self._manifest

    def can(self, capability: str) -> bool:
        return bool(self._manifest["capabilities"].get(capability))

    def capabilities_now(self, server, conv_id: str) -> dict | None:
        """Runtime capabilities; None means identical to the fixed manifest.

        Returns {"capabilities": {...same keys/types as manifest capabilities...},
                 "notes": {"<capability>": "<plain Chinese reason>", ...}}.
        Rules: every item must be at most as wide as the manifest (False cannot become
        True; lists must be subsets); a key left out means the manifest's value.
        Must be cheap: open conversations call this every second, so any file/pipe
        check must cache at least 2 seconds.
        """
        return None

    def _now_capabilities(self, now: dict) -> dict:
        """The manifest's capabilities with the module's runtime ones laid over them."""
        base = self._manifest.get("capabilities")
        merged = dict(base) if isinstance(base, dict) else {}
        merged.update(now.get("capabilities") or {})
        return merged

    def can_now(self, capability: str, server=None, conv_id: str = "") -> bool:
        now = self.capabilities_now(server, conv_id) if server is not None else None
        if isinstance(now, dict) and isinstance(now.get("capabilities"), dict):
            return bool(self._now_capabilities(now).get(capability))
        return self.can(capability)

    supports_queue_cancel = False

    def attach_capabilities_now(self, handler, conv_id: str, data: dict) -> dict:
        """Report current send modes, plus runtime capabilities to protocol 2 clients."""
        if not isinstance(data, dict):
            return data
        proto = getattr(handler, "_client_protocol", None)
        if callable(proto) and proto() >= 2:
            now = self.capabilities_now(getattr(handler, "server", None), conv_id)
            if isinstance(now, dict) and isinstance(now.get("capabilities"), dict):
                data = {**data, "capabilities_now": self._now_capabilities(now), "capability_notes": now.get("notes") or {}}
        caps = data.get("capabilities_now") or self._manifest.get("capabilities", {})
        running = bool(data.get("running") or data.get("status") in ("running", "waiting"))
        modes = caps.get("send_modes", ())
        steer = running and "steer" in modes
        queue = running and "queue" in modes
        waiting = "queue" in modes and (data.get("status") == "waiting" or any(
            isinstance(q, dict) and q.get("status") == "pending" for q in data.get("questions") or []))
        data.setdefault("modes_now", {
            "turn": data.get("turn_id") or data.get("active_turn_id") or data.get("turn_anchor") or None,
            "enter": "queued" if waiting else "steer" if steer else "queued" if queue else "send",
            "steer": steer and not waiting, "send": not running and not waiting, "queue": queue or waiting,
            "next_invocation": False, "steer_images": running and "steer" in caps.get("images_in", ()),
            "can_fork": bool(caps.get("fork")), "can_answer_free_text": False,
        })
        data["pending"] = pending_cards.cards_for(self.id, conv_id, data)
        if isinstance(data["modes_now"], dict):
            free_text = any(q["allow_free_text"] for card in data["pending"] for q in card["questions"])
            data["modes_now"] = {**data["modes_now"], "can_answer_free_text": free_text}
        return data

    # -- this computer
    def detect(self) -> bool:
        """Whether the desktop app is installed; a few folder checks, no UI."""
        return False

    # -- reading
    def catalog(self, *, limit: int = 40, cursor: str = "", query: str = "",
                sort: str = "updated", status: str = "all") -> dict:
        raise Unsupported("这个助手还不能列对话")

    def find(self, conv_id: str) -> dict:
        raise Unsupported("这个助手还不能定位对话")

    def transcript_path(self, item: dict):
        """The file a conversation is read from, or None (an interface-based assistant)."""
        raise Unsupported("这个助手没有可读的记录文件")

    def reference_path(self, item: dict):
        """The file another assistant may open to read all of this conversation when it is quoted, or None."""
        try:
            return self.transcript_path(item)
        except Unsupported:
            return None

    def parse_lines(self, lines: list[bytes], context: dict | None = None,
                    parsed: dict | None = None) -> tuple[list[dict], dict]:
        raise Unsupported("这个助手还不能解析记录")

    def parse_for_item(self, item: dict, lines: list[bytes]) -> tuple[list[dict], dict]:
        return self.parse_lines(lines)

    def parse_record(self, raw: bytes, context: dict | None = None,
                     parsed: dict | None = None) -> tuple[list[dict], dict]:
        return self.parse_lines([raw], context, parsed)

    def record_uuid(self, raw: bytes) -> str:
        """A record's own uuid when it has one, so a repeated copy can be left out."""
        return ""

    def skip_record(self, raw: bytes) -> bool:
        """Whether this line carries nothing the phone shows."""
        return False

    def step_of(self, name: str, argument: str = "") -> str:
        """edit | run | search | read for a recorded tool call, or ''."""
        return ""

    def tail_step(self, path, started: int = 0) -> str:
        return ""

    def parse_runtime(self, lines: list[bytes]) -> dict:
        return {"model": None, "effort": None, "model_time": None, "usage_time": None,
                "used_tokens": None, "context_window": None, "percent": None,
                "context_state": "unavailable", "turn_time": None, "model_turn_id": None}

    def runtime_complete(self, out: dict) -> bool:
        return bool(out.get("model"))

    def enrich_activity(self, record: dict, messages: list[dict], context: dict, ts: str):
        return None

    def runtime(self, path) -> dict:
        return {}

    def catalog_entries(self, limit: int) -> list[dict]:
        return []

    def ungrouped(self) -> list[dict]:
        return []

    def children(self, tid: str, offset: int = 0, limit: int = 50) -> dict:
        raise Unsupported("这个助手没有子对话")

    def ungrouped_bucket(self, stray: list[dict]) -> dict:
        raise Unsupported("这个助手没有未分组的会话")

    def project_group(self, item: dict) -> tuple[str, str, str] | None:
        """(key, display name, place) for the sidebar tree; None leaves the conversation out."""
        raise Unsupported("这个助手还不能分项目")

    def new_folder(self, group: dict) -> str:
        return ""

    def final_answer(self, message: dict) -> bool:
        return False

    def twins(self, a: dict, b: dict) -> bool:
        return False

    def absolute_links(self, text: str, cwd: str) -> str:
        return text

    def presented_files(self, message: dict, item: dict) -> list[str] | None:
        """Files this message explicitly presented as deliverables, or None for the usual link scan."""
        return None

    def attach_presented(self, messages: list[dict]) -> None:
        """Move a tool's presented files to the first answer after it in the same turn (Claude)."""
        pass

    def mark_open_next(self, messages: list[dict]) -> None:
        pass

    def transcript(self, tid: str):
        """(item, transcript-like entry) for an interface-based assistant."""
        raise Unsupported("这个助手没有本地记录")

    def native_stream(self, handler, tid: str, history=None, lite: bool = False) -> bool:
        return False

    def watch(self, bridge, tid: str):
        return None

    def wait_update(self, bridge, tid: str, timeout: float) -> bool:
        """Wait up to [timeout] seconds for a live update; return False to fall back to time.sleep."""
        return False

    def control(self, bridge, tid: str):
        return None

    def merge_live(self, page: dict, entry, state, previous=None, lite: bool = False, public=None):
        return page["messages"], []

    def message_request_ids(self, tid: str) -> dict[str, str]:
        """Persisted {source_id: client_request_id} links for user messages that lack native client_id."""
        return {}

    def catalog_waiting(self, item: dict) -> bool:
        """Inbox hint from the catalog or memory only. Never open a transcript or wake an app."""
        return item.get("status") == "waiting"

    def summary(self, item: dict) -> dict:
        raise Unsupported("这个助手还不能算状态")

    def read(self, conv_id: str, *, limit: int = 60, before: str = "",
             around: str = "", lite: bool = False) -> dict:
        raise Unsupported("这个助手还不能读对话")

    def state(self, conv_id: str, *, fresh: bool = False) -> dict:
        raise Unsupported("这个助手还没有控制态")

    # -- acting
    def send(self, payload: dict) -> dict:
        raise Unsupported("这个助手还不能发消息")

    def check(self, conv_id: str, offset: int, text: str) -> dict:
        raise Unsupported("这个助手还不能核对送达")

    def stop(self, payload: dict) -> dict:
        raise Unsupported("这个助手还不能停止")

    def queue(self, payload: dict) -> dict:
        raise Unsupported("这个助手还没有队列")

    def answer(self, payload: dict) -> dict:
        raise Unsupported("这个助手还不能回答")

    def open(self, conv_id: str) -> dict:
        raise Unsupported("这个助手还不能在电脑上打开")

    def fork(self, payload: dict) -> dict:
        raise Unsupported("这个助手还不能分叉对话")

    # -- new conversations
    def create(self, payload: dict) -> dict:
        raise Unsupported("这个助手还不能新建对话")

    def create_status(self, request_id: str) -> dict:
        raise Unsupported("这个助手还不能查新建进度")

    # -- new conversation workflow hooks used by new_conversations.NewConversations
    def new_own_folders(self, svc) -> list[tuple[str, str, str | None]]:
        return []

    @staticmethod
    def _with_default_model(options: dict, model_id, effort=None) -> dict:
        """Expose the desktop selection only if it resolves to a currently offered model."""
        model = next((m for m in options["models"] if m.get("id") == model_id), None) if model_id else None
        if model:
            options.update(default_model_id=model["id"], default_model_label=model["label"])
            level = next((e for e in model.get("efforts", []) if e.get("id") == effort), None)
            if level:
                options.update(default_effort_id=level["id"], default_effort_label=level["label"])
        return options

    def new_options(self, svc) -> dict:
        raise Unsupported("这个助手还没有模型选项")

    def validate_new_permission(self, permission: str, confirmed: bool) -> None:
        import chats
        raise chats.ChatError("新建权限选项仅适用于 DeepSeek")

    def new_projectless_error(self) -> str:
        return f"{self.manifest()['name']['zh']} 的新对话要选一个工作区"

    def validate_new_references(self, refs: list) -> None:
        pass

    def prepare_new_submission(self, svc, rid: str, data: dict, body: dict) -> None:
        pass

    def run_new(self, svc, rid: str, data: dict, trace) -> None:
        created = self.create({
            "request_id": rid,
            "folder": data.get("folder", ""),
            "projectless": data.get("projectless", False),
            "text": data.get("compiled") or data.get("text", ""),
            "attachments": data.get("attachments", []),
            "references": data.get("references", []),
            "settings": data.get("settings"),
        })
        if created.get("id"):
            data["id"] = created["id"]
        if created.get("title"):
            data["title"] = created["title"]

    def reconcile_new_status(self, svc, rid: str, state: str, data: dict, result: dict) -> tuple[str, dict]:
        return state, result

    def handle_new_error(self, svc, rid: str, state: str, data: dict, trace, exc: Exception) -> tuple[bool, bool]:
        import chats
        safe = isinstance(exc, chats.SendNotSubmitted) and state != "dispatching"
        return False, safe

    def check_new_retry(self, svc, data: dict) -> None:
        pass

    # -- notify hooks used by notify.py
    def notify_turn_end(self, lines: list[bytes]) -> dict | None:
        return None

    def notify_step(self, name: str, argument: str = "") -> str | None:
        return self.step_of(name, argument) or None

    def notify_scan_record(self, scan: dict, rec: dict) -> None:
        pass

    def notify_conversations(self, limit: int) -> tuple[list[dict], list[dict]]:
        return [], []

    def notify_poll(self, notifier, found, item: dict) -> bool:
        return False

    def notify_check_approvals(self, notifier, item: dict, conv: tuple, title: str, found) -> bool:
        return False

    # -- archive and usage
    def archive(self, conv_id: str) -> dict:
        raise Unsupported("这个助手还不能归档")

    def restore(self, conv_id: str) -> dict:
        raise Unsupported("这个助手还不能恢复")

    def delete(self, conv_id: str) -> dict:
        raise Unsupported("这个助手还不能删除")

    def usage(self, *, live: bool = False) -> dict:
        raise Unsupported("这个助手没有用量")

    def read_usage(self, svc, live: bool = False) -> dict:
        return self.usage(live=live)

    def usage_not_installed(self) -> dict:
        return {"available": False, "reason": f"这台电脑没装 {self.manifest()['name']['zh']}"}

    def redeem_usage(self, svc, body: dict) -> dict:
        raise Unsupported("这个助手没有重置次数功能")

    # -- archive hooks used by archives.Archives
    def archive_available(self, svc) -> bool:
        return self.can("archive")

    def archive_unavailable_reason(self) -> str:
        return f"{self.manifest()['name']['zh']} 的对话还不能从手机归档"

    def delete_unavailable_reason(self) -> str:
        return "这种对话还不能删除"

    def archive_conv(self, svc, conv_id: str) -> None:
        self.archive(conv_id)

    def unarchive_conv(self, svc, conv_id: str) -> None:
        self.restore(conv_id)

    def archived_list(self, svc) -> list[dict]:
        return []

    def prepare_delete(self, conv_id: str) -> dict | None:
        """Return an immediate result dict if this item shouldn't enter batch delete, else None."""
        return None

    def delete_convs(self, svc, conv_ids: list[str]) -> list[dict]:
        out = []
        for tid in conv_ids:
            try:
                res = self.delete(tid)
                out.append({"app": self.id, "id": tid, "ok": bool(res.get("ok", True)),
                            **({"gone": True} if res.get("gone") else {})})
            except Exception as exc:
                out.append({"app": self.id, "id": tid, "ok": False, "error": str(exc)[:160]})
        return out

    def rename_conv(self, svc, conv_id: str, title: str) -> dict:
        raise Unsupported("这个助手的对话还不能在遥应里改名")

    # -- references and skills
    def skill_roots(self, home, cwd: str, read_config, warnings: list, warn_fn) -> tuple[list, set]:
        return [], set()

    def format_skills(self, skills: list[dict], *, native: bool = True) -> tuple[str, list[dict]]:
        text = "请使用以下选定技能完成本条请求：\n" + "\n".join(
            "[" + s["name"] + "](<" + s["path"] + ">)" for s in skills
        )
        return text, []

    # -- attachments and commands
    def upload(self, conv_id: str, name: str, raw: bytes) -> dict:
        raise Unsupported("这个助手还不能收附件")

    def commands(self, conv_id: str, *, references=None, deepseek=None) -> list:
        raise Unsupported("这个助手还没有斜杠命令")

    # -- desktop automation & delivery hooks used by chats.py
    def is_our_delivery(self, rec: dict, want: str) -> bool:
        return False

    def desktop_send(self, desktop, item: dict, text: str, images=None, replace=None) -> None:
        raise Unsupported("这个助手不支持桌面发送")

    def desktop_check(self, item: dict, offset: int, text: str) -> dict:
        import chats
        return {"delivered": chats.delivered(self.id, chats.conv_path(item), int(offset), text)}

    def desktop_open(self, desktop, item: dict) -> None:
        raise Unsupported("这个助手不支持桌面打开")

    def conversation_title(self, item: dict) -> str:
        return ""

    # -- server lifecycle & request-resolution hooks used by remote.py
    #
    # server.agent_services is a dict keyed by agent id, created by remote.main() before any
    # on_server_start/on_server_init runs. An assistant keeps everything it leaves running for the
    # whole service lifetime there (event listeners, bridges, background workers), and closes it in
    # on_server_close. The legacy three keep their old objects (server.codex, server.claude,
    # server.deepseek) for old routes; new assistants use server.agent_services only.
    def service(self, server):
        """This assistant's long-lived service object from server.agent_services, or None."""
        return (getattr(server, "agent_services", None) or {}).get(self.id)

    def set_service(self, server, obj):
        """Store this assistant's long-lived service object in server.agent_services[self.id]."""
        services = getattr(server, "agent_services", None)
        if not isinstance(services, dict):
            services = {}
            server.agent_services = services
        services[self.id] = obj
        return obj

    def on_apps_rechecked(self, server, apps: list[str]) -> None:
        pass

    def on_server_start(self, cfg: dict, apps: list[str], log) -> None:
        pass

    def on_server_init(self, server) -> None:
        pass

    def on_server_close(self, server) -> None:
        pass

    def handle_hook(self, handler, path: str) -> None:
        """A request under this assistant's hook_path, before the phone token is checked.

        The default answer is 404; an assistant with a hook address checks its own key in its
        handler and then calls this."""
        handler._json({"error": "没有这个地址"}, 404)

    def uninstall(self, log) -> bool:
        """Undo what this assistant put outside the Teleply folder (for example hooks in another app's
        settings). True when done or when there is nothing to undo; False when it could not be undone."""
        return True

    def status_hint(self, cfg: dict) -> str:
        """One plain Chinese line for the desktop status window when the user must do something on this
        PC, or "" when there is nothing. Called on every status refresh: cache any file read."""
        return ""

    def resolve_aliases(self, server, tid: str, ids: list[str]) -> dict:
        return {}

    def chat_send_with_references(self, handler, body: dict) -> dict:
        return self.send(body)

    # -- unified HTTP handlers (/api/agents/<id>/...) & legacy prefix dispatch
    def _http_error(self, handler, exc: Exception) -> None:
        if isinstance(exc, Unsupported):
            handler._json({"error": str(exc), "code": "unsupported"}, 400)
        elif isinstance(exc, NotFound):
            handler._json({"error": str(exc)}, 404)
        else:
            handler._json({"error": str(exc)}, getattr(exc, "status", 400))

    def http_state(self, handler) -> None:
        q = handler._query()
        try:
            tid = q.get("id", "")
            data = self.state(tid, fresh=q.get("fresh") == "1")
            handler._json(self.attach_capabilities_now(handler, tid, data))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_receipt(self, handler) -> None:
        q = handler._query()
        try:
            tid, rid = q.get("id", ""), q.get("request_id", "")
            checked = self.check(tid, 0, "")
            handler._json({"state": "accepted" if checked.get("delivered") else "unknown",
                           "id": tid, "request_id": rid, **checked})
        except Exception as exc:
            self._http_error(handler, exc)

    def http_options(self, handler) -> None:
        import chats
        try:
            handler._json(handler.server.new_chats.options(self.id))
        except (chats.ChatError, AgentError) as exc:
            self._http_error(handler, exc)

    def http_commands(self, handler) -> None:
        import chats
        import composer_commands
        import deepseek_control
        q = handler._query()
        tid = q.get("id", "")
        if not self.can_now("slash_commands", handler.server, tid):
            handler._json({"error": "这个助手还没有斜杠命令", "code": "unsupported"}, 400)
            return
        try:
            if self.home_list:
                chats.find(self.id, tid)
            handler._json(composer_commands.catalog(
                self.id, tid, getattr(handler.server, "references", None),
                getattr(handler.server, "deepseek", None),
            ))
        except (chats.ChatError, deepseek_control.DeepSeekError, AgentError, OSError, ValueError, TypeError) as exc:
            self._http_error(handler, exc)

    def http_usage(self, handler) -> None:
        import usage_limits
        live = handler._query().get("live") == "1"
        try:
            svc = getattr(handler.server, "usage", None)
            if svc is not None:
                handler._json(svc.read_agent(self.id, live=live))
            else:
                handler._json(self.usage(live=live))
        except usage_limits.UsageError as exc:
            handler._json({"error": str(exc), "code": exc.code}, exc.status)
        except Exception as exc:
            self._http_error(handler, exc)

    def http_send(self, handler, body: dict) -> None:
        try:
            handler._json(self.send(body))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_stop(self, handler, body: dict) -> None:
        try:
            handler._json(self.stop(body))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_queue(self, handler, body: dict) -> None:
        try:
            handler._json(self.queue(body))
        except Exception as exc:
            self._http_error(handler, exc)

    def pending_source(self, handler, conv_id: str) -> dict:
        return self.state(conv_id, fresh=True)

    def http_answer_pending(self, handler, body: dict) -> None:
        try:
            conv_id = body.get("id", "")
            state = self.pending_source(handler, conv_id)
            pair = pending_cards.find(self.id, conv_id, state, body["pending_id"])
            if pair is None:
                return handler._json({"error": "这张卡片已经变了，请看最新的再答", "reason_code": "pending_changed"}, 409)
            card, native = pair
            if not card["answerable"]:
                return handler._json({"error": "这一项只能在电脑上的原软件里处理", "reason_code": "answer_in_vendor_app"}, 409)
            answers = pending_cards.normalize_answers(card, body)
            payload = pending_cards.native_answer(self.id, conv_id, card, native, answers,
                                                  body.get("request_id") or uuid.uuid4().hex)
            return self.http_answer(handler, payload)
        except pending_cards.AnswerError as exc:
            handler._json({"error": str(exc), "reason_code": exc.reason_code}, 400)
        except Exception as exc:
            self._http_error(handler, exc)

    def http_answer(self, handler, body: dict) -> None:
        if "pending_id" in body:
            return self.http_answer_pending(handler, body)
        try:
            handler._json(self.answer(body))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_open(self, handler, body: dict) -> None:
        try:
            handler._json(self.open(str(body.get("id", ""))))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_fork(self, handler, body: dict) -> None:
        try:
            result = self.fork(body)
            history = getattr(getattr(handler, "server", None), "history", None)
            if history is not None:
                history.invalidate()
            handler._json(result)
        except Exception as exc:
            self._http_error(handler, exc)

    def http_create(self, handler, body: dict) -> None:
        import chats
        try:
            if self.new_managed and getattr(handler.server, "new_chats", None) is not None:
                handler._json(handler.server.new_chats.submit({**body, "app": self.id}))
            else:
                handler._json(self.create(body))
        except (chats.ChatError, OSError, ValueError, TypeError) as exc:
            handler._json({"error": str(exc), "not_submitted": True}, 400)
        except AgentError as exc:
            self._http_error(handler, exc)

    def http_create_state(self, handler) -> None:
        import chats
        rid = handler._query().get("request_id", "")
        try:
            if self.new_managed and getattr(handler.server, "new_chats", None) is not None:
                res = handler.server.new_chats.status(rid)
                if res.get("app") and res["app"] != self.id:
                    handler._json({"error": "新建请求不属于这个助手"}, 400)
                    return
                handler._json(res)
            else:
                handler._json(self.create_status(rid))
        except (chats.ChatError, OSError, ValueError, TypeError) as exc:
            handler._json({"error": str(exc)}, 400)
        except AgentError as exc:
            self._http_error(handler, exc)

    def http_upload(self, handler) -> None:
        import chats
        import codex_control
        try:
            size = int(handler.headers.get("Content-Length") or 0)
            if not 0 < size <= 20 << 20:
                handler.close_connection = True
                raise codex_control.ControlError("单张图片不能超过 20 MB", 413)
            q = handler._query()
            raw = handler.rfile.read(size)
            if len(raw) != size:
                raise codex_control.ControlError("图片上传不完整", 400)
            if q.get("draft"):
                handler._json(handler.server.new_chats.upload(q["draft"], q.get("name", "图片"), raw))
            else:
                handler._json(self._upload_for_chat(handler, q.get("id", ""), q.get("name", "图片"), raw))
        except (codex_control.ControlError, chats.ChatError, OSError, ValueError) as exc:
            handler._json({"error": str(exc)}, getattr(exc, "status", 400))
        except AgentError as exc:
            self._http_error(handler, exc)

    def _upload_for_chat(self, handler, tid: str, name: str, raw: bytes) -> dict:
        return self.upload(tid, name, raw)

    def http_choices(self, handler):
        handler._json({"error": "这个助手不支持对话设置"}, 404)

    def http_choose(self, handler, body):
        handler._json({"error": "这个助手不支持对话设置"}, 404)

    def http_get(self, handler, sub: str) -> None:
        routes = {
            "choices": self.http_choices,
            "state": self.http_state,
            "receipt": self.http_receipt,
            "options": self.http_options,
            "commands": self.http_commands,
            "usage": self.http_usage,
            "create/state": self.http_create_state,
        }
        fn = routes.get(sub)
        if fn is None:
            handler._json({"error": "没有这个接口"}, 404)
            return
        fn(handler)

    def http_post(self, handler, sub: str, body: dict) -> None:
        if sub == "queue" and body.get("action") == "cancel" and not self.supports_queue_cancel:
            return handler._json({"reason_code": "cancel_unsupported"}, 400)
        routes = {
            "choose": self.http_choose,
            "send": self.http_send,
            "stop": self.http_stop,
            "queue": self.http_queue,
            "answer": self.http_answer,
            "open": self.http_open,
            "create": self.http_create,
            "fork": self.http_fork,
        }
        fn = routes.get(sub)
        if fn is None:
            handler._json({"error": "没有这个接口"}, 404)
            return
        fn(handler, body)

    def http_legacy_get(self, handler, sub: str) -> None:
        handler._json({"error": "没有这个接口"}, 404)

    def http_legacy_post(self, handler, sub: str, body: dict) -> None:
        handler._json({"error": "没有这个接口"}, 404)
