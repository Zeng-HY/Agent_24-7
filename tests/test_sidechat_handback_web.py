import pytest
from playwright.sync_api import expect

from motion_check import fake_chat
from test_page_load import Scene
from test_reading_tools import edge


LABEL = '来自侧问 · Codex「示例侧问」的结论'
SMART = '交回智能摘要'
SELECT = '交回我选中的部分'


@pytest.fixture
def panel(edge):
    page = edge.new_page()
    scene = Scene(page)
    chat = dict(fake_chat('codex', 'side1'), title='示例侧问')
    state = dict(chat=chat, posts=[], fail=False)

    def handback(route):
        data = route.request.post_data_json
        state['posts'].append(data)
        if state['fail']:
            return route.fulfill(status=500, json={'error': '示例错误'})
        ref = dict(kind='handback', **data['from'], mode=data['mode'])
        if 'selection' in data:
            ref['selection'] = data['selection']
        route.fulfill(json=dict(label=LABEL, text='示例', chars=600, tokens_est=400, ref=ref))

    page.route('**/api/chat?app=codex&id=side1&**', lambda r: r.fulfill(json=chat))
    page.route('**/api/console/handback', handback)
    scene.open(console=True)
    scene.enter_chat()

    def start(parent=True):
        page.evaluate('''parent => consoleAuxUI.openSideChat({
            parentConv:parent?{...cur}:null, sideConv:{app:'codex',id:'side1',title:'示例侧问'}
        })''', parent)

    yield page, start, state
    page.close()
    assert scene.errors == []


def pick(page, label=SMART):
    page.locator('.cside-handback').click()
    page.get_by_role('menuitem', name=label).click()


def test_button_needs_a_reply(panel):
    page, start, state = panel
    messages = state['chat']['messages']
    state['chat']['messages'] = messages[:1]
    start()
    btn = page.locator('.cside-handback')
    expect(btn).to_be_disabled()
    state['chat']['messages'] = messages
    page.locator('.cside-head-btns').get_by_text('刷新').click()
    expect(btn).to_be_enabled()
    page.evaluate('() => {consoleAuxUI.closeAll(); closeConv(true);}')
    start(False)
    expect(page.locator('.cside-live-title')).to_be_visible()
    expect(btn).to_have_count(0)


def test_header_second_line(panel):
    page, start, _ = panel
    start()
    title = page.evaluate('cur.title')
    expect(page.locator('.cside-sub')).to_have_text(f'侧问 · 挂在『{title}』下')
    expect(page.locator('.cside-head-btns')).to_contain_text('在主区打开')
    expect(page.locator('.cside-head-btns')).not_to_contain_text('主窗打开')


def test_handback_smart_adds_chip(panel):
    page, start, state = panel
    start()
    page.locator('.cside-handback').click()
    expect(page.get_by_role('menuitem', name=SELECT)).to_have_count(0)
    first = page.get_by_role('menuitem', name=SMART)
    expect(first).to_be_focused()
    first.press('Enter')
    expect(page.locator('#referenceChips .reference-chip span')).to_have_text(LABEL+' · 约 600 字')
    assert state['posts'] == [{'from': {'app':'codex','id':'side1'}, 'to': {'app':'codex','id':'c6'}, 'mode':'smart'}]
    expect(page.locator('#cvText')).to_be_focused()
    expect(page.locator('#toast.show')).to_have_count(0)


def test_selection_mode(panel):
    page, start, state = panel
    start()
    row = page.locator('.cside-msgs .cside-user').last
    row.wait_for()
    row.evaluate('e=>getSelection().selectAllChildren(e)')
    selection = page.evaluate('getSelection().toString()')
    pick(page, SELECT)
    assert state['posts'][-1]['mode'] == 'selection'
    assert state['posts'][-1]['selection'] == selection


def test_ctrl_shift_enter(panel):
    page, start, _ = panel
    sends = []
    page.on('request', lambda r: sends.append(r) if r.url.endswith('/send') else None)
    start()
    expect(page.locator('.cside-handback')).to_be_enabled()
    field = page.locator('.cside-composer textarea')
    field.fill('示例')
    field.press('Control+Shift+Enter')
    item = page.get_by_role('menuitem', name=SMART)
    expect(item).to_be_focused()
    assert not sends
    item.press('Escape')
    with page.expect_response('**/api/agents/codex/send'):
        field.press('Enter')
    assert len(sends) == 1


def test_chip_sent_with_message(panel):
    page, start, _ = panel
    start()
    pick(page)
    field = page.locator('#cvText')
    field.fill('示例一')
    with page.expect_request('**/api/agents/codex/send') as req:
        field.press('Enter')
    ref, = req.value.post_data_json['references']
    assert (ref['kind'],ref['app'],ref['id'],ref['mode']) == ('handback','codex','side1','smart')


def test_limits_and_duplicates(panel):
    page, start, _ = panel
    start()
    pick(page)
    pick(page)
    expect(page.locator('#toast')).to_have_text('已经在草稿里')
    chips = page.locator('#referenceChips .reference-chip')
    expect(chips).to_have_count(1)
    for i in range(2, 5):
        ok = page.evaluate('''id=>referencesUI.addHandback(cur,{label:'结论',chars:600,
            ref:{kind:'handback',app:'codex',id,mode:'smart'}})''', str(i))
        assert ok == (i < 4)
    expect(chips).to_have_count(3)
    expect(page.locator('#toast')).to_have_text('一条消息最多带 3 条交回结论')


def test_failure_note(panel):
    page, start, state = panel
    state['fail'] = True
    start()
    pick(page)
    expect(page.locator('.cside-notice')).to_contain_text('交回没成功')
    expect(page.locator('#referenceChips .reference-chip')).to_have_count(0)
    expect(page.locator('#toast.show')).to_have_count(0)


def test_dark_button_and_compact_chip(panel):
    # theme.css paints dark-theme buttons #1e1e1e; the hand-back button stays filled,
    # and the chip's × keeps desktop size instead of the phone's 44px.
    page, start, _ = panel
    start()
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    want, got = page.evaluate('''() => {
        const probe = document.createElement('div');
        probe.style.background = 'var(--mono-pri)';
        document.querySelector('.cside').append(probe);
        const want = getComputedStyle(probe).backgroundColor;
        probe.remove();
        return [want, getComputedStyle(document.querySelector('.cside-handback')).backgroundColor];
    }''')
    assert want == got
    pick(page)
    chip = page.locator('#referenceChips .reference-chip[data-kind=handback]')
    expect(chip).to_be_visible()
    assert chip.locator('button').bounding_box()['height'] < 40
    assert chip.bounding_box()['height'] < 44


def test_question_shows_carried_background(panel):
    page, start, state = panel
    state['chat']['messages'][-2]['teleply_context'] = [dict(kind='侧边提问', version=1, body='示例背景\n第二行')]
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    start()
    row = page.locator('.cside-user').filter(has_text='第 12 个问题')
    line = row.locator('.teleply-context-line')
    expect(line).to_have_text('附带了主对话的背景 · 约 8 字')
    page.mouse.move(5, 700)
    assert line.evaluate('n => getComputedStyle(n).backgroundColor') == 'rgba(0, 0, 0, 0)'
    expect(row.locator('.teleply-context-text')).to_be_hidden()
    line.click()
    expect(row.locator('.teleply-context-text')).to_contain_text('第二行')
    expect(page.locator('.cside-user .teleply-context-line')).to_have_count(1)
