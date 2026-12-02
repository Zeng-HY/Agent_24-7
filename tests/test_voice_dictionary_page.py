"""Drive the real settings sheets against an isolated dictionary in WebKit."""
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright

from motion_check import ORIGIN, handle
import voice_terms


def test_dictionary_page(tmp_path, monkeypatch):
    monkeypatch.setattr(voice_terms, "TERMS_FILE", tmp_path / "voice_terms.txt")
    voice_terms.save_text("# 词表\n宇岩桥 # 公司名，翻译公司\n")
    for word in ("焦元", "柳楠"):
        for _ in range(2):
            voice_terms.learn("示例", word)
    available = True
    with sync_playwright() as pw:
        browser = pw.webkit.launch()
        page = browser.new_page(viewport={"width": 390, "height": 844})
        def serve(route, req):
            if urlsplit(req.url).hostname != urlsplit(ORIGIN).hostname:
                return route.abort()
            path = urlsplit(req.url).path
            if not path.startswith("/api/voice/terms"):
                return handle(route, req)
            if not available:
                return route.abort()
            if req.method == "POST":
                body = req.post_data_json
                if path.endswith("/learn"):
                    return route.fulfill(json=voice_terms.learn(**body))
                if path.endswith("/entry"):
                    voice_terms.upsert_entry(**body)
                elif path.endswith("/remove"):
                    voice_terms.remove_entry(**body)
                else:
                    voice_terms.save_text(body["text"])
            return route.fulfill(json=voice_terms.dictionary_state())
        page.route("**/*", serve)
        page.goto(ORIGIN)
        page.wait_for_function("window.voiceUI")
        page.evaluate("openSheet('settingsSheet')")
        page.locator("#settingsSheet").get_by_role("button", name="语音词典").click()
        sheet = page.locator("#voiceTermsSheet")
        form = page.locator("#voiceEntryForm")
        expect(sheet).to_be_visible()
        sheet.locator(".setting-row").filter(has_text="柳楠").get_by_text("忽略").click()
        expect(sheet.get_by_text("柳楠", exact=False)).to_have_count(0)
        sheet.locator(".setting-row").filter(has_text="焦元").get_by_text("添加", exact=True).click()
        expect(form.get_by_label("写法", exact=True)).to_have_value("焦元")
        word = form.get_by_label("写法", exact=True)
        word.fill("宇岩桥")
        expect(form.get_by_role("button", name="保存")).to_be_disabled()
        word.fill("焦元")
        form.get_by_label("类别", exact=True).select_option("人名")
        form.get_by_label("常错写法", exact=True).fill("示例")
        form.get_by_label("常错写法", exact=True).press("Enter")
        form.get_by_role("button", name="移除常错写法 示例").click()
        form.get_by_text("高级", exact=True).click()
        form.get_by_label("读音（多音字）").fill("jiao yuan")
        form.get_by_role("button", name="保存").click()
        expect(sheet.get_by_text("人名", exact=True)).to_be_visible()
        expect(sheet.get_by_text("建议添加", exact=True)).to_have_count(0)
        sheet.get_by_role("button", name="编辑原文").click()
        text = form.get_by_label("词典原文")
        expect(text).to_have_value("# 词表\n宇岩桥 # 公司名，翻译公司\n焦元 @jiao yuan # 人名\n")
        text.fill("# 词表\n柳楠 # 人名，同事\n")
        form.get_by_role("button", name="保存").click()
        sheet.get_by_role("button", name="柳楠 同事").click()
        form.get_by_role("button", name="删除").click()
        page.get_by_role("button", name="取消", exact=True).click()
        expect(form).to_be_visible()
        form.get_by_role("button", name="删除").click()
        page.get_by_role("button", name="确定", exact=True).click()
        expect(sheet.get_by_text("加上你常说的人名", exact=False)).to_be_visible()
        page.get_by_role("button", name="关闭语音词典").click()
        available = False
        page.locator("#settingsSheet").get_by_role("button", name="语音词典").click()
        expect(sheet.get_by_text("电脑未连接", exact=False)).to_be_visible()
        expect(sheet.get_by_role("button", name="添加词")).to_be_disabled()
        expect(sheet.get_by_role("button", name="编辑原文")).to_be_disabled()
        browser.close()
