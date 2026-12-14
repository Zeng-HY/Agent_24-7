import copy
import io
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from agents import registry
import live_events


@pytest.mark.parametrize("has_path,append_at,expected", [
    (True, None, list(range(0, 61, 5))),
    (True, 3, [0] + list(range(3, 61, 5))),
    (False, None, list(range(0, 61, 2))),
])
def test_idle_reads_and_heartbeat(tmp_path, monkeypatch, has_path, append_at, expected):
    path = tmp_path / "conversation"
    path.write_bytes(b"first\n")
    clock = 0
    reads = []
    copies = []
    item = {"app": "fixture"}

    def conversation(*args, **kwargs):
        reads.append(clock)
        return {"messages": [{"id": "message", "text": path.read_text()}]}

    def advance(seconds):
        nonlocal clock
        clock += seconds
        if clock == append_at:
            with path.open("ab") as output:
                output.write(b"next\n")

    def snapshot(value):
        copies.append(clock)
        return copy.deepcopy(value)

    agent = Mock(home_list=True, dedupe_twins=False)
    agent.native_stream.return_value = False
    agent.watch.return_value = None
    agent.wait_update.return_value = False
    agent.attach_capabilities_now.return_value = {}
    monkeypatch.setattr(registry, "get", lambda app: agent)
    monkeypatch.setattr(live_events.chats, "conv_path", lambda _: path if has_path else None)
    monkeypatch.setattr(live_events, "time", SimpleNamespace(monotonic=lambda: clock, sleep=advance))
    monkeypatch.setattr(live_events, "copy", SimpleNamespace(deepcopy=snapshot))
    monkeypatch.setattr(live_events, "select", SimpleNamespace(select=lambda *args: (clock > 60, [], [])))
    history = SimpleNamespace(transcript=lambda *args: (item, None), conversation=conversation)
    handler = Mock(wfile=io.BytesIO())
    handler.connection.recv.return_value = b""
    live_events.stream(handler, history, None, None, "fixture", "thread")
    assert reads == expected
    assert copies and set(copies) <= set(reads)
    assert agent.control.call_count == agent.attach_capabilities_now.call_count == len(reads)
    output = handler.wfile.getvalue()
    assert output.count(b": heartbeat\n\n") == 6
    assert output.count(b'"type":"snapshot"') == 1
    assert output.count(b'"type":"update"') == int(append_at is not None)

def test_hook_wake_rechecks_control_before_file_deadline(tmp_path, monkeypatch):
    path = tmp_path / "conversation"
    path.touch()
    clock = 0.0
    reads = []

    def conversation(*args, **kwargs):
        reads.append(clock)
        return {"messages": []}

    def wait_update(*args):
        nonlocal clock
        clock += 0.25 if not clock else 1
        return True

    handler = Mock(wfile=io.BytesIO())
    handler.connection.recv.return_value = b""
    history = SimpleNamespace(transcript=lambda *args: ({}, None), conversation=conversation)
    agent = Mock(home_list=True, dedupe_twins=False)
    agent.native_stream.return_value = False
    agent.watch.return_value = None
    agent.attach_capabilities_now.side_effect = lambda *args: {"ready": bool(clock)}
    agent.wait_update.side_effect = wait_update
    monkeypatch.setattr(registry, "get", lambda app: agent)
    monkeypatch.setattr(live_events.chats, "conv_path", lambda _: path)
    monkeypatch.setattr(live_events, "time", SimpleNamespace(monotonic=lambda: clock))
    monkeypatch.setattr(live_events, "select", SimpleNamespace(select=lambda *args: (clock > 3, [], [])))
    live_events.stream(handler, history, None, None, "fixture", "thread")
    assert reads == [0, 0.25]
    assert handler.wfile.getvalue().count(b'"type":"update"') == 1
