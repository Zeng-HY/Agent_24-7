#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
[[ $(id -u) == 0 ]] || { echo '用 sudo 运行'; exit 1; }
getent passwd teleply-voice >/dev/null || useradd --system --home-dir /var/lib/teleply-voice --shell /usr/sbin/nologin teleply-voice
apt-get update
if ! apt-cache show caddy >/dev/null 2>&1; then
    apt-get install -y ca-certificates curl gnupg debian-keyring debian-archive-keyring apt-transport-https
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --batch --yes --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list
    chmod 644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
    apt-get update
fi
apt-get install -y python3-venv caddy
install -d -m 755 /opt/teleply-voice /etc/caddy/sites
install -d -o teleply-voice -g teleply-voice -m 700 /var/lib/teleply-voice
install -d -o root -g teleply-voice -m 750 /etc/teleply-voice
install -m 644 voice_service.py voice.py voice_terms.py voice_sound.py app_paths.py voice_tidy_prompt.txt requirements-voice.txt /opt/teleply-voice/
install -m 755 issuer.sh /opt/teleply-voice/
if [[ ! -e /var/lib/teleply-voice/voice_terms.txt ]]; then
    install -o teleply-voice -g teleply-voice -m 600 voice_terms.txt /var/lib/teleply-voice/
fi
python3 -m venv /opt/teleply-voice/venv
/opt/teleply-voice/venv/bin/python -m pip install -r requirements-voice.txt
envfile=/etc/teleply-voice/env
replace=y
if [[ -e "$envfile" ]]; then
    read -r -p '已经有密钥了，直接回车保留；输入 y 更换 ' replace
fi
if [[ ! -e "$envfile" || "$replace" == [Yy] ]]; then
    read -rs -p 'OpenRouter 密钥：' credential
    echo
    [[ "$credential" =~ ^[a-zA-Z0-9_.-]+$ ]] || { echo '密钥格式无效'; exit 1; }
    tmp=$(mktemp /etc/teleply-voice/env.XXXXXX)
    trap 'rm -f -- "$tmp"' EXIT
    printf 'OPENROUTER_API_KEY=%s\n' "$credential" > "$tmp"
    unset credential
    mv -f -- "$tmp" "$envfile"
    trap - EXIT
fi
if [[ ! -f /etc/teleply-voice/issuers.json ]]; then
    bash issuer.sh add
fi
printf '%s\n' 'import /etc/caddy/sites/*.caddy' > /etc/caddy/Caddyfile
install -m 644 voice.caddy /etc/caddy/sites/voice.caddy
caddy validate --config /etc/caddy/Caddyfile
install -m 644 teleply-voice.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable teleply-voice
if ! systemctl restart teleply-voice || ! timeout 10 bash -c '
    until curl -fsS http://127.0.0.1:8790/healthz 2>/dev/null; do sleep 0.25; done'; then
    echo 'journalctl -u teleply-voice -n 20 --no-pager' >&2
    journalctl -u teleply-voice -n 20 --no-pager
    exit 1
fi
echo
systemctl reload caddy
echo '下一步：用浏览器打开 https://voice.pocketagentdesk.com/healthz'
