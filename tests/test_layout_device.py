from types import SimpleNamespace

import pytest

import app_paths
from console_layout import ConsoleLayoutStore
from test_delegations import api, ledger, server


@pytest.fixture
def backend(server, tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, 'DATA', tmp_path)
    server.console_layout = ConsoleLayoutStore(tmp_path/'l.json', relations=server.delegations)
    server.new_chats = SimpleNamespace(folders=lambda: [])
    return server


def test_routes_undo(backend, tmp_path):
    path = '/api/console/layout'
    status, moved = api(backend, 'POST', path, dict(action='move_item', key='codex:a', target_kind='pinned'))
    assert status == 200
    status, saved = api(backend, 'POST', path+'/undo', dict(undo_token=moved['undo_token']))
    assert status == 200 and saved['undone'] is True
    assert api(backend, 'POST', path+'/undo', dict(undo_token='bad'))[0] == 400
    assert api(backend, 'POST', path, dict(action='create_group', name='测试', folder=str(tmp_path)))[0] == 400


def test_device(backend):
    path = '/api/console/layout/device'

    def post(layout, device='phone'):
        return api(backend, 'POST', path, dict(device=device, layout=layout))

    assert api(backend, 'GET', path+'?device=phone')[1]['layout'] == {}
    assert post(dict(left_width=300, junk=1))[1]['layout'] == {'left_width': 300}
    assert post(dict(left_width=None, theme='dark'))[1]['layout'] == {'theme': 'dark'}
    for bad in [dict(left_width='wide'), dict(left_width=True), dict(collapsed_groups=['bad'])]:
        assert post(bad)[0] == 400
    tabs = {f'codex:{i}': ['字'*32]*10 for i in range(100)}
    assert post(dict(right_tabs=tabs)) == (400, {'error': '布局太大（最多 64 KB）'})
    assert post({}, '../x')[0] == 400
    assert post({}, 'desktop')[0] == 403
    assert api(backend, 'GET', path+'?device=desktop')[0] == 200


def test_desktop_local_origin(tmp_path, monkeypatch):
    from test_console_local_guard import LocalRouteTests
    monkeypatch.setattr(app_paths, 'DATA', tmp_path)
    case = LocalRouteTests()
    try:
        case.setUp()
        status, _, _ = case.post('layout/device', {'Origin': case.origin},
                                 dict(device='desktop', layout={'row_height': 32}))
        assert status == 200
    finally:
        case.doCleanups()


def test_device_tabs_and_damaged_file(backend, tmp_path):
    """Tabs hold 'side:<app>:<id>' or 'file:<path>'; a damaged file reads as empty and the next write replaces it (12-14 D2 glue)."""
    path = '/api/console/layout/device'
    tab = 'file:' + 'D:/项目/' + '很长的文件夹名/' * 20
    assert len(tab) <= 600
    status, saved = api(backend, 'POST', path, dict(device='phone', layout=dict(right_tabs={'claude:a': [tab]})))
    assert status == 200 and saved['layout']['right_tabs'] == {'claude:a': [tab]}
    assert api(backend, 'POST', path, dict(device='phone', layout=dict(right_tabs={'claude:a': ['x'*601]})))[0] == 400
    (tmp_path/'console-device'/'phone.json').write_text('{oops', encoding='utf8')
    assert api(backend, 'GET', path+'?device=phone')[1]['layout'] == {}
    status, saved = api(backend, 'POST', path, dict(device='phone', layout=dict(theme='light')))
    assert status == 200 and saved['layout'] == {'theme': 'light'}
