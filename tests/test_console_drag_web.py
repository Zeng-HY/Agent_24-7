import pytest
from playwright.sync_api import expect

from motion_check import fake_chats
from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def scene(edge):
    page = edge.new_page()
    try:
        scene = Scene(page)
        scene.saves = []
        scene.groups = []

        def layout(route):
            if route.request.method == 'POST':
                scene.saves.append(route.request.post_data_json)
            route.fulfill(json=dict(version=1, pinned=[], groups=scene.groups, docked={}))

        page.route('**/api/console/layout', layout)
        yield scene
        assert scene.errors == []
    finally:
        page.close()


def open_chat(scene):
    scene.open(console=True)
    scene.enter_chat()
    return scene.page


def row(n):
    return f'#convList [data-key="codex:c{n}"]'


def center(page, selector):
    rect = page.locator(selector).bounding_box()
    return rect['x'] + rect['width'] / 2, rect['y'] + rect['height'] / 2


def start(page, selector):
    x, y = center(page, selector)
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + 10, y, steps=3)


def move(page, selector):
    page.mouse.move(*center(page, selector), steps=8)


def hint(page):
    return page.locator('.console-drag-ghost-hint').inner_text()


def refused(page):
    return page.locator('.console-drag-ghost.is-refused').count() == 1


def cleared(page):
    assert page.locator('html[data-console-drag], html[data-console-drop]').count() == 0


def test_drop_on_composer_adds_reference(scene):
    page = open_chat(scene)
    start(page, row(4))
    move(page, '#cvText')
    assert hint(page) == '松手后：@ 引用到草稿'
    assert page.locator('html[data-console-drop="composer"][data-console-drag="conv"]').count() == 1
    page.mouse.up()
    expect(page.locator('#referenceChips')).to_contain_text('测试对话 4')
    expect(page.locator('#cvText')).to_be_focused()
    assert page.locator('.cw-grid').count() == 0
    cleared(page)


def test_composer_refuses_self(scene):
    page = open_chat(scene)
    start(page, row(6))
    move(page, '#cvText')
    assert hint(page) == '这里不能放：不能引用自己'
    assert refused(page)
    assert page.locator('html').get_attribute('data-console-drop') == 'refused'
    page.mouse.up()
    expect(page.locator('#referenceChips')).not_to_contain_text('测试对话 6')
    assert page.locator('.cw-grid').count() == 0


def test_drop_on_right_pane_opens_tab(scene):
    page = open_chat(scene)
    page.evaluate("consoleAuxUI.openSideChat({parentConv:{...cur}, sideConv:{app:'codex', id:'c2', title:'测试对话 2'}})")
    start(page, row(4))
    move(page, '#consoleAuxPane')
    assert hint(page) == '松手后：在右栏打开'
    assert page.locator('html').get_attribute('data-console-drop') == 'aux'
    page.mouse.up()
    assert page.evaluate("consoleAuxUI.getTabs().some(t => t.convKey === 'codex:c4')")
    start(page, row(6))
    move(page, '#consoleAuxPane')
    assert hint(page) == '这里不能放：这条已经在主区开着'
    assert refused(page)
    page.keyboard.press('Escape')


def test_sidebar_hints(scene):
    # An existing group keeps the new-group button from shifting the source row.
    scene.groups = [dict(id='g1', name='测试分组', items=[], collapsed=True)]
    page = open_chat(scene)
    start(page, row(4))
    assert hint(page) == '上下拖动排序，按住 Shift 挂靠'
    assert not refused(page)
    move(page, row(8))
    assert hint(page) == '松手后：排在这条之后'
    page.keyboard.down('Shift')
    move(page, row(8))
    page.keyboard.up('Shift')
    assert hint(page).startswith('松手后：↳ 挂靠到「测试对话 8」下')
    assert page.locator(row(8) + '.is-drop-parent').count() == 1
    search = '#consoleSidebar .mono-nav-button:nth-child(2)'
    move(page, search)
    assert hint(page) == '这里不能放'
    assert refused(page)
    expect(page.locator(search)).to_have_css('cursor', 'not-allowed')
    move(page, '#consoleResizer')
    assert hint(page) == '这里不能放，松开取消'
    page.keyboard.press('Escape')
    assert page.locator('.console-drag-ghost').count() == 0
    cleared(page)
    assert not scene.saves


def test_wall_hint_unchanged(scene):
    page = open_chat(scene)
    start(page, row(4))
    move(page, '#cvMsgs')
    assert hint(page).startswith('松开并排查看')
    assert page.locator('html').get_attribute('data-console-drop') is None
    page.keyboard.press('Escape')


def test_no_autoscroll_outside_sidebar(scene):
    items = fake_chats(80)
    scene.page.route('**/api/chats*', lambda route: route.fulfill(
        json=dict(items=items, total=len(items), has_more=False, next_cursor=None)))
    page = open_chat(scene)
    page.set_viewport_size(dict(width=1280, height=600))
    scroll = page.locator('.console-side-scroll')
    assert scroll.evaluate('e => e.scrollHeight - e.clientHeight') > 100
    rect = scroll.bounding_box()
    y = rect['y'] + rect['height'] - 15
    start(page, row(2))
    page.mouse.move(700, y, steps=8)
    page.wait_for_timeout(600)
    assert scroll.evaluate('e => e.scrollTop') == 0
    page.mouse.move(120, y, steps=8)
    page.wait_for_timeout(600)
    assert scroll.evaluate('e => e.scrollTop') > 0
    page.keyboard.press('Escape')


def test_dashed_targets(scene):
    page = open_chat(scene)
    start(page, row(4))
    move(page, row(8))
    bottom = page.locator('#convView .cv-bottom')
    expect(bottom).to_have_css('outline-style', 'dashed')
    move(page, '#cvText')
    expect(bottom).to_have_css('outline-style', 'solid')
    page.keyboard.press('Escape')
    expect(bottom).to_have_css('outline-style', 'none')
