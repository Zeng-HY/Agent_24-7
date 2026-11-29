# iOS 1.0：英文第二批（TeleplyCore 包里拼出来的句子）

分支 `ios-100-en2`，工作树 `D:\Personal\agent_remote_lanes\ios-100-en2`，起点 `ios-1.0` ff7529a，也就是 1.0 构建 39 的代码加记录。这一路不改版本号、README、`project.yml`。

## 1 现象

- 第一批（`docs/handoff-ios-1.0-english.md`）补齐了 App 目标里的中文。TeleplyCore 包里拼好的句子没动：TeleplyModel、TeleplyState、TeleplyIsland 三个文件夹。手机系统语言是英文时，这些句子仍显示中文。
- 11-29 扫了一遍：汉字字面量、所在行没有 `english` 切换、也不是 App 目录里的键，共 129 处。清单在工作区子文件夹的 `model-zh.txt`。会显示出来的例子：
  - 用量页（`Usage.swift`）：到期日「11月29日 到期」、重置时间「（还有 3 天 4 小时）」、「刚从 Codex 读到」、「现在…还剩 N%」；
  - 回答里的文件打不开时说的原因（`AnswerFiles.swift`）；
  - 文件太大不直接显示（`ViewerRules.swift`、`TextViewerRules.swift`）；
  - 插话速度提示「手机→电脑 N 秒 · 电脑处理 N 秒」、「已结束命令，正在插话…」（`ChatCore.swift`）；
  - 灵动岛和锁屏卡片的时长「N 分 N 秒」和朗读文字（`IslandWords.swift`）；
  - 回答里的「[图片：…]」「（找不到文件）」（`MarkdownReader.swift`）；
  - Codex 等你批准、有问题要问你（`Interaction.swift`）；
  - 注册时邮箱、密码格式不对的提示（`AccountEmail.swift`）；
  - 推理强度「第 N 档」（`ComposerChips.swift`）；请求失败（`Relay.swift`）。
- 清单里有误报，逐条核对后再动手：
  - `Hints.swift` 第 9 行起的中英对照表，本身就是翻译；
  - `SentPictures.swift` 的正则，是用来认电脑发来的文字的；
  - 只用来比对、不显示的字面量。

## 2 要做的

1. **用包里已有的办法**：TeleplyModel 用 `Labels.english`，TeleplyIsland 用 `IslandWords.english`，写法照现有的：
   - `english ? "Just now" : "刚刚"`；
   - `english ? "\(n) min ago" : "\(n) 分钟前"`。
   TeleplyModel 和 TeleplyIsland 里不要用 `NSLocalizedString`，也不往 App 的目录里加这些句子。
   TeleplyState 看不到 `Labels.english`（它是 internal），可以用公开的 `Labels.language.hasPrefix("en")`，或照第一批的写法：`NSLocalizedString(…, bundle: .main)`，再加目录条目。
2. **英文的写法**，跟 App 里已有的一致：
   - 时长：App 里已有「Running · 3 min 23 sec」。照这个写 `12 sec`、`3 min`、`3 min 5 sec`、`2 hr`、`2 hr 5 min`；
   - 天数：`3 d 4 hr`；
   - 日期：「11月29日」英文写 `Nov 29`，用 `DateFormatter` 配 `Locale(identifier: "en_US_POSIX")`，格式 `MMM d`；「今天」「明天」写 `Today`、`Tomorrow`；
   - 用词沿用第一批的用词表（`docs/handoff-ios-1.0-english.md` 第 2 节第 4 条）和目录里已有的英文；
   - 大小写：按钮和标题每个词首字母大写，句子和提示用普通句子写法。
3. **灵动岛和锁屏**：`IslandWords` 的时长和朗读文字也要英文。确认小组件扩展启动时设了 `IslandWords.language`。
4. **示例**：`ChatModel+SendDemo`、`ChatModel+SteerDemo`、`ChatModel` 里的实时示例，照 `DemoSite` 的 `word(中文, 英文)` 给英文。这些只在示例里出现。
5. **检查**：给 `apps/ios/scripts/check-strings.py` 加一个 `--packages` 选项，列出上面三个文件夹里没有英文的中文字面量。规则：
   - 所在行有 `english` 的，算已处理；
   - 误报写进 `strings-allowlist.txt`，注明原因；
   - 这个选项只打印，不让构建失败。
   本机跑一遍，结果写进第 5 节。
6. **测试**：
   - 已有测试照旧全过，中文输出一字不变；
   - 新增几项英文测试，覆盖用量页的日期和剩余时间、灵动岛时长、文件打不开的原因；
   - 测试是并行跑的，不要在测试里改全局的 `Labels.language` / `IslandWords.language`。要测的函数加一个 `language:` 参数，默认取全局，测试里传 `"en"`。

## 3 可以改的文件

- `apps/ios/TeleplyCore/Sources/TeleplyModel/*`、`TeleplyIsland/*`、`TeleplyState/*`：只为英文改，不改逻辑。
- `apps/ios/TeleplyCore/Tests/TeleplyCoreTests/*`：新增英文测试。已有测试不改。
- `apps/ios/Teleply/Resources/Localizable.xcstrings`：只在 TeleplyState 用目录写法时改。
- `apps/ios/scripts/check-strings.py`、`apps/ios/scripts/strings-allowlist.txt`。
- `apps/ios/Teleply/**`、`apps/ios/TeleplyIslandWidget/**`：只在调用处必须跟着改时才改。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。另外：

- 这台电脑没有 Swift，不要下载或安装任何软件。推送、Codemagic、TestFlight 由审核的人做。
- 上几批在 Codemagic 上编不过的写法，别再犯：
  - `compactMap(SomeType.init)` 在有两个同名构造时有歧义，要用闭包；
  - 应用目标默认在主线程，给系统协议写的类型要加 `nonisolated`。
- 这一路还要注意：
  - 加了默认参数的函数，已有调用处不用改；
  - `String(format:)` 的占位要和参数类型对上；
  - `.xcstrings` 用脚本改，改前确认读进来再写回去一字不差。

## 5 结果

（待填：改了哪些句子，按文件列；误报和例外；`check-strings.py --packages` 的输出；新增的测试；最担心编不过的地方。）
