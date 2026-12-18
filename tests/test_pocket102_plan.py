"""Offline synthetic acceptance tests for app-tools Codex execution plan confirmation and retry.

Scope:
- Purely synthetic, offline fixtures modeled after tests/test_wave101_native.py.
- Does not couple to private plan storage structures, internal helper names, or fixed
  prompt wrapper wording, and accepts either native Session (turn/start) or app-tools
  pipe (send_message_to_thread) execution backends.
- Verifies plan readiness lifecycle, plan execution payload/mode switch/idempotency,
  forged/expired plans, cross-session isolation, active-turn races on submit,
  uncertain disconnects vs pre-dispatch refusals, and isolation from phone draft
  images and references.
"""
from __future__ import annotations

import copy
import io
import json
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import app_paths
import chats
import codex_apptools
import codex_control
import codex_session as cs
import composer_references
from archives import ArchiveError, CodexRefused, CodexServer
from codex_apptools import AppToolsBridge, AppToolsError

MODELS = [
    dict(
        id="astra",
        name="Astra",
        efforts=["high", "persistent"],
        default_effort="high",
        service_tiers=[],
        images=True,
    ),
    dict(
        id="older",
        name="Older",
        efforts=["medium"],
        default_effort="medium",
        service_tiers=[],
        images=True,
    ),
]


def make_body(tid: str, text: str, *, intent: str = "auto", **kw) -> dict:
    return dict(id=tid, text=text, request_id=uuid.uuid4().hex, intent=intent, **kw)


def _iso_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _extract_input_text(items) -> str:
    parts: list[str] = []
    for item in items or []:
        if isinstance(item, dict) and isinstance(item.get("text"), str):
            parts.append(item["text"])
    return "\n".join(parts)


def assert_cleanly_rejected(bridge: AppToolsBridge, tid: str, rid: str, exc: Exception) -> None:
    """Assert a pre-dispatch rejection: safe to keep draft, never marked accepted or unconfirmed."""
    assert isinstance(exc, codex_control.ControlError)
    if hasattr(exc, "not_submitted"):
        assert exc.not_submitted is True, f"Expected not_submitted=True, got {exc!r}"
    state = bridge.receipt(tid, rid)["state"]
    assert state in ("unknown", "rejected"), f"Unexpected receipt state after rejection: {state!r}"


def assert_plan_object(plan: dict, *, expected_turn_id: str, expected_text: str) -> None:
    """Validate public bridge.status(tid, fresh=True)['plan'] contract without fixing id format."""
    assert isinstance(plan, dict), f"Expected plan dict, got {plan!r}"
    assert plan.get("ready") is True
    assert isinstance(plan.get("id"), str) and plan["id"].strip(), f"Expected non-empty plan id, got {plan!r}"
    assert plan.get("turn_id") == expected_turn_id
    assert plan.get("text") == expected_text


def assert_not_ready_plan(plan) -> None:
    assert plan is None or plan.get("ready") is False, f"Plan should not be ready: {plan!r}"


def assert_exited_plan_mode(result: dict, dispatch: dict) -> None:
    """Verify plan confirmation runs in default execution mode, never remaining in plan mode."""
    assert (result.get("settings") or {}).get("mode", "default") == "default"
    assert dispatch["mode"] != "plan"
    if dispatch["transport"] == "native":
        assert dispatch["mode"] == "default"


def _saved_image_files(images_root: Path) -> list[Path]:
    if not images_root.exists():
        return []
    return [p for p in images_root.rglob("*") if p.is_file()]


class FakePeer:
    """Synthetic dual-channel peer supporting both app-tools pipe and native Session RPC."""

    def __init__(self, env: "PlanEnv") -> None:
        self.env = env
        self.status_by_thread: dict[str, str] = {}
        self.rpc_calls: list[tuple[str, dict]] = []
        self.pipe_calls: list[tuple[str, dict]] = []
        self.dispatches: list[dict] = []
        self.steers: list[dict] = []
        self._turn_seq = 0
        self.fail_read_thread_once: Exception | None = None
        self.fail_resume_once: Exception | None = None
        self.fail_dispatch_uncertain: bool = False

    def next_turn_id(self) -> str:
        self._turn_seq += 1
        return f"turn-{self._turn_seq}"

    def thread_status(self, tid: str) -> str:
        return self.status_by_thread.get(tid, "idle")

    def supports_fork(self, pipe_name: str | None = None) -> bool:
        return False

    def read_thread(self, tid: str, *args, **kwargs) -> dict:
        self.pipe_calls.append(("read_thread", {"threadId": tid, "args": args, "kwargs": kwargs}))
        if self.fail_read_thread_once is not None:
            exc = self.fail_read_thread_once
            self.fail_read_thread_once = None
            raise exc
        return {"thread": {"id": tid, "status": {"type": self.thread_status(tid)}}}

    def send_message_to_thread(
        self,
        tid: str,
        prompt: str,
        *,
        turn_id: str | None = None,
        model: str | None = None,
        thinking: str | None = None,
        timeout: float = 30.0,
    ) -> dict:
        new_turn_id = self.next_turn_id()
        entry = {
            "transport": "apptools",
            "thread_id": tid,
            "turn_id": new_turn_id,
            "prompt": prompt,
            "input": None,
            "mode": "default",
            "model": model,
            "effort": thinking,
            "raw": {
                "threadId": tid,
                "prompt": prompt,
                "turn_id": turn_id,
                "model": model,
                "thinking": thinking,
            },
        }
        self.pipe_calls.append(("send_message_to_thread", entry["raw"]))
        self.dispatches.append(entry)
        if self.fail_dispatch_uncertain:
            raise AppToolsError(
                "Codex 管道连接已断开，结果未确认；不会自动重试",
                409,
                code="pipe_closed",
                not_submitted=False,
            )
        self.env.write_task_started(tid, new_turn_id)
        return {"success": True, "threadId": tid}


class PlanEnv:
    """Isolated multi-thread synthetic environment for app-tools Codex plan acceptance tests."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.tmp_path = tmp_path
        self.now = [1000.0]
        tag = uuid.uuid4().hex[:8]
        self.tid_a = f"thread-plan-alpha-{tag}"
        self.tid_b = f"thread-plan-beta-{tag}"
        self.rollouts: dict[str, Path] = {}
        self.items: dict[str, dict] = {}
        for tid in (self.tid_a, self.tid_b):
            path = tmp_path / f"rollout-{tid}.jsonl"
            path.write_text(
                json.dumps(
                    {
                        "timestamp": _iso_now(),
                        "type": "turn_context",
                        "payload": {"model": "astra", "effort": "high"},
                    },
                    ensure_ascii=False,
                )
                + "\n",
                encoding="utf-8",
            )
            self.rollouts[tid] = path
            self.items[tid] = {
                "id": tid,
                "app": "codex",
                "title": f"测试对话 {tid}",
                "cwd": str(tmp_path),
                "folder": tmp_path.name,
                "path": str(path),
            }

        monkeypatch.setattr(app_paths, "DATA", tmp_path / "app-data")
        monkeypatch.setattr(codex_apptools, "_list_pipes", lambda: ["codex-app-tools-synth-plan"])
        codex_apptools.reset_route_cache()
        codex_apptools.set_default_data_dir_override(tmp_path / "data")
        monkeypatch.setattr(cs, "available", lambda: True)
        monkeypatch.setattr(codex_control, "catalog", lambda: dict(models=MODELS))
        monkeypatch.setattr(CodexServer, "__init__", lambda self: None)
        monkeypatch.setattr(CodexServer, "close", lambda self: None)

        def _find(app: str, tid: str) -> dict:
            if app == "codex" and tid in self.items:
                return dict(self.items[tid])
            raise chats.ChatError("找不到这个对话")

        monkeypatch.setattr(chats, "find", _find)

        self.peer = FakePeer(self)
        self._sessions: list[cs.Session] = []

        env = self

        def fake_session_call(session: cs.Session, method: str, params: dict, timeout: float = 30):
            if session not in env._sessions:
                env._sessions.append(session)
            env.peer.rpc_calls.append((method, copy.deepcopy(params)))
            tid = params["threadId"]
            assert tid == session.tid and tid in env.items

            if method == "thread/resume":
                if env.peer.fail_resume_once is not None:
                    exc = env.peer.fail_resume_once
                    env.peer.fail_resume_once = None
                    raise exc
                return {"thread": {"id": tid, "status": {"type": env.peer.thread_status(tid)}}}

            if method == "turn/interrupt":
                return {}

            if method == "turn/steer":
                env.peer.steers.append(
                    {
                        "thread_id": tid,
                        "expected_turn_id": params.get("expectedTurnId"),
                        "prompt": _extract_input_text(params.get("input")),
                        "raw": copy.deepcopy(params),
                    }
                )
                return {}

            if method in ("thread/goal/set", "thread/goal/clear"):
                return {}

            if method == "thread/goal/get":
                return {"goal": None}

            if method == "thread/compact/start":
                turn_id = env.peer.next_turn_id()
                session._notify("turn/started", {"threadId": tid, "turn": {"id": turn_id}})
                return {}

            assert method == "turn/start", f"Unexpected Session.call method: {method!r}"
            new_turn_id = env.peer.next_turn_id()
            cm = params.get("collaborationMode") or {}
            dispatch_entry = {
                "transport": "native",
                "thread_id": tid,
                "turn_id": new_turn_id,
                "prompt": _extract_input_text(params.get("input")),
                "input": copy.deepcopy(params.get("input") or []),
                "mode": cm.get("mode") if isinstance(cm, dict) else None,
                "model": params.get("model"),
                "effort": params.get("effort"),
                "raw": copy.deepcopy(params),
            }
            env.peer.dispatches.append(dispatch_entry)

            if env.peer.fail_dispatch_uncertain:
                # Mirror real Session._read() EOF on backend disconnect so _retire finishes promptly.
                session.terminal.set()
                raise ArchiveError("Codex 后台进程意外退出了", 503)

            env.write_task_started(tid, new_turn_id)
            session._notify("turn/started", {"threadId": tid, "turn": {"id": new_turn_id}})
            session._notify(
                "item/started",
                {"threadId": tid, "item": {"id": f"msg-{new_turn_id}", "type": "userMessage"}},
            )
            return {"turn": {"id": new_turn_id}}

        monkeypatch.setattr(cs.Session, "call", fake_session_call)

        skill_file = tmp_path / ".codex" / "skills" / "demo-skill" / "SKILL.md"
        skill_file.parent.mkdir(parents=True, exist_ok=True)
        skill_file.write_text(
            "---\nname: demo-skill\ndescription: 合成验收技能\n---\nDemo body\n",
            encoding="utf-8",
        )
        self.legacy = codex_control.Bridge()
        self.legacy.data_root = tmp_path / "attachments"
        self.legacy.references = composer_references.References(
            SimpleNamespace(catalog=lambda: list(self.items.values())),
            home=tmp_path,
        )
        self.bridge = AppToolsBridge(
            self.legacy,
            client=self.peer,
            data_dir=tmp_path / "data",
            clock=lambda: self.now[0],
            enable_background_drain=False,
            enable_background_watch=False,
        )

    def advance_clock(self, seconds: float) -> None:
        self.now[0] += seconds

    def append_rollout(self, tid: str, record: dict) -> None:
        with self.rollouts[tid].open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(record, ensure_ascii=False) + "\n")

    def write_task_started(self, tid: str, turn_id: str) -> None:
        self.append_rollout(
            tid,
            {
                "timestamp": _iso_now(),
                "type": "event_msg",
                "payload": {"type": "task_started", "turn_id": turn_id},
            },
        )

    def write_task_complete(self, tid: str, turn_id: str) -> None:
        self.append_rollout(
            tid,
            {
                "timestamp": _iso_now(),
                "type": "event_msg",
                "payload": {"type": "task_complete", "turn_id": turn_id},
            },
        )

    def write_turn_aborted(self, tid: str, turn_id: str) -> None:
        self.append_rollout(
            tid,
            {
                "timestamp": _iso_now(),
                "type": "event_msg",
                "payload": {"type": "turn_aborted", "turn_id": turn_id},
            },
        )

    def start_plan_turn(
        self,
        tid: str,
        prompt: str = "请给出执行计划",
        *,
        use_slash: bool = False,
        settings: dict | None = None,
    ) -> tuple[cs.Session, str]:
        if use_slash:
            req = make_body(
                tid,
                f"/plan {prompt}",
                settings=settings or dict(model="astra", effort="high", mode="default"),
            )
        else:
            req = make_body(
                tid,
                prompt,
                settings=settings or dict(model="astra", effort="high", mode="plan"),
            )
        res = self.bridge.send_planned(req)
        assert res["accepted"] is True
        assert self.peer.dispatches[-1]["transport"] == "native"
        assert self.peer.dispatches[-1]["mode"] == "plan"
        session = self.bridge.native.current(tid)
        assert session is not None and session.turn
        return session, session.turn

    def emit_plan(
        self,
        session: cs.Session,
        tid: str,
        turn_id: str,
        *,
        item_id: str = "p1",
        text: str = "# Sample",
    ) -> None:
        session._notify(
            "item/completed",
            {
                "threadId": tid,
                "turnId": turn_id,
                "item": {"type": "plan", "id": item_id, "text": text},
            },
        )

    def finish_session(
        self,
        session: cs.Session,
        tid: str,
        turn_id: str,
        *,
        status: str = "completed",
    ) -> None:
        if status == "completed":
            self.write_task_complete(tid, turn_id)
        else:
            self.write_turn_aborted(tid, turn_id)
        session._notify("turn/completed", {"threadId": tid, "turn": {"id": turn_id, "status": status}})
        assert session.released.wait(2), "Session retirement thread did not release in time"

    def produce_ready_plan(
        self,
        tid: str,
        *,
        item_id: str = "p1",
        text: str = "# Sample",
        prompt: str = "请给出执行计划",
        use_slash: bool = False,
        settings: dict | None = None,
    ) -> dict:
        session, turn_id = self.start_plan_turn(tid, prompt, use_slash=use_slash, settings=settings)
        self.emit_plan(session, tid, turn_id, item_id=item_id, text=text)
        self.finish_session(session, tid, turn_id, status="completed")
        st = self.bridge.status(tid, fresh=True)
        assert st["running"] is False
        plan = st["plan"]
        assert_plan_object(plan, expected_turn_id=turn_id, expected_text=text)
        return plan

    def complete_latest_execution(self, tid: str, *, status: str = "completed") -> None:
        session = self.bridge.native.current(tid)
        if session is not None:
            self.finish_session(session, tid, session.turn, status=status)
            return
        matching = [d for d in self.peer.dispatches if d["thread_id"] == tid]
        if matching:
            turn_id = matching[-1]["turn_id"]
            if status == "completed":
                self.write_task_complete(tid, turn_id)
            else:
                self.write_turn_aborted(tid, turn_id)

    def upload_phone_image(self, tid: str, name: str = "phone-draft.png") -> dict:
        buf = io.BytesIO()
        Image.new("RGB", (8, 8), (32, 128, 224)).save(buf, format="PNG")
        return self.legacy.upload(tid, name, buf.getvalue(), "codex")

    def demo_skill_reference(self, tid: str) -> dict:
        rows = self.legacy.references.search("codex", tid, "skill")["items"]
        assert rows, "Expected synthetic demo-skill reference"
        return rows[0]

    def close(self) -> None:
        for tid in list(self.items):
            session = self.bridge.native.current(tid)
            if session is not None:
                session.terminal.set()
                session.released.wait(2)
        for session in self._sessions:
            if not session.terminal.is_set():
                session.terminal.set()
            session.released.wait(2)
        self.bridge.close()
        codex_apptools.reset_route_cache()
        codex_apptools.set_default_data_dir_override(None)


@pytest.fixture
def plan_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    env = PlanEnv(tmp_path, monkeypatch)
    yield env
    env.close()


# ---------------------------------------------------------------------------
# Positive tests: readiness lifecycle, execution payload, mode exit, idempotency
# ---------------------------------------------------------------------------


def test_plan_not_ready_while_running_then_ready_after_complete(plan_env: PlanEnv):
    """A plan item emitted mid-turn is never ready until task_complete + turn/completed."""
    tid = plan_env.tid_a
    plan_text = "# Sample\n1. Inspect files\n2. Apply minimal patch"
    session, turn_id = plan_env.start_plan_turn(tid, "请制定改造计划")
    plan_env.emit_plan(session, tid, turn_id, item_id="p1", text=plan_text)

    # Still running: plan must not be advertised as ready yet.
    running_state = plan_env.bridge.status(tid, fresh=True)
    assert running_state["running"] is True
    assert_not_ready_plan(running_state["plan"])

    # Once completed in rollout + Session event, status(fresh=True)['plan'] exposes ready contract.
    plan_env.finish_session(session, tid, turn_id, status="completed")
    ready_state = plan_env.bridge.status(tid, fresh=True)
    assert ready_state["running"] is False
    assert_plan_object(ready_state["plan"], expected_turn_id=turn_id, expected_text=plan_text)


def test_execute_confirmed_plan_embeds_text_exits_plan_mode_and_is_idempotent(plan_env: PlanEnv):
    """Confirming by plan_id embeds plan body, runs in default mode, and replays idempotently."""
    tid = plan_env.tid_a
    plan_text = "# Sample Execution Plan\n- Step Alpha: update module\n- Step Beta: run pytest"
    plan = plan_env.produce_ready_plan(tid, item_id="p1", text=plan_text)
    before = len(plan_env.peer.dispatches)

    exec_req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    first = plan_env.bridge.send_planned(copy.deepcopy(exec_req))
    assert first["accepted"] is True
    assert first.get("intent") == "start"
    assert len(plan_env.peer.dispatches) == before + 1

    dispatch = plan_env.peer.dispatches[-1]
    assert dispatch["thread_id"] == tid
    assert plan_text in dispatch["prompt"]
    assert_exited_plan_mode(first, dispatch)
    assert plan_env.bridge.receipt(tid, exec_req["request_id"])["state"] == "accepted"

    # Idempotent replay with the same request_id while execution is still running: no second dispatch.
    replay_while_running = plan_env.bridge.send_planned(copy.deepcopy(exec_req))
    assert replay_while_running["accepted"] is True
    assert replay_while_running["request_id"] == exec_req["request_id"]
    assert len(plan_env.peer.dispatches) == before + 1

    # Complete the execution turn, then replay the same request_id again: still idempotent.
    plan_env.complete_latest_execution(tid, status="completed")
    replay_after_done = plan_env.bridge.send_planned(copy.deepcopy(exec_req))
    assert replay_after_done["accepted"] is True
    assert replay_after_done["request_id"] == exec_req["request_id"]
    assert len(plan_env.peer.dispatches) == before + 1

    # Reusing the same request_id for different payload must be refused without dispatching.
    mismatched = {**copy.deepcopy(exec_req), "text": "另一条不同消息"}
    with pytest.raises(codex_control.ControlError):
        plan_env.bridge.send_planned(mismatched)
    assert len(plan_env.peer.dispatches) == before + 1


def test_execute_plan_forces_exit_from_plan_mode_and_plan_slash_exits_persistent(plan_env: PlanEnv):
    """/plan from persistent drops to default effort; confirming plan_id exits stale mode='plan'."""
    tid = plan_env.tid_a
    plan_text = "# Sample Exit Plan Mode\n1. Switch back to normal execution"
    plan = plan_env.produce_ready_plan(
        tid,
        item_id="p-exit",
        text=plan_text,
        prompt="梳理发布清单",
        use_slash=True,
        settings=dict(model="astra", effort="persistent", mode="default"),
    )
    # Starting /plan from persistent must have reverted effort to model default ('high').
    assert plan_env.peer.dispatches[-1]["mode"] == "plan"
    assert plan_env.peer.dispatches[-1]["effort"] == "high"

    before = len(plan_env.peer.dispatches)
    stale_plan_mode_req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        settings=dict(model="astra", effort="high", mode="plan"),
    )
    result = plan_env.bridge.send_planned(stale_plan_mode_req)
    assert result["accepted"] is True
    assert len(plan_env.peer.dispatches) == before + 1
    dispatch = plan_env.peer.dispatches[-1]
    assert plan_text in dispatch["prompt"]
    assert_exited_plan_mode(result, dispatch)


# ---------------------------------------------------------------------------
# Negative tests: forged, expired, aborted/failed plans
# ---------------------------------------------------------------------------


def test_forged_plan_id_when_no_plan_exists_rejected(plan_env: PlanEnv):
    """Submitting a forged plan_id on a thread with no plan is cleanly rejected without dispatch."""
    tid = plan_env.tid_a
    req_no_plan = make_body(tid, "请执行这份计划。", plan_id="forged-plan-0001")
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req_no_plan)
    assert_cleanly_rejected(plan_env.bridge, tid, req_no_plan["request_id"], exc_info.value)
    assert plan_env.peer.dispatches == []


def test_spoofed_notifications_never_create_ready_plan(plan_env: PlanEnv):
    """Mismatched threadId/turnId or blank plan text notifications never produce a ready plan."""
    tid = plan_env.tid_a
    session, turn_id = plan_env.start_plan_turn(tid, "尝试空计划")
    plan_env.emit_plan(session, plan_env.tid_b, turn_id, item_id="p-other-thread", text="# Wrong Thread")
    plan_env.emit_plan(session, tid, "unrelated-turn-999", item_id="p-other-turn", text="# Wrong Turn")
    plan_env.emit_plan(session, tid, turn_id, item_id="p-blank", text="   \n\t  ")
    plan_env.finish_session(session, tid, turn_id, status="completed")
    assert_not_ready_plan(plan_env.bridge.status(tid, fresh=True)["plan"])
    assert plan_env.bridge.status(plan_env.tid_b, fresh=True)["plan"] is None


def test_forged_plan_id_rejected_when_real_plan_exists(plan_env: PlanEnv):
    """A tampered/mismatched plan_id is rejected and leaves the real ready plan intact."""
    tid = plan_env.tid_a
    real_plan = plan_env.produce_ready_plan(tid, item_id="p-real", text="# Genuine Plan")
    before = len(plan_env.peer.dispatches)
    forged_id = real_plan["id"] + "-tampered"
    req_forged = make_body(tid, "请执行这份计划。", plan_id=forged_id)
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req_forged)
    assert_cleanly_rejected(plan_env.bridge, tid, req_forged["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # Original ready plan remains intact after forged attempt.
    still_ready = plan_env.bridge.status(tid, fresh=True)["plan"]
    assert still_ready is not None and still_ready["ready"] is True and still_ready["id"] == real_plan["id"]


def test_expired_plan_rejected_after_newer_plan_newer_turn_or_consumption(plan_env: PlanEnv):
    """Superseded or already-executed plans cannot be executed with a new request_id."""
    tid = plan_env.tid_a

    # 1) Plan V1 superseded by Plan V2 -> V1 rejected, V2 executable with V2 text only.
    plan_v1 = plan_env.produce_ready_plan(tid, item_id="p-v1", text="# Plan V1")
    plan_v2 = plan_env.produce_ready_plan(tid, item_id="p-v2", text="# Plan V2")
    assert plan_v2["id"] != plan_v1["id"]

    before = len(plan_env.peer.dispatches)
    req_old = make_body(tid, "请执行这份计划。", plan_id=plan_v1["id"])
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req_old)
    assert_cleanly_rejected(plan_env.bridge, tid, req_old["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # Execute V2 cleanly and finish that turn.
    req_v2 = make_body(tid, "请执行这份计划。", plan_id=plan_v2["id"])
    res_v2 = plan_env.bridge.send_planned(req_v2)
    assert res_v2["accepted"] is True
    assert "# Plan V2" in plan_env.peer.dispatches[-1]["prompt"]
    assert "# Plan V1" not in plan_env.peer.dispatches[-1]["prompt"]
    plan_env.complete_latest_execution(tid, status="completed")

    # 2) Already-consumed V2 must not be ready or re-executable with a NEW request_id.
    assert_not_ready_plan(plan_env.bridge.status(tid, fresh=True)["plan"])
    before = len(plan_env.peer.dispatches)
    req_v2_again = make_body(tid, "请执行这份计划。", plan_id=plan_v2["id"])
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req_v2_again)
    assert_cleanly_rejected(plan_env.bridge, tid, req_v2_again["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # 3) Plan V3 superseded by a newer external completed turn in rollout -> not ready & rejected.
    plan_v3 = plan_env.produce_ready_plan(tid, item_id="p-v3", text="# Plan V3")
    plan_env.write_task_started(tid, "turn-external-after-v3")
    plan_env.write_task_complete(tid, "turn-external-after-v3")
    assert_not_ready_plan(plan_env.bridge.status(tid, fresh=True)["plan"])

    before = len(plan_env.peer.dispatches)
    req_v3 = make_body(tid, "请执行这份计划。", plan_id=plan_v3["id"])
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req_v3)
    assert_cleanly_rejected(plan_env.bridge, tid, req_v3["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before


@pytest.mark.parametrize("terminal_status", ["interrupted", "failed"])
def test_aborted_or_failed_plan_turn_is_never_ready_or_executable(
    plan_env: PlanEnv, terminal_status: str
):
    """A plan emitted in an interrupted or failed turn must never become ready or executable."""
    tid = plan_env.tid_a
    session, turn_id = plan_env.start_plan_turn(tid, "会被中断的计划")
    plan_env.emit_plan(session, tid, turn_id, item_id="p-aborted", text="# Incomplete Plan")
    plan_env.finish_session(session, tid, turn_id, status=terminal_status)

    st = plan_env.bridge.status(tid, fresh=True)
    assert st["running"] is False
    assert_not_ready_plan(st["plan"])

    candidate_id = st["plan"]["id"] if isinstance(st["plan"], dict) and st["plan"].get("id") else "p-aborted"
    before = len(plan_env.peer.dispatches)
    req = make_body(tid, "请执行这份计划。", plan_id=candidate_id)
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(req)
    assert_cleanly_rejected(plan_env.bridge, tid, req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before


# ---------------------------------------------------------------------------
# Negative tests: cross-session isolation
# ---------------------------------------------------------------------------


def test_cross_session_plan_isolation(plan_env: PlanEnv):
    """Plans are strictly scoped to their thread, including when server item ids collide."""
    tid_a, tid_b = plan_env.tid_a, plan_env.tid_b

    # 1) Plan on A does not leak into B's status, and B cannot confirm A's plan_id.
    plan_a = plan_env.produce_ready_plan(tid_a, item_id="p-alpha", text="# Plan Alpha")
    assert plan_env.bridge.status(tid_b, fresh=True)["plan"] is None

    before = len(plan_env.peer.dispatches)
    cross_req = make_body(tid_b, "请执行这份计划。", plan_id=plan_a["id"])
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(cross_req)
    assert_cleanly_rejected(plan_env.bridge, tid_b, cross_req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # 2) Both A and B have ready plans with distinct item ids: cross-submission fails both ways.
    plan_b = plan_env.produce_ready_plan(tid_b, item_id="p-beta", text="# Plan Beta")
    assert plan_a["id"] != plan_b["id"]

    before = len(plan_env.peer.dispatches)
    for target_tid, wrong_plan_id in ((tid_b, plan_a["id"]), (tid_a, plan_b["id"])):
        req = make_body(target_tid, "请执行这份计划。", plan_id=wrong_plan_id)
        with pytest.raises(codex_control.ControlError) as exc_info:
            plan_env.bridge.send_planned(req)
        assert_cleanly_rejected(plan_env.bridge, target_tid, req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # Each thread can still execute its own plan with its own plan text.
    res_a = plan_env.bridge.send_planned(make_body(tid_a, "请执行这份计划。", plan_id=plan_a["id"]))
    assert res_a["accepted"] is True
    assert "# Plan Alpha" in plan_env.peer.dispatches[-1]["prompt"]
    assert "# Plan Beta" not in plan_env.peer.dispatches[-1]["prompt"]
    plan_env.complete_latest_execution(tid_a, status="completed")

    res_b = plan_env.bridge.send_planned(make_body(tid_b, "请执行这份计划。", plan_id=plan_b["id"]))
    assert res_b["accepted"] is True
    assert "# Plan Beta" in plan_env.peer.dispatches[-1]["prompt"]
    assert "# Plan Alpha" not in plan_env.peer.dispatches[-1]["prompt"]
    plan_env.complete_latest_execution(tid_b, status="completed")

    # 3) Colliding raw item id ("p1") on both threads must not overwrite the other thread's plan.
    same_id_a = plan_env.produce_ready_plan(tid_a, item_id="p1", text="# Collide Alpha")
    same_id_b = plan_env.produce_ready_plan(tid_b, item_id="p1", text="# Collide Beta")
    assert plan_env.bridge.status(tid_a, fresh=True)["plan"]["text"] == "# Collide Alpha"
    assert plan_env.bridge.status(tid_b, fresh=True)["plan"]["text"] == "# Collide Beta"

    exec_a = plan_env.bridge.send_planned(make_body(tid_a, "请执行这份计划。", plan_id=same_id_a["id"]))
    assert exec_a["accepted"] is True
    assert "# Collide Alpha" in plan_env.peer.dispatches[-1]["prompt"]
    assert "# Collide Beta" not in plan_env.peer.dispatches[-1]["prompt"]
    plan_env.complete_latest_execution(tid_a, status="completed")

    exec_b = plan_env.bridge.send_planned(make_body(tid_b, "请执行这份计划。", plan_id=same_id_b["id"]))
    assert exec_b["accepted"] is True
    assert "# Collide Beta" in plan_env.peer.dispatches[-1]["prompt"]
    assert "# Collide Alpha" not in plan_env.peer.dispatches[-1]["prompt"]


# ---------------------------------------------------------------------------
# Negative tests: active new turn when submitting plan_id
# ---------------------------------------------------------------------------


def test_plan_rejected_when_pipe_reports_new_active_turn_on_submit(plan_env: PlanEnv):
    """Even right after status(fresh=True) cached idle, an active desktop turn must reject plan_id."""
    tid = plan_env.tid_a
    plan = plan_env.produce_ready_plan(tid, item_id="p-pipe-busy", text="# Plan Before Active Pipe")
    # Simulate desktop starting a new turn before the phone confirms.
    plan_env.peer.status_by_thread[tid] = "active"

    before = len(plan_env.peer.dispatches)
    for intent in ("auto", "queue"):
        req = make_body(tid, "请执行这份计划。", plan_id=plan["id"], intent=intent)
        with pytest.raises(codex_control.ControlError) as exc_info:
            plan_env.bridge.send_planned(req)
        assert_cleanly_rejected(plan_env.bridge, tid, req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before
    assert plan_env.peer.steers == []
    assert plan_env.bridge.queues.list_items(tid) == []


def test_plan_rejected_when_rollout_has_new_active_turn_despite_premature_idle(plan_env: PlanEnv):
    """A new open task_started in rollout invalidates readiness and rejects plan_id even if pipe says idle."""
    tid = plan_env.tid_a
    plan = plan_env.produce_ready_plan(tid, item_id="p-rollout-busy", text="# Plan Before Rollout Turn")

    # Rollout begins a newer turn while pipe prematurely reports idle.
    plan_env.peer.status_by_thread[tid] = "idle"
    plan_env.write_task_started(tid, "turn-newer-active")

    st = plan_env.bridge.status(tid, fresh=True)
    assert st["running"] is True
    assert_not_ready_plan(st["plan"])

    before = len(plan_env.peer.dispatches)
    for intent in ("auto", "queue"):
        req = make_body(tid, "请执行这份计划。", plan_id=plan["id"], intent=intent)
        with pytest.raises(codex_control.ControlError) as exc_info:
            plan_env.bridge.send_planned(req)
        assert_cleanly_rejected(plan_env.bridge, tid, req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before
    assert plan_env.peer.steers == []
    assert plan_env.bridge.queues.list_items(tid) == []


def test_plan_rejected_when_native_session_turn_is_active(plan_env: PlanEnv):
    """When another native Session turn is already running, plan_id never steers or starts a new turn."""
    tid = plan_env.tid_a
    plan = plan_env.produce_ready_plan(tid, item_id="p-native-busy", text="# Plan Before Native Turn")

    # Start another active native managed turn on the same thread.
    active_res = plan_env.bridge.send_planned(
        make_body(
            tid,
            "后台先跑一个其他任务",
            settings=dict(model="astra", effort="high", mode="default", managed=True),
        )
    )
    assert active_res["accepted"] is True
    active_session = plan_env.bridge.native.current(tid)
    assert active_session is not None and active_session.turn

    before = len(plan_env.peer.dispatches)
    for extra in ({}, {"expected_turn": active_session.turn}):
        req = make_body(tid, "请执行这份计划。", plan_id=plan["id"], **extra)
        with pytest.raises(codex_control.ControlError) as exc_info:
            plan_env.bridge.send_planned(req)
        assert_cleanly_rejected(plan_env.bridge, tid, req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before
    assert plan_env.peer.steers == []
    assert plan_env.bridge.queues.list_items(tid) == []


# ---------------------------------------------------------------------------
# Disconnect / uncertain outcome vs clean pre-dispatch refusal
# ---------------------------------------------------------------------------


def test_disconnect_during_plan_execution_is_uncertain_and_blocks_duplicate_resend(plan_env: PlanEnv):
    """A mid-dispatch disconnect yields not_submitted=False, dispatching receipt, and refuses same-id resend."""
    tid = plan_env.tid_a
    plan = plan_env.produce_ready_plan(tid, item_id="p-drop", text="# Sample Disconnect Plan")
    before = len(plan_env.peer.dispatches)

    exec_req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    plan_env.peer.fail_dispatch_uncertain = True

    before_sessions = len(plan_env._sessions)
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(copy.deepcopy(exec_req))
    assert getattr(exc_info.value, "not_submitted", False) is False
    assert len(plan_env.peer.dispatches) == before + 1

    # Wait for any native retirement thread triggered by disconnect to settle.
    for new_session in plan_env._sessions[before_sessions:]:
        assert new_session.released.wait(2)

    # Receipt must honestly remain 'dispatching' (uncertain), never fabricated 'accepted' or 'rejected'.
    rec_1 = plan_env.bridge.receipt(tid, exec_req["request_id"])
    rec_2 = plan_env.bridge.receipt(tid, exec_req["request_id"])
    assert rec_1["state"] == "dispatching"
    assert rec_2["state"] == "dispatching"

    # Once connection recovers, retrying the SAME request_id must refuse without dispatching again.
    plan_env.peer.fail_dispatch_uncertain = False
    with pytest.raises(codex_control.ControlError):
        plan_env.bridge.send_planned(copy.deepcopy(exec_req))
    assert len(plan_env.peer.dispatches) == before + 1
    assert plan_env.bridge.receipt(tid, exec_req["request_id"])["state"] == "dispatching"


def test_pre_dispatch_refusal_keeps_plan_ready_for_safe_retry(plan_env: PlanEnv):
    """A refusal before dispatch yields not_submitted=True, 0 dispatches, and allows safe retry."""
    tid = plan_env.tid_a
    plan_text = "# Sample Retryable Plan\n1. Safe retry after window/writer recovery"
    plan = plan_env.produce_ready_plan(tid, item_id="p-retry", text=plan_text)
    plan_env.advance_clock(10.0)  # expire status cache cleanly via public clock

    # Inject a pre-dispatch refusal on whichever pre-check runs first (read_thread or thread/resume).
    plan_env.peer.fail_read_thread_once = AppToolsError(
        "Codex 窗口没准备好，请先在电脑上打开 Codex 窗口再试",
        409,
        code="window_not_ready",
        not_submitted=True,
    )
    plan_env.peer.fail_resume_once = CodexRefused("thread already has an active writer")

    before = len(plan_env.peer.dispatches)
    first_req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    with pytest.raises(codex_control.ControlError) as exc_info:
        plan_env.bridge.send_planned(first_req)
    assert_cleanly_rejected(plan_env.bridge, tid, first_req["request_id"], exc_info.value)
    assert len(plan_env.peer.dispatches) == before

    # Clear remaining one-shot fault and verify plan is still ready and succeeds with a new request_id.
    plan_env.peer.fail_read_thread_once = None
    plan_env.peer.fail_resume_once = None
    still_ready = plan_env.bridge.status(tid, fresh=True)["plan"]
    assert still_ready is not None and still_ready["ready"] is True and still_ready["id"] == plan["id"]

    retry_req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    res = plan_env.bridge.send_planned(retry_req)
    assert res["accepted"] is True
    assert len(plan_env.peer.dispatches) == before + 1
    assert plan_text in plan_env.peer.dispatches[-1]["prompt"]
    assert_exited_plan_mode(res, plan_env.peer.dispatches[-1])


# ---------------------------------------------------------------------------
# Negative tests: phone draft images and references must not bleed into plan
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("leak_kind", ["attachments", "references", "both"])
def test_phone_images_and_references_do_not_bleed_into_plan(plan_env: PlanEnv, leak_kind: str):
    """Phone draft attachments/references sent with plan_id must never enter plan prompt or be consumed."""
    tid = plan_env.tid_a
    plan_text = "# Clean Plan Only\n1. Execute strictly from plan body"
    plan = plan_env.produce_ready_plan(tid, item_id="p-clean", text=plan_text)

    uploaded = plan_env.upload_phone_image(tid, "phone-draft.png")
    skill_ref = plan_env.demo_skill_reference(tid)
    assert plan_env.legacy.attachment(uploaded["id"], tid)["used"] is False

    req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        attachments=[],
        references=[],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    if leak_kind in ("attachments", "both"):
        req["attachments"] = [uploaded["id"]]
    if leak_kind in ("references", "both"):
        req["references"] = [skill_ref]

    before = len(plan_env.peer.dispatches)
    try:
        res = plan_env.bridge.send_planned(req)
    except codex_control.ControlError as exc:
        # Strategy A: backend refuses mixing attachments/references with plan_id.
        assert_cleanly_rejected(plan_env.bridge, tid, req["request_id"], exc)
        assert len(plan_env.peer.dispatches) == before
        still_ready = plan_env.bridge.status(tid, fresh=True)["plan"]
        assert still_ready is not None and still_ready["ready"] is True
    else:
        # Strategy B: backend strips/ignores attachments and references and runs only the plan.
        assert res["accepted"] is True
        assert len(plan_env.peer.dispatches) == before + 1
        dispatch = plan_env.peer.dispatches[-1]
        assert plan_text in dispatch["prompt"]
        assert_exited_plan_mode(res, dispatch)
        for forbidden in (
            "[附图]",
            "codex-images",
            uploaded["id"],
            "phone-draft.png",
            "demo-skill",
            "请使用以下技能",
            "SKILL.md",
        ):
            assert forbidden not in dispatch["prompt"], f"Leaked {forbidden!r} into plan prompt"
        for item in dispatch["input"] or []:
            if isinstance(item, dict):
                assert item.get("type") not in ("localImage", "image", "skill")

    # Under BOTH strategies: phone draft photo stays unused, uncopied, and unattached to plan history.
    assert plan_env.legacy.attachment(uploaded["id"], tid)["used"] is False
    assert _saved_image_files(plan_env.bridge.images_root) == []
    assert not any(
        row.get("request_id") == req["request_id"]
        for row in plan_env.bridge.message_images(tid)
    )


def test_unused_phone_draft_image_stays_untouched_on_clean_plan_confirm(plan_env: PlanEnv):
    """An unused phone draft photo sitting in storage must not bleed into a clean plan confirmation."""
    tid = plan_env.tid_a
    plan_text = "# Clean Confirm\n1. Proceed without draft photo"
    plan = plan_env.produce_ready_plan(tid, item_id="p-clean-draft", text=plan_text)
    uploaded = plan_env.upload_phone_image(tid, "unrelated-draft.png")

    req = make_body(
        tid,
        "请执行这份计划。",
        plan_id=plan["id"],
        attachments=[],
        references=[],
        settings=dict(model="astra", effort="high", mode="default"),
    )
    res = plan_env.bridge.send_planned(req)
    assert res["accepted"] is True
    dispatch = plan_env.peer.dispatches[-1]
    assert plan_text in dispatch["prompt"]
    assert "[附图]" not in dispatch["prompt"]
    assert uploaded["id"] not in dispatch["prompt"]
    assert plan_env.legacy.attachment(uploaded["id"], tid)["used"] is False
    assert _saved_image_files(plan_env.bridge.images_root) == []
    assert plan_env.bridge.message_images(tid) == []
