import json
import os
import tempfile
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

import chats
import machines
from agents import antigravity, registry

if __package__:
    from . import antigravity_fixtures as fake
else:
    import antigravity_fixtures as fake


class ClaudeListTimes(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        index = root / "claude-code-sessions"
        self.scope = index / "account" / "org"
        self.scope.mkdir(parents=True)
        projects = root / "projects"
        self.project = projects / "workspace"
        self.project.mkdir(parents=True)
        self.enterContext(patch.object(chats, "claude_index_dirs", return_value=[index]))
        self.enterContext(patch.object(chats, "CLAUDE_PROJECTS", projects))
        self.enterContext(patch.object(chats, "claude_extra_index_sources", []))
        for cache in (chats._index_cache, chats._transcript_cache, chats._record_miss, chats._record_time_cache):
            cache.clear()
            self.addCleanup(cache.clear)

    def session(self, name, updated, record=None, pending=False, lines=()):
        data = {"sessionId": name, "cwd": "workspace", "lastActivityAt": updated}
        if not pending:
            data["cliSessionId"] = name
        (self.scope / f"local_{name}.json").write_text(json.dumps(data), encoding="utf-8")
        if record is not None:
            path = self.project / f"{name}.jsonl"
            path.write_text("".join(json.dumps(line, ensure_ascii=False) + "\n" for line in lines), encoding="utf-8")
            os.utime(path, (record, record))
            return path

    # 12-16 04:27: Claude Desktop updated itself and closed its sessions; each record got lines with no time.
    CLOSED = [{"type": "user", "timestamp": "2026-12-15T10:00:00.000Z", "message": {"content": "hi"}},
              {"type": "assistant", "timestamp": "2026-12-15T10:05:00.500Z", "message": {"content": []}},
              {"type": "api-request", "timestamp": "2026-12-15T10:06:00.000Z"},
              {"type": "last-prompt", "leafUuid": "x", "sessionId": "closed"},
              {"type": "api-request-route", "provider": "p", "sessionId": "closed"},
              {"type": "cost-state", "totalCostUSD": 0, "sessionId": "closed"}]
    LAST_MESSAGE_MS = int(datetime(2026, 12, 15, 10, 5, 0, 500000, timezone.utc).timestamp() * 1000)
    CLOSED_AT = int(datetime(2026, 12, 16, 4, 27, 56, tzinfo=timezone.utc).timestamp())

    def test_lines_without_a_time_after_the_last_message_do_not_move_the_row(self):
        self.session("closed", 1000, self.CLOSED_AT, lines=self.CLOSED)
        self.assertEqual(chats.claude_sessions()[0]["updated"], self.LAST_MESSAGE_MS)

    def test_the_index_time_still_wins_when_it_is_newer_than_the_last_message(self):
        self.session("closed", self.LAST_MESSAGE_MS + 60_000, self.CLOSED_AT, lines=self.CLOSED)
        self.assertEqual(chats.claude_sessions()[0]["updated"], self.LAST_MESSAGE_MS + 60_000)

    def test_a_new_message_moves_the_row_again(self):
        path = self.session("closed", 1000, self.CLOSED_AT, lines=self.CLOSED)
        self.assertEqual(chats.claude_sessions()[0]["updated"], self.LAST_MESSAGE_MS)
        with path.open("a", encoding="utf-8") as f:
            f.write(json.dumps({"type": "user", "timestamp": "2026-12-16T06:30:00Z", "message": {"content": "again"}}) + "\n")
        os.utime(path, (self.CLOSED_AT + 7000, self.CLOSED_AT + 7000))
        expected = int(datetime(2026, 12, 16, 6, 30, tzinfo=timezone.utc).timestamp() * 1000)
        self.assertEqual(chats.claude_sessions()[0]["updated"], expected)

    def test_a_last_message_longer_than_the_first_window_is_found_in_the_second(self):
        lines = self.CLOSED[:1] + [{"type": "assistant", "timestamp": "2026-12-15T10:05:00.500Z", "message": {"content": "长" * 400}}] + self.CLOSED[3:]
        self.session("long", 1000, self.CLOSED_AT, lines=lines)
        with patch.object(chats, "RECORD_TAIL_WINDOWS", (300, 1 << 20)):
            self.assertEqual(chats.claude_sessions()[0]["updated"], self.LAST_MESSAGE_MS)

    def test_a_record_with_no_message_yet_keeps_the_files_time(self):
        self.session("fresh", 1000, 5000, lines=self.CLOSED[3:])
        self.assertEqual(chats.claude_sessions()[0]["updated"], 5_000_000)

    def test_claude_row_takes_the_record_files_time_when_newer(self):
        self.session("first", 1_000_000, 5000)
        self.assertEqual(chats.claude_sessions()[0]["updated"], 5_000_000)

    def test_claude_row_keeps_the_index_time_when_the_record_is_older(self):
        self.session("first", 9_000_000, 5000)
        self.assertEqual(chats.claude_sessions()[0]["updated"], 9_000_000)

    def test_a_missing_record_is_not_looked_for_again_for_a_minute(self):
        self.session("missing", 1000)
        with patch("chats.claude_transcript", wraps=chats.claude_transcript) as lookup:
            for _ in range(2):
                self.assertEqual(chats.claude_sessions()[0]["updated"], 1000)
            self.assertEqual(lookup.call_count, 1)
            chats._record_miss["missing"] -= 61
            self.assertEqual(chats.claude_sessions()[0]["updated"], 1000)
            self.assertEqual(lookup.call_count, 2)

    def test_an_old_conversation_resumed_outside_the_window_comes_first(self):
        self.session("first", 9_000_000, 9000)
        self.session("resumed", 1000, 20000)
        rows = chats.claude_sessions(1)
        self.assertEqual([(r["id"], r["updated"]) for r in rows], [("resumed", 20_000_000)])

    def test_a_pending_row_without_cli_is_left_alone(self):
        self.session("pending", 1000, pending=True)
        row, = chats.claude_sessions(pending=True)
        self.assertEqual((row["id"], row["updated"], row["cli"]), ("pending", 1000, None))

    def test_claude_rows_keep_their_other_keys(self):
        self.session("first", 1000, 5000)
        self.assertEqual(set(chats.claude_sessions()[0]),
                         {"app", "id", "title", "cwd", "folder", "updated", "cli", "origin", "pinned"})


class AntigravityListTimes(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(machines, "HOME", self.home))
        self.enterContext(patch.object(antigravity.app_paths, "DATA", self.home))
        antigravity.reset()
        self.addCleanup(antigravity.reset)
        self.now = int(time.time())
        self.agent = registry.get("antigravity")

    def row(self, name, age, **changes):
        modified = datetime.fromtimestamp(self.now - age, timezone.utc).isoformat()
        return fake.row(name, last_modified_time=modified, **changes)

    def build(self, rows, record):
        root = fake.write(self.home, rows, {record: []})
        path = root / "brain" / record / ".system_generated" / "logs" / "transcript.jsonl"
        os.utime(path, (self.now, self.now))
        return path

    def running(self):
        return self.build([self.row("active", 1000, status="CASCADE_RUN_STATUS_RUNNING")], "active")

    def test_a_running_antigravity_row_takes_the_record_files_time(self):
        self.running()
        with patch.object(antigravity, "RECORD_TIME_ROWS", 0, create=True):
            row, = self.agent.catalog_entries(10)
        self.assertEqual((row["id"], row["updated"]), ("active", self.now * 1000))

    def test_an_idle_row_past_the_newest_ones_is_not_looked_at(self):
        self.build([self.row("first", 100), self.row("old", 1000)], "old")
        with patch.object(antigravity, "RECORD_TIME_ROWS", 1, create=True):
            rows = self.agent.catalog_entries(10)
        self.assertEqual([row["id"] for row in rows], ["first", "old"])
        self.assertEqual(rows[1]["updated"], (self.now - 1000) * 1000)

    def test_an_idle_row_among_the_newest_is_corrected(self):
        self.build([self.row("first", 100), self.row("old", 1000)], "old")
        row, = self.agent.catalog_entries(1)
        self.assertEqual((row["id"], row["updated"]), ("old", self.now * 1000))

    def test_a_row_without_a_record_file_keeps_the_database_time(self):
        fake.write(self.home, [self.row("missing", 1000)])
        row, = self.agent.catalog_entries(10)
        self.assertEqual(row["updated"], (self.now - 1000) * 1000)

    def test_the_kept_rows_are_not_changed(self):
        path = self.running()
        self.assertEqual(self.agent.catalog_entries(10)[0]["updated"], self.now * 1000)
        path.unlink()
        self.assertEqual(self.agent.catalog_entries(10)[0]["updated"], (self.now - 1000) * 1000)
