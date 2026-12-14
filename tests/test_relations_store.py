import json
import sqlite3
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
import claude_headless
from console_layout import ConsoleLayoutStore, _create_console_sidechat
from delegations import CycleError, Delegations, LEDGER_SOURCES
from test_delegations import api, ledger, row, server


def old_db(folder):
    path = folder / 'delegations.sqlite'
    with sqlite3.connect(path) as db:
        db.executescript("""
            CREATE TABLE links(child_app,child_id,parent_app,parent_id,source,label,created_at);
            CREATE TABLE unlinked(child_app,child_id,at,PRIMARY KEY(child_app,child_id));
            INSERT INTO unlinked VALUES('codex','gone',1);
            PRAGMA user_version=123;
        """)
        for tid, source in [('a','explicit'), ('b','inferred'), ('c','teleply_new')]:
            db.execute('INSERT INTO links VALUES(?,?,?,?,?,?,?)',
                       ('codex', tid, 'claude', 'p', source, None, 1700000000000000000))
    docks = {'codex:a':'claude:p', 'codex:d':'codex:a', 'codex:b':'claude:q',
             'claude:p':'codex:d', 'bad':'bad'}
    (folder/'console-layout.json').write_text(json.dumps({'docked': docks}), 'utf-8-sig')
    return path


def test_migration(tmp_path, monkeypatch):
    path = old_db(tmp_path)
    inserted = {}
    insert = Delegations._insert
    def track_insert(db, parent, child, *args):
        rid = insert(db, parent, child, *args)
        inserted[child] = rid
        return rid
    monkeypatch.setattr(Delegations, '_insert', staticmethod(track_insert))
    store = Delegations(path)
    assert not store.migration_error
    assert store.stats() == {'links':4, 'unlinked':1}
    assert store.docked_map() == {'codex:a':'claude:p','codex:b':'claude:q','codex:d':'codex:a'}
    edge = store.parent_edge('codex','a')
    assert (edge['rid'], edge['created_at'], edge['label'], edge['source']) == (
        inserted['codex','a'],1700000000000,'','manual')
    assert '迁移：codex:a 已在 claude:p 下（explicit），改记 manual' in store.log_path.read_text('utf8')
    assert store.parent_edge('codex','c')['source'] == 'teleply_new'
    assert '迁移：codex:b 原来挂在 claude:p（inferred），按中控台改挂到 claude:q' in store.log_path.read_text('utf8')
    with store.db() as db:
        assert dict(db.execute('SELECT * FROM meta')) == dict(feed_offset='123', schema_version='2', revision='1')
        assert db.execute('PRAGMA user_version').fetchone()[0] == 123
    assert Delegations(path).all_links() == store.all_links()
    assert len(list(tmp_path.glob('*.bak-*'))) == 2


def test_migration_retry(tmp_path, monkeypatch):
    path = old_db(tmp_path)
    with monkeypatch.context() as patch:
        insert = Delegations._insert
        def fail_second(db, *args):
            if db.execute('SELECT 1 FROM relations').fetchone():
                raise RuntimeError('injected')
            return insert(db, *args)
        patch.setattr(Delegations, '_insert', staticmethod(fail_second))
        failed = Delegations(path)
        assert failed.migration_error == 'RuntimeError: injected'
        with failed.db() as db:
            assert not db.execute('SELECT * FROM relations').fetchall()
            assert not db.execute("SELECT * FROM meta WHERE key='schema_version'").fetchall()
    assert Delegations(path).stats()['links'] == 4


def test_link_rules(ledger):
    p, c, q = ('codex','p'), ('codex','c'), ('claude','q')
    rev = ledger.revision()
    assert not ledger.link(p,c,'inferred')['changed']
    assert not ledger.unlink(*c)
    assert not ledger.unlink(*c)
    for source in ('inferred','hook_env'):
        assert not ledger.link(q,c,source)['changed']
    assert ledger.revision() == rev+1
    rid = ledger.link(p,c,'manual',meta={'名称':'子'})['rid']
    assert json.loads(ledger.parent_edge(*c)['meta']) == {'名称':'子'}
    assert ledger.link(p,c,'manual') == dict(rid=rid,changed=False,conflict=None)
    assert ledger.link(q,c,'manual')['conflict']['rid'] == rid
    assert ledger.link(p,c,'side_chat','test')['rid'] == rid
    assert ledger.revision() == rev+3
    assert ledger.link(q,c,'manual',replace=True)['rid'] != rid
    count = ledger.stats()['links']
    assert ledger.record_link(*q,*c) is False
    assert ledger.stats()['links'] == count
    with pytest.raises(CycleError,match='不能形成循环挂靠'):
        ledger.link(c,q,'manual')
    with pytest.raises(ValueError,match='不能挂到它自己下面'):
        ledger.link(c,c,'explicit')
    assert ledger.revision() == rev+4
    old = ledger.parent_edge(*c)
    assert ledger.link(p,c,'explicit',replace=True) == dict(rid=None, changed=False, conflict=old)
    assert ledger.parent_edge(*c) == old
    other = ('codex','other')
    rid = ledger.link(q,other,'teleply_new')['rid']
    assert ledger.link(q,other,'side_chat') == dict(rid=rid, changed=True, conflict=None)
    assert ledger.link(q,other,'teleply_new',replace=True) == dict(rid=rid, changed=False, conflict=None)
    assert ledger.parent_edge(*other)['source'] == 'side_chat'


def test_unlinks(ledger):
    for source in ('manual','side_chat','teleply_new'):
        rid = ledger.link(('claude','p'),('codex','c'),source)['rid']
        assert ledger.unlink_dock('codex','c') == (source != 'teleply_new')
    assert ledger.unlink_rid(rid)['source'] == 'teleply_new'
    assert ledger.unlink_rid(rid) is None
    ledger.record_link('codex','c','claude','p')
    assert ledger.unlink('codex','c')
    assert not ledger.unlink('codex','c')


def test_tree_sources(ledger):
    rows = [row('claude','p')]
    for source in ('side_chat','manual','teleply_new'):
        rows.append(row('codex',source))
        ledger.record_link('codex',source,'claude','p',source)
    root, = ledger.build_tree(rows)
    assert {child['kind'] for child in root['children']} == {'side_chat','manual','delegated'}
    filtered = ledger.build_tree(rows, sources=LEDGER_SOURCES)
    assert {r['id'] for r in filtered} == {'p','manual','side_chat'}


def test_layout(ledger,tmp_path):
    store = ConsoleLayoutStore(tmp_path/'layout.json',ledger)
    initial = store.revision()
    ledger.record_link('codex','c','claude','p','manual')
    assert store.revision() != initial
    key = 'codex:c'
    move = dict(action='move_item',key=key,target_kind='parent',target_id='claude:p')
    for action in [dict(action='create_group',name='g',items=[key]),dict(action='undock_item',key=key)]:
        store.apply(move)
        assert store.get()['docked'] == {key:'claude:p'}
        store.apply(action)
        assert ledger.stats() == {'links':0,'unlinked':1}
    group = store.get()['groups'][0]['id']
    store.apply(move)
    to_group = dict(action='move_item',key=key,target_kind='group',target_id=group)
    store.apply(to_group)
    assert ledger.parent_edge('codex','c') is None
    ledger.record_link('codex','c','claude','p','teleply_new')
    store.apply(to_group)
    assert ledger.parent_edge('codex','c')['source'] == 'teleply_new'
    assert store.apply({'layout':{'docked':{key:'claude:p'}}})['docked'] == {}


def test_sidechat(ledger,tmp_path,monkeypatch):
    store = ConsoleLayoutStore(tmp_path/'layout.json',ledger)
    server = SimpleNamespace(console_layout=store,log=Mock())
    monkeypatch.setattr(chats,'find',lambda *_: None)
    monkeypatch.setattr(claude_headless,'create_sidechat_headless',
                        lambda *a, **kw: dict(id='c',title='Child',folder='test'))
    def create(app):
        return _create_console_sidechat(server,dict(parent=dict(app=app,id='p',title='Parent'),app='claude',text='ask'))
    create('claude')
    assert not ledger.all_links()
    create('codex')
    assert ledger.parent_edge('claude','c')['source'] == 'side_chat'
    assert set(store.get()['meta_cache']) == {'claude:c','codex:p'}
    monkeypatch.setattr(ledger,'link',Mock(side_effect=ValueError('fixture')))
    assert create('codex')['id'] == 'c'
    server.log.write.assert_called_once_with('侧问挂靠没记上：claude:c → codex:p：fixture')


def test_http(server,ledger):
    ledger.record_link('codex','b','claude','a','side_chat')
    uri = '/api/chats?group_delegated=1'
    root, = api(server,'GET',uri)[1]['items']
    assert root['children'][0]['kind'] == 'side_chat'
    assert len(api(server,'GET',uri+'&tree=ledger')[1]['items']) == 2
    code, result = api(server,'POST','/api/chats/link',dict(parent_app='codex',parent_id='p',child_app='codex',child_id='c'))
    assert code == 200 and result['rid'].startswith('rel_')
