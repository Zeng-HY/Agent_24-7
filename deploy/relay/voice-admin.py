"""Manage the relay's voice credentials from a trusted terminal."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import tempfile
import subprocess
import sys
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


# In a source checkout the relay modules live two directories above this script.
if not Path(__file__).with_name('relay_voice.py').is_file():
    sys.path.append(str(Path(__file__).resolve().parents[2]))
from relay_voice import read_voice_env, voice_env_path


def atomic_write(path, content):
    out = tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w',
                                      encoding='utf-8', newline='\n')
    tmp = Path(out.name)
    try:
        with out:
            out.write(content)
            if os.name == 'posix':
                os.fchmod(out.fileno(), 0o600)
                os.fchown(out.fileno(), 0, 0)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ('init','add-server','on','off','list'):
        command = sub.add_parser(action)
        if action in ('add-server','on','off'):
            command.add_argument('name')
        if action == 'add-server':
            command.add_argument('url')
    args = parser.parse_args()
    if os.name == 'posix' and os.geteuid() != 0:
        parser.error('请使用 sudo 运行 voice-admin.py')
    os.umask(0o077)
    path = voice_env_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    drop = Path(os.getenv('AR_VOICE_DROP_IN', '/etc/systemd/system/agent-relay-027.service.d/voice.conf'))
    # Serialize read-modify-replace across simultaneous administrator sessions.
    with path.with_suffix('.lock').open('a') as lock:
        if os.name == 'posix':
            import fcntl
            fcntl.flock(lock, fcntl.LOCK_EX)
        values = read_voice_env()
        servers = json.loads(values.get('AR_VOICE_SERVERS', '[]'))
        if not drop.exists():
            drop.parent.mkdir(parents=True, exist_ok=True)
            atomic_write(drop, f'[Service]\nEnvironmentFile=-{path}\n')
            if os.name == 'posix':
                try:
                    subprocess.run(['systemctl', 'daemon-reload'], check=True)
                except Exception:
                    drop.unlink()
                    raise
        if args.action == 'list':
            for s in servers:
                print(s['name'], s['url'], 'on' if s['on'] else 'off')
            return
        row = next((s for s in servers if s['name'] == getattr(args, 'name', None)), None)
        if args.action == 'add-server':
            url = urlsplit(args.url)
            if row or url.scheme != 'wss' or not url.hostname or url.username or url.password or url.query or url.fragment:
                parser.error('站名重复或地址无效')
            token = secrets.token_urlsafe(32)
            servers.append(dict(name=args.name, url=args.url, on=False,
                                token_sha256=hashlib.sha256(token.encode()).hexdigest()))
        elif args.action == 'init':
            if 'AR_VOICE_PASS_KEY' not in values:
                private = Ed25519PrivateKey.generate().private_bytes_raw()
                values['AR_VOICE_PASS_KEY'] = base64.b64encode(private).decode()
            signer = Ed25519PrivateKey.from_private_bytes(base64.b64decode(values['AR_VOICE_PASS_KEY'], validate=True))
        else:
            if not row:
                parser.error('找不到语音服务器')
            row['on'] = args.action == 'on'
        values['AR_VOICE_SERVERS'] = json.dumps(servers, separators=(',', ':'))
        values.setdefault('AR_VOICE_ISSUER', 'cn')
        atomic_write(path, ''.join(f'{name}={json.dumps(value, ensure_ascii=False)}\n'
                                   for name, value in values.items()))
        if args.action == 'init':
            print(base64.b64encode(signer.public_key().public_bytes_raw()).decode())
        elif args.action == 'add-server':
            print(token)
        print('要让中转生效，运行 sudo systemctl restart agent-relay-027')


if __name__ == '__main__':
    main()
