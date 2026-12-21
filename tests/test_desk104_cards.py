"""Offline Edge browser tests for Desk 104 Codex approval card UI (hooks & codex_session)."""
from __future__ import annotations

import json
import re
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

import pending_cards
import remote
from agents import registry as agent_registry
from motion_check import ORIGIN, handle
from test_reading_tools import edge  # noqa: F401
from test_web_antigravity import render_page, serve_static


def hooks_command_approval(
    *,
    card_id: str = "approval:turn-1:hookcmd1",
    request_id: str = "hookcmd1",
    command: str = "npm test -- --runInBand",
    cwd: str = "D:\\Synth\\projA",
    reason: str = "运行测试验证改动",
    files: list[str] | None = None,
    revision: str = "rev-hook-cmd-1",
    expires_at: int | None = None,
) -> dict:
    row = {
        "id": card_id,
        "request_id": request_id,
        "kind": "approval",
        "turn_id": "turn-1",
        "status": "pending",
        "approval_type": "command",
        "reason": reason,
        "command": command,
        "cwd": cwd,
        "files": list(files or []),
        "answerable": True,
        "question": command,
        "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
        "questions": [{
            "id": "decision",
            "header": "Codex 想运行命令",
            "question": command,
            "options": [{"label": "允许一次"}, {"label": "拒绝"}],
            "isOther": False,
        }],
        "answer_revision": revision,
        "editable": False,
    }
    if expires_at is not None:
        row["expires_at"] = expires_at
    return row


def hooks_file_approval(
    *,
    card_id: str = "approval:turn-1:hookfile1",
    request_id: str = "hookfile1",
    files: list[str] | None = None,
    cwd: str = "D:\\Synth\\projA",
    reason: str = "",
    revision: str = "rev-hook-file-1",
) -> dict:
    paths = list(files if files is not None else ["src/app.py", "src/helper.py"])
    prompt = "\n".join(paths)
    return {
        "id": card_id,
        "request_id": request_id,
        "kind": "approval",
        "turn_id": "turn-1",
        "status": "pending",
        "approval_type": "file",
        "reason": reason,
        "command": "",
        "cwd": cwd,
        "files": paths,
        "answerable": True,
        "question": prompt,
        "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
        "questions": [{
            "id": "decision",
            "header": "Codex 想改文件",
            "question": prompt,
            "options": [{"label": "允许一次"}, {"label": "拒绝"}],
            "isOther": False,
        }],
        "answer_revision": revision,
        "editable": False,
    }


def hooks_tool_approval(
    *,
    card_id: str = "approval:turn-1:hooktool1",
    request_id: str = "hooktool1",
    tool_name: str = "mcp__db__query",
    summary: str = '{"sql":"select 1"}',
    cwd: str = "D:\\Synth\\projA",
    revision: str = "rev-hook-tool-1",
) -> dict:
    prompt = f"{tool_name}\n\n{summary}"
    return {
        "id": card_id,
        "request_id": request_id,
        "kind": "approval",
        "turn_id": "turn-1",
        "status": "pending",
        "approval_type": "tool",
        "reason": "",
        "command": "",
        "cwd": cwd,
        "files": [],
        "answerable": True,
        "question": prompt,
        "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
        "questions": [{
            "id": "decision",
            "header": "Codex 想调用工具 query",
            "question": prompt,
            "options": [{"label": "允许一次"}, {"label": "拒绝"}],
            "isOther": False,
        }],
        "answer_revision": revision,
        "editable": False,
    }


def session_command_approval(
    *,
    card_id: str = "server:00112233445566778899aabbccddeeff",
    command: str = "pytest tests/test_unit.py -q",
    cwd: str = "D:\\Synth\\projA",
    reason: str = "核对后台托管轮次的单元测试",
) -> dict:
    prompt = f"{reason}\n{command}\n工作目录 {cwd}"
    return {
        "id": card_id,
        "request_id": card_id,
        "turn_id": "turn-native-1",
        "status": "pending",
        "answerable": True,
        "editable": False,
        "answer_revision": card_id,
        "kind": "approval",
        "approval_type": "command",
        "command": command,
        "cwd": cwd,
        "question": prompt,
        "reason": reason,
        "files": [],
        "questions": [{
            "id": "decision",
            "header": "确认操作",
            "question": prompt,
            "options": [{"label": "允许一次"}, {"label": "拒绝"}],
            "isOther": False,
        }],
        "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
    }


def session_file_approval(
    *,
    card_id: str = "server:ffeeddccbbaa99887766554433221100",
    cwd: str = "D:\\Synth\\projA",
    grant_root: str = "D:\\Synth\\projA\\config",
    reason: str = "更新本地构建配置",
) -> dict:
    prompt = f"{reason}\n工作目录 {cwd}\n目录 {grant_root}"
    return {
        "id": card_id,
        "request_id": card_id,
        "turn_id": "turn-native-2",
        "status": "pending",
        "answerable": True,
        "editable": False,
        "answer_revision": card_id,
        "kind": "approval",
        "approval_type": "file",
        "command": "",
        "cwd": cwd,
        "question": prompt,
        "reason": reason,
        "files": [],
        "questions": [{
            "id": "decision",
            "header": "确认操作",
            "question": prompt,
            "options": [{"label": "允许一次"}, {"label": "拒绝"}],
            "isOther": False,
        }],
        "choices": [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
    }


def desktop_only_approval(
    *,
    request_id: str = "desktop-approval",
    question: str = "在等你在电脑上批准（在 Codex 设置 → Hooks 里打开并信任 3 个遥应钩子，手机才能批准、停止、回答）",
) -> dict:
    prefix = "native" if request_id == "desktop-question" else "approval"
    return {
        "id": f"{prefix}:turn-1:desktop",
        "request_id": request_id,
        "kind": "approval",
        "turn_id": "turn-1",
        "status": "pending",
        "approval_type": "other",
        "reason": "",
        "command": "",
        "cwd": "",
        "files": [],
        "answerable": False,
        "question": question,
        "choices": [],
        "answer_revision": "rev-desktop-1",
        "editable": False,
    }


def normal_question_row(
    *,
    card_id: str = "native:turn-1:q1",
    header: str = "方案选择",
    question: str = "要先改哪一部分？",
) -> dict:
    return {
        "id": card_id,
        "request_id": "q1",
        "kind": "native",
        "turn_id": "turn-1",
        "status": "pending",
        "questions": [{
            "id": "plan_step",
            "header": header,
            "question": question,
            "options": [
                {"label": "前端卡片", "description": "先修复审批卡片"},
                {"label": "测试脚本", "description": "先补离线测试"},
            ],
            "isOther": True,
            "isMultiple": False,
            "isSecret": False,
        }],
        "answer_revision": "rev-q1",
        "editable": False,
    }


def make_state(
    conv_id: str,
    questions: list[dict],
    *,
    running: bool = True,
    capabilities_now: dict | None = None,
    capability_notes: dict | None = None,
    hook_notice: str = "",
    include_pending: bool = True,
) -> dict:
    state: dict = {
        "available": True,
        "route": "apptools",
        "running": running,
        "status": "waiting" if any(q.get("status") == "pending" for q in questions) else ("running" if running else "idle"),
        "active_turn_id": "turn-1" if running else None,
        "settings": {"model": "astra", "effort": "high", "mode": "default", "service_tier": None},
        "catalog": {"models": [{"id": "astra", "name": "Astra", "efforts": ["high"], "default_effort": "high"}]},
        "questions": questions,
        "plan": None,
        "queued": [],
        "queue_available": True,
        "images": [],
    }
    if capabilities_now is not None:
        state["capabilities_now"] = capabilities_now
    if capability_notes is not None:
        state["capability_notes"] = capability_notes
    if hook_notice:
        state["hook_notice"] = hook_notice
    if include_pending:
        state["pending"] = pending_cards.cards_for("codex", conv_id, state)
    return state


class ApprovalHarness:
    def __init__(self, page, *, console: bool = True):
        self.page = page
        self.console = console
        self.errors: list[str] = []
        self.answer_posts: list[dict] = []
        self.agent_answer_posts: list[dict] = []
        self.open_posts: list[dict] = []
        self.receipt_calls: list[dict] = []
        self.state_calls: list[dict] = []

        self.states: dict[str, dict] = {
            "cx-1": make_state("cx-1", [], running=False),
            "cx-2": make_state("cx-2", [], running=False),
        }
        self.answer_handler = self._default_answer
        self.agent_answer_handler = lambda body: (200, {"ok": True, "text": "已提交"})
        self.open_handler = lambda body: (200, {"ok": True, "text": "电脑上已打开该对话"})
        self.receipt_handler = lambda q: {"state": "unknown"}

        page.on("pageerror", lambda err: self.errors.append(str(err)))
        page.route("**/*", self._route)

    def _default_answer(self, body: dict):
        cid = body.get("id", "cx-1")
        qid = body.get("question_id")
        cur = self.states.get(cid)
        if cur:
            remaining = [q for q in cur.get("questions", []) if q.get("id") != qid]
            self.states[cid] = make_state(cid, remaining, running=True)
        decision = (body.get("answers") or {}).get("decision", [""])[0]
        text = "已允许本次操作" if decision == "允许一次" else "已拒绝本次操作" if decision == "拒绝" else "答案已交给 Codex"
        return 200, {"ok": True, "accepted": True, "delivery_state": "accepted", "request_id": body.get("request_id", ""), "text": text}

    def _manifests(self) -> list[dict]:
        return [dict(agent_registry.get(ident).manifest()) for ident in ("codex", "claude")]

    def _route(self, route, request):
        url = urlsplit(request.url)
        if url.netloc != urlsplit(ORIGIN).netloc:
            return route.abort()
        path = url.path
        q = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}

        if path == "/":
            machine = {
                "name": "测试电脑",
                "apps": ["codex", "claude"],
                "agents": self._manifests(),
                "voice": False,
                "version": remote.VERSION,
            }
            return route.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if path == "/api/status":
            return route.fulfill(json={"ok": True, "list_revision": 1})
        if path == "/api/console/layout":
            return route.fulfill(json={"groups": [], "order": [], "meta_cache": {}, "revision": "r1"})
        if path == "/api/chats":
            return route.fulfill(json={"items": [
                {"app": "codex", "id": "cx-1", "title": "Codex 审批测试", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323050000, "status": "running"},
                {"app": "codex", "id": "cx-2", "title": "Codex 对话二", "folder": "projB", "cwd": "D:\\Synth\\projB", "updated": 1767323040000, "status": "idle"},
                {"app": "claude", "id": "cl-1", "title": "Claude 对话", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323030000, "status": "idle"},
            ], "total": 3, "has_more": False})
        if path == "/api/chat":
            app, cid = q.get("app", "codex"), q.get("id", "cx-1")
            return route.fulfill(json={
                "app": app, "id": cid, "title": f"{app}:{cid}", "folder": "projA",
                "cwd": "D:\\Synth\\projA", "status": "running" if cid == "cx-1" else "idle",
                "messages": [], "has_more": False, "has_newer": False,
            })
        if path == "/api/codex/state":
            self.state_calls.append(q)
            cid = q.get("id", "cx-1")
            return route.fulfill(json=self.states.get(cid, make_state(cid, [], running=False)))
        if path == "/api/codex/answer":
            body = request.post_data_json
            self.answer_posts.append(body)
            res = self.answer_handler(body)
            if res is None:
                return route.abort("failed")
            if isinstance(res, dict) and res.get("__defer__"):
                res["route"] = route
                return
            status, payload = res
            return route.fulfill(status=status, json=payload)
        if path == "/api/agents/codex/answer":
            body = request.post_data_json
            self.agent_answer_posts.append(body)
            status, payload = self.agent_answer_handler(body)
            return route.fulfill(status=status, json=payload)
        if path in ("/api/agents/codex/open", "/api/chat/open"):
            body = request.post_data_json or {}
            self.open_posts.append(body)
            status, payload = self.open_handler(body)
            return route.fulfill(status=status, json=payload)
        if path == "/api/codex/receipt":
            self.receipt_calls.append(q)
            return route.fulfill(json=self.receipt_handler(q))
        if path == "/api/claude/state":
            return route.fulfill(json={"available": True, "running": False, "status": "idle", "pending": []})
        if path == "/api/composer/commands":
            return route.fulfill(json={"items": []})
        if path == "/api/composer/references":
            return route.fulfill(json={"items": [], "has_more": False, "next_offset": 30, "total": 0})
        if not path.startswith("/api/") and serve_static(route, path):
            return
        return handle(route, request)

    def boot(self):
        if self.console:
            self.page.set_viewport_size({"width": 1280, "height": 800})
            self.page.goto(ORIGIN + "/?console=1")
            self.page.wait_for_function("!!window.consoleUI && !!window.codexUI && !!window.pendingCardsUI")
        else:
            self.page.set_viewport_size({"width": 390, "height": 844})
            self.page.goto(ORIGIN + "/")
            self.page.wait_for_function("!!window.codexUI")

    def open_chat(self, app: str = "codex", cid: str = "cx-1"):
        self.page.evaluate(
            "c => openConv(c)",
            {"app": app, "id": cid, "title": f"{app}:{cid}", "folder": "projA", "cwd": "D:\\Synth\\projA", "status": "running"},
        )
        self.page.locator("#cvText").wait_for()

    def push_state(self, cid: str = "cx-1"):
        self.page.evaluate("cid => codexUI.refresh({app:'codex', id:cid}, true)", cid)


@pytest.fixture
def desktop_harness(edge):  # noqa: F811
    context = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = context.new_page()
    h = ApprovalHarness(page, console=True)
    try:
        h.boot()
        yield h
        assert h.errors == []
    finally:
        context.close()


@pytest.fixture
def mobile_harness(edge):  # noqa: F811
    context = edge.new_context(viewport={"width": 390, "height": 844}, reduced_motion="reduce")
    page = context.new_page()
    h = ApprovalHarness(page, console=False)
    try:
        h.boot()
        yield h
        assert h.errors == []
    finally:
        context.close()


def test_hooks_command_approval_displays_all_fields_blocks_default_approve_and_allows(desktop_harness):
    h = desktop_harness
    card_row = hooks_command_approval(
        command="pytest tests/test_smoke.py -k approval",
        cwd="D:\\Synth\\projA",
        reason="需要执行测试确认审批改动",
        files=["static/codex-ui.js", "tests/test_desk104_cards.py"],
    )
    h.states["cx-1"] = make_state("cx-1", [card_row])
    h.open_chat("codex", "cx-1")

    card = h.page.locator('#codexApprovalCards .codex-approval-card[data-codex-approval="1"]')
    expect(card).to_be_visible()
    expect(card).to_have_attribute("data-source", "hooks")
    expect(card).to_have_attribute("data-answerable", "true")
    expect(card.locator(".pc-title")).to_have_text("Codex 想运行命令")
    expect(card.locator(".codex-approval-badge")).to_have_text("待批准")
    expect(card.locator('[data-field="reason"]')).to_contain_text("需要执行测试确认审批改动")
    expect(card.locator('[data-field="command"]')).to_contain_text("pytest tests/test_smoke.py -k approval")
    expect(card.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")
    expect(card.locator('[data-field="files"]')).to_contain_text("static/codex-ui.js")
    expect(card.locator('[data-field="files"]')).to_contain_text("tests/test_desk104_cards.py")
    # No duplicate detail block and no duplicate generic pendingCards deck for this approval.
    expect(card.locator('[data-field="detail"]')).to_have_count(0)
    expect(h.page.locator("#pendingCards")).to_have_count(0)

    # No default selection / focus / accidental keyboard approval.
    allow_btn = card.locator('button[data-decision="accept"]')
    deny_btn = card.locator('button[data-decision="decline"]')
    expect(allow_btn).to_have_text("允许一次")
    expect(deny_btn).to_have_text("拒绝")
    assert allow_btn.get_attribute("aria-checked") != "true"
    assert allow_btn.get_attribute("aria-pressed") != "true"
    assert not h.page.evaluate("document.activeElement?.matches?.('[data-decision=\"accept\"]')")

    field = h.page.locator("#cvText")
    field.click()
    field.press("1")
    field.press("Enter")
    h.page.wait_for_timeout(200)
    assert h.answer_posts == []
    assert h.agent_answer_posts == []

    # Explicit click approves once and sends exact backend contract.
    allow_btn.click()
    expect(card).to_have_count(0)
    assert len(h.answer_posts) == 1
    sent = h.answer_posts[0]
    assert sent["id"] == "cx-1"
    assert sent["question_id"] == card_row["id"]
    assert sent["answer_revision"] == card_row["answer_revision"]
    assert sent["answers"] == {"decision": ["允许一次"]}
    assert re.fullmatch(r"[0-9a-f]{32}", sent["request_id"])


def test_hooks_file_and_tool_approvals_render_cleanly_and_deny(desktop_harness):
    h = desktop_harness
    file_row = hooks_file_approval(files=["src/a.py", "src/b.py"], cwd="D:\\Synth\\projA")
    h.states["cx-1"] = make_state("cx-1", [file_row])
    h.open_chat("codex", "cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card).to_be_visible()
    expect(card.locator(".pc-title")).to_have_text("Codex 想改文件")
    expect(card.locator('[data-field="files"]')).to_contain_text("src/a.py")
    expect(card.locator('[data-field="files"]')).to_contain_text("src/b.py")
    expect(card.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")
    expect(card.locator('[data-field="detail"]')).to_have_count(0)

    card.locator('button[data-decision="decline"]').click()
    expect(card).to_have_count(0)
    assert len(h.answer_posts) == 1
    assert h.answer_posts[0]["answers"] == {"decision": ["拒绝"]}

    tool_row = hooks_tool_approval()
    h.states["cx-1"] = make_state("cx-1", [tool_row])
    h.push_state("cx-1")
    expect(card).to_be_visible()
    expect(card.locator(".pc-title")).to_have_text("Codex 想调用工具 query")
    expect(card.locator('[data-field="detail"]')).to_contain_text("mcp__db__query")
    expect(card.locator('[data-field="detail"]')).to_contain_text('{"sql":"select 1"}')
    expect(card.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")


def test_codex_session_command_and_file_approvals_deduplicate_and_submit(desktop_harness):
    h = desktop_harness
    cmd_row = session_command_approval()
    h.states["cx-1"] = make_state("cx-1", [cmd_row], capabilities_now={"approve": True})
    h.open_chat("codex", "cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card).to_be_visible()
    expect(card).to_have_attribute("data-source", "session")
    expect(card).to_have_attribute("data-answerable", "true")
    # Generic "确认操作" header upgraded to descriptive command title.
    expect(card.locator(".pc-title")).to_have_text("Codex 想运行命令")
    expect(card.locator('[data-field="reason"]')).to_contain_text("核对后台托管轮次的单元测试")
    expect(card.locator('[data-field="command"]')).to_contain_text("pytest tests/test_unit.py -q")
    expect(card.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")
    # Session's assembled prompt lines are not repeated in an extra detail block.
    expect(card.locator('[data-field="detail"]')).to_have_count(0)

    card.locator('button[data-decision="accept"]').click()
    expect(card).to_have_count(0)
    assert h.answer_posts[-1]["question_id"] == cmd_row["id"]
    assert h.answer_posts[-1]["answer_revision"] == cmd_row["id"]
    assert h.answer_posts[-1]["answers"] == {"decision": ["允许一次"]}

    # File change approval from codex_session parses grantRoot ("目录 ...") without duplicating text.
    file_row = session_file_approval()
    h.states["cx-1"] = make_state("cx-1", [file_row])
    h.push_state("cx-1")
    expect(card).to_be_visible()
    expect(card.locator(".pc-title")).to_have_text("Codex 想改文件")
    expect(card.locator('[data-field="reason"]')).to_contain_text("更新本地构建配置")
    expect(card.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")
    expect(card.locator('[data-field="grant_root"]')).to_contain_text("D:\\Synth\\projA\\config")
    expect(card.locator('[data-field="detail"]')).to_have_count(0)

    card.locator('button[data-decision="decline"]').click()
    expect(card).to_have_count(0)
    assert h.answer_posts[-1]["question_id"] == file_row["id"]
    assert h.answer_posts[-1]["answers"] == {"decision": ["拒绝"]}


def test_vendor_only_approvals_hide_approve_buttons_and_open_codex(desktop_harness):
    h = desktop_harness
    # 1) desktop-approval fallback (no questions array, answerable=False).
    h.states["cx-1"] = make_state("cx-1", [desktop_only_approval(request_id="desktop-approval")])
    h.open_chat("codex", "cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card).to_be_visible()
    expect(card).to_have_attribute("data-answerable", "false")
    expect(card.locator(".pc-title")).to_have_text("Codex 在原客户端等你批准")
    expect(card.locator(".codex-approval-badge")).to_have_text("仅原客户端可操作")
    expect(card.locator('button[data-decision="accept"]')).to_have_count(0)
    expect(card.locator('button[data-decision="decline"]')).to_have_count(0)
    expect(card.locator(".codex-approval-note")).to_contain_text("在等你在电脑上批准")

    card.locator('button[data-action="open-vendor"]').click()
    h.page.wait_for_function("true")
    assert h.open_posts == [{"id": "cx-1"}]

    # 2) desktop-question fallback (backend marks kind=approval, request_id=desktop-question).
    h.states["cx-1"] = make_state(
        "cx-1",
        [desktop_only_approval(request_id="desktop-question", question="在等你在电脑上回答")],
    )
    h.push_state("cx-1")
    expect(card.locator(".pc-title")).to_have_text("Codex 在原客户端等你回答")
    expect(card).to_have_attribute("data-answerable", "false")
    expect(card.locator('button[data-decision]')).to_have_count(0)

    # 3) hooks approval when capabilities_now.approve is False -> blocked to vendor-only.
    h.states["cx-1"] = make_state(
        "cx-1",
        [hooks_command_approval(card_id="approval:turn-1:untrusted")],
        capabilities_now={"approve": False},
        capability_notes={"approve": "请先在 Codex 设置里信任 3 个遥应钩子"},
    )
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-answerable", "false")
    expect(card.locator(".codex-approval-note")).to_contain_text("信任 3 个遥应钩子")
    expect(card.locator('button[data-decision]')).to_have_count(0)
    assert h.answer_posts == []

    # 4) codex_session approval stays answerable even if hooks aren't trusted.
    h.states["cx-1"] = make_state(
        "cx-1",
        [session_command_approval()],
        capabilities_now={"approve": False},
    )
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-answerable", "true")
    expect(card.locator('button[data-decision="accept"]')).to_be_visible()


def test_duplicate_submit_stale_409_and_unconfirmed_errors_do_not_misapprove(desktop_harness):
    h = desktop_harness
    # 1) Hold the first /api/codex/answer response in flight to verify double-click & cross-click protection.
    held: dict = {"__defer__": True, "route": None}

    def defer_once(body):
        if len(h.answer_posts) == 1:
            return held
        return h._default_answer(body)

    row1 = hooks_command_approval(card_id="approval:turn-1:dup1", revision="rev-dup-1")
    h.states["cx-1"] = make_state("cx-1", [row1])
    h.answer_handler = defer_once
    h.open_chat("codex", "cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    allow_btn = card.locator('button[data-decision="accept"]')
    deny_btn = card.locator('button[data-decision="decline"]')
    expect(allow_btn).to_be_enabled()

    allow_btn.click()
    expect(card).to_have_attribute("data-state", "submitting")
    expect(allow_btn).to_be_disabled()
    expect(deny_btn).to_be_disabled()
    # Programmatic re-click attempt while in flight must not send a second POST.
    h.page.evaluate("""() => {
      document.querySelector('[data-decision="accept"]')?.click();
      document.querySelector('[data-decision="decline"]')?.click();
    }""")
    assert len(h.answer_posts) == 1

    # Fulfill first answer, but simulate a lagging stale poll that STILL returns the same card/revision.
    held["route"].fulfill(status=200, json={"ok": True, "accepted": True, "text": "已允许本次操作"})
    expect(card).to_have_attribute("data-state", "submitted")
    expect(allow_btn).to_be_disabled()
    expect(deny_btn).to_be_disabled()
    # Even after a lagging refresh brings back the same (id, revision), it stays locked!
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-state", "submitted")
    expect(allow_btn).to_be_disabled()
    assert len(h.answer_posts) == 1

    # 2) Server 409 expired/changed locks card and never retries.
    row2 = hooks_command_approval(card_id="approval:turn-1:exp2", revision="rev-exp-2")
    h.states["cx-1"] = make_state("cx-1", [row2])
    h.answer_handler = lambda body: (409, {"error": "这个问题已回答或已失效，请刷新", "not_submitted": True})
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-card-id", row2["id"])
    expect(card).to_have_attribute("data-state", "idle")
    allow_btn.click()
    expect(card).to_have_attribute("data-state", "expired")
    expect(card.locator(".codex-approval-note")).to_contain_text("已回答或已失效")
    expect(allow_btn).to_be_disabled()
    expect(deny_btn).to_be_disabled()
    assert len(h.answer_posts) == 2

    # 3) Local time-expired card cannot even submit.
    row3 = hooks_command_approval(
        card_id="approval:turn-1:past3",
        revision="rev-past-3",
        expires_at=1000,
    )
    h.states["cx-1"] = make_state("cx-1", [row3])
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-answerable", "false")
    expect(card.locator('button[data-decision="accept"]')).to_have_count(0)
    assert len(h.answer_posts) == 2

    # 4) 500/network failure enters unconfirmed lock; background poll keeps it locked;
    #    explicit refresh verifies receipt & state safely.
    row4 = hooks_command_approval(card_id="approval:turn-1:net4", revision="rev-net-4")
    h.states["cx-1"] = make_state("cx-1", [row4])
    h.answer_handler = lambda body: (500, {"error": "服务暂时不可用"})
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-card-id", row4["id"])
    allow_btn.click()
    expect(card).to_have_attribute("data-state", "unconfirmed")
    expect(allow_btn).to_be_disabled()
    expect(deny_btn).to_be_disabled()
    expect(card.locator(".codex-approval-note")).to_contain_text("已阻止重复提交")
    assert len(h.answer_posts) == 3

    # Background poll must NOT unlock an unconfirmed card.
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-state", "unconfirmed")
    expect(allow_btn).to_be_disabled()

    # Explicit refresh sees receipt=accepted -> transitions to submitted and stays permanently locked!
    h.receipt_handler = lambda q: {"state": "accepted", "result": {"ok": True, "text": "电脑已确认收到"}}
    card.locator('button[data-action="refresh"]').click()
    expect(card).to_have_attribute("data-state", "submitted")
    expect(allow_btn).to_be_disabled()
    assert len(h.answer_posts) == 3


def test_async_question_has_three_choices_and_submits_only_the_selected_one(desktop_harness):
    h = desktop_harness
    card = dict(id="async:which", request_id="which", kind="async", status="pending", answerable=True,
                turn_id="turn-1", answer_revision="rev", questions=[dict(id="0", question="做到哪一步？",
                    isOther=True, options=[dict(label=o) for o in ("本地测试", "完成打包", "发布更新")])])
    h.states["cx-1"] = make_state("cx-1", [card])
    h.open_chat("codex", "cx-1")
    box = h.page.locator("#pendingCards .pc-card")
    expect(box).to_be_visible()
    expect(box.locator(".pc-label")).to_have_text(["本地测试", "完成打包", "发布更新", "自己写…"])
    box.locator(".pc-option").nth(1).click()
    expect(box.locator(".pc-foot")).to_contain_text("已提交")
    assert len(h.agent_answer_posts) == 1
    reply = h.agent_answer_posts[0]
    assert reply["id"] == "cx-1" and reply["option_key"] == "2"
    assert reply["pending_id"] == h.states["cx-1"]["pending"][0]["id"]
    assert not h.answer_posts and not h.errors


def test_normal_questions_coexistence_collapse_and_chat_switch_on_desktop(desktop_harness):
    h = desktop_harness
    # 1) Normal question alone still uses pendingCardsUI (#pendingCards .pc-card), no approval host.
    q_row = normal_question_row()
    h.states["cx-1"] = make_state("cx-1", [q_row])
    h.open_chat("codex", "cx-1")

    expect(h.page.locator("#codexApprovalCards")).to_have_count(0)
    expect(h.page.locator("#pendingCards .pc-card")).to_be_visible()
    expect(h.page.locator("#pendingCards .pc-title")).to_have_text("方案选择")

    # 2) Mixed approval + normal question coexist cleanly without duplicating the approval.
    a1 = hooks_command_approval(card_id="approval:turn-1:m1", command="echo first", revision="rev-m1")
    a2 = session_command_approval(card_id="server:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", command="echo second")
    h.states["cx-1"] = make_state("cx-1", [a1, a2, q_row])
    h.push_state("cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card).to_be_visible()
    expect(card.locator(".pc-count")).to_have_text("1/2 ›")
    expect(card.locator('[data-field="command"]')).to_contain_text("echo first")
    expect(h.page.locator("#pendingCards .pc-card")).to_have_count(1)
    expect(h.page.locator("#pendingCards .pc-title")).to_have_text("方案选择")

    # Switch between multiple approval cards & collapse/expand without submitting anything.
    card.locator(".pc-count").click()
    expect(card.locator(".pc-count")).to_have_text("2/2 ›")
    expect(card.locator('[data-field="command"]')).to_contain_text("echo second")

    card.locator(".codex-approval-collapse").click()
    collapsed = h.page.locator('#codexApprovalCards button[data-codex-approval-collapsed="1"]')
    expect(collapsed).to_be_visible()
    expect(collapsed).to_contain_text("展开")
    collapsed.click()
    expect(card).to_be_visible()
    assert h.answer_posts == []

    # Dark theme keeps everything visible with zero page errors.
    h.page.evaluate("document.documentElement.dataset.theme = 'dark'")
    expect(card).to_be_visible()

    # Switching to another conversation clears the approval card immediately.
    h.open_chat("claude", "cl-1")
    expect(h.page.locator("#codexApprovalCards")).to_have_count(0)


def test_mobile_preserves_question_flow_and_safe_approval_sheet(mobile_harness):
    h = mobile_harness
    # 1) Normal question on mobile uses .codex-ask pill + #codexAskSheet as before.
    q_row = normal_question_row()
    h.states["cx-1"] = make_state("cx-1", [q_row])
    h.open_chat("codex", "cx-1")

    expect(h.page.locator("#codexApprovalCards")).to_have_count(0)
    expect(h.page.locator("#pendingCards")).to_have_count(0)
    pill = h.page.locator("#cvOpts .codex-ask")
    expect(pill).to_be_visible()
    pill.click()
    sheet = h.page.locator("#codexAskSheet")
    expect(sheet).to_be_visible()
    expect(sheet.locator(".ask-next")).to_be_disabled()
    sheet.locator(".ask-choice").first.click()
    expect(sheet.locator(".ask-next")).to_be_enabled()
    sheet.locator(".ask-next").click()
    h.page.wait_for_function("!overlays.some(o => o.id === 'codexAskSheet')")
    assert h.answer_posts[-1]["answers"] == {"plan_step": ["前端卡片"]}

    # 2) Approval card on mobile ignores any pre-seeded localStorage choice (never defaults to approve).
    cmd_row = hooks_command_approval(
        card_id="approval:turn-1:mob1",
        command="git diff --stat",
        cwd="D:\\Synth\\projA",
        reason="查看改动范围",
    )
    h.page.evaluate(
        "([k, v]) => localStorage.setItem(k, JSON.stringify(v))",
        [f"lbr_question_cx-1:{cmd_row['id']}", {"decision": {"labels": ["允许一次"], "other": False, "text": ""}}],
    )
    h.states["cx-1"] = make_state("cx-1", [cmd_row])
    h.push_state("cx-1")
    expect(pill).to_be_visible()
    pill.click()
    expect(sheet).to_be_visible()
    expect(sheet.locator('[data-field="command"]')).to_contain_text("git diff --stat")
    expect(sheet.locator('[data-field="cwd"]')).to_contain_text("D:\\Synth\\projA")
    expect(sheet.locator('[data-field="reason"]')).to_contain_text("查看改动范围")
    # Pre-seeded localStorage choice was NOT loaded -> submit stays disabled until explicit pick!
    expect(sheet.locator(".ask-next")).to_be_disabled()
    assert all(
        sheet.locator(".ask-choice").nth(i).get_attribute("aria-checked") == "false"
        for i in range(sheet.locator(".ask-choice").count())
    )
    sheet.locator(".ask-choice").filter(has_text="拒绝").click()
    sheet.locator(".ask-next").click()
    h.page.wait_for_function("!overlays.some(o => o.id === 'codexAskSheet')")
    assert h.answer_posts[-1]["answers"] == {"decision": ["拒绝"]}

    # 3) Vendor-only approval on mobile still surfaces pill -> sheet without allow/deny buttons.
    h.states["cx-1"] = make_state("cx-1", [desktop_only_approval(request_id="desktop-approval")])
    h.push_state("cx-1")
    expect(pill).to_be_visible()
    pill.click()
    expect(sheet).to_be_visible()
    expect(sheet.locator(".ask-choice")).to_have_count(0)
    expect(sheet.locator(".ask-next")).to_have_count(0)
    expect(sheet).to_contain_text("在等你在电脑上批准")


def test_rejected_200_post_render_expiry_unconfirmed_recovery_and_long_expand(desktop_harness):
    h = desktop_harness
    # 1) State without `pending` field still renders approval card and handles HTTP 200 {ok: false, delivery_state: "rejected"}.
    long_cmd = "\n".join(f"echo step-{i}" for i in range(1, 10))
    long_files = [f"src/mod_{i}.py" for i in range(1, 9)]
    row_long = hooks_command_approval(
        card_id="approval:turn-1:long1",
        command=long_cmd,
        files=long_files,
        revision="rev-long-1",
    )
    h.states["cx-1"] = make_state("cx-1", [row_long], include_pending=False)
    h.answer_handler = lambda body: (200, {
        "ok": False,
        "delivery_state": "rejected",
        "text": "这个版本的 Codex 还不能从手机回答批准，请在电脑上处理",
    })
    h.open_chat("codex", "cx-1")

    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card).to_be_visible()
    expand_btn = card.locator(".codex-approval-expand")
    expect(expand_btn).to_have_text("展开完整内容")
    expect(card.locator('[data-field="files"] li')).to_have_count(7)  # 6 shown + summary line
    expand_btn.click()
    expect(expand_btn).to_have_text("收起完整内容")
    expect(card.locator('[data-field="files"] li')).to_have_count(8)

    card.locator('button[data-decision="accept"]').click()
    expect(card).to_have_attribute("data-state", "expired")
    expect(card.locator(".codex-approval-note")).to_contain_text("还不能从手机回答批准")
    expect(card.locator('button[data-decision="accept"]')).to_be_disabled()
    assert len(h.answer_posts) == 1

    # 2) Post-render expiry: card expires right after render before click -> pre-flight blocks POST completely.
    soon_ms = h.page.evaluate("Date.now() + 250")
    row_exp = hooks_command_approval(
        card_id="approval:turn-1:soon1",
        revision="rev-soon-1",
        expires_at=soon_ms,
    )
    h.states["cx-1"] = make_state("cx-1", [row_exp])
    h.answer_handler = h._default_answer
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-card-id", row_exp["id"])
    expect(card).to_have_attribute("data-answerable", "true")
    h.page.wait_for_timeout(350)
    card.locator('button[data-decision="accept"]').click()
    expect(card).to_have_attribute("data-answerable", "false")
    expect(card.locator('button[data-decision="accept"]')).to_have_count(0)
    assert len(h.answer_posts) == 1  # ZERO new POST sent!

    # 3) Unconfirmed error -> explicit refresh with receipt=unknown & card still pending -> unlocks safely without auto-submit.
    row_rec = hooks_command_approval(card_id="approval:turn-1:rec1", revision="rev-rec-1")
    h.states["cx-1"] = make_state("cx-1", [row_rec])
    h.answer_handler = lambda body: None  # network abort
    h.receipt_handler = lambda q: {"state": "unknown"}
    h.push_state("cx-1")
    expect(card).to_have_attribute("data-card-id", row_rec["id"])
    card.locator('button[data-decision="accept"]').click()
    expect(card).to_have_attribute("data-state", "unconfirmed")
    expect(card.locator('button[data-decision="accept"]')).to_be_disabled()
    assert len(h.answer_posts) == 2

    h.answer_handler = h._default_answer
    card.locator('button[data-action="refresh"]').click()
    expect(card).to_have_attribute("data-state", "idle")
    expect(card.locator(".codex-approval-note")).to_contain_text("仍在等待处理")
    # Refresh did NOT auto-resubmit!
    assert len(h.answer_posts) == 2
    card.locator('button[data-decision="decline"]').click()
    expect(card).to_have_count(0)
    assert len(h.answer_posts) == 3
    assert h.answer_posts[-1]["answers"] == {"decision": ["拒绝"]}

def test_server_offers_cancel_instead_of_decline(desktop_harness):
    h = desktop_harness
    row = session_command_approval()
    row["choices"] = [{"id": "accept", "label": "允许一次"}, {"id": "cancel", "label": "取消本轮"}]
    row["questions"][0]["options"] = [{"label": choice["label"]} for choice in row["choices"]]
    h.states["cx-1"] = make_state("cx-1", [row], capabilities_now={"approve": True})
    h.open_chat("codex", "cx-1")
    card = h.page.locator("#codexApprovalCards .codex-approval-card")
    expect(card.get_by_text("允许一次", exact=True)).to_be_visible()
    expect(card.get_by_text("拒绝", exact=True)).to_have_count(0)
    card.get_by_role("button", name="取消本轮").click()
    expect(card).to_have_count(0)
    assert h.answer_posts[-1]["answers"] == {"decision": ["取消本轮"]}
