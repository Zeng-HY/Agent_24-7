import asyncio
import tempfile
import unittest
from pathlib import Path

import pytest
from aiohttp import ClientSession, ClientTimeout, web
from aiohttp.test_utils import TestServer

import relay_agent
import relay_transport
from relay_identity import Identity
from relay_service import COOKIE, Service
from relay_transport import STATIC_CACHE, static_cache


@pytest.mark.parametrize('target', ['/theme.js?v=0.27.0', '/katex/katex.min.css?v=1'])
def test_marked_static_asset(target):
    assert static_cache('GET', target, 200, STATIC_CACHE) == STATIC_CACHE


@pytest.mark.parametrize('override', [
    {'method': 'POST'},
    *[{'status': status} for status in (206, 304, 404)],
    *[{'pc_value': value} for value in ('', 'no-store', 'public, max-age=86400', STATIC_CACHE + ' ')],
    *[{'target': path} for path in ('/api/chats?v=1', '/icon.png?v=1', '/theme.js', '/theme.js?v=')],
])
def test_default_no_store(override):
    inputs = dict(method='GET', target='/theme.js?v=1', status=200, pc_value=STATIC_CACHE)
    inputs.update(override)
    assert static_cache(**inputs) == 'no-store'


def test_agent_shares_header_allowlist():
    assert relay_agent.RESPONSE_HEADERS is relay_transport.RESPONSE_HEADERS
    assert 'cache-control' in relay_agent.RESPONSE_HEADERS


class TunnelCacheTests(unittest.IsolatedAsyncioTestCase):
    async def test_phone_cache_header(self):
        folder = self.enterContext(tempfile.TemporaryDirectory())
        store = Identity(Path(folder) / 'state.sqlite3')
        store.register('tester', 'password-for-tester', store.grant('invite'))
        token = store.login('tester', 'password-for-tester')
        key = 'a' * 43
        device = store.approve(token, store.start_authorization(key, 'test PC'))
        service = Service('https://relay.test', store, None)
        relay = await self.enterAsyncContext(TestServer(service.app))
        service.origin = str(relay.make_url('/')).rstrip('/')
        service.authority = relay.make_url('/').raw_authority
        upstream_headers = {}

        async def backend(request):
            if request.path == '/':
                return web.Response(text='<html><head></head></html>', content_type='text/html',
                                    headers=upstream_headers)
            return web.Response(text='test asset', headers=upstream_headers)

        app = web.Application()
        app.router.add_get('/{path:.*}', backend)
        pc = await self.enterAsyncContext(TestServer(app))
        client = await self.enterAsyncContext(ClientSession(timeout=ClientTimeout(total=20)))
        agent = relay_agent.Agent(service.origin, key, pc.port, 'local-test', test_http=True)
        task = asyncio.create_task(agent.run())
        try:
            for _ in range(50):
                if device in service.hub.connections:
                    break
                await asyncio.sleep(.05)
            self.assertIn(device, service.hub.connections)
            asset = '/theme.js?v=1'
            for path, headers, expected in [
                (asset, {'Cache-Control': STATIC_CACHE}, STATIC_CACHE),
                (asset, {'cache-control': STATIC_CACHE}, STATIC_CACHE),
                ('/api/status', {'Cache-Control': STATIC_CACHE}, 'no-store'),
                (asset, {}, 'no-store'),
                (asset, {'Cache-Control': 'no-store'}, 'no-store'),
                ('/', {'Cache-Control': STATIC_CACHE}, 'no-store'),
            ]:
                with self.subTest(path=path, headers=headers):
                    upstream_headers.clear()
                    upstream_headers.update(headers)
                    url = service.origin + '/d/' + device + path
                    async with client.get(url, headers={'Cookie': COOKIE + '=' + token}) as response:
                        self.assertEqual(response.status, 200)
                        self.assertEqual(response.headers['X-Agent-Remote-Transport'], 'wss')
                        self.assertEqual(response.headers.getall('Cache-Control'), [expected])
                        await response.read()
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
