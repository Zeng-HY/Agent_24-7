"""Desktop file dispatch and permission presentation with an intercepted browser origin."""
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

import test_web_antigravity as web
from agents import antigravity


class PermissionTests(unittest.TestCase):
    def test_global_conversation_and_unknown(self):
        for current, default, freshness, expected in [
            ("", "auto", "fresh", "auto"), ("auto", "turbo", "fresh", "auto"),
            ("", None, "unknown", None), ("", "turbo", "stale", "turbo")
        ]:
            with self.subTest(current=current, default=default):
                with patch.object(antigravity, "_global_permission", return_value=(default, freshness)):
                    item = antigravity._permission_details(current)
                self.assertEqual(item["source"], "conversation" if current else "global")
                self.assertEqual(item["effective_value"], expected)
                self.assertEqual(item["global_value"], default)
                self.assertEqual(item["freshness"], freshness)
                self.assertEqual(item["applies"], "next_message")


class DesktopFilesTests(unittest.TestCase):
    def test_existing_and_new_draft_targets(self):
        machine = web.WebAntigravityTests().machine()
        uploads = []

        def router(route):
            url = urlsplit(route.request.url)
            if url.path == "/":
                route.fulfill(content_type="text/html; charset=utf-8", body=web.render_page(machine))
            elif web.serve_static(route, url.path):
                return
            elif url.path == "/api/agents/antigravity/choices":
                with patch.object(antigravity, "_global_permission", return_value=("turbo", "fresh")):
                    route.fulfill(json={"permission": antigravity._permission_details()})
            elif url.path == "/api/chat/new/draft":
                route.fulfill(json={"request_id": "draft-files"})
            elif url.path == "/api/files/upload":
                uploads.append(url.query)
                route.fulfill(json={"kind": "file", "name": "document.pdf", "upload": "uploaded"})
            else:
                route.fulfill(json={"items": [], "ok": True})

        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(channel="chrome")
            page = browser.new_page()
            page.route("**/*", router)
            page.goto(web.ORIGIN + "/?console=1")
            page.wait_for_function("window.filesUI && window.newChatUI && window.genericCards")
            page.evaluate("""() => {
              const photo = new File(["img"], "photo.png", {type:"image/png"});
              const pdf = new File(["pdf"], "document.pdf");
              window.routed = [];
              codexUI.addPhotos = (me, files) => routed.push([me.id, files.map(f=>f.name)]);
              const me = {app:"antigravity", id:"existing"};
              filesUI.addDesktopFiles(me,[photo,pdf]);
              newChatUI.addDesktopFiles([pdf]);
            }""")
            page.wait_for_function("performance.getEntriesByType('resource').filter(e=>e.name.includes('/api/files/upload?')).length === 2")
            self.assertEqual(page.evaluate("routed"), [["existing", ["photo.png"]]])
            self.assertTrue(any("id=existing" in url for url in uploads))
            self.assertTrue(any("draft=draft-files" in url for url in uploads))
            self.assertEqual(page.evaluate("""genericCards.permissionLabel({source:"global",
                effective_label:"运行命令前问你",freshness:"fresh"})"""), "运行命令前问你")
            page.evaluate("""genericCards.paint({app:"antigravity",id:"existing"}, {
                capabilities_now:{attachments:false,settings:["permission"]}})""")
            chip = page.locator('#genericComposerTools > .generic-choice-tools [data-choice-kind="permission"]')
            chip.wait_for(state="attached")
            self.assertEqual(chip.text_content(), "全自动")
            self.assertTrue(page.locator("#genericAddBtn").evaluate("el => el.hidden"))
            self.assertFalse(page.locator("#genericComposerTools").evaluate("el => el.hidden"))
            selected = page.locator('#generic-choice-permission button[aria-pressed="true"]')
            self.assertEqual(selected.all_text_contents(), ["✓ 跟随全局"])
            browser.close()
