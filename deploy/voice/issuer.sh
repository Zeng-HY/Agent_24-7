#!/usr/bin/env bash
set -euo pipefail
action=${1:-}
case "$action" in add|remove|list) ;; *) echo 'issuer.sh add|remove|list'; exit 2;; esac
name=${2:-}
if [[ "$action" != list && -z "$name" ]]; then
    read -r -p '签发站名 [cn]：' name
    name=${name:-cn}
fi
if [[ "$action" == add ]]; then
    read -r -p '公钥（base64）：' public
    read -r -p '回报地址 [https://app.pocketagentdesk.com/voice/usage]：' url
    url=${url:-https://app.pocketagentdesk.com/voice/usage}
    read -rs -p '回报口令：' credential
    echo
fi
python3 - "$action" "$name" "${public:-}" "${url:-}" 3<<<"${credential:-}" <<'PY'
import base64, fcntl, json, os, re, shutil, sys, tempfile
from pathlib import Path
from urllib.parse import urlsplit
action, name, public, url = sys.argv[1:]
path = Path('/etc/teleply-voice/issuers.json')
with path.with_suffix('.lock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    issuers = json.loads(path.read_text()) if path.exists() else {}
    if action == 'list':
        for issuer in sorted(issuers):
            print(issuer, issuers[issuer]['report_url'])
        sys.exit()
    if not re.fullmatch('[A-Za-z0-9_-]{1,64}', name):
        sys.exit('站名无效')
    if action == 'remove':
        if name not in issuers:
            sys.exit('找不到签发站')
        del issuers[name]
    else:
        token = os.fdopen(3).readline().rstrip('\n')
        parts = urlsplit(url)
        if (len(base64.b64decode(public, validate=True)) != 32 or not token or
                parts.scheme != 'https' or not parts.hostname or parts.username or parts.password or parts.query or parts.fragment):
            sys.exit('签发站资料无效')
        issuers[name] = dict(public_key=public, report_url=url, report_token=token)
    with tempfile.NamedTemporaryFile(dir=path.parent, mode='w', delete=False) as out:
        json.dump(issuers, out)
    shutil.chown(out.name, user='teleply-voice', group='teleply-voice')
    os.replace(out.name, path)
PY
if [[ "$action" != list ]] && systemctl is-active --quiet teleply-voice; then
    systemctl restart teleply-voice
fi
