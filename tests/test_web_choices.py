"""Model and effort chips in an Antigravity conversation on the mobile web page."""
import json
from pathlib import Path
from urllib.parse import urlsplit
import unittest

from playwright.sync_api import expect, sync_playwright

from motion_check import static_body
import remote
from agents import registry

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = "https://teleply.local"


class WebChoicesTests(unittest.TestCase):
    def setUp(self):
        self.model = {"current": "", "effort": None, "overridden": False, "options": [
            {"id": "m1", "label": "模型一", "default_effort": "low",
             "efforts": [{"id": "low", "label": "低"}, {"id": "high", "label": "高"}]},
            {"id": "m2", "label": "模型二", "efforts": []}]}
        self.chat = {"app": "antigravity", "id": "a", "title": "测试对话", "status": "idle",
                     "updated": 1767323050000, "folder": "demo"}
        self.errors = []
        pw = self.enterContext(sync_playwright())
        browser = pw.webkit.launch()
        self.addCleanup(browser.close)
        self.page = browser.new_page(viewport={"width": 390, "height": 844}, reduced_motion="reduce")
        self.page.on("pageerror", lambda error: self.errors.append(str(error)))
        self.page.on("console", lambda msg: self.errors.append(msg.text) if msg.type == "error" else None)
        self.page.route("**/*", self.router)

    def router(self, route):
        path = urlsplit(route.request.url).path
        if path == "/":
            machine = {"name": "测试电脑", "apps": ["antigravity"], "agents": registry.manifests_for(["antigravity"])}
            html = remote.stamp_page(remote.PAGE_FILE.read_bytes())
            script = f"<script>window.MACHINE={json.dumps(machine)}</script>".encode()
            return route.fulfill(content_type="text/html; charset=utf-8", body=html.replace(b"<!--machine-->", script, 1))
        if path == "/api/status":
            return route.fulfill(json={"ok": True, "protocol": 2})
        if path == "/api/chats":
            return route.fulfill(json={"items": [self.chat], "total": 1, "has_more": False})
        if path == "/api/chat":
            return route.fulfill(json={**self.chat, "messages": [], "has_more": False})
        if path == "/api/agents/antigravity/state":
            return route.fulfill(json={"available": True, "status": "idle", "capabilities_now": {"settings": ["model"]}})
        if path == "/api/agents/antigravity/choices":
            return route.fulfill(json={"model": self.model, "applies": "next_message", "note": ""})
        if path == "/api/events":
            return route.fulfill(content_type="text/event-stream", body=": idle\n\n")
        if path.startswith("/api/"):
            return route.fulfill(json={})
        body = static_body(path.lstrip("/"))
        if body is not None:
            return route.fulfill(status=200, content_type="application/javascript; charset=utf-8", body=body)
        asset = ROOT / "static" / path.lstrip("/")
        if asset.is_file():
            return route.fulfill(path=asset)
        return route.fulfill(status=204)

    def open_chat(self):
        self.page.goto(ORIGIN)
        self.page.locator('#convList .conv[data-key="antigravity:a"]').click()
        return (self.page.locator('button[data-choice-kind="model"]'),
                self.page.locator('button[data-choice-kind="effort"]'))

    def check_menu(self, model, inherited):
        model.press("Enter")
        rows = self.page.locator("#generic-choice-model button.option-card")
        expect(rows.first).to_be_visible()
        expect(rows.first).to_contain_text("跟电脑设置")
        expect(rows.first).to_have_attribute("aria-pressed", str(inherited).lower())
        expect(rows.filter(has_text="模型一")).to_have_attribute("aria-pressed", str(not inherited).lower())

    def test_detected_model_with_inherited_selection(self):
        self.model.update(detected="m1", detected_effort="high")
        model, effort = self.open_chat()
        expect(model).to_have_text("模型一")
        expect(effort).to_have_text("高")
        self.check_menu(model, True)

    def test_explicit_selection(self):
        self.model.update(current="m1", effort="low", overridden=True, detected="m1", detected_effort="low")
        model, effort = self.open_chat()
        expect(model).to_have_text("模型一")
        expect(effort).to_have_text("低")
        self.check_menu(model, False)

    def test_old_response_without_detection(self):
        model, effort = self.open_chat()
        expect(model).to_have_text("跟电脑设置")
        expect(effort).to_have_count(0)
        self.assertEqual(self.errors, [])
