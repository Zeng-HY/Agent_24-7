import os
from pathlib import Path

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


ITEMS = [dict(app='codex', id='b1', title='示例乙', status='idle'),
         dict(app='claude', id='a1', title='示例甲', status='idle'),
         dict(app='codex', id='c6', title='示例丙', status='idle')]
CHAIN = dict(chain_id='chn_1', keys=['claude:a1', 'codex:b1'], latest='codex:b1', at=2)


@pytest.fixture
def scene(edge):
    page = edge.new_page(reduced_motion='reduce')
    scene = Scene(page)
    scene.layout = dict(version=1, groups=[], pinned=[], docked={}, meta_cache={}, chains=[CHAIN])
    scene.gets = 0
    scene.layout_rev = 1

    def layout(route):
        if route.request.method == 'GET':
            scene.gets += 1
        route.fulfill(json=scene.layout)

    page.route('**/api/console/layout', layout)
    page.route('**/api/chats?*', lambda r: r.fulfill(json=dict(items=ITEMS, has_more=False)))
    try:
        yield scene
        assert scene.errors == []
    finally:
        page.close()


def start(scene):
    scene.open(console=True)
    scene.page.locator('.mono-view-tabs button', has_text='分组').click()
    return scene.page


def chain(page):
    return page.locator('#convList .conv[data-chain-id="chn_1"]')


def row(page, key):
    return page.locator(f'#convList .conv[data-key="{key}"]')


def screenshot(page, name):
    if directory := os.environ.get('RELAY_CHAIN_SCREENSHOTS'):
        page.screenshot(path=Path(directory) / name)


def test_chain_one_row(scene):
    page = start(scene)
    item = chain(page)
    expect(item).to_have_count(1)
    expect(item).to_have_attribute('data-key', 'codex:b1')
    expect(item.locator('.ct')).to_have_text('示例乙')
    expect(row(page, 'claude:a1')).to_have_count(0)
    expect(item.locator('.console-chain-icons :is(.mark,.mark-img)')).to_have_count(2)
    expect(item.locator('.console-chain-sep')).to_have_count(1)
    expect(item.locator('.console-chain-pill')).to_be_visible()
    expect(item.locator('.console-chain-pill')).to_contain_text('2 段')
    page.evaluate("TeleplyTheme.set('light')")
    page.wait_for_timeout(700)
    screenshot(page, 'chain-light.png')
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    screenshot(page, 'chain-dark.png')


def test_chain_opens_latest(scene):
    page = start(scene)
    chain(page).locator('.ct').click()
    page.wait_for_function("cur?.id === 'b1'")


def test_chain_expand(scene):
    page = start(scene)
    item = chain(page)
    pill = item.locator('.console-chain-pill')
    rail = page.locator('.console-chain-rail')
    pill.click()
    expect(pill).to_have_attribute('aria-expanded', 'true')
    expect(rail.locator('.console-child-tag')).to_have_text('接力')
    assert 'chn_1' in page.evaluate("JSON.parse(localStorage.lbr_console_chain_open)")
    item.press('ArrowLeft')
    expect(rail).to_have_count(0)
    item.press('ArrowRight')
    expect(rail).to_be_visible()
    screenshot(page, 'chain-open.png')
    rail.locator('[data-key="claude:a1"] .ct').click()
    page.wait_for_function("cur?.id === 'a1'")
    expect(rail).to_be_visible()


def test_chain_back_icons(scene):
    scene.layout['chains'] = [dict(CHAIN, latest='claude:a1')]
    item = chain(start(scene))
    expect(item).to_have_attribute('data-key', 'claude:a1')
    expect(item.locator('.ct')).to_have_text('示例甲')
    expect(item.locator('.console-chain-icons :is(.mark,.mark-img)')).to_have_count(3)
    expect(item.locator('.console-chain-sep')).to_have_count(2)


def test_chain_needs_two(scene):
    scene.layout['chains'] = [dict(CHAIN, keys=['claude:a1', 'codex:zz'])]
    page = start(scene)
    expect(row(page, 'claude:a1')).to_be_visible()
    expect(page.locator('#convList [data-chain-id]')).to_have_count(0)


def test_chain_in_pinned(scene):
    scene.layout['pinned'] = ['codex:b1']
    page = start(scene)
    pinned = page.locator('.console-section[data-sec="pinned"]')
    expect(pinned.locator('[data-chain-id="chn_1"]')).to_have_count(1)
    expect(pinned.locator('.console-group-count')).to_have_text('1')
    expect(row(page, 'claude:a1')).to_have_count(0)


def test_chain_menu(scene):
    page = start(scene)
    menu = page.locator('#consoleRowMenu')
    for item in [chain(page), row(page, 'claude:a1'), row(page, 'codex:c6')]:
        item.click(button='right')
        labels = [s.strip() for s in menu.locator('button,.console-menu-head').all_text_contents()]
        if item.get_attribute('data-chain-id'):
            assert labels[:3] == ['打开最新一段', '展开各段', '在右栏打开']
        if item.get_attribute('data-key') == 'codex:c6':
            assert '挂到另一条对话下…' in labels
        else:
            assert '挂到当前对话下' not in labels
            assert '挂到另一条对话下…' not in labels
        page.keyboard.press('Escape')
        if item.get_attribute('data-chain-id'):
            item.locator('.console-chain-pill').click()


def test_chain_not_folded_when_searching(scene):
    page = start(scene)
    expect(chain(page)).to_be_visible()
    page.locator('.conversation-search input').focus()
    page.locator('.conversation-search input').fill('示例')
    expect(row(page, 'codex:b1')).to_be_visible()
    expect(row(page, 'claude:a1')).to_be_visible()
    expect(page.locator('#convList [data-chain-id]')).to_have_count(0)


def test_layout_revision_refetch(scene):
    scene.layout['chains'] = []
    scene.page.route('**/api/status*', lambda r: r.fulfill(json=dict(list_revision=5, layout_revision=scene.layout_rev)))
    page = start(scene)
    page.wait_for_timeout(2500)
    steady = scene.gets
    page.wait_for_timeout(2500)
    assert scene.gets == steady
    scene.layout['chains'] = [CHAIN]
    scene.layout_rev = 2
    expect(chain(page)).to_have_count(1, timeout=5000)
