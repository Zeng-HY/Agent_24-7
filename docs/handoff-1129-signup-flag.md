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

（待填）

### 5.2 线 2 安卓

已完成第 2 节第 1 到 6 条，第 3 节的测试都在。文字用设计里给的两句：「正在确认是否开放注册…」「重新检查是否开放注册」。

**三种状态**
- `ReaderState` 的 `emailEnabled: Boolean` 换成 `emailSignup: EmailSignup`（`Unknown` / `Open` / `Closed`，就是「还不知道」「开着」「没开」），另加 `emailSignupReading: Boolean` 给登录页显示「正在确认…」用。`ReaderViewModel` 另记三件东西：正在读的那一次（`signupJob`）、上次读成功的时刻（`signupAt`）、这次读是哪个地址的（`signupOrigin`）。
- 上次读成功的时刻从构造函数的 `now: () -> Long` 来（默认 `System.currentTimeMillis()`，单测里可以拨快），十分钟的界是 `EmailSignupFreshMillis`。
- 读失败时状态不变：启动时 `restore()` 读不到 `/account/config`，照旧写「连不上服务器，请检查网络后重试。」，但注册状态留在「还不知道」，不再当成 false。

**什么时候再读**
- 登录页出现、或 app 回到前台且停在登录页：在 `live(foreground)` 里判断（`foreground && screen==Login`），条件是「还不知道」或上次读成功已超过十分钟。登录页出现走的是同一处：`ReaderScreens` 的 `DisposableEffect` 按 `s.screen` 重跑，切到登录页就会调 `live(true)`。
- 一次登录失败以后（密码错、网络错都算）：`operation` 的失败分支里，停在登录页且状态仍是「还不知道」时读一次；已经有答案就不再问。
- 点「重新检查是否开放注册」：`checkSignup()`，不管答案新不新都读一次。
- 同一时间最多一次在读：同一地址的读还在跑就直接返回，不另起。读不设 `busy`、不写 `error`，所以不挡登录按钮、也不改登录的错误文字；读失败安静地保持原状态。
- 换服务地址：`begin()` 里取消还在读的那次、`signupSerial++`（晚到的回答落不下来）、`signupAt=0`，新状态自然是「还不知道」，再由 `restore()` 读新地址。读的回答本身也核对 `state.value.origin == origin`，旧地址的答案不会记到新地址上。
- 安静那次读成功时：如果当前的错误正是启动时那句以「连不上服务器」开头的提示，并且还没登录，就把它清掉——「创建账号」出来时不再挂着自相矛盾的那句；别的错误不动，比如登录失败的「账号或密码错误」（11-29 复审）。

**登录页下面那一行**（`AccountUi.kt`，只改这一行）
- 「开着」：照旧「忘记密码？」「创建账号」。
- 「没开」：照旧「暂未开放注册」。
- 「还不知道」：正在读时灰字「正在确认是否开放注册…」；不在读时文字按钮「重新检查是否开放注册」，点了调 `vm.checkSignup()`。
- 本地示例照旧：`s.fixture` 仍在最前面，显示「返回登录」，既不读也不显示这三种。

**改了哪些文件**
- 代码：`ReaderViewModel.kt`（`EmailSignup`、`EmailSignupFreshMillis`、`ReaderState.emailSignup` / `emailSignupReading`、`now` 构造参数、`live()` 里的触发、`begin()` 和 `fixture()` 里的重置、`operation` 失败分支里的触发，以及 `checkSignup()` / `askSignupWhenStale()` / `askSignupAfterFailure()` / `readSignup()`；`restore()` 记下答案与时间，`signedOut()` 和换账号登录时把已有的答案带过去，不白丢）。
- 代码：`AccountUi.kt`（只改登录页下面那一行，把它拆成三种状态）。
- 测试：新建 `SignupFlagTest.kt`（11 条，见下）；`ReaderRobolectricTest.kt` 加 1 条 `signupLineTellsUnknownApartFromNotOpen`，在 Robolectric 上核对登录页这三行的文字与按钮，并在读通之后核对「连不上服务器…」那句已经没了。
- 文档：本节。
- 没改：`ReadApi`、`RelayApi`、`FixtureApi`（`FixtureApi.accountConfig()` 照旧返回 `email_enabled: false`，示例页面本来就不看它）、版本号、其他页面。

**测试覆盖（第 3 节，一条对一条）**
- 第一次读失败 → `Unknown`，`emailSignupReading` 为假，登录页显示「重新检查是否开放注册」，不显示「暂未开放注册」（`aFirstReadThatFailedLeavesItUnknownNotClosed`、UI 那条）。
- 登录页再出现、回到前台、登录失败之后再读，这次成功（true）→ 显示「创建账号」（`theLoginPageAsksAgainAndThenSaysOpen`、`comingBackToTheFrontAsksOnceTheAnswerIsTenMinutesOld`、`aSignInThatFailedAsksAgainWhileTheQuestionIsOpen`、UI 那条）。
- 服务器明确说 false → 「暂未开放注册」（`aServiceThatSaysNoShowsNotOpenAndIsNotAskedAgainYet`、UI 那条）。
- 换服务器地址后旧结果不算（`anAnswerAboutTheOldAddressIsNotTheNewAddresss`）。
- 同一时间只有一次读（`oneReadAtATimeAndNothingOnThePageChangesWhileItRuns`，同时核对读的时候 `busy` 不变、`error` 不变）。
- 安静那次读成功时收掉「连不上服务器…」、但不动登录失败的「账号或密码错误」（`theQuietReadThatWorksTakesDownTheServersWordsButNotASignInErrors`，UI 那条也核对了这句在页面上确实没了）。
- 另外补了：十分钟的界线（不到十分钟不问、过了才问）、读失败保持原来的「开着」、示例从不读、`重新检查` 不管答案新不新都读。

**测试数字**
- 开工前基线：`gradlew.bat --offline testDebugUnitTest`，381 个测试全部通过（35 个结果文件，0 失败）。
- 做完：`gradlew.bat --offline testDebugUnitTest` 393 个测试全部通过（36 个结果文件，0 失败，新增 12 条）；`gradlew.bat --offline assembleDebug` 通过。

**没做什么、要看的**
- 没有改版本号，没有推送、合并、打包、签名、上传；这次没开模拟器，没连手机、没装 APK，没碰别的工作树。
- 「连不上服务器…」只在安静那次读成功时按上面那条收掉；启动时 `restore()` 自己的那次读成功不会碰到错误文字（那时本来也没写）。
- 十分钟的判断用手机自己的时钟，改系统时间会跟着变；它只是个「别问太勤」的界线，不影响对错。
- 登录页那一行的触发点放在 `live(foreground)`（`ReaderScreens` 的 `DisposableEffect` 在切页和 `ON_START` 时都会调），所以「登录页出现」和「回到前台」是同一处；如果以后改了这个页面的生命周期写法，这里要跟着看。
