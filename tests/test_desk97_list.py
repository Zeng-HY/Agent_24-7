"""Offline desktop mono sidebar scenarios with isolated Edge storage."""
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from motion_check import fake_chats
from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def scene(edge):
    page = edge.new_page()
    scene = Scene(page)
    try:
        yield scene
        assert not scene.errors
    finally:
        page.close()


def test_activity_dates_and_local_title(scene):
    page = scene.page
    page.add_init_script("""const day = new Date(); day.setHours(0,0,0,0);
      window.visits = [['c2', Date.now()], ['c4', day-1], ['c6', day-172800000]].map(
        ([id,openedAt]) => ({app:'codex',id,title:id,openedAt}));
      localStorage.lbr_desk_memory_v1_recent = JSON.stringify(visits);
      localStorage.lbr_desk_memory_v1_aliases = JSON.stringify([{...visits[1],alias:'短标题'}]);""")
    # Dates come from the feed, independently of when each chat was opened.
    chats = fake_chats(6)
    today = page.evaluate("new Date().setHours(0,0,0,0)")
    for c, offset in zip(chats, [0, -1, -2, -3, -172800000, -172800001]):
        c['updated'] = today + offset
    page.route('**/api/chats?*', lambda r: r.fulfill(json={'items': chats, 'has_more': False}))
    layout = {'pinned': ['codex:c2']}
    page.route('**/api/console/layout', lambda r: r.fulfill(json=layout))
    scene.open(console=True)
    headings = page.locator('#convList .display-group')
    expect(headings).to_have_text(['置顶', '今天', '昨天', '更早'])
    expect(page.locator('#convList [data-key="codex:c2"]')).to_have_count(1)
    row = page.locator('#convList [data-key="codex:c4"]')
    expect(row.locator('.ct')).to_have_text('短标题')
    row.locator('.ct').hover()
    expect(page.locator('#consoleRowPreview b')).to_have_text('测试对话 4')
    row.focus()
    row.press('Shift+F10')
    page.get_by_text('修改本地短标题', exact=True).click()
    expect(page.get_by_role('textbox',name='本地短标题')).to_have_value('短标题')
    page.keyboard.press('Escape')

    keys = page.locator('#convList .conv')
    order = keys.evaluate_all('nodes=>nodes.map(n=>n.dataset.key)')
    page.locator('#convList [data-key="codex:c6"]').click()
    page.evaluate("""
      convItems.find(c=>c.id==='c4').status='running';
      convItems.reverse(); renderConvs()""")
    expect(row.locator('.console-avatar-dot')).to_have_count(1)
    assert keys.evaluate_all('nodes=>nodes.map(n=>n.dataset.key)') == order
    page.evaluate("deskViews.select('opened')")
    expect(headings).to_have_text(['置顶', '今天', '昨天', '更早'])
    assert keys.evaluate_all('nodes=>nodes.map(n=>n.dataset.key)') == order
    assert order[1] == 'claude:c1'
    page.evaluate("deskViews.select('projects')")
    expect(page.locator('.console-project-host')).to_be_visible()
    assert page.evaluate('deskViews.get()') == 'projects'


def test_empty_history_paging_filters_and_density(scene):
    page = scene.page
    chats = fake_chats(30)

    def chats_route(route):
        more = 'cursor' in parse_qs(urlsplit(route.request.url).query)
        route.fulfill(json={'items': chats[20:] if more else chats[:20],
                            'has_more': not more, 'next_cursor': None if more else '20'})

    page.route('**/api/chats?*', chats_route)
    scene.open(console=True)
    assert page.evaluate('deskViews.get()') == 'opened'
    expect(page.locator('#convList h3').first).to_have_text('今天' if chats[0]['updated'] >=
                                                          page.evaluate("new Date().setHours(0,0,0,0)") else '昨天')
    rows = page.locator('#convList .conv')
    expect(rows).to_have_count(20)
    assert rows.first.bounding_box()['height'] == 40
    assert rows.first.locator('.ct').evaluate("n=>getComputedStyle(n).fontSize") == '14px'
    page.evaluate("document.documentElement.dataset.consoleRows='compact'")
    assert rows.first.bounding_box()['height'] == 32
    page.locator('.list-more').click()
    expect(rows).to_have_count(30)
    page.evaluate("convApp='claude,deepseek'; renderConvs()")
    expect(rows).to_have_count(15)
    page.evaluate("document.documentElement.dataset.consoleSummary='1'; renderConvs()")
    expect(rows.first.locator('.c3')).to_be_visible()


def test_groups_preserve_dock_folds(scene):
    page = scene.page
    layout = {'groups': [{'id': 'g', 'name': '工作', 'items': ['codex:c2']}],
              'docked': {'codex:c4': 'codex:c2'}}
    page.route('**/api/console/layout', lambda r: r.fulfill(json=layout))
    scene.open(console=True)
    page.evaluate("deskViews.select('groups')")
    assert page.evaluate('localStorage.lbr_console_sidebar_view') == 'recent'
    parent = page.locator('#convList .conv[data-key="codex:c2"]')
    child = page.locator('#convList .conv[data-key="codex:c4"]')
    expect(parent).to_have_attribute('data-zone', 'group')
    expect(child).to_have_count(0)
    parent.locator('.console-branch-pill').click()
    expect(child).to_be_visible()
    page.reload()
    expect(child).to_be_visible()
    assert page.evaluate('deskViews.get()') == 'groups'
    page.evaluate("deskViews.select('opened')")
    expect(page.locator('#convList .console-custom-group')).to_have_count(0)
    expect(child).to_have_count(1)


def test_group_reveals_current_child_and_classic_keeps_manual_expansion(scene):
    page = scene.page
    layout = {'docked': {f'codex:c{i}': 'codex:c2' for i in [4, 6, 8, 10]}}
    page.route('**/api/console/layout', lambda r: r.fulfill(json=layout))
    scene.open(console=True)
    page.evaluate("deskViews.select('groups')")
    child = page.locator('#convList [data-key="codex:c10"]')
    expect(child).to_have_count(0)
    page.evaluate("openConv(convItems.find(c=>c.id==='c10'))")
    expect(child).to_be_visible()
    page.evaluate("""document.documentElement.dataset.consoleDesign='classic';
      cur=null; renderConvs()""")
    expect(page.locator('#convList [data-key="codex:c4"]')).to_be_visible()
    expect(page.locator('#convList .console-children-more')).to_be_visible()
    assert page.locator('#convList .cm').count() > 0

def test_established_history_keeps_the_full_activity_page(scene):
    scene.open(console=True)
    p = scene.page
    p.evaluate("""() => {
        convItems.slice(0, 15).forEach(c=>deskMemory.visit(c));
        deskViews.select('opened');
    }""")
    rows = p.locator('#convList .conv')
    expect(rows).to_have_count(30)
    expect(rows.first).to_have_attribute('data-key', 'claude:c1')
    expect(p.locator('.desk-all-rows')).to_have_count(0)
    p.evaluate("deskViews.select('opened');openConv(convItems[25])")
    expect(p.locator('#convList .conv.is-current')).to_have_attribute('data-key', 'codex:c26')
