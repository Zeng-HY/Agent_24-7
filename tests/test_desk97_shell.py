import json
import time
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_page_load import ORIGIN, Scene
from test_reading_tools import edge
from test_web_antigravity import render_page


@pytest.fixture
def scene(edge):
    page = edge.new_page(reduced_motion="reduce")
    scene = Scene(page)
    try:
        yield scene
        assert not scene.errors
    finally:
        page.close()


def inbox(page):
    return page.get_by_role("button", name="等我处理", exact=False)


def pending(chat, app="codex", **kwargs):
    return dict(dict(app=app, id=chat, title=chat, updated=1000, status="waiting"), **kwargs)


def test_global_pages_local_changes_and_throttle(scene):
    page = scene.page
    calls, responses = [], []

    def route(request):
        query = parse_qs(urlsplit(request.request.url).query)
        assert [query[k][0] for k in ("app", "status", "flat", "limit")] == ["all", "waiting", "1", "100"]
        cursor = query.get("cursor", [""])[0]
        calls.append(cursor)
        if cursor:
            responses.append(request)
        else:
            request.fulfill(json=dict(items=[pending("first"), pending("answered"), pending("bad", status="idle")],
                                      has_more=True, next_cursor="second"))

    page.route("**/api/chats?*flat=1*", route)
    scene.open(console=True)
    inbox(page).click()
    page.wait_for_function("document.querySelector('#monoWaitingPanel').classList.contains('is-open')")
    page.evaluate("""() => {
        convApp = 'codex';
        convItems = [{app:'codex', id:'parent', children:[
          {app:'codex',id:'local',status:'waiting',title:'本地更新',updated:2000},
          {app:'codex',id:'answered',status:'idle',updated:2000}
        ]}];
        consoleMonoShell.sync();
    }""")
    assert calls == ["", "second"]
    responses[0].fulfill(json=dict(items=[pending("first"), pending("hidden", "claude")], has_more=False))
    panel = page.locator("#monoWaitingPanel")
    expect(panel.locator("[data-key]")).to_have_count(3)
    expect(panel.locator('[data-key="claude:hidden"]')).to_be_visible()
    expect(panel.locator('[data-key="codex:local"]')).to_be_visible()
    expect(panel.locator('[data-key="codex:answered"]')).to_have_count(0)
    page.keyboard.press("Escape")
    expect(inbox(page)).to_be_focused()
    inbox(page).click()
    assert calls == ["", "second"]
    panel.locator('[data-key="codex:local"]').press("Enter")
    expect(page.locator("#cvText")).to_be_focused()
    assert page.evaluate("cur.id") == "local"


def test_empty_failure_and_retry(scene):
    page = scene.page
    calls = []

    def respond(route):
        calls.append(True)
        if len(calls) == 1:
            route.fulfill(status=503, json={})
        else:
            route.fulfill(json=dict(items=[], has_more=False))

    page.route("**/api/chats?*flat=1*", respond)
    scene.open(console=True)
    trigger = inbox(page)
    before = trigger.bounding_box()
    trigger.click()
    panel = page.locator("#monoWaitingPanel")
    expect(panel).to_contain_text("暂时无法更新")
    page.keyboard.press("Escape")
    page.evaluate("() => {const now = Date.now.bind(Date); Date.now = () => now() + 11000;}")
    trigger.click()
    expect(panel).to_contain_text("当前没有待处理事项")
    page.keyboard.press("Escape")
    expect(trigger).to_be_visible()
    assert trigger.bounding_box() == before
    assert len(calls) == 2


def test_navigation_contract_and_fallback(scene):
    page = scene.page
    scene.open(console=True)
    search = page.locator(".mono-nav-button").filter(has_text="搜索对话")
    search.click()
    expect(page.locator(".desk-find input")).to_be_focused()
    page.keyboard.press("Escape")
    page.evaluate("window.deskFind = undefined")
    search.click()
    expect(page.locator(".conversation-search input")).to_be_focused()
    page.evaluate("""() => {
      window.deskFind = {open(){window.didFind = true}};
      window.deskViews = {get:()=>window.view || 'opened', select:v=>{window.view = v}};
      window.deskMemory = {enabled:()=>true, setEnabled:v=>{window.short = v}};
      consoleMonoShell.sync();
    }""")
    expect(page.get_by_role("button", name="最近打开")).to_have_attribute("aria-pressed", "true")
    search.click()
    assert page.evaluate("window.didFind")
    page.get_by_role("button", name="分组", exact=True).click()
    assert page.evaluate("window.view") == "groups"
    page.locator("#consoleViewMoreBtn").click()
    page.get_by_role("button", name="按文件夹看").click()
    assert page.evaluate("window.view") == "projects"
    page.locator("#consoleViewMoreBtn").click()
    page.get_by_role("button", name="本地短标题").click()
    assert page.evaluate("window.short") is False
    scene.enter_chat()
    page.locator(".mono-nav-button").filter(has_text="新对话").click()
    expect(page.locator("html")).to_have_attribute("data-console-stage", "new")


def test_assistant_filters(scene):
    page = scene.page
    apps = ["codex", "claude", "deepseek", "antigravity"]
    machine = dict(name="示例设备", apps=apps, agents=registry.manifests_for(apps), voice=False)
    page.route(ORIGIN + "/?console=1", lambda r: r.fulfill(
        content_type="text/html; charset=utf-8", body=render_page(machine)))
    scene.open(console=True)
    agents = page.locator(".mono-agents")
    expect(agents).to_be_hidden()
    page.get_by_role("button", name="按助手筛选").click()
    for app in ["codex", "claude"]:
        agents.locator(f'[data-app="{app}"]').click()
    assert page.evaluate("convApp") == "codex,claude"
    agents.get_by_text("清除").click()
    expect(agents).to_be_hidden()
    assert page.evaluate("convApp") == "all"


def test_failed_keyboard_jump_and_more(scene):
    page = scene.page
    now = int(time.time()*1000)
    records = [dict(position_version=2, predecessor="c4-a12", rid=f"r-{i}", app="codex", id="c4",
                    started=now-i, state="rejected", text="示例消息", originalText="示例消息",
                    transport="agent", body=dict(draft_id=f"r-{i}", intent="auto"),
                    draft_id=f"r-{i}", attempts=2, images=[], references=[]) for i in range(4)]
    page.add_init_script("localStorage.lbr_outbox_v1=" + json.dumps(json.dumps(records)))
    scene.open(console=True)
    scene.enter_chat()
    rows = page.locator(".mono-waiting-failed")
    expect(inbox(page)).to_contain_text("没发出去")
    inbox(page).click()
    expect(rows).to_have_count(3)
    page.get_by_text("还有 1 条没发出去").click()
    expect(rows).to_have_count(4)
    rows.first.locator(".mono-waiting-row").press("Delete")
    expect(rows).to_have_count(3)
    expect(rows.first.locator(".mono-waiting-row")).to_be_focused()
    rows.first.locator(".mono-waiting-row").click()
    expect(page.locator("#monoWaitingPanel")).to_be_hidden()
    expect(page.locator(".bub.outbox.problem").first).to_be_visible()
    inbox(page).click()
    rows.first.locator(".mono-waiting-dismiss").click()
    undo = page.locator("#consoleUndoBar").get_by_role("button", name="撤销")
    undo.click()
    inbox(page).click()
    expect(rows).to_have_count(3)


def test_background_refresh_and_keyboard_expansion(scene):
    page = scene.page
    calls = []
    rows = [pending(f"w{i}") for i in range(6)]

    def respond(route):
        calls.append(True)
        route.fulfill(json={"items": rows})

    page.route("**/api/chats?*flat=1*", respond)
    scene.open(console=True)
    expect(page.locator(".mono-pending-count")).to_have_text("6")
    page.evaluate("""() => {
        const now = Date.now.bind(Date);
        window.advance = 58000;
        Date.now = () => now() + window.advance;
        document.dispatchEvent(new Event('visibilitychange'));
    }""")
    assert len(calls) == 1
    with page.expect_response(lambda r: "flat=1" in r.url):
        page.evaluate("window.advance = 61000; document.dispatchEvent(new Event('visibilitychange'))")
    inbox(page).press("Enter")
    page.get_by_role("button", name="还有 2 条").press("Enter")
    expect(page.locator('#monoWaitingPanel [data-key="codex:w4"]')).to_be_focused()
    assert len(calls) == 2
