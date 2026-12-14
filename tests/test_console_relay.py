import time
import uuid
from types import SimpleNamespace

import pytest

import chats
import digests
import relay
import remote
from test_delegations import api, ledger, server
from test_digests import Agent

URL = '/api/console/relay'
SRC = dict(app='claude', id='a')
DST = dict(app='codex', id='new-1')


class FakeNewChats:
    def __init__(self, folder):
        self.folder = str(folder)
        self.sent = []
        self.polls = {}

    def create_draft(self):
        return dict(request_id=uuid.uuid4().hex)

    def submit(self, body):
        self.sent.append(body)
        self.polls[body['request_id']] = 0
        return dict(state='creating')

    def status(self, rid):
        self.polls[rid] += 1
        if self.polls[rid] == 1:
            return dict(state='creating')
        return dict(state='accepted', id=f'new-{list(self.polls).index(rid)+1}', title='新对话')

    def folders(self, app):
        return [dict(path=self.folder)]

    def context(self, app, folder):
        if folder != self.folder:
            raise chats.ChatError('文件夹已移除')
        return folder

    def _settings(self, app, settings):
        return settings


class RelayAgent(Agent):
    new_folder_list_own_only = False

    def can(self, capability):
        return False


@pytest.fixture
def app(server, tmp_path, monkeypatch):
    folder = tmp_path/'project'
    folder.mkdir()
    history = SimpleNamespace(rows=[dict(role='user', text='问题[遥应·引用 v1]'),
                                    dict(role='assistant', text='结论', changes=[dict(path='dir/file')])],
                              status='idle', missing=set())
    def conversation(app, tid, limit, lite):
        return dict(messages=history.rows[-limit:], has_more=len(history.rows)>limit, status=history.status,
                    checklist=dict(items=[dict(status='completed', text='第一步')]))
    history.conversation = conversation
    def find(app, tid):
        if tid in history.missing:
            raise chats.ChatError('missing')
        return dict(app=app, id=tid, title=tid, updated=len(history.rows), cwd=str(folder))
    monkeypatch.setattr(chats, 'find', find)
    monkeypatch.setattr(relay.registry, 'get', RelayAgent)
    monkeypatch.setattr(relay, 'WAIT_POLL', 0.01)
    monkeypatch.setattr(relay, 'CREATE_POLL', 0.01)
    server.history = history
    server.new_chats = FakeNewChats(folder)
    server.digests = digests.Digests(history, tmp_path)
    server.handoffs = relay.Relay(server, tmp_path)
    return server


def post(app, **opts):
    return api(app, 'POST', URL, {'from':SRC, 'to_app':'codex', 'request_id':'one'} | opts)


def finished(app, rid='one'):
    end = time.monotonic()+3
    while time.monotonic() < end:
        code, result = api(app, 'GET', URL+'?request_id='+rid)
        assert code == 200, result
        if result['state'] in ('done','failed'):
            return result
        time.sleep(0.01)
    pytest.fail('交接未结束')


def test_smart_block(app):
    app.history.status = 'running'
    block = post(app, dry_run=True)[1]['text']
    parts = ['[遥应·接力交接 v1]', '这个任务之前', '下面是历史资料', '目标：', '最近要求：', '最近结论：',
             '清单 1/1：✓ 第一步','改过的文件（最后 1 个）：dir/file','原对话现在：运行中','最近 1 轮：',
             '用户：问题［遥应·引用 v1]', 'Claude：结论','完整摘录：','[/遥应·接力交接 v1]']
    assert block.startswith(parts[0]) and block.endswith(parts[-1])
    assert sorted(map(block.index, parts)) == list(map(block.index, parts))
    rest, blocks = chats.split_teleply_blocks(block+'\n\n继续')
    assert rest == '继续' and [b['kind'] for b in blocks] == ['接力交接']


def test_budget(app):
    app.history.rows = [m for n in range(30) for m in
                        (dict(role='user',text=f'U{n}-'+'问'*997), dict(role='assistant',text='答'*3000))]
    smart = post(app,dry_run=True)[1]
    assert smart['chars'] <= 6000 and 0 < smart['turns'] < 6
    assert '用户：U29-' in smart['text'] and '目标：U0-' in smart['text'] and '最近要求：U29-' in smart['text']
    full = post(app,dry_run=True,carry='full')[1]
    assert full['chars'] <= 16000
    app.history.rows[-1]['changes'] = [dict(path='x'*300+str(i)) for i in range(20)]
    app.digests.cache.clear()
    app.history.rows.append(dict(role='assistant',text='末条'))
    shortened = post(app,dry_run=True)[1]
    assert shortened['turns'] == 0 and shortened['files'] == 5
    # Full stores longer individual turns. Compare turn counts on equal, shorter messages.
    app.history.rows = [dict(role=role, text='短'*140) for n in range(30) for role in ('user','assistant')]
    app.history.rows[-1]['changes'] = []
    app.digests = digests.Digests(app.history, app.handoffs.root/'short')
    assert post(app,dry_run=True,carry='full')[1]['turns'] > post(app,dry_run=True)[1]['turns']
    position = post(app,dry_run=True,carry='position')[1]
    assert position['chars'] <= 800 and '/record' in position['text']


def test_dry_run(app,tmp_path):
    code, block = post(app,dry_run=True)
    assert code == 200 and block['chars'] == len(block['text'])
    assert block['folder'] == app.new_chats.folder and not block['projectless']
    assert not app.handoffs._rows('1', ()) and not (tmp_path/'handoff').exists() and not app.new_chats.sent


def test_relay_parallel(app,tmp_path):
    settings = dict(model='test')
    assert post(app,first_text='继续',settings=settings)[0] == 200
    result = finished(app)
    assert result['state'] == 'done' and result['new']['id'] == 'new-1'
    sent, = app.new_chats.sent
    path = tmp_path/'handoff'/result['hid']
    assert sent['text'] == (path/'handoff.md').read_text('utf-8')+'\n\n继续'
    assert (path/'excerpt.md').is_file() and sent['app'] == 'codex' and sent['settings'] == settings
    assert not {'permission','parent','silent'}.intersection(sent)
    edge, = app.delegations.relay_edges('claude','a')
    assert edge['meta'] == {k:result[k] for k in ('chain_id','hid')}
    assert post(app,request_id='two')[0] == 200
    assert app.new_chats.sent[-1]['text'].endswith(relay.DEFAULT_TEXT)
    finished(app,'two')


def test_retry(app):
    one = post(app)[1]
    two = post(app)[1]
    assert len(app.new_chats.sent) == 1 and (one['hid'],one['chain_id']) == (two['hid'],two['chain_id'])
    code, err = post(app,first_text='不同')
    assert code == 409 and err['reason_code'] == 'request_id_reused'
    finished(app)


def test_wait(app,monkeypatch):
    app.history.status = 'running'
    assert post(app)[1]['state'] == 'waiting' and not app.new_chats.sent
    app.history.status = 'idle'
    assert finished(app)['state'] == 'done'
    app.history.status = 'running'
    monkeypatch.setattr(relay,'WAIT_MAX',0.05)
    assert post(app,request_id='two')[1]['state'] == 'waiting'
    result = finished(app,'two')
    assert result['state'] == 'failed' and result['message'] == relay.WAIT_TIMEOUT


def test_too_long(app):
    app.history.rows *= 6
    app.history.rows[-1]['text'] = '长'*3000
    assert post(app,first_text='长'*19000)[0] == 400 and not app.new_chats.sent


def test_bad_input(app,monkeypatch):
    for opts in (dict(carry='bogus'), dict(when_running='stop'), dict(request_id='带空格 x'), {'from':None}):
        assert post(app,**opts)[0] == 400
    with monkeypatch.context() as m:
        m.setattr(remote.Handler,'_app_visible',lambda h,a:a!='codex')
        assert post(app)[0] == 404
    app.history.missing.add('a')
    assert post(app)[0] == 404
    app.history.missing.clear()
    with monkeypatch.context() as m:
        m.setattr(app,'new_chats',None)
        assert post(app)[0] == 503
    def fail(body):
        raise chats.ChatError('文件夹已移除')
    monkeypatch.setattr(app.new_chats,'submit',fail)
    assert post(app) == (400,dict(error='文件夹已移除'))
    assert finished(app)['state'] == 'failed'


def back(app, chain, **opts):
    return api(app,'POST',URL+'/back',{'from':DST,'to':SRC,'request_id':'back','chain_id':chain} | opts)


def test_back(app):
    post(app)
    chain = finished(app)['chain_id']
    block = back(app,chain,dry_run=True)[1]
    assert block['chars'] <= 4000 and block['text'].startswith('[遥应·你离开期间 v1]')
    result = back(app,chain,first_text='回来')[1]
    assert result['text'].endswith('回来') and len(app.delegations.relay_edges('claude','a')) == 2
    assert result == back(app,chain,first_text='回来')[1]
    code, err = back(app,chain,request_id='bad',**{'from':dict(app='codex',id='c')})
    assert code == 409 and err['reason_code'] == 'not_from_there'
    app.history.missing.add('a')
    code, err = back(app,chain,request_id='missing')
    assert code == 409 and err['reason_code'] == 'origin_missing'


def test_chain(app,monkeypatch):
    post(app)
    chain = finished(app)['chain_id']
    back(app,chain)
    def read(a,i):
        return api(app,'GET',f'/api/console/chain?app={a}&id={i}')[1]
    result = read('claude','a')
    assert result == read('codex','new-1') and chain == result['chain_id']
    assert [s['id'] for s in result['segments']] == ['a','new-1','a']
    for seg,src in zip(result['segments'][1:],(SRC,DST)):
        hand = seg['handoff']
        assert hand['from'] == src and hand['text'] == app.handoffs.handoff(hand['hid'])
    assert read('codex','unknown')['chain_id'] is None
    monkeypatch.setattr(remote.Handler,'_app_visible',lambda h,a:a!='codex')
    assert [s['id'] for s in read('claude','a')['segments']] == ['a','a']


def test_restart(app,tmp_path):
    app.handoffs.insert(hid='ho_test',request_id='r',kind='relay',chain_id='c',from_app='claude',
                        from_id='a',to_app='codex',carry='smart',state='waiting',body='{}')
    result = relay.Relay(app,tmp_path).state('r')
    assert result['state'] == 'failed' and result['message'] == relay.RESTARTED


def test_relations_untouched(ledger):
    src,dst = ('claude','a'),('codex','new-1')
    rid = ledger.record_relay(src,dst,'c','h1')
    rev = ledger.revision()
    assert ledger.record_relay(src,dst,'c','h2') == rid and ledger.revision() > rev
    edge, = ledger.relay_edges(*src)
    assert edge['meta']['hid'] == 'h2'
    assert not ledger.parent_edge(*dst) and not ledger.child_edges(*src)
    assert not ledger.docked_map() and dst not in ledger.all_links()
    with pytest.raises(ValueError):
        ledger.record_relay(src,src,'c','h')


def test_glue_after_merge(app, tmp_path, monkeypatch):
    # 12-14 merge glue: wording of the away block, restart and draft recovery, unreadable records.
    post(app)
    chain = finished(app)['chain_id']
    app.history.status = 'running'
    text = back(app, chain, dry_run=True)[1]['text']
    assert '那边现在：运行中' in text and '原对话现在' not in text
    app.history.status = 'idle'
    # Teleply stopped after the row was written but before a draft existed: failed on the next start.
    relay_ = app.handoffs
    relay_.insert(hid='ho_aaaaaaaaaaaa', request_id='lost', kind='relay', chain_id='chn_x', from_app='claude',
                  from_id='a', to_app='codex', carry='smart', state='creating', body='{}')
    assert relay.Relay(app, tmp_path)._one('hid=?', ('ho_aaaaaaaaaaaa',))['message'] == relay.RESTARTED
    # A saved draft that was never submitted fails after DRAFT_STALE seconds.
    relay_.insert(hid='ho_bbbbbbbbbbbb', request_id='draft', kind='relay', chain_id='chn_x', from_app='claude',
                  from_id='a', to_app='codex', carry='smart', state='creating', new_rid='r' * 32, body='{}')
    monkeypatch.setattr(app.new_chats, 'status', lambda rid: dict(state='draft'))
    assert relay_.state('draft')['state'] == 'creating'
    monkeypatch.setattr(relay, 'DRAFT_STALE', -1)
    assert relay_.state('draft')['state'] == 'failed'
    # The new conversation's request number is saved before submit.
    seen = []
    monkeypatch.setattr(app.new_chats, 'submit',
                        lambda body: seen.append(relay_._one('request_id=?', ('order',))['new_rid']) or {})
    post(app, request_id='order')
    assert seen and seen[0]
    # An unreadable record is a 400 with a reason, not a 500.
    from chat_history import HistoryError
    def broken(*a, **k):
        raise HistoryError('坏了\n第二行')
    monkeypatch.setattr(app.history, 'conversation', broken)
    code, err = post(app, request_id='broken', dry_run=True, first_text='另一句')
    assert code == 400 and err['error'].startswith('这个对话的记录读不出来：') and '第二行' not in err['error']
