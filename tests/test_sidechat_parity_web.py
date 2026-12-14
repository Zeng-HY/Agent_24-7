from playwright.sync_api import expect

from test_sidechat_carry_web import edge, panel, submit


def claude(page):
    page.evaluate("""consoleAuxUI.openSideChat({
        parentConv:{...convItems.find(c=>c.app==='claude')}, forceNew:true})""")
    card = page.locator('.cside-launch-card:visible').last
    card.get_by_role('button', name='Claude').click()
    card.get_by_role('button', name='💬 侧边提问').click()
    return card


def test_claude_parent_shows_carry(panel):
    page, calls, _ = panel
    card = claude(page)
    expect(card.locator('.cside-carry')).to_be_visible()
    expect(card.get_by_role('button', name='智能摘要')).to_have_attribute('aria-pressed', 'true')
    expect(card.locator('.cside-mode-hint')).to_contain_text('侧问能接上前面在做什么')
    submit(page)
    assert calls[-1]['carry'] == 'smart' and calls[-1]['mode'] == 'side_chat'


def test_claude_fork_hides_carry(panel):
    page, calls, _ = panel
    card = claude(page)
    card.get_by_role('button', name='⑂ 继承前文分叉').click()
    expect(card.locator('.cside-carry')).to_be_hidden()
    expect(card.locator('.cside-mode-hint')).to_contain_text('继承主对话完整前文')
    expect(page.locator('body')).not_to_contain_text('本来就看得到前文')
    submit(page)
    assert 'carry' not in calls[-1]


def test_add_always_there(panel):
    page, _, _ = panel
    card = claude(page)
    add = page.locator('#consoleAuxPane .cside-add')
    expect(add).to_be_visible()
    expect(add).to_be_enabled()
    card.get_by_role('button', name='⑂ 继承前文分叉').click()
    expect(add).to_be_visible()
    expect(add).to_be_disabled()


def test_claude_first_message_images(panel):
    page, calls, _ = panel
    page.route('**/api/chat/new/draft', lambda route: route.fulfill(json={'request_id': 'a'*32}))
    page.route('**/api/codex/upload*', lambda route: route.fulfill(json={'id': 'b'*32}))
    claude(page)
    page.locator('.cside-composer input[type=file]').set_input_files('static/tray-online.png')
    expect(page.locator('.cside-photo')).to_have_count(1)
    submit(page)
    assert calls[-1]['draft_id'] == 'a'*32 and calls[-1]['attachments'] == ['b'*32]


def style(page, selector, prop):
    return page.locator(selector).first.evaluate('(el, prop)=>getComputedStyle(el)[prop]', prop)


def test_round_send_in_aux_pane(panel):
    page, _, launch = panel
    launch()
    page.locator('#consoleAuxPane textarea').fill('示例')
    selector = '#consoleAuxPane .cside-send'
    send = page.locator(selector)
    assert 'cside-round' in send.get_attribute('class').split()
    expect(send.locator('svg')).to_have_count(1)
    expect(send).to_have_attribute('aria-label', '发送')
    expect(send).to_have_css('width', '34px')
    expect(send).to_have_css('height', '34px')
    expect(send).to_have_css('background-color', style(page, '#cvBtn', 'backgroundColor'))


def check_box(page):
    for prop in ('backgroundColor', 'borderTopLeftRadius', 'borderTopWidth'):
        assert style(page, '#consoleAuxPane .cside-composer', prop) == style(page, '#convView .cv-row', prop)
    expect(page.locator('#consoleAuxPane textarea')).to_have_css('border-top-width', '0px')
    expect(page.locator('#consoleAuxPane .cside-add')).to_have_css('background-color', 'rgba(0, 0, 0, 0)')


def test_aux_box_matches_main(panel):
    page, _, launch = panel
    launch()
    check_box(page)


def test_aux_dark(panel):
    page, _, launch = panel
    launch()
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    check_box(page)
    for picker in page.locator('#consoleAuxPane .cside-picker-btn').all():
        expect(picker).to_have_css('background-color', 'rgba(0, 0, 0, 0)')


def test_side_meter_in_aux_pane(panel):
    page, _, _ = panel
    page.route('**/api/agents/claude/usage*', lambda route: route.fulfill(json=dict(
        available=True, windows=[dict(kind='weekly', name='本周', used_percent=19, active=True)])))
    page.route('**/api/chat?*id=s1*', lambda route: route.fulfill(json=dict(
        id='s1', app='claude', messages=[], runtime=dict(context_state='available', percent=12))))
    claude(page)
    submit(page)
    meter = page.locator('#consoleAuxPane .cside-actions > .usage-meter')
    expect(meter).to_be_visible()
    expect(meter.locator('.usage-ctx')).to_have_text('12%')
    expect(meter.locator('.usage-quota')).to_have_text('本周 19%')
    expect(page.locator('#usageMeter')).to_have_count(1)
    assert page.evaluate("usageMeter === window.usageMeter && document.querySelector('#usageMeter').parentNode === cvBtn.parentNode")
