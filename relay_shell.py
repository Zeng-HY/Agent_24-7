import json
import threading
import webbrowser
from urllib.parse import parse_qs, urlsplit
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


SW_RESTORE = 9
DROP_LIMIT = 25  # files-ui.js MAX_FILES + 5, the picker's own cap


def _dropped_path(item) -> str:
    """Return the local CoreWebView2File.Path, or '' for an object without a disk path."""
    for candidate in (item, getattr(item, '__implementation__', None)):
        try:
            path = getattr(candidate, 'Path', None)
        except Exception:
            path = None
        if path:
            return str(path)
    return ''


def _show_window(hwnd, command):
    import ctypes
    from ctypes import wintypes
    ctypes.windll.user32.ShowWindow(wintypes.HWND(hwnd), command)


def parse_action(uri, allowed):
    p = urlsplit(uri)
    if p.scheme == 'agentremote-action' and p.netloc in allowed and not p.path and not p.query and not p.fragment:
        return p.netloc
    return None


class Shell:
    def __init__(self, controller, profile_dir=DATA, *, lazy_remote=False, enable_console=False):
        import clr
        dll = ASSETS / 'AgentRemote.Chrome.dll'
        if not dll.is_file():
            dll = ASSETS / 'build' / 'AgentRemote.Chrome.dll'
        if not dll.is_file():
            raise FileNotFoundError(f'Missing compiled DLL: {dll}')
        clr.AddReference(str(dll))

        from AgentRemoteChrome import FramelessHost
        from System import Action
        from System.Drawing import Color, Icon, Size
        from System.Windows.Forms import TableLayoutPanel, Panel, RowStyle, SizeType, DockStyle, Padding, FormWindowState, Screen, Timer
        from Microsoft.Web.WebView2.Core import CoreWebView2HostResourceAccessKind, CoreWebView2MemoryUsageTargetLevel
        from Microsoft.Web.WebView2.WinForms import WebView2, CoreWebView2CreationProperties

        self.Action = Action
        self.Color = Color
        self.Size = Size
        self.Padding = Padding
        self.Timer = Timer
        self.FormWindowState = FormWindowState
        self.MemoryLevel = CoreWebView2MemoryUsageTargetLevel
        self.Screen = Screen
        self.AccessKind = CoreWebView2HostResourceAccessKind
        self._WebView2 = WebView2
        self._CreationProps = CoreWebView2CreationProperties
        self.profile_dir = profile_dir
        self.enable_console = bool(enable_console)

        self.c = controller
        self.window = controller.window
        self.form = self.window.native
        self.local = self.form.webview
        self.ui_dir = ASSETS / 'desktop_ui'
        self.pending_url = None
        self.console_url = None
        self.remote_showing = False
        self.console_showing = False
        self.disposed = False

        self.system_dark = bool(FramelessHost.IsDarkMode())
        self.theme_mode = desktop.shell_theme_mode()
        self.dark = desktop.shell_is_dark(self.theme_mode, self.system_dark)
        self.maximized = self.form.WindowState == FormWindowState.Maximized
        self.topbar_ready = threading.Event()
        self.local_ready = threading.Event()
        self.remote_ready = threading.Event()
        self.console_ready = threading.Event()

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

        self.host.SetAppearance(self.dark)
        bg = self._surface_color()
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
        top_props.UserDataFolder = str(profile_dir / 'console-webview-client')
        top_props.AdditionalBrowserArguments = self._browser_args()
        top_props.set_IsInPrivateModeEnabled(True)
        self.topbar.CreationProperties = top_props

        # Content container hosting isolated local, console & remote WebView2 controls
        self.center = Panel()
        self.center.Dock = DockStyle.Fill
        self.center.BackColor = bg
        self.center.Margin = Padding(0)
        self.center.Padding = Padding(0)

        self.local.Parent.Controls.Remove(self.local)
        self.local.Dock = DockStyle.Fill
        self.local.DefaultBackgroundColor = bg
        self.center.Controls.Add(self.local)

        self.console = None
        if self.enable_console:
            self.console = WebView2()
            self.console.Dock = DockStyle.Fill
            self.console.Visible = False
            self.console.DefaultBackgroundColor = bg
            con_props = CoreWebView2CreationProperties()
            con_props.UserDataFolder = str(profile_dir / 'console-webview-client')
            con_props.AdditionalBrowserArguments = self._browser_args()
            con_props.set_IsInPrivateModeEnabled(False)
            self.console.CreationProperties = con_props
            self.center.Controls.Add(self.console)

        self.remote = None

        root.Controls.Add(self.topbar, 0, 0)
        root.Controls.Add(self.center, 0, 1)
        self.form.Controls.Add(root)
        root.BringToFront()
        self.root = root

        if self.enable_console:
            self.form.ResizeEnd += self._on_bounds_changed
            if not getattr(self.c, 'step', 0) and getattr(self.c, 'page', '') == 'console':
                self._apply_console_bounds(startup=True)

        # Hook up WebView2 initialization
        self.topbar.CoreWebView2InitializationCompleted += self._init_topbar
        self.topbar.EnsureCoreWebView2Async(None)

        self.local.CoreWebView2InitializationCompleted += self._init_local
        if self.local.CoreWebView2 is not None:
            self._configure_local(self.local.CoreWebView2)

        if self.console is not None:
            self.console.CoreWebView2InitializationCompleted += self._init_console
            self.console.EnsureCoreWebView2Async(None)

        self._last_state = self.form.WindowState
        self._sleep_timer = Timer()
        self._sleep_timer.Interval = 30000
        self._sleep_timer.Tick += self._sleep_webviews
        self._slept = {}
        self.form.Resize += self._on_form_resize
        self.form.VisibleChanged += self._on_form_visible

    def _browser_args(self) -> str:
        return str(self.local.CreationProperties.AdditionalBrowserArguments or '')

    def _on_form_resize(self, sender, args):
        now = self.form.WindowState
        minimized = self.FormWindowState.Minimized
        if now == minimized and self._last_state != minimized:
            self._sleep_timer.Start()
        elif now != minimized and self._last_state == minimized:
            self._sleep_timer.Stop()
            self._wake_webviews()
        self._last_state = now

    def _on_form_visible(self, sender, args):
        if self.form.Visible:
            self._sleep_timer.Stop()
            self._wake_webviews()
        else:
            self._sleep_timer.Start()

    def _active_view(self):
        if self.console_showing:
            return self.console
        return self.remote if self.remote_showing else self.local

    def _sleep_webviews(self, sender=None, args=None):
        self._sleep_timer.Stop()
        if self.form.Visible and self.form.WindowState != self.FormWindowState.Minimized:
            return
        for ctrl in (self.topbar, self.local, self.console, self.remote):
            try:
                if ctrl is None or ctrl.CoreWebView2 is None or ctrl in self._slept:
                    continue
                # WinForms reports effective visibility as false for every child of a hidden form.
                self._slept[ctrl] = ctrl.Visible if self.form.Visible else ctrl in (self.topbar, self._active_view())
                ctrl.Visible = False
                ctrl.CoreWebView2.MemoryUsageTargetLevel = self.MemoryLevel.Low
                ctrl.CoreWebView2.TrySuspendAsync()
            except Exception:
                pass

    def _wake_webviews(self):
        def wake():
            try:
                if not self.form.Visible or self.form.WindowState == self.FormWindowState.Minimized:
                    return
                count = len(self._slept)
                for ctrl, visible in self._slept.items():
                    try:
                        ctrl.Visible = visible
                        ctrl.CoreWebView2.MemoryUsageTargetLevel = self.MemoryLevel.Normal
                        ctrl.CoreWebView2.Resume()
                    except Exception:
                        pass
                self._slept.clear()
                if not count:
                    for ctrl in (self._active_view(), self.topbar):
                        ctrl.Visible = False
                        ctrl.Visible = True
                self.root.PerformLayout()
                if self.console_showing:
                    self.console.BringToFront()
                    self.console.Focus()
                self._nudge_layout()
                # The controller's logger is `_log` (relay_controller.py); reading `log` wrote nothing on the real
                # machine (12-14 dev.91 check: no 「窗口恢复」 line after a minimise and restore).
                log = getattr(self.c, '_log', None) or getattr(self.c, 'log', None)
                if log and self.console is not None:
                    log(f'窗口恢复：状态 {self.form.WindowState}，睡过 {count} 个网页组件，'
                        f'中控台 {self.console.Width}×{self.console.Height}，可见 {self.console.Visible}')
            except Exception:
                pass
        self.begin_invoke(wake)

    def _nudge_layout(self):
        """12-17: a restored window could show nothing but its background colour, the content coming back only when
        the window's size changed (the user's fix by hand: 向下还原). The log of those restores says the console was
        visible at full size, so it was there but not drawn. WebView2 draws again when its size changes, so make one:
        one pixel narrower 100 ms after the wake, back 150 ms later. One nudge at a time."""
        Padding, Timer = getattr(self, 'Padding', None), getattr(self, 'Timer', None)
        if Padding is None or Timer is None or getattr(self, '_nudge_timer', None) is not None:
            return
        steps = [Padding(0, 0, 1, 0), Padding(0)]
        timer = Timer()
        timer.Interval = 100

        def tick(sender, args):
            done = True
            try:
                if not getattr(self, 'disposed', False):
                    self.root.Padding = steps.pop(0)
                    done = not steps
                    timer.Interval = 150
            except Exception:
                pass
            if done:
                timer.Stop()
                timer.Dispose()
                self._nudge_timer = None

        timer.Tick += tick
        self._nudge_timer = timer
        timer.Start()

    def _dispose_remote(self):
        if self.remote is not None:
            self._slept.pop(self.remote, None)
            self.center.Controls.Remove(self.remote)
            self.remote.Dispose()
            self.remote = None
        self.remote_ready.clear()
        self.remote_showing = False

    def _create_remote_control(self, bg=None):
        if self.remote is not None:
            return
        from System.Windows.Forms import DockStyle
        if bg is None:
            bg = self._surface_color()
        self.remote = self._WebView2()
        self.remote.Dock = DockStyle.Fill
        self.remote.Visible = False
        self.remote.DefaultBackgroundColor = bg
        remote_props = self._CreationProps()
        remote_props.UserDataFolder = str(self.profile_dir / 'account-webview')
        remote_props.set_IsInPrivateModeEnabled(False)
        self.remote.CreationProperties = remote_props
        self.center.Controls.Add(self.remote)

    def _ensure_remote_on_ui(self):
        if self.remote is not None:
            return
        self._create_remote_control()
        self.remote.CoreWebView2InitializationCompleted += self._init_remote
        self.remote.EnsureCoreWebView2Async(None)

    def _apply_console_bounds(self, startup=False):
        try:
            record = desktop.console_window_record(desktop.preferences().get('console_window'))
            scale = self.dpi / 96.0
            area = self.Screen.FromControl(self.form).WorkingArea
            minimum = desktop.console_min_px(area.Width, area.Height, scale)
            target = desktop.console_target_px(record, area.Width, area.Height, scale)
            normal = self.form.WindowState == self.FormWindowState.Normal
            fit = None
            if normal:
                def box(rect):
                    return rect.Left, rect.Top, rect.Width, rect.Height

                screens = [box(screen.WorkingArea) for screen in self.Screen.AllScreens]
                fit = desktop.console_fit(box(self.form.Bounds), target, minimum, box(area),
                                          screens, box(self.Screen.PrimaryScreen.WorkingArea), startup)
            self.form.MinimumSize = self.Size(*minimum)
            if fit is not None:
                self.form.SetBounds(*fit)
            if record and record['maximized'] and normal:
                self.form.WindowState = self.FormWindowState.Maximized
        except Exception:
            pass

    def _save_console_bounds(self):
        if not self.enable_console or getattr(self.c, 'step', 0):
            return
        try:
            if self.form.WindowState == self.FormWindowState.Minimized:
                return
            is_max = self.form.WindowState == self.FormWindowState.Maximized
            bounds = self.form.RestoreBounds if is_max else self.form.Bounds
            if bounds.Width >= 800 and bounds.Height >= 520:
                w, h = desktop.console_logical_size(bounds.Width, bounds.Height, self.dpi / 96.0)
                desktop.update_preferences(console_window={
                    'unit': 'logical',
                    'width': w,
                    'height': h,
                    'maximized': bool(is_max),
                })
        except Exception:
            pass

    def _on_bounds_changed(self, sender, args):
        self._save_console_bounds()

    def restore_if_minimized(self):
        def restore():
            if self.form.WindowState == self.FormWindowState.Minimized:
                _show_window(self.form.Handle.ToInt64(), SW_RESTORE)
        self.invoke(restore)

    def _scaled(self, px, dpi=None):
        return max(1, round(px * (dpi or self.dpi) / 96.0))

    def invoke(self, fn):
        if not self.disposed and not self.form.IsDisposed:
            self.form.Invoke(self.Action(fn))

    def begin_invoke(self, fn):
        if not self.disposed and not self.form.IsDisposed:
            self.form.BeginInvoke(self.Action(fn))

    def _harden_core(self, core, *, allow_zoom=False):
        s = core.Settings
        s.IsWebMessageEnabled = False
        s.AreHostObjectsAllowed = False
        s.AreDevToolsEnabled = False
        s.IsPasswordAutosaveEnabled = False
        s.AreDefaultContextMenusEnabled = False
        s.IsZoomControlEnabled = bool(allow_zoom)
        s.IsStatusBarEnabled = False

    def _init_topbar(self, sender, args):
        if not args.IsSuccess:
            return
        core = self.topbar.CoreWebView2
        self._harden_core(core)
        core.SetVirtualHostNameToFolderMapping(VIRTUAL_HOST, str(self.ui_dir), self.AccessKind.DenyCors)
        core.AddScriptToExecuteOnDocumentCreatedAsync("window.__teleplyShellTheme=" + json.dumps('dark' if self.dark else 'light'))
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
        core.AddScriptToExecuteOnDocumentCreatedAsync("window.__teleplyShellTheme=" + json.dumps('dark' if self.dark else 'light'))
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

    def _init_console(self, sender, args):
        if not args.IsSuccess or self.console is None:
            return
        core = self.console.CoreWebView2
        self._harden_core(core, allow_zoom=True)
        # Only the console WebView receives messages, to return dropped file paths.
        core.Settings.IsWebMessageEnabled = True
        from Microsoft.Web.WebView2.Core import CoreWebView2WebResourceContext
        origin = self._allowed_console_origin()
        if origin:
            core.AddWebResourceRequestedFilter(origin + '/_desktop/theme/*', CoreWebView2WebResourceContext.All)
            core.WebResourceRequested += self._console_appearance
            core.NavigationCompleted += self._console_loaded
        core.NavigationStarting += self._console_nav
        core.WebMessageReceived += self._console_message
        core.NewWindowRequested += self._console_new_window
        self.console_ready.set()
        if self.console_url:
            core.Navigate(self.console_url)
            if getattr(self.c, 'page', '') == 'console' and not getattr(self.c, 'step', 0) and not self.remote_showing:
                self._show_console_on_ui()

    def _allowed_console_origin(self):
        cfg = getattr(self.c, 'cfg', None) or {}
        port = cfg.get('port')
        return f'http://127.0.0.1:{port}' if port else ''

    def _console_nav(self, sender, args):
        uri = str(args.Uri)
        if uri.startswith('agentremote-action://'):
            self._console_action(sender, args, uri)
            return
        if uri == 'about:blank' or uri.startswith('blob:'):
            return
        allowed = self._allowed_console_origin()
        p = urlsplit(uri)
        origin = p.scheme + '://' + p.netloc
        if allowed and origin == allowed:
            return
        args.Cancel = True
        if p.scheme in ('http', 'https') and p.netloc:
            threading.Thread(target=webbrowser.open, args=(uri,), daemon=True).start()

    def _console_action(self, sender, args, uri):
        # Only top-level requests from our embedded loopback page may show
        # native UI. These operations cannot open a file or change a setting.
        args.Cancel = True
        if not self._is_embedded_console(sender.Source):
            return
        if uri == 'agentremote-action://client-account':
            # Display the existing account page only. Never initiate a binding from the workbench.
            if self.console_showing and self.c.binding.get('device'):
                self.begin_invoke(lambda: self._handle_app_action('account'))
            return
        if uri == 'agentremote-action://client-settings':
            if self.console_showing:
                self.begin_invoke(lambda: self._handle_app_action('toggle-settings'))
            return
        p = urlsplit(uri)
        if p.netloc not in ('choose-files', 'choose-folder') or p.path or p.fragment:
            return
        query = parse_qs(p.query)
        token = query.get('request', [''])[0]
        if len(token) != 32 or not all(ch in '0123456789abcdef' for ch in token):
            return
        directory = query.get('folder', [''])[0]
        self.begin_invoke(lambda: self._choose_attachment(sender, token, p.netloc == 'choose-folder', directory))

    def _choose_attachment(self, core, token, folder, directory):
        if self.disposed or not self._is_embedded_console(core.Source):
            return
        error, paths = '', []
        if not self.console_showing:
            # A window switch can race the navigation event. Release the draft lock.
            error = '中控台已切换，未添加附件'
        elif getattr(self, '_picker_open', False):
            error = '请先关闭当前选择窗口'
        else:
            self._picker_open = True
            try:
                from AgentRemoteChrome import AttachmentPicker
                import file_policy
                if not directory or file_policy.inspect(directory, fresh=True)[0] != 'folder':
                    directory = ''
                paths = [str(p) for p in AttachmentPicker.Choose(self.form, folder, directory)]
            except Exception:
                error = '未能打开 Windows 选择窗口，请重新选择'
            finally:
                self._picker_open = False
        if self.disposed or not self._is_embedded_console(core.Source):
            return
        payload = json.dumps(dict(request=token, paths=paths, error=error))
        core.ExecuteScriptAsync('window.filesUI?.pickerResult(' + payload + ')')

    def _console_message(self, sender, args):
        # The page resolves the paths through /api/console/resolve-local.
        if self.disposed or not self._is_embedded_console(sender.Source) or not self._is_embedded_console(args.Source):
            return
        try:
            message = json.loads(str(args.WebMessageAsJson))
        except ValueError:
            return
        if not isinstance(message, dict) or message.get('type') != 'attach-paths':
            return
        token = message.get('request')
        if not isinstance(token, str) or len(token) != 32 or not all(ch in '0123456789abcdef' for ch in token):
            return
        objects = args.AdditionalObjects
        count = int(objects.Count) if objects is not None else 0
        paths = [_dropped_path(objects[i]) for i in range(min(count, DROP_LIMIT))]
        sender.ExecuteScriptAsync('window.filesUI?.dropResult(' + json.dumps(dict(request=token, paths=paths)) + ')')

    def _console_new_window(self, sender, args):
        args.Handled = True
        uri = str(args.Uri or '')
        p = urlsplit(uri)
        if p.scheme in ('http', 'https') and p.netloc:
            allowed = self._allowed_console_origin()
            if not allowed or (p.scheme + '://' + p.netloc) != allowed:
                threading.Thread(target=webbrowser.open, args=(uri,), daemon=True).start()

    def _init_remote(self, sender, args):
        if not args.IsSuccess or sender != self.remote or self.remote is None:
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
                if app_act == 'toggle-settings' and self.console_showing and self.console is not None:
                    core = self.console.CoreWebView2
                    if core and self._is_embedded_console(core.Source):
                        self.begin_invoke(lambda: core.ExecuteScriptAsync('window.consoleSettings?.toggle()'))
                        return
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
        title = ('欢迎', '登录并绑定', '检查本机助手', '手机装 App 并登录', '发一条测试通知')[step - 1] if step else ''
        page = self.c.page
        if self.enable_console:
            back_visible = bool(step > 1 or self.remote_showing or page not in ('console', 'status'))
        else:
            back_visible = bool(step > 1 or self.remote_showing or page != 'status')
        online = bool(getattr(self.c, 'online', False))
        raw_state = getattr(self.c, 'state', '') or ''
        relay_label = '已连接' if online else ('断线重连' if raw_state in ('断线重连', '连接失败', '连接中') else '手机连接')
        relay_warn = not online and raw_state in ('断线重连', '连接失败', '需要重新绑定')
        has_update = bool(getattr(self.c, 'update', None))
        state = dict(
            theme='dark' if self.dark else 'light',
            maximized=self.maximized,
            step=step,
            backVisible=back_visible,
            workspaceEnabled=self.enable_console,
            consoleActive=bool(self.enable_console and not step and not self.remote_showing and page == 'console'),
            online=online,
            relayLabel=relay_label,
            relayWarn=relay_warn,
            hasUpdate=has_update,
            title=f'{step} / 5 · {title}' if step else ('账号与电脑' if self.remote_showing else
                  {'settings': '客户端设置', 'update': '检查更新'}.get(page, '遥应')),
            settingsActive=page == 'settings',
        )

        def render():
            # A connection update queued on a worker thread can predate the last theme switch.
            state['theme'] = 'dark' if self.dark else 'light'
            if self.topbar_ready.is_set():
                payload = json.dumps(state, sort_keys=True)
                if getattr(self, '_last_topbar_payload', None) != payload:
                    self._last_topbar_payload = payload
                    self.topbar.CoreWebView2.ExecuteScriptAsync('window.renderTopbar(' + payload + ')')
            else:
                self._last_topbar_payload = None
            if self.local_ready.is_set():
                theme_val = state['theme']
                if getattr(self, '_last_local_theme', None) != theme_val:
                    self._last_local_theme = theme_val
                    self.local.CoreWebView2.ExecuteScriptAsync('document.documentElement.dataset.theme=' + json.dumps(theme_val))
            else:
                self._last_local_theme = None
            if self.enable_console and self.console_ready.is_set() and self.console is not None:
                core = self.console.CoreWebView2
                if self._is_embedded_console(core.Source):
                    info = self._console_identity()
                    if getattr(self, '_last_console_identity', None) != info:
                        self._last_console_identity = info
                        core.ExecuteScriptAsync('window.consoleSettings?.setDevice(' + info + ')')
        self.invoke(render)

    def _console_identity(self):
        # Never pass through the binding object, origin, device ID or key.
        binding = getattr(self.c, 'binding', None) or {}
        site = desktop.site_of(binding.get('origin', ''))
        return json.dumps(dict(bound=bool(binding.get('device')), site=site or 'custom'))

    def _console_loaded(self, sender, args):
        if not args.IsSuccess or not self._is_embedded_console(sender.Source):
            return
        # Only the top-level loopback workbench is wired. The local resource
        # filter below consumes this signal without exposing a host bridge.
        sender.ExecuteScriptAsync('window.consoleSettings?.nativeReady(' + self._console_identity() + ')')
        sender.ExecuteScriptAsync("""
        (() => {
          if (window.__tpThemeSync || !window.TeleplyTheme) return;
          window.__tpThemeSync = true;
          let last;
          function sync() {
            const mode = window.TeleplyTheme.get();
            if (!['system','light','dark'].includes(mode) || last === mode) return;
            last = mode;
            fetch('/_desktop/theme/' + mode, {
              cache: 'no-store', credentials: 'omit', referrerPolicy:'no-referrer'
            }).catch(() => { last = undefined; });
          }
          window.addEventListener('teleply-theme-change', sync);
          sync();
        })()
        """)

    def _is_embedded_console(self, source):
        p = urlsplit(str(source or ''))
        query = parse_qs(p.query)
        return (p.scheme + '://' + p.netloc == self._allowed_console_origin()
                and p.path == '/' and query.get('console') == ['1'] and query.get('embedded') == ['1'])

    def _console_appearance(self, sender, args):
        req = args.Request
        allowed = self._allowed_console_origin()
        options = {allowed + '/_desktop/theme/' + mode: mode for mode in ('dark', 'light', 'system')}
        mode = options.get(str(req.Uri))
        valid = mode and str(req.Method) == 'GET' and self._is_embedded_console(sender.Source)
        args.Response = sender.Environment.CreateWebResourceResponse(
            None, 204 if valid else 403, 'No Content' if valid else 'Forbidden', 'Cache-Control: no-store')
        if valid:
            self.begin_invoke(lambda: self._select_theme(mode))

    def _select_theme(self, mode):
        if self.disposed or mode == self.theme_mode or mode not in ('dark','light','system'):
            return
        self.theme_mode = mode
        self._apply_appearance()
        # This cache colours the native window before the browser profile loads.
        try:
            desktop.update_preferences(console_theme_mode=mode)
        except OSError:
            pass

    def _surface_color(self):
        rgb = desktop.SHELL_GRAPHITE if self.dark else desktop.SHELL_PAPER
        return self.Color.FromArgb(*bytes.fromhex(rgb[1:]))

    def _apply_appearance(self):
        self.dark = desktop.shell_is_dark(self.theme_mode, self.system_dark)
        self.host.SetAppearance(self.dark)
        bg = self._surface_color()
        self.form.BackColor = bg
        self.root.BackColor = bg
        self.center.BackColor = bg
        for view in (self.topbar,self.local,self.console,self.remote):
            if view is not None:
                view.DefaultBackgroundColor = bg
        self.sync()

    def _on_theme_changed(self, dark):
        self.system_dark = bool(dark)
        if self.theme_mode == 'system':
            self._apply_appearance()

    def _on_dpi_changed(self, dpi):
        self.dpi = int(dpi)
        if not hasattr(self, 'root'):
            return
        if self.enable_console and not getattr(self.c, 'step', 0):
            area = self.Screen.FromControl(self.form).WorkingArea
            self.form.MinimumSize = self.Size(*desktop.console_min_px(area.Width, area.Height, self.dpi / 96.0))
        self.top_row.Height = self._scaled(48, self.dpi)
        self.root.PerformLayout()

    def _on_maximized_changed(self, maximized):
        self.maximized = bool(maximized)
        self._save_console_bounds()
        self.sync()

    def ensure_console_loaded(self, url):
        if not self.enable_console or self.console is None or not url:
            return
        def load():
            changed = self.console_url != url
            self.console_url = url
            if self.console_ready.is_set() and self.console.CoreWebView2 is not None:
                cur_src = str(self.console.CoreWebView2.Source or '')
                allowed = self._allowed_console_origin()
                if changed or not allowed or not cur_src.startswith(allowed):
                    self.console.CoreWebView2.Navigate(url)
            if getattr(self.c, 'page', '') == 'console' and not getattr(self.c, 'step', 0) and not self.remote_showing:
                self._show_console_on_ui()
        self.invoke(load)

    def _show_console_on_ui(self):
        if not self.enable_console or self.console is None:
            return
        self._apply_console_bounds()
        self._dispose_remote()
        self.local.Visible = False
        self.console.Visible = True
        self.console.BringToFront()
        self.console.Focus()
        self.remote_showing = False
        self.console_showing = True

    def console_view(self):
        if not self.enable_console or self.console is None:
            self.local_view()
            return
        self.invoke(self._show_console_on_ui)

    def load_account(self, url):
        def load():
            self.pending_url = url
            self._ensure_remote_on_ui()
            if self.remote_ready.is_set() and self.remote.CoreWebView2 is not None:
                self.remote.CoreWebView2.Navigate(url)
            if self.console is not None:
                self.console.Visible = False
            self.local.Visible = False
            self.remote.Visible = True
            self.remote.BringToFront()
            self.remote.Focus()
            self.remote_showing = True
            self.console_showing = False
        self.invoke(load)

    def show_account(self):
        def show():
            self._ensure_remote_on_ui()
            if self.console is not None:
                self.console.Visible = False
            self.local.Visible = False
            self.remote.Visible = True
            self.remote.BringToFront()
            self.remote.Focus()
            self.remote_showing = True
            self.console_showing = False
        self.invoke(show)

    def local_view(self):
        def show():
            self._dispose_remote()
            if self.console is not None:
                self.console.Visible = False
            self.local.Visible = True
            self.local.BringToFront()
            self.remote_showing = False
            self.console_showing = False
        self.invoke(show)

    def clear_account(self):
        self.pending_url = None
        if self.enable_console and getattr(self.c, 'page', '') == 'console' and not getattr(self.c, 'step', 0):
            self.console_view()
        else:
            self.local_view()

    def close(self):
        if self.disposed:
            return
        self.invoke(self._dispose)

    def _dispose(self):
        self._save_console_bounds()
        self._sleep_timer.Dispose()
        self.disposed = True
        try:
            self.host.Dispose()
            self.topbar.Dispose()
            if self.console is not None:
                self.console.Dispose()
            if self.remote is not None:
                self.remote.Dispose()
            self.app_icon.Dispose()
        except Exception:
            pass
