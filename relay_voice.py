"""Voice entitlements, short-lived passes and idempotent usage accounting."""
import base64
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit

from aiohttp import web
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def voice_env_path():
    return Path(os.getenv('AR_VOICE_ENV_FILE', '/etc/agent-relay/voice.env'))


def read_voice_env():
    try:
        lines = voice_env_path().read_text(encoding='utf-8').splitlines()
    except FileNotFoundError:
        return {}
    values = {}
    for line in lines:
        if line.strip() and not line.lstrip().startswith('#'):
            name, value = line.split('=', 1)
            values[name] = json.loads(value) if value.startswith('"') else value
    return values


def valid_server(row):
    if not isinstance(row, dict) or not all(isinstance(row.get(k), str) and row[k]
            for k in ('name', 'url', 'token_sha256')):
        return False
    url = urlsplit(row['url'])
    return (url.scheme in ('ws', 'wss') and bool(url.hostname) and type(row.get('on')) is bool
            and re.fullmatch('[0-9a-f]{64}', row['token_sha256']))


def encoded(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


class RelayVoice:
    def __init__(self, store):
        self.store = store
        self.key = None
        self.servers = []
        self.cap = 36000
        try:
            if any(name in os.environ for name in ('AR_VOICE_PASS_KEY', 'AR_VOICE_SERVERS',
                                                   'AR_VOICE_ISSUER', 'AR_VOICE_CAP_S')):
                key = base64.b64decode(os.environ['AR_VOICE_PASS_KEY'], validate=True)
                signer = Ed25519PrivateKey.from_private_bytes(key)
                servers = json.loads(os.environ['AR_VOICE_SERVERS'])
                issuer = os.getenv('AR_VOICE_ISSUER', 'cn')
                cap = int(os.getenv('AR_VOICE_CAP_S', '36000'))
                if (not isinstance(servers, list) or not all(map(valid_server, servers))
                        or not re.fullmatch('[A-Za-z0-9_-]{1,64}', issuer) or cap < 0):
                    raise ValueError
                self.key, self.signer, self.servers = key, signer, servers
                self.cap, self.issuer = cap, issuer
        except Exception:
            logging.getLogger(__name__).warning('语音配置无效，语音已关闭')
        self.ensure_tables(store)

    @staticmethod
    def ensure_tables(store):
        with store.connect() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS voice_plans(account TEXT PRIMARY KEY, plan TEXT, pro_until TEXT, source TEXT);
                CREATE TABLE IF NOT EXISTS voice_usage(acct TEXT, month TEXT, seconds INTEGER, recordings INTEGER,
                    PRIMARY KEY(acct,month));
                CREATE TABLE IF NOT EXISTS voice_reports(rid TEXT PRIMARY KEY, at INTEGER);
            """)

    def config(self):
        return {'voice': {'enabled': True}} if any(s['on'] for s in self.servers) else {}

    @staticmethod
    def acct(key, owner):
        return hmac.digest(key, owner.encode(), 'sha256')[:8].hex()

    def state(self, owner):
        return self.account_state(self.store, owner, self.key, self.cap)

    @staticmethod
    def account_state(store, owner, key, cap):
        today = datetime.now(timezone.utc).date()
        reset = (today.replace(day=1) + timedelta(days=32)).replace(day=1)
        with store.connect() as db:
            plan = db.execute('SELECT plan,pro_until FROM voice_plans WHERE account=?', (owner,)).fetchone()
            usage = db.execute('SELECT seconds FROM voice_usage WHERE acct=? AND month=?',
                               (RelayVoice.acct(key, owner) if key else '', today.strftime('%Y-%m'))).fetchone()
        until = plan[1] if plan else None
        active = plan and plan[0] == 'pro' and until and until >= today.isoformat()
        expiry = (int(datetime.fromisoformat(until).replace(tzinfo=timezone.utc).timestamp()) + 86400
                  if active else 0)
        return dict(plan='pro' if active else 'free', pro_until=expiry, pro_until_date=until,
                    voice=dict(used_s=usage[0] if usage else 0, cap_s=cap, resets=reset.isoformat()))

    def issue(self, token):
        server = next((s for s in self.servers if s['on']), None)
        if not server:
            raise web.HTTPNotFound()
        owner = self.store.owner(token)
        if not owner:
            raise web.HTTPUnauthorized()
        self.store.rate('voice-pass:' + owner, 10, 60)
        state = self.state(owner)
        if state['plan'] != 'pro':
            return web.json_response({'error':'not_pro'}, status=403)
        left = self.cap - state['voice']['used_s']
        if left <= 0:
            return web.json_response(dict(error='quota', resets=state['voice']['resets']), status=403)
        now = int(time.time())
        claims = dict(v=1, iss=self.issuer, acct=self.acct(self.key, owner), plan='pro', left_s=left, max_rec_s=300,
                      iat=now, exp=now+900, pid=secrets.token_hex(8))
        payload = encoded(json.dumps(claims, separators=(',', ':')).encode())
        prefix = 'v1.' + payload
        return web.json_response({'pass': prefix + '.' + encoded(self.signer.sign(prefix.encode())),
                                  'exp':claims['exp'], 'url':server['url']})

    async def report(self, request):
        auth = request.headers.get('Authorization', '')
        digest = hashlib.sha256(auth[7:].encode()).hexdigest()
        if not auth.startswith('Bearer ') or not any(
                hmac.compare_digest(s['token_sha256'], digest) for s in self.servers):
            raise web.HTTPUnauthorized()
        if request.content_length is None or request.content_length > 4096:
            raise web.HTTPBadRequest()
        data = await request.json()
        if not isinstance(data, dict) or not all(isinstance(data.get(k), str) for k in ('rid','acct','pid')):
            raise web.HTTPBadRequest()
        if (not re.fullmatch('[0-9a-f]{16}', data['acct']) or
                not all(re.fullmatch('[A-Za-z0-9_-]{1,128}', data[k]) for k in ('pid','rid')) or
                not all(type(data.get(k)) is int and 0 <= data[k] <= 2**32 for k in ('at','seconds','segments'))):
            raise web.HTTPBadRequest()
        month = datetime.fromtimestamp(data['at'], timezone.utc).strftime('%Y-%m')
        with self.store.connect() as db:
            if db.execute('INSERT OR IGNORE INTO voice_reports VALUES (?,?)', (data['rid'],data['at'])).rowcount:
                db.execute('INSERT INTO voice_usage VALUES (?,?,?,1) ON CONFLICT(acct,month) DO UPDATE SET '
                           'seconds=seconds+excluded.seconds, recordings=recordings+1',
                           (data['acct'],month,data['seconds']))
        return web.json_response({'ok':True})
