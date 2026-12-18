"""Cross-provider regression cases. All connections and process handles are fixtures."""

import json, sqlite3
from pathlib import Path
from types import SimpleNamespace
import pytest
import chats, claude_control, claude_headless, claude_hooks, codex_hooks, composer_references, deepseek_control
from agents import antigravity


def _make_antigravity_db(
    home: Path,
    conv_id: str,
    *,
    status: str = "CASCADE_RUN_STATUS_IDLE",
    turn_started: str = "2026-12-18T03:00:00Z",
) -> Path:
    ag_root = home / ".gemini" / "antigravity"
    ag_root.mkdir(parents=True, exist_ok=True)
    db_path = ag_root / "conversation_summaries.db"
    con = sqlite3.connect(db_path)
    con.execute("""
        CREATE TABLE IF NOT EXISTS conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT,
            preview TEXT,
            workspace_uris TEXT,
            status TEXT,
            last_modified_time TEXT,
            last_user_input_time TEXT,
            raw_summary BLOB,
            agent_name TEXT,
            parent_conversation_id TEXT,
            nesting_depth INTEGER,
            battle_id TEXT,
            winning_conversation_id TEXT
        )
    """)
    con.execute(
        """
        INSERT OR REPLACE INTO conversation_summaries VALUES
        (?, '测试对话', 'hello', '[]', ?, '2026-12-18T03:00:05Z', ?, NULL, '', '', 0, '', '')
    """,
        (conv_id, status, turn_started),
    )
    con.commit()
    con.close()
    tpath = ag_root / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
    tpath.parent.mkdir(parents=True, exist_ok=True)
    tpath.write_text("", encoding="utf-8")
    return db_path


def _make_deepseek_bridge(tmp_path: Path, *, commands=None, running: bool = False, turn_id: str | None = "3"):
    calls: list[tuple[str, dict]] = []

    class _FakeClient:
        def call(self, method, params):
            calls.append((method, params))
            if method == "commands/list":
                return {
                    "commands": list(
                        commands
                        or [
                            {"name": "compact", "description": "Compact context", "input": {"hint": ""}},
                            {"name": "plan", "description": "Plan mode", "input": {"hint": "task"}},
                            {"name": "export", "description": "Export zip", "input": {"hint": ""}},
                        ]
                    )
                }
            if method == "commands/execute":
                return {"kind": "ok", "text": "executed"}
            if method == "session/prompt":
                return {"accepted": True}
            if method == "session/cancel":
                return {"ok": True}
            if method == "session/list":
                return {"items": []}
            if method == "session/projections":
                outline = [{"turn": turn_id, "seq": 10}] if turn_id is not None else []
                return {
                    "kind": "sequenced",
                    "asOfSeq": 12,
                    "values": {
                        "turnOutline": outline,
                        "modelSelection": {"next": {"model": "deepseek-chat"}},
                        "userQuestions": {"active": []},
                        "inbox": {},
                    },
                }
            if method == "session/page":
                events = [
                    {
                        "event": {
                            "seq": 10,
                            "type": "turn/start",
                            "time": 1700000000000,
                            "data": {"turn": turn_id or "1"},
                        }
                    }
                ]
                if not running:
                    events.append(
                        {
                            "event": {
                                "seq": 11,
                                "type": "turn/end",
                                "time": 1700000005000,
                                "data": {"turn": turn_id or "1", "reason": {"kind": "completed"}},
                            }
                        }
                    )
                return {"records": events, "hasMore": False}
            raise AssertionError(f"Unexpected DeepSeek RPC: {method}")

    bridge = deepseek_control.Bridge(client=_FakeClient(), root=tmp_path / "ds")
    bridge.find = lambda sid: {
        "app": "deepseek",
        "id": sid,
        "title": "DS 测试",
        "cwd": str(tmp_path),
        "_running": running,
    }
    bridge.references = composer_references.References(
        history=SimpleNamespace(catalog=lambda: [], revision=lambda: 1),
        home=tmp_path,
    )
    return bridge, calls


def test_claude_headless_stop_ticket_checks_turn_revision(monkeypatch, tmp_path):
    tpath = tmp_path / "session.jsonl"
    tpath.write_text(
        json.dumps({"type": "user", "uuid": "turn-1", "message": {"content": "old"}}) + "\n", encoding="utf-8"
    )
    item = {"app": "claude", "id": "local_cli-1", "cli": "cli-1", "title": "C", "path": str(tpath)}
    monkeypatch.setattr(chats, "find", lambda app, tid: item)
    monkeypatch.setattr(chats, "conv_path", lambda _item: tpath)

    killed_clis: list[str] = []
    monkeypatch.setattr(claude_headless, "stop_headless", lambda cli: killed_clis.append(cli) or True)

    ctrl = claude_control.Controller(
        desktop=None,
        catalog_path=tmp_path / "cat.json",
        mode_catalog_path=tmp_path / "modes.json",
    )
    old_rev = claude_control.signature(["local_cli-1", "headless", claude_control.turn_anchor(tpath)])
    token = ctrl._ticket("local_cli-1", "headless_stop", {"cli_id": "cli-1"}, old_rev)

    # New turn starts in transcript -> anchor changes
    with tpath.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps({"type": "user", "uuid": "turn-2", "message": {"content": "new"}}) + "\n")

    with pytest.raises(chats.ChatError):
        ctrl.choose("local_cli-1", token, silent=True)
    assert killed_clis == []


def test_claude_hook_request_stop_unblocks_pending_permission(tmp_path):
    bridge = claude_hooks.Bridge(log=lambda _m: None, queue_root=tmp_path / "q", images_root=tmp_path / "img")
    ask = claude_hooks.Ask(
        {"id": "local_c1", "title": "C1"},
        {"tool_name": "Bash", "tool_input": {"command": "echo hi"}, "session_id": "c1"},
    )
    bridge.asks[ask.id] = ask

    bridge.request_stop("local_c1")
    assert ask.done.is_set(), "Pending PermissionRequest remained blocked after request_stop()"


def test_deepseek_stop_rejects_idle_session_with_stale_turn_id(tmp_path):
    bridge, calls = _make_deepseek_bridge(tmp_path, running=False, turn_id="3")
    st = bridge.state("s1")
    assert st["running"] is False
    assert st["turn_id"] == "3"
    calls.clear()
    with pytest.raises(deepseek_control.DeepSeekError):
        bridge.stop("s1", expected_turn="3")
    assert not any(method == "session/cancel" for method, _ in calls)


def test_deepseek_send_planned_rejects_slash_command_while_running(tmp_path):
    bridge, calls = _make_deepseek_bridge(tmp_path, running=True, turn_id="3")
    with pytest.raises(deepseek_control.DeepSeekError):
        bridge.send_planned(
            {
                "id": "s1",
                "request_id": "33333333-3333-3333-3333-333333333333",
                "text": "/compact",
                "intent": "auto",
                "expected_turn": "3",
            }
        )
    assert not any(method == "commands/execute" for method, _ in calls)


def test_antigravity_stop_validates_expected_turn(monkeypatch, tmp_path):
    import machines

    antigravity.reset()
    monkeypatch.setattr(machines, "HOME", tmp_path)
    monkeypatch.setattr(antigravity.app_paths, "DATA", tmp_path / "data")
    _make_antigravity_db(
        tmp_path, "ag-stop", status="CASCADE_RUN_STATUS_RUNNING", turn_started="2026-12-18T03:05:00Z"
    )
    monkeypatch.setattr(antigravity, "_hub", lambda *_args, **_kwargs: {"port": 12345, "csrf": "tok"})

    cancelled: list[dict] = []
    monkeypatch.setattr(
        antigravity, "_rpc", lambda method, body, timeout=10.0: cancelled.append((method, body)) or {}
    )
    agent = antigravity.AntigravityAgent()
    with pytest.raises(antigravity.ControlError):
        agent.stop({"id": "ag-stop", "expected_turn": "stale-turn-id"})
    assert cancelled == []


def test_codex_kill_running_command_does_not_kill_unrelated_conversation_same_cmd():
    procs = [
        {"pid": 100, "ppid": 1, "name": "codex.exe", "owner": "alice", "cmdline": "codex.exe"},
        {
            "pid": 201,
            "ppid": 100,
            "name": "pwsh.exe",
            "owner": "alice",
            "cmdline": "codex-primary-runtime/pwsh.exe -Command pytest -q",
        },
        {
            "pid": 202,
            "ppid": 100,
            "name": "pwsh.exe",
            "owner": "alice",
            "cmdline": "codex-primary-runtime/pwsh.exe -Command pytest -q",
        },
    ]
    killed: list[int] = []
    codex_hooks.kill_running_command(
        "pytest -q",
        list_processes=lambda: procs,
        kill_process=lambda pid: killed.append(pid) or True,
        current_user="alice",
    )
    # Two parallel conversations running the same command must not both be terminated indiscriminately.
    assert not killed, f"Ambiguous command match killed multiple conversations' shells: {killed}"
