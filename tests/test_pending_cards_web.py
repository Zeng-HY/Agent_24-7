import re
from pathlib import Path

import pytest
from playwright.sync_api import expect

from motion_check import fake_chat
from test_page_load import Scene
from test_reading_tools import edge


def approval():
    labels = ['允许这一次', '本对话里这条都允许', '拒绝']
    options = [dict(key=str(i), label=v, remembers=i == 2) for i, v in enumerate(labels, 1)]
    return dict(id='approval', title='Codex 请求批准', kind='approval', body='运行测试',
                questions=[dict(id='choice', options=options)])


@pytest.fixture
def ui(edge):
    page = edge.new_page()
    scene = Scene(page)
    posts = []
    states = []
    field = page.locator('#cvText')

    def start(cards=None, console=True, error=None):
        def state(route):
            states.append(route.request.url)
            route.fulfill(json=dict(available=True, pending=cards or [approval()],
                                    questions=[dict(id='native', status='pending', questions=[
                                        dict(id='choice', question='请选择', options=[])])]))
        def post(route):
            assert route.request.method == 'POST'
            posts.append(route.request.post_data_json)
            route.fulfill(status=409 if error else 200, json={'error': error} if error else {})
        page.route('**/api/codex/state?**', state)
        page.route('**/api/agents/codex/answer', post)
        page.route('**/api/agents/codex/open', post)
        scene.open(console=console)
        scene.enter_chat()
        page.locator('.pc-card' if console else '.codex-ask').wait_for()

    yield page, start, field, posts, states, scene
    page.close()
    assert scene.errors == []


def test_card_digit_answers(ui):
    p, start, field, posts, *_ = ui
    start()
    field.press('1')
    expect(p.locator('.pc-foot')).to_contain_text('已提交')
    assert posts[0]['id'] == 'c6' and posts[0]['pending_id'] == 'approval'
    assert posts[0]['option_key'] == '1' and re.fullmatch('[a-f0-9]{32}', posts[0]['request_id'])
    assert not p.locator('#cvOpts .codex-ask').count()


def test_remembers_needs_enter(ui):
    p, start, field, posts, _, scene = ui
    start()
    field.press('2')
    p.wait_for_timeout(300)
    assert not posts
    expect(p.locator('.pc-option').nth(1)).to_contain_text('再按 Enter 确认')
    field.press('Enter')
    p.wait_for_timeout(500)
    assert posts[0]['option_key'] == '2'
    assert not any(url.path.endswith('/send') for url, _ in scene.requests)


def test_alt_digit_with_text(ui):
    p, start, field, posts, *_ = ui
    start()
    field.fill('abc')
    field.press('1')
    assert field.input_value() == 'abc1' and not posts
    field.press('Alt+1')
    expect(p.locator('.pc-foot')).to_contain_text('已提交')
    assert posts[0]['option_key'] == '1'


def test_esc_collapses(ui):
    p, start, field, posts, *_ = ui
    start()
    field.press('Escape')
    line = p.locator('.pc-collapsed')
    expect(line).to_contain_text('Codex 在等你批准 · 展开')
    field.press('1')
    assert not posts
    line.click()
    expect(p.locator('.pc-card')).to_be_visible()


def test_two_cards(ui):
    p, start, field, *_ = ui
    start([approval(), dict(approval(), id='second', title='第二张')])
    expect(p.locator('.pc-count')).to_have_text('1/2 ›')
    field.press('Alt+ArrowRight')
    expect(p.locator('.pc-count')).to_have_text('2/2 ›')
    expect(p.locator('.pc-title')).to_have_text('第二张')


def test_multi_select(ui):
    p, start, field, posts, *_ = ui
    card = dict(approval(), kind='question')
    card['questions'][0]['multi'] = True
    start([card])
    field.press('1')
    field.press('3')
    assert p.locator('.pc-check').all_text_contents() == ['☑', '☐', '☑']
    field.press('Enter')
    expect(p.locator('.pc-foot')).to_contain_text('已提交')
    assert posts[0]['option_keys'] == ['1', '3']


def test_free_text(ui):
    p, start, field, posts, _, scene = ui
    card = dict(approval(), kind='question', free_text_where='here')
    card['questions'][0]['options'].pop()
    card['questions'][0]['allow_free_text'] = True
    start([card])
    expect(p.locator('.pc-option').nth(2)).to_contain_text('自己写…')
    field.press('3')
    expect(field).to_have_attribute('placeholder', '写给 Codex 的回答，Enter 提交')
    field.fill('hello')
    field.press('Enter')
    expect(field).to_have_value('')
    assert posts[0]['option_keys'] == [] and posts[0]['text'] == 'hello'
    assert not any(url.path.endswith('/send') for url, _ in scene.requests)


def test_vendor_only(ui):
    p, start, _, posts, *_ = ui
    start([dict(approval(), answerable=False)])
    expect(p.locator('.pc-option')).to_have_text(['在 Codex 里处理 ↗'])
    with p.expect_request('**/api/agents/codex/open'):
        p.locator('.pc-vendor').click()
    assert posts == [{'id': 'c6'}]


def test_answer_error(ui):
    p, start, field, *_ = ui
    message = '这张卡片已经变了，请看最新的再答'
    start(error=message)
    with p.expect_request('**/api/codex/state?**'):
        field.press('1')
    expect(p.locator('.pc-error')).to_have_text(message)


def test_picker_open_wins(ui):
    p, start, field, posts, *_ = ui
    start()
    field.press('2')
    p.evaluate("document.getElementById('referenceSuggestions').hidden=false")
    field.press('Enter')
    p.wait_for_timeout(300)
    assert not posts


def test_step_bar(ui):
    p, start, *_ = ui
    chat = fake_chat('codex', 'c6')
    chat.update(status='running', checklist=dict(items=[dict(text=t, status=s) for t, s in
                zip(['读代码', '改 static/console-input.js', '跑测试'], ['completed', 'in_progress', 'pending'])]))
    p.route('**/api/chat?**', lambda r: r.fulfill(json=chat))
    start()
    bar = p.locator('#cvSteps')
    expect(bar).to_contain_text('步骤 1/3 · 正在：改 static/console-input.js')
    bar.locator('button').click()
    assert [s[0] for s in bar.locator('li').all_text_contents()] == ['✓', '●', '○']
    chat['checklist'] = None
    p.evaluate('loadConv(true)')
    expect(bar).to_be_hidden()


def test_phone_unchanged(ui):
    p, start, *_ = ui
    start(console=False)
    assert not p.locator('#pendingCards').count()
    expect(p.locator('.codex-ask')).to_be_visible()


def test_hooks_present():
    static = Path(__file__).resolve().parents[1] / 'static'
    for app in ['claude', 'codex', 'deepseek', 'generic']:
        name = 'paint(me,' if app == 'generic' else 'renderAsk(me,'
        fn = (static / f'{app}-ui.js').read_text('utf8').split('function ' + name)[1].split('function ')[0]
        assert 'pendingCardsUI' in fn


def test_claude_repaints_when_only_pending_changes():
    # Claude skips renderAsk when nothing it compares has changed; a new or answered card must count (12-14 U2-C glue).
    source = (Path(__file__).resolve().parents[1] / 'static' / 'claude-ui.js').read_text('utf8')
    sig = source.split('const sig=JSON.stringify([')[1].split(']')[0]
    assert 'data.pending' in sig
