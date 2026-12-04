"""Frozen Windows entry: user-session backend, outbound agent, WebView2 and tray."""
import argparse
from contextlib import closing
import asyncio
import ctypes
from datetime import datetime
import json
import os
import re
from pathlib import Path
import secrets
import shutil
import sqlite3
import socket
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit, quote
from urllib.request import Request,build_opener,ProxyHandler,HTTPRedirectHandler
from urllib.error import HTTPError
if __name__=='__main__' and sys.platform=='win32' and 'AR_DATA_DIR' not in os.environ:
    os.environ['AR_DATA_DIR']=str(Path(os.environ['LOCALAPPDATA'])/'AgentRemote'/'Data')
from app_paths import ASSETS, DATA, command

ORIGIN='https://app.pocketagentdesk.com'
# Where computers were bound before the domain. The relay still answers there, and the device key works on both.
OLD_ORIGIN='https://8.166.15.235'
stop=threading.Event()
connection_state='offline'
rebind_requested=False


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs): return None


class ApiError(ValueError):
    def __init__(self, message, code='network_error', retry_after=2):
        super().__init__(message);self.code=code;self.retry_after=retry_after


def current_binding(binding):
    """A binding saved on the old IP moves to ORIGIN; anything else (a test relay, a hand-set address) stays."""
    if binding and binding.get('origin')==OLD_ORIGIN:return {**binding,'origin':ORIGIN}
    return binding


def api(origin,path,data,key):
    request=Request(origin+path,data=None if data is None else json.dumps(data).encode(),headers={
        'Content-Type':'application/json','Origin':origin,'Authorization':'Bearer '+key})
    try:
        with build_opener(ProxyHandler({}),NoRedirect()).open(request,timeout=20) as response:
            return json.load(response)
    except HTTPError as exc:
        status=exc.code
        try:result=json.loads(exc.read(8192))
        except (ValueError,OSError):result={}
        finally:exc.close()
        if not isinstance(result,dict):result={}
        retry=result.get('retry_after',30)
        retry=retry if isinstance(retry,int) and 1<=retry<=86400 else 30
        code=result.get('code')
        if status==429:raise ApiError(f'请求较多，请在 {retry} 秒后重试','rate_limited',retry) from None
        if status in (401,403):raise ApiError('设备授权已失效，请重新绑定','invalid_device_credential') from None
        if status==400 and code is None and '绑定请求' in result.get('error',''):code='binding_expired'
        raise ApiError(result.get('error','服务器暂时无法连接'),code or 'server_error') from None
    except (OSError,ValueError) as exc:
        if isinstance(exc,ApiError):raise
        raise ApiError('连不上服务器，正在重试','network_error') from None


STARTUP_LINK='遥应.lnk'
PREVIOUS_STARTUP_LINK='Agent Remote 027.lnk'
SCRIPT_LINKS=('Teleply.lnk','Teleply Relay.lnk','Agent Remote.lnk','Agent Remote Relay.lnk')


def startup_enabled(folder):
    if sys.platform == 'darwin':
        from autostart import launch_agent_enabled
        return launch_agent_enabled()
    return any((folder/name).is_file() for name in (STARTUP_LINK,PREVIOUS_STARTUP_LINK))


def startup(enabled, *, shell=None):
    if sys.platform == 'darwin':
        from autostart import set_launch_agent
        return set_launch_agent(enabled)
    import win32com.client
    shell=shell or win32com.client.Dispatch('WScript.Shell')
    folder=Path(shell.SpecialFolders('Startup'))
    target=folder/STARTUP_LINK
    if enabled:
        shortcut=shell.CreateShortcut(str(target))
        args=command('--tray')
        shortcut.TargetPath=args[0]
        shortcut.Arguments=subprocess.list2cmdline(args[1:])
        shortcut.WorkingDirectory=str(DATA)
        shortcut.WindowStyle=7
        shortcut.Save()
        # Only retire our known, same-user legacy launchers, never arbitrary links.
        for name in SCRIPT_LINKS:
            old=folder/name
            if old.exists():
                prior=shell.CreateShortcut(str(old))
                if any(x in prior.Arguments for x in ('autostart.py','relay_supervisor.py')):
                    backup=DATA/'migration-backup'/name;backup.parent.mkdir(parents=True,exist_ok=True)
                    if not backup.exists():shutil.copy2(old,backup)
                    old.unlink()
    else:
        target.unlink(missing_ok=True)
    (folder/PREVIOUS_STARTUP_LINK).unlink(missing_ok=True)


def preferences():
    try:return json.loads((DATA/'desktop-preferences.json').read_text(encoding='utf-8'))
    except (OSError,ValueError):return {}


def save_preferences(value):
    DATA.mkdir(parents=True,exist_ok=True)
    temp=DATA/'desktop-preferences.json.tmp';temp.write_text(json.dumps(value),encoding='utf-8');temp.replace(DATA/'desktop-preferences.json')


_preferences_lock = threading.Lock()

def update_preferences(**changes):
    with _preferences_lock:
        value = preferences()
        value.update(changes)
        save_preferences(value)

def set_startup(enabled):
    startup(enabled)
    update_preferences(startup=enabled)


def select_legacy(path):
    source=Path(path).resolve()
    if source==DATA.resolve() or source.is_relative_to(DATA.resolve()) or DATA.resolve().is_relative_to(source) or not (source/'remote.py').is_file():raise ValueError('请选择旧版 agent_remote 文件夹')
    cfg=json.loads((source/'remote_config.json').read_text(encoding='utf-8-sig'))
    if not isinstance(cfg,dict) or not isinstance(cfg.get('token'),str) or not cfg['token']:raise ValueError('旧配置无效')
    port=cfg.get('port',8765)
    if type(port) is not int or not 1<=port<=65535:raise ValueError('旧配置端口无效')
    backup=DATA/'migration-backup';backup.mkdir(parents=True,exist_ok=True)
    for name in ('remote_config.json','voice_terms.txt'):
        if (DATA/name).is_file():shutil.copy2(DATA/name,backup/('before-manual-'+name))
    (DATA/'pending-migration.json').write_text(json.dumps({'source':str(source)}),encoding='utf-8')
    return cfg


def detect_legacy():
    if sys.platform == 'darwin':
        return None
    import win32com.client
    shell=win32com.client.Dispatch('WScript.Shell')
    folder=Path(shell.SpecialFolders('Startup'))
    for name in SCRIPT_LINKS:
        link=folder/name
        if link.exists():
            shortcut=shell.CreateShortcut(str(link))
            value=shortcut.Arguments.strip().strip('"')
            candidate=Path(value).parent
            if (candidate/'remote_config.json').is_file():return candidate
    return None


def initialize(*, migrate=True):
    from relay_device import private_directory
    private_directory(DATA)
    config=DATA/'remote_config.json'
    if not config.exists():
        legacy=detect_legacy() if migrate else None
        if legacy and legacy.resolve()!=DATA.resolve():
            staged_config=DATA/'remote_config.migrating'
            shutil.copy2(legacy/'remote_config.json',staged_config)
            json.loads(staged_config.read_text(encoding='utf-8-sig'))
            (DATA/'pending-migration.json').write_text(json.dumps({'source':str(legacy.resolve())}),encoding='utf-8')
            (DATA/'migration-backup').mkdir(exist_ok=True)
            shutil.copy2(staged_config,DATA/'migration-backup'/'remote_config.json')
            staged_config.replace(config)
        else:
            cfg={'bind':'127.0.0.1','port':8765,'token':secrets.token_urlsafe(32),
                 'name':socket.gethostname(),'voice':False,'roots':[str(Path.home()/'Downloads')]}
            config.write_text(json.dumps(cfg),encoding='utf-8')
    return json.loads(config.read_text(encoding='utf-8-sig'))


def copy_user_file(source,destination):
    staged=destination.with_name(destination.name+'.migrating')
    with source.open('rb') as input_file:sqlite_header=input_file.read(16)==b'SQLite format 3\x00'
    if sqlite_header:
        uri='file:'+quote(source.resolve().as_posix(),safe='/:')+'?mode=ro'
        with closing(sqlite3.connect(uri,uri=True)) as original,closing(sqlite3.connect(staged)) as copy:
            original.backup(copy)
    else:shutil.copy2(source,staged)
    staged.replace(destination)


def stop_legacy_backend(legacy,cfg):
    import autostart
    import setup_machine
    import win32com.client
    port=int(cfg.get('port',8765))
    if not autostart.occupied(port):return False
    if not healthy(cfg):raise ValueError('旧服务身份未确认，未停止或覆盖现有安装')
    pid=setup_machine.listener(port)
    records=list(win32com.client.GetObject('winmgmts:').ExecQuery(f'SELECT CommandLine FROM Win32_Process WHERE ProcessId={pid}'))
    expected=str((legacy/'remote.py').resolve()).replace('/','\\').lower()
    if not records or expected not in str(records[0].CommandLine).replace('/','\\').lower():
        raise ValueError('监听进程不属于选定的旧安装，未停止')
    subprocess.run(['taskkill','/F','/PID',str(pid)],check=True,stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    for _ in range(25):
        if not autostart.occupied(port):return True
        time.sleep(.2)
    raise ValueError('旧服务尚未退出，未开始迁移')


def complete_migration(cfg):
    marker=DATA/'pending-migration.json'
    if not marker.exists():return cfg
    legacy=Path(json.loads(marker.read_text(encoding='utf-8'))['source']).resolve()
    if legacy==DATA.resolve():raise ValueError('迁移路径无效')
    fresh=json.loads((legacy/'remote_config.json').read_text(encoding='utf-8-sig'))
    stopped=stop_legacy_backend(legacy,fresh)
    rollback=DATA/'migration-backup'/('files-'+secrets.token_hex(6))
    touched=[]
    def preserve(dest):
        relative=dest.resolve().relative_to(DATA.resolve())
        backup=rollback/relative
        existed=dest.exists()
        if existed:
            backup.parent.mkdir(parents=True,exist_ok=True)
            copy_user_file(dest,backup)
        touched.append((dest,backup,existed))
    try:
        for name in ('attachments','voice_terms.txt'):
            source=legacy/name
            if source.is_file():
                preserve(DATA/name);copy_user_file(source,DATA/name)
            elif source.is_dir():
                for parent,dirs,files in os.walk(source,followlinks=False):
                    dirs[:]=[d for d in dirs if not (Path(parent)/d).is_symlink() and not (os.stat(Path(parent)/d,follow_symlinks=False).st_file_attributes & 0x400)]
                    for filename in files:
                        item=Path(parent)/filename
                        if item.is_symlink():continue
                        if filename.endswith(('-wal','-shm','-journal')):
                            main=item.with_name(filename.rsplit('-',1)[0])
                            if main.is_file():
                                with main.open('rb') as f:
                                    if f.read(16)==b'SQLite format 3\x00':continue
                        dest=DATA/name/item.relative_to(source)
                        dest.parent.mkdir(parents=True,exist_ok=True)
                        preserve(dest);copy_user_file(item,dest)
        preserve(DATA/'remote_config.json')
        staged=DATA/'remote_config.migrating'
        staged.write_text(json.dumps(fresh,ensure_ascii=False),encoding='utf-8')
        staged.replace(DATA/'remote_config.json')
        (DATA/'migration-result.json').write_text(json.dumps({'source':str(legacy),'completed':True}),encoding='utf-8')
        marker.unlink()
        return fresh
    except BaseException:
        for dest,backup,existed in reversed(touched):
            if existed:shutil.copy2(backup,dest)
            else:dest.unlink(missing_ok=True)
        if stopped:
            subprocess.Popen([str(legacy/'.venv/Scripts/pythonw.exe'),str(legacy/'autostart.py')],cwd=legacy,
                stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        raise


def healthy(cfg):
    try:
        request=Request('http://127.0.0.1:'+str(cfg['port'])+'/api/status',headers={'Cookie':'lbr='+cfg['token']})
        with build_opener(ProxyHandler({})).open(request,timeout=3) as response:
            return json.load(response).get('ok') is True and response.headers.get('Server','').startswith('AgentRemote/')
    except Exception:return False


def day_log(text):
    """Append one line to logs/YYYYMMDD.log, the same file remote.py's service log writes."""
    now=datetime.now()
    try:
        folder=DATA/'logs';folder.mkdir(parents=True,exist_ok=True)
        with (folder/f'{now:%Y%m%d}.log').open('a',encoding='utf-8',newline='\n') as file:
            file.write(f'{now:%H:%M:%S} {text}\n')
    except Exception:pass  # the connection must survive a log folder that cannot be written


def backend(cfg,cancel=None):
    if healthy(cfg):return None
    with socket.socket() as sock:
        if sock.connect_ex(('127.0.0.1',int(cfg['port'])))==0:
            raise ValueError('端口已被其他程序占用，未启动重复服务')
    env=os.environ.copy();env['AR_DATA_DIR']=str(DATA)
    serve_log=DATA/'logs'/'serve.log'
    serve_log.parent.mkdir(parents=True,exist_ok=True)
    log_handle=serve_log.open('a',encoding='utf-8',errors='replace')
    try:
        process=subprocess.Popen(command('--serve'),cwd=DATA,env=env,stdin=subprocess.DEVNULL,
            stdout=log_handle,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    finally:
        log_handle.close()
    for _ in range(150):
        if cancel is not None and cancel.is_set():break
        if healthy(cfg):return process
        if process.poll() is not None:break
        time.sleep(.2)
    rc=process.poll()
    try:tail=serve_log.read_text(encoding='utf-8',errors='replace')[-1500:].strip()
    except OSError:tail=''
    day_log(f'本机服务启动失败（rc={rc}）：{tail}' if tail else f'本机服务启动失败（rc={rc}）')
    if process.poll() is None:
        process.terminate()
        try:process.wait(timeout=5)
        except subprocess.TimeoutExpired:process.kill();process.wait(timeout=3)
    raise ValueError('本机服务启动失败')


def harden_window(window,origin,local_uri=None):
    native=window.native.webview
    def configure(sender=None,args=None):
        if native.CoreWebView2 is not None:
            native.CoreWebView2.Settings.IsWebMessageEnabled=False
            native.CoreWebView2.Settings.AreHostObjectsAllowed=False
            native.CoreWebView2.Settings.AreDevToolsEnabled=False
            native.CoreWebView2.Settings.IsPasswordAutosaveEnabled=False
    native.CoreWebView2InitializationCompleted+=configure
    configure()
    def navigating(sender,args):
        uri=str(args.Uri)
        if uri not in ('about:blank',local_uri) and urlsplit(uri).scheme+'://'+urlsplit(uri).netloc!=origin:
            args.Cancel=True
    native.NavigationStarting+=navigating


async def headless_service(instance=None):
    from relay_agent import Agent, LinkLog
    from relay_vault import load
    import signal
    cfg = initialize(migrate=False)
    stopped = asyncio.Event()
    loop = asyncio.get_running_loop()
    if sys.platform == 'darwin':
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, stopped.set)
    child = backend(cfg)
    agent_task = None
    binding = None
    last_state = 'local'
    show_requested_at = None
    load_failed = False
    def status(state):
        nonlocal last_state
        last_state = state
        path = DATA/'backend-status.json'
        temp = path.with_suffix('.tmp')
        snapshot = dict(state=state, port=cfg['port'], pid=os.getpid())
        if show_requested_at is not None:
            snapshot['show_requested_at'] = show_requested_at
        temp.write_text(json.dumps(snapshot), encoding='utf-8')
        temp.replace(path)
    def wake():
        nonlocal show_requested_at
        show_requested_at = time.time()
        status(last_state)
    listener_stop = threading.Event()
    listener = None
    if instance:
        listener = threading.Thread(target=instance.listen, args=(listener_stop, lambda: loop.call_soon_threadsafe(wake)),
                                    name='teleply-instance', daemon=True)
        listener.start()
    try:
        status('local')
        while not stopped.is_set():
            if child and child.poll() is not None:
                raise RuntimeError('本机服务已退出')
            try:
                loaded = load()
            except Exception as exc:
                if not load_failed:
                    day_log(f'读取设备凭据失败（按未绑定继续）：{type(exc).__name__}')
                    load_failed = True
                loaded = None
            else:
                load_failed = False
            current = current_binding(loaded)
            if current != binding:
                if agent_task:
                    agent_task.cancel()
                    await asyncio.gather(agent_task, return_exceptions=True)
                binding = current
                if binding and binding.get('device'):
                    agent = Agent(binding['origin'], binding['key'], cfg['port'], cfg['token'],
                                  state=status, link=LinkLog(day_log))
                    agent_task = asyncio.create_task(agent.run())
                else:
                    status('local')
            try:
                await asyncio.wait_for(stopped.wait(), 2)
            except asyncio.TimeoutError:
                pass
    finally:
        listener_stop.set()
        if listener:
            listener.join(1)
        if agent_task:
            agent_task.cancel()
            await asyncio.gather(agent_task, return_exceptions=True)
        if child and child.poll() is None:
            child.terminate()
            try: child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        status('stopped')
    return 0


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--serve',action='store_true');parser.add_argument('--tray',action='store_true')
    parser.add_argument('--dismiss-worker',action='store_true');parser.add_argument('--self-test',action='store_true')
    parser.add_argument('--webview-smoke',action='store_true')
    parser.add_argument('--rebind',action='store_true')
    parser.add_argument('--status-smoke',action='store_true')
    parser.add_argument('--remove-agent-hooks',action='store_true')  # the uninstaller: every assistant's own cleanup (agents/*.py)
    parser.add_argument('--remove-claude-hook',action='store_true')  # old installers' uninstall step: same cleanup, per assistant
    parser.add_argument('--remove-codex-hook',action='store_true')   # old installers' uninstall step: same cleanup, per assistant
    parser.add_argument('--backend-only',action='store_true')
    args=parser.parse_args()
    if args.backend_only:
        from relay_instance import Instance
        instance = Instance()
        try:
            return asyncio.run(headless_service(instance)) if instance.primary else 0
        finally:
            instance.close()
    if args.remove_agent_hooks or args.remove_claude_hook or args.remove_codex_hook:
        from agents import registry
        ok=True
        for agent in registry.load():
            try:
                if not agent.uninstall(lambda text:None):ok=False
            except Exception:ok=False
        return 0 if ok else 1
    if args.status_smoke:
        from relay_controller import smoke
        return smoke()
    if args.webview_smoke:
        import webview
        window=webview.create_window('Agent Remote smoke',html='<html><body>test</body></html>',hidden=True,js_api=None)
        result=[]
        def configure():
            harden_window(window,'https://example.test')
            def check(sender,args):
                settings=window.native.webview.CoreWebView2.Settings
                result.append(not settings.IsWebMessageEnabled and not settings.AreHostObjectsAllowed)
                threading.Timer(.5,window.destroy).start()
            window.native.webview.CoreWebView2InitializationCompleted+=check
        window.events.before_show+=configure
        threading.Timer(15,window.destroy).start()
        webview.start(gui='edgechromium',private_mode=True,debug=False)
        return 0 if result==[True] else 1
    if args.self_test:
        try:
            import aiohttp,webview,win32crypt,win32security,comtypes,remote
            assert remote.chats is not None
            from agents import registry as agent_registry
            loaded = agent_registry.load()
            loaded_ids = {agent.id for agent in loaded}
            listed_ids = {name.rsplit('.', 1)[-1] for name in agent_registry.AGENT_MODULES}
            assert len(loaded) == len(agent_registry.AGENT_MODULES)
            assert loaded_ids == listed_ids
            assert {'codex', 'claude', 'deepseek'} <= loaded_ids
            assert 'testing' not in loaded_ids
            assert (ASSETS/'remote.html').is_file()
            from message_files import references
            assert references('[file](<D:/candidate/file (1).md>)')==['D:/candidate/file (1).md']
            for asset in ('markdown-it.min.js','purify.min.js','markdown-ui.js','message-projection.js','scroll-anchor.js'):
                assert (ASSETS/'static'/asset).is_file()
            import relay_controller,relay_updates,relay_instance,relay_shell
            # relay_controller loads the relay link only when it connects; 12-04 that import failed in the frozen
            # app (it pulled in the relay server and its crypto library), so the self-test loads it as well.
            import relay_agent
            assert relay_agent.Agent and relay_agent.LinkLog
            dll=ASSETS/('AgentRemote.Chrome.dll' if getattr(sys,'frozen',False) else 'build/AgentRemote.Chrome.dll')
            import clr
            clr.AddReference(str(dll))
            from AgentRemoteChrome import FramelessHost
            assert FramelessHost and relay_shell.TOPBAR_WIN_ACTIONS.isdisjoint(relay_controller.ACTIONS)
            for asset in ('status.html','tokens.css','topbar.html','qr-download.svg','status.js','clips/approve-demo.webm','clips/codex-hooks.webm'):
                assert (ASSETS/'desktop_ui'/asset).is_file()
            assert relay_updates.metadata()['build']>=1
            return 0
        except Exception:return 1
    if args.serve:
        import remote
        return remote.main([])
    if args.dismiss_worker:
        import codex_question_dismiss
        sys.argv=[sys.argv[0],'--worker']
        codex_question_dismiss.worker()
        return 0
    from relay_instance import Instance
    instance=Instance()
    if not instance.primary:
        if instance.legacy:ctypes.windll.user32.MessageBoxW(None,'旧版遥应还在运行。从托盘退出旧版，再打开新版。','遥应',0x40)
        instance.close();return 0
    try:
        from relay_controller import DesktopController
        DesktopController(instance,start_hidden=args.tray,rebind=args.rebind).run()
    except Exception as exc:
        message=str(exc) if isinstance(exc,ValueError) else '启动未完成，请检查运行环境。'
        ctypes.windll.user32.MessageBoxW(None,message,'遥应',0x10)
        return 1
    finally:instance.close()
    return 0


if __name__=='__main__':raise SystemExit(main())
