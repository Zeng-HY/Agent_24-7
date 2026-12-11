import json
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace
from unittest.mock import Mock, patch

import remote
from chat_history import History


class FakeAgent:
    def __init__(self, app, *updates):
        self.id = app
        self.rows = [dict(app=app, id=str(ts), title=app, updated=ts) for ts in updates]
        self.calls = 0
        self.delay = 0
        self.gate = None
        self.started = threading.Event()

    def catalog_entries(self, limit):
        self.calls += 1
        self.started.set()
        if self.gate:
            self.gate.wait(2)
        if self.delay:
            time.sleep(self.delay)
        return [dict(row) for row in self.rows]

    def ungrouped(self):
        return []


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.a = FakeAgent('a', 1000, 3000)
        self.b = FakeAgent('b', 2000)
        registry = patch('agents.registry.load', return_value=[self.a, self.b])
        registry.start()
        self.addCleanup(registry.stop)
        self.h = History()

    def due(self, *agents):
        for app in agents:
            self.h.parts[app]['at'] -= 11

    def calls(self):
        return self.a.calls, self.b.calls

    def slow_load(self):
        with patch('chat_history.SLOW_AGENT', 0.05):
            self.b.delay = 0.07
            self.h.catalog()
            self.b.delay = 0
        self.assertIn('b', self.h.slow)

    def block(self):
        self.b.started.clear()
        self.b.gate = threading.Event()
        self.addCleanup(self.b.gate.set)

    def released(self):
        self.assertTrue(self.b.started.wait(1))
        self.b.gate.set()
        end = time.monotonic() + 3
        while 'b' in self.h.reading and time.monotonic() < end:
            time.sleep(0.005)
        self.assertNotIn('b', self.h.reading)

    def test_first_load_reads_every_agent_once(self):
        rows = self.h.catalog()
        self.assertEqual(rows, self.h.catalog())
        self.assertEqual([r['updated'] for r in rows], [3000, 2000, 1000])
        self.assertEqual(self.calls(), (1, 1))
        self.assertEqual(list(self.h.parts), ['a', 'b'])

    def test_only_the_part_that_is_due_is_read_again(self):
        self.h.catalog()
        self.due('a')
        self.h.catalog()
        self.assertEqual(self.calls(), (2, 1))

    def test_a_slow_agent_holds_nobody_up(self):
        self.slow_load()
        self.due('a', 'b')
        self.a.rows[0]['title'] = self.b.rows[0]['title'] = 'new'
        self.block()
        start = time.monotonic()
        rows = self.h.catalog()
        self.assertLess(time.monotonic() - start, 0.5)
        self.assertEqual([r['title'] for r in rows], ['a', 'b', 'new'])
        rev = self.h.revision()
        self.released()
        self.assertEqual(self.h.catalog()[1]['title'], 'new')
        self.assertGreater(self.h.revision(), rev)

    def test_slow_stays_slow(self):
        self.slow_load()
        self.h.invalidate()
        self.h.catalog()
        self.assertIn('b', self.h.slow)

    def test_invalidate_reads_everything_again(self):
        self.slow_load()
        rev = self.h.revision()
        self.h.invalidate()
        self.h.catalog()
        self.assertEqual(self.calls(), (2, 2))
        self.assertGreater(self.h.revision(), rev)

    def test_an_invalidate_throws_a_background_read_away(self):
        self.slow_load()
        self.due('b')
        self.block()
        self.h.catalog()
        self.assertTrue(self.b.started.wait(1))
        self.h.invalidate()
        self.released()
        self.assertEqual(self.h.parts, {})

    def touch(self):
        self.h.catalog()
        self.h.touch('a', '1000', 5000)

    def test_touch_puts_the_row_first_at_once(self):
        self.h.catalog()
        rev = self.h.revision()
        self.touch()
        first = self.h.catalog()[0]
        self.assertEqual((first['id'], first['updated']), ('1000', 5000))
        self.assertEqual(self.h.revision(), rev + 1)
        self.assertEqual(self.calls(), (1, 1))
        self.assertEqual(self.h.parts['a']['items'][0]['updated'], 1000)
        self.assertEqual(self.a.rows[0]['updated'], 1000)

    def test_a_touch_stays_until_the_agent_catches_up(self):
        self.touch()
        self.h.refresh_once()
        self.assertEqual(self.h.catalog()[0]['updated'], 5000)
        self.a.rows[0]['updated'] = 6000
        self.h.refresh_once()
        self.assertEqual(self.h.catalog()[0]['updated'], 6000)
        self.assertFalse(self.h.touched)

    def test_a_touch_ends_after_touch_keep(self):
        self.touch()
        self.h.touched['a', '1000'] = (5000, time.monotonic() - 1)
        self.h.refresh_once()
        self.assertEqual(self.h.catalog()[-1]['updated'], 1000)
        self.assertFalse(self.h.touched)

    def test_touch_of_an_unknown_row_moves_nothing(self):
        rows = self.h.catalog()
        rev = self.h.revision()
        self.h.touch('x', '没有的')
        self.assertEqual(self.h.catalog(), rows)
        self.assertEqual(self.h.revision(), rev)
        self.assertIn(('x', '没有的'), self.h.touched)

    def test_revision_moves_only_when_the_list_changed(self):
        self.h.catalog()
        rev = self.h.revision()
        self.h.refresh_once()
        self.assertEqual(self.h.revision(), rev)
        for key, value in [('updated', 9000), ('title', 'changed'), ('status', 'waiting'),
                           ('children', [dict(updated=1, status='running')])]:
            with self.subTest(key=key):
                self.a.rows[0][key] = value
                self.h.refresh_once()
                rev += 1
                self.assertEqual(self.h.revision(), rev)

    def test_revision_stays_when_a_row_only_gets_a_newer_time_in_place(self):
        self.h.catalog()
        rev = self.h.revision()
        self.a.rows[1]['updated'] = 3500  # already the first row: a running turn's record being written
        self.h.refresh_once()
        self.assertEqual(self.h.catalog()[0]['updated'], 3500)
        self.assertEqual(self.h.revision(), rev)
        self.a.rows[0]['updated'] = 2500  # the last row passes the middle one: the order changed
        self.h.refresh_once()
        self.assertEqual(self.h.revision(), rev + 1)

    def test_refresh_once_leaves_a_slow_agent_to_its_ttl(self):
        self.slow_load()
        self.h.refresh_once()
        self.assertEqual(self.calls(), (2, 1))
        self.due('b')
        self.block()
        start = time.monotonic()
        self.h.refresh_once()
        self.assertLess(time.monotonic() - start, 0.5)
        self.released()

    def test_the_refresher_works_only_while_a_list_is_watched(self):
        with patch.object(self.h, '_load', return_value=([], [])):
            for method, args, expected in [('revision', (), False), ('revision', (True,), True),
                                           ('catalog', (), False), ('conversations', (), True)]:
                with self.subTest(method=method, args=args):
                    self.h.last_asked = 0.0
                    getattr(self.h, method)(*args)
                    self.assertEqual(self.h._refresh_due(), expected)

    def test_no_thread_unless_asked(self):
        self.assertIsNone(self.h.refresher)
        other = History(refresh=True)
        try:
            self.assertEqual(other.refresher.name, 'remote-list-refresh')
            self.assertTrue(other.refresher.is_alive())
        finally:
            other.stop_refreshing(timeout=3)
        self.assertFalse(other.refresher.is_alive())

    def test_an_invalidate_during_a_partial_read_still_returns_every_agent(self):
        self.h.catalog()
        self.due('a')
        self.a.started.clear()
        self.a.gate = threading.Event()
        with ThreadPoolExecutor(max_workers=1) as pool:
            result = pool.submit(self.h.catalog)
            try:
                self.assertTrue(self.a.started.wait(1))
                self.h.invalidate()
            finally:
                self.a.gate.set()
            rows = result.result(timeout=3)
        self.assertEqual({r['app'] for r in rows}, {'a', 'b'})
        self.assertEqual(self.calls(), (3, 2))
        self.assertNotEqual(self.h.catalog_cache[0], 0)

    def test_the_refresher_rests_after_a_costly_read(self):
        self.h.catalog()
        self.h.parts['a']['took'] = 5.0
        self.h.parts['b']['took'] = 0.0
        self.h.refresh_once()
        self.assertEqual(self.calls(), (1, 2))
        self.h.parts['a']['at'] -= 101
        self.h.refresh_once()
        self.assertEqual(self.calls(), (2, 3))
        self.h.parts['a']['took'] = 5.0
        self.due('a')
        self.h.catalog()
        self.assertEqual(self.calls(), (3, 3))

    def test_refresh_once_reads_a_slow_agent_that_has_no_part(self):
        self.slow_load()
        self.h.invalidate()
        with patch.object(self.h, '_read_soon', wraps=self.h._read_soon) as background:
            self.h.refresh_once()
        background.assert_not_called()
        self.assertEqual(self.calls(), (2, 2))
        self.assertEqual({r['app'] for r in self.h.catalog_cache[1]}, {'a', 'b'})
        self.assertNotIn('b', self.h.reading)


class RouteTests(unittest.TestCase):
    def test_activity_target_table(self):
        cases = [('/api/chat/send', {'id': ' c '}, remote.agent_legacy.DEFAULT_APP),
                 ('/api/chat/send', {'id': 'c', 'app': 'a'}, 'a')]
        for route, app in [('agents/antigravity/send', 'antigravity'), ('agents/claude/steer', 'claude'),
                           ('codex/send', 'codex'), ('deepseek/send', 'deepseek'), ('claude/steer', 'claude'),
                           ('agents/codex/stop', None), ('agents/codex/state', None), ('chat/check', None),
                           ('chat/new', None), ('voice/send', None), ('agents//send', None)]:
            cases.append(('/api/' + route, {'id': 'c'}, app))
        cases.extend(('/api/chat/send', body, None) for body in [{}, {'id': 1}, {'id': '  '}])
        for path, body, app in cases:
            with self.subTest(path=path, body=body):
                self.assertEqual(remote._activity_target(path, body), (app, 'c') if app else None)

    def handler(self):
        h = object.__new__(remote.Handler)
        h.server = SimpleNamespace(history=History(), desktop=None, machine={'voice': False},
                                   cfg={'token': 'secret', 'bind': '127.0.0.1'})
        h.headers = {}
        h._touch_target = ('codex', 'c')
        return h

    def test_a_send_that_went_through_touches_before_the_answer(self):
        h = self.handler()
        calls = []
        h.server.history.touch = lambda *args: calls.append(args)
        h._send = lambda *args: calls.append('send')
        h._json({'ok': True})
        h._json({'ok': True})
        self.assertEqual(calls, [('codex', 'c'), 'send', 'send'])

    def test_a_refused_send_touches_nothing(self):
        for body, code in [({'ok': False, 'error': 'x'}, 400), ({'ok': False}, 200), ({'error': 'x'}, 200)]:
            with self.subTest(body=body):
                h = self.handler()
                h._send = Mock()
                h.server.history.touch = Mock()
                h._json(body, code)
                h.server.history.touch.assert_not_called()
                self.assertIsNone(h._touch_target)

    def test_status_carries_the_list_revision(self):
        h = self.handler()
        history = h.server.history
        history.invalidate()
        sent = []
        h._send = lambda code, body, *args: sent.append((code, json.loads(body)))
        for watching in (False, True, None):
            with self.subTest(watching=watching):
                if watching is None:
                    del h.server.history
                h.path = '/api/status?t=secret' + ('&list=1' if watching else '')
                h.do_GET()
                code, body = sent[-1]
                self.assertEqual(code, 200)
                self.assertIs(type(body['list_revision']), int)
                self.assertEqual(body['list_revision'], 0 if watching is None else history.revision())
                if watching is not None:
                    self.assertEqual(history._refresh_due(), watching)

    def test_the_project_tree_counts_as_watching(self):
        real = History()
        stand_in = SimpleNamespace(catalog=lambda: [], ungrouped=lambda: [])
        for history in (real, stand_in):
            with self.subTest(real=history is real):
                h = self.handler()
                h.server.history = history
                h.path = '/api/chat/projects?t=secret'
                h._send = Mock()
                with patch('agents.registry.load', return_value=[]), patch.object(
                        remote.chat_projects, 'tree', return_value={'apps': [], 'now': 0}):
                    h.do_GET()
                self.assertEqual(h._send.call_args.args[0], 200)
                if history is real:
                    self.assertTrue(real._refresh_due())
