#!/usr/bin/env bash
# A new 0.27 relay on a server that has none: 海外站 (global) on the Tokyo server, next to the voice service.
#
#     sudo bash install-027.sh --site global --origin https://global.pocketagentdesk.com
#
# It stops, changing nothing, when this server already has a relay (/opt/agent-relay-027 or the account database), so
# it cannot touch the mainland server; a server with a relay is updated with update-027.sh. Same user, folders, unit
# and port as the mainland, so configure-mail.py, configure-push.py, voice-admin.py and update-027.sh work here as they
# are. What differs is in the drop-in site.conf (--origin, --site) and in /etc/agent-relay/site.env (the host that
# update-027.sh asks for). It reads no secrets and prints none.
set -euo pipefail
usage='用法：sudo bash install-027.sh --site global --origin https://global.pocketagentdesk.com'
site=''
origin=''
while [[ $# -gt 0 ]]; do
    case "$1" in
        --site) [[ $# -ge 2 ]] || { echo "$usage"; exit 1; }; site="$2"; shift 2 ;;
        --origin) [[ $# -ge 2 ]] || { echo "$usage"; exit 1; }; origin="$2"; shift 2 ;;
        *) echo "不认识的参数：$1"; echo "$usage"; exit 1 ;;
    esac
done
[[ $(id -u) -eq 0 ]] || { echo '用 sudo 运行'; exit 1; }
[[ $site == cn || $site == global ]] || { echo '--site 只能是 cn 或 global'; echo "$usage"; exit 1; }
[[ $origin =~ ^https://[a-z0-9][a-z0-9.-]*$ ]] || { echo '--origin 要写成 https://域名：小写，不带端口、路径和结尾的 /'; echo "$usage"; exit 1; }
host=${origin#https://}
cd -- "$(dirname -- "$0")"
files=(build-info.json windows-version.json static/theme.js static/theme.css static/favicon.svg static/favicon-dark.svg static/favicon.ico static/icon-maskable-512.png static/apple-touch-icon.png relay_service.py relay_identity.py relay_accounts.py relay_mail.py relay_transport.py relay_targets.py relay_pages.py relay_push.py relay_routing.js relay_voice.py relay_admin.py voice-admin.py relay_account.html relay_account.css relay_account.js requirements-relay.txt)
for file in "${files[@]}" agent-relay-027.service; do test -f "$file" || { echo "包里缺 $file"; exit 1; }; done
for tool in python3 curl systemctl ss; do command -v "$tool" >/dev/null || { echo "这台服务器上没有 $tool"; exit 1; }; done
for taken in /opt/agent-relay-027 /var/lib/agent-relay/accounts.sqlite3 /etc/systemd/system/agent-relay-027.service /etc/systemd/system/agent-relay-027.service.d /etc/agent-relay/site.env "/etc/caddy/sites/$host.caddy"; do
    if [[ -e $taken ]]; then
        echo "这台服务器上已经有 $taken，不是新服务器：什么都没改。装过中转的服务器用 update-027.sh 更新。"
        exit 1
    fi
done
if [[ -n $(ss -Hlnt 'sport = :18771') ]]; then echo '本机 18771 端口已经有程序在用：什么都没改。'; exit 1; fi
# 以上只检查，什么都没改；下面开始装
trap 'echo "第 $LINENO 行出错，停下了。已经装上的留着没删，再运行本脚本会因为 /opt/agent-relay-027 已在而停下；把上面的报错发给我看。"' ERR
getent passwd agent-relay >/dev/null || useradd --system --home-dir /var/lib/agent-relay --shell /usr/sbin/nologin agent-relay
install -d -o agent-relay -g agent-relay -m 700 /var/lib/agent-relay
install -d -o root -g root -m 700 /var/backups/agent-relay /etc/agent-relay
install -d -o root -g root -m 755 /opt/agent-relay-027 /opt/agent-relay-027/static
for file in "${files[@]}"; do
    install -o root -g root -m 644 "$file" "/opt/agent-relay-027/$file"
done
if ! python3 -m venv /opt/agent-relay-027/.venv; then
    apt-get update -qq
    apt-get install -y python3-venv
    python3 -m venv /opt/agent-relay-027/.venv
fi
PIP_CONFIG_FILE=/dev/null PIP_EXTRA_INDEX_URL='' PIP_TRUSTED_HOST='' /opt/agent-relay-027/.venv/bin/python -m pip install --disable-pip-version-check --index-url https://pypi.org/simple -r /opt/agent-relay-027/requirements-relay.txt
install -o root -g root -m 644 agent-relay-027.service /etc/systemd/system/agent-relay-027.service
install -d -o root -g root -m 755 /etc/systemd/system/agent-relay-027.service.d
cat > /etc/systemd/system/agent-relay-027.service.d/site.conf <<EOF
# install-027.sh: this server is the $site site, $origin
[Service]
ExecStart=
ExecStart=/opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/relay_service.py --state /var/lib/agent-relay/accounts.sqlite3 --origin $origin --site $site --port 18771 --trusted-proxy
EOF
chmod 644 /etc/systemd/system/agent-relay-027.service.d/site.conf
printf 'AR_CHECK_HOST=%s\n' "$host" > /etc/agent-relay/site.env
chmod 600 /etc/agent-relay/site.env
systemctl daemon-reload
systemctl enable --now agent-relay-027.service
ready=''
for attempt in {1..30}; do
    if curl --fail --silent --max-time 2 --output /dev/null -H "Host: $host" http://127.0.0.1:18771/account; then
        ready=y
        break
    fi
    sleep 1
done
if [[ -z $ready ]]; then
    echo '中转没起来，Caddy 没动。看 journalctl -u agent-relay-027.service -n 50'
    exit 1
fi
echo "中转在本机 18771 端口起来了：$site 站，$origin"
caddy_block="$host {
    reverse_proxy 127.0.0.1:18771 {
        header_up X-AR-Client-IP {remote_host}
        header_up -Tailscale-User-Login
        flush_interval -1
    }
}"
caddy_site="/etc/caddy/sites/$host.caddy"
if [[ -d /etc/caddy/sites ]] && grep -qxF 'import /etc/caddy/sites/*.caddy' /etc/caddy/Caddyfile 2>/dev/null; then
    printf '%s\n' "$caddy_block" > "$caddy_site"
    chmod 644 "$caddy_site"
    if ! caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile; then
        rm -f -- "$caddy_site"
        echo "Caddy 设置没通过检查，刚写的 $caddy_site 已删掉；中转在本机照常运行。把上面的报错发给我看。"
        exit 1
    fi
    systemctl reload caddy
    echo "Caddy 加上了 $host；证书由 Caddy 自己申请，可能要等一两分钟。"
else
    echo 'Caddy 没改：没有 /etc/caddy/sites，或 /etc/caddy/Caddyfile 里没有 import /etc/caddy/sites/*.caddy 这一行。'
    echo '要让外面连进来，把下面这段加进 Caddy 的设置，再运行 sudo systemctl reload caddy：'
    printf '%s\n' "$caddy_block"
fi
package_dir=$(pwd)
cat <<EOF

装好了。接着照 $package_dir/README-027.md 里「海外站（东京）安装」后面几步做：
- 账号上限：/etc/systemd/system/agent-relay-027.service.d/limits.conf
- 手机域名验证：sudo systemctl edit agent-relay-027.service
- 开邮箱注册：sudo python3 $package_dir/configure-mail.py
- 开 iPhone 通知：sudo /opt/agent-relay-027/.venv/bin/python $package_dir/configure-push.py
- 检查：curl -s $origin/account/config 的回答里要有 "site": "$site"
EOF
