from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_page_load import Scene
from test_reading_tools import edge
from test_web_antigravity import ORIGIN, render_page, serve_static


@pytest.fixture
def scene(edge):
    page = edge.new_page()
    scene = Scene(page)
    scene.saved = {}
    scene.posts = []

    def device(route):
        if route.request.method == 'POST':
            scene.posts.append(route.request.post_data_json)
        route.fulfill(json={'layout': scene.saved})

    page.route('**/api/console/layout/device*', device)
    try:
        yield scene
        assert not scene.errors
    finally:
        page.close()


@pytest.fixture
def page(scene):
    scene.open(console=True)
    return scene.page


def menu(page):
    page.locator('#consoleViewMoreBtn').click()
    return page.locator('#monoViewMenu')


def choose(page, label):
    menu(page).get_by_role('button', name=label, exact=True).click()


def test_top_row_more_button(page):
    expect(page.locator('.console-head-actions #consoleViewMoreBtn')).to_be_visible()
    for selector in ['#consoleNewGroupBtn', '.console-view-bar', '.list-display', '#consoleAgentStrip']:
        expect(page.locator(selector)).to_be_hidden()
    expect(page.locator('.mono-filter')).to_have_count(0)


def test_view_menu_items_and_switch(page):
    box = menu(page)
    assert box.locator('.console-menu-head, .menu-label').all_text_contents() == [
        '视图', '按分组看', '按文件夹看', '显示摘要行', '本地短标题', '紧凑行高', '新建分组…', '全部折叠', '列表排序和筛选…']
    for button in box.locator('button').all():
        expect(button.locator('.tp-ico')).to_have_count(1)
    expect(box.get_by_text('按分组看').locator('..')).to_have_attribute('aria-pressed', 'false')
    box.get_by_text('按文件夹看').click()
    expect(page.locator('.console-project-host')).to_be_visible()
    assert page.evaluate('localStorage.lbr_console_sidebar_view') == 'projects'


def test_collapse_all_shows_when_available(page):
    page.evaluate('window.consoleUI.collapseAllGroups = () => {window.__collapsed = 1}')
    choose(page, '全部折叠')
    assert page.evaluate('window.__collapsed') == 1


def test_summary_toggle(page):
    choose(page, '显示摘要行')
    expect(page.locator('html')).to_have_attribute('data-console-summary', '1')
    assert page.evaluate("localStorage['teleply.console.summary']") == '1'
    button = menu(page).get_by_role('button', name='显示摘要行')
    expect(button).to_have_attribute('aria-pressed', 'true')
    button.click()
    expect(page.locator('html')).to_have_attribute('data-console-summary', '0')
    assert page.evaluate("localStorage['teleply.console.summary']") == '0'


def test_compact_rows_saved_per_device(page, scene):
    with page.expect_response(lambda r: r.url.endswith('/api/console/layout/device') and
                              r.request.method == 'POST', timeout=1200):
        choose(page, '紧凑行高')
    expect(page.locator('html')).to_have_attribute('data-console-rows', 'compact')
    assert abs(page.locator('.console-conv-row').first.bounding_box()['height'] - 32) <= 1
    assert scene.posts[-1]['layout']['row_height'] == 28


@pytest.mark.parametrize('height,mode', [(28, 'compact'), (50, 'standard')])
def test_device_row_height_applied(scene, height, mode):
    scene.saved['row_height'] = height
    scene.open(console=True)
    expect(scene.page.locator('html')).to_have_attribute('data-console-rows', mode)
    if height == 28:
        assert scene.page.evaluate("localStorage['teleply.console.rows']") == '28'


def test_new_group_from_menu(page):
    choose(page, '新建分组…')
    expect(page.locator('#consoleGroupDialog[open]')).to_be_visible()


def test_list_display_from_menu(page):
    choose(page, '列表排序和筛选…')
    expect(page.locator('#displayMenu.is-open')).to_be_visible()


def test_classic_design_untouched(page):
    page.evaluate("openSheet('settingsSheet')")
    page.locator('select[name=consoleDesign]').select_option('classic')
    page.keyboard.press('Escape')
    expect(page.locator('#consoleViewMoreBtn')).to_have_count(0)
    expect(page.locator('.console-view-bar')).to_be_visible()
    expect(page.locator('#consoleNewGroupBtn')).to_be_visible()


APPS = ['codex', 'claude', 'deepseek', 'antigravity']


@pytest.fixture
def four(edge):
    page = edge.new_page(viewport={'width': 1280, 'height': 800})
    errors, requests = [], []
    page.on('pageerror', lambda e: errors.append(str(e)))

    def open_items(items):
        machine = dict(name='示例设备', apps=APPS, agents=registry.manifests_for(APPS), voice=False)

        def handler(route):
            url = urlsplit(route.request.url)
            query = parse_qs(url.query)
            if url.path == '/':
                return route.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
            if serve_static(route, url.path):
                return
            if url.path == '/api/chats':
                app = query.get('app', ['all'])[0]
                if 'flat' not in query:
                    requests.append(app)
                result = [c for c in items if app in ('all', c['app'])]
                return route.fulfill(json=dict(items=result, total=len(result)))
            if url.path == '/api/chat':
                chat = next(c for c in items if c['id'] == query['id'][0])
                return route.fulfill(json=dict(chat, messages=[]))
            route.fulfill(json=dict(items=[], ok=True))

        page.route('**/*', handler)
        page.goto(ORIGIN + '/?console=1&embedded=1')
        page.locator('.console-conv-row').first.wait_for()
        page.locator('.mono-filter-toggle').click()
        return page, requests

    try:
        yield open_items
        assert not errors
    finally:
        page.close()


def chats(pairs):
    return [dict(id=str(i), app=app, status=status, title='示例'+'一二三四五'[i],
                 updated=1796890000000-i*60000, folder='示例文件夹')
            for i, (app, status) in enumerate(pairs)]


def test_agent_filter_row(four):
    page, requests = four(chats(zip(['codex', *APPS], ['running','running','waiting','idle','idle'])))
    buttons = page.locator('.mono-agents .mono-agent')
    expect(buttons).to_have_count(4)
    assert len({b.bounding_box()['y'] for b in buttons.all()}) == 1
    codex = buttons.filter(has=page.locator('.mono-agent-count', has_text='2'))
    expect(codex).to_have_attribute('data-app', 'codex')
    expect(page.locator('.mono-agent[data-app=claude] .mono-agent-count')).to_be_hidden()
    button = page.locator('.mono-agent[data-app=codex]')
    for active in [True, False]:
        with page.expect_request(lambda r: urlsplit(r.url).path == '/api/chats'):
            button.click()
        expect(button).to_have_attribute('aria-pressed', str(active).lower())
        assert (requests[-1] == 'codex') == active


@pytest.mark.parametrize('pending', [True, False])
def test_waiting_section(four, pending):
    page, _ = four(chats([(app, 'waiting' if pending else 'idle') for app in [*APPS, 'codex']]))
    section = page.locator('.mono-waiting')
    if not pending:
        expect(section).to_be_hidden()
        return
    page.locator('[aria-controls=monoWaitingPanel]').click()
    expect(section).to_be_visible()
    expect(section.locator('.mono-waiting-head')).to_have_text('等我处理 · 5')
    rows = section.locator('.mono-waiting-row')
    expect(rows).to_have_count(4)
    section.get_by_role('button', name='还有 1 条').click()
    expect(rows).to_have_count(5)
    expect(section.locator('.mono-waiting-more')).to_have_count(0)
    rows.filter(has_text='示例二').click()
    assert page.evaluate('cur.title') == '示例二'
    # The card's number keys listen on the main input, so opening from here lands there.
    expect(page.locator('#cvText')).to_be_focused()


def agent_button(page, app):
    return page.locator(f'.mono-agent[data-app="{app}"]')


def expect_agents(page, *selected):
    for app in APPS:
        expect(agent_button(page, app)).to_have_attribute('aria-pressed', str(app in selected).lower())


def test_agent_multi_selection_and_removal(four):
    page, requests = four(chats((app, 'idle') for app in APPS))
    for app, selected in [('codex', ['codex']), ('claude', ['codex', 'claude']),
                          ('codex', ['claude']), ('claude', [])]:
        with page.expect_request(lambda r: urlsplit(r.url).path == '/api/chats') as event:
            agent_button(page, app).click()
        expect_agents(page, *selected)
        value = ','.join(selected) or 'all'
        assert requests[-1] == value
        assert page.evaluate('convApp') == value
        assert page.evaluate("localStorage.getItem('lbr_console_apps')") == value
    print('全部请求', urlsplit(event.value.url).query)


def test_agent_full_selection(four):
    page, _ = four(chats((app, 'idle') for app in APPS))
    for app in APPS:
        agent_button(page, app).click()
    expect_agents(page)
    assert page.evaluate('convApp') == 'all'


def test_agent_context_menu(four):
    page, requests = four(chats((app, 'idle') for app in APPS))
    deepseek = agent_button(page, 'deepseek')
    deepseek.click(button='right')
    box = page.locator('#monoAgentMenu')
    expect(box).to_be_visible()
    expect(box.locator('button')).to_have_text(['只看 DeepSeek', '不看 DeepSeek', '显示全部'])
    expect(box.get_by_text('显示全部').locator('..')).to_be_disabled()
    with page.expect_request(lambda r: urlsplit(r.url).path == '/api/chats'):
        box.get_by_text('不看 DeepSeek').click()
    others = page.evaluate("Agents.list().map(a => a.id).filter(id => id !== 'deepseek')")
    expect_agents(page, *others)
    assert requests[-1] == ','.join(others)
    deepseek.click(button='right')
    expect(box.get_by_text('不看 DeepSeek').locator('..')).to_be_disabled()
    box.get_by_text('显示全部').click()
    expect_agents(page)


def test_agent_keyboard_menu(four):
    page, _ = four(chats((app, 'idle') for app in APPS))
    claude = agent_button(page, 'claude')
    claude.focus()
    claude.press('Enter')
    expect_agents(page, 'claude')
    claude.press('Shift+F10')
    box = page.locator('#monoAgentMenu')
    expect(box).to_be_visible()
    expect(box.get_by_role('button', name='只看 Claude')).to_be_disabled()


def test_agent_multi_source_display(four):
    page, _ = four(chats((app, 'idle') for app in APPS))
    for app in ['codex', 'claude']:
        agent_button(page, app).click()
    page.evaluate("window.listDisplayUI.open(document.querySelector('#consoleViewMoreBtn'))")
    box = page.locator('#displayMenu')
    source = box.get_by_role('button', name='来源')
    expect(source.locator('small')).to_have_text('Codex、Claude')
    source.click()
    for name, pressed in [('Codex', 'true'), ('Claude', 'true'), ('全部应用', 'false')]:
        expect(box.get_by_role('button', name=name)).to_have_attribute('aria-pressed', pressed)


def test_agent_menu_hides_from_current_selection(four):
    page, requests = four(chats((app, 'idle') for app in APPS))
    for app in ['codex', 'claude']:
        agent_button(page, app).click()
    agent_button(page, 'claude').click(button='right')
    box = page.locator('#monoAgentMenu')
    with page.expect_request(lambda r: urlsplit(r.url).path == '/api/chats'):
        box.get_by_text('不看 Claude').click()
    # Only Codex stays; DeepSeek and the rest do not come back.
    expect_agents(page, 'codex')
    assert requests[-1] == 'codex'
    agent_button(page, 'codex').click(button='right')
    expect(box.get_by_role('button', name='不看 Codex')).to_be_disabled()
