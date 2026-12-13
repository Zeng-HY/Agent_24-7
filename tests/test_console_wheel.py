"""Use actual Edge wheel input, including over nested Markdown scroll boxes."""
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import sync_playwright

from agents import registry
from test_web_antigravity import ORIGIN, render_page, serve_static


def test_chat_wheel_over_markdown_and_while_updating():
    apps = ["codex"]
    machine = dict(name="Test", apps=apps, agents=registry.manifests_for(apps), voice=False)
    chats = [dict(app="codex",id=str(i),title="测试"+str(i),status="idle",
                  folder="work",cwd="D:/work",updated=1796890000000-i) for i in range(2)]
    table = "|功能|状态|\n|---|---|\n"
    filler = "普通正文，用来撑开对话的滚动区域。" * 6
    blocks = [filler]*10 + [
        "普通正文", table+"|表格|已完成|", "~~~python\nprint(2)\n~~~",
        "~~~text\n短文本块\n~~~", "~~~python\n"+"print(2)\n"*70+"~~~",
        table+"|表格|较长|\n"*65,
    ] + [filler]*10
    rows = [dict(id=str(i),role="assistant",text=t,length=len(t)) for i,t in enumerate(blocks)]
    pages = {c["id"]:[dict(row) for row in rows] for c in chats}
    errors = []

    def route(r):
        u = urlsplit(r.request.url)
        if u.path=="/":
            return r.fulfill(content_type="text/html; charset=utf-8",body=render_page(machine))
        if serve_static(r,u.path):
            return
        if u.path=="/api/chats":
            return r.fulfill(json=dict(items=chats,total=len(chats)))
        if u.path=="/api/chat":
            c = chats[int(parse_qs(u.query)["id"][0])]
            return r.fulfill(json={**c,"messages":pages[c["id"]],"has_more":False})
        if u.path.endswith("/state"):
            return r.fulfill(json=dict(available=True,running=False,status="idle",settings=dict(model="test")))
        return r.fulfill(json=dict(ok=True,items=[]))

    with sync_playwright() as pw:
        br = pw.chromium.launch(channel="msedge",headless=True)
        try:
            p = br.new_page(viewport=dict(width=1540,height=900),device_scale_factor=1.25,reduced_motion="reduce")
            p.on("pageerror",lambda e:errors.append(str(e)))
            p.set_default_timeout(5000)
            p.route("**/*",route)
            p.goto(ORIGIN+"/?console=1&embedded=1")
            p.locator('#convList .conv[data-key="codex:0"]').first.click()
            p.evaluate("item=>consoleWall.add(item)",chats[1])
            p.locator(".cside-msgs .code-wrap pre").first.wait_for()
            p.wait_for_timeout(350)
            for selector,other in [("#cvMsgs",".cside-msgs"),(".cside-msgs","#cvMsgs")]:
                box = p.locator(selector).first
                neighbor = p.locator(other).first
                gap = "e=>Math.round(e.scrollHeight-e.clientHeight-e.scrollTop)"
                top = "e=>Math.round(e.scrollTop)"
                neighbor.evaluate("e=>e.scrollTop=300")
                for i,tag in [(10,None),(11,"td"),(12,"pre"),(13,"pre"),(14,"pre"),(15,".table-scroll")]:
                    target = box.locator(":scope > *").nth(i)
                    if tag:
                        target = target.locator(tag).first
                    target.evaluate("e=>e.scrollIntoView({block:'center'})")
                    p.wait_for_timeout(170)
                    rect = target.bounding_box()
                    p.mouse.move(rect["x"]+rect["width"]/2,rect["y"]+rect["height"]/2)
                    other_top = neighbor.evaluate(top)
                    if i==15:
                        target.evaluate("e=>e.scrollTop=0")
                        before = box.evaluate(top)
                        p.mouse.wheel(0,115)
                        p.wait_for_timeout(260)
                        assert target.evaluate(top)>60
                        assert abs(box.evaluate(top)-before)<=2
                        target.evaluate("e=>e.scrollTop=e.scrollHeight")
                        p.wait_for_timeout(250)
                    before = box.evaluate(top)
                    p.mouse.wheel(0,115)
                    p.wait_for_timeout(260)
                    assert box.evaluate(top)-before>60,(selector,i,before,box.evaluate(top))
                    assert abs(neighbor.evaluate(top)-other_top)<=2
                # A small upward motion on a touchpad or fine wheel must not
                # be undone by a new partial reply or a background refresh.
                box.evaluate("e=>e.scrollTop=e.scrollHeight")
                p.wait_for_timeout(260)
                rect = box.bounding_box()
                p.mouse.move(rect["x"]+rect["width"]/2,rect["y"]+rect["height"]-95)
                p.mouse.wheel(0,-35)
                p.wait_for_timeout(220)
                assert box.evaluate(gap)>=25
                if selector=="#cvMsgs":
                    p.evaluate("renderMsgs(currentMessages)")
                else:
                    pages["1"][-1]["text"]+=" 新内容"
                    p.locator(".cw-refresh").click()
                p.wait_for_timeout(300)
                assert box.evaluate(gap)>=25
                box.evaluate("e=>e.scrollTop=e.scrollHeight")
                p.wait_for_timeout(200)
                tail = dict(id="tail",role="assistant",text="新答复",length=3)
                if selector=="#cvMsgs":
                    pages["0"].append(tail)
                    p.evaluate("row=>renderMsgs([...currentMessages,row])",tail)
                else:
                    pages["1"].append(tail)
                    p.locator(".cw-refresh").click()
                p.wait_for_timeout(350)
                assert abs(box.evaluate(gap))<=2
            assert not errors,errors
        finally:
            br.close()
