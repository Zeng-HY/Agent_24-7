"""The web page with Antigravity: reading, sending a message to an idle conversation, and phone approvals.

Both engines are checked, as the other web tests do. The app's local service is a fake HTTP server on
127.0.0.1 and `language_server.exe` is replaced, so nothing here touches the real Antigravity.
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit
from unittest.mock import Mock, patch

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import codex_control  # noqa: E402
import machines  # noqa: E402
from motion_check import static_body
import remote  # noqa: E402
from agents import antigravity, legacy as agent_legacy, registry as agent_registry  # noqa: E402
from composer_references import References  # noqa: E402
from new_conversations import NewConversations  # noqa: E402
import antigravity_fixtures as fake  # noqa: E402

ORIGIN = "https://teleply.local"
NOW = 1767323050000
TRANSCRIPT = [fake.record(1, "USER_INPUT", "USER_EXPLICIT", "看看这个文件"),
              fake.record(2, "PLANNER_RESPONSE", "MODEL", "看完了，没有问题。")]


def render_page(machine: dict) -> bytes:
    page = remote.stamp_page(remote.PAGE_FILE.read_bytes())
    facts = json.dumps(machine, ensure_ascii=False).replace("<", "\\u003c")
    return page.replace(b"<!--machine-->", f"<script>window.MACHINE={facts};</script>".encode("utf-8"), 1)


def serve_static(route, path: str) -> bool:
    body = static_body(path.lstrip("/"))
    if body is not None:
        route.fulfill(status=200, content_type="application/javascript; charset=utf-8", body=body)
        return True
    static_file = ROOT / "static" / path.lstrip("/")
    if path != "/" and static_file.is_file():
        ctype = {".js": "application/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
                 ".png": "image/png", ".svg": "image/svg+xml"}.get(static_file.suffix, "application/octet-stream")
        route.fulfill(status=200, content_type=ctype, body=static_file.read_bytes())
        return True
    return False


class WebAntigravityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        self.enterContext(patch.object(antigravity.app_paths, "DATA", Path(self.temp.name)))
        start = patch.object(machines, "HOME", self.home)
        start.start()
        self.addCleanup(start.stop)

        self.personal = self.home / "Personal"
        self.personal.mkdir()
        self.public = self.home / "公共"
        self.public.mkdir()
        projects = self.home / ".gemini" / "config" / "projects"
        projects.mkdir(parents=True)
        (projects / "personal.json").write_text(json.dumps({
            "id": "proj-personal", "name": "Personal",
            "projectResources": {"resources": [{"folderUri": self.personal.as_uri()}]}}), encoding="utf-8")
        self.bridge = codex_control.Bridge()
        self.bridge.data_root = self.home / "attachments"
        self.bridge.data_root.mkdir()
        self.addCleanup(self.bridge.close)
        history = SimpleNamespace(catalog=lambda: [])
        self.new_chats = NewConversations(history, References(history, self.home), self.bridge, Mock(),
                                          self.home / "new-service")
        self.last_create: dict = {}

        self.hub = fake.FakeHub(self.home, steps=[])
        self.hub.__enter__()
        self.addCleanup(self.hub.__exit__, None, None, None)
        self.runner = fake.FakeAgentapi()
        patcher = patch.object(antigravity, "_run_language_server", self.runner)
        patcher.start()
        self.addCleanup(patcher.stop)

        self.sent: list[dict] = []
        self.answered: list[dict] = []
        self.folder_queries: list[str] = []
        self.build_scene()
        antigravity.reset()

        self.pw = sync_playwright().start()
        self.addCleanup(self.pw.stop)
        self.webkit = self.pw.webkit.launch()
        self.addCleanup(self.webkit.close)

    def build_scene(self, status: str = "CASCADE_RUN_STATUS_IDLE", steps: list[dict] | None = None) -> None:
        fake.write(self.home, [fake.row("a", title="测试对话 A", status=status)], transcripts={"a": TRANSCRIPT})
        self.hub.steps = list(steps or [])
        antigravity.reset()

    def machine(self) -> dict:
        apps = ["codex", "antigravity"]
        return {"name": "测试电脑", "apps": apps, "voice": False, "version": "0.27.0-test",
                "agents": agent_registry.manifests_for(apps), **agent_legacy.page_capabilities(apps)}

    def state_payload(self, conv_id: str) -> dict:
        agent = antigravity.AGENT()
        data = agent.state(conv_id)
        now = agent.capabilities_now(None, conv_id)
        if now:
            merged = dict(agent.manifest()["capabilities"])
            merged.update(now.get("capabilities") or {})
            data["capabilities_now"] = merged
            data["capability_notes"] = now.get("notes") or {}
        return data

    def router(self, route, request):
        u = urlsplit(request.url)
        path, q = u.path, parse_qs(u.query)
        js = lambda obj, status=200: route.fulfill(
            status=status, content_type="application/json; charset=utf-8",
            body=json.dumps(obj, ensure_ascii=False),
        )
        if path == "/":
            return route.fulfill(status=200, content_type="text/html; charset=utf-8", body=render_page(self.machine()))
        if path == "/api/status":
            return js({"ok": True, "ui_version": "0.27.0-test", "protocol": 2})
        if path == "/api/chats":
            agent = antigravity.AGENT()
            rows = agent.catalog(limit=100)["items"]
            app = q.get("app", ["all"])[0]
            return js({"items": [row for row in rows if app == "all" or row["app"] == app],
                       "total": len(rows), "has_more": False, "next_cursor": ""})
        if path == "/api/chat":
            cid = q.get("id", [""])[0]
            return js(antigravity.AGENT().read(cid, limit=100))
        if path == "/api/chat/folders":
            app = q.get("app", [""])[0]
            self.folder_queries.append(app)
            if app == "antigravity":
                items = [{"path": str(self.personal), "name": "Personal", "sources": ["Antigravity 项目"]}]
            else:
                items = [{"path": str(self.public), "name": "公共", "sources": ["Codex 项目"]}]
            return js({"items": items})
        if path == "/api/chat/new/draft":
            return js(self.new_chats.create_draft())
        if path == "/api/agents/antigravity/options":
            return js({"models": [{"id":"carbon", "label":"Gemini 4 Carbon", "efforts":[{"id":"high","label":"High"},{"id":"low","label":"Low"}]}],
                       "note":"", "default_model_label":"Gemini 4 Carbon", "default_model_id":"carbon",
                       "default_effort_id":"high", "default_effort_label":"High",
                       "permissions":{"options":antigravity._permissions(), "default_label":"跟电脑上的权限设置",
                                      "note":""}})
        if path == "/api/agents/antigravity/choices":
            return js({"model":{"current":"","current_label":"跟电脑设置","effort":None,"options":[]},
                       "permission":{"current":"","current_label":"跟电脑设置","options":antigravity._permissions()},
                       "applies":"next_message","note":""})
        if path == "/api/agents/antigravity/choose":
            self.last_choice = json.loads(request.post_data or "{}")
            return js({"ok":True,"message":"已换成全自动，下一条消息起生效","choices":{
                "permission":{"current":"turbo","current_label":"全自动","options":antigravity._permissions()},
                "applies":"next_message","note":""}})
        if path == "/api/agents/antigravity/create":
            body = json.loads(request.post_data or "{}")
            self.last_create = body
            fake.write(self.home, [fake.row("a", title="测试对话 A"), fake.row("new-1", title="新对话")],
                       transcripts={"a": TRANSCRIPT, "new-1": [
                           fake.record(1, "USER_INPUT", "USER_EXPLICIT", antigravity.WARM_UP),
                           fake.record(2, "PLANNER_RESPONSE", "MODEL", "好的。")]})
            antigravity.reset()
            with patch("new_conversations.threading.Thread"):
                self.new_chats.submit(body)
            self.new_chats._run(body["request_id"])
            return js(self.new_chats.status(body["request_id"]))
        if path == "/api/agents/antigravity/create/state":
            return js(self.new_chats.status(q.get("request_id", [""])[0]))
        if path == "/api/agents/antigravity/state":
            return js(self.state_payload(q.get("id", [""])[0]))
        if path == "/api/agents/antigravity/send":
            body = json.loads(request.post_data or "{}")
            self.sent.append(body)
            try:
                result = antigravity.AGENT().send(body)
            except antigravity.ControlError as exc:
                return js({"error": str(exc)}, exc.status)
            with (fake.data_root(self.home) / "brain" / body["id"] / ".system_generated" / "logs"
                  / "transcript.jsonl").open("a", encoding="utf-8") as file:
                file.write(json.dumps(fake.record(9, "USER_INPUT", "USER_EXPLICIT", body["text"],
                                                  created_at=datetime.now(timezone.utc).isoformat()),
                                      ensure_ascii=False) + "\n")
            return js(result)
        if path == "/api/agents/antigravity/answer":
            body = json.loads(request.post_data or "{}")
            self.answered.append(body)
            try:
                return js(antigravity.AGENT().answer(body))
            except antigravity.ControlError as exc:
                return js({"error": str(exc)}, exc.status)
        if path == "/api/codex/state":
            return js({"available": True, "running": False, "status": "idle",
                       "settings": {"model": "gpt-5", "effort": "high", "mode": "default"},
                       "catalog": {"models": []}, "questions": [], "queued": [], "images": []})
        if path == "/api/events":
            return js({}, 404)
        if path.startswith("/api/"):
            return js({})
        if serve_static(route, path):
            return
        route.fulfill(status=404, body="")

    def page_for(self, browser):
        ctx = browser.new_context(viewport={"width": 390, "height": 844}, reduced_motion="reduce")
        self.addCleanup(ctx.close)
        page = ctx.new_page()
        errors: list[str] = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.route(ORIGIN + "/**", self.router)
        page.goto(ORIGIN, wait_until="load")
        page.wait_for_function("document.querySelectorAll('#convList .conv').length === 1")
        return page, errors

    def engines(self):
        for engine in ("webkit", "chromium"):
            with self.subTest(engine=engine):
                browser = self.webkit if engine == "webkit" else self.pw.chromium.launch(channel="chrome", headless=True)
                try:
                    self.build_scene()
                    self.last_create.clear()
                    self.sent.clear()
                    self.answered.clear()
                    self.runner.calls.clear()
                    yield engine, browser
                finally:
                    for context in browser.contexts:
                        context.close()
                    if engine != "webkit":
                        browser.close()

    def test_an_idle_conversation_sends_a_message_from_the_page(self):
        for _engine, browser in self.engines():
            self.build_scene(status="CASCADE_RUN_STATUS_IDLE")
            page, errors = self.page_for(browser)
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            page.wait_for_function("document.getElementById('cvMsgs').textContent.includes('看完了，没有问题。')")
            self.assertFalse(page.evaluate("document.getElementById('genericComposerTools').hidden"))
            self.assertTrue(page.evaluate("document.querySelector('.cv-top button[aria-label=\"停止当前轮\"]').hidden"))

            chip = page.locator('.generic-choice-tools button[data-choice-kind="permission"]')
            chip.click()
            page.locator('#generic-choice-permission button.option-card').filter(has_text="全自动").click()
            page.locator("#confirmSheet").get_by_text("确定", exact=True).click()
            page.wait_for_function(
                "document.querySelector('.generic-choice-tools button[data-choice-kind=\"permission\"] .composer-label')"
                "?.textContent.includes('全自动')")
            self.assertEqual(self.last_choice, {"id":"a","kind":"permission","value":"turbo","confirmed":True})

            page.locator("#cvText").fill("手机发来的消息")
            page.locator("#cvBtn").click()
            page.wait_for_function("document.getElementById('cvMsgs').textContent.includes('手机发来的消息')")
            self.assertEqual(self.sent[-1]["id"], "a")
            self.assertEqual(self.sent[-1]["text"], "手机发来的消息")
            self.assertEqual(self.runner.calls, [])
            body = self.hub.calls("SendUserCascadeMessage")[-1]["body"]
            self.assertEqual(body["items"], [{"text": "手机发来的消息"}])
            self.assertEqual(errors, [])

    def wide_page(self, browser, address=""):
        ctx = browser.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
        self.addCleanup(ctx.close)
        page = ctx.new_page()
        errors: list[str] = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.route(ORIGIN + "/**", self.router)
        page.goto(ORIGIN + address, wait_until="load")
        page.wait_for_function("(document.documentElement.dataset.console !== '1' || !!window.consoleUI) && document.querySelectorAll('#convList .conv').length === 1")
        return page, errors

    def test_desktop_ack_replaces_the_local_bubble_even_after_restart(self):
        browser = self.pw.chromium.launch(channel="msedge", headless=True)
        try:
            page, errors = self.wide_page(browser, "/?console=1")
            page.set_default_timeout(6000)
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            page.wait_for_selector('#cvMsgs .bub.assistant')
            for count in (1, 2):
                page.locator("#cvText").fill("同一条测试消息")
                page.locator("#cvBtn").click()
                page.wait_for_function("""n => workspaceUI.observations().filter(m => m.recorded).length === n""",
                                       arg=count)
                bubbles = page.locator("#cvMsgs .bub.user").filter(has_text="同一条测试消息")
                self.assertEqual(bubbles.count(), count)
                self.assertEqual(len(self.sent), count)
            page.reload()
            page.wait_for_function("document.querySelectorAll('#cvMsgs .bub.user').length >= 3")
            self.assertEqual(page.locator("#cvMsgs .bub.user").filter(has_text="同一条测试消息").count(), 2)
            self.assertEqual(len(self.sent), 2)
            self.assertEqual(errors, [])
        finally:
            browser.close()

    def test_only_the_address_mark_turns_the_console_on(self):
        mode = "[document.documentElement.dataset.console || '', window.consoleUI ? window.consoleUI.isDesktop() : false]"
        for _engine, browser in self.engines():
            page, errors = self.wide_page(browser)
            self.assertEqual(page.evaluate(mode), ["", False])
            page, marked_errors = self.wide_page(browser, "/?console=1")
            self.assertEqual(page.evaluate(mode), ["1", True])
            page.set_viewport_size({"width": 390, "height": 844})
            page.wait_for_timeout(300)
            self.assertEqual(page.evaluate(mode), ["1", True])
            page, phone_errors = self.wide_page(browser, "/?console=1&mobile=1")
            self.assertEqual(page.evaluate(mode), ["", False])
            self.assertEqual(errors + marked_errors + phone_errors, [])

    def test_a_twelve_line_draft_scrolls_on_a_phone(self):
        for _engine, browser in self.engines():
            self.build_scene(status="CASCADE_RUN_STATUS_IDLE")
            page, errors = self.page_for(browser)
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            page.wait_for_function("document.getElementById('cvMsgs').textContent.includes('看完了，没有问题。')")
            page.locator("#cvText").fill("\n".join(str(n) for n in range(1, 13)))
            state = page.evaluate("""() => {
                const t = document.getElementById('cvText');
                return {inline: t.style.overflowY, shown: getComputedStyle(t).overflowY,
                        taller: t.scrollHeight > t.clientHeight + 1};
            }""")
            self.assertTrue(state["taller"], state)
            self.assertEqual(state["inline"], "", state)
            self.assertIn(state["shown"], ("auto", "scroll"), state)
            self.assertEqual(errors, [])

    PASTE = """(text) => {
        window.newChatUI.addFiles = files => { window.pastedPictures = (window.pastedPictures || 0) + files.length; };
        const picture = new File([new Uint8Array([137, 80, 78, 71])], 'a.png', {type: 'image/png'});
        const event = new Event('paste', {bubbles: true, cancelable: true});
        Object.defineProperty(event, 'clipboardData', {value: {
            items: [{kind: 'file', type: 'image/png', getAsFile: () => picture}],
            getData: kind => kind === 'text/plain' ? text : '',
        }});
        document.getElementById('newText').dispatchEvent(event);
        return [event.defaultPrevented, window.pastedPictures || 0];
    }"""

    def test_a_paste_is_taken_over_only_in_the_console_and_only_without_text(self):
        for _engine, browser in self.engines():
            page, errors = self.page_for(browser)
            self.assertEqual(page.evaluate(self.PASTE, ""), [False, 0])
            self.assertEqual(page.evaluate(self.PASTE, "带图的文字"), [False, 0])
            page, wide_errors = self.wide_page(browser, "/?console=1")
            self.assertEqual(page.evaluate(self.PASTE, "带图的文字"), [False, 0])
            self.assertEqual(page.evaluate(self.PASTE, ""), [True, 1])
            self.assertEqual(errors + wide_errors, [])

    def test_the_new_sheet_asks_for_antigravity_projects(self):
        for _engine, browser in self.engines():
            page, errors = self.page_for(browser)
            page.evaluate("openNewSheet({app:'antigravity'})")
            page.wait_for_selector("#newSheet", state="visible")
            page.wait_for_function("document.getElementById('newFolderName').textContent === 'Personal'")
            self.assertEqual(self.folder_queries[-1], "antigravity")
            self.assertEqual(errors, [])

    def test_desktop_model_refresh_does_not_replace_a_manual_pick(self):
        browser = self.pw.chromium.launch(channel="msedge", headless=True)
        self.addCleanup(browser.close)
        page, errors = self.wide_page(browser, "/?console=1")
        page.set_default_timeout(10000)
        options = {"models": [{"id":name,"label":name,"efforts":[]} for name in ("Carbon","Neon","Opus")],
                   "default_model_id":"Carbon"}
        page.route(ORIGIN + "/api/agents/antigravity/options",
                   lambda route: route.fulfill(status=200, content_type="application/json", body=json.dumps(options)))
        page.evaluate("openNewSheet({app:'antigravity'})")
        page.wait_for_function("document.getElementById('newModelName').textContent === 'Carbon'")
        options["default_model_id"] = "Neon"
        page.evaluate("window.dispatchEvent(new Event('focus'))")
        page.wait_for_function("document.getElementById('newModelName').textContent === 'Neon'")
        page.locator("#newModelChoice").click()
        page.locator("#newModelRows button").filter(has_text="Opus").click()
        page.wait_for_selector("#newModelSheet", state="hidden")
        page.evaluate("window.dispatchEvent(new Event('focus'))")
        self.assertEqual(page.locator("#newModelName").text_content(), "Opus")
        self.assertEqual(errors, [])

    def test_mono_effort_picker_and_escape_keep_the_draft(self):
        browser = self.pw.chromium.launch(channel="msedge", headless=True)
        self.addCleanup(browser.close)
        page, errors = self.wide_page(browser, "/?console=1")
        page.set_default_timeout(8000)
        page.locator('#convList .conv[data-key="antigravity:a"]').click()
        page.evaluate("openNewSheet({app:'antigravity'})")
        page.fill("#newText","只保留草稿")
        page.locator("#newEffortChoice").click()
        page.locator("#newStrengthRows button").filter(has_text="Low").click()
        self.assertIn("Low", page.locator("#newEffortChoice").inner_text())
        for selector in ("#newFolderChoice","#newModelChoice","#newPermissionChoice"):
            page.locator(selector).click()
            page.wait_for_selector("[data-mono-menu].is-open")
            page.keyboard.press("Escape")
            page.wait_for_selector("[data-mono-menu].is-open", state="detached")
            self.assertEqual(page.get_attribute("html","data-console-stage"),"new")
            self.assertEqual(page.input_value("#newText"),"只保留草稿")
        self.assertEqual(errors, [])

    def test_no_project_from_desktop_picker(self):
        for _engine, browser in self.engines():
            self.build_scene()
            self.runner.stdout = json.dumps({"response": {"newConversation": {"conversationId": "new-1"}}})
            page, errors = self.wide_page(browser, "/?console=1")
            page.set_default_timeout(8000)
            page.evaluate("openNewSheet({app:'antigravity'})")
            page.wait_for_function("document.getElementById('newFolderName').textContent === 'Personal'")
            page.locator("#newFolderChoice").click()
            self.assertEqual(page.locator('#newModelName').text_content(), "Gemini 4 Carbon")
            self.assertEqual(page.locator('#newModelDetail').text_content(), "High")
            page.wait_for_function("document.activeElement.id === 'newSearch'")
            self.assertTrue(page.locator("#newPicker.popover").is_visible())
            page.fill("#newSearch", "No Project")
            page.wait_for_function("document.querySelectorAll('#newPickerResults button').length === 1")
            self.assertNotIn("没有匹配", page.locator("#newPickerResults").inner_text())
            page.locator("#newPickerResults button").filter(has_text="无项目").click()
            self.assertEqual(page.locator("#newFolderName").text_content(), "无项目")
            page.fill("#newText", "无项目测试")
            page.locator("#newBtn").click()
            for _ in range(50):
                if self.last_create:
                    break
                page.wait_for_timeout(100)
            self.assertIs(self.last_create["projectless"], True)
            self.assertEqual(self.last_create["folder"], "")
            self.assertNotIn("ANTIGRAVITY_PROJECT_ID", self.runner.calls[0]["env"])
            self.assertEqual(errors, [])

    def test_switching_to_antigravity_reloads_projects_and_creates(self):
        for _engine, browser in self.engines():
            self.build_scene()
            self.runner.stdout = json.dumps(
                {"response": {"newConversation": {"conversationId": "new-1"}}})
            page, errors = self.page_for(browser)
            page.evaluate("openNewSheet({app:'codex'})")
            page.wait_for_selector("#newSheet", state="visible")
            page.wait_for_function("document.getElementById('newFolderName').textContent === '公共'")
            page.locator('#newSheet [data-app="antigravity"]').click()
            page.wait_for_function("document.getElementById('newFolderName').textContent === 'Personal'")
            self.assertEqual(self.folder_queries[-1], "antigravity")
            page.wait_for_function("document.querySelector('#newModelName').textContent === 'Gemini 4 Carbon · High'")
            self.assertTrue(page.locator("#newAdd").is_visible())
            page.locator("#newPermissionChoice").click()
            page.locator("#newPermissionRows button").filter(has_text="全自动").click()
            page.locator("#confirmSheet").get_by_text("确定", exact=True).click()
            page.fill("#newText", "新对话第一句")
            page.locator("#newBtn").click()
            for _ in range(50):
                if self.last_create:
                    break
                page.wait_for_timeout(100)
            self.assertEqual(self.last_create["folder"], str(self.personal))
            self.assertEqual(self.last_create["permission"], "turbo")
            self.assertIs(self.last_create["permission_confirmed"], True)
            status = self.new_chats.status(self.last_create["request_id"])
            self.assertEqual((status["state"], status["id"]), ("accepted", "new-1"))
            self.assertEqual(self.runner.calls[0]["args"][-1], antigravity.WARM_UP)
            self.assertEqual(errors, [])

    def test_a_running_conversation_takes_a_message_on_the_next_invocation(self):
        for _engine, browser in self.engines():
            self.build_scene(status="CASCADE_RUN_STATUS_RUNNING")
            page, errors = self.page_for(browser)
            page.route(ORIGIN + "/api/agents/antigravity/choices?*", lambda route: route.fulfill(status=404))
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            page.wait_for_function("document.getElementById('cvMsgs').textContent.includes('看完了，没有问题。')")
            page.wait_for_function("document.getElementById('cvMeta').textContent.includes('运行中')")

            page.locator("#cvText").fill("现在能发吗")
            page.locator("#cvBtn").click()
            page.wait_for_function("document.getElementById('cvMsgs').textContent.includes('现在能发吗')")
            self.assertEqual(page.locator('.generic-choice-tools button[data-choice-kind="permission"]').count(), 0)
            self.assertEqual(self.sent[-1]["text"], "现在能发吗")
            self.assertEqual(self.runner.calls, [])
            body = self.hub.calls("SendUserCascadeMessage")[-1]["body"]
            self.assertEqual(body["deliveryStrategy"], "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION")
            self.assertEqual(errors, [])

    def test_monitor_questions_have_separate_drafts_and_submit_to_their_own_conversation(self):
        self.build_scene(status="CASCADE_RUN_STATUS_RUNNING", steps=[fake.question_step()])
        browser = self.pw.chromium.launch(channel="msedge", headless=True)
        self.addCleanup(browser.close)
        page, errors = self.wide_page(browser, "/?console=1")
        page.set_default_timeout(16000)
        fake.write(self.home, [fake.row(i, title=i, status="CASCADE_RUN_STATUS_RUNNING") for i in ("a", "b")],
                   transcripts={"a": TRANSCRIPT, "b": TRANSCRIPT})
        antigravity.reset()
        page.locator('#convList .conv[data-key="antigravity:a"]').click()
        page.locator("#cvOpts .gc-write").first.click()
        main = page.locator("#cvOpts .gc-other").first
        main.fill("主窗草稿")
        page.evaluate("""() => {
          const box = document.createElement('div');
          box.style.cssText = 'position:fixed;inset:10px 10px auto auto;width:430px;height:640px;z-index:10000';
          document.body.append(box);
          window.testTile = window.consoleSideChatUI.mount(box,
            {sideConv:{app:'antigravity',id:'b',title:'B'},monitor:true});
        }""")
        side = page.locator(".cside-cards .gc-wrap")
        side.get_by_role("radio", name="深色").click()
        side.get_by_role("checkbox", name="PDF").click()
        self.assertEqual(main.input_value(), "主窗草稿")
        side.locator(".gc-submit").click()
        side.wait_for(state="detached")
        self.assertEqual(self.hub.calls("HandleCascadeUserInteraction")[-1]["body"]["cascadeId"], "b")
        page.evaluate("window.testTile.destroy()")
        self.assertEqual(errors, [])

    def test_long_questions_scroll_below_the_submit_button(self):
        step = fake.question_step()
        questions = step["requestedInteraction"]["askQuestion"]["questions"]
        questions.extend({"question": "补充问题" + str(i), "options": [
            {"id": "a", "text": "long_unbroken_text_" * 18}]} for i in range(4))
        self.build_scene(status="CASCADE_RUN_STATUS_RUNNING", steps=[step])
        browser = self.pw.chromium.launch(channel="msedge", headless=True)
        self.addCleanup(browser.close)
        page, errors = self.wide_page(browser, "/?console=1")
        page.set_default_timeout(10000)
        page.locator('#convList .conv[data-key="antigravity:a"]').click()
        body = page.locator("#cvOpts .gc-body")
        body.wait_for(state="visible")
        page.set_viewport_size({"width": 490, "height": 760})
        page.evaluate("document.documentElement.dataset.theme='dark'")
        bounds = body.evaluate("""el => {
          const submit = document.querySelector('#cvOpts .gc-submit');
          const before = submit.getBoundingClientRect();
          el.scrollTop = el.scrollHeight;
          const last = el.lastElementChild.getBoundingClientRect();
          const after = submit.getBoundingClientRect();
          const surface = el.getBoundingClientRect();
          return [el.scrollTop > 0, el.scrollWidth <= el.clientWidth + 1,
                  before.top === after.top, after.bottom <= surface.top + 1, last.bottom <= surface.bottom + 1];
        }""")
        self.assertEqual(bounds, [True] * 5)
        self.assertEqual(errors, [])

    def test_question_card_on_desktop_and_phone(self):
        for engine, browser in self.engines():
            self.build_scene(status="CASCADE_RUN_STATUS_RUNNING", steps=[fake.question_step()])
            page, errors = self.page_for(browser) if engine == "webkit" else self.wide_page(browser, "/?console=1")
            page.set_default_timeout(8000)
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            card = page.locator("#cvOpts .gc-wrap .codex-card")
            card.wait_for(state="visible")
            self.assertTrue(card.locator(".gc-submit").is_disabled())
            if engine != "webkit":
                page.wait_for_function("document.getElementById('cvMeta').textContent.includes('等待回答')")
                self.assertEqual(card.locator(".gc-other:visible").count(), 0)
                self.assertEqual(card.locator(".card-state").text_content(), "已答 0 / 2")
                card.locator(".gc-write").first.click()
                page.keyboard.press("Escape")
                self.assertTrue(card.locator(".gc-other").first.is_hidden())
                card.locator(".gc-write").first.click()
            card.locator(".gc-other").first.fill("跟随系统")
            if engine != "webkit":
                self.assertEqual(card.locator(".card-state").text_content(), "已答 1 / 2")
            card.get_by_role("checkbox", name="文档").click()
            card.get_by_role("checkbox", name="PDF").click()
            if engine != "webkit":
                self.assertEqual(card.locator(".card-state").text_content(), "已答 2 / 2")
            card.locator(".gc-submit").click()
            card.wait_for(state="detached")
            interaction = self.hub.calls("HandleCascadeUserInteraction")[-1]["body"]["interaction"]
            self.assertNotIn("permission", interaction)
            first, second = interaction["askQuestion"]["responses"]
            self.assertEqual(first["writeInResponse"], "跟随系统")
            self.assertEqual(second["selectedOptionIds"], ["doc", "pdf"])
            self.assertEqual(errors, [])

    def test_an_approval_card_is_answered_with_the_fake_service(self):
        for _engine, browser in self.engines():
            self.build_scene(status="CASCADE_RUN_STATUS_RUNNING", steps=[fake.waiting_step()])
            page, errors = self.page_for(browser)
            page.locator('#convList .conv[data-key="antigravity:a"]').click()
            page.wait_for_function("document.querySelectorAll('#cvOpts .gc-wrap .codex-card').length === 1")

            card = page.locator("#cvOpts .gc-wrap .codex-card").first
            self.assertEqual(card.locator(".card-title").evaluate("n => n.firstChild.textContent"),
                             "Antigravity 想运行命令")
            self.assertEqual(card.locator(".gc-detail").text_content(), "npm test")
            self.assertEqual([text.strip() for text in card.locator(".card-actions button").all_text_contents()],
                             ["允许一次", "本对话里这条都允许", "拒绝"])

            card.get_by_role("button", name="允许一次", exact=True).click()
            page.wait_for_function("document.querySelectorAll('#cvOpts .gc-wrap .codex-card').length === 0")
            body = self.hub.calls("HandleCascadeUserInteraction")[-1]["body"]
            self.assertEqual(body["cascadeId"], "a")
            self.assertEqual(body["interaction"], {
                "trajectoryId": "traj-1", "stepIndex": 3,
                "permission": {"allow": True, "scope": "PERMISSION_SCOPE_ONCE"}})
            self.assertEqual(self.answered[-1]["question_id"], "traj-1:3")
            self.assertEqual(self.answered[-1]["answers"], {"decision": ["允许一次"]})
            self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
