"""遥应's own notifications through Apple (relay_push.py, 10-26): the provider token, the request Apple gets, the
phones' registry behind the sign-in, and a computer's event read through its tunnel and sent to its account's phone
only. Apple is never asked: a fake sender takes what would go, and httpx's MockTransport answers for Apple."""
import asyncio
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock

from aiohttp import web, ClientSession, ClientTimeout, WSMsgType, WSServerHandshakeError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import relay_push  # noqa: E402
from relay_agent import Agent  # noqa: E402
from relay_identity import Identity  # noqa: E402
from relay_service import Service, COOKIE  # noqa: E402

try:
    import httpx
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
except ImportError:  # the relay's own requirements: pip install -r requirements-relay.txt
    httpx = None

PHONE = 'ab' * 32   # an APNs device token as the app sends it: 64 hex characters
OTHER = 'cd' * 32
ANDROID = 'f1' * 32  # an Android phone's fingerprint (sha256 of its own secret, design-2 1.1)
SECRET = 'b7' * 32  # the Android app's own 32 random bytes (64 hex characters, design-2 1.1)


def unb64(text):
    return base64.urlsafe_b64decode(text + '=' * (-len(text) % 4))


def new_key():
    key = ec.generate_private_key(ec.SECP256R1())
    return key, key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())


class FakeSender:
    """Takes what would go to Apple and answers as Apple would ([answers], in turn; 200 when they run out)."""
    def __init__(self, *answers):
        self.sent, self.answers = [], list(answers)

    async def send(self, environment, token, payload, collapse, expires, push_type='alert', priority=10, topic=None):
        self.sent.append({'environment': environment, 'token': token, 'payload': payload, 'collapse': collapse, 'expires': expires,
                          'push_type': push_type, 'priority': priority, 'topic': topic})
        return self.answers.pop(0) if self.answers else (200, '')

    async def close(self):
        pass


@unittest.skipIf(httpx is None, 'needs httpx, h2 and cryptography (requirements-relay.txt)')
class AppleTests(unittest.IsolatedAsyncioTestCase):
    def test_the_provider_token_is_es256_with_the_key_id_and_the_team(self):
        key, _ = new_key()
        token = relay_push.provider_token(key, 'KEY1234567', 'CPSVJ7235A', 1_800_000_000)
        head, claims, signature = token.split('.')
        self.assertEqual(json.loads(unb64(head)), {'alg': 'ES256', 'kid': 'KEY1234567'})
        self.assertEqual(json.loads(unb64(claims)), {'iss': 'CPSVJ7235A', 'iat': 1_800_000_000})
        raw = unb64(signature)
        self.assertEqual(len(raw), 64)  # r and s, 32 bytes each, as JWT wants (not DER)
        der = encode_dss_signature(int.from_bytes(raw[:32], 'big'), int.from_bytes(raw[32:], 'big'))
        key.public_key().verify(der, f'{head}.{claims}'.encode(), ec.ECDSA(hashes.SHA256()))  # raises when wrong

    async def test_one_post_per_phone_with_the_headers_apple_wants(self):
        _, pem = new_key()
        now = [1_800_000_000.0]
        seen = []

        def apple(request):
            seen.append(request)
            return httpx.Response(200)

        apns = relay_push.Apns(pem, 'KEY1234567', 'CPSVJ7235A', clock=lambda: now[0], transport=httpx.MockTransport(apple))
        payload = {'aps': {'alert': {'title': 'Codex · 家里电脑', 'body': '有个对话好了'}}, 'teleply': {'d': 'a' * 32, 'a': 'codex', 'c': 'x'}}
        self.assertEqual(await apns.send('production', PHONE, payload, 'thread1', now[0] + 86400), (200, ''))
        request = seen[0]
        self.assertEqual(str(request.url), f'https://api.push.apple.com/3/device/{PHONE}')
        self.assertEqual({k: request.headers[k] for k in ('apns-topic', 'apns-push-type', 'apns-priority', 'apns-expiration', 'apns-collapse-id')},
                         {'apns-topic': 'com.pocketagentdesk.teleply', 'apns-push-type': 'alert', 'apns-priority': '10',
                          'apns-expiration': str(int(now[0] + 86400)), 'apns-collapse-id': 'thread1'})
        self.assertTrue(request.headers['authorization'].startswith('bearer '))
        self.assertEqual(json.loads(request.content), payload)
        first = request.headers['authorization']
        await apns.send('development', PHONE, payload, '', now[0])
        self.assertEqual(seen[1].url.host, 'api.sandbox.push.apple.com')
        self.assertNotIn('apns-collapse-id', seen[1].headers)  # a test push replaces nothing
        self.assertEqual(seen[1].headers['authorization'], first)  # within 50 minutes the same token
        now[0] += relay_push.TOKEN_AGE
        await apns.send('production', PHONE, payload, 't', now[0])
        self.assertNotEqual(seen[2].headers['authorization'], first)
        await apns.close()

    async def test_an_island_post_carries_the_live_activity_topic_and_its_priority(self):
        _, pem = new_key()
        now = [1_800_000_000.0]
        seen = []

        def apple(request):
            seen.append(request)
            return httpx.Response(200)

        apns = relay_push.Apns(pem, 'KEY1234567', 'CPSVJ7235A', clock=lambda: now[0], transport=httpx.MockTransport(apple))
        payload = {'aps': {'timestamp': int(now[0]), 'event': 'update', 'content-state': {'state': 'working', 'since': int(now[0]),
                                                                                          'turn': int(now[0])}}}
        self.assertEqual(await apns.send('production', PHONE, payload, '', now[0] + 600, push_type='liveactivity',
                                         priority=5, topic=relay_push.ISLAND_TOPIC), (200, ''))
        headers = seen[0].headers
        self.assertEqual((headers['apns-topic'], headers['apns-push-type'], headers['apns-priority'], headers['apns-expiration']),
                         ('com.pocketagentdesk.teleply.push-type.liveactivity', 'liveactivity', '5', str(int(now[0] + 600))))
        self.assertEqual(json.loads(seen[0].content), payload)
        await apns.close()

    async def test_a_stale_provider_token_is_made_again_once_and_reasons_come_back(self):
        _, pem = new_key()
        answers = [httpx.Response(403, json={'reason': 'ExpiredProviderToken'}), httpx.Response(200),
                   httpx.Response(410, json={'reason': 'Unregistered', 'timestamp': 1}), httpx.Response(500, text='busy')]
        seen = []

        def apple(request):
            seen.append(request.headers['authorization'])
            return answers.pop(0)

        apns = relay_push.Apns(pem, 'KEY1234567', 'CPSVJ7235A', transport=httpx.MockTransport(apple))
        self.assertEqual(await apns.send('production', PHONE, {}, 'c', 0), (200, ''))
        self.assertNotEqual(seen[0], seen[1])
        self.assertEqual(await apns.send('production', PHONE, {}, 'c', 0), (410, 'Unregistered'))
        self.assertEqual(await apns.send('production', PHONE, {}, 'c', 0), (500, ''))
        await apns.close()

    async def test_settings_from_the_servers_file_or_push_stays_off(self):
        self.assertIsNone(relay_push.from_env({}))
        pem = new_key()[1]
        env = {'AR_APNS_KEY': base64.b64encode(pem).decode(), 'AR_APNS_KEY_ID': 'KEY1234567', 'AR_APNS_TEAM_ID': 'CPSVJ7235A'}
        sender = relay_push.from_env(env)  # as configure-push.py writes push.env
        self.assertEqual((sender.topic, sender.key_id, sender.team_id), ('com.pocketagentdesk.teleply', 'KEY1234567', 'CPSVJ7235A'))
        await sender.close()
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'apns.p8'
            path.write_bytes(pem)
            files = {'AR_APNS_KEY_FILE': str(path), 'AR_APNS_KEY_ID': 'KEY1234567', 'AR_APNS_TEAM_ID': 'CPSVJ7235A', 'AR_APNS_TOPIC': 'x.y'}
            sender = relay_push.from_env(files)
            self.assertEqual(sender.topic, 'x.y')
            await sender.close()
            with self.assertLogs('relay.push', 'WARNING') as logged:
                self.assertIsNone(relay_push.from_env({**files, 'AR_APNS_KEY_FILE': str(Path(tmp) / 'missing.p8')}))
                self.assertIsNone(relay_push.from_env({**env, 'AR_APNS_KEY': 'not base64!'}))
            self.assertIn('push off', logged.output[0])
            self.assertNotIn(env['AR_APNS_KEY'][:20], ''.join(logged.output))


class RelayTests(unittest.IsolatedAsyncioTestCase):
    """The relay as it runs: two accounts, each with a computer connected through relay_agent to a small backend that
    stands in for remote.py and serves /api/notify/push from a queue."""

    sender = None

    async def start(self, app):
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        site = web.TCPSite(runner, '127.0.0.1', 0)
        await site.start()
        self.runners.append(runner)
        return site._server.sockets[0].getsockname()[1]

    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.runners, self.tasks = [], []
        self.store = Identity(Path(self.tmp.name) / 'state.sqlite3')
        self.service = Service('https://relay.test', self.store, mailer=type('Mail', (), {'ready': False})(), sender=self.sender)
        port = await self.start(self.service.app)
        self.origin = 'http://127.0.0.1:' + str(port)
        self.service.origin, self.service.authority = self.origin, '127.0.0.1:' + str(port)
        self.client = ClientSession(timeout=ClientTimeout(total=20))
        self.tokens, self.devices, self.events, self.asked = [], [], [], [[], []]
        for index, name in enumerate(('alice', 'bob')):
            await asyncio.to_thread(self.store.register, name, 'password-for-' + name, self.store.grant('invite'))
            token = await asyncio.to_thread(self.store.login, name, 'password-for-' + name)
            self.tokens.append(token)
            key = ('a' if index == 0 else 'b') * 43
            self.devices.append(self.store.approve(token, self.store.start_authorization(key, name + '的电脑')))
            events = asyncio.Queue()
            self.events.append(events)

            async def backend(req, i=index, events=events):
                if req.cookies.get('lbr') != 'local-' + str(i):
                    return web.Response(status=401)
                if req.path != '/api/notify/push':
                    return web.Response(status=404)
                self.asked[i].append(req.query.get('since'))
                stream = web.StreamResponse(headers={'Content-Type': 'application/x-ndjson'})
                await stream.prepare(req)
                await stream.write(b'{"event":"open"}\n')
                while req.transport is not None and not req.transport.is_closing():  # until the agent hangs up
                    try:
                        line = await asyncio.wait_for(events.get(), .2)
                    except asyncio.TimeoutError:
                        continue
                    await stream.write(json.dumps(line).encode() + b'\n')
                return stream

            app = web.Application()
            app.router.add_route('*', '/{path:.*}', backend)
            local = await self.start(app)
            agent = Agent(self.origin, key, local, 'local-' + str(index), test_http=True)
            self.tasks.append(asyncio.create_task(agent.run()))
        for _ in range(50):
            if len(self.service.hub.connections) == 2:
                break
            await asyncio.sleep(.05)
        self.assertEqual(len(self.service.hub.connections), 2)

    async def asyncTearDown(self):
        for task in self.tasks:
            task.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)
        await self.client.close()
        for runner in reversed(self.runners):
            await runner.cleanup()
        self.tmp.cleanup()

    async def post(self, action, data, user=0, cookie=True):
        headers = {'Origin': self.origin, **({'Cookie': COOKIE + '=' + self.tokens[user]} if cookie else {})}
        async with self.client.post(self.origin + '/account/push/' + action, json=data, headers=headers) as r:
            return r.status, await r.json()


class WithoutAppleTests(RelayTests):
    async def test_a_server_without_a_key_says_so_and_keeps_nothing(self):
        self.assertEqual(await self.post('state', {'token': PHONE}), (200, {'available': False, 'registered': False, 'phones': 0}))
        status, answer = await self.post('register', {'token': PHONE})
        self.assertEqual((status, answer['code']), (409, 'push_unavailable'))
        self.assertEqual(answer['error'], '服务器还没开通遥应通知')
        self.assertEqual((await self.post('state', {}, cookie=False))[0], 401)

    async def test_an_android_phone_registers_without_an_apns_key(self):
        """design-2 1.1: the relay has no Apple key, yet an Android phone registers, asks its state, unregisters and
        asks for a test; only the test says the phone is not connected (there is no channel yet)."""
        fingerprint = hashlib.sha256(b'a-secret-for-android').hexdigest()
        self.assertEqual(await self.post('register', {'token': fingerprint, 'platform': 'android',
                                                      'environment': 'relay', 'label': 'Pixel 9',
                                                      'version': '1.0.10', 'language': 'zh-Hans'}),
                         (200, {'ok': True}))
        self.assertEqual(await self.post('state', {'token': fingerprint}),
                         (200, {'available': True, 'registered': True, 'phones': 1}))
        status, answer = await self.post('test', {'token': fingerprint})
        self.assertEqual(status, 400)
        self.assertIn('没连着中转', answer['error'])
        self.assertEqual(await self.post('unregister', {'token': fingerprint}), (200, {'ok': True}))
        self.assertEqual(await self.post('state', {'token': fingerprint}),
                         (200, {'available': False, 'registered': False, 'phones': 0}))
        # an iPhone still cannot register on this relay (nothing changed for Apple's way)
        self.assertEqual((await self.post('register', {'token': PHONE}))[1]['code'], 'push_unavailable')


class OldRelayTests(RelayTests):
    """The relay deployed now knows the three legacy assistants only: a newer one's events are dropped quietly."""

    async def test_an_antigravity_event_is_dropped_and_a_mixed_snapshot_keeps_codex(self):
        push = self.service.push
        await push.deliver(self.devices[0], {'id': 'ag-1', 'event': 'message', 'kind': 'running',
                                             'app': 'antigravity', 'chat': 'a-1', 'app_name': 'Antigravity',
                                             'min_protocol': 2})
        with self.store.connect() as db:
            self.assertEqual(db.execute('SELECT count(*) FROM push_events').fetchone()[0], 0)
            self.assertEqual(db.execute('SELECT count(*) FROM push_conversations').fetchone()[0], 0)

        await push.deliver(self.devices[0], {
            'id': 'snap-1', 'event': 'message', 'kind': 'snapshot',
            'items': [
                {'app': 'antigravity', 'chat': 'a-1', 'state': 'working', 'started': 1761629700,
                 'app_name': 'Antigravity', 'app_color': '#4285F4', 'app_icon': 'generic', 'min_protocol': 2},
                {'app': 'codex', 'chat': 'c-1', 'state': 'working', 'started': 1761629700},
            ]})
        with self.store.connect() as db:
            rows = [tuple(row) for row in db.execute('SELECT app, chat FROM push_conversations ORDER BY app')]
        self.assertEqual(rows, [('codex', 'c-1')])


class WithAppleTests(RelayTests):
    def setUp(self):
        self.sender = FakeSender()

    async def until(self, condition, seconds=5.0):
        for _ in range(int(seconds / .05)):
            if condition():
                return True
            await asyncio.sleep(.05)
        return False

    def phones(self):
        with self.store.connect() as db:
            return [dict(r) for r in db.execute('SELECT * FROM push_phones ORDER BY refreshed')]

    async def test_a_phone_is_kept_for_the_account_tried_and_removed(self):
        self.assertEqual((await self.post('register', {'token': PHONE.upper(), 'label': 'iPhone', 'version': '0.5.0'}))[0], 200)
        self.assertEqual(await self.post('state', {'token': PHONE}), (200, {'available': True, 'registered': True, 'phones': 1}))
        self.assertEqual(await self.post('test', {'token': PHONE}), (200, {'ok': True, 'text': '刚推了一条，看看通知'}))
        tried = self.sender.sent[0]
        self.assertEqual((tried['environment'], tried['token'], tried['payload']['aps']['alert']['title']), ('production', PHONE, '遥应'))
        self.assertNotIn('teleply', tried['payload'])
        # the same phone signed in to bob now: it follows the sign-in
        self.assertEqual((await self.post('register', {'token': PHONE}, user=1))[0], 200)
        self.assertFalse((await self.post('state', {'token': PHONE}))[1]['registered'])
        self.assertTrue((await self.post('state', {'token': PHONE}, user=1))[1]['registered'])
        self.assertEqual((await self.post('test', {'token': PHONE}))[0], 400)  # not alice's any more
        self.assertEqual(await self.post('unregister', {'token': PHONE}, user=1), (200, {'ok': True}))
        self.assertEqual(self.phones(), [])

    async def test_what_is_not_a_phones_token_is_turned_away(self):
        for data, words in (({'token': 'not-hex'}, '推送令牌无效'), ({'token': PHONE, 'platform': 'harmony'}, '这种手机还不能收遥应通知'),
                            ({'token': PHONE, 'environment': 'staging'}, '推送环境无效')):
            status, answer = await self.post('register', data)
            self.assertEqual((status, answer['error']), (400, words))
        self.assertEqual(self.phones(), [])

    async def test_an_android_phone_registers_with_the_relay_environment(self):
        """design-2 1.1: an Android phone's environment is 'relay', not an Apple host; the same fingerprint may
        register, ask its state and unregister on a relay that does have an APNs key."""
        self.assertEqual(await self.post('register', {'token': ANDROID, 'platform': 'android',
                                                      'environment': 'relay', 'label': 'Pixel 9',
                                                      'version': '1.0.10'}),
                         (200, {'ok': True}))
        phone = self.phones()[0]
        self.assertEqual((phone['platform'], phone['environment'], phone['label'], phone['language']),
                         ('android', 'relay', 'Pixel 9', 'zh-Hans'))
        self.assertEqual(await self.post('state', {'token': ANDROID}),
                         (200, {'available': True, 'registered': True, 'phones': 1}))
        self.assertEqual((await self.post('register', {'token': ANDROID, 'platform': 'android',
                                                       'environment': 'production'}))[1]['error'], '推送环境无效')
        self.assertEqual(await self.post('unregister', {'token': ANDROID}), (200, {'ok': True}))
        self.assertEqual(self.phones(), [])

    async def test_ten_phones_at_most_and_a_new_password_drops_them(self):
        for n in range(relay_push.PHONES + 1):
            self.service.push.clock = lambda n=n: 1_800_000_000.0 + n
            await self.post('register', {'token': f'{n:064x}'})
        tokens = [p['token'] for p in self.phones()]
        self.assertEqual(len(tokens), relay_push.PHONES)
        self.assertNotIn(f'{0:064x}', tokens)  # the one not seen for longest made way
        await asyncio.to_thread(self.store.change_password, self.tokens[0], 'password-for-alice', 'a-new-password-for-alice')
        self.assertEqual(self.phones(), [])

    async def test_an_event_reaches_the_accounts_phone_once_with_no_conversation_in_it(self):
        await self.post('register', {'token': PHONE})
        self.assertTrue(await self.until(lambda: self.asked[0]))  # the relay listens to alice's computer
        self.assertEqual(self.asked[0][0], relay_push.SINCE)
        self.assertEqual(self.asked[1], [])  # bob has no phone: his computer is not asked
        event = {'id': 'e1', 'event': 'message', 'kind': 'waiting', 'app': 'claude', 'chat': 'chat-1', 'title': '', 'message': ''}
        await self.events[0].put(event)
        self.assertTrue(await self.until(lambda: self.sender.sent))
        sent = self.sender.sent[0]
        fallback = 'Claude · alice的电脑'
        self.assertEqual(sent['payload'], {'aps': {'alert': {'title': fallback, 'subtitle': fallback, 'body': '在等你选'},
                                                   'sound': 'default', 'thread-id': relay_push.notice_thread(self.devices[0]),
                                                   'category': relay_push.NOTICE_CATEGORY},
                                           'teleply': {'d': self.devices[0], 'a': 'claude', 'c': 'chat-1'}})
        self.assertEqual(sent['push_type'], 'alert')
        self.assertEqual(sent['priority'], 10)
        self.assertEqual(sent['collapse'], relay_push.notice_collapse(self.devices[0], 'claude', 'chat-1'))
        self.assertGreater(sent['expires'], 1_000_000_000)
        # the same event again (the relay came back and asked for the last ten minutes), then another kind
        await self.events[0].put(event)
        await self.events[0].put({**event, 'id': 'e2', 'kind': 'done'})
        self.assertTrue(await self.until(lambda: len(self.sender.sent) == 2))
        await asyncio.sleep(.2)
        self.assertEqual([s['payload']['aps']['alert']['body'] for s in self.sender.sent], ['在等你选', '好了'])
        # one sound an account in ten seconds: the done right after the waiting went in silently (user 10-28)
        self.assertNotIn('sound', self.sender.sent[1]['payload']['aps'])
        self.assertEqual(self.sender.sent[1]['payload']['aps']['interruption-level'], 'passive')
        await self.events[0].put({**event, 'id': 'e3', 'kind': 'done'})  # the same again within a minute: held back
        await self.events[0].put({**event, 'id': 'e4', 'app': 'Bad App!'})  # not a valid app id
        self.assertTrue(await self.until(lambda: self.service.push.since.get(self.devices[0]) == 'e4'))
        await asyncio.sleep(.2)
        self.assertEqual(len(self.sender.sent), 2)
        self.assertEqual(self.service.push.since[self.devices[0]], 'e4')

    async def test_a_phone_apple_says_is_gone_is_dropped(self):
        self.sender.answers = [(410, 'Unregistered')]
        await self.post('register', {'token': PHONE})
        self.assertTrue(await self.until(lambda: self.asked[0]))
        await self.events[0].put({'id': 'e1', 'event': 'message', 'kind': 'done', 'app': 'codex', 'chat': 'x'})
        self.assertTrue(await self.until(lambda: not self.phones()))
        with self.assertLogs('relay.push', 'WARNING') as logged:
            self.sender.answers = [(400, 'BadDeviceToken')]
            await self.post('register', {'token': OTHER})
            self.assertEqual((await self.post('test', {'token': OTHER}))[1]['error'], '这部手机的推送令牌已失效，请重新打开遥应通知')
        self.assertNotIn(OTHER, ''.join(logged.output))  # a token shows as the start of its hash
        self.assertEqual(self.phones(), [])

    async def test_a_computer_gone_is_not_listened_to(self):
        await self.post('register', {'token': PHONE})
        self.assertTrue(await self.until(lambda: self.devices[0] in self.service.push.watchers))
        self.tasks[0].cancel()
        await asyncio.gather(self.tasks[0], return_exceptions=True)
        await self.service.hub.disconnect(self.devices[0])
        self.service.push.look()
        self.assertNotIn(self.devices[0], self.service.push.watchers)

    async def test_register_protocol_and_filter_over_http_and_tunnel(self):
        self.assertEqual((await self.post('register', {'token': PHONE}))[0], 200)
        self.assertEqual((await self.post('register', {'token': OTHER, 'protocol': '2'}))[0], 200)
        with self.store.connect() as db:
            rows = dict(db.execute('SELECT token, protocol FROM push_phone_protocol').fetchall())
        self.assertEqual(rows, {PHONE: 1, OTHER: 2})
        self.assertTrue(await self.until(lambda: self.asked[0]))
        await self.events[0].put({
            'id': 'ev-new-1', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 'c1',
            'min_protocol': 2, 'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic',
        })
        self.assertTrue(await self.until(lambda: self.sender.sent))
        await asyncio.sleep(.2)
        self.assertEqual([s['token'] for s in self.sender.sent], [OTHER])
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['subtitle'], '测试助手 · alice的电脑')
        self.assertEqual(self.sender.sent[0]['payload']['teleply'], {
            'd': self.devices[0], 'a': 'testing', 'c': 'c1',
            'n': '测试助手', 'k': '#7C3AED', 'm': 'generic',
        })
        self.assertEqual(await self.post('unregister', {'token': OTHER}), (200, {'ok': True}))
        with self.store.connect() as db:
            remaining = dict(db.execute('SELECT token, protocol FROM push_phone_protocol').fetchall())
        self.assertEqual(remaining, {PHONE: 1})


class AndroidTests(RelayTests):
    """design-2 1.2-1.3: an Android phone's own WebSocket to the relay — the secret, hello, one connection, pings."""

    def setUp(self):
        self.sender = FakeSender()

    async def register_android(self, secret=SECRET, user=0, **extra):
        data = {'token': hashlib.sha256(secret.encode()).hexdigest(), 'platform': 'android',
                'environment': 'relay', 'label': 'Pixel 9', 'version': '1.0.10', 'language': 'zh-Hans'}
        data.update(extra)
        return await self.post('register', data, user=user)

    async def connect(self, secret=SECRET, since=None, **options):
        url = self.origin.replace('http://', 'ws://') + '/push/android'
        if since is not None:
            url += '?since=' + since
        headers = {} if secret is None else {'Authorization': 'Bearer ' + secret}
        return await self.client.ws_connect(url, headers=headers, **options)

    async def next_frame(self, ws, kind=None, timeout=10):
        while True:
            message = await ws.receive(timeout=timeout)
            self.assertEqual(message.type, WSMsgType.TEXT, message)
            data = json.loads(message.data)
            if kind is None or data['type'] == kind:
                return data

    async def test_a_secret_the_relay_does_not_know_is_turned_away(self):
        await self.register_android()
        for secret in ('ff' * 32, None):  # a made-up secret, and no Authorization header at all
            with self.assertRaises(WSServerHandshakeError) as caught:
                await self.connect(secret=secret)
            self.assertEqual(caught.exception.status, 401)

    async def test_the_phone_gets_the_whole_picture_first(self):
        await self.register_android()
        now = int(self.service.push.clock())
        await self.service.push.deliver(self.devices[0], {
            'id': 'r1', 'event': 'message', 'kind': 'running', 'app': 'claude', 'chat': 'c1',
            'title': '改登录页', 'since': now - 60})
        await self.service.push.deliver(self.devices[0], {
            'id': 'd1', 'event': 'message', 'kind': 'done', 'app': 'codex', 'chat': 'c2',
            'title': '跑测试', 'ended': now - 30})
        await self.service.push.deliver(self.devices[0], {
            'id': 'd2', 'event': 'message', 'kind': 'done', 'app': 'codex', 'chat': 'c3',
            'title': '早结束了', 'ended': now - 300})
        ws = await self.connect(since='ff:0')  # another boot: no replay, only the whole picture
        hello = await self.next_frame(ws, 'hello')
        self.assertEqual(len(hello['boot']), 8)
        self.assertGreater(hello['seq'], 0)
        self.assertEqual(hello['computers'],
                         [{'device': self.devices[0], 'label': 'alice的电脑', 'online': True}])
        self.assertEqual([(c['chat'], c['state']) for c in hello['conversations']],
                         [('c2', 'done'), ('c1', 'working')])  # newer first; ended 5 min ago is left out
        rows = {c['chat']: c for c in hello['conversations']}
        self.assertEqual((rows['c1']['app'], rows['c1']['title'], rows['c1']['label'], rows['c1']['device']),
                         ('claude', '改登录页', 'alice的电脑', self.devices[0]))
        self.assertEqual((rows['c2']['since'], rows['c2']['ended']), (now - 30, now - 30))

    async def test_a_second_connection_replaces_the_first(self):
        await self.register_android()
        first = await self.connect()
        await self.next_frame(first, 'hello')
        with self.assertLogs('relay.push', 'INFO') as logged:
            second = await self.connect()
            await self.next_frame(second, 'hello')
            message = await first.receive(timeout=10)
            self.assertEqual(message.type, WSMsgType.CLOSE)
            self.assertEqual(message.data, 1000)  # the close frame says 1000 (close_code can read 1006 after the TCP race)
            for _ in range(40):  # the old handler writes its line just after its receive returns
                if any('同一部手机又连了一条新的' in line for line in logged.output):
                    break
                await asyncio.sleep(.05)
        self.assertTrue(any('同一部手机又连了一条新的' in line for line in logged.output))

    async def test_pings_are_answered_by_hand_and_silence_closes_the_connection(self):
        await self.register_android()
        with unittest.mock.patch.object(relay_push, 'ANDROID_IDLE', 0.6):
            ws = await self.connect(autoping=False)
            await self.next_frame(ws, 'hello')
            await ws.ping()
            self.assertEqual((await ws.receive(timeout=5)).type, WSMsgType.PONG)
            await asyncio.sleep(.35)  # past the first deadline: the ping above kept the connection alive
            await ws.ping()
            self.assertEqual((await ws.receive(timeout=5)).type, WSMsgType.PONG)
            closed = await ws.receive(timeout=5)
            self.assertEqual(closed.type, WSMsgType.CLOSE)
            self.assertEqual(closed.data, 1000)  # the relay closed it after the silence

    async def test_a_since_from_another_boot_only_gets_hello(self):
        await self.register_android()
        ws = await self.connect(since='deadbeef:0')
        hello = await self.next_frame(ws, 'hello')
        self.assertNotEqual(hello['boot'], 'deadbeef')
        with self.assertRaises(asyncio.TimeoutError):
            await ws.receive(timeout=.4)

    async def test_a_new_password_turns_the_phone_away(self):
        await self.register_android()
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        await asyncio.to_thread(self.store.change_password, self.tokens[0],
                                'password-for-alice', 'a-new-password-for-alice')
        with self.assertRaises(WSServerHandshakeError) as caught:
            await self.connect()
        self.assertEqual(caught.exception.status, 401)
        await ws.close()

    async def test_a_running_turn_and_a_step_reach_the_phone(self):
        now = [1_800_000_000.0]
        self.service.push.clock = lambda: now[0]
        await self.register_android()
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        await self.service.push.deliver(self.devices[0], {
            'id': 'r1', 'event': 'message', 'kind': 'running', 'app': 'claude', 'chat': 'c1',
            'title': '改登录页', 'since': int(now[0])})
        running = await self.next_frame(ws, 'conversation')
        self.assertEqual((running['state'], running['title'], running['step'], running['ended']),
                         ('working', '改登录页', '', 0))
        now[0] += 20
        await self.service.push.deliver(self.devices[0], {
            'id': 'p1', 'event': 'message', 'kind': 'step', 'app': 'claude', 'chat': 'c1', 'step': 'edit'})
        step = await self.next_frame(ws, 'conversation')
        self.assertEqual((step['state'], step['step'], step['chat']), ('working', 'edit', 'c1'))
        for frame in (running, step):  # every frame carries type, seq and boot (B's parser skips them otherwise)
            self.assertTrue({'type', 'seq', 'boot'} <= set(frame))
            self.assertIsInstance(frame['seq'], int)
            self.assertTrue(frame['boot'])
            self.assertNotIn(frame['state'], ('running', 'step'))  # the conversation's state, not the event's name

    async def test_a_finished_turn_is_a_notice_and_a_quiet_or_replayed_one_is_not(self):
        now = [1_800_000_000.0]
        self.service.push.clock = lambda: now[0]
        await self.register_android()
        await self.post('register', {'token': PHONE})  # an iPhone too: the words are the same
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        await self.service.push.deliver(self.devices[0], {
            'id': 'd1', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1', 'title': '改登录页',
            'started': int(now[0]) - 90, 'ended': int(now[0])})
        card = await self.next_frame(ws, 'conversation')
        notice = await self.next_frame(ws, 'notice')
        self.assertEqual((card['state'], notice['kind'], notice['title'], notice['subtitle'],
                          notice['body'], notice['loud']),
                         ('done', 'done', '改登录页', 'Claude · alice的电脑', '好了 · 用了 1 分钟', True))
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['body'], notice['body'])
        now[0] += 120
        await self.service.push.deliver(self.devices[0], {
            'id': 'q1', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1', 'quiet': True})
        self.assertEqual((await self.next_frame(ws, 'conversation'))['state'], 'done')
        with self.assertRaises(asyncio.TimeoutError):
            await ws.receive(timeout=.3)  # the phone shows this conversation: the card moves, no notice
        now[0] += 120
        await self.service.push.deliver(self.devices[0], {
            'id': 'o1', 'event': 'message', 'kind': 'failed', 'app': 'claude', 'chat': 'c2',
            'time': int(now[0]) - 11 * 60})  # read back after a break: an old event
        self.assertEqual((await self.next_frame(ws, 'conversation'))['state'], 'failed')
        with self.assertRaises(asyncio.TimeoutError):
            await ws.receive(timeout=.3)

    async def test_since_replays_the_notices_the_phone_missed(self):
        now = [1_800_000_000.0]
        self.service.push.clock = lambda: now[0]
        await self.register_android()
        first = await self.connect()
        hello = await self.next_frame(first, 'hello')
        await first.close()
        await asyncio.sleep(.1)
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1'})
        now[0] += 61
        await self.service.push.deliver(self.devices[0], {'id': 'd2', 'event': 'message', 'kind': 'failed',
                                                          'app': 'codex', 'chat': 'c2'})
        ws = await self.connect(since=f"{hello['boot']}:{hello['seq']}")
        again = await self.next_frame(ws, 'hello')
        self.assertEqual(again['boot'], hello['boot'])
        replayed = [await self.next_frame(ws) for _ in range(2)]
        self.assertEqual([(f['type'], f['kind'], f['chat']) for f in replayed],
                         [('notice', 'done', 'c1'), ('notice', 'failed', 'c2')])
        self.assertEqual([f['loud'] for f in replayed], [False, True])  # one sound for the whole replay, at its end
        with self.store.connect() as db:
            phone = dict(db.execute('SELECT * FROM push_phones WHERE token=?',
                                    (hashlib.sha256(SECRET.encode()).hexdigest(),)).fetchone())
        self.assertEqual([m['loud'] for _, _, m in self.service.push.android.buffers[phone['id']]], [True, True])
        with self.assertRaises(asyncio.TimeoutError):
            await ws.receive(timeout=.3)

    async def test_a_snapshot_takes_a_finished_conversation_away(self):
        now = [1_800_000_000.0]
        self.service.push.clock = lambda: now[0]
        await self.register_android()
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': int(now[0])})
        await self.next_frame(ws, 'conversation')
        for n in (1, 2):
            now[0] += 60
            await self.service.push.deliver(self.devices[0], {'id': f'snap{n}', 'event': 'message',
                                                              'kind': 'snapshot', 'items': []})
        gone = await self.next_frame(ws, 'conversation')
        self.assertEqual((gone['state'], gone['chat'], gone['step']), ('gone', 'c1', ''))

    async def test_a_computer_going_offline_and_coming_back_is_said(self):
        now = [1_800_000_000.0]
        self.service.push.clock = lambda: now[0]
        await self.register_android()
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        owner = self.store.owner(self.tokens[0])
        self.service.push.look()
        self.service.push.last_event[self.devices[0]] = now[0]
        await self.service.push.sweep_android()  # the baseline hello already told the phone
        self.assertIn(self.devices[0], self.service.push.android.online[owner])
        connection = self.service.hub.connections.pop(self.devices[0])  # a tunnel that dropped
        now[0] += 11
        await self.service.push.sweep_android()
        offline = await self.next_frame(ws, 'computer')
        self.assertEqual((offline['device'], offline['label'], offline['online']),
                         (self.devices[0], 'alice的电脑', False))
        self.service.hub.connections[self.devices[0]] = connection
        self.service.push.last_event[self.devices[0]] = now[0]
        now[0] += 11
        await self.service.push.sweep_android()
        online = await self.next_frame(ws, 'computer')
        self.assertEqual((online['device'], online['online']), (self.devices[0], True))

    async def test_the_test_notice_goes_over_the_connection_and_not_to_apple(self):
        await self.register_android()
        await self.post('register', {'token': PHONE})  # an iPhone is registered too: still nothing for Apple
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        status, answer = await self.post('test', {'token': hashlib.sha256(SECRET.encode()).hexdigest()})
        self.assertEqual((status, answer['ok'], answer['text']), (200, True, '刚推了一条，看看通知'))
        message = await self.next_frame(ws, 'test')
        self.assertEqual((message['title'], message['body']), ('遥应', '试推一条：通知是好的'))
        self.assertEqual(self.sender.sent, [])

    async def test_apple_never_receives_the_android_fingerprint_even_when_it_refuses(self):
        await self.register_android()
        await self.post('register', {'token': PHONE})
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        self.sender.answers = [(410, 'Unregistered')]
        await self.service.push.deliver(self.devices[0], {'id': 'x1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1'})
        self.assertEqual([s['token'] for s in self.sender.sent], [PHONE])  # the iPhone alone
        with self.store.connect() as db:
            kept = [r['token'] for r in db.execute('SELECT token FROM push_phones')]
        self.assertEqual(kept, [hashlib.sha256(SECRET.encode()).hexdigest()])  # the dead iPhone dropped
        notice = await self.next_frame(ws, 'notice')  # the Android phone still hears about it
        self.assertEqual(notice['kind'], 'done')

    async def test_a_new_password_drops_the_connection_it_left_open(self):
        await self.register_android()
        ws = await self.connect()
        await self.next_frame(ws, 'hello')
        await asyncio.to_thread(self.store.change_password, self.tokens[0],
                                'password-for-alice', 'a-new-password-for-alice')
        await self.service.push.sweep_android()
        closed = await ws.receive(timeout=10)
        self.assertEqual(closed.type, WSMsgType.CLOSE)
        self.assertEqual(closed.data, 1000)  # the phone's row is gone: its connection is closed


class FakeLinkWS:
    """What an AndroidLink writes into, for the message rules below (no network, no timing)."""

    def __init__(self):
        self.sent = []
        self.closed = None

    async def send_json(self, message):
        self.sent.append(message)

    async def send_str(self, text):
        self.sent.append(text)

    async def pong(self, data=b''):
        pass

    async def close(self, code=1000, message=b''):
        self.closed = (code, message)


class HangingWS:
    """A phone whose TCP is still open but takes a frame and never finishes sending it."""

    def __init__(self):
        self.sent = []

    async def send_json(self, message):
        await asyncio.sleep(3600)

    async def send_str(self, text):
        await asyncio.sleep(3600)

    async def pong(self, data=b''):
        await asyncio.sleep(3600)

    async def close(self, code=1000, message=b''):
        await asyncio.sleep(3600)


class FakeTransport:
    """What abort() is called on; counts it."""

    def __init__(self):
        self.aborted = False

    def is_closing(self):
        return self.aborted

    def abort(self):
        self.aborted = True


class AndroidMessageTests(unittest.IsolatedAsyncioTestCase):
    """design-2 2.3/2.4: the Android notice rules (kept apart from the iPhone's counts) and the conversation message."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = Identity(Path(self.tmp.name) / 'state.sqlite3')
        self.owner = 'owner-android'
        self.device = '22' * 16
        with self.store.connect() as db:
            db.execute('INSERT INTO users VALUES (?,?,?)', (self.owner, 'androiduser', '00' * 16 + ':' + '00' * 64))
            db.execute('INSERT INTO devices VALUES (?,?,?,?,?,?,?,0)',
                       (self.device, self.owner, '测试电脑', '', '', None, None))
        self.hub = type('Hub', (), {'connections': {self.device: object()}})()
        self.sender = FakeSender()
        self.now = 1_800_000_000.0
        self.push = relay_push.Push(self.store, self.hub, sender=self.sender, clock=lambda: self.now)
        self.push.register(self.owner, {'token': ANDROID, 'platform': 'android', 'environment': 'relay',
                                        'label': 'Pixel 9'})
        with self.store.connect() as db:
            self.phone = dict(db.execute('SELECT * FROM push_phones WHERE token=?', (ANDROID,)).fetchone())
        self.ws = FakeLinkWS()
        self.push.android.links[self.phone['id']] = relay_push.AndroidLink(self.phone, self.ws)

    def tearDown(self):
        self.tmp.cleanup()

    async def event(self, ident, **fields):
        before = len(self.ws.sent)
        data = {'id': ident, 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1'}
        data.update(fields)
        await self.push.deliver(self.device, data)
        new = self.ws.sent[before:]
        return ([m for m in new if m.get('type') == 'conversation'],
                [m for m in new if m.get('type') == 'notice'])

    async def test_a_done_is_a_conversation_and_a_notice_in_the_phones_language(self):
        self.push.register(self.owner, {'token': PHONE})  # an iPhone: the same words, counted apart
        self.sender.sent.clear()
        cards, notices = await self.event('d1', title='改登录页', started=int(self.now) - 300, ended=int(self.now))
        self.assertEqual(len(cards), 1)
        card = cards[0]
        self.assertEqual((card['type'], card['device'], card['label'], card['app'], card['chat'], card['title'],
                          card['state'], card['ended']),
                         ('conversation', self.device, '测试电脑', 'claude', 'c1', '改登录页',
                          'done', int(self.now)))
        self.assertEqual(len(notices), 1)
        notice = notices[0]
        self.assertEqual((notice['type'], notice['device'], notice['app'], notice['chat'], notice['kind'],
                          notice['title'], notice['subtitle'], notice['body'], notice['loud']),
                         ('notice', self.device, 'claude', 'c1', 'done', '改登录页', 'Claude · 测试电脑',
                          '好了 · 用了 5 分钟', True))
        self.assertEqual(notice['boot'], self.push.android.boot)
        self.assertGreater(notice['seq'], 0)
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['body'], notice['body'])
        self.assertEqual(self.push.android.buffers[self.phone['id']][-1][2], notice)  # kept for a reconnect

    async def test_one_sound_in_ten_seconds_and_one_notice_a_minute_for_a_conversation(self):
        _, first = await self.event('d1', chat='c1')
        self.assertTrue(first[0]['loud'])
        self.now += 2
        _, second = await self.event('d2', chat='c2')
        self.assertFalse(second[0]['loud'])  # RING_GAP: 10 秒内只响一次
        self.now += 2
        _, again = await self.event('d3', chat='c1')  # same conversation, same kind, inside PER_CHAT
        self.assertEqual(again, [])
        self.now += 60
        _, later = await self.event('d4', chat='c1')
        self.assertEqual(len(later), 1)
        self.assertTrue(later[0]['loud'])

    async def test_an_account_gets_thirty_android_notices_an_hour(self):
        with unittest.mock.patch.object(relay_push, 'PER_HOUR', 2):
            for n in range(3):
                self.now += 61
                _, notices = await self.event(f'h{n}', chat=f'c{n}')
                self.assertEqual(len(notices), 1 if n < 2 else 0, n)
        self.assertEqual(len(self.ws.sent), 3 + 2)  # every event still sent its conversation card

    async def test_a_quiet_or_replayed_event_moves_the_card_without_a_notice(self):
        cards, notices = await self.event('q1', quiet=True)
        self.assertEqual((len(cards), notices), (1, []))
        self.now += 120
        cards, notices = await self.event('o1', time=int(self.now) - 11 * 60)  # read back after a break
        self.assertEqual((len(cards), notices), (1, []))

    async def test_automation_is_passed_through_as_it_came(self):
        cards, notices = await self.event('a1', automation=True)
        self.assertIs(cards[0]['automation'], True)
        self.assertIs(notices[0]['automation'], True)
        self.now += 61
        cards, notices = await self.event('a2', automation=False, chat='c2')
        self.assertIs(cards[0]['automation'], False)
        self.assertIs(notices[0]['automation'], False)
        self.now += 61
        cards, notices = await self.event('a3', chat='c3')
        self.assertNotIn('automation', cards[0])
        self.assertNotIn('automation', notices[0])

    async def test_each_phone_has_its_own_language_and_its_own_buffer(self):
        other = 'f2' * 32
        self.push.register(self.owner, {'token': other, 'platform': 'android', 'environment': 'relay',
                                        'label': 'Pixel', 'language': 'en'})
        _, notices = await self.event('l1', title='Review')
        self.assertEqual([n['body'] for n in notices], ['好了'])  # this phone reads Chinese
        with self.store.connect() as db:
            english = dict(db.execute('SELECT * FROM push_phones WHERE token=?', (other,)).fetchone())
        kept = self.push.android.buffers[english['id']]
        self.assertEqual([(m['chat'], m['body']) for _, _, m in kept], [('c1', 'Done')])  # away: kept for its reconnect
        self.assertEqual(self.push.android.buffers[self.phone['id']][-1][2]['body'], '好了')

    async def test_a_stuck_android_write_never_holds_the_iphone_notice_or_the_sweep(self):
        """review 1: a phone that takes a frame and never sends it is cut off, so the computers' events, the iPhone's
        notices and the sweep's computer messages do not queue behind it."""
        self.push.register(self.owner, {'token': PHONE})  # an iPhone: its notice must still go out
        transport = FakeTransport()
        link = relay_push.AndroidLink(self.phone, HangingWS())
        link.transport = transport
        self.push.android.links[self.phone['id']] = link
        started = time.monotonic()
        with unittest.mock.patch.object(relay_push, 'ANDROID_WRITE', 0.2):
            await self.push.deliver(self.device, {'id': 'h1', 'event': 'message', 'kind': 'done',
                                                  'app': 'claude', 'chat': 'c1'})
        self.assertLess(time.monotonic() - started, 5)
        self.assertEqual([s['token'] for s in self.sender.sent], [PHONE])  # the iPhone's notice still went
        self.assertNotIn(self.phone['id'], self.push.android.links)
        self.assertTrue(link.closed)
        self.assertTrue(transport.aborted)
        self.assertIn('没发出去', link.why)
        # a computer message goes through the same write: the sweep does not wait on it either
        stuck = relay_push.AndroidLink(self.phone, HangingWS())
        transport2 = FakeTransport()
        stuck.transport = transport2
        self.push.android.links[self.phone['id']] = stuck
        self.push.android.online[self.owner] = {self.device, 'bb' * 16}
        started = time.monotonic()
        with unittest.mock.patch.object(relay_push, 'ANDROID_WRITE', 0.2):
            await self.push.sweep_android()
        self.assertLess(time.monotonic() - started, 5)
        self.assertNotIn(self.phone['id'], self.push.android.links)
        self.assertTrue(stuck.closed)
        self.assertTrue(transport2.aborted)


class IslandTests(RelayTests):
    """灵动岛 (阶段零): registering an island's token, one update to it with the Live Activity topic, the sample the
    Swift tests read too."""

    def setUp(self):
        self.sender = FakeSender()

    def activities(self):
        with self.store.connect() as db:
            return [dict(r) for r in db.execute('SELECT * FROM push_activities ORDER BY created')]

    def starts(self):
        with self.store.connect() as db:
            return [dict(r) for r in db.execute('SELECT * FROM push_start')]

    @staticmethod
    def fixture():
        return json.loads((Path(__file__).resolve().parents[1] / 'tests' / 'fixtures' / 'island-states.json').read_text())

    def registration(self, **changes):
        data = {'op': 'register', 'token': 'ef' * 32, 'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1',
                'environment': 'production', 'state': 'working', 'since': 1761629700, 'turn': 1761629700}
        data.update(changes)
        data['since'], data['turn'] = str(data['since']), str(data['turn'])  # the account requests take strings
        return data

    def computer(self, **changes):
        """A 0.6.3 island: one for the whole computer, its app and chat empty."""
        return self.registration(app='', chat='', **changes)

    def conversations(self):
        with self.store.connect() as db:
            return [dict(r) for r in db.execute('SELECT * FROM push_conversations ORDER BY refreshed')]

    async def test_register_then_one_update_with_the_island_topic_and_the_sample(self):
        self.service.push.clock = lambda: 1761630000.0
        self.assertEqual(await self.post('activity', self.registration()), (200, {'ok': True}))
        kept = self.activities()
        self.assertEqual(len(kept), 1)
        self.assertEqual((kept[0]['owner'], kept[0]['device'], kept[0]['app'], kept[0]['chat'], kept[0]['state']),
                         (self.store.owner(self.tokens[0]), self.devices[0], 'claude', 'chat-1', 'working'))
        status, answer = await self.post('island-test', {'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual((status, answer['ok'], answer['text']), (200, True, '中转推了一条，岛应该变成 ✓ 了'))
        sent = self.sender.sent[0]
        self.assertEqual((sent['push_type'], sent['topic'], sent['priority']),
                         ('liveactivity', 'com.pocketagentdesk.teleply.push-type.liveactivity', 10))
        self.assertEqual(sent['expires'], 1761630000 + 600)
        aps = sent['payload']['aps']
        self.assertEqual((aps['timestamp'], aps['event'], aps['relevance-score']), (1761630000, 'update', 10))
        self.assertEqual(aps['content-state'], self.fixture()['done'])  # the sample the Swift tests decode
        self.assertEqual(aps['alert']['body'], '好了')
        self.assertNotIn('chat-1', json.dumps(sent['payload']))
        self.assertEqual(self.activities()[0]['state'], 'done')

    async def test_the_long_press_list_has_every_running_conversation_with_its_title(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.registration(chat='c1', token='ef' * 32, title='改登录页'))
        await self.post('activity', self.registration(chat='c2', token='cd' * 32, title='跑测试'))
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629700})
        peers = self.sender.sent[0]['payload']['aps']['content-state']['peers']
        self.assertEqual({p['chat']: (p['title'], p['state']) for p in peers},
                         {'c1': ('改登录页', 'working'), 'c2': ('跑测试', 'working')})

    async def test_a_running_turn_updates_its_island_quietly(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.registration(state='working', since='1761629700', turn='1761629700'))
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'chat-1', 'since': 1761629700})
        self.assertEqual(len(self.sender.sent), 1)
        sent = self.sender.sent[0]
        self.assertEqual((sent['push_type'], sent['priority'], sent['topic']),
                         ('liveactivity', 10, relay_push.ISLAND_TOPIC))
        self.assertEqual(sent['payload']['aps']['content-state'],
                         relay_push.island_state('working', 1761629700, 1761629700,
                                                 peers=[{'app': 'claude', 'chat': 'chat-1', 'title': '',
                                                         'state': 'working', 'since': 1761629700, 'turn': 1761629700, 'ended': 0}]))
        self.assertNotIn('alert', sent['payload']['aps'])  # no banner for 在干活
        self.assertEqual(sent['payload']['aps']['stale-date'], 1761630900)

    async def test_a_finished_turn_changes_the_island_instead_of_notifying(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.registration(state='working', since='1761629700', turn='1761629700'))
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual(len(self.sender.sent), 1)  # user 10-28: only the island, no second banner
        sent = self.sender.sent[0]
        self.assertEqual(sent['payload']['aps']['alert']['body'], '有个对话好了')
        self.assertEqual(sent['payload']['aps']['content-state'],
                         relay_push.island_state('done', 1761630000, 1761629700, peers=[], ended=1761630000))
        self.assertEqual(self.activities()[0]['state'], 'done')

    async def test_without_an_island_a_finished_turn_is_still_a_notice(self):
        await self.post('register', {'token': PHONE})
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual(len(self.sender.sent), 1)
        self.assertEqual(self.sender.sent[0]['push_type'], 'alert')
        self.assertIn('teleply', self.sender.sent[0]['payload'])
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['body'], '好了')  # no known start: no 用时

    async def test_a_dead_island_falls_back_to_a_notice(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.post('activity', self.registration())
        self.sender.answers = [(410, 'Unregistered')]
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['liveactivity', 'alert'])
        self.assertEqual(self.sender.sent[1]['payload']['aps']['alert']['body'], '好了 · 用了 5 分钟')
        self.assertEqual(self.sender.sent[1]['priority'], 10)
        self.assertEqual(self.activities(), [])  # the dead island is gone

    async def test_one_sound_for_a_burst_of_notices_and_they_stack_per_computer(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'b1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1', 'title': '改登录页'})
        self.service.push.clock = lambda: 1761630002.0
        await self.service.push.deliver(self.devices[0], {'id': 'b2', 'event': 'message', 'kind': 'done',
                                                          'app': 'codex', 'chat': 'c2', 'title': '跑测试'})
        self.assertEqual(len(self.sender.sent), 2)
        first, second = self.sender.sent
        self.assertEqual(first['payload']['aps']['sound'], 'default')  # the first of the burst rings
        self.assertNotIn('sound', second['payload']['aps'])            # the second only goes to the notification centre
        self.assertEqual(second['payload']['aps']['interruption-level'], 'passive')
        self.assertEqual(second['priority'], 5)
        # one stack per computer: the same thread-id, one row per conversation
        self.assertEqual(first['payload']['aps']['thread-id'], second['payload']['aps']['thread-id'])
        self.assertNotEqual(first['collapse'], second['collapse'])
        await self.service.push.deliver(self.devices[0], {'id': 'b3', 'event': 'message', 'kind': 'waiting',
                                                          'app': 'claude', 'chat': 'c1', 'title': '改登录页'})
        self.service.push.clock = lambda: 1761630065.0
        await self.service.push.deliver(self.devices[0], {'id': 'b4', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1', 'title': '改登录页'})
        self.assertEqual(self.sender.sent[3]['collapse'], first['collapse'])  # one conversation, one row

    async def test_one_sound_for_a_burst_of_island_updates(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.registration(chat='c1', token='ef' * 32))
        await self.post('activity', self.registration(chat='c2', token='cd' * 32))
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'i1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1'})
        self.service.push.clock = lambda: 1761630003.0
        await self.service.push.deliver(self.devices[0], {'id': 'i2', 'event': 'message', 'kind': 'failed',
                                                          'app': 'claude', 'chat': 'c2'})
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.flush_islands()  # the second change merged and went out after the ten seconds
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['liveactivity', 'liveactivity'])
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['sound'], 'default')
        second = self.sender.sent[1]
        self.assertNotIn('alert', second['payload']['aps'])  # the burst's second changes the island, silently
        self.assertEqual(second['priority'], 10)  # a state change is priority 10, silent here
        self.assertEqual(second['payload']['aps']['content-state']['state'], 'failed')
        self.assertEqual(self.activities()[1]['state'], 'failed')

    async def test_quick_follow_up_turns_open_the_island_once(self):
        """0.6.6 (user 10-31: the island opened too often): running never opens it; a conversation that just opened it
        finishes again quietly; another one's done a minute after any opening opens it; asking always does."""
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()
        self.sender.sent.clear()

        async def opens(ident, kind, chat, at):
            before = len(self.sender.sent)
            self.service.push.clock = lambda: float(at)
            await self.service.push.deliver(self.devices[0], {'id': ident, 'event': 'message', 'kind': kind,
                                                              'app': 'codex', 'chat': chat, 'title': chat})
            return any('alert' in s['payload']['aps'] for s in self.sender.sent[before:]
                       if s['push_type'] == 'liveactivity')

        self.assertEqual([await opens('d1', 'done', 'c1', 1761630010),
                          await opens('r1', 'running', 'c1', 1761630030),
                          await opens('d2', 'done', 'c1', 1761630060),      # c1 opened it 50 s ago
                          await opens('d3', 'done', 'c2', 1761630100),      # 90 s after the last opening
                          await opens('d4', 'done', 'c3', 1761630130),      # 30 s after one
                          await opens('w1', 'waiting', 'c3', 1761630160),   # asking
                          await opens('r2', 'running', 'c1', 1761630380),
                          await opens('d5', 'done', 'c1', 1761630400)],     # c1's last opening 390 s ago
                         [True, False, False, True, False, True, False, True])

    async def test_a_start_from_afar_goes_once_per_computer_until_its_island_reports_in(self):
        """0.6.6: Apple opens the island for every start. Two conversations past a minute start one island, and a start
        the phone has not answered with its island's token is not sent again a minute later."""
        self.service.push.clock = lambda: 1761630000.0
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        for ident, chat in (('r1', 'c1'), ('r2', 'c2')):
            await self.service.push.deliver(self.devices[0], {'id': ident, 'event': 'message', 'kind': 'running',
                                                              'app': 'codex', 'chat': chat, 'since': 1761630000})

        def starts():
            return [s for s in self.sender.sent if s['payload']['aps'].get('event') == 'start']

        self.service.push.clock = lambda: 1761630061.0
        self.service.push.last_event[self.devices[0]] = 1761630061.0  # its keepalive keeps the stream alive
        await self.service.push.sweep_islands()
        self.assertEqual(len(starts()), 1)
        self.service.push.clock = lambda: 1761630200.0
        self.service.push.last_event[self.devices[0]] = 1761630200.0
        await self.service.push.sweep_islands()
        self.assertEqual(len(starts()), 1)
        await self.post('activity', self.computer(token='ab' * 32, since=1761630000, turn=1761630000))
        self.assertNotIn(self.devices[0], self.service.push.start_sent)

    async def test_a_notice_carries_the_title_the_subtitle_and_how_long_the_turn_took(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.service.push.deliver(self.devices[0], {'id': 't0', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'chat-1', 'since': 1761629640,
                                                          'title': '改登录页'})
        self.assertEqual(self.sender.sent, [])  # 在干活 without an island says nothing
        await self.service.push.deliver(self.devices[0], {'id': 't1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1', 'title': '改登录页'})
        aps = self.sender.sent[0]['payload']['aps']
        self.assertEqual(aps['alert'], {'title': '改登录页', 'subtitle': 'Claude · alice的电脑',
                                        'body': '好了 · 用了 6 分钟'})
        self.assertEqual(aps['category'], 'teleply.conversation')
        self.assertEqual(self.service.push.starts, {})  # the turn it took is not needed after the notice

    async def test_an_english_phone_gets_english_notice_and_island_text(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE, 'language': 'en'})
        await self.post('activity', self.computer(language='en'))
        await self.service.push.sweep_islands()
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'w1', 'event': 'message', 'kind': 'waiting',
                                                          'app': 'claude', 'chat': 'c1', 'title': 'Review'})
        await self.service.push.flush_islands()
        body = self.sender.sent[-1]['payload']['aps']['alert']['body']
        self.assertEqual(body, 'Waiting for you')

    async def test_a_conversation_seen_under_a_minute_says_only_好了(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.service.push.deliver(self.devices[0], {'id': 's0', 'event': 'message', 'kind': 'running',
                                                          'app': 'codex', 'chat': 'c9', 'since': 1761629985})
        await self.service.push.deliver(self.devices[0], {'id': 's1', 'event': 'message', 'kind': 'done',
                                                          'app': 'codex', 'chat': 'c9'})
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['body'], '好了')
        self.assertEqual(self.sender.sent[0]['payload']['aps']['alert']['title'], 'Codex · alice的电脑')

    async def test_a_turn_running_a_minute_is_started_from_afar_with_the_start_token(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'chat-1', 'since': 1761630000})
        self.assertEqual(self.sender.sent, [])  # not after the first look
        self.service.push.clock = lambda: 1761630061.0
        self.service.push.last_event[self.devices[0]] = 1761630061.0  # its keepalive keeps the stream alive
        await self.service.push.sweep_islands()
        self.assertEqual(len(self.sender.sent), 1)
        sent = self.sender.sent[0]
        aps = sent['payload']['aps']
        self.assertEqual((sent['token'], sent['push_type'], sent['priority']), ('ef' * 32, 'liveactivity', 10))
        self.assertEqual((aps['event'], aps['attributes-type'], aps['input-push-token']),
                         ('start', 'IslandAttributes', 1))
        self.assertEqual(aps['attributes'], {'device': self.devices[0], 'app': '', 'chat': '',
                                             'computer': 'alice的电脑', 'title': ''})
        self.assertEqual(aps['content-state'],
                         relay_push.island_state('working', 1761630000, 1761630000,
                                                 peers=[{'app': 'claude', 'chat': 'chat-1', 'title': '',
                                                         'state': 'working', 'since': 1761630000,
                                                         'turn': 1761630000, 'ended': 0, 'step': ''}],
                                                 working=1, waiting=0, more=0))
        self.assertEqual(self.service.push.starts, {})  # started once, not every half minute

    async def test_a_quiet_event_changes_the_island_but_shows_no_banner(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.registration())
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'q1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1', 'quiet': True})
        self.assertEqual(len(self.sender.sent), 1)
        self.assertEqual(self.sender.sent[0]['push_type'], 'liveactivity')
        self.assertNotIn('alert', self.sender.sent[0]['payload']['aps'])  # 正开着这个对话: silent
        self.assertEqual(self.activities()[0]['state'], 'done')

    async def test_a_quiet_event_without_an_island_sends_nothing(self):
        await self.post('register', {'token': PHONE})
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'q1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1', 'quiet': True})
        self.assertEqual(self.sender.sent, [])
        self.assertEqual(self.activities(), [])

    async def test_a_finished_island_ends_five_minutes_later_and_leaves_a_silent_record(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.post('activity', self.registration(title='改登录页'))
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'chat-1', 'title': '改登录页'})
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630301.0
        await self.service.push.sweep_islands()
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['liveactivity', 'alert'])
        self.assertEqual(self.sender.sent[0]['payload']['aps']['event'], 'end')
        record = self.sender.sent[1]
        self.assertEqual(record['priority'], 5)
        self.assertNotIn('sound', record['payload']['aps'])
        self.assertEqual(record['payload']['aps']['interruption-level'], 'passive')
        self.assertEqual(record['payload']['aps']['alert'],
                         {'title': '改登录页', 'subtitle': 'Claude · alice的电脑', 'body': '好了 · 用了 5 分钟'})
        self.assertEqual(record['payload']['aps']['thread-id'], relay_push.notice_thread(self.devices[0]))
        self.assertEqual(record['collapse'], relay_push.notice_collapse(self.devices[0], 'claude', 'chat-1'))
        self.assertEqual(self.activities(), [])

    async def test_a_computer_gone_goes_grey_and_comes_back(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.post('activity', self.registration())
        self.service.push.seen.add(self.devices[0])
        connection = self.service.hub.connections[self.devices[0]]
        await self.service.hub.disconnect(self.devices[0])
        self.sender.sent.clear()
        self.service.push.clock = lambda: clock + 1
        await self.service.push.sweep_islands()  # first miss is remembered
        self.assertEqual(self.sender.sent, [])
        self.service.push.clock = lambda: clock + 61
        await self.service.push.sweep_islands()
        self.assertEqual(len(self.sender.sent), 1)
        aps = self.sender.sent[0]['payload']['aps']
        self.assertEqual(aps['content-state']['state'], 'offline')
        self.assertNotIn('alert', aps)  # user 10-28: grey, no sound
        kept = self.activities()[0]
        self.assertEqual((kept['state'], kept['saved_state']), ('offline', 'working'))
        self.service.hub.connections[self.devices[0]] = connection  # plugged back in
        self.sender.sent.clear()
        self.service.push.clock = lambda: clock + 120
        await self.service.push.sweep_islands()
        # 11-01: the stream is back, but the old content is not evidence: the island stays grey until the computer's
        # snapshot says what it is doing now (notify.py sends one as soon as the relay reads it again).
        self.assertEqual(self.sender.sent, [])
        await self.service.push.deliver(self.devices[0], {'id': 'snap1', 'event': 'message', 'kind': 'snapshot',
                                                          'items': [{'app': 'claude', 'chat': 'chat-1',
                                                                     'state': 'working', 'started': int(clock)}]})
        await self.service.push.sweep_islands()  # now the computer has said what it is doing: restore
        self.assertEqual(len(self.sender.sent), 1)
        self.assertEqual(self.sender.sent[0]['payload']['aps']['content-state']['state'], 'working')
        self.assertEqual(self.activities()[0]['state'], 'working')

    async def test_a_computer_gone_half_an_hour_ends_the_island(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.post('activity', self.registration())
        self.service.push.seen.add(self.devices[0])
        await self.service.hub.disconnect(self.devices[0])
        self.sender.sent.clear()
        self.service.push.clock = lambda: clock + 1
        await self.service.push.sweep_islands()
        self.service.push.clock = lambda: clock + 61
        await self.service.push.sweep_islands()  # grey first
        self.sender.sent.clear()
        self.service.push.clock = lambda: clock + 1802
        await self.service.push.sweep_islands()
        self.assertEqual(len(self.sender.sent), 1)
        aps = self.sender.sent[0]['payload']['aps']
        self.assertEqual((aps['event'], aps['content-state']['state']), ('end', 'offline'))
        self.assertEqual(aps['dismissal-date'], int(clock + 1802) + 3600)
        self.assertEqual(self.activities(), [])

    async def test_a_computer_island_counts_working_and_waiting_conversations(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()  # flush the registration catch-up (nothing known yet: nothing sent)
        self.sender.sent.clear()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629880,
                                                          'title': '改登录页'})
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'r2', 'event': 'message', 'kind': 'running',
                                                          'app': 'codex', 'chat': 'c2', 'since': 1761629940,
                                                          'title': '跑测试'})
        self.service.push.clock = lambda: 1761630022.0
        await self.service.push.deliver(self.devices[0], {'id': 'w1', 'event': 'message', 'kind': 'waiting',
                                                          'app': 'claude', 'chat': 'c3', 'title': '选方案'})
        await self.service.push.flush_islands()
        # running updates the island silently (one per change); the waiting one is the alert, and the last push
        alerts = [('alert' in s['payload']['aps']) for s in self.sender.sent]
        self.assertTrue(alerts and alerts[-1])
        self.assertFalse(any(alerts[:-1]))
        sent = self.sender.sent[-1]
        content = sent['payload']['aps']['content-state']
        self.assertEqual((content['state'], content['working'], content['waiting']), ('waiting', 2, 1))
        self.assertEqual([p['chat'] for p in content['peers']], ['c3', 'c2', 'c1'])  # waiting first, newest next
        self.assertEqual(sent['payload']['aps']['alert'],
                         {'title': '选方案', 'body': '在等你选', 'sound': 'default'})
        self.assertEqual([r['state'] for r in self.conversations()], ['working', 'working', 'waiting'])

    async def test_the_old_one_island_per_conversation_is_cleared_at_upgrade(self):
        await self.post('activity', self.registration())
        self.assertEqual([(r['app'], r['chat']) for r in self.activities()], [('claude', 'chat-1')])
        await self.post('activity', self.computer(token='cd' * 32))
        self.assertEqual([(r['app'], r['chat']) for r in self.activities()], [('', '')])

    async def test_nothing_running_keeps_the_last_conversation_with_its_own_time(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'codex', 'chat': 'c1', 'since': 1761629700,
                                                          'title': '这是一个 word 的双语文件…'})
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'codex', 'chat': 'c1', 'started': 1761629700,
                                                          'ended': 1761630000, 'started_source': '记录',
                                                          'title': '这是一个 word 的双语文件…'})
        await self.service.push.flush_islands()
        sent = [s for s in self.sender.sent if s['push_type'] == 'liveactivity'][-1]
        content = sent['payload']['aps']['content-state']
        self.assertEqual((content['state'], content['working'], content['waiting']), ('done', 0, 0))
        self.assertEqual((content['since'], content['turn'], content['ended']),
                         (1761630000, 1761629700, 1761630000))  # 5 分钟, from the record
        self.assertEqual(content['peers'][0]['title'], '这是一个 word 的双语文件…')

    async def test_a_snapshot_restores_a_running_turn_and_the_remote_start_survives_a_relay_restart(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        await self.service.push.deliver(self.devices[0], {'id': 'snap1', 'event': 'message', 'kind': 'snapshot',
                                                          'items': [{'app': 'claude', 'chat': 'c9', 'state': 'working',
                                                                     'started': 1761629880, 'title': '改登录页',
                                                                     'step': 'run'}]})
        self.assertEqual([(r['app'], r['chat'], r['state']) for r in self.conversations()],
                         [('claude', 'c9', 'working')])
        self.sender.sent.clear()
        await self.service.push.sweep_islands()
        self.assertEqual(len(self.sender.sent), 1)
        aps = self.sender.sent[0]['payload']['aps']
        self.assertEqual((self.sender.sent[0]['push_type'], aps['event']), ('liveactivity', 'start'))
        self.assertEqual(aps['content-state']['peers'][0]['chat'], 'c9')
        self.assertEqual(aps['content-state']['peers'][0]['step'], 'run')

    async def test_two_snapshots_without_a_working_conversation_take_it_as_gone_silently(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629700})
        self.sender.sent.clear()
        for n in (1, 2):
            self.service.push.clock = lambda n=n: 1761630000.0 + n
            await self.service.push.deliver(self.devices[0], {'id': f'snap{n}', 'event': 'message', 'kind': 'snapshot',
                                                              'items': []})
        self.assertEqual([(r['chat'], r['state']) for r in self.conversations()], [('c1', 'gone')])
        self.assertTrue(all('alert' not in s['payload']['aps'] for s in self.sender.sent))

    async def test_two_snapshots_without_a_waiting_conversation_take_it_as_gone_silently(self):
        # 11-19: a DeepSeek turn asked for an approval, the translation scheduler cancelled it and the turn ended
        # 'aborted', which the computer does not report. Its snapshots stopped listing it, yet the lock screen kept
        # 等你 for it; the row would only have aged out a day later.
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629700})
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'w1', 'event': 'message', 'kind': 'waiting',
                                                          'app': 'deepseek', 'chat': 'd1', 'started': 1761629800})
        self.service.push.clock = lambda: 1761630040.0
        await self.service.push.flush_islands()
        self.sender.sent.clear()
        still = [{'app': 'claude', 'chat': 'c1', 'state': 'working', 'started': 1761629700}]
        self.service.push.clock = lambda: 1761630300.0  # its event is minutes old, yet one snapshot without it is not enough
        await self.service.push.deliver(self.devices[0], {'id': 'snap1', 'event': 'message', 'kind': 'snapshot',
                                                          'items': still})
        self.assertEqual({r['chat']: r['state'] for r in self.conversations()}, {'c1': 'working', 'd1': 'waiting'})
        self.service.push.clock = lambda: 1761630360.0
        await self.service.push.deliver(self.devices[0], {'id': 'snap2', 'event': 'message', 'kind': 'snapshot',
                                                          'items': still})
        self.assertEqual({r['chat']: r['state'] for r in self.conversations()}, {'c1': 'working', 'd1': 'gone'})
        self.service.push.clock = lambda: 1761630400.0
        await self.service.push.flush_islands()
        content = self.sender.sent[-1]['payload']['aps']['content-state']
        self.assertEqual((content['state'], content['working'], content['waiting']), ('working', 1, 0))
        self.assertEqual([p['chat'] for p in content['peers']], ['c1'])
        self.assertTrue(all('alert' not in s['payload']['aps'] for s in self.sender.sent))

    async def test_a_waiting_conversation_stays_while_the_snapshots_list_it_and_a_single_miss_is_forgiven(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'w1', 'event': 'message', 'kind': 'waiting',
                                                          'app': 'deepseek', 'chat': 'd1', 'started': 1761629800})
        listed = [{'app': 'deepseek', 'chat': 'd1', 'state': 'waiting', 'started': 1761629800}]
        for n, items in enumerate((listed, [], listed, [], listed), 1):
            self.service.push.clock = lambda n=n: 1761630000.0 + 60 * n
            await self.service.push.deliver(self.devices[0], {'id': f'snap{n}', 'event': 'message', 'kind': 'snapshot',
                                                              'items': items})
            self.assertEqual([(r['chat'], r['state']) for r in self.conversations()], [('d1', 'waiting')], n)

    async def test_progress_is_priority_five_silent_and_at_most_every_fifteen_seconds(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629700})
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'p1', 'event': 'message', 'kind': 'step',
                                                          'app': 'claude', 'chat': 'c1', 'step': 'edit'})
        await self.service.push.flush_islands()
        self.assertEqual(len(self.sender.sent), 1)
        sent = self.sender.sent[0]
        self.assertEqual((sent['push_type'], sent['priority']), ('liveactivity', 5))
        self.assertNotIn('alert', sent['payload']['aps'])
        self.assertEqual(sent['payload']['aps']['content-state']['step'], 'edit')
        await self.service.push.deliver(self.devices[0], {'id': 'p2', 'event': 'message', 'kind': 'step',
                                                          'app': 'claude', 'chat': 'c1', 'step': 'run'})
        self.assertEqual(len(self.sender.sent), 1)  # inside the 15 seconds
        self.service.push.clock = lambda: 1761630027.0
        await self.service.push.deliver(self.devices[0], {'id': 'p3', 'event': 'message', 'kind': 'step',
                                                          'app': 'claude', 'chat': 'c1', 'step': 'run'})
        await self.service.push.flush_islands()
        self.assertEqual(len(self.sender.sent), 2)
        self.assertEqual(self.sender.sent[1]['payload']['aps']['content-state']['step'], 'run')

    async def test_a_state_change_is_priority_ten_even_when_silent(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761629700, turn=1761629700))
        await self.service.push.sweep_islands()
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c2', 'since': 1761629700})
        await self.service.push.flush_islands()
        self.assertEqual((self.sender.sent[0]['priority'], 'alert' in self.sender.sent[0]['payload']['aps']), (10, False))

    async def test_a_finished_conversation_leaves_a_silent_record_at_once_and_drops_out(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()  # flush the registration catch-up (nothing known yet: nothing sent)
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629880,
                                                          'title': '改登录页'})
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'r2', 'event': 'message', 'kind': 'running',
                                                          'app': 'codex', 'chat': 'c2', 'since': 1761629940,
                                                          'title': '跑测试'})
        await self.service.push.flush_islands()
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630022.0
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1', 'title': '改登录页'})
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['alert', 'liveactivity'])
        record = self.sender.sent[0]
        aps = record['payload']['aps']
        self.assertEqual(record['priority'], 5)
        self.assertNotIn('sound', aps)
        self.assertEqual(aps['interruption-level'], 'passive')
        self.assertEqual(aps['alert'], {'title': '改登录页', 'subtitle': 'Claude · alice的电脑',
                                        'body': '好了 · 用了 2 分钟'})
        self.assertEqual(record['collapse'], relay_push.notice_collapse(self.devices[0], 'claude', 'c1'))
        content = self.sender.sent[1]['payload']['aps']['content-state']
        self.assertEqual((content['working'], content['waiting']), (1, 0))
        self.assertEqual([p['chat'] for p in content['peers']], ['c2'])
        # The island stays while c2 works; when it too is done the island ends without another record.
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630320.0
        await self.service.push.deliver(self.devices[0], {'id': 'd2', 'event': 'message', 'kind': 'done',
                                                          'app': 'codex', 'chat': 'c2', 'title': '跑测试'})
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['alert', 'liveactivity'])
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630650.0
        await self.service.push.sweep_islands()
        self.assertEqual([s['payload']['aps']['event'] for s in self.sender.sent], ['end'])
        self.assertEqual(self.activities(), [])

    async def test_a_running_turn_alone_keeps_its_timer_on_the_computer_island(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()  # flush the registration catch-up (nothing known yet: nothing sent)
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630011.0
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629880,
                                                          'title': '改登录页'})
        await self.service.push.flush_islands()
        content = self.sender.sent[0]['payload']['aps']['content-state']
        self.assertEqual((content['state'], content['working'], content['waiting']), ('working', 1, 0))
        self.assertEqual((content['since'], content['turn']), (1761629880, 1761629880))  # one conversation: its times
        self.assertEqual(len(content['peers']), 1)

    async def test_an_island_registered_after_done_is_caught_up_at_once(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('register', {'token': PHONE})
        await self.service.push.deliver(self.devices[0], {'id': 'd1', 'event': 'message', 'kind': 'done',
                                                          'app': 'codex', 'chat': 'c1', 'title': 'Hello'})
        self.assertEqual([s['push_type'] for s in self.sender.sent], ['alert'])  # no island yet: the record
        self.sender.sent.clear()
        self.service.push.clock = lambda: 1761630006.0
        await self.post('activity', self.computer(state='working', since=1761630006, turn=1761630006))
        for _ in range(100):
            if self.sender.sent:
                break
            await asyncio.sleep(.05)
        self.assertTrue(self.sender.sent)
        sent = self.sender.sent[-1]
        aps = sent['payload']['aps']
        self.assertEqual((sent['push_type'], aps['content-state']['state']), ('liveactivity', 'done'))
        self.assertEqual((aps['content-state']['working'], aps['content-state']['waiting']), (0, 0))
        self.assertNotIn('alert', aps)  # the record already went in; the island only catches up
        await asyncio.sleep(.3)
        self.assertEqual(len([s for s in self.sender.sent if s['push_type'] == 'liveactivity']), 1)

    async def test_a_burst_of_three_hundred_changes_still_ends_on_the_latest_state(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()
        self.sender.sent.clear()
        now = 1761630000.0
        for n in range(300):
            now += 1
            self.service.push.clock = lambda now=now: now
            kind = 'waiting' if n % 7 == 6 else 'running'
            app = 'claude' if n % 2 == 0 else 'codex'
            await self.service.push.deliver(self.devices[0], {
                'id': f'burst{n}', 'event': 'message', 'kind': kind, 'app': app, 'chat': f'c{n % 4}',
                'since': int(now) - 30, 'title': f'对话 {n % 4}'})
            await self.service.push.flush_islands()
        for n in range(4):
            self.service.push.clock = lambda now=now: now
            await self.service.push.deliver(self.devices[0], {'id': f'end{n}', 'event': 'message', 'kind': 'done',
                                                              'app': 'claude' if n % 2 == 0 else 'codex',
                                                              'chat': f'c{n}', 'started': int(now) - 30,
                                                              'ended': int(now), 'title': f'对话 {n}'})
        self.service.push.clock = lambda: now + 20
        await self.service.push.flush_islands()
        live = [s for s in self.sender.sent if s['push_type'] == 'liveactivity']
        self.assertTrue(live)
        self.assertEqual(live[-1]['payload']['aps']['content-state']['state'], 'done')
        # 300 changes in 300 s: far below the 600/h safety valve, and the last state goes out within 20 s.

    async def test_an_unchanged_snapshot_does_not_push(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629880,
                                                          'title': '改登录页'})
        self.service.push.clock = lambda: 1761630010.0
        await self.service.push.flush_islands()
        self.sender.sent.clear()
        item = {'app': 'claude', 'chat': 'c1', 'state': 'working', 'started': 1761629880, 'title': '改登录页'}
        for n in (1, 2):
            self.service.push.clock = lambda n=n: 1761630000.0 + n * 60
            await self.service.push.deliver(self.devices[0], {'id': f'snap{n}', 'event': 'message', 'kind': 'snapshot',
                                                              'items': [item]})
            await self.service.push.flush_islands()
        self.assertEqual([s for s in self.sender.sent if s['push_type'] == 'liveactivity'], [])

    async def test_the_list_puts_waiting_first_then_the_latest_action_and_counts_the_rest(self):
        self.service.push.clock = lambda: 1761630000.0
        for n, (app, chat, kind, title) in enumerate([
            ('claude', 'a', 'running', '早'),
            ('codex', 'b', 'running', '中'),
            ('deepseek', 'c', 'running', '晚'),
            ('claude', 'd', 'waiting', '等你'),
        ]):
            self.service.push.clock = lambda n=n: 1761630000.0 + n * 20
            await self.service.push.deliver(self.devices[0], {'id': f'row{n}', 'event': 'message', 'kind': kind,
                                                              'app': app, 'chat': chat, 'since': 1761630000,
                                                              'title': title})
        agg = self.service.push.aggregate(self.devices[0], 1761631000.0)
        self.assertEqual([p['chat'] for p in agg['peers']], ['d', 'c', 'b'])
        self.assertEqual(agg['more'], 1)

    async def test_the_phone_can_read_the_summary_without_a_push(self):
        self.service.push.clock = lambda: 1761630000.0
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.sweep_islands()
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761629880,
                                                          'title': '改登录页'})
        status, answer = await self.post('island-state', {'device': self.devices[0]})
        self.assertEqual(status, 200)
        content = answer['content-state']
        self.assertEqual((content['state'], content['working'], content['waiting']), ('working', 1, 0))
        self.assertEqual(content['peers'][0]['chat'], 'c1')
        self.assertEqual(await self.post('island-state', {'device': self.devices[1]}), (400, {'error': '这台电脑不属于这个账号'}))
        self.assertEqual((await self.post('island-state', {'device': self.devices[0]}, cookie=False))[0], 401)

    async def test_the_sample_and_the_relay_agree_on_every_state(self):
        for name, state in self.fixture().items():
            extra = {key: value for key, value in state.items() if key not in ('state', 'since', 'turn')}
            built = relay_push.island_state(state['state'], state['since'], state['turn'], **extra)
            self.assertEqual(built, state, name)
            self.assertTrue(set(state) <= {'state', 'since', 'turn', 'ask', 'askType', 'choices', 'askText', 'askOptions',
                                           'step', 'ended', 'resets', 'working', 'waiting'})

    async def test_what_is_not_an_island_is_turned_away(self):
        cases = [(self.registration(device=self.devices[1]), '这台电脑不属于这个账号'),
                 (self.registration(token='not-hex'), '岛的推送令牌无效'),
                 (self.registration(app='BadApp'), '岛的内容无效'),
                 (self.registration(environment='staging'), '推送环境无效'),
                 (self.registration(op='dance'), '不认识的操作')]
        for data, words in cases:
            status, answer = await self.post('activity', data)
            self.assertEqual((status, answer['error']), (400, words))
        self.assertEqual(self.activities(), [])
        self.assertEqual(await self.post('island-test', {'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1'}),
                         (400, {'error': '先在这部手机上开一个岛，再点这个。'}))

    async def test_the_same_island_registers_again_and_unregisters(self):
        await self.post('activity', self.registration())
        await self.post('activity', self.registration(state='waiting', since=1761630000))
        kept = self.activities()
        self.assertEqual(len(kept), 1)
        self.assertEqual((kept[0]['state'], kept[0]['since']), ('waiting', 1761630000))
        self.assertEqual(await self.post('activity', self.registration(op='unregister')), (200, {'ok': True}))
        self.assertEqual(self.activities(), [])
        self.assertEqual((await self.post('island-test', {'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1'}))[0], 400)

    async def test_a_dead_island_token_is_dropped(self):
        self.sender.answers = [(410, 'Unregistered')]
        await self.post('activity', self.registration())
        status, answer = await self.post('island-test', {'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual(status, 400)
        self.assertIn('苹果不认这个岛的令牌', answer['error'])
        self.assertEqual(self.activities(), [])
        self.assertEqual(len(self.sender.sent), 1)

    async def test_a_topic_the_key_may_not_send_is_said_with_the_handoff_hint(self):
        self.sender.answers = [(400, 'TopicDisallowed')]
        await self.post('activity', self.registration())
        status, answer = await self.post('island-test', {'device': self.devices[0], 'app': 'claude', 'chat': 'chat-1'})
        self.assertEqual(status, 400)
        self.assertIn('主题', answer['error'])
        self.assertEqual(len(self.activities()), 1)  # the island is still there to try again

    async def test_a_start_token_is_kept_and_a_new_password_drops_it(self):
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        self.assertEqual([(row['owner'], row['environment']) for row in self.starts()],
                         [(self.store.owner(self.tokens[0]), 'production')])
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'development'}, user=1)
        self.assertEqual([(row['owner'], row['environment']) for row in self.starts()],
                         [(self.store.owner(self.tokens[1]), 'development')])
        await asyncio.to_thread(self.store.change_password, self.tokens[1], 'password-for-bob', 'a-new-password-for-bob')
        self.assertEqual(self.starts(), [])


    # -- 11-01: the event stream, not just the tunnel (the night the island stayed on old work for nine hours)

    async def test_a_computer_with_an_island_is_read_even_with_no_phone_registered(self):
        with self.store.connect() as db:
            self.assertEqual(db.execute('SELECT count(*) FROM push_phones').fetchone()[0], 0)
        await self.post('activity', self.computer())
        self.service.push.look()
        self.assertIn(self.devices[0], self.service.push.watchers)
        self.assertNotIn(self.devices[1], self.service.push.watchers)
        for _ in range(100):
            if self.asked[0]:
                break
            await asyncio.sleep(.05)
        self.assertEqual(self.asked[0][0], relay_push.SINCE)

    async def test_a_phone_that_only_takes_island_starts_has_its_computers_read(self):
        # 11-12: 遥应通知 off and islands on left the computer unread between islands, so none was started from afar
        with self.store.connect() as db:
            self.assertEqual(db.execute('SELECT count(*) FROM push_phones').fetchone()[0], 0)
            self.assertEqual(db.execute('SELECT count(*) FROM push_activities').fetchone()[0], 0)
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        self.service.push.look()
        self.assertIn(self.devices[0], self.service.push.watchers)
        self.assertNotIn(self.devices[1], self.service.push.watchers)

    async def test_a_silent_stream_turns_the_island_grey_though_the_tunnel_is_up(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761630000})
        self.sender.sent.clear()
        self.assertIn(self.devices[0], self.service.hub.connections)  # the tunnel never drops
        self.service.push.clock = lambda: clock + 61
        await self.service.push.sweep_islands()
        grey = [s for s in self.sender.sent
                if s['payload']['aps'].get('content-state', {}).get('state') == 'offline']
        self.assertEqual(len(grey), 1)
        self.assertNotIn('alert', grey[0]['payload']['aps'])

    async def test_the_last_event_read_is_kept_for_a_restart_and_twelve_hours_are_asked_first(self):
        self.assertEqual(relay_push.SINCE, '12h')
        await self.post('register', {'token': PHONE})
        for _ in range(100):
            if self.asked[0]:
                break
            await asyncio.sleep(.05)
        await self.service.push.receive(self.devices[0], json.dumps({
            'id': 'e1', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1'}).encode())
        self.assertEqual(self.service.push.since[self.devices[0]], 'e1')
        self.assertEqual(self.service.push.stored_since(self.devices[0]), 'e1')
        # a restarted relay (nothing in memory) asks from there, not for the whole twelve hours again
        self.service.push.since.clear()
        self.service.push.watchers[self.devices[0]].cancel()
        del self.service.push.watchers[self.devices[0]]
        self.service.push.look()
        for _ in range(100):
            if self.asked[0] and self.asked[0][-1] == 'e1':
                break
            await asyncio.sleep(.05)
        self.assertEqual(self.asked[0][-1], 'e1')

    async def test_a_snapshot_drops_a_conversation_whose_last_event_is_a_minute_old(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761630000})
        self.service.push.clock = lambda: clock + 61
        await self.service.push.deliver(self.devices[0], {'id': 's1', 'event': 'message', 'kind': 'snapshot',
                                                          'items': []})
        self.assertEqual([(r['chat'], r['state']) for r in self.conversations()], [('c1', 'gone')])

    async def test_a_replayed_old_event_changes_the_island_but_shows_no_banner(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.post('register', {'token': PHONE})
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.deliver(self.devices[0], {'id': 'r0', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761630000})
        self.service.push.clock = lambda: clock + 11
        await self.service.push.flush_islands()
        self.sender.sent.clear()
        # a turn that ended over ten minutes ago, read back when the relay started listening again
        await self.service.push.deliver(self.devices[0], {'id': 'old1', 'time': int(clock) - 11 * 60,
                                                          'event': 'message', 'kind': 'done',
                                                          'app': 'claude', 'chat': 'c1'})
        self.service.push.clock = lambda: clock + 22
        await self.service.push.flush_islands()
        pushes = [s for s in self.sender.sent if s['push_type'] == 'liveactivity']
        self.assertEqual(len(pushes), 1)
        self.assertEqual(pushes[0]['payload']['aps']['content-state']['state'], 'done')
        self.assertNotIn('alert', pushes[0]['payload']['aps'])  # no banner or sound for old work
        self.assertEqual(self.activities()[0]['state'], 'done')

    async def test_an_island_seven_hours_and_45_minutes_old_is_ended_and_started_again(self):
        clock = 1761630000.0
        self.service.push.clock = lambda: clock
        await self.post('start-token', {'token': 'ef' * 32, 'environment': 'production'})
        await self.post('activity', self.computer(state='working', since=1761630000, turn=1761630000))
        await self.service.push.deliver(self.devices[0], {'id': 'r1', 'event': 'message', 'kind': 'running',
                                                          'app': 'claude', 'chat': 'c1', 'since': 1761630000})
        self.sender.sent.clear()
        later = clock + relay_push.ISLAND_ROTATE + 1
        self.service.push.clock = lambda: later
        self.service.push.last_event[self.devices[0]] = later  # its keepalives keep coming
        await self.service.push.deliver(self.devices[0], {'id': 's1', 'event': 'message', 'kind': 'snapshot',
                                                          'items': [{'app': 'claude', 'chat': 'c1', 'state': 'working',
                                                                     'started': 1761630000}]})  # says what runs now
        await self.service.push.sweep_islands()
        events = [(s['push_type'], s['payload']['aps'].get('event')) for s in self.sender.sent]
        self.assertIn(('liveactivity', 'end'), events)    # the old island is ended at once
        self.assertIn(('liveactivity', 'start'), events)  # work goes on: a new one, START_HOLD or not
        self.assertEqual(self.activities(), [])           # the old row is gone; the new one registers itself

    async def test_a_reconnected_tunnel_gets_a_new_reader_at_once(self):
        device = self.devices[0]
        await self.post('register', {'token': PHONE})
        self.service.push.look()
        first = self.service.push.watchers[device]
        connection = self.service.hub.connections[device]
        self.service.hub.connections[device] = object()  # the same computer, a new tunnel connection
        self.service.push.look()
        second = self.service.push.watchers[device]
        self.assertIsNot(first, second)
        self.assertTrue(first.cancelled() or first.cancelling())
        self.service.hub.connections[device] = connection

    async def test_a_refused_route_is_retried_in_a_minute_and_a_break_within_seconds(self):
        device = 'a' * 32
        waits = []

        async def sleep(seconds):
            waits.append(seconds)
            raise asyncio.CancelledError

        class Hub:
            connections = {device: object()}

            def fetch(self, *a, **k):
                raise relay_push.Refused(404)

        clock = lambda: 1761630000.0
        with unittest.mock.patch.object(relay_push.asyncio, 'sleep', sleep):
            with self.assertRaises(asyncio.CancelledError):
                await relay_push.Push(self.store, Hub(), sender=self.sender, clock=clock).watch(device)
        self.assertEqual(waits, [60])  # not the half hour that kept a night unread

        waits.clear()

        class Down(Hub):
            def fetch(self, *a, **k):
                raise ConnectionError()

        with unittest.mock.patch.object(relay_push.asyncio, 'sleep', sleep):
            with self.assertRaises(asyncio.CancelledError):
                await relay_push.Push(self.store, Down(), sender=self.sender, clock=clock).watch(device)
        self.assertEqual(waits, [5])


class ProtocolAndMetaTableTests(unittest.IsolatedAsyncioTestCase):
    """Additive tables (push_phone_protocol, push_agent_meta) and phone protocol registration without changing
    existing table columns."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = Identity(Path(self.tmp.name) / 'state.sqlite3')
        self.hub = type('Hub', (), {'connections': {}})()
        self.sender = FakeSender()
        self.push = relay_push.Push(self.store, self.hub, sender=self.sender, clock=lambda: 1_800_000_000.0)

    def tearDown(self):
        self.tmp.cleanup()

    def test_additive_tables_created_and_existing_tables_keep_exact_columns(self):
        with self.store.connect() as db:
            tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            self.assertIn('push_phone_protocol', tables)
            self.assertIn('push_agent_meta', tables)
            phone_cols = [r[1] for r in db.execute('PRAGMA table_info(push_phones)')]
            act_cols = [r[1] for r in db.execute('PRAGMA table_info(push_activities)')]
            conv_cols = [r[1] for r in db.execute('PRAGMA table_info(push_conversations)')]
        self.assertEqual(len(phone_cols), 11)
        self.assertEqual(phone_cols, ['id', 'owner', 'platform', 'environment', 'token', 'label', 'version',
                                      'created', 'refreshed', 'result', 'language'])
        self.assertNotIn('protocol', phone_cols)
        self.assertNotIn('app_name', act_cols)
        self.assertNotIn('app_name', conv_cols)

    def test_register_records_protocol_defaults_to_one_and_updates_on_reregister(self):
        self.push.register('owner-1', {'token': PHONE})
        self.assertEqual(self.push.protocol_of({'token': PHONE}), 1)
        self.push.register('owner-1', {'token': PHONE, 'protocol': '2'})
        self.assertEqual(self.push.protocol_of({'token': PHONE}), 2)
        self.push.register('owner-1', {'token': OTHER, 'protocol': 2})
        self.assertEqual(self.push.protocol_of({'token': OTHER}), 2)
        # Missing row in push_phone_protocol (e.g. phone registered by old code) defaults to 1.
        with self.store.connect() as db:
            db.execute('DELETE FROM push_phone_protocol WHERE token=?', (OTHER,))
        self.assertEqual(self.push.protocol_of({'token': OTHER}), 1)

    def test_remember_meta_and_agent_meta_preserve_non_empty_fields(self):
        self.assertEqual(self.push.agent_meta('testing'), {})
        self.push.remember_meta('testing', {'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic'})
        self.assertEqual(self.push.agent_meta('testing'),
                         {'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic'})
        # A later event with only app_name keeps stored color/icon intact.
        self.push.remember_meta('testing', {'app_name': '测试助手2'})
        self.assertEqual(self.push.agent_meta('testing'),
                         {'app_name': '测试助手2', 'app_color': '#7C3AED', 'app_icon': 'generic'})
        # An event with no metadata writes nothing for legacy apps.
        self.push.remember_meta('claude', {'kind': 'done', 'app': 'claude'})
        self.assertEqual(self.push.agent_meta('claude'), {})


class AgentPushTests(unittest.IsolatedAsyncioTestCase):
    """Step 3: APP_ID validation, min_protocol filtering, optional teleply n/k/m, app_name titles,
    and rollback compatibility with 9f58f40."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self.tmp.name) / 'state.sqlite3'
        self.store = Identity(self.db_path)
        self.owner = 'owner-test-1'
        self.device = '11' * 16
        with self.store.connect() as db:
            db.execute('INSERT INTO users VALUES (?,?,?)', (self.owner, 'tester', '00' * 16 + ':' + '00' * 64))
            db.execute('INSERT INTO devices VALUES (?,?,?,?,?,?,?,0)',
                       (self.device, self.owner, '测试电脑', '', '', None, None))
        self.hub = type('Hub', (), {'connections': {self.device: object()}})()
        self.sender = FakeSender()
        self.now = 1_800_000_000.0
        self.push = relay_push.Push(self.store, self.hub, sender=self.sender, clock=lambda: self.now)

    def tearDown(self):
        self.tmp.cleanup()

    async def test_unknown_app_allowed_by_regex_and_invalid_ids_rejected_across_all_three_gates(self):
        self.push.register(self.owner, {'token': PHONE, 'protocol': '2'})
        # Valid custom ids: single char, underscores/dashes/digits, 32-char boundary.
        max_id = 'a' + 'b' * 31
        for idx, app in enumerate(('testing', 'a', 'helper_1-x', max_id)):
            await self.push.deliver(self.device, {
                'id': f'ok-{idx}', 'event': 'message', 'kind': 'done', 'app': app,
                'chat': f'c-{idx}', 'min_protocol': 2, 'app_name': f'助手{idx}',
            })
        self.assertEqual([s['payload']['teleply']['a'] for s in self.sender.sent],
                         ['testing', 'a', 'helper_1-x', max_id])

        # Invalid ids rejected by deliver(), snapshot(), and activity().
        self.sender.sent.clear()
        bad_ids = ['', 'Testing', '1agent', 'bad!id', 'bad id', 'bad/id', 'a' + 'b' * 32, 'abc\n', None, 123]
        for idx, bad in enumerate(bad_ids):
            await self.push.deliver(self.device, {
                'id': f'bad-{idx}', 'event': 'message', 'kind': 'done', 'app': bad, 'chat': 'c-bad', 'min_protocol': 1,
            })
            with self.assertRaises(ValueError):
                self.push.activity(self.owner, {
                    'op': 'register', 'token': f'{idx + 1:064x}', 'device': self.device,
                    'app': bad, 'chat': 'c-bad', 'environment': 'production', 'state': 'working',
                })
        self.assertEqual(self.sender.sent, [])

        # Chat length (1..200) and snapshot state ('working'/'waiting') limits still enforced.
        await self.push.deliver(self.device, {
            'id': 'bad-chat-empty', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': '', 'min_protocol': 2,
        })
        await self.push.deliver(self.device, {
            'id': 'bad-chat-long', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 'x' * 201, 'min_protocol': 2,
        })
        self.assertEqual(self.sender.sent, [])
        with self.assertRaises(ValueError):
            self.push.activity(self.owner, {
                'op': 'register', 'token': 'aa' * 32, 'device': self.device,
                'app': 'testing', 'chat': 'x' * 201, 'environment': 'production', 'state': 'working',
            })

        # Snapshot accepts valid unknown app + stores its metadata, rejects bad id and invalid state.
        await self.push.deliver(self.device, {
            'id': 'snap-mixed', 'event': 'message', 'kind': 'snapshot',
            'items': [
                {'app': 'antigravity', 'chat': 'ag-1', 'state': 'working', 'started': int(self.now),
                 'title': '测试快照', 'app_name': 'Antigravity', 'app_color': '#4285F4', 'app_icon': '/api/agents/antigravity/icon.png'},
                {'app': 'BadId', 'chat': 'x1', 'state': 'working', 'started': int(self.now)},
                {'app': 'antigravity', 'chat': 'ag-2', 'state': 'done', 'started': int(self.now)},
                {'app': 'antigravity', 'chat': 'x' * 201, 'state': 'working', 'started': int(self.now)},
            ],
        })
        with self.store.connect() as db:
            snapped = [(r['app'], r['chat'], r['state']) for r in db.execute(
                'SELECT app,chat,state FROM push_conversations WHERE app="antigravity" OR app="BadId"')]
        self.assertEqual(snapped, [('antigravity', 'ag-1', 'working')])
        self.assertEqual(self.push.agent_meta('antigravity'),
                         {'app_name': 'Antigravity', 'app_color': '#4285F4', 'app_icon': '/api/agents/antigravity/icon.png'})

        # Valid unknown app accepted by activity() island registration.
        self.assertEqual(self.push.activity(self.owner, {
            'op': 'register', 'token': 'cc' * 32, 'device': self.device,
            'app': 'testing', 'chat': 'c-island', 'environment': 'production', 'state': 'working',
        }), {'ok': True})

    async def test_min_protocol_filters_old_phones_without_blocking_legacy_apps(self):
        old_phone = PHONE
        new_phone = OTHER
        self.push.register(self.owner, {'token': old_phone})                  # legacy phone: protocol=1
        self.push.register(self.owner, {'token': new_phone, 'protocol': '2'}) # new phone: protocol=2

        # Legacy three-app event (no min_protocol): both phones get it.
        await self.push.deliver(self.device, {
            'id': 'leg-1', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1', 'title': '任务一',
        })
        self.assertEqual({s['token'] for s in self.sender.sent}, {old_phone, new_phone})
        self.sender.sent.clear()

        # New assistant with min_protocol=2: only new phone gets it.
        self.now += 20
        await self.push.deliver(self.device, {
            'id': 'new-1', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 't1',
            'title': '测试任务', 'min_protocol': 2, 'app_name': '测试助手',
        })
        self.assertEqual([s['token'] for s in self.sender.sent], [new_phone])
        self.sender.sent.clear()

        # New assistant omitting min_protocol still defaults to 2 so old phones stay shielded.
        self.now += 20
        await self.push.deliver(self.device, {
            'id': 'new-2', 'event': 'message', 'kind': 'done', 'app': 'antigravity', 'chat': 'a1',
        })
        self.assertEqual([s['token'] for s in self.sender.sent], [new_phone])

    async def test_filtered_event_for_old_only_account_does_not_spend_ring_or_rate_limit(self):
        self.push.register(self.owner, {'token': PHONE})  # only an old phone (protocol=1)
        await self.push.deliver(self.device, {
            'id': 't1', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 'c1', 'min_protocol': 2,
        })
        self.assertEqual(self.sender.sent, [])
        self.assertEqual(self.push.hours.get(self.owner, []), [])
        self.assertNotIn(self.owner, self.push.rang)

        # Two seconds later a legacy app finishes: it must still ring with sound.
        self.now += 2
        await self.push.deliver(self.device, {
            'id': 'c1', 'event': 'message', 'kind': 'done', 'app': 'codex', 'chat': 'c2',
        })
        self.assertEqual(len(self.sender.sent), 1)
        self.assertEqual(self.sender.sent[0]['payload']['aps'].get('sound'), 'default')

    async def test_teleply_n_k_m_only_present_when_set_and_titles_use_app_name(self):
        self.push.register(self.owner, {'token': PHONE, 'protocol': '2'})

        # 1. Legacy app without computer-sent metadata -> byte-for-byte identical teleply {d, a, c}.
        await self.push.deliver(self.device, {
            'id': 'm1', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1',
        })
        first = self.sender.sent[-1]['payload']
        self.assertEqual(first['teleply'], {'d': self.device, 'a': 'claude', 'c': 'c1'})
        self.assertEqual(first['aps']['alert']['title'], 'Claude · 测试电脑')
        self.assertEqual(first['aps']['alert']['subtitle'], 'Claude · 测试电脑')

        # 2. New assistant with full metadata -> n/k/m all present, title/subtitle use app_name.
        self.now += 20
        await self.push.deliver(self.device, {
            'id': 'm2', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 't1',
            'min_protocol': 2, 'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic',
        })
        second = self.sender.sent[-1]['payload']
        self.assertEqual(second['teleply'], {
            'd': self.device, 'a': 'testing', 'c': 't1',
            'n': '测试助手', 'k': '#7C3AED', 'm': 'generic',
        })
        self.assertEqual(second['aps']['alert']['title'], '测试助手 · 测试电脑')
        self.assertEqual(second['aps']['alert']['subtitle'], '测试助手 · 测试电脑')

        # 3. Partial metadata (only app_name) -> only n appears, k and m omitted.
        self.now += 20
        await self.push.deliver(self.device, {
            'id': 'm3', 'event': 'message', 'kind': 'done', 'app': 'helper_partial', 'chat': 'p1',
            'title': '实际标题', 'min_protocol': 2, 'app_name': '部分助手',
        })
        third = self.sender.sent[-1]['payload']
        self.assertEqual(third['teleply'], {
            'd': self.device, 'a': 'helper_partial', 'c': 'p1', 'n': '部分助手',
        })
        self.assertEqual(third['aps']['alert']['title'], '实际标题')
        self.assertEqual(third['aps']['alert']['subtitle'], '部分助手 · 测试电脑')

        # 4. Unknown app without any metadata -> fallback title/subtitle uses id, teleply has no n/k/m.
        self.now += 20
        await self.push.deliver(self.device, {
            'id': 'm4', 'event': 'message', 'kind': 'done', 'app': 'helper_bare', 'chat': 'b1',
            'min_protocol': 2,
        })
        fourth = self.sender.sent[-1]['payload']
        self.assertEqual(fourth['teleply'], {'d': self.device, 'a': 'helper_bare', 'c': 'b1'})
        self.assertEqual(fourth['aps']['alert']['title'], 'helper_bare · 测试电脑')
        self.assertEqual(fourth['aps']['alert']['subtitle'], 'helper_bare · 测试电脑')

    async def test_island_test_update_island_and_record_notice_use_app_name_without_key_error(self):
        self.push.register(self.owner, {'token': PHONE})                    # old phone: protocol=1
        self.push.register(self.owner, {'token': OTHER, 'protocol': '2'})   # new phone: protocol=2
        self.push.remember_meta('testing', {'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic'})

        # 1. Computer-wide island (app='') -> island_test must not raise KeyError.
        self.push.activity(self.owner, {
            'op': 'register', 'token': '10' * 32, 'device': self.device,
            'app': '', 'chat': '', 'environment': 'production', 'state': 'working',
            'since': str(int(self.now)), 'turn': str(int(self.now)),
        })
        res = await self.push.island_test(self.owner, {'device': self.device})
        self.assertTrue(res['ok'])
        self.assertEqual(self.sender.sent[-1]['payload']['aps']['alert']['title'], '测试电脑')

        # 2. Unknown-app island -> island_test uses stored app_name, no KeyError.
        self.now += 5
        self.push.activity(self.owner, {
            'op': 'register', 'token': '20' * 32, 'device': self.device,
            'app': 'testing', 'chat': 't-island', 'environment': 'production', 'state': 'working',
            'since': str(int(self.now)), 'turn': str(int(self.now)),
        })
        res2 = await self.push.island_test(self.owner, {'device': self.device})
        self.assertTrue(res2['ok'])
        self.assertEqual(self.sender.sent[-1]['payload']['aps']['alert']['title'], '测试助手 · 测试电脑')

        # 3. Legacy per-conversation island finishing for unknown app -> update_island fallback title & record_notice
        #    use stored metadata, and record_notice filters out the protocol=1 phone.
        self.sender.sent.clear()
        with self.store.connect() as db:
            db.execute('DELETE FROM push_activities WHERE app=""')
            row = dict(db.execute(
                'SELECT a.*, d.label FROM push_activities a JOIN devices d ON d.id=a.device '
                'WHERE a.app="testing" AND a.chat="t-island"').fetchone())
        await self.push.update_island(row, 'waiting', int(self.now), int(self.now), alert=True, priority=10)
        self.assertEqual(self.sender.sent[-1]['payload']['aps']['alert']['title'], '测试助手 · 测试电脑')

        self.sender.sent.clear()
        self.now += relay_push.END_AFTER + 5
        with self.store.connect() as db:
            db.execute('UPDATE push_activities SET state="done", since=? WHERE id=?', (int(self.now - relay_push.END_AFTER - 1), row['id']))
        await self.push.sweep_islands()
        alerts = [s for s in self.sender.sent if s['push_type'] == 'alert']
        self.assertEqual([s['token'] for s in alerts], [OTHER])
        self.assertEqual(alerts[0]['payload']['aps']['alert']['subtitle'], '测试助手 · 测试电脑')
        self.assertEqual(alerts[0]['payload']['teleply'], {
            'd': self.device, 'a': 'testing', 'c': 't-island',
            'n': '测试助手', 'k': '#7C3AED', 'm': 'generic',
        })

    async def test_apple_never_sees_an_android_phone_and_its_errors_leave_it_alone(self):
        """design-2 2.2: only platform='ios' goes to APNs; an Android row is never sent there, and an answer about
        the iPhone must not drop it."""
        self.push.register(self.owner, {'token': PHONE})
        with self.store.connect() as db:  # an Android row as register() will write it from step 2 on
            db.execute('INSERT INTO push_phones (id,owner,platform,environment,token,label,version,created,'
                       'refreshed,result,language) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
                       ('phone-android', self.owner, 'android', 'relay', ANDROID, 'Pixel 9', '1.0.10',
                        self.now, self.now, '', 'zh-Hans'))
        self.sender.answers = [(410, 'Unregistered')]
        await self.push.deliver(self.device, {'id': 'a1', 'event': 'message', 'kind': 'done',
                                              'app': 'claude', 'chat': 'c1'})
        self.assertEqual([s['token'] for s in self.sender.sent], [PHONE])  # the Android fingerprint never went
        with self.store.connect() as db:
            kept = [dict(r) for r in db.execute('SELECT * FROM push_phones')]
        self.assertEqual([row['platform'] for row in kept], ['android'])   # the dead iPhone dropped, the Android kept
        # even asked directly, send() never hands an Android row to Apple
        self.sender.sent.clear()
        status, _ = await self.push.send(dict(kept[0]), {'aps': {}}, '', self.now + 60)
        self.assertEqual(self.sender.sent, [])
        self.assertNotEqual(status, 200)

    async def test_rollback_old_9f58f40_relay_push_runs_cleanly_on_new_database(self):
        """Prove rollback safety: a database created and written by the new relay_push.py still works with the
        deployed 9f58f40 relay_push.py (register, deliver, activity, island_test), leaving the additive tables intact."""
        repo = Path(__file__).resolve().parents[1]
        proc = subprocess.run(['git', '-C', str(repo), 'show', '9f58f40:relay_push.py'],
                              capture_output=True, text=True, encoding='utf-8')
        if proc.returncode != 0 or not proc.stdout:
            self.skipTest('git commit 9f58f40 unavailable in this environment')

        # Step 1: Exercise the NEW relay_push.py so both new tables are populated and normal tables have rows.
        self.push.register(self.owner, {'token': PHONE})
        self.push.register(self.owner, {'token': OTHER, 'protocol': '2'})
        await self.push.deliver(self.device, {
            'id': 'new-ev-1', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 't1',
            'min_protocol': 2, 'app_name': '测试助手', 'app_color': '#7C3AED', 'app_icon': 'generic',
        })
        await self.push.deliver(self.device, {
            'id': 'new-ev-2', 'event': 'message', 'kind': 'done', 'app': 'claude', 'chat': 'c1',
        })
        self.push.activity(self.owner, {
            'op': 'register', 'token': '30' * 32, 'device': self.device,
            'app': 'claude', 'chat': 'c1', 'environment': 'production', 'state': 'working',
            'since': str(int(self.now)), 'turn': str(int(self.now)),
        })

        # Confirm push_phones still has 11 columns before rolling back.
        with self.store.connect() as db:
            self.assertEqual(len(db.execute('PRAGMA table_info(push_phones)').fetchall()), 11)
            self.assertEqual(db.execute('SELECT count(*) FROM push_phone_protocol').fetchone()[0], 2)
            self.assertEqual(db.execute('SELECT count(*) FROM push_agent_meta').fetchone()[0], 1)

        # Step 2: Load the exact 9f58f40 relay_push.py into the temporary directory and run it against the SAME DB.
        old_path = Path(self.tmp.name) / 'relay_push_9f58f40.py'
        old_path.write_text(proc.stdout, encoding='utf-8')
        spec = importlib.util.spec_from_file_location('relay_push_9f58f40', old_path)
        old_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(old_mod)

        old_sender = FakeSender()
        old_clock = self.now + 120
        old_push = old_mod.Push(self.store, self.hub, sender=old_sender, clock=lambda: old_clock)

        # Old register() (11-column INSERT INTO push_phones VALUES) and update existing phone both succeed.
        third_phone = 'ef' * 32
        old_push.register(self.owner, {'token': third_phone, 'label': 'OldPhone', 'version': '0.6.6'})
        old_push.register(self.owner, {'token': PHONE, 'label': 'UpdatedPhone', 'version': '0.6.6'})

        # Old deliver() sends legacy notifications normally and silently ignores unknown apps.
        await old_push.deliver(self.device, {
            'id': 'old-ev-1', 'event': 'message', 'kind': 'done', 'app': 'codex', 'chat': 'cx-1', 'title': '回退测试',
        })
        self.assertEqual({s['token'] for s in old_sender.sent}, {PHONE, OTHER, third_phone})
        self.assertEqual(old_sender.sent[0]['payload']['teleply'], {'d': self.device, 'a': 'codex', 'c': 'cx-1'})

        old_sender.sent.clear()
        await old_push.deliver(self.device, {
            'id': 'old-ev-2', 'event': 'message', 'kind': 'done', 'app': 'testing', 'chat': 't2',
        })
        self.assertEqual(old_sender.sent, [])

        # Old island_test() works on the legacy island row.
        res = await old_push.island_test(self.owner, {'device': self.device})
        self.assertTrue(res['ok'])
        self.assertEqual(old_sender.sent[0]['payload']['aps']['alert']['title'], 'Claude · 测试电脑')

        # Additive tables remain untouched after rollback.
        with self.store.connect() as db:
            self.assertEqual(db.execute('SELECT protocol FROM push_phone_protocol WHERE token=?', (OTHER,)).fetchone()[0], 2)
            self.assertEqual(db.execute('SELECT name FROM push_agent_meta WHERE app="testing"').fetchone()[0], '测试助手')


if __name__ == '__main__':
    unittest.main()
