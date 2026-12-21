"""Antigravity desktop: its conversation list, reading, sending and phone approvals.

The list and the transcript are read from the two files Antigravity writes: the summaries database
`conversation_summaries.db` and each conversation's `brain/<id>/.system_generated/logs/transcript.jsonl`.
Sending and approving use the app's own local service, the way the user's `ag.py` does: the language
server writes its port and a CSRF token to `daemon/hub_<port>.json`, and the token is read from there,
kept in memory and sent only to `localhost`. It is never logged, returned or put into an error.

The format has no public description and may change in any Antigravity update, so a missing column, a
changed time or one bad row is read as an empty value instead of an error: the list returns what it can.
"""

from __future__ import annotations

import base64
from contextlib import closing
import copy
import ctypes
import hashlib
import io
import json
import os
import re
import sqlite3
import subprocess
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from urllib.parse import unquote

import antigravity_context  # 12-14: context use from the trajectory metadata
import app_paths
import composer_commands
import pc_clock
from . import base
from .base import Agent, AgentError, NotFound, make_manifest, attach_children, child_row, paginate_children, readonly_child, root_parent

# The island asks only for these four kinds of work; the tools that are not one of them say nothing.
STEP_NAMES = {
    "run_command": "run",
    "run_workflow": "run",
    "edit_file": "edit",
    "write_file": "edit",
    "read_file": "read",
    "search_web": "search",
    "webview_browser": "search",
}

# One value of a tool call that says what it is doing (its own words, never the whole record).
ARG_KEYS = ("CommandLine", "Path", "Target", "query", "Description", "Prompt", "ScriptPath",
            "Message", "url", "focus", "Action", "result")

TITLE_FALLBACK = "Antigravity 对话"
PREVIEW_LIMIT = 150
TOOL_VALUE_LIMIT = 120
TAIL_BYTES = 256 << 10
LIST_SECONDS = 2.0        # at most one database read this often, even when it changed
CACHE_LIMIT = 8           # conversations kept parsed
FULL_CACHE_LIMIT = 4      # full transcripts kept for cut answers
EPOCH_1971 = 31536000     # 1971-01-01 00:00:00 UTC: a record's time before this is a placeholder, not a time

# The app's own local service (the same one the user's ag.py drives).
SERVICE = "exa.language_server_pb.LanguageServerService"
HUB_SECONDS = 2.0         # capabilities_now asks again at most this often
WAITING_SECONDS = 3.0     # one conversation's waiting steps read at most this often
LIST_WAITING_SECONDS = 15.0  # the list only uses a result this recent, never reads for itself
RECORD_TIME_ROWS = 60        # the newest rows whose record file's time is looked at (plus every running one)
WAITING_TIMEOUT = 5.0     # reading the waiting steps
QUOTA_TIMEOUT = 10.0      # RetrieveUserQuotaSummary
SEND_TIMEOUT = 60.0       # SendUserCascadeMessage / agentapi / CancelCascadeInvocation
ANSWER_TIMEOUT = 10.0     # HandleCascadeUserInteraction / UpdateConversationAnnotations
SEND_LIMIT = 20000        # agentapi takes the text as one command-line argument
DETAIL_LIMIT = 4000       # a card's detail is cut here
NOT_OPEN = "电脑上的 Antigravity 没开"
QUEUED_SEND = "这条会等 Antigravity 空闲时再交给它"
NEXT_SEND = "会在 Antigravity 的下一步交给它"
NOT_RUNNING = "这个对话没在跑"

# The quota summary's groups and windows (RetrieveUserQuotaSummary): what its own words are in Chinese, and how
# long each window is. A group or window it does not know is shown as it came.
QUOTA_GROUPS = {"Gemini Models": "Gemini 模型", "Claude and GPT models": "Claude 和 GPT 模型"}
QUOTA_MINUTES = {"5h": 300, "weekly": 10080}
QUOTA_ORDER = {"5h": 0, "weekly": 1}  # within a group, as in Codex's: the five hours, then the week

LIVE_MODEL_SWITCH = True
MODEL_FRESH_SECONDS = 600.0
PERMISSION_FRESH_SECONDS = 60.0
OPTION_STALE_SECONDS = 86400.0
CONFIG_FRESH_SECONDS = 60.0  # settings read this recently may stand in when a new read fails
TAIL_CHECK_BYTES = 64        # bytes before the read position that must be unchanged to read on from it
MODEL_CONFIG_UNREAD = "没能读取这个对话当前的模型设置，尚未发送；请稍后重试，或在模型菜单里选回「默认」再发"
PERMISSION_PATHS = (
    ("plannerConfig", "toolConfig", "permissionConfig"),
    ("plannerConfig", "toolConfig", "runCommand", "autoCommandConfig", "autoExecutionPolicy"),
    ("executorConfig", "commandAssessorConfig", "activeTags"),
)
_MODEL_CACHE = {}
_MODEL_REFRESHING = False
_PERMISSION_LABEL = {}
_PERMISSION_REFRESHING = False
_LAST_REFRESH = None
# 12-04 live check (UpdateConversationAnnotations, from the next message): asked to run `echo`, TURBO ran it at once
# while AUTO, DEFAULT and REQUEST_REVIEW all waited for approval; asked to write a file in the project, AUTO and
# REQUEST_REVIEW wrote it without asking. So two levels that really differ. A conversation with no preset of its own
# (none set, or set back to UNSPECIFIED) follows the computer's global preset.
PRESETS = {
    "turbo": ("AGENT_PERMISSION_PRESET_TURBO", "全自动", "运行命令、改文件都不问你"),
    "auto": ("AGENT_PERMISSION_PRESET_AUTO", "运行命令前问你", "改项目里的文件不问，运行命令前先问你"),
}
UNSPECIFIED = "AGENT_PERMISSION_PRESET_UNSPECIFIED"

WARM_UP = "只回复两个字：好的。不要做别的，不要运行任何命令。"
NEW_WAIT_SECONDS = 120.0
NEW_POLL_SECONDS = 3.0

# Pictures: checked before anything is sent; a bad one breaks that Antigravity conversation for good.
MAX_PICTURES = 5
MAX_PICTURE_BYTES = 20 << 20
MAX_PICTURE_SIDE = 8000
BAD_PICTURE = "这张图片打不开，没有发给 Antigravity"
# What actually goes out: a freshly encoded copy, never the stored file.
SEND_PICTURE_SIDE = 3072
SEND_PICTURE_PNG_LIMIT = 3 << 20
SEND_PICTURE_TOTAL_LIMIT = 15 << 20

# The three answers a phone may give to one approval step.
APPROVAL_CHOICES = {
    "允许一次": (True, "PERMISSION_SCOPE_ONCE", "已允许"),
    "本对话里这条都允许": (True, "PERMISSION_SCOPE_CONVERSATION", "已允许（本对话里这条都允许）"),
    "拒绝": (False, "PERMISSION_SCOPE_ONCE", "已拒绝"),
}
APPROVAL_OPTIONS = tuple({"label": label, "description": ""} for label in APPROVAL_CHOICES)

APPROVAL_TITLES = {
    "command": "Antigravity 想运行命令",
    "run_command": "Antigravity 想运行命令",
    "run_workflow": "Antigravity 想运行命令",
    "read_file": "Antigravity 想读文件",
    "edit_file": "Antigravity 想改文件",
    "write_file": "Antigravity 想改文件",
    "search_web": "Antigravity 想联网搜索",
    "webview_browser": "Antigravity 想打开网页",
}
APPROVAL_QUESTIONS = {
    "command": "允许运行这条命令吗？",
    "run_command": "允许运行这条命令吗？",
    "run_workflow": "允许运行这条命令吗？",
    "read_file": "允许读取这个文件吗？",
    "edit_file": "允许修改这个文件吗？",
    "write_file": "允许修改这个文件吗？",
}


class ControlError(AgentError):
    """One action Antigravity could not carry out; the HTTP layer turns it into JSON with .status."""

    def __init__(self, message: str, status: int = 502) -> None:
        super().__init__(message)
        self.status = status

_TIME_FRACTION = re.compile(r"(\.\d{6})\d")
_ISO_FRACTION = re.compile(r"(\.\d{3})\d+")

_LOCK = threading.Lock()
_LIST_CACHE: dict = {"path": None, "stamp": None, "at": 0.0, "rows": None, "by_id": None}
_MESSAGE_CACHE: dict[str, tuple] = {}
_FULL_CACHE: dict[str, tuple] = {}
_TRAJECTORY_META_CACHE: dict[str, dict] = {}
_HUB_CACHE: dict = {"at": 0.0, "data": None}
_USAGE_CACHE: dict = {"at": 0.0, "data": None}
_USAGE_LOCK = threading.Lock()
_WAITING_CACHE: dict[str, tuple[float, list[dict]]] = {}
_SENT: dict[str, dict] = {}
_CREATED: dict[str, dict] = {}
_LOGGED: set[tuple[str, str]] = set()
_LOG_WRITER = [None]


def _now() -> float:
    """The clock caches are measured with (tests replace it)."""
    return time.monotonic()


# ---------------------------------------------------------------- where the data is


def _root() -> Path:
    """The data folder, read from machines.HOME at call time (tests replace it)."""
    import machines
    return machines.HOME / ".gemini" / "antigravity"


def _db_path() -> Path:
    return _root() / "conversation_summaries.db"


def _transcript_path(conv_id: str) -> Path:
    return _root() / "brain" / str(conv_id) / ".system_generated" / "logs" / "transcript.jsonl"


def _full_path(conv_id: str) -> Path:
    return _root() / "brain" / str(conv_id) / ".system_generated" / "logs" / "transcript_full.jsonl"


def _record_ms(conv_id: str) -> int:
    try:
        return _transcript_path(conv_id).stat().st_mtime_ns // 1_000_000
    except OSError:
        return 0


def reset() -> None:
    """Forget everything kept in memory (tests build their own data folder)."""
    global _MODEL_REFRESHING, _PERMISSION_REFRESHING, _LAST_REFRESH
    with _LOCK:
        _LIST_CACHE.update(path=None, stamp=None, at=0.0, rows=None, by_id=None)
        _MESSAGE_CACHE.clear()
        _FULL_CACHE.clear()
        _TRAJECTORY_META_CACHE.clear()
        _HUB_CACHE.update(at=0.0, data=None)
        _USAGE_CACHE.update(at=0.0, data=None)
        _MODEL_CACHE.clear()
        _MODEL_REFRESHING = False
        _PERMISSION_LABEL.clear()
        _PERMISSION_REFRESHING = False
        _LAST_REFRESH = None
        _WAITING_CACHE.clear()
        _SENT.clear()
        _SLASH_CACHE.clear()
        _CREATED.clear()
        _LOGGED.clear()


# ---------------------------------------------------------------- small helpers


def _one_line(text, limit: int = TOOL_VALUE_LIMIT) -> str:
    value = " ".join(str(text or "").split())
    return value if len(value) <= limit else value[:limit - 1] + "…"


def _seconds(value) -> int:
    """A recorded time as Unix seconds; 0 when it is not one. The record keeps 7 fraction digits.
    A placeholder such as 0001-01-01 (it was in a real row on 11-27) is no time: the answer is 0, never a negative
    number that Windows' datetime.fromtimestamp refuses later."""
    text = _TIME_FRACTION.sub(r"\1", str(value or ""))
    try:
        found = int(datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp())
    except (TypeError, ValueError, OSError, OverflowError):
        return 0
    return found if found >= EPOCH_1971 else 0


def _iso(value) -> str:
    """A recorded time as a page time, with at most three fraction digits."""
    text = str(value or "").strip()
    return _ISO_FRACTION.sub(r"\1", text.replace("Z", "+00:00"))


def _millis(value) -> int:
    """A recorded time as Unix milliseconds, so rows less than a second apart still sort correctly.
    Before 1971 (a placeholder, not a time) the answer is 0, as in _seconds."""
    text = _TIME_FRACTION.sub(r"\1", str(value or ""))
    try:
        found = int(datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp() * 1000)
    except (TypeError, ValueError, OSError, OverflowError):
        return 0
    return found if found >= EPOCH_1971 * 1000 else 0


def _text(value) -> str:
    return value.strip() if isinstance(value, str) else ""


_USER_OPEN = "<USER_REQUEST>"
_USER_CLOSE = "</USER_REQUEST>"
_META_OPEN = "<ADDITIONAL_METADATA>"
_SYSTEM_MARK = "[Message]"
_SYSTEM_END = "</SYSTEM_MESSAGE>"


def _user_request_text(content) -> str:
    """A real USER_INPUT: the words between <USER_REQUEST> and </USER_REQUEST>, or the whole text."""
    text = _text(content)
    start = text.find(_USER_OPEN)
    if start < 0:
        return text
    start += len(_USER_OPEN)
    end = text.find(_USER_CLOSE, start)
    if end < 0:
        end = text.find(_META_OPEN, start)
    if end < 0:
        end = len(text)
    return text[start:end].strip()


def _system_user_text(content) -> str:
    """A sender=system [Message] line's content= words, or '' for any other SYSTEM_MESSAGE."""
    text = _text(content)
    marker = text.find(_SYSTEM_MARK)
    if marker < 0:
        return ""
    content_at = text.find("content=", marker)
    if content_at < 0:
        return ""
    if "sender=system" not in text[marker:content_at]:
        return ""
    value = text[content_at + len("content="):]
    end = value.find(_SYSTEM_END)
    if end >= 0:
        value = value[:end]
    return value.strip()


def _row_value(row, name: str):
    try:
        return row[name]
    except (KeyError, IndexError):
        return None


def _log_once(what: str, reason: str) -> None:
    day = time.strftime("%Y%m%d")
    key = (what, day)
    with _LOCK:
        if key in _LOGGED:
            return
        _LOGGED.add(key)
    writer = _LOG_WRITER[0]
    if not callable(writer):
        return
    try:
        writer(f"Antigravity：{what}（{_one_line(reason, 200)}）")
    except Exception:
        pass


def _folder_of(value) -> str:
    """The first workspace_uris entry as a folder path, '' when there is none."""
    text = (value or "").strip()
    if not text:
        return ""
    try:
        found = json.loads(text)
    except ValueError:
        return ""
    if not isinstance(found, list) or not found or not isinstance(found[0], str):
        return ""
    uri = unquote(found[0].strip())
    if uri.startswith("file:///"):
        path = uri[8:]
    elif uri.startswith("file://"):
        rest = uri[7:]
        path = "\\\\" + rest.replace("/", "\\") if rest and not rest.startswith("/") else rest.lstrip("/")
    elif uri.startswith("file:"):
        path = uri[5:].lstrip("/")
    else:
        path = uri
    return path.replace("/", "\\")


def _status_of(value) -> str:
    return {"CASCADE_RUN_STATUS_RUNNING": "running",
            "CASCADE_RUN_STATUS_IDLE": "idle"}.get(str(value or ""), "unknown")


def _title_of(row) -> str:
    title = _one_line(_user_request_text(_row_value(row, "title")), 120)
    if title:
        return title
    preview = _one_line(_user_request_text(_row_value(row, "preview")), 40)
    return preview or TITLE_FALLBACK


def _proto_fields(data):
    """Collect length-delimited fields, skipping the other common wire types."""
    if not isinstance(data, bytes):
        return {}
    pos = 0

    def varint():
        nonlocal pos
        value = 0
        for shift in range(0, 70, 7):
            byte = data[pos]
            pos += 1
            value |= (byte & 127) << shift
            if byte < 128:
                return value
        raise ValueError

    fields = {}
    try:
        while pos < len(data):
            tag = varint()
            number, wire = divmod(tag, 8)
            if not number:
                return {}
            if wire == 0:
                varint()
            elif wire == 2:
                size = varint()
                if size > len(data) - pos:
                    return {}
                fields[number] = data[pos:pos + size]
                pos += size
            elif wire in (1, 5):
                pos += 8 if wire == 1 else 4
            else:
                return {}
    except (IndexError, ValueError):
        return {}
    return fields if pos == len(data) else {}


def _proto_text(fields, key):
    try:
        return fields.get(key, b"").decode().strip()
    except UnicodeError:
        return ""


def _item_of(row) -> dict:
    conv_id = str(_row_value(row, "conversation_id") or "").strip()
    preview = _one_line(_user_request_text(_row_value(row, "preview")), PREVIEW_LIMIT)
    folder = _folder_of(_row_value(row, "workspace_uris"))
    status = _status_of(_row_value(row, "status"))
    modified = _millis(_row_value(row, "last_modified_time"))
    started = _seconds(_row_value(row, "last_user_input_time"))
    ended = modified // 1000 if status != "running" else 0
    summary = _proto_fields(_row_value(row, "raw_summary"))
    meta = _proto_fields(summary.get(17))
    workflow = _proto_fields(_proto_fields(meta.get(12)).get(1))
    direct = _proto_text(meta, 5)
    agent_name = str(_row_value(row, "agent_name") or "").strip()
    parent_id = str(_row_value(row, "parent_conversation_id") or "").strip()
    candidates = (parent_id, direct,
                  _proto_text(workflow, 1), _proto_text(meta, 6))
    parent = next((v for v in candidates if v and v != conv_id), "")
    child_hint = agent_name or direct or parent_id
    try:
        depth = int(_row_value(row, "nesting_depth") or 0)
    except (TypeError, ValueError):
        depth = 0
    if parent or child_hint or depth > 0:
        title = (_one_line(_proto_text(_proto_fields(meta.get(8)), 2), 120) or
                 _one_line(_user_request_text(_row_value(row, "title")), 120) or
                 _one_line(_proto_text(summary, 1), 120) or preview[:40] or agent_name or "子智能体")
    else:
        title = _title_of(row)
    return {
        "app": "antigravity",
        "id": conv_id,
        "title": title,
        "preview": preview or title,
        "folder": Path(folder).name if folder else "",
        "cwd": folder,
        "updated": modified,
        "created": 0,
        "pinned": False,
        "status": status,
        "turn_started": started,
        "turn_ended": ended,
        "step": "",
        # Private: which rows the list leaves out (children, losing battles).
        "_nesting_depth": depth,
        "_root_id": _proto_text(meta, 6),
        "_parent_id": parent,
        "_child_hint": child_hint,
        "_battle_id": _row_value(row, "battle_id"),
        "_winning_id": _row_value(row, "winning_conversation_id"),
    }


# ---------------------------------------------------------------- the list


def _stamp() -> tuple:
    found = []
    for path in (_db_path(), Path(str(_db_path()) + "-wal")):
        try:
            stat = path.stat()
            found.append((stat.st_mtime_ns, stat.st_size))
        except OSError:
            found.append(None)
    return tuple(found)


def _read_rows() -> list[dict]:
    path = _db_path()
    if not path.is_file():
        return []
    con = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True, timeout=1)
    con.row_factory = sqlite3.Row
    try:
        return [_item_of(row) for row in con.execute("SELECT * FROM conversation_summaries")]
    finally:
        con.close()


def _read_one_row(conv_id: str) -> dict | None:
    path = _db_path()
    if not path.is_file():
        return None
    con = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True, timeout=1)
    con.row_factory = sqlite3.Row
    try:
        row = con.execute(
            "SELECT * FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
            (conv_id,),
        ).fetchone()
        return _item_of(row) if row is not None else None
    finally:
        con.close()


def _all_rows(fresh: bool = False) -> list[dict]:
    path = str(_db_path())
    stamp = _stamp()
    now = _now()
    with _LOCK:
        hit = _LIST_CACHE
        if (hit["rows"] is not None and hit["path"] == path and not fresh
                and (hit["stamp"] == stamp or now - hit["at"] < LIST_SECONDS)):
            return [dict(row) for row in hit["rows"]]
    try:
        rows = _read_rows()
    except Exception as exc:
        _log_once("对话列表读不到", f"{type(exc).__name__}: {str(exc).splitlines()[0][:160] if str(exc) else ''}")
        rows = []
        with _LOCK:
            if _LIST_CACHE["rows"] is not None and _LIST_CACHE["path"] == path and _LIST_CACHE["stamp"] == stamp:
                return [dict(row) for row in _LIST_CACHE["rows"]]
    by_id = {row["id"]: row for row in rows if row.get("id")}
    with _LOCK:
        _LIST_CACHE.update(path=path, stamp=stamp, at=now, rows=rows, by_id=by_id)
    return [dict(row) for row in rows]


def _is_child(row: dict) -> bool:
    return row["_nesting_depth"] > 0 or bool(row["_child_hint"] or row["_parent_id"])


def _top_level(rows: list[dict]) -> list[dict]:
    found = []
    for row in rows:
        if _is_child(row):
            continue
        battle = str(row.get("_battle_id") or "").strip()
        winning = str(row.get("_winning_id") or "").strip()
        if battle and winning and winning != row.get("id"):
            continue
        found.append(row)
    return found


def _grouped_rows():
    rows = _all_rows()
    roots = {row["id"]: row for row in _top_level(rows)}
    parents = {row["id"]: row["_parent_id"] for row in rows if _is_child(row)}
    grouped = {}
    for row in rows:
        if row["id"] in parents:
            root = root_parent(row["id"], roots, parents)
            if not root and row["_root_id"] in roots:
                root = row["_root_id"]
            if root:
                kid = child_row(_listed(row) | dict(kind="subagent", parent=root, readable=True))
                grouped.setdefault(root, []).append(kid)
    return [attach_children(row, grouped.get(tid, [])) for tid, row in roots.items()]


def _trim(row: dict) -> dict:
    """The public shape: the list keeps its private keys out of the phone's data."""
    return {key: value for key, value in row.items() if not key.startswith("_")}


def _tail_lines(path: Path, nbytes: int = TAIL_BYTES) -> list[bytes]:
    try:
        with path.open("rb") as file:
            file.seek(0, 2)
            size = file.tell()
            start = max(0, size - nbytes)
            file.seek(start)
            data = file.read()
    except OSError:
        return []
    if start and data:
        cut = data.find(b"\n")
        data = data[cut + 1:] if cut >= 0 else b""
    return data.splitlines()


def _last_tool_name(path: Path) -> str:
    for raw in reversed(_tail_lines(path)):
        if not raw.strip():
            continue
        try:
            record = json.loads(raw)
        except (ValueError, UnicodeError):
            continue
        calls = record.get("tool_calls") if isinstance(record, dict) else None
        if not isinstance(calls, list):
            continue
        for call in reversed(calls):
            if isinstance(call, dict) and _text(call.get("name")):
                return _text(call.get("name"))
    return ""


def _last_record_type(path: Path) -> str:
    """The newest step's type, skipping Antigravity's own bookkeeping messages."""
    for raw in reversed(_tail_lines(path)):
        if not raw.strip():
            continue
        try:
            record = json.loads(raw)
        except (ValueError, UnicodeError):
            continue
        if not isinstance(record, dict):
            continue
        kind = _text(record.get("type"))
        if kind == "SYSTEM_MESSAGE":
            continue
        return kind
    return ""


def _ends_in_question(path: Path) -> bool:
    """An unresolved transcript call warrants a native check, never an answer token."""
    for raw in reversed(_tail_lines(path)):
        try:
            row = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(row, dict) or row.get("type") == "SYSTEM_MESSAGE":
            continue
        if row.get("type") == "ASK_QUESTION":
            return row.get("status") == "WAITING"
        calls = row.get("tool_calls")
        return (row.get("type") == "PLANNER_RESPONSE" and isinstance(calls, list)
                and any(isinstance(c, dict) and c.get("name") == "ask_question" for c in calls))
    return False


# ---------------------------------------------------------------- one record's messages


def _media(record: dict) -> bool:
    value = record.get("media")
    return isinstance(value, (list, dict)) and bool(value)


def _question_history(args) -> dict:
    """The log stores questions as a JSON string and choices as strings.
    Keep a readable, non-interactive row after the native request closes."""
    try:
        if isinstance(args, str):
            args = json.loads(args)
        questions = args.get("questions") if isinstance(args, dict) else None
        if isinstance(questions, str):
            questions = json.loads(questions)
    except ValueError:
        questions = None
    sections = []
    if isinstance(questions, list):
        for index, question in enumerate(questions, 1):
            if not isinstance(question, dict) or not _text(question.get("question")):
                break
            title = _text(question["question"])
            if len(questions) > 1:
                title = f"第 {index} 题　{title}"
            if question.get("is_multi_select") is True or question.get("isMultiSelect") is True:
                title += "（可多选）"
            options = question.get("options", [])
            if not isinstance(options, list):
                break
            labels = [_text(o.get("text") if isinstance(o, dict) else o) for o in options]
            if not all(labels):
                break
            choices = "\n".join("- " + label.replace("\n", "\n  ") for label in labels)
            sections.append(title + ("\n\n" + choices if choices else ""))
        if sections and len(sections) == len(questions):
            return {"role": "assistant", "kind": "question", "text": "\n\n".join(sections)}
    return {"role": "event", "text": "Antigravity 提了问题，记录里没有完整题目。"}


def _tool_message(call: dict, status: str) -> dict | None:
    name = _text(call.get("name"))
    if not name:
        return None
    args = call.get("args")
    if name == "ask_question":
        return _question_history(args)
    if name == "update_steps":
        import chats
        if isinstance(args, str):
            try:
                args = json.loads(args)
            except ValueError:
                return None
        steps = args.get("steps") if isinstance(args, dict) else None
        if not isinstance(steps, list):
            return None
        statuses = {"done": "completed", "in_progress": "in_progress", "skipped": "skipped",
                    "cancelled": "skipped", "failed": "failed", "error": "failed"}
        items = [{"text": step["title"], "status": statuses.get(str(step.get("status")), "pending")}
                 for step in steps if isinstance(step, dict) and isinstance(step.get("title"), str)]
        return chats.plan_card(items) if items else None
    value = ""
    if isinstance(args, dict):
        # A command says what it does in its own one-line summary when Antigravity records one.
        if name == "run_command" and isinstance(args.get("toolSummary"), str) and args["toolSummary"].strip():
            value = _one_line(args["toolSummary"])
        else:
            for key in ARG_KEYS:
                if isinstance(args.get(key), str) and args[key].strip():
                    value = _one_line(args[key])
                    break
    elif isinstance(args, str):
        value = _one_line(args)
    text = f"{name}：{value}" if value else name
    message = {"role": "tool", "text": text, "activity_title": text}
    if status == "ERROR":
        message["tool_status"] = "failed"
    return message


def _is_structured(value) -> bool:
    """A finish result handed back to a program: an object, an array, or cut JSON text that starts like one."""
    if isinstance(value, (dict, list)):
        return True
    return isinstance(value, str) and value.lstrip().startswith(("{", "["))


def _plain_result(value) -> str:
    """A finish result written for a person; '' for a structured one."""
    if not isinstance(value, str) or _is_structured(value):
        return ""
    return value


def _finish_value(calls):
    """The finish call's result, whatever its shape, or None when this list has no finish call."""
    for call in calls or []:
        if isinstance(call, dict) and _text(call.get("name")) == "finish":
            args = call.get("args")
            if isinstance(args, dict):
                return args.get("result")
            return None
    return None


def _finish_result(calls) -> str:
    """A finish result written for a person, '' when it is structured or absent."""
    return _plain_result(_finish_value(calls))


def _parse_jsonl_chunk(chunk: bytes) -> tuple[list[dict], int]:
    """Parse complete newline-terminated lines from chunk; return (raw_messages, consumed_bytes)."""
    last_nl = chunk.rfind(b"\n")
    if last_nl < 0:
        return [], 0
    consumed = last_nl + 1
    out: list[dict] = []
    for raw in chunk[:consumed].splitlines():
        if not raw.strip():
            continue
        try:
            record = json.loads(raw)
        except (ValueError, UnicodeError):
            continue
        if isinstance(record, dict):
            out.extend(_records_one(record))
    return out, consumed


def _finalize_records(raw_messages: list[dict], hide_warm_up: bool) -> list[dict]:
    messages = [dict(m) for m in raw_messages]
    if hide_warm_up:
        _hide_warm_up(messages)
    _number_messages(messages)
    return messages


def _records(path: Path, hide_warm_up: bool = True) -> list[dict]:
    """Every step of the transcript, in file order; append-only updates parse only new lines."""
    try:
        stat = path.stat()
    except OSError:
        return []
    key = f"{path}|{int(hide_warm_up)}"
    with _LOCK:
        hit = _MESSAGE_CACHE.get(key)
        if hit and hit[0] == stat.st_size and hit[1] == stat.st_mtime_ns:
            return hit[2]
        prev = hit if hit and len(hit) == 7 else None

    try:
        with path.open("rb") as file:
            head = file.read(256)
            resume = prev is not None and stat.st_size >= prev[3] > 0 and head[:len(prev[4])] == prev[4]
            if resume:
                file.seek(prev[3] - len(prev[6]))
                resume = file.read(len(prev[6])) == prev[6]
            if resume:
                file.seek(prev[3])
                tail = file.read()
                if not tail:
                    messages = prev[2]
                    with _LOCK:
                        _MESSAGE_CACHE[key] = (stat.st_size, stat.st_mtime_ns, messages, prev[3], prev[4], prev[5], prev[6])
                    return messages
                added, consumed = _parse_jsonl_chunk(tail)
                raw_all = prev[5] + added
                consumed_offset = prev[3] + consumed
            else:
                file.seek(0)
                body = file.read()
                if body and not body.endswith(b"\n"):
                    body_nl = body + b"\n"
                    raw_all, _ = _parse_jsonl_chunk(body_nl)
                    consumed_offset = len(body) if body.rfind(b"\n") < 0 else (body.rfind(b"\n") + 1)
                    # Include trailing line without newline on full read so small single-line test fixtures work.
                    last_nl = body.rfind(b"\n")
                    raw_all = []
                    for raw in body.splitlines():
                        if not raw.strip():
                            continue
                        try:
                            rec = json.loads(raw)
                        except (ValueError, UnicodeError):
                            continue
                        if isinstance(rec, dict):
                            raw_all.extend(_records_one(rec))
                    consumed_offset = last_nl + 1 if last_nl >= 0 and body.endswith(b"\n") else 0
                else:
                    raw_all, consumed_offset = _parse_jsonl_chunk(body)
            check_from = max(0, consumed_offset - TAIL_CHECK_BYTES)
            file.seek(check_from)
            tail_check = file.read(consumed_offset - check_from)
    except OSError:
        return []

    messages = _finalize_records(raw_all, hide_warm_up)
    with _LOCK:
        if key in _MESSAGE_CACHE:
            _MESSAGE_CACHE.pop(key, None)
        elif len(_MESSAGE_CACHE) >= CACHE_LIMIT:
            for old in list(_MESSAGE_CACHE)[:len(_MESSAGE_CACHE) - CACHE_LIMIT + 1]:
                _MESSAGE_CACHE.pop(old, None)
        _MESSAGE_CACHE[key] = (stat.st_size, stat.st_mtime_ns, messages, consumed_offset, head, raw_all, tail_check)
    return messages


def _record_tool(call, status, cut_fields, record, index):
    if call.get("name") == "ask_question" and "tool_calls" in cut_fields:
        return {**_question_history(call.get("args")), "_question_index": index, "_step": record.get("step_index")}
    if call.get("name") == "update_steps" and "tool_calls" in cut_fields:
        return {"role": "plan", "items": [], "text": "清单（内容被截断）",
                "_plan_index": index, "_step": record.get("step_index")}
    return _tool_message(call, status)


def _records_one(record: dict) -> list[dict]:
    kind = _text(record.get("type"))
    status = _text(record.get("status"))
    time_text = _iso(record.get("created_at"))
    content = _text(record.get("content"))
    cut = record.get("truncated_fields")
    cut_fields = {str(value) for value in cut} if isinstance(cut, list) else set()
    picture = _media(record) and "[图片]" not in content
    picture_text = ("\n[图片]" if content else "[图片]") if picture else ""

    if kind == "USER_INPUT":
        shown = _user_request_text(content)
        text = shown + picture_text
        if not text:
            return []
        message = {"role": "user", "text": text, "time": time_text}
        if picture:
            message["_picture"] = True
        if "content" in cut_fields:
            message["_truncated"] = True
            message["_step"] = record.get("step_index")
        return [message]

    if kind == "SYSTEM_MESSAGE":
        # The old agentapi send-message path wrote the user's words as sender=system: show those words as
        # the user's message. Every other SYSTEM_MESSAGE (background notices) stays out of the conversation.
        shown = _system_user_text(content)
        if not shown:
            return []
        message = {"role": "user", "text": shown + picture_text, "time": time_text,
                   "_system_user": True}
        if "content" in cut_fields:
            message["_truncated"] = True
            message["_step"] = record.get("step_index")
        return [message]

    if kind == "PLANNER_RESPONSE":
        # Antigravity puts its answers and its tool calls on this same line: the words first, then each call.
        found = []
        if content:
            message = {"role": "assistant", "text": content + picture_text, "time": time_text}
            if picture:
                message["_picture"] = True
            if "content" in cut_fields:
                message["_truncated"] = True
                message["_step"] = record.get("step_index")
            found.append(message)
        calls = record.get("tool_calls")
        if isinstance(calls, list):
            for index, call in enumerate(calls):
                if not isinstance(call, dict):
                    continue
                if _text(call.get("name")) == "finish":
                    # A structured result goes back to a program, not to a person: one step, never the JSON.
                    value = _finish_value([call])
                    if _is_structured(value):
                        message = {"role": "tool", "text": "finish：交回了结构化结果",
                                   "activity_title": "finish：交回了结构化结果", "time": time_text}
                        found.append(message)
                        continue
                    result = _plain_result(value)
                    if result:
                        message = {"role": "assistant", "text": result, "time": time_text}
                        if "tool_calls" in cut_fields:
                            message["_finish_cut"] = True
                            message["_step"] = record.get("step_index")
                        found.append(message)
                    continue
                message = _record_tool(call, status, cut_fields, record, index)
                if message:
                    message["time"] = time_text
                    found.append(message)
        return found

    if kind == "GENERIC":
        # GENERIC is the tool's output. It is never an answer; only a future format's tool calls are steps.
        calls = record.get("tool_calls")
        if isinstance(calls, list) and calls:
            found = []
            for index, call in enumerate(calls):
                if isinstance(call, dict):
                    message = _record_tool(call, status, cut_fields, record, index)
                    if message:
                        message["time"] = time_text
                        found.append(message)
            return found
        return []

    if kind == "ERROR_MESSAGE":
        reason = _text(record.get("error")) or content
        text = "出错：" + (reason[:2000] if reason else "Antigravity 出错了")
        return [{"role": "event", "text": text, "time": time_text}]

    if kind == "CHECKPOINT":
        return []

    # An unknown type is shown as ordinary words when it has any; nothing else about it is guessed.
    if content:
        return [{"role": "assistant", "text": content, "time": time_text}]
    return []


def _normalise_message(text) -> str:
    """Whitespace runs become one space, so a wrapped or truncated record still compares with what we sent."""
    return " ".join(str(text or "").split())


def _same_start(record_text, wanted) -> bool:
    """Whether the record's message begins with what we sent (long sends compare their first 200 characters)."""
    head = _normalise_message(wanted)
    got = _normalise_message(record_text)
    if not head:
        return False
    if len(head) >= 200:
        return got[:200] == head[:200]
    return got.startswith(head)


def _hide_warm_up(messages: list[dict]) -> None:
    """A new conversation starts with our fixed warm-up and its one answer: hide just that pair."""
    if not messages:
        return
    first = messages[0]
    if first.get("role") != "user" or _text(first.get("text")) != WARM_UP:
        return
    del messages[0]
    if messages and messages[0].get("role") in ("assistant", "tool"):
        del messages[0]


def _number_messages(messages: list[dict]) -> list[dict]:
    seen: dict[str, int] = {}
    for message in messages:
        identity = json.dumps([message.get("time"), message.get("role"), message.get("text")],
                              ensure_ascii=False)
        digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]
        seen[digest] = seen.get(digest, 0) + 1
        message["id"] = f"{digest}:{seen[digest]}"
    return messages


def _full_records(path: Path, steps: set[int]) -> dict:
    """The full content and tool calls of these steps from transcript_full.jsonl; only those steps are kept."""
    try:
        stat = path.stat()
    except OSError:
        return {}
    key = str(path)
    with _LOCK:
        hit = _FULL_CACHE.get(key)
        prev_offset, prev_head, offsets, cached_vals, prev_tail = hit if (hit and len(hit) == 5) else (0, b"", {}, {}, b"")

    found: dict[int, dict] = {}
    try:
        with path.open("rb") as file:
            head = file.read(256)
            resume = prev_offset > 0 and stat.st_size >= prev_offset and head[:len(prev_head)] == prev_head
            if resume:
                file.seek(prev_offset - len(prev_tail))
                resume = file.read(len(prev_tail)) == prev_tail
            if resume:
                offsets = dict(offsets)
                cached_vals = dict(cached_vals)
                file.seek(prev_offset)
            else:
                offsets = {}
                cached_vals = {}
                file.seek(0)
            complete_end = file.tell()
            while True:
                line_pos = file.tell()
                raw = file.readline()
                if not raw:
                    break
                if raw.endswith(b"\n"):
                    complete_end = line_pos + len(raw)
                if not raw.strip():
                    continue
                try:
                    record = json.loads(raw)
                except (ValueError, UnicodeError):
                    continue
                if isinstance(record, dict):
                    index = record.get("step_index")
                    if isinstance(index, int):
                        offsets[index] = (line_pos, len(raw))
                        if index in steps:
                            content = record.get("content")
                            calls = record.get("tool_calls")
                            cached_vals[index] = {
                                "content": content if isinstance(content, str) else None,
                                "tool_calls": calls if isinstance(calls, list) else None,
                            }
            new_offset = complete_end
            check_from = max(0, new_offset - TAIL_CHECK_BYTES)
            file.seek(check_from)
            tail_check = file.read(new_offset - check_from)
            for idx in steps:
                if idx in cached_vals:
                    found[idx] = cached_vals[idx]
                elif idx in offsets:
                    off, length = offsets[idx]
                    file.seek(off)
                    raw = file.read(length)
                    try:
                        record = json.loads(raw)
                    except (ValueError, UnicodeError):
                        continue
                    if isinstance(record, dict):
                        content = record.get("content")
                        calls = record.get("tool_calls")
                        val = {
                            "content": content if isinstance(content, str) else None,
                            "tool_calls": calls if isinstance(calls, list) else None,
                        }
                        found[idx] = val
                        if len(cached_vals) < 64:
                            cached_vals[idx] = val
    except OSError:
        return {}
    with _LOCK:
        if key in _FULL_CACHE:
            _FULL_CACHE.pop(key, None)
        elif len(_FULL_CACHE) >= FULL_CACHE_LIMIT:
            for old in list(_FULL_CACHE)[:len(_FULL_CACHE) - FULL_CACHE_LIMIT + 1]:
                _FULL_CACHE.pop(old, None)
        _FULL_CACHE[key] = (new_offset, head, offsets, cached_vals, tail_check)
    return found


def _fill_cut(messages: list[dict], conv_id: str) -> None:
    steps = set()
    for message in messages:
        if (message.get("_truncated") or message.get("_finish_cut") or "_plan_index" in message
                or "_question_index" in message) and isinstance(message.get("_step"), int):
            steps.add(message["_step"])
    if not steps:
        return
    full = _full_records(_full_path(conv_id), steps)
    for message in messages:
        record = full.get(message.get("_step")) if isinstance(message.get("_step"), int) else None
        if not record:
            continue
        if "_plan_index" in message or "_question_index" in message:
            calls = record.get("tool_calls") or []
            index = message.get("_plan_index", message.get("_question_index"))
            expected = "update_steps" if "_plan_index" in message else "ask_question"
            if index < len(calls) and isinstance(calls[index], dict) and calls[index].get("name") == expected:
                card = _tool_message(calls[index], "")
                if card and (expected != "ask_question" or card.get("kind") == "question"):
                    message.update(card)
        if message.get("_truncated"):
            content = record.get("content")
            if content is not None:
                if message.get("role") == "user":
                    shown = (_system_user_text(content) if message.get("_system_user")
                             else _user_request_text(content))
                else:
                    shown = content
                message["text"] = shown + ("\n[图片]" if message.get("_picture") else "")
        if message.get("_finish_cut"):
            result = _finish_result(record.get("tool_calls") or [])
            if result:
                message["text"] = result


# ---------------------------------------------------------------- the app's local service
#
# Same interface as the user's ag.py: find the live language server through its hub file, then either
# POST to its Connect service or run `language_server.exe agentapi`. The CSRF token only ever travels
# in the request header / child environment, both to localhost; it is never logged or returned.


def _daemon_dir() -> Path:
    return _root() / "daemon"


def _alive(pid: int) -> bool:
    """Whether that process is running (ag.py's rule: OpenProcess + GetExitCodeProcess == 259)."""
    if pid <= 0:
        return False
    try:
        kernel32 = ctypes.windll.kernel32
    except AttributeError:  # not Windows (the service itself only runs on Windows)
        try:
            os.kill(pid, 0)
        except OSError:
            return False
        return True
    handle = kernel32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not handle:
        return False
    try:
        code = ctypes.c_ulong()
        ok = kernel32.GetExitCodeProcess(handle, ctypes.byref(code))
        return bool(ok) and code.value == 259  # STILL_ACTIVE
    finally:
        kernel32.CloseHandle(handle)


def _read_hub() -> dict | None:
    """The newest hub file whose language server is still running; None when Antigravity is not open."""
    folder = _daemon_dir()
    if not folder.is_dir():
        return None
    try:
        paths = sorted(folder.glob("hub_*.json"), key=lambda path: path.stat().st_mtime, reverse=True)
    except OSError:
        return None
    for path in paths:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict):
            continue
        try:
            pid = int(data.get("pid") or 0)
        except (TypeError, ValueError):
            continue
        if _alive(pid) and data.get("httpPort") and data.get("csrfToken"):
            return {"pid": pid, "httpPort": data["httpPort"], "csrfToken": data["csrfToken"]}
    return None


def _hub(max_age: float = HUB_SECONDS) -> dict | None:
    """The live language server, kept [max_age] seconds (0 reads it again now)."""
    now = _now()
    with _LOCK:
        hit = _HUB_CACHE
        if hit["at"] and now - hit["at"] < max_age:
            return hit["data"]
    data = _read_hub()
    with _LOCK:
        _HUB_CACHE.update(at=now, data=data)
    return data


def _safe(text, token) -> str:
    """A message that can be logged or returned: the token is never in it."""
    value = str(text or "")
    return value.replace(str(token), "***") if token else value


def _rpc(method: str, body: dict, timeout: float = WAITING_TIMEOUT) -> dict:
    """One POST to the app's own Connect service on localhost."""
    data = _hub(0)
    if data is None:
        raise ControlError(NOT_OPEN, 409)
    # AG listens on IPv4. On Windows resolving localhost to ::1 first adds ~2s per poll.
    url = f"http://127.0.0.1:{data['httpPort']}/{SERVICE}/{method}"
    request = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), method="POST", headers={
        "Content-Type": "application/json", "Connect-Protocol-Version": "1",
        "x-codeium-csrf-token": str(data["csrfToken"])})
    try:
        local = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with local.open(request, timeout=timeout) as response:
            raw = response.read()
    except urllib.error.HTTPError as exc:
        raise ControlError(f"Antigravity 没接受这次请求（HTTP {exc.code}）", 502) from None
    except (urllib.error.URLError, OSError):
        raise ControlError("连不上电脑上的 Antigravity，请打开它再试", 502) from None
    try:
        return json.loads(raw or b"{}")
    except ValueError:
        raise ControlError("Antigravity 的回答看不懂", 502) from None


# ---------------------------------------------------------------- usage: the app's own quota summary


def _reset_seconds(value):
    """resetTime ("2026-11-30T20:03:35Z") as Unix seconds; None when it did not come."""
    if not value:
        return None
    try:
        return int(datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp())
    except (TypeError, ValueError):
        return None


def _quota_windows(reply) -> list[dict]:
    """One RetrieveUserQuotaSummary answer as the windows the phone shows: the groups in the app's order, the
    five-hour window before the week inside each group. Only what the phone reads is kept (no bucket ids or
    descriptions)."""
    import usage_limits
    response = reply.get("response") if isinstance(reply, dict) else None
    if not isinstance(response, dict):
        raise ValueError("读不懂它回的用量")
    windows = []
    groups = response.get("groups")
    for group in groups if isinstance(groups, list) else []:
        if not isinstance(group, dict):
            continue
        name = _one_line(group.get("displayName"), 40)
        name = QUOTA_GROUPS.get(name, name) or "Antigravity"
        found = []
        for index, bucket in enumerate(group.get("buckets") or []):
            if not isinstance(bucket, dict):
                continue
            remaining = bucket.get("remainingFraction")
            if not isinstance(remaining, (int, float)) or isinstance(remaining, bool):
                continue  # no fraction left: the bucket says nothing the phone can show
            kind = str(bucket.get("window") or "")
            window = usage_limits.usage_window(QUOTA_MINUTES.get(kind, 0), (1 - remaining) * 100,
                                               _reset_seconds(bucket.get("resetTime")))
            window["name"] = f"{name} · {window['name']}"
            found.append((QUOTA_ORDER.get(window["kind"], 2), index, window))
        found.sort(key=lambda row: (row[0], row[1]))
        windows += [row[2] for row in found]
    return windows


def _quota_snapshot(reply) -> dict:
    return {"available": True, "source": "live", "as_of": int(time.time() * 1000),
            "windows": _quota_windows(reply)}


def _quota_reason(exc: ControlError) -> str:
    if exc.status == 409:
        return "Antigravity 没有打开，读不到用量"
    return "读 Antigravity 用量没成功：" + _one_line(str(exc), 120)


def _language_server() -> Path:
    """Where the app puts the program that has the agentapi command."""
    import machines
    return (Path(machines.LOCALAPPDATA) / "Programs" / "Antigravity"
            / "resources" / "bin" / "language_server.exe")


def _run_language_server(exe, args: list[str], env: dict, timeout: float):
    """Run `language_server.exe agentapi …` (tests replace this function, never the real program)."""
    return subprocess.run([str(exe), "agentapi", *args], env=env, capture_output=True, text=True,
                          encoding="utf-8", errors="replace", timeout=timeout)


def _agentapi(args: list[str], data: dict, timeout: float = SEND_TIMEOUT, project: str = "") -> dict:
    """One agentapi command; its output is JSON and an error field or a non-zero exit is a failure."""
    env = dict(os.environ)
    env["ANTIGRAVITY_LS_ADDRESS"] = f"localhost:{data['httpPort']}"
    env["ANTIGRAVITY_CSRF_TOKEN"] = str(data["csrfToken"])
    # Do not inherit the session that launched Teleply when the user chose No Project.
    env.pop("GEMINI_DEFAULT_PROJECT", None)
    env.pop("ANTIGRAVITY_PROJECT_ID", None)
    if project:
        env["ANTIGRAVITY_PROJECT_ID"] = str(project)
    try:
        done = _run_language_server(_language_server(), list(args), env, timeout)
    except subprocess.TimeoutExpired:
        raise ControlError("Antigravity 没有回应（超时），请到电脑上看看", 502) from None
    except OSError:
        raise ControlError("找不到 Antigravity 的程序，可能没装好", 502) from None
    text = (getattr(done, "stdout", "") or "").strip() or (getattr(done, "stderr", "") or "").strip()
    try:
        parsed = json.loads(text)
    except ValueError:
        raise ControlError(_safe("Antigravity 的回答看不懂：" + text[:200], data["csrfToken"]), 502) from None
    if getattr(done, "returncode", 1) != 0 or (isinstance(parsed, dict) and parsed.get("error")):
        reason = parsed.get("error") if isinstance(parsed, dict) else ""
        raise ControlError(_safe("Antigravity 没做成：" + str(reason or text[:200]), data["csrfToken"]), 502) from None
    return parsed if isinstance(parsed, dict) else {}


def _question_step(spec: dict, trajectory: str, index: int) -> dict | None:
    """Keep all questions in native order. A partial card would answer the wrong entries."""
    entries = spec.get("questions")
    if not trajectory or index < 0 or not isinstance(entries, list) or not entries:
        return None
    questions = []
    for entry in entries:
        if not isinstance(entry, dict) or not _text(entry.get("question")):
            return None
        if entry.get("selectedOptionIds") or entry.get("writeInResponse") or entry.get("skipped"):
            return None
        options = entry.get("options", [])
        if not isinstance(options, list) or not isinstance(entry.get("isMultiSelect", False), bool):
            return None
        ids = set()
        for option in options:
            if not isinstance(option, dict) or not _text(option.get("id")) or not _text(option.get("text")):
                return None
            if option["id"] in ids:
                return None
            ids.add(option["id"])
        question = {"question": entry["question"], "options": options}
        if entry.get("isMultiSelect"):
            question["isMultiSelect"] = True
        questions.append(question)
    # The same step can be revised while the user has a draft open.
    revision = hashlib.sha256(json.dumps(questions, sort_keys=True).encode()).hexdigest()[:20]
    return {"trajectory_id": trajectory, "step_index": index, "questions": questions, "revision": revision}


def _question_options(entry: dict) -> dict[str, str]:
    # Generic cards send visible labels. Keep even identically worded options individually selectable.
    labels = {}
    for option in entry["options"]:
        text = label = option["text"]
        suffix = 2
        while label in labels:
            label = f"{text}（{suffix}）"
            suffix += 1
        labels[label] = option["id"]
    return labels


def _question_card(step: dict) -> dict:
    card_id = _card_id(step)
    questions = [{"id": f"{card_id}:{i}", "header": "", "question": entry["question"],
                  "options": [{"label": label} for label in _question_options(entry)],
                  "isOther": True, "isSecret": False, "isMultiple": entry.get("isMultiSelect", False)}
                 for i, entry in enumerate(step["questions"])]
    return {"id": card_id, "status": "pending", "kind": "question", "turn_id": step["trajectory_id"],
            "title": "Antigravity", "detail": "", "questions": questions,
            "answer_revision": step["revision"], "expires_at": 0}


def _question_responses(step: dict, answers: dict) -> list[dict]:
    card_id = _card_id(step)
    if not isinstance(answers, dict) or len(answers) != len(step["questions"]):
        raise ControlError("请答完所有问题再提交", 400)
    responses = []
    for i, entry in enumerate(step["questions"]):
        values = answers.get(f"{card_id}:{i}")
        if (not isinstance(values, list) or not values
                or not all(isinstance(v, str) and v.strip() for v in values)
                or len(set(values)) != len(values) or (len(values) > 1 and not entry.get("isMultiSelect"))):
            raise ControlError("请检查答案和选项后再提交", 400)
        options = _question_options(entry)
        # Native mobile cards can send a single write-in alongside checked options.
        selections = [options[v] for v in values if v in options]
        words = [v for v in values if v not in options]
        if len(words) > 1:
            raise ControlError("请将补充内容写在同一个答案里", 400)
        response = dict(entry)
        if selections:
            response["selectedOptionIds"] = selections
        if words:
            response["writeInResponse"] = words[0]
        responses.append(response)
    return responses


def _pending_steps(data: dict) -> list[dict]:
    """Outstanding permissions and question groups from GetCascadeTrajectorySteps."""
    found: list[dict] = []
    steps = data.get("steps") if isinstance(data, dict) else None
    for index, step in enumerate(steps or []):
        if not isinstance(step, dict) or step.get("status") != "CORTEX_STEP_STATUS_WAITING":
            continue
        interaction = step.get("requestedInteraction")
        interaction = interaction if isinstance(interaction, dict) else {}
        permission = interaction.get("permission")
        ask = interaction.get("askQuestion")
        if not interaction or (step.get("type") == "CORTEX_STEP_TYPE_ASK_QUESTION"
                               and not permission and not ask):
            ask = step.get("askQuestion")
        metadata = step.get("metadata")
        info = metadata.get("sourceTrajectoryStepInfo") if isinstance(metadata, dict) else None
        info = info if isinstance(info, dict) else {}
        step_index = info.get("stepIndex", index)
        try:
            step_index = int(step_index)
        except (TypeError, ValueError):
            step_index = index
        if isinstance(ask, dict):
            if step.get("completedInteractions"):
                continue
            question = _question_step(ask, _text(info.get("trajectoryId")), step_index)
            if question:
                found.append(question)
            continue
        if not isinstance(permission, dict):
            continue
        resource = permission.get("resource")
        resource = resource if isinstance(resource, dict) else {}
        found.append({"trajectory_id": _text(info.get("trajectoryId")), "step_index": step_index,
                      "action": _text(resource.get("action")), "target": _text(resource.get("target"))})
    return found


def _cached_waiting(conv_id: str, max_age: float) -> list[dict] | None:
    """Recent pending interactions, or None on a cache miss."""
    with _LOCK:
        hit = _WAITING_CACHE.get(conv_id)
        if hit and _now() - hit[0] < max_age:
            return [dict(step) for step in hit[1]]
    return None


def waiting_steps(conv_id: str, max_age: float = WAITING_SECONDS, fetch: bool = True) -> list[dict]:
    """This conversation's pending interactions.

    Read from the app at most once every [max_age] seconds; with [fetch] False only a cached answer is
    used (the list never reads for itself). A read failure counts as "no waiting steps" and is logged
    once a day, without the token.
    """
    conv_id = str(conv_id or "").strip()
    if not conv_id:
        return []
    cached = _cached_waiting(conv_id, max_age)
    if cached is not None:
        return cached
    if not fetch:
        return []
    try:
        steps = _pending_steps(_rpc("GetCascadeTrajectorySteps", {"cascadeId": conv_id}, timeout=WAITING_TIMEOUT))
    except ControlError as exc:
        _log_once("待处理卡片读不到", _one_line(f"{type(exc).__name__}: {exc}", 200))
        steps = []
    with _LOCK:
        if len(_WAITING_CACHE) >= 64:
            oldest = min(_WAITING_CACHE, key=lambda key: _WAITING_CACHE[key][0])
            _WAITING_CACHE.pop(oldest, None)
        _WAITING_CACHE[conv_id] = (_now(), steps)
    return [dict(step) for step in steps]


def _forget_waiting(conv_id: str) -> None:
    with _LOCK:
        _WAITING_CACHE.pop(str(conv_id or ""), None)


def _card_id(step: dict) -> str:
    if "questions" in step:
        return f"question:{step['trajectory_id']}:{step['step_index']}:{step['revision']}"
    return f"{step.get('trajectory_id', '')}:{step.get('step_index', 0)}"


def _card_detail(target: str) -> str:
    return target if len(target) <= DETAIL_LIMIT else target[:DETAIL_LIMIT - 1] + "…"


def _approval_card(step: dict) -> dict:
    action = str(step.get("action") or "")
    return {
        "id": _card_id(step),
        "status": "pending",
        "kind": "approval",
        "turn_id": str(step.get("trajectory_id") or ""),
        "title": APPROVAL_TITLES.get(action, "Antigravity 等你批准"),
        "detail": _card_detail(str(step.get("target") or "")),
        "questions": [{
            "id": "decision",
            "header": "",
            "question": APPROVAL_QUESTIONS.get(action, "允许这一步吗？"),
            "options": [dict(option) for option in APPROVAL_OPTIONS],
            "isOther": False,
            "isSecret": False,
            "isMultiple": False,
        }],
        "answer_revision": "",
        "expires_at": 0,
    }


def _waiting_cards(conv_id: str, *, fresh: bool = False) -> list[dict]:
    steps = waiting_steps(conv_id, max_age=0) if fresh else waiting_steps(conv_id)
    return [_question_card(step) if "questions" in step else _approval_card(step) for step in steps]


def _listed(row: dict) -> dict:
    """A public list row: a running one says waiting only when a recent read saw a pending step."""
    item = _trim(row)
    if item.get("status") in ("running", "waiting"):
        pending = _cached_waiting(str(item.get("id") or ""), LIST_WAITING_SECONDS)
        item["status"] = "waiting" if pending else "running"
    return item


_SEND_LOCK = threading.Lock()


def _delivery_db():
    app_paths.DATA.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(app_paths.DATA / "antigravity-delivery.sqlite")
    db.row_factory = sqlite3.Row
    db.execute("""CREATE TABLE IF NOT EXISTS requests (
        rid TEXT PRIMARY KEY, tid TEXT NOT NULL, digest TEXT NOT NULL, text TEXT NOT NULL,
        offset INTEGER, sent REAL NOT NULL, strategy TEXT, state TEXT NOT NULL,
        result TEXT NOT NULL, status INTEGER NOT NULL DEFAULT 200, seen INTEGER NOT NULL DEFAULT 0
    )""")
    db.execute("CREATE TABLE IF NOT EXISTS model_choices (tid TEXT PRIMARY KEY, model TEXT, effort TEXT, enum TEXT)")
    return db


def _link_deliveries(tid, messages, page, start=0):
    """Recover client request ids omitted from Antigravity USER_INPUT records.

    The ledger stores the transcript length immediately before dispatch. Pair
    each accepted send with at most one subsequent user turn, never by a
    text match against the whole conversation. Work on page copies only.
    """
    if not any(m.get("role") == "user" for m in page):
        return
    path = app_paths.DATA / "antigravity-delivery.sqlite"
    if not path.is_file():
        return
    end = start + len(page)
    try:
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.15)) as db:
            rows = db.execute("""
                SELECT rid, offset, sent, text FROM requests
                WHERE tid=? AND offset>=0 AND offset<? AND state IN ('accepted','queued','dispatching')
                ORDER BY offset, sent, rowid
            """, (tid, end)).fetchall()
    except sqlite3.Error:
        return  # A missing/locked ledger must never prevent reading the chat.
    cursor = 0
    for rid, offset, sent, text in rows:
        if not isinstance(offset, int) or not rid or not text:
            continue
        cursor = max(offset, cursor)
        while cursor < end and messages[cursor].get("role") != "user":
            cursor += 1
        if cursor >= end:
            break
        m = page[cursor-start] if cursor >= start else messages[cursor]
        # Both timestamps come from this machine. Allow second precision and
        # delayed delivery, but never claim an unrelated resend hours later.
        at = _millis(m.get("time"))
        if not at or not -2000 <= at - sent * 1000 <= 300000:
            continue
        observed = str(m.get("text") or "").strip().replace("\r\n", "\n")
        expected = text.strip().replace("\r\n", "\n")
        if not expected or observed not in (expected, expected + "\n[图片]"):
            continue
        if cursor >= start and not m.get("client_request_id"):
            m["client_request_id"] = rid
        cursor += 1


def _digest(payload):
    fields = {key: payload.get(key) for key in ("id", "text", "attachments", "references", "intent")}
    return hashlib.sha256(json.dumps(fields, sort_keys=True).encode()).hexdigest()


def _previous(rid, digest):
    with closing(_delivery_db()) as db:
        row = db.execute("SELECT * FROM requests WHERE rid=?", (rid,)).fetchone()
    if row is None:
        return None
    if row["digest"] != digest:
        raise ControlError("请求编号已用于其他内容", 409)
    result = json.loads(row["result"])
    if row["state"] == "rejected":
        raise ControlError(result["error"], row["status"])
    # A row still "dispatching" (being handed over, or the desktop stopped mid-send) answers with that state: phones
    # show it as unconfirmed, never as 未接收, and it is never sent a second time.
    return result


def _log_delivery(state):
    writer = _LOG_WRITER[0]
    if callable(writer):
        try:
            writer(f"Antigravity：送达回执 {state}")
        except Exception:
            pass


def _trajectory_meta(conv_id: str, *, need_config: bool = False, need_enum: bool = False) -> tuple[dict, str]:
    """(this conversation's latest cascadeConfig, its latest model enum).

    need_config reads the config again on every call. When that read fails, a config read less than
    CONFIG_FRESH_SECONDS ago stands in; an older one does not, and {} comes back. Only a config that was really
    read is ever kept: a failed read leaves the kept one and its time as they were."""
    cid = str(conv_id)
    now = _now()
    with _LOCK:
        cached = _TRAJECTORY_META_CACHE.get(cid)
        if cached is not None:
            has_enum = bool(cached.get("enum")) or (now - cached.get("enum_at", 0.0) < 30.0)
            if not need_config and (not need_enum or has_enum):
                return {}, str(cached.get("enum") or "")

    cfg: dict | None = None
    found_enum = str(cached.get("enum") or "") if cached else ""

    if need_config:
        try:
            rep = _rpc("GetCascadeTrajectoryExecutorMetadatas", {"cascadeId": cid}, timeout=WAITING_TIMEOUT)
            em = rep.get("executorMetadata") or rep.get("executorMetadatas") or []
            latest = em[-1].get("cascadeConfig") if em and isinstance(em[-1], dict) else None
            if isinstance(latest, dict) and latest:
                cfg = latest
                if not found_enum:
                    found_enum = str(((cfg.get("plannerConfig") or {}).get("planModel")) or "")
        except Exception:
            pass

    if need_enum and not found_enum:
        try:
            rep = _rpc("GetCascadeTrajectoryGeneratorMetadata", {"cascadeId": cid, "includeMessages": False}, timeout=WAITING_TIMEOUT)
            gm = rep.get("generatorMetadata") or []
            if gm:
                last_gm = gm[-1] if isinstance(gm[-1], dict) else {}
                found_enum = str(
                    ((last_gm.get("chatModel") or {}).get("model"))
                    or ((last_gm.get("customMetadata") or {}).get("model_enum"))
                    or ""
                )
        except Exception:
            pass

    if (need_config and cfg is None) or (need_enum and not found_enum):
        try:
            reply = _rpc("GetCascadeTrajectory", {"cascadeId": cid}, timeout=WAITING_TIMEOUT)
            trajectory = reply.get("trajectory") or {}
            em = trajectory.get("executorMetadatas") or trajectory.get("executorMetadata") or []
            latest = em[-1].get("cascadeConfig") if em and isinstance(em[-1], dict) else None
            if need_config and cfg is None and isinstance(latest, dict) and latest:
                cfg = latest
            if not found_enum:
                gm = trajectory.get("generatorMetadata") or []
                gen_last = gm[-1] if gm and isinstance(gm[-1], dict) else {}
                exec_last = em[-1] if em and isinstance(em[-1], dict) else {}
                planner = ((exec_last.get("cascadeConfig") or {}).get("plannerConfig")) or {}
                found_enum = str(
                    ((gen_last.get("chatModel") or {}).get("model"))
                    or planner.get("planModel")
                    or ""
                )
        except Exception:
            pass

    with _LOCK:
        if len(_TRAJECTORY_META_CACHE) >= 128 and cid not in _TRAJECTORY_META_CACHE:
            _TRAJECTORY_META_CACHE.pop(next(iter(_TRAJECTORY_META_CACHE)), None)
        prev_entry = _TRAJECTORY_META_CACHE.get(cid) or {}
        _TRAJECTORY_META_CACHE[cid] = {
            "config": copy.deepcopy(cfg) if cfg is not None else prev_entry.get("config"),
            "config_at": now if cfg is not None else prev_entry.get("config_at", 0.0),
            "enum": found_enum or str(prev_entry.get("enum") or ""),
            "enum_at": now if (need_enum or found_enum) else prev_entry.get("enum_at", 0.0),
        }
        if need_config and cfg is None and now - prev_entry.get("config_at", 0.0) < CONFIG_FRESH_SECONDS:
            cfg = prev_entry.get("config")
    return copy.deepcopy(cfg or {}), found_enum


def _drop_path(config: dict, path: tuple) -> None:
    node = config
    for key in path[:-1]:
        if not isinstance(node, dict):
            return
        node = node.get(key)
    if path and isinstance(node, dict):
        node.pop(path[-1], None)


def _build_model_cascade_config(conv_id: str, enum: str, full: str = "") -> dict:
    base, _ = _trajectory_meta(str(conv_id), need_config=True, need_enum=False)
    if not base:
        raise ControlError(MODEL_CONFIG_UNREAD, 409)
    # Permission is never copied: the app works it out from the conversation's own preset for every run.
    for path in PERMISSION_PATHS:
        _drop_path(base, path)
    planner = base.setdefault("plannerConfig", {})
    if not isinstance(planner, dict):
        planner = base["plannerConfig"] = {}
    planner.update(planModel=enum, requestedModel={"model": enum})
    if full:
        planner["modelName"] = full
    with _LOCK:
        entry = _TRAJECTORY_META_CACHE.get(str(conv_id))
        if entry is not None:
            entry["enum"] = enum
            entry["enum_at"] = _now()
    return base


_SLASH_CACHE: dict[str, tuple[float, list[dict]]] = {}


def _slash_commands(conv_id: str) -> list[dict]:
    with _LOCK:
        cached = _SLASH_CACHE.get(conv_id)
        if cached and time.monotonic() - cached[0] < 30:
            return cached[1]
    try:
        rows = _rpc("GetSlashCommands", {"cascadeId": str(conv_id)}, timeout=20).get("commands")
    except Exception:
        return []
    commands = []
    for row in rows if isinstance(rows, list) else []:
        info = row.get("info") if isinstance(row, dict) else None
        name = info.get("name") if isinstance(info, dict) else None
        if isinstance(name, str) and name.strip():
            commands.append(row)
    with _LOCK:
        _SLASH_CACHE.pop(conv_id, None)
        if len(_SLASH_CACHE) >= 64:
            del _SLASH_CACHE[next(iter(_SLASH_CACHE))]
        _SLASH_CACHE[conv_id] = (time.monotonic(), commands)
    return commands


def _slash_plan(conv_id: str, text: str) -> tuple[dict, str] | None:
    parsed = composer_commands.parse(text)
    if parsed:
        command, words = parsed
        for row in _slash_commands(conv_id):
            if row["info"]["name"] == command[1:]:
                return row["info"], words
    return None


def _send_user_message(conv_id: str, text: str, media: list[dict] | None = None, strategy: str = "direct",
                       *, slash: tuple[dict, str] | None = None) -> dict:
    """The app's own send path: recorded as the user's real message, delivered on the next invocation of a running turn."""
    body: dict = {"cascadeId": str(conv_id), "items": [{"text": str(text)}]}
    if slash:
        info, words = slash
        body["items"] = [{"item": {"slashCommand": {"info": info}}}]
        if words:
            body["items"].append({"text": words})
    if LIVE_MODEL_SWITCH:
        with closing(_delivery_db()) as db:
            row = db.execute("SELECT model, effort, enum FROM model_choices WHERE tid=?", (conv_id,)).fetchone()
        if row and row["enum"]:
            full = f"{row['model']}-{row['effort']}" if row["model"] and row["effort"] else (row["model"] or "")
            body["cascadeConfig"] = _build_model_cascade_config(str(conv_id), row["enum"], full)
    if media:
        body["media"] = list(media)
    if strategy != "direct":
        body["deliveryStrategy"] = "MESSAGE_DELIVERY_STRATEGY_" + strategy.upper()
    return _rpc("SendUserCascadeMessage", body, timeout=SEND_TIMEOUT)


def _annotations_path(conv_id: str) -> Path:
    return _root() / "annotations" / f"{conv_id}.pbtxt"


def _fetch_model_catalog():
    reply = _rpc("GetCascadeModelConfigData", {})
    configs = reply.get("response", reply)["clientModelConfigs"]
    available = _rpc("GetAvailableModels", {})["response"]["models"]
    by_enum = {item["model"]: (key, item) for key, item in available.items() if item.get("model")}
    groups, variants = {}, {}
    for config in configs:
        enum = config.get("modelOrAlias", {}).get("model")
        if enum not in by_enum:
            continue
        full, item = by_enum[enum]
        label = config.get("label") or item.get("displayName") or full
        base, _, effort = full.rpartition("-")
        if effort not in ("low", "medium", "high", "xhigh") or not base:
            base, effort = full, ""
        match = re.search(r"\s*\(([^()]+)\)$", label) if effort else None
        row = groups.setdefault(base, {"id": base, "label": label[:match.start()] if match else label,
                                       "efforts": [], "default_effort": None})
        if (base, effort) in variants:
            continue
        variants[base, effort] = (full, enum)
        if effort:
            row["efforts"].append({"id": effort, "label": match[1] if match else effort.title()})
            if row["default_effort"] != "high":
                row["default_effort"] = effort
    return list(groups.values()), variants, ""


def _refresh_model_catalog() -> None:
    global _MODEL_REFRESHING
    try:
        result = _fetch_model_catalog()
    except Exception:
        result = None
    with _LOCK:
        if result is not None:
            _MODEL_CACHE.update(result=result, at=_now())
        _MODEL_REFRESHING = False


def _model_catalog():
    global _MODEL_REFRESHING, _LAST_REFRESH
    now = _now()
    refresh_thread = None
    cached = None
    use_cached = False
    with _LOCK:
        if _MODEL_CACHE:
            cached = _MODEL_CACHE["result"]
            age = now - _MODEL_CACHE["at"]
            if age < MODEL_FRESH_SECONDS:
                return cached
            if age < OPTION_STALE_SECONDS:
                use_cached = True
                if not _MODEL_REFRESHING:
                    _MODEL_REFRESHING = True
                    refresh_thread = threading.Thread(target=_refresh_model_catalog,
                                                      name="antigravity-models", daemon=True)
                    _LAST_REFRESH = refresh_thread
    if refresh_thread is not None:
        refresh_thread.start()
    if use_cached:
        return cached
    try:
        result = _fetch_model_catalog()
    except (ControlError, TypeError, KeyError, AttributeError) as exc:
        return [], {}, f"读不到模型列表：{exc}"
    with _LOCK:
        _MODEL_CACHE.update(result=result, at=_now())
    return result


def _desktop_model(variants=None):
    """Resolve AG's last picker value, which can differ from the agentapi service default."""
    try:
        state = (_root() / "antigravity_state.pbtxt").read_text("utf-8-sig")
    except (OSError, UnicodeError):
        return None
    match = re.search(r'(?m)^last_selected_agent_model:[ \t]*"?([\w.-]+)"?[ \t]*$', state)
    if not match:
        return None
    if variants is None:
        _, variants, _ = _model_catalog()
    return next((pair for pair, ids in variants.items() if match[1] in ids), None)


def _new_model_args(settings):
    if not settings:
        selected = _desktop_model()
        if not selected:
            return []
        settings = {"model": selected[0], "effort": selected[1]}
    return ["--model=" + _variant(settings)[0]]


def _variant(settings):
    models, variants, note = _model_catalog()
    if not isinstance(settings, dict) or not isinstance(settings.get("model"), str):
        raise ControlError("模型设置无效", 400)
    model = settings.get("model")
    row = next((row for row in models if row["id"] == model), None)
    effort = settings.get("effort") or (row and row["default_effort"]) or ""
    variant = variants.get((model, effort)) if isinstance(effort, str) else None
    if not variant:
        raise ControlError(note or "模型或档位已变化，请重新选择", 400)
    return variant


def _permissions():
    return [{"value": key, "name": name, "description": description, "confirm": key == "turbo"}
            for key, (_, name, description) in PRESETS.items()]


def _set_permission(conv_id, permission):
    """A preset for this conversation from its next message; "" puts it back on the computer's own setting."""
    _rpc("UpdateConversationAnnotations", {
        "cascadeId": conv_id, "annotations": {"permissionPreset": PRESETS[permission][0] if permission else UNSPECIFIED},
        "mergeAnnotations": True,
    }, timeout=ANSWER_TIMEOUT)


def _fetch_global_permission():
    reply = _rpc("GetPermissionSettings", {})
    preset = reply.get("response", reply).get("globalPreset")
    return next((key for key, row in PRESETS.items() if row[0] == preset), None)


def _refresh_permission_label() -> None:
    global _PERMISSION_REFRESHING
    try:
        result = _fetch_global_permission()
    except Exception:
        with _LOCK:
            _PERMISSION_REFRESHING = False
        return
    with _LOCK:
        _PERMISSION_LABEL.update(value=result, at=_now())
        _PERMISSION_REFRESHING = False


def _global_permission():
    """跟电脑上的设置, with the computer's global preset named when it is one the phone knows."""
    global _PERMISSION_REFRESHING, _LAST_REFRESH
    now = _now()
    refresh_thread = None
    cached = None
    use_cached = False
    with _LOCK:
        if _PERMISSION_LABEL:
            cached = _PERMISSION_LABEL["value"]
            age = now - _PERMISSION_LABEL["at"]
            if age < PERMISSION_FRESH_SECONDS:
                return cached, "fresh"
            if age < OPTION_STALE_SECONDS:
                use_cached = True
                if not _PERMISSION_REFRESHING:
                    _PERMISSION_REFRESHING = True
                    refresh_thread = threading.Thread(target=_refresh_permission_label,
                                                      name="antigravity-permission", daemon=True)
                    _LAST_REFRESH = refresh_thread
    if refresh_thread is not None:
        refresh_thread.start()
    if use_cached:
        return cached, "stale"
    try:
        result = _fetch_global_permission()
    except (ControlError, AttributeError):
        return cached, "stale" if cached else "unknown"
    with _LOCK:
        _PERMISSION_LABEL.update(value=result, at=_now())
    return result, "fresh"


def _permission_details(current="", applies="next_message"):
    global_value, freshness = _global_permission()
    effective = current or global_value
    label = PRESETS[effective][1] if effective else ""
    default_label = "跟电脑上的设置"
    if global_value:
        default_label += f"（现在是：{PRESETS[global_value][1]}）"
    return {"source": "conversation" if current else "global", "global_value": global_value,
            "effective_value": effective, "effective_label": label, "freshness": freshness if global_value else "unknown",
            "applies": applies, "current": current, "current_label": label if current else default_label,
            "default_label": default_label, "options": _permissions()}


def _default_permission_label() -> str:
    return _permission_details()["default_label"]


def _first_permission(conv_id, permission):
    if permission:
        try:
            _set_permission(conv_id, permission)
        except ControlError as exc:
            raise ControlError("权限没设上，首条消息未发送", exc.status) from exc


def _file_uri_path(uri) -> str:
    return _folder_of(json.dumps([str(uri)]))


def _projects() -> list[dict]:
    """Antigravity's projects: id, name and folders, read only from config\\projects\\*.json."""
    import machines
    folder = machines.HOME / ".gemini" / "config" / "projects"
    rows: list[dict] = []
    if not folder.is_dir():
        return rows
    for path in sorted(folder.glob("*.json")):
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict):
            continue
        ident = str(data.get("id") or "").strip()
        name = str(data.get("name") or "").strip() or ident
        resources = ((data.get("projectResources") or {}).get("resources") or [])
        folders = [_file_uri_path(item.get("folderUri")) for item in resources if isinstance(item, dict)]
        if ident:
            rows.append({"id": ident, "name": name, "folders": [value for value in folders if value]})
    rows.sort(key=lambda row: (row["name"].casefold() != "personal", row["name"].casefold()))
    return rows


def _project_for_folder(folder: str = "", *, projectless: bool = False) -> dict | None:
    """Only explicit No Project bypasses the default project for an omitted folder."""
    if projectless:
        return {"id": "", "folders": []}
    projects = _projects()
    if not projects:
        raise ControlError("电脑上没有 Antigravity 项目，请选择「无项目」", 400)
    if not folder:
        return projects[0]
    wanted = os.path.normcase(os.path.normpath(str(folder)))
    for project in projects:
        for path in project["folders"]:
            if os.path.normcase(os.path.normpath(path)) == wanted:
                return project
    return None


def _jpeg_size(raw: bytes) -> tuple[int, int] | None:
    """Width and height from a JPEG's SOF segment (the format's own few bytes, no new package)."""
    index = 2
    while index + 9 < len(raw):
        if raw[index] != 0xFF:
            index += 1
            continue
        marker = raw[index + 1]
        if marker in (0xD8, 0xD9) or 0xD0 <= marker <= 0xD7:
            index += 2
            continue
        if index + 4 > len(raw):
            return None
        length = int.from_bytes(raw[index + 2:index + 4], "big")
        if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            if index + 9 > len(raw):
                return None
            return int.from_bytes(raw[index + 7:index + 9], "big"), int.from_bytes(raw[index + 5:index + 7], "big")
        index += 2 + length
    return None


def _webp_size(raw: bytes) -> tuple[int, int] | None:
    chunk = raw[12:16]
    if chunk == b"VP8X" and len(raw) >= 30:
        return (1 + int.from_bytes(raw[24:27], "little"), 1 + int.from_bytes(raw[27:30], "little"))
    if chunk == b"VP8 " and len(raw) >= 30:
        return (int.from_bytes(raw[26:28], "little") & 0x3FFF,
                int.from_bytes(raw[28:30], "little") & 0x3FFF)
    if chunk == b"VP8L" and len(raw) >= 25:
        bits = int.from_bytes(raw[21:25], "little")
        return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
    return None


def picture_info(raw: bytes) -> tuple[str, int, int]:
    """(mime, width, height) for a picture this app can take; ControlError 400 for anything else."""
    if not raw:
        raise ControlError(BAD_PICTURE, 400)
    if len(raw) > MAX_PICTURE_BYTES:
        raise ControlError("这张图片超过 20 MB，没有发给 Antigravity", 400)
    size = None
    if raw.startswith(b"\x89PNG\r\n\x1a\n"):
        mime = "image/png"
        if len(raw) >= 24 and raw[12:16] == b"IHDR":
            size = (int.from_bytes(raw[16:20], "big"), int.from_bytes(raw[20:24], "big"))
    elif raw.startswith(b"\xff\xd8\xff"):
        mime = "image/jpeg"
        size = _jpeg_size(raw)
    elif raw.startswith(b"GIF8"):
        mime = "image/gif"
        if len(raw) >= 10:
            size = (int.from_bytes(raw[6:8], "little"), int.from_bytes(raw[8:10], "little"))
    elif raw[:4] == b"RIFF" and raw[8:12] == b"WEBP":
        mime = "image/webp"
        size = _webp_size(raw)
    else:
        raise ControlError(BAD_PICTURE, 400)
    if not size or not (1 <= size[0] <= MAX_PICTURE_SIDE and 1 <= size[1] <= MAX_PICTURE_SIDE):
        raise ControlError(BAD_PICTURE, 400)
    return mime, size[0], size[1]


def send_picture(image: dict) -> tuple[dict, int]:
    """A fresh PNG or JPEG copy of a stored picture, fully decoded first; (media item, byte size).

    The stored file is never sent as it is: a file whose header looked right but whose data was broken
    would make Antigravity fail every later turn of that conversation.
    """
    from PIL import Image, ImageOps

    name = image.get("name") or "图片"
    try:
        raw = Path(image["path"]).read_bytes()
        with Image.open(io.BytesIO(raw)) as source:
            source.load()  # decode the whole picture, not just its header
            picture = ImageOps.exif_transpose(source)
            if max(picture.size) > SEND_PICTURE_SIDE:
                picture.thumbnail((SEND_PICTURE_SIDE, SEND_PICTURE_SIDE), Image.LANCZOS)
            if picture.mode not in ("RGB", "RGBA"):
                picture = picture.convert("RGBA" if "A" in picture.getbands() else "RGB")
            picture.info.clear()
            png = io.BytesIO()
            picture.save(png, format="PNG")
            outgoing = png.getvalue()
            mime = "image/png"
            if len(outgoing) > SEND_PICTURE_PNG_LIMIT:
                if picture.mode == "RGBA":
                    white = Image.new("RGB", picture.size, (255, 255, 255))
                    white.paste(picture, mask=picture.getchannel("A"))
                    picture = white
                else:
                    picture = picture.convert("RGB")
                jpeg = io.BytesIO()
                picture.save(jpeg, format="JPEG", quality=90)
                outgoing = jpeg.getvalue()
                mime = "image/jpeg"
    except Exception:
        raise ControlError(f"「{name}」{BAD_PICTURE}", 400) from None
    picture_info(outgoing)  # the freshly encoded copy must pass the same checks
    return {"mimeType": mime, "inlineData": base64.b64encode(outgoing).decode("ascii")}, len(outgoing)


# ---------------------------------------------------------------- the agent


class AntigravityAgent(Agent):
    id = "antigravity"
    notify_uses_file = False
    # Its sidebar group appears once it has conversations; an empty Antigravity group says nothing.
    sidebar_without_chats = False
    # The list's search box looks in the preview too (Antigravity's list has the user's first words there).
    search_in_preview = True
    # A new conversation is created by the shared NewConversations worker, with only Antigravity's projects.
    new_requires_desktop = False
    new_folder_list_own_only = True

    def build_manifest(self) -> dict:
        extra = {}
        if "checklist" in base.CAPABILITIES:
            extra = {"checklist": "update_steps", "delivery_modes_running": ["next_invocation"],
                     "images_in": ["send", "next_invocation"], "switch_target": True, "can_read_local_files": True}
        return make_manifest(
            ident="antigravity",
            zh="Antigravity",
            en="Antigravity",
            order=40,
            color="#4285F4",
            color_dark="#8AB4F8",
            icon={"kind": "builtin", "key": "antigravity"},
            legacy=False,
            min_protocol=2,
            capabilities={
                **extra,
                "list": True,
                "read": True,
                "search": True,
                "send_modes": ["send"],
                "stop": True,
                "new": True,
                "attachments": True,
                "slash_commands": True,
                "settings": ["model", "permission"],
                "new_permission_options": True,
                "new_attachments": True,
                "skills": False,
                "waiting": True,
                "approve": True,
                "answer": True,
                "new_projectless": True,
                "usage": True,
                "statuses": ["running", "waiting", "idle", "unknown"],
            },
            params={"send_timeout_s": 60, "new_timeout_s": 140,
                    "max_images": MAX_PICTURES, "max_image_bytes": MAX_PICTURE_BYTES},
            ui={"card_layout": "generic.v1", "waiting_text": "等待你处理"},
            sources={"catalog": "sqlite", "transcript": "jsonl", "control": "local-api", "live": "file-poll"},
        )

    def capabilities_now(self, server, conv_id: str) -> dict | None:
        """What this conversation can do right now.

        Sending only needs Antigravity open (a running turn takes the message on its next invocation). Stopping needs an open
        app and a turn that is running or waiting. The hub check is kept two seconds by _hub().
        """
        try:
            item = self._find(conv_id)
        except NotFound:
            item = None
        if item and _is_child(item):
            return readonly_child()
        if _hub() is None:
            return {"capabilities": {"send_modes": [], "approve": False, "answer": False, "stop": False},
                    "notes": {"send": NOT_OPEN, "approve": NOT_OPEN, "answer": NOT_OPEN, "stop": NOT_OPEN}}
        if not item:
            return None
        if item.get("status") not in ("running", "waiting"):
            return {"capabilities": {"stop": False}, "notes": {"stop": NOT_RUNNING}}
        return None

    def usage(self, *, live: bool = False) -> dict:
        """How much of Antigravity's own limits is left, from its local service's quota summary.

        Its service answers this question itself, so a live read (live=1) uses the same 30-second cache: the
        phone polling it must not become a stream of requests. A closed app or a broken answer is a reason the
        phone shows, never an error; the same reason is logged once a day.
        """
        import usage_limits
        now = _now()
        with _USAGE_LOCK:
            cached = _USAGE_CACHE
            if cached["at"] and now - cached["at"] < usage_limits.CACHE_SECONDS:
                return cached["data"]
        try:
            data = _quota_snapshot(_rpc("RetrieveUserQuotaSummary", {}, QUOTA_TIMEOUT))
        except ControlError as exc:
            data = {"available": False, "reason": _quota_reason(exc)}
            _log_once("读不到用量", data["reason"])
        except Exception as exc:  # an answer of another shape, or a program that would not run
            reason = ("读 Antigravity 用量没成功：" + _one_line(str(exc), 120)
                      if isinstance(exc, ValueError) else
                      "读 Antigravity 用量没成功：" + type(exc).__name__)
            data = {"available": False, "reason": reason}
            _log_once("读不到用量", data["reason"])
        with _USAGE_LOCK:
            _USAGE_CACHE.update(at=now, data=data)
        return data

    def on_server_start(self, cfg: dict, apps: list[str], log) -> None:
        _LOG_WRITER[0] = log

    def on_server_init(self, server) -> None:
        super().on_server_init(server)

        def warm() -> None:
            for reader in (_model_catalog, _default_permission_label):
                try:
                    reader()
                except Exception:
                    pass

        threading.Thread(target=warm, name="antigravity-warm", daemon=True).start()

    def detect(self) -> bool:
        """Only its summaries database; no process, no window, no port is looked at."""
        return _db_path().is_file()

    # -- list
    def catalog(self, *, limit: int = 40, cursor: str = "", query: str = "",
                sort: str = "updated", status: str = "all") -> dict:
        rows = _grouped_rows()
        needle = query.strip().casefold()[:200]
        if needle:
            rows = [row for row in rows
                    if needle in (row.get("title") or "").casefold()
                    or needle in (row.get("preview") or "").casefold()]
        if status and status != "all":
            rows = [row for row in rows if row.get("status") == status]
        rows.sort(key=lambda row: (-int(row.get("updated") or 0), row.get("id") or ""))
        try:
            start = max(0, int(cursor or 0))
        except (TypeError, ValueError):
            start = 0
        try:
            size = max(1, min(100, int(limit or 40)))
        except (TypeError, ValueError):
            size = 40
        page = rows[start:start + size]
        more = start + len(page) < len(rows)
        return {"items": [_listed(row) for row in page], "has_more": more,
                "next_cursor": str(start + len(page)) if more else "", "total": len(rows)}

    def catalog_entries(self, limit: int) -> list[dict]:
        """Every recent row the shared list and project tree read (they ask for a very large limit)."""
        rows = _grouped_rows()
        rows.sort(key=lambda row: (-int(row.get("updated") or 0), row.get("id") or ""))
        for index, row in enumerate(rows):
            if index < RECORD_TIME_ROWS or row.get("status") in ("running", "waiting"):
                row["updated"] = max(int(row.get("updated") or 0), _record_ms(str(row.get("id") or "")))
        rows.sort(key=lambda row: (-int(row.get("updated") or 0), row.get("id") or ""))
        try:
            size = max(1, int(limit or 40))
        except (TypeError, ValueError):
            size = 40
        return [_listed(row) for row in rows[:size]]

    def children(self, tid, offset=0, limit=50):
        for row in _grouped_rows():
            if row["id"] == tid:
                return paginate_children(row.get("children", []), offset, limit)
        raise NotFound("找不到这个对话，请刷新列表")

    def find(self, conv_id: str) -> dict:
        return self._find(conv_id)

    def reference_path(self, item: dict):
        # 12-11: quoting an Antigravity conversation failed on the phone with 「Unsupported: 这个助手没有可读的记录文件」.
        # The conversation is read through transcript(); the file is only what the quoting assistant may open.
        path = _transcript_path(str(item.get("id") or ""))
        return path if path.is_file() else None

    def _find(self, conv_id: str, fresh: bool = False) -> dict:
        wanted = str(conv_id or "").strip()
        if not wanted:
            raise NotFound("找不到这个对话（可能已删掉，或者 Antigravity 换了数据格式）")
        if fresh:
            try:
                single = _read_one_row(wanted)
            except Exception:
                single = None
            if single is not None:
                with _LOCK:
                    if isinstance(_LIST_CACHE.get("by_id"), dict):
                        _LIST_CACHE["by_id"][wanted] = single
                return dict(single)
        else:
            path = str(_db_path())
            stamp = _stamp()
            now = _now()
            with _LOCK:
                hit = _LIST_CACHE
                if (hit.get("by_id") is not None and hit["path"] == path
                        and (hit["stamp"] == stamp or now - hit["at"] < LIST_SECONDS)):
                    cached_row = hit["by_id"].get(wanted)
                    if cached_row is not None:
                        return dict(cached_row)
        for row in _all_rows(fresh):
            if row.get("id") == wanted:
                return row
        raise NotFound("找不到这个对话（可能已删掉，或者 Antigravity 换了数据格式）")

    def catalog_waiting(self, item: dict) -> bool:
        return item.get("status") in ("running", "waiting") and bool(_cached_waiting(item["id"], LIST_WAITING_SECONDS))

    def summary(self, item: dict) -> dict:
        status = item.get("status") or "unknown"
        conv_id = str(item.get("id") or "")
        step = ""
        if status in ("running", "waiting") and conv_id:
            step = STEP_NAMES.get(_last_tool_name(_transcript_path(conv_id)), "")
            # The list only uses a waiting result read in the last 15 seconds; it never reads for itself.
            pending = _cached_waiting(conv_id, LIST_WAITING_SECONDS)
            status = "waiting" if pending else "running"
        return {"status": status, "preview": item.get("preview", ""),
                "modified": int(item.get("updated") or 0),
                "turn_started": int(item.get("turn_started") or 0),
                "turn_ended": int(item.get("turn_ended") or 0), "step": step}

    def project_group(self, item: dict):
        import chat_projects
        folder = str(item.get("cwd") or "")
        if not folder:
            return chat_projects.OTHER_KEY, chat_projects.OTHER_NAME, ""
        name = Path(folder).name or folder
        return "f:" + folder.casefold(), name, ""

    # -- read
    def transcript(self, tid: str):
        """(item, transcript-like entry) for the shared readers that ask an interface assistant (files, a message)."""
        import threading
        from types import SimpleNamespace

        item = self.find(tid)
        path = _transcript_path(item["id"])
        if not path.is_file():
            raise NotFound("没找到这个对话的记录文件")
        messages = [dict(message) for message in _records(path)]
        import chats
        _fill_cut(messages, item["id"])
        _link_deliveries(item["id"], messages, messages)
        for message in messages:
            message.pop("_truncated", None)
            chats.split_user_context(message)
            message.pop("_plan_index", None)
            message.pop("_question_index", None)
            message.pop("_finish_cut", None)
            message.pop("_step", None)
            message.pop("_picture", None)
            message.pop("_system_user", None)
        try:
            stat = path.stat()
            size, mtime = stat.st_size, stat.st_mtime_ns
        except OSError:
            size, mtime = 0, 0
        return item, SimpleNamespace(messages=messages, by_id={message["id"]: message for message in messages},
                                     state={"running": item.get("status") == "running"}, context={},
                                     offset=0, size=size, mtime=mtime, lock=threading.RLock())

    def read(self, conv_id: str, *, limit: int = 60, before: str = "",
             around: str = "", lite: bool = False) -> dict:
        item = self.find(conv_id)
        path = _transcript_path(item["id"])
        out = {"app": self.id, "id": item["id"], "title": item["title"],
               "folder": item.get("folder", ""), "cwd": item.get("cwd", ""),
               "status": item.get("status", "unknown"),
               "runtime": antigravity_context.runtime_for(str(item["id"]), item.get("updated"),
                                                          item.get("status") == "running", _rpc),
               # 11-27: the page's own timer is counted from these against the phone's own now.
               "turn_started": pc_clock.to_true_seconds(int(item.get("turn_started") or 0)),
               "turn_ended": pc_clock.to_true_seconds(int(item.get("turn_ended") or 0)),
               "step": self.summary(item).get("step", "") if item.get("status") == "running" else "",
               "modified": int(item.get("updated") or 0), "size": 0,
               "messages": [], "has_more": False, "next_cursor": "", "has_newer": False,
               "reset": False, "total": 0}
        if not path.is_file():
            out["note"] = "没找到这个对话的记录文件"
            return out
        try:
            out["size"] = path.stat().st_size
        except OSError:
            pass
        messages = _records(path)
        try:
            size = max(1, min(100, int(limit or 60)))
        except (TypeError, ValueError):
            size = 60
        end = len(messages)
        reset = False
        if before:
            at = next((index for index, message in enumerate(messages) if message["id"] == before), None)
            if at is None:
                reset = True
            else:
                end = at
        if around:
            at = next((index for index, message in enumerate(messages) if message["id"] == around), None)
            if at is not None:
                end = min(len(messages), at + size // 2 + 1)
        start = max(0, end - size)
        page = [dict(message) for message in messages[start:end]]
        import chats
        _fill_cut(page, item["id"])
        _link_deliveries(item["id"], messages, page, start)
        for message in page:
            message.pop("_truncated", None)
            chats.split_user_context(message)
            message.pop("_plan_index", None)
            message.pop("_question_index", None)
            message.pop("_finish_cut", None)
            message.pop("_step", None)
            message.pop("_picture", None)
            message.pop("_system_user", None)
            # 12-17: no cut here. The shared reader (chat_history._public_read) shows the first 6000 characters and
            # marks the message so the console loads the rest. A cut here as well left 「…（太长，后面略）」 on screen
            # with no way to the rest whenever rewriting file:/// links made the text short enough to look whole.
        out["messages"] = page
        out["has_more"] = start > 0
        out["next_cursor"] = page[0]["id"] if start > 0 and page else ""
        out["has_newer"] = end < len(messages)
        out["reset"] = reset
        out["total"] = len(messages)
        return out

    def state(self, conv_id: str, *, fresh: bool = False) -> dict:
        item = self._find(conv_id, fresh)
        status = item.get("status") or "unknown"
        running = status in ("running", "waiting")
        step = ""
        questions: list[dict] = []
        path = _transcript_path(item["id"]) if item.get("id") else None
        if path and (running or _ends_in_question(path)):
            # An open conversation can outpace its sidebar summary. Only a
            # current native WAITING interaction may produce clickable options.
            questions = _waiting_cards(str(item["id"]), fresh=fresh)
            if questions:
                status = "waiting"
                running = True
            if running:
                step = STEP_NAMES.get(_last_tool_name(path), "")
        started = pc_clock.to_true_seconds(int(item.get("turn_started") or 0))
        return {"available": True, "running": running, "status": status, "turn_id": str(started) if running and started else "",
                "modes_now": {"turn": None, "enter": "next_invocation" if running else "send",
                              "steer": False, "send": not running, "queue": False, "next_invocation": True,
                              "steer_images": False, "can_fork": self.manifest()["capabilities"]["fork"], "can_answer_free_text": False},
                # 11-27: the phone counts this turn up from these against its own now.
                "turn_started": pc_clock.to_true_seconds(int(item.get("turn_started") or 0)),
                "turn_ended": 0 if running else pc_clock.to_true_seconds(int(item.get("turn_ended") or 0)), "step": step,
                "settings": {},
                "runtime": antigravity_context.runtime_for(str(item["id"]), item.get("updated"), running, _rpc)
                if item.get("id") else {},
                "questions": questions, "tasks": [],
                "queued": [], "queue_available": False, "stop_token": ""}

    # -- acting

    def commands(self, conv_id: str, *, references=None, deepseek=None) -> list:
        labels = {
            "plan": ("计划模式", "先出计划再动手；后面写要计划的事"),
            "goal": ("长任务目标", "一直做到目标达成；后面写目标"),
            "compact": ("压缩上下文", "把较早的对话压成摘要，腾出上下文"),
        }
        items = []
        for row in _slash_commands(conv_id):
            info = row["info"]
            name = info["name"]
            title, detail = labels.get(name, (row.get("title", ""), composer_commands.one_line(row.get("description"))))
            scope = "内置命令" if info.get("type") == "SLASH_COMMAND_TYPE_SYSTEM" else "技能"
            items.append(composer_commands.item(name, title, detail, "" if name == "compact" else "要做的事", scope))
        return items

    def send(self, payload: dict, *, media: list[dict] | None = None, request_digest: str = "") -> dict:
        """Send the user's words through the app's own SendUserCascadeMessage (not agentapi send-message).

        Only pictures that http_send checked and re-encoded reach this method; a `media` field in the phone's
        own request is never used. A running turn takes the message on its next invocation.
        """
        conv_id = str(payload.get("id") or "").strip()
        text = str(payload.get("text") or "")
        media = list(media or [])
        if not text.strip() and not media:
            raise ControlError("消息不能为空", 400)
        if len(text) > SEND_LIMIT:
            raise ControlError(f"消息太长（最多 {SEND_LIMIT:,} 字）", 400)
        if not text.strip():
            text = "请查看这些图片。"
        rid = str(payload.get("request_id") or "")
        slash = _slash_plan(conv_id, text)
        if not slash and (composer_commands.parse(text) or ("",))[0] in ("/compact","/goal","/plan"):
            raise ControlError("未能确认 Antigravity 支持这条命令，请刷新后再试。",409)
        match_text = "/" + slash[0]["name"] + slash[1] if slash else text
        digest = request_digest or _digest(payload)
        desktop = {"desktop": payload} if "desktop_intent" in payload else {}
        if any(key in payload for key in ("intent", "draft_id", "expected_turn")) and not desktop:
            desktop["request"] = payload
        if not rid:
            return self._dispatch(conv_id, text, media, rid, slash=slash, **desktop)
        # Review 11-30: the row says "dispatching" until Antigravity has taken the message, so a desktop that stops
        # between writing it and sending never reports a send that did not happen as accepted. The lock covers only
        # the check and the write: one slow send (up to SEND_TIMEOUT) does not hold up the others.
        with _SEND_LOCK:
            previous = _previous(rid, digest)
            if previous is not None:
                return previous
            provisional = {"ok": True, "accepted": False, "request_id": rid,
                           "delivery_state": "dispatching", "text": "电脑收到了，正在交给 Antigravity"}
            with closing(_delivery_db()) as db, db:
                inserted = db.execute("""INSERT OR IGNORE INTO requests(rid,tid,digest,text,sent,state,result)
                              VALUES(?,?,?,?,?,?,?)""",
                           (rid, conv_id, digest, match_text, time.time(), "dispatching", json.dumps(provisional))).rowcount
            if not inserted:
                return _previous(rid, digest)
        try:
            result = self._dispatch(conv_id, text, media, rid, slash=slash, **desktop)
        except Exception as exc:
            with closing(_delivery_db()) as db, db:
                db.execute("UPDATE requests SET state='rejected', result=?, status=? WHERE rid=?",
                           (json.dumps({"error": str(exc)}), getattr(exc, "status", 502), rid))
            _log_delivery("rejected")
            raise
        with closing(_delivery_db()) as db, db:
            db.execute("UPDATE requests SET state=?, result=? WHERE rid=?",
                       (result["delivery_state"], json.dumps(result), rid))
        _log_delivery(result["delivery_state"])
        return result

    def _dispatch(self, conv_id, text, media, rid, *, slash=None, desktop=None, request=None):
        if _hub(0) is None:
            raise ControlError(f"{NOT_OPEN}，开了再发", 409)
        item = self._find(conv_id, fresh=True)
        status = item.get("status")
        if desktop is not None:
            mode = desktop.get("desktop_intent")
            if mode == "next_invocation" and status == "running":
                started = pc_clock.to_true_seconds(int(item.get("turn_started") or 0)) or None
                if started != desktop.get("expected_turn") or _waiting_cards(str(item["id"])):
                    raise ControlError("当前轮次已变化，请重新核对", 409)
            elif mode != "send" or status != "idle":
                raise ControlError("当前会话状态已变化，请重新核对", 409)
        if status in ("running", "waiting"):
            strategy, state, note = "next_invocation", "accepted", NEXT_SEND
        elif status == "idle":
            strategy, state, note = "direct", "accepted", "已交给 Antigravity"
        else:
            strategy, state, note = "when_idle", "queued", QUEUED_SEND
        before = _records(_transcript_path(item["id"]))
        if rid:
            # Where to look for it in the transcript, and how it goes. The state stays "dispatching" until the call
            # below returns; send() writes the accepted or queued result then.
            with closing(_delivery_db()) as db, db:
                db.execute("UPDATE requests SET offset=?,strategy=? WHERE rid=?", (len(before), strategy, rid))
        _send_user_message(str(item["id"]), text, media=media, strategy=strategy, slash=slash)
        with _LOCK:
            cid_key = str(item["id"])
            if cid_key in _SENT:
                _SENT.pop(cid_key, None)
            elif len(_SENT) >= 64:
                _SENT.pop(next(iter(_SENT)), None)
            if slash:
                text = "/" + slash[0]["name"] + slash[1]
            _SENT[cid_key] = {"at": time.time(), "count": len(before), "text": text}
        extra = {}
        if request is not None and strategy in ("direct", "next_invocation"):
            reason = ""
            note = ""
            if strategy == "next_invocation":
                reason, note = "no_steer_support", "Antigravity 运行中不能插话，它下一步会读到这条"
            elif request.get("expected_turn"):
                reason, note = "turn_ended", "这一轮已结束，已作为新消息发送"
            elif request.get("intent") in ("after_turn", "queue"):
                reason = "after_turn_idle"
            extra = {"draft_id": request.get("draft_id") or "", "reason_code": reason,
                     "delivered_as": "send" if strategy == "direct" else strategy}
        return {**extra, "ok": True, "accepted": True, "pressed": False, "offset": 0,
                "request_id": rid,
                "text": note,
                "delivery_state": state,
                "accepted_at": int(time.time() * 1000)}

    def stop(self, payload: dict) -> dict:
        """Stop the turn that is running in this conversation."""
        conv_id = str(payload.get("id") or "").strip()
        if _hub(0) is None:
            raise ControlError(NOT_OPEN, 409)
        item = self._find(conv_id, fresh=True)
        if item.get("status") not in ("running", "waiting"):
            raise ControlError(NOT_RUNNING, 409)
        expected = payload.get("expected_turn") or payload.get("turn_id")
        if not expected or not item.get("turn_started") or str(expected) != str(pc_clock.to_true_seconds(int(item.get("turn_started") or 0))):
            raise ControlError("运行轮次已变化，未执行停止。", 409)
        try:
            _rpc("CancelCascadeInvocation", {"cascadeId": str(item["id"]), "killBackgroundTasks": True},
                 timeout=SEND_TIMEOUT)
        except ControlError as exc:
            if exc.status == 409:
                raise
            raise ControlError(f"Antigravity 没有停下来：{exc}", 502) from None
        _forget_waiting(str(item["id"]))
        return {"ok": True, "text": "已让 Antigravity 停下"}

    def check(self, conv_id: str, offset: int = 0, text: str = "") -> dict:
        """Whether the transcript now has a new user message that begins with the text we sent."""
        item = self._find(conv_id)
        conv_id = str(item["id"])
        with _LOCK:
            mark = dict(_SENT.get(conv_id) or {})
        wanted = (str(text or "") or str(mark.get("text") or "")).strip()
        if not wanted:
            return {"delivered": False, "queued": False, "stage": "sent"}
        start = int(mark.get("count") or 0)
        sent_at = float(mark.get("at") or 0)
        for index, message in enumerate(_records(_transcript_path(conv_id))):
            if message.get("role") != "user":
                continue
            # Only messages that appeared after the send; without a mark every user message counts.
            if start or sent_at:
                later = index >= start or bool(sent_at and _seconds(message.get("time")) >= sent_at)
                if not later:
                    continue
            if _same_start(message.get("text"), wanted):
                return {"delivered": True, "queued": False, "stage": "received"}
        return {"delivered": False, "queued": False, "stage": "sent"}

    def answer(self, payload: dict) -> dict:
        """Revalidate the native interaction and its question set before submitting."""
        conv_id = str(payload.get("id") or "").strip()
        question_id = str(payload.get("question_id") or "")
        answers = payload.get("answers")
        choice = None
        if isinstance(answers, dict):
            given = answers.get("decision")
            if isinstance(given, list) and len(given) == 1 and isinstance(given[0], str):
                choice = APPROVAL_CHOICES.get(given[0].strip())
        if choice is None and not question_id.startswith("question:"):
            raise ControlError("这个选项不存在，请刷新后重选", 400)
        if _hub(0) is None:
            raise ControlError(NOT_OPEN, 409)
        # A question or approval may already have been handled in another window.
        step = next((one for one in waiting_steps(conv_id, max_age=0) if _card_id(one) == question_id), None)
        if step is None:
            raise ControlError("这张卡片已经处理过或已失效，请刷新", 409)
        interaction = {"trajectoryId": step["trajectory_id"], "stepIndex": step["step_index"]}
        if "questions" in step:
            if payload.get("answer_revision", step["revision"]) != step["revision"]:
                raise ControlError("问题已更新，请刷新后重答", 409)
            interaction["askQuestion"] = {"responses": _question_responses(step, answers)}
            done_text = "已回答"
        else:
            if choice is None:
                raise ControlError("这个选项不存在，请刷新后重选", 400)
            allow, scope, done_text = choice
            interaction["permission"] = {"allow": allow, "scope": scope}
        body = {"cascadeId": conv_id, "interaction": interaction}
        try:
            _rpc("HandleCascadeUserInteraction", body, timeout=ANSWER_TIMEOUT)
        except ControlError as exc:
            if exc.status == 409:
                raise
            action = "回答" if "questions" in step else "批准"
            raise ControlError(f"Antigravity 没接受这次{action}：{exc}", 502) from None
        _forget_waiting(conv_id)
        return {"ok": True, "accepted": True, "text": done_text}

    # -- new conversations

    def new_own_folders(self, svc) -> list[tuple[str, str, str]]:
        """Antigravity's project folders, so the new panel lists project names and their folders."""
        rows = []
        for project in _projects():
            for path in project["folders"]:
                rows.append((path, "Antigravity 项目", project["name"]))
        return rows

    def new_options(self, svc) -> dict:
        projects = _projects()
        models, variants, note = _model_catalog()
        model, effort = _desktop_model(variants) or (None, None)
        return self._with_default_model({
            "models": models, "note": note, "default_model_label": "自动",
            "permissions": {**_permission_details(applies="first_message"), "note": ""},
            "projects": projects, "default_project": projects[0]["id"] if projects else "",
        }, model, effort)

    def http_create(self, handler, body):
        if getattr(handler.server, "new_chats", None) is None:
            handler._json({"error": "新建对话服务未就绪", "not_submitted": True}, 409)
            return
        super().http_create(handler, body)

    def create(self, payload: dict) -> dict:
        """Text-only entry point. HTTP creation requires the shared service for draft attachments and references."""
        request_id = str(payload.get("request_id") or "")
        text = str(payload.get("text") or "").strip()
        if not text:
            raise ControlError("消息不能为空", 400)
        if len(text) > SEND_LIMIT:
            raise ControlError(f"消息太长（最多 {SEND_LIMIT:,} 字）", 400)
        if payload.get("attachments"):
            raise ControlError("新建对话暂不支持带图片，请建好后再发", 400)
        if payload.get("references"):
            raise ControlError("新建对话暂不支持引用，请先建好对话再发", 400)
        model_args = _new_model_args(payload.get("settings"))
        permission = payload.get("permission")
        if permission:
            self.validate_new_permission(permission, payload.get("permission_confirmed"))
        data = _hub(0)
        if data is None:
            raise ControlError(NOT_OPEN, 409)
        projectless = payload.get("projectless") is True
        folder = "" if projectless else str(payload.get("folder") or "").strip()
        project = _project_for_folder(folder, projectless=projectless)
        if project is None:
            raise ControlError("这个文件夹不属于任何 Antigravity 项目，请重新选择", 400)
        first_line = next((line.strip() for line in text.splitlines() if line.strip()), text)
        title = _one_line(first_line, 40) or TITLE_FALLBACK
        answer = _agentapi(["new-conversation", *model_args, f"--title={title}", WARM_UP],
                           data, timeout=SEND_TIMEOUT, project=project["id"])
        response = answer.get("response") if isinstance(answer.get("response"), dict) else {}
        created = response.get("newConversation") if isinstance(response.get("newConversation"), dict) else {}
        conv_id = str(created.get("conversationId") or "").strip()
        if not conv_id:
            raise ControlError("Antigravity 没给出新对话的编号，请到电脑上看看", 502)
        self._wait_warm_up(conv_id)
        _first_permission(conv_id, permission)
        _send_user_message(conv_id, text)
        shown_folder = folder or (project["folders"][0] if project["folders"] else "")
        result = {"request_id": request_id, "state": "accepted", "app": self.id, "id": conv_id,
                  "title": title, "folder": Path(shown_folder).name if shown_folder else "",
                  "message": "Antigravity 已建好对话"}
        if request_id:
            with _LOCK:
                _CREATED[request_id] = dict(result)
        return result

    def create_status(self, request_id: str) -> dict:
        with _LOCK:
            found = _CREATED.get(str(request_id or ""))
        if found is not None:
            return dict(found)
        return {"request_id": str(request_id or ""), "state": "unconfirmed",
                "message": "没有这次新建的记录，请到电脑上看对话列表"}

    def _warm_up_answer(self, conv_id: str) -> tuple[str, bool]:
        """('error text' or '', whether the warm-up's first user message already has an answer)."""
        messages = _records(_transcript_path(conv_id), hide_warm_up=False)
        first = next((index for index, message in enumerate(messages) if message.get("role") == "user"), None)
        after = messages[first + 1:] if first is not None else messages
        error = next((message for message in after
                      if message.get("role") == "event"
                      and str(message.get("text") or "").startswith("出错：")), None)
        if error is not None:
            return str(error.get("text") or ""), False
        if first is None:
            return "", False
        return "", any(message.get("role") in ("assistant", "tool") for message in after)

    def _wait_warm_up(self, conv_id: str) -> None:
        """Wait up to two minutes for the warm-up turn: idle and its first user message already answered."""
        deadline = _now() + NEW_WAIT_SECONDS
        while True:
            try:
                status = self._find(conv_id, fresh=True).get("status")
            except NotFound:
                status = ""
            error, answered = self._warm_up_answer(conv_id)
            if error:
                raise ControlError(f"新建的 Antigravity 对话在预热时出错：{error}", 502)
            if status == "idle" and answered:
                return
            if _now() >= deadline:
                raise ControlError(
                    f"新建的 Antigravity 对话在 {int(NEW_WAIT_SECONDS)} 秒内没有空闲，请到电脑上看看", 502)
            time.sleep(NEW_POLL_SECONDS)

    def _message_seen(self, conv_id: str, text: str) -> bool:
        return any(message.get("role") == "user" and _same_start(message.get("text"), text)
                   for message in _records(_transcript_path(conv_id)))

    def _choice_target(self, tid):
        item = self.find(tid)
        if _is_child(item):
            raise ControlError(readonly_child()["notes"]["settings"], 409)
        if _hub(0) is None:
            raise ControlError(NOT_OPEN, 409)
        return item["id"]

    def _choices(self, tid, permission=None):
        current = ""
        try:
            annotation = _annotations_path(tid).read_text("utf-8")
            for key, (enum, _, _) in PRESETS.items():
                if re.search(r'permission_preset:\s*' + enum + r'\b', annotation):
                    current = key
        except FileNotFoundError:
            pass
        choices = {"applies": "next_message", "note": "", "permission": _permission_details(current if permission is None else permission)}
        if LIVE_MODEL_SWITCH:
            models, variants, choices["note"] = _model_catalog()
            with closing(_delivery_db()) as db:
                picked = db.execute("SELECT model, effort FROM model_choices WHERE tid=?", (tid,)).fetchone()
            model, effort = tuple(picked) if picked else ("", "")
            if not picked:
                for raw in reversed(_tail_lines(_transcript_path(tid))):
                    try:
                        record = json.loads(raw)
                    except (ValueError, UnicodeError):
                        continue
                    enum = record.get("model") if isinstance(record, dict) else None
                    if enum:
                        model, effort = next((pair for pair, ids in variants.items() if enum in ids), ("", ""))
                        break
                if not model:
                    _, enum = _trajectory_meta(tid, need_config=False, need_enum=True)
                    if enum:
                        model, effort = next((pair for pair, ids in variants.items() if enum in ids), ("", ""))
            option = next((row for row in models if row["id"] == model), {})
            label = option.get("label", model or "默认模型")
            effort_label = next((e["label"] for e in option.get("efforts", []) if e["id"] == effort), effort)
            choices["model"] = {"current": model if picked else "", "effort": (effort or None) if picked else None,
                                "overridden": bool(picked),
                                "detected": model, "detected_effort": effort or None,
                                "current_label": label + (f" ({effort_label})" if effort_label else ""),
                                "options": models}
        return choices

    def http_choices(self, handler):
        try:
            tid = self._choice_target(handler._query().get("id", ""))
            handler._json(self._choices(tid))
        except Exception as exc:
            self._http_error(handler, exc)

    def http_choose(self, handler, body):
        try:
            tid = self._choice_target(body.get("id", ""))
            kind, value = body.get("kind"), body.get("value")
            if kind == "permission":
                # "" is the phone's 默认 row: the conversation goes back to the computer's own setting.
                if value != "":
                    self.validate_new_permission(value, body.get("confirmed"))
                _set_permission(tid, value)
            elif kind == "model" and LIVE_MODEL_SWITCH and isinstance(value, str):
                effort = body.get("effort")
                with closing(_delivery_db()) as db, db:
                    if value:
                        full, enum = _variant({"model": value, "effort": effort})
                        effort = full[len(value) + 1:] if full.startswith(value + "-") else ""
                        db.execute("INSERT OR REPLACE INTO model_choices (tid, model, effort, enum) VALUES (?,?,?,?)",
                                   (tid, value, effort, enum))
                    else:
                        db.execute("DELETE FROM model_choices WHERE tid=?", (tid,))
                label = "默认模型"
            else:
                raise ControlError("设置选项无效", 400)
            choices = self._choices(tid, permission=value if kind == "permission" else None)
            if kind == "permission" or value:
                label = choices[kind]["current_label"]
            handler._json({"ok": True, "message": f"已切换为 {label}，下一条消息起生效", "choices": choices})
        except Exception as exc:
            import chats
            if isinstance(exc, chats.ChatError):
                handler._json({"error": str(exc)}, 400)
            else:
                self._http_error(handler, exc)

    def validate_new_permission(self, permission, confirmed):
        import chats
        if not isinstance(permission, str) or permission not in PRESETS:
            raise chats.ChatError("权限选项已变化，请重新选择")
        if permission == "turbo" and confirmed is not True:
            raise chats.ChatError("全自动权限需要先确认")

    def validate_new_references(self, refs):
        import chats
        if not isinstance(refs, list) or any(not isinstance(r, dict) or r.get("kind") not in
                                              ("chat", "file", "folder", "quote") for r in refs):
            raise chats.ChatError("Antigravity 不能用技能，只能引用对话、附文件")

    def prepare_new_submission(self, svc, rid, data, body):
        import chats
        if body.get("permission"):
            data["permission"] = body["permission"]
        self._new_media(svc, rid, data)

    @staticmethod
    def _new_media(svc, rid, data):
        import chats
        media, total = [], 0
        for ident in data.get("attachments", []):
            try:
                image = svc.bridge.attachment(ident)
                if image.get("thread") not in ("new:" + rid, data.get("id") or "new:" + rid):
                    raise chats.ChatError("图片归属不一致")
                item, size = send_picture(image)
            except ControlError as exc:
                raise chats.ChatError(str(exc)) from exc
            media.append(item)
            total += size
        if total > SEND_PICTURE_TOTAL_LIMIT:
            raise chats.ChatError("图片合计太大，这条没有发出去")
        return media

    def run_new(self, svc, rid: str, data: dict, trace) -> None:
        """Warm up the selected model, apply an explicit permission, then send the compiled message."""
        import chats
        try:
            media = self._new_media(svc, rid, data)
        except Exception as exc:
            raise chats.SendNotSubmitted(f"图片未就绪，首条消息未发送：{exc}") from exc
        text = str(data.get("compiled") or data.get("text") or "").strip()
        if not text:
            raise chats.SendNotSubmitted("没有要发的第一句话，尚未创建对话")
        conv_id = str(data.get("id") or "").strip()
        if not conv_id:
            app = _hub(0)
            if app is None:
                raise chats.SendNotSubmitted(f"{NOT_OPEN}，没有建对话")
            try:
                project = _project_for_folder(str(data.get("folder") or ""), projectless=data.get("projectless") is True)
            except ControlError as exc:
                raise chats.SendNotSubmitted(str(exc)) from exc
            if project is None:
                raise chats.SendNotSubmitted("这个文件夹不属于任何 Antigravity 项目，请重新选择")
            first_line = next((line.strip() for line in text.splitlines() if line.strip()), text)
            title = _one_line(first_line, 40) or TITLE_FALLBACK
            trace.phase("antigravity_create", "在 Antigravity 里建对话")
            try:
                model_args = _new_model_args(data.get("settings"))
                answer = _agentapi(["new-conversation", *model_args, f"--title={title}", WARM_UP],
                                   app, timeout=SEND_TIMEOUT, project=project["id"])
            except ControlError as exc:
                if "超时" in str(exc):
                    raise
                raise chats.SendNotSubmitted(f"Antigravity 没有建好对话：{exc}") from None
            response = answer.get("response") if isinstance(answer.get("response"), dict) else {}
            created = response.get("newConversation") if isinstance(response.get("newConversation"), dict) else {}
            conv_id = str(created.get("conversationId") or "").strip()
            if not conv_id:
                raise chats.SendNotSubmitted("Antigravity 没给出新对话的编号，没有建好")
            data.update(id=conv_id, title=title)
            svc._save(rid, "prepared", data, {"message": "对话已建好，正在准备…"})
        trace.phase("antigravity_warm_up", "等预热这一轮答完")
        try:
            self._wait_warm_up(conv_id)
        except ControlError as exc:
            raise chats.SendNotSubmitted(str(exc)) from exc
        try:
            _first_permission(conv_id, data.get("permission"))
        except ControlError as exc:
            raise chats.SendNotSubmitted(str(exc)) from exc
        if media:
            svc._bind(rid, data)
        trace.phase("antigravity_dispatch", "发出第一句话")
        svc._save(rid, "dispatching", data, {"message": "正在发出第一句话…"})
        _send_user_message(conv_id, text, media)
        data["accepted_message"] = "首条消息已送达"

    def handle_new_error(self, svc, rid: str, state: str, data: dict, trace, exc: Exception) -> tuple[bool, bool]:
        import chats
        if state == "prepared":
            return False, True
        if state == "dispatching" and data.get("id"):
            text = str(data.get("compiled") or data.get("text") or "")
            if self._message_seen(str(data["id"]), text):
                data["accepted_message"] = "首条消息已送达"
                svc._save(rid, "accepted", data, {"message": "首条消息已送达"})
                return True, False
            return False, False
        return False, isinstance(exc, chats.SendNotSubmitted) and state != "dispatching"

    def reconcile_new_status(self, svc, rid: str, state: str, data: dict, result: dict) -> tuple[str, dict]:
        if data.get("id") and state in ("dispatching", "unconfirmed"):
            text = str(data.get("compiled") or data.get("text") or "")
            if self._message_seen(str(data["id"]), text):
                state, result = "accepted", {"message": "首条消息已送达"}
                svc._save(rid, state, data, result)
        if state == "prepared":
            state, result = "failed", {"message": "对话已建好，第一句话还没发出；可以继续发送",
                                       "not_submitted": True}
            svc._save(rid, state, data, result)
        return state, result

    # -- pictures

    def _upload_for_chat(self, handler, tid: str, name: str, raw: bytes) -> dict:
        """The shared uploader: checks the conversation, the picture, animation and size, and cleans old drafts."""
        return handler.server.codex.upload(tid, name, raw, self.id)

    def http_upload(self, handler) -> None:
        """An upload bigger than 20 MB is a 400 here (the shared uploader would say 413)."""
        import chats
        import codex_control
        try:
            size = int(handler.headers.get("Content-Length") or 0)
            if not 0 < size <= MAX_PICTURE_BYTES:
                handler.close_connection = True
                raise ControlError("单张图片不能超过 20 MB，没有发给 Antigravity", 400)
            q = handler._query()
            raw = handler.rfile.read(size)
            if len(raw) != size:
                raise ControlError("图片上传不完整，没有发给 Antigravity", 400)
            if q.get("draft"):
                # A new conversation's first-message picture (new_attachments): the shared draft store, as the base
                # class does; run_new re-encodes it before anything is sent.
                new_chats = getattr(handler.server, "new_chats", None)
                if new_chats is None:
                    raise ControlError("新建对话服务未就绪", 409)
                handler._json(new_chats.upload(q["draft"], q.get("name", "图片"), raw))
                return
            handler._json(self._upload_for_chat(handler, q.get("id", ""), q.get("name", "图片"), raw))
        except ControlError as exc:
            handler._json({"error": str(exc)}, exc.status)
        except (codex_control.ControlError, chats.ChatError) as exc:
            handler._json({"error": str(exc)}, getattr(exc, "status", 400))
        except Exception as exc:
            handler._json({"error": str(exc) or "图片没有收到"}, getattr(exc, "status", 400))

    def _with_server_ms(self, handler, started: float, result):
        """11-27 S3: protocol-2 answers say how long this computer spent; old phones see no change."""
        import remote
        ms = remote.server_ms_for(handler, started)
        if ms is None or not isinstance(result, dict):
            return result
        return {**result, "server_ms": ms}

    def http_receipt(self, handler) -> None:
        query = handler._query()
        tid, rid = query.get("id", ""), query.get("request_id", "")
        state, result = "unknown", {}
        with closing(_delivery_db()) as db, db:
            row = db.execute("SELECT * FROM requests WHERE rid=? AND tid=?", (rid, tid)).fetchone()
            if row:
                state, result = row["state"], json.loads(row["result"])
                seen = row["seen"]
                if not seen and state != "rejected" and row["offset"] is not None:
                    messages = _records(_transcript_path(tid))[row["offset"]:]
                    seen = any(m.get("role") == "user" and _same_start(m.get("text"), row["text"])
                               for m in messages)
                    if seen and db.execute("UPDATE requests SET seen=1 WHERE rid=? AND seen=0", (rid,)).rowcount:
                        _log_delivery("conversation_record")
                if seen:
                    state = "accepted"
                    result.update(delivery_state=state, evidence={"source": "conversation_record"})
        handler._json({"id": tid, "request_id": rid, "state": state, "result": result})

    def http_send(self, handler, body: dict) -> None:
        """A message with pictures: every picture is decoded and re-encoded before any of them is sent."""
        import chats
        import time
        started = time.monotonic()
        images = []

        def reject(message, status, reason=""):
            result = {"error": message, "not_submitted": True}
            if reason:
                result["reason_code"] = reason
            if any(key in body for key in ("intent", "draft_id", "expected_turn")):
                result.update(ok=False, request_id=body.get("request_id") or "", draft_id=body.get("draft_id") or "",
                              state="rejected", last_error_code=reason or "send_failed",
                              last_error_text=message, retryable=True)
            handler._json(result, status)

        try:
            rid = str(body.get("request_id") or "")
            digest = _digest(body)
            if rid:
                with _SEND_LOCK:
                    previous = _previous(rid, digest)
                if previous is not None:
                    handler._json(self._with_server_ms(handler, started, previous))
                    return
            ids = body.get("attachments")
            media = []
            total = 0
            if ids:
                if (not isinstance(ids, list) or len(ids) > MAX_PICTURES
                        or any(not isinstance(value, str) or not value for value in ids)
                        or len(set(ids)) != len(ids)):
                    raise ControlError(f"一次最多发 {MAX_PICTURES} 张图片，这条没有发出去", 400)
                images = [handler.server.codex.attachment(value, str(body.get("id") or "")) for value in ids]
                for image in images:
                    item, size = send_picture(image)
                    media.append(item)
                    total += size
                if total > SEND_PICTURE_TOTAL_LIMIT:
                    raise ControlError("图片合计太大，这条没有发出去", 400)
            # The phone's own media field is never forwarded: only the pictures prepared just above may go out.
            payload = {key: value for key, value in body.items() if key != "media"}
            if "references" in body:
                refs = body["references"]
                if not isinstance(refs, list) or any(
                    not isinstance(ref, dict) or ref.get("kind") not in ("chat", "file", "folder", "quote")
                    for ref in refs
                ):
                    raise ControlError("Antigravity 不能用技能，只能引用对话、附文件", 400)
                references = getattr(handler.server, "references", None)
                if references is None:
                    raise ControlError("引用服务暂不可用", 503)
                try:
                    payload["text"], _ = references.compose(
                        self.id, str(body.get("id") or ""), str(body.get("text") or ""), refs)
                except chats.ChatError as exc:
                    if getattr(exc, "reason_code", ""):
                        reject(str(exc), 400, exc.reason_code)
                        return
                    raise ControlError(str(exc), 400) from exc
            if media and not str(payload.get("text") or "").strip():
                payload["text"] = "请查看这些图片。"
            result = self.send(payload, media=media, request_digest=digest)
            for image in images:
                image["used"] = True
                try:
                    handler.server.codex._write_meta(image)
                except Exception:
                    pass
            handler._json(self._with_server_ms(handler, started, result))
        except ControlError as exc:
            reject(str(exc), exc.status)
        except Exception as exc:
            reject("消息没有发出去，请核对后重试", getattr(exc, "status", 400))

    # -- notify
    def notify_conversations(self, limit: int) -> tuple[list[dict], list[dict]]:
        rows = _top_level(_all_rows())
        rows.sort(key=lambda row: (-int(row.get("updated") or 0), row.get("id") or ""))
        recent = []
        for row in rows[:max(0, int(limit or 0))]:
            item = _trim(row)
            item["_running"] = item.get("status") == "running"
            recent.append(item)
        full = []
        for row in rows:
            item = _trim(row)
            item["_running"] = item.get("status") == "running"
            full.append(item)
        return recent, full

    def notify_poll(self, notifier, found, item: dict) -> bool:
        import notify
        conv = (self.id, str(item.get("id") or ""))
        status = item.get("status") or "unknown"
        initial = conv not in notifier.ended
        if initial:
            notifier.ended[conv] = "observed"
            if status != "running":
                return True  # already idle when 遥应 started: not a turn that just ended
        if status == "unknown":
            return True  # cannot tell: leave whatever was already said alone
        path = _transcript_path(item["id"]) if item.get("id") else None
        if status == "running":
            cards = _waiting_cards(str(item.get("id") or ""))
            if cards:
                previous = notifier.running.pop(conv, None) or {}
                started = int(previous.get("since") or item.get("turn_started") or notifier.clock())
                notifier.waiting[conv] = {"since": started, "title": item.get("title", ""), "item": item}
                key = "waiting:" + ",".join(card["id"] for card in cards)
                # One notice for each set of waiting cards: the same card is never told twice.
                if notifier.ended.get(conv) != key:
                    notifier.ended[conv] = key
                    notifier._tell(found, item, {"state": "done", "key": key, "time": "", "asks": True,
                                                 "text": item.get("preview", ""), "started": started,
                                                 "ended": int(notifier.clock()),
                                                 "started_source": "记录" if item.get("turn_started") else "不知道"})
                return True
            # Approved and still running: back to running (said once more only if it had been waiting).
            if notifier.waiting.pop(conv, None) is not None:
                notifier.reported_running.discard(conv)
            started = int(item.get("turn_started") or 0)
            started_iso = notify.time_text(started)
            action = STEP_NAMES.get(_last_tool_name(path), "") if path is not None else ""
            notifier._running(item, {"started": started_iso, "key": str(item.get("updated") or ""),
                                     "action": action})
            if action:
                notifier._step(item, {"action": action}, notifier.relay_on())
            return True
        previous = notifier.running.pop(conv, None) or notifier.waiting.pop(conv, None) or {}
        notifier.waiting.pop(conv, None)
        notifier.reported_running.discard(conv)
        if not previous:
            return True  # it was not seen running: no turn of ours just ended
        key = f"done:{item.get('id')}:{item.get('updated') or 0}"
        if notifier.ended.get(conv) == key:
            return True
        notifier.ended[conv] = key
        failed = path is not None and _last_record_type(path) == "ERROR_MESSAGE"
        started = int(previous.get("since") or item.get("turn_started") or 0)
        try:
            ended = int(item.get("turn_ended") or notifier.clock())
        except (TypeError, ValueError):
            ended = int(notifier.clock())
        notifier._tell(found, item, {"state": "failed" if failed else "done", "key": key, "time": "",
                                     "text": item.get("preview", ""), "started": started, "ended": ended,
                                     "started_source": "记录" if item.get("turn_started") else "不知道"})
        return True


AGENT = AntigravityAgent
