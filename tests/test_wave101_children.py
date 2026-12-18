"""Offline synthetic tests for Wave 101 Claude native subagent discovery."""
from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

import app_paths
import chats
import claude_headless
import remote
from agents import claude, registry
from agents.base import NotFound
from chat_history import History, HistoryError


def _user_line(text: str, *, session_id: str | None = None, sidechain: bool = True, uuid: str = "") -> str:
    rec: dict = {
        "type": "user",
        "isSidechain": sidechain,
        "message": {"role": "user", "content": text},
    }
    if session_id:
        rec["sessionId"] = session_id
    if uuid:
        rec["uuid"] = uuid
    return json.dumps(rec, ensure_ascii=False) + "\n"


def _assistant_line(
    text: str,
    *,
    stop_reason: str | None = "end_turn",
    session_id: str | None = None,
    sidechain: bool = True,
    uuid: str = "",
) -> str:
    rec: dict = {
        "type": "assistant",
        "isSidechain": sidechain,
        "message": {
            "role": "assistant",
            "content": [{"type": "text", "text": text}],
            "stop_reason": stop_reason,
        },
    }
    if session_id:
        rec["sessionId"] = session_id
    if uuid:
        rec["uuid"] = uuid
    return json.dumps(rec, ensure_ascii=False) + "\n"


def _slug(cwd: str) -> str:
    import re
    return re.sub(r"[^A-Za-z0-9]", "-", cwd)


def _children_http(tid: str, offset: int = 0, limit: int = 50) -> dict:
    handler = object.__new__(remote.Handler)
    handler.server = SimpleNamespace(machine={"apps": ["claude"]}, cfg={"token": "test"}, history=History())
    handler.headers = {"X-Teleply-Protocol": "2"}
    handler.path = f"/api/chats/children?app=claude&id={tid}&offset={offset}&limit={limit}&t=test"
    responses: list[tuple[int, dict]] = []
    handler._send = lambda code, body, *args: responses.append((code, json.loads(body)))
    handler.do_GET()
    code, body = responses[0]
    assert code == 200, body
    return body


@pytest.fixture(autouse=True)
def isolated_claude_env(tmp_path, monkeypatch):
    projects = tmp_path / "claude_projects"
    projects.mkdir()
    local_app = tmp_path / "localappdata"
    local_app.mkdir()
    roaming_app = tmp_path / "appdata"
    roaming_app.mkdir()
    teleply_data = tmp_path / "teleply_data"
    teleply_data.mkdir()

    monkeypatch.setattr(chats, "CLAUDE_PROJECTS", projects)
    monkeypatch.setattr(chats, "LOCALAPPDATA", local_app)
    monkeypatch.setattr(chats, "APPDATA", roaming_app)
    monkeypatch.setattr(app_paths, "DATA", teleply_data)
    monkeypatch.setattr(chats, "_index_cache", {})
    monkeypatch.setattr(chats, "_transcript_cache", {})
    monkeypatch.setattr(chats, "_record_miss", {})
    monkeypatch.setattr(claude, "_ACTIVE_SDK", None)
    monkeypatch.setattr(claude_headless, "_KEEPERS", {})
    monkeypatch.setattr(claude_headless, "_ACTIVE_CLIS", set())

    agent = registry.get("claude")
    monkeypatch.setattr(agent, "_own_sdk", None)
    monkeypatch.setattr(agent, "_server", None, raising=False)

    for cached in (
        claude._child_details,
        claude._child_files,
    ):
        cached.cache_clear()

    return SimpleNamespace(
        projects=projects,
        local_app=local_app,
        roaming_app=roaming_app,
        teleply_data=teleply_data,
        agent=agent,
    )


def _write_desktop_index(env, session_id: str, cli_id: str, cwd: str, *, origin: str = "", title: str = "桌面会话") -> Path:
    idx_dir = env.roaming_app / "Claude" / "claude-code-sessions" / "org" / "proj"
    idx_dir.mkdir(parents=True, exist_ok=True)
    path = idx_dir / f"{session_id}.json"
    path.write_text(
        json.dumps(
            {
                "sessionId": session_id,
                "cliSessionId": cli_id,
                "cwd": cwd,
                "originCwd": origin or cwd,
                "title": title,
                "lastActivityAt": 1_760_000_000_000,
                "isArchived": False,
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )
    return path


def test_headless_nested_workflows_flat_collision_and_non_subagent_ignored(isolated_claude_env, tmp_path):
    env = isolated_claude_env
    cli_id = "11111111-1111-1111-1111-111111111111"
    work = tmp_path / "work_repo"
    work.mkdir()
    claude_headless.write_session_index(cli_id, cwd=str(work), title="后台主任务")

    proj = env.projects / _slug(str(work))
    proj.mkdir(parents=True)
    (proj / f"{cli_id}.jsonl").write_text(_user_line("主任务开始", sidechain=False), encoding="utf-8")

    sub_root = proj / cli_id / "subagents"
    wf1 = sub_root / "workflows" / "wf_alpha"
    wf2 = sub_root / "workflows" / "wf_beta"
    model_calls = sub_root / "model-calls"
    for folder in (wf1, wf2, model_calls):
        folder.mkdir(parents=True)

    # Same agent filename across flat + wf_alpha + wf_beta must produce 3 distinct IDs
    (sub_root / "agent-a1.jsonl").write_text(
        _user_line("平铺任务指令") + _assistant_line("平铺完成"), encoding="utf-8"
    )
    (sub_root / "agent-a1.meta.json").write_text(
        json.dumps({"description": "传统平铺任务", "finished": True}, ensure_ascii=False), encoding="utf-8"
    )

    (wf1 / "agent-a1.jsonl").write_text(
        _user_line("核对 alpha 工作流") + _assistant_line("alpha 已完成"), encoding="utf-8"
    )
    (wf1 / "agent-a1.meta.json").write_text(
        json.dumps({"workflowPhase": "review", "description": "核对子代理路径", "finished": True}, ensure_ascii=False),
        encoding="utf-8",
    )

    (wf2 / "agent-a1.jsonl").write_text(_user_line("执行 beta 验证"), encoding="utf-8")
    (wf2 / "agent-a1.meta.json").write_text(
        json.dumps({"workflowPhase": "verify", "description": "验证分页读取"}, ensure_ascii=False), encoding="utf-8"
    )

    # Non-subagent artifacts must NOT be listed as subagents
    (model_calls / "calls.jsonl.record").write_text('{"call": 1}\n', encoding="utf-8")
    (model_calls / "other.jsonl").write_text(_user_line("不是子代理"), encoding="utf-8")
    (wf1 / "notes.json").write_text('{"note": "ignore"}', encoding="utf-8")
    (wf1 / "agent-.jsonl").write_text(_user_line("空后缀忽略"), encoding="utf-8")

    agent = env.agent
    parent_id = f"local_{cli_id}"
    tops = agent.catalog_entries(20)
    assert [r["id"] for r in tops] == [parent_id]

    kids = tops[0]["children"]
    assert len(kids) == 3
    by_id = {k["id"]: k for k in kids}
    assert set(by_id) == {
        f"{parent_id}::subagent::a1",
        f"{parent_id}::subagent::workflows/wf_alpha/a1",
        f"{parent_id}::subagent::workflows/wf_beta/a1",
    }

    assert by_id[f"{parent_id}::subagent::a1"]["title"] == "传统平铺任务"
    assert by_id[f"{parent_id}::subagent::a1"]["status"] == "idle"
    assert by_id[f"{parent_id}::subagent::workflows/wf_alpha/a1"]["title"] == "review · 核对子代理路径"
    assert by_id[f"{parent_id}::subagent::workflows/wf_alpha/a1"]["status"] == "idle"
    assert by_id[f"{parent_id}::subagent::workflows/wf_beta/a1"]["title"] == "verify · 验证分页读取"
    assert by_id[f"{parent_id}::subagent::workflows/wf_beta/a1"]["status"] == "running"

    # All discovered children are readonly and readable with their own messages
    history = History()
    expected_texts = {
        f"{parent_id}::subagent::a1": "平铺任务指令",
        f"{parent_id}::subagent::workflows/wf_alpha/a1": "核对 alpha 工作流",
        f"{parent_id}::subagent::workflows/wf_beta/a1": "执行 beta 验证",
    }
    for cid, expected in expected_texts.items():
        caps = agent.capabilities_now(None, cid)["capabilities"]
        assert caps["send_modes"] == []
        assert not any(caps[k] for k in ("stop", "approve", "answer", "settings"))
        assert agent.read(cid)["messages"][0]["text"] == expected
        assert history.conversation("claude", cid)["messages"][0]["text"] == expected


def test_52_subagents_performance_incremental_cache_and_pagination(isolated_claude_env, tmp_path, monkeypatch):
    env = isolated_claude_env
    cli_id = "99999999-9999-9999-9999-999999999999"
    work = tmp_path / "perf_proj"
    work.mkdir()
    claude_headless.write_session_index(cli_id, cwd=str(work), title="52 子代理性能测试")

    sub_root = env.projects / _slug(str(work)) / cli_id / "subagents"
    wf = sub_root / "workflows" / "wf_batch"
    model_calls = sub_root / "model-calls"
    wf.mkdir(parents=True)
    model_calls.mkdir(parents=True)
    (model_calls / "calls.jsonl.record").write_text('{"ignored": true}\n', encoding="utf-8")

    # 52 pairs = 104 files, each ~80 KiB (simulating large subagent logs without finished=true in meta)
    filler = _assistant_line("填充内容 " * 400, stop_reason="tool_use")
    large_body = _user_line("任务起点") + filler * 24 + _assistant_line("最终结论", stop_reason="end_turn")
    assert len(large_body.encode("utf-8")) > 64 * 1024

    for idx in range(52):
        stem = f"agent-w{idx:03d}"
        (wf / f"{stem}.jsonl").write_text(large_body, encoding="utf-8")
        (wf / f"{stem}.meta.json").write_text(
            json.dumps({"workflowPhase": "phase1", "description": f"任务 {idx:02d}"}, ensure_ascii=False),
            encoding="utf-8",
        )

    parse_calls = []
    tail_sizes = []
    orig_parse = chats.parse_claude
    orig_tail = chats.read_tail

    def spy_parse(lines, *args, **kwargs):
        parse_calls.append(len(lines))
        return orig_parse(lines, *args, **kwargs)

    def spy_tail(path, nbytes):
        tail_sizes.append(nbytes)
        return orig_tail(path, nbytes)

    monkeypatch.setattr(chats, "parse_claude", spy_parse)
    monkeypatch.setattr(chats, "read_tail", spy_tail)

    agent = env.agent
    parent_id = f"local_{cli_id}"

    # 1) Cold load: all 52 found, fast tail only (32 KiB, never full file)
    tops = agent.catalog_entries(10)
    assert len(tops[0]["children"]) == 52
    assert len(parse_calls) == 52
    assert all(sz <= 32 * 1024 for sz in tail_sizes)
    assert all(k["status"] == "idle" and k["readable"] is True for k in tops[0]["children"])
    assert tops[0]["children"][0]["title"].startswith("phase1 · 任务 ")

    # 2) Warm refresh + HTTP pagination past CHILDREN_SHOWN=30 + find -> ZERO re-parses!
    parse_calls.clear()
    tail_sizes.clear()
    tops2 = agent.catalog_entries(10)
    assert len(tops2[0]["children"]) == 52
    page2 = _children_http(parent_id, offset=30, limit=50)
    assert page2["total"] == 52
    assert len(page2["items"]) == 22
    found = agent.find(page2["items"][0]["id"])
    assert found["readable"] is True
    assert parse_calls == []
    assert tail_sizes == []

    # 3) Modify ONLY 1 of the 52 files -> only that 1 file is re-parsed (NOT all 52!)
    target_log = wf / "agent-w000.jsonl"
    with target_log.open("a", encoding="utf-8") as handle:
        handle.write(_user_line("追加一轮"))
    tops3 = agent.catalog_entries(10)
    assert len(tops3[0]["children"]) == 52
    assert len(parse_calls) == 1
    assert len(tail_sizes) == 1
