from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_reading_tools import edge
from test_sidebar_shell_web import chats
from test_web_antigravity import ORIGIN, render_page, serve_static


MENU = '#consoleBranchesPopover'
PILL = '#cvBranchesPill'
LABEL = '示例侧问的结论'


@pytest.fixture
def panel(edge):
    rows = chats([('codex', 'idle'), ('claude', 'idle'), ('codex', 'idle'), ('claude', 'running')])
    rows[1].update(id='n1', kind='side_chat', title='示例侧问')
    rows[2].update(id='f1', kind='fork', title='示例分叉')
    rows[3].update(id='r1', kind='side_chat', title='示例运行')
    children = [{k: r[k] for k in ('app', 'id', 'kind', 'title', 'status')} for r in rows[1:]]
    rows[0].update(id='c1', children=children, child_count=3)
    apps = ['codex', 'claude']
    machine = dict(name='示例设备', apps=apps, agents=registry.manifests_for(apps), voice=False)
    layout = dict(version=1, pinned=[], groups=[], project_order=[], docked={'claude:d1': 'codex:c1'},
                  meta_cache={'claude:d1': dict(app='claude', id='d1', title='示例拖入')})
    options = dict(posts=[], handbacks=[], fail=False)
    page = edge.new_page(viewport={'width': 1280, 'height': 800})
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))

    def route(r):
        url = urlsplit(r.request.url)
        query = parse_qs(url.query)
        if url.path == '/':
            return r.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
        if serve_static(r, url.path):
            return
        result = dict(ok=True, items=[], running=False)
        if url.path == '/api/chats':
            items = [row for row in rows if query.get('app', ['all'])[0] in ('all', row['app'])]
            result = dict(items=items, total=len(items))
        elif url.path == '/api/chat':
            result = dict(next(row for row in rows if row['id'] == query['id'][0]), messages=[])
        elif url.path.endswith('/linked-preview'):
            result = dict(items=[dict(children[0], rel_kind='side_chat')], text='示例', chars=2,
                          tokens_est=2, auto_attach=True)
        elif url.path == '/api/console/layout':
            result = layout
            if r.request.method == 'POST':
                body = r.request.post_data_json
                options['posts'].append(body)
                if body['action'] == 'sync_meta':
                    layout['meta_cache'].update(body['metas'])
                elif body['action'] == 'undock_item':
                    layout['docked'] = {}
                    result = dict(layout, undo_token='und_0123456789abcdef')
        elif url.path == '/api/console/handback':
            data = r.request.post_data_json
            options['handbacks'].append(data)
            if options['fail']:
                return r.fulfill(status=500, json={'error': '示例错误'})
            result = dict(label=LABEL, text='示例', chars=2, tokens_est=2,
                          ref=dict(kind='handback', **data['from'], mode=data['mode']))
        r.fulfill(json=result)

    try:
        page.route('**/*', route)
        page.goto(ORIGIN + '/?console=1&embedded=1')
        page.locator('.console-conv-row').first.wait_for()
        page.evaluate('c => openConv(c)', rows[0])
        page.locator('#referenceChips .linked-chip').wait_for()
        yield page, options
    finally:
        page.close()
        assert not errors


def row(page, key):
    return page.locator(f'{MENU} .console-branch-pop-row[data-key="{key}"]')


def click_action(page, key, label):
    page.click(PILL)
    item = row(page, key)
    item.hover()
    item.get_by_role('button', name=label, exact=True).click()


def test_actions_per_row(panel):
    page, _ = panel
    page.click(PILL)
    for key, labels in {
        'claude:n1': ['在主区打开', '交回结论'],
        'claude:d1': ['在主区打开', '交回结论', '解除挂靠'],
        'codex:f1': ['在右栏打开', '交回结论'],
        'claude:r1': ['在主区打开'],
    }.items():
        expect(row(page, key).locator('.console-branch-act')).to_have_text(labels)
    expect(page.locator('.console-branch-pop-alt')).to_have_count(0)
    expect(row(page, 'claude:n1').locator('input.linked-check')).to_have_count(1)


def test_actions_show_on_hover(panel):
    page, _ = panel
    page.click(PILL)
    item = row(page, 'claude:n1')
    page.hover('.console-branches-hint')
    expect(item.locator('.console-branch-actions')).to_have_css('opacity', '0')
    item.hover()
    expect(item.locator('.console-branch-actions')).to_have_css('opacity', '1')


def test_keyboard(panel):
    page, _ = panel
    menu = page.locator(MENU)
    item = row(page, 'claude:n1')
    main = item.locator('.console-branch-pop-main')
    page.click(PILL)
    expect(menu).to_be_focused()
    page.keyboard.press('ArrowDown')
    expect(main).to_be_focused()
    page.keyboard.press('Escape')
    expect(menu).to_be_hidden()
    page.focus(PILL)
    page.keyboard.press('Enter')
    expect(main).to_be_focused()
    for key, target in [
        ('ArrowDown', row(page, 'claude:r1').locator('.console-branch-pop-main')),
        ('End', menu.locator('.console-branch-foot-btn').last),
        ('Home', main),
        ('ArrowRight', item.get_by_text('在主区打开')),
    ]:
        page.keyboard.press(key)
        expect(target).to_be_focused()
    expect(item.locator('.console-branch-actions')).to_have_css('opacity', '1')
    for key, target in [('ArrowRight', item.get_by_text('交回结论')),
                        ('ArrowLeft', item.get_by_text('在主区打开')), ('ArrowLeft', main)]:
        page.keyboard.press(key)
        expect(target).to_be_focused()
    for _ in range(3):
        page.keyboard.press('ArrowDown')
    fork = row(page, 'codex:f1')
    expect(fork.locator('.console-branch-pop-main')).to_be_focused()
    page.keyboard.press('ArrowRight')
    expect(fork.get_by_text('在右栏打开')).to_be_focused()
    page.keyboard.press('Enter')
    expect(menu).to_be_hidden()
    page.wait_for_function("consoleAuxUI.getTabs().some(t => t.convKey === 'codex:f1')")


def test_undock_with_undo(panel):
    page, options = panel
    click_action(page, 'claude:d1', '解除挂靠')
    expect(page.locator(MENU)).to_be_hidden()
    expect(page.locator('#consoleUndoBar')).to_be_visible()
    expect(page.locator('#consoleUndoBar')).to_contain_text('已解除挂靠')
    assert options['posts'][-1] == dict(action='undock_item', key='claude:d1')


def test_handback_action(panel):
    page, options = panel
    click_action(page, 'claude:n1', '交回结论')
    expect(page.locator(MENU)).to_be_hidden()
    expect(page.locator('#cvText')).to_be_focused()
    expect(page.locator('#referenceChips')).to_contain_text(LABEL)
    assert options['handbacks'] == [{'from': dict(app='claude', id='n1'),
                                    'to': dict(app='codex', id='c1'), 'mode': 'smart'}]
    options['fail'] = True
    click_action(page, 'claude:d1', '交回结论')
    expect(page.get_by_text('交回没成功：示例错误', exact=True)).to_be_visible()


def test_open_main_action(panel):
    page, _ = panel
    click_action(page, 'claude:n1', '在主区打开')
    page.wait_for_function("cur.app === 'claude' && cur.id === 'n1'")


def test_dark_and_width(panel):
    page, _ = panel
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    page.click(PILL)
    item = row(page, 'claude:n1')
    item.hover()
    assert page.locator('.console-branches-popover-box').bounding_box()['width'] == pytest.approx(420, abs=1)
    button = item.locator('.console-branch-act').first
    expect(button).to_have_css('background-color', 'rgba(0, 0, 0, 0)')
    expect(button).to_have_css('font-size', '12px')
    assert button.bounding_box()['height'] <= 26
