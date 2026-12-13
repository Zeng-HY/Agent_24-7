"""Isolated pagination checks with matching message ids across three tiles."""
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import expect, sync_playwright

from agents import registry
from test_web_antigravity import ORIGIN, render_page, serve_static


def test_history_paging():
    apps = ["codex"]
    machine = dict(name="示例工作站", apps=apps, agents=registry.manifests_for(apps), voice=False)
    chats = [dict(app="codex", id=str(i), title=title, cwd="D:/work", folder="work",
                  status="idle", updated=1796890000000-i)
             for i, title in enumerate(["项目计划", "组件交互", "回归测试", "设计评审", "工具密集", "连续命令"])]
    total = [531, 531, 531, 134, 354, 530]
    calls, errors = [], []
    failures = {"2"}

    def route(r):
        url = urlsplit(r.request.url)
        path = url.path
        q = parse_qs(url.query)
        if path == "/":
            return r.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if serve_static(r, path):
            return
        if path == "/api/chats":
            return r.fulfill(json={"items": chats, "total":len(chats)})
        if path == "/api/chat":
            tid = q["id"][0]
            idx = int(tid)
            n = int(q["n"][0])
            before = q.get("before", [""])[0]
            calls.append((tid,n,before))
            if before and tid in failures:
                failures.remove(tid)
                return r.fulfill(status=503, json={"error":"暂时不可用"})
            end = int(before) if before else total[idx]
            start = max(0,end-n)
            messages = [dict(id=str(i), role="assistant" if i%2 else "user",
                             text=f"{tid} · 消息 {i}，请检查组件交互和对话记录。") for i in range(start,end)]
            if tid in ("4","5"):
                for m in messages:
                    if tid=="5" or int(m["id"])>=259:
                        m["role"]="tool"
                    elif int(m["id"])>=254:
                        m["role"]="assistant"
            if tid=="3":
                for m in messages:
                    if 31<=int(m["id"])<=38:
                        m["role"]="tool"
            return r.fulfill(json={**chats[idx], "messages":messages, "has_more":start>0,
                                   "next_cursor":str(start) if start else None, "total":total[idx]})
        if path.endswith("/state"):
            return r.fulfill(json=dict(available=True, running=False, status="idle", settings={"model":"test"}))
        return r.fulfill(json={"ok":True,"items":[]})

    with sync_playwright() as pw:
        br = pw.chromium.launch(channel="msedge", headless=True)
        try:
            p = br.new_page(viewport={"width":1510, "height":890}, reduced_motion="reduce")
            p.set_default_timeout(6500)
            p.on("pageerror",lambda e:errors.append(str(e)))
            p.route("**/*",route)
            p.goto(ORIGIN+"/?console=1&embedded=1")
            p.locator('#convList .conv[data-key="codex:0"]').first.click()
            p.evaluate("items=>items.forEach(c=>consoleWall.add(c))",chats[1:3])
            main = p.locator("#cvMsgs")
            two = p.locator('.cw-tile[data-chat="codex:1"]')
            three = p.locator('.cw-tile[data-chat="codex:2"]')
            box = two.locator(".cside-msgs")
            expect(p.locator("#consoleWall .history-tools button:visible")).to_have_count(3)
            expect(box.locator(":scope > *")).to_have_count(100)
            for i in range(3):
                assert (str(i),100,"") in calls
            box.evaluate("el=>el.scrollTop=310")
            anchor = box.get_by_text("1 · 消息 439，",exact=False)
            initial = anchor.bounding_box()["y"]
            two.locator(".cside-history button").click()
            expect(box.locator(":scope > *")).to_have_count(300)
            assert abs(anchor.bounding_box()["y"]-initial)<2
            assert [(n,c) for tid,n,c in calls if tid=="1" and c]==[(100,"431"),(100,"331")]
            assert not [tid for tid,n,c in calls if c and tid!="1"]
            total[1] += 1
            two.get_by_role("button",name="刷新对话").click()
            expect(box.locator(":scope > *")).to_have_count(301)
            assert abs(anchor.bounding_box()["y"]-initial)<2
            assert ("1",30,"") in calls
            assert len(set(box.locator(":scope > *").all_text_contents()))==301
            box.evaluate("el=>{el.scrollTop=12;el.dispatchEvent(new WheelEvent('wheel',{deltaY:-50}))}")
            expect(box.locator(":scope > *")).to_have_count(401)
            expect(three.locator(".cside-msgs > *")).to_have_count(100)
            three.locator(".cside-history button").click()
            expect(three.locator(".cside-history button")).to_have_text("重试加载更早消息")
            three.locator(".cside-history button").click()
            expect(three.locator(".cside-msgs > *")).to_have_count(300)
            p.locator("#convView .history-tools button").first.click()
            expect(main.get_by_text("0 · 消息 231，",exact=False)).to_have_count(1)
            p.evaluate("consoleWall.exit()")
            p.evaluate("c=>consoleAuxUI.openSideChat({sideConv:c})",chats[3])
            side = p.locator("#consoleAuxPane .cside")
            expect(side.locator(".cside-msgs > *")).to_have_count(96)
            side.locator(".cside-tools summary").click()
            side.locator(".cside-history button").click()
            expect(side.locator(".cside-msgs > *")).to_have_count(127)
            expect(side.locator(".cside-tools[open] summary")).to_have_text("已执行 8 步操作")
            expect(side.locator(".cside-history button")).to_be_hidden()
            p.evaluate("consoleAuxUI.closeAll()")
            p.evaluate("items=>items.forEach(c=>consoleWall.add(c))",chats[4:])
            dense=p.locator('.cw-tile[data-chat="codex:4"]')
            expect(dense.locator(".cside-msgs > *")).to_have_count(106)
            expect(p.locator('.cw-tile[data-chat="codex:5"] .cside-tools summary')).to_have_text("已执行 300 步操作")
            assert [c for tid,n,c in calls if tid=="4" and c]==["254"]
            assert [c for tid,n,c in calls if tid=="5" and c]==["430","330"]
            assert not errors,errors
        finally:
            br.close()
