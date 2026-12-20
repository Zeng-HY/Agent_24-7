"""Desktop activity is driven by the normal paged list, independent of local visits."""
import json
import time
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from motion_check import fake_chats
from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def inbox(edge):
    page = edge.new_page(reduced_motion="reduce")
    page.set_default_timeout(5000)
    scene = Scene(page)
    scene.items = fake_chats(32)
    scene.layout = {}
    scene.pages = []

    def conversations(route):
        query = parse_qs(urlsplit(route.request.url).query)
        if "flat" in query:
            return route.fulfill(json={"items": [], "has_more": False})
        start = int(query.get("cursor", ["0"])[0])
        scene.pages.append(start)
        end = start + 20
        more = end < len(scene.items)
        route.fulfill(json=dict(items=scene.items[start:end], has_more=more,
                                next_cursor=str(end) if more else None))

    page.route("**/api/chats?*", conversations)
    page.route("**/api/console/layout", lambda r: r.fulfill(json=scene.layout))
    try:
        yield scene
        assert not scene.errors
    finally:
        page.close()


def history(page, items):
    now = int(time.time()*1000)
    visits = [dict(app=c["app"], id=c["id"], title="旧标题", openedAt=now - 30_000 - n)
              for n, c in enumerate(items)]
    page.add_init_script("localStorage.lbr_desk_memory_v1_recent=" + json.dumps(json.dumps(visits)))


def keys(page):
    return page.locator("#convList > .conv").evaluate_all("nodes => nodes.map(n => n.dataset.key)")


def refresh(scene):
    requests = len(scene.pages)
    scene.page.evaluate("async () => {await loadConvs()}")
    assert len(scene.pages) == requests+1 and scene.pages[-1] == 0


def test_activity_beats_six_or_more_local_clicks(inbox):
    p = inbox.page
    history(p, inbox.items[6:19])
    inbox.items[0].update(title="手机新建的对话")
    inbox.items[1].update(title="原生客户端的工作")
    inbox.items[2].update(title="刚收到的答复")
    inbox.open(console=True)
    assert keys(p)[:3] == ["claude:c1", "codex:c2", "claude:c3"]
    expect(p.get_by_text("手机新建的对话", exact=True)).to_be_visible()
    assert len(keys(p)) == 20
    # A click stays in Ctrl+K history without changing the activity feed.
    p.locator('#convList [data-key="codex:c12"]').click()
    expect(p.locator("#cvText")).to_be_visible()
    assert p.evaluate("deskMemory.recent()[0].id") == "c12"
    p.evaluate("deskViews.select('opened')")
    assert keys(p)[0] == "claude:c1"
    assert p.evaluate("deskMemory.recent().some(c=>c.id==='c1')") is False


def test_poll_reorders_old_rows_and_inserts_new_rows_without_opening_them(inbox):
    p = inbox.page
    inbox.open(console=True)
    p.locator(".list-more").click()
    expect(p.locator("#convList > .conv")).to_have_count(32)
    p.locator('#convList [data-key="codex:c8"]').click()
    p.locator("#cvText").fill("未发送草稿")
    # A reply on a second-page conversation moves it to the first page.
    old = inbox.items.pop(26)
    old.update(updated=inbox.items[0]["updated"]+15000, title="已在别处收到回复")
    inbox.items.insert(0, old)
    refresh(inbox)
    assert keys(p)[0] == "claude:c27"
    assert len(keys(p)) == len(set(keys(p))) == 32
    # A different agent using the same ID is a separate conversation.
    inbox.items.insert(0, dict(old, app="codex", title="新对话", status="running", updated=old["updated"]+1000))
    refresh(inbox)
    assert keys(p)[:2] == ["codex:c27", "claude:c27"]
    assert len(keys(p)) == 33
    expect(p.locator("#cvText")).to_have_value("未发送草稿")
    expect(p.locator("#convList > .is-current")).to_have_attribute("data-key", "codex:c8")
    assert p.evaluate("deskMemory.recent().map(c=>c.id)") == ["c8"]


def test_activity_respects_pins_filters_and_removals(inbox):
    p = inbox.page
    inbox.layout["pinned"] = ["codex:c4"]
    history(p, inbox.items[4:17])
    p.add_init_script("""localStorage['teleply.sidebar.arrangement.v1']=JSON.stringify({
        orders:{},removed:[{app:'claude',id:'c1'}]})""")
    inbox.open(console=True)
    assert keys(p)[:3] == ["codex:c4", "codex:c2", "claude:c3"]
    assert "claude:c1" not in keys(p)
    assert keys(p).count("codex:c4") == 1
    p.evaluate("convApp='claude';renderConvs()")
    assert keys(p)[0] == "claude:c3"
    assert all(k.startswith("claude:") for k in keys(p))

def test_new_activity_gets_a_slot_with_a_saved_drag_order(inbox):
    p = inbox.page
    inbox.open(console=True)
    p.locator('#convList [data-key="codex:c2"]').press("Alt+ArrowUp")
    original = keys(p)
    assert original[:2] == ["codex:c2", "claude:c1"]
    inbox.items.insert(0, dict(app="claude", id="phone", title="手机端", status="waiting",
                               updated=inbox.items[0]["updated"]+1000))
    refresh(inbox)
    assert keys(p) == ["claude:phone", *original]
    p.reload()
    expect(p.locator("#convList > .conv").first).to_have_attribute("data-key", "claude:phone")
    assert keys(p)[1:3] == original[:2]


def test_nested_activity_moves_its_visible_parent_once(inbox):
    p = inbox.page
    inbox.layout["docked"] = {"codex:c4": "codex:c8", "codex:c8": "codex:c12"}
    inbox.open(console=True)
    assert keys(p)[0] == "claude:c1"
    latest = inbox.items.pop(3)
    latest.update(updated=inbox.items[0]["updated"]+1000, status="running")
    inbox.items.insert(0, latest)
    refresh(inbox)
    assert keys(p)[0] == "codex:c12"
    assert "codex:c4" not in keys(p) and "codex:c8" not in keys(p)
    toggle = p.locator('#convList [data-key="codex:c12"] .console-branch-pill')
    expect(toggle).to_contain_text("1 运行中")
    toggle.click()
    expect(p.locator('#convList [data-key="codex:c4"]')).to_have_count(1)


def test_off_page_search_hit_is_reachable_without_flooding_the_feed(inbox):
    p = inbox.page
    history(p, [dict(app="codex", id=f"old-{i}") for i in range(100)])
    inbox.open(console=True)
    assert len(keys(p)) == 20
    p.evaluate("openConv({app:'codex',id:'c32',title:'从搜索打开'})")
    expect(p.locator('#convList > .conv.is-current')).to_have_attribute('data-key', 'codex:c32')
    assert keys(p)[0] == "claude:c1"
    p.locator('#convList [data-key="codex:c2"]').click()
    assert len(keys(p)) == 20
    assert "codex:c32" not in keys(p)


def test_desktop_return_refreshes_stale_activity_while_a_chat_is_open(inbox):
    p = inbox.page
    inbox.open(console=True)
    p.locator('#convList [data-key="codex:c2"]').click()
    p.locator("#cvText").fill("回来后继续写")
    inbox.items.insert(0, dict(app="claude", id="external", title="另一台设备发来消息",
                               status="idle", updated=inbox.items[0]["updated"]+2000))
    p.evaluate("""() => {
        listLoadedAt=Date.now()-5000;
        document.dispatchEvent(new Event('visibilitychange'));
    }""")
    expect(p.locator("#convList > .conv").first).to_have_attribute("data-key", "claude:external", timeout=2200)
    expect(p.locator("#cvText")).to_have_value("回来后继续写")
    assert p.evaluate("cur.id") == "c2"
