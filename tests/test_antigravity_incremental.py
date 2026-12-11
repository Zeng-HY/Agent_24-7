"""Incremental transcript reads across appends, partial writes, and replacements."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from agents import antigravity

if __package__:
    from . import antigravity_fixtures as fake
else:
    import antigravity_fixtures as fake


def line(step: int, content: str) -> bytes:
    return json.dumps(fake.record(step, "PLANNER_RESPONSE", "MODEL", content), ensure_ascii=False).encode("utf-8") + b"\n"


FIRST = line(0, "开头" * 150)


class IncrementalReadTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        antigravity.reset()
        self.addCleanup(antigravity.reset)

    def cold(self, reader, *args):
        antigravity.reset()
        return reader(*args)

    def test_records_a_file_that_only_grows_parses_only_the_new_lines(self):
        path = self.folder / "transcript.jsonl"
        path.write_bytes(FIRST + b"".join(line(i, f"answer {i}") for i in range(1, 4)))
        self.assertEqual(len(antigravity._records(path)), 4)
        added = b"".join(line(i, f"answer {i}") for i in range(4, 7))
        with path.open("ab") as file:
            file.write(added)
        with patch.object(antigravity, "_parse_jsonl_chunk", wraps=antigravity._parse_jsonl_chunk) as spy:
            found = antigravity._records(path)
        self.assertEqual([call.args[0] for call in spy.call_args_list], [added])
        self.assertEqual(len(found), 7)
        self.assertEqual(found, self.cold(antigravity._records, path))

    def test_records_a_rewritten_file_with_the_same_start_is_read_from_the_top(self):
        path = self.folder / "transcript.jsonl"
        path.write_bytes(FIRST + b"".join(line(i, f"old answer {i}") for i in range(1, 4)))
        antigravity._records(path)
        path.write_bytes(FIRST + b"".join(line(i, f"NEW answer {i} " + "y" * 30) for i in range(1, 6)))
        found = antigravity._records(path)
        self.assertFalse(any("old answer" in msg["text"] for msg in found))
        self.assertEqual(len(found), 6)
        self.assertEqual(found, self.cold(antigravity._records, path))

    def test_records_a_half_written_last_line_is_read_once_it_is_finished(self):
        path = self.folder / "transcript.jsonl"
        path.write_bytes(FIRST + line(1, "answer 1"))
        self.assertEqual(len(antigravity._records(path)), 2)
        whole = line(2, "answer 2 " + "很长" * 80)
        with path.open("ab") as file:
            file.write(whole[:120])
        self.assertEqual(len(antigravity._records(path)), 2)
        with path.open("ab") as file:
            file.write(whole[120:])
        found = antigravity._records(path)
        self.assertEqual(len(found), 3)
        self.assertEqual(found, self.cold(antigravity._records, path))

    def test_full_a_half_written_last_line_is_indexed_once_it_is_finished(self):
        path = self.folder / "transcript_full.jsonl"
        start = b"".join(line(i, f"full-{i}") for i in range(3))
        path.write_bytes(start)
        self.assertEqual(set(antigravity._full_records(path, {1, 3})), {1})
        whole = line(3, "full-3 " + "很长的完整内容" * 50)
        with path.open("ab") as file:
            file.write(whole[:200])
        self.assertEqual(set(antigravity._full_records(path, {1, 3})), {1})
        self.assertEqual(antigravity._FULL_CACHE[str(path)][0], len(start))
        with path.open("ab") as file:
            file.write(whole[200:])
        found = antigravity._full_records(path, {1, 3})
        self.assertEqual(set(found), {1, 3})
        self.assertTrue(found[3]["content"].startswith("full-3 很长的完整内容"))
        with path.open("ab") as file:
            file.write(line(4, "full-4"))
        found = antigravity._full_records(path, {1, 3, 4})
        self.assertEqual(set(found), {1, 3, 4})
        self.assertEqual(found, self.cold(antigravity._full_records, path, {1, 3, 4}))

    def test_full_a_rewritten_file_with_the_same_start_is_read_from_the_top(self):
        path = self.folder / "transcript_full.jsonl"
        path.write_bytes(FIRST + b"".join(line(i, f"old-{i}") for i in range(1, 5)))
        antigravity._full_records(path, {2, 3})
        path.write_bytes(FIRST + b"".join(line(i, f"NEW-{i}-" + "y" * 40) for i in range(1, 8)))
        found = antigravity._full_records(path, {2, 3, 6})
        for step in (2, 3, 6):
            self.assertTrue(found[step]["content"].startswith("NEW-"))
        self.assertEqual(set(antigravity._FULL_CACHE[str(path)][3]), {2, 3, 6})
        self.assertEqual(found, self.cold(antigravity._full_records, path, {2, 3, 6}))

    def test_full_a_complete_line_without_its_newline_is_usable_now_and_read_again_later(self):
        path = self.folder / "transcript_full.jsonl"
        path.write_bytes(line(0, "e-0"))
        antigravity._full_records(path, {0, 1})
        with path.open("ab") as file:
            file.write(line(1, "e-1")[:-1])
        self.assertEqual(set(antigravity._full_records(path, {0, 1})), {0, 1})
        with path.open("ab") as file:
            file.write(b"\n" + line(2, "e-2"))
        self.assertEqual(set(antigravity._full_records(path, {0, 1, 2})), {0, 1, 2})

    def test_full_a_file_that_only_grows_keeps_what_was_read(self):
        path = self.folder / "transcript_full.jsonl"
        path.write_bytes(b"".join(line(i, f"d-{i}") for i in range(50)))
        antigravity._full_records(path, {3, 4})
        with path.open("ab") as file:
            file.write(b"".join(line(i, f"d-{i}") for i in range(50, 60)))
        self.assertEqual(set(antigravity._full_records(path, {55, 70})), {55})
        self.assertEqual(set(antigravity._FULL_CACHE[str(path)][3]), {3, 4, 55})
        self.assertEqual(antigravity._FULL_CACHE[str(path)][0], path.stat().st_size)

    def test_full_a_complete_line_that_is_not_json_does_not_hold_the_position_back(self):
        path = self.folder / "transcript_full.jsonl"
        path.write_bytes(line(0, "g-0") + b"{not json}\n" + line(2, "g-2"))
        self.assertEqual(set(antigravity._full_records(path, {0, 2})), {0, 2})
        self.assertEqual(antigravity._FULL_CACHE[str(path)][0], path.stat().st_size)
