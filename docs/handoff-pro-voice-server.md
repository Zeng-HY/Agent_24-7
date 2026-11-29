# Pro 语音第一步 · 服务器端：语音程序，加上大陆站的通行证

分支 `pro-voice-server`，工作树 `D:\Personal\agent_remote_lanes\pro-voice-server`。起点是 `relay-android-push` 的 0b3f8d7，大陆站线上跑的就是这个提交。最上面一个提交带了两份文档：总设计 `docs/design-pro-voice.md`（从 `ipad-adapt` 的 05bcdc0 拷来）和本文。

实现：Codex（gpt-6.2-astra）。审核：Claude。iPhone 端在另一条线 `pro-voice-ios` 上同时做。

总设计是说明书，这条线要用的是它的第 4.4 节（安装步骤）、第 5 节（通行证）、第 6 节（语音程序）、第 7 节（中转要加的）。本文只写三件事：这条线的范围、已经查到的事实、怎么验收。本文和总设计不一致的地方，以本文为准。

## 1 做什么、不做什么

做：
- 语音程序 `voice_service.py`，以及它的安装、更新、打包脚本；
- `voice.py` 加一个可选的 `context["before"]`；
- 大陆站中转要加的几样：签发通行证、接收用量回报、`/account/config` 和 `/account/state` 的新字段、`voice-admin.py`、用 `relay_admin.py` 手动开 Pro。

不做：
- 苹果订阅，即总设计第 7 节里的 `apple-verify` 和 `appstore/notifications`；
- 海外站的部署、选站；
- iPhone 和安卓；
- 方案 B。

## 2 已经查到的事实

- **东京服务器已买好。** 阿里云轻量应用服务器，公网 IP 47.79.40.218，系统 Ubuntu 24.04（SSH 欢迎语是 OpenSSH 9.6p1 Ubuntu-3ubuntu13.1）。`voice.pocketagentdesk.com` 还没解析，由用户去加。
- **签名库。** 大陆站的中转已经在用 `cryptography`：`relay_push.py` 做 APNs 的 ES256 签名时用到它。所以通行证用 Ed25519，服务器上不用多装东西。仓库的 `.venv` 里有 aiohttp 3.14.5 和 cryptography 50.0.2，没有 mutagen。
- **音频时长。** 不加第三方库：WAV 用标准库 `wave` 读；m4a 自己读 `moov/mvhd` 盒子里的 timescale 和 duration，几十行代码，要写测试。总设计第 6.5 节里写的 mutagen 作废。
- **词表路径。** `voice_terms.py` 从 `app_paths.DATA` 读词表，`DATA` 由环境变量 `AR_DATA_DIR` 决定。语音程序要在 import 之前设好 `AR_DATA_DIR`（服务器上是 `/var/lib/teleply-voice`），并随包带一份默认词表。先确认 `app_paths.py` 在 Linux 上能 import。
- **中转的打包和部署。** 打包清单在 `deploy/relay/pack-027.py` 的 `RELAY` 和 `DEPLOY` 两个列表里，新文件要加进去。`stage-027.sh` 和 `update-027.sh` 由用户在服务器上运行。
- **另一条线也在改中转。** 另一个会话在 `feat/web-translate-mvp` 上做翻译服务雏形，以后两边要合并。所以：
  - 中转这边的新代码放进新文件 `relay_voice.py`；
  - `relay_service.py` 只加几行，把路由交给它；
  - 账号相关的新数据放进新表，不改已有的表。

## 3 要做的

### 3.1 `voice.py`

- `transcribe` 的提示词末尾加上「前文：」和 `context["before"]`，前文最多 150 字。提示词总长仍不超过 400 字；超了就先从词表末尾删词。
- 不传 `before` 时，发出去的请求和现在一字不差。要写测试比对。

### 3.2 `voice_service.py`（新）

按总设计第 6.1–6.6 节做，另外补充这些：

- **启动参数和版本。** 参数有 `--host`（默认 127.0.0.1）、`--port`、`--state`、`--issuers`；`VERSION = "0.1.0"`。
- **`issuers.json` 的格式：**

  ```json
  {"cn": {"public_key": "<原始 32 字节公钥的 base64>", "report_url": "https://app.pocketagentdesk.com/voice/usage", "report_token": "…"}}
  ```

- **音频格式。** `format` 接受 `m4a` 和 `wav`；测试用 wav。
- **关机（收到 SIGTERM）。** 不再接新连接；正在转写的最多再等 10 秒。待发队列存在磁盘上，下次启动接着发。
- **回报重试。** 分别隔 10 秒、30 秒、1 分钟重试，之后每 5 分钟一次。
- **不打印、不记录的东西：** 录音、文字、标题、目录、密钥、口令、通行证全文。日志里提到通行证时只写 `pid`。

### 3.3 `deploy/voice/`（新）

- **`install-voice.sh`**：可以重复运行。依次做：
  1. 建用户 `teleply-voice`；
  2. 运行 `apt-get install -y python3-venv caddy`（Ubuntu 24.04 自带 caddy，没有的话再加 Caddy 官方源）；
  3. 把文件拷到 `/opt/teleply-voice`，建 venv，按 `requirements-voice.txt` 装依赖（aiohttp、cryptography，固定版本）；
  4. 用 `read -s` 问 OpenRouter 密钥，写入 `/etc/teleply-voice/env`（权限 600，属主 teleply-voice）；文件已存在就先问要不要换；
  5. 问签发站的四项信息：站名（默认 `cn`）、公钥（一行）、回报地址（默认 `https://app.pocketagentdesk.com/voice/usage`）、回报口令（用 `read -s` 输入），写入 `issuers.json`（权限 600）；
  6. `/etc/caddy/Caddyfile` 只写一行 `import /etc/caddy/sites/*.caddy`，语音站点写进 `/etc/caddy/sites/voice.caddy`，以后海外站另放一个文件；
  7. 装好 `teleply-voice.service`（带 `Environment=AR_DATA_DIR=/var/lib/teleply-voice`）并启动，再运行 `systemctl reload caddy`；
  8. 最后打印下一步：用浏览器打开 `https://voice.pocketagentdesk.com/healthz`。

  脚本开头写 `set -euo pipefail`，不开 `set -x`；任何密钥和口令都不回显。
- **`update-voice.sh`**：换程序文件、装依赖、重启。不动 env、issuers 和 Caddy 的设置。
- **`issuer.sh add|remove|list`**：以后加海外站这个签发站时用；`list` 不显示口令。
- **`teleply-voice.service`、`voice.caddy`**。
- **`pack-voice.py`**：在干净的工作树里打出 `dist/teleply-voice-<VERSION>.zip`，最后打印 SHA-256。包里放语音程序需要的最少文件：
  - `voice_service.py`、`voice.py`、`voice_terms.py`、`app_paths.py`；
  - `voice_tidy_prompt.txt`、默认词表、`requirements-voice.txt`；
  - `deploy/voice/` 下的全部文件。

### 3.4 中转（大陆站）

- **`relay_voice.py`（新）：**
  - **两个配置文件。** 私钥路径看 `AR_VOICE_PASS_KEY`（默认 `/etc/agent-relay/voice-pass.key`）；语音服务器名单看 `AR_VOICE_SERVERS`（默认 `/etc/agent-relay/voice-servers.json`，格式 `[{"name","url","token_sha256","on"}]`）。两个文件只要缺一个，就当没开语音：`/account/config` 不加 `voice`，`voice-pass` 回 404。
  - **新表**（建在账号库里）：`voice_plans(account, plan, pro_until, source)`、`voice_usage(acct, month, seconds, recordings)`、`voice_reports(rid primary key, at)`。
  - **`acct` 怎么算。** 用 HMAC-SHA256，密钥是私钥文件的内容，消息是账号内部编号，取结果前 8 字节，写成十六进制。
  - **接口和字段**照总设计第 5、7 节：`POST /account/voice-pass`、`POST /voice/usage`、`/account/config` 里的 `voice`，以及 `/account/state` 里的 `plan`、`pro_until`、`voice`。`cap_s` 默认 36000（可用 `AR_VOICE_CAP_S` 改），`max_rec_s` 默认 300。
  - **`/voice/usage` 的规矩。** 只认 Bearer 口令（比对 sha256，用 `hmac.compare_digest`），不要求会话；按 `rid` 去重；`month` 按 UTC 算。
- **`relay_service.py`**：只加两类改动：几行把上面这些路由交给 `relay_voice.py`；几行把新字段并进 `config` 和 `state` 的回答。
- **`deploy/relay/voice-admin.py`（新）**，子命令：
  - `init`：没有私钥就生成一个（权限 600），打印公钥的 base64；
  - `add-server <name> <url>`：生成回报口令，只打印这一次；存它的 sha256；新登记的默认是 off；
  - `on <name>`、`off <name>`；
  - `list`：不显示口令。
- **`relay_admin.py`（新）**，子命令：`pro <邮箱> --until YYYY-MM-DD`、`free <邮箱>`、`show <邮箱>`（显示方案、到期日、本月用量）。它和中转读同一个状态目录，传参数或环境变量的方式照 `relay_service.py` 的写法。
- **`deploy/relay/pack-027.py`**：把新文件加进打包清单。

### 3.5 测试

- **`tests/test_voice_service.py`**：总设计第 6.7 节列的都要测。OpenRouter 和签发站都用本地起的 aiohttp 假服务代替。
- **`tests/test_relay_voice.py`**：
  - 签发：Pro、免费、过期、额度用完四种情况；
  - 回报：口令不对、重发去重、跨月；
  - `config` 和 `state` 的新字段；
  - 限速。
- **`voice.py`**：不传 `before` 时请求不变；传了时，提示词末尾带前文，总长不超过 400 字。
- **时长**：wav 和 m4a 各测一个。测试里放一个很小的 m4a 样本；生成它不要装新软件，生成不了就手写一个只有 ftyp 和 moov/mvhd 的最小文件。
- **本机端到端**：起中转（测试模式）、语音程序和假 OpenRouter，再模拟手机走一遍：
  1. 领通行证；
  2. 连上 WebSocket；
  3. 发 3 段 wav，再发 `end`；
  4. 收到 3 条 `segment`、1 条 `final`、1 条 `tidy`；
  5. 中转里记上了这次的用量。

  脚本放工作区子文件夹，结果写进第 5 节。
- **已有测试**：全部跑一遍，确认没有弄坏别的。命令是 `D:\Personal\agent_remote\.venv\Scripts\python.exe -m pytest tests -q`，或仓库现在通行的跑法。
- **可选：一次真调用。** 只在设了 `PRO_VOICE_REAL=1` 时才跑：用本机环境变量里的 `OPENROUTER_API_KEY`，发一段几秒钟的合成语音，确认真能转写出来。不打印密钥，花费不到 1 美分。

## 4 规矩

- **草稿放哪。** 草稿、日志、试跑脚本放工作区子文件夹 `F:\Android-Dev\work\20261101-island-duplicates\20261129-pro-voice-server`，仓库里只放要提交的文件。
- **提交前。** `git status` 里只能剩要提交的文件；用 `git add <文件>` 一个一个加，不用 `git add -A` 或 `git add .`。
- **能改什么。** 只改第 3 节列出的文件，以及本文第 5 节。已有测试不改，已有中文一字不改。
- **git 操作。** 不推送、不合并、不切换分支、不用 `git stash`、不碰别的工作树。
- **不装东西。** 不下载、不安装任何软件或 Python 包，仓库 `.venv` 里已有的就够用。
- **服务器和账号一律不碰。** 东京服务器、大陆站服务器、阿里云网站、OpenRouter 网站、域名解析、各种密钥，遇到都停下来等用户。你写的安装和部署脚本只在本机测试，由用户在服务器上运行。
- **秘密不外露。** 任何密钥、口令、通行证全文，都不打印，也不写进日志和提交。
- **PowerShell 和删除。** 不用自动变量当变量名（`$home`、`$HOME`、`$pwd`、`$args`、`$input`、`$host`、`$profile`）。不在自己的文件夹以外递归删除；删除前先打印绝对路径。
- **提交说明。** 用中文写，最后一行写 `Co-Authored-By: Codex (gpt-6.2-astra) <noreply@openai.com>`。可以分几次提交。
- **做完之后。** 在第 5 节写结果，和代码一起提交，然后停下。最后用中文简短汇报：先说结论，再说做了什么、怎么核对的、没做什么、最没把握的地方，一句话说一件事。

## 5 结果（实现的人填）

2026-11-29，本机完成服务器端实现。通行证使用 Ed25519 对 ASCII 字符串 `v1.<payload>` 签名，两段 base64url 都省略填充。手动 Pro 的到期日包含当天，按 UTC 判断。

- 本机端到端通过。测试中转签发通行证，模拟手机连接语音程序，上传三段各 1 秒的 WAV 后发送 end。假 OpenRouter 完成转写和整理，手机收到三条 segment、一条 final、一条 tidy。中转数据库记录 3 秒、1 次录音。
- 14 项新增测试全部通过，含旧请求逐字节比对、签发和限速、跨月去重、通行证校验、并发共享额度、取消、失败重试、段顺序、WAV 和最小 m4a、重启补报。两套管理员命令已用临时配置和账号库试跑。
- 全量 pytest 运行 24 分 24 秒，1020 项通过、6 项跳过、22 项失败（含子测试），另有 54 个子测试通过。全量收集后补充的 3 项语音测试包含在上面的 14 项中。用 8d202f7 的普通源码快照复跑涉及失败的 6 个既有测试文件，同样的 22 项失败。已确认至少一项因缺少 Playwright 的 webkit-2359 可执行文件而失败。
- 服务器依赖写在 `deploy/voice/requirements-voice.txt`，入包后位于顶层。中转打包器会补齐 ZIP 内 stage 和 update 的复制清单。已核对中转包内三个新文件和两份清单，三份语音脚本及两份包内中转脚本均通过 Bash 语法检查。
- 试跑脚本和测试摘要在指定 F 盘工作目录。只使用本地模拟服务，未推送、安装软件、访问线上站点或调用真实 OpenRouter。本机没有可用的 Linux 发行版；已验证设置 AR_DATA_DIR 且无 LOCALAPPDATA 时的源码导入，Ubuntu 安装、文件属主、SIGTERM 和 Caddy 的真实行为仍待部署时验证。

### 复审修改

2026-11-29，在 9cca6ba 上完成本轮修改。

- 大陆站由 systemd 读取 root 私有的 voice.env。配置无效时中转继续提供账号服务，语音不出现在 config 中，签发返回 404。账号工具在 POSIX 上先检查 sudo 权限，打开 SQLite 前降为 agent-relay。Windows 临时配置和账号库试跑通过，涵盖重复 init、登记、开关、查询、开 Pro、查用量和关 Pro。
- pro_until 返回到期日次日 UTC 零点的 Unix 秒，无有效 Pro 时为 0。pro_until_date 保留人可读日期。测试核对了有效和过期两种结果。
- 每段按文件头选择时长解析方式和转写 MIME。回归测试交替发送 m4a、WAV、m4a，核对三段 MIME 和总用量 4 秒。零段及全空转写都返回空 final 和零秒 tidy，整理模型调用数为零。通行证覆盖快 120 秒、快 121 秒、已经到期和超过 900 秒的边界。
- 两份中转部署源脚本只扩充文件清单，打包器直接收录。已检查中转 ZIP 的三个新文件及两份脚本。东京安装和更新重启后最多探测 10 秒，失败输出最近 20 条服务日志；安装时直接回车可保留已有密钥文件。四份改动的 shell 脚本通过 Bash 语法检查。中文部署说明位于 deploy/voice/README-voice.md，沿用语音打包器现有的整目录收录规则。
- 18 项新测试及 4 个配置异常子用例通过。指定 F 盘 e2e.py 已同步改用环境变量传临时测试配置，原端到端验收通过：三段录音、final、tidy、中转入账 3 秒和 1 次录音。pytest 有一条 aiohttp NotAppKeyWarning。本轮按要求未重跑全量旧测试。Ubuntu 上的 systemd 读取配置、实际降权后的 SQLite 文件属主和公网 healthz 尚待部署验证。
