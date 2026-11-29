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

结论：第 2 节 1-5 条都做完了。手机来问时最多每 30 秒重看一次名单，名单变了写一行只有助手 id 的日志；相关测试 200 通过，全量 pytest 1708 通过、3 失败（就是那 3 个老失败）、7 跳过。

**做了什么**

1. `Handler._visible_apps()` 开头调用新的 `_recheck_apps_if_due()`：`server.apps_checked_at`（`time.monotonic()`）距上次看一眼不到 30 秒就直接用旧名单；到点后用 `server.apps_lock.acquire(blocking=False)` 拿锁，拿不到说明别的请求正在看，这次也直接用旧名单（不等待）。`/api/agents`、`/api/chats`、`/api/chat/projects` 都从 `_visible_apps()` 走，一起覆盖；以后再加的接口也自动覆盖。
2. 真正的重看放在新方法 `_look_at_apps()`：用 `machine_facts(self.cfg)` 算名单、换 `server.machine`（新 dict，和原来一样不改共享的老 dict）、记下时间、名单变了写一行日志，再照旧对每个助手调 `on_apps_rechecked(self.server, apps)`。日志只写助手 id，例如「助手：这台电脑现在有 codex、claude、antigravity（新出现 antigravity）」「助手：这台电脑现在有 codex（不见了 claude、antigravity）」；没变不写。
3. `_recheck_apps()`（打开网页）行为照旧：每次都马上重看；只是现在也拿同一把锁、也走 `_look_at_apps()`，所以重看完同样记时间，网页触发的变更也写同一行日志。
4. 启动改成 `start_app_rechecks(server, cfg)`：第一次算名单的同时放上锁和时间戳，启动这次算「上次看过」。服务启动后 30 秒内手机来问直接用启动名单，以后最多 30 秒看一次。
5. 没动 `machine_facts`（`remote_config.json` 写了 `apps` 就照旧以它为准）、各助手 `detect()`、网页和手机端、`/api/status`、`ui_version`、版本号和更新说明。没有新助手时名单不变，接口输出和原来一样（不写日志，返回同样的 JSON）。
6. 重看只在一个由 `main()` 启动的服务上生效：`start_app_rechecks` 放的 `apps_lock` 就是开关。测试里临时拼的假 server 没有它，保持原来的名单，现有测试的假 server 不会被真实 `detect()` 改掉名单。
7. 重看和网页那次重看共用一把锁；`on_apps_rechecked` 在锁里调用，它们都很快、不碰桌面也不等 I/O（DeepSeek 只是在事件线程没跑时启动它，已经在跑就直接返回）。

**`on_apps_rechecked` 核对**

- 实现它的只有 `agents/base.py`（空方法）和 `agents/deepseek.py`；`codex`、`claude`、`antigravity` 和测试助手都用空实现，重复调用没有副作用。
- DeepSeek 的实现在 `self.id in apps` 时调 `deepseek.events.start()` 再 `set_service(server, deepseek.events)`：`deepseek_control.Interactions.start()` 先看工作线程是否还活着，活着就直接返回；`set_service` 只是覆盖同一个对象。每 30 秒多调一次是安全的。
- 网页打开时的重看原来就会调它们，这次只是手机上也会触发；没有新增不能重复调用的路径。

**测试**

`tests/test_machines.py` 新增 `AppsRecheckTests`（9 个用例），用假的单调时钟和假的 `detect()`（替换 `agents.registry.installed`），不真等 30 秒：

1. 启动时只有 codex，之后 detect 出现 antigravity：29.9 秒时 `/api/agents`、`/api/chats` 还是旧名单；到 30 秒后 `/api/agents`、`/api/chats`、`/api/chat/projects` 都带上 antigravity，而且这三下只重看一次；
2. 助手不见了：30 秒后名单去掉；
3. `remote_config.json` 写了 `apps`：名单不随 detect 变，detect 一次都没被问；
4. 名单变了写一行、没变不写、日志里只有 id（没有显示名和路径），网页触发的重看也写；
5. 两个请求同时到：第一个的 detect 被挡住时，第二个立刻用旧名单返回，detect 只调用一次；
6. 老手机（协议 1）30 秒后仍只看到老助手：`/api/agents` 照旧 404，`/api/chats`、`/api/chat/projects` 里没有 antigravity；
7. 打开网页照旧马上重看并记下时间，刚看完 30 秒内手机请求不再看；
8. `start_app_rechecks` 放好名单、锁和时间戳；
9. 没经过启动的临时 server 保持原名单、不重看。

数字：

- 相关文件（`test_machines.py`、`test_agents.py`、`test_antigravity.py`、`test_chats_visible_apps.py`、`test_read_compat.py`、`test_action_golden.py`）：200 通过、0 失败（另有 5 个子测试通过），196.82 秒。
- 全量 `pytest -q`：1708 通过、3 失败、7 跳过（另有 136 个子测试通过），821.70 秒。3 个失败就是交代的 3 个老失败：`test_mobile_polish` 的 snippet 测试 webkit 和 chromium 各一个、`test_relay_mobile_layout` 的 account home。`tests/test_action_golden.py` 通过。

**改了哪些文件**：`remote.py`、`tests/test_machines.py`。

**要我看的地方**

1. 30 秒是上限：名单正好在两次手机请求之间变了，最多要等 30 秒才看到，和设计一致。
2. 拿不到锁的那次请求用旧名单（可能还看不到刚出现的助手），下一次请求就会看到。
3. 日志的文字和分隔符是我定的；只有助手 id，没有显示名、路径或别的数据。

## 6 审查（Claude，11-29）

0c9a4ac 合乎第 2、3 节。三条手机的路（`/api/agents`、`/api/chats`、`/api/chat/projects`）确实都先经过 `_visible_apps()`；按 id 读单个对话的路用的是 `_app_visible()`，它不看这份名单，所以不受影响。`ui_version` 和 `/api/status` 没动。

补了一处：重看那一下如果出错，比如 AppData 被重定向到网络盘、某个文件夹一时读不到，原来这次手机请求会失败。而且时间没记下，之后每个请求都会再试、再失败，手机上的列表就一直打不开。现在 `_recheck_apps_if_due()` 接住这个错：保留原来的名单，记下时间，30 秒后再看。日志写一行「助手：重看名单时出错（PermissionError），30 秒后再看」，只写错误类型，不写内容，因为内容可能带路径。网页那条路照旧。新测试 `test_a_look_that_fails_keeps_the_list_and_waits_30_seconds` 在 0c9a4ac 上失败，补上以后通过。

还剩一个老限制，这次不改：Claude 的钩子只在电脑端启动时装（`agents/claude.py` 的 `on_server_start` → `hook_settings`）。所以电脑端开着时才装的 Claude，修好以后手机上能看到它的对话，但要在手机上批准 Claude 的操作，还得重启一次电脑端。Antigravity 的 `on_server_start` 只记下日志写入器，不管它在不在名单里都会调，所以不受这个限制。

