import hashlib
import json
import os
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

import chats
import composer_references as cr
import console_layout
import delegations
import digests


def _row(tid, title=None, app='codex', updated=0, **kw):
    return dict(app=app, id=tid, title=title or tid, updated=updated, **kw)


class CountingHistory:
    def __init__(self, rows, rev=1):
        self.rows = rows
        self._rev = rev
        self.catalog_calls = 0
        self.revision_calls = 0

    def revision(self):
        self.revision_calls += 1
        return self._rev

    def bump(self, rev=None):
        self._rev = self._rev + 1 if rev is None else rev

    def catalog(self):
        self.catalog_calls += 1
        return list(self.rows)

    def conversation(self, app, tid, limit=60, lite=True):
        return dict(
            messages=[
                dict(id='m1', role='user', text=f'目标 {tid}'),
                dict(id='m2', role='assistant', text=f'结论 {tid}'),
            ],
            has_more=False,
            checklist=dict(items=[]),
            status='idle',
        )


def _setup_synthetic(tmp_path, monkeypatch, rows, rev=1):
    history = CountingHistory(rows, rev=rev)
    store = delegations.Delegations(tmp_path / 'delegations.sqlite')
    layout = console_layout.ConsoleLayoutStore(tmp_path / 'console-layout.json', relations=store)
    digest_store = digests.Digests(history, data_dir=tmp_path)
    refs = cr.References(history, home=tmp_path)
    refs.delegations = store
    refs.layout = layout
    refs.digests = digest_store

    def fake_find(app, tid):
        for item in history.rows:
            if item['app'] == app and item['id'] == tid:
                return item
            for child in item.get('children') or ():
                if child.get('app', item['app']) == app and child['id'] == tid:
                    return {'app': app} | child
        raise chats.ChatError('找不到这个对话')

    monkeypatch.setattr(chats, 'find', fake_find)
    return refs, history, store, layout, digest_store


def test_pagination_and_repeat_query_avoid_rescan_and_file_reads(tmp_path, monkeypatch):
    root_dir = tmp_path / 'workspace'
    sub_dir = root_dir / 'sub'
    sub_dir.mkdir(parents=True)

    rows = [
        _row('C', '当前会话', cwd=str(root_dir), updated=500, children=[_row('nested', '子代理', updated=450)]),
        _row('p', '父对话', updated=490),
        _row('sib', '兄弟对话', updated=480),
        _row('kid', '挂靠子对话', updated=470),
        _row('grp', '同组对话', updated=460),
        _row('fld', '同目录对话', cwd=str(sub_dir), updated=455),
    ]
    rows += [_row(f'other-{i:03d}', f'普通任务 {i:03d}', updated=300 - i) for i in range(94)]

    refs, history, store, layout, digest_store = _setup_synthetic(tmp_path, monkeypatch, rows)
    store.link(('codex', 'p'), ('codex', 'C'), 'explicit')
    store.link(('codex', 'p'), ('codex', 'sib'), 'explicit')
    store.link(('codex', 'C'), ('codex', 'kid'), 'side_chat')
    layout.apply(dict(action='create_group', name='合成组', items=['codex:C', 'codex:grp']))

    # Create only 2 real digest files; the other 98 conversations have no digest file on disk.
    digest_store.get('codex', 'kid')
    digest_store.get('codex', 'other-000')
    digest_store.cache.clear()  # Force cold disk discovery on first _ranked call.

    counters = dict(layout_get=0, layout_read=0, child_edges=0, parent_edge=0,
                    score_only=0, cached_chars=0, digest_read=0)

    orig_layout_get = layout.get
    def counted_layout_get():
        counters['layout_get'] += 1
        return orig_layout_get()
    monkeypatch.setattr(layout, 'get', counted_layout_get)

    orig_child_edges = store.child_edges
    def counted_child_edges(*args):
        counters['child_edges'] += 1
        return orig_child_edges(*args)
    monkeypatch.setattr(store, 'child_edges', counted_child_edges)

    orig_parent_edge = store.parent_edge
    def counted_parent_edge(*args):
        counters['parent_edge'] += 1
        return orig_parent_edge(*args)
    monkeypatch.setattr(store, 'parent_edge', counted_parent_edge)

    orig_score_only = cr._score_only
    def counted_score_only(*args):
        counters['score_only'] += 1
        return orig_score_only(*args)
    monkeypatch.setattr(cr, '_score_only', counted_score_only)

    orig_cached_chars = digest_store.cached_chars
    def counted_cached_chars(*args):
        counters['cached_chars'] += 1
        return orig_cached_chars(*args)
    monkeypatch.setattr(digest_store, 'cached_chars', counted_cached_chars)

    orig_read_text = Path.read_text
    layout_path = layout.path.resolve()
    digests_root = digest_store.root.resolve()
    def counted_read_text(self, *args, **kwargs):
        resolved = self.resolve()
        if resolved == layout_path:
            counters['layout_read'] += 1
        elif resolved.is_relative_to(digests_root) and resolved.suffix == '.json':
            counters['digest_read'] += 1
        return orig_read_text(self, *args, **kwargs)
    monkeypatch.setattr(Path, 'read_text', counted_read_text)

    # Page 1..4 for empty query
    pages = [refs.search('codex', 'C', 'chat', '', offset=off, rank='relation') for off in (0, 30, 60, 90)]
    seen_ids = [item['id'] for page in pages for item in page['items']]

    assert len(seen_ids) == 100  # 101 total (including nested) minus self 'C'
    assert len(set(seen_ids)) == 100
    assert [p['has_more'] for p in pages] == [True, True, True, False]
    assert [p['next_offset'] for p in pages] == [30, 60, 90, 120]
    assert pages[0]['tiers'] == [
        dict(tier=1, count=2),
        dict(tier=2, count=2),
        dict(tier=3, count=2),
        dict(tier=4, count=94),
    ]
    assert pages[0]['all_children']['count'] == 2
    assert [x['id'] for x in pages[0]['items'][:6]] == ['kid', 'nested', 'p', 'sib', 'grp', 'fld']
    by_id = {x['id']: x for x in pages[0]['items']}
    assert isinstance(by_id['kid']['digest_chars'], int) and by_id['kid']['digest_chars'] > 0
    assert isinstance(by_id['other-000']['digest_chars'], int) and by_id['other-000']['digest_chars'] > 0
    assert by_id['other-001']['digest_chars'] is None

    # Across all 4 pages: single catalog read, single layout.get, single relation fetch,
    # zero _score_only calls on empty query, and digest_read ONLY for the 2 existing digest files!
    assert history.catalog_calls == 1
    assert counters['layout_get'] == 1
    assert counters['child_edges'] == 2  # current + parent once
    assert counters['parent_edge'] == 1
    assert counters['score_only'] == 0
    assert counters['cached_chars'] == 2
    assert counters['digest_read'] == 2

    # Repeat page 1 and page 2: ZERO additional file reads, ZERO layout.get, ZERO relation queries.
    before = dict(counters)
    before_cat = history.catalog_calls
    again1 = refs.search('codex', 'C', 'chat', '', offset=0, rank='relation')
    again2 = refs.search('codex', 'C', 'chat', '', offset=30, rank='relation')
    assert [x['id'] for x in again1['items']] == [x['id'] for x in pages[0]['items']]
    assert [x['id'] for x in again2['items']] == [x['id'] for x in pages[1]['items']]
    assert history.catalog_calls == before_cat
    assert counters['layout_get'] == before['layout_get']
    assert counters['layout_read'] == before['layout_read']
    assert counters['child_edges'] == before['child_edges']
    assert counters['parent_edge'] == before['parent_edge']
    assert counters['digest_read'] == before['digest_read']  # in-memory digest cache hit, 0 disk reads

    # Non-empty query pagination: page 2 reuses cached ranked hits with 0 extra _score_only calls.
    q1 = refs.search('codex', 'C', 'chat', '普通任务', offset=0, rank='relation')
    scored_after_q1 = counters['score_only']
    assert q1['total'] == 94 and q1['has_more'] is True
    q2 = refs.search('codex', 'C', 'chat', '普通任务', offset=30, rank='relation')
    assert counters['score_only'] == scored_after_q1
    assert len(q2['items']) == 30 and q2['total'] == 94


def test_prefix_query_narrowing_reduces_scoring_work(tmp_path, monkeypatch):
    rows = [_row('C', '当前')]
    rows += [_row(f's-{i}', f'发送队列任务 {i}', updated=500 - i) for i in range(12)]
    rows += [_row(f'f-{i}', f'发送通知 {i}', updated=400 - i) for i in range(18)]
    rows += [_row(f'u-{i}', f'其他无关内容 {i}', updated=300 - i) for i in range(270)]
    rows.append(_row('dash', 'A-B 标题', updated=600))

    refs, _, _, _, _ = _setup_synthetic(tmp_path, monkeypatch, rows)
    score_calls = 0
    orig_score_only = cr._score_only

    def counted(*args):
        nonlocal score_calls
        score_calls += 1
        return orig_score_only(*args)

    monkeypatch.setattr(cr, '_score_only', counted)

    r1 = refs.search('codex', 'C', 'chat', '发', rank='relation')
    c1 = score_calls
    assert r1['total'] == 30
    assert c1 == 301  # full scan once

    r2 = refs.search('codex', 'C', 'chat', '发送', rank='relation')
    c2 = score_calls - c1
    assert r2['total'] == 30
    assert c2 == 30  # narrowed from '发' instead of scanning 301 rows

    r3 = refs.search('codex', 'C', 'chat', '发送队', rank='relation')
    c3 = score_calls - c1 - c2
    assert r3['total'] == 12
    assert c3 == 30  # narrowed from '发送'

    # Repeating '发送' hits cache with 0 scoring work.
    before_repeat = score_calls
    r2_again = refs.search('codex', 'C', 'chat', '发送', rank='relation')
    assert score_calls == before_repeat
    assert [x['id'] for x in r2_again['items']] == [x['id'] for x in r2['items']]

    # Normalized query cache hit still computes distinct match_ranges for different literal punctuation.
    r_ab = refs.search('codex', 'C', 'chat', 'AB', rank='relation')
    after_ab = score_calls
    r_dash = refs.search('codex', 'C', 'chat', 'a-b', rank='relation')
    assert score_calls == after_ab  # reused cached scan for normalized 'ab'
    assert r_ab['items'][0]['id'] == 'dash' and r_ab['items'][0]['match_ranges'] == []
    assert r_dash['items'][0]['id'] == 'dash' and r_dash['items'][0]['match_ranges'] == [[0, 3]]


def test_incremental_index_reuses_unchanged_rows_on_revision_bump(tmp_path, monkeypatch):
    rows = [_row('C', '当前对话')] + [_row(f't-{i:03d}', f'项目计划 {i:03d}', updated=i) for i in range(100)]
    refs, history, _, _, _ = _setup_synthetic(tmp_path, monkeypatch, rows, rev=1)

    pinyin_calls = 0
    if cr.lazy_pinyin is not None:
        orig_pinyin = cr.lazy_pinyin
        def counted_pinyin(*args, **kwargs):
            nonlocal pinyin_calls
            pinyin_calls += 1
            return orig_pinyin(*args, **kwargs)
        monkeypatch.setattr(cr, 'lazy_pinyin', counted_pinyin)

    norm_calls = 0
    orig_norm = cr.normalize
    def counted_norm(val):
        nonlocal norm_calls
        norm_calls += 1
        return orig_norm(val)
    monkeypatch.setattr(cr, 'normalize', counted_norm)

    res1 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert res1['total'] == 100
    initial_pinyin = pinyin_calls
    initial_norm = norm_calls

    # Mutate one row IN PLACE and append one new row, then bump revision.
    rows[1]['title'] = '已改名的新标题'
    rows.append(_row('t-new', '刚新建的对话', updated=999))
    history.bump()

    res2 = refs.search('codex', 'C', 'chat', '已改名', rank='relation')
    assert [x['id'] for x in res2['items']] == ['t-000']
    assert refs.search('codex', 'C', 'chat', '项目计划 000', rank='relation')['total'] == 0
    assert refs.search('codex', 'C', 'chat', '刚新建', rank='relation')['total'] == 1

    # Incremental rebuild only recomputed the 2 changed/added rows, not all 102 rows.
    if cr.lazy_pinyin is not None:
        assert initial_pinyin >= 100
        assert pinyin_calls - initial_pinyin == 2
    assert norm_calls - initial_norm < 20


def test_timely_invalidation_for_history_delegations_layout_recent_and_digests(tmp_path, monkeypatch):
    rows = [
        _row('C', '当前对话', updated=100),
        _row('a', '候选甲', updated=90),
        _row('b', '候选乙', updated=80),
        _row('c', '候选丙', updated=70),
    ]
    refs, history, store, layout, digest_store = _setup_synthetic(tmp_path, monkeypatch, rows, rev=1)

    # Baseline: all 3 in tier 4
    r0 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert [(x['id'], x['tier'], x['relation']) for x in r0['items']] == [
        ('a', 4, 'other'), ('b', 4, 'other'), ('c', 4, 'other'),
    ]
    assert all(x['digest_chars'] is None for x in r0['items'])

    # 1) Delegation link promotes 'c' to tier 1 immediately; unlink demotes it back immediately.
    store.link(('codex', 'C'), ('codex', 'c'), 'side_chat')
    r1 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert r1['items'][0]['id'] == 'c' and r1['items'][0]['tier'] == 1 and r1['all_children']['count'] == 1
    store.unlink('codex', 'c')
    r2 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert r2['items'][0]['id'] == 'a' and r2['all_children'] is None

    # 2) Layout group change promotes 'b' to tier 3 immediately, and deleting group reverts it.
    created = layout.apply(dict(action='create_group', name='测试组', items=['codex:C', 'codex:b']))
    gid = created['created_group_id']
    r3 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert (r3['items'][0]['id'], r3['items'][0]['tier'], r3['items'][0]['relation']) == ('b', 3, 'group')
    layout.apply(dict(action='delete_group', group_id=gid))
    r4 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert (r4['items'][0]['id'], r4['items'][0]['tier']) == ('a', 4)

    # 3) touch_reference does not bump store.revision(), yet immediately reorders tier 4 without rescanning.
    rev_before = store.revision()
    store.touch_reference(('codex', 'C'), ('codex', 'c'), 'chat')
    assert store.revision() == rev_before
    r5 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert r5['items'][0]['id'] == 'c'
    time.sleep(0.005)
    store.touch_reference(('codex', 'C'), ('codex', 'b'), 'quote')
    r6 = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert [x['id'] for x in r6['items'][:2]] == ['b', 'c']

    # 4) Digest creation (both via Digests.get and via direct file creation on disk) invalidates immediately.
    digest_store.get('codex', 'a')
    r7 = refs.search('codex', 'C', 'chat', '', rank='relation')
    by_id = {x['id']: x for x in r7['items']}
    assert isinstance(by_id['a']['digest_chars'], int) and by_id['a']['digest_chars'] > 0
    assert by_id['b']['digest_chars'] is None

    # Write digest JSON directly on disk for 'b' (bypassing digest_store.cache)
    ext_file = digest_store.root / 'codex' / (hashlib.sha1(b'b').hexdigest() + '.json')
    ext_file.parent.mkdir(parents=True, exist_ok=True)
    ext_file.write_text(json.dumps(dict(smart='外部写入摘要内容')), encoding='utf-8')
    r8 = refs.search('codex', 'C', 'chat', '', rank='relation')
    by_id8 = {x['id']: x for x in r8['items']}
    assert by_id8['b']['digest_chars'] == len('外部写入摘要内容')

    # 5) History change + revision bump invalidates immediately.
    rows.append(_row('d', '新增候选丁', updated=999))
    history.bump()
    r9 = refs.search('codex', 'C', 'chat', '新增候选丁', rank='relation')
    assert [x['id'] for x in r9['items']] == ['d']


def test_lock_separation_and_singleflight_under_concurrency(tmp_path, monkeypatch):
    skill_file = tmp_path / '.codex' / 'skills' / 'demo' / 'SKILL.md'
    skill_file.parent.mkdir(parents=True)
    skill_file.write_text('---\nname: demo-skill\ndescription: synthetic test skill\n---\nBody', encoding='utf-8')
    project_dir = tmp_path / 'proj'
    project_dir.mkdir()

    rows = [_row('C', '当前', cwd=str(project_dir)), _row('x', '目标对话', updated=10)]
    refs, history, _, _, _ = _setup_synthetic(tmp_path, monkeypatch, rows, rev=1)

    entered = threading.Event()
    release = threading.Event()
    orig_catalog = history.catalog

    def slow_catalog():
        entered.set()
        assert release.wait(timeout=5)
        return orig_catalog()

    monkeypatch.setattr(history, 'catalog', slow_catalog)

    results = []
    errors = []

    def worker():
        try:
            results.append(refs.search('codex', 'C', 'chat', '', rank='relation'))
        except Exception as exc:
            errors.append(exc)

    threads = [threading.Thread(target=worker) for _ in range(4)]
    for t in threads:
        t.start()

    assert entered.wait(timeout=5)
    # While history.catalog() is blocked, neither self.lock nor self._index_lock is held.
    assert refs.lock.acquire(blocking=False)
    refs.lock.release()
    assert refs._index_lock.acquire(blocking=False)
    refs._index_lock.release()

    # Skill discovery runs concurrently without being blocked by _ranked's slow catalog build.
    skill_res = refs.search('codex', 'C', 'skill', 'demo', cwd=str(project_dir))
    assert [item['name'] for item in skill_res['items']] == ['demo-skill']

    # Give sibling threads a moment to join the singleflight waiter, then release catalog().
    time.sleep(0.05)
    release.set()
    for t in threads:
        t.join(timeout=5)
        assert not t.is_alive()

    assert not errors
    assert len(results) == 4
    assert history.catalog_calls == 1  # Coalesced into a single catalog build!
    assert all([x['id'] for x in res['items']] == ['x'] for res in results)

    # Conversely, holding self.lock (skill scan in progress) does NOT block a warm _ranked call.
    ranked_done = threading.Event()
    ranked_out = []

    def run_ranked():
        ranked_out.append(refs.search('codex', 'C', 'chat', '', rank='relation'))
        ranked_done.set()

    with refs.lock:
        t = threading.Thread(target=run_ranked)
        t.start()
        assert ranked_done.wait(timeout=2)
        t.join(timeout=2)
    assert [x['id'] for x in ranked_out[0]['items']] == ['x']


def test_source_validation_and_no_sensitive_path_leak(tmp_path, monkeypatch):
    secret_dir = tmp_path / 'private_vault_999'
    secret_file = secret_dir / 'secret_rollout.jsonl'
    secret_dir.mkdir()
    secret_file.write_text('', encoding='utf-8')

    rows = [
        _row('C', '当前对话', cwd=str(secret_dir), path=str(secret_file), updated=100),
        _row('other', '同目录对话', cwd=str(secret_dir), path=str(secret_file), folder='proj', updated=90),
    ]
    refs, _, _, _, _ = _setup_synthetic(tmp_path, monkeypatch, rows, rev=1)

    # Warm the cache first.
    res = refs.search('codex', 'C', 'chat', '', rank='relation')
    assert len(res['items']) == 1
    assert 'cwd' not in res['items'][0] and 'path' not in res['items'][0]
    serialized = json.dumps(res, ensure_ascii=False)
    assert str(secret_dir) not in serialized
    assert str(secret_file) not in serialized
    assert 'private_vault_999' not in serialized

    # Source validation (chats.find) MUST NOT be skipped even after cache is warm.
    with pytest.raises(chats.ChatError):
        refs.search('codex', 'nonexistent-source', 'chat', '', rank='relation')


def test_tier_and_pagination_parity_with_reference_oracle(tmp_path, monkeypatch):
    base = tmp_path / 'proj'
    nested = base / 'child'
    unrelated = tmp_path / 'elsewhere'
    nested.mkdir(parents=True)
    unrelated.mkdir()

    rows = [
        _row('C', '当前', cwd=str(base), updated=500, children=[_row('sub1', '队列子代理', updated=210)]),
        _row('parent', '发送父节点', updated=300),
        _row('sib1', '发送兄弟一', updated=290),
        _row('sib2', '队列兄弟二', updated=280),
        _row('kid1', '发送子一', updated=270),
        _row('kid2', '队列发送子二', updated=260),
        _row('grp1', '发送组员', updated=250),
        _row('fld1', '队列目录', cwd=str(nested), updated=240),
    ]
    for i in range(45):
        title = ('发送队列' if i % 3 == 0 else ('队列发送' if i % 3 == 1 else '先发后队')) + f' {i:02d}'
        rows.append(_row(f't4-{i:02d}', title, cwd=str(unrelated), updated=100 + i))

    refs, _, store, layout, _ = _setup_synthetic(tmp_path, monkeypatch, rows, rev=1)
    store.link(('codex', 'parent'), ('codex', 'C'), 'explicit')
    store.link(('codex', 'parent'), ('codex', 'sib1'), 'explicit')
    store.link(('codex', 'parent'), ('codex', 'sib2'), 'manual')
    store.link(('codex', 'C'), ('codex', 'kid1'), 'side_chat')
    store.link(('codex', 'C'), ('codex', 'kid2'), 'fork')
    layout.apply(dict(action='create_group', name='联验组', items=['codex:C', 'codex:grp1']))
    store.touch_reference(('codex', 'C'), ('codex', 't4-03'), 'chat')
    time.sleep(0.005)
    store.touch_reference(('codex', 'C'), ('codex', 't4-01'), 'quote')
    time.sleep(0.005)
    store.touch_reference(('codex', 'C'), ('codex', 't4-02'), 'chat')

    def oracle(query):
        idx = cr._ChatIndex(rows)
        cur = ('codex', 'C')
        rels = {}

        def add(k, tier, rel, kind=None):
            if k != cur and k in idx.rows:
                rels.setdefault(k, (tier, rel, kind))

        def kids(p, tier, rel):
            for e in store.child_edges(*p):
                add((e['to_app'], e['to_id']), tier, rel, delegations.TREE_KIND.get(e['source'], 'delegated'))
            if p in idx.rows:
                for ch in idx.rows[p].data.get('children') or ():
                    add((ch.get('app', p[0]), ch['id']), tier, rel, ch.get('kind') or 'subagent')

        kids(cur, 1, 'child')
        rec = idx.rows.get(cur)
        pe = store.parent_edge(*cur)
        parent = (pe['from_app'], pe['from_id']) if pe else ('codex', rec.data.get('parent') if rec else None)
        if parent in idx.rows:
            add(parent, 2, 'parent', delegations.TREE_KIND.get(pe['source'], 'delegated') if pe else 'subagent')
            kids(parent, 2, 'sibling')
        for g in layout.get()['groups']:
            if 'codex:C' in g['items']:
                for m in g['items']:
                    add(tuple(m.split(':', 1)), 3, 'group')
                break
        recent = {(r['to_app'], r['to_id']): r['updated_at'] for r in store.references_from(*cur)}
        hits = []
        counts = [0, 0, 0, 0]
        cwd = rec.cwd if rec else ''
        for k, row in idx.rows.items():
            if k == cur:
                continue
            sc, rng = cr._score(query, row)
            if not sc:
                continue
            if cwd and row.cwd and (cwd == row.cwd or cwd.startswith(row.cwd.rstrip(os.sep) + os.sep)
                                    or row.cwd.startswith(cwd.rstrip(os.sep) + os.sep)):
                add(k, 3, 'folder')
            tier, rel, kind = rels.get(k, (4, 'other', None))
            counts[tier - 1] += 1
            order = (tier, -sc, rel == 'sibling', tier == 4 and k not in recent,
                     -recent.get(k, 0) if tier == 4 else 0, -(row.data.get('updated') or 0), k)
            hits.append((order, k, tier, rel, kind, rng))
        hits.sort()
        return [(k[1], tier, rel, kind, rng) for _, k, tier, rel, kind, rng in hits], counts

    for query in ('', '发', '发送', '发送队列', '发队', '队列', '01', '毫无交集'):
        expected, exp_counts = oracle(query)
        actual = []
        offset = 0
        while True:
            page = refs.search('codex', 'C', 'chat', query, offset=offset, rank='relation')
            assert page['total'] == len(expected)
            assert page['tiers'] == [dict(tier=i, count=c) for i, c in enumerate(exp_counts, 1)]
            actual.extend((x['id'], x['tier'], x['relation'], x['rel_kind'], x['match_ranges']) for x in page['items'])
            if not page['has_more']:
                break
            offset = page['next_offset']
        assert actual == expected
