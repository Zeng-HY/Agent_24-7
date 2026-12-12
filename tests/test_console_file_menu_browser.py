from pathlib import Path

from playwright.sync_api import expect, sync_playwright


def test_context_menu_actions_and_invalidation():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome")
        page = browser.new_page()
        page.set_content('<html data-console="1"><body><a href="#" id="file"><code>文件标题</code></a></body></html>')
        page.evaluate("""() => {
            window.cur={app:'antigravity',id:'one',cwd:'D:/project'};
            window.calls=[];window.copies=[];
            Object.defineProperty(navigator,'clipboard',{value:{writeText:value=>copies.push(value)}});
            window.toast=()=>{};
            window.api=async (url,body)=>{
                calls.push([url,body]);
                if(window.delay) await new Promise(r=>window.resume=r);
                return {name:'真实.md',parent:'D:/project',path:'D:/project/真实.md',can_open:true};
            };
        }""")
        page.add_script_tag(path=str(Path(__file__).resolve().parents[1] / "static/console-file-menu.js"))
        page.evaluate("""() => consoleFileMenu.bind(file,{origin:'sidechat',owner:{...cur,id:'side'},href:'真实.md'})""")
        link = page.locator("code")
        link.click(button="right")
        expect(page.get_by_text("用默认应用打开")).to_be_focused()
        assert page.evaluate("calls.map(c=>c[0])") == ["/api/console/resolve-local"]
        assert page.evaluate("calls[0][1].id") == "side"
        page.get_by_text("复制路径", exact=True).click()
        assert page.evaluate("copies") == ["D:/project/真实.md"]
        page.keyboard.press("Escape")
        expect(page.locator("#file")).to_be_focused()
        page.keyboard.press("Shift+F10")
        page.get_by_text("在文件资源管理器中显示").click()
        assert page.evaluate("calls.filter(c=>c[0].endsWith('/open-local')).map(c=>c[1].mode)") == ["reveal"]
        link.evaluate("""el=>{const r=document.createRange();r.selectNodeContents(el);
            const s=getSelection();s.removeAllRanges();s.addRange(r);}""")
        link.click(button="right")
        expect(page.get_by_role("menuitem",name="复制选中文字")).to_be_focused()
        page.get_by_role("menuitem",name="复制选中文字").click()
        assert page.evaluate("copies.at(-1)") == "文件标题"
        page.keyboard.press("Escape")
        page.evaluate("window.delay=true")
        link.click(button="right")
        page.wait_for_function("!!window.resume")
        page.evaluate("cur.id='two';resume()")
        expect(page.get_by_role("menu")).to_have_count(0)
        page.evaluate("document.documentElement.dataset.console='0'")
        link.click(button="right")
        expect(page.get_by_role("menu")).to_have_count(0)
        browser.close()

def test_rendered_console_card_document_and_directory_entries():
    from urllib.parse import urlsplit
    import test_web_antigravity as web

    machine = web.WebAntigravityTests().machine()
    seen = []

    def router(route):
        path = urlsplit(route.request.url).path
        if path == "/":
            route.fulfill(content_type="text/html; charset=utf-8", body=web.render_page(machine))
        elif web.serve_static(route, path):
            return
        elif path.endswith("/preview-local"):
            route.fulfill(json={"kind": "folder", "name": "docs", "path": "D:/work/docs",
                                "entries": [{"path": "D:/work/docs/file%23.txt", "name": "file%23.txt"}]})
        elif path.endswith("/resolve-local"):
            seen.append(route.request.post_data_json)
            route.fulfill(json={"path": "D:/work/docs/file%23.txt", "name": "file%23.txt", "can_preview": True})
        else:
            route.fulfill(json={"ok": True, "items": []})

    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome")
        page = browser.new_page(viewport={"width": 1480, "height": 926})
        page.route("**/*", router)
        page.goto(web.ORIGIN + "/?console=1")
        page.wait_for_function("window.readingUI && window.consoleAuxUI && window.consoleFileMenu")
        page.evaluate("""() => {
            cur={app:'antigravity',id:'example',cwd:'D:/work'};
            const box=document.querySelector('#cvMsgs');
            // Make the rendered conversation visible without connecting to an assistant.
            document.body.append(box);
            box.style.cssText='position:fixed;inset:8px auto auto 8px;width:360px;height:200px;z-index:99999;background:white';
            const msg=document.createElement('div'); msg.dataset.messageId='msg';box.append(msg);
            msg.innerHTML='<a data-file-href="docs/file%2523.txt" href="#"><code>报告</code></a>';
            readingUI.decorateFilesOnly(msg,{files:[{id:'record',path:'D:/work/docs/file%23.txt',name:'file%23.txt',via:['link']}]});
        }""")
        page.locator("#cvMsgs code").click(button="right")
        expect(page.get_by_role("menuitem", name="复制路径", exact=True)).to_be_visible()
        assert seen[-1]["href"] == "docs/file%2523.txt"
        page.keyboard.press("Escape")
        page.locator("#cvMsgs .answer-file-name").click(button="right")
        expect(page.get_by_role("menuitem", name="复制路径", exact=True)).to_be_visible()
        assert seen[-1]["file_id"] == "record"
        page.keyboard.press("Escape")
        page.evaluate("consoleAuxUI.openPreview({target:{...cur},href:'D:/work/docs',cwd:cur.cwd})")
        page.locator(".cprev-entry-name").click(button="right")
        expect(page.get_by_role("menuitem", name="复制路径", exact=True)).to_be_visible()
        assert seen[-1]["literal"] and seen[-1]["href"] == "D:/work/docs/file%23.txt"
        page.keyboard.press("Escape")
        page.locator(".console-aux-tab-label").click(button="right")
        expect(page.get_by_role("menuitem", name="关闭标签页")).to_be_visible()
        assert seen[-1]["href"] == "D:/work/docs"
        browser.close()
