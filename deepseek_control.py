"""Local DeepSeek Harness adapter. Credentials never leave the loopback transport.

The installed nightly's private protocol is deliberately checked at each boundary.
Only reader-visible text, thinking and tool activity are projected; signatures and provider data stay local.
"""
from __future__ import annotations
import base64, bisect, copy, hashlib, hmac, http.client, json, os, re, sqlite3, subprocess, threading, time, uuid
from datetime import datetime, timezone
from pathlib import Path
from app_paths import DATA
from types import SimpleNamespace
from contextlib import contextmanager
from deepseek_stream import public_messages,merge_row
import composer_commands
import pc_clock

HOME = Path.home() / '.dsh'

def workspace_meta():
    try:
        value=json.loads((HOME/'storages/workspace.json').read_text(encoding='utf-8'))
        return value.get('global',value)
    except (OSError,ValueError):return {}

class DeepSeekError(Exception):
    def __init__(self, text, status=409, not_submitted=False):
        super().__init__(text); self.status=status; self.not_submitted=not_submitted

def runtime_of(values):
    """The model, the effort and how full the context is (0.6.6): contextPressure's projectedTokens, what the next
    request would cost (so a compaction shows before the next message), over the window, else the last sample."""
    selection=(values.get('modelSelection') or {}).get('next') or {}
    out={'model':selection.get('model'),'effort':selection.get('reasoningEffort')}
    pressure=values.get('contextPressure') or {}
    used=pressure.get('projectedTokens',pressure.get('pressureTokens'));window=pressure.get('contextWindow')
    number=lambda v:isinstance(v,(int,float)) and not isinstance(v,bool)
    if number(used) and used>=0 and number(window) and window>0:
        out.update(used_tokens=int(used),context_window=int(window),percent=round(used/window*100,1),
                   context_state='available',source='desktop')
    return out

def compaction(events,now=None):
    """(True, its start in Unix seconds) while a compaction runs: a compaction/start of the last half hour with no
    compaction/end of the same id after it (0.6.6); (False, 0) otherwise."""
    started={}
    for e in events:
        kind=e.get('type');data=e.get('data') or {}
        if kind=='compaction/start':started[data.get('compactionId')]=int((e.get('time') or 0)/1000)
        elif kind=='compaction/end':started.pop(data.get('compactionId'),None)
    now=time.time() if now is None else now
    open_=[t for t in started.values() if t and now-t<1800]
    return (True,max(open_)) if open_ else (False,0)

def workspaces():
    """The workspaces the Harness sidebar lists, newest first (tables.workspaces in workspace.json).
    Creating a conversation in any other folder would add a workspace the client never showed (10-19)."""
    try:
        data=json.loads((HOME/'storages/workspace.json').read_text(encoding='utf-8'))
    except (OSError,ValueError):
        return []
    table=((data.get('tables') or {}).get('workspaces')) or {}
    rows=[]
    for ident,row in table.items():
        if not isinstance(row,dict):continue
        path=str(row.get('path') or '')
        if not path:continue
        rows.append({'id':str(ident),'path':path,'name':str(row.get('title') or Path(path).name),
                     'sessions':len(row.get('sessionIds') or []),'updated':str(row.get('updatedAt') or '')})
    rows.sort(key=lambda v:v['updated'],reverse=True)
    return rows


def subagent_catalog(values):
    """The parent's subagent list: [{childId, label, mode, createdAt}]; the projection names the child 'id'."""
    value=(values or {}).get('subagentCatalog')
    if isinstance(value,dict):value=(value.get('head') or {}).get('values') or []
    rows=[]
    for v in value or []:
        if not isinstance(v,dict):continue
        child=v.get('childId') or v.get('id')
        if child:rows.append({**v,'childId':str(child)})
    return rows


def workspace_for(folder, identity=None):
    key=os.path.normcase(str(Path(folder).resolve()))
    matches=[row for row in workspaces() if os.path.normcase(str(Path(row['path']).resolve()))==key
             and (identity is None or row['id']==identity)]
    if len(matches)!=1:raise DeepSeekError('所选 DeepSeek 工作区已不存在或不唯一，请重新选择',409)
    return matches[0]


# ---------------------------------------------------------------- conversations, their children and the rest (10-20)
# The Harness sidebar files a session under the workspace whose sessionIds name it; everything else trails in one
# "Ungrouped" bucket, and subagents never show (the parent's row counts them). The phone used to list every session
# flat, so a script that runs `dsh headless` once per model call (150+ one-shot sessions from one batch job on
# 10-19) buried the real conversations.
# Now a workspace session is a conversation; a subagent hangs under the conversation it belongs to; a headless
# session hangs under the conversation that started it when a script recorded that (ParentLinks); the rest is the
# Ungrouped bucket, as on the desktop.

LINKS=Path(os.environ.get('LOCALAPPDATA') or Path.home()/'AppData'/'Local')/'AgentRemote'/'deepseek-parents.jsonl'
SESSION_ID=re.compile(r'session-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
LIST_FRESH=5.0
LIST_KEEP=120.0
CATALOG_KEEP=3600.0
IMAGE_SUPPORT_SEED={'deepseek-flash':True,'deepseek-v4-pro':False}  # 12-06 实测：V4-Pro 不收图片，Flash 收
IMAGE_REFUSED='session/attachment-invalid'


def norm_path(value):
    """One spelling per folder, compared the way Windows compares them."""
    return os.path.normcase(os.path.normpath(value)) if isinstance(value,str) and value else ''


def workspace_members():
    """{session id: its workspace {id, name, path}} from the Harness sidebar's table; None when there is no table
    or it holds no workspace, and every session is then a conversation, as before 10-20."""
    try:data=json.loads((HOME/'storages/workspace.json').read_text(encoding='utf-8'))
    except (OSError,ValueError):return None
    table=((data.get('tables') or {}).get('workspaces')) or {}
    members={}
    for ident,row in table.items():
        if not isinstance(row,dict):continue
        path=str(row.get('path') or '')
        place={'id':str(ident),'name':str(row.get('title') or Path(path).name),'path':path}
        for sid in row.get('sessionIds') or []:members.setdefault(str(sid),place)
    return members if table else None


class ParentLinks:
    """Which conversation started a script's one-shot session.

    `dsh headless` keeps no parent: its session knows its folder and nothing else. A script that runs inside a
    DeepSeek conversation has that conversation's id in DSH_SESSION_ID (the Harness gives it to every shell call);
    before it starts a headless session it can append one line to LINKS:
        {"parent": "<DSH_SESSION_ID>", "cwd": "<the headless session's folder>", "at": <ms since 1970>}
    Each call has its own folder; a folder used again belongs to the newest line written before the session's
    last activity. Read from where the last read stopped; a shorter file is read again from the start."""
    def __init__(self,path=None):
        self.path=Path(path) if path else LINKS;self.lock=threading.Lock();self.offset=0;self.by_cwd={}
    def parent(self,cwd,updated):
        key=norm_path(cwd)
        if not key:return ''
        with self.lock:
            self._refresh();best=''
            for at,parent in self.by_cwd.get(key,()):
                if at>int(updated or 0)+2000:break  # written after the session's last activity: a later run
                best=parent
            return best
    def _refresh(self):
        try:size=self.path.stat().st_size
        except OSError:self.offset=0;self.by_cwd={};return
        if size<self.offset:self.offset=0;self.by_cwd={}
        if size==self.offset:return
        try:
            with self.path.open('rb') as f:f.seek(self.offset);raw=f.read(size-self.offset)
        except OSError:return
        end=raw.rfind(b'\n')
        if end<0:return  # a line still being written
        self.offset+=end+1
        for line in raw[:end].splitlines():
            try:v=json.loads(line)
            except ValueError:continue
            if not isinstance(v,dict):continue
            parent,cwd,at=v.get('parent'),norm_path(v.get('cwd')),v.get('at')
            if not isinstance(parent,str) or not SESSION_ID.fullmatch(parent) or not cwd or not isinstance(at,int):continue
            bisect.insort(self.by_cwd.setdefault(cwd,[]),(at,parent))

_links=None
def parent_links():
    global _links
    if _links is None:_links=ParentLinks()
    return _links


def organize(rows,members,links=None,pinned=()):
    """Sort the host's sessions into {top, ungrouped, index, rows}.

    rows: {id, cwd, updated, running, status, title, values, parent (the host's parentSessionId), subagent}, blank
    and archived ones already left out. members: workspace_members(). top: the conversations, each with its
    children newest first (forks before subagents/scripts) and 'updated' moved up to its newest child's (a pipeline
    running under it keeps it near the top). ungrouped: sessions in no workspace that no conversation claims; a
    subagent whose conversation is not listed is left out, as the desktop leaves it out. index: every listed row by
    id, for opening one."""
    from agents.base import child_sort_key
    by_id={r['id']:r for r in rows}
    labels={}
    for r in rows:
        for c in subagent_catalog(r['values']):labels.setdefault(c['childId'],str(c.get('label') or ''))
    workspace_candidates={r['id'] for r in rows if not r['subagent'] and (members is None or r['id'] in members)}
    def fork_root(rid):
        seen={rid};cur=(by_id.get(rid) or {}).get('parent') or '';last=''
        while cur and cur in workspace_candidates and cur not in seen:
            seen.add(cur);last=cur;cur=(by_id.get(cur) or {}).get('parent') or ''
        if cur and cur in seen:return ''
        return last
    fork_parents={rid:root for rid in workspace_candidates if (root:=fork_root(rid))}
    tops=workspace_candidates-set(fork_parents)
    def parent_of(r):
        if r['parent']:return r['parent']
        if r['subagent'] or links is None:return ''
        return links.parent(r['cwd'],r['updated'])
    def mother(r):
        if r['id'] in fork_parents:return fork_parents[r['id']]
        seen={r['id']};current=r
        for _ in range(12):  # a subagent's subagent, a script started by a subagent: up to the conversation
            p=parent_of(current)
            if not p or p in seen:return ''
            if p in tops:return p
            seen.add(p);current=by_id.get(p)
            if current is None:return ''
        return ''
    def folder(r):return Path(r['cwd']).name if r['cwd'] else ''
    def child(r,parent):
        label=labels.get(r['id'],'') if r['subagent'] else ''
        is_fork=r['id'] in fork_parents and bool(parent)
        title=label or r['title'] or folder(r) or ('子智能体' if r['subagent'] else '新对话')
        outline=r['values'].get('turnOutline') or [];last=outline[-1] if isinstance(outline,list) and outline else {}
        item={'app':'deepseek','id':r['id'],'title':title[:120],
              'kind':'subagent' if r['subagent'] else ('fork' if is_fork else 'script'),
              'parent':parent,'cwd':r['cwd'],'folder':folder(r),'updated':r['updated'],'status':r['status'],
              'preview':str(last.get('response') or last.get('prompt') or '')[:150],
              'turn_started':r.get('turn_started') or 0,'step':r.get('step') or '',
              '_running':r['running'],'_values':r['values']}
        if is_fork:item['readable']=True
        return item
    kids={};ungrouped=[];index={}
    for r in rows:
        if r['id'] in tops:continue
        parent=mother(r)
        if parent:item=child(r,parent);kids.setdefault(parent,[]).append(item)
        elif r['subagent']:continue
        else:item=child(r,'');ungrouped.append(item)
        index[r['id']]=item
    top=[]
    for r in rows:
        if r['id'] not in tops:continue
        own=sorted(kids.get(r['id'],[]),key=child_sort_key)
        outline=r['values'].get('turnOutline') or [];last=outline[-1] if isinstance(outline,list) and outline else {}
        item={'app':'deepseek','id':r['id'],'title':r['title'] or '新对话','cwd':r['cwd'],'folder':folder(r),
              'updated':max([r['updated']]+[c['updated'] for c in own]),'pinned':r['id'] in pinned,'status':r['status'],
              'preview':str(last.get('response') or last.get('prompt') or '')[:150],
              'turn_started':r.get('turn_started') or 0,'step':r.get('step') or '',
              'workspace':(members or {}).get(r['id']),'children':own,'_values':r['values'],'_running':r['running']}
        top.append(item);index[r['id']]=item
    ungrouped.sort(key=lambda c:(-c['updated'],c['id']))
    return {'top':top,'ungrouped':ungrouped,'index':index,'rows':rows}


PERMISSIONS={  # the Harness's own Chinese labels (dsh client-ui-permission-presets), with what each lets it do
    'read-only':('仅可查看','只读文件，不改动，不运行会改东西的命令'),
    'workspace-write':('工作区内修改','可以修改工作区里的文件；工作区外的操作要你批准'),
    'danger-full-access':('完全权限','不经你批准就能运行任何命令、修改电脑上任何文件'),
    'auto':('自动审查','实验功能：由审查程序决定是否放行'),
}
RISKY_PERMISSIONS={'danger-full-access','auto'}  # the desktop asks to confirm these too

def permission_name(preset):
    if preset=='custom':return '自定义'  # the knobs match no preset; a display state, never offered
    return PERMISSIONS.get(preset,(preset,''))[0] if preset else ''

def current_permission(values):
    """The session's preset from its live projection ({permissions: {currentValue}}; the stored cache row says preset);
    None when the projection has no permissions key, which means the session has no permission service and the
    desktop hides the control."""
    found=(values or {}).get('permissions')
    if not isinstance(found,dict):return None
    return str(found.get('currentValue') or found.get('preset') or '')

def queued_messages(inbox):
    """The messages waiting for the next turn, as the queue tray shows them: {id, text}."""
    rows=[]
    for item in ((inbox or {}).get('next-turn') or []):
        if not isinstance(item,dict) or not item.get('id'):continue
        text=' '.join(str(p.get('text') or '') for p in item.get('content') or [] if isinstance(p,dict) and p.get('type')=='text').strip()
        images=sum(1 for p in item.get('content') or [] if isinstance(p,dict) and p.get('type')=='image')
        rows.append({'id':str(item['id']),'text':text or ('（图片 '+str(images)+' 张）' if images else '（空消息）')})
    return rows


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode()

def credential_cookie(home, port):
    import yaml
    # Select exactly the approved record; never enumerate or log credential values.
    def select(node):
        if isinstance(node, dict):
            if 'client-connection/browser-session' in node:
                return node['client-connection/browser-session']
            for value in node.values():
                found=select(value)
                if found is not None:return found
        return None
    try:
        record=select(yaml.safe_load((home/'.credentials.yaml').read_text(encoding='utf-8')))
        payload=record['payload']; encoded=payload['secret']
        secret=base64.urlsafe_b64decode(encoded+'='*(-len(encoded)%4))
        if record['kind']!='grant' or payload['version']!=1 or len(secret)!=32:raise ValueError()
    except Exception:
        raise DeepSeekError('DeepSeek 本机登录格式不兼容或不可读取',503) from None
    authority=f'127.0.0.1:{port}'; now=int(time.time()*1000)
    body=b64(json.dumps(dict(version=1,authority=authority,issuedAt=now-1000,expiresAt=now+600000),separators=(',',':')).encode())
    return 'dsh-auth-'+b64(hashlib.sha256(authority.encode()).digest())+'=v1.'+body+'.'+b64(hmac.new(secret,body.encode(),hashlib.sha256).digest())

def discover():
    # CIM avoids querying command lines of every unrelated process on this PC.
    flags=getattr(subprocess,'CREATE_NO_WINDOW',0)
    script="Get-CimInstance Win32_Process -Filter \"Name = 'DeepSeek Harness.exe'\" | Where-Object {$_.CommandLine -like '*dsh-desktop-host*'} | ForEach-Object {$_.ProcessId}"
    try:
        pids=set(subprocess.check_output(['powershell.exe','-NoProfile','-NonInteractive','-Command',script],timeout=8,creationflags=flags,text=True,errors="replace").split())
        lines=subprocess.check_output(['netstat.exe','-ano','-p','tcp'],timeout=5,creationflags=flags,text=True,errors="replace").splitlines()
        ports=[int(v[1].rsplit(':',1)[1]) for line in lines if len(v:=line.split())==5 and v[1].startswith('127.0.0.1:') and v[3]=='LISTENING' and v[4] in pids]
    except (OSError,subprocess.SubprocessError):raise DeepSeekError('无法检测 DeepSeek 本机服务',503) from None
    if len(set(ports))!=1:raise DeepSeekError('请在电脑上打开 DeepSeek Harness（未找到唯一的本机服务）',503)
    return ports[0]

class Client:
    def __init__(self, home=HOME):
        self.home=Path(home);self.lock=threading.RLock();self.connection=None;self.checked=0
    def connection_info(self):
        # 11-16: finding the port starts PowerShell and netstat (~1.7 s). Do it when there is no connection, not
        # every 30 s while every call is fine; a failed call drops the connection so the next one finds it again
        # (DeepSeek restarted, or a cookie that ran out).
        with self.lock:
            if self.connection and time.monotonic()-self.checked < 540:return self.connection
            port=discover();cookie=credential_cookie(self.home,port)
            self.connection=(port,cookie);self.checked=time.monotonic()
            return self.connection
    def call(self, method, args):
        port,cookie=self.connection_info();rid=str(uuid.uuid4())
        body=json.dumps({'type':'client-request','rpcId':rid,'method':method,'payload':{'args':args}})
        conn=http.client.HTTPConnection('127.0.0.1',port,timeout=20)
        try:
            conn.request('POST','/api/'+method,body,{'Content-Type':'application/json','Cookie':cookie})
            response=conn.getresponse()
            if response.status!=200:
                if response.status in (401,403):
                    self.connection=None;self.checked=0
                raise DeepSeekError(f'DeepSeek 接口不可用（HTTP {response.status}），请刷新连接',503)
            data=json.loads(response.read())
            if data.get('rpcId')!=rid or not isinstance(data.get('result'),dict):raise DeepSeekError('DeepSeek 接口格式已变化',503)
            result=data['result']
            if result.get('ok') is not True:
                # its own code goes along ({ok:false, error:{code, message}}): workspace/session-active, say (archives.py)
                error=result.get('error') if isinstance(result.get('error'),dict) else {}
                refused=DeepSeekError('DeepSeek 未接受此操作；请刷新状态后核对',409);refused.code=str(error.get('code') or '');refused.detail=str(error.get('message') or '')[:200]
                raise refused
            return result.get('value')
        except (OSError,ValueError,http.client.HTTPException):
            # The port or the cookie may be stale: drop them so the next call finds the service again (11-16).
            self.connection=None;self.checked=0
            raise DeepSeekError('DeepSeek 连接中断，操作结果尚未确认；请核对后再操作',503) from None
        finally:conn.close()


QUESTION_ANSWERED='这个问题已经答过了，以 DeepSeek 对话里的为准'
QUESTION_GONE='这个问题现在不在等回答了，请刷新后再看'
APPROVAL_DONE='这一步已经处理过了'
APPROVAL_GONE='这一步现在不在等处理了，请刷新后再看'


def request_call(request):
    """The tool call a waterfall request belongs to: user questions say wait.callId, approvals say callId.
    The eventId is only the connection's delivery number and changes when the host sends the same step again."""
    if not isinstance(request,dict):return ''
    wait=request.get('wait')
    value=request.get('callId') or request.get('toolCallId') or (wait.get('callId') if isinstance(wait,dict) else None)
    return value if isinstance(value,str) else ''

class Bridge:
    def __init__(self, client=None, root=None, links=None):
        self.client=client or Client();self.lock=threading.RLock();self.cache=(0,None);self.links=links
        self.list_lock=threading.Lock();self.list_thread=None;self._catalogs={}
        self.root=Path(root or DATA/'attachments');self.root.mkdir(exist_ok=True,parents=True)
        self.images_path=self.root/'deepseek-images.json'
        self.db=self.root/'deepseek-requests.sqlite';self.uploads=None
        self.log=None  # remote.Log for the day's file: "回答：…" beside the "通知：…" lines
        self.events=Interactions(self.client,note=self._note_answer,answered=self.answered_in_records)
        self.transcripts={}
        with self._db():pass  # the file is made now; every open below also makes its table
    @contextmanager
    def _db(self):
        # 11-12: the data folder was wiped; the table must come back with the file, or the first send after a wipe
        # raises no such table: requests.
        connection=sqlite3.connect(self.db,timeout=10)
        try:
            with connection:
                connection.execute('CREATE TABLE IF NOT EXISTS requests(id TEXT PRIMARY KEY, session TEXT, digest TEXT, state TEXT, result TEXT)')
                yield connection
        finally:connection.close()

    def listing(self, fresh=False):
        """organize() over the host's session list; 6000 多个对话时 session/list 要 2.5–5 秒（12-06），
        所以不拿 self.lock，留着的列表超过 LIST_FRESH 就在后台重读，超过 LIST_KEEP 才当场等。"""
        stamp,value=self.cache
        age=time.monotonic()-stamp
        if value is not None and not fresh and age<LIST_KEEP:
            if age>=LIST_FRESH:self._refresh_listing_soon()
            return value
        return self._load_listing()
    def _load_listing(self):
        data=self.client.call('session/list',{'_request':{}})
        if not isinstance(data,dict) or not isinstance(data.get('items'),list):raise DeepSeekError('DeepSeek 对话目录格式不兼容',503)
        rows=[];workspace=workspace_meta();archived=set(workspace.get('archivedSessionIds',[]));pinned=set(workspace.get('pinnedSessionIds',[]))
        for row in data['items']:
            if not isinstance(row,dict) or not row.get('sessionId') or row.get('blank') or row.get('sessionId') in archived:continue
            sid=str(row['sessionId']);v=(row.get('projections') or {}).get('values') or {};cwd=row.get('cwd') or v.get('workingDirectory') or ''
            status='waiting' if (v.get('userQuestions') or {}).get('active') or self.events.for_session(sid) else 'running' if row.get('running') else 'idle'
            entry={'id':sid,'cwd':str(cwd),'updated':int(row.get('updatedAt') or 0),'running':bool(row.get('running')),'status':status,
                         'title':str(v.get('title') or ''),'values':v,'parent':str(row.get('parentSessionId') or ''),
                         'subagent':row.get('origin')=='subagent'}
            if entry['running']:  # 0.6.4: the list's timer needs the turn's own start
                outline=v.get('turnOutline') or []
                try:entry['turn_started'],_,entry['step']=self._turn_times(sid,(outline[-1] or {}).get('seq') if outline else 0)
                except DeepSeekError:pass
            rows.append(entry)
        value=organize(rows,workspace_members(),self.links or parent_links(),pinned)
        self.cache=(time.monotonic(),value)
        return value
    def _refresh_listing_soon(self):
        with self.list_lock:
            if self.list_thread and self.list_thread.is_alive():return
            self.list_thread=threading.Thread(target=self._refresh_quietly,daemon=True,name='deepseek-list')
            self.list_thread.start()
    def _refresh_quietly(self):
        try:self._load_listing()
        except Exception:pass
    def _kept(self):
        stamp,value=self.cache
        if value is None or time.monotonic()-stamp>=LIST_FRESH:self._refresh_listing_soon()
        return value
    def _stale(self):
        stamp,value=self.cache
        if value is None:self.cache=(0.0,None)
        else:self.cache=(time.monotonic()-LIST_FRESH,value)
    def catalog(self, fresh=False):
        """The conversations, each with its children."""
        return copy.deepcopy(self.listing(fresh)['top'])
    def ungrouped(self, fresh=False):
        return copy.deepcopy(self.listing(fresh)['ungrouped'])
    def rename(self, sid, title):
        item = self.find(sid)
        if item.get('kind') == 'subagent':
            raise DeepSeekError('子智能体的名字由 DeepSeek 自己起，不能改', 400)
        self.client.call('session/rename', {'request': {'sessionId': sid, 'title': title}})
        self.listing(fresh=True)
        return {'ok': True, 'id': sid, 'title': title}

    def find(self, sid):
        if not isinstance(sid,str) or not SESSION_ID.fullmatch(sid):raise DeepSeekError('DeepSeek 对话编号无效',400)
        value=self._kept()
        row=value['index'].get(sid) if value is not None else None
        if row:return {k:copy.deepcopy(v) for k,v in row.items() if k!='children'}
        p=self.client.call('session/projections',{'request':{'sessionId':sid}})
        if not p:raise DeepSeekError('找不到 DeepSeek 对话',404)
        v=p['values'];cwd=v.get('workingDirectory') or ''
        return dict(app='deepseek',id=sid,title=v.get('title') or '新对话',cwd=cwd,folder=Path(cwd).name,updated=0,status='idle')
    def subagents(self,sid):
        """Child subagent sessions this conversation opened, with the host's current running flag (10-19). A kept list
        answers however old it is, refreshed in the background (12-06: an old list used to make every state read wait
        2.5–5 s for session/list); only with no list at all yet is one read now."""
        listed=self._kept()
        if listed is None:
            try:listed=self.listing()
            except DeepSeekError:return []
        idx=listed['index']
        return [{'id':r['id'],'title':r['title'],'running':r['running'],'updated':r['updated']}
                for r in listed['rows']
                if r['parent']==sid and (idx.get(r['id']) or {}).get('kind')!='fork']
    def _subagents(self,sid,values):
        """The projection's ordered list (labels the desktop shows) joined with the live child sessions."""
        catalog={str(c['childId']):c for c in subagent_catalog(values)}
        live={row['id']:row for row in self.subagents(sid)}
        rows=[]
        for child,entry in catalog.items():
            state=live.get(child) or {}
            rows.append({'id':child,'label':str(entry.get('label') or '子智能体'),'mode':str(entry.get('mode') or ''),
                         'title':str(state.get('title') or ''),'running':bool(state.get('running')),
                         'created':int(entry.get('createdAt') or 0),'updated':int(state.get('updated') or 0)})
        for child,state in live.items():
            if child in catalog:continue
            rows.append({'id':child,'label':(state['title'] or '子智能体')[:60],'mode':'','title':state['title'],
                         'running':state['running'],'created':0,'updated':state['updated']})
        return rows
    def _events(self,sid,start_seq=0,records=None):
        """The newest events of a session (100), reaching back to the turn/start at start_seq when it is older."""
        if records is not None:return [v.get('event') or {} for v in records]
        try:page,_=self.records(sid,limit=100)
        except Exception:return []
        events=[v.get('event') or {} for v in page.get('records',[])]
        if start_seq and not any(e.get('type')=='turn/start' for e in events):
            try:earlier,_=self.records(sid,before=str(int(start_seq)+1),limit=5)
            except Exception:earlier={}
            events=[v.get('event') or {} for v in earlier.get('records',[])]+events
        return events
    def _turn_times(self,sid,start_seq=0,records=None,events=None):
        """The newest turn/start and turn/end events as Unix seconds, and the latest tool action (0.6.4)."""
        if events is None:events=self._events(sid,start_seq,records)
        if not events:return 0,0,''
        starts=[int(e['time']/1000) for e in events if e.get('type')=='turn/start' and e.get('time')]
        ends=[int(e['time']/1000) for e in events if e.get('type')=='turn/end' and e.get('time')]
        from chats import _step_of
        step=''
        last_start=next((e for e in reversed(events) if e.get('type')=='turn/start'),None)
        turn_id=(last_start.get('data') or {}).get('turn') if last_start else None
        for e in reversed(events):
            if e.get('type')=='tool/call':
                data=e.get('data') or {}
                if turn_id is not None and data.get('turn')!=turn_id:continue
                step=_step_of('deepseek',str(data.get('name') or ''))
                if step:break
        return (starts[-1] if starts else 0),(ends[-1] if ends else 0),step
    @staticmethod
    def _running_in(events):
        start=end=-1
        for idx in range(len(events)-1,-1,-1):
            kind=events[idx].get('type')
            if start<0 and kind=='turn/start':start=idx
            if end<0 and kind=='turn/end':end=idx
            if start>=0 and end>=0:break
        return start>=0 and (end<0 or start>end)
    def state(self,sid):
        item=self.find(sid);p=self.client.call('session/projections',{'request':{'sessionId':sid}})
        if not p or p.get('kind')!='sequenced':raise DeepSeekError('DeepSeek 对话需要在电脑上升级记录格式',409)
        v=p['values'];selection=(v.get('modelSelection') or {}).get('next') or {}
        outline=v.get('turnOutline') or []
        preset=current_permission(v)
        started,ended,step=(0,0,'');events=[]
        if outline or item.get('_running'):
            events=self._events(sid,(outline[-1] or {}).get('seq') if outline else 0)
            started,ended,step=self._turn_times(sid,events=events)
        # 0.6.6: a compaction (its /compact from the phone, or DeepSeek running out of room) shows as 压缩上下文, and the
        # context ring rides on this state, read every 2.5 s, since the live stream gets the numbers only once.
        compacting,compact_started=compaction(events)
        running=self._running_in(events) or compacting if events else bool(item.get('_running'))
        status='waiting' if (v.get('userQuestions') or {}).get('active') or self.events.for_session(sid) else 'running' if running else 'idle'
        return {'available':True,'id':sid,'running':running,'status':status,
            'turn_id':str(outline[-1]['turn']) if outline else None,
            # 11-27: the phone counts a running turn (and a compaction) up from these against its own now.
            'turn_started':pc_clock.to_true_seconds(started),'turn_ended':pc_clock.to_true_seconds(ended),
            'step':'compact' if compacting else step if running else '',
            'compacting':compacting,'compact_started':pc_clock.to_true_seconds(compact_started),'runtime':runtime_of(v),
            'settings':selection,'images':self.image_support().get(selection.get('model')),
            'questions':(v.get('userQuestions') or {}).get('active',[]),
            'inbox':v.get('inbox',{}),'queued':queued_messages(v.get('inbox')),
            'permission':preset or '','permission_name':permission_name(preset),'permission_available':preset is not None,
            'seq':p['asOfSeq'],'subagents':self._subagents(sid,v),
            'interactions':self.events.for_session(sid),'interactions_available':self.events.ready}
    # -- permission presets and the queue (10-20). The Harness switches a session's preset through its /permission
    # command (commands/execute logs command/run, then the permissions projection moves); the presets on offer are
    # permissionPresets/catalog. A queued message is changed with session/updateQueue (steer: hand it to the running turn
    # now; remove: drop it), as Codex's queue tray does.
    def _port(self):
        connection=getattr(self.client,'connection',None)
        return connection[0] if isinstance(connection,tuple) and connection else None
    def _catalog(self,name,read):
        port=self._port()
        stamp,kept_port,value=self._catalogs.get(name,(0.0,None,None))
        if value is not None and kept_port==port and time.monotonic()-stamp<CATALOG_KEEP:return value
        value=read()
        self._catalogs[name]=(time.monotonic(),self._port(),value)
        return value
    def permissions(self,sid=''):
        def read():
            found=self.client.call('permissionPresets/catalog',{})
            if not isinstance(found,dict) or not isinstance(found.get('options'),list):raise DeepSeekError('DeepSeek 权限目录格式不兼容',503)
            return found
        found=self._catalog('presets',read)
        options=[]
        for o in found['options']:
            if not isinstance(o,dict) or not isinstance(o.get('value'),str) or o['value']=='custom':continue  # custom: a derived display state
            name,text=PERMISSIONS.get(o['value'],(str(o.get('name') or o['value']),str(o.get('description') or '')))
            options.append({'value':o['value'],'name':name,'description':text,'confirm':o['value'] in RISKY_PERMISSIONS})
        return {'options':options,'current':self.permission_of(sid) if sid else ''}
    def permission_of(self,sid):
        p=self.client.call('session/projections',{'request':{'sessionId':sid}})
        return current_permission((p or {}).get('values') or {}) or ''
    def set_permission(self,sid,preset,confirmed=False):
        self.find(sid)
        found=self.permissions(sid);option=next((o for o in found['options'] if o['value']==preset),None)
        if option is None:raise DeepSeekError('这个权限选项已不在 DeepSeek 的目录里，请刷新后再选',409)
        if option['confirm'] and not confirmed:raise DeepSeekError('「'+option['name']+'」要先在手机上确认',400)
        if found['current']==preset:return {'accepted':True,'permission':preset,'text':'已经是「'+option['name']+'」'}
        result=self.client.call('commands/execute',{'agentId':sid,'line':'/permission '+preset,'submittedAttachments':[]})
        if isinstance(result,dict) and result.get('kind')=='error':
            raise DeepSeekError('DeepSeek 没有切换权限：'+str(result.get('text') or '')[:160],409)
        deadline=time.monotonic()+4
        while True:  # the session's own record is the authority, as on the desktop
            if self.permission_of(sid)==preset:
                self._stale()
                return {'accepted':True,'permission':preset,'text':'已切换为「'+option['name']+'」'}
            if time.monotonic()>=deadline:raise DeepSeekError('DeepSeek 收到了切换命令，但还没看到新的权限；请刷新后核对',409)
            time.sleep(.3)
    def queue_action(self,sid,item_id,action):
        self.find(sid)
        if action not in ('steer','remove'):raise DeepSeekError('排队操作无效',400)
        if not isinstance(item_id,str) or not re.fullmatch(r'[A-Za-z0-9_.:-]{1,100}',item_id):raise DeepSeekError('排队消息编号无效',400)
        self.client.call('session/updateQueue',{'request':{'sessionId':sid,'itemId':item_id,'action':{'kind':action}}})
        return {'accepted':True,'text':'已立即补充给这一轮' if action=='steer' else '已取消排队'}
    def records(self,sid,before='',limit=60):
        p=self.client.call('session/projections',{'request':{'sessionId':sid}})
        if not p or p.get('kind')!='sequenced':raise DeepSeekError('DeepSeek 记录暂不可读',409)
        req={'address':{'kind':'session','sessionId':sid},'throughSeq':p['asOfSeq'],'maxMessages':max(5,min(100,limit))}
        if before:req['beforeSeq']=int(before)
        return self.client.call('session/page',{'request':req}),p
    def conversation(self,sid,limit=60,before='',around=''):
        # A row's id starts with its event's seq ("12", "12:thinking"); a tool call or a subagent ("tool:…",
        # "subagent:…") carries none, so around one of those the latest page is read (10-27: int('tool') failed).
        if around and (seq:=re.match(r'\d+(?=:|$)',str(around))):before=str(int(seq.group())+1)
        item=self.find(sid);page,p=self.records(sid,before,limit);rows=public_messages(page['records'],sid)
        seqs=[r['event']['seq'] for r in page['records'] if r.get('event')]
        v=p['values']
        subs=self._subagents(sid,v);by_child={s['id']:s for s in subs}
        for row in rows:
            if row.get('role')!='subagent':continue
            live=by_child.get(row.get('child'))
            if live is not None:row['status']='running' if live['running'] else 'done'
        outline=v.get('turnOutline') or []
        started,ended,step=self._turn_times(sid,(outline[-1] or {}).get('seq') if outline else 0,
                                           records=page.get('records',[]))
        return {k:val for k,val in item.items() if not k.startswith('_')}|{'messages':rows,'subagents':subs,
            # 11-27: the page's own timer is counted from these against the phone's own now.
            'turn_started':pc_clock.to_true_seconds(started),'turn_ended':pc_clock.to_true_seconds(ended),
            'step':step if item.get('_running') else '',
            'size':p['asOfSeq'],'modified':item.get('updated',0),'runtime':runtime_of(v),
            'has_more':bool(page['hasMore'] and seqs),'next_cursor':str(min(seqs)) if seqs and page['hasMore'] else None,
            'has_newer':bool(before),'reset':False,'total':len(rows)}
    def image(self,sid,ident,thumbnail=False):
        self.find(sid)
        if not isinstance(ident,str) or not re.fullmatch(r'sha256:[0-9a-f]{64}',ident):raise DeepSeekError('图片编号无效',400)
        result=self.client.call('session/attachment',{'request':{'sessionId':sid,'attachmentId':ident}})
        meta=result['attachment'];mime=meta['mediaType']
        if mime not in ('image/png','image/jpeg','image/webp','image/gif') or meta['bytes']>20<<20:raise DeepSeekError('图片格式或尺寸不受支持',400)
        raw=base64.b64decode(result['data'],validate=True)
        if len(raw)!=meta['bytes']:raise DeepSeekError('图片数据不完整',503)
        if thumbnail:
            import io
            from PIL import Image
            with Image.open(io.BytesIO(raw)) as image:
                image.thumbnail((320,320));out=io.BytesIO();image.save(out,format='PNG');raw=out.getvalue();mime='image/png'
        return raw,mime
    def receipt(self,rid):
        with self._db() as db:row=db.execute('SELECT session,state,result FROM requests WHERE id=?',(rid,)).fetchone()
        if not row:
            # 11-26 P1/8.1: the request record reads and holds no row for this id, so the message never arrived. The file
            # itself is made when the service starts (_db), so "no file" cannot be told from "no record" here.
            return {'state':'unknown','missing':True}
        if row[1]=='unconfirmed':
            # Confirm the exact host-stamped request identity, never matching text.
            try:
                if row[0]=='session-'+str(uuid.uuid5(uuid.NAMESPACE_URL,'agent-remote:'+rid)):
                    item=self.find(row[0]);result={k:item[k] for k in ('app','id','title','cwd','folder')};result['accepted']=True
                    with self._db() as db:db.execute('UPDATE requests SET state=?,result=? WHERE id=?',('accepted',json.dumps(result),rid))
                    return {'id':row[0],'state':'accepted','result':result}
                page,p=self.records(row[0],limit=100)
                candidates=[r.get('event',{}).get('data',{}) for r in page['records'] if r.get('event',{}).get('type')=='user/message']
                inbox=p['values'].get('inbox',{})
                candidates+=inbox.get('next-turn',[])+inbox.get('next-step',[])
                if any((m.get('source') or {}).get('rpcId')==rid for m in candidates):
                    result={'accepted':True,'request_id':rid,'text':'已按请求编号确认送达'}
                    with self._db() as db:db.execute('UPDATE requests SET state=?,result=? WHERE id=?',('accepted',json.dumps(result),rid))
                    return {'id':row[0],'state':'accepted','result':result}
            except DeepSeekError:pass
        return {'id':row[0],'state':row[1],'result':json.loads(row[2])}
    def once(self,rid,sid,payload,operation):
        if not isinstance(rid,str) or not re.fullmatch(r'[a-f0-9-]{16,64}',rid):raise DeepSeekError('请求编号无效',400)
        digest=hashlib.sha256(json.dumps(payload,sort_keys=True,ensure_ascii=False).encode()).hexdigest()
        with self.lock:
            with self._db() as db:
                old=db.execute('SELECT session,digest,state,result FROM requests WHERE id=?',(rid,)).fetchone()
                if old:
                    if old[:2]!=(sid,digest):raise DeepSeekError('请求编号已用于其他内容',409)
                    if old[2]=='accepted':return json.loads(old[3])
                    raise DeepSeekError('上次操作结果尚未确认，不会自动重复发送；请核对对话',409)
                db.execute('INSERT INTO requests VALUES(?,?,?,?,?)',(rid,sid,digest,'unconfirmed','{}'))
            try:result=operation()
            except DeepSeekError as exc:
                if exc.not_submitted:
                    with self._db() as db:db.execute("DELETE FROM requests WHERE id=? AND state='unconfirmed'",(rid,))
                raise
            with self._db() as db:db.execute('UPDATE requests SET state=?,result=? WHERE id=?',('accepted',json.dumps(result),rid))
            self._stale()
            return result
    def _note_send(self,sid,text,pictures,started,exc):
        if not self.log:return
        try:
            try:title=self.find(sid).get('title') or '（无标题）'
            except Exception:title='（无标题）'
            seconds=time.monotonic()-started
            if exc is None:
                pics=f'，{pictures} 张图' if pictures else ''
                self.log(f'发给 DeepSeek「{title}」：{len(text)} 字{pics}（{seconds:.1f} 秒提交）')
            else:
                line=f'没发给 DeepSeek「{title}」（{seconds:.1f} 秒）：{exc}'
                code=getattr(exc,'code','')
                if code:line+=f'；代码 {code}'
                detail=getattr(exc,'detail','')
                if detail:line+=f'；{detail}'
                self.log(line)
        except Exception:pass
    def _check_desktop_intent(self, sid, body):
        if 'desktop_intent' not in body:
            return
        state = self.state(sid)
        mode = body['desktop_intent']
        if mode == 'send' and body.get('intent') == 'steer' and state['status'] == 'idle':
            return
        if (mode in ('steer', 'queue') and body.get('intent') == mode and state['status'] == 'running'
                and body.get('expected_turn') and body['expected_turn'] == state.get('turn_id')):
            return
        raise DeepSeekError('当前轮次已变化，请核对后再发送', 409, not_submitted=True)

    def send_planned(self, body):
        return self.send(body, route_intent=True)

    def send(self,body, *, route_intent=False):
        started=time.monotonic()
        sid=body.get('id');self.find(sid);text=body.get('text','');ids=body.get('attachments',[])
        if not isinstance(text,str) or len(text)>20000 or not isinstance(ids,list) or len(ids)>5 or any(not isinstance(i,str) for i in ids) or len(set(ids))!=len(ids):raise DeepSeekError('消息或图片数量超出限制',400,not_submitted=True)
        if (composer_commands.parse(text) or ('',))[0]=='/compact' and (ids or body.get('references')):
            raise DeepSeekError('请移除引用和图片，单独发送 /compact。',400,not_submitted=True)
        if body.get('references'):  # conversations and files (10-20: their paths go under the text); no skills
            if not getattr(self,'references',None):raise DeepSeekError('引用服务暂不可用',503,not_submitted=True)
            if any(not isinstance(ref,dict) or ref.get('kind') not in ('chat','file','folder','quote','handback') for ref in body['references']):raise DeepSeekError('DeepSeek 不能用技能，只能引用对话、文字、交回结论和附文件',400,not_submitted=True)
            text,_=self.references.compose('deepseek',sid,text,body['references'])
        content=[{'type':'text','text':text}] if text.strip() else []
        total=0
        for ident in ids:
            meta=self.uploads.attachment(ident,sid)
            if meta.get('app')!='deepseek':raise DeepSeekError('图片不属于 DeepSeek 对话',400,not_submitted=True)
            raw=Path(meta['path']).read_bytes()
            total+=len(raw)
            if len(raw)>20<<20:raise DeepSeekError('图片转换后超过 20 MB',400,not_submitted=True)
            if total>50<<20:raise DeepSeekError('图片合计超过 50 MB',400,not_submitted=True)
            content.append({'type':'image','mediaType':'image/png','data':base64.b64encode(raw).decode(),'name':meta['name']})
        if not content:raise DeepSeekError('请输入消息或添加图片',400,not_submitted=True)
        mode=body.get('intent','steer')
        if mode not in ('auto','send','next_invocation','after_turn','queue','steer'):raise DeepSeekError('发送模式无效',400,not_submitted=True)
        rid=body.get('request_id')
        # 0.6.6: a slash command of DeepSeek's own list runs as its box runs it; sent as a prompt, the model read the words
        command=composer_commands.parse(text)
        if command and not ids and not body.get('references') and command[0][1:] not in composer_commands.DEEPSEEK_HIDDEN \
                and any(c['name']==command[0][1:] for c in self.commands(sid)):
            if body.get('desktop_intent') in ('queue', 'steer'):
                raise DeepSeekError('原厂命令需要在空闲时执行', 409, not_submitted=True)
            return self.command(sid,body,text.strip())
        def operation():
            details = {}
            mode = body.get("intent", "steer")
            if route_intent:
                from agents.base import choose_send
                state = self.state(sid)
                details = choose_send(body, state["status"] == "running", state.get("turn_id"),
                                      state["status"] == "waiting", "DeepSeek")
                mode = "queue" if details["delivered_as"] == "queued" else "steer"
            else:
                self._check_desktop_intent(sid, body)
            try:
                result=self.client.call('session/prompt',{'request':{'sessionId':sid,'requestId':rid,'mode':mode,'content':content,'clientTimeZone':'Asia/Taipei'}})
            except DeepSeekError as exc:
                if ids and getattr(exc,'code','')==IMAGE_REFUSED:
                    match=re.search(r'Model "([^"]+)"',getattr(exc,'detail','') or '')
                    model=match.group(1) if match else self._model_of(sid)
                    self._note_images(model,False)
                    raise self._image_refusal(model) from None
                raise
            if result.get('accepted') is not True:raise DeepSeekError('DeepSeek 尚未确认接收')
            if ids:self._note_images(self._model_of(sid),True)
            for ident in ids:
                meta=self.uploads.attachment(ident,sid);meta['used']=True;self.uploads._write_meta(meta)
            return {'accepted':True, 'text':'已排队' if mode=='queue' else '已交给 DeepSeek', 'request_id':rid, **details}
        try:result=self.once(rid,sid,body,operation)
        except DeepSeekError as exc:
            self._note_send(sid,text,len(ids),started,exc)
            raise
        self._note_send(sid,text,len(ids),started,None)
        return result
    def commands(self,sid):
        """The session's own slash commands (commands/list, 0.6.6): name, description and the hint for what follows.
        Kept a minute per session: the list changes only with DeepSeek itself."""
        self.find(sid)
        now=time.monotonic();cache=self.__dict__.setdefault('_commands',{})
        hit=cache.get(sid)
        if hit and now-hit[0]<60:return hit[1]
        result=self.client.call('commands/list',{'agentId':sid})
        rows=result.get('commands') if isinstance(result,dict) else result
        found=[]
        for row in rows if isinstance(rows,list) else []:
            if not isinstance(row,dict) or not isinstance(row.get('name'),str) or not re.fullmatch(r'[A-Za-z][\w:.-]{0,63}',row['name']):continue
            hint=row['input'].get('hint') if isinstance(row.get('input'),dict) else ''
            found.append({'name':row['name'],'description':str(row.get('description') or ''),'hint':str(hint or '')})
        cache[sid]=(now,found)
        if len(cache)>40:cache.pop(next(iter(cache)))
        return found
    def command(self,sid,body,line):
        """A slash command typed on the phone (0.6.6): commands/execute, as the desktop's box runs it."""
        name=line.split()[0]
        def operation():
            self._check_desktop_intent(sid, body)
            if self.state(sid).get('running'):
                raise DeepSeekError('原厂命令需要在空闲时执行', 409, not_submitted=True)
            result=self.client.call('commands/execute',{'agentId':sid,'line':line,'submittedAttachments':[]})
            if isinstance(result,dict) and result.get('kind')=='error':
                raise DeepSeekError('DeepSeek 没有执行 '+name+'：'+str(result.get('text') or '')[:160],409,not_submitted=True)
            return {'accepted':True,'text':'已执行 '+name,'request_id':body.get('request_id'),'command':name}
        return self.once(body.get('request_id'),sid,body,operation)
    def stop(self,sid,expected_turn=None):
        state=self.state(sid)
        if not state.get('running') or not expected_turn or expected_turn!=state['turn_id']:raise DeepSeekError('当前轮次已变化，请刷新后再停止')
        return self.client.call('session/cancel',{'request':{'sessionId':sid}})
    def image_support(self):
        support=dict(IMAGE_SUPPORT_SEED)
        try:data=json.loads(self.images_path.read_text(encoding='utf-8'))
        except (OSError,ValueError):data={}
        if isinstance(data,dict):
            for key,val in data.items():
                if isinstance(key,str) and isinstance(val,bool):support[key]=val
        return support
    def _note_images(self,model,ok):
        if not model:return
        ok=bool(ok)
        with self.lock:
            try:
                data=json.loads(self.images_path.read_text(encoding='utf-8'))
                if not isinstance(data,dict):data={}
            except (OSError,ValueError):data={}
            if data.get(model) is ok:return
            data[model]=ok
            temp=self.images_path.with_suffix('.tmp')
            temp.write_text(json.dumps(data,ensure_ascii=False),encoding='utf-8')
            temp.replace(self.images_path)
    def image_models(self):
        try:catalog=self.models()
        except DeepSeekError:return []
        routable=set(catalog.get('routableProviders') or []) if isinstance(catalog,dict) else set()
        rows=[]
        for group in (catalog.get('groups') or []) if isinstance(catalog,dict) else []:
            if not isinstance(group,dict):continue
            if routable and group.get('id') not in routable:continue
            for model in group.get('models') or []:
                if isinstance(model,dict) and model.get('images') is True and model.get('id'):
                    rows.append({'provider':group.get('id') or '','model':model['id'],'name':model.get('name') or model['id']})
        return rows
    def _model_of(self,sid):
        try:
            p=self.client.call('session/projections',{'request':{'sessionId':sid}})
            selection=(((p or {}).get('values') or {}).get('modelSelection') or {}).get('next') or {}
            return str(selection.get('model') or '')
        except Exception:return ''
    def _model_name(self,model):
        if not model:return ''
        try:catalog=self.models()
        except DeepSeekError:return model
        for group in (catalog.get('groups') or []) if isinstance(catalog,dict) else []:
            if not isinstance(group,dict):continue
            for item in group.get('models') or []:
                if isinstance(item,dict) and item.get('id')==model:return item.get('name') or model
        return model
    def _image_refusal(self,model):
        name=self._model_name(model) or '这个模型'
        choices=self.image_models()
        if choices:text=f'{name} 看不了图片：换成 {choices[0]["name"]} 再发，或者去掉图片'
        else:text=f'{name} 看不了图片：去掉图片再发'
        error=DeepSeekError(text,400,not_submitted=True)
        error.code='image_unsupported';error.model=model;error.image_models=choices
        return error
    def models(self):
        catalog=copy.deepcopy(self._catalog('models',lambda:self.client.call('session/modelCatalog',{})))
        support=self.image_support()
        if isinstance(catalog,dict):
            for group in catalog.get('groups') or []:
                if not isinstance(group,dict):continue
                for model in group.get('models') or []:
                    if isinstance(model,dict) and 'id' in model:model['images']=support.get(model['id'])
        return catalog
    def select_model(self,sid,selection):
        self.find(sid)
        allowed={k:selection[k] for k in ('provider','model','reasoningEffort') if k in selection}
        if not all(isinstance(v,str) for v in allowed.values()):raise DeepSeekError('模型选择无效',400)
        return self.client.call('session/selectModel',{'request':{'sessionId':sid,**allowed}})
    def create(self,body):
        rid=body.get('request_id');folder=body.get('folder')
        if not isinstance(folder,str) or not Path(folder).is_absolute() or not Path(folder).is_dir():raise DeepSeekError('请选择存在的项目文件夹',400)
        workspace=workspace_for(folder,body.get('workspace_id'))
        sid='session-'+str(uuid.uuid5(uuid.NAMESPACE_URL,'agent-remote:'+str(rid)))
        self.receipt(rid)  # reconcile a timed-out creation; once() still checks its fingerprint
        def operation():
            result=self.client.call('session/create',{'request':{'sessionId':sid,'workspaceId':workspace['id']}})
            created=result['sessionId']
            if body.get('settings'):self.select_model(created,body['settings'])
            return {'accepted':True,'id':created,'app':'deepseek','title':'新对话','cwd':folder,'folder':Path(folder).name}
        result=self.once(rid,sid,body,operation)
        deadline=time.monotonic()+5
        while True:
            member=(workspace_members() or {}).get(result['id'])
            if member and member['id']==workspace['id']:return result
            if time.monotonic()>=deadline:raise DeepSeekError('对话已创建，但尚未确认归入所选工作区；首条消息未发送，请核对',409)
            time.sleep(.2)
    def fork(self,body):
        sid=str(body.get('id') or '').strip()
        source=self.find(sid)
        rid=str(body.get('request_id') or '').strip()
        if not rid or not re.fullmatch(r'[A-Za-z0-9._:-]{8,128}',rid):raise DeepSeekError('分叉请求编号无效',400,not_submitted=True)
        prompt=body.get('prompt')
        if prompt is None:prompt=''
        if not isinstance(prompt,str) or len(prompt)>20000:raise DeepSeekError('分叉附带的消息无效或过长',400,not_submitted=True)
        once_rid=str(uuid.uuid5(uuid.NAMESPACE_URL,'teleply-fork:'+rid))
        def operation():
            try:
                res=self.client.call('session/fork',{'request':{'sessionId':sid}})
            except DeepSeekError as exc:
                msg=str(exc)
                if 'fork-unavailable' in msg or 'no completed turn' in msg.lower():
                    raise DeepSeekError('这个对话还没有已完成的回复，暂时不能分叉',409,not_submitted=True) from None
                if 'not-found' in msg or 'not found' in msg.lower():
                    raise DeepSeekError('找不到要分叉的 DeepSeek 对话',404,not_submitted=True) from None
                raise
            child_id=str((res or {}).get('sessionId') or '').strip()
            if not child_id:raise DeepSeekError('DeepSeek 没有返回新分叉的对话编号',502)
            return {'ok':True,'app':'deepseek','id':child_id,'parent':sid,'kind':'fork',
                    'title':source.get('title') or '分叉对话','prompt_sent':False,'prompt_error':''}
        result=dict(self.once(once_rid,sid,{'op':'fork','id':sid},operation))
        self._stale()
        if prompt.strip() and not result.get('prompt_sent'):
            first_rid=str(uuid.uuid5(uuid.NAMESPACE_URL,'teleply-fork-first:'+rid))
            try:
                self.send({'id':result['id'],'text':prompt,'request_id':first_rid,'intent':'steer'})
                result['prompt_sent']=True;result['prompt_error']=''
            except DeepSeekError as exc:
                result['prompt_sent']=False;result['prompt_error']=str(exc)
            with self._db() as db:
                db.execute('UPDATE requests SET result=? WHERE id=?',(json.dumps(result,ensure_ascii=False),once_rid))
            self._stale()
        return result
    def _note_answer(self,sid,call,outcome):
        """One line in the day's log (remote.Log): the app, the conversation, the call's tail and what happened.
        The answers themselves are never written."""
        if not self.log:return
        try:title=self.find(sid).get('title') or '（无标题）'
        except Exception:title='（无标题）'
        try:self.log(f'回答：DeepSeek「{title}」{call[-6:] if call else "（无编号）"} {outcome}')
        except Exception:pass
    def answered_in_records(self,sid,call,pages=2):
        """Whether the conversation already holds this call's outcome: answered on another device or a moment
        ago. One or two newest pages are enough; the record is the authority, the live cards may lag behind it."""
        if not isinstance(call,str) or not call:return False
        before=''
        try:
            for _ in range(max(1,pages)):
                page,_=self.records(sid,before,100)
                if self._answer_record(page,call):return True
                seqs=[r['event']['seq'] for r in page.get('records') or [] if isinstance(r.get('event'),dict) and 'seq' in r['event']]
                if not page.get('hasMore') or not seqs:return False
                nxt=str(min(seqs))
                if nxt==before:return False
                before=nxt
        except DeepSeekError:return False
        return False
    @staticmethod
    def _answer_record(page,call):
        """A tool/result for the call is the record that closes it; the Harness also logs an admitted answer as a
        user-question-reply user message, which serves while the tool result is still being written."""
        for record in (page or {}).get('records') or []:
            event=record.get('event') if isinstance(record,dict) else None
            if not isinstance(event,dict):continue
            data=event.get('data') or {}
            if event.get('type')=='tool/result':
                message=data.get('message') if isinstance(data.get('message'),dict) else {}
                source=message.get('source') if isinstance(message.get('source'),dict) else {}
                if (message.get('toolCallId') or source.get('callId') or data.get('callId'))==call:return True
            elif event.get('type')=='user/message':
                message=data.get('message') if isinstance(data.get('message'),dict) else data
                source=message.get('source') if isinstance(message.get('source'),dict) else {}
                if source.get('kind')=='user-question-reply' and source.get('callId')==call:return True
        return False
    def _pending_question(self,sid,call,event_id):
        """The event still waiting for this question. The callId is the question's own identity, so a host that
        sent it again under a new eventId is still answerable through the event waiting now."""
        events=[e for e in self.events.for_session(sid) if e['event']=='user-questions/request']
        if call:
            same=[e for e in events if request_call(e['request'])==call]
            if same:return next((e for e in same if e['eventId']==event_id),same[-1])
        return next((e for e in events if e['eventId']==event_id),None)
    def answer(self,body):
        sid=body.get('id');call=body.get('call_id')
        if not isinstance(call,str):call=''
        try:
            if body.get('event_id'):
                pending=self._pending_question(sid,call,body['event_id'])
                if pending:
                    try:
                        validate_answers(pending['request'].get('questions',[]),body.get('answers'))
                        result=self.events.answer(sid,pending['eventId'],{'answers':body.get('answers',[])},'user-questions/request')
                    except DeepSeekError as exc:  # it left between the look and the answer
                        if exc.status!=409 or not call or not self.answered_in_records(sid,call):raise
                        result={'accepted':True,'already':True,'text':QUESTION_ANSWERED}
                    self._note_answer(sid,call,'已答过' if result.get('already') else '已提交')
                    return result
                if call and self.answered_in_records(sid,call):
                    self._note_answer(sid,call,'已答过')
                    return {'accepted':True,'already':True,'text':QUESTION_ANSWERED}
                raise DeepSeekError(QUESTION_GONE,409)
            state=self.state(sid)
            question=next((q for q in state['questions'] if q.get('callId')==call),None)
            if question:
                validate_answers(question['questions'],body.get('answers'))
                try:result=self.client.call('userQuestions/answer',{'agentId':sid,'callId':call,'answer':{'answers':body.get('answers',[])}})
                except DeepSeekError:
                    if not call or not self.answered_in_records(sid,call):raise
                    result=False
                if result is True:
                    self._note_answer(sid,call,'已提交')
                    return {'accepted':True}
                if not call or not self.answered_in_records(sid,call):raise DeepSeekError(QUESTION_GONE,409)
            elif call and self.answered_in_records(sid,call):
                pass
            else:
                raise DeepSeekError(QUESTION_GONE,409)
            self._note_answer(sid,call,'已答过')
            return {'accepted':True,'already':True,'text':QUESTION_ANSWERED}
        except DeepSeekError as exc:
            if getattr(exc,'status',None)==409:self._note_answer(sid,call,'拒绝：'+str(exc))
            raise

    def transcript(self,sid):
        item=self.find(sid);projection=self.client.call('session/projections',{'request':{'sessionId':sid}})
        seq=projection['asOfSeq'];cached=self.transcripts.get(sid)
        if cached and cached[0]==seq:return item,cached[1]
        before='';messages=[]
        while True:
            page,_=self.records(sid,before,100);messages=public_messages(page['records'],sid)+messages
            cuts=[v['event']['seq'] for v in page['records'] if v.get('event')]
            if not page['hasMore'] or not cuts:break
            next_before=str(min(cuts))
            if next_before==before:raise DeepSeekError('DeepSeek 分页未前进',503)
            before=next_before
        merged={}
        for message in messages:merged[message['id']]=merge_row(merged.get(message['id']),message)
        messages=sorted(merged.values(),key=lambda m:m['order'])
        entry=SimpleNamespace(messages=messages,by_id=merged,lock=threading.RLock())
        self.transcripts[sid]=(seq,entry)
        if len(self.transcripts)>8:self.transcripts.pop(next(iter(self.transcripts)))
        return item,entry

def validate_answers(questions,answers):
    if not isinstance(answers,list) or len(answers)!=len(questions):raise DeepSeekError('请完整回答每一个问题',400)
    mapped={a.get('id'):a for a in answers if isinstance(a,dict)}
    if len(mapped)!=len(questions) or set(mapped)!={q['id'] for q in questions}:raise DeepSeekError('问题编号不匹配',400)
    for q in questions:
        a=mapped[q['id']];selected=a.get('selected');custom=a.get('custom','')
        options={o['label'] for o in q.get('options',[])}
        if not isinstance(selected,list) or any(not isinstance(v,str) or v not in options for v in selected) or len(set(selected))!=len(selected):raise DeepSeekError('答案选项已变化',400)
        if not isinstance(custom,str) or len(custom)>20000 or not selected and not custom.strip():raise DeepSeekError('请填写答案',400)
        if not q.get('multiSelect') and len(selected)>1:raise DeepSeekError('此问题只能选择一个选项',400)

class Interactions:
    """One event client; an answer names the waiting event, and the call inside it outlives a resend.

    Unknown waterfalls are delegated, never auto-approved. Disconnect clears all
    cards, and reconnect obtains the host's current pending set. An answer that
    arrives after its card left is checked against the conversation's record, so
    a repeat becomes "already handled" instead of a scary error.
    """
    def __init__(self,client,note=None,answered=None):
        self.client=client;self.lock=threading.RLock();self.pending={};self.client_id=None
        self.ready=False;self.stopped=threading.Event();self.worker=None;self.socket=None
        self.note=note;self.answered=answered  # Bridge's log line and record lookup
        self.recent={};self.done={}  # eventId -> (agentId, callId) and the events this client answered
    def start(self):
        with self.lock:
            if self.worker and self.worker.is_alive():return
            self.worker=threading.Thread(target=self.run,name='deepseek-events',daemon=True);self.worker.start()
    def close(self):
        self.stopped.set()
        if self.socket:
            try:self.socket.close()
            except Exception:pass
    def for_session(self,sid):
        with self.lock:return copy.deepcopy([v for v in self.pending.values() if v['agentId']==sid])
    def frame(self,value):
        with self.lock:
            if value.get('type')=='ready':self.client_id=value['clientId'];self.ready=True
            elif value.get('type')=='cancel':self.pending.pop(value.get('eventId'),None)
            elif value.get('type')=='waterfall':
                if value.get('event') in ('approval/request','user-questions/request'):
                    self.pending[value['eventId']]={k:value[k] for k in ('eventId','agentId','event','request')}
                    call=request_call(value.get('request'))
                    if call:self._remember(value['eventId'],value['agentId'],call)
                elif self.client_id:
                    self.client.call('$events/result',dict(clientId=self.client_id,eventId=value['eventId'],outcome={'kind':'next'}))
    def _remember(self,eid,sid,call):
        """Keep the call behind an eventId after the event is gone (answered here, cancelled elsewhere, or the
        connection was replaced), so a late repeat can be told apart from a step that really vanished."""
        self.recent.pop(eid,None);self.recent[eid]=(sid,call)
        if len(self.recent)>100:self.recent.pop(next(iter(self.recent)))
    def _tell(self,sid,call,outcome,event):
        if self.note and event=='approval/request':self.note(sid,call,outcome)
    def answer(self,sid,eid,value,event):
        call='';submitted=False
        with self.lock:
            pending=self.pending.get(eid)
            if not (self.ready and pending and pending['agentId']==sid and pending['event']==event):
                # The event is gone (or not this session's/kind): a host resend carries a new eventId for the same
                # call, so look for the call it names and answer that one instead.
                entry=self.recent.get(eid);call=entry[1] if entry and entry[0]==sid else ''
                pending=None
                if call:
                    pending=next((v for v in self.pending.values() if v['agentId']==sid and v['event']==event and request_call(v['request'])==call),None)
                    if pending:eid=pending['eventId']
            if pending:
                call=request_call(pending['request'])
                if event=='approval/request' and value not in ('allowed-once','rejected'):raise DeepSeekError('批准选项无效',400)
                self.client.call('$events/result',dict(clientId=self.client_id,eventId=eid,outcome={'kind':'result','value':value}))
                self.pending.pop(eid,None)
                self.done[eid]=sid
                if len(self.done)>100:self.done.pop(next(iter(self.done)))
                submitted=True
        if submitted:
            self._tell(sid,call,'已提交',event)
            return {'submitted':True,'text':'已提交选择；以 DeepSeek 对话中的处理结果为准'}
        done,gone=((APPROVAL_DONE,APPROVAL_GONE) if event=='approval/request' else (QUESTION_ANSWERED,QUESTION_GONE))
        if self.done.get(eid)==sid or (call and self.answered and self.answered(sid,call)):
            self._tell(sid,call,'已答过',event)
            if event=='approval/request':return {'submitted':True,'already':True,'text':done}
            return {'accepted':True,'already':True,'text':done}
        self._tell(sid,call,'拒绝：'+gone,event)
        raise DeepSeekError(gone,409)
    def run(self):
        import websocket
        while not self.stopped.is_set():
            try:
                port,cookie=self.client.connection_info()
                self.socket=websocket.create_connection(f'ws://127.0.0.1:{port}/api/remote.mux',cookie=cookie,origin=f'http://127.0.0.1:{port}',timeout=5,http_no_proxy=['127.0.0.1'])
                self.socket.send(json.dumps({'type':'open','streamId':'events','endpoint':'$events','payload':{'args':{}}}))
                while not self.stopped.is_set():
                    try:raw=self.socket.recv()
                    except websocket.WebSocketTimeoutException:continue
                    if not raw:break
                    frame=json.loads(raw)
                    if frame.get('type')=='item' and frame.get('streamId')=='events':self.frame(frame['value'])
                    elif frame.get('type') in ('error','end'):break
            except Exception:pass  # never log headers, cookies or raw protocol error data
            finally:
                if self.socket:
                    try:self.socket.close()
                    except Exception:pass
                with self.lock:self.ready=False;self.client_id=None;self.pending.clear()
            self.stopped.wait(3)

_bridge=None
def bridge():
    global _bridge
    if _bridge is None:_bridge=Bridge()
    return _bridge

def listing():
    """{top, ungrouped, index, rows}: from the running Harness, or from its stored summaries while it is closed."""
    if not HOME.is_dir():return organize([],None)
    try:return bridge().listing()
    except DeepSeekError:return offline_listing()

def catalog():
    """The conversations (each with its children): what the list, the tree, the references and the notices show."""
    return copy.deepcopy(listing()['top'])

def offline_listing():
    """Stored summaries remain discoverable while Harness is closed; status is unknown.
    The stored header has no parentSessionId, so a subagent's conversation comes from that conversation's own
    subagentCatalog; a subagent's file is named by its bare id."""
    rows=[];parents={}
    workspace=workspace_meta()
    archived=set(workspace.get('archivedSessionIds',[]));pinned=set(workspace.get('pinnedSessionIds',[]))
    for path in (HOME/'storages/session_projcache/sessions').glob('*.json'):
        try:
            if path.stem in archived:continue
            record=json.loads(path.read_text(encoding='utf-8'))['record'];found=record['rows'];identity=record['identity']
            def val(name):return (found.get(name) or {}).get('val')
            if (val('sessionListMetadata') or {}).get('blank'):continue
            values={'subagentCatalog':val('subagentCatalog'),'turnOutline':(val('turnOutline') or {}).get('turns',[])}
            for c in subagent_catalog(values):parents.setdefault(c['childId'],path.stem)
            subagent=bool((val('subagent') or {}).get('identity'))
            if not subagent and not val('title'):continue
            rows.append({'id':path.stem,'cwd':str(identity.get('cwd') or ''),'updated':int(path.stat().st_mtime*1000),'running':False,
                         'status':'unknown','title':str(val('title') or ''),'values':values,'parent':'','subagent':subagent})
        except (OSError,ValueError,KeyError,TypeError,AttributeError):continue
    for row in rows:
        if row['subagent']:row['parent']=parents.get(row['id'],'')
    return organize(rows,workspace_members(),parent_links(),pinned)
