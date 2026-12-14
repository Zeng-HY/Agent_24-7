from urllib.parse import urlsplit

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


def item(i):
    return dict(kind='chat', app='codex', id=f'sample-{i}', title=f'示例{i}', updated=0,
                tier=1 if i < 7 else 2 if i == 7 else 4,
                relation='child' if i < 7 else 'parent' if i == 7 else 'other',
                rel_kind='side_chat', digest_chars=900)


@pytest.fixture
def picker(edge, request):
    page = edge.new_page()
    scene = Scene(page)
    phone = request.node.name == 'test_phone_flat_list'
    rows = [item(i) for i in range(9)]
    data = dict(items=rows, tiers=[dict(tier=i, count=n) for i, n in enumerate([7, 1, 0, 1], 1)])
    page.route('**/api/composer/references?**', lambda r: r.fulfill(json=data))
    page.route('**/api/console/digest?**', lambda r: r.fulfill(json=dict(
        text='目标：示例', chars=38000 if 'mode=full' in r.request.url else 900)))
    commands = [('compact', '压缩上下文', '把较早的对话压成摘要，腾出上下文；后面可写要保留的重点'),
                ('init', '生成 CLAUDE.md', '读一遍这个项目，写一份给 Claude 看的说明'),
                ('review', '审查改动', '审查当前的代码改动'), ('security-review', '安全审查', '检查当前改动里的安全问题'),
                ('deploy', '', '上线 到测试环境')]
    page.route('**/api/composer/commands?**', lambda r: r.fulfill(json=dict(items=[
        dict(name=n, text='/'+n, title=t, detail=d, input='要保留的重点' if n == 'compact' else '',
             scope='个人命令' if n == 'deploy' else '内置命令') for n, t, d in commands])))
    try:
        scene.open(console=not phone)
        if phone:
            page.evaluate("openConv({app:'claude',id:'c1',title:'示例对话'})")
        else:
            scene.enter_chat()
        yield page
        assert scene.errors == []
    finally:
        page.close()


def show(p, text='@', selector='#cvText'):
    field = p.locator(selector)
    field.fill(text)
    p.locator('.reference-row').first.wait_for()
    return field


def snapshot(p):
    return p.evaluate('referencesUI.snapshot()')


def test_tiers_more_and_preview(picker):
    p = picker
    with p.expect_request('**/api/console/digest?**cache_only=1'):
        field = show(p)
    expect(p.locator('.reference-tier')).to_have_text(['挂靠在这条对话下', '上级和同级', '其他对话'])
    expect(p.locator('.reference-row')).to_have_count(7)
    expect(p.locator('.reference-more')).to_have_text('还有 2 条 ›')
    first = p.locator('.reference-row').first
    expect(first).to_have_attribute('aria-selected', 'true')
    expect(first.locator('.reference-row-tag')).to_have_text('侧问')
    field.press('ArrowRight')
    expect(p.locator('.reference-row')).to_have_count(9)
    expect(p.locator('.reference-more')).to_have_count(0)
    expect(p.locator('.reference-preview')).to_contain_text('目标：示例')
    expect(p.locator('.reference-preview')).to_contain_text('摘要约 900 字')


def test_tab_full_then_enter(picker):
    p = picker
    field = show(p)
    field.press('Tab')
    expect(p.locator('.reference-row-carry')).to_have_text('全文 ⇥')
    with p.expect_request('**/api/console/digest?**mode=full'):
        field.press('Enter')
    expect(field).to_have_value('')
    expect(p.locator('.reference-chip-main')).to_contain_text('[Codex] 示例0 · 全文 约 38k 字，很长，建议用摘要')
    expect(p.locator('.reference-total')).to_have_text('引用约 38k 字')
    assert snapshot(p)[0]['carry'] == 'full'


def test_enter_picks_without_sending(picker):
    sends = []
    picker.on('request', lambda r: sends.append(r.url) if urlsplit(r.url).path.endswith('/send') else None)
    show(picker).press('Enter')
    picker.wait_for_timeout(500)
    assert not sends
    assert len(snapshot(picker)) == 1


def test_enter_sends_when_no_rows(picker):
    picker.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(items=[])))
    field = picker.locator('#cvText')
    field.fill('@zzz')
    picker.wait_for_timeout(400)
    expect(picker.locator('#referenceSuggestions')).to_be_hidden()
    with picker.expect_request('**/api/agents/codex/send'):
        field.press('Enter')


def test_shift_enter_newline(picker):
    field = show(picker)
    field.press('Shift+Enter')
    assert '\n' in field.input_value()
    assert not snapshot(picker)


def test_esc_closes_keeps_text(picker):
    field = show(picker, '@示例')
    field.press('Escape')
    expect(field).to_have_value('@示例')
    picker.wait_for_timeout(400)
    expect(picker.locator('#referenceSuggestions')).to_be_hidden()


def test_three_chat_limit(picker):
    picker.evaluate('rows=>referencesUI.restore(cur, rows)', [item(i) for i in range(10, 13)])
    field = show(picker)
    first = picker.locator('.reference-row').first
    expect(first).to_have_attribute('aria-disabled', 'true')
    expect(first).to_contain_text('最多 3 条')
    field.press('Enter')
    assert len(snapshot(picker)) == 3


def test_checked_row(picker):
    picker.evaluate('r=>referencesUI.restore(cur,[r])', item(0))
    field = show(picker)
    expect(picker.locator('.reference-row').first).to_contain_text('✓')
    field.press('ArrowUp')
    field.press('Enter')
    assert len(snapshot(picker)) == 1


def test_slash_sections(picker):
    field = show(picker, '/')
    expect(picker.locator('.reference-tier')).to_have_text(['遥应', 'Codex 的命令和技能'])
    for name in ['side', 'quote', 'split', 'new', 'compact']:
        expect(picker.locator('.reference-list')).to_contain_text('/'+name)
    field.fill('/quo')
    expect(picker.locator('.reference-row')).to_have_count(1)
    expect(picker.locator('.reference-row')).to_contain_text('/quote')
    with picker.expect_request('**/api/composer/references?**'):
        field.press('Enter')
    expect(field).to_have_value('@')


def test_slash_agent_command_inserts(picker):
    field = show(picker, '/comp')
    field.press('Enter')
    expect(field).to_have_value('/compact ')


def test_plus_menu_inserts_at(picker):
    with picker.expect_request('**/api/composer/references?**'):
        picker.eval_on_selector('#attachmentMenu [data-reference-kind=chat]', 'b=>b.click()')
    expect(picker.locator('#cvText')).to_have_value('@')
    expect(picker.locator('#referencePicker')).to_be_hidden()


def test_attach_second_input(picker):
    picker.evaluate("""() => {
      const t=document.body.appendChild(document.createElement('textarea'));
      t.id='extra';t.style='position:fixed;top:80%;z-index:5000';
      window.ctl=referencesUI.attach(t,{owner:()=>({app:'codex',id:'c7'})});
    }""")
    with picker.expect_request('**/api/composer/references?**id=c7**'):
        field = show(picker, selector='#extra')
    field.press('Enter')
    expect(picker.locator('.reference-chips:has(+ #extra) .reference-chip')).to_have_count(1)
    assert len(picker.evaluate('ctl.snapshot()')) == 1
    assert not snapshot(picker)


def test_carry_menu_keyboard(picker):
    show(picker).press('Enter')
    button = picker.locator('.reference-chip-main')
    button.press('Space')
    menu = picker.locator('#referenceCarryMenu')
    expect(menu).to_be_visible()
    expect(menu.locator('[aria-checked=true]')).to_contain_text('智能摘要（默认）')
    picker.keyboard.press('ArrowUp')
    picker.keyboard.press('Enter')
    expect(button).to_contain_text('只给位置 约 60 字')
    expect(button).to_be_focused()
    assert snapshot(picker)[0]['carry'] == 'position'


def test_phone_flat_list(picker):
    show(picker)
    expect(picker.locator('.reference-tier')).to_have_count(0)
    expect(picker.locator('.reference-list [role=option]').first).to_be_visible()
    picker.eval_on_selector('#attachmentMenu [data-reference-kind=chat]', 'b=>b.click()')
    expect(picker.locator('#referencePicker')).to_be_visible()


def test_add_chat_from_sidebar(picker):
    p = picker
    add = "item => referencesUI.addChat(cur, item)"
    assert p.evaluate(add, dict(app='codex', id='sample-3', title='示例3', folder='demo')) is True
    chip = p.locator('#referenceChips .reference-chip-main')
    expect(chip).to_have_count(1)
    expect(chip).to_contain_text('示例3')
    expect(chip).to_contain_text('约 900 字')
    assert p.evaluate(add, dict(app='codex', id='sample-3', title='示例3')) is False
    assert p.evaluate("() => referencesUI.addChat(cur, {...cur})") is False
    assert p.evaluate(add, dict(app='codex', id='sample-4', title='示例4')) is True
    assert p.evaluate(add, dict(app='codex', id='sample-5', title='示例5')) is True
    assert p.evaluate(add, dict(app='codex', id='sample-6', title='示例6')) is False
    assert [[v['kind'], v['id'], v['carry']] for v in snapshot(p)] == [
        ['chat', 'sample-3', 'smart'], ['chat', 'sample-4', 'smart'], ['chat', 'sample-5', 'smart']]
