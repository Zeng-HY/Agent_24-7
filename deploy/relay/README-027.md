# 0.27 旁路部署与验收

当前源码实现邮箱注册、设备授权、WSS 接入、每标签页设备路由和统一账号页。注册默认为关闭，只有管理员通过 SMTP 实际收信测试才启用。**本地测试不等于云端已部署，也不等于两台真实电脑验收通过。**

## 服务器迁移

上传 `agent-relay-0.27.0-dev.zip` 到 `/home/admin/`，在 Workbench 分步执行：

```bash
python3 -m zipfile -e /home/admin/agent-relay-0.27.0-dev.zip /home/admin/agent-relay-027
sudo bash /home/admin/agent-relay-027/stage-027.sh
```

旁路服务使用 127.0.0.1:18771。脚本将 SQLite 一致性备份存到 root 私有的 `/var/backups/agent-relay/`，安装独立 Python 环境，进行增量建表并启动新服务；旧服务和 frps 保留。若缺少 python3-venv，仅补装该包，不升级操作系统。已存在安装目录时停止，避免盲目覆盖。

看到旁路就绪后切换已知 Caddy 路由：

```bash
sudo python3 /home/admin/agent-relay-027/switch-027.py
```

脚本验证 Caddy，备份为 `/etc/caddy/Caddyfile.before-027`，替换已知账号服务上游并验证 HTTPS。新账号/设备上游必须保留 Authorization，供独立设备凭据认证；转发到电脑时由应用重新构造受控请求头，不将浏览器认证头直接传给本机。Caddy 覆盖 `X-AR-Client-IP`，应用仅信任直接相连的回环代理；不信任浏览器自行发送的 X-Forwarded-For。

失败自动恢复旧路由。需要主动回退时：

```bash
sudo cp -a /etc/caddy/Caddyfile.before-027 /etc/caddy/Caddyfile
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl reload caddy
```

数据库迁移保留旧表，路由回退无需覆盖数据库。不要将备份恢复到正在被服务写入的数据库；也不要恢复备份而丢弃迁移后新增的账号。

## 开启邮箱注册

```bash
sudo python3 /home/admin/agent-relay-027/configure-mail.py
```

填发信邮箱（QQ、163、126、Gmail、Outlook 等会自动填好服务器）和它的 SMTP 授权码，再把测试邮件里的 6 位代码输回去，注册和找回密码就开了。授权码只在服务器上输入，不要发到聊天、命令参数或 GitHub。注册和找回密码的邮件里有 6 位验证码，在发起的那个页面（手机或电脑绑定窗口）里直接输入即可，邮件里的链接也能用。

## 开启遥应通知（iPhone 推送）

中转替 iPhone 上的遥应向苹果发通知（`relay_push.py`）。电脑只告诉中转"哪个应用、哪个对话、什么事"，中转写成"Claude · 我的电脑：有个对话好了"交给苹果，对话内容不出电脑。没配置密钥时这一块不工作，别的照常。

1. 先测服务器连不连得上苹果（只读）：

```bash
curl -sS -m 10 --http2 -o /dev/null -w '%{http_code} %{http_version}\n' https://api.push.apple.com/3/device/test
```

打出 `405 2` 这样的三位数加 2 就是通的；`000` 加报错就是不通。

2. 照下面"更新服务器"上传新包并运行 `update-027.sh`。它先装新的 Python 库（httpx、h2、cryptography），装不上就什么都不换。
3. 在苹果开发者网站建好推送密钥（环境 Production，类型 Topic Specific，勾 `com.pocketagentdesk.teleply`），把下载的 `.p8` 文件上传到 `/home/admin/`，然后：

```bash
sudo /opt/agent-relay-027/.venv/bin/python /home/admin/agent-relay-027-new/configure-push.py
```

按提示填 `.p8` 的路径和 Key ID（Team ID 默认 `CPSVJ7235A`）。脚本先问苹果一次，苹果收下了才保存：`/etc/agent-relay/push.env`（root 0600）和 systemd 附加设置 `/etc/systemd/system/agent-relay-027.service.d/push.conf`，再重启服务。之后删掉上传的 `.p8` 文件。密钥只在服务器上输入，不发到聊天、命令参数或 GitHub；日志里的手机令牌只有哈希的前 8 位。

关掉：`sudo rm /etc/systemd/system/agent-relay-027.service.d/push.conf`，再 `sudo systemctl daemon-reload` 和 `sudo systemctl restart agent-relay-027.service`。手机登记的令牌留在数据库里，不影响别的功能。

## 换用域名 pocketagentdesk.com

先在阿里云云解析里把 `app`、`@`、`www` 三条 A 记录指向 `8.166.15.235`，再照下面“更新服务器”装好新包（只换代码，中转仍然只认 IP）。然后：

```bash
sudo python3 /home/admin/agent-relay-027-new/switch-domain.py --check
sudo python3 /home/admin/agent-relay-027-new/switch-domain.py
```

第一行只检查，不改动。第二行做这些事，有一步不通过就自动换回：

- 给 Caddy 加上 `app.pocketagentdesk.com`（中转）和 `pocketagentdesk.com`、`www`（网站，装到 `/var/www/pocketagentdesk`），去掉全局的 `auto_https off`，域名的证书由 Caddy 自己申请，http 自动转到 https。IP 站点和它的 Certbot 证书照旧。
- Caddy 从此占用 80 端口。Certbot 续 IP 证书时不再自己占 80，改在 `127.0.0.1:18402` 等着，由 Caddy 把 IP 的验证请求转过去（续期设置里加了 `http01_port`、`http01_address`）。切换时先试运行一次续期，不通过就全部换回。
- 加 systemd 附加设置 `agent-relay-027.service.d/domain.conf`，让中转以域名为主地址、同时认 IP。旧版 App、旧电脑端、旧 FRP 电脑照常走 IP。

以后检查 IP 证书续期，照旧运行 `sudo certbot renew --cert-name 8.166.15.235 --dry-run`。

退回：`sudo python3 /home/admin/agent-relay-027-new/switch-domain.py --rollback`（Caddyfile、Certbot 续期设置、中转附加设置都换回原样）。

## 更新服务器

默认要求当前分支为 main、工作区干净，并在生成压缩包前通过中转测试。请使用已安装测试依赖的 Python。应急时可分别用 `--allow-branch`、`--allow-dirty`、`--skip-tests` 跳过对应检查。

在电脑的源码目录运行 `python deploy/relay/pack-027.py`，把生成的 `dist/agent-relay-0.27.0-dev.zip` 上传到 `/home/admin/`，然后：

```bash
python3 -m zipfile -e /home/admin/agent-relay-0.27.0-dev.zip /home/admin/agent-relay-027-new
sudo bash /home/admin/agent-relay-027-new/update-027.sh
```

换下的文件留在 `/opt/agent-relay-027/previous-时间/`；新文件起不来会自动换回。数据库不用动。

默认 `AR_ACCOUNT_LIMIT=20`、`AR_DEVICE_LIMIT=3`。如需修改，向同一私有环境文件加入这两个配置后重启 `agent-relay-027.service`。只调整数值，不取消认证和限流。发信失败时注册保持不可用；原用户名登录继续可用。

2026-10-31 起账号上限是 200，没有写进邮箱设置文件（`smtp.env` 里有发信密码，不去动它），而是写在单独的附加设置 `/etc/systemd/system/agent-relay-027.service.d/limits.conf`（两行：`[Service]`、`Environment=AR_ACCOUNT_LIMIT=200`）。注意 `EnvironmentFile` 里的同名设置会盖过它，所以调之前先确认 `sudo grep -c '^AR_ACCOUNT_LIMIT' /etc/agent-relay/smtp.env` 是 0。改数字：改这个文件，再 `sudo systemctl daemon-reload && sudo systemctl restart agent-relay-027.service`。核对：`sudo cat /proc/$(systemctl show -p MainPID --value agent-relay-027.service)/environ | tr '\0' '\n' | grep '^AR_ACCOUNT_LIMIT'`。退回默认 20：删掉这个文件，再 daemon-reload 和重启。

## 海外站（东京）安装

海外站是第二个独立的中转，地址 `https://global.pocketagentdesk.com`，装在东京服务器上（Pro 语音那台）。它有自己的账号库，和大陆站 `https://app.pocketagentdesk.com` 互不相通。它和大陆站用同一套文件、同一个系统用户 `agent-relay`、同样的目录、同一个服务 `agent-relay-027.service`、同一个本机端口 18771，所以上面「开启邮箱注册」「开启遥应通知」「更新服务器」用的脚本在东京照样能用。不同的只有两处：附加设置 `/etc/systemd/system/agent-relay-027.service.d/site.conf`（`--origin https://global.pocketagentdesk.com --site global`），和 `/etc/agent-relay/site.env`（`update-027.sh` 检查中转时用的地址）。

`install-027.sh` 只装还没有中转的服务器：`/opt/agent-relay-027` 或账号库 `/var/lib/agent-relay/accounts.sqlite3` 已经在了，它就停下，什么都不改。所以在大陆站上误运行也动不了大陆站。

1. 在东京服务器的 Workbench 里，先确认进对了服务器、还没装过中转：

```bash
ls -d /etc/teleply-voice /opt/agent-relay-027
```

应该只列出 `/etc/teleply-voice`，另一个报找不到。两个都列出来，说明已经装过，停下别往下做；两个都找不到，说明进错了服务器。

2. 在电脑的源码目录打包，再算出压缩包的 SHA-256：

```powershell
python deploy/relay/pack-027.py
(Get-FileHash dist\agent-relay-0.27.0-dev.zip -Algorithm SHA256).Hash.ToLower()
```

3. 把 `dist/agent-relay-0.27.0-dev.zip` 上传到东京服务器的 `/home/admin/`，在 Workbench 运行下面几行。粘贴上一步算出的 64 位 SHA-256，显示 OK 才会解压和安装：

```bash
cd /home/admin
read -rp '粘贴电脑上算出的 SHA-256：' expected
printf '%s  %s\n' "$expected" agent-relay-0.27.0-dev.zip | sha256sum -c - &&
python3 -m zipfile -e agent-relay-0.27.0-dev.zip agent-relay-027 &&
sudo bash agent-relay-027/install-027.sh --site global --origin https://global.pocketagentdesk.com
```

脚本建好系统用户和目录，装好文件和独立的 Python 环境，写好 `site.conf` 和 `site.env`，启动服务，在本机确认中转能回答，再给 Caddy 加上 `/etc/caddy/sites/global.pocketagentdesk.com.caddy` 并重新加载。域名的证书由 Caddy 自己申请，可能要等一两分钟。中转没起来时，脚本停在这一步，不动 Caddy；照它的提示看 `journalctl`。

4. 账号上限和手机域名验证用大陆站的值，在开邮箱注册之前设好。先在**大陆站**运行下面这行，记下 `AR_ACCOUNT_LIMIT`、`AR_APPLE_TEAM_ID`、`AR_ANDROID_SHA256` 三个值（都不是密钥）：

```bash
systemctl show -p Environment --value agent-relay-027.service
```

回到东京服务器，写账号上限，提示时填大陆站的 `AR_ACCOUNT_LIMIT`：

```bash
read -rp '账号上限：' limit
[[ $limit =~ ^[1-9][0-9]*$ ]] && printf '[Service]\nEnvironment=AR_ACCOUNT_LIMIT=%s\n' "$limit" | sudo tee /etc/systemd/system/agent-relay-027.service.d/limits.conf >/dev/null && sudo systemctl daemon-reload && sudo systemctl restart agent-relay-027.service
```

再照下面「手机域名验证」那一节运行 `sudo systemctl edit agent-relay-027.service`，填大陆站的 `AR_APPLE_TEAM_ID` 和 `AR_ANDROID_SHA256`，保存后运行 `sudo systemctl daemon-reload` 和 `sudo systemctl restart agent-relay-027.service`。

5. 开启邮箱注册，和大陆站一样（发信邮箱可以和大陆站用同一个）。这一步做完，海外站就能注册了：

```bash
sudo python3 /home/admin/agent-relay-027/configure-mail.py
```

6. 开启遥应通知：照上面「开启遥应通知（iPhone 推送）」第 1 步先测能不能连上苹果，再把和大陆站同一把 `.p8` 密钥上传到东京服务器的 `/home/admin/`，运行东京这份脚本：

```bash
sudo /opt/agent-relay-027/.venv/bin/python /home/admin/agent-relay-027/configure-push.py
```

做完删掉上传的 `.p8` 文件。

7. 检查：

```bash
curl -s https://global.pocketagentdesk.com/account/config
```

回答里要有 `"site": "global"`；开了邮箱以后还有 `"email_enabled": true`。再用浏览器打开 `https://global.pocketagentdesk.com/account`，能看到登录页，页脚只有「隐私政策」，没有备案号。

以后更新东京的中转，照「更新服务器」那一节做，命令一样；`update-027.sh` 会从 `/etc/agent-relay/site.env` 读出要检查的地址。这一轮海外站不开 Pro 语音，不运行 `voice-admin.py`。

## 电脑与手机

安装 Windows 测试安装包后登录。已有设备在绑定页选择“迁移：原电脑名称”，保持设备 ID 和所属账号；新电脑选择“新增电脑”。授权凭据先保存在当前 Windows 用户的 DPAPI 私有文件中，因此断网后查询授权结果不会重复创建电脑。

新电脑只主动连接 443，不再安装 frpc 或开放新端口。程序保留原桌面服务接口；原 8765 只监听回环。已有源码安装由启动快捷方式识别，配置和常规附件复制到当前用户数据目录，原目录保留。已有可认证的 8765 服务会复用，未知监听者不会被终止。首个 Windows 重新登录测试后核对只剩一个新自启入口。

新页面使用 `/d/设备ID/` 固定当前标签页电脑。旧已打开网页的选择 Cookie 仅作兼容；新页面不会依赖该 Cookie 切换设备。原 frp 设备可通过新入口继续使用。每台电脑真正通过 WSS 连通并验收后，才停旧设备 frps 实例及对应旧入站端口。

Android 0.4.0 移除正常页的原生地址栏和账号主题注入，使用服务器统一页面。先迁移账号服务再用 APK 验收新登录样式；仅安装 APK 不会改变旧服务器 HTML。APK 仍是 debug 测试签名，iOS 工作流未改变。

## 验收与记录边界

本地自动检查覆盖邮箱验证/重置（模拟投递）、DPAPI、真实本地 TLS、两账号 HTTP/隧道流隔离、16 MiB 上传完整性、SSE 撤销、断线后不重放 POST、旧 frp 兼容、浏览器路由及登录布局。真实邮箱投递由上述服务器步骤验证。

现场依次验证：第一台迁移 → 第二台迁移 → 两账号交叉访问拒绝 → 发送和图片上传 → 断网重连 → Windows 重新登录自启 → 撤销测试设备 → 重新绑定。不要对正式工作对话发送测试控制指令。撤销阻止后续请求，无法撤回已经发送给桌面的命令。

最后使用现有 Certbot 配置执行一次 `sudo certbot renew --cert-name 8.166.15.235 --dry-run --run-deploy-hooks`，核对部署后证书与 Caddy 加载证书序列号一致，并用不带 `-k` 的 HTTPS 请求验证。失败时排查具体错误，不循环申请正式证书。

云端终止 TLS，是信任边界；不提供端到端加密。用量是应用层字节计数，不等于云服务商账单。


## 0.27.0-dev.1 电脑端与兼容补丁

账号与电脑菜单使用页面顶层操作面板；旧版连接仅表示旧通道配置仍保留。移除设备是撤销访问，不删除电脑文件。此补丁不改 SMTP 配置或旧隧道端口。

新版 Windows 有状态窗口和托盘菜单。关闭窗口会留在托盘，右键可打开、查看账号、检查更新、切换登录自启、重新绑定或退出。重复双击唤起已有实例；旧客户端仍在运行时提示先退出旧版。绑定请求过期会自动重新申请，仍需用户确认；不会自动重复绑定。

未绑定时可选择旧版文件夹。迁移保留原目录，失败恢复覆盖的目标文件；验证手机连接、附件与 Windows 登录自启后再人工处理旧目录或旧设备记录，不按相同名称自动合并。不要据“在线”一项就删除旧数据。

Windows 更新版本由根目录 `windows-version.json` 维护。递增 build；运行 `deploy/windows/build.ps1` 会生成单文件安装包及 `dist/windows-update.json`，清单记录对应源码提交、文件名、大小与 SHA-256。dev.25 起再运行 `deploy/updates/publish.py windows`：签名清单，把安装包和清单传到阿里云（应用先看阿里云，再看 GitHub），见 `deploy/updates/README.md`。然后把安装包、`windows-update.json`、`windows-update.json.sig` 上传同一个 GitHub Release；测试版本标记 Pre-release。仅上传 Actions 临时产物不会推送更新。

旧版没有检查更新功能，需要手动覆盖安装本版一次。此后用户从托盘检查、下载并确认安装；不会静默下载执行。覆盖更新保留当前安装目录、数据与自启选择。代码哈希校验不等于 Windows 发布者数字签名。


## 0.27.0-dev.2 窗口与网页恢复

首次打开直接在主窗口登录；原生左上角齿轮收纳辅助操作，底部自启为复选框。账号 WebView2 与本地设置视图为同一个窗口内的隔离控件，切换设置保留输入，不保存密码；没有向远端页面开放本机接口。

页面模块监测区分下载失败、执行失败和加载超时。仅对已确认下载失败的模块重试一次；在途超时及已执行出错的脚本不重复执行。Claude 和引用模块按依赖初始化，诊断只记录模块名和失败类型。提示位于导航下方的正常布局中，可关闭；返回 Safari 和模块失败均不自动整页刷新。需要整页刷新时由用户主动选择。

网页资源版本跟随 Windows 构建版本递增，避免不同测试包共用资源标识。此轮未修改设备代理或云端账号服务；网页修复在更新电脑端后生效，手机手动刷新一次即可。WebKit 自动检查不能替代 iPhone Safari 实机验收。


## 0.27.0-dev.3 新标志

程序、安装包、窗口和任务栏换成新标志：黑色圆角方块里一个白色 A，横杠换成一个点，即「已连接」前面的那个点。托盘里的点只在这台电脑连上时亮，未连上时变暗，鼠标停留显示当前状态。手机网页的主屏幕图标同时更换；已添加到 iPhone 主屏幕的需删除后重新添加。全部图标由 `brand/make_icons.py` 生成，安卓和 iOS App 图标在下次构建时生效。

### 手机域名验证

执行 `sudo systemctl edit agent-relay-027.service` 创建 systemd drop-in，填写以下内容。Team ID 为十位大写字母或数字。Android 请填写正式应用签名证书的 SHA-256 指纹（冒号分隔的 32 组十六进制字节）。多个指纹以逗号分隔。

```ini
[Service]
Environment="AR_APPLE_TEAM_ID=ABCDE12345"
Environment="AR_ANDROID_SHA256=<正式证书指纹>"
```

替换示例后保存，执行 `sudo systemctl daemon-reload` 和 `sudo systemctl restart agent-relay-027.service`。通过应用域名的 `/.well-known/apple-app-site-association` 和 `/.well-known/assetlinks.json` 检查结果。相应变量缺失或无效时返回 404。
