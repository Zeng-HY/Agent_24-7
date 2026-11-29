# iOS 语音：iPhone 先出字，电脑再转写

分支 `ios-voice-hybrid`，工作树 `D:\Personal\agent_remote_lanes\ios-voice`，起点 `ipad-adapt` 61515e9（iOS 1.0 构建 40 的代码加记录）。只改 iOS；电脑端、安卓、网页都不动。不改版本号、README、`project.yml`。

## 1 现象和原因

用户 11-29 的要求：说话时先用 iPhone 自带的识别即时出字；松手后录音交给电脑转写，转写好的正式文字自动换掉 iPhone 的字。

电脑上已装好 VoiceAnywhere（一个语音输入工具），它的设置在 `%LOCALAPPDATA%\VoiceAnywhere`，转写用 OpenRouter 的 `openai/gpt-transcribe`。遥应电脑端的 `voice.py` 能用同一把钥匙、同一个模型转写，但现在用不上：

- 打包版电脑端新建设置时写 `"voice": false`（`relay_desktop.py` 第 157 行）。于是 `/api/voice*` 全部回 404，手机只用自己的识别：`Voice.swift` 的 `startPhone`，提示「这台电脑没开语音，用 iPhone 自带的识别」。
- 电脑端把语音打开后，打包版仍然没有本地识别：安装包不带 numpy，也没有模型（`deploy/windows/AgentRemote.spec` 排除了 numpy）。`GET voice/status` 会回：
  - `local`：`ready: false, loading: false, error: "No module named 'numpy'"`；
  - `cloud`：`ready: true`（钥匙在用户环境变量 `OPENROUTER_API_KEY` 里）。
- 这时现在的 iPhone 走「电脑模式」：
  - `voice/stream/start` 回 409，于是 `s.local = false`；
  - 说话时卡片里只有「正在听…」，一个字都不出；
  - 松手后整段录音发 `POST voice`，几秒后才出字。

  用户要的「即时出字」就没了。

所以 iPhone 要加第三种走法：**iPhone 先出字，电脑再转写**。电脑端代码不用改，用的都是现有接口：

- `GET voice/status`；
- `POST voice`：整段 16 kHz WAV，`tidy=0`。回 `text`、`raw`、`tidied`、`note`；
- `POST voice/tidy`：整理，现有的 `tidyIn` 已经在用。

## 2 要做的

### 2.1 三种走法（`TeleplyModel/VoiceText.swift`，纯函数）

```swift
public enum VoiceRoute: Equatable, Sendable {
    case phone              // 电脑没开语音：只用 iPhone 自带的识别（现在的 phone 模式）
    case computer           // 电脑有本地识别：边说边送电脑（现在的电脑模式，一点不改）
    case phoneThenComputer  // 电脑能转写、没有本地识别：iPhone 先出字，松手后电脑转写换上
}

/// GET voice/status 的回答 → 走法
public func voiceRoute(status: JSONValue) -> VoiceRoute
```

规则按顺序：

1. `local.ready == true` 或 `local.loading == true` → `.computer`；
2. 否则 `cloud.ready == true` → `.phoneThenComputer`；
3. 其余 → `.phone`。

`JSONValue` 在 `TeleplyModel/JSONValue.swift`，取值写法照 `Voice.swift` 里的 `reply["tidied"].bool()`。

### 2.2 问电脑（`TeleplyState/AppModel.swift`、`AppModel+Archive.swift`）

- `voiceOn: [String: Bool]` 换成按电脑 id 记「走法 + 问的时间」。
- `voiceAvailable()` 换成 `public func voiceRoute() async -> VoiceRoute`：
  - 同一台电脑 60 秒内问过：直接用记下的；
  - `voice/status` 回 404：`.phone`，记下；
  - 回了 JSON：`voiceRoute(status:)`，记下；
  - 别的失败（断网、超时）：`.phoneThenComputer`，不记，下次再问。这种走法 iPhone 一定出字，电脑那一步失败也只是保留 iPhone 的字。
- 再加一个 `public func forgetVoiceRoute(_ route: VoiceRoute)`（名字可以改）。电脑转写回 404 时调用：把这台电脑记成 `.phone`。
- `voiceAvailable()` 现在只有 `Voice.swift` 和 `NotifyVoiceSettings.swift` 两处在用，都改掉。

### 2.3 `Voice.swift`

#### 走法的来源

- `VoiceInput.computer: Bool?` 换成 `route: VoiceRoute?`。
- `check(_:)` 在换电脑时调用（`MicButton` 的 `.task(id: model.device?.id)`）：先置 nil，再问。
- 新增 `refresh(_:)`：不置 nil，问到就换掉。两个时候调用：
  - `begin()` 时，离上次问过超过 60 秒，就在后台调一次（这次录音先用旧结果）；
  - `MicButton` 回到前台（`scenePhase == .active`）时。
- `MicButton`：
  - `enabled` 改成 `voice.route != nil`；
  - 语音识别权限在 `route != .computer` 时都要问；
  - 只有 `.phone` 在权限被拒时报错停下。`.phoneThenComputer` 被拒时照样开始录音：不出即时字，松手后只走电脑转写。

#### 一次录音

- `Session.phone: Bool` 换成 `route: VoiceRoute`，记开始时的走法；`start`、`end` 改成 `var`（见第 2.4 节）。
- 开始：
  - `.computer`：照旧。
  - `.phone`：照旧，包括那句提示。
  - `.phoneThenComputer`：和 `.phone` 一样调 `startPhone`，但不显示提示。`feed` 照旧把 16 kHz 样本攒进 `s.all`，现在已经是这样。
  - `.phoneThenComputer` 下 iPhone 识别用不了（没权限、`SFSpeechRecognizer` 为 nil 或不可用）：不丢这次录音，照样录。卡片显示「正在听…」，松手后只走电脑转写。`.phone` 照旧报错。
- 松手（`finish`）：
  - `.phoneThenComputer` 下录音不短于半秒：**马上**在后台开始电脑转写的请求，不等 iPhone 最后两秒。请求存在 Session 上。
  - 然后照旧 `finishPhone`、`settlePhone`：iPhone 的字马上放进输入框，不整理。
  - `place` 改成返回放下的位置（`@discardableResult`）。
- 字放下以后：
  - 再看一眼 `self.route`，它可能已经刷新。是 `.phone` 就到此为止，不用转写结果，也不提示。
  - 否则等那个请求，按下面处理。

#### 电脑转写回来以后

`placed` 是 iPhone 的字所在位置；iPhone 没听到字、或字没放进去时为 nil。

- 等待中显示「电脑转写中…」：不自动消失，没有按钮。
- 请求是 `POST voice`：`query` 同 `query(s)`，但 `tidy` 固定为 `"0"`（整理放到后面单独做）；音频是 `wavBytes(s.all)`，类型 `audio/wav`。

按顺序处理：

1. **回 404**（电脑没开语音）：不提示。这台电脑记成 `.phone`，`AppModel` 和 `self.route` 都改。iPhone 的字保留；iPhone 也没字时显示「没听清」。
2. **别的失败**：显示「电脑转写没成功，保留 iPhone 的识别」，错误色，带按钮「重试」，8 秒后消失。重试用同一段录音再发一次。iPhone 没字时显示「没转成文字」加「重试」。
3. **转写为空**：显示「电脑没听清，保留 iPhone 的识别」，4 秒；iPhone 也没字时显示「没听清」。
4. **对话已经换了**（`chat.key != s.chat`）：显示「对话已经换了」加「填到这里」，填到当前对话末尾，同 `place` 现有写法。
5. **iPhone 没字**（`placed == nil`）：把转写放进输入框。输入框和开始录音时一模一样，就放在开始时的光标处（`s.start`/`s.end`）；否则放到末尾。然后按第 6 条后半段处理整理。
6. **正常情况**：用转写换掉 iPhone 的字（`swapVoice`）。
   - 转写和 iPhone 的字完全一样：不换，往下照样处理整理。
   - 换上了：
     - 「录音后自动整理」开着：接着调 `tidyIn(s, 新位置)`。新位置的 `raw` 填转写原文，这样整理后的「撤销」回到转写原文。
     - 关着：显示「已换成电脑转写」加「撤销」，5 秒后消失。撤销就是换回 iPhone 的字。
   - 换不上（那段字改过、删了，或者已经发出去）：显示「输入框改过了，转写没换上」加「填到末尾」，8 秒后消失。

#### 转写回来时又在录新的一段

指 `active` 并且 `session !== s` 的情况：

- 换字照样做，但不显示任何提示：录音卡片占着那块地方。
- 新录音的放字位置要跟着挪，用第 2.4 节的 `rangeAfterSwap`：
  - 换的字在新录音位置前面：按长度差挪；
  - 在后面：不动；
  - 和它重叠（比如用户选中 iPhone 的字，再录一段来替换）：不换。
- 整理（`tidyIn`）照现有规矩：录音进行中回来的整理结果丢掉。

#### 其它

- `busy`：`.phoneThenComputer` 和 `.phone` 一样，iPhone 的字一放进去就能录下一段，不等电脑转写。
- 取消（✕、上滑）：照旧，什么都不发。电脑转写的请求如果已经发出，丢掉它的结果。
- `.computer` 的流程一行不改。

### 2.4 换字更稳（`TeleplyModel/VoiceText.swift`）

- `swapDictation`：
  - 原位置对得上：照旧；
  - 对不上：在整个输入框里找那段字，**正好出现一次**就换那一处；出现零次或多次就返回 nil。

  这样用户在前面补了几个字，或者新录音插在了前面，电脑转写和整理也还能换上。已有测试 `tidyingSwapsOnlyWordsStillThereAsTheyWere` 必须照过。
- 新纯函数：录音进行中别处换了字，新录音的放字位置怎么挪。

```swift
/// start…end 是录音开始时的光标或选区（按字符数）；swappedAt 起 removed 个字换成了 inserted 个字。
/// 返回挪过的位置；和选区重叠时返回 nil（不该换）。
public func rangeAfterSwap(start: Int, end: Int, swappedAt: Int, removed: Int, inserted: Int) -> (start: Int, end: Int)?
```

- `swappedAt + removed <= start`：两个都加上 `inserted - removed`；
- `swappedAt >= end`：不变；
- 其余：nil。

`start == end`（只有光标）时要能用：光标正好在换的字末尾，算在前面，要挪。

`Voice.swift` 里先用纯函数 `swapDictation(chat.draft, placed, with:)` 算出要换的位置，用 `rangeAfterSwap` 判断能不能换，然后再调 `chat.swapVoice`，最后挪新录音的位置。

### 2.5 设置页（`Teleply/Settings/NotifyVoiceSettings.swift`）

- `VoiceSection` 改用 `voiceRoute()`。
- `.phone` 时「录音后自动整理」和「语音词典」不可用，同现在的 `available == false`；其余走法都可用。转写时，电脑会把语音词典当提示一起发给转写服务。
- 底部说明按走法三选一：
  - `.phone`：现有那句；
  - `.computer`：现有那句；
  - `.phoneThenComputer`：「说话时先用 iPhone 自带的识别出字；录音同时交给电脑转写，转写好后自动换上。录音不保存在手机上，文字只放进输入框，不会自动发送。」
- 「录音后自动整理」下面的小字不改。

### 2.6 文字和英文

- 新句子（提示和设置页说明）都要在 `apps/ios/Teleply/Resources/Localizable.xcstrings` 补英文，照文件末尾已有条目的格式追加。
- 提示条由 `ComposerView` 用 `Text(L(pill.text))` 显示，所以 `show("…")` 里直接写中文原句。
- 目录里已经有「重试」「填到这里」「撤销」「没听清」「对话已经换了」「没转成文字」的，不要重复加。
- 建议的英文（可以润色，意思不变）：

| 中文 | 英文 |
|---|---|
| 电脑转写中… | Transcribing on the computer… |
| 电脑转写没成功，保留 iPhone 的识别 | Computer transcription failed; kept iPhone’s text |
| 电脑没听清，保留 iPhone 的识别 | The computer didn’t catch that; kept iPhone’s text |
| 已换成电脑转写 | Replaced with the computer’s transcript |
| 输入框改过了，转写没换上 | The text box changed; transcript not applied |
| 填到末尾 | Add to End |
| 设置页那句说明 | While you talk, iPhone’s own recognition shows the words; the recording also goes to the computer, and its transcript replaces them when ready. Recordings aren’t kept on the phone, and text only goes into the text box, never sent by itself. |

- 本机跑 `python apps/ios/scripts/check-strings.py`，必须 0 缺口。它不一定扫得到 `show("…")` 里的句子，每句自己核对一遍。

### 2.7 测试（`TeleplyCoreTests/VoiceTests.swift`，只追加）

- `voiceRoute(status:)`：
  - local ready → `.computer`；
  - local loading → `.computer`；
  - local 有 error、cloud ready → `.phoneThenComputer`；
  - local 有 error、cloud 不 ready → `.phone`；
  - 没有 local 键、cloud ready → `.phoneThenComputer`。
- `swapDictation`：
  - 原位置能换；
  - 前面插了字以后还能换；
  - 那段字出现两次 → nil；
  - 改过 → nil。
- `rangeAfterSwap`：
  - 换的字在前面 → 挪；
  - 在后面 → 不动；
  - 重叠 → nil；
  - 光标正好在换的字末尾 → 挪。
- 元组不能直接 `==`，用 `#expect(r?.start == 3)` 这样逐个比。

## 3 可以改的文件

- `apps/ios/TeleplyCore/Sources/TeleplyModel/VoiceText.swift`
- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel.swift`：只改 `voiceOn` 那一行。
- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel+Archive.swift`：只改语音那几个函数。
- `apps/ios/Teleply/Composer/Voice.swift`
- `apps/ios/Teleply/Settings/NotifyVoiceSettings.swift`
- `apps/ios/Teleply/Resources/Localizable.xcstrings`：只追加。
- `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/VoiceTests.swift`：只追加。
- 别的调用处：只在编译必须跟着改时改，比如 `voice.computer` 改了名。
- 本设计第 5 节。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。另外：

- 这台电脑没有 Swift，编译不了 iOS 代码。不要下载或安装任何软件。推送、Codemagic、TestFlight 由审核的人做。
- Swift 6 并发：识别回调在别的队列上，只把普通值传回主线程，照 `startPhone` 现有写法。`Session` 是 class，只在主线程用。
- 上几批编不过的写法别再犯：
  - `compactMap(SomeType.init)` 在有两个同名构造时有歧义，改用闭包；
  - 应用目标默认在主线程，给系统协议写的类型要加 `nonisolated`；
  - 很长的 `+` 拼接混三元运算会让类型检查超时，先拆成几个 `let`。
- 已有中文一字不改，已有测试不改。

## 5 结果（实现的人填）

（待填：做了什么、改了哪些文件、怎么核对的、没做什么、最担心编不过的地方。）

## 6 真机核对（审核的人做）

1. 电脑端打开语音、重启电脑端后，iPhone 说话时即时出字；松手后几秒，字换成电脑转写。整理开着时，再换成整理后的字。
2. 整理关着时「已换成电脑转写」的「撤销」能换回 iPhone 的字；整理开着时「已整理」的「撤销」回到转写原文。
3. 连着录两段，第一段的转写在第二段录音中回来，两段都在对的位置。
4. 电脑关着或断网时：iPhone 的字保留，提示能重试。
5. 电脑端语音关着时：和现在一样只用 iPhone 识别，不多出提示。
