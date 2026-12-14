import io
import sys
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import console_routes
import delegations
import relations_api
import remote
from test_delegations import api, ledger, row, server


BASE = '/api/console/relations'


class FakeRelations:
    migration_error = ''

    def __init__(self):
        self.edges = {}
        self.version = 0

    def revision(self):
        return self.version

    def parent_edge(self, app, tid):
        return self.edges.get((app, tid))

    def child_edges(self, app, tid):
        return [edge for edge in self.edges.values() if (edge['from_app'], edge['from_id']) == (app, tid)]

    def link(self, parent, child, source, label='', replace=False, meta=None):
        old = self.edges.get(child)
        if old and (old['from_app'], old['from_id']) != parent and not replace:
            return dict(conflict=old, changed=False, rid=None)
        self.version += 1
        rid = f'rel_{self.version:012x}'
        self.edges[child] = dict(from_app=parent[0], from_id=parent[1], to_app=child[0], to_id=child[1],
                                 source=source, kind='child', created_at=1, updated_at=1,
                                 rid=rid, label=label, meta=meta)
        return dict(conflict=None, changed=True, rid=rid)

    def unlink_rid(self, rid):
        for key, edge in self.edges.items():
            if edge['rid'] == rid:
                self.version += 1
                return self.edges.pop(key)


@pytest.fixture
def relations(server, monkeypatch):
    server.delegations = FakeRelations()
    monkeypatch.setattr(server.history, 'children', lambda *args: dict(items=[], total=0))
    return server


def read(server, tid='b'):
    code, result = api(server, 'GET', BASE + '?app=codex&id=' + tid)
    assert code == 200
    return result


def test_registry(relations, monkeypatch):
    local = ('POST', '/api/console/relay/back')
    ordinary = ('GET', '/api/console/relay')
    fn = Mock(side_effect=lambda h, q, body: h._json(body))
    module = SimpleNamespace(ROUTES={local: fn, ordinary: fn}, LOCAL_ONLY={local})
    monkeypatch.setitem(sys.modules, 'relay', module)
    monkeypatch.setitem(sys.modules, 'digests', None)
    original = console_routes.importlib.import_module

    def importing(name):
        if name == 'linked':
            raise RuntimeError('fixture')
        return original(name)

    relations.server_address = ("127.0.0.1", 80)
    relations.log = io.StringIO()
    monkeypatch.setattr(console_routes.importlib, 'import_module', importing)
    console_routes.reset()
    try:
        assert api(relations, *ordinary) == (200, {})
        assert api(relations, *local)[0] == 403
        assert fn.call_count == 1
        assert api(relations, 'POST', ordinary[1])[0] == 405
        assert api(relations, 'GET', '/api/console/digest') == (501, dict(error='这个功能还没装上', code='not_ready'))
        assert api(relations, 'GET', '/api/console/linked-preview') == (501, dict(error='这个功能加载失败，已记入日志', code='not_ready'))
        assert relations.log.getvalue().splitlines() == ['路由模块 linked 加载失败：RuntimeError: fixture']
        assert read(relations)['conv']['id'] == 'b'
        assert not console_routes.dispatch(None, 'GET', '/elsewhere')
        assert api(relations, 'GET', '/api/chats')[0] == 200
    finally:
        console_routes.reset()


def test_auth(relations, monkeypatch):
    dispatch = Mock()
    monkeypatch.setattr(console_routes, 'dispatch', dispatch)
    handler = object.__new__(remote.Handler)
    handler.path, handler.server, handler.headers = BASE, relations, {}
    handler._json = Mock()
    handler.do_GET()
    handler._json.assert_called_once_with({'error': '口令不对'}, 403)
    dispatch.assert_not_called()


def test_tree(relations, monkeypatch):
    store = relations.delegations
    conv = ('codex', 'b')
    parent = ('claude', 'a')
    store.link(parent, conv, 'manual')
    store.link(parent, ('claude', 's'), 'fork')
    for tid, source in [('n', 'manual'), ('s', 'side_chat'), ('t', 'teleply_new')]:
        store.link(conv, ('codex', tid), source)
    store.link(conv, ('hidden', 'x'), 'manual')
    monkeypatch.setattr(relations.history, '_lineage_meta', lambda *args: {'parent': 'native'})
    native = [dict(id='n', updated=100), dict(id='z', updated=99, created=10)]
    monkeypatch.setattr(relations.history, 'children', lambda app, tid, offset, limit:
                        dict(items=native, total=2) if tid == 'b' else dict(items=[], total=0))
    groups = [dict(id='p', name='P', items=['claude:a']), dict(id='c', name='C', items=['codex:b'])]
    relations.console_layout = SimpleNamespace(get=lambda: dict(groups=groups))
    result = read(relations)
    assert result['parent']['id'] == 'a'
    assert result['children_total'] == 4
    assert [(c['id'], c['kind']) for c in result['children']] == [
        ('z', 'subagent'), ('n', 'manual'), ('s', 'side_chat'), ('t', 'delegated')]
    assert result['children'][0]['state'] == 'live'
    assert result['children'][-1]['state'] == 'missing'
    assert [s['id'] for s in result['siblings']] == ['s']
    assert result['siblings_total'] == 1
    assert result['group'] == dict(id='c', name='C') and 'notice' not in result
    groups.pop()
    store.migration_error = 'fixture'
    assert read(relations)['group'] == dict(id='p', name='P')
    assert read(relations)['notice'] == relations_api.NOTICE
    store.unlink_rid(result['parent']['rid'])
    assert read(relations)['parent']['id'] == 'native'


def test_page(relations, monkeypatch):
    page = [dict(id=str(i), updated=i) for i in range(100)]
    monkeypatch.setattr(relations.history, 'children', lambda *args: dict(items=page, total=150))
    relations.delegations.link(('codex', 'b'), ('claude', 'a'), 'manual')
    result = read(relations)
    assert len(result['children']) == 100 and result['children_total'] == 151
    assert result['children'][0]['id'] == '99'


def test_writes(relations):
    body = dict(parent=dict(app='claude', id='a'), child=dict(app='codex', id='n'))

    def link(**kw):
        return api(relations, 'POST', BASE + '/link', body | kw)

    def unlink(rid):
        return api(relations, 'POST', BASE + '/unlink', dict(rid=rid))

    code, result = link()
    assert code == 200 and result['rid'] and result['changed']
    body['parent'] = dict(app='codex', id='b')
    code, conflict = link()
    assert code == 409 and conflict['code'] == 'has_parent'
    assert conflict['parent'] == dict(app='claude', id='a', kind='manual', source='manual',
                                      title='Title a', rid=result['rid'])
    code, result = link(replace=True)
    assert code == 200
    assert unlink(result['rid']) == (200, dict(ok=True, revision=3))
    assert unlink(result['rid'])[0] == 404
    assert unlink('abc')[0] == 400
    assert link(kind='relay')[0] == link(source='inferred')[0] == 400
    missing = dict(app='codex', id='missing')
    assert link(child=missing) == (404, dict(error='找不到这个对话', missing=missing))


def test_real_store(relations, tmp_path):
    if not hasattr(delegations.Delegations, 'link'):
        pytest.skip('等 D1a 合并')
    relations.delegations = delegations.Delegations(tmp_path / 'r.sqlite')
    body = dict(parent=dict(app='claude', id='a'), child=dict(app='codex', id='b'))
    code, res = api(relations, 'POST', BASE + '/link', body)
    assert code == 200 and read(relations)['parent']['rid'] == res['rid']
    assert api(relations, 'POST', BASE + '/unlink', dict(rid=res['rid']))[0] == 200
    assert read(relations)['parent'] is None


def test_visibility_and_invalid_endpoint(relations, monkeypatch):
    monkeypatch.setattr(remote.Handler, '_app_visible', lambda h, app: app == 'codex')
    assert api(relations, 'GET', BASE + '?app=claude&id=a')[0] == 404
    assert api(relations, 'GET', BASE + '?app=codex')[0] == 400
    body = dict(parent=dict(app='claude', id='a'), child=dict(app='codex', id='b'))
    assert api(relations, 'POST', BASE + '/link', body)[0] == 404
    relations.delegations.link(('claude', 'a'), ('codex', 'b'), 'manual')
    assert read(relations)['parent'] is None


def test_siblings_page(relations):
    parent = ('claude', 'a')
    for i in range(40):
        relations.delegations.link(parent, ('codex', str(i)), 'manual')
    relations.delegations.link(parent, ('codex', 'b'), 'manual')
    result = read(relations)
    ids = [item['id'] for item in result['siblings']]
    assert ids == sorted(str(i) for i in range(40))[:30]
    assert result['siblings_total'] == 40
