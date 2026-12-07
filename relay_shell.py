import json
import threading
from urllib.parse import urlsplit
from app_paths import ASSETS, DATA
from relay_controller import local_action, SITE_ACTIONS
import relay_desktop as desktop

VIRTUAL_HOST = 'desktop.teleply.local'
VIRTUAL_ORIGIN = 'https://' + VIRTUAL_HOST
TOPBAR_URL = VIRTUAL_ORIGIN + '/topbar.html'
CONTENT_URL = VIRTUAL_ORIGIN + '/status.html'

TOPBAR_WIN_ACTIONS = {
    'drag', 'resize-top', 'resize-top-left', 'resize-top-right',
    'minimize', 'toggle-maximize', 'close', 'sysmenu',
}
def parse_action(uri, allowed):
    p = urlsplit(uri)
    if p.scheme == 'agentremote-action' and p.netloc in allowed and not p.path and not p.query and not p.fragment:
        return p.netloc
    return None


class Shell:
    def __init__(self, controller, profile_dir=DATA):
        import clr
        dll = ASSETS / 'AgentRemote.Chrome.dll'
        if not dll.is_file():
            dll = ASSETS / 'build' / 'AgentRemote.Chrome.dll'
        if not dll.is_file():
            raise FileNotFoundError(f'Missing compiled DLL: {dll}')
        clr.AddReference(str(dll))

        from AgentRemoteChrome import FramelessHost
        from System import Action
        from System.Drawing import Color, Icon
        from System.Windows.Forms import TableLayoutPanel, Panel, RowStyle, SizeType, DockStyle, Padding
        from Microsoft.Web.WebView2.Core import CoreWebView2HostResourceAccessKind
        from Microsoft.Web.WebView2.WinForms import WebView2, CoreWebView2CreationProperties

        self.Action = Action
        self.Color = Color
        self.AccessKind = CoreWebView2HostResourceAccessKind
        self.c = controller
        self.window = controller.window
        self.form = self.window.native
        self.local = self.form.webview
        self.ui_dir = ASSETS / 'desktop_ui'
        self.pending_url = None
        self.remote_showing = False
        self.disposed = False

        self.dark = bool(FramelessHost.IsDarkMode())
        self.maximized = False
        self.topbar_ready = threading.Event()
        self.local_ready = threading.Event()
        self.remote_ready = threading.Event()


        self.app_icon = Icon(str(ASSETS / 'static' / 'app.ico'))
        self.form.Icon = self.app_icon
        self.form.ShowIcon = True

        self.host = FramelessHost(
            self.form,
            Action[bool](self._on_theme_changed),
            Action[int](self._on_dpi_changed),
            Action[bool](self._on_maximized_changed),
        )
        dpi = self.host.CurrentDpi()
        self.dpi = dpi

        bg = Color.FromArgb(9, 9, 11) if self.dark else Color.FromArgb(246, 247, 249)
        self.form.BackColor = bg

        root = TableLayoutPanel()
        root.Dock = DockStyle.Fill
        root.BackColor = bg
        root.RowCount = 2
        root.ColumnCount = 1
        root.Margin = Padding(0)
        root.Padding = Padding(0)
        self.top_row = RowStyle(SizeType.Absolute, self._scaled(48, dpi))
        root.RowStyles.Add(self.top_row)
        root.RowStyles.Add(RowStyle(SizeType.Percent, 100))

        # Topbar WebView2 (local trusted, private mode)
        self.topbar = WebView2()
        self.topbar.Dock = DockStyle.Fill
        self.topbar.Margin = Padding(0)
        self.topbar.DefaultBackgroundColor = bg
        top_props = CoreWebView2CreationProperties()
        top_props.UserDataFolder = str(profile_dir / 'topbar-webview')
        top_props.set_IsInPrivateModeEnabled(True)
        self.topbar.CreationProperties = top_props

        # Content container hosting isolated local & remote WebView2 controls
        self.center = Panel()
        self.center.Dock = DockStyle.Fill
        self.center.BackColor = bg
        self.center.Margin = Padding(0)
        self.center.Padding = Padding(0)

        self.local.Parent.Controls.Remove(self.local)
        self.local.Dock = DockStyle.Fill
        self.local.DefaultBackgroundColor = bg
        self.center.Controls.Add(self.local)

        self.remote = WebView2()
        self.remote.Dock = DockStyle.Fill
        self.remote.Visible = False
        self.remote.DefaultBackgroundColor = bg
        remote_props = CoreWebView2CreationProperties()
        remote_props.UserDataFolder = str(profile_dir / 'account-webview')
        remote_props.set_IsInPrivateModeEnabled(False)
        self.remote.CreationProperties = remote_props
        self.center.Controls.Add(self.remote)

        root.Controls.Add(self.topbar, 0, 0)
        root.Controls.Add(self.center, 0, 1)
        self.form.Controls.Add(root)
        root.BringToFront()
        self.root = root

        # Hook up WebView2 initialization
        self.topbar.CoreWebView2InitializationCompleted += self._init_topbar
        self.topbar.EnsureCoreWebView2Async(None)

        self.local.CoreWebView2InitializationCompleted += self._init_local
        if self.local.CoreWebView2 is not None:
            self._configure_local(self.local.CoreWebView2)

        self.remote.CoreWebView2InitializationCompleted += self._init_remote
        self.remote.EnsureCoreWebView2Async(None)

    def _scaled(self, px, dpi=None):
        return max(1, round(px * (dpi or self.dpi) / 96.0))

    def invoke(self, fn):
        if not self.disposed and not self.form.IsDisposed:
            self.form.Invoke(self.Action(fn))

    def begin_invoke(self, fn):
        if not self.disposed and not self.form.IsDisposed:
            self.form.BeginInvoke(self.Action(fn))

    def _harden_core(self, core):
        s = core.Settings
        s.IsWebMessageEnabled = False
        s.AreHostObjectsAllowed = False
        s.AreDevToolsEnabled = False
        s.IsPasswordAutosaveEnabled = False
        s.AreDefaultContextMenusEnabled = False
        s.IsZoomControlEnabled = False
        s.IsStatusBarEnabled = False

    def _init_topbar(self, sender, args):
        if not args.IsSuccess:
            return
        core = self.topbar.CoreWebView2
        self._harden_core(core)
        core.SetVirtualHostNameToFolderMapping(VIRTUAL_HOST, str(self.ui_dir), self.AccessKind.DenyCors)
        core.NavigationStarting += self._topbar_nav
        core.NavigationCompleted += self._topbar_loaded
        core.NewWindowRequested += lambda s, a: setattr(a, 'Handled', True)
        core.Navigate(TOPBAR_URL)

    def _topbar_loaded(self, sender, args):
        if args.IsSuccess and str(self.topbar.CoreWebView2.Source) == TOPBAR_URL:
            self.topbar_ready.set()
            self.sync()

    def _init_local(self, sender, args):
        if args.IsSuccess and self.local.CoreWebView2 is not None:
            self._configure_local(self.local.CoreWebView2)

    def _configure_local(self, core):
        if getattr(self, '_local_configured', False):
            return
        self._local_configured = True
        self._harden_core(core)
        core.SetVirtualHostNameToFolderMapping(VIRTUAL_HOST, str(self.ui_dir), self.AccessKind.DenyCors)
        core.NavigationStarting += self._local_nav
        core.NavigationCompleted += self._local_loaded
        core.NewWindowRequested += lambda s, a: setattr(a, 'Handled', True)
        core.Navigate(CONTENT_URL)

    def _local_loaded(self, sender, args):
        if args.IsSuccess and str(self.local.CoreWebView2.Source) == CONTENT_URL:
            self.local_ready.set()
            self.sync()
            if hasattr(self.c, 'render_now'):
                self.c.render_now()

    def _init_remote(self, sender, args):
        if not args.IsSuccess:
            return
        core = self.remote.CoreWebView2
        self._harden_core(core)
        core.NavigationStarting += self._remote_nav
        core.FrameNavigationStarting += self._remote_nav
        core.NavigationCompleted += self.fit_login
        core.NewWindowRequested += lambda s, a: setattr(a, 'Handled', True)
        core.DownloadStarting += lambda s, a: setattr(a, 'Cancel', True)
        self.remote_ready.set()
        if self.pending_url:
            core.Navigate(self.pending_url)

    def fit_login(self, sender, args):
        # Host layout only: the server still owns form styling and authentication.
        # No field values are read and no host API is exposed to remote JavaScript.
        p = urlsplit(str(self.remote.CoreWebView2.Source))
        if p.scheme + '://' + p.netloc != self.c.binding['origin']:
            return
        self.remote.CoreWebView2.ExecuteScriptAsync(
            "(()=>{document.body.style.padding='20px 24px 16px';"
            "const brand=document.querySelector('.brand');if(brand)brand.style.display='none';"
            "const main=document.querySelector('main');if(main){main.style.maxWidth='380px';main.style.margin='0 auto';}"
            "const h=document.querySelector('h1');if(h){h.style.fontSize='24px';h.style.marginBottom='20px';}})()"
        )

    def _topbar_nav(self, sender, args):
        uri = str(args.Uri)
        src = str(self.topbar.CoreWebView2.Source)
        win_act = parse_action(uri, TOPBAR_WIN_ACTIONS)
        if win_act:
            args.Cancel = True
            if src == TOPBAR_URL:
                self._handle_window_action(win_act)
            return
        app_act = local_action(uri)
        if app_act:
            args.Cancel = True
            if src == TOPBAR_URL:
                self.begin_invoke(lambda a=app_act: self._handle_app_action(a))
            return
        if uri != TOPBAR_URL:
            args.Cancel = True

    def _local_nav(self, sender, args):
        uri = str(args.Uri)
        src = str(self.local.CoreWebView2.Source)
        app_act = local_action(uri)
        if app_act:
            args.Cancel = True
            if src == CONTENT_URL:
                self.begin_invoke(lambda a=app_act: self._handle_app_action(a))
            return
        if uri != CONTENT_URL:
            args.Cancel = True

    def _remote_nav(self, sender, args):
        uri = str(args.Uri)
        p = urlsplit(uri)
        if uri != 'about:blank' and (p.scheme + '://' + p.netloc != self.c.binding['origin']):
            args.Cancel = True
            # The relay account page may hand back exactly two links (shared contract item 7): agentremote-action://site-cn
            # and agentremote-action://site-global, and only while it shows the bound site. Everything else stays blocked.
            action = parse_action(uri, SITE_ACTIONS) or self._other_site_account(p)
            if action:
                src = urlsplit(str(self.remote.CoreWebView2.Source))
                if src.scheme + '://' + src.netloc == self.c.binding['origin']:
                    self.begin_invoke(lambda a=action: self._handle_account_action(a))

    def _other_site_account(self, p):
        """The account page's plain same-window link to the other site's account page (what a browser follows) is the
        same switch inside the desktop: https://<the other site>/account or /account/, any query."""
        site = desktop.site_of(p.scheme + '://' + p.netloc)
        if not site or desktop.SITES[site] == self.c.binding['origin'] or p.path not in ('/account', '/account/'):
            return None
        return 'site-' + site

    def _handle_window_action(self, action):
        # Always dispatch outside NavigationStarting so modal Win32 loops never stall WebView2.
        if action == 'drag':
            self.begin_invoke(self.host.BeginDrag)
        elif action == 'resize-top':
            self.begin_invoke(lambda: self.host.BeginResize(12))
        elif action == 'resize-top-left':
            self.begin_invoke(lambda: self.host.BeginResize(13))
        elif action == 'resize-top-right':
            self.begin_invoke(lambda: self.host.BeginResize(14))
        elif action == 'minimize':
            self.begin_invoke(self.host.Minimize)
        elif action == 'toggle-maximize':
            self.begin_invoke(self.host.ToggleMaximize)
        elif action == 'sysmenu':
            self.begin_invoke(self.host.ShowSystemMenu)
        elif action == 'close':
            self.begin_invoke(self.form.Close)

    def _handle_app_action(self, action):
        threading.Thread(target=self.c.dispatch, args=(action,), daemon=True).start()

    def _handle_account_action(self, action):
        threading.Thread(target=self.c.account_site, args=(action,), daemon=True).start()

    def sync(self):
        step = self.c.step
        title = ('欢迎','登录并绑定','检查本机助手','手机装 App 并登录','发一条测试通知')[step-1] if step else ''
        page = self.c.page
        state = dict(theme='dark' if self.dark else 'light', maximized=self.maximized,
                     step=step, backVisible=bool(step > 1 or self.remote_showing or page!='status'),
                     title=f'{step} / 5 · {title}' if step else ('账号与电脑' if self.remote_showing else
                           {'settings':'设置','update':'检查更新'}.get(page,'遥应')), settingsActive=page=='settings')
        def render():
            if self.topbar_ready.is_set():
                self.topbar.CoreWebView2.ExecuteScriptAsync('window.renderTopbar('+json.dumps(state)+')')
            if self.local_ready.is_set():
                self.local.CoreWebView2.ExecuteScriptAsync('document.documentElement.dataset.theme='+json.dumps(state['theme']))
        self.invoke(render)

    def _on_theme_changed(self, dark):
        self.dark = bool(dark)
        bg = self.Color.FromArgb(9, 9, 11) if self.dark else self.Color.FromArgb(246, 247, 249)
        self.form.BackColor = bg
        self.root.BackColor = bg
        self.center.BackColor = bg
        self.topbar.DefaultBackgroundColor = bg
        self.local.DefaultBackgroundColor = bg
        self.remote.DefaultBackgroundColor = bg
        self.sync()

    def _on_dpi_changed(self, dpi):
        self.dpi = int(dpi)
        self.top_row.Height = self._scaled(48, self.dpi)
        self.root.PerformLayout()

    def _on_maximized_changed(self, maximized):
        self.maximized = bool(maximized)
        self.sync()

    def load_account(self,url):
        def load():
            self.pending_url=url
            if self.remote_ready.is_set():self.remote.CoreWebView2.Navigate(url)
            self.local.Visible=False;self.remote.Visible=True;self.remote.BringToFront();self.remote.Focus();self.remote_showing=True
        self.invoke(load)

    def show_account(self):
        def show():
            self.local.Visible = False
            self.remote.Visible = True
            self.remote.BringToFront()
            self.remote.Focus()
            self.remote_showing = True
        self.invoke(show)

    def local_view(self):
        def show():
            self.remote.Visible = False
            self.local.Visible = True
            self.local.BringToFront()
            self.remote_showing = False
        self.invoke(show)

    def clear_account(self):
        self.pending_url = None
        def clear():
            if self.remote_ready.is_set() and self.remote.CoreWebView2 is not None:
                self.remote.CoreWebView2.Navigate('about:blank')
        self.invoke(clear)
        self.local_view()

    def close(self):
        if self.disposed:
            return
        self.invoke(self._dispose)

    def _dispose(self):
        self.disposed = True
        try:
            self.host.Dispose()
            self.topbar.Dispose()
            self.remote.Dispose()
            self.app_icon.Dispose()
        except Exception:
            pass
