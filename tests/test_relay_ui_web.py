from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_sidebar_shell_web import chats
from test_web_antigravity import ORIGIN, render_page, serve_static
from test_reading_tools import edge


@pytest.fixture
def relay(edge):
    items = chats([('codex', 'idle'), ('claude', 'idle')])
    items[1].update(id='n1', title='示例接力')
    apps = ['codex', 'claude']
    machine = dict(name='示例设备', apps=apps, agents=registry.manifests_for(apps), voice=False)
    page = edge.new_page(viewport={'width': 1280, 'height': 800})
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    calls = []
    options = dict(state='creating', segments=items)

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
            return route.fulfill(json=dict(next(s for s in items if s['id'] == chat_id), messages=[]))
        if path not in ['/api/console/chain', '/api/console/relay', '/api/console/relay/back',
                        '/api/agents/codex/send', '/api/agents/claude/send']:
            return route.fulfill(json=dict(items=[], ok=True, running=False))
        body = route.request.post_data_json
        if body is not None:
            calls.append((path, body))
        if path.endswith('/chain'):
            segments = [dict(s) for s in options['segments']]
            if len(segments) > 1:
                segments[1]['handoff'] = dict(chars=1400, text='交接原文')
            result = dict(chain_id='demo', segments=segments, pending=[])
        elif body and body.get('dry_run'):
            result = dict(carry=body.get('carry'), text='[遥应·接力交接 v1]…',
                          chars=1400, folder=r'D:\Work\demo', projectless=False)
        elif path.endswith('/back'):
            result = dict(ok=True, text='示例进展')
        elif path.endswith('/send'):
            result = dict(ok=True)
        elif body:
            if options['state'] == 'failed':
                return route.fulfill(status=400, json=dict(error='示例错误'))
            result = dict(ok=True, state=options['state'], request_id=body['request_id'])
        else:
            result = dict(ok=True, state='done', new=items[1])
        route.fulfill(json=result)

    page.route('**/*', handle)
    page.goto(ORIGIN + '/?console=1&embedded=1')
    page.locator('.console-conv-row').first.wait_for()

    def open_chat(i=0, running=False):
        items[i]['status'] = 'running' if running else 'idle'
        page.evaluate('c => openConv(c)', items[i])
        expect(page.locator('#relayStrip')).to_be_visible()

    try:
        yield page, calls, options, open_chat
        assert not errors
    finally:
        page.close()


def card(page):
    page.click('#cvAgentSwitch')
    page.get_by_text('换成 Claude 接着做', exact=True).click()
    return page.locator('#relayCard')


def submissions(calls):
    return [body for path, body in calls if path.endswith('/relay') and not body.get('dry_run')]


def test_menu_lists_relay_targets(relay):
    page, _, _, open_chat = relay
    open_chat()
    page.click('#cvAgentSwitch')
    menu = page.locator('#agentSwitchMenu')
    expect(menu).to_contain_text('换成 Claude 接着做')
    expect(menu).not_to_contain_text('换成 Codex 接着做')
    expect(menu).not_to_contain_text('用 Codex 新建对话')
    expect(menu).to_contain_text('只换模型？用输入框里的模型菜单')


def test_card_preview_and_carry(relay):
    page, calls, _, open_chat = relay
    open_chat()
    box = card(page)
    for label in ['交给 Claude 接着做', '约 1.4k 字', 'demo']:
        expect(box).to_contain_text(label)
    box.get_by_text('全文', exact=True).click()
    expect(box).to_contain_text('约 1.4k 字')
    assert calls[-1][1]['carry'] == 'full'


def test_enter_submits_and_opens_new(relay):
    page, calls, _, open_chat = relay
    open_chat()
    box = card(page)
    page.fill('#cvText', '示例一')
    page.press('#cvText', 'Enter')
    page.wait_for_function("cur.app === 'claude' && cur.id === 'n1'")
    body, = submissions(calls)
    assert body['first_text'] == '示例一' and body['carry'] == 'smart'
    assert body['request_id'] and 'when_running' not in body
    expect(box).to_be_hidden()


def test_running_offers_wait(relay):
    page, calls, options, open_chat = relay
    options['state'] = 'waiting'
    open_chat(running=True)
    box = card(page)
    expect(box.get_by_text('等它跑完再交接')).to_have_attribute('aria-pressed', 'true')
    expect(box.get_by_text('同时进行')).to_be_visible()
    page.press('#cvText', 'Enter')
    expect(box).to_contain_text('跑完就交接')
    expect(box.get_by_text('放到后台')).to_be_enabled()
    assert submissions(calls)[0]['when_running'] == 'wait'


def test_esc_cancels(relay):
    page, calls, _, open_chat = relay
    open_chat()
    page.fill('#cvText', '草稿')
    box = card(page)
    page.keyboard.press('Escape')
    expect(box).to_be_hidden()
    expect(page.locator('#cvText')).to_have_value('草稿')
    assert not submissions(calls)


def test_failure_stays_in_card(relay):
    page, _, options, open_chat = relay
    open_chat()
    options['state'] = 'failed'
    box = card(page)
    page.fill('#cvText', '草稿')
    page.press('#cvText', 'Enter')
    expect(box).to_contain_text('交接没成功：示例错误')
    expect(page.locator('#toast.show')).to_have_count(0)
    expect(page.locator('#cvText')).to_have_value('草稿')


def test_strip_on_both_ends(relay):
    page, _, options, open_chat = relay
    open_chat(1)
    strip = page.locator('#relayStrip')
    expect(strip).to_contain_text('接力自 Codex')
    expect(strip).to_contain_text('交接 1.4k 字')
    strip.get_by_text('查看交接内容', exact=False).click()
    expect(strip.get_by_text('交接原文')).to_be_visible()
    strip.get_by_text('打开原对话').click()
    expect(strip).to_contain_text('已交给 Claude 接着做')
    options['segments'] = options['segments'][:1]
    page.evaluate('relayUI.onOpen(cur)')
    expect(strip).to_be_hidden()


def test_back_flow(relay):
    page, calls, _, open_chat = relay
    open_chat(1)
    page.click('#cvAgentSwitch')
    first = page.locator('#agentSwitchMenu button.agent-switch-item').first
    expect(first).to_contain_text('回到 Codex 原对话接着做')
    first.click()
    with page.expect_request(lambda r: urlsplit(r.url).path.endswith('/codex/send')):
        page.press('#cvText', 'Enter')
    assert page.evaluate('cur.id') == '0'
    assert any(path.endswith('/back') and body.get('request_id') for path, body in calls)
    assert '示例进展' in str([body for path, body in calls if path.endswith('/send')])


def test_slash_switch(relay):
    page, _, _, open_chat = relay
    open_chat()
    page.fill('#cvText', '/')
    page.get_by_role('option').filter(has_text='换助手接着做').click()
    expect(page.locator('#agentSwitchMenu')).to_be_visible()


def test_card_keys_and_column(relay):
    # The caret lands in the main input; typing then Enter hands over. Enter on a focused
    # option picks that option instead. The card sits in the composer's column.
    page, calls, _, open_chat = relay
    open_chat()
    box = card(page)
    expect(page.locator('#cvText')).to_be_focused()
    page.keyboard.type('示例二')
    expect(page.locator('#cvText')).to_have_value('示例二')
    full = box.get_by_text('全文', exact=True)
    full.focus()
    page.keyboard.press('Enter')
    expect(full).to_have_attribute('aria-pressed', 'true')
    assert not submissions(calls)
    card_box = box.bounding_box()
    row_box = page.locator('#convView .cv-row').bounding_box()
    assert abs(card_box['x'] - row_box['x']) <= 1 and abs(card_box['width'] - row_box['width']) <= 1
    page.press('#cvText', 'Enter')
    page.wait_for_function("cur.app === 'claude' && cur.id === 'n1'")
    body, = submissions(calls)
    assert body['first_text'] == '示例二' and body['carry'] == 'full'
