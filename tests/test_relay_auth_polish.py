import importlib.util
import sys
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import zipfile

from aiohttp.test_utils import TestClient, TestServer
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from relay_accounts import TTL, digest
from relay_identity import Identity
from relay_service import COOKIE, Service, read_build


class Requests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.store = Identity(Path(directory)/'db')
        self.store.register('alice', 'initial-password', self.store.grant('invite'))
        self.token = self.store.login('alice', 'initial-password')
        self.headers = {'Host':'relay.test', 'Origin':'https://relay.test', 'Cookie':COOKIE+'='+self.token}
        self.service = Service('https://relay.test', self.store)
        self.client = TestClient(TestServer(self.service.app))
        await self.client.start_server()
        self.addAsyncCleanup(self.client.close)

    def age(self):
        with self.store.connect() as db:
            db.execute('UPDATE sessions SET expires=expires-86401')

    async def test_sliding_cookie(self):
        self.assertEqual(TTL, 2592000)
        with self.store.connect() as db:
            expiry = db.execute('SELECT expires FROM sessions').fetchone()[0]
        self.assertAlmostEqual(expiry-time.time(), TTL, delta=10)
        path = '/account/state'
        response = await self.client.get(path, headers=self.headers)
        self.assertNotIn(COOKIE, response.cookies)
        self.age()
        response = await self.client.get(path, headers=self.headers)
        cookie = response.cookies[COOKIE]
        self.assertEqual(cookie.value, self.token)
        self.assertEqual([cookie[k] for k in ('max-age','path','samesite')], ['2592000','/','Strict'])
        self.assertTrue(cookie['secure'] and cookie['httponly'])
        with self.store.connect() as db:
            expiry = db.execute('SELECT expires FROM sessions WHERE hash=?',(digest(self.token),)).fetchone()[0]
        self.assertAlmostEqual(expiry-time.time(), TTL, delta=10)
        self.assertNotIn(COOKIE, (await self.client.get(path, headers=self.headers)).cookies)

    async def revoke(self, action, data):
        other = self.store.start_session(self.store.owner(self.token))
        self.age()
        response = await self.client.post('/account/'+action, headers=self.headers, json=data)
        self.assertEqual(response.status, 200)
        self.assertEqual(response.cookies[COOKIE]['max-age'], '0')
        self.assertFalse(self.store.valid(self.token))
        self.assertEqual(self.store.valid(other), action=='logout')

    async def test_logout(self):
        await self.revoke('logout', {})

    async def test_password(self):
        await self.revoke('password', {'old':'initial-password','password':'changed-password'})

    async def test_delete(self):
        await self.revoke('delete', {'password':'initial-password'})

    async def test_pin_reset_still_starts_session(self):
        owner = self.store.owner(self.token)
        with self.store.connect() as db:
            db.execute('INSERT INTO account_emails VALUES (?,?)', (owner, 'alice@example.com'))
        code = self.store.email_grant('reset', 'alice@example.com')
        response = await self.client.post('/account/reset', headers={'Host':'relay.test', 'Origin':'https://relay.test'},
                                          json={'email':'alice@example.com', 'pin':code.pin, 'password':'brand-new-password'})
        self.assertEqual(response.status, 200)
        new_cookie = response.cookies[COOKIE]
        self.assertTrue(new_cookie.value)
        self.assertEqual(new_cookie['max-age'], str(TTL))
        self.assertTrue(self.store.valid(new_cookie.value))
        self.assertFalse(self.store.valid(self.token))

    async def test_unexpected(self):
        with patch.object(self.store, 'profile', side_effect=RuntimeError('private details')), self.assertLogs(level='ERROR'):
            response = await self.client.get('/account/state', headers=self.headers)
        self.assertEqual(response.status, 500)
        self.assertEqual(await response.json(), {'error':'服务器出错了，请稍后再试'})
        self.assertEqual(response.headers['Cache-Control'], 'no-store')

    async def test_associations(self):
        package = 'com.pocketagentdesk.teleply'
        prints = [':'.join([c]*32) for c in ('AA','BB')]
        docs = [('apple-app-site-association','AR_APPLE_TEAM_ID','ABCDE12345',
                 {'webcredentials':{'apps':['ABCDE12345.'+package]}}),
                ('assetlinks.json','AR_ANDROID_SHA256',','.join(prints),
                 [{'relation':['delegate_permission/common.handle_all_urls','delegate_permission/common.get_login_creds'],
                   'target':{'namespace':'android_app','package_name':package,'sha256_cert_fingerprints':prints}}])]
        for name, env, value, expected in docs:
            path = '/.well-known/'+name
            for setting in ('', 'invalid', value):
                with patch.dict(os.environ, {env:setting}):
                    for method in ('GET','HEAD'):
                        r = await self.client.request(method,path,headers={'Host':'relay.test'},allow_redirects=False)
                        self.assertEqual(r.status, 200 if setting==value else 404)
                        if method=='HEAD':
                            self.assertEqual(await r.read(), b'')
                        elif setting==value:
                            self.assertEqual(await r.json(), expected)


def test_pack_gates_and_build(tmp_path, monkeypatch):
    root = Path(__file__).resolve().parents[1]
    spec = importlib.util.spec_from_file_location('pack',root/'deploy/relay/pack-027.py')
    pack = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pack)
    monkeypatch.setattr(pack, 'git', lambda *args: 'feature' if '--abbrev-ref' in args else 'dirty' if 'status' in args else 'abc')
    with pytest.raises(SystemExit, match='main'):
        pack.main([])
    with pytest.raises(SystemExit, match='工作区'):
        pack.main(['--allow-branch'])
    flags = ['--allow-branch','--allow-dirty']
    with patch.object(pack.subprocess,'run',side_effect=subprocess.CalledProcessError(1,'pytest')):
        with pytest.raises(subprocess.CalledProcessError):
            pack.main(flags)
    monkeypatch.setattr(pack,'ROOT',tmp_path)
    for name in [*pack.RELAY, *('deploy/relay/'+s for s in pack.DEPLOY),
                 *('deploy/site/'+s for s in pack.SITE), *('static/'+s.name for s in (root/'static').iterdir() if s.is_file())]:
        dest = tmp_path/name
        dest.parent.mkdir(parents=True,exist_ok=True)
        dest.touch()
    pack.main(flags+['--skip-tests'])
    monkeypatch.setattr('relay_service.HERE',tmp_path)
    assert read_build() is None
    with zipfile.ZipFile(next((tmp_path/'dist').glob('*.zip'))) as archive:
        archive.extract('build-info.json',tmp_path)
    build = read_build()
    assert build['branch']=='feature' and build['commit']=='abc' and build['built_at']
