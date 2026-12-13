"""User-session UI/controller. Only the bundled local page can request fixed actions."""
import asyncio
import contextlib
import json
import os
from pathlib import Path
import random
import re
import secrets
import socket
import subprocess
import sys
import threading
import time
import webbrowser
from urllib.parse import urlsplit

import relay_desktop as desktop
import relay_updates as updates
from relay_vault import load,save
from app_paths import DATA,ASSETS

DOWNLOAD_URL='https://pocketagentdesk.com/download'
ACTIONS={'toggle-settings','show-status','onboarding','hooks','skip','next','copy-link','test-push','bind','retry','account','open-console','check-update','startup','download','install','cancel-download','back','rebind','quit','site-cn','site-global'}
SITE_ACTIONS={'site-cn':'cn','site-global':'global'}  # the status page's site buttons and the relay account page's two links

HEALTH_INTERVAL=1          # seconds between local-service checks while the relay link is up
HEALTH_FAILURES=3          # consecutive misses before the local service is restarted
RECOVERY_WAIT=5            # first wait before a restart round; doubles up to RECOVERY_WAIT_MAX
RECOVERY_WAIT_MAX=60
LONG_CONNECTION=600        # a round that stayed connected this long resets the wait to RECOVERY_WAIT
REASON_REPORT_INTERVAL=600 # the same backend failure is written again only this often
BACKEND_PROBE_TRIES=3
BACKEND_PROBE_GAP=1


def local_action(uri):
    p=urlsplit(uri)
    if p.scheme=='agentremote-action' and p.netloc in ACTIONS and not p.path and not p.query and not p.fragment:return p.netloc
    return None


class DesktopController:
    def __init__(self,instance,start_hidden=False,rebind=False):
        self.instance=instance;self.hidden=start_hidden;self.stop=threading.Event();self.auth_stop=threading.Event()
        self.agent_stop=threading.Event();self.cancel_download=threading.Event();self.action_lock=threading.Lock()
        self.cfg=desktop.initialize();self.binding=desktop.current_binding(load()) or {'origin':desktop.SITES[desktop.default_site()],'key':secrets.token_urlsafe(32)}
        save(self.binding)
        if rebind:self.binding={'origin':self.binding['origin'],'key':secrets.token_urlsafe(32)};save(self.binding)
        prefs=desktop.preferences()
        self.step = 0 if self.binding.get('device') or prefs.get('onboarding_completed') is True else 1
        if self.binding.get('device') and prefs.get('onboarding_completed') is not True:
            desktop.update_preferences(onboarding_completed=True)
        self.page = 'status' if self.step else 'console'
        self.local_backend = None
        self.local_backend_lock = threading.Lock()
        self.console_loaded_port = None
        self.agents = []
        self.phones = False
        self.feedback = ''
        self.copied_until = 0
        self.polling = False
        self.sending = False
        self.guide_session = 0
        self.next_scan = self.next_poll = 0
        folder=Path(os.environ['APPDATA'])/'Microsoft/Windows/Start Menu/Programs/Startup'
        self.startup=prefs.get('startup',desktop.startup_enabled(folder) if self.binding.get('device') else True)
        self.startup_busy=False
        self.auth_active=False
        self.state='未绑定';self.detail='';self.online=False;self.worker=None;self.icon=None;self.window=None
        from relay_agent import LinkLog
        self.link=LinkLog(desktop.day_log)  # shared by every Agent of this run, so an outage survives a recovery round
        self._backend_reports={}
        self.update=None;self.update_title='';self.update_notes='';self.downloading=False;self.checking=False;self.percent=0;self.installer=None
        self.version=updates.metadata()['version'];self.shell=None;self.settings_open=False;self.nav_history=[]
        self.migration='';self.migration_flash_until=0;self.ui_ready=threading.Event();self.exiting=False
        if (DATA/'migration-result.json').exists():self.migration='配置和附件已迁移；旧目录仍保留。实机验证后再处理旧版。'

    def refresh_guide(self):
        now = time.monotonic()
        if now >= self.next_scan:
            from agents import registry
            import codex_hooks
            rows = []
            for agent in registry.load():
                try:
                    found = agent.detect()
                except Exception:
                    found = False
                trust = codex_hooks.read_trust_status(force=self.step == 3) if found and agent.id == 'codex' else ''
                pending = (trust == 'pending_trust')
                rows.append(dict(id=agent.id, found=found, pending=pending,
                                 ready=bool(found and not pending)))
            self.agents = sorted(rows, key=lambda row: not row['found'])
            self.next_scan = now + (2 if self.step == 3 else 30)
        if self.step == 4 and self.binding.get('device') and not self.polling and now >= self.next_poll:
            self.polling = True
            self.next_poll = now + 3
            binding = self.binding
            session = self.guide_session
            def poll():
                try:
                    result = desktop.api(binding['origin'], '/device-auth/onboarding-status', None, binding['key'])
                    if self.guide_session != session or self.binding is not binding:return
                    self.phones = result.get('phones', 0) > 0
                except desktop.ApiError:
                    pass
                finally:
                    self.polling = False
            threading.Thread(target=poll, daemon=True).start()

    def guide(self, step):
        if self.auth_active and step != 2:
            self.auth_stop.set()
            self.auth_active = False
            self.state = '未绑定'
            self.detail = ''
        self.guide_session += 1
        self.step = step
        self.page = 'status' if step else 'console'
        self.settings_open = False
        self.nav_history.clear()
        if step==4:self.phones=False;self.next_poll=0
        if step == 0 and getattr(self.shell, 'enable_console', False):
            self.ensure_local_backend()
            self.shell.console_view()
        else:
            self.shell.local_view()
        self.next_scan = 0
        if step == 2 and not self.binding.get('device'):
            self.begin_auth()
        if step == 0:
            desktop.update_preferences(onboarding_completed=True)

    def view(self):
        bound=bool(self.binding.get('device'))
        origin=self.binding.get('origin','')
        site=desktop.site_of(origin)
        state={'等待确认':'未绑定','连接失败':'断线重连'}.get(self.state,self.state)
        detail=self.detail if self.state in ('断线重连','连接失败','需要重新绑定','未绑定') or self.step==2 else ''
        if not detail and time.monotonic()<self.migration_flash_until:detail='迁移完成，旧目录已保留。'
        local_page = 'status' if self.page == 'console' else self.page
        return dict(name=self.cfg.get('name') or socket.gethostname(),state=state,detail=detail,online=self.online,
            page=local_page,step=self.step,agents=self.agents,bound=bound,phones=self.phones,feedback=self.feedback,copied=time.monotonic()<self.copied_until,
            version=self.version,startup=self.startup,settingsVisible=self.settings_open,
            bindVisible=(not bound and not self.auth_active) or self.state=='需要重新绑定',rebind=self.state=='需要重新绑定',retryVisible=bound and self.state in ('断线重连','连接失败'),
            accountVisible=True,legacyVisible=not bound and not self.auth_active,updateVisible=bool(self.update_title),
            updateTitle=self.update_title,updateNotes=self.update_notes,
            updateSummary='\n'.join(self.update.get('summary',[])) if self.update and self.update_notes==self.update.get('notes') else self.update_notes,
            updateDetails=self.update_notes if self.update and self.update_notes==self.update.get('notes') else '',
            downloadVisible=bool(self.update) and not self.downloading and not self.installer,
            installVisible=bool(self.installer) and not self.downloading,cancelDownloadVisible=self.downloading,
            downloading=self.downloading,percent=self.percent,site=site,
            site_name=desktop.SITE_NAMES[site] if site else '自定义（'+(urlsplit(origin).netloc or origin)+'）')

    def show(self):
        if not self.window:return
        self.window.show()
        shell=getattr(self,'shell',None)
        if shell is not None:
            try:shell.restore_if_minimized()
            except Exception:pass

    def console_url(self):
        port = self.cfg.get('port', 8765)
        tok = desktop.quote(str(self.cfg.get('token') or ''))
        return f'http://127.0.0.1:{port}/?t={tok}&console=1&embedded=1'

    def _backend_lock(self):
        lock = getattr(self, 'local_backend_lock', None)
        if lock is None:
            lock = threading.Lock()
            self.local_backend_lock = lock
        return lock

    def _stop_local_backend(self):
        with self._backend_lock():
            proc = getattr(self, 'local_backend', None)
            self.local_backend = None
            if proc is not None and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3)

    def _acquire_local_backend(self, cancel=None):
        with self._backend_lock():
            if self.stop.is_set() or (cancel is not None and cancel.is_set()):
                return None
            self.cfg.setdefault('port', 8765)
            self.cfg['bind'] = '127.0.0.1'
            existing = getattr(self, 'local_backend', None)
            if existing is not None and existing.poll() is not None:
                self.local_backend = None
                existing = None
            if existing is not None:
                waiter = cancel if cancel is not None else self.stop
                for attempt in range(BACKEND_PROBE_TRIES):
                    if desktop.healthy(self.cfg):
                        return existing
                    if attempt + 1 < BACKEND_PROBE_TRIES and (waiter.wait(BACKEND_PROBE_GAP) or self.stop.is_set()):
                        return None
                self._log('本机服务：进程还在但连探 3 次都没回应，先结束再重新启动')
                existing.terminate()
                try:
                    existing.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    existing.kill()
                    existing.wait(timeout=3)
                self.local_backend = None
            proc = desktop.backend(self.cfg, cancel if cancel is not None else self.stop)
            self.local_backend = proc
            return proc

    def ensure_local_backend(self):
        def start():
            try:
                self._acquire_local_backend(self.stop)
                if not self.stop.is_set() and desktop.healthy(self.cfg) and self.shell and getattr(self.shell, 'enable_console', False):
                    self.console_loaded_port = self.cfg['port']
                    self.shell.ensure_console_loaded(self.console_url())
            except Exception:
                pass
        threading.Thread(target=start, daemon=True).start()

    def open_console(self):
        if self.shell and getattr(self.shell, 'enable_console', False):
            if getattr(self, 'step', 0):
                self.guide(0)
            else:
                self.settings_open = False
                self.page = 'console'
                self.nav_history.clear()
                self.ensure_local_backend()
                self.shell.console_view()
            self.show()
            return
        self.show()

    def close_window(self):
        if self.exiting:return True
        self.window.hide()
        prefs=desktop.preferences()
        if not prefs.get('close_hint'):
            if self.icon:self.icon.notify('程序仍在后台运行。右键托盘图标可打开窗口或退出。','遥应')
            desktop.update_preferences(close_hint=True)
        return False

    def dispatch(self,action):
        if self.stop.is_set():return
        if action=='cancel-download':self.cancel_download.set();return
        if not self.action_lock.acquire(blocking=False):return
        import pythoncom
        pythoncom.CoInitialize()
        try:
            if action in ('onboarding','hooks'):
                self.feedback=''
                self.guide(1 if action=='onboarding' else 3)
                return
            if action in ('next','skip','back') and getattr(self,'step',0):
                if action=='next' and self.step==2 and not self.binding.get('device'):return
                if action=='skip':
                    target=0
                elif action=='back':
                    target=self.step-1 if self.step>1 else 0
                else:
                    target=0 if self.step==5 else self.step+1
                self.guide(target)
                return
            if action=='copy-link' and self.step==4:
                from System.Windows.Forms import Clipboard
                self.shell.invoke(lambda: Clipboard.SetText(DOWNLOAD_URL))
                self.copied_until=time.monotonic()+2
                return
            if action=='test-push' and self.step==5:
                if self.sending:return
                self.sending=True
                session=self.guide_session
                binding=self.binding
                def send():
                    try:
                        desktop.api(binding['origin'],'/device-auth/test-push',{},binding['key'])
                        message='已发送，看看手机收到了吗？'
                    except desktop.ApiError:
                        message='在手机「我的电脑」里打开这台电脑试试'
                    finally:
                        self.sending=False
                    if self.guide_session==session:self.feedback=message
                threading.Thread(target=send,daemon=True).start()
                return
            if action=='show-status':
                if getattr(self,'step',0):self.guide(0)
                self.settings_open=False
                self.page='status'
                self.nav_history.clear()
                if self.auth_active:
                    self.auth_stop.set();self.auth_active=False;self.state='未绑定';self.detail=''
                self.shell.local_view()
                return
            if action=='toggle-settings' and self.page=='settings':
                action='back'
            if action in ('account','check-update') and self.step:
                self.guide(0)
            if action in ('toggle-settings','account','check-update'):
                self.nav_history.append((self.page,self.shell.remote_showing,self.update_title,self.update_notes))
            if action=='toggle-settings':
                self.page='settings'
                self.settings_open=True
                self.shell.local_view()
                return
            if action=='bind':
                if self.state=='需要重新绑定':self.rebind()
                else:self.begin_auth()
            elif action=='account':
                self.settings_open=False
                self.page='account'
                if not self.binding.get('device'):self.begin_auth()
                else:self.shell.load_account(self.binding['origin']+'/account?choose=1')
            elif action=='startup':
                desired=not self.startup
                self.startup_busy=True
                try:desktop.set_startup(desired);self.startup=desired
                finally:self.startup_busy=False
            elif action=='rebind':self.rebind()
            elif action in SITE_ACTIONS:self.switch_site(SITE_ACTIONS[action])
            elif action=='quit':self.quit()
            elif action=='back':
                if self.nav_history:
                    self.page,remote,self.update_title,self.update_notes=self.nav_history.pop()
                else:
                    self.page,remote=('console' if getattr(self.shell,'enable_console',False) else 'status'),False
                self.settings_open=self.page in ('settings','update')
                if remote:self.shell.show_account()
                else:
                    if self.auth_active:
                        self.auth_stop.set()
                        self.auth_active=False
                        self.state='未绑定'
                        self.detail=''
                    if self.page=='console' and getattr(self.shell,'enable_console',False):
                        self.shell.console_view()
                    else:
                        self.shell.local_view()
            elif action=='retry':self.start_agent()
            elif action=='open-console':self.open_console()
            elif action=='check-update':self.page='update';self.check_update()
            elif action=='download':self.download_update()
            elif action=='install':self.install_update()
        except Exception as exc:
            self.detail=str(exc) if isinstance(exc,ValueError) else '操作未完成，请重试。'
            if self.shell:
                self.page='update';self.settings_open=True;self.update_title='操作未完成';self.update_notes=self.detail;self.shell.local_view()
        finally:
            if self.shell:self.shell.sync()
            pythoncom.CoUninitialize();self.action_lock.release()

    def begin_auth(self):
        if self.auth_active:
            self.shell.show_account();return
        self.auth_active=True
        self.auth_stop=threading.Event();cancel=self.auth_stop
        self.state='等待确认';self.detail='正在申请绑定请求…';self.online=False
        def flow():
            delay=2
            while not self.stop.is_set() and not cancel.is_set():
                try:
                    request=desktop.api(self.binding['origin'],'/device-auth/start',{'label':socket.gethostname()},self.binding['key'])
                    ident=request.get('id','')
                    if not re.fullmatch('[0-9a-f]{32}',ident):raise ValueError('服务器返回的请求无效')
                    if cancel.is_set() or self.stop.is_set():return
                    self.binding['pending']=ident;save(self.binding)
                    url=self.binding['origin']+'/account?authorize='+ident
                    self.shell.load_account(url)
                    self.detail='请在登录窗口确认绑定这台电脑。';delay=2
                    while not cancel.wait(delay) and not self.stop.is_set():
                        try:
                            result=desktop.api(self.binding['origin'],'/device-auth/poll',{'id':ident},self.binding['key'])
                            delay=2
                            if result.get('approved'):
                                device=result.get('device','')
                                if not re.fullmatch('[0-9a-f]{32}',device):raise ValueError('服务器返回的电脑信息无效')
                                if cancel.is_set() or self.stop.is_set():return
                                self.binding['device']=device;save(self.binding)
                                if getattr(self,'step',0)==2:self.step=3;self.next_scan=0
                                self.auth_active=False;self.settings_open=False;self.page='status' if getattr(self,'step',0) else ('console' if getattr(self.shell,'enable_console',False) else 'status');self.detail='';self.shell.clear_account();self.shell.sync();self.start_agent();self.show();return
                        except desktop.ApiError as exc:
                            if exc.code in ('binding_expired','binding_not_found'):
                                self.detail='请求已更新，请在登录窗口重新确认。';break
                            if exc.code in ('invalid_device_credential','binding_unavailable'):raise
                            self.detail=str(exc)
                            delay=exc.retry_after if exc.code=='rate_limited' else min(delay*2,30)+random.random()
                except desktop.ApiError as exc:
                    if cancel.is_set() or self.stop.is_set():return
                    if exc.code in ('invalid_device_credential','binding_unavailable'):
                        self.auth_active=False;self.state='需要重新绑定';self.detail=str(exc);return
                    self.detail=str(exc)
                    if cancel.wait(exc.retry_after if exc.code=='rate_limited' else min(delay,30)):return
                    delay=min(delay*2,30)
                except Exception:
                    if cancel.is_set() or self.stop.is_set():return
                    self.auth_active=False;self.state='未绑定';self.detail='申请绑定未完成，请重新尝试登录。';return
        threading.Thread(target=flow,daemon=True).start()

    def rebind(self):
        self.show()
        if not self.window.create_confirmation_dialog('重新绑定','停止当前电脑连接并重新选择账号？'):return
        self._log('中转：重新绑定，断开连接')
        if self.shell:self.shell.clear_account()
        self.auth_stop.set();self.auth_active=False;self.agent_stop.set()
        if self.worker:self.worker.join(timeout=25)
        if self.worker and self.worker.is_alive():self.detail='正在停止连接，请稍后重试。';return
        self.binding={'origin':self.binding['origin'],'key':secrets.token_urlsafe(32)};save(self.binding)
        self.begin_auth()

    def switch_site(self,site):
        """Move this computer to the other relay site: what 重新绑定 does, on that site's address.
        The status page has already asked where it should; account_site asks for the relay account page's link."""
        origin=desktop.SITES[site]
        if self.binding.get('origin')==origin:return
        self._log(f'站点：换到{desktop.SITE_NAMES[site]}（{origin}）')
        if self.shell:self.shell.clear_account()
        self.auth_stop.set();self.auth_active=False;self.agent_stop.set()
        if self.worker:self.worker.join(timeout=25)
        if self.worker and self.worker.is_alive():self.detail='正在停止连接，请稍后重试。';return
        self.binding={'origin':origin,'key':secrets.token_urlsafe(32)};save(self.binding)
        self.begin_auth()

    def account_site(self,action):
        """The relay account page's 「换到…站登录」 link (shared contract item 7). It would drop a bound computer, so that one asks first."""
        site=SITE_ACTIONS[action]
        if self.binding.get('device') and not self.window.create_confirmation_dialog(
                '换站',f'换站后要在新站重新登录，手机也要登录同一个站。确定换到{desktop.SITE_NAMES[site]}吗？'):return
        self.dispatch(action)

    def choose_legacy(self):
        import webview
        if self.binding.get('device'):raise ValueError('请在绑定前选择旧版文件夹')
        result=self.window.create_file_dialog(webview.FileDialog.FOLDER)
        if result:
            if self.binding.get('device'):raise ValueError('绑定已完成，请勿再次迁移')
            self.auth_stop.set();self.auth_active=False
            desktop.select_legacy(result[0]);self.migration='已选择旧版。绑定后迁移配置和附件，原目录保留。'
            self.begin_auth()

    def start_agent(self):
        if not self.binding.get('device'):return
        if self.worker and self.worker.is_alive():return
        self.agent_stop=threading.Event();cancel=self.agent_stop
        self.state='连接中';self.detail='';self.online=False
        def worker():
            import pythoncom
            pythoncom.CoInitialize()
            try:
                migrating=(DATA/'pending-migration.json').exists()
                self.cfg=desktop.complete_migration(self.cfg)
                if migrating:self.migration_flash_until=time.monotonic()+6
                self.cfg.setdefault('port',8765);self.cfg['bind']='127.0.0.1'
                (DATA/'remote_config.json').write_text(json.dumps(self.cfg,ensure_ascii=False),encoding='utf-8')
                if (DATA/'migration-result.json').exists():self.migration='配置和附件已迁移；旧目录仍保留。实机验证后再处理旧版。'
                desktop.set_startup(self.startup)
                asyncio.run(self.run_agent(cancel))
            except Exception as exc:
                self.online=False;self.state='连接失败';self.detail=str(exc) if isinstance(exc,ValueError) else '本机服务未启动，请重试。'
            finally:pythoncom.CoUninitialize()
        self.worker=threading.Thread(target=worker,daemon=True);self.worker.start()

    def _log(self,text):
        link=getattr(self,'link',None)
        if link:link.write(text)

    def _backend_failed(self,message,wait):
        now=time.monotonic()
        reports=getattr(self,'_backend_reports',None)
        if reports is None:reports=self._backend_reports={}
        next_at=reports.get(message)
        if next_at is None or now>=next_at:
            self._log(f'本机服务：没启动起来（{message}），{wait:g} 秒后再试')
            reports[message]=now+REASON_REPORT_INTERVAL

    def _load_console(self):
        shell=getattr(self,'shell',None)
        if not shell or not getattr(shell,'enable_console',False):return
        try:shell.ensure_console_loaded(self.console_url())
        except Exception as exc:self._console_failed(exc)

    def _console_failed(self,exc):
        now=time.monotonic()
        reports=getattr(self,'_backend_reports',None)
        if reports is None:reports=self._backend_reports={}
        key='console:'+type(exc).__name__
        next_at=reports.get(key)
        if next_at is None or now>=next_at:
            self._log(f'中控台：页面没能载入（{type(exc).__name__}），手机连接照常')
            reports[key]=now+REASON_REPORT_INTERVAL

    async def run_agent(self,cancel):
        wait=RECOVERY_WAIT
        while not self.stop.is_set() and not cancel.is_set():
            self.state='连接中';self.detail='';self.online=False  # 231's state() cannot leave "连接失败" by itself
            try:outcome,next_wait=await self.connect_agent(cancel,wait)
            except asyncio.CancelledError:raise
            except Exception as exc:
                self.online=False;self.state='连接失败'
                self.detail=str(exc) if isinstance(exc,ValueError) else '本机服务未启动，请重试。'
                return
            if outcome in ('stopped','unauthorized','ended'):return
            if cancel.wait(next_wait) or self.stop.is_set():return
            wait=min(next_wait*2,RECOVERY_WAIT_MAX)

    async def connect_agent(self,cancel,wait=None):
        if wait is None:wait=RECOVERY_WAIT
        from relay_agent import Agent
        owned=None;outcome='stopped';next_wait=wait;long_online=False;online_since=None
        try:
            try:
                owned=await asyncio.to_thread(self._acquire_local_backend,cancel)
            except asyncio.CancelledError:raise
            except ValueError as exc:
                if self.stop.is_set() or cancel.is_set():return 'stopped',wait
                self.online=False;self.state='连接失败';self.detail=str(exc)
                self._backend_failed(str(exc),wait)
                return 'backend',wait
            self._load_console()
            def state(value):
                nonlocal online_since
                self.online=value=='online'
                if self.online:
                    if online_since is None:online_since=time.monotonic()
                else:online_since=None
                if self.state!='连接失败':self.state='需要重新绑定' if value=='unauthorized' else '已连接' if self.online else '断线重连'
                if value=='unauthorized':self.detail='设备凭据已失效，请从托盘选择重新绑定。'
            agent=Agent(self.binding['origin'],self.binding['key'],self.cfg['port'],self.cfg['token'],state=state,
                        link=getattr(self,'link',None))
            task=asyncio.create_task(agent.run())
            failures=0
            while not self.stop.is_set() and not cancel.is_set() and not task.done():
                await asyncio.sleep(HEALTH_INTERVAL)
                if not self.online:
                    failures=0;online_since=None
                    continue
                if not await asyncio.to_thread(desktop.healthy,self.cfg):
                    failures+=1
                    if failures>=HEALTH_FAILURES:
                        if self.stop.is_set() or cancel.is_set():break
                        next_wait=RECOVERY_WAIT if long_online else wait
                        self._log(f'本机服务：连续 3 次没回应（每次等 3 秒），先断开中转，{next_wait:g} 秒后重启本机服务再连')
                        self.online=False;self.state='断线重连';self.detail='本机服务没回应，正在重启'
                        outcome='local'
                        break
                else:
                    failures=0
                    if online_since is not None and time.monotonic()-online_since>=LONG_CONNECTION:long_online=True
            if outcome!='local':
                if self.stop.is_set() or cancel.is_set():outcome='stopped'
                elif task.done():outcome='unauthorized' if self.state=='需要重新绑定' else 'ended'
                else:outcome='stopped'
            if not self.stop.is_set() and (outcome=='local' or cancel.is_set()):
                link=getattr(self,'link',None)
                if link:link.stopped()  # reconnecting later must say how long it was gone
            task.cancel();await asyncio.gather(task,return_exceptions=True)
            if not task.cancelled():
                with contextlib.suppress(Exception):task.exception()
            return outcome,next_wait
        finally:
            console_using = bool(self.shell and getattr(self.shell, 'enable_console', False))
            if outcome == 'local' or self.stop.is_set() or not console_using:
                if getattr(self, 'local_backend', None) is not None:
                    self._stop_local_backend()
                elif owned is not None and owned.poll() is None:
                    owned.terminate()
                    try:owned.wait(timeout=5)
                    except subprocess.TimeoutExpired:owned.kill();owned.wait(timeout=3)
            self.online=False

    def check_update(self):
        self.show();self.page='update';self.settings_open=True;self.shell.local_view()
        if self.checking or self.downloading:return
        self.checking=True;self.update_title='正在检查更新…';self.update_notes=''
        def work():
            try:
                self.update=updates.check();self.installer=None
                self.update_title='发现新版本 '+self.update['version'] if self.update else '当前已是最新可用版本'
                self.update_notes=self.update['notes'] if self.update else ''
            except Exception:self.update_title='检查更新失败';self.update_notes='请检查网络，稍后重新检查。'
            finally:self.checking=False
        threading.Thread(target=work,daemon=True).start()

    def download_update(self):
        if not self.update or self.downloading:return
        if not getattr(sys,'frozen',False):raise ValueError('当前为源码运行，请使用安装版进行覆盖更新')
        self.downloading=True;self.cancel_download.clear();self.percent=0;self.update_title='正在下载更新…'
        def work():
            try:
                self.installer=updates.download(self.update,DATA/'updates',self.cancel_download,lambda p:setattr(self,'percent',p))
                self.update_title='更新已下载';self.update_notes='安装将暂时断开连接，保留账号、数据和自启设置。'
            except updates.Cancelled:self.update_title='下载已取消'
            except Exception as exc:self.update_title='下载未完成';self.update_notes=str(exc) if isinstance(exc,ValueError) else '请检查网络后重试。'
            finally:self.downloading=False
        threading.Thread(target=work,daemon=True).start()

    def install_update(self):
        if not self.installer or not self.update:return
        updates.verify_file(self.installer,self.update)
        subprocess.Popen([str(self.installer),'/DIR='+str(Path(sys.executable).parent)],cwd=self.installer.parent)
        self.quit()

    def quit(self):
        if self.exiting:return
        self.exiting=True
        self._log('中转：电脑端退出，断开连接')
        self.stop.set();self.auth_stop.set();self.agent_stop.set();self.cancel_download.set()
        if self.shell:self.shell.clear_account()
        if self.worker:self.worker.join(timeout=25)
        self._stop_local_backend()
        if self.icon:self.icon.stop()
        if self.shell:self.shell.close()
        if self.window:self.window.destroy()

    def render_now(self):
        if not self.shell or not self.shell.local_ready.is_set():return
        self.refresh_guide()
        view=self.view()
        try:
            self.shell.invoke(lambda:self.shell.local.CoreWebView2.ExecuteScriptAsync('window.render('+json.dumps(view)+')'))
        except Exception:pass

    def _initial_window(self):
        if getattr(self,'step',1)!=0:return 440,640,(380,520)
        try:record=desktop.console_window_record(desktop.preferences().get('console_window')) if hasattr(self,'cfg') else None
        except Exception:record=None
        w,h=desktop.console_initial_size(record,*desktop.primary_work_area())
        return w,h,(min(desktop.CONSOLE_MIN_SIZE[0],w),min(desktop.CONSOLE_MIN_SIZE[1],h))

    def run(self):
        import webview,pystray
        system_dark=False
        if os.name=='nt':
            import ctypes,winreg
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID('AgentRemote.Desktop')
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER,r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize') as key:
                    system_dark=winreg.QueryValueEx(key,'AppsUseLightTheme')[0]==0
            except OSError:pass
        dark=desktop.shell_is_dark(desktop.shell_theme_mode(),system_dark)
        init_bg=desktop.SHELL_GRAPHITE if dark else desktop.SHELL_PAPER
        from PIL import Image
        webview.settings['ALLOW_FILE_URLS']=False;webview.settings['OPEN_EXTERNAL_LINKS_IN_BROWSER']=False
        init_w,init_h,init_min=self._initial_window()
        self.window=webview.create_window('遥应',html=f'<html style="background:{init_bg}"></html>',width=init_w,height=init_h,min_size=init_min,hidden=self.hidden,js_api=None,background_color=init_bg)
        def configure():
            from relay_shell import Shell
            lazy_rem=bool(self.binding.get('device') and getattr(self,'step',1)==0)
            self.shell=Shell(self,lazy_remote=lazy_rem,enable_console=True)
            self.ui_ready.set()
        self.window.events.before_show+=configure
        self.window.events.loaded+=lambda:self.ui_ready.set()
        self.window.events.closing+=self.close_window
        def picture(name):
            with Image.open(ASSETS/'static'/name) as image:return image.convert('RGBA')
        # The tray shows the mark; its dot is the connection light, dimmed while this computer is not connected
        lit,dim=picture('tray-online.png'),picture('tray-offline.png')
        def action(name):return lambda icon,item:threading.Thread(target=self.dispatch,args=(name,),daemon=True).start()
        self.icon=pystray.Icon('AgentRemote',dim,'遥应',menu=pystray.Menu(
            pystray.MenuItem('打开主窗口',lambda icon,item:self.show(),default=True),
            pystray.MenuItem('打开电脑中控台',action('open-console')),
            pystray.MenuItem('账号与电脑',action('account')),
            pystray.MenuItem('检查更新',action('check-update')),
            pystray.MenuItem('开机时启动',action('startup'),checked=lambda item:self.startup),
            pystray.MenuItem('重新绑定',lambda icon,item:threading.Thread(target=self.rebind,daemon=True).start()),
            pystray.MenuItem('退出',lambda icon,item:threading.Thread(target=self.quit,daemon=True).start())))
        threading.Thread(target=self.icon.run,daemon=True).start()
        def loop():
            self.ui_ready.wait(20)
            if self.binding.get('device'):self.start_agent()
            if self.shell and getattr(self,'step',1)==0:self.ensure_local_backend()
            threading.Thread(target=self.instance.listen,args=(self.stop,self.show),daemon=True).start()
            previous=None;tray=None
            def tick():
                nonlocal previous,tray
                if self.shell:
                    self.refresh_guide()
                    self.shell.sync()
                view=self.view()
                if view!=previous:
                    try:
                        if self.shell and self.shell.local_ready.is_set():
                            self.shell.invoke(lambda:self.shell.local.CoreWebView2.ExecuteScriptAsync('window.render('+json.dumps(view)+')'))
                            previous=view
                    except Exception:pass
                if (view['online'],view['state'])!=tray:
                    tray=(view['online'],view['state'])
                    try:self.icon.icon=lit if view['online'] else dim;self.icon.title='遥应 · '+view['state']
                    except Exception:pass
            tick()
            while not self.stop.wait(.4):
                tick()
        try:webview.start(loop,gui='edgechromium',private_mode=True,debug=False,icon=str(ASSETS/'static/app.ico'))
        finally:self.stop.set();self.agent_stop.set();self.auth_stop.set();self.cancel_download.set();self.icon.stop()


def smoke():
    """Exercise both isolated controls in one real native window without user state."""
    import webview
    def trace(message):
        path=os.environ.get('AR_SMOKE_LOG')
        if path:
            with open(path,'a',encoding='utf-8') as f:f.write(message+'\n')
    trace('start')
    from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'");self.end_headers()
            self.wfile.write(b'<html><input id="email"><input id="password" type="password"></html>')
        def log_message(self,*args):pass
    server=ThreadingHTTPServer(('127.0.0.1',0),Handler)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    import tempfile
    import relay_shell
    from types import SimpleNamespace
    profile = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
    origin = 'http://127.0.0.1:'+str(server.server_address[1])
    actions = []
    c = SimpleNamespace(binding={'origin':origin}, page='status', step=0, dispatch=actions.append)
    errors = []
    done = threading.Event()
    webview.settings['ALLOW_FILE_URLS'] = False
    webview.settings['OPEN_EXTERNAL_LINKS_IN_BROWSER'] = False
    c.window = webview.create_window('Desktop smoke', html='<html></html>', hidden=True, js_api=None)
    def setup():
        c.shell = relay_shell.Shell(c, profile_dir=Path(profile.name))
    c.window.events.before_show += setup
    def test():
        from System import Func, Object
        try:
            deadline = time.monotonic()+10
            while not hasattr(c,'shell') and time.monotonic()<deadline:
                time.sleep(.04)
            shell = c.shell
            assert all(event.wait(12) for event in (shell.topbar_ready,shell.local_ready,shell.remote_ready))
            def evaluate(control, script):
                task = shell.form.Invoke(Func[Object](lambda: control.CoreWebView2.ExecuteScriptAsync(script)))
                deadline = time.monotonic()+5
                while not task.IsCompleted:
                    if time.monotonic()>deadline: raise TimeoutError(script)
                    time.sleep(.02)
                return json.loads(str(task.Result))
            for page,step,selector in [('settings',0,'#settingsView'), *[('status',n,f'[data-step="{n}"]') for n in range(1,6)], ('update',0,'#updateView')]:
                c.page,c.step=page,step
                shell.sync()
                agents=[dict(id='codex',found=True,pending=True,ready=False)] if step==3 else []
                state=dict(page=page,step=step,name='Fixture',agents=agents,updateTitle='更新',updateSummary='亮点',updateDetails='完整说明')
                evaluate(shell.local,'window.render('+json.dumps(state)+')')
                assert evaluate(shell.local,'!document.querySelector('+json.dumps(selector)+').hidden')
                if step in (1,3):
                    vdead = time.monotonic() + 5
                    while time.monotonic() < vdead:
                        loaded_clip = evaluate(shell.local, f'document.querySelector(\'[data-step="{step}"] video\').dataset.loaded')
                        if loaded_clip == '1':
                            break
                        time.sleep(.05)
                    assert evaluate(shell.local, f'document.querySelector(\'[data-step="{step}"] video\').dataset.loaded') == '1'
                    assert evaluate(shell.local, f'document.querySelector(\'[data-step="{step}"] video\').currentSrc.startsWith("blob:")')
                    assert evaluate(shell.local, f'document.querySelector(\'[data-step="{step}"] video\').error === null')
            assert evaluate(shell.local,"document.getElementById('highlightList').textContent")=='亮点'
            assert evaluate(shell.local,"document.getElementById('updateFullNotes').textContent")=='完整说明'
            assert evaluate(shell.local,"document.getElementById('updateDetails').open") is False
            evaluate(shell.local,"document.getElementById('updateDetails').open=true")
            evaluate(shell.local,'window.render('+json.dumps(state)+')')
            assert evaluate(shell.local,"document.getElementById('updateDetails').open")
            evaluate(shell.topbar,"document.getElementById('backBtn').click()")
            loaded = threading.Event()
            def watch():
                shell.remote.CoreWebView2.NavigationCompleted += lambda sender,args:loaded.set()
            shell.invoke(watch)
            shell.load_account(origin+'/account')
            assert loaded.wait(10) and evaluate(shell.remote,"!!document.querySelector('#email')")
            evaluate(shell.remote,"location.href='agentremote-action://install'")
            evaluate(shell.local,"location.href='agentremote-action://close'")
            time.sleep(.3)
            assert actions==['back'], actions
            for control in (shell.topbar,shell.local,shell.remote):
                def check():
                    settings=control.CoreWebView2.Settings
                    assert not any((settings.IsWebMessageEnabled,settings.AreHostObjectsAllowed,
                                    settings.AreDevToolsEnabled,settings.IsPasswordAutosaveEnabled))
                shell.invoke(check)
            done.set()
        except Exception as exc:
            import traceback
            errors.append(traceback.format_exc())
        finally:
            c.window.destroy()
    timer=threading.Timer(50,c.window.destroy)
    timer.daemon=True
    timer.start()
    try:
        webview.start(test,gui='edgechromium',private_mode=True,debug=False,storage_path=str(Path(profile.name)/'local'))
    finally:
        timer.cancel()
        server.shutdown()
        server.server_close()
        profile.cleanup()
    if errors:print('Native smoke:',errors)
    return 0 if done.is_set() and not errors else 1
