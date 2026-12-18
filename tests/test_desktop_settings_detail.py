"""Keep desktop preferences local. The account entry may only open a trusted native page."""
from types import SimpleNamespace
from unittest.mock import Mock
import json

from playwright.sync_api import expect
import pytest

import relay_shell
from test_page_load import Scene, ORIGIN
from test_reading_tools import edge


@pytest.fixture
def page(edge):
    p = edge.new_page(viewport={'width':1360,'height':840}, reduced_motion='reduce')
    p.set_default_timeout(4500)
    scene = Scene(p)
    p.goto(ORIGIN + '/?console=1&embedded=1')
    p.wait_for_selector('#deskProfile')
    p.evaluate("consoleSettings.nativeReady({bound:true,site:'cn'})")
    try:
        yield p
        assert not scene.errors
    finally:
        p.close()


def test_settings_finder_and_keyboard(page):
    page.keyboard.press('Control+,')
    sheet=page.locator('#settingsSheet')
    expect(sheet).to_be_visible()
    assert sheet.locator('.box').first.bounding_box()['width'] == 1360
    search=page.locator('.desk-setting-search input')
    search.fill('紧凑')
    expect(page.locator('#desk-tab-chat')).to_have_attribute('aria-selected','true')
    page.locator('#deskCompact').click()
    expect(page.locator('html')).to_have_attribute('data-console-rows','compact')
    search.fill('找不到这个选项')
    expect(page.locator('.desk-no-result')).to_be_visible()
    search.fill('快捷键')
    search.press('Enter')
    expect(page.locator('#desk-tab-keys')).to_be_focused()
    expect(page.locator('#desk-page-keys')).to_contain_text('查找对话')
    page.locator('.desk-settings-back').click()
    expect(sheet).to_be_hidden()


def test_account_label_and_links(page):
    page.locator('#deskProfile').click()
    menu=page.locator('#deskAccountMenu')
    expect(menu).to_contain_text('已绑定 · 中国大陆')
    expect(menu.locator('a')).to_have_attribute('href','agentremote-action://client-account')
    menu.locator('button').first.click()
    field=page.locator('#deskDisplayName')
    field.fill('示例用户')
    field.press('Enter')
    page.locator('.desk-settings-back').click()
    expect(page.locator('#deskProfile')).to_contain_text('示例用户')
    page.reload()
    expect(page.locator('#deskProfile')).to_contain_text('示例用户')
    page.evaluate("consoleSettings.nativeReady({bound:false,site:'global'})")
    page.locator('#deskProfile').click()
    expect(menu).to_contain_text('未绑定 · 海外')
    expect(menu.locator('a')).to_have_count(0)
    expect(page.locator('#deskProfile #serviceStatus')).to_have_count(1)


def test_hover_and_draft_survive_return(page):
    page.locator('#convList [data-key="codex:c6"]').click()
    field=page.locator('#cvText')
    field.fill('不发送的草稿')
    button=page.locator('#cvPreviewProjectDir')
    button.hover()
    hint=page.locator('#deskHint')
    expect(hint).to_be_visible()
    expect(hint.locator('kbd')).to_have_text(['Alt','P'])
    expect(hint).to_contain_text('预览项目文件')
    button.focus()
    page.keyboard.press('Escape')
    expect(hint).to_be_hidden()
    page.keyboard.press('Control+,')
    page.set_viewport_size({'width':510,'height':720})
    expect(page.locator('#desk-page-appearance')).to_be_visible()
    box=page.locator('#settingsSheet > .box').bounding_box()
    assert box['x'] >= -1 and box['x']+box['width']<=511
    page.keyboard.press('Escape')
    expect(field).to_have_value('不发送的草稿')


def test_native_account_dispatch_is_scoped():
    shell=relay_shell.Shell.__new__(relay_shell.Shell)
    shell.c=SimpleNamespace(cfg={'port':12345}, binding={'device':'fixture','key':'private','origin':'https://example.test'})
    shell.console_showing=True
    shell.begin_invoke=lambda fn:fn()
    shell._handle_app_action=Mock()
    core=SimpleNamespace(Source='http://127.0.0.1:12345/?console=1&embedded=1')
    assert json.loads(shell._console_identity())=={'bound':True,'site':'custom'}
    event=SimpleNamespace(Uri='agentremote-action://client-account',Cancel=False)
    shell._console_nav(core,event)
    assert event.Cancel
    shell._handle_app_action.assert_called_once_with('account')
    shell._handle_app_action.reset_mock()
    shell.c.binding={}
    shell._console_nav(core,event)
    shell.c.binding={'device':'fixture'}
    core.Source='https://example.test/'
    shell._console_nav(core,event)
    shell._handle_app_action.assert_not_called()

