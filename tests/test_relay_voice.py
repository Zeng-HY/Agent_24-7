import base64
import hashlib
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from aiohttp.test_utils import TestClient, TestServer
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from relay_identity import Identity
from relay_service import Service, COOKIE


class RelayTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        temp = self.enterContext(TemporaryDirectory())
        root = Path(temp)
        key = base64.b64encode(Ed25519PrivateKey.generate().private_bytes_raw()).decode()
        self.token = os.urandom(20).hex()
        servers = json.dumps([dict(name='test', url='wss://voice.test/v1/dictate', on=True,
            token_sha256=hashlib.sha256(self.token.encode()).hexdigest())])
        self.enterContext(patch.dict(os.environ, AR_VOICE_PASS_KEY=key, AR_VOICE_SERVERS=servers))
        self.store = Identity(root/'db')
        self.service = Service('https://relay.test',self.store)
        self.client = TestClient(TestServer(self.service.app))
        await self.client.start_server()
        self.addAsyncCleanup(self.client.close)
        self.owner = 'test-owner'
        self.headers = {'Host':'relay.test','Origin':'https://relay.test',
                        'Cookie':COOKIE+'='+self.store.start_session(self.owner)}

    async def issue(self):
        return await self.client.post('/account/voice-pass', headers=self.headers)

    async def test_eligibility_and_state(self):
        self.assertEqual((await (await self.issue()).json())['error'], 'not_pro')
        for until, expected in [('2000-01-01',403),('2099-01-01',200)]:
            with self.store.connect() as db:
                db.execute('INSERT OR REPLACE INTO voice_plans VALUES (?,?,?,?)',(self.owner,'pro',until,'manual'))
            self.assertEqual((await self.issue()).status, expected)
            data = await (await self.client.get('/account/state', headers=self.headers)).json()
            self.assertEqual(data['pro_until_date'], until)
            self.assertEqual(data['pro_until'], 4070995200 if expected == 200 else 0)
        for path in ('config','state'):
            data = await (await self.client.get('/account/'+path,headers=self.headers)).json()
            if path == 'config':
                self.assertTrue(data['voice']['enabled'])
            else:
                self.assertEqual(data['plan'],'pro')
                self.assertEqual(data['voice']['used_s'],0)
        self.service.voice.cap = 0
        self.assertEqual((await (await self.issue()).json())['error'], 'quota')
        self.service.voice.servers.clear()
        self.assertEqual((await self.issue()).status,404)

    async def test_invalid_config_still_serves_accounts(self):
        for field, value in [('AR_VOICE_PASS_KEY', '??'), ('AR_VOICE_SERVERS', '{'),
                             ('AR_VOICE_SERVERS', '[{}]'), ('AR_VOICE_CAP_S', 'oops')]:
            with self.subTest(field=field), patch.dict(os.environ, {field: value}):
                with self.assertLogs('relay_voice', level='WARNING') as logs:
                    service = Service('https://relay.test', self.store)
                self.assertEqual(len(logs.output), 1)
                async with TestClient(TestServer(service.app)) as client:
                    config = await client.get('/account/config', headers=self.headers)
                    self.assertEqual(config.status, 200)
                    self.assertNotIn('voice', await config.json())
                    response = await client.post('/account/voice-pass', headers=self.headers)
                    self.assertEqual(response.status, 404)

    async def test_rate(self):
        for _ in range(10):
            self.assertEqual((await self.issue()).status,403)
        self.assertEqual((await self.issue()).status,429)

    async def test_report(self):
        headers = {'Host':'relay.test'}
        data = dict(rid='first',acct='a'*16,pid='test',seconds=3,segments=1,at=1706745599)
        async def post():
            return await self.client.post('/voice/usage',json=data,headers=headers)
        self.assertEqual((await post()).status,401)
        headers['Authorization'] = 'Bearer ' + self.token
        for _ in range(2):
            self.assertEqual((await post()).status,200)
        data.update(at=data['at']+1,rid='next')
        self.assertEqual((await post()).status,200)
        with self.store.connect() as db:
            self.assertEqual([tuple(r) for r in db.execute('SELECT month,seconds,recordings FROM voice_usage ORDER BY month')],
                             [('2024-01',3,1),('2024-02',3,1)])
