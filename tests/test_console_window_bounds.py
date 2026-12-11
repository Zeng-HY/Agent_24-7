from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import relay_controller
import relay_desktop as desktop
import relay_shell


AREA = (0, 0, 3840, 2080)
NORMAL = (560, 180, 2720, 1720)
OLD = {'width': 5440, 'height': 3440, 'maximized': False}


def rect(x, y, w, h):
    return SimpleNamespace(Left=x, Top=y, Width=w, Height=h)


def record(w, h):
    return {'width': w, 'height': h, 'maximized': False}


class FakeForm:
    def __init__(self, bounds, state):
        self.WindowState = state
        self.Bounds = rect(*bounds)
        self.RestoreBounds = rect(0, 0, 2000, 1200)
        self.Handle = SimpleNamespace(ToInt64=lambda: 1234)
        self.moves = []
        self._minimum = (0, 0)

    @property
    def MinimumSize(self):
        return self._minimum

    @MinimumSize.setter
    def MinimumSize(self, size):
        self._minimum = size
        self.Bounds.Width = max(self.Bounds.Width, size[0])
        self.Bounds.Height = max(self.Bounds.Height, size[1])

    def SetBounds(self, *bounds):
        self.moves.append(bounds)
        self.Bounds = rect(*bounds)


def shell(bounds=NORMAL, state='normal'):
    s = relay_shell.Shell.__new__(relay_shell.Shell)
    s.enable_console = True
    s.c = SimpleNamespace(step=0, page='console')
    s.dpi = 192
    s.Size = lambda w, h: (w, h)
    s.invoke = lambda fn: fn()
    s.FormWindowState = SimpleNamespace(Normal='normal', Maximized='maximized', Minimized='minimized')
    screen = SimpleNamespace(WorkingArea=rect(*AREA))
    s.Screen = SimpleNamespace(FromControl=lambda form: screen, AllScreens=[screen], PrimaryScreen=screen)
    s.form = FakeForm(bounds, state)
    return s


def test_saved_size_is_logical():
    for args, expected in [
        ((2720, 1720, 2), (1360, 860)), ((1700, 1075, 1.25), (1360, 860)),
        ((2041, 1291, 1.5), (1361, 861)), ((1360, 860, 0), (1360, 860)),
        ((1360, 860, None), (1360, 860)),
    ]:
        assert desktop.console_logical_size(*args) == expected


def test_only_logical_records_count():
    valid = dict(record(1360, 860), unit='logical', maximized=True)
    assert desktop.console_window_record(valid) == dict(record(1360, 860), maximized=True)
    assert desktop.console_window_record(dict(unit='logical', width=1360.7, height=860.2)) == record(1360, 860)
    assert desktop.console_window_record(dict(valid, maximized='yes')) == record(1360, 860)
    for width in ['1360', True, float('nan'), float('inf'), 50, 30000]:
        assert desktop.console_window_record(dict(valid, width=width)) is None
    for value in [OLD, dict(valid, unit='px'), dict(unit='logical', height=860), [1360, 860], None, 'x', 5]:
        assert desktop.console_window_record(value) is None


def test_initial_size_stays_between_minimum_and_work_area():
    for args, expected in [
        ((None, 3840, 2080, 2), (1360, 860)), ((record(1500, 900), 3840, 2080, 2), (1500, 900)),
        ((record(2400, 1300), 1920, 1040, 1), (1920, 1040)), ((record(500, 300), 1920, 1040, 1), (920, 580)),
        ((None, 1280, 680, 1.5), (853, 453)), ((None, 0, 0, 1), (1360, 860)),
    ]:
        assert desktop.console_initial_size(*args) == expected


def test_minimum_and_target_in_real_pixels():
    assert desktop.console_min_px(3840, 2080, 2) == (1840, 1160)
    assert desktop.console_min_px(1920, 1040, 1) == (920, 580)
    assert desktop.console_min_px(1280, 680, 1.5) == (1240, 640)
    assert desktop.console_target_px(None, 3840, 2080, 2) == (2720, 1720)
    for saved, expected in [(record(1360, 860), (1360, 860)), (record(3000, 2000), (1920, 1040)),
                            (record(300, 300), (920, 580))]:
        assert desktop.console_target_px(saved, 1920, 1040, 1) == expected


def test_fit_rules():
    for bounds, shrink, screens, expected in [
        ((-8, -8, 3856, 2176), True, [AREA], NORMAL), (NORMAL, True, [AREA], None),
        ((-8, -8, 3856, 2176), False, [AREA], None), ((1480, 400, 880, 1280), False, [AREA], NORMAL),
        ((100, 100, 2000, 1200), False, [AREA], None),
        ((5000, 300, 2000, 1200), False, [AREA], (920, 440, 2000, 1200)),
        ((3800, 300, 2000, 1200), False, [AREA], None),
        ((4000, 100, 1840, 1160), False, [AREA, (3840, 0, 1920, 1040)], None),
    ]:
        assert desktop.console_fit(bounds, NORMAL[2:], (1840, 1160), AREA, screens, AREA, shrink) == expected


def test_size_does_not_grow_over_restarts():
    w, _ = desktop.console_logical_size(2720, 1720, 2)
    assert w == 1360 and int(w * 2) == 2720
    for scale in [1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3]:
        for width in range(int(920 * scale), int(2600 * scale) + 1, 7):
            logical = []
            for _ in range(10):
                w, _height = desktop.console_logical_size(width, 1720, scale)
                logical.append(w)
                width = int(w * scale)
            assert len(set(logical[1:])) == 1 and abs(logical[0] - logical[-1]) <= 1


def test_save_writes_logical_pixels_and_skips_minimized():
    for state, bounds, step, enabled, expected in [
        ('normal', NORMAL, 0, True, record(1360, 860)),
        ('maximized', (-8, -8, 3856, 2176), 0, True, dict(record(1000, 600), maximized=True)),
        ('minimized', NORMAL, 0, True, None), ('normal', (0, 0, 700, 500), 0, True, None),
        ('normal', NORMAL, 2, True, None), ('normal', NORMAL, 0, False, None),
    ]:
        s = shell(bounds, state)
        s.c.step = step
        s.enable_console = enabled
        with patch.object(desktop, 'update_preferences') as save:
            s._save_console_bounds()
            if expected is None:
                save.assert_not_called()
            else:
                save.assert_called_once_with(console_window=dict(expected, unit='logical'))


def test_apply_fits_before_setting_minimum_size():
    with patch.object(desktop, 'preferences', return_value={'console_window': OLD}):
        for bounds, startup, moves in [
            ((-8, -8, 3856, 2176), True, [NORMAL]), ((-8, -8, 3856, 2176), False, []),
            ((1480, 400, 880, 1280), False, [NORMAL]), ((5000, 300, 2000, 1200), False, [(920, 440, 2000, 1200)]),
        ]:
            s = shell(bounds)
            s._apply_console_bounds(startup=startup)
            assert s.form.moves == moves and s.form.MinimumSize == (1840, 1160)
    with patch.object(desktop, 'preferences', side_effect=RuntimeError):
        s = shell()
        s._apply_console_bounds()
        assert s.form.moves == []


def test_apply_restores_maximized_only_from_normal():
    for bounds, state, saved_max, expected in [
        (NORMAL, 'normal', True, 'maximized'), ((-32000, -32000, 160, 28), 'minimized', True, 'minimized'),
        ((-8, -8, 3856, 2096), 'maximized', True, 'maximized'), (NORMAL, 'normal', False, 'normal'),
    ]:
        saved = dict(record(1360, 860), unit='logical', maximized=saved_max)
        with patch.object(desktop, 'preferences', return_value={'console_window': saved}):
            s = shell(bounds, state)
            s._apply_console_bounds()
            assert s.form.WindowState == expected and s.form.moves == []


def test_restore_if_minimized():
    assert relay_shell.SW_RESTORE == 9
    for state in ['minimized', 'normal', 'maximized']:
        with patch.object(relay_shell, '_show_window') as show:
            shell(state=state).restore_if_minimized()
            if state == 'minimized':
                show.assert_called_once_with(1234, 9)
            else:
                show.assert_not_called()


def test_show_and_initial_window():
    c = relay_controller.DesktopController.__new__(relay_controller.DesktopController)
    first_shell = Mock()
    for embedded in [first_shell, None, Mock()]:
        c.window = Mock()
        c.shell = embedded
        if embedded is not None and embedded is not first_shell:
            embedded.restore_if_minimized.side_effect = RuntimeError
        c.show()
        c.window.show.assert_called_once_with()
        c.window.restore.assert_not_called()
        if embedded is not None:
            embedded.restore_if_minimized.assert_called_once_with()
    c.window = None
    c.show()
    c.cfg = {}
    c.step = 0
    usual = (1360, 860, (920, 580))
    with patch.object(desktop, 'preferences') as prefs, patch.object(desktop, 'primary_work_area') as area:
        for saved, work, expected in [
            ({'console_window': OLD}, (3840, 2080, 2), usual),
            ({'console_window': dict(record(1500, 900), unit='logical')}, (3840, 2080, 2), (1500, 900, (920, 580))),
            ({'console_window': OLD}, (1280, 680, 1.5), (853, 453, (853, 453))),
            ([1], (3840, 2080, 2), usual),
        ]:
            prefs.return_value = saved
            area.return_value = work
            assert c._initial_window() == expected
        del c.cfg
        prefs.reset_mock()
        assert c._initial_window() == usual
        prefs.assert_not_called()
        c.cfg = {}
        c.step = 1
        area.reset_mock()
        assert c._initial_window() == (440, 640, (380, 520))
        area.assert_not_called()
        prefs.assert_not_called()
