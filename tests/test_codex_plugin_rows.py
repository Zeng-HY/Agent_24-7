import json
import unittest

import activity_records as activity


def line(kind, payload):
    return json.dumps({"type": kind, "timestamp": "2026-10-23T10:00:00Z", "payload": payload}).encode() + b"\n"


class PluginRowsTest(unittest.TestCase):
    def setUp(self):
        self.context = {}
        self.feed("event_msg", type="task_started", turn_id="t")

    def feed(self, kind, **payload):
        return activity.enrich("codex", line(kind, payload), [], self.context)

    def call(self, title="读取付款页面", server="cua_repl"):
        arguments = {"code": "SECRET_CODE()"}
        if title is not None:
            arguments["title"] = title
        row, = self.feed("response_item", type="function_call", namespace="mcp__" + server,
                         name="js", call_id="c1", arguments=json.dumps(arguments))
        return row

    def finish(self, status="completed"):
        result = {"content": [{"type": "text", "text": "SECRET_RESULT"}], "isError": status == "failed"}
        return self.feed("event_msg", type="item_completed", item={
            "type": "McpToolCall", "id": "c1", "server": "cua_repl", "status": status, "result": result})

    def output(self):
        return self.feed("response_item", type="function_call_output", call_id="c1",
                         output=[{"type": "text", "text": "SECRET_RESULT"}])

    def gmail(self):
        row, = self.feed("event_msg", type="item_completed", item={
            "type": "McpToolCall", "server": "gmail_mail", "tool": "mail_search_inbox_headers",
            "id": "g1", "status": "completed", "arguments": {"from": "a@example.com", "limit": 5}})
        return row

    def test_titled_call_runs_then_completes(self):
        row = self.call()
        self.assertEqual(row["text"], "Chrome 集成 · 读取付款页面")
        self.assertEqual(row["activity_title"], row["text"])
        self.assertEqual(row["source_id"], "mcp:c1")
        self.assertEqual(row["tool_status"], "running")
        self.assertEqual(self.finish(), [])
        self.assertEqual(row["tool_status"], "completed")
        self.assertEqual(self.output(), [])
        self.assertEqual(row["tool_status"], "completed")

    def test_failed_call_stays_failed_after_output(self):
        row = self.call()
        self.assertEqual(self.finish("failed"), [])
        self.assertEqual(row["tool_status"], "failed")
        self.assertEqual(self.output(), [])
        self.assertEqual(row["tool_status"], "failed")

    def test_untitled_call_says_use_plugin(self):
        self.assertEqual(self.call(None)["text"], "使用 Chrome 集成")

    def test_gmail_item_without_call_adds_completed_row(self):
        row = self.gmail()
        self.assertEqual(row["text"], "使用 Gmail")
        self.assertEqual(row["tool_status"], "completed")
        self.assertEqual(row["source_id"], "mcp:g1")

    def test_other_server_uses_its_own_name(self):
        self.assertEqual(self.call("建一个 issue", "github")["text"], "github · 建一个 issue")

    def test_title_is_one_line_and_capped(self):
        text = self.call("  第一行\n\n第二行  " + "长" * 300)["text"]
        self.assertTrue(text.startswith("Chrome 集成 · 第一行 第二行 "))
        self.assertEqual(len(text.split(" · ")[1]), 200)

    def test_running_call_turns_unknown_when_turn_ends(self):
        row = self.call()
        self.feed("event_msg", type="task_complete")
        self.assertEqual(row["tool_status"], "unknown")

    def test_nothing_private_is_published(self):
        row = self.call()
        self.finish()
        self.output()
        for item in (row, self.gmail()):
            public = json.dumps(activity.public_message(item), ensure_ascii=False)
            for private in ("SECRET_CODE", "SECRET_RESULT", "a@example.com"):
                self.assertNotIn(private, public)

    def test_plain_commands_unchanged(self):
        row, = self.feed("response_item", type="function_call", name="exec_command", call_id="e1",
                         arguments=json.dumps({"cmd": "python -m pytest tests -q"}))
        self.assertEqual(row["text"], "运行测试")
        self.assertEqual(row["source_id"], "exec:e1")
        self.assertEqual(self.feed("response_item", type="function_call", name="js", call_id="e2"), [])
