# iOS 1.0：上架前的两件事（注册入口、上架截图）

分支 `ios-100`，工作树 `D:\Personal\agent_remote_lanes\ios-100`，起点 ipad-adapt bd9f7df（0.9.3，构建 37）。版本号由合并的人改成 1.0，这一路不改。上架资料见 `docs/app-store-listing.md`。

## 1 注册入口有时显示「暂未开放注册」

### 现象

11-29 有人在 TestFlight 版的登录页看到「暂未开放注册」，输了邮箱密码后显示「账号或密码错误」。同一时间，中转的 `GET /account/config` 回答 `{"email_enabled": true}`，也就是可以注册，连查三次都一样。

### 原因

`TeleplyState/AppModel.swift`：
- `restore` 在启动时取一次 `/account/config`，把 `email_enabled` 存进 `emailEnabled`（第 513 行附近）；
- 取不到时只显示「连不上服务器，请检查网络后重试。」，`emailEnabled` 保持默认的 `false`；
- 之后登录请求能连上服务器（回答「账号或密码错误」），但不会再去取一次设置；
- 所以 `LoginView.links` 一直显示「暂未开放注册」，直到重开 App。

### 要做的

1. 「设置拿到没有」分三种：没拿到、拿到且可以注册、拿到且不能注册。
   - **没拿到**时，照常显示「忘记密码？」「创建账号」：真正能不能注册，由服务器回答，服务器说不行时照常显示它的原话；
   - 只有服务器明确回答 `email_enabled: false` 时，才显示「暂未开放注册」。
2. 没拿到设置时，在这几个时机自动再取一次：
   - 登录、注册、找回密码的请求得到服务器回答之后（说明服务器连得上）；
   - App 回到前台并且停在登录页时；
   - 点「重试」时（现在就会重新开始，核对一下）。
   每次只取一次，不重复刷。
3. 本地示例（`openDemo`）照旧。
4. 测试：
   - 启动时设置取不到 → 登录页有「创建账号」；
   - 之后一次登录请求有回答 → 设置被重新取到，按 `email_enabled` 显示；
   - `email_enabled: false` → 「暂未开放注册」。

## 2 上架截图

### 已有的东西

- `TeleplyUITests/ScreenshotTour.swift` 的 `siteShots`（`testSiteChinese`、`testSiteEnglish`），配合启动参数 `-TeleplyDemo -TeleplyDemoSite`：
  - 是给官网拍的中英文示例图：登录、我的电脑、对话列表、提问卡、批准卡、运行中……；
  - 内容是编的，只出现 DeepSeek 这一个产品名（`DemoSite.swift` 的 `word(中文, 英文)`）。
- `scripts/ci-check.sh` 拍图时：
  - 把模拟器状态栏设成 9:41、满电；
  - iPhone 默认用 6.9 英寸的 iPhone 17 Pro Max，这正是上架要的尺寸；
  - iPad 用 `pick_device`，找不到指定名字就退回 iPad mini。**iPad mini 的尺寸不是上架要的**，上架要 13 英寸 iPad：2064 × 2752，或者 2048 × 2732。

### 要做的

1. **藏掉示例提示。**加一个调试用的启动参数 `-TeleplyStoreShots`，放在 `LaunchOptions.swift`，只在 DEBUG 构建里生效。有它时，不显示「本地示例 · 固定数据 · 未连接真实服务」这一行，出现在 `DevicesView`、`ChatListView`、`ConversationView` 三处。别的都不变。
2. **新的截图测试** `testStoreShotsChinese`、`testStoreShotsEnglish`：
   - 走 `siteShots` 的流程，加上 `-TeleplyStoreShots`；
   - 只拍上架用的 5 张，文件名前缀 `store-`：`store-1-devices`（我的电脑）、`store-2-list`（对话列表，带运行中和等你两种状态）、`store-3-question`（提问卡选好一项）、`store-4-approval`（批准卡）、`store-5-running`（运行中的对话，能看到过程）；
   - iPad 上额外拍 `store-6-ipad-split`：左边列表、右边对话的两栏；
   - 用 `screenSnap`，整个屏幕原尺寸，不裁不缩。拍之前照 `siteSnap` 那样，等系统弹出的提示消失。
3. **13 英寸 iPad。**`ci-check.sh` 的 `pick_device`：要的名字以「iPad Pro 13」或「iPad Air 13」开头时，找任何一台名字含「13-inch」的 iPad。机器上没有就按运行时支持的机型新建一台，做法照 iPhone Pro Max 的那段。都没有时打印警告，退回原来的做法。
4. 本地没法跑。审核的人会这样跑：`codemagic.ps1 -Workflow ios-native-check -Mode shots -Devices "iPhone 17 Pro Max,iPad Pro 13-inch (M5)" -Only "testStoreShotsChinese testStoreShotsEnglish"`。在结果里写清楚要的图在哪里、各是什么尺寸。
5. 测试：`-TeleplyStoreShots` 在 Release 构建里不起作用。可以测 `LaunchOptions` 的纯逻辑，或者用 `#if DEBUG` 的单元测试。

## 3 可以改的文件

- `TeleplyState/AppModel*.swift`
- `Teleply/Account/LoginView.swift`
- `Teleply/App/LaunchOptions.swift`
- `Teleply/Account/DevicesView.swift`、`Teleply/List/ChatListView.swift`、`Teleply/Chat/ConversationView.swift`：只在示例提示那一行加判断
- `TeleplyUITests/ScreenshotTour.swift`：只加新测试和需要的小帮手，不改已有测试
- `scripts/ci-check.sh`：只改 `pick_device` 的 iPad 部分
- 新建的测试文件

不改版本号、README。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。另外：
- 这台电脑没有 Swift，不要下载或安装任何软件；
- 推送、Codemagic、TestFlight 由审核的人做；
- 上一批在 Codemagic 上编不过的两种写法别再犯：
  - `compactMap(SomeType.init)` 在有两个同名构造时有歧义，改用闭包；
  - 应用目标默认在主线程，给系统协议写的类型要加 `nonisolated`。

## 5 结果

（待填）
