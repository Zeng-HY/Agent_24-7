"""Conversations on this PC for the phone page: Codex desktop threads and Claude desktop sessions.

Nothing here needs a screenshot.

Lists and messages come from the apps' own files:
- Codex: the `threads` table in ~/.codex/state_<n>.sqlite (title, folder, rollout file); each
  conversation is a rollout .jsonl under ~/.codex/sessions.
- Claude: one small index file per Code session in the app's package folder (title, folder,
  transcript id); the conversation is a .jsonl under ~/.claude/projects.

Sending uses each app's own link, then one key press:
- Codex:  codex://threads/<id>?prompt=<text> opens the thread, fills the message box and puts the
          cursor in it; Enter sends. codex://threads/new?prompt=<text>&path=<folder> starts a thread.
- Claude: claude://claude.ai/epitaxy/<session>?r=<random> opens the session (the random tail keeps
          Claude from ignoring a repeated link; the switch can take many seconds on a busy PC); the
          message box ("Prompt") is found through UI Automation, the text is written and read back,
          and the Send button is pressed.
A send counts as delivered only when the message shows up in the conversation file: Codex writes a
UserMessage item, Claude an enqueue record.
"""

from __future__ import annotations

import json
import hashlib
import os
import re
import secrets
import sqlite3
import threading
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path
from datetime import datetime
from urllib.parse import quote, urlsplit
from _ctypes import COMError  # what UI Automation raises through comtypes

import win32api
import win32con
import win32gui
import win32process

import winctl
import pc_clock

HOME = Path.home()
CODEX_HOME = Path(os.environ.get("CODEX_HOME") or HOME / ".codex")
CLAUDE_PROJECTS = HOME / ".claude" / "projects"
LOCALAPPDATA = Path(os.environ.get("LOCALAPPDATA") or HOME / "AppData" / "Local")
APPDATA = Path(os.environ.get("APPDATA") or HOME / "AppData" / "Roaming")

CODEX_PROCESS = "chatgpt.exe"  # the Codex desktop app runs as ChatGPT.exe
CLAUDE_PROCESS = "claude.exe"
URL_PREFILL_LIMIT = 1800       # longer text goes in by paste; a link that long may be cut somewhere
PLACEHOLDER = "…"
MAX_TEXT = 20000
STALE_SECONDS = 20 * 60        # "running" with no file change for this long is shown as unknown
# A claude:// link starts a second Claude.exe that hands it to the running app. On a busy PC that took
# 1-20 s (Claude's main.log, 10-11); the old 6 s limit gave up before the switch, so the first send from
# the phone failed and the session showed up afterwards with an empty message box.
CLAUDE_SWITCH_WAIT = 25
CLAUDE_PROMPT_WAIT = 8         # after the switch, until the session's message box is there
# Keyboard or mouse used this recently: someone is at the PC, and gets the keyboard back after a send (_give_back_keyboard)
KEYBOARD_IN_USE = 120
# UIA_E_ELEMENTNOTAVAILABLE: an element Windows found a moment ago is gone by the time it is read, because Claude drew that
# part of its window anew. Windows names the same number 事件无法调用任何订户.
ELEMENT_GONE = -2147220991
# After a sidebar click Claude logs the switch at once, but a very long session can take half a minute to draw: 37 s
# for one with a 42 MB record (10-12). The whole send has to fit in the 60 s the service gives it.
CLAUDE_SWITCH_TAKEN_WAIT = 45
_FOCUS_LINE = re.compile(rb"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) \[info\] \[CCD\] LocalSessions\.setFocusedSession: sessionId=(\S+)")
CLAUDE_NO_FOLDER = "No folder"  # a new session in no folder: the first item of the folder menu, then the folder button's name
# What Claude's sidebar says of a session after its title (claude.ai's page code, 10-26: waiting on a permission, on a
# question, running, using the browser, unread, idle, done); before Claude 2.1.299 (10-15) it came before the title.
CLAUDE_ROW_STATES = ("Running", "Awaiting input", "Awaiting answer", "Using the browser", "Unread response", "Idle", "Done")
_CLAUDE_ROW_STATE = re.compile("|".join(CLAUDE_ROW_STATES))
# after '<title> ' in a row's name: a state, or the line under the title ('Started by Claude from <parent>', 'Started
# from a suggestion in <project>'), with or without a state before it
_CLAUDE_ROW_ENDING = re.compile(rf"(?:(?:{_CLAUDE_ROW_STATE.pattern}) )?Started (?:by|from) .+|{_CLAUDE_ROW_STATE.pattern}")
_CLAUDE_ROW_ID = re.compile(r"_r_[0-9a-z]+_(local_[0-9a-fA-F-]{36})")  # React's id for a row's part, then the session id

# buttons that always sit around Claude's message box; the phone lists only the others
# Get more usage: the usage-limit notice above the box ("Approaching weekly usage limit · Resets … · Get more usage ·
# Dismiss"), shown on the phone as a choice Claude waited on (10-16). The notice is a status bar, and nothing in a status
# bar is a question any more (in_notice); the name stays here too.
CLAUDE_FIXED_BUTTONS = {"Add", "Press and hold to record", "Dictation settings", "Send", "Stop", "Dismiss", "Auto",
                        "Attach", "Voice mode", "Show more", "Show less", "New messages", "Get more usage"}
# "Scroll to bottom" shows up whenever the desktop chat is scrolled up; like the other page-moving and
# attachment buttons it is not a question Claude is waiting on, so it must not count as a pending option
# Usage: the meter by the model; "Usage: Context 527k / 1M (53%), Weekly · …", but "Usage, Weekly · all models: 38%, …"
# while a conversation has no context figure yet, and that one was shown on the phone as a choice Claude waited on (10-14)
CLAUDE_FIXED_PREFIXES = ("Model:", "Effort:", "Usage:", "Usage,", "Permission", "Environment:",
                         "Folder:", "Claude thinks longer with Max effort", "Scroll ", "Jump to", "Remove ")
OPTION_TYPES = ("ButtonControl", "RadioButtonControl", "CheckBoxControl", "ListItemControl", "MenuItemControl",
                "HyperlinkControl", "TabItemControl", "EditControl", "ComboBoxControl")
# Claude's new window asks a question (AskUserQuestion) in a card of this class among the messages, not in the dock (10-26);
# each of its options is a button of the second class, which takes a real click only (10-27)
CLAUDE_QUESTION_CARD = "epitaxy-approval-card"
CLAUDE_ANSWER_OPTION = "epitaxy-answer-option"
# A side chat (Claude 5.11492.5.0, 11-17) opens as a column right of the session, in the same page: its region and its
# composer's group are both named "Side chat", and it has a "Prompt" box and a "Send" of its own (uia-side-chat-open.txt).
CLAUDE_SIDE_CHAT = "Side chat"
# 11-26 P6: a picture pasted into Claude's box can take a while to show as a card on a loaded PC (the box read 0 cards for
# 8 s), and one card can carry two "Remove" buttons, so the check counts cards and wants the count to hold still.
CLAUDE_ATTACH_WAIT = 20          # seconds after one paste until its card has to be there
CLAUDE_IMAGES_WAIT = 35          # seconds all the pictures of one send may take together: the phone gives the whole send 60
CLAUDE_ATTACH_SETTLE = 0.6       # the count has to stay this long at the number wanted, then it is taken
CLAUDE_ATTACH_RECALL_WAIT = 3    # after taking the pictures back, wait this long and count again for cards that came late
CLAUDE_CARD_NEAR = 24            # pixels: the Remove buttons of one card sit within this of each other


def claude_remove_kind(name: str) -> str:
    """What a Claude "Remove …" button takes away as a category: image / attachment / file / other. Only the category is
    ever logged, never the file name (11-26 P6)."""
    match = re.match(r"^Remove\s+(image|attachment|file)\b", name or "", re.I)
    return match.group(1).casefold() if match else "other"


def claude_control_key(control):
    """The identity of one element of Claude's page: its RuntimeId (Windows gives the same one to the same element even
    when it hands out a new wrapper object), or else this object. Used to tell one attachment card from another."""
    try:
        runtime = control.GetRuntimeId()
        if runtime:
            return ("runtime", tuple(int(v) for v in runtime))
    except Exception:
        pass
    return ("element", id(control))


def claude_control_point(control):
    """Where a control sits, rounded to whole pixels: (x, y) of its middle, or None when that cannot be read."""
    try:
        rect = control.BoundingRectangle
        return (round((rect.left + rect.right) / 2), round((rect.top + rect.bottom) / 2))
    except Exception:
        return None


def claude_parent_type(control) -> str:
    """The control type of a control's parent, for the attachment probe; "?" when it cannot be read."""
    try:
        return str(getattr(control.GetParentControl(), "ControlTypeName", "") or "")[:40] or "?"
    except Exception:
        return "?"


def in_notice(kinds: list[str]) -> bool:
    """Whether a control whose ancestors in the dock are these control types sits in a notice bar. Claude's notices
    (the usage limit, 10-16) are status bars; a question (AskUserQuestion, recorded 10-11) is a group and never is."""
    return "StatusBarControl" in kinds


def question_card(ctrl) -> bool:
    """Whether this is one of the question cards of Claude's new window rather than the dock. The class must be there as a
    word of its own: the dock's classes hold '[&_.epitaxy-approval-card]:shrink' (10-27), and the dock was taken for a card."""
    try:
        return CLAUDE_QUESTION_CARD in (ctrl.ClassName or "").split()
    except Exception:
        return False


def answer_option(ctrl) -> bool:
    """Whether this is an option of such a question card (not Other, Skip, Next or Submit)."""
    try:
        return CLAUDE_ANSWER_OPTION in (ctrl.ClassName or "").split()
    except Exception:
        return False


def approval_dock(ctrl) -> bool:
    """Whether this is the dock that holds Claude's message box and, above it, its questions. The class must be there as
    a word of its own: the dock's own classes hold variants such as '[&_.epitaxy-approval-card]:shrink' (10-27), and parts
    below it can mention 'approval-dock' (--approval-dock-floor) without being the dock."""
    try:
        return "group/approval-dock" in (ctrl.ClassName or "").split()
    except Exception:
        return False


def claude_session_control(name: str) -> bool:
    """Whether a control name is Claude's own session-stopping button (Stop, Stop N nested sessions, ...), never a question."""
    text = (name or "").strip()
    if not text:
        return False
    return "nested session" in text.casefold() or text == "Stop" or text.startswith("Stop ")


def claude_prompt_block_indices(rows) -> set[int]:
    """Row indices belonging to the first-level block(s) under the approval dock that hold EditControl 'Prompt'.
    Controls inside Claude's composer block (Add, Stop, Stop N nested sessions, dictation, ...) are never question options."""
    blocks: list[list[int]] = []
    prompt_blocks: set[int] = set()
    current = -1
    for idx, (ctrl, depth) in enumerate(rows):
        if depth == 1:
            current = len(blocks)
            blocks.append([idx])
        elif depth > 1 and current >= 0:
            blocks[current].append(idx)
        else:
            current = -1
            continue
        try:
            if ctrl.ControlTypeName == "EditControl" and (ctrl.Name or "").strip() == "Prompt":
                prompt_blocks.add(current)
        except Exception:
            continue
    out: set[int] = set()
    for b in prompt_blocks:
        out.update(blocks[b])
    return out


def _folder_path_key(raw, require_absolute=True):
    """A folder path in the one form two paths are compared in (resolved; without case on Windows), or None. A bare
    name ('project') is no path when require_absolute: resolved against the current folder it would name another."""
    text = (raw or "").strip()
    if not text:
        return None
    try:
        path = Path(text)
        if require_absolute and not path.is_absolute():
            return None
        resolved = str(path.resolve())
    except (OSError, ValueError):
        return None
    return resolved.casefold() if os.name == "nt" else resolved


def _folder_button_path(button_or_name):
    """The folder a new-session page's 'Folder: …' button names (Claude 6.28899, 11-24): the full path after 'Folder: ',
    or else the one in its HelpText; None for any other button or a name without a full path."""
    if isinstance(button_or_name, str):
        name, help_text = button_or_name, ""
    else:
        try:
            name = button_or_name.Name or ""
        except Exception:
            name = ""
        try:
            help_text = getattr(button_or_name, "HelpText", "") or ""
        except Exception:
            help_text = ""
    if not name.startswith("Folder: "):
        return None
    return _folder_path_key(name[len("Folder: "):]) or _folder_path_key(help_text)


class ChatError(Exception):
    """Something the person can act on."""


class SendNotSubmitted(ChatError):
    not_submitted = True
    code = 'desktop_unavailable'


class InputNotSubmitted(SendNotSubmitted):
    code = 'input_not_ready'

    def __init__(self, message: str, detail: str = ''):
        super().__init__(message)
        self.detail = detail  # for the log only: the phone's text is the message


DRAFT_SHOWN = 2000  # how much of the box's text the phone is shown, and so can name back to replace


class DesktopDraft(InputNotSubmitted):
    """Claude's message box holds text that is not this message: someone's draft, or a key pressed on the PC (10-12: an
    'e'). It is never overwritten on its own; the phone shows it and may send again naming that exact text to replace."""
    code = 'desktop_draft'

    def __init__(self, message: str, draft: str):
        super().__init__(message)
        self.draft = draft


def require_send_desktop():
    if not winctl.input_desktop_ready():
        raise SendNotSubmitted('电脑已锁屏或交互桌面不可用，尚未发送；解锁后可恢复草稿再发送')


# ---------------------------------------------------------------- text helpers

_WS = re.compile(r"[\s​‌‍﻿]+")
_CLAUDE_TAGS = re.compile(
    r"<(system-reminder|command-name|command-message|command-args|local-command-stdout|local-command-stderr|"
    r"session-mentions|local-command-caveat)>.*?</\1>", re.S)


def norm(text: str) -> str:
    """For matching: no whitespace, one Unicode form."""
    return _WS.sub("", unicodedata.normalize("NFC", text or ""))


def one_line(text: str, n: int = 100) -> str:
    text = " ".join((text or "").split())
    return text if len(text) <= n else text[: n - 1] + "…"


def plain(text: str) -> str:
    """Markdown marks out, for one-line previews."""
    text = re.sub(r"```[a-zA-Z0-9_-]*", " ", text or "")
    text = re.sub(r"\*\*|__|`|^#+\s*|^\s*[-*]\s+|\|", " ", text, flags=re.M)
    return re.sub(r"\[([^\]]+)\]\((?:<[^>\n]*>|[^)]+)\)", r"\1", text)


_MEM_CITATION = re.compile(r"\s*<oai-mem-citation>[\s\S]*?(?:</oai-mem-citation>|$)")
_FILE_CITATION = re.compile(r':codex-file-citation\{((?:[^{}"]|"[^"]*")*)\}')


def codex_answer(text: str) -> str:
    """A Codex answer as the phone shows it (10-27). Codex ends some answers with the memory notes it used
    (<oai-mem-citation>…</oai-mem-citation>), which its desktop does not show: left out. It names a file it made as
    :codex-file-citation{path="D:\\…\\x.docx" purpose="output"}, which its desktop draws as a file card: made a link to
    that file, so the phone lists it with the conversation's files (message_files.references) and can fetch it."""
    if "<oai-mem-citation>" in text:
        text = _MEM_CITATION.sub("", text).rstrip()
    return _FILE_CITATION.sub(_file_link, text) if ":codex-file-citation{" in text else text


def _file_link(match: re.Match) -> str:
    path = dict(re.findall(r'(\w+)="([^"]*)"', match[1])).get("path", "").strip()
    if not re.match(r"[A-Za-z]:[\\/]", path):
        return f"`{path}`" if path else ""
    path = path.replace("\\", "/")  # in a link a backslash before . or _ reads as an escape and is dropped
    name = re.sub(r"([`\[\]])", r"\\\1", path.rsplit("/", 1)[-1])  # what a file name may hold that would end the label
    return f"[{name}](<{path}>)"


def clean_text(text: str) -> str:
    """The message as it will be sent; checks it is sendable."""
    text = (text or "").replace("\r\n", "\n").strip()
    if not text:
        raise ChatError("没有要发送的文字")
    if len(text) > MAX_TEXT:
        raise ChatError(f"太长了（{len(text)} 字），一次最多 {MAX_TEXT} 字")
    return text


def task_notice(text: str) -> str | None:
    """A background-task notice that Claude Code writes as a user message: keep only its summary."""
    if not text.lstrip().startswith("<task-notification>"):
        return None
    found = re.search(r"<summary>(.*?)</summary>", text, re.S)
    return "后台任务：" + (found.group(1).strip() if found else "有结果了")


def clean_claude_user(text: str) -> str:
    return _CLAUDE_TAGS.sub("", text or "").strip()


_SLASH = re.compile(r"/[A-Za-z][\w:.-]{0,63}(?:\s[\s\S]*)?")  # a message that is one slash command
_COMMAND_NAME = re.compile(r"<command-name>\s*(.*?)\s*</command-name>", re.S)
_COMMAND_ARGS = re.compile(r"<command-args>\s*(.*?)\s*</command-args>", re.S)
_COMMAND_OUTPUT = re.compile(r"<local-command-(?:stdout|stderr)>")


def claude_command(text: str) -> str:
    """The slash command a Claude user line holds, as typed ("/compact", "/model opus"); '' for anything else. Claude
    records a command in tags, never as the words sent, so a /compact from the phone stayed 排队中 for good (10-20)."""
    name = _COMMAND_NAME.search(text or "")
    if not name or not name.group(1):
        return ""
    command = name.group(1) if name.group(1).startswith("/") else "/" + name.group(1)
    args = _COMMAND_ARGS.search(text)
    return f"{command} {args.group(1)}" if args and args.group(1) else command


def clean_codex_user(text: str) -> str:
    text = (text or "").strip()
    envelope=re.fullmatch(r'<send_user_message_question_reply>\s*([\s\S]*?)\s*</send_user_message_question_reply>',text)
    if envelope:
        try:
            answers=json.loads(envelope[1])
            if isinstance(answers,list) and answers and all(isinstance(v,dict) and isinstance(v.get('answer'),str) and isinstance(json.loads(v.get('questionItemId','null')),list) and json.loads(v['questionItemId'])[0]=='request_user_input_async' for v in answers):
                return '\n\n'.join(v['answer'] for v in answers)
        except (ValueError,TypeError,KeyError,IndexError):pass
    if text.startswith("<heartbeat>"):
        return "[自动任务]"
    if text.startswith("# Files mentioned by the user"):
        files = len(re.findall(r"^## (?!My request).+?:", text, re.M))
        found = re.search(r"^## My request[^\n]*:\s*\n", text, re.M)
        body = text[found.end():].strip() if found else ""
        return (f"[附件 {files} 个] " if files else "[附件] ") + body
    return text


def _join_text(content) -> str:
    if isinstance(content, str):
        return content
    parts = []
    for block in content or []:
        if isinstance(block, dict) and isinstance(block.get("text"), str):
            parts.append(block["text"])
    return "\n".join(parts)


def _strip_unc(path: str) -> str:
    return path[4:] if path.startswith("\\\\?\\") else path


# ---------------------------------------------------------------- reading files


def read_tail_span(path: Path, nbytes: int) -> tuple[list[bytes], int, int]:
    """Whole lines from the last nbytes of a file, where in the file the first of them starts (0: at its start) and
    where the read stopped."""
    with open(path, "rb") as f:
        f.seek(0, 2)
        size = f.tell()
        offset = max(0, size - nbytes)
        f.seek(offset)
        data = f.read(size - offset)
    if offset:
        cut = data.find(b"\n")
        data = data[cut + 1:] if cut >= 0 else b""
    return [ln for ln in data.split(b"\n") if ln.strip()], size - len(data), size


def read_tail(path: Path, nbytes: int) -> tuple[list[bytes], bool]:
    """Whole lines from the last nbytes of a file, and whether the start of the file was reached."""
    lines, first, _ = read_tail_span(path, nbytes)
    return lines, first == 0


def read_from(path: Path, offset: int) -> list[bytes]:
    """Lines written after offset (the size noted before a send)."""
    with open(path, "rb") as f:
        f.seek(0, 2)
        size = f.tell()
        if size < offset:  # rewritten meanwhile: look at the recent part instead
            offset = max(0, size - (1 << 20))
        f.seek(offset)
        data = f.read(size - offset)
    return [ln for ln in data.split(b"\n") if ln.strip()]


def file_size(path: Path | None) -> int:
    try:
        return path.stat().st_size if path else 0
    except OSError:
        return 0


# ---------------------------------------------------------------- Codex threads


def codex_db() -> Path | None:
    found = []
    for p in CODEX_HOME.glob("state_*.sqlite"):
        m = re.fullmatch(r"state_(\d+)", p.stem)
        if m:
            found.append((int(m.group(1)), p))
    return max(found)[1] if found else None


_codex_title_cache = (None, {})
_codex_title_lock = threading.Lock()


def _codex_titles():
    """Codex's sidebar index is append-only between compactions. Last name wins."""
    global _codex_title_cache
    path = CODEX_HOME / "session_index.jsonl"
    try:
        with _codex_title_lock:
            st = path.stat()
            key = (path, st.st_ino, st.st_size, st.st_mtime_ns)
            if _codex_title_cache[0] == key:
                return _codex_title_cache[1]
            names = {}
            with path.open("rb") as source:
                for raw in source:
                    try:
                        row = json.loads(raw)
                    except (ValueError, UnicodeError):
                        continue
                    if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                        continue
                    name = row.get("thread_name")
                    if isinstance(name, str):
                        names[row["id"]] = name.strip()
            _codex_title_cache = key, names
            return names
    except OSError:
        return {}


def _codex_rows(where: str, args: tuple, limit: int) -> list[dict]:
    db = codex_db()
    if db is None:
        return []
    con = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True, timeout=3)
    try:
        cols = {r[1] for r in con.execute("pragma table_info(threads)")}

        def col(name: str, fallback: str) -> str:
            return name if name in cols else fallback

        sql = ("select id, " + col("name", "''") + ", title, cwd, rollout_path, "
               + col("updated_at_ms", "updated_at * 1000") + ", " + col("is_pinned", "0") + ", " + col("created_at_ms", col("created_at", "0") + " * 1000")
               + ", " + col("attached_thread_parent_id", "''")
               + " from threads where archived = 0 and " + where
               + " order by 6 desc limit ?")
        rows = con.execute(sql, args + (limit,)).fetchall()
    finally:
        con.close()
    out = []
    titles = _codex_titles()
    for tid, name, title, cwd, rollout, updated, pinned, created, attached_parent in rows:
        cwd = _strip_unc(cwd or "")
        label = titles.get(tid) or (name or "").strip()
        if not label:
            first = clean_codex_user(title or "").strip().splitlines()
            label = one_line(first[0], 60) if first else ""
        row = {"app": "codex", "id": tid, "title": label or "（无标题）", "cwd": cwd,
               "folder": Path(cwd).name if cwd else "", "updated": int(updated or 0),
               "path": _strip_unc(rollout or ""), "pinned": bool(pinned), "created": int(created or 0)}
        ap = str(attached_parent or "").strip()
        if ap:
            row["attached_parent"] = ap
        out.append(row)
    return out


def codex_threads(limit: int = 60) -> list[dict]:
    # Not the codex exec runs either: the desktop does not list them, and the translation workflows had made 2 115 of 3 045
    # threads (10-14). Reading them all, titles of up to a million characters included, took 0.46 s of the 0.5 s the
    # sidebar waited for; without them 0.04 s. A database without the source column is read as before.
    where = "coalesce(thread_source, '') not in ('subagent', 'guardian_review')"
    try:
        return _codex_rows(where + " and coalesce(source, '') != 'exec'", (), limit)
    except sqlite3.OperationalError:
        return _codex_rows(where, (), limit)


def codex_thread(thread_id: str) -> dict | None:
    rows = _codex_rows("id = ?", (thread_id,), 1)
    return rows[0] if rows else None


def codex_new_thread_since(ms: int, text: str) -> dict | None:
    """The thread a 'new conversation' send created: started after ms, first message matching."""
    want = norm(text)[:40]
    for item in _codex_rows("coalesce(" + "created_at_ms" + ", created_at * 1000) >= ?", (ms - 2000,), 10):
        path = Path(item["path"])
        if not path.is_file():
            continue
        lines, _ = read_tail(path, 1 << 20)
        msgs, _ = parse_codex(lines)
        if any(m["role"] == "user" and want and want in norm(m["text"]) for m in msgs):
            return item
    return None


# ---------------------------------------------------------------- Claude sessions


def claude_main_logs() -> list[Path]:
    packages = LOCALAPPDATA / "Packages"
    logs = [pkg / "LocalCache" / "Local" / "Claude" / "logs" / "main.log" for pkg in packages.glob("Claude_*")] if packages.is_dir() else []
    return [p for p in logs + [LOCALAPPDATA / "Claude" / "logs" / "main.log"] if p.is_file()]


def claude_focus_logged(conv_id: str, since: float) -> bool:
    """Claude's own log says it switched to this session at or after since (time.time(); the log has local time to the
    second). Its lines are not always in time order, so the whole tail is read."""
    after = datetime.fromtimestamp(since - 1).strftime("%Y-%m-%d %H:%M:%S").encode()
    for path in claude_main_logs():
        try:
            lines, _ = read_tail(path, 64 << 10)
        except OSError:
            continue
        for raw in lines:
            m = _FOCUS_LINE.match(raw.rstrip(b"\r"))
            if m and m[1] >= after and m[2].decode(errors="replace") == conv_id:
                return True
    return False


def claude_index_dirs() -> list[Path]:
    dirs = []
    packages = LOCALAPPDATA / "Packages"
    if packages.is_dir():
        for pkg in packages.glob("Claude_*"):
            d = pkg / "LocalCache" / "Roaming" / "Claude" / "claude-code-sessions"
            if d.is_dir():
                dirs.append(d)
    d = APPDATA / "Claude" / "claude-code-sessions"
    if d.is_dir():
        dirs.append(d)
    return dirs


_index_cache: dict[str, tuple[int, dict]] = {}
_transcript_cache: dict[str, Path] = {}
RECORD_MISS_SECONDS = 60.0  # how long a conversation whose record file was not found is not looked for again
_record_miss: dict[str, float] = {}
# 12-16: a row's time is its record's last user or assistant line, not the file's last write. Claude Code appends
# lines without a time (cost-state, api-request-route, last-prompt) when a session closes: Claude Desktop updating
# itself at 04:27 closed every session it held, and fifteen rows jumped to 04:27 with nothing said in them.
RECORD_TAIL_WINDOWS = (256 << 10, 4 << 20)  # bytes read back from the end; the larger only when the first has no message
_record_time_cache: dict[str, tuple[tuple[int, int], int]] = {}
# Callables that return more Claude session index files (Path) for claude_sessions(). The Claude adapter registers
# Teleply's own index of windowless conversations here, so this shared file imports no agent-private module.
claude_extra_index_sources: list = []


def claude_sessions(limit: int = 60, pending: bool = False) -> list[dict]:
    """pending: also sessions Claude has not yet linked to their record (cliSessionId; cli is None then). A new one
    stays unlinked for 6-7 s after its record holds the first message (10-12); only the new-conversation check wants it."""
    out, seen, seen_cli = [], set(), set()
    sources = [(f, False) for base in claude_index_dirs() for f in base.glob("*/*/local_*.json")]
    for source in list(claude_extra_index_sources):
        try:
            sources.extend((Path(f), True) for f in source())
        except Exception:
            continue
    for f, extra in sources:
        try:
            mtime = f.stat().st_mtime_ns
        except OSError:
            continue
        hit = _index_cache.get(str(f))
        if hit and hit[0] == mtime:
            d = hit[1]
        else:
            try:
                raw = json.loads(f.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            d = {k: raw.get(k) for k in ("sessionId", "cliSessionId", "cwd", "originCwd", "title",
                                         "lastActivityAt", "isArchived", "spawnedFrom",
                                         "forkedFromSessionId", "lineageDetached")}
            _index_cache[str(f)] = (mtime, d)
        cli_key = str(d.get("cliSessionId") or "").strip().lower()
        if extra and cli_key in seen_cli:
            continue  # Claude Desktop already lists this conversation (even archived): no second entry for it
        if not extra and cli_key:
            seen_cli.add(cli_key)
        if d.get("isArchived") or not d.get("sessionId") or not (d.get("cliSessionId") or pending) or d["sessionId"] in seen:
            continue
        seen.add(d["sessionId"])
        cwd = d.get("cwd") or d.get("originCwd") or ""
        entry = {"app": "claude", "id": d["sessionId"], "title": (d.get("title") or "").strip() or "（无标题）",
                 "cwd": cwd, "folder": Path(cwd).name if cwd else "", "updated": int(d.get("lastActivityAt") or 0),
                 "cli": d.get("cliSessionId"), "origin": d.get("originCwd") or cwd, "pinned": False}
        if isinstance(d.get("spawnedFrom"), dict):
            entry["spawned_from"] = d["spawnedFrom"]
        if isinstance(d.get("forkedFromSessionId"), str) and d["forkedFromSessionId"].strip():
            entry["forked_from"] = d["forkedFromSessionId"].strip()
        if d.get("lineageDetached"):
            entry["lineage_detached"] = True
        if extra:
            entry["headless"] = True  # exists only in Teleply's own index: Claude Desktop has no tab for it
        entry["updated"] = max(entry["updated"], claude_record_ms(entry))
        out.append(entry)
    out.sort(key=lambda x: -x["updated"])
    return out[:limit]


def claude_transcript(item: dict) -> Path | None:
    cli = item.get("cli")
    if not cli:
        return None
    hit = _transcript_cache.get(cli)
    if hit is not None and hit.exists():
        return hit
    for cwd in (item.get("origin"), item.get("cwd")):
        if cwd:
            p = CLAUDE_PROJECTS / re.sub(r"[^A-Za-z0-9]", "-", cwd) / f"{cli}.jsonl"
            if p.exists():
                _transcript_cache[cli] = p
                return p
    for p in CLAUDE_PROJECTS.glob(f"*/{cli}.jsonl"):
        _transcript_cache[cli] = p
        return p
    return None


def claude_record_ms(item: dict) -> int:
    cli = item.get("cli")
    if not cli:
        return 0
    missed = _record_miss.get(cli)
    if missed is not None and time.monotonic() - missed < RECORD_MISS_SECONDS:
        return 0
    path = claude_transcript(item)
    if path is None:
        _record_miss[cli] = time.monotonic()
        return 0
    try:
        st = path.stat()
    except OSError:
        _record_miss[cli] = time.monotonic()
        return 0
    _record_miss.pop(cli, None)
    # a record with no message in it yet (a conversation just started) keeps the file's time
    return claude_last_message_ms(path, st) or st.st_mtime_ns // 1_000_000


def claude_last_message_ms(path: Path, st: os.stat_result) -> int:
    """Unix ms of the last user or assistant line in a Claude record, read from its end; 0 when none is found."""
    key = str(path)
    signature = (st.st_size, st.st_mtime_ns)
    hit = _record_time_cache.get(key)
    if hit and hit[0] == signature:
        return hit[1]
    found = 0
    try:
        with path.open("rb") as f:
            for window in RECORD_TAIL_WINDOWS:
                start = max(0, st.st_size - window)
                f.seek(start)
                lines = f.read(st.st_size - start).split(b"\n")
                if start:
                    lines = lines[1:]  # the first piece may start inside a line
                found = _last_message_time(lines)
                if found or not start:
                    break
    except OSError:
        return 0
    _record_time_cache[key] = (signature, found)
    return found


def _last_message_time(lines: list[bytes]) -> int:
    for raw in reversed(lines):
        if b'"timestamp"' not in raw:
            continue
        try:
            record = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(record, dict) or record.get("type") not in ("user", "assistant"):
            continue
        try:
            return int(datetime.fromisoformat(str(record["timestamp"]).replace("Z", "+00:00")).timestamp() * 1000)
        except (KeyError, ValueError, TypeError, OverflowError):
            continue
    return 0


# ---------------------------------------------------------------- one conversation


def find(app: str, conv_id: str) -> dict:
    from agents import registry
    from agents.base import NotFound, UnknownAgent
    try:
        return registry.get(app).find(conv_id)
    except UnknownAgent:
        raise ChatError(f"不认识的应用 {app}") from None
    except NotFound as exc:
        raise ChatError(str(exc)) from None


def conv_path(item: dict) -> Path | None:
    from agents import registry
    return registry.get(item["app"]).transcript_path(item)


def _codex_command(item: dict) -> str:
    parsed = item.get("parsed_cmd") or []
    if parsed and isinstance(parsed[0], dict):
        p = parsed[0]
        if p.get("type") == "read" and p.get("name"):
            return "读 " + str(p["name"])
        if p.get("cmd"):
            return one_line(str(p["cmd"]), 120)
    cmd = item.get("command")
    if isinstance(cmd, list) and cmd:
        return one_line(str(cmd[-1]), 120)
    return one_line(str(cmd or "命令"), 120)


_CODEX_IMAGE_LINE = re.compile(r"^\s*\[附图\]\s+(.+?)\s*(?:（[^）]*）|\([^)]*\))\s*$")
_HOOK_PROMPT_TAG = re.compile(r"^\s*<hook_prompt\b[^>]*>([\s\S]*?)</hook_prompt>\s*$")
_RUI_BLOCKED_ZH = re.compile(r"Tool call blocked by PreToolUse hook:\s*用户在手机上回答了：([\s\S]+?)(?:。按这个继续|\. Tool:|$)")
_RUI_BLOCKED_EN = re.compile(r"Tool call blocked by PreToolUse hook:[\s\S]*?Their answer:\s*([\s\S]+?)(?:\s*--\s*Treat this|\. Tool:|$)")


def _unwrap_hook_prompt(text: str) -> tuple[str, bool]:
    m = _HOOK_PROMPT_TAG.match(text or "")
    if not m:
        return text, False
    return m.group(1).strip(), True


def _hook_prompt_item_text(item: dict) -> str:
    if not isinstance(item, dict):
        return ""
    fragments = item.get("fragments")
    if isinstance(fragments, list) and fragments:
        parts = []
        for frag in fragments:
            if isinstance(frag, str) and frag.strip():
                parts.append(frag)
            elif isinstance(frag, dict):
                t = frag.get("text") or frag.get("content") or ""
                if isinstance(t, str) and t.strip():
                    parts.append(t)
        if parts:
            raw = "\n".join(parts).strip()
            unwrapped, _ = _unwrap_hook_prompt(raw)
            return unwrapped
    raw = _join_text(item.get("content")) if item.get("content") is not None else str(item.get("text") or "")
    unwrapped, _ = _unwrap_hook_prompt(raw.strip())
    return unwrapped


def _parse_rui_questions(raw_args: object) -> list[dict]:
    data = raw_args
    if isinstance(raw_args, str):
        try:
            data = json.loads(raw_args)
        except ValueError:
            return []
    if not isinstance(data, dict):
        return []
    qs = data.get("questions")
    if not isinstance(qs, list):
        return []
    out = []
    for idx, q in enumerate(qs):
        if isinstance(q, dict) and str(q.get("question") or "").strip():
            out.append({
                "id": str(q.get("id") or f"q{idx + 1}"),
                "header": str(q.get("header") or "").strip(),
                "question": str(q.get("question") or "").strip(),
            })
    return out


def _extract_rui_hook_answer(output: object) -> str | None:
    if not isinstance(output, str) or "PreToolUse hook" not in output:
        return None
    for pat in (_RUI_BLOCKED_ZH, _RUI_BLOCKED_EN):
        m = pat.search(output)
        if m:
            ans = m.group(1).strip()
            if ans:
                return ans
    return None


def _format_rui_qa(questions: list[dict], raw_answer: str) -> tuple[str, str]:
    """Build (question_text, answer_text) for a hook-answered request_user_input pair."""
    if not questions:
        return "", f"你在手机上的回答：{raw_answer}"
    if len(questions) == 1:
        q = questions[0]
        label = f"{q['header']}：{q['question']}" if q["header"] and q["header"] != q["question"] else q["question"]
        q_text = f"提问：{label}"
        ans = raw_answer
        prefix = q["id"] + "="
        if ans.startswith(prefix):
            ans = ans[len(prefix):].strip()
        return q_text, f"你在手机上的回答：{ans}"

    q_lines = ["提问："]
    for q in questions:
        label = f"{q['header']}：{q['question']}" if q["header"] and q["header"] != q["question"] else q["question"]
        q_lines.append(f"- {label}")

    parsed_map: dict[str, str] = {}
    for seg in raw_answer.split("；"):
        if "=" in seg:
            k, v = seg.split("=", 1)
            parsed_map[k.strip()] = v.strip()
    if parsed_map:
        a_lines = ["你在手机上的回答："]
        for q in questions:
            title = q["header"] or q["question"]
            a_lines.append(f"- {title}：{parsed_map.get(q['id'], '')}")
        return "\n".join(q_lines), "\n".join(a_lines)
    return "\n".join(q_lines), f"你在手机上的回答：{raw_answer}"


def _extract_codex_images(text: str) -> tuple[str, list[dict]]:
    """Turn '[附图] <path>（…）' lines pointing into codex-images or claude-images into image attachment dicts."""
    if "[附图]" not in (text or ""):
        return text, []
    kept_lines: list[str] = []
    images: list[dict] = []
    for line in (text or "").splitlines():
        m = _CODEX_IMAGE_LINE.match(line)
        if m:
            raw_path = m.group(1).strip().strip('"').strip("'")
            parts = [p.lower() for p in Path(raw_path).parts]
            if "codex-images" in parts or "claude-images" in parts:
                p = Path(raw_path)
                stem = p.stem
                if re.fullmatch(r"[a-f0-9]{32}", stem):
                    images.append({
                        "id": stem,
                        "name": p.name,
                        "url": "/api/codex/image?id=" + stem,
                        "thumbnail": "/api/codex/image?thumb=1&id=" + stem,
                        "path": raw_path,
                    })
                else:
                    ident = hashlib.sha256(raw_path.encode("utf-8")).hexdigest()[:32]
                    images.append({"id": ident, "name": p.name, "path": raw_path})
                continue
        kept_lines.append(line)
    if not images:
        return text, []
    return "\n".join(kept_lines).strip(), images


def _codex_delegation_raw_text(item: dict) -> str:
    """Raw unescaped <input> text from a codex_delegation FunctionCallOutput, or ''."""
    if (item.get("type") != "FunctionCallOutput" or item.get("namespace") != "codex_app"
            or item.get("name") not in ("create_thread", "send_message_to_thread")):
        return ""
    output = item.get("output")
    if not isinstance(output, str):
        return ""
    match = re.fullmatch(
        r"\s*<codex_delegation>\s*<source_thread_id>\s*"
        r"([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})"
        r"\s*</source_thread_id>\s*<input>([\s\S]*?)</input>\s*</codex_delegation>\s*", output)
    if not match:
        return ""
    return match[2].strip().replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")


def _codex_delegation(item: dict, thread_id: str = "") -> dict | None:
    """The desktop displays this narrow tool envelope as an incoming message."""
    if (item.get("type") != "FunctionCallOutput" or item.get("namespace") != "codex_app"
            or item.get("name") not in ("create_thread", "send_message_to_thread")):
        return None
    output = item.get("output")
    if not isinstance(output, str):
        return None
    match = re.fullmatch(
        r"\s*<codex_delegation>\s*<source_thread_id>\s*"
        r"([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})"
        r"\s*</source_thread_id>\s*<input>([\s\S]*?)</input>\s*</codex_delegation>\s*", output)
    if not match:
        return None
    # Match the desktop's envelope escaping without interpreting its body as XML.
    text = match[2].strip().replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")
    if not text:
        return None
    cleaned, images = _extract_codex_images(text)
    msg: dict = {"role": "user", "text": cleaned, "source_id": item.get("id"), "source_thread_id": match[1]}
    if images:
        msg["images"] = images
    if not (thread_id and match[1].lower() == thread_id.lower()):
        msg["origin"] = "other_chat"
    return msg


_BLOCK_OPEN = re.compile(r"\[遥应·(挂靠清单|接力交接|你离开期间|侧边提问|交回结论|引用) v([0-9]+)\]\r?\n")


def split_teleply_blocks(text: str) -> tuple[str, list[dict]]:
    rest = text.lstrip()
    blocks = []
    while opening := _BLOCK_OPEN.match(rest):
        kind, version = opening.groups()
        closing = re.compile(r"^" + re.escape(f"[/遥应·{kind} v{version}]") + r"\r?$", re.M)
        end = closing.search(rest, opening.end())
        if not end:
            break
        try:
            number = int(version)
        except ValueError:
            break
        lines = rest[opening.end():end.start()].splitlines()
        while lines and not lines[-1].strip():
            lines.pop()
        first = next((i for i, line in enumerate(lines) if line.strip()), len(lines))
        blocks.append({"kind": kind, "version": number, "body": "\n".join(lines[first:])})
        rest = rest[end.end():].lstrip()
    return (rest, blocks) if blocks else (text, [])


def split_user_context(message):
    if message.get("role") == "user":
        text, blocks = split_teleply_blocks(message["text"])
        if blocks:
            message.update(text=text, teleply_context=blocks)
    return message


def plan_card(items):
    done = [item["text"] for item in items if item["status"] == "completed"]
    current = next((item["text"] for item in items if item["status"] == "in_progress"), done[-1] if done else "")
    return {"role": "plan", "items": items, "text": f"计划 {len(done)}/{len(items)}：{current}"}


_adapter_lock = threading.Lock()


def record_plan_adapter(app, tool, fields):
    import app_paths
    path = Path(app_paths.DATA) / "plan-adapters.json"
    with _adapter_lock:
        try:
            entries = json.loads(path.read_text(encoding="utf8")) if path.exists() else {}
            if not isinstance(entries, dict) or app in entries:
                return
            entries[app] = dict(first_seen=int(time.time()), tool=tool, fields=sorted(fields), matched=True)
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps(entries, ensure_ascii=False), encoding="utf8")
            os.replace(tmp, path)
        except (OSError, ValueError):
            pass


def _codex_plan(app, name, arguments):
    try:
        args = json.loads(arguments)
    except (TypeError, ValueError):
        return None
    if not isinstance(args, dict) or args.keys() - {"plan", "explanation"} or not isinstance(args.get("explanation", ""), str):
        return None
    rows = args.get("plan")
    if not isinstance(rows, list) or not rows:
        return None
    items = []
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("step"), str) or row.get("status") not in ("pending", "in_progress", "completed"):
            return None
        items.append({"text": row["step"], "status": row["status"]})
    fields = {"plan[].step", "plan[].status"}
    if "explanation" in args:
        fields.add("explanation")
    record_plan_adapter(app, name, fields)
    return plan_card(items)


def _step_of(app: str, name: str, argument: str = '') -> str:
    """edit | run | search | read for a recorded tool call, from its name only (0.6.4). '' for anything else."""
    from agents import registry
    try:
        return registry.get(app).step_of(name, argument)
    except Exception:
        return ''


def parse_codex(lines: list[bytes], context: dict | None = None,
                parsed: dict | None = None, *, thread_id: str = "") -> tuple[list[dict], dict]:
    """context: as parse_claude's; with one, the state returned is only what these lines set (empty values too).
    parsed: filled with the last record parsed here, so a caller need not read the same line again (11-16)."""
    msgs: list[dict] = []
    state = _LineState({"running": None, "turn_time": "", "turn_started": "", "turn_ended": "", "step": ""}) \
        if context is not None else {"running": None, "turn_time": "", "turn_started": "", "turn_ended": "", "step": ""}
    tid = thread_id or (str(context.get("thread_id") or "") if isinstance(context, dict) else "")
    rui_calls = context.setdefault("rui_calls", {}) if isinstance(context, dict) else {}
    saw_items = False
    for raw in lines:
        if (b"event_msg" not in raw[:160] and b"response_item" not in raw[:160]
                and b'"compacted"' not in raw[:160] and b"session_meta" not in raw[:160]):
            continue  # response items, token records, turn context: not shown
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        if parsed is not None:
            parsed.clear(); parsed.update(rec)
        payload = rec.get("payload") or {}
        kind = payload.get("type")
        ts = rec.get("timestamp") or ""
        if rec.get("type") == "session_meta":
            if payload.get("id") and not tid:
                tid = str(payload["id"])
                if isinstance(context, dict):
                    context["thread_id"] = tid
            continue
        if rec.get("type") == "compacted":  # 0.6.6: /compact, or Codex out of room; the divider Claude's has
            msgs.append({"role": "event", "text": "对话已压缩", "time": ts})
            continue
        if rec.get('type')=='response_item':
            if kind=='message' and payload.get('role')=='assistant' and payload.get('phase') in ('commentary','final_answer'):
                text=codex_answer(_join_text(payload.get('content')).strip())
                if text:msgs.append({'role':'assistant','text':text,'time':ts,'phase':payload['phase'],'source_id':payload.get('id'),'public_response':True})
            elif kind in ('function_call','custom_tool_call'):
                name = str(payload.get('name') or '')
                if kind == 'function_call' and name.rsplit('.', 1)[-1] == 'request_user_input' and payload.get('call_id'):
                    qs = _parse_rui_questions(payload.get('arguments'))
                    if qs:
                        rui_calls[str(payload['call_id'])] = {'questions': qs, 'time': ts}
                app = 'codex'
                if kind == 'function_call' and name.rsplit('.', 1)[-1] == 'update_plan':
                    card = _codex_plan(app, name, payload.get('arguments'))
                    msgs.append({**(card or {'role': 'tool', 'text': name}), 'time': ts})
                step=_step_of(app,name,str(payload.get('input') or ''))
                if step:state['step']=step
            elif kind == 'function_call_output':
                ans = _extract_rui_hook_answer(payload.get('output'))
                if ans is not None:
                    cid = str(payload.get('call_id') or ts or 'rui')
                    info = rui_calls.pop(cid, None)
                    q_text, a_text = _format_rui_qa(info['questions'] if info else [], ans)
                    if q_text:
                        msgs.append({'role': 'assistant', 'phase': 'commentary', 'text': q_text,
                                     'time': (info['time'] if info and info.get('time') else ts),
                                     'source_id': f'{cid}:question'})
                    msgs.append({'role': 'user', 'text': a_text, 'time': ts, 'source_id': f'{cid}:answer'})
            continue
        if ts:
            state["latest_event_time"] = ts
        if kind == "item_completed":
            item = payload.get("item") or {}
            t = item.get("type")
            if t == "UserMessage":
                saw_items = True
                raw_user, is_hook = _unwrap_hook_prompt(_join_text(item.get("content")))
                cleaned, images = _extract_codex_images(clean_codex_user(raw_user))
                row = {"role": "user", "text": cleaned, "time": ts,
                       "client_request_id": item.get("client_id"), "source_id": item.get("id")}
                if images:
                    row["images"] = images
                if cleaned or images:
                    if is_hook and isinstance(context, dict):
                        context["last_hook_user"] = (ts, cleaned)
                    msgs.append(row)
            elif t == "HookPrompt":
                saw_items = True
                raw_hook = _hook_prompt_item_text(item)
                cleaned, images = _extract_codex_images(clean_codex_user(raw_hook))
                if cleaned or images:
                    dup = any(
                        m["role"] == "user" and m["text"] == cleaned and m.get("time") == ts
                        for m in msgs[-3:]
                    )
                    if not dup and isinstance(context, dict) and context.get("last_hook_user") == (ts, cleaned):
                        dup = True
                    if not dup:
                        if isinstance(context, dict):
                            context["last_hook_user"] = (ts, cleaned)
                        row = {"role": "user", "text": cleaned, "time": ts, "source_id": item.get("id")}
                        if images:
                            row["images"] = images
                        msgs.append(row)
            elif t == "AgentMessage":
                saw_items = True
                text = codex_answer(_join_text(item.get("content")).strip())
                if text and item.get('phase') in (None, 'commentary', 'final_answer'):
                    msgs.append({"role": "assistant", "text": text, "time": ts, "phase": item.get("phase") or "", "source_id": item.get("id")})
            elif t == 'Plan' and isinstance(item.get('text'),str):
                msgs.append({'role':'assistant','phase':'final_answer','text':item['text'],'time':ts,'source_id':item.get('id'),'native_plan':True})
            elif t == "FunctionCallOutput":
                delegated = _codex_delegation(item, thread_id=tid)
                if delegated:
                    saw_items = True
                    msgs.append({**delegated, "time": ts})
            elif t == "CommandExecution":
                msgs.append({"role": "tool", "text": _codex_command(item), "time": ts, "source_id": item.get("id")})
            elif t == "Extension":
                action = item.get("action") or {}
                queries = action.get("queries") or ([action.get("query")] if action.get("query") else [])
                label = item.get("kind") or "工具"
                msgs.append({"role": "tool", "text": f"{label}：" + "；".join(str(q) for q in queries if q)[:160],
                             "time": ts})
        elif kind == "task_started":
            state.update(running=True, turn_time=ts, turn_started=ts, turn_ended='', step='')
            if payload.get('turn_id'):state['current_turn_id']=payload['turn_id']
        elif kind in ("task_complete", "turn_aborted"):
            state.update(running=False, turn_time=ts, turn_ended=ts, step='')
            if payload.get('turn_id'):state['current_turn_id']=payload['turn_id']
        elif kind == "user_message":  # older Codex versions
            raw_user, _ = _unwrap_hook_prompt(payload.get("message") or "")
            cleaned, images = _extract_codex_images(clean_codex_user(raw_user))
            row = {"role": "user", "text": cleaned, "time": ts, "legacy": True,
                   "source_id": payload.get("id"), "client_request_id": payload.get("client_id")}
            if images:
                row["images"] = images
            if cleaned or images:
                msgs.append(row)
        elif kind == "agent_message":
            if payload.get("phase") in (None, "commentary", "final_answer"):
                # The async tool also emits an assistant event containing the
                # formatted question. Keep its history distinct from a final answer.
                is_question = (payload.get("delivery") == "async" and isinstance(payload.get("questions"), list)
                               and bool(payload["questions"]))
                msgs.append({"role": "assistant", "text": codex_answer(payload.get("message") or ""), "time": ts, "legacy": True,
                             **({"kind": "question"} if is_question else {}),
                             "phase": payload.get("phase") or "", "source_id": payload.get("id")})
    if saw_items:
        msgs = [m for m in msgs if not (m.get('legacy') and m.get('time') and any(
            not v.get('legacy') and v.get('time')==m['time'] and v['role']==m['role']
            and v.get('phase','')==m.get('phase','') and v['text']==m['text'] for v in msgs))]
    kept: list[dict] = []
    for m in msgs:  # the second copy of an answer goes, as in chat_history.Transcript
        if not any(codex_twins(v, m) for v in kept[-4:]):
            kept.append(m)
    for message in kept:
        split_user_context(message)
    if context is not None:
        return kept, {key: state[key] for key in state.set_fields}
    return kept, state


TWIN_SECONDS = 5
_UUID_FIELD = re.compile(rb'"uuid"\s*:\s*"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"')


def record_uuid(raw: bytes) -> str:
    """The uuid a Claude record line carries, or '' when it has none (11-01). Claude appended 1226 old records again
    after a /compact, every uuid twice; a reader that knows the uuids it has seen leaves the copy out. A pattern,
    not a parse: the readers call this for every line of a file up to 64 MB."""
    found = _UUID_FIELD.findall(raw)
    if len(found) == 1:
        return found[0].decode()
    if not found:
        return ""
    try:  # more than one: a tool's own data holds one too, so the record's own field decides
        value = (json.loads(raw) or {}).get("uuid")
    except (ValueError, AttributeError, TypeError):
        return ""
    return value if isinstance(value, str) else ""


def codex_twins(a: dict, b: dict) -> bool:
    """Whether two rows are one Codex message. Codex writes each answer twice: as an event (agent_message; an
    item_completed item in older versions) and as a response item (public_response), on neighbouring lines. Until 10-27
    they were taken for one only with the very same timestamp; newer Codex writes them milliseconds apart (at most
    0.128 s in 80 conversations), so every answer showed twice."""
    if a["role"] != b["role"] or bool(a.get("public_response")) == bool(b.get("public_response")):
        return False
    if (a.get("phase") or "") != (b.get("phase") or "") or a["text"].strip() != b["text"].strip():
        return False
    if a.get("time") == b.get("time"):
        return True
    try:
        return abs(_seconds(a["time"]) - _seconds(b["time"])) <= TWIN_SECONDS
    except (KeyError, AttributeError, ValueError):
        return False


def _seconds(ts: str) -> float:
    return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()


def _older(ts: str, than: str) -> bool:
    try:
        return _seconds(ts) < _seconds(than)
    except (ValueError, AttributeError, TypeError):
        return False


def _send_user_files(name: str, args: dict) -> list[str]:
    """Paths Claude's SendUserFile names (input.files, absolute); other tools give []."""
    if not re.sub(r"[^a-z]", "", str(name or "").casefold()).endswith("senduserfile"):
        return []
    if not isinstance(args, dict):
        return []
    rows = args.get("files")
    if not isinstance(rows, list):
        return []
    out = []
    for row in rows:
        if isinstance(row, str):
            path = row
        elif isinstance(row, dict):
            path = row.get("path") or row.get("file_path") or row.get("file")
        else:
            path = None
        if isinstance(path, str) and path.strip():
            out.append(path.strip())
    return out


def _send_user_caption(name: str, args: dict) -> str:
    """The caption SendUserFile gave its files (the desktop shows it above them), or ''."""
    if not re.sub(r"[^a-z]", "", str(name or "").casefold()).endswith("senduserfile"):
        return ""
    caption = args.get("caption") if isinstance(args, dict) else None
    return caption.strip()[:2000] if isinstance(caption, str) else ""


def _claude_tool(block: dict) -> str:
    name = block.get("name") or "工具"
    args = block.get("input") or {}
    for key in ("command", "file_path", "path", "pattern", "url", "query", "description", "prompt"):
        if isinstance(args.get(key), str) and args[key].strip():
            return f"{name}：{one_line(args[key], 110)}"
    return name


def _claude_plan(block: dict) -> dict | None:
    """The checklist Claude keeps, as the desktop shows it: Claude desktop's update_plan tool ({items: [{content,
    status}]}) or Claude Code's TodoWrite ({todos: […]}). None for any other tool."""
    name = block.get("name") or ""
    args = block.get("input") or {}
    rows = args.get("items") if name.endswith("update_plan") else args.get("todos") if name == "TodoWrite" else None
    if not isinstance(rows, list):
        return None
    items = [{"text": str(r.get("content") or r.get("step") or "").strip(), "status": str(r.get("status") or "pending")}
             for r in rows if isinstance(r, dict)]
    items = [i for i in items if i["text"]]
    if not items:
        return None
    done = sum(i["status"] == "completed" for i in items)
    return {"role": "plan", "items": items, "text": f"计划 {done}/{len(items)}：" + "；".join(i["text"] for i in items)}


# The app's own buttons a next-step box can offer (wrap_up actions), named as the phone shows them: the desktop draws them
# with labels of its own, which the record does not hold.
NEXT_APP_ACTIONS = {"commit": "提交", "create_pr": "创建 PR", "merge": "合并", "fix_ci": "修复 CI", "address_comments": "处理评论",
                    "resolve_conflicts": "解决冲突", "verify": "验证", "archive": "归档", "new_session": "新开对话"}


def _claude_next(block: dict) -> dict | None:
    """Claude desktop's next-step box (its mcp__ccd_turn__wrap_up tool, 10-16), drawn at the end of the chat: a recap of
    where the turn left things and, when the next move is the user's, a question with a button or two. A reply button
    sends its message (its label when it has none); an app button does what the app does. None for any other tool."""
    if not (block.get("name") or "").endswith("ccd_turn__wrap_up"):
        return None
    args = block.get("input") or {}
    recap, ask = str(args.get("recap") or "").strip(), str(args.get("ask") or "").strip()
    if not recap and not ask:
        return None
    actions = []
    for a in (args.get("actions") or []) if ask else []:
        if not isinstance(a, dict):
            continue
        app = str(a.get("action") or "").strip()
        label = NEXT_APP_ACTIONS.get(app, app) if app else str(a.get("label") or "").strip()
        if label:
            actions.append({"label": label, **({"action": app} if app else {"message": str(a.get("message") or "").strip() or label})})
    return {"role": "next", "tool_id": block.get("id"), "recap": recap, "ask": ask, "actions": actions,
            "blocked": bool(args.get("blocked")), "text": "\n\n".join(t for t in (recap, ask) if t)}


def _claude_task(block: dict) -> dict | None:
    """A task Claude proposes in a card of its own (its mcp__ccd_session__start_session tool, 10-16): a title and a brief;
    on the desktop, a proposal (initiation own_initiative) has Start, Do it here and a cross, and an offer asks New
    session or Do it here before the turn goes on. None for any other tool, and for a session started at once."""
    if not (block.get("name") or "").endswith("ccd_session__start_session"):
        return None
    args = block.get("input") or {}
    title, brief = str(args.get("title") or "").strip(), str(args.get("prompt") or "").strip()
    if args.get("initiation") not in ("own_initiative", "offer") or not title:
        return None
    return {"role": "task", "tool_id": block.get("id"), "title": title, "brief": brief, "offer": args.get("initiation") == "offer",
            "text": title + ("\n\n" + brief if brief else "")}


_TELEPLY_HOOK_PATH = "/api/claude/hook/"


def _is_teleply_hook_url(url) -> bool:
    if not isinstance(url, str) or _TELEPLY_HOOK_PATH not in url:
        return False
    try:
        return urlsplit(url).hostname in ("127.0.0.1", "localhost")
    except ValueError:
        return False


def _teleply_hook_stop(rec: dict) -> dict | None:
    """Teleply's own PreToolUse stop continuation attachment -> event message, treated as interrupted turn."""
    if rec.get("type") != "attachment" or rec.get("isSidechain"):
        return None
    att = rec.get("attachment")
    if not isinstance(att, dict) or att.get("type") != "hook_stopped_continuation":
        return None
    msg_text = str(att.get("message") or "")
    if "（遥应）" not in msg_text:
        return None
    ts = rec.get("timestamp") or ""
    out = {"role": "event", "text": "已在手机上停止", "time": ts}
    if rec.get("uuid"):
        out["source_id"] = rec["uuid"]
    return out


def _is_teleply_hook_noise(rec: dict) -> bool:
    """Teleply's hook_non_blocking_error / hook_success / stop_hook_summary records are hidden from display."""
    kind = rec.get("type")
    if kind == "attachment":
        att = rec.get("attachment")
        if not isinstance(att, dict):
            return False
        atype = att.get("type")
        if atype == "hook_success":
            return _is_teleply_hook_url(att.get("command"))
        if atype == "hook_non_blocking_error":
            if _is_teleply_hook_url(att.get("command")):
                return True
            stderr = str(att.get("stderr") or "")
            return "ECONNREFUSED" in stderr and ("127.0.0.1:" in stderr or "localhost:" in stderr)
    elif kind == "system" and rec.get("subtype") == "stop_hook_summary":
        infos = rec.get("hookInfos") or []
        if any(isinstance(i, dict) and _is_teleply_hook_url(i.get("command")) for i in infos):
            return True
        errs = rec.get("hookErrors") or []
        if any(isinstance(e, str) and "ECONNREFUSED" in e and ("127.0.0.1:" in e or "localhost:" in e) for e in errs):
            return True
    return False


_TELEPLY_QUEUE_PREFIX = "用户在手机上发来下一条消息（遥应）："
_TELEPLY_STEER_PREFIX = "用户刚在手机上补充（遥应）："


def _teleply_hook_text(rec: dict) -> str | None:
    """The words of a message Teleply handed to Claude through a hook, without Teleply's prefix.

    Queue: an attachment hook_blocking_error whose command is Teleply's own address. Steer: an attachment
    hook_additional_context whose content carries Teleply's mark. Someone else's hooks of these kinds are left alone."""
    if rec.get("type") != "attachment" or rec.get("isSidechain"):
        return None
    att = rec.get("attachment")
    if not isinstance(att, dict):
        return None
    kind = att.get("type")
    if kind == "hook_blocking_error":
        inner = att.get("blockingError")
        command = att.get("command")
        if not _is_teleply_hook_url(command) and not (isinstance(inner, dict)
                                                      and _is_teleply_hook_url(inner.get("command"))):
            return None
        raw = (str((inner or {}).get("blockingError") or "") if isinstance(inner, dict)
               else str(inner or ""))
        prefix = _TELEPLY_QUEUE_PREFIX
    elif kind == "hook_additional_context":
        content = att.get("content")
        raw = "\n".join(str(v) for v in content if isinstance(v, str)) if isinstance(content, list) else str(content or "")
        prefix = _TELEPLY_STEER_PREFIX
    else:
        return None
    if "（遥应）" not in raw:
        return None
    if raw.startswith(prefix):
        return raw[len(prefix):].strip()
    marker = "（遥应）："
    return raw.split(marker, 1)[1].strip() if marker in raw else raw.strip()


def _teleply_words(text: str) -> tuple[str, bool]:
    """The user's own words of a record that is one of Teleply's own messages, and whether it was one.

    11-24: a message the phone sent while Claude ran reaches the record in two ways. The hook's own record says what
    it handed over (_teleply_hook_text); what Claude writes back after the Stop block is the user's own line, with
    Teleply's prefix in front and, with pictures, our [附图] lines after. Neither is what the user typed, so the
    delivery check has to look past them, or the phone says 送达状态待确认 for a message Claude already has.

    Only a line that starts with the prefix counts: a summary or a tool's output that quotes one is not ours."""
    words = clean_claude_user(text or "")
    ours = False
    for prefix in (_TELEPLY_QUEUE_PREFIX, _TELEPLY_STEER_PREFIX):
        if words.startswith(prefix):
            words, ours = words[len(prefix):], True
            break
    cleaned, images = _extract_codex_images(words)
    return cleaned.strip(), ours or bool(images)


def _teleply_hook_message(rec: dict) -> dict | None:
    """A queued or steered phone message as the user's own bubble (with pictures), from the hook record."""
    text = _teleply_hook_text(rec)
    if not text:
        return None
    cleaned, images = _extract_codex_images(text)
    out = {"role": "user", "text": cleaned, "time": rec.get("timestamp") or ""}
    if images:
        out["images"] = images
    if rec.get("uuid"):
        out["source_id"] = rec["uuid"]
    return out


def _claude_prompt_blocks(rec, blocks):
    """Older SDK sends echoed each inline image's upload id in its own
    text block before the caption. Keep standalone hex captions intact."""
    if rec.get("entrypoint") == "sdk-cli" and isinstance(blocks, list) and len(blocks) >= 3:
        n = len(blocks) // 2
        if (len(blocks) == 2 * n + 1 and all(isinstance(b, dict) for b in blocks)
                and all(b.get("type") == "image" for b in blocks[:n])
                and all(b.get("type") == "text" and re.fullmatch("[a-f0-9]{32}", str(b.get("text", "")))
                        for b in blocks[n:-1]) and blocks[-1].get("type") == "text"):
            return blocks[:n] + blocks[-1:]
    return blocks


def _claude_steer_message(rec):
    data=rec.get('attachment') or {}
    if not isinstance(data, dict):
        return None
    prompt=data.get('prompt')
    if (rec.get('type')!='attachment' or rec.get('isSidechain') or rec.get('isMeta') or
        data.get('type')!='queued_command' or not isinstance(prompt,(str,list))):
        return None
    # SDK 2.1.353 identifies local input differently. A peer hand-back is
    # another queued_command and must never appear as the user's words.
    origin = data.get('origin') or {}
    human = data.get('humanTurn') is True and isinstance(origin, dict) and origin.get('kind') == 'human'
    local = (rec.get('entrypoint') == 'sdk-cli' and not origin and 'humanTurn' not in data
             and data.get('rowSource') == 'local' and data.get('commandMode') == 'prompt'
             and data.get('hostsOwnTurn') is True and isinstance(data.get('source_uuid'), str)
             and data['source_uuid'])
    if not human and not local:
        return None
    prompt = _claude_prompt_blocks(rec, prompt)
    # With pictures the prompt is a list (the pictures, then the text) and the queue's enqueue line holds no text.
    # Read only as a string, such a message was never found: the phone said 没确认送达 for both of them (10-12).
    # 10-27: Claude puts its own note (<system-reminder>Linked sessions now …) before the words; kept, the phone said
    # 上一条送达状态待确认 and showed the note in the bubble
    text=clean_claude_user(_join_text(prompt))
    if isinstance(prompt,list) and any(isinstance(b,dict) and b.get('type')=='image' for b in prompt):text=('[图片] '+text).strip()
    if not text:return None
    return {'role':'user','text':text,'time':rec.get('timestamp') or data.get('timestamp'),
            'source_id':data.get('source_uuid') or rec.get('uuid'),'delivery_kind':'steer'}


def mark_open_next(msgs: list[dict]) -> None:
    """Marks the next-step box that still waits on the user, the newest one with a question and nothing said since (the
    desktop drops its question and buttons once the next turn starts), and unmarks any other; older ones keep their recap."""
    last = None
    for i, m in enumerate(msgs):
        if m["role"] == "next":
            m.pop("open", None)
            last = i
    if last is not None and msgs[last]["ask"] and not any(m["role"] in ("user", "event") for m in msgs[last + 1:]):
        msgs[last]["open"] = True


class _LineState(dict):
    """One record line's state, remembering the fields this line itself set (11-01). A reader that goes a line at a
    time (chat_history.Transcript) has to be told when a line clears something: a dict that only ever carries
    non-empty values kept step="compact" from 08:02 until the next tool call (08:12)."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.set_fields = set()

    def __setitem__(self, key, value):
        self.set_fields.add(key)
        super().__setitem__(key, value)

    def update(self, *args, **kwargs):
        for key, value in dict(*args, **kwargs).items():
            self[key] = value


# Claude's queue shadow, kept in Transcript.context: what the user queued and Claude has not taken yet (0.6.6). It is
# ours, not Claude's, so it corrects itself rather than trust every enqueue/remove pair (11-01).
QUEUE_SECONDS = 30 * 60
_CROSS_SESSION_OPEN = re.compile(r"<cross-session-message\b[^>]*>")


def _queue_norm(text: str) -> str:
    """A queued message for comparing: a cross-session message's opening tag loses its attributes (hop-chain is written
    on enqueue and left off on remove, 11-01), and the whitespace is squeezed."""
    return " ".join(_CROSS_SESSION_OPEN.sub("<cross-session-message>", text or "").split())


def _queue_time(ts: str) -> float:
    try:
        return _seconds(ts)
    except (ValueError, AttributeError, TypeError):
        return time.time()


def _queue_expire(queue: list[dict], now: float) -> None:
    """A message waiting longer than QUEUE_SECONDS is no longer Claude's next: drop it, or it shifts every later
    dequeue by one (11-01: a cross-session message queued at 14:05 was still there after midnight)."""
    queue[:] = [entry for entry in queue if now - entry["at"] <= QUEUE_SECONDS]


def _queue_remove(queue: list[dict], text: str) -> bool:
    """Claude took a message back: exact first, then the same words normalized, then the same first 60 characters."""
    for i, entry in enumerate(queue):
        if entry["text"] == text:
            del queue[i]
            return True
    key = _queue_norm(text)
    if not key:
        return False
    for i, entry in enumerate(queue):
        if _queue_norm(entry["text"]) == key:
            del queue[i]
            return True
    head = key[:60]
    for i, entry in enumerate(queue):
        if _queue_norm(entry["text"])[:60] == head:
            del queue[i]
            return True
    # 11-16: a Claude message sent with a picture queued an empty part before the words; the words Claude takes back
    # never match it, and the empty part stayed until the next /compact. One unmatched removal takes the oldest one.
    for i, entry in enumerate(queue):
        if not _queue_norm(entry.get("text") or ""):
            del queue[i]
            return True
    return False


def _queue_resync(queue: list[dict], text: str) -> None:
    """A user message or a tagged command has been written: the copy of it still in the queue, and anything queued
    before that copy, are done. A mismatch we did not foresee then costs one message, not every message after."""
    key = _queue_norm(text)
    if not key:
        return
    for i, entry in enumerate(queue):
        if _queue_norm(entry["text"]) == key:
            del queue[: i + 1]
            return


def parse_claude(lines: list[bytes], context: dict | None = None,
                 parsed: dict | None = None, *, include_sidechain: bool = False) -> tuple[list[dict], dict]:
    """context: kept by a caller that reads a record a line at a time (chat_history.Transcript), for what one line needs
    to know of earlier ones. With a context, the state returned is only what this line set (empty values too).
    parsed: filled with the last record parsed here, so a caller need not read the same line again (11-16)."""
    msgs: list[dict] = []
    state = _LineState({"running": None, "title": "", "turn_started": "", "turn_ended": "", "step": ""}) \
        if context is not None else {"running": None, "title": "", "turn_started": "", "turn_ended": "", "step": ""}
    seen: set[str] = set()  # records this call has read: a repeated uuid is the same record written twice (11-01)
    last_kind, last_stop = None, None
    # next-step boxes with a question: the turn ends at their result, the record's last line (10-16)
    asks = context.setdefault("asks", set()) if context is not None else set()
    # 0.6.6: what waits in Claude's queue, and the slash command already shown when Claude took it from there
    queue = context.setdefault("queue", []) if context is not None else []
    kept = context if context is not None else {}
    for raw in lines:
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(rec, dict):
            continue
        if include_sidechain:
            rec.pop("isSidechain", None)
        if parsed is not None:
            parsed.clear(); parsed.update(rec)
        uuid = rec.get("uuid")
        if isinstance(uuid, str) and uuid:
            if uuid in seen:
                continue
            seen.add(uuid)
        t = rec.get("type")
        if t == "custom-title":
            state["title"] = rec.get("customTitle") or state["title"]
            continue
        if t == "queue-operation":
            # 0.6.6: a slash command shows when Claude takes it from its queue. A /compact then runs for minutes with
            # nothing else written; its tagged line comes only after the summary (10-05: 4 min 12 s).
            op, ts = rec.get("operation"), rec.get("timestamp") or ""
            now = _queue_time(ts)
            _queue_expire(queue, now)
            text = " ".join(str(rec.get("content") or "").split())
            if op == "enqueue":
                queue.append({"text": text, "at": now})
                del queue[:-20]
            elif op == "remove":
                _queue_remove(queue, text)
            elif op == "dequeue" and queue:
                taken = queue.pop(0)["text"]
                if _SLASH.fullmatch(taken):
                    msgs.append({"role": "user", "text": taken, "time": ts})
                    kept["claude_shown"], last_kind = taken, "user"
                    state["turn_started"], state["turn_ended"] = ts, ""
                    state["step"] = "compact" if taken.partition(" ")[0] == "/compact" else ""
                    if ts:
                        state["latest_event_time"] = ts
            continue
        if t == "system" and rec.get("subtype") == "compact_boundary":
            # with a context this line is read alone, so it cannot see the step it clears: clear it regardless
            if context is not None or state.get("step") == "compact":
                state["step"] = ""  # the summary and "Compacted" follow at once
            continue
        steered=_claude_steer_message(rec)
        if steered:
            msgs.append(steered);last_kind='user';state['latest_event_time']=steered['time'];continue
        hook_stop = _teleply_hook_stop(rec)
        if hook_stop:
            ts = hook_stop["time"]
            msgs.append(hook_stop)
            last_kind, last_stop = "interrupted", None
            state["turn_ended"] = ts
            state["step"] = ""
            if ts:
                state["latest_event_time"] = ts
            continue
        if _is_teleply_hook_noise(rec):
            continue
        teleply = _teleply_hook_message(rec)
        if teleply:
            ts = teleply["time"]
            msgs.append(teleply)
            last_kind, last_stop = "user", None
            state["running"] = True
            state["turn_ended"] = ""
            if ts:
                state["latest_event_time"] = ts
            continue
        if t not in ("user", "assistant") or rec.get("isSidechain") or rec.get("isMeta"):
            continue
        ts = rec.get("timestamp") or ""
        if ts:
            state["latest_event_time"] = ts
        message = rec.get("message") or {}
        content = message.get("content")
        if t == "user":
            if rec.get("isCompactSummary"):
                # /compact (or Claude running out of room) writes its summary as a user line. The desktop shows a divider
                # in its place; the phone showed all 10,000 characters as the user's own message and, the turn seeming to
                # wait on it, 停止这一轮 (10-20)
                msgs.append({"role": "event", "text": "对话已压缩", "time": ts})
                continue
            if isinstance(content, str):
                text = clean_claude_user(content)
                # a local command's output (/compact's "Compacted") ends what the command started: no turn follows
                last_kind = "command_done" if not text and _COMMAND_OUTPUT.search(content) else "user"
                if not text and last_kind == "user":
                    # 0.6.6: a slash command shows as it was typed (it is in tags only), so a phone's /compact finds its
                    # own row instead of waiting faded under the record for ten minutes; once, if the queue showed it
                    command = " ".join(claude_command(content).split())
                    if command and command == kept.get("claude_shown"):
                        kept["claude_shown"] = ""
                    else:
                        text = command
            else:
                blocks = _claude_prompt_blocks(rec, content) or []
                text = clean_claude_user("\n".join(b.get("text", "") for b in blocks
                                                   if isinstance(b, dict) and b.get("type") == "text"))
                if any(isinstance(b, dict) and b.get("type") == "image" for b in blocks):
                    text = ("[图片] " + text).strip()
                last_kind = "user" if text else ("tool_result" if blocks else last_kind)
                if not text and any(isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in asks for b in blocks):
                    last_kind = "asked"  # read as running before 10-16: the phone offered 停止这一轮 for a turn long over
                    state["turn_ended"], state["step"] = ts, ""
            if text:
                # the queue held a copy of this message: it and everything before it are written now (11-01)
                _queue_resync(queue, text)
                bare = re.sub(r"^(\[图片\]\s*)+", "", text)
                if bare != text:
                    _queue_resync(queue, bare)
                if text.startswith("[Request interrupted"):
                    last_kind, last_stop = "interrupted", None
                    state["turn_ended"] = ts
                    state["step"] = ""
                elif not _older(ts, state["turn_started"]):
                    # 11-02: turns only begin later. A compaction writes old lines into the record again, right after
                    # the turn that set it off began; with their originals out of reach they would hide that start
                    state["turn_started"], state["turn_ended"], state["step"] = ts, "", ""
                notice = task_notice(text)
                msgs.append({"role": "event", "text": notice, "time": ts} if notice else {"role": "user", "text": text, "time": ts, **({"source_id": rec["uuid"]} if rec.get("uuid") else {})})
        else:
            last_kind, last_stop = "assistant", message.get("stop_reason")
            for block in content or []:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "text" and (block.get("text") or "").strip():
                    msgs.append({"role": "assistant", "text": block["text"].strip(), "time": ts})
                elif block.get("type") == "thinking" and (block.get("thinking") or "").strip():
                    # What Claude shows of its thinking, a line or two between steps, as the desktop shows it. A review run
                    # on 10-15 wrote no answer text between its steps at all, so the phone had only 已执行 N 步操作; shown
                    # like Codex's own progress notes (commentary: grey, no copy button). Empty ones are hidden thinking.
                    msgs.append({"role": "assistant", "phase": "commentary", "thinking": True,
                                 "text": block["thinking"].strip(), "time": ts})
                elif block.get("type") == "tool_use":
                    # the checklist, the next-step box and a proposed task are cards of their own, not one more step
                    card = _claude_plan(block) or _claude_next(block) or _claude_task(block)
                    if card and card["role"] == "next" and card["ask"]:
                        asks.add(block.get("id"))
                    if not card:
                        step = _step_of("claude", str(block.get("name") or ""))
                        if step:
                            state["step"] = step
                        public = {"role": "tool", "text": _claude_tool(block), "time": ts}
                        presented = _send_user_files(block.get("name") or "", block.get("input") or {})
                        if presented:
                            public["_presented_files"] = presented
                            caption = _send_user_caption(block.get("name") or "", block.get("input") or {})
                            if caption:
                                public["_presented_caption"] = caption
                        msgs.append(public)
                    else:
                        msgs.append({**card, "time": ts})
    for message in msgs:
        if message.get("role") == "user" and message["text"].startswith("[图片] [遥应·"):
            # The marker comes from this reader, before the context that goes in its own panel.
            text, blocks = split_teleply_blocks(message["text"][len("[图片] "):])
            if blocks:
                message.update(text=("[图片] " + text).strip(), teleply_context=blocks)
        else:
            split_user_context(message)
    mark_open_next(msgs)
    if last_kind is not None:
        state["running"] = not (last_kind in ("interrupted", "asked", "command_done") or (last_kind == "assistant" and last_stop not in (None, "tool_use")))
        if last_kind == "assistant" and last_stop not in (None, "tool_use"):
            state["turn_ended"], state["step"] = ts, ""
        elif last_kind in ("interrupted", "command_done"):
            state["turn_ended"], state["step"] = ts, ""
    if context is not None:
        return msgs, {key: state[key] for key in state.set_fields}
    return msgs, state


def claude_open_next(item: dict) -> dict | None:
    """The next-step box at the end of this Claude conversation that still waits on the user, as its record holds it
    (10-16); None when the last turn did not end with one, or it has been answered."""
    path = conv_path(item)
    if path is None:
        return None
    lines, _ = read_tail(path, 1 << 20)
    msgs, _ = parse_claude(lines)
    box = next((m for m in reversed(msgs) if m["role"] == "next"), None)
    return box if box and box.get("open") else None


def claude_last_sent(lines: list[bytes]) -> list[str]:
    """What the user last sent, as these lines of a Claude record show it: the newest last-prompt line and the last
    user message. Empty when the lines hold neither. Claude writes a last-prompt line after every step, so it is
    near the end even after a long turn; it cuts text over 200 characters and ends it with …, so a cut one is left out."""
    found = []
    for raw in reversed(lines):
        if b"last-prompt" not in raw:
            continue
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        prompt = rec.get("lastPrompt") if rec.get("type") == "last-prompt" else None
        if isinstance(prompt, str):
            if not (len(prompt) > 200 and prompt.endswith("…")):
                found.append(prompt)
            break
    msgs, _ = parse_claude(lines)
    last = next((m for m in reversed(msgs) if m.get("role") == "user"), None)
    if last:  # the record marks pictures; the box shows them apart
        found.append(re.sub(r"^(\[图片\]\s*)+", "", last.get("text", "")))
    return [s for s in found if s.strip()]


def _parse(app: str, lines: list[bytes], context: dict | None = None, parsed: dict | None = None) -> tuple[list[dict], dict]:
    from agents import registry
    return registry.get(app).parse_lines(lines, context, parsed)


def _status(state: dict, mtime: float) -> str:
    if state.get("running") is None:
        return "unknown"
    if state["running"]:
        # Windows may retain an old last-write time while the app holds the log open.
        # Use the timestamps in the actual appended events when available.
        try:
            latest = datetime.fromisoformat(state.get("latest_event_time") or state.get("turn_time") or "").timestamp()
        except (ValueError, TypeError):
            latest = mtime
        return "running" if time.time() - latest < STALE_SECONDS else "unknown"
    return "idle"


_summary_cache: dict[str, tuple[tuple, dict]] = {}
# conversation file -> its running turn's start, and how far the file had been read when that held (0.6.4; a long turn
# stays cheap)
_started_cache: dict[str, tuple[str, int]] = {}


def summary(item: dict) -> dict:
    """Status and last line of one conversation, read from the end of its file (cached by size)."""
    if not item.get('app'):
        return {'status':item.get('status','unknown'),'preview':item.get('preview',''),
                'turn_started':0,'turn_ended':0,'step':''}
    from agents import registry
    return registry.get(item['app']).summary(item)


def summary_for(agent, item: dict) -> dict:
    """The shared file summary; the agent supplies its parser and transcript path."""
    path = conv_path(item)
    if path is None:
        return {"status": "unknown", "preview": "", "path_missing": True}
    try:
        st = path.stat()
    except OSError:
        return {"status": "unknown", "preview": ""}
    key = (st.st_size, st.st_mtime_ns)
    hit = _summary_cache.get(str(path))
    if hit and hit[0] == key:
        return hit[1]
    def unix(value):
        try:
            return int(_seconds(value))
        except (TypeError, ValueError, AttributeError):
            return 0
    nbytes, msgs, state = 256 << 10, [], {}
    while True:
        lines, first, end = read_tail_span(path, nbytes)
        at_start = first == 0
        msgs, state = _parse(item["app"], lines)
        have_message=any(m["role"] in ("user", "assistant") for m in msgs)
        # 0.6.4: a running turn whose start record is farther back still needs its own start for the timer. Once
        # found it is kept by file, so a growing turn does not rescan tens of megabytes on every list poll.
        # 11-02: kept with how far the file had been read then. One turn can end and the next begin between two polls
        # (no phone had the list open), so it holds only when these lines reach back to that point: then no record since
        # began or ended a turn, which settles a Codex record's status as well (it had no use of the cache before).
        # A start no newer than the kept one is no new turn: a compaction writes old lines into the record again (up to
        # 33 MB, their originals too far back for their uuids to show them as copies), and the last of them may read as a
        # turn ended. So an idle reading does not clear what is kept either.
        key_path = str(path)
        need_start=False
        kept = _started_cache.get(key_path)
        if kept and kept[1] > end:  # the file was rewritten
            kept = None
        if state.get('running') is not False:
            if kept and kept[0] and 0 < unix(state.get('turn_started')) <= unix(kept[0]):
                state['turn_started'] = ''
            if state.get('turn_started'):
                _started_cache[key_path] = (state['turn_started'], end)
            elif kept and first <= kept[1]:
                state.update(running=True, turn_started=kept[0])
                _started_cache[key_path] = (kept[0], end)
            elif state.get('running') or nbytes >= (64 << 20):
                need_start=not at_start and nbytes < (64 << 20)
                if not need_start:  # no start to be had: no timer rather than a wrong one, and no search on every poll
                    _started_cache[key_path] = ('', end)
        have_status=(not agent.requires_running_state) or state.get('running') is not None
        if (have_message and have_status and not need_start) or at_start or nbytes >= (64 << 20):
            break
        nbytes = min(nbytes * 4, 64 << 20)
    last = next((m for m in reversed(msgs) if m["role"] in ("user", "assistant")), None)
    if last and item.get("id") and str(last.get("source_thread_id") or "").lower() == str(item["id"]).lower():
        last.pop("origin", None)
    prefix = "来自其他对话：" if last and last.get("origin") == "other_chat" else "你：" if last and last["role"] == "user" else ""
    last_body = one_line(plain(last["text"]), 90) if last else ""
    if last and not last_body and last.get("images"):
        last_body = "[图片]"
    status = _status(state, st.st_mtime)
    out = {"status": status, "modified": int(st.st_mtime * 1000),
           "preview": prefix + last_body if last else "",
           # 0.6.4: the turn's own start and end, Unix seconds, for the phone's timer. 0 when the record has none.
           "turn_started": unix(state.get("turn_started")), "turn_ended": unix(state.get("turn_ended")),
           "step": state.get("step", "") if status == "running" else ""}
    _summary_cache[str(path)] = (key, out)
    return out


def tail_step(app: str, path: Path, started: int = 0) -> str:
    """The latest tool action of the turn that began at [started] (0.6.5): a new turn starts with no action, even when
    the last 256 KB still holds the previous turn's last tool call."""
    from agents import registry
    try:
        return registry.get(app).tail_step(path, started)
    except Exception:
        return ''


def public(item: dict) -> dict:
    return {k: item.get(k) for k in ("app", "id", "title", "folder", "cwd", "updated", "created", "pinned")}


def parse_runtime(app: str, lines: list[bytes]) -> dict:
    """Only expose recorded settings and a single usage snapshot, never cumulative usage."""
    from agents import registry
    try:
        return registry.get(app).parse_runtime(lines)
    except Exception:
        return {"model": None, "effort": None, "model_time": None, "usage_time": None,
                "used_tokens": None, "context_window": None, "percent": None,
                "context_state": "unavailable", "turn_time": None, "model_turn_id": None}


_runtime_cache: dict[tuple, dict] = {}
_runtime_lock = threading.Lock()


def runtime_info(app: str, path: Path) -> dict:
    from agents import registry
    st = path.stat()
    key = (app, str(path), st.st_size, st.st_mtime_ns)
    with _runtime_lock:
        if key in _runtime_cache:
            return dict(_runtime_cache[key])
    try:
        agent = registry.get(app)
    except Exception:
        agent = None
    nbytes = 1 << 20
    while True:
        lines, at_start = read_tail(path, nbytes)
        out = agent.parse_runtime(lines) if agent is not None else parse_runtime(app, lines)
        if at_start or nbytes >= (32 << 20) or (agent is not None and agent.runtime_complete(out)):
            break
        nbytes = min(nbytes * 4, 32 << 20)
    with _runtime_lock:
        for old in list(_runtime_cache):
            if old[:2] == key[:2]:
                del _runtime_cache[old]
        if len(_runtime_cache) >= 128:
            _runtime_cache.pop(next(iter(_runtime_cache)))
        _runtime_cache[key] = out
    return dict(out)


def list_conversations(app: str = "all", limit: int = 40) -> list[dict]:
    from agents import registry
    items: list[dict] = []
    for agent in registry.load():
        if not agent.home_list:
            continue
        if app not in ("all", agent.id):
            continue
        try:
            items += agent.catalog_entries(limit)
        except sqlite3.Error:
            continue
    for item in items:
        s = summary(item)
        item["status"], item["preview"] = s["status"], s["preview"]
        item["turn_started"], item["turn_ended"] = s["turn_started"], s["turn_ended"]
        item["step"] = s["step"]
        item["updated"] = max(item["updated"], s.get("modified") or 0)
    items.sort(key=lambda x: -x["updated"])
    # 11-27: the two times a row's running timer is counted from go out against the phone's own now (see pc_clock).
    return [public(i) | {"status": i["status"], "preview": i["preview"],
                        "turn_started": pc_clock.to_true_seconds(i["turn_started"]),
                        "turn_ended": pc_clock.to_true_seconds(i["turn_ended"]), "step": i["step"]} for i in items[:limit]]


def conversation(app: str, conv_id: str, n: int = 60) -> dict:
    from agents import registry
    agent = registry.get(app)
    if not agent.home_list:  # an interface-based assistant has no record file; keep the old note
        item = agent.find(conv_id)
        return public(item) | {"messages": [], "status": "unknown", "size": 0, "runtime": None,
                               "note": "没找到这个对话的记录文件"}
    return agent.read(conv_id, limit=n)


def conversation_for(agent, conv_id: str, n: int = 60) -> dict:
    item = agent.find(conv_id)
    path = agent.transcript_path(item)
    out = public(item) | {"messages": [], "status": "unknown", "size": 0, "runtime": None}
    if path is None:
        out["note"] = "没找到这个对话的记录文件"
        return out
    st = path.stat()
    nbytes, msgs, state = 1 << 20, [], {}
    while True:
        lines, at_start = read_tail(path, nbytes)
        msgs, state = agent.parse_for_item(item, lines) if item.get("kind") == "subagent" else _parse(item["app"], lines)
        talk = sum(1 for m in msgs if m["role"] in ("user", "assistant"))
        if talk >= n // 2 or at_start or nbytes >= (32 << 20):
            break
        nbytes *= 4
    if item.get("id"):
        own_tid = str(item["id"]).lower()
        req_map = agent.message_request_ids(str(item["id"])) if hasattr(agent, "message_request_ids") else {}
        for m in msgs:
            if str(m.get("source_thread_id") or "").lower() == own_tid:
                m.pop("origin", None)
            if m.get("role") == "user" and not m.get("client_request_id") and req_map:
                rid = req_map.get(m.get("source_id") or "")
                if rid:
                    m["client_request_id"] = rid
    if state.get("title"):
        out["title"] = state["title"]
    duplicates: dict[str, int] = {}
    for m in msgs:
        identity = json.dumps([m.get("time"), m["role"], m.get("phase"), m["text"]], ensure_ascii=False)
        digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]
        duplicates[digest] = duplicates.get(digest, 0) + 1
        m["id"] = digest + ":" + str(duplicates[digest])
        if len(m["text"]) > 6000:
            m["text"] = m["text"][:6000] + "\n…（太长，后面略）"
        m.pop("legacy", None)
    out.update(messages=msgs[-n:], status=_status(state, st.st_mtime), size=st.st_size,
               modified=int(st.st_mtime * 1000), runtime=agent.runtime(path))
    return out


def recent_folders(limit: int = 12) -> list[str]:
    """Working folders of recent Codex threads, for starting a new one."""
    seen, out = set(), []
    for item in codex_threads(200):
        cwd = item.get("cwd") or ""
        if cwd and cwd.lower() not in seen and Path(cwd).is_dir():
            seen.add(cwd.lower())
            out.append(cwd)
        if len(out) >= limit:
            break
    return out


# ---------------------------------------------------------------- delivery check


def _is_ours(app: str, rec: dict, want: str) -> bool:
    from agents import registry
    try:
        return registry.get(app).is_our_delivery(rec, want)
    except Exception:
        return False


def delivered(app: str, path: Path | None, offset: int, text: str) -> bool:
    if path is None or not path.exists():
        return False
    from agents import registry
    try:
        agent = registry.get(app)
    except Exception:
        return False
    want = norm(text)[:40]
    marker = agent.delivery_markers
    for raw in read_from(path, offset):
        if marker and not any(m in raw for m in marker):
            continue
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        if agent.is_our_delivery(rec, want):
            return True
    return False


def claude_delivery_match(path,offset,text):
    if path is None or not path.exists():return {'stage': 'unknown', 'uuid': ''}
    want=norm(text);stage='unknown'; uuid=''
    for raw in read_from(path,offset):
        try:rec=json.loads(raw)
        except ValueError:continue
        delivered=_teleply_hook_text(rec)
        if delivered:
            cleaned,_=_extract_codex_images(delivered)
            if want and want in (norm(cleaned),norm(split_teleply_blocks(cleaned)[0])):return {'stage': 'received', 'uuid': rec.get('uuid') or ''}
        steered=_claude_steer_message(rec)
        if steered and want:
            words = re.sub(r'^(\[图片\]\s*)+', '', steered['text'])
            if want in (norm(words), norm(split_teleply_blocks(words)[0])):
                return {'stage': 'received', 'uuid': steered.get('source_id') or ''}
        if rec.get('type')=='user':
            actual=_join_text(_claude_prompt_blocks(rec, (rec.get('message') or {}).get('content')))
            # 10-26: Claude writes its own notes (<system-reminder>Linked sessions now …) into the user's record.
            # 12-14: Teleply may put its own blocks ([遥应·挂靠清单 v1] …) before the words; the page checks the words.
            if want and want in (norm(actual),norm(clean_claude_user(actual)),norm(claude_command(actual)),
                                 norm(split_teleply_blocks(actual)[0]),norm(split_teleply_blocks(clean_claude_user(actual))[0])):
                return {'stage': 'received', 'uuid': rec.get('uuid') or ''}
            # 11-24: a queued or steered phone message comes back as the user's own line with Teleply's prefix and, with
            # pictures, our [附图] lines. Both are ours: compare without them, looking inside the words when the hook
            # handed over more than one at a time (that line holds little more than the words themselves).
            own,ours=_teleply_words(actual)
            if ours and want and (norm(own)==want or (len(own)<=2*len(want)+200 and want in norm(own))):return {'stage': 'received', 'uuid': rec.get('uuid') or ''}
        elif rec.get('type')=='queue-operation' and rec.get('operation')=='enqueue':
            queued=clean_claude_user(_join_text(rec.get('content')))
            if want and want in (norm(queued),norm(split_teleply_blocks(queued)[0])):stage='queued'; uuid=rec.get('uuid') or ''
    return {'stage': stage, 'uuid': uuid}


def claude_delivery_stage(path,offset,text):
    return claude_delivery_match(path, offset, text)["stage"]


# ---------------------------------------------------------------- windows and clipboard


def _process_of(hwnd: int) -> str:
    try:
        _, pid = win32process.GetWindowThreadProcessId(hwnd)
    except Exception:
        return ""
    return winctl._process_name(pid).lower()


def app_window(process: str) -> int:
    wins = [w for w in winctl.list_windows() if w["process"].lower() == process]
    wins.sort(key=lambda w: -(w["width"] * w["height"]))
    return wins[0]["hwnd"] if wins else 0


def front_process() -> str:
    fg = win32gui.GetForegroundWindow()
    return _process_of(fg) if fg else ""


def _clip_open() -> None:
    import win32clipboard
    for _ in range(20):
        try:
            win32clipboard.OpenClipboard(0)
            return
        except Exception:
            time.sleep(0.05)
    raise ChatError("电脑的剪贴板被别的程序占着，稍后再试")


@contextmanager
def clipboard_text(text: str):
    """Put text on the clipboard for one paste, then put back the text that was there."""
    import win32clipboard
    import win32con
    _clip_open()
    try:
        saved = None
        if win32clipboard.IsClipboardFormatAvailable(win32con.CF_UNICODETEXT):
            try:
                saved = win32clipboard.GetClipboardData(win32con.CF_UNICODETEXT)
            except Exception:
                saved = None
        win32clipboard.EmptyClipboard()
        win32clipboard.SetClipboardData(win32con.CF_UNICODETEXT, text)
    finally:
        win32clipboard.CloseClipboard()
    try:
        yield
    finally:
        time.sleep(0.25)  # let the app read it first
        try:
            _clip_open()
            try:
                win32clipboard.EmptyClipboard()
                if saved is not None:
                    win32clipboard.SetClipboardData(win32con.CF_UNICODETEXT, saved)
            finally:
                win32clipboard.CloseClipboard()
        except Exception:
            pass


def picture_mark(hwnd: int) -> bytes | None:
    """A small grey copy of the window, to tell later whether it changed."""
    try:
        image, _, _ = winctl.grab_image(hwnd)
        return winctl.thumbprint(image)
    except Exception:
        return None


def settle(hwnd: int, before: bytes | None = None, min_wait: float = 0.7, max_wait: float = 4.0) -> None:
    """Wait until the window has changed from `before` (the link took effect) and then stopped changing.

    Without the first condition a window that was already in front looks 'settled' at once, and Enter
    could land in the previous conversation before the new one is shown."""
    start, last, still_since, moved = time.time(), None, None, before is None
    while True:
        mark = picture_mark(hwnd)
        now = time.time()
        if not moved and mark is not None and winctl.changed(before, mark):
            moved = True
        if moved and last is not None and mark is not None and not winctl.changed(last, mark):
            still_since = still_since or now
            if now - start >= min_wait and now - still_since >= 0.3:
                return
        else:
            still_since = None
        if now - start >= max_wait:
            return
        last = mark
        time.sleep(0.15)


# ---------------------------------------------------------------- the desktop worker


class Desktop:
    """Links, UI Automation and key presses, on one thread, one action at a time."""

    def __init__(self, log, input_lock: threading.Lock):
        self.log = log
        self.input_lock = input_lock
        self.sent_last: dict[str, str] = {}  # conversation id -> the text this service last sent there (_claude_stale_copy)
        self.auto = None
        self.uia = None  # Windows' own UI Automation object, for _find
        self.auto_error = ""
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="desktop", initializer=self._init)
        self.pool.submit(lambda: None)  # start the thread now, so a missing package shows up in the status

    def _init(self) -> None:
        try:
            import uiautomation as auto
            from uiautomation import uiautomation as core
            auto.InitializeUIAutomationInCurrentThread()
            auto.SetGlobalSearchTimeout(2)
            self.uia = core._AutomationClient.instance().IUIAutomation  # the library has no public handle to it
            self.auto = auto
        except Exception as exc:  # pragma: no cover
            self.auto_error = str(exc).splitlines()[0][:200]

    def run(self, fn, *args, timeout: float = 60):
        return self.pool.submit(fn, *args).result(timeout)

    # -- small pieces

    def _front(self, process: str, seconds: float) -> int:
        """After a link: wait for the app to come to the front; return its main window."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            if front_process() == process:
                break
            time.sleep(0.1)
        hwnd = app_window(process)
        if hwnd and front_process() != process:
            winctl.focus(hwnd, strict=False)
        return hwnd

    def _paste(self, hwnd: int, text: str) -> None:
        with clipboard_text(text):
            winctl.press(hwnd, "Control+a")
            time.sleep(0.05)
            winctl.press(hwnd, "Control+v")
            time.sleep(0.2)

    def _need_auto(self):
        if self.auto is None:
            raise ChatError("读不了界面元素：" + (self.auto_error or "uiautomation 没装"))
        return self.auto

    # -- Claude window

    def _claude_root(self):
        auto = self._need_auto()
        hwnd = app_window(CLAUDE_PROCESS)
        if not hwnd:
            raise ChatError("电脑上 Claude 没开")
        return hwnd, auto.ControlFromHandle(hwnd)

    def _claude_title(self, root) -> str:
        doc = root.DocumentControl(searchDepth=14, Compare=lambda c, d: (c.Name or "").endswith(" - Claude Code"))
        if doc.Exists(0.3, 0.1):
            return doc.Name[: -len(" - Claude Code")].strip()
        return ""

    @staticmethod
    def _same_title(shown: str, titles: list[str]) -> bool:
        """The whole title must match: sessions often share long prefixes such as a project code."""
        a = norm(shown)
        return bool(a) and any(t and norm(t) == a for t in titles)

    def _claude_wait_title(self, root, titles: list[str], seconds: float) -> bool:
        deadline = time.time() + seconds
        while time.time() < deadline:
            if self._same_title(self._claude_title(root), titles):
                return True
            time.sleep(0.25)
        return False

    def _claude_prompt(self, root):
        edit = root.EditControl(Name="Prompt", searchDepth=70)
        return edit if edit.Exists(2, 0.2) else None

    def _claude_document(self,root,conv_id):
        doc=root.DocumentControl(searchDepth=18,Compare=lambda c,d:(c.Name or '').endswith(' - Claude Code') if conv_id!='__new__' else self._value(c).rstrip('/')=='https://claude.ai/epitaxy')
        if not doc.Exists(.3,.1):return None
        value=self._value(doc)
        if not value.startswith('https://claude.ai/'):
            try:value=doc.GetLegacyIAccessiblePattern().Value or ''
            except Exception:return None
        try:
            url=urlsplit(value)
            return doc if url.hostname=='claude.ai' and (url.path.rstrip('/')=='/epitaxy' if conv_id=='__new__' else url.path.rstrip('/').split('/')[-1]==conv_id) else None
        except ValueError:return None

    def _find(self,scope,kind,name=None):
        """Everything under scope of this kind ('EditControl', 'ButtonControl'), with exactly this name if one is given:
        one question that Windows answers itself. On 10-12 it found Claude's message box in 0.02 s, where walking the
        page element by element took 0.7 s (1 200 elements); one send walked it six times or more, so sending took
        3.5-10 s.
        An element in that answer that is gone by the time it is read (Claude drew that part anew) is left out: it is no
        longer on the page. On 10-26 one in 444 reads of the sidebar's buttons, taken while sessions ran, failed whole so;
        in a send, that would end the send before any row is pressed or the link tried (_claude_open catches only
        ChatError). Any other COM error still goes to the caller, and so does a scope that is itself gone."""
        uia,auto=self.uia,self.auto
        condition=uia.CreatePropertyCondition(auto.PropertyId.ControlTypeProperty,getattr(auto.ControlType,kind))
        if name is not None:condition=uia.CreateAndCondition(condition,uia.CreatePropertyCondition(auto.PropertyId.NameProperty,name))
        found=scope.Element.FindAll(4,condition)  # 4: TreeScope_Descendants
        controls=[]
        for i in range(found.Length):
            try:controls.append(auto.Control.CreateControlFromElement(found.GetElement(i)))
            except COMError as exc:
                if exc.hresult!=ELEMENT_GONE:raise
        return controls

    def _find_class(self,scope,part):
        """Everything under scope whose class holds part (Chromium gives an element all its classes in one string), from
        one question that Windows answers itself, as _find."""
        uia,auto=self.uia,self.auto
        found=scope.Element.FindAll(4,uia.CreatePropertyConditionEx(auto.PropertyId.ClassNameProperty,part,2))  # 2: within the name
        return [auto.Control.CreateControlFromElement(found.GetElement(i)) for i in range(found.Length)]

    def _claude_primary_composer(self, edit, parents):
        """Claude 19 can expose Prompt and its toolbar without the old dock class.
        Search only below Primary pane. Never widen the search to the page, another
        editor, or a toolbar in a side chat. The same scope limits Send as well."""
        for scope in parents:
            if "epitaxy-prompt" not in (scope.ClassName or "").split():
                continue
            adds = self._find(scope, 'ButtonControl', 'Add')
            if not adds:
                continue
            if len(adds) != 1:
                return None
            boxes = self._find(scope, 'EditControl', 'Prompt')
            if len(boxes) != 1 or claude_control_key(boxes[0]) != claude_control_key(edit):
                return None
            buttons = self._find(scope, 'ButtonControl')
            model = [b for b in buttons if (b.Name or '').startswith('Model:')]
            env = [b for b in buttons if (b.Name or '').startswith('Environment:')]
            if len(model) > 1 or len(env) > 1:
                return None
            if not model or not env:
                continue
            for button in (adds[0], model[0], env[0]):
                where = self._claude_where(button)
                if button.IsOffscreen or where is None or where[0]:
                    return None
            return scope
        return None

    def _claude_where(self, ctrl):
        """Where in Claude's window a control sits, walked up from it: (in_side_chat, dock), or None when that cannot be
        told (Claude drew that part anew while it was read, or anything else went wrong). Callers take None for "not the
        session's own", never for "the session's own": sending to the wrong place is worse than not sending.

        in_side_chat: a parent named "Side chat" (11-17: the side chat's region and its composer's group are both), so its
        box, Send, questions and dock can be passed over. The page itself is not read: a session may be titled
        "Side chat" too, and the page's name is that title ("<title> - Claude Code").
        dock: the nearest group/approval-dock, or the verified main composer on newer builds."""
        try:
            node = ctrl
            in_side_chat = False
            dock = None
            parents = []
            primary = False
            for _ in range(40):
                node = node.GetParentControl()
                if node is None:
                    break
                if node.ControlTypeName in ("DocumentControl", "WindowControl"):
                    break  # the page and the window are not looked at
                name = (node.Name or "").strip().casefold()
                if name.startswith(CLAUDE_SIDE_CHAT.casefold()):
                    in_side_chat = True
                if name == "primary pane":
                    primary = True
                elif not primary and node.ControlTypeName == "GroupControl":
                    parents.append(node)
                if dock is None and approval_dock(node):
                    dock = node
            if (dock is None and primary and not in_side_chat
                    and node is not None and node.ControlTypeName == "DocumentControl"
                    and ctrl.ControlTypeName == 'EditControl' and ctrl.Name == 'Prompt'):
                dock = self._claude_primary_composer(ctrl, parents)
            return in_side_chat, dock
        except Exception:
            return None

    def _claude_verified_prompt(self,root,conv_id):
        doc=self._claude_document(root,conv_id)
        if doc is None:raise InputNotSubmitted('Claude 会话身份未核实，尚未发送；请打开目标对话')
        edits=[c for c in self._find(doc,'EditControl','Prompt') if not c.IsOffscreen and c.IsEnabled]
        # Only the session's own box: while a side chat is open the page holds two boxes named Prompt, and its box must
        # never be written into (11-17). An existing session's box sits in its dock; a new page's was never measured
        # with one, so there no dock is required.
        wanted=[]
        in_side_chat=outside_dock=unclear=0
        for edit in edits:
            where=self._claude_where(edit)
            if where is None:
                unclear+=1;continue
            side,dock=where
            if side:
                in_side_chat+=1;continue
            if conv_id!='__new__' and dock is None:
                outside_dock+=1;continue
            wanted.append(edit)
        if len(wanted)!=1:
            reason = ('Claude 已找到输入框，但无法确认它属于主对话，尚未发送'
                      if len(edits) == outside_dock == 1 else 'Claude 输入框不唯一或尚未就绪，尚未发送')
            raise InputNotSubmitted(reason,
                                    f'屏幕上可用的 Prompt 框有 {len(edits)} 个：{in_side_chat} 个在侧边对话里，'
                                    f'{outside_dock} 个不在主对话的输入区里，{unclear} 个说不清')
        return doc,wanted[0]

    def _claude_send_button(self,doc,edit,conv_id):
        """The one Send this message may be submitted with, once its box is verified.
        An existing session's Send is looked for in that box's own dock alone (11-17: the side chat's Send is on the
        same page, and pressing it would send the side chat's draft), and no side chat's button is ever taken, nor one
        whose place cannot be told. A new page has no dock to look in (not measured), so the page is searched as before.
        Raises the same refusals the caller gave before."""
        if conv_id=='__new__':
            scope=doc;refusal='Claude 新对话发送按钮尚未就绪'
        else:
            where=self._claude_where(edit)
            if where is None:raise InputNotSubmitted('没有唯一可用的 Claude 发送按钮，尚未发送')
            side,dock=where
            if side or dock is None:raise InputNotSubmitted('没有唯一可用的 Claude 发送按钮，尚未发送')
            scope=dock;refusal='没有唯一可用的 Claude 发送按钮，尚未发送'
        buttons=[]
        for button in self._find(scope,'ButtonControl','Send'):
            if button.IsOffscreen or not button.IsEnabled:continue
            where=self._claude_where(button)
            if where is None or where[0]:continue
            buttons.append(button)
        if len(buttons)!=1:raise InputNotSubmitted(refusal)
        return buttons[0]

    @staticmethod
    def _same_input(actual,expected):
        # Contenteditable appends a final line break. Preserve meaningful spaces and all text.
        # Claude's box reads back without its empty lines: on 12-07 a 2524-character message with 17 empty lines read
        # back as 2507 characters and was never sent. Lines that are empty or hold only blanks make no difference.
        a=actual.replace('\r\n','\n').rstrip('\n');e=expected.replace('\r\n','\n').rstrip('\n')
        if a==e:return True
        return [line for line in a.split('\n') if line.strip()]==[line for line in e.split('\n') if line.strip()]

    def _claude_show(self,hwnd):
        """Claude keeps its page, and what UI Automation reads of it, up to date only while its window is shown. Minimised,
        the message box went on reading as the message just sent after Claude had emptied it, until the window came back:
        the phone's next message was turned away as somebody's draft (10-12, 12:04 and 12:44, after the user had glanced at
        the PC the next one went), and a write took seconds to read back (12:03, read back wrong and given up). Brought up,
        the box read empty within 0.1 s (test session, 10-12 20:59). So the window is brought up first and given a moment to
        draw, and stays up afterwards, so Claude's questions keep reaching the phone.
        It is not made the active window: the keyboard stays where it was. While a send made Claude the active window, an
        'e' typed on the PC went into Claude's box and turned the next phone message away (10-12 21:31). Restored without
        activation, the page caught up within 0.3 s with WeChat still in front (21:46); covered at its message box, it is
        put on top, still without activation. Text and Send go through UI Automation and need no keyboard."""
        try:
            changed=False
            if win32gui.IsIconic(hwnd):
                win32gui.ShowWindow(hwnd,win32con.SW_SHOWNOACTIVATE);changed=True;time.sleep(.25)  # it slides up first
            if self._claude_covered(hwnd):
                win32gui.SetWindowPos(hwnd,win32con.HWND_TOP,0,0,0,0,win32con.SWP_NOMOVE|win32con.SWP_NOSIZE|win32con.SWP_NOACTIVATE);changed=True
        except Exception:return  # gone, or would not come up: the send goes on and reports what it finds
        if changed:time.sleep(.3)

    def _claude_unminimize(self):
        """For the phone's reading of a Claude conversation (every 5 s): a minimised window is restored, never made the
        active window, and never put over other windows (the user's pick, 10-12). Minimised, the Stop button still read as
        shown 4 s after the turn had ended; restored, it was gone within 0.3 s (10-12 21:46)."""
        try:
            hwnd=app_window(CLAUDE_PROCESS)
            if not hwnd or not win32gui.IsIconic(hwnd):return False
            win32gui.ShowWindow(hwnd,win32con.SW_SHOWNOACTIVATE)
        except Exception:return False
        time.sleep(.3);return True

    @staticmethod
    def _claude_covered(hwnd)->bool:
        """Other windows over all of Claude's window: at its middle, at its message box and near its top. A window that
        shows somewhere is drawn; one wholly covered may not be."""
        left,top,right,bottom=win32gui.GetWindowRect(hwnd)
        if right-left<50 or bottom-top<200:return False
        x=(left+right)//2
        for y in ((top+bottom)//2,bottom-90,top+120):
            if win32gui.GetAncestor(win32gui.WindowFromPoint((x,y)),2)==hwnd:return False  # 2: GA_ROOT
        return True

    def _fill_claude_prompt(self,item,root,text,replace=None):
        name=item.get('title') or '新会话'
        _,edit=self._claude_verified_prompt(root,item['id'])
        draft=self._value(edit)
        # A window that was just brought up may still be catching up on what Claude did while it was down: look again
        # for a moment before taking the box's text for somebody's draft.
        deadline=time.monotonic()+.8
        while draft.strip() and not self._same_input(draft,text) and time.monotonic()<deadline:
            time.sleep(.15);_,edit=self._claude_verified_prompt(root,item['id']);draft=self._value(edit)
        if draft.strip() and not self._same_input(draft,text):
            if self._claude_stale_copy(item,draft):
                self.log(f"Claude「{name}」输入框里留着刚发出去那条的副本，已换成新消息")
            elif replace is not None and norm(replace) and norm(replace) in (norm(draft),norm(draft.strip()[:DRAFT_SHOWN])):
                # the phone was shown this text, or the first DRAFT_SHOWN characters of it, and asked for it to go (DesktopDraft)
                self.log(f"Claude「{name}」按手机上的确认，换掉了输入框里的 {len(draft.strip())} 个字（开头：{one_line(draft,20)}）")
            else:
                hidden='；框里第一行却标着空，屏幕上多半看不到这些字' if self._claude_box_marked_empty(edit) else ''
                self.log(f"Claude「{name}」输入框里已有别的文字（{len(draft.strip())} 字，开头：{one_line(draft,20)}），没有覆盖{hidden}")
                raise DesktopDraft(f'电脑上 Claude 的输入框里有别的字（「{one_line(draft,16)}」），没有覆盖；可以在这里换掉它再发，'
                                   '或者先到电脑上处理', draft.strip()[:DRAFT_SHOWN])
        # Written at most twice, with longer waits than the 2 s there were. On 10-12 a write was read back wrong for
        # 2 s while Claude's window was busy, and the message was given up. A write replaces the whole box, so a first
        # write that lands late does no harm.
        for wait in (3,4):
            _,edit=self._claude_verified_prompt(root,item['id'])
            if not self._same_input(self._value(edit),text):
                try:
                    # the box, not whatever else in the window had the keyboard (an open side panel); only while Claude is
                    # the active window already: a focus call can make it the active one, and keys typed on the PC follow
                    try:
                        if winctl._is_front(root.NativeWindowHandle):edit.SetFocus()
                    except Exception:pass
                    value=edit.GetValuePattern()
                    if value is None or value.IsReadOnly:raise RuntimeError('no writable ValuePattern')
                    if value.SetValue(text) is False:raise RuntimeError('SetValue failed')
                except Exception as exc:raise InputNotSubmitted('文字未能完整写入 Claude，尚未发送；手机副本已保留') from exc
            deadline=time.monotonic()+wait
            while True:
                doc,edit=self._claude_verified_prompt(root,item['id'])
                if self._same_input(self._value(edit),text):return doc,edit
                if time.monotonic()>=deadline:break
                time.sleep(.1)
        shown=self._value(edit)
        self.log(f"Claude「{name}」写进输入框后读回不一致（读到 {len(shown.strip())} 字：{one_line(shown,20)}）")
        raise InputNotSubmitted('Claude 输入框内容与消息不一致，尚未发送；请检查输入法候选和桌面草稿')

    def _claude_stale_copy(self,item,draft):
        """The box holds exactly the last message this session already received: a copy left behind, not anyone's
        draft. On 10-12 such text sat in the box after a send, while the screen showed the box empty, and turned away
        the phone's next message five times. The cause was a minimised window (_claude_show now brings it up first);
        this stays for a window that could not be brought up.
        What was sent last is known from what this service sent there itself, or else from the record, read from its
        end: 512 KB, then 8 MB. At 12:44 that day the last message lay 1.2 MB back, behind a long turn full of
        screenshots; only 512 KB was read then, and the copy was taken for a draft three times."""
        want=norm(draft)
        if not want or item.get('id')=='__new__':return False
        if want==norm(self.sent_last.get(item['id'],'')):return True
        try:
            path=conv_path(item)
            if not path:return False
            for size in (512<<10,8<<20):
                lines,whole=read_tail(path,size)
                sent=claude_last_sent(lines)
                if sent or whole:break
        except Exception:return False
        return any(norm(s)==want for s in sent)

    @staticmethod
    def _claude_box_marked_empty(edit)->bool:
        """Claude marks the first line of an empty box 'is-editor-empty'; its gray placeholder or suggested next message
        shows there. Read only for the log: whether text read from the box was on screen at all."""
        try:
            first=next((c for c in edit.GetChildren() if c.ControlTypeName=='GroupControl'),None)
            return first is not None and 'is-editor-empty' in (first.ClassName or '').split()
        except Exception:return False

    @staticmethod
    def _value(ctrl) -> str:
        try:
            return ctrl.GetValuePattern().Value or ""
        except Exception:
            pass
        try:
            return ctrl.GetTextPattern().DocumentRange.GetText(-1) or ""
        except Exception:
            return ""

    def _claude_sidebar_buttons(self, root, item, titles=()) -> list:
        """The buttons in Claude's sidebar that may open this session, best first. A click there switches inside
        the running app at once, while a claude:// link first starts a second Claude.exe (8-15 s on a busy morning,
        10-12), and since Claude 2.1.299 (10-15) Claude mostly ignores the link: with no row found, sending to a
        session not on screen failed after 25 s (10-20).
        A row is named by the session's title, alone or followed by what Claude says of it; in Claude's new window
        (10-26) '<title> Running', '<title> Awaiting answer', '<title> Started by Claude from <parent>' or '<title>
        Started from a suggestion in <project>'; before 10-15, '<state> <title>'. Until 10-26 only 'Started by' was
        looked for after the title, so a running session, or one waiting on an answer from the phone, went to the
        link. A name with any other ending (an error, say) counts when the row's first line is the title itself.
        A row that has nested sessions carries its session id: that row comes first, and a row of the same title that
        carries another session's id is left out. Two sessions can still share a title and one session can show
        twice, so the caller presses these in turn and checks the session address after each. A suggested task card
        names a button by its title too, and so do buttons inside a row ('More options for …', 'Hide nested
        sessions …'): those are left out."""
        wanted = {t.strip() for t in [item.get("title") or "", *titles] if t and t.strip()}
        conv_id = item.get("id") or ""
        found = self._claude_id_rows(root, conv_id)
        by_id = bool(found)
        if not wanted:
            return found
        for ctrl in self._find(root, "ButtonControl"):
            try:
                name = (ctrl.Name or "").strip()
            except Exception:
                continue
            fit = self._claude_row_fit(name, wanted)
            if not fit or self._in_task_card(ctrl):
                continue
            carried, first_line = self._claude_row_parts(ctrl)
            if carried and (carried != conv_id or by_id):
                continue  # another session's row, or this one's, already first
            if fit == "first line" and first_line not in wanted:
                continue
            found.append(ctrl)
        return found

    @staticmethod
    def _claude_row_fit(name: str, wanted) -> str:
        """'name' when a row of one of these titles is named so; 'first line' when the name is a title and something
        else ('<title> <error>', or another session's '<title> and more'), a row of that title only if its first line
        is the title; '' otherwise."""
        fit = ""
        for title in wanted:
            if name == title:
                return "name"
            if name.startswith(title + " "):
                if _CLAUDE_ROW_ENDING.fullmatch(name[len(title) + 1:]):
                    return "name"
                fit = "first line"
            elif name.endswith(" " + title) and _CLAUDE_ROW_STATE.fullmatch(name[: -len(title) - 1]):
                return "name"
        return fit

    def _claude_row_parts(self, ctrl) -> tuple[str, str]:
        """The session id a sidebar row carries ('' for most rows) and its first line, from one question to Windows
        (1-7 ms on 10-26). Neither the group that holds the id nor the row's lines are control elements, so _find does
        not see them; the raw view does."""
        try:
            uia, auto = self.uia, self.auto
            request = uia.CreateCacheRequest()
            request.TreeFilter = uia.RawViewCondition
            props = auto.PropertyId
            for prop in (props.AutomationIdProperty, props.ControlTypeProperty, props.NameProperty):
                request.AddProperty(prop)
            found = ctrl.Element.FindAllBuildCache(4, uia.RawViewCondition, request)  # 4: TreeScope_Descendants
            carried = first_line = ""
            for i in range(found.Length):
                element = found.GetElement(i)
                m = _CLAUDE_ROW_ID.fullmatch(element.CachedAutomationId or "")
                carried = carried or (m[1] if m else "")
                if not first_line and element.CachedControlType == auto.ControlType.TextControl:
                    first_line = (element.CachedName or "").strip()
            return carried, first_line
        except Exception:
            return "", ""

    def _claude_id_rows(self, root, conv_id: str) -> list:
        """The sidebar rows that carry this session's id. In Claude's new window (10-26) a row that has nested sessions
        holds a group named by React's id for it and then the session's ('_r_82_local_…'), and the row is that group's
        parent. One question to Windows (0.05 s on 10-26), in the raw view: the group is not a control element."""
        if not conv_id.startswith("local_"):
            return []
        try:
            uia, auto = self.uia, self.auto
            request = uia.CreateCacheRequest()
            request.TreeFilter = uia.RawViewCondition
            request.AddProperty(auto.PropertyId.AutomationIdProperty)
            condition = uia.CreatePropertyConditionEx(auto.PropertyId.AutomationIdProperty, conv_id, 2)  # 2: substring
            found = root.Element.FindAllBuildCache(4, condition, request)
            rows = []
            for i in range(found.Length):
                group = found.GetElement(i)
                m = _CLAUDE_ROW_ID.fullmatch(group.CachedAutomationId or "")
                if not m or m[1] != conv_id:
                    continue  # the search palette's items hold the id too ('command-palette-item-local_…')
                parent = uia.RawViewWalker.GetParentElement(group)
                row = auto.Control.CreateControlFromElement(parent) if parent else None
                if row is not None and row.ControlTypeName == "ButtonControl":
                    rows.append(row)
            return rows
        except Exception:
            return []

    @staticmethod
    def _in_task_card(ctrl) -> bool:
        node = ctrl
        for _ in range(4):
            try:
                node = node.GetParentControl()
                if node is None:
                    return False
                if re.fullmatch(r"\d+ suggested tasks?", (node.Name or "").strip()):
                    return True
            except Exception:
                return False
        return False

    def _claude_press(self, hwnd, button) -> bool:
        try:
            self._claude_show(hwnd)  # a minimised window does not redraw the new session; brought up without activation
            pattern = button.GetInvokePattern()
            return pattern is not None and pattern.Invoke() is not False
        except Exception:
            return False

    def _claude_open(self, item: dict, titles: list[str]):
        taken=False
        try:
            hwnd,root=self._claude_root()
            if self._claude_document(root,item['id']) is not None:return hwnd,root
            for button in self._claude_sidebar_buttons(root,item,titles)[:4]:
                clicked=time.time()
                if not self._claude_press(hwnd,button):continue
                # Once Claude's log shows the click was taken, wait for the page and open no link: on 10-12 a 42 MB
                # session took 37 s to draw after its click, and the link opened 12 s in only started a second
                # Claude.exe. With no such line in 3 s this button led elsewhere (another session of the same title),
                # and the next one is pressed; after the last, the link below decides.
                start=time.monotonic()
                while True:
                    if self._claude_document(root,item['id']) is not None:return hwnd,root
                    waited=time.monotonic()-start
                    taken=taken or claude_focus_logged(item['id'],clicked)
                    if waited>=(CLAUDE_SWITCH_TAKEN_WAIT if taken else 3):break
                    time.sleep(.25)
                if taken:break
        except ChatError:pass
        if taken:
            raise InputNotSubmitted(f"电脑上的 Claude 已经切到这个会话，但 {CLAUDE_SWITCH_TAKEN_WAIT} 秒还没显示出来（对话很长时会这样），尚未发送；请稍后再发")
        # Claude ignores a link identical to the one before it ("second-instance: suppressing duplicate
        # argv" in its main.log), so a second try with the same link changed nothing; a random tail makes
        # every link new and the session address is unaffected.
        os.startfile(f"claude://claude.ai/epitaxy/{item['id']}?r={secrets.token_hex(3)}")
        hwnd = self._front(CLAUDE_PROCESS, 8.0)
        if not hwnd:
            raise SendNotSubmitted("电脑上 Claude 没开，尚未发送")
        root = self._need_auto().ControlFromHandle(hwnd)
        deadline=time.monotonic()+CLAUDE_SWITCH_WAIT
        while time.monotonic()<deadline and self._claude_document(root,item['id']) is None:time.sleep(.25)
        if self._claude_document(root,item['id']) is None:
            shown = self._claude_title(root)
            raise InputNotSubmitted(f"电脑上的 Claude 等了 {CLAUDE_SWITCH_WAIT} 秒还没切到这个会话（现在显示的是「{shown or '别的页面'}」），尚未发送")
        return hwnd, root

    def _claude_wait_prompt(self, root, conv_id: str, seconds: float = CLAUDE_PROMPT_WAIT):
        """Right after a switch the session's message box can be missing for a moment, or be rebuilt while it
        is being read (a busy PC draws slowly); nothing has been typed yet, so just look again."""
        deadline = time.monotonic() + seconds
        while True:
            try:
                return self._claude_verified_prompt(root, conv_id)
            except Exception as exc:
                if time.monotonic() >= deadline:
                    if isinstance(exc, ChatError):
                        raise
                    raise InputNotSubmitted("Claude 输入框还没准备好，尚未发送") from exc
            time.sleep(0.2)

    def _claude_dock(self, root):
        """The part below the conversation that holds the message box and, above it, Claude's questions and plan
        choices (class approval-dock): six levels up from the box on 10-12. Going up from the box takes 0.03 s;
        searching the window for it took 0.45 s, every 5 s while the phone shows the conversation, on the one desktop
        worker that also sends. With no message box (a question can take its place) the window is searched as before,
        and so is a side chat's dock (11-17) passed over."""
        try:
            for box in self._find(root,'EditControl','Prompt'):
                where=self._claude_where(box)
                if where is not None and not where[0] and where[1] is not None:return where[1]
        except Exception:pass
        try:
            docks=[c for c in self._find_class(root,'approval-dock') if approval_dock(c)]
        except Exception:docks=[]
        for dock in docks:
            where=self._claude_where(dock)
            if where is not None and not where[0]:return dock
        if docks:return None
        dock = root.GroupControl(searchDepth=45, Compare=lambda c, d: approval_dock(c))
        if not dock.Exists(1, 0.1):return None
        where=self._claude_where(dock)
        return None if where is None or where[0] else dock

    def _claude_ask(self, root, doc=None):
        """Where Claude asks something: its newest question card, or else the dock. In Claude's new window (10-26) a
        question (AskUserQuestion) is a card among the messages (CLAUDE_QUESTION_CARD) and the dock holds only the message
        box; read in the dock alone, the phone showed no question at all, with the conversation on screen all along
        (10-26 22:00-22:17), and none could be answered from it. A card with no button left to press is passed over.
        A side chat's card is passed over too (11-17): picking one there would answer the side chat, not the phone's
        session.
        doc: the conversation, to look in it alone (one question to Windows) rather than the whole window."""
        try:
            for card in reversed(self._find_class(doc if doc is not None else root, CLAUDE_QUESTION_CARD)):
                where=self._claude_where(card)
                if where is None or where[0]:continue
                if question_card(card) and any(button.IsEnabled for button in self._find(card, "ButtonControl")):
                    return card
        except Exception:
            pass
        return self._claude_dock(root)

    def _click_control(self, hwnd, ctrl):
        """A real left click in the middle of ctrl, for a control that takes a click but not UI Automation's press: an
        option of Claude's question card (10-27 08:19: DoDefaultAction and Toggle both answered done, only the focus moved
        to it, and Next then sent the option Claude had chosen first). Scrolled into view first; not done where another
        window covers that spot. Claude comes to the front for it (a click reaches only the front window); the pointer
        goes back where it was, and the caller gives the keyboard back (_give_back_keyboard)."""
        try:
            if ctrl.IsOffscreen:
                ctrl.GetScrollItemPattern().ScrollIntoView()
                time.sleep(0.3)
        except Exception:
            pass
        rect = ctrl.BoundingRectangle
        if rect.width() <= 2 or rect.height() <= 2:
            raise ChatError("这个选项在电脑上没显示出来，没有点；请在电脑上选")
        x, y = (rect.left + rect.right) // 2, (rect.top + rect.bottom) // 2
        if not winctl.input_desktop_ready():
            raise ChatError("电脑已锁屏，没有点；解锁后再选")
        with self.input_lock:
            pointer = win32gui.GetCursorPos()
            try:
                winctl.focus(hwnd)
                # Something can be over that spot for a moment: on 10-27 at 09:55 a tap was refused so, and the same tap
                # 46 s later went through (no screen saver is set on that PC). Looked at again for 2 s; the window still
                # there then is named, for the log.
                deadline = time.monotonic() + 2
                while (top := win32gui.GetAncestor(win32gui.WindowFromPoint((x, y)), 2)) != hwnd:  # 2: GA_ROOT
                    if time.monotonic() >= deadline:
                        try:
                            cover = f"{win32gui.GetClassName(top)}，{_process_of(top) or '?'}"
                        except Exception:
                            cover = "?"
                        raise ChatError(f"电脑上 Claude 的这个选项被别的窗口挡住了（{cover}），没有点")
                    time.sleep(0.2)
                # As a hand does it: the pointer there first, then press and release apart. So it picked the option at
                # once on 10-27 09:39; at 09:09 winctl.click_screen (press and release at one go) was not seen to.
                win32api.SetCursorPos((x, y))
                time.sleep(0.15)
                winctl._send([winctl._mouse_input(winctl.MOUSEEVENTF_LEFTDOWN)])
                time.sleep(0.06)
                winctl._send([winctl._mouse_input(winctl.MOUSEEVENTF_LEFTUP)])
            except winctl.WinError as exc:
                raise ChatError(f"{exc}，没有点") from exc
            finally:
                try:
                    win32api.SetCursorPos(pointer)
                except Exception:
                    pass

    # -- actions (run on the worker thread)

    def send(self, app: str, conv_id: str, text: str, images=None, replace=None) -> dict:
        """Open the conversation, put the text in, press Enter. Returns right after Enter; the phone then
        asks check() until the message shows up in the conversation file.
        replace: text in Claude's box that the phone was shown (DesktopDraft) and agreed may be replaced."""
        from agents import registry
        text = clean_text(text)
        require_send_desktop()
        item = find(app, conv_id)
        agent = registry.get(app)
        path = conv_path(item)
        offset = file_size(path)
        started = time.time()
        name = agent.manifest()["name"]["zh"]
        try:
            agent.desktop_send(self, item, text, images, replace)
        except ChatError as exc:  # the phone shows it too, but a failed send should be in the log
            self.log(f"没发给 {name}「{item['title']}」（{time.time() - started:.1f} 秒）：{exc}"
                     + (f"；{exc.detail}" if getattr(exc, 'detail', '') else ''))
            raise
        self.log(f"发给 {name}「{item['title']}」：{one_line(text, 40)}（{time.time() - started:.1f} 秒提交）")
        return {"ok": True, "pressed": True, "offset": offset, "running": summary(item).get("status") == "running",
                "text": agent.desktop_send_text}

    @staticmethod
    def check(app: str, conv_id: str, offset: int, text: str) -> dict:
        """Has the message from send() reached the conversation file? (no window work: runs anywhere)"""
        from agents import registry
        item = find(app, conv_id)
        return registry.get(app).desktop_check(item, int(offset), clean_text(text))

    def _send_codex(self, item: dict, text: str) -> None:
        encoded = quote(text, safe="")
        direct = len(encoded) <= URL_PREFILL_LIMIT
        url = f"codex://threads/{item['id']}?prompt=" + (encoded if direct else quote(PLACEHOLDER, safe=""))
        old = app_window(CODEX_PROCESS)
        before = picture_mark(old) if old else None
        os.startfile(url)
        hwnd = self._front(CODEX_PROCESS, 8.0)
        if not hwnd:
            raise ChatError("电脑上 Codex 没开，或者没能打开它的窗口")
        settle(hwnd, before if hwnd == old else None)
        with self.input_lock:
            if not direct:
                self._paste(hwnd, text)
            require_send_desktop()
            winctl.press(hwnd, "Enter")

    def _claude_attachment_scope(self,edit):
        """The bounded part of Claude's page that holds this message box and its attachment cards: the nearest ancestor
        holding the box's Add button, and one level above it when that is a unique composer.

        Current Claude places the attachment tray just OUTSIDE the first ancestor holding Add (live probe: depth 4 has
        zero removers, depth 5 has the pasted card). The one step up stays: it is bounded by the same unique composer and
        never goes as far as the page or the window, where other sessions' cards could be counted."""
        node=edit
        for _ in range(9):
            node=node.GetParentControl()
            if any(not c.IsOffscreen for c in self._find(node,'ButtonControl','Add')):
                parent=node.GetParentControl() if hasattr(node,'GetParentControl') else None
                if parent is not None and parent.ControlTypeName not in ('DocumentControl','WindowControl'):
                    prompts=self._find(parent,'EditControl','Prompt')
                    adds=self._find(parent,'ButtonControl','Add')
                    if len(prompts)==1 and len(adds)==1:node=parent
                return node
        raise InputNotSubmitted('无法核对 Claude 图片附件，尚未发送')

    def _claude_attachment_cards(self,edit):
        """The pictures waiting in Claude's message box, one entry per card (11-26 P6).

        Counting buttons overcounted: one card can carry two "Remove" buttons, and the log showed 2 for one picture.
        A "Remove" button is put with the card that holds it: the nearest ancestor that also holds that card's preview,
        told apart by RuntimeId; when no such ancestor can be read, by where the buttons sit on the screen (one card's
        buttons are within CLAUDE_CARD_NEAR of each other). Two pictures pasted from the same clipboard image share one
        file name, so a name alone never tells two cards apart.

        The old rule for which buttons count stays: a visible Remove image/attachment/file, and an offscreen one when its
        preview sits in the same part (Claude hides these until the card is hovered). Each entry is
        {'key':…, 'removes':[{'button','name','kind','parent','at'}, …]}."""
        scope=self._claude_attachment_scope(edit)
        scope_key=claude_control_key(scope)
        buttons=self._find(scope,'ButtonControl')
        named=[(c,c.Name or '') for c in buttons]
        previews=[(c,n) for c,n in named if not n.startswith('Remove ')]
        preview_names={n for _,n in previews}
        removes=[]
        for c,n in named:
            if not n.startswith('Remove '):continue
            paired=n[7:] in preview_names
            if not paired and (getattr(c,'IsOffscreen',False) or claude_remove_kind(n)=='other'):continue
            removes.append((c,n))
        if not removes:return []
        chains={}
        def chain(ctrl):
            """The ancestors of a control up to (not including) the attachment scope, and no further than the page."""
            key=id(ctrl)
            if key not in chains:
                nodes=[];node=ctrl
                for _ in range(6):
                    try:node=node.GetParentControl()
                    except Exception:node=None
                    if node is None:break
                    if claude_control_key(node)==scope_key:break
                    nodes.append(node)
                    if getattr(node,'ControlTypeName','') in ('DocumentControl','WindowControl'):break
                chains[key]=nodes
            return chains[key]
        preview_ancestors={id(c):{claude_control_key(v) for v in chain(c)} for c,_ in previews}
        points={}
        def point(ctrl):
            key=id(ctrl)
            if key not in points:points[key]=claude_control_point(ctrl)
            return points[key]
        groups=[];by_key={}
        for c,n in removes:
            suffix=n[7:]
            card=None
            if suffix:
                for node in chain(c):
                    node_key=claude_control_key(node)
                    if any(pn==suffix and node_key in preview_ancestors[id(p)] for p,pn in previews if pn==suffix):
                        card=node_key;break
            if card is not None:
                group=by_key.get(card)
                if group is None:
                    group={'key':card,'removes':[]};by_key[card]=group;groups.append(group)
            else:
                at=point(c);group=None
                if at is not None:
                    group=next((g for g in groups if g.get('card') is None and g.get('at') is not None
                                and abs(g['at'][0]-at[0])<=CLAUDE_CARD_NEAR and abs(g['at'][1]-at[1])<=CLAUDE_CARD_NEAR),None)
                if group is None:
                    group={'key':('element',id(c)),'card':None,'at':at,'removes':[]};groups.append(group)
            group['removes'].append({'button':c,'name':n,'kind':claude_remove_kind(n),
                                     'parent':claude_parent_type(c),'at':point(c)})
        return groups

    def _claude_image_count(self,edit):
        """Pictures waiting in the message box, counted one per card."""
        return len(self._claude_attachment_cards(edit))

    def _paste_claude_image(self,hwnd,root,item,edit,path,expected_count,wait=None):
        """Paste bitmap data, never text shortcuts. Submit only after the card is there and the count holds still.

        11-26 P6: the wait was 6 s and a loaded Claude took 8 s to draw the card; the count is of cards, and the paste
        is pressed once, never again while waiting. More cards than were pasted stops at once: the phone is told, and
        the send does not go (what was put in is taken back by _send_claude_now). `wait` is this picture's share of the
        send's whole picture time (CLAUDE_IMAGES_WAIT); when the rest of that time is shorter than CLAUDE_ATTACH_WAIT,
        running out of it is reported as the computer being too slow, not as this one picture failing."""
        import io,win32clipboard,win32con
        from PIL import Image
        with Image.open(path) as source:
            buf=io.BytesIO();source.convert('RGB').save(buf,format='BMP');dib=buf.getvalue()[14:]
        _clip_open();saved={}
        try:
            fmt=0
            while True:
                fmt=win32clipboard.EnumClipboardFormats(fmt)
                if not fmt:break
                try:
                    value=win32clipboard.GetClipboardData(fmt)
                    if isinstance(value,(bytes,str)):saved[fmt]=value
                except Exception:pass
            win32clipboard.EmptyClipboard();win32clipboard.SetClipboardData(win32con.CF_DIB,dib)
            sequence=win32clipboard.GetClipboardSequenceNumber()
        finally:win32clipboard.CloseClipboard()
        try:
            winctl.focus(hwnd);_,edit=self._claude_verified_prompt(root,item['id']);edit.SetFocus()
            if not edit.HasKeyboardFocus:raise InputNotSubmitted('Claude 图片粘贴焦点未确认，尚未发送')
            winctl.press(hwnd,'Control+v')  # once: waiting never pastes again
            deadline=time.monotonic()+(CLAUDE_ATTACH_WAIT if wait is None else max(0.0,wait))
            observed=None;last=0;steady=None;trouble=''
            while True:
                try:
                    _,edit=self._claude_verified_prompt(root,item['id'])
                    observed=self._claude_image_count(edit)
                    last=observed
                except InputNotSubmitted as exc:  # the box or its tray is being drawn again: count again in a moment
                    observed=None;trouble=trouble or str(exc)
                except Exception as exc:
                    observed=None;trouble=trouble or f'{type(exc).__name__}: {str(exc)[:120]}'
                if observed is not None and observed>expected_count:
                    raise InputNotSubmitted(f'电脑上 Claude 输入框里出现了 {observed} 张图，比要发的多，尚未发送')
                if observed==expected_count:
                    if steady is None:steady=time.monotonic()
                    elif time.monotonic()-steady>=CLAUDE_ATTACH_SETTLE:return
                else:steady=None
                if time.monotonic()>=deadline:break
                time.sleep(.15)
            # Categories, control types and rounded positions only: enough to diagnose a future layout change without
            # putting draft text or file names in the service log.
            removes=[]
            try:removes=[(v['kind'],v['parent'],v['at']) for g in self._claude_attachment_cards(edit) for v in g['removes']]
            except Exception:pass
            try:
                node=edit;probe=[]
                for depth in range(1,10):
                    node=node.GetParentControl()
                    if node is None:break
                    buttons=self._find(node,'ButtonControl')
                    rms=[c for c in buttons if (c.Name or '').startswith('Remove ')]
                    probe.append((depth,sum(c.Name=='Add' for c in buttons),len(rms),sum(not c.IsOffscreen for c in rms)))
                    if node.ControlTypeName=='DocumentControl':break
            except Exception:probe=[]
            self.log(f'Claude attachment probe expected={expected_count} observed={last} '
                     f'removes(kind,parent,at)={removes} scopes(depth,add,remove,visible_remove)={probe}')
            detail=(f'read failed: {trouble}' if trouble else '')
            if wait is not None and wait<CLAUDE_ATTACH_WAIT:  # the send's whole picture time ran out inside this paste
                raise InputNotSubmitted('电脑上 Claude 显示图片太慢，尚未发送',detail)
            raise InputNotSubmitted(
                f'第 {expected_count} 张图片核验未通过（输入区识别到 {last} 张），尚未发送；后续图片未继续粘贴，请检查桌面草稿',
                detail)
        finally:
            _clip_open()
            try:
                if win32clipboard.GetClipboardSequenceNumber()==sequence:
                    win32clipboard.EmptyClipboard()
                    for fmt,value in saved.items():
                        try:win32clipboard.SetClipboardData(fmt,value)
                        except Exception:pass
            finally:win32clipboard.CloseClipboard()

    def _claude_take_back(self,root,item):
        """Take back what this send put into Claude's box (11-26 P6).

        The send only pastes after it has seen that the box holds no one else's words and no attachments, so every card
        in it now and the words in it are this send's: the Remove button of each card is pressed, the words are cleared,
        and the tray is read once more after CLAUDE_ATTACH_RECALL_WAIT, because a card can come late. What is still there
        then is taken out too, so the phone's 恢复草稿 → 再发 starts from a clean box. Only numbers are logged, and this
        never raises: the send's own refusal is what the phone has to see."""
        removed=late=cleared=0
        try:
            _,edit=self._claude_verified_prompt(root,item['id'])
            for card in self._claude_attachment_cards(edit):
                try:
                    pattern=card['removes'][0]['button'].GetInvokePattern()
                    if pattern is not None and pattern.Invoke() is not False:removed+=1
                except Exception:pass
            try:
                _,edit=self._claude_verified_prompt(root,item['id'])
                value=edit.GetValuePattern()
                cleared=int(value is not None and not value.IsReadOnly and value.SetValue('') is not False)
            except Exception:pass
            time.sleep(CLAUDE_ATTACH_RECALL_WAIT)
            _,edit=self._claude_verified_prompt(root,item['id'])
            cards=self._claude_attachment_cards(edit)
            late=len(cards)
            for card in cards:
                try:
                    pattern=card['removes'][0]['button'].GetInvokePattern()
                    if pattern is not None and pattern.Invoke() is not False:removed+=1
                except Exception:pass
        except Exception:pass
        try:self.log(f'Claude attachment recall removed={removed} late={late} cleared={cleared}')
        except Exception:pass

    @staticmethod
    def _keyboard_owner():
        """The window someone at the PC is using: keyboard or mouse used within KEYBOARD_IN_USE seconds, and not Claude."""
        try:
            idle=winctl.idle_seconds()
            if idle is None or idle>KEYBOARD_IN_USE:return None
            hwnd=win32gui.GetForegroundWindow()
            if not hwnd or _process_of(hwnd)==CLAUDE_PROCESS or win32gui.GetClassName(hwnd) in ('Progman','WorkerW','Shell_TrayWnd'):return None
            return hwnd
        except Exception:return None

    @staticmethod
    def _give_back_keyboard(before):
        """Writing into Claude's box through UI Automation makes Claude the active window (10-12: Notepad was in front until
        the text was written, Claude after). Someone using the PC gets the keyboard back in the window they were in, so
        what they type goes there and not into Claude's box (10-12 21:31: an 'e'). With nobody at the PC Claude stays in
        front, where its questions keep reaching the phone."""
        if not before:return
        try:
            if win32gui.IsWindow(before) and not win32gui.IsIconic(before) and _process_of(win32gui.GetForegroundWindow())==CLAUDE_PROCESS:
                winctl.focus(before,strict=False)
        except Exception:pass

    def _send_claude(self, item: dict, text: str, images=None, replace=None) -> None:
        before=self._keyboard_owner()
        try:self._send_claude_now(item,text,images,replace)
        finally:self._give_back_keyboard(before)

    def _send_claude_now(self, item: dict, text: str, images=None, replace=None) -> None:
        titles = [item["title"], conversation_title(item)]
        hwnd, root = self._claude_open(item, titles)
        self._claude_show(hwnd)  # a minimised window reads stale: the message box still held the last message (10-12)
        self._claude_wait_prompt(root, item['id'])
        with self.input_lock:
            require_send_desktop()
            placed=0  # how many of this send's pictures have been pasted: from then on the box's cards are this send's
            try:
                doc,edit=self._fill_claude_prompt(item,root,text,replace)
                if images:
                    if self._claude_image_count(edit):raise InputNotSubmitted('Claude 桌面已有附件，尚未发送；请先处理桌面草稿')
                    images_until=time.monotonic()+CLAUDE_IMAGES_WAIT  # 11-26: all pictures of one send fit in the phone's 60 s
                    for index,image in enumerate(images,1):
                        left=images_until-time.monotonic()
                        if left<=0:raise InputNotSubmitted('电脑上 Claude 显示图片太慢，尚未发送')
                        placed=index  # before the paste: one that fails half-way has to be taken back too
                        self._paste_claude_image(hwnd,root,item,edit,image['path'],index,wait=min(CLAUDE_ATTACH_WAIT,left))
                    doc,edit=self._claude_verified_prompt(root,item['id'])
                    if self._claude_image_count(edit)!=len(images):raise InputNotSubmitted('Claude 附件数量已变化，尚未发送')
                button=self._claude_send_button(doc,edit,item['id'])
                require_send_desktop()
                _,edit=self._claude_verified_prompt(root,item['id'])
                if not self._same_input(self._value(edit),text):raise InputNotSubmitted('提交前输入内容已变化，尚未发送')
            except ChatError:
                if placed:self._claude_take_back(root,item)  # 11-26 P6: the phone's 恢复草稿 → 再发 starts clean
                raise
            except Exception as exc:  # the window changed under UI Automation before Send was pressed
                if placed:self._claude_take_back(root,item)
                raise InputNotSubmitted('Claude 界面正在变化，尚未发送；手机副本已保留') from exc
            try:
                pattern=button.GetInvokePattern()
                if pattern is None:raise InputNotSubmitted('Claude 发送按钮不支持可靠提交，尚未发送')
                if pattern.Invoke() is False:raise ChatError('Claude 发送按钮结果未确认，请先核对，不会重复提交')
            except InputNotSubmitted:raise
            except Exception as exc:raise ChatError('Claude 提交结果未确认，请先核对，不会自动重复提交') from exc
            self.sent_last[item['id']]=text  # a copy of it left in the box is no one's draft

    def press_enter(self, app: str, conv_id: str) -> dict:
        """The 'press Enter once more' button: only when that app is in front."""
        from agents import registry
        try:
            process = registry.get(app).desktop_process
        except Exception:
            process = ""
        if not process or front_process() != process:
            raise ChatError("那个应用现在不在电脑最前面，没按")
        hwnd = app_window(process)
        with self.input_lock:
            winctl.press(hwnd, "Enter")
        return {"ok": True, "text": "按了回车"}

    def open(self, app: str, conv_id: str) -> dict:
        from agents import registry
        item = find(app, conv_id)
        registry.get(app).desktop_open(self, item)
        return {"ok": True, "text": f"电脑上已打开「{item['title']}」"}

    def new_codex(self, folder: str, text: str) -> dict:
        """Start a Codex thread with this first message. Returns right after Enter; the phone then asks
        new_check() until the thread shows up (Codex takes several seconds to set a new thread up)."""
        text = clean_text(text)
        if folder and not Path(folder).is_dir():
            raise ChatError("这个文件夹不存在")
        started = int(time.time() * 1000)
        encoded = quote(text, safe="")
        direct = len(encoded) <= URL_PREFILL_LIMIT
        url = "codex://threads/new?prompt=" + (encoded if direct else quote(PLACEHOLDER, safe=""))
        if folder:
            url += "&path=" + quote(folder, safe="")
        old = app_window(CODEX_PROCESS)
        before = picture_mark(old) if old else None
        os.startfile(url)
        hwnd = self._front(CODEX_PROCESS, 8.0)
        if not hwnd:
            raise ChatError("电脑上 Codex 没开，或者没能打开它的窗口")
        settle(hwnd, before if hwnd == old else None)
        with self.input_lock:
            if not direct:
                self._paste(hwnd, text)
            winctl.press(hwnd, "Enter")
        self.log(f"新建 Codex 对话：{one_line(text, 40)}")
        return {"ok": True, "pressed": True, "started": started, "text": "已按回车，等新对话出现"}

    def new_claude(self,*args,**kwargs):
        before=self._keyboard_owner()  # writing the first message makes Claude the active window, as in _send_claude
        try:return self._new_claude_now(*args,**kwargs)
        finally:self._give_back_keyboard(before)

    def _claude_new_buttons(self,root):
        doc,edit=self._claude_verified_prompt(root,'__new__')
        # The new Environment picker is a sibling of the composer. Query the
        # identity-checked new-session document instead of a fixed ancestor depth.
        return doc,[c for c in self._find(doc,'ButtonControl') if not c.IsOffscreen]

    @classmethod
    def _claude_folder_ready(cls,names,expected,folder='',buttons=None):
        items=list(buttons) if buttons is not None else list(names)
        if buttons is not None:
            names=[]
            for item in items:
                try:names.append(item.Name or '')
                except Exception:names.append('')
        env_names=[n for n in names if isinstance(n,str) and n.startswith('Environment: ')]
        folder_items=[(n,item) for n,item in zip(names,items) if isinstance(n,str) and n.startswith('Folder: ')]
        if expected==CLAUDE_NO_FOLDER:
            if env_names or folder_items:
                return env_names==['Environment: This computer'] and [n for n,_ in folder_items]==['Folder: Choose folder…']
            return 'Local' in names and names.count(expected)==1
        if folder_items:
            if env_names!=['Environment: This computer'] or len(folder_items)!=1:return False
            want=_folder_path_key(folder,require_absolute=False)
            if want is None:return False
            return _folder_button_path(folder_items[0][1])==want
        if env_names:
            return env_names==['Environment: '+expected]
        return 'Local' in names and names.count(expected)==1

    def _new_claude_now(self,folder,text,images,dispatched,folder_unique=False,timing=None,prepare=None):
        """A fresh Code composer; never invoke a workspace-trust or permission button.

        folder '': a session in no folder, "No folder" on the desktop (Claude makes a scratch folder for it). The
        composer opens on the last folder used, so No folder is picked in its folder menu (10-12).
        folder_unique: no other folder the phone knows has this folder's name, so the folder button by the
        message box, which shows only the name, is proof enough. Otherwise its menu is opened to read the
        full path of the ticked entry; that check ran twice per new conversation and was the menu the user
        saw flicker open and shut after the folder had already changed (10-12)."""
        phase=timing or (lambda *args:None)
        phase('claude_open','打开 Claude 新建输入区')
        require_send_desktop();item={'id':'__new__'}
        expected=Path(folder).name if folder else CLAUDE_NO_FOLDER
        def bar(root):  # the new session's page and the buttons around its message box, in page order
            return self._claude_new_buttons(root)
        def close_menu(menu,hwnd):
            if self._claude_document(self._need_auto().ControlFromHandle(hwnd),'__new__') is not None and menu.Exists(.1) and not menu.IsOffscreen:
                # ExpandCollapse does not focus the popup. Escape in the composer can
                # cancel the folder selection instead of closing the menu.
                menu.SetFocus()
                if not menu.HasKeyboardFocus:
                    rows=[c for c,_ in self.auto.WalkControl(menu,maxDepth=5) if c.ControlTypeName=='RadioButtonControl']
                    if rows:rows[0].SetFocus()
                winctl.press(hwnd,'Escape');time.sleep(.15)
        def exact_folder(root,hwnd):
            if not folder:  # the folder button reads No folder; a second folder (Add another folder) needs a first one
                try:buttons=bar(root)[1];shown=[c.Name for c in buttons]
                except Exception:return False
                return self._claude_folder_ready(shown,CLAUDE_NO_FOLDER,buttons=buttons) and 'Add another folder' not in shown
            doc,buttons=bar(root)
            if any((c.Name or '').startswith('Folder: ') for c in buttons):
                # Claude 6.28899 (11-24): Environment: This computer + Folder: <full path>; the path on the button is
                # the proof, checked as ready() checks it (read again: no menu to open)
                return ready(root)
            if any(c.Name=='Environment: '+expected for c in buttons):
                # The selected recent environment shows its full path on the
                # new page; other recent environments are only name buttons.
                target=str(Path(folder).resolve()).casefold()
                rows=self._find(doc,'ListItemControl')
                return sum((c.Name or '').casefold()==(expected+target).casefold() and not c.IsOffscreen for c in rows)==1
            if folder_unique:return ready(root)
            doc,edit=self._claude_verified_prompt(root,'__new__');node=edit
            for _ in range(6):node=node.GetParentControl()
            buttons=[c for c,_ in self.auto.WalkControl(node,maxDepth=3) if c.ControlTypeName=='ButtonControl' and c.Name==expected and not c.IsOffscreen]
            if len(buttons)!=1:return False
            pattern=buttons[0].GetExpandCollapsePattern()
            if pattern is None:return False
            pattern.Expand();menu=doc.MenuControl(Name=expected,searchDepth=70)
            if not menu.Exists(.5,.1):return False
            try:
                selected=[c for c,_ in self.auto.WalkControl(menu,maxDepth=5) if c.ControlTypeName=='RadioButtonControl' and c.GetSelectionItemPattern().IsSelected]
                return len(selected)==1 and selected[0].HelpText and Path(selected[0].HelpText).resolve()==Path(folder).resolve()
            finally:close_menu(menu,hwnd)
        def names(root):
            try:return [c.Name for c in bar(root)[1]]
            except Exception:return []
        def ready(root):
            try:buttons=bar(root)[1]
            except Exception:return False
            return self._claude_folder_ready([],expected,folder,buttons=buttons)
        def pick_no_folder(root,hwnd):
            # The folder button sits right after Local; its menu starts with No folder (no path), then recent folders.
            doc,buttons=bar(root);shown=[c.Name for c in buttons]
            if self._claude_folder_ready(shown,CLAUDE_NO_FOLDER,buttons=buttons):return
            def fail(message):
                kept=[n for n in shown if isinstance(n,str) and n.startswith(('Environment: ','Folder: ','Model: ','Permissions: '))]
                log=getattr(self,'log',None)
                if callable(log):
                    log('Claude 新建无文件夹失败，当前按钮：'+(' | '.join(kept) if kept else '（无匹配）'))
                raise InputNotSubmitted(message)
            modern=[c for c in buttons if (c.Name or '').startswith('Environment: ')]
            if modern:
                if len(modern)!=1:fail('Claude 环境选择器不唯一，首条消息未发送')
                trigger=modern[0];menu=doc.MenuControl(Name=trigger.Name,searchDepth=85)
                if not menu.Exists(.1) or menu.IsOffscreen:
                    pattern=trigger.GetExpandCollapsePattern()
                    if pattern is not None:pattern.Expand()
                    else:trigger.GetInvokePattern().Invoke()
                if not menu.Exists(1,.1):fail('Claude 环境菜单没有打开，首条消息未发送')
                # Default must be under Local, never a similarly named cloud environment.
                groups=[c for c in self._find(menu,'GroupControl','Local') if not c.IsOffscreen]
                rows=[]
                for group in groups:
                    rows.extend(c for c in self._find(group,'MenuItemControl')+self._find(group,'RadioButtonControl') if c.Name=='Default' and not c.IsOffscreen and c.IsEnabled)
                if len(rows)!=1:
                    close_menu(menu,hwnd);fail('Claude 没有唯一的本机 Default 环境，首条消息未发送')
                selected=rows[0].GetSelectionItemPattern()
                if selected is not None:selected.Select()
                else:rows[0].GetInvokePattern().Invoke()
                time.sleep(.3);close_menu(menu,hwnd)
                return
            at=shown.index('Local')+1 if 'Local' in shown else len(shown)
            pattern=buttons[at].GetExpandCollapsePattern() if at<len(buttons) else None
            if pattern is None:fail('没找到 Claude 新建页的文件夹按钮，首条消息未发送')
            name=buttons[at].Name;pattern.Expand();menu=doc.MenuControl(Name=name,searchDepth=70)
            if not menu.Exists(1,.1):fail('Claude 的文件夹菜单没有打开，首条消息未发送')
            rows=[c for c,_ in self.auto.WalkControl(menu,maxDepth=6) if c.ControlTypeName=='RadioButtonControl' and c.Name==CLAUDE_NO_FOLDER and not c.HelpText]
            if len(rows)!=1:
                close_menu(menu,hwnd);fail('Claude 的文件夹菜单里没有 No folder，首条消息未发送')
            rows[0].GetSelectionItemPattern().Select();time.sleep(.3)  # picking closes the menu
            close_menu(menu,hwnd)
        hwnd,root=self._claude_root()
        self._claude_show(hwnd)  # minimised, the page and its buttons read stale (10-12)
        if not ready(root):
            if folder:
                # Use the desktop's existing project action where its name is unambiguous.
                paths={str(Path(v.get('origin') or v['cwd']).resolve()) for v in claude_sessions(1000000) if Path(v.get('origin') or v['cwd']).name==expected}
                buttons=self._find(root,'ButtonControl','New session in '+expected)
                if paths=={str(Path(folder).resolve())} and len(buttons)==1:buttons[0].GetInvokePattern().Invoke()
                else:os.startfile('claude://code/new?folder='+quote(folder,safe=''))
            elif not any(n=='Local' or n.startswith('Environment: ') for n in names(root)):
                # the sidebar's New (in the app, no second Claude.exe); the code/new link if it is not there
                buttons=self._find(root,'ButtonControl','New')  # 0.02 s; walking the window for it took 0.47 s (10-12)
                if len(buttons)==1:buttons[0].GetInvokePattern().Invoke()
                else:os.startfile('claude://code/new?r='+secrets.token_hex(3))
            hwnd=self._front(CLAUDE_PROCESS,8)
            if not hwnd:raise InputNotSubmitted('Claude 尚未打开，首条消息未发送')
            root=self._need_auto().ControlFromHandle(hwnd)
            until=time.monotonic()+12
            if not folder:
                while not any(n=='Local' or n.startswith('Environment: ') for n in names(root)) and time.monotonic()<until:time.sleep(.25)
                if any(n=='Local' or n.startswith('Environment: ') for n in names(root)):
                    with self.input_lock:pick_no_folder(root,hwnd)
            while not ready(root) and time.monotonic()<until:time.sleep(.25)
        if not ready(root):raise InputNotSubmitted('Claude 新建页尚未显示目标本机环境或文件夹，首条消息未发送；请检查桌面新建页后恢复草稿重试')
        if prepare:  # the model and effort picked on the phone (claude_control.apply_new); outside input_lock, which its menus take
            phase('claude_settings','设置模型与推理强度')
            prepare(hwnd)
        phase('claude_folder','核对 Claude 项目文件夹')
        with self.input_lock:
            require_send_desktop()
            if not exact_folder(root,hwnd):raise InputNotSubmitted('Claude 当前选定目录与手机不一致，首条消息未发送')
            phase('claude_fill','填写首条消息')
            doc,edit=self._fill_claude_prompt(item,root,text)
            phase('claude_images','准备图片附件')
            if self._claude_image_count(edit):raise InputNotSubmitted('Claude 新建输入框已有附件，请先处理电脑草稿')
            for index,image in enumerate(images,1):self._paste_claude_image(hwnd,root,item,edit,image['path'],index)
            phase('claude_verify','核对输入内容和发送按钮')
            doc,edit=self._claude_verified_prompt(root,'__new__')
            if not ready(root) or not self._same_input(self._value(edit),text) or self._claude_image_count(edit)!=len(images) or not exact_folder(root,hwnd):raise InputNotSubmitted('新对话内容发生变化，尚未发送')
            button=self._claude_send_button(doc,edit,'__new__')
            pattern=button.GetInvokePattern()
            if pattern is None:raise InputNotSubmitted('Claude 发送按钮暂不可操作')
            require_send_desktop();dispatched()
            phase('claude_invoke','提交给 Claude')
            if pattern.Invoke() is False:raise ChatError('Claude 首条消息提交结果未确认，不会自动重试')

    @staticmethod
    def new_check(started: int, text: str) -> dict:
        item = codex_new_thread_since(int(started), clean_text(text))
        return {"id": item["id"], "title": item["title"], "folder": item["folder"]} if item else {"id": None}

    def claude_options(self, conv_id: str, open_first: bool = False) -> dict:
        """Buttons and choices Claude shows around its message box (permission prompts, questions)."""
        item = find("claude", conv_id)
        titles = [item["title"], conversation_title(item)]
        if open_first:
            hwnd, root = self._claude_open(item, titles)
        else:
            hwnd, root = self._claude_root()
        shown = self._claude_title(root)
        if not self._same_title(shown, titles):
            return {"on_screen": False, "shown": shown, "options": [], "running": None}
        box = self._claude_ask(root)  # a question card of Claude's new window (10-26), or else the dock
        if box is None:
            return {"on_screen": True, "shown": shown, "options": [], "running": None}
        card = question_card(box)
        auto = self.auto
        options, counts, kinds = [], {}, []
        running = False
        if card:  # Stop stays in the dock, below the card
            dock = self._claude_dock(root)
            running = dock is not None and bool(self._find(dock, "ButtonControl", "Stop"))
        rows = list(auto.WalkControl(box, maxDepth=30))
        composer = set() if card else claude_prompt_block_indices(rows)
        for idx, (ctrl, depth) in enumerate(rows):
            ctype = ctrl.ControlTypeName
            del kinds[max(depth - 1, 0):]
            kinds.append(ctype)
            if ctype not in OPTION_TYPES or in_notice(kinds[:-1]):
                continue
            name = (ctrl.Name or "").strip()
            if ctype == "ButtonControl" and name == "Stop":
                running = True
            if idx in composer:
                continue
            if ctype == "EditControl":
                if name == "Prompt":
                    continue
            elif not name or name in CLAUDE_FIXED_BUTTONS or name.startswith(CLAUDE_FIXED_PREFIXES) or claude_session_control(name):
                continue
            try:
                if ctrl.IsOffscreen and not card:  # a card scrolled out of view still asks
                    continue
                r = ctrl.BoundingRectangle
                if r.width() <= 2 or r.height() <= 2:
                    continue
            except Exception:
                continue
            key = (ctype, name)
            nth = counts.get(key, 0)
            counts[key] = nth + 1
            entry = {"type": ctype[: -len("Control")], "name": name[:300], "nth": nth}
            if ctype in ("CheckBoxControl", "RadioButtonControl"):
                try:
                    entry["checked"] = bool(ctrl.GetTogglePattern().ToggleState) if ctype == "CheckBoxControl" \
                        else bool(ctrl.GetSelectionItemPattern().IsSelected)
                except Exception:
                    pass
            if ctype == "EditControl":
                entry["value"] = self._value(ctrl)[:500]
            options.append(entry)
            if len(options) >= 40:
                break
        return {"on_screen": True, "shown": shown, "options": options, "running": running}

    def claude_press(self, conv_id: str, option: dict, text: str = "", enter: bool = False) -> dict:
        target_name = str((option or {}).get("name", "")).strip() if isinstance(option, dict) else ""
        if claude_session_control(target_name):
            raise ChatError("这是 Claude 停止会话的按钮，不是提问，没有按")
        item = find("claude", conv_id)
        titles = [item["title"], conversation_title(item)]
        hwnd, root = self._claude_root()
        if not self._same_title(self._claude_title(root), titles):
            hwnd, root = self._claude_open(item, titles)
        box = self._claude_ask(root)  # where claude_options read the option
        if box is None:
            raise ChatError("Claude 的输入区没找到")
        ctype = str(option.get("type", "")) + "Control"
        name = str(option.get("name", ""))
        nth = int(option.get("nth", 0))
        seen = 0
        target = None
        for ctrl, _depth in self.auto.WalkControl(box, maxDepth=30):
            if ctrl.ControlTypeName == ctype and (ctrl.Name or "").strip() == name:
                if seen == nth:
                    target = ctrl
                    break
                seen += 1
        if target is None:
            raise ChatError(f"界面上已经没有「{name}」了，刷新一下选项")
        if ctype == "EditControl":
            with self.input_lock:
                winctl.focus(hwnd)
                target.SetFocus()
                time.sleep(0.1)
                self._paste(hwnd, text)
                if enter:
                    winctl.press(hwnd, "Enter")
            return {"ok": True, "text": "已填入" + ("并回车" if enter else "")}
        for how in ("Invoke", "Select", "Toggle"):
            try:
                if how == "Invoke":
                    target.GetInvokePattern().Invoke()
                elif how == "Select":
                    target.GetSelectionItemPattern().Select()
                else:
                    target.GetTogglePattern().Toggle()
                self.log(f"Claude「{item['title']}」：点了「{name}」")
                return {"ok": True, "text": f"点了「{name}」"}
            except Exception:
                continue
        r = target.BoundingRectangle
        with self.input_lock:
            winctl.click_screen(hwnd, (r.left + r.right) // 2, (r.top + r.bottom) // 2)
        self.log(f"Claude「{item['title']}」：点了「{name}」（鼠标）")
        return {"ok": True, "text": f"点了「{name}」"}


def conversation_title(item: dict) -> str:
    """The newest title written in a transcript when an assistant records renames there before the index."""
    from agents import registry
    try:
        agent = registry.get(item.get("app", ""))
    except Exception:
        return ""
    return agent.conversation_title(item)
