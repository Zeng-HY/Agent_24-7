# 11-29 登录页「暂未开放注册」误报：启动时没问到就一直当作没开

两路 DeepSeek：线 1 iPhone（分支 `ios-094`，起点 ipad-adapt bd9f7df，0.9.3），线 2 安卓（分支 `and-1014`，起点 and-1012 0ecc5cc，1.0.13）。版本由合并的人改，各路都不改版本号。

## 1 查到的事实

- 2026-11-29 用户发来 iPhone 截图：登录页下面写着「暂未开放注册」，同时登录报「账号或密码错误」，说明这时网络是通的。
- 同一时间问中转：`GET https://app.pocketagentdesk.com/account/config` 回答 `{"email_enabled": true, …}`。也就是说，服务器上邮箱注册是开着的。
- 两部手机都只在启动时问一次：
  - iPhone：`TeleplyState/AppModel.swift` 的 `restore` 读 `client.accountConfig()`，成功了才设 `emailEnabled`；失败时只报「连不上服务器」，`emailEnabled` 保持默认的 false，之后不再问。登录页 `Teleply/Account/LoginView.swift` 的 `links` 看 `model.emailEnabled`，为 false 就显示「暂未开放注册」。
  - 安卓：`ReaderViewModel.kt` 第 279 行附近读 `service.accountConfig()`，`AccountUi.kt` 第 282 到 287 行按 `s.emailEnabled` 显示，逻辑一样。
- 所以：打开 App 那一刻网络不好，或者中转正在重启，第一次读失败，之后就一直显示「暂未开放注册」，直到 App 被彻底关掉重开。

## 2 要做的（两路一样，文字一样）

1. 「注册开没开」分三种状态：
   - 「还不知道」：从没读成功过；
   - 「开着」：服务器说 `email_enabled` 为 true；
   - 「没开」：服务器明确说 false。
   读失败时状态不变，不要因为读失败就当成「没开」。
2. 以下几种时候再读一次 `/account/config`：
   - 登录页出现时，状态是「还不知道」，或者上次读成功已经超过 10 分钟；
   - App 回到前台、并且停在登录页时，条件同上；
   - 一次登录失败以后（密码错、网络错都算），状态还是「还不知道」时；
   - 用户点了下面第 3 条的「重新检查」。
   同一时间最多一次在读。读的时候不弹任何错误，失败就安静地保持原状态。
3. 登录页下面那一行：
   - 「开着」：照旧显示「忘记密码？」「创建账号」；
   - 「没开」：照旧显示「暂未开放注册」；
   - 「还不知道」：正在读时显示灰字「正在确认是否开放注册…」；不在读时显示文字按钮「重新检查是否开放注册」，点了再读一次。
4. 服务器地址换了（设置里改过）时，旧地址读回来的结果不算数，状态回到「还不知道」并重新读。
5. 本地示例（fixture）照旧，不显示这些。
6. 不影响登录本身：读的结果不挡登录按钮，也不改登录的错误文字。

## 3 测试

- 第一次读失败 → 状态「还不知道」，显示「重新检查是否开放注册」，而不是「暂未开放注册」；
- 再次出现登录页、回到前台、或登录失败之后又读，这次成功（true）→ 显示「创建账号」；
- 服务器明确说 false → 显示「暂未开放注册」；
- 换服务器地址后，旧结果不算；
- 同一时间只有一次读。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。
- iPhone 这一路：这台电脑没有 Swift，写完由审核的人推送，在 Codemagic 上编译；只改 `apps/ios/` 下和这件事有关的文件。
- 安卓这一路：用 `testDebugUnitTest` 和 `assembleDebug` 验证；只改 `apps/android/` 下和这件事有关的文件。
- 两路都不改版本号、不推送、不打包。

## 5 结果

### 5.1 线 1 iPhone

**结论**：第 2 节第 1–6 条和第 3 节都做了；这台电脑没有 Swift，**没编译、没跑测试**，等 Codemagic 编译和跑测试。

**做了什么**

- 「注册开没开」改成三态 `SignupFlag`：`unknown`（从没读成功）、`enabled`（服务器说 true）、`disabled`（服务器明确说 false）。读失败只结束这次读，状态保持原样，不再把失败当「没开」。
- 再读的时机（第 2.2 节）：登录页出现（`LoginView.onAppear`）、回到前台且停在登录页（`setForeground`）、一次登录失败之后（`signIn` 的 catch，密码错和网络错都走这里）都调 `signupPageShown()`，条件是「还不知道」或上次成功已满 10 分钟；`recheckSignup()` 是「重新检查」按钮，强制读一次。10 分钟按 `services.now`（app 的时钟，测试可拨），不读系统时间。
- 同一时间最多一次：读走独立的 `signupTask`，已有一次在读时后来的请求直接忽略。读不占 `operation` 的 busy、不写 `error`，失败完全安静。
- 登录页下面一行（第 2.3 节）：`signupNotice(flag:reading:)` 决定四种样子——`enabled` 照旧「忘记密码？」「创建账号」；`disabled` 照旧「暂未开放注册」；`unknown` 且正在读是灰字「正在确认是否开放注册…」；`unknown` 且没在读是文字按钮「重新检查是否开放注册」，点了再读。文字放在同一个纯函数里，和安卓逐字一致。
- 换服务器地址（第 2.4 节）：`begin` 里 `forgetSignup()` 把状态清回 `unknown`，并让这次读的序号加一；旧地址晚到的回答对不上序号，被丢掉，不会算到新地址头上。新地址由 `restore` 自己的 `/account/config` 读重新填。
- 本地示例（第 2.5 节）：`openDemo` 清掉注册状态，所有读入口都对 `fixture` 直接返回；示例登录页照旧只有「返回登录」。
- 不影响登录（第 2.6 节）：读不挡登录按钮、不改登录的错误文字；`signIn` 只在失败后顺手触发一次安静的读，错误照原样抛给原来的显示。
- 11-29 补一处（安卓那一路提出，两路一致）：安静的那次读成功时，如果当前错误正是启动那句「连不上服务器…」（以「连不上服务器」开头）并且还没登录（`account == nil`），就把它清掉，免得「创建账号」已经出来、上面还挂着连不上；其他错误（如登录失败的「账号或密码错误」）不动。
- `settle()` 多等一个 `signupTask`（和现有 `work` 等写法一样），测试才能确定读已经结束。

**改了哪些文件**

- 新建 `apps/ios/TeleplyCore/Sources/TeleplyState/SignupFlag.swift`：`SignupFlag`、`SignupNotice`（四种显示和各自的字）、`signupNotice(flag:reading:)`。
- 新建 `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel+Signup.swift`：`signupPageShown`、`recheckSignup`、`signupAfterFailedLogin`、`signupStale`、`noteSignup`、`forgetSignup`、`readSignupFlag`。
- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel.swift`：把 `emailEnabled: Bool` 换成 `signupFlag: SignupFlag` 和 `signupReading: Bool`，加三个 `@ObservationIgnored` 字段；`restore` 改用 `noteSignup`；`begin` 先 `forgetSignup`；`signIn` 失败后补一次读；`setForeground` 回前台时读；`openDemo` 清状态；`settle` 多等注册读。
- `apps/ios/Teleply/Account/LoginView.swift`：`links` 按四种显示画；`onAppear` 调 `signupPageShown()`。
- 新建 `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/SignupFlagTests.swift`：9 项（见下）。
- `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/AccountFormsTests.swift`：只把一处 `model.emailEnabled` 改成 `model.signupFlag == .enabled`。
- 没动版本号、README、`Localizable.xcstrings`，也没动别的路线的文件。

**加了哪些测试**（`SignupFlagTests`，TeleplyCoreTests，10 项）

- `whatLoginShowsUnderItsButton`：三种状态、在读和不在读，四种显示和各自的字；「还不知道」时不是「暂未开放注册」。
- `aFailedFirstReadOffersRecheckInsteadOfClosed`：启动那次读失败 → 状态仍是「还不知道」，显示「重新检查是否开放注册」，错误仍是「连不上服务器…」。
- `theLoginPageAsksAgainAndShowsTheLinks`：第一次失败后登录页再出现，这次 true → 「忘记密码？」「创建账号」，一共读了两次。
- `theRelaysNoClosesRegistrationAndTenMinutesAskAgain`：服务器明确 false → 「暂未开放注册」；刚回前台（不到 10 分钟）不再读；过了 10 分钟回前台再读一次。
- `aFailedSignInAsksAgainWhileNothingIsKnown`：登录被 400「账号或密码错误」拒绝后，状态还是「还不知道」时补读一次，这次 true → `enabled`。
- `aFailedReadKeepsTheKnownAnswerAndSaysNothing`：已知 false 后再读失败 → 仍是 false，`error` 没变，`busy` 没被占。
- `aQuietReadThatSucceedsClearsTheOfflineLineAndKeepsLoginsWords`：启动失败留下「连不上服务器…」，安静读成功后这句没了、「创建账号」出现；之后登录失败的「账号或密码错误」不被再读成功清掉。
- `anotherAddressDropsTheOldAnswerAndItsLateOne`：旧地址读着的时候换地址 → 新地址的 false 生效；旧地址晚到的 true 被丢掉。
- `onlyOneReadIsUnderWayAtATime`：第一次读被挂住，再连按两次「重新检查」也只发了一次 `/account/config`。
- `theLocalDemoNeverAsks`：`openDemo` 之后不读中转（0 次 `/account/config`）。

**怎么核对的**

- 没有 Swift：**没编译、没跑测试、没跑 Codemagic**。
- 用工作区子文件夹里的配平脚本（`swift-balance.py`，不进仓库）过了 6 个改动/新文件：括号、字符串（含 `#"…"#` 原始字符串）和块注释都闭合，0 处问题。
- `emailEnabled` 在 `apps/ios` 下只剩 `AccountConfig` 自己的字段名；`model.emailEnabled` 的引用全部改完。
- 新代码里没有 `compactMap(SomeType.init)`；没有 `#"` 开头的原始字符串（测试里的两处原始字符串内容都不含 `"#`）；没有给系统协议加实现（只有普通 Task 和 View）。
- 测试不碰全局状态：每个测试自己的 `TestClock`、自己的中转、自己的临时目录；并用 `SignupGate` actor 卡住读，不靠 sleep 猜顺序。

**没做 / 没验**

- 没在真机或模拟器上看过这三种状态的样子；「正在确认是否开放注册…」和「重新检查是否开放注册」在 380pt 宽的表单里会不会换行，只能等截图。
- 新文字没进 `Localizable.xcstrings`（不在可改文件列表里），英文界面会显示中文。
- 没推送、没合并、没打包、没改版本号，没动别的工作树和别的路的文件。

**最担心编不过的几处**

1. `LoginView.links` 在 ViewBuilder 的 `else` 分支里先 `let notice = …` 再 `switch notice`；SwiftUI 的结果构建器支持局部声明和 switch，但这台机器没有 SDK 能核对。
2. `AppModel+Signup` 里 `Task { [weak self] in … }` 在 `defaultIsolation(MainActor.self)` 下写 `@Observable` 属性、读 `signupTask`/`origin`；写法和现有的 `work`、`pollDevices` 一样，但新加的是「同一次读里先 await 再改状态」。
3. `settle()` 里 `if signupTask == running` 依赖 `Task` 的 `==`；这是照抄现有 `if work == running` 的写法。
4. 测试里 `byHost.withLock { $0[host] } ?? config.withLock { $0 }` 两个 `Mutex` 的组合读取，以及 `#expect(await …)` 里带 `await` 的写法；前者是首次在这个仓库里这么写。
5. `readSignupFlag` 里 `let config: AccountConfig?` 在 `do`/`catch` 两条互斥路径各赋值一次，靠 Swift 的确定初始化；如果编译器的推断有出入，改成 `var config: AccountConfig?` 即可。


### 5.2 线 2 安卓

（待填）
