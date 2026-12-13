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


def test_cross_agent_sidechat_isolated_images_and_replies():
    apps = ["codex", "antigravity"]
    machine = dict(name="测试工作站", apps=apps, agents=registry.manifests_for(apps), voice=False)
    parent = dict(app="antigravity", id="ag", status="idle", title="主对话", cwd="D:/work", folder="work")
    child = dict(app="codex", id="child", status="idle", title="侧聊", cwd="D:/work", folder="work")
    uploads, creates, sends, errors = [], [], [], []
    state = dict(available=True, running=False, status="idle", settings={"model":"not-in-catalog"},
                 catalog={"models":[{"id":"another-model","efforts":["high"]}]}, questions=[])
    draft = "b"*32

    def handler(r):
        u = urlsplit(r.request.url)
        q = parse_qs(u.query)
        if u.path == "/":
            return r.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if serve_static(r,u.path):
            return
        if u.path == "/api/chats":
            return r.fulfill(json={"items":[parent],"total":1})
        if u.path == "/api/chat":
            return r.fulfill(json={**(parent if q["app"][0]=="antigravity" else child),"messages":[]})
        if u.path == "/api/chat/projects":
            return r.fulfill(json={"apps":[dict(app="antigravity",projects=[dict(
                key="work",folder="D:/work",name="work",count=1,items=[parent])])]})
        if u.path.endswith("/state"):
            return r.fulfill(json=state)
        if u.path == "/api/chat/new/draft":
            return r.fulfill(json={"request_id":draft})
        if u.path.endswith("/upload"):
            uploads.append(q)
            return r.fulfill(json={"id": "img"+str(len(uploads))})
        if u.path == "/api/console/sidechat/create":
            creates.append(r.request.post_data_json)
            return r.fulfill(json={"ok":True,**child})
        if u.path.endswith("/send"):
            sends.append((u.path,r.request.post_data_json))
            if len(sends)==1:
                return r.fulfill(status=409,json={"error":"轮次变化","not_submitted":True})
            return r.fulfill(json={"accepted":True})
        return r.fulfill(json={"items":[], "ok":True})

    with sync_playwright() as pw:
        br=pw.chromium.launch(channel="msedge",headless=True)
        try:
            p=br.new_page(viewport={"width":1440,"height":900},reduced_motion="reduce")
            p.set_default_timeout(5500)
            p.on("pageerror", lambda e: errors.append(str(e)))
            p.route("**/*",handler)
            p.goto(ORIGIN+"/?console=1")
            p.locator('#convList .conv[data-key="antigravity:ag"]').first.click()
            p.locator("#cvText").fill("主对话草稿")
            p.evaluate("consoleAuxUI.openSideChat({parentConv:cur})")
            p.locator(".cside-agent-chip").filter(has_text="Codex").click()
            side=p.locator(".cside textarea")
            action=p.locator(".cside-send")
            def photo(method):
                side.evaluate("""(n,kind)=>{
                  const d=new DataTransfer();
                  d.items.add(new File(['test'],'demo.png',{type:'image/png'}));
                  n.dispatchEvent(kind==='paste'?new ClipboardEvent('paste',{clipboardData:d,bubbles:true,cancelable:true})
                    :new DragEvent('drop',{dataTransfer:d,bubbles:true,cancelable:true}));
                }""",method)
                expect(p.locator(".cside-photo")).to_have_count(1)
            photo("paste")
            p.locator(".cside-agent-chip").filter(has_text="Antigravity").click()
            expect(p.locator(".cside-agent-chip[aria-pressed=true]")).to_have_text("Codex")
            with p.expect_response("**/api/console/sidechat/create"):
                action.click()
            assert creates[0]["parent"]["id"]=="ag" and creates[0]["app"]=="codex"
            assert creates[0]["mode"]=="cross_agent" and creates[0]["attachments"]==["img1"]
            assert creates[0]["draft_id"]==draft and uploads[0]["draft"]==[draft]
            expect(p.locator(".cside-photo")).to_have_count(0)
            expect(action).to_have_text("发送")
            side.fill("继续追问")
            photo("drop")
            with p.expect_response("**/api/agents/codex/send"):
                side.press("Enter")
            expect(side).to_have_value("继续追问")
            expect(p.locator(".cside-photo")).to_have_count(1)
            with p.expect_response("**/api/agents/codex/send"):
                action.click()
            assert uploads[1]["id"]==["child"] and len(uploads)==2
            assert sends[-1][1]["attachments"]==["img2"] and sends[-1][1]["id"]=="child"
            assert "settings" not in sends[-1][1]
            expect(p.locator(".cside-photo")).to_have_count(0)
            side.fill("仅发送文字")
            with p.expect_response("**/api/agents/codex/send"):
                side.press("Enter")
            assert sends[-1][1]["text"]=="仅发送文字" and "attachments" not in sends[-1][1]
            expect(side).to_have_value("")
            state.update(available=False, status="unknown")
            p.locator(".cside-head-btns button").last.click()
            side.fill("恢复连接后插话")
            expect(action).to_have_text("刷新状态")
            # Recover only once the retry click starts. Otherwise the background
            # poll can replace the button with a valid steer action before the
            # simulated pointer even reaches it.
            p.expose_function("recoverTestState", lambda: state.update(
                available=True, status="running", running=True, active_turn_id="turn-2"))
            action.evaluate("""el=>el.addEventListener('click',()=>window.recoverTestState(),
                {capture:true, once:true})""")
            action.click()
            expect(action).to_have_text("插话")
            assert len(sends)==3
            with p.expect_response("**/api/agents/codex/send"):
                side.press("Enter")
            assert sends[-1][1]["intent"]=="steer" and sends[-1][1]["expected_turn"]=="turn-2"
            expect(side).to_have_value("")
            side.fill("下一轮再处理")
            with p.expect_response("**/api/agents/codex/send"):
                side.press("Control+Enter")
            assert sends[-1][1]["intent"]=="queue" and sends[-1][1]["expected_turn"]=="turn-2"
            expect(p.locator("#cvText")).to_have_value("主对话草稿")
            assert p.evaluate("cur.id")=="ag" and not errors
            p.locator(".console-view-switch button").last.click()
            p.locator(".tree-proj").first.click()
            p.locator(".tree-item").first.wait_for()
            xs=[p.locator(".tree-"+kind+" .tree-name").first.bounding_box()["x"] for kind in ("app","proj","item")]
            assert xs[0]<xs[1]<xs[2],xs
        finally:
            br.close()
