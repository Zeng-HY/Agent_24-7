# 11-29 电脑端：后装的助手，手机上一直看不到

一条 DeepSeek 线：电脑端（分支 `pc61`，起点 agent-registry `eca2621`，即已发布的 Windows dev.60）。版本号和更新说明由合并的人改，这条线不改。

## 1 查到的事实

- 11-29 一位安卓用户说：刚下载装好 Antigravity，手机上看不到它。
- 电脑端「这台电脑有哪些助手」由 `remote.py` 的 `machine_facts(cfg)`（约 1210 行）算出：`remote_config.json` 里写了 `apps` 就用它；没写就走 `machines.installed_apps()` → `agents/registry.installed()` → 每个助手自己的 `detect()`。Antigravity 的 `detect()`（`agents/antigravity.py` 约 1369 行）只看 `~/.gemini/antigravity/conversation_summaries.db` 在不在。
- 这份名单在服务启动时算一次：`remote.py` 约 1293 行 `server.machine = machine_facts(cfg)`。
- 之后只有打开网页（`/`，约 559 行）时，`_recheck_apps()` 才重算。手机走的路都不重算，它们都经过 `_visible_apps()`（约 362 行），读的是旧的 `self.server.machine["apps"]`：
  - `GET /api/agents`（约 571 行）：助手说明书；
  - `GET /api/chats`（约 699 行）：对话列表；
  - `GET /api/chat/projects`（约 738 行）：侧栏分组，`tree["apps"]` 按 `_visible_apps()` 过滤。
- 所以：遥应电脑端开着时才装的助手，或者助手的数据文件后来才出现（比如 Antigravity 第一次聊天以后才有 `conversation_summaries.db`），在手机上一直看不到，直到电脑端重启，或者有人打开一次网页版。
- 其他用这份名单的地方都是现读的：`archives` 和 `usage` 拿的是 `lambda: server.machine["apps"]`（约 1287、1288 行），名单一换它们就跟着变。通知（`notify.py`）用的是 `registry.load()`，不受这份名单影响。中转连接（`relay_agent.py`）不发名单。
- 手机端不用改：安卓侧栏的助手来自 `/api/chat/projects`（`ReaderViewModel.loadTree` → `treeApps`，打开侧栏时最多 15 秒问一次），列表来自 `/api/chats`。电脑端名单一更新，手机下次来问就能看到。只是 `/api/agents` 的说明书，手机只在电脑版本变了、重开 App、或点「重试」时才重读；在那之前，新出现的助手按「通用助手」的样子显示。这次不改手机。

## 2 要做的

1. 手机来问时也重看名单，但不是每次都看：同一台电脑最多 30 秒看一次。`detect()` 只是查几个文件，30 秒一次足够便宜。
   - 在 `remote.py` 加一个「到时间才重看」的方法，比如 `_recheck_apps_if_due()`。时间戳和锁放在 server 上，用 `time.monotonic()` 计时，不受电脑时钟影响。
   - 锁用不等待的方式拿：拿不到，说明别的请求正在重看，这次直接用旧名单。
   - 在 `_visible_apps()` 开头调用它。这样 `/api/agents`、`/api/chats`、`/api/chat/projects`，以及以后用 `_visible_apps()` 的地方都覆盖到。
   - 打开网页时照旧马上重看（`_recheck_apps()` 的行为不变），重看完也记下时间。
2. `remote_config.json` 里写了 `apps` 的，照旧以它为准（`machine_facts` 不变）。
3. 名单变了（多了或少了助手）时，用 `self.server.log` 写一行，例如「助手：这台电脑现在有 codex、claude、antigravity（新出现 antigravity）」，少了就写「（不见了 xxx）」。没变不写。日志里只写助手的 id，不写别的。网页触发的重看也一样写。
4. `on_apps_rechecked` 会跟着多调用几次。DeepSeek 的 `events.start()` 在线程已经在跑时直接返回（`deepseek_control.py` 约 821 行），重复调用是安全的；改完再确认一遍别的助手没有不能重复调用的。
5. 不改：各助手 `detect()` 的判断规则；手机端；网页；`/api/status`。`ui_version` 一个字都不能动，手机拿它判断电脑有没有升级。

## 3 测试

用假的单调时钟和假的 `detect()`，不真等 30 秒。已有的相关测试在 `tests/test_agents.py`、`tests/test_machines.py`。

- 服务启动时没有 antigravity；之后它的 `detect()` 变成 True。不到 30 秒的手机请求仍用旧名单；过了 30 秒，`/api/agents`、`/api/chats`、`/api/chat/projects` 都带上 antigravity。
- 助手不见了（`detect()` 变 False）：过 30 秒后名单去掉它。
- `remote_config.json` 写了 `apps`：名单不随 `detect()` 变。
- 名单变了写一行日志，没变不写；日志里只有助手 id。
- 两个请求同时到：只重看一次。
- 老手机（协议 1）照旧只看到老助手。
- 打开网页照旧马上重看。
- `tests/test_action_golden.py` 必须通过。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。不推送、不合并、不打包、不安装。

## 5 结果

（待填）
