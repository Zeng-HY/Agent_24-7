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

**结论**：第 1、2 节都按设计做完，分两次提交：`bc6f703`（注册入口）、`66ebd5a`（上架截图）。这台电脑没有 Swift：没有编译、没有跑测试、没有拍图，等 Codemagic 编译和拍图。

### 5.1 注册入口

**做了什么**

- 账号设置从 `Bool` 改成三种：`emailSetting: Bool?`（nil 没拿到、true 可以注册、false 不能注册）。`emailEnabled` 变成计算属性 `emailSetting ?? true`：没拿到时照常显示「忘记密码？」「创建账号」，只有服务器明确回答 `email_enabled: false` 才显示「暂未开放注册」。
- 没拿到设置时，这几个时机各再取一次 `/account/config`：
  - 登录、注册、找回密码的请求得到服务器回答之后（成功和被拒都算；取消不算）；
  - App 回到前台并且停在登录页时（`setForeground`，只在真正从后台回来时）；
  - 「重试」时：`retry` → `relaunch` → `begin`，`begin` 会先把 `emailSetting` 清空，`restore` 再取一次（核对过，原来就会重新开始）。
- 「一次只取一次」：`emailSettingReading` 挡住同时的第二次；结果回来时再核对服务没换（`clientGeneration`）、没进示例、设置还没被别人取到，避免旧答案盖掉新答案。
- 本地示例照旧：`openDemo` 把 `emailSetting` 设为 false；示例页本来就走 `fixture` 分支显示「返回登录」。

**改了哪些文件**

- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel.swift`：三态、`readEmailSettingIfNeeded`、登录后重取、前后台触发、启动/示例的赋值。
- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel+Account.swift`：注册、找回密码得到回答后各取一次。
- `apps/ios/Teleply/Account/LoginView.swift`：只改 `links` 上的注释，说明三态；判断条件没有变。

**测试加了哪些**

新文件 `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/EmailSettingTests.swift`，用假服务（启动时 `/account/config` 连不上，之后能答；登录答 400「账号或密码错误」）测三条：

1. 启动时设置取不到 → `emailSetting == nil`、`emailEnabled == true`（登录页会显示「创建账号」）、只取了一次；
2. 之后一次登录得到回答 → 再取一次设置，按 `email_enabled: false` 隐藏（路径依次是 config、login、config）；
3. 启动就答 `email_enabled: false` → `emailEnabled == false`。

这三条是模型层的：直接断言 `LoginView.links` 分支所读的 `emailEnabled`，没有 SwiftUI 渲染测试（工程里没有视图单测目标）。

### 5.2 上架截图

**做了什么**

- `LaunchOptions.swift` 新增 `-TeleplyStoreShots`（沿用 `flag` 的 `#if DEBUG`，Release 里恒为 false）。
- `DevicesView`、`ChatListView`、`ConversationView` 三处示例提示改成 `model.fixture && !LaunchOptions.storeShots`，别的都没动。
- `ScreenshotTour.swift` 只加新测试和小帮手，没改已有测试：
  - `testStoreShotsChinese`、`testStoreShotsEnglish`：走网站示例（`-TeleplyDemoSite`）加 `-TeleplyStoreShots`，用 `screenSnap` 拍整屏原尺寸；
  - 新增 `storeSnap`（照 `siteSnap` 等系统提示消失后调 `screenSnap`）和 `showListIfFolded`（iPad 两栏的小帮手）；
  - 顺序：`store-1-devices` → `store-2-list`（列表前两行就是等待处理和运行中）→ `store-3-question`（选好一项）→ `store-4-approval` → `store-5-running`；iPad 再拍 `store-6-ipad-split`（左列表、右对话，用跑完的「修复列表排序」）。
  - iPad 上先设竖屏（和已有 iPad 测试一样）；iPhone 与 iPad 都各跑中英文。
- `ci-check.sh` 的 `pick_device` 只改 iPad 部分：名字以 `iPad Pro 13` 或 `iPad Air 13` 开头时，先找任何名字含 `13-inch` 的现成 iPad，再按运行时支持的机型新建一台；都没有就打印 WARNING，退回原来的 iPad mini/任意 iPad。原有的 iPad mini 和任意 iPad 兜底保留。

**要的截图会落在哪里、各是什么尺寸**

在 Codemagic 的 `apps/ios/build/shots/`，并打进 `apps/ios/build/shots.zip`（artifact）。iOS 版本号取自模拟器运行时，默认 iOS 26.5：

- iPhone 17 Pro Max（6.9 英寸），1320 × 2868：
  - `store-1-devices-zh-iOS26.5.png`、`store-2-list-zh-…`、`store-3-question-zh-…`、`store-4-approval-zh-…`、`store-5-running-zh-…`；
  - 英文为同名的 `-en-` 版本。
- iPad Pro 13-inch (M5) 竖屏，2064 × 2752：
  - `store-1-devices-ipad-zh-iOS26.5.png` … `store-5-running-ipad-zh-iOS26.5.png`、`store-6-ipad-split-ipad-zh-iOS26.5.png`；
  - 英文为同名的 `ipad-en` 版本。
  - 如果机器上没有 13 英寸 iPad、改用新建的 iPad Air 13 英寸，尺寸是 2048 × 2732（设计里也接受）；再没有就退回 iPad mini，尺寸不合上架要求（会打印警告）。

两边文件名不同（iPad 多 `ipad-` 前缀），因为两种设备写同一个 `build/shots` 目录，不能互相覆盖。

**测试加了哪些**

- 新增 `testStoreShotsChinese`、`testStoreShotsEnglish`（UI 测试，只在 `-Mode shots` 且 `-Only` 点名时跑）。
- 在截图测试里顺带断言了「示例提示」确实不在了（Debug 路径）；Release 不生效靠 `flag` 的 `#if DEBUG` 结构性保证。
- 没有新增 App 的单元测试目标：现在只有 `TeleplyCoreTests` 和 `TeleplyUITests`，UI 测试进程拿不到 App 的 `LaunchOptions`，所以无法写真正的 Release 单测（新增测试目标超出这次可改的文件）。

### 5.3 最担心编不过/测试不稳的地方

1. `AppModel` 里把 `emailEnabled` 从存储属性改成计算属性（`@Observable` 类里）。全仓库只有 `LoginView` 和测试读它，没有写它，但 Observation 宏对可选存储属性 `emailSetting` 的处理只能等编译确认。
2. `readEmailSettingIfNeeded` 里 `guard let config = try? await client.accountConfig()`、`defer` 和 `Task { [weak self] in await self?.… }` 的严格并发写法；同一时间只发一个请求，如果 Swift 6 对 `Void?` 或弱捕获报错，就是这一处。
3. iPad 两栏下用 `app.staticTexts[标题]` 判断对话已打开：列表行是可点的 Button，理论上不会命中行里的文字；iPhone 上 `siteShots` 已用同一写法，iPad 只是多一列。即使命中早了，`screenSnap` 前还会等 1 秒，图应该已经加载。
4. `ci-check.sh` 只做了 Python 语法检查和一个假 `simctl` 的四种情况（找到 M4、按支持机型新建、没有 13 英寸时警告并退回 mini、点名 iPad mini），没有在 Mac 上真的跑 `xcrun`；真机上 iPad 机型名字如果不是 `…13-inch…` 这种写法，就会走警告兜底。
5. `-TeleplyStoreShots` 的 Release 行为没有自动测试可放（原因见上），只能靠 `#if DEBUG` 阅读确认。

### 5.4 没做什么

没有编译、跑测试、拍图；没有推送、合并、改版本号/README、加 Swift 包依赖；没改已有截图测试；没碰 Codemagic/TestFlight/苹果后台/中转服务器/密钥。
