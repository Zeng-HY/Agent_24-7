# Pro 语音第一步 · iPhone 端：接上语音程序

- **分支**：`pro-voice-ios`
- **工作树**：`D:\Personal\agent_remote_lanes\pro-voice-ios`
- **起点**：`ipad-adapt` 的 05bcdc0，已经带着总设计 `docs/design-pro-voice.md`；最上面一个提交加了本文
- **实现**：Codex（gpt-6.2-astra）
- **审核**：Claude
- **服务器端**：另一条线 `pro-voice-server`，和这条线同时做

总设计是这条线的说明书，要用的几节是：
- 第 3.1 节：一次语音输入怎么走；
- 第 5 节：通行证；
- 第 6.2 节：连接里的消息；
- 第 8.2–8.6 节：iPhone 端。

本文只写这条线的范围、已经查到的事实和验收。本文和总设计不一致的地方，以本文为准。

## 1 做什么、不做什么

做：
- `VoiceRoute.cloud` 和判断规则（总设计 8.2）；
- 领、存、续通行证（第 5 节）；
- WebSocket 连接和收发消息（6.2）；
- 分段和 AAC 压缩（8.3）；
- 换字、出错时退回（8.4、8.5）；
- 设置页语音一节的 Pro 状态行，用量页的一行（8.6 里除订阅以外的部分）；
- 英文。

不做：
- 选站（8.1）；
- 订阅和 StoreKit（8.6 里的订阅页和 `apple-verify`）；
- 方案 B；
- 逐段换字（8.4 说的以后再做的那版）。

## 2 已经查到的事实

- **两条线以总设计为准。** 服务器端同时在写，接口以总设计第 5、6.2 节为准。发现总设计自己前后有出入时，在第 6 节写出来。
- **什么时候走 `.cloud`**，三个条件同时满足：
  - `/account/config` 里 `voice.enabled == true`；
  - `/account/state` 里 `plan == "pro"`；
  - `pro_until` 没过。
- **怎么领通行证。** 发 `POST /account/voice-pass`，登录方式和其他账号接口一样（`Relay.swift` 的 `accountPost`）。请求体是 `{"region": "<Locale.current.region?.identifier>"}`。
- **现成的代码在哪：**
  - `AccountConfig.swift`：解析 `/account/config`；
  - `Relay.swift`：`accountConfig()`、`accountPost(_:_:)`、`account()`（读 `/account/state`）；
  - `Models.swift`：`Account`；
  - `Voice.swift`、`VoiceText.swift`：`voiceRate`（16 kHz）、`voiceLevel`、`swapDictation`、`finishTranscript`，以及 `.phoneThenComputer` 的 iPhone 识别流程；
  - `Teleply/Settings/UsageView.swift`：用量页；
  - `Teleply/Settings/NotifyVoiceSettings.swift`：`VoiceSection`；
  - `TeleplyDemo/DemoTransport.swift`：演示模式的假数据。
- **编译和测试在 Codemagic 上做。** 这台电脑没有 Swift，编译不了 iOS 代码。我推送以后，在 Codemagic 上编译、跑测试。

## 3 要做的

### 3.1 纯函数（放在 `TeleplyModel`，都要写测试）

- **`VoiceSegmenter`**：喂进 16 kHz 的 Int16 样本块，按总设计 8.3 的规则吐出一段段的起止样本位置。
  - 常量：至少说满 3 秒才切；安静 0.7 秒就切；最长 25 秒；强切时在最近 1 秒里找最安静的 100 毫秒。
  - 判断安静用和 `voiceLevel` 同一套音量算法，门限写成常量。
- **`VoicePass`**：解析 `voice-pass` 的回答，判断剩余有效期是否还有 3 分钟以上。
- **`CloudVoiceMessage`**：解析服务器发来的消息，类型有 `ready`、`segment`、`final`、`tidy`、`tidy_failed`、`error`；不认识的类型忽略。
- **路由判断**：现有的 `voiceRoute(status:)` 保留，旁边新加一个考虑 Pro 的函数（例如 `voiceRoute(status:cloud:)`）：`.cloud` 优先，其他规则不变。
- **账号字段**：`AccountConfig` 加上 `voiceEnabled`；`Account` 加上 `plan`、`proUntil`、`voice`（`used_s`、`cap_s`、`resets`）。缺这些字段时都按默认值处理，老服务器不受影响。

### 3.2 `AppModel`

- **通行证只存在内存里**，不进钥匙串，也不写盘。三种时候续领：回到前台、登录后、剩不到 3 分钟。
- **`voiceRoute()` 加上 `.cloud`**，顺序照总设计 8.2。

### 3.3 `Voice.swift`

- **`.cloud` 流程：**
  1. 按下话筒：建 WebSocket 连接（`URLSessionWebSocketTask`，请求头带通行证），同时启动 iPhone 识别；
  2. 说话中：分段，每段用 `AVAudioConverter` 压成单声道 32 kbps 的 AAC，写成 m4a 数据；先发 `segment` 消息，紧跟一条二进制消息；
  3. 松手：发 `end`；
  4. 收到 `final`：用 `swapDictation` 换字；
  5. 收到 `tidy`：用 `finishTranscript`，提示「已整理」+「撤销」。
- **出错时**（3 秒内没收到 `ready`、连不上、各种错误码）：照总设计 8.5 的表处理。退回时走现有的 `.phoneThenComputer` 或 `.phone` 逻辑，不重写。
- **重试**：各段录音留在内存里，直到收到 `final`。遇到 `provider` 错误时，「重试」用一条新连接重发全部段。
- **取消**：上滑取消时发 `cancel`。
- **开关**：设置里加「用我的电脑转写」，只对 Pro 用户显示，存在 UserDefaults。

### 3.4 设置和用量

- **设置页的 `VoiceSection`**：Pro 用户显示「Pro 转写 · 本月还剩 X 小时」，按 `cap_s - used_s` 算，不到 1 小时就显示分钟。非 Pro 用户先什么都不显示，因为订阅还没做。
- **用量页**：加一行「Pro 语音」，显示已用多少、每月上限多少、哪天重置。

### 3.5 英文

新加的文字都要有英文：只往 `Localizable.xcstrings` 里追加。改完跑一遍 `check-strings.py`。

### 3.6 测试

- **分段**：安静时切；满 25 秒强切；说得太短不切；结尾剩下的一小段。
- **解析和判断**：
  - 消息解析；
  - 通行证有效期判断；
  - 账号新字段缺失时的默认值；
  - 路由判断：Pro 且 `voice.enabled` 时走 `.cloud`；打开「用我的电脑转写」时按原规则走；非 Pro 也按原规则走。
- **演示模式**：在 `DemoTransport` 里给 `/account/state` 加上 voice 字段的假数据。演示模式下不连真服务器，选最简单的做法，可以干脆不出现 `.cloud`，选了哪种写进第 6 节。

## 4 可以改的文件

- `apps/ios/TeleplyCore/Sources/TeleplyModel/` 下的新文件（例如 `CloudVoice.swift`），以及 `VoiceText.swift`、`AccountConfig.swift`、`Models.swift`（只加字段）；
- `apps/ios/TeleplyCore/Sources/TeleplyModel/Relay.swift`：只加 `voice-pass` 的请求和读新字段；
- `apps/ios/TeleplyCore/Sources/TeleplyState/AppModel.swift`、`AppModel+Archive.swift`：只加和通行证、语音有关的部分；
- `apps/ios/Teleply/Composer/Voice.swift`；
- `apps/ios/Teleply/Settings/NotifyVoiceSettings.swift`、`apps/ios/Teleply/Settings/UsageView.swift`；
- `apps/ios/Teleply/Resources/Localizable.xcstrings`：只追加；
- `apps/ios/TeleplyCore/Sources/TeleplyDemo/DemoTransport.swift`：只加假数据；
- `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/` 下的新测试文件；
- 本文第 6 节。

## 5 规矩

`docs/handoff-1126-fixes.md` 第 9 节的每一条都要守。下面几条再强调一遍：

**文件和 git**
- 草稿放进工作区子文件夹 `F:\Android-Dev\work\20261101-island-duplicates\20261129-pro-voice-ios`。
- 提交前 `git status` 里只能剩要提交的文件；用 `git add <文件>` 一个一个加。
- 只改第 4 节列出的文件。已有中文一字不改，已有测试不改。
- 不推送、不合并、不切换分支、不用 `git stash`，也不碰别的工作树。

**不能碰的**
- 这台电脑没有 Swift，不要下载或安装任何软件。
- 推送、Codemagic（包括 `apps/ios/scripts/codemagic.ps1`）、TestFlight、苹果后台、服务器、密钥：遇到这些一律停下来，等用户。
- 不加新的 Swift 包依赖。不改版本号、README、`project.yml`、Info.plist；麦克风说明第二阶段再改。
- `.computer`、`.phoneThenComputer`、`.phone` 这三条现有流程，行为一点不变。为了退回时复用而要抽出函数的话，抽出后行为也不能变。

**编译要小心**
- Swift 6 并发：识别回调在别的队列上，只把普通值传回主线程，照 `startPhone` 现有的写法；WebSocket 的回调也一样。`Session` 是 class，只在主线程用。
- 前几批编不过的写法，别再犯：
  - `compactMap(SomeType.init)` 在有两个同名构造函数时有歧义，改用闭包；
  - 应用目标默认在主线程上，给系统协议写的类型要加 `nonisolated`；
  - 很长的 `+` 拼接里混着三元运算，会让类型检查超时，先拆成几个 `let`。

**命令和删除**
- PowerShell 里不用自动变量当变量名（`$home`、`$HOME`、`$pwd`、`$args`、`$input`、`$host`、`$profile`）。
- 不在自己的文件夹以外递归删除；删除前先打印绝对路径。

**提交和汇报**
- 提交说明用中文写，最后一行写 `Co-Authored-By: Codex (gpt-6.2-astra) <noreply@openai.com>`。可以分几次提交。
- 做完在第 6 节写结果，和代码一起提交，然后停下。
- 最后用中文简短汇报：先说结论，再说做了什么、怎么核对的、没做什么、最担心编不过的地方。一句话说一件事。

## 6 结果（实现的人填）

- 已接入 Pro 资格判断、内存通行证、分段上传、松手换字、整理撤销、上滑取消、错误退回和整段重试。通行证和 m4a 音频都不写盘。
- 分段使用 100 毫秒窗口，安静门限暂取归一化音量 0.18，强切选最近一秒中音量最低窗口的末尾。门限还需真机试听。
- 设置页显示剩余时长和「用我的电脑转写」，用量页显示账号用量与重置日。演示账号只提供假用量，保留原有路由，不领证、不连云端。
- 协议取舍：第 6.2 节列出 `busy`，第 8.5 节没有单列，按连接失败退回。第 6.1 节的握手 401 与连接内的 `pass_expired` 都只重领重连一次。账号的 `pro_until` 按 Unix 秒解析，也兼容毫秒。
- 新增 Swift 测试覆盖静音切段、强切、短录音、尾段、六类消息、通行证续领边界、旧账号默认值和 Pro 路由条件。
- 本机运行 `apps/ios/scripts/check-strings.py` 通过，931 处中文均已覆盖（含 5 处既有豁免）。原有 1007 条词条逐项一致，新增 11 条英文。已核对改动范围、原有中文并运行 `git diff --check`。
- 本机没有 Swift，未编译、未运行 Swift 测试，也未连接真实语音服务。首轮构建重点是 Swift 6 隔离检查和 AudioToolbox 的 m4a 内存回调；运行时重点是极短尾段能否解码及松手、重连交错时的消息顺序。

### 复审修改

- 每段录音独立等 Pro 结果。松手后再按话筒，上一段继续接收消息；收到终止消息或等结果满 60 秒清理连接，上滑取消仍立即停止本段。换字前每 250 毫秒检查是否仍在录音，空闲后核对原对话；退回电脑的晚到转写也做相同核对。
- 每段至少要有 3 个音量高于 0.45 的完整 100 毫秒窗口才上传。跳过的段推进样本位置，不占序号；强切点后的窗口归下一段。原尾段测试的 13 个静音样本现预期为 nil，新增纯静音、两窗和三窗边界用例，并核对强切后仍有话的尾段。
- 单段 m4a 编码失败就用该段的 16 kHz WAV，后续段仍尝试 m4a；握手继续声明 m4a。
- 回到前台复用剩余至少 3 分钟的通行证，同时恢复续领定时器。
- 按下话筒即设定 ready 的 3 秒截止时间，包含领证和建连；重领重连重新计时，过期连接的回调按连接编号丢弃。
- 本机通过字符串覆盖检查和 Git 差异空白检查，按代码路径核对等待、取消、退回和重连。没有 Swift，未编译、未运行 Swift 测试或真机联调；首轮构建重点核对 Swift 6 的任务隔离、非抛错编码任务和时钟 API。

### 第二轮修改（11-30 真机）

- 构建 42 真机能连上并发出 start，但正常讲话常过不了固定门槛。改用 100 毫秒窗口跟踪背景，低于背景立即下调，高于背景每窗上调差值的 1%。说话和安静分别按高出背景约 6 dB 和 3 dB 判断；强切后按各窗原判定结转。原有三个分段测试及其期望保留。
- 本机识别收尾时先取正常尾段。仅在没有尾段、此前没有排入任何段、本次识别有非空白文字且录到了样本时，才取最后至多 120 秒走原编码队列。按代码核对了这四个条件，以及最后几个字在松手后才回来的路径。发送端等本机收尾、所有二进制段发送成功后才发 end。
- end.stats 的 windows、speech 统计完整窗口，dropped 统计未满三个说话窗口的非空候选段（含尾段），sent 取本连接成功发送的段数，包含兜底段。peak、floor 四舍五入到小数点后两位。六项都是数字。
- 松手或重试时复用原提示条显示「Pro 转写中…」。按代码核对 final、tidy、tidy_failed、错误、超时和取消的清理路径，按提示条编号清除本次提示。等待云端结果期间不持有输入框。续领任务内外都弱捕获 self，外层执行时持有它直到请求结束。
- 新测试使用固定种子的噪声，每个窗口按目标 RMS 缩放。用独立 Python 计算复核了四组输入：两种环境各有 55 窗、35 个说话窗，在第 52 窗末切出一段，最后三个安静窗计一次丢弃；10 秒纯背景零段、丢弃三次；直接开口的 1 秒轻声作为尾段返回。
- 本机字符串覆盖检查通过（932 处，含 5 处既有豁免），Git 空白检查通过。本机没有 Swift，未编译、未执行 Swift 测试、未在真机核对提示和兜底上传。构建时重点检查 Swift 6 对续领任务嵌套弱捕获的诊断。
- 复审（Claude）：正常尾段改回松手时立即排入发送，服务器在 iPhone 收尾的这一两秒里已经开始转写，不必等本机识别（最多 2 秒）。兜底整段仍在本机识别收尾时判断：此前一段都没排入、本次识别有非空白文字、录到了样本，才取最后至多 120 秒。end 照旧等本机收尾、所有段发完后再发。

### 第三轮修改（轻声自动放大）

- 为补偿 measurement 模式下的轻声，新加 voiceGain。每 100 毫秒用 Double 计算 RMS，尾窗按实际长度计算。用各窗 RMS 的第 90 百分位估计说话音量，目标为 −20 dBFS，最多加 24 dB。放大后的整数峰值至多 29162，增益低于 1.05 倍时保留原样。
- 核对了四处出口。Pro 普通段和兜底整段在后台编码前各算一次增益，m4a 和备用 WAV 共用结果。finish 的电脑整段转写、transcribe 和 cloudAgain 均从原始样本生成转写 WAV。录音、本机识别、波形、分段和 voice/stream 继续读取原始样本。
- 按发送顺序核对 end.stats：每次录音的最大增益从 0 开始，后台任务只返回编码数据和一位小数的增益。主线程在每段发送成功后取最大值，发完所有段才写入数字 gain_db。重发缓存段取相同的最大值。此项为静态核对。
- 新增固定种子 Swift 测试。用独立 Python 计算复核含八成停顿的输入：−45、−30、−15 dBFS 分别得到 24.0、10.0、0.0 dB 增益，说话部分输出为 −21、−20、−15 dBFS。30000 的点击本已超过上限，按不衰减规则原样返回；另测 −20000 的点击，放大 3.3 dB 后峰值绝对值为 29162。测试还覆盖静音、空输入、短尾窗、样本数及 Int16 两端。
- 字符串覆盖检查通过（932 处，含 5 处既有豁免），Git 空白检查通过。本机没有 Swift，未编译或运行 Swift 测试。构建时重点核对 Swift 6 对后台编码任务返回 (Data, Double) 的类型推断与并发隔离。
- 复审（Claude）：峰值改用所有样本绝对值的第 99.9 百分位（直方图计数），不再用最大的那一个样本。几毫秒的点击（点 ✓ 结束时常被录进去）不再让整段不放大，那几个样本被削顶；持续超过千分之一时长的响声照旧限制增益。点击测试相应改为：单个 30000 的点击时照常放大 24 dB、该样本削到 Int16.max；40 个 ±20000 的样本时只放大 3.3 dB、峰值 29162。全部期望用逐位照搬的 Python（同一伪随机数、同样的远离零舍入）复算通过。
