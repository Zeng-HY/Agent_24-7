"""Native operation state, approvals and continuing goals using an isolated Codex peer."""

import json
import sqlite3
from pathlib import Path

import pytest
import chats
import codex_mobile
from codex_apptools import AppToolsError
from test_wave101_native import bridge, body


def log_plan(path, tid="turn1", text="Review the change.", state="task_complete", ident="plan-1"):
    with path.open("a", encoding="utf8") as log:

        def write(kind, **props):
            log.write(
                json.dumps(
                    dict(
                        type="event_msg",
                        timestamp="2026-12-18T05:00:00Z",
                        payload=dict(type=kind, turn_id=tid, **props),
                    )
                )
                + "\n"
            )

        write("task_started")
        write("item_completed", item=dict(id=ident, type="Plan", text=text))
        write(state)


def test_executes_only_authoritative_plan_even_on_duplicate_click(bridge):
    b, tid, peer = bridge
    log_plan(b._thread_file(tid))
    state = b.status(tid, True)
    p = state["plan"]
    assert p["ready"] and p["turn_id"] == "turn1" and p["text"] == "Review the change."
    assert p["source_id"] == "plan-1" and p["id"] != p["source_id"]
    req = body(tid, "请执行手机替换的内容", plan_id=p["id"], settings=dict(mode="plan"))
    r = b.send_planned(req)
    assert r["accepted"] and r["settings"]["mode"] == "default"
    assert peer.calls[-1][0] == "turn/start"
    assert peer.calls[-1][1]["input"][0]["text"].endswith(p["text"])
    assert "手机替换" not in r["compiled_prompt"]
    assert b.send_planned(req)["accepted"]
    o = b.native.current(tid)
    o._notify("turn/completed", dict(threadId=tid, turn=dict(status="completed", id="actual")))
    assert o.released.wait(2)
    # The file may not yet contain the acknowledgement. The delivery ledger still claims it.
    with pytest.raises(AppToolsError) as exc:
        b.send_planned(body(tid, "再次执行", plan_id=p["id"]))
    assert exc.value.not_submitted
    assert sum(method == "turn/start" for method, _ in peer.calls) == 1


def test_plan_cannot_be_reused_after_revision_or_abort(bridge):
    b, tid, peer = bridge
    path = b._thread_file(tid)
    log_plan(path)
    p = b.status(tid, True)["plan"]
    for kwargs in [dict(references=[{"kind": "chat"}]), dict(attachments=["image"])]:
        with pytest.raises(AppToolsError):
            b.send_planned(body(tid, "执行", plan_id=p["id"], **kwargs))
    log_plan(path, text="不同内容")
    assert p["id"] != b.status(tid, True)["plan"]["id"]
    with pytest.raises(AppToolsError):
        b.send_planned(body(tid, "执行", plan_id=p["id"]))
    log_plan(path, tid="turn2", state="turn_aborted")
    assert b.status(tid, True)["plan"] is None
    assert not peer.calls


def test_state_support_is_model_aware_and_goal_scoped(bridge, tmp_path, monkeypatch):
    b, tid, peer = bridge
    monkeypatch.setattr(chats, "CODEX_HOME", tmp_path)
    assert not b.status(tid, True)["mobile_actions"]["goal_known"]
    with sqlite3.connect(tmp_path / "goals_1.sqlite") as db:
        db.execute(
            "create table thread_goals(thread_id text,goal_id text,objective text,status text,updated_at_ms int)"
        )
        db.execute("insert into thread_goals values ('other','id1','unrelated','active',1)")
        db.execute("insert into thread_goals values (?,?,?,?,?)", (tid, "id2", "test task", "paused", 2))
    actions = b.status(tid, True)["mobile_actions"]
    assert actions["goal_known"] and actions["goal"]["objective"] == "test task"
    assert actions["goal"]["status"] == "paused"
    assert actions["commands"] == ["compact", "plan", "goal", "persistent"]
    assert codex_mobile.available_commands([{"efforts": ["high"]}], True) == ["compact", "plan", "goal"]
    assert codex_mobile.available_commands([], False) == []
    assert codex_mobile.read_goal("missing") == (True, None)
    assert not peer.calls


def test_continuation_stays_attached_until_stopped(bridge):
    b, tid, peer = bridge
    b.send_planned(body(tid, "/goal sample", settings=dict(model="older", effort="medium")))
    s = b.native.current(tid)
    s._notify("thread/goal/updated", dict(threadId=tid, goal=dict(status="active")))
    s._notify("turn/completed", dict(threadId=tid, turn=dict(id="actual", status="completed")))
    assert not s.terminal.is_set()
    s._notify("turn/started", dict(threadId=tid, turn=dict(id="continuation")))
    assert s.turn == "continuation"
    assert b.status(tid, True)["active_turn_id"] == "continuation"
    s._notify("turn/completed", dict(threadId=tid, turn=dict(id="actual", status="completed")))
    assert not s.terminal.is_set()
    s._notify("thread/goal/updated", dict(threadId=tid, goal=dict(status="complete")))
    s._notify("turn/completed", dict(threadId=tid, turn=dict(id="continuation", status="completed")))
    assert s.terminal.is_set()
