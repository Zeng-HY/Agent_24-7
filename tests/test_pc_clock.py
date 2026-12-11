"""11-27: this computer's clock runs slow (Windows' time service is off), so the relay's own clock is the one that
counts. Every answer the relay sends carries a Date header; pc_clock keeps the median of the newest ones as the
offset, ignores anything under three seconds, and moves only when it changes by more than two.

12-11: only the relay's answers. The session that talks to the relay also forwards each phone request to this
computer's own service, and that answer's Date is this computer's own clock.

Nothing here talks to the relay or the network beyond made-up aiohttp servers on 127.0.0.1.
"""

from __future__ import annotations

import asyncio
import sys
import tempfile
import time
import unittest
from email.utils import formatdate
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from aiohttp import ClientSession, ClientTimeout, TraceConfig, web
from yarl import URL

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import pc_clock  # noqa: E402
import relay_agent  # noqa: E402
from relay_identity import Identity  # noqa: E402
from relay_service import Service  # noqa: E402

NOW = 1_000_000.0  # this computer's made-up time (Unix seconds)
SLOW = 46.0        # how far behind the relay it is on 11-27
STARTED, ENDED = 1767323050, 1767323110
RELAY = "https://relay.test"     # the relay this computer is bound to (made up)
LOCAL = "http://127.0.0.1:8765"  # this computer's own service, where the relay's requests are forwarded


def answered(url, seconds_ahead: float) -> SimpleNamespace:
    """What aiohttp hands on_request_end: the URL asked and an answer whose Date is [seconds_ahead] past NOW."""
    response = SimpleNamespace(headers={"Date": formatdate(NOW + seconds_ahead, usegmt=True)})
    return SimpleNamespace(url=URL(url) if isinstance(url, str) and url else url, response=response)


def offset_by(seconds: float, log=None) -> pc_clock.Clock:
    """The state a run is in after the answers say the relay is [seconds] ahead (negative: behind)."""
    clock = pc_clock.reset(clock=lambda: NOW, log=log)
    clock.add(NOW + seconds, NOW)
    return clock


class OffsetTests(unittest.TestCase):
    def tearDown(self) -> None:
        pc_clock.reset()

    def test_no_sample_is_no_offset(self):
        pc_clock.reset(clock=lambda: NOW)
        self.assertEqual(pc_clock.offset(), 0)
        self.assertEqual(pc_clock.to_true_seconds(STARTED), STARTED)
        self.assertEqual(pc_clock.to_true_ms(STARTED * 1000), STARTED * 1000)

    def test_the_median_of_the_newest_samples(self):
        clock = pc_clock.reset(clock=lambda: NOW)
        for value in (40.2, 46.4, 46.1, 45.9, 100.0):  # one answer on a slow link is no reason to move the clock
            clock.add(NOW + value, NOW)
        self.assertAlmostEqual(clock.offset, 46.1, delta=0.01)

    def test_under_three_seconds_is_no_offset(self):
        clock = pc_clock.reset(clock=lambda: NOW)
        for value in (1.0, 2.0, 2.5):
            clock.add(NOW + value, NOW)
        self.assertEqual(clock.offset, 0)

    def test_the_offset_moves_only_by_more_than_two_seconds(self):
        clock = offset_by(SLOW)
        self.assertEqual(clock.offset, SLOW)
        clock.drop_samples()  # the samples below are the newest ones; the published offset stays
        for _ in range(5):
            clock.add(NOW + 47.5, NOW)
        self.assertEqual(clock.offset, SLOW)  # 1.5 s further: not worth a change
        clock.drop_samples()
        for _ in range(5):
            clock.add(NOW + 48.5, NOW)
        self.assertAlmostEqual(clock.offset, 48.5, delta=0.01)  # 2.5 s further: it moves

    def test_a_drift_back_inside_the_dead_zone_stops_the_correction(self):
        clock = offset_by(SLOW)
        clock.drop_samples()
        for _ in range(3):
            clock.add(NOW + 0.5, NOW)
        self.assertEqual(clock.offset, 0)

    def test_one_line_per_change_and_only_numbers(self):
        lines = []
        clock = offset_by(SLOW, log=lines.append)
        self.assertEqual(lines, ["时钟：这台电脑比中转慢 46 秒，发给手机的时间已校正"])
        for _ in range(5):
            clock.add(NOW + SLOW, NOW)
        self.assertEqual(len(lines), 1)
        clock.drop_samples()
        clock.add(NOW - 30.0, NOW)
        self.assertEqual(lines[-1], "时钟：这台电脑比中转快 30 秒，发给手机的时间已校正")
        clock.drop_samples()
        clock.add(NOW + 0.2, NOW)
        self.assertEqual(lines[-1], "时钟：和中转的时间对上了，不再校正")

    def test_a_log_that_raises_does_not_stop_the_clock(self):
        def broken(_text):
            raise OSError("no log today")

        clock = offset_by(SLOW, log=broken)
        self.assertEqual(clock.offset, SLOW)

    def test_zero_empty_and_other_values_are_left_alone(self):
        offset_by(SLOW)
        self.assertEqual(pc_clock.to_true_seconds(0), 0)
        self.assertEqual(pc_clock.to_true_seconds(None), None)
        self.assertEqual(pc_clock.to_true_seconds(""), "")
        self.assertEqual(pc_clock.to_true_seconds(str(STARTED)), str(STARTED))
        self.assertEqual(pc_clock.to_true_ms(0), 0)
        self.assertEqual(pc_clock.to_true_ms(None), None)

    def test_a_start_and_an_end_keep_their_difference(self):
        offset_by(SLOW)
        self.assertEqual(pc_clock.to_true_seconds(STARTED), STARTED + 46)
        self.assertEqual(pc_clock.to_true_seconds(ENDED), ENDED + 46)
        self.assertEqual(pc_clock.to_true_seconds(ENDED) - pc_clock.to_true_seconds(STARTED), ENDED - STARTED)
        self.assertEqual(pc_clock.to_true_ms(STARTED * 1000), (STARTED + 46) * 1000)
        self.assertEqual(pc_clock.to_true_ms(ENDED * 1000) - pc_clock.to_true_ms(STARTED * 1000),
                         (ENDED - STARTED) * 1000)


class DateHeaderTests(unittest.IsolatedAsyncioTestCase):
    def tearDown(self) -> None:
        pc_clock.reset()

    async def test_the_handler_reads_the_date_header(self):
        pc_clock.reset(clock=lambda: NOW)
        await pc_clock.relay_hook(RELAY)(None, None, answered(RELAY + "/tunnel/connect", SLOW))
        self.assertAlmostEqual(pc_clock.offset(), SLOW, delta=1.0)

    async def test_an_answer_without_a_date_header_is_no_sample(self):
        pc_clock.reset(clock=lambda: NOW)
        hook = pc_clock.relay_hook(RELAY)
        for headers in ({}, {"Date": "not a date"}, {"Date": ""}, None):
            response = SimpleNamespace(headers=headers) if headers is not None else SimpleNamespace()
            await hook(None, None, SimpleNamespace(url=URL(RELAY + "/tunnel/connect"), response=response))
        self.assertEqual(pc_clock.offset(), 0)
        self.assertEqual(len(pc_clock.clock()._samples), 0)

    async def test_only_the_relays_answers_are_samples(self):
        """One phone request is the relay's stream handshake, then this computer's own service answering it. Its Date
        is this computer's clock; counted as well, the median of the 15 turned over with every sample (12-11)."""
        lines = []
        pc_clock.reset(clock=lambda: NOW, log=lines.append)
        hook = pc_clock.relay_hook(RELAY)
        await hook(None, None, answered(RELAY + "/tunnel/connect", 9))
        for _ in range(20):
            await hook(None, None, answered(RELAY + "/tunnel/stream/" + "0" * 32, 9))
            await hook(None, None, answered(LOCAL + "/api/chats", 0))
        self.assertEqual(lines, ["时钟：这台电脑比中转慢 9 秒，发给手机的时间已校正"])
        self.assertEqual(list(pc_clock.clock()._samples), [9.0] * pc_clock.SAMPLES)
        self.assertEqual(pc_clock.offset(), 9.0)

    async def test_the_relay_is_its_scheme_host_and_port(self):
        for url in ("https://RELAY.test/tunnel/connect", "https://relay.test:443/tunnel/stream/x",
                    "wss://relay.test/tunnel/connect"):
            pc_clock.reset(clock=lambda: NOW)
            await pc_clock.relay_hook(RELAY)(None, None, answered(url, SLOW))
            self.assertEqual(pc_clock.offset(), SLOW, url)
        for url in ("http://relay.test/tunnel/connect", "https://relay.test:8443/tunnel/connect",
                    "https://other.test/tunnel/connect", LOCAL + "/api/chats", "", None):
            pc_clock.reset(clock=lambda: NOW)
            await pc_clock.relay_hook(RELAY)(None, None, answered(url, SLOW))
            self.assertEqual(pc_clock.offset(), 0, url)

    async def test_a_real_answer_through_the_session_the_agent_uses(self):
        """The same TraceConfig signature relay_agent builds, against a real aiohttp server whose Date is 46 s ahead."""
        calls = []

        async def answer(_request):
            calls.append(1)
            return web.Response(text="ok", headers={"Date": formatdate(NOW + SLOW, usegmt=True)})

        app = web.Application()
        app.router.add_get("/tunnel/connect", answer)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        port = site._server.sockets[0].getsockname()[1]
        pc_clock.reset(clock=lambda: NOW)
        trace = TraceConfig()
        trace.on_request_end.append(pc_clock.relay_hook(f"http://127.0.0.1:{port}"))
        try:
            async with ClientSession(timeout=ClientTimeout(total=10), trace_configs=[trace]) as client:
                async with client.get(f"http://127.0.0.1:{port}/tunnel/connect") as response:
                    await response.read()
        finally:
            await runner.cleanup()
        self.assertTrue(calls)
        self.assertAlmostEqual(pc_clock.offset(), SLOW, delta=1.0)

    def test_the_device_agent_builds_a_session_with_the_hook(self):
        seen = {}

        class FakeSession:
            def __init__(self, *args, **kwargs):
                seen.update(kwargs)

            async def __aenter__(self):
                return self

            async def __aexit__(self, *exc):
                return False

            def ws_connect(self, *args, **kwargs):
                raise OSError("no relay here")

        agent = relay_agent.Agent("http://relay.test", "k" * 43, 1, "local", test_http=True)

        async def run():
            with mock.patch.object(relay_agent, "ClientSession", FakeSession), \
                    mock.patch.object(relay_agent.asyncio, "sleep", side_effect=asyncio.CancelledError):
                await agent.run()

        with self.assertRaises(asyncio.CancelledError):
            asyncio.run(run())
        hooks = list(seen["trace_configs"][0].on_request_end)
        self.assertEqual(len(hooks), 1)
        pc_clock.reset(clock=lambda: NOW)
        asyncio.run(hooks[0](None, None, answered("http://127.0.0.1:1/api/chats", SLOW)))
        self.assertEqual(pc_clock.offset(), 0)  # the agent's local service (port 1) is not the relay
        asyncio.run(hooks[0](None, None, answered("http://relay.test/tunnel/connect", SLOW)))
        self.assertAlmostEqual(pc_clock.offset(), SLOW, delta=1.0)


async def wait_until(predicate, timeout=8):
    deadline = asyncio.get_running_loop().time() + timeout
    while asyncio.get_running_loop().time() < deadline:
        if predicate():
            return True
        await asyncio.sleep(0.05)
    return predicate()


class RelayAndLocalAnswersTests(unittest.IsolatedAsyncioTestCase):
    """Both kinds of answer on one connection, as on 12-11: a real relay whose clock is AHEAD seconds ahead, the
    device agent, and a local service on this computer's own clock. Before the fix the samples alternated about +9
    and about 0, and twelve phone requests wrote ten 「时钟：」 lines."""

    AHEAD = 9.5

    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.runners, self.runs, self.lines = [], [], []
        pc_clock.reset(log=self.lines.append)  # this computer's real clock
        store = Identity(Path(self.tmp.name) / "state.sqlite3")
        self.service = Service("https://relay.test", store, SimpleNamespace(send=lambda *args: None))

        async def relay_clock(_request, response):
            response.headers["Date"] = formatdate(time.time() + self.AHEAD, usegmt=True)

        self.service.app.on_response_prepare.append(relay_clock)  # every relay answer, websocket handshakes too
        runner = web.AppRunner(self.service.app, access_log=None)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        self.runners.append(runner)
        port = site._server.sockets[0].getsockname()[1]
        origin = "http://127.0.0.1:" + str(port)
        self.service.origin, self.service.authority = origin, "127.0.0.1:" + str(port)
        await asyncio.to_thread(store.register, "alice", "password-for-alice", store.grant("invite"))
        token = await asyncio.to_thread(store.login, "alice", "password-for-alice")
        key = "a" * 43
        self.device = store.approve(token, store.start_authorization(key, "alice"))

        async def ok(_request):
            return web.Response(text="ok")  # aiohttp's own Date: this computer's clock

        app = web.Application()
        app.router.add_get("/ok", ok)
        backend = web.AppRunner(app, access_log=None)
        await backend.setup()
        bsite = web.TCPSite(backend, "127.0.0.1", 0)
        await bsite.start()
        self.runners.append(backend)
        agent = relay_agent.Agent(origin, key, bsite._server.sockets[0].getsockname()[1], "local", test_http=True)
        self.runs.append(asyncio.create_task(agent.run()))
        self.assertTrue(await wait_until(lambda: self.device in self.service.hub.connections))

    async def asyncTearDown(self):
        for task in self.runs:
            task.cancel()
        await asyncio.gather(*self.runs, return_exceptions=True)
        for runner in reversed(self.runners):
            await runner.cleanup()
        self.tmp.cleanup()
        pc_clock.reset()

    async def test_phone_requests_through_the_relay_write_one_line(self):
        for _ in range(12):
            chunks = self.service.hub.fetch(self.device, "/ok")
            body = b""
            try:
                async for chunk in chunks:
                    body += chunk
            finally:
                await chunks.aclose()
            self.assertEqual(body, b"ok")
        samples = list(pc_clock.clock()._samples)
        self.assertGreaterEqual(len(samples), 13)  # the connect handshake and one stream handshake per request
        self.assertTrue(all(abs(sample - self.AHEAD) < 1.5 for sample in samples), samples)
        self.assertAlmostEqual(pc_clock.offset(), self.AHEAD, delta=1.5)
        self.assertEqual(len(self.lines), 1, self.lines)
        self.assertTrue(self.lines[0].startswith("时钟：这台电脑比中转慢 "), self.lines)


if __name__ == "__main__":
    unittest.main()
