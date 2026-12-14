"""Console keyboard delivery with an intercepted HTTP transport."""
import json
import os
from pathlib import Path
from tempfile import gettempdir
from urllib.parse import urlsplit, parse_qs

from playwright.sync_api import expect, sync_playwright
from motion_check import ORIGIN, fake_chat, handle


def main():
    posts, cancellations, resolves, errors = [], [], [], []
    state = dict(available=True, running=True, status="running", active_turn_id="t",
                 modes_now={"turn": "t", "enter": "steer"}, settings={}, images=[],
                 actions=[], questions=[], queued=[], catalog={"models": []})
    reply = {}
    images = [{"id": "image-1", "name": "test.png", "thumbnail":"data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="}]

    def route(r):
        u = urlsplit(r.request.url)
        path = u.path
        if not r.request.url.startswith(ORIGIN + "/"):
            return r.abort()
        body = r.request.post_data_json if r.request.method == "POST" else {}
        def respond(payload):
            r.fulfill(json=payload)
        if path.endswith("/state"):
            return respond(state)
        if path.endswith("/send") and path.startswith("/api/agents/"):
            posts.append((path, body))
            return respond(reply)
        if path.endswith("/queue") and r.request.method == "POST":
            cancellations.append(body)
            return respond({"ok": True, "state": "cancelled"})
        if path == "/api/chat/resolve":
            resolves.extend(body["request_ids"])
            return respond({"items": []})
        if path == "/api/codex/attachments":
            return respond({"items": images})
        if path == "/api/chat":
            q = parse_qs(u.query)
            chat = fake_chat(q["app"][0], q["id"][0])
            chat.update(messages=[], status="running", has_more=False)
            return respond(chat)
        if path == "/api/deepseek/models":
            return respond({"groups": []})
        if path == "/favicon.ico":
            return r.fulfill(status=204)
        return handle(r, r.request)

    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome", headless=True)
        page = browser.new_page(viewport={"width": 1200, "height": 850})
        page.route("**/*", route)
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("console", lambda m: errors.append((m.text,m.location)) if m.type == "error" else None)
        page.add_init_script("window.EventSource=class extends EventTarget {close(){}}")
        page.goto(ORIGIN + "/?console=1")
        field = page.locator("#cvText")
        def open_chat(app):
            page.evaluate("""app=>{setMode('chat');openConv({app,id:'mock-'+app,title:'发送测试',status:'running'})}""", app)
            expect(field).to_be_visible()

        def send(app, text, key="Enter", intent="auto"):
            before = len(posts)
            if text is not None:
                field.fill(text)
            with page.expect_request(lambda req: req.url.endswith("/agents/"+app+"/send")):
                field.press(key)
            page.wait_for_function("!sending")
            assert len(posts) == before + 1
            path, body = posts[-1]
            assert body["intent"] == intent and body["request_id"] and body["draft_id"], body
            expect(page.locator("#toast.show")).to_have_count(0)
            return body

        def success(mode, reason="", text=""):
            reply.clear()
            reply.update(ok=True, delivered_as=mode, reason_code=reason, text=text)

        gravity = "Antigravity 运行中不能插话，它下一步会读到这条"
        for app in ("codex", "claude", "deepseek", "antigravity"):
            open_chat(app)
            success("steer", text="插话") if app != "antigravity" else success("next_invocation", "no_steer_support", gravity)
            send(app, "回车检查")
        print("PASS 1 four running agents send once")
        notes = page.locator("#cvMsgs .delivery-note")
        expect(notes.last).to_have_text(gravity)
        print("PASS 2 Antigravity delivery note")
        success("queued", "after_turn", "已排到本轮结束后")
        body = send(app, "排队检查", "Control+Enter", "after_turn")
        expect(notes.last).to_have_text("已排到本轮结束后 · 取回")
        notes.last.get_by_text("取回").click()
        expect(page.locator(".outbox-state").last).to_have_text("已取消")
        assert cancellations[-1] == {"id": body["id"], "action":"cancel", "request_id":body["request_id"]}
        print("PASS 3 queue and cancel")
        success("send","turn_ended","这一轮已结束，已作为新消息发送")
        send(app,"轮次检查")
        expect(notes.last).to_have_text(reply["text"])
        success("send")
        send(app,"普通发送")
        expect(page.locator(".outbox").filter(has_text="普通发送").locator(".delivery-note")).to_have_count(0)
        print("PASS 4 turn ended and ordinary send")
        reply.clear()
        reply.update(ok=False,state="rejected",last_error_text="未能提交，请重试")
        attempts=[]
        for i in range(3):
            attempts.append(send(app,"失败检查" if i==0 else None))
            expect(field).to_have_value("失败检查")
            expect(page.locator(".outbox.problem").filter(has_text="失败检查")).to_have_count(1)
        assert len({v["draft_id"] for v in attempts})==1 and len({v["request_id"] for v in attempts})==3
        failed=page.locator(".outbox").filter(has_text="失败检查")
        failed.get_by_text("没发出去（第 3 次） ›").click()
        dest=Path(os.environ.get("CONSOLE_CHECK_OUTPUT", gettempdir()))
        for theme in ("light","dark"):
            page.emulate_media(color_scheme=theme)
            page.evaluate("t=>document.documentElement.dataset.theme=t",theme)
            failed.screenshot(path=dest / ("failed-"+theme+".png"))
        failed.get_by_text("移除").click()
        expect(failed).to_have_count(0)
        print("PASS 5 three attempts share one removable bubble")
        open_chat("claude")
        page.evaluate("meta=>codexUI.addImported(cur,meta,{name:'test.png'})",images[0])
        success("steer",text="插话")
        assert send("claude","图片检查")["attachments"] == ["image-1"]
        print("PASS 6 Claude steer with image")
        del state["modes_now"]
        open_chat("antigravity")
        send("antigravity","旧版检查",intent="next_invocation")
        open_chat("codex")
        rid=send("codex","旧版排队","Control+Enter","queue")["request_id"]
        print("PASS 7 legacy intents")
        page.evaluate("async()=>{for(let i=0;i<20;i++)await workspaceUI.resolveLocations()}")
        assert resolves.count(rid)==15, resolves.count(rid)
        page.evaluate("async()=>{document.dispatchEvent(new Event('visibilitychange'));await workspaceUI.resolveLocations()}")
        assert resolves.count(rid)==16
        print("PASS 8 bounded polling resumes on visibility")
        state["modes_now"]={"enter":"steer","turn":"t"}
        page.evaluate("""()=>{const panel=document.createElement('div');panel.id='side-test';document.body.append(panel);
          consoleSideChatUI.mount(panel,{sideConv:{app:'claude',id:'side',title:'侧边检查'}});}""")
        side=page.locator("#side-test textarea")
        side.fill("侧边检查",force=True)
        with page.expect_response(lambda res:res.url.endswith("/agents/claude/send")):
            side.press("Enter")
        assert posts[-1][1]["intent"]=="auto" and posts[-1][1]["id"]=="side"
        print("PASS 9 side chat enter")
        assert not errors, errors
        print("PASS 10 light and dark screenshots, zero console errors")
        browser.close()


if __name__ == "__main__":
    main()
