import io
import json
import time
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chat_history
import delegations
import new_conversations
import remote


@pytest.fixture
def ledger(tmp_path):
    return delegations.Delegations(tmp_path / 'links.sqlite')


def row(app, tid, updated=1, **kw):
    return dict(app=app, id=tid, title='Title ' + tid, updated=updated, **kw)


def test_priority_and_feed(ledger):
    link = dict(child_app='codex', child_id='c', parent_app='claude', parent_id='p')
    line = json.dumps(link).encode() + b'\n'
    ledger.feed.write_bytes(line[:-1])
    assert ledger.all_links() == {}
    with ledger.feed.open('ab') as f:
        f.write(b'\n')
    assert ledger.all_links()['codex','c']['source'] == 'explicit'
    assert not ledger.record_link('codex','c','claude','q','hook_env')
    ledger.unlink('codex','c')
    assert delegations.Delegations(ledger.path).stats() == {'links':0,'unlinked':1}
    assert not ledger.record_link('codex','c','claude','q','inferred')
    assert not ledger.record_env_link('codex','c',{'CLAUDE_SESSION_ID':'p'})
    assert ledger.record_link('codex','c','claude','q','teleply_new')
    with ledger.feed.open('ab') as f:
        f.write(line.replace(b'"c"', b'"d"'))
    assert ledger.stats()['links'] == 2
    ledger.feed.write_bytes(line.replace(b'"c"', b'"f"'))
    assert ledger.stats()['links'] == 3
    ledger.unlink('codex','d')
    assert ledger.record_link('codex','d','claude','q')
    assert ledger.stats()['unlinked'] == 0


@pytest.mark.parametrize('name,value,expected', [
    ('ANTIGRAVITY_CONVERSATION_ID','p','antigravity'),('DSH_SESSION_ID','p','deepseek'),
    ('CLAUDE_SESSION_ID','p','claude'),('TELEPLY_PARENT_CONVERSATION','claude:p','claude')])
def test_env(ledger,name,value,expected):
    assert not ledger.record_env_link('codex','c',{'IGNORED':'p','TELEPLY_PARENT_CONVERSATION':'codex:c'})
    assert ledger.record_env_link('codex','c',{name:value})
    assert ledger.all_links()['codex','c']['parent_app'] == expected


def test_env_strips_parent_id(ledger):
    assert ledger.record_env_link('claude','child',{'CODEX_THREAD_ID':' parent  '})
    assert ledger.all_links()['claude','child']['parent_id']=='parent'


def test_generic_output_timestamp(ledger,monkeypatch):
    from datetime import datetime, timezone
    stamp='2026-01-02T03:04:05.1234567Z'
    now=datetime(2026,1,2,3,4,5,123456,tzinfo=timezone.utc).timestamp()
    monkeypatch.setattr(time,'time',lambda:now)
    assert delegations.timestamp({'created_at':stamp})==now*1000
    tid='synthetic-child-00003'
    child=row('codex',tid,now*1000,created=now*1000)
    parent=row('antigravity','parent',now*1000+400000,created=now*1000-1000)
    raw=json.dumps({'type':'GENERIC','created_at':stamp,'content':tid})
    assert ledger.infer_once([parent,child],{'antigravity':lambda *_:raw},True)==1


def test_tree(ledger):
    rows=[row('a','1'),row('b','2',status='waiting'),row('c','3',children=[
        row('c','n',12,status='running',kind='subagent',parent='3')]),row('d','4',10)]
    for child,parent in zip(rows[1:],rows):
        ledger.record_link(*delegations.key(child),*delegations.key(parent))
    ledger.record_link('a','1','d','4')
    root,=ledger.build_tree(rows)
    middle,=root['children']
    assert root['id']=='1' and root['updated']==12 and root['child_running']==2
    assert middle['child_running']==1 and middle['updated']==12
    assert [c['id'] for c in middle['children']]==['n','4','3']
    assert all(not c['children'] for c in middle['children'])
    assert middle['parent_title']==root['title'] and middle['parent_app']=='a'
    assert middle['readable'] and middle['delegation_source']=='explicit'
    assert [r['id'] for r in ledger.build_tree(rows[1:])]==['2']
    assert 'children' not in rows[0]


def test_inference(ledger):
    now=int(time.time()*1000)
    tid='synthetic-child-00001'
    child=row('c',tid,now,created=now)
    parent=row('p','parent',now,first_message_at=now-2000)
    second=row('q','other',now,created=now)
    def reader(item,limit):
        assert limit==128*1024
        return json.dumps({'type':'tool_result','content':tid}).encode()
    readers={'p':reader,'q':reader}
    assert ledger.infer_once([child,parent],{})==0
    def infer(*parents):
        return ledger.infer_once([child,*parents],readers,enabled=True)
    assert infer(parent,second)==0
    assert infer(parent|{'created':now+61000})==0
    assert infer(parent|{'updated':now-300001})==0
    for record in [{'type':'message','content':tid},{'type':'tool_result','content':tid+'b'},
                   {'type':'tool_result','content':tid,'timestamp':now-300001}]:
        assert ledger.infer_once([child,parent],{'p':lambda *_:json.dumps(record)},True)==0
    assert infer(parent)==1
    assert ledger.all_links()['c',tid]['source']=='inferred'
    ledger.unlink('c',tid)
    assert infer(parent)==0


def api(server, method, path, body=None, headers=None):
    h=object.__new__(remote.Handler)
    h.path=path+('&' if '?' in path else '?')+'t=test'
    raw=json.dumps(body or {}).encode()
    h.headers={'Content-Length':str(len(raw)),'X-Teleply-Protocol':'2',**(headers or {})}
    h.server=server
    h.rfile=io.BytesIO(raw)
    sent=[]
    h._send=lambda code, data, *args:sent.append((code,json.loads(data)))
    getattr(h,'do_'+method)()
    return sent[0]


@pytest.fixture
def server(ledger,monkeypatch):
    h=chat_history.History(delegations=ledger)
    rows=[row('claude','a'),row('codex','b',children=[row('codex','n',3,kind='subagent',parent='b')])]
    monkeypatch.setattr(h,'_load',lambda:(rows,[]))
    monkeypatch.setattr(chat_history.chats,'summary',lambda r:{'status':'idle','preview':''})
    return SimpleNamespace(history=h,delegations=ledger,cfg={'token':'test'},machine={'apps':['codex','claude']},
                           tasks=SimpleNamespace(apply_status=lambda rows:rows))


def test_history_routes(server,monkeypatch):
    parent={'app':'claude','id':'a'}
    child={'app':'codex','id':'b'}
    assert api(server,'POST','/api/chats/link',{'parent':parent,'child':child})[0]==200
    def listing(params):
        code,answer=api(server,'GET','/api/chats?'+params)
        assert code==200,answer
        return answer['items']
    assert len(listing('group_delegated=0'))==2
    root,=listing('group_delegated=1')
    delegated,=root['children']
    assert delegated['kind']=='delegated' and delegated['children'][0]['id']=='n'
    floated,=listing('group_delegated=1&app=codex')
    assert floated['delegated_from']==parent|{'title':'Title a'}
    assert listing('group_delegated=1&query=Title%20n')[0]['parent_title']=='Title b'
    from agents import registry
    monkeypatch.setattr(type(registry.get('claude')),'children',lambda *_:{'items':[row('claude','extra',8)],'total':1})
    code,page=api(server,'GET','/api/chats/children?app=claude&id=a&offset=1&limit=1&group_delegated=1')
    assert code==200,page
    assert page['total']==2 and page['items']==[delegated]
    assert api(server,'DELETE','/api/chats/link',{'child':child})[0]==200
    assert len(listing('group_delegated=1'))==2


def test_recursive_page_limit_and_promoted_children(server,ledger,monkeypatch):
    root=row('claude','root')
    branches=[row('codex',str(i),i) for i in range(32)]
    branches[-1]['children']=[row('codex','native-'+str(i),i,kind='subagent',parent='31',
                                  status='waiting') for i in range(33)]
    for branch in branches:
        ledger.record_link('codex',branch['id'],'claude','root')
    monkeypatch.setattr(server.history,'_load',lambda:([root,*branches],[]))
    result=server.history.conversations(group_delegated=True)['items'][0]
    assert (result['child_count'],result['child_running'],len(result['children']))==(32,33,30)
    first=result['children'][0]
    assert (first['id'],first['child_count'],len(first['children']))==('31',33,30)
    assert server.history.conversations(query='native-0',group_delegated=True)['total']==1


def test_inference_candidate_limits_and_tail(ledger):
    now=int(time.time()*1000)
    tid='synthetic-child-00002'
    parent=row('other','p',now,created=now-100000)
    child=row('demo',tid,now,created=now)
    line=json.dumps({'type':'function_call_output','output':tid}).encode()+b'\n'
    reader=Mock(return_value=line+b' '*delegations.TAIL)
    for changes in ({'created':now-86400001},{'id':'short'},{'app':'other'}):
        assert ledger.infer_once([child|changes,parent],{'other':reader},True)==0
    reader.assert_not_called()
    assert ledger.infer_once([child,parent],{'other':reader},True)==0
    reader.return_value=line
    assert ledger.infer_once([child|{'created':0,'first_message_at':now},parent],{'other':reader},True)==1


def test_scan_throttle(ledger,monkeypatch):
    threads=[]
    class Thread:
        def __init__(self,target,**kwargs):
            self.target=target
        def start(self):
            threads.append(self)
    monkeypatch.setattr(delegations.threading,'Thread',Thread)
    catalog=Mock(return_value=[])
    ledger.schedule(catalog)
    ledger.schedule(catalog)
    assert len(threads)==1
    catalog.assert_not_called()
    threads[0].target()
    ledger.schedule(catalog)
    assert len(threads)==1


@pytest.mark.parametrize('body',[{'app':'codex','id':'b'},{'child_app':'codex','child_id':'b'}])
def test_unlink_over_post(server,ledger,body):
    ledger.record_link('codex','b','claude','a')
    assert api(server,'POST','/api/chats/unlink',body)==(200,{'ok':True,'text':'已移出到顶层列表'})
    assert ledger.stats()=={'links':0,'unlinked':1}


def test_scan_error_releases_lock(ledger,monkeypatch):
    class Thread:
        def __init__(self,target,**kwargs):
            self.start=target
    monkeypatch.setattr(delegations.threading,'Thread',Thread)
    ledger.schedule(Mock(side_effect=OSError('fixture unavailable')))
    assert ledger.scan_lock.acquire(blocking=False)
    ledger.scan_lock.release()


def test_settings(server,monkeypatch):
    save=Mock()
    monkeypatch.setattr(remote,'save_config',save)
    route='/api/settings/delegation'
    assert api(server,'GET',route)==(200,{'delegation_infer':False})
    assert api(server,'POST',route,{'delegation_infer':'true'})[0]==400
    assert api(server,'POST',route,{'delegation_infer':True})==(200,{'delegation_infer':True})
    save.assert_called_once_with(server.cfg)


@pytest.mark.parametrize('via_header',[True,False])
def test_new_parent(server,ledger,tmp_path,monkeypatch,via_header):
    svc=new_conversations.NewConversations(server.history,Mock(),Mock(),Mock(),tmp_path,delegations=ledger)
    server.new_chats=svc
    svc.references.compose.return_value=('hello',[])
    monkeypatch.setattr(svc,'context',lambda *_:str(tmp_path))
    monkeypatch.setattr(new_conversations.threading,'Thread',Mock())
    rid=svc.create_draft()['request_id']
    body={'request_id':rid,'app':'codex','text':'hello','folder':str(tmp_path)}
    route='/api/chat/new'
    assert api(server,'POST',route,body|{'parent':None})[0]==400
    headers={'X-Teleply-Parent':'claude:parent'} if via_header else {}
    if not via_header:
        body['parent']={'app':'claude','id':'parent'}
    code,reply=api(server,'POST',route,body,headers)
    assert code==200,reply
    _,data,_,_=svc._read(rid)
    svc._save(rid,'prepared',data|{'id':'child'}, {})
    link=ledger.all_links()['codex','child']
    assert (link['parent_app'],link['parent_id'],link['source'])==('claude','parent','teleply_new')
