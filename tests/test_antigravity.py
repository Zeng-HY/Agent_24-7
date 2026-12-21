"""Antigravity: the summaries list, the transcript reader, sending, approving, stopping, new conversations,
pictures and the shared routes.

All data is invented in a temporary folder; a fake hub on 127.0.0.1 stands in for the app's local service and
the isolation fixture in conftest.py keeps the real Antigravity folder out of every test.
"""

from __future__ import annotations

import base64
import copy
import io
import json
import os
import sqlite3
import tempfile
import threading
import time
import unittest
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import chat_history
import chat_projects
import chats
import codex_control
import machines
import remote
import usage_limits
from composer_references import References
from new_conversations import NewConversations
from agents import antigravity, claude as claude_agent, codex as codex_agent, deepseek as deepseek_agent, registry
from agents.base import NotFound
if __package__:
    from . import antigravity_fixtures as fake
else:
    import antigravity_fixtures as fake

WORKSPACE = '["file:///c%3A/%E6%B5%8B%E8%AF%95/%E9%A1%B9%E7%9B%AE"]'
NEWEST = "2026-11-20 12:00:00.1234567+08:00"
OLDER = "2026-11-20 11:00:00.1234567+08:00"
OLDEST = "2026-11-20 10:00:00.1234567+08:00"


def epoch(text: str) -> int:
    return int(datetime.fromisoformat(text[:26] + text[-6:]).timestamp())


def millis(text: str) -> int:
    return int(datetime.fromisoformat(text[:26] + text[-6:]).timestamp() * 1000)


class FakeNotifier:
    """The parts of notify.Notifier an Antigravity poll touches, without a phone or a relay."""

    def __init__(self) -> None:
        self.clock = lambda: 1_800_000_000.0
        self.ended: dict = {}
        self.running: dict = {}
        self.waiting: dict = {}
        self.reported_running: set = set()
        self.told: list[dict] = []
        self.steps: list[str] = []
        self.ran: list[dict] = []

    def relay_on(self) -> bool:
        return False

    def _running(self, item, scan) -> None:
        self.running[(item["app"], item["id"])] = {"since": int(item.get("turn_started") or self.clock()),
                                                   "title": item.get("title", ""), "item": item}
        self.ran.append(scan)

    def _step(self, item, scan, on) -> None:
        self.steps.append(scan.get("action", ""))

    def _tell(self, found, item, end) -> None:
        self.told.append(end)


class FakeUploadHandler:
    """The bits of remote.Handler an upload touches, without a socket."""

    def __init__(self, codex, raw: bytes = b"", tid: str = "a", draft: bool = False, size: int | None = None):
        self.server = SimpleNamespace(codex=codex)
        self.raw = raw
        self.headers = {"Content-Length": str(len(raw) if size is None else size)}
        self.rfile = io.BytesIO(raw)
        self.sent: list[tuple[int, dict]] = []
        self.query = {"id": tid, "name": "图.png"}
        if draft:
            self.query["draft"] = "1"
        self.close_connection = False

    def _query(self) -> dict:
        return self.query

    def _json(self, obj, code: int = 200) -> None:
        self.sent.append((code, obj))


class Base(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        self.enterContext(patch.object(antigravity.app_paths, "DATA", Path(self.temp.name)))
        start = patch.object(machines, "HOME", self.home)
        start.start()
        self.addCleanup(start.stop)
        antigravity.reset()
        self.addCleanup(antigravity.reset)

    def build(self, rows=None, transcripts=None, full=None, columns=fake.COLUMNS):
        root = fake.write(self.home, rows, transcripts, full, columns)
        antigravity.reset()
        return root


class DetectTests(Base):
    def test_detect_only_looks_for_the_summaries_database(self):
        agent = registry.get("antigravity")
        self.assertFalse(agent.detect())
        fake.write(self.home, [])
        self.assertTrue(agent.detect())

    def test_the_manifest_sends_and_approves_from_the_phone(self):
        manifest = registry.get("antigravity").manifest()
        self.assertEqual((manifest["id"], manifest["order"], manifest["legacy"], manifest["min_protocol"]),
                         ("antigravity", 40, False, 2))
        self.assertEqual((manifest["name"]["zh"], manifest["name"]["en"]), ("Antigravity", "Antigravity"))
        self.assertEqual((manifest["color"], manifest["color_dark"], manifest["icon"]),
                         ("#4285F4", "#8AB4F8", {"kind": "builtin", "key": "antigravity"}))
        self.assertEqual(manifest["ui"], {"card_layout": "generic.v1", "waiting_text": "等待你处理"})
        self.assertEqual(manifest["sources"], {"catalog": "sqlite", "transcript": "jsonl",
                                               "control": "local-api", "live": "file-poll"})
        capabilities = manifest["capabilities"]
        self.assertTrue(capabilities["list"] and capabilities["read"] and capabilities["search"])
        self.assertEqual(capabilities["send_modes"], ["send"])
        self.assertTrue(capabilities["approve"] and capabilities["waiting"] and capabilities["answer"])
        self.assertTrue(capabilities["new_projectless"])
        self.assertTrue(capabilities["stop"] and capabilities["new"] and capabilities["attachments"])
        self.assertTrue(capabilities["slash_commands"])
        self.assertTrue(capabilities["usage"])
        self.assertEqual(capabilities["statuses"], ["running", "waiting", "idle", "unknown"])
        for name in ("open", "queue", "steer", "archive", "restore",
                     "delete", "skills"):
            self.assertFalse(capabilities[name], name)
        self.assertEqual(capabilities["settings"], ["model", "permission"])
        self.assertTrue(capabilities["new_attachments"])
        self.assertTrue(capabilities["new_permission_options"])
        self.assertFalse(capabilities["new_permission"])
        for app in ("codex", "claude", "deepseek"):
            caps = registry.get(app).manifest()["capabilities"]
            self.assertEqual(caps["new_permission"], app == "deepseek")
            self.assertFalse(caps["new_attachments"])
            self.assertTrue(registry.get(app).manifest()["legacy"])
            if app == "deepseek":
                self.assertFalse(caps["new_permission_options"])
                self.assertEqual(caps["settings"], ["model", "permission"])
        self.assertEqual(manifest["params"]["max_images"], 5)
        self.assertEqual(manifest["params"]["max_image_bytes"], 20 << 20)


class CatalogTests(Base):
    def setUp(self) -> None:
        super().setUp()
        self.build(
            rows=[
                fake.row("a", title="测试对话 A", preview="第一个", last_modified_time=NEWEST,
                         status="CASCADE_RUN_STATUS_RUNNING", workspace_uris=WORKSPACE),
                fake.row("b", title="", preview="另一个 Test 对话的预览内容", last_modified_time=OLDER,
                         workspace_uris=""),
                fake.row("c", title="子对话", preview="子对话的内容", last_modified_time=NEWEST,
                         nesting_depth=1, parent_conversation_id="a"),
                fake.row("d", title="输掉的", preview="battle 里输掉的", last_modified_time=OLDEST,
                         battle_id="battle-1", winning_conversation_id="e"),
                fake.row("e", title="赢的", preview="battle 里赢的", last_modified_time=OLDEST,
                         battle_id="battle-1", winning_conversation_id="e"),
            ],
            transcripts={
                "a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "你好"),
                      fake.record(2, "PLANNER_RESPONSE", "MODEL", None,
                                  tool_calls=[{"name": "edit_file", "args": {"Path": "C:\\测试\\a.py"}}]),
                      fake.record(3, "GENERIC", "MODEL", "工具输出：a.py 已修改")],
            },
        )

    def test_rows_newest_first_and_children_and_lost_battles_left_out(self):
        page = antigravity.AGENT().catalog()
        self.assertEqual([row["id"] for row in page["items"]], ["a", "b", "e"])
        self.assertEqual(page["total"], 3)
        self.assertEqual({row["app"] for row in page["items"]}, {"antigravity"})

    def test_paging_keeps_a_cursor_and_a_total(self):
        agent = antigravity.AGENT()
        first = agent.catalog(limit=2)
        self.assertEqual([row["id"] for row in first["items"]], ["a", "b"])
        self.assertTrue(first["has_more"])
        self.assertEqual(first["next_cursor"], "2")
        second = agent.catalog(limit=2, cursor=first["next_cursor"])
        self.assertEqual([row["id"] for row in second["items"]], ["e"])
        self.assertFalse(second["has_more"])

    def test_catalog_entries_is_not_capped_at_a_page(self):
        """The shared list and project tree ask for every recent row with a very large limit."""
        entries = antigravity.AGENT().catalog_entries(1000000)
        self.assertEqual([row["id"] for row in entries], ["a", "b", "e"])
        self.assertNotIn("_nesting_depth", entries[0])

    def test_search_reads_title_and_preview_without_case(self):
        agent = antigravity.AGENT()
        self.assertEqual([row["id"] for row in agent.catalog(query="test")["items"]], ["b"])
        self.assertEqual([row["id"] for row in agent.catalog(query="预览")["items"]], ["b"])
        self.assertEqual(agent.catalog(query="没有这个")["items"], [])

    def test_status_filter_and_three_values(self):
        agent = antigravity.AGENT()
        self.assertEqual([row["id"] for row in agent.catalog(status="running")["items"]], ["a"])
        self.assertEqual(agent.catalog(status="unknown")["items"], [])
        rows = [fake.row("r", status="CASCADE_RUN_STATUS_RUNNING"),
                fake.row("i", status="CASCADE_RUN_STATUS_IDLE"),
                fake.row("u", status="CASCADE_RUN_STATUS_SOMETHING_NEW")]
        self.build(rows)
        self.assertEqual({row["id"]: row["status"] for row in agent.catalog()["items"]},
                         {"r": "running", "i": "idle", "u": "unknown"})

    def test_a_seven_digit_time_with_a_timezone_and_a_title_fallback(self):
        agent = antigravity.AGENT()
        rows = {row["id"]: row for row in agent.catalog()["items"]}
        self.assertEqual(rows["a"]["updated"], millis(NEWEST))
        self.assertEqual(rows["a"]["turn_started"], epoch("2026-11-20 09:59:00.0000001+08:00"))
        self.assertEqual(rows["b"]["title"], "另一个 Test 对话的预览内容")
        self.build([fake.row("x", title="", preview="")])
        self.assertEqual(agent.catalog()["items"][0]["title"], "Antigravity 对话")

    def test_project_group_decodes_the_folder_and_has_an_other_bucket(self):
        agent = antigravity.AGENT()
        rows = {row["id"]: row for row in agent.catalog()["items"]}
        self.assertEqual(rows["a"]["cwd"], "c:\\测试\\项目")
        self.assertEqual(rows["a"]["folder"], "项目")
        self.assertEqual(agent.project_group(rows["a"]), ("f:" + "c:\\测试\\项目".casefold(), "项目", ""))
        self.assertEqual(agent.project_group(rows["b"]), (chat_projects.OTHER_KEY, chat_projects.OTHER_NAME, ""))

    def test_find_knows_a_child_but_a_child_is_never_listed(self):
        agent = antigravity.AGENT()
        self.assertEqual(agent.find("c")["title"], "子对话")
        with self.assertRaises(NotFound):
            agent.find("nope")


class ErrorTests(Base):
    def test_a_corrupt_database_returns_nothing_instead_of_raising(self):
        root = self.build([])
        (root / "conversation_summaries.db").write_bytes(b"this is not a database")
        antigravity.reset()
        self.assertEqual(antigravity.AGENT().catalog()["items"], [])

    def test_a_locked_database_returns_nothing_instead_of_raising(self):
        self.build([fake.row("a")])
        with patch.object(antigravity.sqlite3, "connect",
                          side_effect=sqlite3.OperationalError("database is locked")):
            self.assertEqual(antigravity.AGENT().catalog()["items"], [])

    def test_a_missing_column_and_a_bad_row_are_read_as_empty_values(self):
        root = self.build([fake.row("a", title="只有标题")], columns=("conversation_id", "title", "status"))
        self.assertEqual(antigravity.AGENT().catalog()["items"][0]["cwd"], "")
        antigravity.reset()
        self.build([fake.row("b", workspace_uris="not json", last_modified_time="bad time",
                             status="CASCADE_RUN_STATUS_IDLE")])
        item = antigravity.AGENT().catalog()["items"][0]
        self.assertEqual((item["cwd"], item["updated"], item["status"]), ("", 0, "idle"))


class ReadTests(Base):
    def setUp(self) -> None:
        super().setUp()
        self.build(
            rows=[fake.row("a", title="测试对话 A", workspace_uris=WORKSPACE),
                  fake.row("empty", title="没有记录文件")],
            transcripts={"a": fake.real_transcript()},
            full={"a": [fake.record(13, "USER_INPUT", "USER_EXPLICIT", "完整的截断内容"),
                        fake.record(14, "PLANNER_RESPONSE", "MODEL", None, tool_calls=[
                            {"name": "finish", "args": {"result": fake.STRUCTURED_FULL}},
                        ]),
                        fake.record(16, "PLANNER_RESPONSE", "MODEL", None, tool_calls=[
                            {"name": "finish", "args": {"result": fake.PLAIN_FULL}},
                        ])]},
        )
        # One line the reader cannot parse: it is skipped, and the rest still reads.
        with (fake.data_root(self.home) / "brain" / "a" / ".system_generated" / "logs"
              / "transcript.jsonl").open("ab") as file:
            file.write(b"{not json at all\n")

    def page(self, **changes):
        return antigravity.AGENT().read("a", **changes)

    def test_each_step_type_is_shown_the_way_the_table_says(self):
        page = self.page(limit=100)
        shown = [(message["role"], message["text"]) for message in page["messages"]]
        self.assertIn(("user", "帮我看看这个文件"), shown)
        self.assertIn(("assistant", "看过了，没有问题。"), shown)
        self.assertIn(("assistant", "补充一句"), shown)
        self.assertIn(("event", "出错：被限流了"), shown)
        self.assertIn(("user", "[图片]"), shown)
        self.assertIn(("user", "完整的截断内容"), shown)
        # A structured result is one step, never JSON; a plain result is the answer and gets completed.
        self.assertIn(("tool", "finish：交回了结构化结果"), shown)
        self.assertIn(("assistant", fake.PLAIN_FULL), shown)
        self.assertNotIn(("assistant", fake.PLAIN_CUT), shown)
        self.assertNotIn("内部提示", [text for _role, text in shown])
        self.assertNotIn("检查点", [text for _role, text in shown])
        self.assertTrue(any(role == "tool" and text.startswith("read_file：C:\\测试\\a.txt")
                            for role, text in shown))
        self.assertTrue(any(role == "tool" and text == "run_command：跑登录页的测试"
                            for role, text in shown))
        self.assertTrue(any(role == "tool" and text.startswith("edit_file：C:\\测试\\b.py")
                            for role, text in shown))
        self.assertTrue(any(role == "tool" and text.startswith("edit_file：C:\\测试\\c.py")
                            for role, text in shown))
        self.assertEqual([message["role"] for message in page["messages"]].count("tool"), 5)

    def test_a_structured_finish_result_never_shows_its_json(self):
        page = self.page(limit=100)
        texts = [message["text"] for message in page["messages"]]
        self.assertFalse(any("{" in text for text in texts))
        self.assertNotIn("batch", " ".join(texts))
        self.assertNotIn(fake.STRUCTURED_CUT, texts)
        step = next(message for message in page["messages"] if message["text"] == "finish：交回了结构化结果")
        self.assertEqual(step["role"], "tool")

    def test_a_structured_finish_result_does_not_read_the_full_file(self):
        seen = []
        real = antigravity._full_records

        def spy(path, steps):
            seen.append(set(steps))
            return real(path, steps)

        with patch.object(antigravity, "_full_records", spy):
            self.page(limit=100)
        self.assertTrue(seen)
        self.assertNotIn(14, seen[0])  # the structured finish step
        self.assertIn(13, seen[0])     # the cut user message
        self.assertIn(16, seen[0])     # the cut plain finish result

    def test_history_keeps_the_questions_and_choices_after_the_live_card_is_gone(self):
        groups = [{"question": "选择主题", "options": ["浅色", "深色"], "is_multi_select": False},
                  {"question": "输出格式", "options": ["文档", "PDF"], "is_multi_select": True}]
        call = {"name": "ask_question", "args": {"questions": json.dumps(groups)}}
        self.build([fake.row("a")], {"a": [
            fake.record(1, "PLANNER_RESPONSE", "MODEL", "请确认", tool_calls=[call]),
            fake.record(2, "GENERIC", "MODEL", "private tool output"),
        ]})
        intro, question = self.page()["messages"]
        self.assertEqual(intro["text"], "请确认")
        self.assertEqual((question["role"], question["kind"]), ("assistant", "question"))
        for words in ("选择主题", "浅色", "深色", "输出格式", "文档", "PDF", "多选"):
            self.assertIn(words, question["text"])
        self.assertNotIn("ask_question", question["text"])
        self.assertNotIn("answer_revision", question)
        self.assertNotIn("private tool output", question["text"])
        with patch.object(antigravity, "waiting_steps") as poll:
            self.assertEqual(antigravity.AGENT().state("a")["questions"], [])
            poll.assert_not_called()

    def test_truncated_questions_recover_from_the_matching_full_call_only(self):
        short = {"name": "ask_question", "args": {"questions": "incomplete JSON"}}
        long = {"name": "ask_question", "args": json.dumps({"questions": [
            {"question": "目的地", "options": [{"id": "opaque", "text": "桌面"}]},
            {"question": "还有哪些要求？"}]})}
        self.build([fake.row("a")], {"a": [
            fake.record(4, "PLANNER_RESPONSE", "MODEL", tool_calls=[short], truncated_fields=["tool_calls"]),
            fake.record(5, "PLANNER_RESPONSE", "MODEL", tool_calls=[short], truncated_fields=["tool_calls"]),
        ]}, {"a": [
            fake.record(4, "PLANNER_RESPONSE", "MODEL", tool_calls=[long]),
            fake.record(5, "PLANNER_RESPONSE", "MODEL", tool_calls=[{"name":"read_file","args":"private"}]),
        ]})
        good, bad = self.page()["messages"]
        self.assertIn("桌面", good["text"])
        self.assertIn("还有哪些要求？", good["text"])
        self.assertNotIn("opaque", good["text"])
        self.assertNotIn("private", bad["text"])
        self.assertNotIn("incomplete", bad["text"])
        self.assertNotIn("ask_question", bad["text"])
        self.assertFalse(any(k.startswith("_") for row in (good, bad) for k in row))

    def test_a_tool_output_is_never_shown_as_an_answer(self):
        page = self.page(limit=100)
        texts = [message["text"] for message in page["messages"]]
        self.assertNotIn(fake.TOOL_OUTPUT, texts)
        self.assertFalse(any(text.startswith("工具输出") for text in texts))
        self.assertNotIn(fake.TOOL_OUTPUT, " ".join(texts))

    def test_a_picture_is_marked_and_no_file_is_offered(self):
        page = self.page(limit=100)
        picture = next(message for message in page["messages"] if message["text"] == "[图片]")
        self.assertNotIn("images", picture)
        self.assertNotIn("file", picture)

    def test_paging_by_limit_before_and_around(self):
        agent = antigravity.AGENT()
        last = agent.read("a", limit=3)
        self.assertEqual(len(last["messages"]), 3)
        self.assertTrue(last["has_more"])
        earlier = agent.read("a", limit=3, before=last["next_cursor"])
        self.assertTrue(earlier["has_newer"])
        self.assertTrue(earlier["messages"])
        self.assertFalse(last["has_newer"])
        around = agent.read("a", limit=4, around=last["messages"][1]["id"])
        self.assertTrue(around["messages"])
        missing = agent.read("a", limit=3, before="not-a-message")
        self.assertTrue(missing["reset"])

    def test_a_conversation_without_a_record_file_says_so(self):
        page = antigravity.AGENT().read("empty")
        self.assertEqual(page["messages"], [])
        self.assertIn("没找到", page["note"])

    def test_the_page_reports_the_running_step_and_times(self):
        page = self.page(limit=100)
        self.assertEqual(page["status"], "idle")
        self.assertEqual(page["total"], len(page["messages"]))
        self.assertGreater(page["size"], 0)


class SummaryStateTests(Base):
    def test_a_running_conversation_reports_its_island_step(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_RUNNING", last_modified_time=NEWEST)],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", None,
                                                  tool_calls=[{"name": "run_command", "args": {"CommandLine": "pytest"}}]),
                                      fake.record(2, "GENERIC", "MODEL", "工具输出：测试通过")]})
        agent = antigravity.AGENT()
        item = agent.find("a")
        self.assertEqual(agent.summary(item)["status"], "running")
        self.assertEqual(agent.summary(item)["step"], "run")
        self.assertEqual(agent.state("a")["step"], "run")
        self.assertTrue(agent.state("a")["running"])

    def test_an_idle_conversation_has_no_step(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_IDLE")])
        agent = antigravity.AGENT()
        self.assertEqual(agent.summary(agent.find("a"))["step"], "")
        self.assertFalse(agent.state("a")["running"])


class NotifyTests(Base):
    def test_an_idle_conversation_at_startup_is_not_announced(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_IDLE")])
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        recent, _full = agent.notify_conversations(10)
        agent.notify_poll(notifier, None, recent[0])
        self.assertEqual(notifier.told, [])

    def test_a_child_and_a_lost_battle_are_not_watched(self):
        self.build(rows=[fake.row("a"), fake.row("c", nesting_depth=1, parent_conversation_id="a"),
                         fake.row("d", battle_id="b", winning_conversation_id="e")])
        recent, full = antigravity.AGENT().notify_conversations(10)
        self.assertEqual([item["id"] for item in recent], ["a"])
        self.assertEqual([item["id"] for item in full], ["a"])

    def test_a_running_turn_then_idle_announces_done_once(self):
        root = self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_RUNNING", last_modified_time=NEWEST)])
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        item = agent.notify_conversations(10)[0][0]
        agent.notify_poll(notifier, None, item)
        self.assertEqual(notifier.ran[0]["action"], "")
        self.assertIn(("antigravity", "a"), notifier.running)
        fake.write(self.home, [fake.row("a", status="CASCADE_RUN_STATUS_IDLE", last_modified_time=OLDER)])
        antigravity.reset()
        item = agent.notify_conversations(10)[0][0]
        agent.notify_poll(notifier, None, item)
        self.assertEqual([end["state"] for end in notifier.told], ["done"])
        self.assertEqual(notifier.told[0]["started"], epoch("2026-11-20 09:59:00.0000001+08:00"))
        agent.notify_poll(notifier, None, item)
        self.assertEqual(len(notifier.told), 1)

    def test_a_turn_whose_last_step_is_an_error_says_failed(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", "开始"),
                                      fake.record(2, "ERROR_MESSAGE", "SYSTEM", None, error="出错")]})
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        fake.write(self.home, [fake.row("a", status="CASCADE_RUN_STATUS_IDLE")],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", "开始"),
                                      fake.record(2, "ERROR_MESSAGE", "SYSTEM", None, error="出错")]})
        antigravity.reset()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        self.assertEqual([end["state"] for end in notifier.told], ["failed"])

    def test_a_running_turn_reports_the_last_tool_as_the_island_step(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", None,
                                                  tool_calls=[{"name": "read_file", "args": {"Path": "a"}}]),
                                      fake.record(2, "PLANNER_RESPONSE", "MODEL", None,
                                                  tool_calls=[{"name": "edit_file", "args": {"Path": "b"}}])]})
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        self.assertEqual(notifier.steps, ["edit"])
        self.assertEqual(notifier.ran[0]["action"], "edit")


class PlaceholderTimeTests(Base):
    """11-27 10:39: one row's last input time was a placeholder (0001-01-01). It read as a huge negative number, and
    Windows' datetime.fromtimestamp refused it with OSError [Errno 22] in the notify thread (caught and logged as a
    read error). A time before 1971 is no time at all."""

    def test_a_placeholder_time_is_no_time(self):
        for value in ("0001-01-01 00:00:00.0000000", "0001-01-01 00:00:00.0000000+08:00",
                      "1969-12-31 23:59:59+00:00", "1970-01-01 00:00:00+00:00", "", None, "不是时间"):
            self.assertEqual(antigravity._seconds(value), 0, value)
            self.assertEqual(antigravity._millis(value), 0, value)

    def test_a_real_time_is_still_read(self):
        text = "2026-11-20 09:59:00.0000001+08:00"
        self.assertEqual(antigravity._seconds(text), epoch(text))
        self.assertEqual(antigravity._millis(text), millis(text))

    def test_the_notice_thread_meets_it_without_an_error(self):
        self.build(rows=[fake.row("a", status="CASCADE_RUN_STATUS_RUNNING",
                                  last_user_input_time="0001-01-01 00:00:00.0000000+08:00")],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", "开始")]})
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        item = agent.notify_conversations(10)[0][0]
        self.assertEqual(item["turn_started"], 0)
        agent.notify_poll(notifier, None, item)  # this is the call that raised: datetime.fromtimestamp(-62135596800)
        self.assertEqual(notifier.ran[0]["started"], "")  # no time: the island says "not from the record"
        fake.write(self.home, [fake.row("a", status="CASCADE_RUN_STATUS_IDLE",
                                        last_user_input_time="0001-01-01 00:00:00.0000000+08:00")],
                   transcripts={"a": [fake.record(1, "PLANNER_RESPONSE", "MODEL", "开始")]})
        antigravity.reset()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        self.assertEqual([end["state"] for end in notifier.told], ["done"])
        self.assertGreater(notifier.told[0]["started"], 0)  # 遥应 noticed it itself, as before


class RouteTests(Base):
    def setUp(self) -> None:
        super().setUp()
        self.enterContext(patch.object(deepseek_agent.DeepSeekAgent, "ungrouped", return_value=[]))
        self.build(rows=[fake.row("a", title="测试对话 A", status="CASCADE_RUN_STATUS_IDLE")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "你好"),
                                      fake.record(2, "PLANNER_RESPONSE", "MODEL", "你也好")]})

    def handler(self, path: str, apps: list[str], protocol: int | None = None):
        handler = object.__new__(remote.Handler)
        sent = []
        handler.path = path
        handler.headers = {"X-Teleply-Protocol": str(protocol)} if protocol else {}
        handler.close_connection = False
        handler._responded = False
        handler.server = SimpleNamespace(
            machine={"name": "测试电脑", "apps": list(apps), "voice": False},
            cfg={"token": "secret"},
            log=SimpleNamespace(write=lambda _text: None),
            tasks=SimpleNamespace(apply_status=lambda items: items),
            history=chat_history.History(),
            usage=usage_limits.Usage(apps=lambda: list(apps), desktop=None, log=lambda _text: None,
                                     data_dir=Path(self.temp.name)),
        )
        handler._send = lambda code, body, ctype, extra=None: sent.append((code, body))
        return handler, sent

    def test_protocol_two_lists_reads_and_refuses_send(self):
        apps = ["codex", "claude", "deepseek", "antigravity"]
        with patch.object(codex_agent.CodexAgent, "catalog_entries", return_value=[]), \
             patch.object(claude_agent.ClaudeAgent, "catalog_entries", return_value=[]), \
             patch.object(deepseek_agent.DeepSeekAgent, "catalog_entries", return_value=[]):
            handler, sent = self.handler("/api/agents?t=secret", apps, protocol=2)
            handler.do_GET()
            self.assertEqual(sent[0][0], 200)
            self.assertIn("antigravity", [agent["id"] for agent in json.loads(sent[0][1])["agents"]])

            handler, sent = self.handler("/api/chats?app=all&t=secret", apps, protocol=2)
            handler.do_GET()
            body = json.loads(sent[0][1])
            self.assertEqual([row["app"] for row in body["items"]], ["antigravity"])

            handler, sent = self.handler("/api/chat?app=antigravity&id=a&t=secret", apps, protocol=2)
            handler.do_GET()
            body = json.loads(sent[0][1])
            self.assertEqual([message["text"] for message in body["messages"]], ["你好", "你也好"])

            # The list's search looks in the preview too (the shared route asks each assistant whether it should).
            handler, sent = self.handler("/api/chats?app=all&query=%E6%B5%8B%E8%AF%95%E5%86%85%E5%AE%B9&t=secret",
                                         apps, protocol=2)
            handler.do_GET()
            self.assertEqual([row["app"] for row in json.loads(sent[0][1])["items"]], ["antigravity"])

        handler, sent = self.handler("/api/agents/antigravity/send?t=secret", apps, protocol=2)
        handler.rfile = io.BytesIO(json.dumps({"id": "a", "text": "hi"}).encode())
        handler.headers["Content-Length"] = str(len(handler.rfile.getvalue()))
        handler.do_POST()
        self.assertEqual(sent[0][0], 409)
        self.assertIn("没开", json.loads(sent[0][1])["error"])

        handler, sent = self.handler("/api/agents/antigravity/answer?t=secret", apps, protocol=2)
        handler.rfile = io.BytesIO(json.dumps({"id": "a", "question_id": "traj:1",
                                               "answers": {"decision": ["允许一次"]}}).encode())
        handler.headers["Content-Length"] = str(len(handler.rfile.getvalue()))
        handler.do_POST()
        self.assertEqual(sent[0][0], 409)
        self.assertIn("没开", json.loads(sent[0][1])["error"])

    def test_protocol_two_sends_and_answers_through_the_unified_routes(self):
        apps = ["codex", "claude", "deepseek", "antigravity"]
        with fake.FakeHub(self.home, steps=[fake.waiting_step()]) as hub:
            antigravity.reset()
            handler, sent = self.handler("/api/agents/antigravity/send?t=secret", apps, protocol=2)
            handler.rfile = io.BytesIO(json.dumps({"id": "a", "text": "从手机发的"}).encode())
            handler.headers["Content-Length"] = str(len(handler.rfile.getvalue()))
            handler.do_POST()
            self.assertEqual(sent[0][0], 200)
            self.assertEqual(json.loads(sent[0][1])["text"], "已交给 Antigravity")
            self.assertIsInstance(json.loads(sent[0][1])["server_ms"], int)
            self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"],
                             {"cascadeId": "a", "items": [{"text": "从手机发的"}]})

            handler, sent = self.handler("/api/agents/antigravity/answer?t=secret", apps, protocol=2)
            handler.rfile = io.BytesIO(json.dumps(
                {"id": "a", "question_id": "traj-1:3", "answers": {"decision": ["拒绝"]}}).encode())
            handler.headers["Content-Length"] = str(len(handler.rfile.getvalue()))
            handler.do_POST()
            self.assertEqual(sent[0][0], 200)
            self.assertEqual(json.loads(sent[0][1]), {"ok": True, "accepted": True, "text": "已拒绝"})

    def test_protocol_one_never_sees_the_new_assistant(self):
        apps = ["codex", "claude", "deepseek", "antigravity"]
        with patch.object(codex_agent.CodexAgent, "catalog_entries", return_value=[]), \
             patch.object(claude_agent.ClaudeAgent, "catalog_entries", return_value=[]), \
             patch.object(deepseek_agent.DeepSeekAgent, "catalog_entries", return_value=[]):
            handler, sent = self.handler("/api/chats?app=all&t=secret", apps)
            handler.do_GET()
            self.assertEqual(json.loads(sent[0][1])["items"], [])
        handler, sent = self.handler("/api/agents/antigravity/state?id=a&t=secret", apps)
        handler.do_GET()
        self.assertEqual(sent[0][0], 404)

    def test_usage_reaches_the_phone_as_the_other_assistants_do(self):
        apps = ["antigravity"]
        quota = fake.quota_reply(fake.quota_group("Gemini Models", fake.quota("5h", 0.5)))
        with fake.FakeHub(self.home, quota=quota) as hub:
            antigravity.reset()
            # Protocol 2: every assistant the computer has, Antigravity among them.
            handler, sent = self.handler("/api/usage?t=secret", apps, protocol=2)
            handler.do_GET()
            body = json.loads(sent[0][1])
            self.assertEqual([w["used_percent"] for w in body["agents"]["antigravity"]["windows"]], [50])

            # Protocol 1: the same answer as before, only Codex, Claude and the time.
            handler, sent = self.handler("/api/usage?t=secret", apps)
            handler.do_GET()
            self.assertEqual(sorted(json.loads(sent[0][1])), ["claude", "codex", "now"])

            # The unified address reads it too; an old phone does not reach it.
            handler, sent = self.handler("/api/agents/antigravity/usage?t=secret", apps, protocol=2)
            handler.do_GET()
            self.assertEqual(sent[0][0], 200)
            self.assertEqual([w["name"] for w in json.loads(sent[0][1])["windows"]],
                             ["Gemini 模型 · 5 小时"])
            handler, sent = self.handler("/api/agents/antigravity/usage?t=secret", apps)
            handler.do_GET()
            self.assertEqual(sent[0][0], 404)
            self.assertEqual(len(hub.calls("RetrieveUserQuotaSummary")), 1)


class ControlBase(Base):
    """Fake data, a fake local service and a fake agentapi: never the real Antigravity."""

    def hub(self, steps=None, token=fake.TOKEN, clear=True, quota=None):
        found = fake.FakeHub(self.home, token=token, steps=steps, quota=quota)
        found.__enter__()
        self.addCleanup(found.__exit__, None, None, None)
        if clear:
            antigravity.reset()
        return found

    def agentapi(self, **changes):
        runner = fake.FakeAgentapi(**changes)
        patcher = patch.object(antigravity, "_run_language_server", runner)
        patcher.start()
        self.addCleanup(patcher.stop)
        return runner

    def transcript_path(self, conv_id: str = "a") -> Path:
        return (fake.data_root(self.home) / "brain" / conv_id / ".system_generated" / "logs"
                / "transcript.jsonl")

    def append_user_input(self, text: str, conv_id: str = "a", step: int = 9) -> None:
        with self.transcript_path(conv_id).open("a", encoding="utf-8") as file:
            file.write(json.dumps(fake.record(step, "USER_INPUT", "USER_EXPLICIT", text),
                                  ensure_ascii=False) + "\n")


class CapabilitiesTests(ControlBase):
    def test_no_running_antigravity_says_so_for_sending_approving_and_stopping(self):
        self.build([fake.row("a")])
        now = antigravity.AGENT().capabilities_now(None, "a")
        self.assertEqual(now["capabilities"], {"send_modes": [], "approve": False, "answer": False, "stop": False})
        self.assertEqual(now["notes"], {"send": antigravity.NOT_OPEN, "approve": antigravity.NOT_OPEN,
                                        "answer": antigravity.NOT_OPEN, "stop": antigravity.NOT_OPEN})

    def test_open_but_idle_can_send_and_approve_but_not_stop(self):
        self.build([fake.row("a")])
        self.hub()
        now = antigravity.AGENT().capabilities_now(None, "a")
        self.assertEqual(now, {"capabilities": {"stop": False}, "notes": {"stop": antigravity.NOT_RUNNING}})

    def test_open_and_running_can_send_and_stop(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        self.hub()
        self.assertIsNone(antigravity.AGENT().capabilities_now(None, "a"))

    def test_a_waiting_conversation_can_still_send_and_stop(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        self.hub([fake.waiting_step()])
        self.assertIsNone(antigravity.AGENT().capabilities_now(None, "a"))

    def test_the_check_is_kept_two_seconds(self):
        self.build([fake.row("a")])
        clock = {"t": 1000.0}
        with patch.object(antigravity, "_now", lambda: clock["t"]):
            first = antigravity.AGENT().capabilities_now(None, "a")
            self.assertEqual(first["capabilities"]["stop"], False)
            self.hub(clear=False)  # the app appears, but the answer is kept for two seconds
            self.assertEqual(antigravity.AGENT().capabilities_now(None, "a")["capabilities"]["stop"], False)
            clock["t"] += 2.1
            self.assertEqual(antigravity.AGENT().capabilities_now(None, "a")["notes"]["stop"],
                             antigravity.NOT_RUNNING)


class UsageTests(ControlBase):
    """Antigravity's own quota summary: the windows the phone shows, the cache, and the reasons a read may give."""

    def usage(self, live: bool = False) -> dict:
        return antigravity.AGENT().usage(live=live)

    def test_the_groups_and_their_windows_in_the_apps_order(self):
        self.hub(quota=fake.quota_reply(
            fake.quota_group("Gemini Models",
                             fake.quota("weekly", 0.8),
                             fake.quota("5h", 0.25, reset="2026-11-25T14:00:00Z", bucket_id="five")),
            fake.quota_group("Claude and GPT models", fake.quota("5h", 1.0, reset=None)),
            fake.quota_group("Other Models", fake.quota("weekly", 0.5)),
        ))
        got = self.usage()
        self.assertEqual((got["available"], got["source"]), (True, "live"))
        self.assertEqual([w["name"] for w in got["windows"]],
                         ["Gemini 模型 · 5 小时", "Gemini 模型 · 每周",
                          "Claude 和 GPT 模型 · 5 小时", "Other Models · 每周"])
        self.assertEqual([w["kind"] for w in got["windows"]], ["5h", "weekly", "5h", "weekly"])
        self.assertEqual([w["minutes"] for w in got["windows"]], [300, 10080, 300, 10080])
        self.assertEqual([w["used_percent"] for w in got["windows"]], [75, 20, 0, 50])
        self.assertEqual(got["windows"][1]["resets_at"], int(datetime.fromisoformat(
            "2026-11-30T20:03:35+00:00").timestamp()))
        self.assertIsNone(got["windows"][2]["resets_at"])  # a full bucket may have no resetTime
        self.assertEqual(set(got["windows"][0]), {"kind", "minutes", "used_percent", "resets_at", "name"})
        self.assertIsInstance(got["as_of"], int)
        self.assertNotIn(fake.TOKEN, json.dumps(got, ensure_ascii=False))

    def test_an_unknown_window_is_other_and_a_fraction_out_of_range_stays_between_0_and_100(self):
        self.hub(quota=fake.quota_reply(fake.quota_group(
            "Unknown Group",
            fake.quota("days", 0.5),
            fake.quota("weekly", 1.5),
            fake.quota("5h", -0.2),
        )))
        got = self.usage()
        self.assertEqual([w["name"] for w in got["windows"]],
                         ["Unknown Group · 5 小时", "Unknown Group · 每周", "Unknown Group · 用量"])
        self.assertEqual([w["kind"] for w in got["windows"]], ["5h", "weekly", "other"])
        self.assertEqual([w["used_percent"] for w in got["windows"]], [100, 0, 50])

    def test_a_bucket_without_a_fraction_is_skipped(self):
        self.hub(quota=fake.quota_reply(fake.quota_group(
            "Gemini Models", fake.quota("weekly", 0.5),
            {"window": "5h", "displayName": "Five Hour Limit Remaining"})))
        got = self.usage()
        self.assertEqual([w["kind"] for w in got["windows"]], ["weekly"])

    def test_no_antigravity_is_a_reason_not_an_error(self):
        self.assertEqual(self.usage(), {"available": False, "reason": "Antigravity 没有打开，读不到用量"})

    def test_an_http_error_says_what_went_wrong(self):
        hub = self.hub()
        hub.fail = "RetrieveUserQuotaSummary"
        got = self.usage()
        self.assertFalse(got["available"])
        self.assertEqual(got["reason"], "读 Antigravity 用量没成功：Antigravity 没接受这次请求（HTTP 500）")
        self.assertNotIn(fake.TOKEN, got["reason"])

    def test_a_reply_of_another_shape_is_a_reason_not_an_error(self):
        self.hub(quota={})
        got = self.usage()
        self.assertEqual(got, {"available": False,
                               "reason": "读 Antigravity 用量没成功：读不懂它回的用量"})

    def test_the_answer_is_kept_thirty_seconds_for_live_reads_too(self):
        hub = self.hub(quota=fake.quota_reply(fake.quota_group("Gemini Models", fake.quota("5h", 0.5))))
        clock = {"t": 1000.0}
        with patch.object(antigravity, "_now", lambda: clock["t"]):
            self.usage()
            self.usage(live=True)
            self.assertEqual(len(hub.calls("RetrieveUserQuotaSummary")), 1)
            clock["t"] += usage_limits.CACHE_SECONDS + 1
            self.usage()
        self.assertEqual(len(hub.calls("RetrieveUserQuotaSummary")), 2)

    def test_the_same_failure_is_logged_once(self):
        logs: list[str] = []
        antigravity.AGENT().on_server_start({}, [], logs.append)
        hub = self.hub()
        hub.fail = "RetrieveUserQuotaSummary"
        clock = {"t": 1000.0}
        with patch.object(antigravity, "_now", lambda: clock["t"]):
            self.usage()
            clock["t"] += usage_limits.CACHE_SECONDS + 1
            self.usage()
        self.assertEqual(len(logs), 1)
        self.assertIn("读不到用量", logs[0])
        self.assertNotIn(fake.TOKEN, logs[0])


class SendTests(ControlBase):
    def setUp(self) -> None:
        super().setUp()
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_IDLE")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "旧消息")]})

    def slash_service(self, unavailable=False):
        hub = self.hub()
        send_rpc = antigravity._rpc
        rows = [{"info": {"name": name, "type": kind, "icon": "sample"}, "title": title}
                for name, kind, title in [("plan", "SLASH_COMMAND_TYPE_SYSTEM", "Plan"),
                                          ("compact", "SLASH_COMMAND_TYPE_SYSTEM", "Compact"),
                                          ("write-clear-chinese", "SKILL", "写清楚")]]

        def rpc(method, body, timeout):
            if method == "GetSlashCommands":
                self.assertEqual(body, {"cascadeId": "a"})
                self.assertEqual(timeout, 20)
                if unavailable:
                    raise OSError("unavailable")
                return {"commands": rows}
            return send_rpc(method, body, timeout)

        calls = self.enterContext(patch.object(antigravity, "_rpc", side_effect=rpc))
        return hub, rows[0]["info"], calls

    def test_slash_catalog_and_cache(self):
        _, _, calls = self.slash_service()
        agent = antigravity.AGENT()
        items = agent.commands("a")
        self.assertEqual(agent.commands("a"), items)
        calls.assert_called_once_with("GetSlashCommands", {"cascadeId": "a"}, timeout=20)
        self.assertEqual([row["name"] for row in items], ["plan", "compact", "write-clear-chinese"])
        self.assertEqual((items[0]["title"], items[0]["input"], items[0]["scope"]), ("计划模式", "要做的事", "内置命令"))
        self.assertEqual(items[1]["input"], "")
        self.assertEqual((items[2]["scope"], items[2]["title"]), ("技能", "写清楚"))

    def test_native_slash_send_and_receipt(self):
        hub, info, _ = self.slash_service()
        agent = antigravity.AGENT()
        agent.send({"id": "a", "request_id": "slash-1", "text": "/plan 列出三个步骤"})
        self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"]["items"],
                         [{"item": {"slashCommand": {"info": info}}}, {"text": "列出三个步骤"}])
        expected = "/plan列出三个步骤"
        db = antigravity._delivery_db()
        self.addCleanup(db.close)
        self.assertEqual(db.execute("SELECT text FROM requests WHERE rid='slash-1'").fetchone()[0], expected)
        self.assertEqual(antigravity._SENT["a"]["text"], expected)
        self.append_user_input(expected)
        self.assertTrue(agent.check("a")["delivered"])

    def test_slash_without_words_and_plain_text(self):
        hub, info, _ = self.slash_service()
        agent = antigravity.AGENT()
        media = [{"mimeType": "image/png", "data": "AAAA"}]
        agent.send({"id": "a", "text": "/plan"}, media=media)
        body = hub.calls("SendUserCascadeMessage")[-1]["body"]
        self.assertEqual(body["items"], [{"item": {"slashCommand": {"info": info}}}])
        self.assertEqual(body["media"], media)
        for words in ("/nothing 你好", "你好 /plan", "/Plan 你好"):
            agent.send({"id": "a", "text": words})
            self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"]["items"], [{"text": words}])

    def test_unavailable_slash_catalog_preserves_reserved_commands(self):
        hub, _, calls = self.slash_service(unavailable=True)
        agent = antigravity.AGENT()
        self.assertEqual(agent.commands("a"), [])
        with self.assertRaises(antigravity.ControlError):
            agent.send({"id": "a", "text": "/plan 你好"})
        self.assertFalse(hub.calls("SendUserCascadeMessage"))
        self.assertEqual(sum(call.args[0] == "GetSlashCommands" for call in calls.call_args_list), 2)

    def test_delivery_ids_join_paged_history_without_collapsing_repeat_sends(self):
        agent = antigravity.AGENT()
        self.hub()
        with patch.object(antigravity.time, "time", return_value=epoch(OLDER)):
            for rid in ("request-one", "request-two"):
                agent.send({"id": "a", "text": "相同内容", "request_id": rid})
        self.build([fake.row("a")], transcripts={"a": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", "相同内容", created_at=OLDEST),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "已处理", created_at=OLDER),
            fake.record(3, "USER_INPUT", "USER_EXPLICIT", "相同内容", created_at=OLDER),
            fake.record(4, "USER_INPUT", "USER_EXPLICIT", "相同内容", created_at=OLDER),
        ]})
        all_msgs = agent.read("a")["messages"]
        self.assertEqual([m.get("client_request_id") for m in all_msgs if m["role"] == "user"],
                         [None, "request-one", "request-two"])
        self.assertEqual(agent.read("a", limit=1)["messages"][0]["client_request_id"], "request-two")
        _, transcript = agent.transcript("a")
        self.assertEqual(transcript.messages[-2]["client_request_id"], "request-one")
        resolved = chat_history.History().resolve_requests("antigravity", "a", ["request-one", "request-two"])
        self.assertEqual([m["message_id"] for m in resolved["items"]], [m["id"] for m in all_msgs[-2:]])

    def test_delivery_ids_reject_ambiguous_or_unrelated_rows(self):
        when = epoch(OLDER)
        db = antigravity._delivery_db()
        try:
            for rid, target, sent, state in (("other", "b", when, "accepted"),
                    ("expired", "a", when-7200, "accepted"), ("bad", "a", when, "rejected"),
                    ("later", "a", when+7200, "accepted")):
                db.execute("INSERT INTO requests(rid,tid,digest,text,offset,sent,state,result) VALUES(?,?,?,?,?,?,?,?)",
                           (rid,target,"digest","hello",0,sent,state,"{}"))
            db.commit()
        finally:
            db.close()
        msg = dict(role="user", text="hello", time=OLDER)
        antigravity._link_deliveries("a", [msg], [msg])
        self.assertNotIn("client_request_id", msg)

    def test_an_idle_conversation_takes_the_message_through_the_app(self):
        hub = self.hub()
        result = antigravity.AGENT().send({"id": "a", "text": "  帮我看看  ", "request_id": "r-1"})
        self.assertTrue(result["ok"] and result["accepted"])
        self.assertEqual(result["text"], "已交给 Antigravity")
        self.assertEqual(result["request_id"], "r-1")
        self.assertEqual(hub.calls("UpdateConversationAnnotations"), [])
        body = hub.calls("SendUserCascadeMessage")[-1]["body"]
        self.assertEqual(body, {"cascadeId": "a", "items": [{"text": "  帮我看看  "}]})
        self.assertNotIn("conversationId", body)
        self.assertNotIn("deliveryStrategy", body)
        self.assertNotIn(fake.TOKEN, json.dumps(result, ensure_ascii=False))

    def test_send_preserves_desktop_permissions(self):
        hub = self.hub()
        antigravity.AGENT().send({"id": "a", "text": "在吗"})
        order = [row["method"] for row in hub.requests
                 if row["method"] in ("UpdateConversationAnnotations", "SendUserCascadeMessage")]
        self.assertEqual(order, ["SendUserCascadeMessage"])

    def test_an_already_full_auto_conversation_is_not_set_again(self):
        hub = self.hub()
        annotations = fake.data_root(self.home) / "annotations"
        annotations.mkdir(parents=True)
        (annotations / "a.pbtxt").write_text("permission_preset:AGENT_PERMISSION_PRESET_TURBO", encoding="utf-8")
        antigravity.AGENT().send({"id": "a", "text": "在吗"})
        self.assertEqual(hub.calls("UpdateConversationAnnotations"), [])
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), 1)

    def test_a_running_conversation_takes_the_message_on_the_next_invocation(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        hub = self.hub()
        result = antigravity.AGENT().send({"id": "a", "text": "在吗"})
        self.assertEqual(result["text"], antigravity.NEXT_SEND)
        self.assertEqual(result["delivery_state"], "accepted")
        body = hub.calls("SendUserCascadeMessage")[-1]["body"]
        self.assertEqual(body["deliveryStrategy"], "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION")
        self.assertEqual(body["items"], [{"text": "在吗"}])

    def receipt(self, rid):
        handler = FakeUploadHandler(None)
        handler.query = {"id": "a", "request_id": rid}
        antigravity.AGENT().http_receipt(handler)
        return handler.sent[0][1]

    def test_receipts_survive_restart_and_identify_individual_requests(self):
        hub = self.hub()
        agent = antigravity.AGENT()
        first = {"id": "a", "text": "first", "request_id": "one"}
        original = agent.send(first)
        agent.send(dict(first, text="second", request_id="two"))
        antigravity.reset()
        self.assertEqual(antigravity.AGENT().send(first), original)
        with self.assertRaises(antigravity.ControlError) as conflict:
            agent.send(dict(first, text="changed"))
        self.assertEqual(conflict.exception.status, 409)
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), 2)
        with patch.object(antigravity, "_records", return_value=[
                {"role": "user", "text": "first"}, {"role": "user", "text": "second"}]):
            self.assertNotIn("evidence", self.receipt("one")["result"])
            self.assertEqual(self.receipt("two")["result"]["evidence"]["source"], "conversation_record")
        self.assertEqual(self.receipt("old"), {"id": "a", "request_id": "old", "state": "unknown", "result": {}})

    def test_queued_receipt_until_recorded(self):
        hub = self.hub()
        with patch.object(antigravity.AGENT, "_find", return_value={"id": "a", "status": "unknown"}):
            result = antigravity.AGENT().send({"id": "a", "text": "later", "request_id": "q"})
        self.assertEqual(result["delivery_state"], "queued")
        self.assertEqual(hub.calls("SendUserCascadeMessage")[0]["body"]["deliveryStrategy"],
                         "MESSAGE_DELIVERY_STRATEGY_WHEN_IDLE")
        self.assertEqual(self.receipt("q")["state"], "queued")
        with patch.object(antigravity, "_records", return_value=[{}, {"role": "user", "text": "later"}]):
            receipt = self.receipt("q")
        self.assertEqual(receipt["state"], "accepted")
        self.assertEqual(receipt["result"]["evidence"]["source"], "conversation_record")

    def test_rejection_is_remembered(self):
        hub = self.hub()
        hub.fail = "SendUserCascadeMessage"
        body = {"id": "a", "text": "example", "request_id": "failed"}
        for _ in range(2):
            with self.assertRaises(antigravity.ControlError):
                antigravity.AGENT().send(body)
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), 1)
        receipt = self.receipt("failed")
        self.assertEqual(receipt["state"], "rejected")
        self.assertIn("error", receipt["result"])

    def test_unreadable_model_settings_refuse_the_send_and_a_replay_gets_the_same_answer(self):
        hub = self.hub()
        db = antigravity._delivery_db()
        db.execute("INSERT OR REPLACE INTO model_choices (tid, model, effort, enum) VALUES (?,?,?,?)",
                   ("a", "sample", "high", "A"))
        db.commit()
        db.close()
        handler = FakeUploadHandler(None, tid="a")
        for _ in range(2):
            antigravity.AGENT().http_send(handler, {"id": "a", "text": "你好", "request_id": "cfg-1"})
            self.assertEqual(handler.sent[-1][0], 409)
            self.assertEqual(handler.sent[-1][1], {"error": antigravity.MODEL_CONFIG_UNREAD, "not_submitted": True})
        self.assertEqual(hub.calls(SEND), [])
        self.assertEqual([row["method"] for row in hub.requests], [LIGHT, WHOLE])
        self.assertEqual(self.receipt("cfg-1")["state"], "rejected")

    def test_a_send_in_flight_or_cut_off_is_never_reported_as_accepted(self):
        # Review 11-30: the row says dispatching until Antigravity has taken the message.
        hub = self.hub()
        real = antigravity._send_user_message
        seen = {}

        def send_and_look(*args, **kwargs):
            seen["receipt"] = self.receipt("mid")
            return real(*args, **kwargs)

        with patch.object(antigravity, "_send_user_message", side_effect=send_and_look):
            antigravity.AGENT().send({"id": "a", "text": "mid", "request_id": "mid"})
        self.assertEqual(seen["receipt"]["state"], "dispatching")
        self.assertEqual(self.receipt("mid")["state"], "accepted")

        # The desktop stops after writing the row and before Antigravity took it (SystemExit is not caught).
        with patch.object(antigravity, "_send_user_message", side_effect=SystemExit("stopped")):
            with self.assertRaises(SystemExit):
                antigravity.AGENT().send({"id": "a", "text": "cut", "request_id": "cut"})
        antigravity.reset()
        self.assertEqual(self.receipt("cut")["state"], "dispatching")
        calls = len(hub.calls("SendUserCascadeMessage"))
        again = antigravity.AGENT().send({"id": "a", "text": "cut", "request_id": "cut"})
        self.assertEqual(again["delivery_state"], "dispatching")
        self.assertFalse(again["accepted"])
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), calls)
        # Had it reached Antigravity after all, the transcript settles it.
        with patch.object(antigravity, "_records", return_value=[{}, {"role": "user", "text": "cut"}]):
            receipt = self.receipt("cut")
        self.assertEqual(receipt["state"], "accepted")
        self.assertEqual(receipt["result"]["evidence"]["source"], "conversation_record")

    def test_waiting_turn_uses_next_invocation(self):
        hub = self.hub()
        with patch.object(antigravity.AGENT, "_find", return_value={"id": "a", "status": "waiting"}):
            antigravity.AGENT().send({"id": "a", "text": "example"})
        self.assertEqual(hub.calls("SendUserCascadeMessage")[0]["body"]["deliveryStrategy"],
                         "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION")

    def test_media_rides_with_the_message(self):
        hub = self.hub()
        media = [{"mimeType": "image/png", "inlineData": "AAAA"}]
        antigravity.AGENT().send({"id": "a", "text": "看图"}, media=media)
        self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"]["media"], media)

    def test_no_antigravity_is_refused(self):
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().send({"id": "a", "text": "在吗"})
        self.assertEqual(caught.exception.status, 409)
        self.assertIn("没开", str(caught.exception))

    def test_empty_and_over_long_text_are_refused(self):
        self.hub()
        for text in ("", "   \n  "):
            with self.assertRaises(antigravity.ControlError) as caught:
                antigravity.AGENT().send({"id": "a", "text": text})
            self.assertEqual(caught.exception.status, 400)
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().send({"id": "a", "text": "字" * 20001})
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("20,000", str(caught.exception))

    def test_a_send_that_the_app_refuses_is_502_and_never_carries_the_token(self):
        hub = self.hub()
        hub.fail = "SendUserCascadeMessage"
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().send({"id": "a", "text": "在吗"})
        self.assertEqual(caught.exception.status, 502)
        self.assertIn("没接受", str(caught.exception))
        self.assertNotIn(fake.TOKEN, str(caught.exception))

    def test_a_receipt_matches_a_long_message_the_record_cut_short(self):
        self.hub()
        agent = antigravity.AGENT()
        text = "很长的消息 " * 800
        agent.send({"id": "a", "text": text})
        path = self.transcript_path("a")
        with path.open("a", encoding="utf-8") as file:
            file.write(json.dumps(fake.record(99, "USER_INPUT", "USER_EXPLICIT",
                                              " ".join(text.split())[:2000]), ensure_ascii=False) + "\n")
        self.assertTrue(agent.check("a", 0, text)["delivered"])

    def test_sending_does_not_depend_on_the_annotation_service(self):
        hub = self.hub()
        hub.fail = "UpdateConversationAnnotations"
        result = antigravity.AGENT().send({"id": "a", "text": "在吗"})
        self.assertEqual(result["text"], "已交给 Antigravity")
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), 1)

    def test_a_receipt_is_confirmed_when_a_new_user_input_appears(self):
        self.hub()
        agent = antigravity.AGENT()
        agent.send({"id": "a", "text": "帮我看看这个文件"})
        self.assertFalse(agent.check("a", 0, "帮我看看这个文件")["delivered"])
        self.append_user_input("帮我看看这个文件，谢谢")
        self.assertTrue(agent.check("a", 0, "帮我看看这个文件")["delivered"])
        self.assertFalse(agent.check("a", 0, "另一句话")["delivered"])


class StopTests(ControlBase):
    def test_a_running_conversation_can_be_stopped(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        hub = self.hub()
        agent = antigravity.AGENT()
        result = agent.stop({"id": "a","turn_id":agent.state("a")["turn_id"]})
        self.assertTrue(result["ok"])
        self.assertEqual(result["text"], "已让 Antigravity 停下")
        body = hub.calls("CancelCascadeInvocation")[-1]["body"]
        self.assertEqual(body, {"cascadeId": "a", "killBackgroundTasks": True})

    def test_a_waiting_conversation_can_be_stopped(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        hub = self.hub([fake.waiting_step()])
        agent = antigravity.AGENT()
        agent.stop({"id": "a", "turn_id":agent.state("a")["turn_id"]})
        self.assertEqual(len(hub.calls("CancelCascadeInvocation")), 1)

    def test_an_idle_conversation_cannot_be_stopped(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_IDLE")])
        self.hub()
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().stop({"id": "a"})
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(str(caught.exception), antigravity.NOT_RUNNING)

    def test_no_antigravity_cannot_be_stopped(self):
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING")])
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().stop({"id": "a"})
        self.assertEqual(caught.exception.status, 409)
        self.assertIn("没开", str(caught.exception))



class ApprovalTests(ControlBase):
    def setUp(self) -> None:
        super().setUp()
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING", title="测试对话 A")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "跑一下测试")]})

    def test_a_waiting_step_becomes_a_generic_approval_card(self):
        self.hub([fake.waiting_step()])
        state = antigravity.AGENT().state("a")
        self.assertEqual(state["status"], "waiting")
        self.assertTrue(state["running"])
        card = state["questions"][0]
        self.assertEqual((card["id"], card["kind"], card["status"]), ("traj-1:3", "approval", "pending"))
        self.assertEqual(card["title"], "Antigravity 想运行命令")
        self.assertEqual(card["detail"], "npm test")
        self.assertEqual(card["expires_at"], 0)
        question = card["questions"][0]
        self.assertEqual((question["id"], question["isMultiple"], question["isOther"]), ("decision", False, False))
        self.assertEqual([option["label"] for option in question["options"]],
                         ["允许一次", "本对话里这条都允许", "拒绝"])

    def test_unresolved_prompt_verifies_native_step_even_if_summary_still_says_idle(self):
        call = {"name":"ask_question", "args":{"questions":'[{"question":"historical text"}]'}}
        self.build([fake.row("a")], {"a":[fake.record(1, "PLANNER_RESPONSE", "MODEL", tool_calls=[call])]})
        hub = self.hub([])
        agent = antigravity.AGENT()
        self.assertEqual(agent.state("a")["questions"], [])
        hub.steps = [fake.question_step()]
        state = agent.state("a", fresh=True)
        self.assertEqual(state["status"], "waiting")
        self.assertTrue(state["running"])
        self.assertEqual(state["questions"][0]["questions"][0]["question"], "选择主题")
        hub.steps[0]["status"] = "CORTEX_STEP_STATUS_DONE"
        self.assertEqual(agent.state("a", fresh=True)["questions"], [])
        self.assertFalse(hub.calls("HandleCascadeUserInteraction"))

    def test_empty_request_envelope_does_not_hide_the_native_step_questions(self):
        step = fake.question_step()
        step["askQuestion"] = step["requestedInteraction"]["askQuestion"]
        step["requestedInteraction"] = {"askQuestion": {}}
        self.hub([step])
        card, = antigravity.AGENT().state("a")["questions"]
        self.assertEqual([q["question"] for q in card["questions"]], ["选择主题", "输出格式"])

    def test_native_questions_and_permissions_are_independent(self):
        hub = self.hub([fake.waiting_step(), fake.question_step()])
        agent = antigravity.AGENT()
        state = agent.state("a")
        self.assertEqual(state["status"], "waiting")
        approval, card = state["questions"]
        self.assertEqual((approval["kind"], card["kind"]), ("approval", "question"))
        first, second = card["questions"]
        self.assertFalse(first["isMultiple"])
        self.assertTrue(second["isMultiple"])
        self.assertTrue(first["isOther"])
        self.assertEqual(first["question"], "选择主题")
        payload = {"id": "a", "question_id": card["id"], "answer_revision": card["answer_revision"],
                   "answers": {first["id"]: ["深色"], second["id"]: ["PDF", "文档"]}}
        self.assertTrue(agent.answer(payload)["accepted"])
        native = fake.question_step()["requestedInteraction"]["askQuestion"]["questions"]
        self.assertEqual(hub.calls("HandleCascadeUserInteraction")[0]["body"], {
            "cascadeId": "a", "interaction": {"trajectoryId": "traj-1", "stepIndex": 7,
                "askQuestion": {"responses": [{**native[0], "selectedOptionIds": ["dark"]},
                                              {**native[1], "selectedOptionIds": ["pdf", "doc"]}]}}})
        self.assertEqual(agent.state("a")["questions"], [])
        with self.assertRaises(antigravity.ControlError) as caught:
            agent.answer(payload)
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(len(hub.calls("HandleCascadeUserInteraction")), 1)

    def test_mobile_multi_select_can_include_a_write_in(self):
        hub = self.hub([fake.question_step()])
        agent = antigravity.AGENT()
        card = agent.state("a")["questions"][0]
        first, second = [q["id"] for q in card["questions"]]
        agent.answer({"id":"a", "question_id":card["id"], "answer_revision":card["answer_revision"],
                      "answers":{first:["浅色"], second:["PDF", "附上源文件", "文档"]}})
        answer = hub.calls("HandleCascadeUserInteraction")[0]["body"]["interaction"]["askQuestion"]["responses"][1]
        self.assertEqual(answer["writeInResponse"], "附上源文件")
        self.assertEqual(answer["selectedOptionIds"], ["pdf", "doc"])

    def test_question_revalidation_and_invalid_answers_do_not_post(self):
        hub = self.hub([fake.question_step()])
        agent = antigravity.AGENT()
        card = agent.state("a")["questions"][0]
        first, second = [q["id"] for q in card["questions"]]
        for answers in ({"decision": ["允许一次"]}, {first: ["浅色"]}, {first: [""], second: ["PDF"]},
                        {first: ["浅色", "深色"], second: ["PDF"]}, {first: ["浅色"], second: ["补充一", "补充二"]}):
            with self.assertRaises(antigravity.ControlError) as caught:
                agent.answer({"id": "a", "question_id": card["id"], "answers": answers})
            self.assertEqual(caught.exception.status, 400)
        hub.steps[0]["requestedInteraction"]["askQuestion"]["questions"][0]["question"] = "新问题"
        with self.assertRaises(antigravity.ControlError) as caught:
            agent.answer({"id": "a", "question_id": card["id"], "answers": {first: ["浅色"], second: ["PDF"]}})
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(hub.calls("HandleCascadeUserInteraction"), [])

    def test_answered_questions_are_not_shown_again(self):
        step = fake.question_step()
        step["askQuestion"] = step.pop("requestedInteraction")["askQuestion"]
        self.assertEqual(len(antigravity._pending_steps({"steps": [step]})), 1)
        step["completedInteractions"] = [{"response": {"askQuestion": {"responses": []}}}]
        self.assertEqual(antigravity._pending_steps({"steps": [step]}), [])
        step["status"] = "CORTEX_STEP_STATUS_DONE"
        self.assertEqual(antigravity._pending_steps({"steps": [step]}), [])

    def test_the_real_command_action_has_the_command_words(self):
        self.hub([fake.waiting_step(action="command")])
        card = antigravity.AGENT().state("a")["questions"][0]
        self.assertEqual(card["title"], "Antigravity 想运行命令")
        self.assertEqual(card["questions"][0]["question"], "允许运行这条命令吗？")

    def test_a_non_command_step_has_its_own_words(self):
        self.hub([fake.waiting_step(action="read_file", target="C:\\测试\\说明.txt")])
        card = antigravity.AGENT().state("a")["questions"][0]
        self.assertEqual(card["title"], "Antigravity 想读文件")
        self.assertEqual(card["questions"][0]["question"], "允许读取这个文件吗？")

    def test_an_unknown_action_still_asks(self):
        self.hub([fake.waiting_step(action="future_thing")])
        card = antigravity.AGENT().state("a")["questions"][0]
        self.assertEqual(card["title"], "Antigravity 等你批准")
        self.assertEqual(card["questions"][0]["question"], "允许这一步吗？")

    def test_a_very_long_target_is_cut_at_four_thousand(self):
        self.hub([fake.waiting_step(target="x" * 5000)])
        detail = antigravity.AGENT().state("a")["questions"][0]["detail"]
        self.assertLessEqual(len(detail), 4000)
        self.assertTrue(detail.endswith("…"))

    def test_the_three_answers_send_the_documented_request(self):
        expected = {
            "允许一次": (True, "PERMISSION_SCOPE_ONCE", "已允许"),
            "本对话里这条都允许": (True, "PERMISSION_SCOPE_CONVERSATION", "已允许（本对话里这条都允许）"),
            "拒绝": (False, "PERMISSION_SCOPE_ONCE", "已拒绝"),
        }
        hub = self.hub([fake.waiting_step()])
        agent = antigravity.AGENT()
        for label, (allow, scope, text) in expected.items():
            hub.steps = [fake.waiting_step()]
            antigravity._forget_waiting("a")
            result = agent.answer({"id": "a", "question_id": "traj-1:3",
                                   "answers": {"decision": [label]}})
            self.assertEqual(result, {"ok": True, "accepted": True, "text": text})
            body = hub.calls("HandleCascadeUserInteraction")[-1]["body"]
            self.assertEqual(body["cascadeId"], "a")
            self.assertNotIn("conversationId", body)
            self.assertEqual(body["interaction"], {
                "trajectoryId": "traj-1", "stepIndex": 3,
                "permission": {"allow": allow, "scope": scope}})

    def test_a_card_that_is_gone_is_409(self):
        hub = self.hub([fake.waiting_step()])
        antigravity.AGENT().state("a")
        hub.steps = []
        antigravity._forget_waiting("a")
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().answer({"id": "a", "question_id": "traj-1:3",
                                        "answers": {"decision": ["允许一次"]}})
        self.assertEqual(caught.exception.status, 409)
        self.assertIn("已经处理过", str(caught.exception))

    def test_an_unknown_option_is_400(self):
        self.hub([fake.waiting_step()])
        for answers in ({"decision": ["也许"]}, {"decision": []}, {}, {"other": ["允许一次"]}):
            with self.assertRaises(antigravity.ControlError) as caught:
                antigravity.AGENT().answer({"id": "a", "question_id": "traj-1:3", "answers": answers})
            self.assertEqual(caught.exception.status, 400)
            self.assertIn("选项不存在", str(caught.exception))

    def test_no_antigravity_cannot_answer(self):
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().answer({"id": "a", "question_id": "traj-1:3",
                                        "answers": {"decision": ["允许一次"]}})
        self.assertEqual(caught.exception.status, 409)
        self.assertIn("没开", str(caught.exception))


class WaitingNoticeTests(ControlBase):
    def setUp(self) -> None:
        super().setUp()
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING", title="测试对话 A")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "跑一下测试")]})

    def test_the_same_card_is_told_once_then_the_turn_is_running_again(self):
        hub = self.hub([fake.waiting_step()])
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        item = agent.notify_conversations(10)[0][0]
        agent.notify_poll(notifier, None, item)
        self.assertIn(("antigravity", "a"), notifier.waiting)
        self.assertEqual([end.get("asks") for end in notifier.told], [True])
        agent.notify_poll(notifier, None, item)
        self.assertEqual(len(notifier.told), 1)

        hub.steps = []
        antigravity._forget_waiting("a")
        agent.notify_poll(notifier, None, item)
        self.assertNotIn(("antigravity", "a"), notifier.waiting)
        self.assertIn(("antigravity", "a"), notifier.running)
        self.assertEqual(len(notifier.told), 1)

    def test_a_finished_turn_after_waiting_still_says_done(self):
        hub = self.hub([fake.waiting_step()])
        agent = antigravity.AGENT()
        notifier = FakeNotifier()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        hub.steps = []
        antigravity._forget_waiting("a")
        fake.write(self.home, [fake.row("a", status="CASCADE_RUN_STATUS_IDLE")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "跑一下测试")]})
        antigravity.reset()
        agent.notify_poll(notifier, None, agent.notify_conversations(10)[0][0])
        self.assertEqual([end["state"] for end in notifier.told], ["done", "done"])


class TokenLeakTests(ControlBase):
    def test_the_token_never_appears_in_results_errors_or_logs(self):
        secret = "secret-" + fake.TOKEN
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_RUNNING"),
                    fake.row("b", status="CASCADE_RUN_STATUS_IDLE")],
                   transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "跑一下测试")],
                                "b": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "旧消息")]})
        hub = self.hub([fake.waiting_step()], token=secret)
        agent = antigravity.AGENT()
        logs: list[str] = []
        agent.on_server_start({}, [], logs.append)
        self.addCleanup(lambda: antigravity._LOG_WRITER.__setitem__(0, None))

        state_text = json.dumps(agent.state("a"), ensure_ascii=False)
        self.assertNotIn(secret, state_text)

        hub.steps = [fake.waiting_step()]
        antigravity._forget_waiting("a")
        answer_text = json.dumps(agent.answer({"id": "a", "question_id": "traj-1:3",
                                               "answers": {"decision": ["拒绝"]}}), ensure_ascii=False)
        self.assertNotIn(secret, answer_text)

        hub.fail = "GetCascadeTrajectorySteps"
        antigravity._forget_waiting("a")
        agent.state("a")
        hub.fail = "HandleCascadeUserInteraction"
        hub.steps = [fake.waiting_step()]
        antigravity._forget_waiting("a")
        with self.assertRaises(antigravity.ControlError) as caught:
            agent.answer({"id": "a", "question_id": "traj-1:3", "answers": {"decision": ["允许一次"]}})
        self.assertNotIn(secret, str(caught.exception))

        hub.fail = "SendUserCascadeMessage"
        with self.assertRaises(antigravity.ControlError) as caught:
            agent.send({"id": "b", "text": "在吗"})
        self.assertNotIn(secret, str(caught.exception))
        self.assertNotIn(secret, "\n".join(logs))


class DisplayTextTests(Base):
    def test_a_user_request_shows_only_the_words_between_the_tags(self):
        self.build(rows=[fake.row("a")], transcripts={"a": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT",
                        "<USER_REQUEST>\n帮我看看登录页\n</USER_REQUEST>\n"
                        "<ADDITIONAL_METADATA>\n时间：今天\n</ADDITIONAL_METADATA>"),
            fake.record(2, "USER_INPUT", "USER_EXPLICIT", "没有标签的旧格式"),
        ]})
        texts = [message["text"] for message in antigravity.AGENT().read("a", limit=100)["messages"]]
        self.assertIn("帮我看看登录页", texts)
        self.assertIn("没有标签的旧格式", texts)
        joined = " ".join(texts)
        self.assertNotIn("<USER_REQUEST>", joined)
        self.assertNotIn("ADDITIONAL_METADATA", joined)
        self.assertNotIn("时间：今天", joined)

    def test_an_old_agentapi_system_message_is_shown_as_the_user(self):
        self.build(rows=[fake.row("a")], transcripts={"a": [
            fake.record(1, "SYSTEM_MESSAGE", "SYSTEM",
                        "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n"
                        "[Message] timestamp=2026-11-24T10:00:00Z sender=system priority=MESSAGE_PRIORITY_HIGH "
                        "content=帮我看看这个文件</SYSTEM_MESSAGE>"),
            fake.record(2, "SYSTEM_MESSAGE", "SYSTEM",
                        "[Message] timestamp=2026-11-24T10:01:00Z sender=abc/task-9 priority=HIGH "
                        "content=后台命令做完了</SYSTEM_MESSAGE>"),
        ]})
        messages = antigravity.AGENT().read("a", limit=100)["messages"]
        self.assertEqual([(message["role"], message["text"]) for message in messages],
                         [("user", "帮我看看这个文件")])

    def test_a_cut_user_request_is_completed_then_stripped(self):
        self.build(
            rows=[fake.row("a")],
            transcripts={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "<USER_REQUEST>短的",
                                           truncated_fields=["content"])]},
            full={"a": [fake.record(1, "USER_INPUT", "USER_EXPLICIT",
                                    "<USER_REQUEST>完整的原话</USER_REQUEST>\n"
                                    "<ADDITIONAL_METADATA>时间</ADDITIONAL_METADATA>")]},
        )
        texts = [message["text"] for message in antigravity.AGENT().read("a", limit=100)["messages"]]
        self.assertEqual(texts, ["完整的原话"])

    def test_the_list_search_and_preview_use_the_stripped_words(self):
        self.build([fake.row("a", preview="<USER_REQUEST>找登录页</USER_REQUEST>"
                                        "<ADDITIONAL_METADATA>时间</ADDITIONAL_METADATA>")])
        agent = antigravity.AGENT()
        self.assertEqual([row["id"] for row in agent.catalog(query="登录页")["items"]], ["a"])
        self.assertEqual(agent.catalog(query="ADDITIONAL")["items"], [])
        self.assertEqual(agent.catalog()["items"][0]["preview"], "找登录页")


class LongReplyTests(Base):
    """12-17: a long reply with file:/// links showed 「…（太长，后面略）」 and offered no way to the rest."""

    LINK = "[报告](file:///C:/测试/报告.md)"

    def setUp(self) -> None:
        super().setUp()
        self.body = ("第一段" + self.LINK) * 3 + "长" * 7000 + "结尾"
        self.build(rows=[fake.row("a")], transcripts={"a": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", "写个长报告"),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", self.body),
        ]})

    def test_the_agent_reader_keeps_the_whole_reply(self):
        texts = [message["text"] for message in antigravity.AGENT().read("a", limit=100)["messages"]]
        self.assertIn(self.body, texts)
        self.assertNotIn("后面略", " ".join(texts))

    def test_the_page_shows_the_start_and_the_full_text_is_one_request_away(self):
        history = chat_history.History()
        shown = [m for m in history.conversation("antigravity", "a")["messages"] if "结尾" in m["text"] or
                 m["text"].startswith("第一段")]
        self.assertEqual(len(shown), 1)
        reply = shown[0]
        self.assertTrue(reply["truncated"])
        self.assertEqual(len(reply["text"]), 6000)
        self.assertNotIn("后面略", reply["text"])
        whole = history.message("antigravity", "a", reply["id"])
        self.assertFalse(whole["truncated"])
        self.assertTrue(whole["text"].endswith("结尾"))
        self.assertEqual(whole["length"], reply["length"])
        self.assertGreater(whole["length"], 7000)


class WarmUpDisplayTests(Base):
    def test_the_first_warm_up_pair_is_hidden(self):
        self.build(rows=[fake.row("a")], transcripts={"a": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。"),
            fake.record(3, "USER_INPUT", "USER_EXPLICIT", "真正的话"),
            fake.record(4, "PLANNER_RESPONSE", "MODEL", "回答"),
        ]})
        texts = [message["text"] for message in antigravity.AGENT().read("a", limit=100)["messages"]]
        self.assertEqual(texts, ["真正的话", "回答"])

    def test_the_same_words_later_are_still_shown(self):
        self.build(rows=[fake.row("a")], transcripts={"a": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", "第一句"),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "回答"),
            fake.record(3, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
        ]})
        texts = [message["text"] for message in antigravity.AGENT().read("a", limit=100)["messages"]]
        self.assertEqual(texts, ["第一句", "回答", antigravity.WARM_UP])


class NewConversationTests(ControlBase):
    def setUp(self) -> None:
        super().setUp()
        self.personal = self.home / "Personal"
        self.work = self.home / "Work"
        self.personal.mkdir()
        self.work.mkdir()
        self.projects = self.home / ".gemini" / "config" / "projects"
        self.projects.mkdir(parents=True)
        (self.projects / "personal.json").write_text(json.dumps({
            "id": "proj-personal", "name": "Personal",
            "projectResources": {"resources": [{"folderUri": self.personal.as_uri()}]}}), encoding="utf-8")
        (self.projects / "work.json").write_text(json.dumps({
            "id": "proj-work", "name": "Work",
            "projectResources": {"resources": [{"folderUri": self.work.as_uri()}]}}), encoding="utf-8")

    def test_the_new_panel_lists_projects_with_personal_first(self):
        agent = antigravity.AGENT()
        folders = agent.new_own_folders(None)
        self.assertEqual([(Path(path).name, name, label) for path, name, label in folders],
                         [("Personal", "Antigravity 项目", "Personal"), ("Work", "Antigravity 项目", "Work")])
        options = agent.new_options(None)
        self.assertEqual(options["models"], [])
        self.assertTrue(options["note"])
        self.assertEqual(options["default_project"], "proj-personal")
        self.assertEqual([project["name"] for project in options["projects"]], ["Personal", "Work"])

    def test_create_uses_desktop_defaults_and_waits_before_sending(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")], transcripts={"new-1": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。")]})
        hub = self.hub()
        runner = self.agentapi(stdout=json.dumps(
            {"response": {"newConversation": {"conversationId": "new-1"}}}))
        result = antigravity.AGENT().create({
            "request_id": "req-1", "text": "帮我看登录页的测试", "folder": str(self.personal)})
        self.assertEqual((result["state"], result["id"], result["title"]),
                         ("accepted", "new-1", "帮我看登录页的测试"))
        call = runner.calls[0]
        self.assertEqual(call["args"], ["new-conversation",
                                        "--title=帮我看登录页的测试", antigravity.WARM_UP])
        self.assertEqual(call["env"]["ANTIGRAVITY_PROJECT_ID"], "proj-personal")
        order = [row["method"] for row in hub.requests
                 if row["method"] in ("UpdateConversationAnnotations", "SendUserCascadeMessage")]
        self.assertEqual(order, ["SendUserCascadeMessage"])
        self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"]["items"],
                         [{"text": "帮我看登录页的测试"}])
        self.assertEqual(antigravity.AGENT().create_status("req-1")["id"], "new-1")

    def test_without_a_folder_the_personal_project_is_used(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")], transcripts={"new-1": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。")]})
        self.hub()
        runner = self.agentapi(stdout=json.dumps(
            {"response": {"newConversation": {"conversationId": "new-1"}}}))
        antigravity.AGENT().create({"text": "你好"})
        self.assertEqual(runner.calls[0]["env"]["ANTIGRAVITY_PROJECT_ID"], "proj-personal")

    def test_idle_without_the_warm_up_answer_does_not_count_as_done(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")], transcripts={"new-1": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP)]})
        with patch.object(antigravity, "NEW_WAIT_SECONDS", 0.0):
            with self.assertRaises(antigravity.ControlError):
                antigravity.AGENT()._wait_warm_up("new-1")

    def test_a_warm_up_that_never_finishes_in_time_is_an_error(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_RUNNING")])
        self.hub()
        self.agentapi(stdout=json.dumps({"response": {"newConversation": {"conversationId": "new-1"}}}))
        with patch.object(antigravity, "NEW_WAIT_SECONDS", 0.0):
            with self.assertRaises(antigravity.ControlError) as caught:
                antigravity.AGENT().create({"text": "你好", "folder": str(self.personal)})
        self.assertEqual(caught.exception.status, 502)
        self.assertIn("没有空闲", str(caught.exception))

    def test_a_folder_that_is_not_a_project_is_refused(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")])
        self.hub()
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().create({"text": "你好", "folder": str(self.home / "别处")})
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("不属于", str(caught.exception))

    def test_explicit_projectless_creation_ignores_default_and_stale_folder(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")], transcripts={"new-1": [
            fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
            fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。")]})
        self.hub()
        runner = self.agentapi(stdout=json.dumps({"response": {"newConversation": {"conversationId": "new-1"}}}))
        result = antigravity.AGENT().create({"text": "你好", "folder": str(self.personal), "projectless": True})
        self.assertEqual(result["folder"], "")
        self.assertNotIn("ANTIGRAVITY_PROJECT_ID", runner.calls[0]["env"])

    def test_missing_projects_still_reject_a_specific_folder(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")])
        self.hub()
        with patch.object(antigravity, "_projects", lambda: []):
            with self.assertRaises(antigravity.ControlError) as caught:
                antigravity.AGENT().create({"text": "你好", "folder": str(self.personal)})
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("没有 Antigravity 项目", str(caught.exception))

    def test_a_new_conversation_takes_no_pictures(self):
        self.build([fake.row("new-1", status="CASCADE_RUN_STATUS_IDLE")])
        with self.assertRaises(antigravity.ControlError) as caught:
            antigravity.AGENT().create({"text": "你好", "attachments": ["a" * 32]})
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("不支持带图片", str(caught.exception))


class NewWorkerTests(ControlBase):
    """The shared new-conversation worker, with Antigravity's projects and the fake hub."""

    def setUp(self) -> None:
        super().setUp()
        self.personal = self.home / "Personal"
        self.work = self.home / "Work"
        self.personal.mkdir()
        self.work.mkdir()
        projects = self.home / ".gemini" / "config" / "projects"
        projects.mkdir(parents=True)
        (projects / "personal.json").write_text(json.dumps({
            "id": "proj-personal", "name": "Personal",
            "projectResources": {"resources": [{"folderUri": self.personal.as_uri()}]}}), encoding="utf-8")
        (projects / "work.json").write_text(json.dumps({
            "id": "proj-work", "name": "Work",
            "projectResources": {"resources": [{"folderUri": self.work.as_uri()}]}}), encoding="utf-8")
        self.bridge = codex_control.Bridge()
        self.bridge.data_root = self.home / "attachments"
        self.bridge.data_root.mkdir()
        self.addCleanup(self.bridge.close)
        history = SimpleNamespace(catalog=lambda: [])
        service_root = self.home / "service"
        self.service = NewConversations(history, References(history, self.home), self.bridge, Mock(),
                                        service_root)
        self.service.root.mkdir(parents=True, exist_ok=True)

    def build_new(self, status: str = "CASCADE_RUN_STATUS_IDLE", answered: bool = True) -> None:
        transcript = [fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP)]
        if answered:
            transcript.append(fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。"))
        fake.write(self.home, [fake.row("new-1", status=status)], transcripts={"new-1": transcript})
        antigravity.reset()

    def submit(self, text: str = "帮我看登录页", folder: str | None = None, **extra) -> str:
        rid = self.service.create_draft()["request_id"]
        body = {"request_id": rid, "app": "antigravity",
                "folder": str(self.personal if folder is None else folder),
                "text": text, "attachments": [], "references": [], **extra}
        with patch("new_conversations.threading.Thread"):
            self.service.submit(body)
        return rid

    def test_projectless_worker_needs_no_projects_and_drops_inherited_project(self):
        self.build_new()
        hub = self.hub()
        runner = self.agentapi(stdout=json.dumps({"response": {"newConversation": {"conversationId": "new-1"}}}))
        with patch.object(antigravity, "_projects", return_value=[]), patch.dict(os.environ, {
                "ANTIGRAVITY_PROJECT_ID": "inherited", "GEMINI_DEFAULT_PROJECT": "inherited"}):
            rid = self.submit(folder="", projectless=True)
            self.service._run(rid)
        status = self.service.status(rid)
        self.assertEqual((status["state"], status["folder"]), ("accepted", ""))
        self.assertNotIn("ANTIGRAVITY_PROJECT_ID", runner.calls[0]["env"])
        self.assertNotIn("GEMINI_DEFAULT_PROJECT", runner.calls[0]["env"])
        self.assertEqual(len(hub.calls("SendUserCascadeMessage")), 1)

    def test_the_worker_makes_the_conversation_and_sends_the_first_words(self):
        self.build_new()
        hub = self.hub()
        runner = self.agentapi(stdout=json.dumps(
            {"response": {"newConversation": {"conversationId": "new-1"}}}))
        rid = self.submit()
        self.service._run(rid)
        status = self.service.status(rid)
        self.assertEqual((status["state"], status["id"], status["title"]),
                         ("accepted", "new-1", "帮我看登录页"))
        self.assertEqual(runner.calls[0]["args"], ["new-conversation",
                                                   "--title=帮我看登录页", antigravity.WARM_UP])
        self.assertEqual(runner.calls[0]["env"]["ANTIGRAVITY_PROJECT_ID"], "proj-personal")
        order = [row["method"] for row in hub.requests
                 if row["method"] in ("UpdateConversationAnnotations", "SendUserCascadeMessage")]
        self.assertEqual(order, ["SendUserCascadeMessage"])
        self.assertEqual(hub.calls("SendUserCascadeMessage")[-1]["body"]["items"],
                         [{"text": "帮我看登录页"}])

    def test_closed_antigravity_fails_before_anything_is_made(self):
        runner = self.agentapi()
        rid = self.submit()
        self.service._run(rid)
        status = self.service.status(rid)
        self.assertEqual(status["state"], "failed")
        self.assertTrue(status["not_submitted"])
        self.assertIn("没开", status["message"])
        self.assertEqual(runner.calls, [])

    def test_a_timed_out_warm_up_can_continue_without_making_a_second_conversation(self):
        self.build_new(status="CASCADE_RUN_STATUS_RUNNING", answered=False)
        self.hub()
        runner = self.agentapi(stdout=json.dumps(
            {"response": {"newConversation": {"conversationId": "new-1"}}}))
        rid = self.submit()
        with patch.object(antigravity, "NEW_WAIT_SECONDS", 0.0):
            self.service._run(rid)
        status = self.service.status(rid)
        self.assertEqual((status["state"], status["id"]), ("failed", "new-1"))
        self.assertTrue(status["not_submitted"])
        self.build_new(status="CASCADE_RUN_STATUS_IDLE", answered=True)
        with patch("new_conversations.threading.Thread"):
            self.service.retry(rid)
        self.service._run(rid)
        self.assertEqual(self.service.status(rid)["state"], "accepted")
        self.assertEqual(len(runner.calls), 1)

    def test_a_folder_outside_the_projects_is_refused_at_submit(self):
        rid = self.service.create_draft()["request_id"]
        body = {"request_id": rid, "app": "antigravity", "folder": str(self.home / "别处"),
                "text": "你好", "attachments": [], "references": []}
        with patch("new_conversations.threading.Thread"):
            with self.assertRaises(chats.ChatError):
                self.service.submit(body)
        self.assertEqual(self.service._read(rid)[0], "draft")

    def test_the_sheet_lists_only_antigravity_projects(self):
        self.assertEqual([row["name"] for row in self.service.folders("antigravity")],
                         ["Personal", "Work"])

    def test_invalid_new_media_and_skill_leave_the_draft_intact(self):
        agent = antigravity.AGENT()
        agent.validate_new_references([{"kind": kind} for kind in ("chat", "file", "folder")])
        with self.assertRaisesRegex(chats.ChatError, "不能用技能"):
            self.submit(references=[{"kind": "skill"}])
        rid = self.service.create_draft()["request_id"]
        ids = [self.service.upload(rid, name, fake.picture("PNG"))["id"]
               for name in ("good.png", "broken.png")]
        image = self.bridge.attachment(ids[-1], "new:" + rid)
        Path(image["path"]).write_bytes(b"broken")
        with self.assertRaisesRegex(chats.ChatError, "broken"):
            self.service.submit({"request_id":rid, "app":"antigravity", "folder":str(self.personal),
                                 "text":"检查图片", "attachments":ids})
        self.assertEqual(self.service._read(rid)[0], "draft")

    def test_model_catalog_intersection_cache_and_read_errors(self):
        calls = model_replies()
        with patch.object(antigravity, "_rpc", side_effect=lambda method, body: calls[method]) as rpc:
            rows, variants, note = antigravity._model_catalog()
            self.assertEqual(note, "")
            self.assertEqual(rows, [
                {"id":"sample", "label":"Sample", "efforts":[{"id":"high","label":"Strong"},
                 {"id":"low","label":"Light"}], "default_effort":"high"},
                {"id":"plain","label":"Plain","efforts":[],"default_effort":None},
                {"id":"other","label":"Other","efforts":[{"id":"medium","label":"Medium"}],
                 "default_effort":"medium"}])
            self.assertEqual(variants["sample","high"], ("sample-high","A"))
            self.assertEqual(antigravity._model_catalog()[0], rows)
            self.assertEqual(rpc.call_count, 2)
        for method in calls:
            antigravity.reset()
            def missing(which, body):
                if which == method:
                    raise antigravity.ControlError("模拟读取失败")
                return calls[which]
            with patch.object(antigravity, "_rpc", side_effect=missing):
                models, _, note = antigravity._model_catalog()
                self.assertEqual(models, [])
                self.assertIn("模拟读取失败", note)

    def test_desktop_picker_and_new_conversation_use_the_same_model(self):
        self.build_new()
        self.hub()
        runner = self.agentapi(stdout=json.dumps({"response":{"newConversation":{"conversationId":"new-1"}}}))
        state = fake.data_root(self.home) / "antigravity_state.pbtxt"
        state.write_text("last_selected_agent_model:  B\n", encoding="utf-8")
        replies = model_replies()
        replies["GetPermissionSettings"] = {}
        with patch.object(antigravity, "_rpc", side_effect=lambda method, body: replies[method]):
            options = antigravity.AGENT().new_options(None)
        self.assertEqual((options["default_model_label"], options["default_effort_label"]), ("Sample", "Light"))
        self.assertEqual(antigravity._new_model_args({"model":"plain"}), ["--model=plain"])
        rid = self.submit(projectless=True)
        self.service._run(rid)
        self.assertEqual(self.service.status(rid)["state"], "accepted")
        self.assertIn("--model=sample-low", runner.calls[0]["args"])
        state.write_text("last_selected_agent_model:  unknown\n", encoding="utf-8")
        self.assertEqual(antigravity._new_model_args(None), [])
        self.assertNotIn("default_model_id", antigravity.AGENT().new_options(None))

    def test_old_model_settings_and_confirmed_permission_reach_creation(self):
        self.build_new()
        hub = self.hub()
        runner = self.agentapi(stdout=json.dumps({"response":{"newConversation":{"conversationId":"new-1"}}}))
        original = antigravity._rpc
        replies = model_replies()
        def rpc(method, body, **kw):
            if method in replies:
                return replies[method]
            return original(method, body, **kw)
        with patch.object(antigravity, "_rpc", side_effect=rpc):
            for permission in ("unknown", "turbo"):
                with self.assertRaises(chats.ChatError):
                    self.submit(permission=permission)
            rid = self.submit(settings={"model":"sample","effort":None},permission="turbo",permission_confirmed=True)
            self.service._run(rid)
        self.assertEqual(self.service.status(rid)["state"], "accepted")
        self.assertIn("--model=sample-high", runner.calls[0]["args"])
        methods = [row["method"] for row in hub.requests]
        self.assertLess(methods.index("UpdateConversationAnnotations"), methods.index("SendUserCascadeMessage"))

    def test_new_picture_and_compiled_reference_are_sent_together(self):
        self.build_new()
        hub = self.hub()
        self.agentapi(stdout=json.dumps({"response":{"newConversation":{"conversationId":"new-1"}}}))
        rid = self.service.create_draft()["request_id"]
        picture = self.service.upload(rid, "sample.png", fake.picture("PNG"))
        ref = {"kind":"file","id":"sample","app":"antigravity"}
        self.service.references.files = Mock()
        self.service.references.files.resolve.return_value = {"kind":"file", "path":"X:/fixtures/sample.txt",
                                                             "size":12, "type":"text", "from_phone":False}
        with patch("new_conversations.threading.Thread"):
            self.service.submit({"request_id":rid, "app":"antigravity", "text":"检查附件",
                                 "folder":str(self.personal), "attachments":[picture["id"]], "references":[ref]})
        self.service._run(rid)
        self.assertEqual(self.service.status(rid)["state"], "accepted")
        body = hub.calls("SendUserCascadeMessage")[-1]["body"]
        self.assertIn("sample.txt",body["items"][0]["text"])
        self.assertEqual(body["media"][0]["mimeType"],"image/png")

    def test_first_permission_failure_keeps_first_message_unsent(self):
        self.build_new()
        hub = self.hub()
        hub.fail = "UpdateConversationAnnotations"
        self.agentapi(stdout=json.dumps({"response":{"newConversation":{"conversationId":"new-1"}}}))
        rid = self.submit(permission="auto")
        self.service._run(rid)
        status = self.service.status(rid)
        self.assertTrue(status["not_submitted"])
        self.assertIn("权限没设上，首条消息未发送", status["message"])
        self.assertFalse(hub.calls("SendUserCascadeMessage"))


def model_replies():
    entries = [("A","sample-high","Sample (Strong)"),("B","sample-low","Sample (Light)"),
               ("C","plain","Plain"),("D","other-medium","Other (Medium)")]
    configs = [{"modelOrAlias":{"model":enum}, "label":label} for enum, _, label in entries]
    available = {key:{"model":enum,"displayName":label} for enum, key, label in entries}
    return {"GetCascadeModelConfigData":{"clientModelConfigs":configs + [{"modelOrAlias":{"model":"missing"}}]},
            "GetAvailableModels":{"response":{"models":{**available,"hidden":{"model":"H"}}}}}


class LiveChoiceTests(Base):
    def setUp(self):
        super().setUp()
        self.build([fake.row("a"), fake.row("b")], transcripts={"a":[
            fake.record(1, "PLANNER_RESPONSE","MODEL",model="B")]})
        self.agent = antigravity.AGENT()
        self.handler = FakeUploadHandler(None, tid="a")
        self.enterContext(patch.object(antigravity, "_hub", return_value={"fake":True}))
        self.replies = model_replies()
        self.replies["GetCascadeTrajectory"] = {"trajectory": {"executorMetadatas": [
            {"cascadeConfig": {"toolConfig": {"tools": ["test"]}, "plannerConfig": {"existing": True}}}]}}
        self.rpc = self.enterContext(patch.object(antigravity,"_rpc",
            side_effect=lambda method, body, **kw: self.replies.get(method, {})))

    def test_live_switch_and_effortless_model(self):
        self.assertTrue(antigravity.LIVE_MODEL_SWITCH)
        self.agent.http_get(self.handler, "choices")
        code, choices = self.handler.sent[-1]
        self.assertEqual(code, 200)
        self.assertIn("model", choices)
        self.assertEqual([o["value"] for o in choices["permission"]["options"]], ["turbo", "auto"])
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": "plain"})
        self.assertEqual(self.handler.sent[-1][1]["message"], "已切换为 Plain，下一条消息起生效")
        antigravity._send_user_message("a", "测试")
        self.assertEqual(self.rpc.call_args.args[1]["cascadeConfig"]["plannerConfig"],
                         {"existing": True, "planModel": "C", "requestedModel": {"model": "C"}, "modelName": "plain"})
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": ""})
        antigravity._send_user_message("a", "测试")
        self.assertNotIn("cascadeConfig", self.rpc.call_args.args[1])

    def test_recorded_and_persisted_choices_apply_only_to_the_selected_chat(self):
        self.agent.http_get(self.handler, "choices")
        code, choices = self.handler.sent[-1]
        annotation = antigravity._annotations_path("a")
        annotation.parent.mkdir(exist_ok=True, parents=True)
        annotation.write_text("permission_preset: AGENT_PERMISSION_PRESET_AUTO", encoding="utf-8")
        self.agent.http_get(self.handler, "choices")
        self.assertEqual(self.handler.sent[-1][1]["permission"]["current"], "auto")
        self.assertEqual(code, 200)
        model = choices["model"]
        self.assertEqual(model["current"], "")
        self.assertIsNone(model["effort"])
        self.assertIs(model["overridden"], False)
        self.assertEqual((model["detected"], model["detected_effort"]), ("sample", "low"))
        self.agent.http_post(self.handler,"choose", {"id":"a","kind":"model","value":"sample","effort":"high"})
        model = self.handler.sent[-1][1]["choices"]["model"]
        self.assertEqual((model["current"], model["effort"]), ("sample", "high"))
        self.assertIs(model["overridden"], True)
        self.assertEqual((model["detected"], model["detected_effort"]), ("sample", "high"))
        self.assertEqual(self.handler.sent[-1][1]["message"], "已切换为 Sample (Strong)，下一条消息起生效")
        antigravity.reset()
        antigravity._send_user_message("a","测试")
        self.assertEqual(self.rpc.call_args.args[1]["cascadeConfig"], {
            "toolConfig": {"tools": ["test"]},
            "plannerConfig": {"existing": True, "planModel": "A", "requestedModel": {"model": "A"},
                              "modelName": "sample-high"}})
        self.assertNotIn("configOverrides", self.rpc.call_args.args[1])
        antigravity._send_user_message("b", "测试")
        self.assertNotIn("cascadeConfig", self.rpc.call_args.args[1])

    def test_inherited_model_label_and_options(self):
        model = self.agent._choices("a")["model"]
        self.assertEqual(model["current_label"], "Sample (Light)")
        self.assertEqual(model["options"], antigravity._model_catalog()[0])

    def test_trajectory_current_model_without_transcript(self):
        for metadata, expected in [
            ({"generatorMetadata": [{"chatModel": {"model": "B"}}]}, "low"),
            ({"executorMetadatas": [{"cascadeConfig": {"plannerConfig": {"planModel": "A"}}}]}, "high"),
        ]:
            antigravity.reset()
            self.replies["GetCascadeTrajectory"] = {"trajectory": metadata}
            model = self.agent._choices("b")["model"]
            self.assertEqual(model["current"], "")
            self.assertEqual((model["detected"], model["detected_effort"]), ("sample", expected))

        # Every send with a model override reads the settings again, through the light call and never the whole trajectory.
        antigravity.reset()
        self.replies["GetCascadeTrajectoryExecutorMetadatas"] = {"executorMetadata": [
            {"cascadeConfig": {"toolConfig": {"tools": ["fast_meta"]}, "plannerConfig": {"existing": True}}}]}
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": "sample", "effort": "high"})
        self.rpc.reset_mock()
        antigravity._send_user_message("a", "第一条")
        antigravity._send_user_message("a", "第二条")
        methods = [c.args[0] for c in self.rpc.call_args_list]
        self.assertEqual(methods.count("GetCascadeTrajectory"), 0)
        self.assertEqual(methods.count("GetCascadeTrajectoryExecutorMetadatas"), 2)
        self.assertEqual(methods.count("SendUserCascadeMessage"), 2)
        self.replies.pop("GetCascadeTrajectoryExecutorMetadatas", None)

    def test_the_default_row_puts_the_conversation_back_on_the_computers_setting(self):
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "permission", "value": ""})
        code, reply = self.handler.sent[-1]
        self.assertEqual(code, 200)
        body = self.rpc.call_args_list[[c.args[0] for c in self.rpc.call_args_list].index("UpdateConversationAnnotations")].args[1]
        self.assertEqual(body["annotations"]["permissionPreset"], antigravity.UNSPECIFIED)
        self.assertEqual(reply["choices"]["permission"]["current"], "")
        self.assertIn("跟电脑上的设置", reply["message"])

    def test_invalid_choices_confirmation_and_unavailable_targets(self):
        for kind,value,effort in [("model","missing",""),("model","sample","invalid"),
                                  ("permission","turbo",""),("permission","missing","")]:
            self.agent.http_post(self.handler,"choose",dict(id="a",kind=kind,value=value,effort=effort))
            self.assertEqual(self.handler.sent[-1][0],400)
        self.agent.http_post(self.handler,"choose",dict(id="a",kind="permission",value="turbo",confirmed=True))
        self.assertEqual(self.handler.sent[-1][1]["choices"]["permission"]["current"],"turbo")
        with patch.object(antigravity,"_hub",return_value=None):
            self.agent.http_get(self.handler,"choices")
            self.assertEqual(self.handler.sent[-1][0],409)
        with patch.object(antigravity,"_is_child",return_value=True):
            self.agent.http_post(self.handler,"choose",dict(id="a",kind="permission",value="auto"))
            self.assertEqual(self.handler.sent[-1][0],409)
        # The request-review preset behaved like auto in the 12-04 live check and is not offered.
        self.agent.http_post(self.handler,"choose",dict(id="a",kind="permission",value="review"))
        self.assertEqual(self.handler.sent[-1][0],400)


LIGHT, WHOLE, SEND = "GetCascadeTrajectoryExecutorMetadatas", "GetCascadeTrajectory", "SendUserCascadeMessage"


def run_config(preset, policy, tag, tools):
    """One run's settings: the three permission items, and a few other items that must be copied as they are."""
    return {"executorConfig": {"commandAssessorConfig": {"activeTags": [tag], "policyGuardianConfig": {"keep": True}}},
            "plannerConfig": {"existing": True, "toolConfig": {
                "permissionConfig": {"effectivePermissionPreset": preset},
                "runCommand": {"autoCommandConfig": {"autoExecutionPolicy": policy, "systemAllowlist": ["cd"]}}},
                "declarativeMixinConfig": {"tools": tools}}}


TURBO_RUN = run_config("AGENT_PERMISSION_PRESET_TURBO", "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER", "jetski_mode_turbo", ["t1"])
REVIEW_RUN = run_config("AGENT_PERMISSION_PRESET_REQUEST_REVIEW", "CASCADE_COMMANDS_AUTO_EXECUTION_OFF",
                        "jetski_mode_request_review", ["t1", "t2"])


class ModelConfigTests(Base):
    def setUp(self):
        super().setUp()
        self.build([fake.row("a"), fake.row("b")], transcripts={"a": [
            fake.record(1, "PLANNER_RESPONSE", "MODEL", model="B")]})
        self.agent = antigravity.AGENT()
        self.handler = FakeUploadHandler(None, tid="a")
        self.enterContext(patch.object(antigravity, "_hub", return_value={"fake": True}))
        self.replies = model_replies()
        self.failing = set()
        self.clock = {"t": 1000.0}
        self.enterContext(patch.object(antigravity, "_now", lambda: self.clock["t"]))

        def rpc(method, body, **kwargs):
            if method in self.failing:
                raise antigravity.ControlError("boom", 502)
            return copy.deepcopy(self.replies.get(method, {}))

        self.rpc = self.enterContext(patch.object(antigravity, "_rpc", side_effect=rpc))
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": "sample", "effort": "high"})
        self.rpc.reset_mock()

    def methods(self):
        return [call.args[0] for call in self.rpc.call_args_list]

    def sent(self):
        return [call.args[1] for call in self.rpc.call_args_list if call.args[0] == SEND]

    def test_every_send_reads_again_and_uses_the_newest_run(self):
        self.replies[LIGHT] = {"executorMetadata": [{"cascadeConfig": TURBO_RUN}]}
        antigravity._send_user_message("a", "一")
        self.replies[LIGHT]["executorMetadata"].append({"cascadeConfig": REVIEW_RUN})
        antigravity._send_user_message("a", "二")
        self.assertEqual(self.methods().count(LIGHT), 2)
        self.assertEqual(self.methods().count(WHOLE), 0)
        self.assertEqual(self.sent()[1]["cascadeConfig"]["plannerConfig"]["declarativeMixinConfig"]["tools"], ["t1", "t2"])

    def test_permission_items_are_left_out_and_the_rest_is_copied(self):
        self.replies[LIGHT] = {"executorMetadata": [{"cascadeConfig": TURBO_RUN}]}
        antigravity._send_user_message("a", "一")
        self.assertEqual(self.sent()[0]["cascadeConfig"], {
            "executorConfig": {"commandAssessorConfig": {"policyGuardianConfig": {"keep": True}}},
            "plannerConfig": {"existing": True,
                              "toolConfig": {"runCommand": {"autoCommandConfig": {"systemAllowlist": ["cd"]}}},
                              "declarativeMixinConfig": {"tools": ["t1"]},
                              "planModel": "A", "requestedModel": {"model": "A"}, "modelName": "sample-high"}})
        self.assertEqual(antigravity._TRAJECTORY_META_CACHE["a"]["config"], TURBO_RUN)

    def test_a_failed_read_uses_settings_read_less_than_60_seconds_ago(self):
        self.replies[LIGHT] = {"executorMetadata": [{"cascadeConfig": TURBO_RUN}]}
        antigravity._send_user_message("a", "一")
        self.failing = {LIGHT, WHOLE}
        for stamp, message in [(1030, "二"), (1059, "三")]:
            self.clock["t"] = stamp
            antigravity._send_user_message("a", message)
            self.assertEqual(self.sent()[-1]["cascadeConfig"], self.sent()[0]["cascadeConfig"])
        self.clock["t"] = 1060
        with self.assertRaises(antigravity.ControlError) as error:
            antigravity._send_user_message("a", "四")
        self.assertEqual(str(error.exception), antigravity.MODEL_CONFIG_UNREAD)
        self.assertEqual(error.exception.status, 409)
        self.assertEqual(len(self.sent()), 3)

    def test_a_failed_read_is_not_remembered_as_empty_settings(self):
        self.failing = {LIGHT, WHOLE}
        with self.assertRaises(antigravity.ControlError):
            antigravity._send_user_message("a", "一")
        self.assertEqual(self.sent(), [])
        self.failing.clear()
        self.replies[LIGHT] = {"executorMetadata": [{"cascadeConfig": TURBO_RUN}]}
        antigravity._send_user_message("a", "二")
        self.assertEqual(self.sent()[0]["cascadeConfig"]["plannerConfig"]["declarativeMixinConfig"]["tools"], ["t1"])

    def test_empty_settings_from_the_app_count_as_unread(self):
        self.replies[LIGHT] = {"executorMetadata": [{"cascadeConfig": {}}]}
        self.replies[WHOLE] = {"trajectory": {"executorMetadatas": [{"cascadeConfig": {}}]}}
        with self.assertRaises(antigravity.ControlError):
            antigravity._send_user_message("a", "一")
        self.assertEqual(self.sent(), [])

    def test_the_whole_trajectory_is_the_second_source(self):
        self.replies[WHOLE] = {"trajectory": {"executorMetadatas": [{"cascadeConfig": REVIEW_RUN}]}}
        antigravity._send_user_message("a", "一")
        self.assertEqual(self.methods()[:2], [LIGHT, WHOLE])
        self.assertEqual(self.sent()[0]["cascadeConfig"]["plannerConfig"]["declarativeMixinConfig"]["tools"], ["t1", "t2"])

    def test_a_conversation_without_a_pick_reads_nothing(self):
        antigravity._send_user_message("b", "一")
        self.assertEqual(self.methods(), [SEND])
        self.assertNotIn("cascadeConfig", self.sent()[0])

    def test_with_the_switch_off_nothing_is_read_or_carried(self):
        with patch.object(antigravity, "LIVE_MODEL_SWITCH", False):
            antigravity._send_user_message("a", "一")
            self.assertNotIn("model", self.agent._choices("a"))
            self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": "plain"})
        self.assertEqual(self.methods(), [SEND])
        self.assertNotIn("cascadeConfig", self.sent()[0])
        self.assertEqual(self.handler.sent[-1], (400, {"error": "设置选项无效"}))

    def test_the_pick_is_written_by_column_name(self):
        db = antigravity._delivery_db()
        self.addCleanup(db.close)
        db.execute("ALTER TABLE model_choices ADD COLUMN note TEXT")
        db.commit()
        db.close()
        self.agent.http_post(self.handler, "choose", {"id": "a", "kind": "model", "value": "plain"})
        self.assertEqual(self.handler.sent[-1][0], 200, self.handler.sent[-1])
        db = antigravity._delivery_db()
        self.addCleanup(db.close)
        row = db.execute("SELECT tid, model, effort, enum FROM model_choices WHERE tid='a'").fetchone()
        self.assertEqual(tuple(row), ("a", "plain", "", "C"))


class PictureTests(ControlBase):
    def setUp(self) -> None:
        super().setUp()
        self.build([fake.row("a", status="CASCADE_RUN_STATUS_IDLE")])
        self.app_hub = self.hub()
        self.codex = codex_control.Bridge()
        self.codex.data_root = self.home / "attachments"
        self.codex.data_root.mkdir()
        self.addCleanup(self.codex.close)
        self.handler = SimpleNamespace(server=SimpleNamespace(codex=self.codex), sent=[])
        self.handler._json = lambda obj, status=200: self.handler.sent.append((status, obj))

    def store(self, raw: bytes, name: str = "图.png") -> dict:
        return antigravity.AGENT()._upload_for_chat(self.handler, "a", name, raw)

    def test_an_oversized_upload_is_400(self):
        handler = FakeUploadHandler(self.codex, raw=b"", size=antigravity.MAX_PICTURE_BYTES + 1)
        antigravity.AGENT().http_upload(handler)
        self.assertEqual(handler.sent[-1][0], 400)
        self.assertIn("20 MB", handler.sent[-1][1]["error"])
        self.assertTrue(handler.close_connection)

    def test_a_normal_upload_goes_through_the_unified_address(self):
        raw = fake.picture("PNG", 4, 6)
        handler = FakeUploadHandler(self.codex, raw=raw)
        antigravity.AGENT().http_upload(handler)
        self.assertEqual(handler.sent[-1][0], 200)
        self.assertEqual((handler.sent[-1][1]["width"], handler.sent[-1][1]["height"]), (4, 6))

    def test_a_first_message_picture_goes_to_the_shared_draft_store(self):
        # new_attachments: the phone uploads with draft=<request id> before the conversation exists.
        raw = fake.picture("PNG", 4, 6)
        handler = FakeUploadHandler(self.codex, raw=raw, draft=True)
        calls = []
        handler.server.new_chats = SimpleNamespace(upload=lambda rid, name, data: calls.append((rid, name, len(data))) or {"id": "d1"})
        antigravity.AGENT().http_upload(handler)
        self.assertEqual(handler.sent[-1], (200, {"id": "d1"}))
        self.assertEqual(calls, [("1", "图.png", len(raw))])
        handler = FakeUploadHandler(self.codex, raw=raw, draft=True)
        antigravity.AGENT().http_upload(handler)
        self.assertEqual(handler.sent[-1][0], 409)

    def test_a_good_png_and_jpeg_are_stored_as_png(self):
        for fmt in ("PNG", "JPEG"):
            with self.subTest(fmt=fmt):
                meta = self.store(fake.picture(fmt, 5, 7), "图." + fmt.lower())
                stored = (self.codex.data_root / meta["id"] / "image.png").read_bytes()
                self.assertTrue(stored.startswith(b"\x89PNG\r\n\x1a\n"))
                self.assertEqual((meta["width"], meta["height"]), (5, 7))

    def test_a_heic_photo_is_accepted_by_the_shared_uploader(self):
        from PIL import Image
        import pillow_heif
        pillow_heif.register_heif_opener()
        buffer = io.BytesIO()
        Image.new("RGB", (5, 7), (10, 20, 30)).save(buffer, format="HEIF")
        meta = self.store(buffer.getvalue(), "照片.heic")
        self.assertTrue((self.codex.data_root / meta["id"] / "image.png").is_file())

    def test_a_bad_picture_is_refused_before_it_is_stored(self):
        for raw in (b"", b"not a picture at all", b"\x89PNG\r\n\x1a\nbroken"):
            with self.subTest(raw=raw[:12]):
                with self.assertRaises((antigravity.ControlError, codex_control.ControlError,
                                        chats.ChatError)) as caught:
                    self.store(raw, "坏图.png")
                self.assertIn(getattr(caught.exception, "status", 400), (400, 413))
        self.assertEqual([path for path in self.codex.data_root.iterdir() if path.is_dir()], [])

    def test_a_gif_is_refused_like_the_other_assistants(self):
        with self.assertRaises(codex_control.ControlError) as caught:
            self.store(fake.picture("GIF"), "动图.gif")
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("GIF", str(caught.exception))

    def test_a_picture_for_an_unknown_conversation_is_refused(self):
        with self.assertRaises(chats.ChatError):
            antigravity.AGENT()._upload_for_chat(self.handler, "nope", "图.png", fake.picture("PNG"))

    def test_an_oversized_picture_is_refused(self):
        big = b"\x89PNG\r\n\x1a\n" + b"0" * (antigravity.MAX_PICTURE_BYTES + 1)
        with self.assertRaises((antigravity.ControlError, codex_control.ControlError)) as caught:
            self.store(big, "太大.png")
        self.assertIn(getattr(caught.exception, "status", 400), (400, 413))
        self.assertIn("20 MB", str(caught.exception))

    def test_a_picture_message_sends_inline_png_data(self):
        first = self.store(fake.picture("PNG", 3, 4))
        second = self.store(fake.picture("JPEG", 5, 6))
        self.handler.sent.clear()
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "看看这两张", "attachments": [first["id"], second["id"]]})
        self.assertEqual(self.handler.sent[0][0], 200)
        body = self.app_hub.calls("SendUserCascadeMessage")[-1]["body"]
        self.assertEqual(body["items"], [{"text": "看看这两张"}])
        self.assertEqual(len(body["media"]), 2)
        for item in body["media"]:
            self.assertEqual(item["mimeType"], "image/png")
            self.assertTrue(base64.b64decode(item["inlineData"]).startswith(b"\x89PNG\r\n\x1a\n"))

    def send_file(self, **extras):
        ref = {"kind": "file", "app": "antigravity", "id": "sample", "upload": "sample-upload"}
        files = Mock()
        files.resolve.return_value = {"kind": "file", "path": "X:/fixtures/sample.txt",
                                      "type": "text", "size": 12, "from_phone": True}
        self.handler.server.references = References(None, home=self.home, files=files)
        antigravity.AGENT().http_send(self.handler, {"id": "a", "references": [ref], **extras})
        self.assertEqual(self.handler.sent[-1][0], 200)
        files.mark_used.assert_called_once_with(["sample-upload"])
        return self.app_hub.calls("SendUserCascadeMessage")[-1]["body"]

    def test_file_only_message_can_be_confirmed_from_its_composed_text(self):
        self.transcript_path("a").parent.mkdir(parents=True, exist_ok=True)
        text = self.send_file()["items"][0]["text"]
        self.assertTrue(text.startswith("请查看附带的文件。\n\n"))
        self.assertIn("X:/fixtures/sample.txt", text)
        agent = antigravity.AGENT()
        self.assertFalse(agent.check("a")["delivered"])
        self.append_user_input(text)
        self.assertTrue(agent.check("a")["delivered"])

    def test_file_description_follows_the_original_text(self):
        text = self.send_file(text="测试正文")["items"][0]["text"]
        self.assertTrue(text.startswith("测试正文\n\n附带的文件"))
        self.assertIn("X:/fixtures/sample.txt", text)

    def test_picture_and_file_are_sent_together(self):
        picture = self.store(fake.picture("PNG"))
        body = self.send_file(attachments=[picture["id"]])
        self.assertEqual(len(body["media"]), 1)
        self.assertEqual(body["media"][0]["mimeType"], "image/png")
        self.assertIn("X:/fixtures/sample.txt", body["items"][0]["text"])

    def test_invalid_references_are_refused_before_composing(self):
        self.handler.server.references = Mock()
        for refs in ([{"kind": "skill"}], None, {}, [None]):
            with self.subTest(refs=refs):
                antigravity.AGENT().http_send(self.handler, {"id": "a", "text": "测试", "references": refs})
                self.assertEqual(self.handler.sent[-1], (400, {
                    "error": "Antigravity 不能用技能，只能引用对话、附文件", "not_submitted": True}))
        self.handler.server.references.compose.assert_not_called()
        self.assertEqual(self.app_hub.requests, [])

    def test_missing_references_service_stops_the_send(self):
        antigravity.AGENT().http_send(self.handler, {"id": "a", "references": [{"kind": "file"}]})
        self.assertEqual(self.handler.sent[-1], (503, {"error": "引用服务暂不可用", "not_submitted": True}))
        self.assertEqual(self.app_hub.requests, [])

    def test_composition_error_stops_the_send(self):
        self.handler.server.references = References(None, home=self.home)
        antigravity.AGENT().http_send(self.handler, {"id": "a", "references": [{"kind": "file"}]})
        self.assertEqual(self.handler.sent[-1], (400, {"error": "引用无效或重复，请重新选择", "not_submitted": True}))
        self.assertEqual(self.app_hub.requests, [])

    def test_one_bad_picture_stops_the_whole_message(self):
        good = self.store(fake.picture("PNG"))
        broken = "b" * 32
        folder = self.codex.data_root / broken
        folder.mkdir(parents=True)
        (folder / "image.png").write_bytes(b"this is not a picture")
        self.codex._write_meta({"id": broken, "thread": "a", "app": "antigravity", "name": "坏图",
                                "file": "image.png", "original_size": 22, "width": 1, "height": 1,
                                "created": time.time(), "used": False})
        before = len(self.app_hub.calls("SendUserCascadeMessage"))
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "看看", "attachments": [good["id"], broken]})
        self.assertEqual(self.handler.sent[-1][0], 400)
        self.assertIn(antigravity.BAD_PICTURE, self.handler.sent[-1][1]["error"])
        self.assertEqual(len(self.app_hub.calls("SendUserCascadeMessage")), before)

    def test_more_than_five_pictures_are_refused(self):
        ids = []
        for _index in range(5):
            ids.append(self.store(fake.picture("PNG"))["id"])
        before = len(self.app_hub.calls("SendUserCascadeMessage"))
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "六张", "attachments": ids + ["c" * 32]})
        self.assertEqual(self.handler.sent[-1][0], 400)
        self.assertIn("最多发 5 张", self.handler.sent[-1][1]["error"])
        self.assertEqual(len(self.app_hub.calls("SendUserCascadeMessage")), before)

    def test_a_file_that_only_looks_like_a_png_is_refused_before_anything_is_sent(self):
        good = self.store(fake.picture("PNG"))
        broken = b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\x0dIHDR" + (2).to_bytes(4, "big") + (2).to_bytes(4, "big") \
            + b"\x08\x02\x00\x00\x00" + b"garbage" * 20
        (self.codex.data_root / good["id"] / "image.png").write_bytes(broken)
        before = len(self.app_hub.calls("SendUserCascadeMessage"))
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "坏图", "attachments": [good["id"]]})
        self.assertEqual(self.handler.sent[-1][0], 400)
        self.assertIn(antigravity.BAD_PICTURE, self.handler.sent[-1][1]["error"])
        self.assertEqual(len(self.app_hub.calls("SendUserCascadeMessage")), before)
        self.assertEqual(self.app_hub.requests, [])

    def test_a_png_with_a_broken_chunk_is_a_chinese_bad_picture(self):
        good = self.store(fake.picture("PNG"))
        raw = bytearray(fake.picture("PNG"))
        at = raw.find(b"IDAT")
        self.assertGreater(at, 0)
        raw[at + 8] ^= 0xFF  # the compressed image data no longer decodes
        (self.codex.data_root / good["id"] / "image.png").write_bytes(bytes(raw))
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "坏块", "attachments": [good["id"]]})
        self.assertEqual(self.handler.sent[-1][0], 400)
        self.assertIn("这张图片打不开", self.handler.sent[-1][1]["error"])
        self.assertEqual(self.app_hub.requests, [])

    def test_a_big_picture_is_sent_as_a_smaller_jpeg(self):
        from PIL import Image
        noise = Image.effect_noise((3200, 2400), 60).convert("RGB")
        buffer = io.BytesIO()
        noise.save(buffer, format="PNG")
        meta = self.store(buffer.getvalue(), "大图.png")
        stored_size = (self.codex.data_root / meta["id"] / "image.png").stat().st_size
        self.handler.sent.clear()
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "大图", "attachments": [meta["id"]]})
        self.assertEqual(self.handler.sent[0][0], 200)
        item = self.app_hub.calls("SendUserCascadeMessage")[-1]["body"]["media"][0]
        raw = base64.b64decode(item["inlineData"])
        self.assertEqual(item["mimeType"], "image/jpeg")
        self.assertEqual(antigravity.picture_info(raw), ("image/jpeg", 3072, 2304))
        self.assertLess(len(raw), stored_size)

    def test_a_phone_media_field_is_never_sent(self):
        antigravity.AGENT().http_send(self.handler, {
            "id": "a", "text": "没有附件",
            "media": [{"mimeType": "image/png", "inlineData": "AAAA"}]})
        self.assertEqual(self.handler.sent[0][0], 200)
        self.assertNotIn("media", self.app_hub.calls("SendUserCascadeMessage")[-1]["body"])

    def test_picture_info_reads_each_header(self):
        png = fake.picture("PNG", 11, 13)
        jpeg = fake.picture("JPEG", 17, 19)
        gif = fake.picture("GIF", 21, 23)
        webp = fake.picture("WEBP", 25, 27)
        self.assertEqual(antigravity.picture_info(png), ("image/png", 11, 13))
        self.assertEqual(antigravity.picture_info(jpeg), ("image/jpeg", 17, 19))
        self.assertEqual(antigravity.picture_info(gif), ("image/gif", 21, 23))
        self.assertEqual(antigravity.picture_info(webp), ("image/webp", 25, 27))


class OptionCacheTests(Base):
    """Model catalog and permission label caches, background refreshes and startup warm-up."""

    def test_model_catalog_is_kept_and_refreshed_behind(self):
        clock = {"t": 1000.0}
        counts = {"GetCascadeModelConfigData": 0, "GetAvailableModels": 0}
        allow_refresh = threading.Event()
        replies = model_replies()

        def fake_rpc(method, body, **kw):
            counts[method] = counts.get(method, 0) + 1
            if method == "GetCascadeModelConfigData" and counts[method] == 2:
                allow_refresh.wait(5)
                updated = json.loads(json.dumps(replies[method]))
                updated["clientModelConfigs"][0]["label"] = "Sample v2 (Strong)"
                return updated
            return replies[method]

        with patch.object(antigravity, "_rpc", side_effect=fake_rpc), \
             patch.object(antigravity, "_now", lambda: clock["t"]):
            first = antigravity._model_catalog()
            self.assertEqual(counts["GetCascadeModelConfigData"], 1)

            clock["t"] += 300
            self.assertEqual(antigravity._model_catalog(), first)
            self.assertEqual(counts["GetCascadeModelConfigData"], 1)

            clock["t"] += 400  # 700s since first read: stale, return old now and refresh in background
            stale = antigravity._model_catalog()
            self.assertEqual(stale, first)
            refresh_thread = antigravity._LAST_REFRESH
            self.assertIsNotNone(refresh_thread)
            self.assertEqual(refresh_thread.name, "antigravity-models")
            allow_refresh.set()
            refresh_thread.join(5)
            self.assertEqual(counts["GetCascadeModelConfigData"], 2)
            self.assertEqual(antigravity._model_catalog()[0][0]["label"], "Sample v2")

            clock["t"] += 90000
            antigravity._model_catalog()
            self.assertEqual(counts["GetCascadeModelConfigData"], 3)

    def test_permission_label_is_kept_and_refreshed_behind(self):
        clock = {"t": 1000.0}
        counts = {"GetPermissionSettings": 0}
        allow_refresh = threading.Event()
        fail_next = {"on": False}

        def fake_rpc(method, body, **kw):
            counts[method] = counts.get(method, 0) + 1
            if fail_next["on"]:
                raise antigravity.ControlError("模拟读取失败")
            if counts[method] == 1:
                return {"response": {"globalPreset": "AGENT_PERMISSION_PRESET_TURBO"}}
            if counts[method] == 2:
                allow_refresh.wait(5)
                return {"response": {"globalPreset": "AGENT_PERMISSION_PRESET_AUTO"}}
            return {"response": {"globalPreset": "AGENT_PERMISSION_PRESET_TURBO"}}

        with patch.object(antigravity, "_rpc", side_effect=fake_rpc), \
             patch.object(antigravity, "_now", lambda: clock["t"]):
            first = antigravity._default_permission_label()
            self.assertEqual(first, "跟电脑上的设置（现在是：全自动）")
            self.assertEqual(counts["GetPermissionSettings"], 1)

            clock["t"] += 30
            self.assertEqual(antigravity._default_permission_label(), first)
            self.assertEqual(counts["GetPermissionSettings"], 1)

            clock["t"] += 70  # 100s since first read: stale, return old now and refresh in background
            stale = antigravity._default_permission_label()
            self.assertEqual(stale, first)
            refresh_thread = antigravity._LAST_REFRESH
            self.assertIsNotNone(refresh_thread)
            self.assertEqual(refresh_thread.name, "antigravity-permission")
            allow_refresh.set()
            refresh_thread.join(5)
            self.assertEqual(counts["GetPermissionSettings"], 2)
            self.assertEqual(antigravity._default_permission_label(), "跟电脑上的设置（现在是：运行命令前问你）")

            clock["t"] += 90000
            refreshed = antigravity._default_permission_label()
            self.assertEqual(counts["GetPermissionSettings"], 3)
            self.assertEqual(refreshed, "跟电脑上的设置（现在是：全自动）")

            fail_next["on"] = True
            clock["t"] += 90000
            self.assertEqual(antigravity._default_permission_label(), "跟电脑上的设置（现在是：全自动）")
            self.assertEqual(counts["GetPermissionSettings"], 4)

    def test_warm_up_reads_both_once(self):
        server = SimpleNamespace(
            machine={"name": "测试电脑", "apps": ["antigravity"], "voice": False},
            cfg={"token": "secret"},
        )
        counts = {"GetCascadeModelConfigData": 0, "GetAvailableModels": 0, "GetPermissionSettings": 0}
        replies = {**model_replies(),
                   "GetPermissionSettings": {"response": {"globalPreset": "AGENT_PERMISSION_PRESET_AUTO"}}}

        def fake_rpc(method, body, **kw):
            counts[method] = counts.get(method, 0) + 1
            return replies[method]

        with patch.object(antigravity, "_rpc", side_effect=fake_rpc):
            antigravity.AntigravityAgent().on_server_init(server)
            for thread in list(threading.enumerate()):
                if thread.name == "antigravity-warm":
                    thread.join(5)
            self.assertEqual(counts["GetCascadeModelConfigData"], 1)
            self.assertEqual(counts["GetAvailableModels"], 1)
            self.assertEqual(counts["GetPermissionSettings"], 1)
            antigravity._model_catalog()
            self.assertEqual(antigravity._default_permission_label(), "跟电脑上的设置（现在是：运行命令前问你）")
            self.assertEqual(counts["GetCascadeModelConfigData"], 1)
            self.assertEqual(counts["GetPermissionSettings"], 1)

        antigravity.reset()
        with patch.object(antigravity, "_rpc", side_effect=antigravity.ControlError("电脑上的 Antigravity 没开", 409)):
            antigravity.AntigravityAgent().on_server_init(server)
            for thread in list(threading.enumerate()):
                if thread.name == "antigravity-warm":
                    thread.join(5)


if __name__ == "__main__":
    unittest.main()
