"""Offline synthetic browser tests for desktop failed plan retry and draft isolation (dev.104)."""
import json
import time
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge

PLAN_PLACEHOLDER = "请执行这份计划。"
OCCUPIED_ERROR = "该会话仍由 Codex 客户端占用。请在原客户端切走，释放后再试。"
PIXEL = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="


class PlanScene(Scene):
    def __init__(self, page):
        self.codex_state = {
            "available": True,
            "route": "apptools",
            "running": False,
            "status": "idle",
            "compacting": False,
            "settings": {"model": "gpt-5.4", "effort": "high", "mode": "default"},
            "catalog": {
                "models": [
                    {"id": "gpt-5.4", "name": "GPT-5.4", "efforts": ["medium", "high"], "default_effort": "high"}
                ]
            },
            "questions": [],
            "queued": [],
            "plan": None,
            "capabilities_now": {
                "settings": ["model", "effort", "mode"],
                "stop": True,
                "queue": True,
                "steer": True,
                "send_modes": ["send", "steer", "queue"],
            },
        }
        self.codex_state_status = 200
        self.codex_send_handler = None
        self.codex_receipt_handler = None
        self.codex_sends = []
        self.agent_sends = []
        self.fresh_state_calls = []
        super().__init__(page)

    def route(self, route, request):
        url = urlsplit(request.url)
        query = parse_qs(url.query)
        if url.path == "/api/codex/state":
            self.requests.append((url, time.monotonic()))
            if query.get("fresh") == ["1"] and query.get("silent") == ["1"]:
                self.fresh_state_calls.append(dict(query))
            if self.codex_state_status != 200:
                return route.fulfill(
                    status=self.codex_state_status,
                    json={"error": "状态服务暂时不可用"},
                )
            return route.fulfill(json=self.codex_state)
        if url.path == "/api/codex/send":
            self.requests.append((url, time.monotonic()))
            payload = request.post_data_json
            self.codex_sends.append(payload)
            if self.codex_send_handler is not None:
                status, body = self.codex_send_handler(payload)
                return route.fulfill(status=status, json=body)
            return route.fulfill(json={"accepted": True, "request_id": payload.get("request_id"), "text": "已交给 Codex"})
        if url.path == "/api/codex/receipt":
            self.requests.append((url, time.monotonic()))
            if self.codex_receipt_handler is not None:
                return route.fulfill(json=self.codex_receipt_handler(query))
            return route.fulfill(json={"state": "unknown"})
        if url.path == "/api/agents/codex/send":
            self.requests.append((url, time.monotonic()))
            payload = request.post_data_json
            self.agent_sends.append(payload)
            return route.fulfill(
                json={
                    "ok": True,
                    "request_id": payload["request_id"],
                    "draft_id": payload.get("draft_id", ""),
                    "delivered_as": "send",
                    "reason_code": "",
                    "text": "",
                }
            )
        return super().route(route, request)


@pytest.fixture
def scene(edge):
    page = edge.new_page(reduced_motion="reduce")
    s = PlanScene(page)
    try:
        yield s
        assert s.errors == []
    finally:
        page.close()


def seed_and_open(scene, outbox_items=None, pending_sends=None, console=True, plan=None):
    if plan is not None:
        scene.codex_state["plan"] = plan
    if outbox_items is not None:
        scene.page.add_init_script("localStorage.lbr_outbox_v1=" + json.dumps(json.dumps(outbox_items, ensure_ascii=False)))
    if pending_sends is not None:
        scene.page.add_init_script(
            "localStorage.lbr_pending_sends=" + json.dumps(json.dumps(pending_sends, ensure_ascii=False))
        )
    scene.open(console=console)
    scene.enter_chat()


def add_draft_bundle(page, text="留给下一条的草稿"):
    field = page.locator("#cvText")
    field.fill(text)
    page.evaluate(
        """pixel => {
          codexUI.addImported(cur, {id: 'img-keep', name: 'keep.png', thumbnail: pixel}, {name: 'keep.png', size: 123});
          referencesUI.addChat(cur, {app: 'codex', id: 'c2', title: '参考对话', folder: 'D:/demo', updated: 1});
        }""",
        PIXEL,
    )
    return page.evaluate("workspaceUI.currentDraftId()")


def assert_draft_bundle_intact(page, text, draft_id):
    expect(page.locator("#cvText")).to_have_value(text)
    assert page.evaluate("codexUI.imageSnapshot(cur).map(v => v.meta?.id)") == ["img-keep"]
    assert page.evaluate("referencesUI.snapshot(cur).map(v => v.id)") == ["c2"]
    assert page.evaluate("workspaceUI.currentDraftId()") == draft_id


def install_retry_plan_stub(page, *, forward_to_send=False, return_value=True):
    page.evaluate(
        """({forward, ret}) => {
          window.__retryPlanCalls = [];
          window.codexUI.retryPlan = async (me, planId) => {
            window.__retryPlanCalls.push({app: me?.app, id: me?.id, planId});
            if (forward) return await window.codexUI.send(planId);
            return ret;
          };
        }""",
        {"forward": forward_to_send, "ret": return_value},
    )


def make_plan_outbox_item(
    rid="r-plan-1",
    chat="c6",
    state="rejected",
    plan_id="plan-01",
    note="未发送：" + OCCUPIED_ERROR,
    age_ms=60000,
    attempts=1,
    legacy=False,
    **extra,
):
    body = {"id": chat, "request_id": rid, "text": PLAN_PLACEHOLDER, "attachments": [], "references": []}
    if plan_id:
        body["plan_id"] = plan_id
    item = dict(
        position_version=2,
        predecessor=f"{chat}-a12",
        rid=rid,
        app="codex",
        id=chat,
        title="测试对话 6",
        started=int(time.time() * 1000) - age_ms,
        state=state,
        note=note,
        text=PLAN_PLACEHOLDER if legacy else "执行计划",
        originalText="" if not legacy else PLAN_PLACEHOLDER,
        transport="codex",
        body=body,
        draft_id="d_legacy" if legacy else (f"plan:{plan_id}" if plan_id else ""),
        attempts=attempts,
        images=[],
        references=[],
    )
    if not legacy:
        item["plan_exec"] = True
        if plan_id:
            item["plan_id"] = plan_id
    item.update(extra)
    return item


def test_desktop_plan_failure_and_retry_preserves_plan_id_and_draft(scene):
    """End-to-end: plan click fails due to client occupation, no duplicate cvNote, retry preserves plan_id & draft."""
    plan = {"id": "plan-real-01", "source_id": "c6-a12", "ready": True, "text": "1. 第一步\n2. 第二步"}
    attempt = {"n": 0}

    def on_send(payload):
        attempt["n"] += 1
        if attempt["n"] == 1:
            return 409, {"error": OCCUPIED_ERROR, "code": "native_refused", "not_submitted": True}
        return 200, {"accepted": True, "request_id": payload["request_id"], "text": "已交给 Codex"}

    scene.codex_send_handler = on_send
    scene.codex_receipt_handler = lambda q: {"state": "rejected", "result": {"text": OCCUPIED_ERROR}}
    seed_and_open(scene, plan=plan)

    draft_id = add_draft_bundle(scene.page, "用户正在写的草稿")
    expect(scene.page.locator(".codex-card button", has_text="执行计划")).to_be_visible()

    scene.page.locator(".codex-card button", has_text="执行计划").click()
    scene.page.wait_for_function("!sending")

    bubble = scene.page.locator(".bub.user.outbox.problem")
    expect(bubble).to_have_count(1)
    # No duplicate "未发送：" prefix and no duplicate #cvNote banner on desktop.
    expect(bubble.locator(".outbox-reason")).to_have_text("没发出去：" + OCCUPIED_ERROR)
    assert scene.page.evaluate("getComputedStyle($('cvNote')).display") == "none"
    # Never shows placeholder text, leaked draft text, images, references, or "恢复草稿".
    expect(bubble).not_to_contain_text("用户正在写的草稿")
    expect(bubble).not_to_contain_text(PLAN_PLACEHOLDER)
    expect(bubble.locator(".sent-images")).to_have_count(0)
    expect(bubble.locator(".outbox-refs")).to_have_count(0)
    expect(bubble.get_by_role("button")).to_have_text(["重发", "移除"])
    expect(bubble.get_by_role("button", name="重发")).to_be_enabled()

    # Draft text, image, reference, and draft_id remain untouched.
    assert_draft_bundle_intact(scene.page, "用户正在写的草稿", draft_id)

    # Stored outbox keeps plan_id and isolates draft metadata.
    stored = scene.page.evaluate("JSON.parse(localStorage.lbr_outbox_v1)")
    assert len(stored) == 1
    assert stored[0]["plan_exec"] is True
    assert stored[0]["plan_id"] == "plan-real-01"
    assert stored[0]["originalText"] == ""
    assert stored[0]["images"] == []
    assert stored[0]["references"] == []
    assert stored[0]["draft_id"] == "plan:plan-real-01"

    # Sidebar failure row shows clean plan label, not placeholder or draft.
    scene.page.locator("[aria-controls=monoWaitingPanel]").click()
    expect(scene.page.locator(".mono-waiting-failed")).to_have_count(1)
    expect(scene.page.locator(".mono-waiting-failed .mono-waiting-title")).to_have_text("执行计划")
    scene.page.keyboard.press("Escape")

    # Retry routes through window.codexUI.retryPlan(me, planId) after fresh server check.
    install_retry_plan_stub(scene.page, forward_to_send=True)
    before_fresh = len(scene.fresh_state_calls)
    bubble.get_by_role("button", name="重发").click()
    scene.page.wait_for_function("window.__retryPlanCalls.length === 1 && !sending")

    assert len(scene.fresh_state_calls) == before_fresh + 1
    assert scene.page.evaluate("window.__retryPlanCalls") == [{"app": "codex", "id": "c6", "planId": "plan-real-01"}]
    assert len(scene.agent_sends) == 0
    assert len(scene.codex_sends) == 2
    assert scene.codex_sends[-1]["plan_id"] == "plan-real-01"
    assert scene.codex_sends[-1]["attachments"] == []
    assert not scene.codex_sends[-1].get("references")
    assert_draft_bundle_intact(scene.page, "用户正在写的草稿", draft_id)
    expect(scene.page.locator(".bub.user.outbox.problem")).to_have_count(0)


@pytest.mark.parametrize(
    "state_patch, status_code, expected_toast",
    [
        ({"plan": None}, 200, "已失效或已执行"),
        ({"plan": {"id": "plan-01", "source_id": "c6-a12", "ready": False, "text": "x"}}, 200, "已失效或已执行"),
        ({"plan": {"id": "plan-02", "source_id": "c6-a12", "ready": True, "text": "new"}}, 200, "已更新"),
        ({"running": True, "plan": {"id": "plan-01", "ready": True, "text": "x"}}, 200, "仍在运行"),
        ({"available": False, "reason": "Codex 未连接", "plan": None}, 200, "Codex 未连接"),
        ({"questions": [{"id": "q1", "status": "pending", "questions": [{"id": "a", "question": "选?"}]}],
          "plan": {"id": "plan-01", "ready": True, "text": "x"}}, 200, "待回答"),
        ({"queued": [{"id": "q1", "text": "排队", "status": "queued"}],
          "plan": {"id": "plan-01", "ready": True, "text": "x"}}, 200, "排队"),
        ({}, 503, "状态服务暂时不可用"),
    ],
)
def test_retry_blocked_when_server_verification_fails(scene, state_patch, status_code, expected_toast):
    """Server re-verification must pass for the exact plan_id before retryPlan is called."""
    seed_and_open(scene, outbox_items=[make_plan_outbox_item(plan_id="plan-01")])
    draft_id = add_draft_bundle(scene.page, "草稿不被影响")
    install_retry_plan_stub(scene.page)

    scene.codex_state.update(state_patch)
    scene.codex_state_status = status_code

    bubble = scene.page.locator(".bub.user.outbox.problem")
    bubble.get_by_role("button", name="重发").click()

    expect(scene.page.locator("#toast")).to_contain_text(expected_toast)
    assert len(scene.fresh_state_calls) == 1
    assert scene.page.evaluate("window.__retryPlanCalls") == []
    assert scene.agent_sends == []
    assert scene.codex_sends == []
    assert_draft_bundle_intact(scene.page, "草稿不被影响", draft_id)
    expect(bubble.get_by_role("button", name="重发")).to_be_enabled()


def test_double_click_and_keyboard_repeat_are_debounced(scene):
    """Rapid clicks, Enter presses, and mid-flight rerenders cannot invoke retryPlan twice."""
    plan = {"id": "plan-01", "source_id": "c6-a12", "ready": True, "text": "步骤"}
    seed_and_open(scene, outbox_items=[make_plan_outbox_item(plan_id="plan-01")], plan=plan)
    install_retry_plan_stub(scene.page, return_value=False)

    # Hold the fresh /api/codex/state call in the browser without blocking Playwright's sync loop.
    scene.page.evaluate("""() => {
      const origApi = window.api;
      window.__statePending = 0;
      window.__releaseState = null;
      window.api = (path, ...rest) => {
        if (typeof path === 'string' && path.startsWith('/api/codex/state?') && path.includes('fresh=1&silent=1')) {
          window.__statePending++;
          return new Promise((resolve, reject) => {
            window.__releaseState = () => origApi(path, ...rest).then(resolve, reject);
          });
        }
        return origApi(path, ...rest);
      };
    }""")

    bubble = scene.page.locator(".bub.user.outbox.problem")
    retry_btn = bubble.get_by_role("button", name="重发")
    retry_btn.click()

    scene.page.wait_for_function("window.__statePending === 1 && document.querySelector('[data-plan-retry]').disabled")
    # Force bubble re-render while verification is in flight; button must stay disabled.
    scene.page.evaluate("renderMsgs(currentMessages)")
    expect(bubble.get_by_role("button", name="重发")).to_be_disabled()
    expect(bubble.get_by_role("button", name="重发")).to_have_attribute("aria-busy", "true")

    # Try clicking again, pressing Enter repeatedly (including repeat=true), and calling retryPlan while locked.
    scene.page.evaluate("""() => {
      const b = document.querySelector('[data-outbox-rid="r-plan-1"]');
      b.focus();
      for (let i = 0; i < 4; i++) {
        b.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', repeat: i > 0, bubbles: true}));
        window.consoleInput.retryPlan(cur, 'plan-01', {rid: 'r-plan-1'});
      }
    }""")
    assert scene.page.evaluate("window.__statePending") == 1

    scene.page.evaluate("window.__releaseState()")
    scene.page.wait_for_function("window.__retryPlanCalls.length === 1 && !document.querySelector('[data-plan-retry]').disabled")

    assert len(scene.fresh_state_calls) == 1
    assert scene.page.evaluate("window.__retryPlanCalls") == [{"app": "codex", "id": "c6", "planId": "plan-01"}]
    assert scene.agent_sends == []
    assert scene.codex_sends == []
    # Button becomes clickable again after retryPlan resolves without replacing the record.
    expect(bubble.get_by_role("button", name="重发")).to_be_enabled()


@pytest.mark.parametrize("receipt_state", ["unknown", "dispatching"])
def test_unknown_receipt_never_auto_resends_or_offers_retry(scene, receipt_state):
    """Unconfirmed plan execution with unknown/dispatching receipt stays unconfirmed and never retries."""
    scene.codex_receipt_handler = lambda q: {"state": receipt_state}
    item = make_plan_outbox_item(rid="r-unc", state="unconfirmed", note="尚未确认送达", age_ms=5 * 60 * 1000)
    seed_and_open(scene, outbox_items=[item])
    install_retry_plan_stub(scene.page)

    bubble = scene.page.locator(".bub.user.outbox.problem")
    expect(bubble.locator(".outbox-state")).to_have_text("没确认送达 · 核对 ›")
    bubble.locator(".outbox-state").click()
    expect(bubble.locator(".message-actions button")).to_have_text(["重新核对", "移除"])
    expect(bubble.get_by_role("button", name="重发")).to_have_count(0)
    expect(bubble.get_by_role("button", name="恢复草稿")).to_have_count(0)

    bubble.get_by_role("button", name="重新核对").click()
    expect(scene.page.locator("#toast")).to_contain_text("不会自动重发")

    assert scene.page.evaluate("window.__retryPlanCalls") == []
    assert scene.agent_sends == []
    assert scene.codex_sends == []
    stored = scene.page.evaluate("JSON.parse(localStorage.lbr_outbox_v1)")
    assert stored[0]["state"] == "unconfirmed"


@pytest.mark.parametrize("source", ["outbox", "pending"])
def test_unconfirmed_sibling_blocks_plan_retry(scene, source):
    """Any unconfirmed send in the same conversation blocks retrying a rejected plan."""
    plan = {"id": "plan-01", "source_id": "c6-a12", "ready": True, "text": "步骤"}
    rejected = make_plan_outbox_item(rid="r-plan-rej", state="rejected", plan_id="plan-01")
    outbox = [rejected]
    pending = None
    if source == "outbox":
        outbox.append(
            dict(
                position_version=2,
                predecessor="c6-a12",
                rid="r-other-unc",
                app="codex",
                id="c6",
                started=int(time.time() * 1000) - 1000,
                state="unconfirmed",
                note="结果待核对",
                text="另一条消息",
                originalText="另一条消息",
                transport="codex",
                body={"intent": "auto"},
                draft_id="d_other",
                attempts=1,
                images=[],
                references=[],
            )
        )
    else:
        pending = [
            [
                "codex:c6",
                {
                    "request_id": "r-pending-unc",
                    "state": "unconfirmed",
                    "text": "上一条",
                    "started": int(time.time() * 1000) - 1000,
                    "note": "未确认",
                },
            ]
        ]

    seed_and_open(scene, outbox_items=outbox, pending_sends=pending, plan=plan)
    install_retry_plan_stub(scene.page)

    bubble = scene.page.locator('[data-outbox-rid="r-plan-rej"]')
    bubble.get_by_role("button", name="重发").click()
    expect(scene.page.locator("#toast")).to_contain_text("尚未确认")
    assert scene.fresh_state_calls == []
    assert scene.page.evaluate("window.__retryPlanCalls") == []
    assert scene.agent_sends == []
    assert scene.codex_sends == []


def test_legacy_failed_plan_with_body_plan_id_and_leaked_draft(scene):
    """Legacy rejected plan record (body.plan_id only, leaked draft/images/refs) retries safely."""
    plan = {"id": "plan-legacy-1", "source_id": "c6-a12", "ready": True, "text": "旧计划"}
    legacy = make_plan_outbox_item(
        rid="r-legacy-1",
        plan_id="plan-legacy-1",
        legacy=True,
        originalText="当时误捕的草稿",
        images=[{"localId": "bad-img", "name": "leak.png", "meta": {"id": "leak-id", "name": "leak.png", "thumbnail": PIXEL}}],
        references=[{"kind": "chat", "app": "codex", "id": "c3", "title": "误捕引用"}],
        draft_id="d_conflict",
    )
    seed_and_open(scene, outbox_items=[legacy], plan=plan)
    scene.page.evaluate("workspaceUI.setDraftId('d_conflict')")
    draft_id = add_draft_bundle(scene.page, "当前真正草稿")
    install_retry_plan_stub(scene.page)

    bubble = scene.page.locator('[data-outbox-rid="r-legacy-1"]')
    expect(bubble).to_be_visible()
    expect(bubble).not_to_contain_text("当时误捕的草稿")
    expect(bubble).not_to_contain_text(PLAN_PLACEHOLDER)
    expect(bubble.locator(".sent-images")).to_have_count(0)
    expect(bubble.locator(".outbox-refs")).to_have_count(0)
    expect(bubble.locator(".outbox-reason")).to_have_text("没发出去：" + OCCUPIED_ERROR)
    expect(bubble.get_by_role("button")).to_have_text(["重发", "移除"])

    # Ctrl+Z on bubble must never restore placeholder or touch current draft.
    bubble.focus()
    bubble.press("Control+z")
    assert_draft_bundle_intact(scene.page, "当前真正草稿", draft_id)

    # Pressing Enter on focused bubble retries via window.codexUI.retryPlan(me, planId).
    bubble.press("Enter")
    scene.page.wait_for_function("window.__retryPlanCalls.length === 1")
    assert scene.page.evaluate("window.__retryPlanCalls") == [{"app": "codex", "id": "c6", "planId": "plan-legacy-1"}]
    assert scene.agent_sends == []
    assert scene.codex_sends == []
    assert_draft_bundle_intact(scene.page, "当前真正草稿", draft_id)


def test_legacy_failed_plan_without_plan_id_cannot_resend_or_restore(scene):
    """Legacy placeholder record missing plan_id cannot be resent as plain text, restored, or deleted by Enter."""
    corrupt_legacy = dict(
        position_version=2,
        predecessor="c6-a12",
        rid="r-no-pid",
        app="codex",
        id="c6",
        title="测试对话 6",
        started=int(time.time() * 1000) - 60000,
        state="rejected",
        note="未发送：" + OCCUPIED_ERROR,
        text=PLAN_PLACEHOLDER,
        originalText=PLAN_PLACEHOLDER,
        transport="codex",
        body=None,
        draft_id="d_old",
        attempts=1,
        images=[],
        references=[],
    )
    seed_and_open(scene, outbox_items=[corrupt_legacy])
    install_retry_plan_stub(scene.page)

    bubble = scene.page.locator('[data-outbox-rid="r-no-pid"]')
    expect(bubble).to_be_visible()
    expect(bubble).not_to_contain_text(PLAN_PLACEHOLDER)
    expect(bubble.get_by_role("button")).to_have_text(["移除"])
    expect(bubble).to_contain_text("缺少原计划编号")

    # Pressing Enter must NOT accidentally click Remove, send plain text, or restore placeholder.
    bubble.focus()
    bubble.press("Enter")
    expect(bubble).to_have_count(1)
    expect(scene.page.locator("#toast")).to_contain_text("缺少原计划编号")
    expect(scene.page.locator("#cvText")).to_have_value("")
    assert scene.page.evaluate("window.__retryPlanCalls") == []
    assert scene.agent_sends == []
    assert scene.codex_sends == []

    # Ctrl+Z must not restore placeholder into composer.
    bubble.press("Control+z")
    expect(scene.page.locator("#cvText")).to_have_value("")

    # Remove & Undo still work safely.
    bubble.get_by_role("button", name="移除").click()
    expect(bubble).to_have_count(0)
    scene.page.locator("#consoleUndoBar").get_by_role("button", name="撤销").click()
    expect(bubble).to_have_count(1)


def test_legacy_pending_sends_migration_and_duplicate_dedupe(scene):
    """Migrated pendingSends plan keeps plan_id without restore button; duplicate rejected plans dedupe to one bubble."""
    dup_old = make_plan_outbox_item(rid="r-dup-1", plan_id="plan-dup", legacy=True, age_ms=120000, attempts=1)
    dup_new = make_plan_outbox_item(rid="r-dup-2", plan_id="plan-dup", legacy=True, age_ms=30000, attempts=2)
    migrated_pending = [
        [
            "codex:c6",
            {
                "request_id": "r-mig-1",
                "state": "rejected",
                "text": PLAN_PLACEHOLDER,
                "originalText": "误传草稿",
                "started": int(time.time() * 1000) - 10000,
                "note": "未发送：" + OCCUPIED_ERROR,
                "submission": {"text": PLAN_PLACEHOLDER, "plan_id": "plan-mig-9", "attachments": [], "references": []},
            },
        ]
    ]
    seed_and_open(scene, outbox_items=[dup_old, dup_new], pending_sends=migrated_pending)

    # r-dup-1 and r-dup-2 collapse into 1 bubble; r-mig-1 is normalized with plan-mig-9.
    expect(scene.page.locator('[data-outbox-rid="r-dup-1"]')).to_have_count(0)
    expect(scene.page.locator('[data-outbox-rid="r-dup-2"]')).to_have_count(1)
    expect(scene.page.locator('[data-outbox-rid="r-dup-2"] .outbox-attempts')).to_contain_text("已试 2 次")

    stored = {v["rid"]: v for v in scene.page.evaluate("JSON.parse(localStorage.lbr_outbox_v1)")}
    assert "r-mig-1" in stored
    assert stored["r-mig-1"]["plan_exec"] is True
    assert stored["r-mig-1"]["plan_id"] == "plan-mig-9"
    assert stored["r-mig-1"]["originalText"] == ""
    assert stored["r-mig-1"]["text"] == "执行计划"

    # Unpositioned migrated plan record goes to unresolved sheet: clean label and NO "恢复草稿" button.
    scene.page.evaluate(
        "[...document.querySelectorAll('#convMenu .menu-row')].find(b => b.textContent.includes('待核对发送记录')).click()"
    )
    unresolved_row = scene.page.locator("#unresolvedSends .unresolved-send")
    expect(unresolved_row).to_have_count(1)
    expect(unresolved_row.locator("p")).to_have_text("执行计划")
    expect(unresolved_row.get_by_role("button")).to_have_text(["重新核对"])
    expect(unresolved_row.get_by_role("button", name="恢复草稿")).to_have_count(0)


def test_restore_rejected_and_missing_retry_entry_never_fallback_or_restore(scene):
    """consoleInput.restoreRejected ignores plan items; missing codexUI.retryPlan never falls back to plain send."""
    plan = {"id": "plan-01", "source_id": "c6-a12", "ready": True, "text": "步骤"}
    seed_and_open(scene, outbox_items=[make_plan_outbox_item(plan_id="plan-01")], plan=plan)

    # Directly invoke restoreRejected with both modern and legacy placeholder records.
    scene.page.evaluate(
        """placeholder => {
          const v = workspaceUI.version;
          consoleInput.restoreRejected(cur, {app:'codex', id:'c6', plan_id:'plan-01', originalText:placeholder, draft_id:'d_x', settings:{mode:'default'}}, v);
          consoleInput.restoreRejected(cur, {app:'codex', id:'c6', text:placeholder, originalText:placeholder, draft_id:'d_y'}, v);
        }""",
        PLAN_PLACEHOLDER,
    )
    expect(scene.page.locator("#cvText")).to_have_value("")
    assert scene.page.evaluate("localStorage.getItem('lbr_codex_draft_codex:c6')") is None

    # Simulate a cached older composer script alongside the new outbox.
    scene.page.evaluate("delete window.codexUI.retryPlan")
    assert scene.page.evaluate("typeof window.codexUI.retryPlan") == "undefined"
    bubble = scene.page.locator('[data-outbox-rid="r-plan-1"]')
    bubble.get_by_role("button", name="重发").click()
    expect(scene.page.locator("#toast")).to_contain_text("不支持直接重发计划")
    expect(scene.page.locator("#cvText")).to_have_value("")
    assert scene.agent_sends == []
    assert scene.codex_sends == []
    assert scene.fresh_state_calls == []


def test_phone_plan_failure_has_no_restore_draft_button(scene):
    """Phone view also omits 恢复草稿 for failed plan items so placeholder is never restored."""
    seed_and_open(scene, outbox_items=[make_plan_outbox_item(plan_id="plan-01")], console=False)
    bubble = scene.page.locator(".bub.user.outbox.problem")
    expect(bubble).to_have_count(1)
    bubble.locator(".outbox-state").click()
    expect(bubble.locator(".message-actions button")).to_have_text(["移除"])
    expect(bubble.get_by_role("button", name="恢复草稿")).to_have_count(0)


def test_goal_command_capture_not_misclassified_as_plan(scene):
    """sendGoalTask uses extra.plan=true without plan_id and must stay distinct from plan execution."""
    seed_and_open(scene)
    item = scene.page.evaluate("""() => {
      const ticket = {request_id: 'r-goal-1', text: '/goal 完成回归', started: Date.now(), state: 'sending', note: '发送中'};
      return workspaceUI.capture(cur, ticket, {
        transport: 'codex',
        body: {id: cur.id, request_id: 'r-goal-1', text: '/goal 完成回归', attachments: [], references: []},
        originalText: '/goal 完成回归',
        plan: true,
        images: [],
        references: [],
      });
    }""")
    assert not item.get("plan_exec")
    assert not item.get("plan_id")
    assert item["text"] == "/goal 完成回归"
    assert item["originalText"] == "/goal 完成回归"


def test_repeated_plan_failure_merges_without_touching_normal_failure(scene):
    """Retrying a failed plan that fails again merges into one bubble (attempts=2) and keeps ordinary failed draft intact."""
    plan = {"id": "plan-merge-1", "source_id": "c6-a12", "ready": True, "text": "步骤"}
    normal_failed = dict(
        position_version=2,
        predecessor="c6-a12",
        rid="r-normal-1",
        app="codex",
        id="c6",
        title="测试对话 6",
        started=int(time.time() * 1000) - 90000,
        state="rejected",
        note="普通发送失败",
        text="普通消息草稿",
        originalText="普通消息草稿",
        transport="agent",
        body={"draft_id": "d_normal", "intent": "auto"},
        draft_id="d_normal",
        attempts=1,
        images=[],
        references=[],
    )
    plan_failed = make_plan_outbox_item(rid="r-plan-merge", plan_id="plan-merge-1", age_ms=30000, attempts=1)
    scene.codex_send_handler = lambda p: (409, {"error": OCCUPIED_ERROR, "code": "native_refused", "not_submitted": True})
    scene.codex_receipt_handler = lambda q: {"state": "rejected", "result": {"text": OCCUPIED_ERROR}}

    seed_and_open(scene, outbox_items=[normal_failed, plan_failed], plan=plan)
    install_retry_plan_stub(scene.page, forward_to_send=True)

    scene.page.locator('[data-outbox-rid="r-plan-merge"]').get_by_role("button", name="重发").click()
    scene.page.wait_for_function("window.__retryPlanCalls.length === 1 && !sending")

    # Still exactly 1 normal failure + 1 merged plan failure (attempts=2), and #cvNote stays hidden.
    expect(scene.page.locator('[data-outbox-rid="r-normal-1"]')).to_have_count(1)
    expect(scene.page.locator('[data-outbox-rid="r-plan-merge"]')).to_have_count(0)
    plan_bubbles = scene.page.locator(".bub.user.outbox.problem", has_text="执行计划")
    expect(plan_bubbles).to_have_count(1)
    expect(plan_bubbles.locator(".outbox-attempts")).to_contain_text("已试 2 次")
    expect(plan_bubbles.locator(".outbox-reason")).to_have_text("没发出去：" + OCCUPIED_ERROR)
    assert scene.page.evaluate("getComputedStyle($('cvNote')).display") == "none"
    expect(plan_bubbles.get_by_role("button", name="重发")).to_be_enabled()
