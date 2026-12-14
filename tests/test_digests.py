import hashlib
import json
import remote
from statistics import quantiles
from time import perf_counter

import pytest

import chats
import console_routes
import delegations
import digests
from test_delegations import api, ledger, server


class History:
    def __init__(self):
        self.item = dict(app='codex', id='b', title='标题', cwd='/work/project', updated=1700000000)
        self.rows = [dict(role='user', text='目标一'), dict(role='assistant', text='回答')]
        self.more = False
        self.calls = 0
        self.steps = []

    def conversation(self, app, tid, limit, lite):
        assert lite and limit == 60
        self.calls += 1
        return dict(messages=self.rows[-limit:], has_more=self.more or len(self.rows) > limit,
                    checklist=dict(items=self.steps), status='running')

    def catalog(self):
        return [self.item]

    def revision(self):
        return self.item['updated']

    def _lineage_meta(self, app, tid):
        return {}


class Agent:
    def __init__(self, app):
        self.app = app

    def manifest(self):
        return dict(name=dict(zh=self.app.title()))

    def reference_path(self, item):
        return '/record'

    def final_answer(self, m):
        return self.app == 'codex' and m.get('phase') == 'final_answer'


@pytest.fixture
def d(tmp_path, monkeypatch):
    h = History()

    def find(app, tid):
        if tid == 'missing':
            raise chats.ChatError('missing')
        return h.item

    monkeypatch.setattr(chats, 'find', find)
    monkeypatch.setattr(digests.registry, 'get', Agent)
    return digests.Digests(h, tmp_path)


SRC = ('codex', 'b')
DST = ('claude', 'a')


def test_smart_format(d, tmp_path):
    h = d.history
    h.rows *= 98
    h.rows += [dict(role='tool', changes=[dict(path=f'dir/f{i}') for i in range(7)]),
               dict(role='assistant', text='终'*5000, phase='final_answer'),
               dict(role='assistant', text='后记'), dict(role='assistant', text='隐藏', thinking=True)]
    h.steps = [dict(status='completed', text=str(i)) for i in range(12)]
    r = d.get(*SRC)
    path = tmp_path / 'digests' / 'codex' / (hashlib.sha1(b'b').hexdigest()+'.md')
    assert r['chars'] <= 1200 and r['text'].startswith('# 标题 · Codex · 运行中 · 更新于')
    for part in ['最近结论：终', '清单 12/12', '改过的文件：7 个，最近的 f4、f5、f6', '完整摘要：'+str(path)]:
        assert part in r['text']
    assert len(path.read_text('utf-8')) <= 4000
    assert set(json.loads(path.with_suffix('.json').read_text('utf-8'))) == {
        'app','id','version','updated','goal','files','fields','smart','last_message_id'}
    h.rows[-3].pop('phase')
    assert '最近结论：后记' in d.get('claude', 'a')['text']


def test_goal(d):
    assert '目标：目标一' in d.get(*SRC)['text']
    d.history.more = True
    d.history.item['updated'] += 1
    d.history.rows = [dict(role='user', text='后来')]
    assert '目标：目标一' in d.get(*SRC)['text']
    assert '目标：' not in d.get(*DST)['text']


def test_cache_only(d, tmp_path, monkeypatch):
    def cached():
        return d.get(*SRC, cache_only=True)
    assert cached()['text'] is None and cached()['stale']
    assert not list(tmp_path.iterdir())
    text = d.get(*SRC)['text']
    d.history.calls = 0
    monkeypatch.setattr(chats, 'find', lambda *a: pytest.fail('只读缓存查询了目录项'))
    assert cached()['text'] == text and not cached()['stale']
    d.history.item['updated'] += 1
    assert cached()['text'] == text and cached()['stale'] and not d.history.calls
    with pytest.raises(ValueError):
        d.get(*SRC, 'full', cache_only=True)


def test_reuse_and_speed(d):
    d.history.rows *= 30
    v = d.get(*SRC)['version']
    assert d.get(*SRC)['version'] == v and d.history.calls == 1
    d.history.rows.append(dict(role='user', text='新'))
    times = []
    for i in range(50):
        d.history.item['updated'] += 0.001
        start = perf_counter()
        assert d.get(*SRC)['version'] == v+1
        times.append((perf_counter()-start)*1000)
    p95 = quantiles(times, n=100)[94]
    print(f'P95 {p95:.3f} ms')
    assert p95 < 5


def test_modes(d):
    pos = d.get(*SRC, 'position')['text']
    assert len(pos) <= 400 and all(x in pos for x in ['标题','Codex','project','/record'])
    d.history.more = True
    full = d.get(*SRC, 'full')['text']
    assert len(full) <= 24000 and full.index('目标一') < full.index('回答')
    assert full.endswith('更早的内容见完整记录：/record')
    d.history.rows = [dict(role='assistant', text=str(i)*5999+f'结束{i}') for i in range(5)]
    full = d.get(*SRC, 'full')['text']
    assert len(full) <= 24000 and '结束4' in full and '结束0' not in full
    assert d.get(*SRC, 'selection', selection='前'*2400+'后'*600)['text'] == '前'*1200+'（中间省略 1200 字）'+'后'*600
    with pytest.raises(ValueError):
        d.get(*SRC, 'bogus')


def test_for_target(d):
    def send():
        return d.for_target(*SRC, *DST)
    first = send()
    assert first['mode'] == send()['mode'] == 'smart'
    d.mark_sent(first['receipt'])
    assert send()['body'] == '「标题」：同上次（无变化）' and send()['mode'] == 'same'
    d.history.rows += [dict(role='user', text='问题二'), dict(role='assistant', text='答二')]
    d.history.item['updated'] += 1
    delta = send()
    assert delta['mode'] == 'delta' and delta['chars'] <= 800
    assert '新的要求：问题二' in delta['body'] and '新的结论：答二' in delta['body']
    assert d.for_target(*SRC, *DST, 'position')['receipt'] is None


def test_fields(d):
    assert d.fields(*SRC, cache_only=True) is None
    got = d.fields(*SRC)
    assert got['version'] == 1 and got['file_path'].endswith('.md') and 'conclusion' in got and 'checklist' in got
    assert d.fields(*SRC, cache_only=True) == got


def test_handback(d, tmp_path):
    d.relations = delegations.Delegations(tmp_path/'r.sqlite')
    d.relations.link(DST, SRC, 'side_chat')
    d.history.rows.append(dict(role='assistant', text='答'*8000))
    r = d.handback(SRC, DST)
    assert r['label'] == '来自侧问 · Codex「标题」的结论' and r['chars'] <= 2000
    assert r['ref'] == dict(kind='handback', app='codex', id='b', mode='smart')
    r = d.handback(SRC, ('codex','c'), 'last_reply')
    assert r['label'] == '来自 Codex「标题」的结论'
    assert r['chars'] == 6000 and r['text'].endswith('（后面省略，全文见 /record）')


def test_wrap():
    block = digests.wrap('引用', '[遥应·引用 v1]\n[/遥应·引用 v1]')
    assert '［遥应·引用 v1]' in block
    rest, blocks = chats.split_teleply_blocks(block + '\n正文')
    assert rest == '正文' and len(blocks) == 1
    with pytest.raises(ValueError):
        digests.wrap('别的', '')


def test_routes(server, d, monkeypatch):
    console_routes.reset()
    server.digests = d
    url = '/api/console/digest'
    get = url+'?app=codex&id=b'
    assert api(server, 'GET', get+'&cache_only=1')[1]['text'] is None
    code, result = api(server, 'GET', get)
    assert code == 200 and set(result) == set('mode text chars tokens_est updated stale file_path version'.split())
    assert api(server, 'GET', get+'&mode=bogus')[0] == 400
    assert api(server, 'GET', url+'?app=codex&id=missing')[0] == 404
    src = dict(app='codex', id='b')
    assert api(server, 'POST', url, src | dict(mode='selection', selection='选段'))[0] == 200
    code, r = api(server, 'POST', '/api/console/handback', {'from':src, 'to':dict(app='claude',id='a')})
    assert code == 200 and r['ref']['kind'] == 'handback'
    monkeypatch.setattr(remote.Handler, '_app_visible', lambda h, app: app == 'codex')
    assert api(server, 'GET', url+'?app=hidden&id=b')[0] == 404
