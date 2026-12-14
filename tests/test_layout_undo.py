import json
import os
import time

import pytest

from console_layout import ConsoleLayoutStore, STRUCTURE
from delegations import Delegations


@pytest.fixture
def store(tmp_path):
    return ConsoleLayoutStore(tmp_path/'l.json', relations=Delegations(tmp_path/'r.sqlite'))


def group(store, **fields):
    return store.apply(dict(action='create_group', name='测试', **fields))


def test_undo_move(store):
    gid = group(store)['created_group_id']
    before = group(store)
    result = store.apply(dict(action='move_item', key='codex:a', target_kind='group', target_id=gid))
    saved = store.undo(result['undo_token'])
    assert all(saved[k] == before[k] for k in STRUCTURE)
    with pytest.raises(ValueError):
        store.undo(result['undo_token'])
    assert 'undo_token' not in store.apply(dict(action='sync_meta'))


def test_undo_relations(store):
    rel = store.relations
    rel.link(('claude', 'p'), ('claude', 'c'), 'side_chat')
    edge = rel.parent_edge('claude', 'c')
    token = store.apply(dict(action='undock_item', key='claude:c'))['undo_token']
    rev = rel.revision()
    store.undo(token)
    assert rel.revision() > rev
    assert rel.child_snapshot('claude', 'c') == dict(edge=edge, unlinked_at=None)
    token = store.apply(dict(action='move_item', key='codex:x', target_kind='parent', target_id='claude:p'))['undo_token']
    rev = rel.revision()
    store.undo(token)
    assert rel.revision() > rev
    assert rel.parent_edge('codex', 'x') is None and 'codex:x' not in rel.docked_map()


def test_undo_expiry_and_keep(store, monkeypatch):
    token = group(store)['undo_token']
    now = time.monotonic()
    monkeypatch.setattr(time, 'monotonic', lambda: now + 11)
    with pytest.raises(ValueError, match='10 秒'):
        store.undo(token)
    tokens = [group(store)['undo_token'] for _ in range(21)]
    with pytest.raises(ValueError, match='10 秒'):
        store.undo(tokens[0])
    assert store.undo(tokens[-1])['undone']


def test_undo_after_change(store):
    first = group(store)['undo_token']
    second = group(store)['undo_token']
    with pytest.raises(ValueError, match='这之后侧栏又改过，不能撤销这一步'):
        store.undo(first)
    store.undo(second)
    store.undo(first)
    group(store, items=['codex:a'])
    token = group(store)['undo_token']
    meta = dict(app='codex', id='a', title='新标题')
    store.apply(dict(action='sync_meta', metas={'codex:a': meta}))
    assert store.undo(token)['meta_cache']['codex:a'] == meta


def test_group_defaults(store, tmp_path):
    created = group(store, folder=str(tmp_path), default_agent='codex')
    current = created['groups'][0]
    assert current['default_agent'] == 'codex' and current['default_folder_for_new'] is True
    defaults = dict(action='set_group_defaults', group_id=current['id'])
    assert store.apply(dict(**defaults, default_folder_for_new=False))['groups'][0]['default_folder_for_new'] is False
    unbound = store.apply(dict(action='bind_folder', group_id=current['id'], folder=''))['groups'][0]
    assert 'folder' not in unbound and 'default_folder_for_new' not in unbound
    with pytest.raises(ValueError, match='这个分组还没绑文件夹'):
        store.apply(dict(**defaults, default_folder_for_new=True))
    with pytest.raises(ValueError, match='不认识的助手：nobody'):
        store.apply(dict(**defaults, default_agent='nobody'))
    store.path.write_text(json.dumps({'groups': [dict(id=current['id'], name='旧组', folder=str(tmp_path))]}), 'utf8')
    old = store.get()['groups'][0]
    assert 'default_agent' not in old and old['default_folder_for_new'] is True


def test_known_folders(store, tmp_path):
    folder = tmp_path/'project'
    folder.mkdir()
    body = dict(action='create_group', name='测试', folder=str(folder))
    known = [str(folder).upper() if os.name == 'nt' else str(folder)]
    store.apply(body, known_folders=known)
    body['folder'] = str(tmp_path)
    with pytest.raises(ValueError, match='手机上只能选电脑上已有的项目文件夹'):
        store.apply(body, known_folders=known)
    store.apply(body, known_folders=None)


def test_phone_rename_keeps_unknown_folder(store, tmp_path):
    """A phone renaming a group sends the folder it already has; only a folder that changes is checked (12-14 D2 glue)."""
    folder = tmp_path/'bound-on-pc'
    folder.mkdir()
    gid = group(store, folder=str(folder))['created_group_id']
    saved = store.apply(dict(action='rename_group', group_id=gid, name='改名', folder=str(folder)), known_folders=[])
    assert [g['name'] for g in saved['groups']] == ['改名']
    with pytest.raises(ValueError, match='手机上只能选电脑上已有的项目文件夹'):
        store.apply(dict(action='rename_group', group_id=gid, folder=str(tmp_path)), known_folders=[])
    with pytest.raises(ValueError, match='手机上只能选电脑上已有的项目文件夹'):
        store.apply(dict(action='bind_folder', group_id=gid, folder=str(folder)), known_folders=[])
