from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_sidebar_shell_web import chats
from test_web_antigravity import ORIGIN, render_page, serve_static
from test_reading_tools import edge


@pytest.fixture
def panel(edge):
    items = chats([('codex', 'idle'), ('claude', 'idle')])
    items[0].update(id='c1')
    apps = ['codex', 'claude']
    machine = dict(name='示例设备', apps=apps, agents=registry.manifests_for(apps), voice=False)
    page = edge.new_page(viewport={'width': 1280, 'height': 800})
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    calls = []

    def handle(route):
        url = urlsplit(route.request.url)
        path = url.path
        if path == '/':
            return route.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
        if serve_static(route, path):
            return
        if path == '/api/chats':
            app = parse_qs(url.query).get('app', ['all'])[0]
            rows = [s for s in items if app in ('all', s['app'])]
            return route.fulfill(json=dict(items=rows, total=len(rows)))
        if path == '/api/chat':
            chat_id = parse_qs(url.query)['id'][0]
            if chat_id == 's1':
                return route.fulfill(json=dict(id='s1', app=calls[-1]['app'], title='示例侧问', messages=[]))
            return route.fulfill(json=dict(next(s for s in items if s['id'] == chat_id), messages=[]))
        if path == '/api/console/digest':
            return route.fulfill(json=dict(mode='smart', text='示例', chars=900))
        if path == '/api/console/sidechat/create':
            calls.append(route.request.post_data_json)
            created = dict(ok=True, app=calls[-1]['app'], id='s1', title='示例侧问')
            if calls[-1].get('carry') in ('smart', 'full'):
                created['carry'] = dict(mode=calls[-1]['carry'], chars=900)
            return route.fulfill(json=created)
        route.fulfill(json=dict(items=[], ok=True, running=False))

    page.route('**/*', handle)
    page.goto(ORIGIN + '/?console=1&embedded=1')
    page.locator('.console-conv-row').first.wait_for()
    page.evaluate('c => openConv(c)', items[0])

    def launch(quote=''):
        page.evaluate('q => consoleAuxUI.openSideChat({parentConv:{...cur}, forceNew:true, quoteText:q})', quote)
        return page.locator('.cside-launch-card:visible').last

    try:
        yield page, calls, launch
        assert errors == []
    finally:
        page.close()


def test_carry_default_smart(panel):
    page, _, launch = panel
    card = launch()
    card.get_by_role('button', name='Claude').click()
    expect(card.get_by_text('带入主对话')).to_be_visible()
    expect(card.get_by_role('button', name='智能摘要')).to_have_attribute('aria-pressed', 'true')
    expect(card.locator('.cside-carry-size')).to_have_text('约 900 字')
    expect(card.locator('.cside-mode-hint')).to_contain_text('别家助手能接上前面在做什么')


def submit(page):
    field = page.locator('.cside-composer textarea:visible').last
    field.fill('示例问题')
    with page.expect_response('**/api/console/sidechat/create'):
        field.press('Enter')


def test_create_sends_carry(panel):
    page, calls, launch = panel
    card = launch()
    card.get_by_role('button', name='Claude').click()
    card.get_by_role('button', name='全文').click()
    expect(card.locator('.cside-carry-size')).to_have_text('较长，最多 1.2 万字')
    submit(page)
    assert calls[-1]['carry'] == 'full' and calls[-1]['app'] == 'claude'
    expect(page.locator('#toast')).not_to_contain_text('没读到主对话摘要')


def test_fork_hides_carry(panel):
    page, calls, launch = panel
    card = launch()
    card.get_by_role('button', name='Codex').click()
    card.get_by_role('button', name='⑂ 继承前文分叉').click()
    expect(card.locator('.cside-carry')).to_be_hidden()
    submit(page)
    assert 'carry' not in calls[-1] and calls[-1]['mode'] == 'fork'
    card = launch()
    card.get_by_role('button', name='Codex').click()
    card.get_by_role('button', name='💬 侧边提问').click()
    expect(card.locator('.cside-carry')).to_be_visible()


def test_selection_label(panel):
    _, _, launch = panel
    card = launch('示例片段')
    first = card.locator('.cside-carry button').first
    expect(first).to_have_text('只带选中的文字')
    first.click()
    expect(card.locator('.cside-carry-size')).to_have_text('约 4 字')
    expect(launch().locator('.cside-carry button').first).to_have_text('只带标题')


def test_says_when_background_missing(panel):
    page, calls, launch = panel

    def bare(route):
        calls.append(route.request.post_data_json)
        route.fulfill(json=dict(ok=True, app='claude', id='s1', title='示例侧问'))

    page.route('**/api/console/sidechat/create', bare)
    card = launch()
    card.get_by_role('button', name='Claude').click()
    submit(page)
    assert calls[-1]['carry'] == 'smart'
    expect(page.locator('#toast')).to_contain_text('没读到主对话摘要，这次只带了标题')
