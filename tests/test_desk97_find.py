"""Global conversation finder on an offline desktop with isolated browser storage."""
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect, sync_playwright

from test_page_load import Scene


@pytest.fixture(scope="module")
def edge():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge")
        yield browser
        browser.close()


@pytest.fixture
def scene(edge):
    context = edge.new_context(reduced_motion="reduce")
    try:
        scene = Scene(context.new_page())
        scene.open(console=True)
        yield scene
        assert not scene.errors
    finally:
        context.close()


def test_local_remote_keyboard_and_context(scene):
    page = scene.page
    page.evaluate("""() => {
      const record = {app:'claude', id:'outside-filter', title:'旧项目原题', folder:'远程目录'};
      window.deskMemory = {
        aliases:()=>[{...record, alias:'项目短名'}],
        recent:()=>[{...record, openedAt:Date.now()}]
      };
    }""")
    remote = dict(app="claude", id="outside-filter", title="旧项目原题", folder="远程目录",
                  status="waiting", preview="进展 <img src=x> 已更新")
    second = dict(app="codex", id="other-chat", title="项目二", updated=10)
    page.route("**/api/chats?**", lambda r: r.fulfill(json={"items": [remote, second]}))
    page.keyboard.press("Control+k")
    query = page.get_by_role("combobox", name="搜索对话、分组、助手或最近进展")
    expect(query).to_be_focused()
    rows = page.locator("#deskFindList [role=option]")
    expect(rows.first).to_contain_text("项目短名")
    for term in ("项目短名", "旧项目", "<img", "远程目录", "Claude"):
        query.fill(term)
        row = rows.filter(has_text="项目短名")
        expect(row).to_have_count(1)
        expect(row).to_contain_text("等待你处理")
        expect(row.locator("mark").first).to_be_visible()
        assert not row.locator("img[src=x]").count()
    query.fill("项目")
    expect(rows.filter(has_text="项目二")).to_be_visible()
    original = query.get_attribute("aria-activedescendant")
    query.press("ArrowDown")
    assert query.get_attribute("aria-activedescendant") != original
    query.press("ArrowUp")
    assert query.get_attribute("aria-activedescendant") == original
    query.fill("旧项目")
    expect(rows).to_have_count(1)
    assert not any(u.path.startswith("/api/chat/") and "message" in u.path or u.path == "/api/chat"
                   for u, _ in scene.requests)
    query.press("Enter")
    page.wait_for_function("cur?.app === 'claude' && cur?.id === 'outside-filter'")
    expect(query).to_have_count(0)


def test_escape_restores_collapsed_sidebar_and_focus(scene):
    page = scene.page
    page.evaluate("""() => {
      document.documentElement.dataset.sidebarCollapsed = '1';
      const box = document.querySelector('#newText');
      box.value = '保留草稿';
      box.focus();
    }""")
    state = """() => [document.activeElement.id, localStorage.getItem('lbr_console_sidebar_view'),
        scrollY, document.querySelector('#newText').value]"""
    before = page.evaluate(state)
    page.keyboard.press("Control+k")
    expect(page.locator("dialog.desk-find")).to_be_visible()
    page.keyboard.press("Escape")
    expect(page.locator("dialog.desk-find")).to_have_count(0)
    assert page.evaluate(state) == before
    assert page.locator("html").get_attribute("data-sidebar-collapsed") == "1"
    page.evaluate("document.documentElement.dataset.consoleDesign='classic'")
    page.keyboard.press("Control+k")
    expect(page.locator(".conversation-search input")).to_be_focused()


def test_late_response_ime_and_network_error(scene):
    page = scene.page
    pending = []
    terms = []

    def answer(route):
        term = parse_qs(urlsplit(route.request.url).query).get("query", [""])[0]
        terms.append(term)
        if term == "older":
            pending.append(route)
        elif term == "offline":
            route.fulfill(status=503, json={})
        else:
            route.fulfill(json={"items": []})

    page.route("**/api/chats?**", answer)
    page.evaluate("deskFind.open()")
    query = page.locator(".desk-find input")
    query.fill("older")
    with page.expect_request_finished(lambda r: "query=newer" in r.url):
        page.wait_for_timeout(240)
        query.fill("newer")
    expect(page.get_by_text("没有找到匹配的会话", exact=True)).to_be_visible()
    assert pending
    with page.expect_request_finished(lambda r: "query=older" in r.url):
        pending[0].fulfill(json={"items": [dict(app="codex", id="stale", title="older")]})
    expect(page.locator("#deskFindList [role=option]")).to_have_count(0)
    query.dispatch_event("compositionstart")
    query.fill("zhong")
    query.press("Enter")
    page.wait_for_timeout(240)
    assert "zhong" not in terms
    query.fill("中文")
    with page.expect_request(lambda r: parse_qs(urlsplit(r.url).query).get("query") == ["中文"]):
        query.dispatch_event("compositionend")
    query.fill("offline")
    expect(page.get_by_role("status").filter(has_text="部分列表读取失败")).to_be_visible()


def test_group_match_survives_failed_search(scene):
    page = scene.page
    record = dict(app="codex", id="archived-project-item", title="旧项目讨论", folder="历史目录")
    key = "codex:" + record["id"]
    layout = {"groups": [{"id": "g1", "name": "翻译协作", "items": [key]}], "meta_cache": {key: record}}
    page.route("**/api/console/layout", lambda r: r.fulfill(json=layout))
    page.reload()
    page.wait_for_function("localStorage.getItem('lbr_console_layout_v1')?.includes('翻译协作')")
    page.route("**/api/chats?**", lambda r: r.fulfill(status=503, json={}))
    page.evaluate("deskFind.open()")
    page.locator(".desk-find input").fill("翻译")
    expect(page.locator(".desk-find-note")).to_contain_text("读取失败")
    hit = page.locator("#deskFindList [role=option]")
    expect(hit).to_have_count(1)
    expect(hit).to_contain_text("旧项目讨论")
    expect(hit.locator("mark")).to_have_text("翻译")
    hit.click()
    page.wait_for_function("cur?.id === 'archived-project-item'")
