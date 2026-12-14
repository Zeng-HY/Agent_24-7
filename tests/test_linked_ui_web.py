from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_page_load import Scene
from test_reading_tools import edge
from test_sidebar_shell_web import chats
from test_web_antigravity import ORIGIN, render_page, serve_static


@pytest.fixture
def linked(edge):
    rows = chats([('codex', 'idle'), ('claude', 'idle')])
    child = dict(app='claude', id='n1', kind='side_chat', title='示例侧问', status='idle')
    rows[0].update(id='c1', children=[child], child_count=1)
    rows[1].update(child)
    apps = ['codex', 'claude']
    machine = dict(name='示例设备', apps=apps, agents=registry.manifests_for(apps), voice=False)
    auto = dict(text='[遥应·挂靠清单 v1]\n1. 侧问「示例侧问」· Claude\n（共 1 个）\n[/遥应·挂靠清单 v1]',
                chars=240, tokens_est=160, items=[dict(child, rel_kind='side_chat', updated=1, fresh=True)],
                auto_attach=True)
    options = dict(auto=auto, messages=[], queries=[], sends=[], settings=[])
    page = edge.new_page(viewport={'width': 1280, 'height': 800})
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))

    def route(r):
        url = urlsplit(r.request.url)
        path = url.path
        query = parse_qs(url.query)
        if path == '/':
            return r.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
        if serve_static(r, path):
            return
        result = dict(ok=True, items=[], running=False)
        if path == '/api/chats':
            items = [row for row in rows if query.get('app', ['all'])[0] in ('all', row['app'])]
            result = dict(items=items, total=len(items))
        elif path == '/api/chat':
            result = dict(next(row for row in rows if row['id'] == query['id'][0]), messages=options['messages'])
        elif path.endswith('/linked-preview'):
            options['queries'].append(query)
            result = options['auto'] if 'linked' not in query else dict(auto, chars=600 if 'mode' in query else 240)
        elif path.endswith('/linked-settings'):
            body = r.request.post_data_json or {}
            options['settings'].append(body)
            result = dict(default=True, off=body.get('off', False))
        elif path == '/api/agents/codex/send':
            options['sends'].append(r.request.post_data_json)
            result = dict(ok=True)
        r.fulfill(json=result)

    page.route('**/*', route)
    page.goto(ORIGIN + '/?console=1&embedded=1')
    page.locator('.console-conv-row').first.wait_for()

    def open_chat():
        page.evaluate('c => openConv(c)', rows[0])
        page.locator('#referenceChips .linked-chip').wait_for()

    try:
        yield page, options, open_chat
        assert not errors
    finally:
        page.close()


def menu(page):
    page.locator('#cvText').press('Alt+l')
    box = page.locator('#linkedMenu')
    expect(box).to_be_visible()
    return box


def send(page, options):
    field = page.locator('#cvText')
    field.fill('示例一')
    with page.expect_response(lambda r: urlsplit(r.url).path.endswith('/send')):
        field.press('Enter')
    return options['sends'][-1]


def test_chip_auto_on(linked):
    page, _, open_chat = linked
    open_chat()
    expect(page.locator('.linked-chip.is-on')).to_contain_text('附带挂靠 1 · 约 240 字')
    expect(page.locator('#cvBranchesPill')).to_have_text('挂靠 1')


def test_chip_off_and_hint(linked):
    page, options, open_chat = linked
    options['auto'].update(text=None, chars=0, auto_attach=False)
    open_chat()
    expect(page.locator('.linked-chip:not(.is-on)')).to_contain_text('附带挂靠 0/1')
    page.fill('#cvText', '帮我汇总一下')
    expect(page.locator('.linked-hint')).to_be_visible()
    page.fill('#cvText', '你好')
    expect(page.locator('.linked-hint')).to_be_hidden()


def test_menu_toggle_and_send(linked):
    page, options, open_chat = linked
    open_chat()
    box = menu(page)
    row = box.locator('.linked-row')
    for label in ['示例侧问', '侧问 · 空闲', '新进展']:
        expect(row).to_contain_text(label)
    row.locator('input').click()
    expect(page.locator('.linked-chip')).to_contain_text('附带挂靠 0/1')
    row.locator('input').click()
    box.get_by_label('把摘要正文放进消息').click()
    expect(box.locator('.linked-foot')).to_contain_text('600 字')
    assert any(q.get('linked') == ['claude:n1'] for q in options['queries'])
    assert any(q.get('mode') == ['digest'] for q in options['queries'])
    page.keyboard.press('Escape')
    with page.expect_response(lambda r: '/linked-preview?' in r.url and 'linked=' not in r.url and 'mode=' not in r.url):
        body = send(page, options)
    assert body['linked'] == [dict(app='claude', id='n1')]
    assert body['linked_mode'] == 'digest'
    assert not {'linked', 'mode'}.intersection(options['queries'][-1])


def test_none_sends_empty(linked):
    page, options, open_chat = linked
    open_chat()
    menu(page).get_by_role('button', name='不附带', exact=True).click()
    expect(page.locator('.linked-chip')).to_contain_text('附带挂靠 0/1')
    page.keyboard.press('Escape')
    assert send(page, options)['linked'] == []


def test_auto_send_has_no_field(linked):
    page, options, open_chat = linked
    open_chat()
    assert not {'linked', 'linked_mode'}.intersection(send(page, options))


def test_auto_setting(linked):
    page, options, open_chat = linked
    open_chat()
    with page.expect_response(lambda r: '/linked-settings' in r.url and r.request.method == 'POST'):
        menu(page).get_by_label('有新进展时自动附带（这条对话）').click()
    assert options['settings'][-1] == dict(app='codex', id='c1', off=True)


def test_peek_and_enter(linked):
    page, options, open_chat = linked
    open_chat()
    box = menu(page)
    box.get_by_text('看看 Codex 会收到什么 ›').click()
    expect(box.locator('pre:visible')).to_contain_text('1. 侧问「示例侧问」')
    box.locator('.linked-row input').press('Enter')
    expect(box).to_be_hidden()
    expect(page.locator('#cvText')).to_be_focused()
    assert not options['sends']


def test_menu_over_composer_and_enter_on_button(linked):
    page, options, open_chat = linked
    open_chat()
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    box = menu(page)
    page.mouse.move(5, 790)
    page.wait_for_timeout(300)
    rect = lambda s: page.locator(s).bounding_box()
    panel, chip, conv = rect('#linkedMenu .box'), rect('#referenceChips .linked-chip'), rect('#convView')
    assert conv['x'] <= panel['x'] <= chip['x']
    assert round(panel['width']) == 360
    assert rect('#linkedMenu .linked-foot button')['height'] < 30
    style = "s => getComputedStyle(document.querySelector(s))"
    assert page.evaluate(f"({style})('#linkedMenu .linked-peek').backgroundColor") == 'rgba(0, 0, 0, 0)'
    box.locator('.linked-peek').focus()
    page.keyboard.press('Enter')
    expect(box.locator('pre')).to_be_visible()
    expect(box).to_be_visible()
    fonts = page.evaluate("[...document.querySelectorAll('#linkedMenu .box, #linkedMenu pre')].map(n => getComputedStyle(n).fontFamily)")
    assert fonts[0] == fonts[1]
    assert not options['sends']

def test_topbar_checkbox(linked):
    page, _, open_chat = linked
    open_chat()
    page.click('#cvBranchesPill')
    box = page.locator('#consoleBranchesPopover')
    check = box.get_by_label('下一条消息附带 示例侧问')
    expect(check).to_be_checked()
    check.click()
    expect(page.locator('.linked-chip')).to_contain_text('附带挂靠 0/1')
    expect(box).to_be_visible()
    expect(box).to_contain_text('Alt+L 选下一条附带哪些')


def test_bubble_lines(linked):
    page, options, open_chat = linked
    options['messages'] = [dict(id='u1', role='user', text='示例一', teleply_context=[
        dict(kind='挂靠清单', version=1, body='1. 侧问「示例侧问」· Claude\n2. 分叉「示例分叉」· Codex\n（共 2 个）'),
        dict(kind='交回结论', version=1, body='示例结论')]), dict(id='u2', role='user', text='示例二')]
    open_chat()
    page.get_by_text('附带了 2 个挂靠的清单').click()
    expect(page.locator('.teleply-context-text:visible')).to_contain_text('2. 分叉「示例分叉」')
    expect(page.get_by_text('附带了侧问交回的结论 · 约 4 字')).to_be_visible()
    expect(page.locator('.bub.user').filter(has_text='示例二').locator('.teleply-context-line')).to_have_count(0)


def test_phone_unchanged(edge):
    page = edge.new_page(viewport={'width': 390, 'height': 844})
    try:
        scene = Scene(page)
        scene.open(console=False)
        assert page.evaluate('window.linkedUI === undefined')
        expect(page.locator('.linked-chip')).to_have_count(0)
        assert not scene.errors
    finally:
        page.close()
