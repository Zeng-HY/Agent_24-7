from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from relay_shell import Shell


class Control:
    def __init__(self, visible):
        self.CoreWebView2 = Mock()
        self.changes = [visible]
        self.BringToFront = Mock()
        self.Focus = Mock()
        self.Dispose = Mock()

    @property
    def Visible(self):
        return self.changes[-1]

    @Visible.setter
    def Visible(self, value):
        self.changes.append(value)


@pytest.fixture
def shell():
    s = Shell.__new__(Shell)
    s.form = SimpleNamespace(WindowState="Normal", Visible=True)
    s._last_state = s.form.WindowState
    s.FormWindowState = SimpleNamespace(Minimized="Minimized")
    s.MemoryLevel = SimpleNamespace(Low="Low", Normal="Normal")
    s._sleep_timer = Mock()
    s.topbar, s.local, s.console, s.remote = map(Control, (True, False, True, False))
    s._slept = {}
    s.remote_ready = Mock()
    s.center = s.root = Mock()
    s.console_showing = s.enable_console = True
    s.remote_showing = False
    s.begin_invoke = s.invoke = lambda fn: fn()
    s.c = SimpleNamespace(page="status")
    return s


@pytest.mark.parametrize("hide", [False, True])
def test_long_sleep_and_restore(shell, hide):
    controls = (shell.topbar, shell.local, shell.console, shell.remote)
    initial = [ctrl.Visible for ctrl in controls]
    if hide:
        shell.form.Visible = False
        shell._on_form_visible(None, None)
    else:
        shell.form.WindowState = "Minimized"
        shell._on_form_resize(None, None)
    shell._sleep_timer.Start.assert_called_once()
    shell._sleep_webviews()
    for ctrl in controls:
        assert not ctrl.Visible
        assert ctrl.CoreWebView2.MemoryUsageTargetLevel == "Low"
        ctrl.CoreWebView2.TrySuspendAsync.assert_called_once()
    if hide:
        shell.form.Visible = True
        shell._on_form_visible(None, None)
    else:
        shell.form.WindowState = "Maximized"
        shell._on_form_resize(None, None)
    assert [ctrl.Visible for ctrl in controls] == initial
    for ctrl in controls:
        ctrl.CoreWebView2.Resume.assert_called_once()
        assert ctrl.CoreWebView2.MemoryUsageTargetLevel == "Normal"
    shell.root.PerformLayout.assert_called_once()
    shell.console.Focus.assert_called_once()


def test_short_minimize_repaints_visible_controls(shell):
    for state in ("Minimized", "Maximized"):
        shell.form.WindowState = state
        shell._on_form_resize(None, None)
    for ctrl in (shell.topbar, shell.console):
        assert ctrl.changes == [True, False, True]
        ctrl.CoreWebView2.TrySuspendAsync.assert_not_called()
    assert shell.local.changes == shell.remote.changes == [False]


@pytest.mark.parametrize("method", ["clear_account", "local_view", "console_view"])
def test_leave_account_disposes_control(shell, method):
    remote = shell.remote
    shell._apply_console_bounds = Mock()
    getattr(shell, method)()
    remote.Dispose.assert_called_once()
    shell.center.Controls.Remove.assert_called_once_with(remote)
    assert shell.remote is None
    shell.remote_ready.clear.assert_called_once()


def test_restore_writes_a_log_line(shell):
    # 12-14 dev.91 on the real machine: no 「窗口恢复」 line, because the controller's logger is `_log`.
    shell.c = SimpleNamespace(page="status", _log=Mock())
    shell.console.Width, shell.console.Height = 1200, 800
    shell.form.WindowState = "Minimized"
    shell._on_form_resize(None, None)
    shell._sleep_webviews()
    shell.form.WindowState = "Maximized"
    shell._on_form_resize(None, None)
    shell.c._log.assert_called_once()
    line = shell.c._log.call_args.args[0]
    assert line.startswith('窗口恢复：状态 Maximized，睡过 4 个网页组件') and '1200×800' in line


class Event:
    def __init__(self):
        self.handlers = []

    def __iadd__(self, handler):
        self.handlers.append(handler)
        return self

    def fire(self):
        for handler in list(self.handlers):
            handler(None, None)


class FakeTimer:
    def __init__(self):
        self.Interval, self.Tick, self.running, self.disposed = 0, Event(), False, False

    def Start(self):
        self.running = True

    def Stop(self):
        self.running = False

    def Dispose(self):
        self.disposed = True


@pytest.mark.parametrize("long", [True, False])
def test_restore_nudges_the_layout_one_pixel_and_back(shell, long):
    # 12-17: restored windows showed only the background colour until the user changed the window's size.
    timers = []
    shell.Timer = lambda: timers.append(FakeTimer()) or timers[-1]
    shell.Padding = lambda *values: ("pad",) + values
    shell.root.Padding = ("pad", 0)
    shell.form.WindowState = "Minimized"
    shell._on_form_resize(None, None)
    if long:
        shell._sleep_webviews()
    shell.form.WindowState = "Maximized"
    shell._on_form_resize(None, None)
    assert len(timers) == 1 and timers[0].running and timers[0].Interval == 100
    assert shell.root.Padding == ("pad", 0)  # nothing moves until the window has settled
    shell._wake_webviews()  # a second restore while this nudge runs starts no other
    assert len(timers) == 1
    timers[0].Tick.fire()
    assert shell.root.Padding == ("pad", 0, 0, 1, 0) and timers[0].Interval == 150 and timers[0].running
    timers[0].Tick.fire()
    assert shell.root.Padding == ("pad", 0)
    assert not timers[0].running and timers[0].disposed and shell._nudge_timer is None
    shell._wake_webviews()  # the next restore nudges again
    assert len(timers) == 2


def test_a_closed_window_is_not_nudged(shell):
    timers = []
    shell.Timer = lambda: timers.append(FakeTimer()) or timers[-1]
    shell.Padding = lambda *values: ("pad",) + values
    shell.root.Padding = ("pad", 0)
    shell._nudge_layout()
    shell.disposed = True
    timers[0].Tick.fire()
    assert shell.root.Padding == ("pad", 0) and timers[0].disposed and shell._nudge_timer is None
