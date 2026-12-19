"""Offline Edge tests for Wave 104 desktop new-Claude permission selection."""
from __future__ import annotations

import json
import sys
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import claude_control  # noqa: E402
import remote  # noqa: E402
from agents import legacy as agent_legacy, registry as agent_registry  # noqa: E402
from test_web_antigravity import ORIGIN, render_page, serve_static  # noqa: E402


CLAUDE_MODELS = [
    {
        "id": "default",
        "label": "Default (recommended)",
        "model_id": "claude-opus-4-7",
        "efforts": [{"id": "medium", "label": "Medium"}, {"id": "high", "label": "High"}],
    },
    {
        "id": "claude-opus-4-7",
        "label": "Claude Opus 4.7",
        "description": "Most capable",
        "efforts": [{"id": "medium", "label": "Medium"}, {"id": "high", "label": "High"}],
        "selected": True,
    },
]

DEEPSEEK_PERMISSIONS = {
    "options": [
        {"value": "read-only", "name": "只读", "description": "只允许查看，不修改文件", "confirm": False},
        {"value": "workspace-write", "name": "工作区内修改", "description": "允许在工作区内编辑文件", "confirm": False},
        {"value": "danger-full-access", "name": "完全权限", "description": "可访问工作区外并直接执行命令", "confirm": True},
    ],
    "default_label": "跟电脑上 DeepSeek 的设置",
    "note": "",
}

ANTIGRAVITY_PERMISSIONS = {
    "source": "global",
    "global_value": "auto",
    "effective_value": "auto",
    "effective_label": "运行命令前问你",
    "freshness": "fresh",
    "default_label": "跟随全局",
    "note": "",
    "options": [
        {"value": "auto", "name": "运行命令前问你", "description": "改文件直接做，运行命令前询问", "confirm": False},
        {"value": "turbo", "name": "全自动", "description": "运行命令和改文件都不再询问", "confirm": True},
    ],
}


def claude_options_payload() -> dict:
    return {
        "models": CLAUDE_MODELS,
        "default_model_id": "claude-opus-4-7",
        "default_model_label": "Claude Opus 4.7",
        "permissions": claude_control.new_permissions([]),
        "note": "",
    }


def make_machine(*, include_agents: bool = True, voice: bool = True) -> dict:
    apps = ["codex", "claude", "deepseek", "antigravity"]
    machine = {
        "name": "测试电脑",
        "apps": apps,
        "voice": voice,
        "version": remote.VERSION,
        **agent_legacy.page_capabilities(apps),
    }
    if include_agents:
        machine["agents"] = agent_registry.manifests_for(apps)
    return machine


class PermissionHarness:
    def __init__(
        self,
        page,
        *,
        design: str = "mono",
        theme: str = "light",
        include_agents: bool = True,
        voice: bool = True,
        seed_storage: dict | None = None,
    ):
        self.page = page
        self.design = design
        self.theme = theme
        self.machine = make_machine(include_agents=include_agents, voice=voice)
        self.errors: list[str] = []
        self.posts: list[dict] = []
        self.retries: list[dict] = []
        self.draft_seq = 0
        self.state_by_rid: dict[str, dict] = {}
        self.next_state = {"state": "creating", "message": "正在创建对话"}

        page.on("pageerror", lambda err: self.errors.append(str(err)))
        page.route("**/*", self._route)
        init_lines = [
            f"localStorage.setItem('teleply.console.skin', {json.dumps(design)});",
            f"localStorage.setItem('teleply.theme.v1', {json.dumps(theme)});",
        ]
        for k, v in (seed_storage or {}).items():
            init_lines.append(f"localStorage.setItem({json.dumps(k)}, {json.dumps(v)});")
        page.add_init_script("\n".join(init_lines))

    def _route(self, route, request):
        url = urlsplit(request.url)
        if url.netloc != urlsplit(ORIGIN).netloc:
            return route.abort()
        path = url.path
        q = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}

        if path == "/":
            return route.fulfill(content_type="text/html; charset=utf-8", body=render_page(self.machine))
        if not path.startswith("/api/") and serve_static(route, path):
            return
        if path == "/api/status":
            return route.fulfill(json={"ok": True, "list_revision": 1, "ui_version": remote.VERSION})
        if path == "/api/chats":
            return route.fulfill(json={
                "items": [
                    {"app": "claude", "id": "cl-1", "title": "旧 Claude 会话", "folder": "demo-project", "status": "idle", "updated": 1767323000000},
                    {"app": "codex", "id": "cx-1", "title": "旧 Codex 会话", "folder": "demo-project", "status": "idle", "updated": 1767322900000},
                ],
                "has_more": False,
            })
        if path == "/api/chat":
            return route.fulfill(json={
                "app": q.get("app", "claude"),
                "id": q.get("id", "cl-1"),
                "title": "旧会话",
                "folder": "demo-project",
                "status": "idle",
                "messages": [{"id": "m1", "role": "assistant", "text": "你好"}],
            })
        if path == "/api/chat/folders":
            app = q.get("app", "claude")
            return route.fulfill(json={
                "items": [
                    {"path": "D:/Work/demo-project-long-name", "name": "demo-project-long-name", "sources": [app]},
                ]
            })
        if path == "/api/chat/new/options":
            app = q.get("app", "")
            if app == "claude":
                return route.fulfill(json=claude_options_payload())
            if app == "codex":
                return route.fulfill(json={
                    "models": [{"id": "gpt-5", "label": "GPT-5", "efforts": [{"id": "medium", "label": "Medium"}]}],
                    "default_model_id": "gpt-5",
                    "note": "",
                })
            if app == "deepseek":
                return route.fulfill(json={
                    "models": [{"id": "deepseek-v4", "label": "DeepSeek-V4", "efforts": []}],
                    "default_model_id": "deepseek-v4",
                    "note": "",
                })
            return route.fulfill(json={"models": [], "note": ""})
        if path == "/api/agents/antigravity/options":
            return route.fulfill(json={
                "models": [{"id": "gemini", "label": "Gemini", "efforts": [{"id": "high", "label": "High"}]}],
                "default_model_id": "gemini",
                "permissions": ANTIGRAVITY_PERMISSIONS,
                "note": "",
            })
        if path == "/api/deepseek/permissions":
            return route.fulfill(json=DEEPSEEK_PERMISSIONS)
        if path == "/api/chat/new/draft":
            self.draft_seq += 1
            return route.fulfill(json={"request_id": f"{self.draft_seq:032x}"})
        if path in ("/api/chat/new", "/api/agents/antigravity/create"):
            body = request.post_data_json
            self.posts.append(body)
            rid = body["request_id"]
            reply = {"request_id": rid, "app": body["app"], "title": body.get("text", "")[:30], "folder": "demo", **self.state_by_rid.get(rid, self.next_state)}
            return route.fulfill(json=reply)
        if path == "/api/chat/new/retry":
            body = request.post_data_json
            self.retries.append(body)
            rid = body["request_id"]
            return route.fulfill(json={"request_id": rid, "app": "claude", "state": "creating", "message": "正在继续原请求"})
        if path in ("/api/chat/new/state", "/api/agents/antigravity/create/state"):
            rid = q.get("request_id", "")
            reply = {"request_id": rid, "app": "claude", "title": "测试", "folder": "demo", **self.state_by_rid.get(rid, self.next_state)}
            return route.fulfill(json=reply)
        if path == "/api/chat/new/timing":
            return route.fulfill(json={"ok": True})
        if path == "/api/events":
            return route.fulfill(status=200, content_type="text/event-stream", body="")
        return route.fulfill(json={"items": [], "ok": True})

    def open_claude(self):
        self.page.goto(ORIGIN + "/?console=1")
        self.page.wait_for_function("!!window.newChatUI && !!window.consoleUI")
        self.page.evaluate("() => openNewSheet({app: 'claude'})")
        expect(self.page.locator("#newPermissionChoice")).to_be_visible()
        self.page.wait_for_function("document.getElementById('newPermissionChoice').title.includes('Manual')")


@pytest.fixture(scope="module")
def edge():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        yield browser
        browser.close()


def _assert_inside_viewport(page, selector: str):
    rect = page.locator(selector).evaluate("""el => {
        const r = el.getBoundingClientRect();
        return {x: r.x, y: r.y, right: r.right, bottom: r.bottom, w: r.width, h: r.height, iw: innerWidth, ih: innerHeight};
    }""")
    assert rect["w"] > 0 and rect["h"] > 0, (selector, rect)
    assert rect["x"] >= -1 and rect["right"] <= rect["iw"] + 1, (selector, rect)
    assert rect["y"] >= -1 and rect["bottom"] <= rect["ih"] + 1, (selector, rect)
    return rect


@pytest.mark.parametrize(
    "design,theme,viewport",
    [
        ("mono", "light", (1280, 800)),
        ("mono", "dark", (1280, 800)),
        ("mono", "light", (960, 720)),
        ("mono", "light", (520, 720)),
        ("mono", "light", (420, 720)),
        ("glass", "light", (1280, 800)),
        ("glass", "dark", (600, 720)),
        ("classic", "light", (1280, 800)),
        ("classic", "dark", (600, 720)),
    ],
)
def test_claude_permission_visibility_feedback_and_narrow_layout(edge, design, theme, viewport):
    ctx = edge.new_context(viewport={"width": viewport[0], "height": viewport[1]}, reduced_motion="reduce")
    page = ctx.new_page()
    try:
        harness = PermissionHarness(page, design=design, theme=theme, voice=True)
        harness.open_claude()

        assert page.evaluate("document.documentElement.dataset.consoleDesign") == design
        assert page.evaluate("document.documentElement.dataset.theme") == theme
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")

        perm_btn = page.locator("#newPermissionChoice")
        _assert_inside_viewport(page, "#newPermissionChoice")
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert perm_btn.get_attribute("data-permission-state") == "default"
        assert "Manual" in (perm_btn.get_attribute("aria-label") or "")
        assert "Auto" in (perm_btn.get_attribute("aria-label") or "")

        if design == "mono":
            # Send button must stay right-aligned inside the composer bar even when wrapped on narrow viewports.
            bar_right = page.locator("#newSheet .new-composer-bar").evaluate("n => n.getBoundingClientRect().right")
            send_right = page.locator("#newBtn").evaluate("n => n.getBoundingClientRect().right")
            assert abs(bar_right - send_right) <= 2, (bar_right, send_right)
        else:
            expect(page.locator("#newPermissionDetail")).to_be_visible()
            detail = page.locator("#newPermissionDetail").inner_text()
            assert "Manual" in detail and "Auto" in detail and "Plan" in detail

        default_style = perm_btn.evaluate("el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).borderColor]")

        # Open permission menu and verify Auto (需确认) / Manual / Plan are visible and inside viewport.
        perm_btn.click()
        if design == "mono":
            expect(page.locator("#newPermissionSheet[data-mono-menu].is-open")).to_be_visible()
        else:
            expect(page.locator("#newPermissionSheet.is-open")).to_be_visible()
        _assert_inside_viewport(page, "#newPermissionSheet .box")

        auto_row = page.locator('#newPermissionRows button[data-permission-value="auto"]')
        manual_row = page.locator('#newPermissionRows button[data-permission-value="manual"]')
        plan_row = page.locator('#newPermissionRows button[data-permission-value="plan"]')
        expect(auto_row).to_be_visible()
        expect(manual_row).to_be_visible()
        expect(plan_row).to_be_visible()
        expect(auto_row.locator(".new-perm-badge")).to_have_text("需确认")
        assert page.locator('#newPermissionRows button[data-permission-value=""]').get_attribute("aria-selected") == "true"

        # Pick Manual -> clear selected feedback in button + description/note.
        manual_row.click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")
        assert perm_btn.get_attribute("data-permission-state") == "selected"
        selected_style = perm_btn.evaluate("el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).borderColor]")
        assert selected_style != default_style, (design, theme, default_style, selected_style)
        if design == "mono":
            note = page.locator("#newSheet .new-permission-note")
            expect(note).to_be_visible()
            assert "Manual" in note.inner_text() and "每次改动前都先问你" in note.inner_text()
        else:
            assert "已选" in page.locator("#newPermissionDetail").inner_text()

        # Re-open menu -> Manual is marked selected.
        perm_btn.click()
        expect(page.locator('#newPermissionRows button[data-permission-value="manual"]')).to_have_attribute("aria-selected", "true")
        page.keyboard.press("Escape")
        assert not harness.errors
    finally:
        ctx.close()


def test_claude_default_manual_plan_auto_payloads_and_confirmation_semantics(edge):
    ctx = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = ctx.new_page()
    try:
        harness = PermissionHarness(page, design="mono", theme="light")
        harness.open_claude()

        # 1. Default send: never sends permission or auto-authorizes.
        page.locator("#newText").fill("默认权限发送")
        page.locator("#newBtn").click()
        page.wait_for_function("cur?.id.startsWith('new:')")
        assert len(harness.posts) == 1
        assert harness.posts[0]["app"] == "claude"
        assert "permission" not in harness.posts[0]
        assert "permission_confirmed" not in harness.posts[0]

        # 2. Manual send: sends permission='manual', permission_confirmed=False, then resets next draft.
        page.evaluate("() => openNewSheet({app: 'claude'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")
        page.locator("#newText").fill("手动确认发送")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('手动确认发送')")
        assert len(harness.posts) == 2
        assert harness.posts[1]["permission"] == "manual"
        assert harness.posts[1]["permission_confirmed"] is False

        # Fresh draft after send returns to default.
        page.evaluate("() => openNewSheet({app: 'claude'})")
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"

        # 3. Plan send: sends permission='plan', permission_confirmed=False.
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="plan"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Plan")
        page.locator("#newText").fill("计划模式发送")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('计划模式发送')")
        assert len(harness.posts) == 3
        assert harness.posts[2]["permission"] == "plan"
        assert harness.posts[2]["permission_confirmed"] is False

        # 4. Auto: cancel confirmation keeps default; confirm sends permission='auto', permission_confirmed=True.
        page.evaluate("() => openNewSheet({app: 'claude'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="auto"]').click()
        expect(page.locator("#confirmSheet.is-open")).to_be_visible()
        assert "Auto" in page.locator("#confirmText").inner_text()
        page.locator("#confirmSheet button", has_text="取消").click()
        expect(page.locator("#confirmSheet")).to_be_hidden()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"

        # Now confirm Auto.
        page.locator('#newPermissionRows button[data-permission-value="auto"]').click()
        expect(page.locator("#confirmSheet.is-open")).to_be_visible()
        page.locator("#confirmSheet button", has_text="确定").click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Auto")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "selected-confirm"
        expect(page.locator("#newSheet .new-permission-note")).to_contain_text("已确认")

        # Auto must never be persisted into localStorage as default.
        stored = json.loads(page.evaluate("localStorage.getItem('lbr_new_chat_v1')"))
        assert stored["permission"] is None

        page.locator("#newText").fill("自动模式已确认发送")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('自动模式已确认发送')")
        assert len(harness.posts) == 4
        assert harness.posts[3]["permission"] == "auto"
        assert harness.posts[3]["permission_confirmed"] is True

        # Next new chat MUST NOT stay on Auto!
        page.evaluate("() => openNewSheet({app: 'claude'})")
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"
        page.locator("#newText").fill("下一条保持默认")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('下一条保持默认')")
        assert len(harness.posts) == 5
        assert "permission" not in harness.posts[4]
        assert not harness.errors
    finally:
        ctx.close()


def test_stale_localstorage_auto_and_fallback_manifest_handling(edge):
    # Case 1: Pre-seeded stale localStorage with Auto (even missing confirm flag) must NEVER default to Auto.
    stale_draft = json.dumps({
        "app": "claude",
        "folder": "D:/Work/demo-project-long-name",
        "text": "旧草稿",
        "permission": {"value": "auto", "name": "Auto"},
    })
    ctx = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = ctx.new_page()
    try:
        harness = PermissionHarness(
            page,
            design="mono",
            include_agents=False,  # Also verify fallback manifest reveals Claude permissions from options API!
            seed_storage={"lbr_new_chat_v1": stale_draft},
        )
        harness.open_claude()

        expect(page.locator("#newPermissionChoice")).to_be_visible()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"

        # Sending stale draft without re-picking Auto does not auto-authorize.
        page.locator("#newBtn").click()
        page.wait_for_function("cur?.id.startsWith('new:')")
        assert len(harness.posts) == 1
        assert "permission" not in harness.posts[0]

        # Even under fallback manifest, user can still pick Manual and send it.
        page.evaluate("() => openNewSheet({app: 'claude'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        page.locator("#newText").fill("降级清单也能选 Manual")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('降级清单也能选 Manual')")
        assert len(harness.posts) == 2
        assert harness.posts[1]["permission"] == "manual"
        assert harness.posts[1]["permission_confirmed"] is False
        assert not harness.errors
    finally:
        ctx.close()


def test_switch_assistant_reopen_retry_and_restore_never_leak_permissions(edge):
    ctx = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = ctx.new_page()
    try:
        harness = PermissionHarness(page, design="mono", theme="light")
        harness.open_claude()

        # 1. Switch assistant: Claude Manual -> Codex -> DeepSeek -> Claude must not cross-contaminate.
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")

        page.locator("#newCodex").click()
        expect(page.locator("#newPermissionChoice")).to_be_hidden()
        page.locator("#newText").fill("发给 Codex")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('发给 Codex')")
        assert harness.posts[-1]["app"] == "codex"
        assert "permission" not in harness.posts[-1]

        page.evaluate("() => openNewSheet({app: 'deepseek'})")
        expect(page.locator("#newPermissionChoice")).to_be_visible()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="workspace-write"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 工作区内修改")

        page.locator("#newClaude").click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"

        # 2. Reopen New Chat after confirming Auto must clear Auto & confirmation.
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="auto"]').click()
        page.locator("#confirmSheet button", has_text="确定").click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Auto")
        page.evaluate("() => openConv({app: 'claude', id: 'cl-1', title: '旧 Claude 会话', folder: 'demo', status: 'idle'})")
        page.evaluate("() => openNewSheet({app: 'claude'})")
        expect(page.locator("#newPermissionName")).to_have_text("权限 · 默认")
        assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "default"

        # 3. Failed retry (can_submit): original job keeps its own Manual permission even after draft changes.
        harness.next_state = {"state": "draft", "message": "未收到提交"}
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        page.locator("#newText").fill("待继续发送的 Manual 请求")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#newInlineStatus')?.textContent.includes('尚未确认')")
        manual_rid = harness.posts[-1]["request_id"]
        assert harness.posts[-1]["permission"] == "manual"
        assert harness.posts[-1]["permission_confirmed"] is False

        # Change current draft to DeepSeek with another permission and switch to another chat so the Claude job sits in dock.
        page.evaluate("() => openConv({app: 'claude', id: 'cl-1', title: '旧 Claude 会话', folder: 'demo', status: 'idle'})")
        page.evaluate("() => openNewSheet({app: 'deepseek'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="read-only"]').click()

        # Retry the Claude job from dock -> must re-submit Claude's original Manual body, not DeepSeek's.
        harness.state_by_rid[manual_rid] = {"state": "creating", "message": "继续中"}
        page.locator("#newJobDock button", has_text="待继续发送的 Manual 请求").click()
        expect(page.locator("#newJobSheet.is-open")).to_be_visible()
        posts_before_retry = len(harness.posts)
        page.locator("#newRetry").click()
        page.wait_for_timeout(150)
        assert len(harness.posts) == posts_before_retry + 1
        retried = harness.posts[-1]
        assert retried["request_id"] == manual_rid
        assert retried["app"] == "claude"
        assert retried["permission"] == "manual"
        assert retried["permission_confirmed"] is False
        page.evaluate("closeSheet('newJobSheet')")

        # 4. Failed restore of an Auto job: restores Auto, requires fresh confirmation on resend.
        harness.next_state = {"state": "failed", "not_submitted": True, "message": "模拟失败"}
        page.evaluate("() => openNewSheet({app: 'claude'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="auto"]').click()
        page.locator("#confirmSheet button", has_text="确定").click()
        page.locator("#newText").fill("失败后恢复的 Auto 请求")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#newInlineStatus')?.textContent.includes('没发出去')")
        assert harness.posts[-1]["permission"] == "auto"
        assert harness.posts[-1]["permission_confirmed"] is True

        # Switch away from preview and switch draft to Codex before restoring the failed Claude Auto job.
        page.evaluate("() => openConv({app: 'claude', id: 'cl-1', title: '旧 Claude 会话', folder: 'demo', status: 'idle'})")
        page.evaluate("() => openNewSheet({app: 'codex'})")
        expect(page.locator("#newPermissionChoice")).to_be_hidden()

        page.locator("#newJobDock button", has_text="失败后恢复的 Auto 请求").click()
        expect(page.locator("#newJobSheet.is-open")).to_be_visible()
        page.locator("#newRestore").click()
        expect(page.locator("#newText")).to_have_value("失败后恢复的 Auto 请求")
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Auto")
        expect(page.locator("#newSheet .new-permission-note")).to_contain_text("发送前需确认")

        # Clicking send MUST ask for confirmation again; canceling must NOT send.
        posts_before_resend = len(harness.posts)
        page.locator("#newBtn").click()
        expect(page.locator("#confirmSheet.is-open")).to_be_visible()
        page.locator("#confirmSheet button", has_text="取消").click()
        expect(page.locator("#confirmSheet")).to_be_hidden()
        assert len(harness.posts) == posts_before_resend

        # Confirming on resend submits Auto with permission_confirmed=True.
        harness.next_state = {"state": "creating", "message": "已重发"}
        page.locator("#newBtn").click()
        expect(page.locator("#confirmSheet.is-open")).to_be_visible()
        page.locator("#confirmSheet button", has_text="确定").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('失败后恢复的 Auto 请求')")
        assert len(harness.posts) == posts_before_resend + 1
        assert harness.posts[-1]["app"] == "claude"
        assert harness.posts[-1]["permission"] == "auto"
        assert harness.posts[-1]["permission_confirmed"] is True

        # 5. Restoring a failed Codex job while Claude draft has Manual must NOT leak Manual into Codex.
        harness.next_state = {"state": "failed", "not_submitted": True, "message": "Codex 模拟失败"}
        page.evaluate("() => openNewSheet({app: 'codex'})")
        page.locator("#newText").fill("失败的 Codex 请求")
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#newInlineStatus')?.textContent.includes('没发出去')")
        page.evaluate("() => openConv({app: 'claude', id: 'cl-1', title: '旧 Claude 会话', folder: 'demo', status: 'idle'})")
        page.evaluate("() => openNewSheet({app: 'claude'})")
        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")
        page.locator("#newJobDock button", has_text="失败的 Codex 请求").click()
        expect(page.locator("#newJobSheet.is-open")).to_be_visible()
        page.locator("#newRestore").click()
        expect(page.locator("#newPermissionChoice")).to_be_hidden()
        harness.next_state = {"state": "creating", "message": "已重发"}
        posts_before_codex = len(harness.posts)
        page.locator("#newBtn").click()
        page.wait_for_function("document.querySelector('#cvMsgs').innerText.includes('失败的 Codex 请求')")
        assert len(harness.posts) == posts_before_codex + 1
        assert harness.posts[-1]["app"] == "codex"
        assert "permission" not in harness.posts[-1]
        assert not harness.errors
    finally:
        ctx.close()


def test_runtime_skin_switching_preserves_claude_permission_visibility_and_state(edge):
    ctx = edge.new_context(viewport={"width": 1100, "height": 760}, reduced_motion="reduce")
    page = ctx.new_page()
    try:
        harness = PermissionHarness(page, design="mono", theme="light", voice=True)
        harness.open_claude()

        page.locator("#newPermissionChoice").click()
        page.locator('#newPermissionRows button[data-permission-value="manual"]').click()
        expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")
        expect(page.locator("#newSheet .new-permission-note")).to_be_visible()

        for target_design, target_skin in [("glass", "glass"), ("classic", "classic"), ("mono", "glass")]:
            page.evaluate(
                """([design, skin]) => {
                    document.documentElement.dataset.consoleDesign = design;
                    document.documentElement.dataset.consoleSkin = skin;
                }""",
                [target_design, target_skin],
            )
            expect(page.locator("#newPermissionChoice")).to_be_visible()
            _assert_inside_viewport(page, "#newPermissionChoice")
            expect(page.locator("#newPermissionName")).to_have_text("权限 · Manual")
            assert page.locator("#newPermissionChoice").get_attribute("data-permission-state") == "selected"
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            if target_design == "mono":
                expect(page.locator("#newSheet .new-permission-note")).to_be_visible()
            else:
                expect(page.locator("#newPermissionDetail")).to_be_visible()
                assert "已选" in page.locator("#newPermissionDetail").inner_text()
        assert not harness.errors
    finally:
        ctx.close()


def test_emitted_claude_permission_payloads_match_backend_contract(tmp_path):
    from types import SimpleNamespace
    from unittest.mock import Mock, patch
    import chats
    from composer_references import References
    from new_conversations import NewConversations

    folder = tmp_path / "demo"
    folder.mkdir()
    history = SimpleNamespace(catalog=lambda: [{"app": "claude", "cwd": str(folder), "id": "c1", "title": "demo", "folder": "demo", "updated": 1}])
    bridge = SimpleNamespace(attachment=lambda i, t: {"original_size": 0})
    svc = NewConversations(history, References(history, tmp_path), bridge, Mock(), tmp_path / "svc")
    svc.claude = Mock()
    svc.claude.new_options.return_value = claude_options_payload()

    with patch("new_conversations.threading.Thread"), patch("new_conversations.chats.claude_sessions", return_value=[]):
        # Default, manual, plan, and confirmed auto are all accepted by the real backend.
        for extra, expected_perm in [
            ({}, None),
            ({"permission": "manual", "permission_confirmed": False}, "manual"),
            ({"permission": "plan", "permission_confirmed": False}, "plan"),
            ({"permission": "auto", "permission_confirmed": True}, "auto"),
        ]:
            rid = svc.create_draft()["request_id"]
            body = {"request_id": rid, "app": "claude", "folder": str(folder), "text": "测试", "attachments": [], "references": [], **extra}
            res = svc.submit(body)
            assert res["state"] == "creating"
            stored = svc._read(rid)[1]
            assert stored.get("permission") == expected_perm

        # Unconfirmed auto MUST be rejected by backend.
        rid = svc.create_draft()["request_id"]
        with pytest.raises(chats.InputNotSubmitted):
            svc.submit({
                "request_id": rid,
                "app": "claude",
                "folder": str(folder),
                "text": "未确认自动",
                "attachments": [],
                "references": [],
                "permission": "auto",
                "permission_confirmed": False,
            })
        assert svc._read(rid)[0] == "draft"
