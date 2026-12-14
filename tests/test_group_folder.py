import os
from pathlib import Path

import pytest
from playwright.sync_api import expect, sync_playwright

from console_layout import ConsoleLayoutStore, clean_group_folder
from motion_check import ORIGIN, handle
from test_web_antigravity import render_page


def test_empty_folder():
    assert clean_group_folder('  ') == clean_group_folder('') == ''


def test_quoted_folder(tmp_path):
    assert clean_group_folder(f'  "{tmp_path}/."  ') == str(tmp_path)


def test_relative_folder():
    with pytest.raises(ValueError, match="请填完整的文件夹路径"):
        clean_group_folder('relative')


def test_missing_folder(tmp_path):
    with pytest.raises(ValueError, match="这台电脑上没有这个文件夹"):
        clean_group_folder(tmp_path / 'nope')


def test_regular_file(tmp_path):
    file = tmp_path / 'file'
    file.touch()
    with pytest.raises(ValueError, match="这台电脑上没有这个文件夹"):
        clean_group_folder(file)


def test_folder_too_long():
    with pytest.raises(ValueError, match="文件夹路径太长"):
        clean_group_folder('a' * 513)


def test_is_dir_error(tmp_path, monkeypatch):
    def fail(path):
        raise OSError()
    monkeypatch.setattr(Path, 'is_dir', fail)
    with pytest.raises(ValueError, match="这台电脑上没有这个文件夹"):
        clean_group_folder(tmp_path)


def test_create_missing_folder(tmp_path):
    store = ConsoleLayoutStore(tmp_path / 'layout.json')
    with pytest.raises(ValueError, match="这台电脑上没有这个文件夹"):
        store.apply(dict(action='create_group', name='测试', folder=tmp_path / 'nope'))
    assert store.get()['groups'] == []


def test_create_and_edit_folder(tmp_path):
    store = ConsoleLayoutStore(tmp_path / 'layout.json')
    folder = tmp_path / 'project'
    folder.mkdir()
    created = store.apply(dict(action='create_group', name='测试', folder=str(folder)))
    assert store.get()['groups'][0]['folder'] == str(folder)
    edit = dict(action='rename_group', group_id=created['created_group_id'])
    folder.rmdir()
    store.apply(dict(**edit, name='改名', folder=str(folder)))
    group = store.get()['groups'][0]
    assert group['name'] == '改名' and group['folder'] == str(folder)
    with pytest.raises(ValueError, match="这台电脑上没有这个文件夹"):
        store.apply(dict(**edit, name='失败', folder=str(tmp_path / 'nope')))
    assert store.get()['groups'][0] == group
    store.apply(dict(**edit, folder=''))
    assert 'folder' not in store.get()['groups'][0]


@pytest.mark.parametrize('native', [True, False])
def test_group_folder_dialog(native, tmp_path):
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel='msedge', headless=True)
        page = browser.new_page(viewport={'width': 1280, 'height': 800})
        page.on('pageerror', lambda error: errors.append(str(error)))
        page.route('**/*', lambda route: route.abort())
        page.route(ORIGIN + '/**', handle)
        page.route(ORIGIN + '/?console=1&embedded=1', lambda route: route.fulfill(
            content_type='text/html; charset=utf-8',
            body=render_page(dict(name='测试', apps=['codex'], voice=False))))
        if native:
            page.add_init_script("""document.addEventListener('DOMContentLoaded', () => {
                document.documentElement.dataset.nativePicker = '1';
            })""")
        page.goto(ORIGIN + '/?console=1&embedded=1')
        if native:
            page.evaluate(r"""() => { filesUI.pickNative = (kind, start, alive, accept) =>
                accept([{kind: 'folder', path: 'D:\\demo\\proj', name: 'proj'}], () => true); }""")
        page.locator('#consoleViewMoreBtn').click()
        page.locator("#monoViewMenu button:has-text('新建分组…')").click()
        picker = page.locator('#consoleGroupFolderPick')
        if native:
            picker.click()
            field = page.locator('#consoleGroupFolderInput')
            expect(field).to_have_value(r'D:\demo\proj')
            expect(field).to_be_focused()
            for theme in ('light', 'dark'):
                page.evaluate('theme => document.documentElement.dataset.theme = theme', theme)
                assert field.bounding_box()['y'] == picker.bounding_box()['y']
                for control in (field, picker):
                    assert control.bounding_box()['height'] == 38
                    expect(control).to_have_css('border-radius', '12px')
                assert picker.evaluate('b => b.scrollWidth <= b.clientWidth')
                dest = Path(os.environ.get('GROUP_DIALOG_SCREENSHOTS', tmp_path))
                page.screenshot(path=dest / f'group-{theme}.png')
        else:
            expect(page.locator('#consoleGroupFolderInput')).to_be_visible()
            expect(picker).to_have_count(0)
        browser.close()
    assert errors == []
