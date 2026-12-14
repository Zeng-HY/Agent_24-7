from pathlib import Path

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


TOKEN = 'und_0123456789abcdef'
DEVICE = 'web_0123456789ab'
EXPIRED = '这一步已经不能撤销了（只能在 10 秒内撤销）'
LAYOUT = dict(version=1, pinned=[], groups=[], docked={}, project_order=[], meta_cache={})


@pytest.fixture
def scene(edge):
    page = edge.new_page()
    try:
        scene = Scene(page)
        scene.undos = []
        scene.saves = []
        scene.saved = dict(view='recent', theme='system')
        scene.undo_error = None
        page.add_init_script(f"localStorage.lbr_console_device_id='{DEVICE}'")

        def layout(route):
            body = LAYOUT
            if route.request.method == 'POST':
                body = dict(LAYOUT, pinned=['codex:c6'], undo_token=TOKEN)
            route.fulfill(json=body)

        def undo(route):
            assert route.request.method == 'POST'
            scene.undos.append(route.request.post_data_json)
            if scene.undo_error:
                route.fulfill(status=400, json={'error': scene.undo_error})
            else:
                route.fulfill(json=dict(LAYOUT, undone=True))

        def device(route):
            if route.request.method == 'POST':
                scene.saves.append(route.request.post_data_json)
            else:
                assert route.request.url.endswith('?device=' + DEVICE)
            route.fulfill(json=dict(device=DEVICE, layout=scene.saved, updated_at=1))

        page.route('**/api/console/layout', layout)
        page.route('**/api/console/layout/undo', undo)
        page.route('**/api/console/layout/device*', device)
        yield scene
        assert scene.errors == []
    finally:
        page.close()


def pin(scene):
    scene.page.evaluate("""consoleUI.mutateLayout({action:'move_item',key:'codex:c6',
        target_kind:'pinned',index:0}, '已置顶')""")
    return scene.page.locator('#consoleUndoBar')


def test_pin_shows_undo_bar(scene):
    scene.open(console=True)
    bar = pin(scene)
    expect(bar).to_be_visible()
    expect(bar).to_contain_text('已置顶')
    expect(bar.get_by_role('button', name='撤销')).to_be_visible()
    assert 'undo_token' not in scene.page.evaluate('JSON.parse(localStorage.lbr_console_layout_v1)')
    expect(scene.page.locator('#toast')).not_to_contain_text('已置顶')


def test_ctrl_z_undoes(scene):
    scene.open(console=True)
    bar = pin(scene)
    scene.page.evaluate('document.activeElement.blur()')
    scene.page.keyboard.press('Control+z')
    expect(bar).to_contain_text('已撤销')
    expect(bar.locator('button')).to_be_hidden()
    assert scene.undos == [dict(undo_token=TOKEN)]


def test_ctrl_z_in_changed_draft_is_text_undo(scene):
    scene.open(console=True)
    scene.enter_chat()
    draft = scene.page.locator('#cvText')
    draft.focus()
    pin(scene)
    draft.press_sequentially('abc')
    draft.press('Control+z')
    scene.page.wait_for_timeout(500)
    assert scene.undos == []
    expect(draft).to_have_value('')


def test_undo_failure_is_gray_note(scene):
    scene.undo_error = EXPIRED
    scene.open(console=True)
    bar = pin(scene)
    bar.locator('button').click()
    expect(bar).to_contain_text(EXPIRED)
    assert not scene.page.locator('#toast').evaluate(
        "el => el.classList.contains('show') && el.style.background.includes('rgb(185, 28, 28)')")


def test_bar_hides_after_six_seconds(scene):
    scene.open(console=True)
    page = scene.page
    page.evaluate("consoleUndo.show('测试', () => {})")
    page.wait_for_timeout(5500)
    assert page.locator('#consoleUndoBar').is_visible()
    page.wait_for_timeout(1000)
    assert page.locator('#consoleUndoBar').is_hidden()


def test_no_bar_for_collapse(scene):
    scene.open(console=True)
    scene.page.evaluate("consoleUI.mutateLayout({action:'toggle_group',group_id:'__pinned__'})")
    expect(scene.page.locator('#consoleUndoBar')).to_be_hidden()


def test_device_load_and_migrate(scene):
    scene.saved = dict(right_width=500, theme='dark')
    scene.page.add_init_script("localStorage.lbr_console_sidebar_w='300'")
    scene.open(console=True)
    expect(scene.page.locator('html')).to_have_attribute('data-theme', 'dark')
    assert scene.page.evaluate("document.documentElement.style.getPropertyValue('--console-aux-w')") == '500px'
    scene.page.wait_for_timeout(1200)
    assert len(scene.saves) == 1
    body = scene.saves[0]
    assert body['device'] == DEVICE and body['layout']['left_width'] == 300
    assert not {'right_width', 'theme'}.intersection(body['layout'])


def test_device_save_debounced(scene):
    scene.open(console=True)
    page = scene.page
    page.wait_for_function("consoleDevice.get('view') === 'recent'")
    save = 'consoleDevice.save({left_width: 280})'
    page.evaluate(save)
    page.evaluate(save)
    page.wait_for_timeout(1500)
    assert scene.saves == [dict(device=DEVICE, layout=dict(left_width=280))]
    page.evaluate(save)
    page.wait_for_timeout(1000)
    assert len(scene.saves) == 1


def test_left_resize_saves_width(scene):
    scene.open(console=True)
    page = scene.page
    page.wait_for_function("consoleDevice.get('view') === 'recent'")
    box = page.locator('#consoleResizer').bounding_box()
    x, y = box['x'] + box['width'] / 2, box['y'] + box['height'] / 2
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + 40, y, steps=5)
    page.mouse.up()
    page.wait_for_timeout(1500)
    width = page.evaluate("parseInt(document.documentElement.style.getPropertyValue('--console-sidebar-w'))")
    assert scene.saves == [dict(device=DEVICE, layout=dict(left_width=width))]


def test_wall_uses_shared_bar():
    source = (Path(__file__).resolve().parents[1] / 'static/console-wall.js').read_text('utf8')
    assert 'cw-undo' not in source
    assert "consoleUndo?.show('已移出分屏'" in source
