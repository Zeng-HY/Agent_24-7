"""Exercise the real console DOM and JS. All requests, including sends, are intercepted."""
from urllib.parse import parse_qs, urlsplit
from unittest.mock import patch

import pytest
from playwright.sync_api import expect, sync_playwright

from agents import antigravity, registry
from test_web_antigravity import ORIGIN, render_page, serve_static


def test_desktop_antigravity_route_rechecks_before_dispatch():
    agent = antigravity.AGENT()
    with patch.object(antigravity, "_hub", return_value=True), \
         patch.object(agent, "_find", return_value={"id": "a", "status": "running", "turn_started": 777}), \
         patch.object(antigravity, "_send_user_message") as send:
        for extra in [{"desktop_intent": "send"}, {"desktop_intent": "next_invocation", "expected_turn": 111}]:
            with pytest.raises(antigravity.ControlError):
                agent.send({"id": "a", "text": "test", **extra})
        send.assert_not_called()


def test_desktop_switch_drop_and_send():
    apps = ["codex", "claude", "deepseek", "antigravity"]
    machine = dict(name="测试工作站", apps=apps, agents=registry.manifests_for(apps), voice=False)
    chats = [dict(app=app, id="same-id", status="idle", title=app, preview="会话摘要",
                  folder="Work", cwd="D:/Work", updated=1796890000000) for app in apps]
    errors, uploads, sends = [], [], []
    state = dict(available=True, running=True, status="running", active_turn_id="running-turn",
                 settings={"model": "test", "mode": "default", "effort": "high"}, questions=[])

    def handler(route):
        url = urlsplit(route.request.url)
        query = parse_qs(url.query)
        path = url.path
        if path == "/":
            route.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        elif serve_static(route, path):
            return
        elif path == "/api/chats":
            route.fulfill(json={"items": chats, "total": len(chats)})
        elif path == "/api/chat":
            chat = next(c for c in chats if c["app"] == query["app"][0])
            route.fulfill(json={**chat, "messages": [
                {"id": "answer", "role": "assistant", "text": "这里有一段可供选择的正文。"}]})
        elif path.endswith("/state"):
            route.fulfill(json=state if "codex" in path else {"available": True, "running": False})
        elif path.endswith("/choices"):
            route.fulfill(json={"permission": {"source": "global", "global_value": "auto",
                "effective_label": "命令前询问", "freshness": "fresh", "options": []},
                "model": {"current": "gemini", "options": [{"id": "gemini", "label": "Gemini"}]}})
        elif path == "/api/chat/new/draft":
            route.fulfill(json={"request_id": "draft"})
        elif path == "/api/files/upload":
            uploads.append(query)
            route.fulfill(json={"kind": "file", "upload": str(len(uploads)), "name": "项目清单.xlsx"})
        elif path.endswith("/send"):
            payload = route.request.post_data_json
            sends.append(payload)
            route.fulfill(json={"accepted": True, "delivery_state":
                                "queued" if payload.get("intent") == "queue" else "accepted"})
        else:
            route.fulfill(json={"items": [], "ok": True})

    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        page = browser.new_page(viewport={"width": 1440, "height": 880})
        page.set_default_timeout(6000)
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.route("**/*", handler)
        page.goto(ORIGIN + "/?console=1&embedded=1")
        page.wait_for_selector("#newText")
        drop = """target => {
            const transfer = new DataTransfer();
            transfer.items.add(new File(["data"], "项目清单.xlsx"));
            return ['dragover','drop'].map(type => !target.dispatchEvent(
                new DragEvent(type,{bubbles:true,cancelable:true,dataTransfer:transfer})));
        }"""
        assert page.locator("#newText").evaluate(drop) == [True, True]
        expect(page.locator("#newRefs .is-file")).to_have_count(1)
        page.locator('#convList [data-key="antigravity:same-id"]').click()
        expect(page.locator('[data-choice-kind="permission"]')).to_have_text("命令前询问")
        assert page.locator("#cvMsgs").evaluate(drop) == [True, True]
        expect(page.locator("#referenceChips .is-file")).to_have_count(1)
        page.wait_for_function("referencesUI.pendingCount() === 0")
        assert len(uploads) == 2 and uploads[0]["draft"] == ["draft"] and uploads[1]["id"] == ["same-id"]
        page.evaluate("""() => codexUI.addImported(cur,{id:'photo', name:'photo.jpg'}, {size:5})""")
        page.locator('#consoleAgentStrip [data-app="codex"]').click()
        expect(page.locator(".generic-choice-tools")).to_have_count(0)
        expect(page.locator('.cv-row .composer-tools:visible')).to_have_count(1)
        expect(page.locator(".cv-row .stop-turn:visible")).to_have_count(1)
        expect(page.locator("#cvBtn")).to_be_hidden()
        expect(page.locator("#cvQueueBtn")).to_be_hidden()
        assert "Enter" not in page.locator("#cvText").get_attribute("placeholder")
        assert page.evaluate("codexUI.attachmentCount()") == 0
        area = page.locator("#cvText")
        for key, mode in [("Enter", "steer"), ("Control+Enter", "queue")]:
            area.fill("测试 " + mode)
            expect(page.locator("#cvBtn")).to_be_visible()
            expect(page.locator(".cv-row .stop-turn:visible")).to_have_count(0)
            expect(page.locator("#cvQueueBtn")).to_be_visible()
            with page.expect_request("**/api/codex/send"):
                area.press(key)
            page.wait_for_function("!sending && !document.getElementById('cvText').value")
            assert sends[-1]["intent"] == mode
            assert sends[-1]["expected_turn"] == "running-turn"
        assert len(sends) == 2
        expect(page.locator(".send-receipt.done")).to_have_count(0)
        page.locator("#cvMsgs .bub.assistant").first.evaluate("""el=>{
            getSelection().selectAllChildren(el.querySelector('p') || el);
            el.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));
        }""")
        button = page.locator("#consoleSelSideChatBtn")
        expect(button).to_be_visible()
        assert button.evaluate("b=>b.querySelector('span').offsetHeight <= b.clientHeight")
        page.keyboard.press("Escape")
        for width in (1360, 1024, 900, 740, 390):
            page.set_viewport_size({"width": width, "height": 768})
            page.evaluate("new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done(true))))")
            assert page.evaluate("""() => {
              const strip=document.querySelector('#consoleAgentStrip').getBoundingClientRect();
              const tools=document.querySelector('.cv-console-tools').getBoundingClientRect();
              const row=document.querySelector('.cv-row');
              return strip.right<=tools.left && row.scrollWidth<=row.clientWidth+1;
            }"""), width
        # Acknowledged text-only messages previously acquired an empty .sent-images
        # flex box whose block margins made them 16px taller than their originals.
        metrics = page.evaluate("""() => {
            const text='好，推送吧', rid='test-bubble';
            workspaceUI.observations=()=>[{rid,images:[],state:'delivered',recorded:true}];
            renderMsgs([
              {id:'plain',role:'user',text},
              {id:'acked',role:'user',text,client_request_id:rid},
              {id:'long',role:'user',text:text.repeat(30)},
              {id:'photo',role:'user',text,images:[{name:'icon',thumbnail:'/apple-touch-icon.png'}]}
            ]);
            return [...document.querySelectorAll('#cvMsgs .bub.user')].map(el=>{
              const style=getComputedStyle(el);
              return {height:el.offsetHeight, images:el.querySelectorAll('.sent-images').length,
                overflow:el.scrollWidth-el.clientWidth, key:el.dataset.key,
                compact:el.offsetHeight <= parseFloat(style.lineHeight)+20,
                rounded:style.borderBottomRightRadius===style.borderTopLeftRadius};
            });
        }""")
        plain, acked, long, photo = metrics
        assert acked["key"] == "outbox:test-bubble"
        assert acked["height"] == plain["height"] and acked["compact"] and acked["rounded"]
        assert acked["images"] == 0 and photo["images"] == 1
        assert long["height"] > plain["height"] and not any(m["overflow"] for m in metrics)
        assert not errors
        browser.close()
