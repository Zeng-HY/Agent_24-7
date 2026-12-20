import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


FOLDER = r'D:\Work\demo'
GROUP = dict(id='g1', name='示例一', folder=FOLDER, color='blue',
             default_agent='codex', default_folder_for_new=True, items=[])


@pytest.fixture
def scene(edge):
    page = edge.new_page(reduced_motion='reduce')
    scene = Scene(page)
    scene.layout = dict(version=1, groups=[dict(GROUP)], pinned=[], docked={}, meta_cache={})
    scene.posts = []

    def layout(route):
        if route.request.method == 'POST':
            scene.posts.append(route.request.post_data_json)
        route.fulfill(json=scene.layout)

    page.route('**/api/console/layout', layout)
    try:
        yield scene
        assert scene.errors == []
    finally:
        page.close()


def start(scene):
    scene.open(console=True)
    scene.page.locator('.mono-view-tabs button', has_text='分组').click()
    return scene.page


def dialog(scene, group=None):
    page = start(scene)
    page.evaluate('g => consoleUI.openGroupDialog(g)', group)
    return page


def save(page):
    page.locator('#consoleGroupSaveBtn').click()
    expect(page.locator('#consoleGroupDialog')).to_be_hidden()


def row(page, key='codex:c4'):
    return page.locator(f'#convList .conv[data-key="{key}"]')


def labels(menu):
    return [s.strip() for s in menu.locator('button,.console-menu-head').all_text_contents()]


def test_group_dialog_defaults(scene):
    page = dialog(scene)
    assert page.locator('#consoleGroupDefaultAgent option').first.inner_text() == '跟随上次'
    check = page.locator('#consoleGroupDefaultFolder')
    expect(check).to_be_disabled()
    page.locator('#consoleGroupFolderInput').fill(FOLDER)
    expect(check).to_be_enabled()
    expect(check).to_be_checked()
    save(page)
    body, = scene.posts
    assert (body['action'], body['name'], body['default_folder_for_new']) == ('create_group', 'demo', True)
    assert 'default_agent' not in body


def test_group_dialog_edit_defaults(scene):
    page = dialog(scene, GROUP)
    agent = page.locator('#consoleGroupDefaultAgent')
    expect(agent).to_have_value('codex')
    agent.select_option('')
    page.locator('#consoleGroupDefaultFolder').uncheck()
    save(page)
    rename, defaults = scene.posts
    assert rename['action'] == 'rename_group'
    assert defaults == dict(action='set_group_defaults', group_id='g1', default_agent='', default_folder_for_new=False)


def test_group_dialog_empty_name(scene):
    page = dialog(scene)
    page.locator('#consoleGroupSaveBtn').click()
    expect(page.locator('#consoleGroupNameError')).to_have_text('请输入分组名称，或选一个文件夹')
    expect(page.locator('#consoleGroupNameError')).to_be_visible()
    expect(page.locator('#toast.show')).to_have_count(0)
    assert not scene.posts


def test_row_menu_order(scene):
    page = start(scene)
    scene.enter_chat()
    menu = page.locator('#consoleRowMenu')
    row(page).click(button='right')
    items = labels(menu)
    assert items[:11] == ['打开', '在右栏打开', '加入分屏', '引用到当前草稿', '挂到当前对话下', '挂到另一条对话下…',
                          '修改本地短标题', '置顶', '移到分组', '示例一', '新建分组…']
    assert '复制对话 ID' in items[11:]
    assert not any(s.startswith('移出') for s in items)
    scene.layout['groups'][0]['items'] = ['codex:c4']
    menu.get_by_role('button', name='示例一').click()
    expect(row(page)).to_have_attribute('data-zone', 'group')
    row(page).click(button='right')
    assert labels(menu)[-1] == '移出「示例一」'
    row(page).dispatch_event('contextmenu')
    menu.get_by_role('button', name='引用到当前草稿').click()
    chip = page.locator('#referenceChips .reference-chip-main')
    expect(chip).to_have_count(1)
    assert [[v['kind'], v['app'], v['id']] for v in page.evaluate('referencesUI.snapshot()')] == [['chat', 'codex', 'c4']]
    row(page).dispatch_event('contextmenu')
    menu.get_by_role('button', name='打开', exact=True).click()
    page.wait_for_function("cur.id === 'c4'")


def test_dock_under_current(scene):
    page = start(scene)
    scene.enter_chat()
    row(page).click(button='right')
    page.get_by_role('button', name='挂到当前对话下').click()
    body, = scene.posts
    assert (body['action'], body['target_kind'], body['target_id']) == ('move_item', 'parent', 'codex:c6')


def test_group_menu_color_and_rename(scene):
    page = start(scene)
    page.locator('.console-group-head').click(button='right')
    menu = page.locator('#consoleGroupMenu')
    assert labels(menu) == ['在这里新建对话', '重命名', '颜色', '蓝', '绿', '琥珀', '橙', '紫', '灰',
                            '文件夹和默认设置…', '组内排序', '手动', '最近活动', '折叠', '解散分组（对话保留）']
    menu.get_by_role('button', name='绿').click()
    assert scene.posts == [dict(action='rename_group', group_id='g1', color='green')]


def test_f2_rename(scene):
    page = start(scene)
    head = page.locator('.console-group-head')
    head.press('F2')
    field = head.locator('.console-group-rename')
    field.fill('示例二')
    field.press('Enter')
    expect(field).to_have_count(0)
    head.press('F2')
    field.fill('示例三')
    field.press('Escape')
    assert scene.posts == [dict(action='rename_group', group_id='g1', name='示例二')]


def test_blank_menu_collapse_all(scene):
    scene.layout['groups'].append(dict(GROUP, id='g2', name='示例二'))
    page = start(scene)
    page.locator('#convList').dispatch_event('contextmenu')
    menu = page.locator('#consoleRowMenu')
    assert labels(menu) == ['新建对话', '新建分组…', '视图', '最近活动', '按分组看', '按文件夹看', '全部折叠']
    with page.expect_response(lambda r: r.url.endswith('/layout') and r.request.post_data_json.get('group_id') == 'g2'):
        menu.get_by_role('button', name='全部折叠').click()
    assert scene.posts == [dict(action='toggle_group', group_id=g, collapsed=True) for g in ['g1', 'g2']]


def test_alt_arrow_moves_row(scene):
    scene.layout['groups'][0]['items'] = ['codex:c4', 'codex:c6']
    page = start(scene)
    with page.expect_response(lambda r: r.url.endswith('/layout') and r.request.post_data_json.get('action') == 'move_item'):
        row(page).press('Alt+ArrowDown')
    page.wait_for_function("document.activeElement.dataset.key === 'codex:c4' && document.activeElement.dataset.zone === 'group'")
    body, = [post for post in scene.posts if post['action'] != 'sync_meta']
    assert {k: v for k, v in body.items() if k != 'meta'} == dict(
        action='move_item', key='codex:c4', target_kind='group', target_id='g1', index=1)


def test_dock_tree_collapse(scene):
    children = [dict(app='codex', id=f'kid{i}', title=f'示例{i}', status='idle') for i in range(5)]
    children[0]['status'] = 'running'
    scene.layout['docked'] = {'codex:' + c['id']: 'codex:c6' for c in children}
    page = scene.page
    page.route('**/api/chats?*', lambda r: r.fulfill(json=dict(items=[
        dict(app='codex', id='c6', title='示例一'), *children], has_more=False)))
    start(scene)
    tags = page.locator('.console-child-tag')
    expect(tags).to_have_count(0)
    row(page, 'codex:c6').locator('.console-branch-pill').click()
    expect(tags).to_have_text(['拖入'] * 3)
    page.get_by_role('button', name='还有 2 条挂靠 ›').click()
    expect(tags).to_have_count(5)
    pill = row(page, 'codex:c6').locator('.console-branch-pill')
    pill.click()
    expect(pill).to_have_attribute('title', '展开5 条挂靠 · 1 运行中')
    expect(pill.locator('.console-branch-state')).to_have_text(' · 1 运行中')


def test_group_plus_uses_defaults(scene):
    page = start(scene)
    for enabled in [True, False]:
        if not enabled:
            scene.layout['groups'][0]['default_folder_for_new'] = False
            page.reload()
        page.evaluate('window.openNewSheet = p => { window.newPayload = p; }')
        page.get_by_role('button', name='在「示例一」新建对话').click()
        payload = page.evaluate('window.newPayload')
        assert payload['app'] == 'codex'
        assert (payload.get('folder') == FOLDER) == enabled


def test_conv_rename(scene):
    from agents import registry

    from test_web_antigravity import render_page

    apps = ['codex', 'claude']
    machine = dict(name='测试电脑', apps=apps, agents=[registry.get(app).manifest() for app in apps])
    scene.page.route('**/?console=1', lambda route: route.fulfill(
        content_type='text/html; charset=utf-8', body=render_page(machine)))
    page = start(scene)
    posts = []

    def rename(route):
        posts.append((route.request.method, route.request.post_data_json))
        route.fulfill(json={'ok': True})

    page.route('**/api/chat/rename*', rename)
    menu = page.locator('#consoleRowMenu')
    row(page, 'claude:c3').dispatch_event('contextmenu')
    expect(menu).to_be_visible()
    expect(menu.get_by_role('button', name='重命名')).to_have_count(0)
    row(page).dispatch_event('contextmenu')
    menu.get_by_role('button', name='重命名').click()
    field = row(page).locator('.console-conv-rename')
    field.fill('新标题')
    field.press('Enter')
    expect(page.locator('#toast')).to_have_text('已改名')
    expected = [('POST', {'app': 'codex', 'id': 'c4', 'title': '新标题'})]
    assert posts == expected
    row(page).press('F2')
    field.fill('取消这个名字')
    field.press('Escape')
    expect(field).to_have_count(0)
    assert posts == expected
