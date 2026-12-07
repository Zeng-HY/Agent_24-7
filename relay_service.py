"""0.27 loopback cloud service behind trusted Caddy. No access/body logging."""
import argparse
import asyncio
import ipaddress
import json
import logging
import os
from pathlib import Path
import re
from urllib.parse import urlsplit, parse_qsl, urlencode
from aiohttp import web, ClientSession, ClientTimeout, ClientError

from relay_accounts import TTL, LoginError, digest
from relay_identity import Identity, Limited, BindingError
from relay_mail import Mailer
from relay_push import Push, from_env as push_sender
from relay_transport import TunnelHub, MAX_BODY, REQUEST_HEADERS, RESPONSE_HEADERS
from relay_pages import scoped_page, device_error_page
from relay_voice import RelayVoice

COOKIE='__Host-ar_account'
SITES=('cn','global')  # 中国大陆 and 海外, the two sites of the shared contract; --site picks one
HERE=Path(__file__).resolve().parent


def read_build():
    try:
        return json.loads((HERE / 'build-info.json').read_text(encoding='utf8'))
    except FileNotFoundError:
        return None


def association(path):
    package = 'com.pocketagentdesk.teleply'
    if path.endswith('/apple-app-site-association'):
        team = os.getenv('AR_APPLE_TEAM_ID', '')
        if re.fullmatch('[A-Z0-9]{10}', team):
            return {'webcredentials': {'apps': [team + '.' + package]}}
    else:
        prints = [s.strip().upper() for s in os.getenv('AR_ANDROID_SHA256', '').split(',') if s.strip()]
        if prints and all(re.fullmatch('(?:[A-F0-9]{2}:){31}[A-F0-9]{2}', s) for s in prints):
            return [{'relation': ['delegate_permission/common.handle_all_urls',
                                  'delegate_permission/common.get_login_creds'],
                     'target': {'namespace': 'android_app', 'package_name': package,
                                'sha256_cert_fingerprints': prints}}]
    raise web.HTTPNotFound()


# The ICP filing number belongs to the mainland site: relay_account.html marks it, and the global site leaves it out.
CN_ONLY=re.compile(rb'<!--cn-only-->(.*?)<!--/cn-only-->',re.S)


def site_page(body, site):
    """The page as this site serves it: what sits between <!--cn-only--> and <!--/cn-only--> shows on cn only."""
    return CN_ONLY.sub(lambda match: match[1] if site=='cn' else b'',body)


def bearer(request):
    value=request.headers.get('Authorization','')
    return value[7:] if value.startswith('Bearer ') else ''


from relay_targets import clean_target  # noqa: E402  (also imported from here by older code)


REASONS={400:'请求无效',401:'请先登录',403:'没有权限',404:'找不到',405:'请求无效',413:'请求过大',421:'请求无效',429:'太频繁了，稍后再试',502:'电脑连接中断，请重试',503:'暂时不可用'}

def https_origin(origin):
    p=urlsplit(origin)
    if p.scheme!='https' or not p.netloc or p.path or p.username or p.query or p.fragment:
        raise ValueError('HTTPS origin required')
    return p.netloc


class Service:
    def __init__(self, origin, store, mailer=None, trusted_proxy=False, sender=None, aliases=(), legacy_origin=None, site='cn'):
        if site not in SITES: raise ValueError('site must be cn or global')
        self.origin,self.authority=origin,https_origin(origin)
        # cn (中国大陆) or global (海外): /account/config says which, and mail and the account page follow it
        self.site=site
        # The other addresses it answers on (the IP while phones and computers move to the domain): each request is
        # held to the one it came in on, and email links use the main one.
        self.aliases={https_origin(alias):alias for alias in aliases}
        # Old FRP computers accept only the address they were enrolled with (relay_device.py enroll --origin).
        self.legacy_origin=legacy_origin
        if legacy_origin:https_origin(legacy_origin)
        self.build = read_build()
        logging.info('Relay build: %s', self.build or 'local')
        self.store=store
        self.voice=RelayVoice(store)
        self.mailer=mailer or Mailer(origin,site)
        self.hub=TunnelHub(store)
        # 遥应's own notifications (relay_push.py): off until the server has an APNs key (configure-push.py)
        self.push=Push(store,self.hub,sender if sender is not None else push_sender())
        self.trusted_proxy=trusted_proxy
        self.kdf=asyncio.Semaphore(2);self.kdf_ip={}  # source address -> [lock, requests holding or awaiting it]
        self.legacy_counts={}
        self.availability_tasks={};self.availability_cache={};self.probe_slots=asyncio.Semaphore(4)
        self.app=web.Application(client_max_size=MAX_BODY,middlewares=[self.guard])
        self.app.router.add_get('/tunnel/connect',self.hub.control)
        self.app.router.add_get('/tunnel/stream/{stream:[0-9a-f]{32}}',self.hub.stream)
        self.app.router.add_route('*','/{tail:.*}',self.route)
        self.app.on_startup.append(self.push.start)
        self.app.on_shutdown.append(self.stopping)
        self.app.on_cleanup.append(self.close)

    async def stopping(self,app):
        # The listening socket is shut by now, so nobody gets in until this process is gone. Cut the computers' links
        # at once: their requests then end within a second. Left open, aiohttp waited shutdown_timeout on them twice
        # over (11-17: with the default 60 s a restart sat about 90 s, until systemd killed it).
        self.hub.stopping()
        await asyncio.gather(*(self.hub.disconnect(ident,'中转在关闭') for ident in list(self.hub.connections)))

    async def close(self,app):
        self.hub.stopping()
        await self.push.stop()
        for task in self.availability_tasks.values():task.cancel()
        await asyncio.gather(*self.availability_tasks.values(),return_exceptions=True)
        for ident in list(self.hub.connections): await self.hub.disconnect(ident,'中转在关闭')

    def here(self, request):
        """The address this request came in on, when it is one of ours: Host is that address's, exactly once."""
        hosts=request.headers.getall('Host',[])
        if len(hosts)!=1:return None
        return self.origin if hosts[0]==self.authority else self.aliases.get(hosts[0])

    def legacy_address(self):
        origin=self.legacy_origin or self.origin
        return origin,urlsplit(origin).netloc

    async def connectable(self, row, fresh=False):
        connection=self.hub.connections.get(row['id'])
        if connection and not connection.socket.closed:return True
        port,secret=row['port'],row['gateway_secret']
        if not isinstance(port,int) or not 0<port<65536 or not secret:return False
        key=(row['id'],port,digest(secret));now=asyncio.get_running_loop().time()
        cached=self.availability_cache.get(key)
        if not fresh and cached and now-cached[0]<2:return cached[1]
        origin,authority=self.legacy_address()
        async def probe():
            try:
                async with self.probe_slots,ClientSession(timeout=ClientTimeout(total=1.5)) as client:
                    async with client.get('http://127.0.0.1:'+str(port)+'/api/status',allow_redirects=False,
                            headers={'Host':authority,'Origin':origin,'Authorization':'Bearer '+secret}) as response:
                        if response.status!=200:return False
                        data=await response.content.read(16385)
                        return len(data)<=16384 and json.loads(data).get('ok') is True
            except (ClientError,TimeoutError,ValueError,TypeError,AttributeError):return False
        task=self.availability_tasks.get(key)
        if task is None:
            task=asyncio.create_task(probe());self.availability_tasks[key]=task
        try:
            result=await asyncio.shield(task);self.availability_cache[key]=(asyncio.get_running_loop().time(),result)
            return result
        finally:
            if task.done() and self.availability_tasks.get(key) is task:self.availability_tasks.pop(key,None)
            if len(self.availability_cache)>256:
                self.availability_cache={k:v for k,v in self.availability_cache.items() if now-v[0]<2}

    def device_error(self, request, status):
        document=request.headers.get('Sec-Fetch-Mode')=='navigate' or 'text/html' in request.headers.get('Accept','')
        if request.method=='GET' and document and request.path.startswith('/d/'):
            version=json.loads((HERE/'windows-version.json').read_text())['version'].encode('ascii')
            return web.Response(body=device_error_page(status).replace(b'__TELEPLY_VERSION__',version),status=status,content_type='text/html',headers={
                'Cache-Control':'no-store','Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff',
                'Content-Security-Policy':"default-src 'self'; script-src 'self'; style-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'"})
        return None

    @web.middleware
    async def guard(self, request, handler):
        try:
            here=self.here(request)
            if here is None: raise web.HTTPMisdirectedRequest()
            request['origin']=here
            origin=request.headers.get('Origin')
            if origin is not None and origin!=here: raise web.HTTPForbidden()
            if request.headers.get('Sec-Fetch-Site')=='cross-site': raise web.HTTPForbidden()
            if request.method=='POST' and origin!=here and request.path!='/voice/usage': raise web.HTTPForbidden()
            if request.method not in ('GET','HEAD','POST'): raise web.HTTPMethodNotAllowed(request.method,['GET','HEAD','POST'])
            if request.method!='POST' and (request.content_length or request.headers.get('Transfer-Encoding')):raise web.HTTPBadRequest()
            if request.content_length is not None and request.content_length>MAX_BODY: raise web.HTTPRequestEntityTooLarge(max_size=MAX_BODY,actual_size=request.content_length)
            response=await handler(request)
            if not response.prepared:
                token = request.cookies.get(COOKIE)
                if (token and 200 <= response.status < 300 and COOKIE not in response.cookies and
                        request.path not in ('/account/logout', '/account/password', '/account/delete', '/account/reset') and
                        self.store.renew_session(token)):
                    response.set_cookie(COOKIE, token, path='/', secure=True, httponly=True,
                                        samesite='Strict', max_age=TTL)
                    response.headers['Cache-Control'] = 'no-store'
                response.headers.setdefault('Cache-Control','no-store')
                response.headers.setdefault('Referrer-Policy','no-referrer')
                response.headers.setdefault('X-Content-Type-Options','nosniff')
            return response
        except (BindingError, LoginError) as exc:  # the code goes to the client: binding failures, and bad_login
            return web.json_response({'error':str(exc),'code':exc.code},status=400,headers={'Cache-Control':'no-store'})
        except Limited as exc:
            return web.json_response({'error':str(exc),'code':'rate_limited','retry_after':exc.seconds},status=429,headers={'Retry-After':str(exc.seconds),'Cache-Control':'no-store'})
        except ValueError as exc:
            return web.json_response({'error':str(exc)},status=400,headers={'Cache-Control':'no-store'})
        except (ClientError,TimeoutError,ConnectionError):
            recovery=self.device_error(request,502)
            if recovery is not None:return recovery
            return web.json_response({'error':'电脑连接中断，请重试'},status=502,headers={'Cache-Control':'no-store'})
        except web.HTTPException as exc:
            # A document navigation must recover to login, never strand a phone on an API JSON error.
            document = request.headers.get('Sec-Fetch-Mode') == 'navigate' or 'text/html' in request.headers.get('Accept','')
            if exc.status == 401 and request.method == 'GET' and document and request.path.startswith('/d/'):
                return web.HTTPSeeOther(location='/account?choose=1',headers={'Cache-Control':'no-store'})
            if exc.status in (403,404,502,503,504):
                recovery=self.device_error(request,exc.status)
                if recovery is not None:return recovery
            headers={k:v for k,v in exc.headers.items() if k.lower() not in ('content-type','content-length')}
            headers['Cache-Control']='no-store'
            # aiohttp's own text is "503: Service Unavailable"; the page shows this to people
            said=exc.text if exc.text and not exc.text.startswith(f'{exc.status}:') else REASONS.get(exc.status,exc.reason)
            return web.json_response({'error':said},status=exc.status,headers=headers)

        except Exception:
            logging.exception('Unhandled relay request failure')
            return web.json_response({'error':'服务器出错了，请稍后再试'},status=500,headers={'Cache-Control':'no-store'})

    def source(self, request):
        # Only deployment's loopback proxy may supply this header. Never trust XFF.
        peer=request.remote or ''
        if self.trusted_proxy and peer in ('127.0.0.1','::1'):
            value=request.headers.get('X-AR-Client-IP','')
            try: return str(ipaddress.ip_address(value))
            except ValueError: pass
        return peer

    async def costly(self, request, method, *args):
        # A password hash takes a moment and two run at a time; the rest wait their turn, one per address. (Turned
        # away at once, three people signing in together got 429, and two busy addresses kept everyone else out.)
        source=self.source(request)
        entry=self.kdf_ip.setdefault(source,[asyncio.Lock(),0]);entry[1]+=1
        try:
            async with entry[0],self.kdf: return await asyncio.to_thread(method,*args)
        finally:
            entry[1]-=1
            if not entry[1]: self.kdf_ip.pop(source,None)

    async def data(self, request):
        if request.content_length is None or request.content_length>8192: raise ValueError('请求过大或长度缺失')
        try: data=await request.json()
        except (json.JSONDecodeError,UnicodeError): raise ValueError('请求格式错误') from None
        if not isinstance(data,dict) or any(not isinstance(x,str) for x in data.values()): raise ValueError('请求格式错误')
        return data

    async def route(self, request):
        path=request.path
        if path in ('/.well-known/apple-app-site-association', '/.well-known/assetlinks.json'):
            if request.method not in ('GET', 'HEAD'):
                raise web.HTTPMethodNotAllowed(request.method, ['GET','HEAD'])
            return web.json_response(association(path))
        if path=='/push/android' and request.method=='GET':  # an Android phone's own connection (relay_push.py, 1.2)
            return await self.push.android_ws(request)
        token=request.cookies.get(COOKIE,'')
        theme_files = {'theme.js': 'application/javascript', 'theme.css': 'text/css', 'favicon.svg': 'image/svg+xml', 'favicon-dark.svg': 'image/svg+xml', 'favicon.ico': 'image/x-icon', 'icon-maskable-512.png': 'image/png', 'apple-touch-icon.png': 'image/png'}
        if path.startswith('/account/') and path[9:] in theme_files and request.method in ('GET','HEAD'):
            name=path[9:]
            return web.Response(body=(HERE/'static'/name).read_bytes(),content_type=theme_files[name],headers={'Cache-Control':'no-cache'})
        if path in ('/account','/account/ui.css','/account/ui.js') and request.method in ('GET','HEAD'):
            name={'/account':'relay_account.html','/account/ui.css':'relay_account.css','/account/ui.js':'relay_account.js'}[path]
            body=(HERE/name).read_bytes().replace(b'__TELEPLY_VERSION__',json.loads((HERE/'windows-version.json').read_text())['version'].encode('ascii'))
            if name=='relay_account.html':body=site_page(body,self.site)
            response=web.Response(body=body,content_type={'html':'text/html','css':'text/css','js':'application/javascript'}[name.rsplit('.',1)[1]])
            response.headers.update({'Cache-Control':'no-store','Referrer-Policy':'no-referrer',
                'Content-Security-Policy':"default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'"})
            return response
        if path=='/account/config':
            return web.json_response({'build':self.build,'email_enabled':self.mailer.ready,'site':self.site,'version':json.loads((HERE/'windows-version.json').read_text())['version'],**self.voice.config()})
        if path=='/voice/usage' and request.method=='POST':
            return await self.voice.report(request)
        if path=='/account/voice-pass' and request.method=='POST':
            return self.voice.issue(token)
        if path.startswith('/device-auth/'):
            return await self.device_auth(request,token)
        if path.startswith('/account/'):
            return await self.account(request,token)
        if path=='/': raise web.HTTPSeeOther('/account')
        match=re.fullmatch(r'/d/([0-9a-f]{32})(/.*)?',path)
        # Old already-open pages may finish requests using their legacy selector.
        # New /d/ pages never read this cookie and cannot be switched by another tab.
        device=match[1] if match else request.cookies.get('__Host-ar_device','')
        if not re.fullmatch('[0-9a-f]{32}',device):
            if not self.store.valid(token):raise web.HTTPUnauthorized()
            raise web.HTTPNotFound()
        row=self.store.device(token,device)
        if not row:
            if not self.store.valid(token): raise web.HTTPUnauthorized()
            raise web.HTTPNotFound()
        prefix='/d/'+device if match else ''
        if not request.raw_path.startswith(prefix):raise web.HTTPBadRequest()
        suffix=request.raw_path[len(prefix):]
        target=clean_target(suffix if suffix.startswith('/') else '/'+suffix)
        # Local-only account/pair endpoints are not reachable as desktop routes.
        if urlsplit(target).path.startswith(('/account','/relay/','/tunnel/','/device-auth/')): raise web.HTTPNotFound()
        if device in self.hub.connections:
            return await self.hub.proxy(request,token,device,target)
        if row['port'] and row['gateway_secret']:
            return await self.legacy(request,token,row,target)
        raise web.HTTPServiceUnavailable(text='电脑未连接')

    async def account(self, request, token):
        action=request.path.removeprefix('/account/')
        if request.method in ('GET','HEAD') and action=='state':
            if not self.store.valid(token): raise web.HTTPUnauthorized()
            devices=self.store.devices(token)
            for d in devices:
                row=self.store.device(token,d['id'])
                online=d['id'] in self.hub.connections
                d.update(connectable=await self.connectable(row),online=online,legacy=bool(row['port']),transport='wss' if online else 'legacy' if row['port'] else 'offline',url='/d/'+d['id']+'/')
            return web.json_response({'devices':devices,'email':self.store.profile(token),'usage':self.store.usage_for(token),**self.voice.state(self.store.owner(token))})
        if request.method!='POST': raise web.HTTPMethodNotAllowed(request.method,['POST'])
        data=await self.data(request)
        self.store.rate('ip:'+digest(self.source(request)),120,60)
        public={'login','register','resend','forgot','verify','reset'}
        if action not in public and not self.store.valid(token): raise web.HTTPUnauthorized()
        result={'ok':True}
        session=None
        if action=='login':
            session=await self.costly(request,self.store.login,data.get('name',''),data.get('password',''))
        elif action=='logout': self.store.logout(token);session=''
        elif action=='password':
            await self.costly(request,self.store.change_password,token,data.get('old',''),data.get('password',''));session=''
        elif action in ('register','forgot','link-email'):
            if not self.mailer.ready: raise ValueError('邮箱服务暂未启用')
            self.store.rate('mail-ip:'+digest(self.source(request)),10,3600)
            kind={'register':'signup','forgot':'reset','link-email':'link'}[action]
            email=data.get('email','')
            code=await self.costly(request,self.store.email_grant,kind,email,data.get('password',''),token,data.get('old',''))
            if code: await asyncio.to_thread(self.mailer.send,self.store.email(email),kind,code,getattr(code,'pin',''))
            result={'ok':True,'message':'请查收邮件'}
        elif action=='resend':
            if not self.mailer.ready:raise ValueError('邮箱服务暂未启用')
            self.store.rate('mail-ip:'+digest(self.source(request)),10,3600)
            email=self.store.email(data.get('email',''))
            code=self.store.resend_signup(email)
            if code:await asyncio.to_thread(self.mailer.send,email,'signup',code,getattr(code,'pin',''))
            result={'ok':True,'message':'请查收邮件'}
        elif action=='verify':
            if data.get('pin'):session=self.store.start_session(await self.costly(request,self.store.consume_pin,data.get('email',''),'signup',data['pin']))
            else:await self.costly(request,self.store.consume_email,data.get('code',''))
        elif action=='reset':
            if data.get('pin'):session=self.store.start_session(await self.costly(request,self.store.consume_pin,data.get('email',''),'reset',data['pin'],data.get('password','')))
            else:
                await self.costly(request,self.store.reset_compatible,data.get('code',''),data.get('password',''))
                session=''
        elif action=='delete':  # 删除账号, asked for again with the password; nothing of the account is kept
            for ident in await self.costly(request,self.store.delete_account,token,data.get('password','')):
                await self.hub.disconnect(ident,'账号被删除')
            session=''
        elif action=='rename': self.store.rename(token,data.get('id',''),data.get('label',''))
        elif action=='revoke':
            ident=data.get('id','')
            if not self.store.revoke(token,ident): raise web.HTTPNotFound()
            await self.hub.disconnect(ident,'在账号页上被移除')
        elif action=='select':
            ident=data.get('id','')
            row=self.store.device(token,ident)
            if not row: raise web.HTTPNotFound()
            if not await self.connectable(row,fresh=True):
                return web.json_response({'error':'电脑已离线，请等待上线后再连接','code':'device_offline'},status=409,headers={'Cache-Control':'no-store'})
            result['url']='/d/'+ident+'/'
        elif action.startswith('push/'):  # 遥应通知 on this phone (relay_push.py)
            # An Android phone needs no APNs key: its own connection carries its notices (design-2 1.1).
            if action!='push/state' and not self.push.available and not self.push.for_android(action[5:],data):
                return web.json_response({'error':'服务器还没开通遥应通知','code':'push_unavailable'},status=409,headers={'Cache-Control':'no-store'})
            result=await self.push.account(action[5:],token,data)
        else: raise web.HTTPNotFound()
        response=web.json_response(result,headers={'Cache-Control':'no-store'})
        if session is not None:
            response.set_cookie(COOKIE,session,path='/',secure=True,httponly=True,samesite='Strict',max_age=TTL if session else 0)
        return response

    async def device_auth(self, request, token):
        action=request.path.removeprefix('/device-auth/')
        if (action, request.method) in (('onboarding-status', 'GET'), ('test-push', 'POST')):
            info = self.store.channel_owner(bearer(request))
            headers = {'Cache-Control': 'no-store'}
            if not info:
                raise web.HTTPUnauthorized(headers=headers)
            if action == 'onboarding-status':
                with self.store.connect() as db:
                    count = db.execute('SELECT count(*) FROM push_phones WHERE owner=?',
                                       (info['owner'],)).fetchone()[0]
                return web.json_response({'phones': count, 'push_available': bool(self.push.available)}, headers=headers)
            self.store.rate('device-test-push:' + info['id'], 3, 60)
            if not self.push.available:
                return web.json_response({'error': '服务器还没开通遥应通知', 'code': 'push_unavailable'},
                                         status=409, headers=headers)
            result = await self.push.test(info['owner'], '')
            return web.json_response(result, headers=headers)
        if action=='start' and request.method=='POST':
            self.store.rate('auth-start:'+digest(self.source(request)),30,3600)
            self.store.rate('auth-start-global',120,3600)
            data=await self.data(request)
            ident=self.store.start_authorization(bearer(request),data.get('label',''))
            # the page opens on the address this computer uses, where its window lets it go
            return web.json_response({'id':ident,'url':request.get('origin',self.origin)+'/account?authorize='+ident})
        if action=='poll' and request.method=='POST':
            data=await self.data(request)
            row=self.store.authorization(data.get('id',''),bearer(request))
            return web.json_response({'approved':bool(row['approved']),'device':row['device']})
        if not self.store.valid(token): raise web.HTTPUnauthorized()
        if action=='details' and request.method=='GET':
            row=self.store.authorization(request.query.get('id',''))
            return web.json_response({'label':row['label'],'approved':bool(row['approved'])})
        if action=='approve' and request.method=='POST':
            data=await self.data(request)
            ident=self.store.approve(token,data.get('id',''),data.get('existing',''))
            await self.hub.disconnect(ident,'重新绑定')
            return web.json_response({'ok':True,'device':ident})
        raise web.HTTPNotFound()

    async def legacy(self,request,token,row,target):
        if self.hub.active>=64 or self.legacy_counts.get(row['id'],0)>=16:
            raise web.HTTPServiceUnavailable(headers={'Retry-After':'2'})
        self.hub.active+=1
        self.legacy_counts[row['id']]=self.legacy_counts.get(row['id'],0)+1
        request['usage']=[0,0]
        try:return await self.legacy_proxy(request,token,row,target)
        finally:
            self.hub.active-=1
            self.legacy_counts[row['id']]-=1
            self.store.usage(row['id'],*request['usage'],1)

    async def legacy_proxy(self,request,token,row,target):
        # Temporary fallback for existing FRP devices; destination never comes from callers.
        headers={k:request.headers[k] for k in REQUEST_HEADERS if k in request.headers}
        origin,authority=self.legacy_address()
        headers.update({'Host':authority,'Origin':origin,'Authorization':'Bearer '+row['gateway_secret']})
        if request.content_length is not None: headers['Content-Length']=str(request.content_length)
        async def body():
            total=0
            async for chunk in request.content.iter_chunked(65536):
                if not self.store.device(token,row['id']): raise PermissionError()
                total+=len(chunk)
                if total>MAX_BODY: raise ValueError('请求过大')
                request['usage'][0]+=len(chunk)
                yield chunk
        async with ClientSession(timeout=ClientTimeout(total=None,sock_connect=10,sock_read=120),auto_decompress=False) as client:
            async with client.request(request.method,'http://127.0.0.1:'+str(row['port'])+target,
                    headers=headers,data=body() if request.method=='POST' else None,allow_redirects=False) as upstream:
                if not self.store.device(token,row['id']): raise web.HTTPUnauthorized()
                if upstream.status in (502,503,504):
                    recovery=self.device_error(request,upstream.status)
                    if recovery is not None:return recovery
                if request.method=='GET' and urlsplit(target).path in ('/','/input-diagnostics') and 'text/html' in upstream.headers.get('Content-Type',''):
                    page=bytearray()
                    async for chunk in upstream.content.iter_chunked(65536):
                        if not self.store.device(token,row['id']): raise web.HTTPUnauthorized()
                        page.extend(chunk)
                        if len(page)>2*1024*1024: raise ValueError('网页过大')
                    body=scoped_page(bytes(page),row['id'])
                    request['usage'][1]=len(body)
                    return web.Response(body=body,content_type='text/html',headers={'Cache-Control':'no-store','X-Agent-Remote-Transport':'legacy'})
                response=web.StreamResponse(status=upstream.status,headers={k:v for k,v in upstream.headers.items() if k.lower() in RESPONSE_HEADERS})
                response.headers['Cache-Control']='no-store'
                response.headers['X-Agent-Remote-Transport']='legacy'
                await response.prepare(request)
                async for chunk in upstream.content.iter_chunked(65536):
                    if not self.store.device(token,row['id']):
                        if request.transport: request.transport.close()
                        return response
                    await response.write(chunk)
                    request['usage'][1]+=len(chunk)
                await response.write_eof()
                return response


def setup_logging():
    # 0.6.3: the push decisions are INFO lines; without this Python shows warnings only and the relay's own
    # "which way did this event go" lines never reach journalctl (found 10-28).
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(name)s: %(message)s')
    # httpx writes every request at INFO with its whole URL, and an APNs URL ends in the phone's full device token
    # (11-17: one line every ten seconds in journalctl). The relay's own lines name a token by its first 8 characters.
    logging.getLogger('httpx').setLevel(logging.WARNING)


def arguments(argv=None):
    parser=argparse.ArgumentParser()
    parser.add_argument('--state',type=Path,required=True)
    parser.add_argument('--origin',required=True)
    parser.add_argument('--alias-origin',action='append',default=[],help='another address it also answers on')
    parser.add_argument('--legacy-origin',help='the address old FRP computers were enrolled with (default --origin)')
    parser.add_argument('--site',choices=SITES,default='cn',help='which site this relay is: cn (中国大陆, the default) or global (海外)')
    parser.add_argument('--port',type=int,default=18771)
    parser.add_argument('--trusted-proxy',action='store_true')
    return parser.parse_args(argv)


def main():
    args=arguments()
    setup_logging()
    os.umask(0o077)
    store=Identity(args.state,int(os.getenv('AR_ACCOUNT_LIMIT','20')),int(os.getenv('AR_DEVICE_LIMIT','3')))
    service=Service(args.origin,store,trusted_proxy=args.trusted_proxy,aliases=args.alias_origin,legacy_origin=args.legacy_origin,site=args.site)
    # what is still open 5 s into a stop is cut (an old FRP computer's stream, a long upload); see stopping()
    web.run_app(service.app,host='127.0.0.1',port=args.port,access_log=None,print=None,shutdown_timeout=5)


if __name__=='__main__': main()
