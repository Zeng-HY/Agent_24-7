import pytest

from console_layout import ConsoleLayoutStore
from delegations import Delegations


@pytest.fixture
def store(tmp_path):
    return ConsoleLayoutStore(tmp_path/'l.json', relations=Delegations(tmp_path/'r.sqlite'))


def relay(store, src='claude:a', dst='codex:b', chain='c1'):
    return store.relations.record_relay(src.split(':'), dst.split(':'), chain, 'h')


def organize(store, pinned=(), items=(), sort='manual'):
    group = dict(id='grp_g1', name='示例', items=list(items), sort=sort)
    store.apply(dict(layout=dict(pinned=list(pinned), groups=[group])))


def move(store, key, kind, **opts):
    return store.apply(dict(action='move_item', key=key, target_kind=kind, **opts))


def test_relay_chains(store):
    first = relay(store)
    back = relay(store, 'codex:b', 'claude:a')
    other = relay(store, 'codex:d', 'claude:e', 'c2')
    with store.relations._write() as db:
        db.executemany('UPDATE relations SET created_at=?, updated_at=? WHERE rid=?',
                       [(1, 1, first), (3, 3, back), (2, 2, other)])
    expected = [dict(chain_id='c1', keys=['claude:a', 'codex:b'], latest='claude:a', at=3),
                dict(chain_id='c2', keys=['codex:d', 'claude:e'], latest='claude:e', at=2)]
    assert store.relations.relay_chains() == expected
    assert store.relations.relay_chains(1) == expected[:1]
    with store.relations._write() as db:
        db.execute("INSERT INTO relations VALUES('bad','relay','codex','x','codex','y','relay','',4,4,'not json')")
    assert store.relations.relay_chains() == expected


def test_chain_takes_latest_place(store):
    organize(store, pinned=['claude:a'])
    relay(store)
    assert store.get()['pinned'] == ['codex:b']
    assert store.get()['chains'][0]['keys'] == ['claude:a', 'codex:b']


def test_chain_one_place(store):
    organize(store, ['claude:a'], ['codex:b', 'codex:x'])
    relay(store)
    assert store.get()['pinned'] == ['codex:b']
    assert store.get()['groups'][0]['items'] == ['codex:x']


def test_chain_docked_latest_left_alone(store):
    store.relations.link(('codex', 'p'), ('codex', 'b'), 'manual')
    organize(store, pinned=['claude:a'])
    relay(store)
    assert store.get()['pinned'] == ['claude:a']


def test_move_whole_chain(store):
    organize(store, pinned=['codex:b'])
    relay(store)
    state = move(store, 'claude:a', 'group', target_id='grp_g1')
    assert state['pinned'] == []
    assert state['groups'][0]['items'] == ['codex:b']
    state = move(store, 'codex:b', 'ungrouped')
    assert state['pinned'] == state['groups'][0]['items'] == []


def test_reorder_chain_in_group(store):
    organize(store, items=['codex:x', 'codex:b'], sort='updated')
    relay(store)
    state = move(store, 'claude:a', 'group', target_id='grp_g1', index=0)
    assert state['groups'][0]['items'] == ['codex:b', 'codex:x']
    assert state['groups'][0]['sort'] == 'manual'


def test_chain_not_docked(store):
    relay(store)
    with pytest.raises(ValueError, match='接力链里的对话暂时不能挂到别的对话下'):
        move(store, 'codex:b', 'parent', target_id='codex:p')
    assert move(store, 'codex:x', 'parent', target_id='codex:p')['docked']['codex:x'] == 'codex:p'


def test_unpin_chain(store):
    organize(store, pinned=['codex:b'])
    relay(store)
    assert store.apply(dict(action='unpin_item', key='claude:a'))['pinned'] == []


def test_revision_sees_chain(store):
    before = store.revision()
    relay(store)
    assert store.revision() != before
