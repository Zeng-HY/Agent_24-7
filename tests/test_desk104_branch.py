"""The desktop's send_message_to_thread cannot switch collaboration modes."""
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

import codex_apptools
import codex_session
from archives import CodexRefused
from test_pocket102_plan import make_body, plan_env
from test_reading_tools import edge
from test_wave101_catalog import CatalogHarness


@pytest.mark.parametrize("change", ["", "parent", "cwd", "sandbox", "policy", "roots", "reviewer"])
def test_pinned_fork_is_explicit_and_checked(plan_env, monkeypatch, change):
    env = plan_env
    tid, child = env.tid_a, env.tid_b
    plan = env.produce_ready_plan(tid, text="original plan content")
    orig_state = codex_apptools.latest_turn_state
    real_call = codex_session.Session.call
    started = len(env.peer.dispatches)
    forks = []

    def state(path):
        s = orig_state(path)
        s["plan_context"] = dict(mode="plan", turn_id=plan["turn_id"], cwd=str(env.tmp_path),
                                 sandbox={"type": "read-only"}, policy="on-request", reviewer="user")
        return s

    def call(session, method, params, *args, **kwargs):
        if method == "thread/fork":
            assert params == dict(threadId=tid, lastTurnId=plan["turn_id"], excludeTurns=True,
                                  deferGoalContinuation=True)
            forks.append(params)
            return dict(
                thread=dict(id=child, forkedFromId=tid if change != "parent" else child,
                            cwd=str(env.tmp_path) if change != "cwd" else "different", status={"type": "idle"}),
                approvalPolicy="never" if change == "policy" else "on-request",
                approvalsReviewer="auto_review" if change == "reviewer" else "user",
                sandbox=dict(type="workspaceWrite" if change == "sandbox" else "readOnly",
                             writableRoots=["other"] if change == "roots" else []),
            )
        return real_call(session, method, params, *args, **kwargs)

    monkeypatch.setattr(codex_apptools, "latest_turn_state", state)
    monkeypatch.setattr(codex_session.Session, "call", call)
    env.peer.fail_resume_once = CodexRefused("thread already has an active writer")
    with pytest.raises(codex_apptools.AppToolsError) as err:
        env.bridge.send_planned(make_body(tid, "placeholder", plan_id=plan["id"]))
    assert err.value.code == "plan_needs_branch" and err.value.not_submitted
    assert not forks and len(env.peer.dispatches) == started
    req = make_body(tid, "placeholder", plan_id=plan["id"], plan_branch=True)
    if change:
        with pytest.raises(codex_apptools.AppToolsError) as err:
            env.bridge.send_planned(req)
        assert err.value.not_submitted and len(env.peer.dispatches) == started
        return
    result = env.bridge.send_planned(req)
    assert result["branch_id"] == child
    assert env.bridge.native.current(child) and not env.bridge.native.current(tid)
    assert env.bridge.send_planned(req)["branch_id"] == child
    assert len(forks) == 1 and len(env.peer.dispatches) == started + 1
    sent = env.peer.dispatches[-1]
    assert sent["mode"] == "default" and sent["thread_id"] == child
    assert plan["text"] in sent["prompt"] and "placeholder" not in sent["prompt"]
    original = env.bridge.status(tid, fresh=True)["plan"]
    assert not original["ready"] and original["branch_id"] == child
    env.complete_latest_execution(child)


@pytest.mark.parametrize("confirm", [True, False])
def test_branch_prompt_in_desktop_console(edge, confirm):
    context = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = context.new_page()
    h = CatalogHarness(page)
    plan = dict(id="plan-001", source_id="source", text="核对第一步", ready=True)
    sends = []

    def service(route, request):
        url = urlsplit(request.url)
        tid = parse_qs(url.query).get("id", [""])[0]
        if tid == "cx-1" and url.path == "/api/chat":
            return route.fulfill(json=dict(app="codex", id=tid, title="原对话", status="idle",
                                            messages=[dict(id="source", role="assistant", text=plan["text"])]))
        if tid == "cx-1" and url.path == "/api/codex/state":
            return route.fulfill(json=dict(available=True, running=False, status="idle", questions=[],
                                            settings={"mode": "plan"}, plan=plan))
        if url.path == "/api/codex/send":
            sends.append(request.post_data_json)
            if len(sends) == 1:
                return route.fulfill(status=409, json=dict(error="需要分叉", not_submitted=True,
                                                           code="plan_needs_branch"))
            plan.update(ready=False, branch_id="cx-2")
            return route.fulfill(json=dict(accepted=True, branch_id="cx-2", text="已提交"))
        if url.path == "/api/codex/receipt":
            return route.fulfill(json={"state": "rejected"})
        return route.fallback()

    try:
        page.route("**/api/**", service)
        h.open_console()
        h.open_chat("codex", "cx-1")
        page.locator("#cvText").fill("不应被提交的草稿")
        page.locator(".codex-card button", has_text="执行计划").click(timeout=6000)
        expect(page.locator("#confirmText")).to_contain_text("同一工作目录")
        assert len(sends) == 1 and "plan_branch" not in sends[0]
        page.locator("#confirmSheet button", has_text="确定" if confirm else "取消").click()
        if confirm:
            page.wait_for_function("cur?.id==='cx-2'", timeout=6000)
            assert len(sends) == 2 and sends[1]["plan_branch"] is True
            assert sends[0]["request_id"] != sends[1]["request_id"]
            h.open_chat("codex", "cx-1")
            expect(page.get_by_text("查看执行分支", exact=True)).to_be_visible()
        else:
            expect(page.locator("#confirmSheet")).to_be_hidden()
            assert len(sends) == 1
        expect(page.locator("#cvText")).to_have_value("不应被提交的草稿")
        assert all(s["plan_id"] == plan["id"] and "草稿" not in s["text"] for s in sends)
        assert not h.errors
    finally:
        context.close()


def test_live_approval_survives_failed_thread_metadata_read(plan_env):
    from types import SimpleNamespace

    env = plan_env
    tid = env.tid_a
    waiting = [dict(id="approval:q", status="pending", kind="approval", answerable=True,
                    request_id="hook-7", turn_id="turn1")]
    env.bridge.hooks = SimpleNamespace(note_phone_viewing=lambda _: None, trust_status=lambda: "enabled",
                                       pending_cards=lambda key: waiting if key == tid else [])
    for expected in (1, 0):
        env.peer.fail_read_thread_once = codex_apptools.AppToolsError("temporary pipe failure")
        state = env.bridge.status(tid, fresh=True)
        assert not state["available"]
        assert len(state["questions"]) == expected
        if expected:
            assert state["questions"][0]["answer_revision"]
            assert state["status"] == "waiting"
        waiting.clear()
