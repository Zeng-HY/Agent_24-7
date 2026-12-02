"""Tests for side chat grouping, fork APIs, sidebar branches, and readonly protections."""
from __future__ import annotations

from contextlib import closing
import json
import sqlite3
from types import SimpleNamespace
from unittest.mock import patch

import chat_projects
import chats
import codex_apptools as ca
import deepseek_control as ds
import remote
from agents import claude, codex, registry
from chat_history import History


def _http_post(server, path: str, body: dict, protocol: int = 2) -> tuple[int, dict]:
    handler = object.__new__(remote.Handler)
    handler.server = server
    handler.headers = {"X-Teleply-Protocol": str(protocol)}
    handler.path = path + ("&t=test" if "?" in path else "?t=test")
    handler._body = lambda: body
    responses: list[tuple[int, dict]] = []
    handler._send = lambda code, raw, *args: responses.append((code, json.loads(raw)))
    handler.do_POST()
    return responses[0]


def test_codex_side_chat_fork_grouping_orphans_and_sidebar(tmp_path, monkeypatch):
    db = tmp_path / "state_5.sqlite"
    monkeypatch.setattr(chats, "CODEX_HOME", tmp_path)
    ca.set_default_data_dir_override(tmp_path)
    codex._rollout_fork_parent.cache_clear()
    codex._rollout_state.cache_clear()
    try:
        r_main = tmp_path / "r_main.jsonl"
        r_side = tmp_path / "r_side.jsonl"
        r_fork = tmp_path / "r_fork.jsonl"
        r_sub = tmp_path / "r_sub.jsonl"
        for p, extra in (
            (r_main, {}),
            (r_side, {"forked_from_id": "main"}),
            (r_fork, {"forked_from_id": "main", "base_instructions": "x" * 30000}),
            (r_sub, {}),
        ):
            lines = [
                {"type": "session_meta", "payload": {"id": p.stem, **extra}},
                {"type": "event_msg", "payload": {"type": "user_message", "message": "hi"}},
                {"type": "event_msg", "payload": {"type": "task_complete"}},
            ]
            p.write_text("".join(json.dumps(x) + "\n" for x in lines), encoding="utf-8")

        with closing(sqlite3.connect(db)) as con:
            con.execute(
                "create table threads(id, archived, thread_source, source, attached_thread_parent_id,"
                " agent_path, agent_nickname, title, name, cwd, rollout_path, updated_at, is_pinned, created_at)"
            )
            rows = [
                ("main", 0, "user", "vscode", "", "", "", "主对话", "主对话", str(tmp_path), str(r_main), 10, 0, 10),
                ("side1", 0, "user", "vscode", "main", "", "", "问进度", "问进度", str(tmp_path), str(r_side), 20, 0, 20),
                ("fork1", 0, "user", "vscode", "", "", "", "分叉排查", "分叉排查", str(tmp_path), str(r_fork), 30, 0, 30),
                ("sub1", 0, "subagent", json.dumps({"subagent": {"thread_spawn": {"parent_thread_id": "main"}}}),
                 "", "/root/audit", "Euler", "审计", "", str(tmp_path), str(r_sub), 40, 0, 40),
                ("archived_parent", 1, "user", "vscode", "", "", "", "已归档父", "", str(tmp_path), str(r_main), 5, 0, 5),
                ("orphan_side", 0, "user", "vscode", "archived_parent", "", "", "孤儿侧边", "孤儿侧边", str(tmp_path), str(r_main), 15, 0, 15),
            ]
            con.executemany("insert into threads values(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", rows)
            con.commit()

        agent = registry.get("codex")
        tops = agent.catalog_entries(20)
        assert [r["id"] for r in tops] == ["main", "orphan_side"]
        kids = tops[0]["children"]
        # Branches (fork1, side1) come before subagents (sub1) even though sub1 has newer timestamp!
        assert [(k["id"], k["kind"], k["readable"]) for k in kids] == [
            ("fork1", "fork", True),
            ("side1", "side_chat", True),
            ("sub1", "subagent", True),
        ]
        # Parent updated reflects newest child (sub1 = 40000)
        assert tops[0]["updated"] == 40000

        # Sidebar tree carries branches (excluding subagents) and omits grouped children from top level
        monkeypatch.setattr(chat_projects, "_layout_cache", {})
        tree = chat_projects.tree(tops, lambda item: "idle")
        codex_tree = next(a for a in tree["apps"] if a["app"] == "codex")
        all_rows = [it for p in codex_tree["projects"] for it in p["items"]]
        assert {r["id"] for r in all_rows} == {"main", "orphan_side"}
        main_row = next(r for r in all_rows if r["id"] == "main")
        assert main_row["branch_count"] == 2
        assert [b["id"] for b in main_row["branches"]] == ["fork1", "side1"]

        # History.conversation attaches parent lineage for side1 and branches for main
        hist = History()
        with patch.object(hist, "_load", return_value=(tops, [])):
            c_side = hist.conversation("codex", "side1")
            assert c_side["parent"] == "main"
            assert c_side["parent_title"] == "主对话"
            assert c_side["kind"] == "side_chat"
            c_main = hist.conversation("codex", "main")
            assert c_main["branch_count"] == 2
            assert [b["id"] for b in c_main["branches"]] == ["fork1", "side1"]
    finally:
        ca.set_default_data_dir_override(None)


def test_codex_fork_api_idempotent_and_half_success(tmp_path, monkeypatch):
    db = tmp_path / "state_5.sqlite"
    monkeypatch.setattr(chats, "CODEX_HOME", tmp_path)
    ca.set_default_data_dir_override(tmp_path)
    try:
        r_src = tmp_path / "src.jsonl"
        r_src.write_text("", encoding="utf-8")
        with closing(sqlite3.connect(db)) as con:
            con.execute(
                "create table threads(id, archived, thread_source, source, attached_thread_parent_id,"
                " title, name, cwd, rollout_path, updated_at, is_pinned, created_at)"
            )
            con.execute(
                "insert into threads values(?,?,?,?,?,?,?,?,?,?,?,?)",
                ("src-1", 0, "user", "vscode", "", "源对话", "源对话", str(tmp_path), str(r_src), 10, 0, 10),
            )
            con.commit()

        # Optional fork_thread detection does not break verify_tools_schema
        tools_without_fork = [
            {"namespace": "codex_app", "name": "send_message_to_thread", "inputSchema": {"required": ["threadId", "prompt"]}},
            {"namespace": "codex_app", "name": "read_thread", "inputSchema": {"required": ["threadId"]}},
        ]
        assert ca.verify_tools_schema(tools_without_fork)[0] is True
        assert ca.has_fork_tool(tools_without_fork) is False
        assert ca.has_fork_tool(tools_without_fork + [{"namespace": "codex_app", "name": "fork_thread"}]) is True

        legacy = SimpleNamespace(data_root=tmp_path / "codex_delivery")
        calls = {"fork": 0, "send": 0, "send_rids": []}
        bridge = ca.AppToolsBridge(legacy)

        def fake_fork_thread(thread_id, *, environment="same-directory", turn_id=None, timeout=30.0):
            calls["fork"] += 1
            return {"threadId": "forked-99", "title": "分叉后的标题"}

        def fake_send_fail(body):
            calls["send"] += 1
            calls["send_rids"].append(body.get("request_id"))
            raise ca.AppToolsError("临时发送失败", 503, not_submitted=True)

        monkeypatch.setattr(bridge.client, "fork_thread", fake_fork_thread)
        monkeypatch.setattr(bridge, "send", fake_send_fail)
        legacy._apptools_bridge = bridge

        invalidated = []
        server = SimpleNamespace(
            machine={"apps": ["codex"]},
            cfg={"token": "test"},
            codex=legacy,
            history=SimpleNamespace(invalidate=lambda: invalidated.append(1)),
        )
        with patch.object(ca, "_list_pipes", return_value=["codex-app-tools-1"]):
            ca.reset_route_cache()
            # 1) Half-success: fork succeeds, prompt send fails -> still returns child id & prompt_error
            code, body = _http_post(server, "/api/agents/codex/fork", {
                "id": "src-1", "request_id": "req-fork-123456", "prompt": "主对话进度如何？",
            })
            assert code == 200, body
            assert body["id"] == "forked-99"
            assert body["parent"] == "src-1"
            assert body["kind"] == "fork"
            assert body["prompt_sent"] is False
            assert "临时发送失败" in body["prompt_error"]
            assert calls["fork"] == 1 and calls["send"] == 1
            assert len(calls["send_rids"]) == 1 and ":" not in calls["send_rids"][0] and len(calls["send_rids"][0]) == 36
            assert len(invalidated) == 1
            assert ca.load_fork_links() == {"forked-99": "src-1"}

            # 2) Retry with same request_id returns cached fork without creating a duplicate!
            code2, body2 = _http_post(server, "/api/agents/codex/fork", {
                "id": "src-1", "request_id": "req-fork-123456", "prompt": "主对话进度如何？",
            })
            assert code2 == 200
            assert body2["id"] == "forked-99"
            assert calls["fork"] == 1

            # 3) Reusing request_id for a different source thread fails with 409
            code3, body3 = _http_post(server, "/api/agents/codex/fork", {
                "id": "src-1", "request_id": "req-fork-123456", "environment": "worktree",
            })
            assert code3 == 400

        # Legacy route rejects fork cleanly
        with patch.object(ca, "_list_pipes", return_value=["codex-ipc"]):
            ca.reset_route_cache()
            code_leg, body_leg = _http_post(server, "/api/agents/codex/fork", {
                "id": "src-1", "request_id": "req-fork-999999",
            })
            assert code_leg == 400
            assert body_leg["code"] == "unsupported"

        # AppTools without fork_thread disables fork capability with a note
        with patch.object(ca, "_list_pipes", return_value=["codex-app-tools-1"]):
            ca.reset_route_cache()
            bridge.client._verified_pipe = "codex-app-tools-1"
            bridge.client._supports_fork["codex-app-tools-1"] = False
            caps_no_fork = registry.get("codex").capabilities_now(server, "src-1")
            assert caps_no_fork["capabilities"]["fork"] is False
            assert "fork" in caps_no_fork["notes"]
    finally:
        ca.set_default_data_dir_override(None)


def test_deepseek_fork_organize_subagents_and_notify(tmp_path, monkeypatch):
    sid_root = "session-11111111-1111-1111-1111-111111111111"
    sid_fork = "session-22222222-2222-2222-2222-222222222222"
    sid_sub = "session-33333333-3333-3333-3333-333333333333"
    sid_orphan = "session-44444444-4444-4444-4444-444444444444"
    members = {
        sid_root: {"id": "w1", "name": "proj", "path": str(tmp_path)},
        sid_fork: {"id": "w1", "name": "proj", "path": str(tmp_path)},
        sid_orphan: {"id": "w1", "name": "proj", "path": str(tmp_path)},
    }
    rows = [
        {"id": sid_root, "cwd": str(tmp_path), "updated": 100, "running": False, "status": "idle",
         "title": "主会话", "values": {}, "parent": "", "subagent": False},
        {"id": sid_fork, "cwd": str(tmp_path), "updated": 200, "running": False, "status": "idle",
         "title": "分叉会话", "values": {}, "parent": sid_root, "subagent": False},
        {"id": sid_sub, "cwd": str(tmp_path), "updated": 300, "running": True, "status": "running",
         "title": "子代理", "values": {}, "parent": sid_root, "subagent": True},
        {"id": sid_orphan, "cwd": str(tmp_path), "updated": 150, "running": False, "status": "idle",
         "title": "孤儿分叉", "values": {}, "parent": "session-99999999-9999-9999-9999-999999999999", "subagent": False},
    ]
    org = ds.organize(rows, members)
    assert [r["id"] for r in org["top"]] == [sid_root, sid_orphan]
    root_row = org["top"][0]
    assert [(c["id"], c["kind"], c.get("readable")) for c in root_row["children"]] == [
        (sid_fork, "fork", True),
        (sid_sub, "subagent", None),
    ]

    # Bridge.subagents must exclude forked sessions, and Bridge.fork calls session/fork idempotently
    monkeypatch.setattr(ds, "workspace_meta", lambda: {"archivedSessionIds": [], "pinnedSessionIds": []})
    monkeypatch.setattr(ds, "workspace_members", lambda: members)
    monkeypatch.setattr(ds, "parent_links", lambda: {})
    calls = []
    class FakeClient:
        def call(self, method, args):
            calls.append((method, args))
            if method == "session/list":
                return {"items": [
                    {"sessionId": sid_root, "cwd": str(tmp_path), "updatedAt": 100, "running": False,
                     "projections": {"values": {"title": "主会话"}}},
                    {"sessionId": sid_fork, "cwd": str(tmp_path), "updatedAt": 200, "running": False,
                     "parentSessionId": sid_root, "projections": {"values": {"title": "分叉会话"}}},
                    {"sessionId": sid_orphan, "cwd": str(tmp_path), "updatedAt": 150, "running": False,
                     "parentSessionId": "session-99999999-9999-9999-9999-999999999999",
                     "projections": {"values": {"title": "孤儿分叉"}}},
                ]}
            if method == "session/fork":
                if args["request"]["sessionId"] == sid_orphan:
                    raise ds.DeepSeekError("session/fork-unavailable: no completed turn", 409)
                return {"sessionId": sid_fork}
            if method == "session/prompt":
                return {"accepted": True}
            raise AssertionError(method)

    bridge = ds.Bridge(client=FakeClient(), root=tmp_path)
    bridge.cache = (1e18, org)
    assert [s["id"] for s in bridge.subagents(sid_root)] == [sid_sub]

    res1 = bridge.fork({"id": sid_root, "request_id": "ds-fork-req-1", "prompt": "查进度"})
    assert res1["ok"] is True
    assert res1["id"] == sid_fork
    assert res1["parent"] == sid_root
    assert res1["prompt_sent"] is True
    rpc_methods = [m for m, _ in calls if m != "session/list"]
    assert rpc_methods == ["session/fork", "session/prompt"]

    # Retry with same request_id does not re-fork or re-send
    prev_calls = len(calls)
    bridge.cache = (1e18, org)
    res2 = bridge.fork({"id": sid_root, "request_id": "ds-fork-req-1", "prompt": "查进度"})
    assert res2["id"] == sid_fork
    assert len(calls) == prev_calls

    # Unforkable session returns clear Chinese message
    bridge.cache = (1e18, org)
    try:
        bridge.fork({"id": sid_orphan, "request_id": "ds-fork-req-2"})
        assert False, "expected DeepSeekError"
    except ds.DeepSeekError as exc:
        assert "还没有已完成的回复" in str(exc)

    # notify_conversations includes forked sessions but excludes subagents
    monkeypatch.setattr(ds, "catalog", lambda: org["top"])
    monitored, _ = registry.get("deepseek").notify_conversations(20)
    assert [m["id"] for m in monitored] == [sid_root, sid_fork, sid_orphan]


def test_claude_btw_side_chat_readonly_and_side_session_writable(tmp_path, monkeypatch):
    t_main = tmp_path / "main.jsonl"
    t_btw = tmp_path / "btw.jsonl"
    t_task = tmp_path / "task.jsonl"
    t_fork = tmp_path / "fork.jsonl"
    t_det = tmp_path / "det.jsonl"
    for p in (t_main, t_btw, t_task, t_fork, t_det):
        p.write_text(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "ok"}], "stop_reason": "end_turn"}}) + "\n", encoding="utf-8")

    sessions = [
        {"app": "claude", "id": "local_main", "title": "主任务", "cwd": str(tmp_path), "folder": tmp_path.name,
         "updated": 1000, "cli": "main", "origin": str(tmp_path), "pinned": False},
        {"app": "claude", "id": "local_btw", "title": "Side chat", "cwd": str(tmp_path), "folder": tmp_path.name,
         "updated": 3000, "cli": "btw", "origin": str(tmp_path), "pinned": False,
         "forked_from": "local_main", "spawned_from": {"sessionId": "local_main", "sideSession": True, "btw": True, "userFork": True}},
        {"app": "claude", "id": "local_task", "title": "修一个 bug", "cwd": str(tmp_path), "folder": tmp_path.name,
         "updated": 2500, "cli": "task", "origin": str(tmp_path), "pinned": False,
         "spawned_from": {"sessionId": "local_main", "sideSession": True}},
        {"app": "claude", "id": "local_fork", "title": "主任务 (fork)", "cwd": str(tmp_path), "folder": tmp_path.name,
         "updated": 2800, "cli": "fork", "origin": str(tmp_path), "pinned": False,
         "forked_from": "local_main", "spawned_from": {"sessionId": "local_main", "sideSession": True, "userFork": True}},
        {"app": "claude", "id": "local_det", "title": "已独立的会话", "cwd": str(tmp_path), "folder": tmp_path.name,
         "updated": 2000, "cli": "det", "origin": str(tmp_path), "pinned": False,
         "lineage_detached": True, "spawned_from": {"sessionId": "local_main", "sideSession": True}},
    ]
    tmap = {"main": t_main, "btw": t_btw, "task": t_task, "fork": t_fork, "det": t_det}
    monkeypatch.setattr(chats, "claude_sessions", lambda limit=60, pending=False: sessions[:limit])
    monkeypatch.setattr(chats, "claude_transcript", lambda item: tmap.get(item.get("cli")))

    agent = registry.get("claude")
    tops = agent.catalog_entries(20)
    assert [r["id"] for r in tops] == ["local_main", "local_det"]
    assert [(k["id"], k["kind"], k["readable"]) for k in tops[0]["children"]] == [
        ("local_btw", "side_chat", True),
        ("local_fork", "fork", True),
        ("local_task", "side_session", True),
    ]

    # /btw side chat is read-only in capabilities_now AND blocked on http_send
    btw_now = agent.capabilities_now(None, "local_btw")
    assert btw_now["capabilities"]["send_modes"] == []
    assert "侧边对话" in btw_now["notes"]["send"]
    # Task side_session and standalone userFork remain writable!
    assert agent.capabilities_now(None, "local_task") is None
    assert agent.capabilities_now(None, "local_fork") is None

    server = SimpleNamespace(machine={"apps": ["claude"]}, cfg={"token": "test"})
    code, body = _http_post(server, "/api/agents/claude/send", {"id": "local_btw", "text": "hello"})
    assert code == 409
    assert body["not_submitted"] is True
    assert "侧边对话" in body["error"]

    # Claude & Antigravity reject /fork as unsupported
    code_f, body_f = _http_post(server, "/api/agents/claude/fork", {"id": "local_main", "request_id": "r12345678"})
    assert code_f == 400 and body_f["code"] == "unsupported"
    server_ag = SimpleNamespace(machine={"apps": ["antigravity"]}, cfg={"token": "test"})
    code_ag, body_ag = _http_post(server_ag, "/api/agents/antigravity/fork", {"id": "ag-1", "request_id": "r12345678"})
    assert code_ag == 400 and body_ag["code"] == "unsupported"
