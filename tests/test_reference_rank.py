import time
from statistics import median
from types import SimpleNamespace

import pytest

import chats
import composer_references as cr
from delegations import Delegations


def row(tid, title=None, **kw):
    return dict(app='codex', id=tid, title=title or tid, updated=kw.pop('updated', 0), **kw)


class FakeDigests:
    def __init__(self):
        self.calls = []
        self.sent = []

    def for_target(self, *args):
        self.calls.append(args)
        return dict(body='摘要', receipt='receipt')

    def mark_sent(self, r):
        self.sent.append(r)

    def handback(self, src, dest, mode, selection):
        return dict(text='结论')

    def wrap(self, kind, body):
        body = body.replace('[遥应·', '［遥应·').replace('[/遥应·', '［/遥应·')
        return f'[遥应·{kind} v1]\n{body}\n[/遥应·{kind} v1]'

    def cached_chars(self, app, tid):
        return 2


@pytest.fixture
def refs(tmp_path, monkeypatch):
    rows = [row('C')]
    history = SimpleNamespace(catalog=lambda: rows, revision=lambda: 7,
                              conversation=lambda *args: dict(messages=[]))
    r = cr.References(history)
    r.delegations = Delegations(tmp_path / 'r.sqlite')
    r.digests = FakeDigests()
    monkeypatch.setattr(chats, 'find', lambda app, tid: row(tid, path='fixture'))
    return r, rows


def search(r, q='', rank='relation'):
    return r.search('codex', 'C', 'chat', q, cwd='', rank=rank)


def test_tiers(refs):
    r, rows = refs
    rows[0].update(cwd='root', children=[row('nested', updated=2)])
    rows += [row('x', updated=3), row('y', updated=1), row('p'), row('a'), row('b'),
             row('g', updated=5), row('f', cwd='root/sub')] + [row(str(i)) for i in range(5)]
    for parent, child in [('C','x'), ('C','y'), ('p','C'), ('p','a'), ('p','b')]:
        r.delegations.link(('codex', parent), ('codex', child), 'side_chat')
    r.layout = SimpleNamespace(get=lambda: dict(groups=[dict(items=['codex:C','codex:g'])]))
    resolved_pages = []

    def statuses(page):
        resolved_pages.append(len(page))
        return [dict(item, status='idle') for item in page]

    r.status_resolver = statuses
    result = search(r)
    items = result['items']
    assert resolved_pages == [len(items)]
    assert all(v['status'] == 'idle' and v['digest_chars'] == 2 and v['full_chars'] is None for v in items)
    assert all('cwd' not in v and 'path' not in v for v in items)
    assert [v['id'] for v in items] == ['x','nested','y','p','a','b','g','f','0','1','2','3','4']
    assert [v['tier'] for v in items] == [1]*3+[2]*3+[3]*2+[4]*5
    assert [v['relation'] for v in items] == ['child']*3+['parent','sibling','sibling','group','folder']+['other']*5
    assert [v['rel_kind'] for v in items] == ['side_chat','subagent']+['side_chat']*4+[None]*7
    assert result['tiers'] == [dict(tier=i,count=n) for i,n in enumerate([3,3,2,5],1)]
    assert result['all_children']['count'] == 3


def test_query(refs):
    r, rows = refs
    rows.extend([row('xyz1234','发送队列'),row('b','队列发送'),row('c','先发后队')])
    rows[0]['children'] = [row('kid','无关')]
    items = search(r,'发送')['items']
    assert [x['id'] for x in items] == ['xyz1234','b']
    assert items[0]['match_ranges'] == [[0,2]]
    indexed = r._index.rows['codex','xyz1234']
    assert cr._score('发送',indexed)[0] == 3
    assert cr._score('发送',r._index.rows['codex','b'])[0] == 2
    assert cr._score('发队',indexed) == (1, [[0,1],[2,3]])
    assert search(r,'codex')['total'] == 4
    assert search(r,'xyz123')['total'] == 1
    assert search(r,'毫无交集')['items'] == []
    rows.append(row('new','新标题'))
    assert search(r,'新标题')['total'] == 0
    r.history.revision = lambda: 8
    assert search(r,'新标题')['total'] == 1


def test_pinyin(refs):
    if cr.lazy_pinyin is None:
        pytest.skip('pypinyin unavailable')
    r, rows = refs
    rows.append(row('x','回车规则'))
    assert search(r,'hcgz')['total'] == 1
    assert cr._score('hcgz', r._index.rows['codex','x']) == (3, [])


def test_recent_references(refs):
    r, rows = refs
    rows.extend([row('a', updated=90), row('x'), row('y')])
    for tid in ['x','y']:
        r.delegations.touch_reference(('codex','C'), ('codex',tid), 'chat')
        assert search(r)['items'][0]['id'] == tid
        time.sleep(.005)


def test_compat(refs):
    r, rows = refs
    rows.extend(row(str(i),updated=i) for i in reversed(range(40)))
    page = r.search('codex','C','chat',cwd='')
    assert page == search(r,rank='bogus')
    assert set(page) == {'items','has_more','next_offset','total'}
    assert [v['updated'] for v in page['items']] == list(range(39,9,-1))
    assert set(page['items'][0]) == set('kind app id title folder updated created pinned description'.split())


def test_speed(refs):
    r, rows = refs
    rows.extend(row(f'{i:06d}', '回车规则' if i%2 else '发送队列') for i in range(1999))
    rows[0]['children'] = rows[1:51]
    search(r)
    times = []
    for i in range(100):
        start = time.perf_counter()
        search(r, ('','发','hcgz','000123')[i%4])
        times.append((time.perf_counter()-start)*1000)
    p95 = sorted(times)[94]
    print(f'p50={median(times):.2f}ms p95={p95:.2f}ms')
    assert p95 < 50


def test_resolve_digest(refs):
    r, _ = refs
    ref = dict(kind='chat',app='codex',id='x',carry='position')
    with pytest.raises(chats.ChatError):
        r.compose('codex','C','x'*chats.MAX_TEXT,[ref])
    assert not r.digests.sent
    msg, _ = r.compose('codex','C','正文',[ref])
    rest, blocks = chats.split_teleply_blocks(msg)
    assert msg.startswith('[遥应·引用 v1]') and rest == '正文' and len(blocks)==1
    assert '用户选定的对话参考' not in msg and r.digests.calls[-1][-2]=='position'
    assert r.digests.sent == ['receipt']
    ref['carry']='bogus'
    with pytest.raises(chats.ChatError):
        r.compose('codex','C','正文',[ref])
    r.digests = None
    assert '用户选定的对话参考' in r.compose('codex','C','正文',[ref])[0]


def test_unreadable_conversation_is_a_clear_error(refs):
    # 12-14 E2 merge: a record that cannot be read answers with the old 400 message, not a server error
    from chat_history import HistoryError
    r, _ = refs
    def broken(*args):
        raise HistoryError('记录文件不见了\n第二行')
    r.digests.for_target = broken
    r.digests.handback = broken
    with pytest.raises(chats.ChatError, match='引用的对话读不出来，去掉这条引用再发：记录文件不见了$'):
        r.compose('codex', 'C', '正文', [dict(kind='chat', app='codex', id='x')])
    with pytest.raises(chats.ChatError, match='交回结论读不出来'):
        r.compose('codex', 'C', '正文', [dict(kind='handback', app='codex', id='x', mode='smart')])


def test_handback_ref(refs):
    r, _ = refs
    ref = dict(kind='handback',app='codex',id='x',mode='smart')
    assert r.compose('codex','C','正文',[ref])[0].startswith('[遥应·交回结论 v1]')
    with pytest.raises(chats.ChatError,match='最多带 3 条'):
        r.compose('codex','C','正文',[dict(ref,id=str(i)) for i in range(4)])
    r.digests = None
    with pytest.raises(chats.ChatError,match='交回结论暂时用不了，请先去掉它再发'):
        r.compose('codex','C','正文',[ref])


def test_touch_reference(refs):
    r, _ = refs
    d = r.delegations
    rev = d.revision()
    selections = [dict(kind='quote',source=dict(app='codex',id='q'),text='引文'),
                  dict(kind='chat',app='codex',id='x')]
    r.compose('codex','C','正文',selections)
    old = {x['to_id']:x for x in d.references_from('codex','C')}
    assert {k:v['source'] for k,v in old.items()} == {'q':'quote','x':'chat'}
    r.compose('codex','','正文',selections)
    assert not d.references_from('codex','')
    time.sleep(.005)
    d.touch_reference(('codex','C'), ('codex','x'), 'chat')
    again = d.references_from('codex','C')
    assert len(again)==2 and again[0]['updated_at'] > old['x']['updated_at']
    assert not d.child_edges('codex','C') and not d.parent_edge('codex','x')
    assert not d.docked_map() and not d.all_links() and rev == d.revision()
