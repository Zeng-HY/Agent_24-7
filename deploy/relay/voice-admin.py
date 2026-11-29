"""Manage the relay's voice credentials from a trusted terminal."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import tempfile
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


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
    key = Path(os.getenv('AR_VOICE_PASS_KEY','/etc/agent-relay/voice-pass.key'))
    path = Path(os.getenv('AR_VOICE_SERVERS','/etc/agent-relay/voice-servers.json'))
    os.umask(0o077)
    def permit(file):
        if os.name == 'posix' and os.getuid() == 0:
            import shutil
            shutil.chown(file, user='agent-relay')
    def directory(parent):
        if not parent.exists():
            parent.mkdir(parents=True, mode=0o700)
            permit(parent)
    if args.action == 'init':
        directory(key.parent)
        if not key.exists():
            with key.open('xb') as out:
                out.write(Ed25519PrivateKey.generate().private_bytes_raw())
        key.chmod(0o600)
        permit(key)
        signer = Ed25519PrivateKey.from_private_bytes(key.read_bytes())
        print(base64.b64encode(signer.public_key().public_bytes_raw()).decode())
        return
    directory(path.parent)
    # Serialize read-modify-replace across simultaneous administrator sessions.
    with path.with_suffix('.lock').open('a') as lock:
        if os.name == 'posix':
            import fcntl
            fcntl.flock(lock, fcntl.LOCK_EX)
        servers = json.loads(path.read_text()) if path.exists() else []
        if args.action == 'list':
            for s in servers:
                print(s['name'], s['url'], 'on' if s['on'] else 'off')
            return
        row = next((s for s in servers if s['name'] == args.name), None)
        if args.action == 'add-server':
            url = urlsplit(args.url)
            if row or url.scheme != 'wss' or not url.hostname or url.username or url.password or url.query or url.fragment:
                parser.error('站名重复或地址无效')
            token = secrets.token_urlsafe(32)
            servers.append(dict(name=args.name, url=args.url, on=False,
                                token_sha256=hashlib.sha256(token.encode()).hexdigest()))
        else:
            if not row:
                parser.error('找不到语音服务器')
            row['on'] = args.action == 'on'
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w') as out:
            json.dump(servers, out)
        permit(out.name)
        os.replace(out.name, path)
        if args.action == 'add-server':
            print(token)


if __name__ == '__main__':
    main()
