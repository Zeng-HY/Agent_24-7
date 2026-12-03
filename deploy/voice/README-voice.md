# 遥应 Pro 语音部署

## 一、大陆站更新中转，登记东京站

大陆站已经运行 0.27。在电脑的源码目录打开 PowerShell，打包并上传。若平时使用 Workbench 上传，也可以把同一份 ZIP 上传到大陆站的 `/home/admin/`。

```powershell
python deploy/relay/pack-027.py
scp dist/agent-relay-0.27.0-dev.zip admin@8.166.15.235:/home/admin/
```

在大陆站 Workbench 解压，运行现有更新脚本。看到“已更新”再继续。

```bash
python3 -m zipfile -e /home/admin/agent-relay-0.27.0-dev.zip /home/admin/agent-relay-027-new
sudo bash /home/admin/agent-relay-027-new/update-027.sh
```

在大陆站依次运行下面两条命令。第一条显示公钥，第二条登记东京站并只显示一次回报口令。把这两项暂存在安全的地方，下一节安装时要分别粘贴。东京站此时处于关闭状态。

```bash
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/voice-admin.py init
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/voice-admin.py add-server tokyo-1 wss://voice.pocketagentdesk.com/v1/dictate
```

**等第二节的公网健康检查通过后**，再回大陆站执行下面三条命令，开启东京站、重启中转并确认服务处于 active 状态。

```bash
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/voice-admin.py on tokyo-1
sudo systemctl restart agent-relay-027
systemctl is-active agent-relay-027
```

## 二、东京站安装语音程序

先确认域名 `voice.pocketagentdesk.com` 已解析到东京服务器，公网可访问 80 和 443 端口。在电脑的干净源码目录打开 PowerShell，打包并记下输出的 SHA-256。提示输入登录账号时，填平时 SSH 登录东京服务器的用户名。

```powershell
python deploy/voice/pack-voice.py
$tokyoUser = Read-Host '东京服务器 SSH 登录账号'
scp dist/teleply-voice-0.1.0.zip "${tokyoUser}@47.79.40.218:teleply-voice-0.1.0.zip"
ssh "${tokyoUser}@47.79.40.218"
```

登录东京服务器后，执行下面命令。粘贴刚才电脑显示的 64 位 SHA-256。显示 OK 后才会解压并开始安装。

```bash
cd ~
read -rp '粘贴电脑上打包时显示的 SHA-256：' expected
printf '%s  %s\n' "$expected" teleply-voice-0.1.0.zip | sha256sum -c - &&
python3 -m zipfile -e teleply-voice-0.1.0.zip teleply-voice-0.1.0 &&
sudo bash teleply-voice-0.1.0/install-voice.sh
```

按提示输入 OpenRouter 密钥，已有密钥就直接回车保留。签发站名直接回车使用 `cn`，粘贴大陆站显示的公钥，回报地址直接回车，最后粘贴大陆站显示的回报口令。输入密钥和口令时屏幕不会显示字符。

安装完成会打印本机健康检查结果。在电脑浏览器打开 https://voice.pocketagentdesk.com/healthz ，看到健康状态后，回大陆站执行第一节最后三条命令。

## 三、给账号开 Pro、查用量、关 Pro

在大陆站终端运行，按提示填账号名（登录用的名字，也可以填账号绑定的邮箱）和到期日。按 UTC 计算，到期日当天全天有效。

```bash
read -rp '账号名或邮箱：' email
read -rp '到期日期（YYYY-MM-DD）：' until
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/relay_admin.py pro "$email" --until "$until"
```

在同一终端查账号状态。`pro_until_date` 是到期日期，`pro_until` 是到期后的 UTC 零点时间戳。`voice.used_s` 和 `voice.cap_s` 分别是本月已用秒数和额度。

```bash
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/relay_admin.py show "$email"
```

要关闭这个账号的 Pro，在同一终端执行下面两条命令，确认方案变成 `free`。

```bash
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/relay_admin.py free "$email"
sudo /opt/agent-relay-027/.venv/bin/python /opt/agent-relay-027/relay_admin.py show "$email"
```
