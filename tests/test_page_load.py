"""Offline browser checks for startup assets, deferred math and conversation list polling."""
from time import monotonic
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import sync_playwright

import remote
from motion_check import ORIGIN, handle
from test_web_antigravity import render_page, serve_static

STYLES = ["console.css", "console-preview.css", "console-sidechat.css", "console-glass.css", "console-composer.css", "console-file-menu.css", "console-wall.css", "console-mono.css", "console-mono-shell.css", "console-mono-thread.css", "console-mono-composer.css", "console-mono-menus.css", "console-settings.css", "usage-meter.css"]
SCRIPTS = ["console-settings.js", "console-preview.js", "console-sidechat.js", "console-glass.js", "console-file-menu.js", "console-wall.js", "console-mono-shell.js", "console-mono-menus.js", "console-ui.js", "console-input.js", "usage-meter.js"]


def test_p1_console_assets_are_conditional():
    source = remote.PAGE_FILE.read_text(encoding="utf-8")
    assert "katex.min" not in source
    for name in STYLES + SCRIPTS:
        assert source.count("/" + name) == 1
        line = next(line for line in source.splitlines() if "/" + name in line)
        assert "document.write(" in line and "dataset.console==='1'" in line


def test_p2_console_assets_are_versioned():
    source = remote.stamp_page(remote.PAGE_FILE.read_bytes()).decode()
    for name in STYLES + SCRIPTS:
        assert f'/{name}?v={remote.VERSION}"' in source


@pytest.fixture(scope="module")
def browser():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome")
        yield browser
        browser.close()


class Scene:
    def __init__(self, page):
        self.page = page
        self.requests = []
        self.errors = []
        self.voice = True
        self.revision = 5
        self.fail_script = False
        page.on("pageerror", lambda error: self.errors.append(str(error)))
        page.route("**/*", self.route)

    def route(self, route, request):
        url = urlsplit(request.url)
        self.requests.append((url, monotonic()))
        if url.netloc != urlsplit(ORIGIN).netloc:
            return route.abort()
        if url.path == "/":
            machine = {"name": "测试电脑", "apps": ["codex"], "voice": self.voice, "version": remote.VERSION}
            return route.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if url.path == "/api/status":
            return route.fulfill(json={} if self.revision is None else {"list_revision": self.revision})
        if url.path == "/api/agents/codex/send":
            payload = request.post_data_json
            return route.fulfill(json={"ok": True, "request_id": payload["request_id"], "draft_id": payload["draft_id"],
                                       "delivered_as": "send", "reason_code": "", "text": ""})
        if url.path == "/api/codex/send":
            return route.fulfill(json={"accepted": True})
        if self.fail_script and url.path == "/katex/katex.min.js":
            return route.fulfill(status=503, body="")
        if not url.path.startswith("/api/") and serve_static(route, url.path):
            return
        return handle(route, request)

    def times(self, path):
        return [when for url, when in self.requests if url.path == path]

    def open(self, console=False):
        if console:
            self.page.set_viewport_size({"width": 1280, "height": 800})
        self.page.goto(ORIGIN + ("/?console=1" if console else "/"))
        self.page.locator("#convList .conv").first.wait_for()

    def render(self, markdown):
        return self.page.evaluate("""text => {
          const div = document.body.appendChild(document.createElement('div'));
          div.innerHTML = window.renderMarkdown(text);
          return [...div.querySelectorAll('.tp-math-inline,.tp-math-block')].map(node =>
            [node.dataset.tpTex, node.querySelector('code')?.textContent, !!node.querySelector('.katex')]);
        }""", markdown)

    def enter_chat(self):
        self.page.locator('#convList [data-key="codex:c6"]').click()
        self.page.locator("#cvText").wait_for()


@pytest.fixture
def scene(browser):
    context = browser.new_context(viewport={"width": 390, "height": 844}, reduced_motion="reduce")
    scene = Scene(context.new_page())
    try:
        yield scene
        assert scene.errors == []
    finally:
        context.close()


def test_p3_phone_startup(scene):
    scene.open()
    assert scene.page.evaluate("""window.consoleUI === undefined && window.katex === undefined &&
      ![...document.scripts].some(s => s.src.includes('/console-')) &&
      !document.querySelector('link[rel=stylesheet][href*="/console"]')""")
    assert not any(url.path.startswith(("/console", "/katex/")) for url, _ in scene.requests)


def test_p4_console_startup(scene):
    scene.open(console=True)
    page = scene.page
    assert page.evaluate("window.consoleUI.isDesktop()")
    scripts = page.evaluate("[...document.scripts].filter(s=>s.src).map(s=>new URL(s.src).pathname.slice(1))")
    expected = [SCRIPTS[0], "generic-ui.js", *SCRIPTS[1:]]
    assert [name for name in scripts if name in expected] == expected
    for name in STYLES:
        assert page.locator(f'link[rel="stylesheet"][href^="/{name}?"]').count() == 1
    parts = page.evaluate("window.pageParts.snapshot()")
    assert any(part["key"] == "consoleUI" for part in parts), parts
    assert all(part["status"] == "ready" for part in parts), parts


def test_p5_lazy_math(scene):
    scene.open()
    tex = r"\int_0^1 x\,dx"
    assert scene.render("质能方程 $E=mc^2$\n\n$$" + tex + "$$") == [
        ["E=mc^2", "E=mc^2", False], [tex, tex, False]]
    scene.page.wait_for_function("document.querySelectorAll('.katex').length === 2")
    assert scene.page.locator("[data-tp-tex]").count() == 0
    assert scene.render("$a^2$") == [[None, None, True]]
    for name in ("katex.min.css", "katex.min.js"):
        assert [url.query for url, _ in scene.requests if url.path == "/katex/" + name] == ["v=" + remote.VERSION]


def test_p6_plain_text(scene):
    scene.open()
    assert scene.render(r"路径 $HOME/bin:$PATH 和 \[1\]") == []
    assert not any(url.path.startswith("/katex/") for url, _ in scene.requests)


def test_p7_failed_math_uses_code(scene):
    scene.open()
    scene.fail_script = True
    scene.render("$a^2$")
    scene.page.wait_for_function("!document.querySelector('script[src*=katex]')")
    assert scene.page.locator("[data-tp-tex] code").inner_text() == "a^2"
    assert scene.render("$b^2$") == [["b^2", "b^2", False]]
    scene.page.wait_for_timeout(100)
    assert len(scene.times("/katex/katex.min.js")) == 1
    scene.fail_script = False
    scene.page.wait_for_timeout(10000)
    scene.render("$c^2$")
    scene.page.wait_for_function("document.querySelectorAll('.katex').length === 3")
    assert len(scene.times("/katex/katex.min.js")) == 2
    assert len(scene.times("/katex/katex.min.css")) == 1


def test_p8_warning_colors(scene):
    scene.open()
    scene.render("> [!WARNING]\n> 小心")
    warning = scene.page.locator(".tp-callout")
    assert warning.locator(".tp-callout-title").inner_text() == "注意"
    for theme, alpha in [("light", "0.07"), ("dark", "0.12")]:
        scene.page.evaluate("theme => document.documentElement.dataset.theme = theme", theme)
        assert warning.evaluate("n => [getComputedStyle(n).borderLeftColor,getComputedStyle(n).backgroundColor]") == [
            "rgb(245, 158, 11)", f"rgba(245, 158, 11, {alpha})"]


def test_p9_revision_refresh(scene):
    scene.open()
    scene.page.wait_for_timeout(6000)
    before = len(scene.times("/api/chats"))
    scene.revision = 6
    with scene.page.expect_request(lambda req: urlsplit(req.url).path == "/api/chats", timeout=3000):
        pass
    scene.page.wait_for_timeout(5000)
    # The five-second observation window crosses the regular ten-second refresh.
    assert len(scene.times("/api/chats")) == before + 2
    assert all(parse_qs(url.query).get("list") == ["1"] for url, _ in scene.requests if url.path == "/api/status")


def test_p10_older_status(scene):
    scene.revision = None
    scene.open()
    before = len(scene.times("/api/chats"))
    scene.page.wait_for_timeout(5000)
    assert len(scene.times("/api/chats")) == before
    assert len(scene.times("/api/status")) >= 2


def test_p11_phone_in_chat(scene):
    scene.open()
    scene.enter_chat()
    with scene.page.expect_request(lambda req: urlsplit(req.url).path == "/api/status") as poll:
        pass
    assert "list" not in parse_qs(urlsplit(poll.value.url).query)


@pytest.mark.parametrize("console", [True, False], ids=["p12_console", "p13_phone"])
def test_accepted_send(scene, console):
    scene.open(console)
    scene.enter_chat()
    scene.page.locator("#cvText").fill("测试消息")
    send_path = "/api/agents/codex/send" if console else "/api/codex/send"
    with scene.page.expect_response(lambda res: urlsplit(res.url).path == send_path):
        scene.page.locator("#cvBtn").click()
    scene.page.wait_for_timeout(1000 if console else 2000)
    sent_at = scene.times(send_path)[-1]
    # The inbox reads only waiting metadata on a separate timer. Count the
    # conversation refresh caused by sending, including a check for duplicate inbox reads.
    reads = [(when, parse_qs(url.query).get("flat") == ["1"])
             for url, when in scene.requests if url.path == "/api/chats" and when >= sent_at]
    assert sum(inbox for _, inbox in reads) <= int(console)
    delays = [when - sent_at for when, inbox in reads if not inbox]
    if console:
        assert len(delays) == 1 and delays[0] <= 1
    else:
        assert delays == []


@pytest.mark.parametrize("voice", [False, True])
def test_console_settings_are_desktop_only(scene, voice):
    scene.voice = voice
    scene.open(console=True)
    page = scene.page
    page.keyboard.press("Control+,")
    page.locator("#desk-tab-appearance").wait_for()
    assert page.locator("#desk-tab-voice").is_visible() is voice
    assert page.locator("#settingsSheet [data-channel],#desk-tab-notifications").count() == 0
    text = page.locator("#settingsBody").text_content()
    assert not any(term in text for term in ("手机通知", "ntfy", "Bark", "试推", "定时任务"))
    page.locator("#desk-tab-chat").click()
    assert page.locator("#desk-page-chat > h2:first-child").inner_text() == "对话"
    assert page.locator("#desk-page-chat #archivedOpen").is_visible()
    assert page.locator("#desk-page-chat [name=consoleSummary]").is_visible()
    page.keyboard.press("ArrowDown")
    assert page.locator("#desk-tab-voice" if voice else "#desk-tab-diagnostics").get_attribute("aria-selected") == "true"
    page.keyboard.press("Escape")
    page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
    page.keyboard.press("Control+,")
    page.locator("#desk-tab-appearance").click()
    assert not any(url.path.startswith("/api/notify") for url, _ in scene.requests)


def test_phone_retains_notification_settings(scene):
    scene.open()
    assert scene.page.locator("#settingsBody [data-channel]").count()
    assert scene.times("/api/notify")


@pytest.mark.parametrize("scale", [1, 1.25, 1.5])
def test_desktop_composer_icon_alignment(browser, scale):
    context = browser.new_context(device_scale_factor=scale, reduced_motion="reduce")
    try:
        page = context.new_page()
        scene = Scene(page)
        scene.open(console=True)
        measure = """selectors => selectors.map(selector => {
          const button = document.querySelector(selector);
          const box = button.getBoundingClientRect();
          const icon = button.querySelector('svg').getBoundingClientRect();
          const x = box.x + box.width / 2, y = box.y + box.height / 2;
          return [y, icon.x + icon.width / 2 - x, icon.y + icon.height / 2 - y, icon.width];
        })"""
        def centered(buttons):
            centers = page.evaluate(measure, buttons)
            for y, dx, dy, width in centers:
                assert width > 0 and max(abs(dx), abs(dy), abs(y - centers[0][0])) <= .5, centers
            return centers[0][0]

        page.locator("#newAdd").wait_for()
        baseline = centered(["#newAdd", "#newBtn"])
        for selector in ("#newFolderChoice", "#newModelChoice"):
            for svg in page.locator(selector + " svg").all():
                rect = svg.bounding_box()
                assert abs(rect["y"] + rect["height"] / 2 - baseline) <= .5
        scene.enter_chat()
        page.locator("#cvText").fill("检查图标")
        page.locator("#cvBtn").wait_for()
        centered(["#addImageBtn", "#cvBtn"])
        assert not scene.errors
    finally:
        context.close()


def test_console_copy_body_icon_and_feedback(scene):
    scene.open(console=True)
    scene.enter_chat()
    page = scene.page
    page.evaluate("""() => Object.defineProperty(navigator, 'clipboard', {
      configurable:true, value:{writeText: async value => { window.testCopied = value }}
    })""")
    button = page.locator("#cvMsgs .bub.assistant .message-copy").last
    button.wait_for()
    assert button.text_content().strip() == "" and button.locator("svg.tp-ico").count() == 1
    assert button.get_attribute("aria-label") == "复制正文"
    before = button.locator("path").get_attribute("d")
    button.focus()
    page.keyboard.press("Enter")
    page.locator('.message-copy[aria-label="已复制"]').wait_for()
    assert "个回答" in page.evaluate("window.testCopied")
    assert button.locator("path").get_attribute("d") != before
    page.locator('.message-copy[aria-label="已复制"]').wait_for(state="detached")
    assert button.get_attribute("title") == "复制正文"
    assert button.locator("path").get_attribute("d") == before


def test_desktop_copy_fetches_full_reply(scene):
    from motion_check import fake_chat

    page = scene.page
    chat = fake_chat("codex", "c6")
    chat["messages"][-1].update(text="截短内容", truncated=True, length=9000)
    full = "这是完整的回复。" * 1125
    page.route("**/api/chat?**", lambda r: r.fulfill(json=chat))
    page.route("**/api/chat/message?**", lambda r: r.fulfill(json={"text": full}))
    scene.open(console=True)
    scene.enter_chat()
    page.evaluate("""() => Object.defineProperty(navigator, 'clipboard', {
      configurable:true, value:{write: async ([item]) => {
        window.testCopied = await (await item.getType('text/plain')).text()
      }}
    })""")
    row = page.locator("#cvMsgs .message-actions:has(.expand-full-text)").last
    row.locator(".message-copy").click()
    page.wait_for_function("window.testCopied !== undefined")
    assert page.evaluate("window.testCopied") == full
    assert row.locator(".expand-full-text").is_visible()


def test_phone_preserves_copy_label(scene):
    scene.open()
    scene.enter_chat()
    assert scene.page.locator("#cvMsgs .message-copy").last.inner_text() == "复制正文"


def test_copy_id_targets_clicked_conversation_or_branch(scene):
    page = scene.page
    branch = dict(app="codex", id="branch-003", kind="side_chat", title="同名会话", status="running")
    item = dict(app="codex", id="parent-001", title="同名会话", branches=[branch])
    project = dict(key="work", folder="D:/work", name="work", count=1, items=[item])
    page.route("**/api/chat/projects", lambda r: r.fulfill(json={
        "apps":[dict(app="codex", name="Codex", projects=[project])]}))
    scene.open(console=True)
    scene.enter_chat()
    page.evaluate("""() => {
      window.idCopies=[];
      Object.defineProperty(navigator,'clipboard',{configurable:true, value:{
        writeText:async text=>window.idCopies.push(text)}});
    }""")
    copy = page.locator('#consoleRowMenu').get_by_role("button",name="复制对话 ID",exact=True)
    page.locator('#convList [data-key="codex:c2"]').first.click(button="right")
    copy.click()
    assert page.evaluate("idCopies")==["c2"]
    page.locator("#consoleViewMoreBtn").click()
    page.locator("#monoViewMenu button:has-text('按文件夹看')").click()
    page.locator('.tree-proj').first.click()
    page.locator('.tree-item[data-id="codex:parent-001"]').click(button="right")
    copy.click()
    page.locator('.tree-branch[data-id="codex:branch-003"]').press("Shift+F10")
    copy.click()
    assert page.evaluate("idCopies")==["c2","parent-001","branch-003"]
    assert page.evaluate("cur.id")=="c6"
