"""Run the real three WebView2 surfaces with a loopback fixture and a temporary profile."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import traceback
from types import SimpleNamespace


def run():
    root = Path(__file__).resolve().parents[1]
    sys.path.insert(0,str(root))
    profile = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
    os.environ["AR_DATA_DIR"] = profile.name
    import webview
    import relay_shell
    import relay_desktop as desktop

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/":
                body = b'<!doctype html><html data-console="1" data-console-design="mono" data-console-skin="glass"><head><script src="/theme.js"></script><link rel="stylesheet" href="/console-mono.css"></head><body>Preview</body></html>'
                mime = 'text/html'
            elif path in ('/theme.js','/console-mono.css','/favicon.svg','/favicon-dark.svg'):
                body = (root/'static'/path[1:]).read_bytes()
                mime = {'js':'application/javascript','css':'text/css','svg':'image/svg+xml'}[path.split('.')[-1]]
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type",mime+";charset=utf-8")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self,*args):
            pass

    server=ThreadingHTTPServer(("127.0.0.1",0),Handler)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    port=server.server_port
    desktop.update_preferences(console_theme_mode="dark")
    c=SimpleNamespace(page="status",step=0,cfg=dict(port=port),online=False,state="连接中",dispatch=lambda _:None)
    c.window=webview.create_window("Teleply theme smoke", html="<html></html>",hidden=True,js_api=None)
    errors=[]
    done=threading.Event()

    def setup():
        c.shell=relay_shell.Shell(c, profile_dir=Path(profile.name), lazy_remote=True, enable_console=True)
    c.window.events.before_show+=setup

    def test():
        from System import Func,Object
        def wait(check, message):
            limit=time.monotonic()+10
            while not check():
                if time.monotonic()>limit:
                    raise AssertionError(message)
                time.sleep(.04)
        try:
            wait(lambda:hasattr(c,'shell'),'shell startup')
            s=c.shell
            for event in (s.local_ready,s.topbar_ready,s.console_ready):
                assert event.wait(12)
            def evaluate(view,js):
                task=s.form.Invoke(Func[Object](lambda:view.CoreWebView2.ExecuteScriptAsync(js)))
                wait(lambda:task.IsCompleted,js)
                return json.loads(str(task.Result))
            def backgrounds():
                return [evaluate(view,"getComputedStyle(document.body).backgroundColor") for view in (s.topbar,s.local,s.console)]
            assert s.dark
            s.ensure_console_loaded(f'http://127.0.0.1:{port}/?console=1&embedded=1')
            wait(lambda:evaluate(s.console,'!!window.__tpThemeSync'),'no theme listener')
            for mode in ['light','dark','system']:
                evaluate(s.console,'TeleplyTheme.set('+json.dumps(mode)+')')
                wait(lambda:s.theme_mode==mode,'native preference did not change: '+mode)
                assert desktop.shell_theme_mode()==mode
                for page,online in [('console',True), ('status',False), ('status',True), ('settings',True)]:
                    c.page,c.online=page,online
                    c.state='已连接' if online else '连接失败'
                    s.sync()
                    data=dict(step=0,page=page,name='Fixture',agents=[],online=online,state=c.state)
                    evaluate(s.local,'render('+json.dumps(data)+')')
                    expected='rgb(31, 31, 30)' if s.dark else 'rgb(255, 255, 255)'
                    colors=backgrounds()
                    assert colors==[expected]*3,(page,mode,colors)
                    assert evaluate(s.topbar,"getComputedStyle(document.getElementById('bar')).backgroundColor")==expected
                print(mode, colors,flush=True)
                if mode!='system':
                    s.invoke(lambda:s._on_theme_changed(mode=='light'))
                    assert s.dark==(mode=='dark')
            def check():
                for view in (s.topbar,s.local,s.console):
                    settings=view.CoreWebView2.Settings
                    # Only the console receives attachment path messages (Shell._init_console).
                    assert bool(settings.IsWebMessageEnabled) == (view is s.console)
                    assert not settings.AreHostObjectsAllowed
                    assert view.DefaultBackgroundColor==s.form.BackColor
            s.invoke(check)
            done.set()
        except Exception:
            errors.append(traceback.format_exc())
        finally:
            c.window.destroy()

    timer=threading.Timer(50,c.window.destroy)
    timer.daemon=True
    timer.start()
    try:
        webview.start(test,gui='edgechromium',private_mode=True,debug=False,storage_path=str(Path(profile.name)/'web'))
    finally:
        timer.cancel()
        server.shutdown()
        server.server_close()
        profile.cleanup()
    for err in errors: print(err)
    return 0 if done.is_set() and not errors else 1

if __name__=="__main__":
    sys.exit(run())
