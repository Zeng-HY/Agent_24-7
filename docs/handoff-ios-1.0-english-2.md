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

**结论**：129 处核对完，**80 处补了英文，49 处是误报**；`check-strings.py --packages` 在本机跑过，0 条漏；这台电脑没有 Swift，**没编译、没跑测试**，等 Codemagic。

**逐条核对**

明细在工作区子文件夹的 `classification.md`（129 行，逐条写结论和原因）。按文件：

- 要翻 80：AccountEmail 2、AnswerFiles 25、ChatCore 9、ComposerChips 1、Interaction 3、MarkdownReader 5、Models 1、Relay 4、TextViewerRules 1、Usage 22、ViewerRules 3、ChatModel+SendDemo 1、ChatModel+SteerDemo 1、ChatModel 2。
- 误报 49：Hints 36（第 9 行起的中英对照表）、IslandWords 9（上面已经有一份 `english` 分支）、AgentCatalog 1（`waiting_text` 只是数据，界面上不显示）、ChatCore 1（`missingLabel` 存起来做比较）、SentPictures 1（正则）、Push 1（本来就有 `Hints.language` 切换）。

**改了哪些句子（按文件）**

- `Usage.swift`：`resetLine`、`resetExpiryLine`、`sourceLine`、`agentUsageLine`、`agentWindowLine`、`confirmText`。日期用 `DateFormatter` 配 `en_US_POSIX`、格式 `MMM d`：`Today`、`Tomorrow`、`Nov 21`；剩余时间是 `10 hr 32 min`、`1 d 10 hr`、`25 min`、`soon`；确认框第一行、`Using: …`、`… still has 16% left; …`。
- `AnswerFiles.swift`：12 条短原因（`File deleted`、`File not found`、`Can’t show this file` 等）和 13 条整句原因。
- `ChatCore.swift`：`checkResultText`（`Checked: …`）、`claudeCheckResultText`、`steerWaitingText`（`Waiting for … to finish this step · N s`）、`killCommandConfirmText`、`killCommandStartedText`（`Command ended. Steering now…`）、`timingWords`（`Phone → computer N s · Computer N s`）。
- `MarkdownReader.swift`：`[Image: …]`、`(File not found)`、`(This is the computer’s own address; …)`、`(link not available)`。
- `Interaction.swift`：审批/提问标题（`Codex Is Waiting for You on the Computer`、`… Is Waiting for Your Approval`、`… Has a Question for You`）；`ComposerChips.swift`：`Level N`；`Models.swift`：`Show Full Text (N characters)`；`Relay.swift`：上传、缩略图、文件太大、`ServiceFailure.message` 的五类请求失败；`TextViewerRules.swift`、`ViewerRules.swift`：文件不直接显示的原因。
- `IslandWords.swift`：`duration` 收成中英各一行并加 `language:` 参数；`accessibility` 合成一个 switch，英文句子保持原样。小组件扩展 `IslandLiveActivity.init` 本来就是设 `IslandWords.language` 的地方，没改。
- `TeleplyState`：实时示例改成 `## Live Demo N` / `A sentence being written.`；两个示例的提交文字（`SendDemoSeed.text`、`SteerDemoSeed.text`）改成按 `Labels.language` 取中英。
- `Hints.swift` 加 `"电脑没收到": "Not Received"`；`ChatSheets` 的待核对发送记录显示改成 `Text(Hints.text(L(record.label)))`，存进 `Submission` 的中文标签能显示成英文，比较仍是同一个常量。
- 所有要测的函数都加了 `language: String = Labels.language`（灵动岛是 `IslandWords.language`）；中文分支一字未改。

**`check-strings.py --packages`**

- 规则：只看 `TeleplyCore/Sources` 下 TeleplyModel、TeleplyState、TeleplyIsland；行里有 `english` 算已处理；已经是 App 或小组件目录的键也算（和 129 清单的筛法一致）；其余误报进 `strings-allowlist.txt`（新增 35 行：Hints 32、AgentCatalog 1、`missingLabel` 1、正则 1；扫描计数 36，因为 `missingLabel` 在 ChatCore 和 Hints 各有一处）。只打印，退出码 0。
- 本机输出：

```
check-strings --packages: 503 Chinese string literal(s) in TeleplyModel, TeleplyState and TeleplyIsland, 0 without English, 467 already handled, 36 allowlisted.
check-strings: 902 Chinese string literal(s), all covered (5 allowlisted).
```

**测试**

- 新增 `TeleplyCoreTests/EnglishWordsTests.swift`（8 项）：用量页的日期/今天明天/剩余时间/过期日/来源，灵动岛的 `12 sec` 到 `2 hr 5 min`，文件打不开的短原因/整句/不直接显示/截断/展开全文，插话等待/结束命令确认/核对行/耗时。
- 每个测试都传 `language: "en"`，没有改 `Labels.language` / `IslandWords.language`，可以和别的测试并行。
- 新增参数都有默认值，已有调用处不用改；已有测试的中文断言原样保留。

**没做什么**

- 没推送、没合并、没跑 Codemagic/TestFlight，没改版本号、README、`project.yml`，没加依赖，没动 `.xcstrings`。
- 诊断测速的整条 toast 仍是中文（`消息提交：… 秒 · …`），这次只把 `timingWords` 的两段改成英文；周围文字在 App 目标，不在这次范围。
- `TeleplyDemo/DemoSend`、`DemoSteer` 里的演示消息仍是中文；第 3 节只允许改 TeleplyState 的示例种子文字。

**最担心编不过的地方**

1. 很多中英三元写在同一行（Usage、AnswerFiles、ChatCore、MarkdownReader），本机没有编译器；已过括号/字符串配平脚本（19 个文件，0 处不闭合）。
2. `Usage.resetLine` 的 `english ? ("…" + (source == "records" ? … : "")) : (…)` 和 `remainingText` 的多段字符串拼接，括号最多。
3. `killCommandStartedText` 从 `let` 改成计算属性；两个示例的 `text` 从 `let` 改成计算属性，调用处不变，但 grep 只能确认同文件在用。
4. `ChatSheets` 的 `Text(Hints.text(L(record.label)))`：`Hints` 在 TeleplyModel 里是 public，App 已经 import TeleplyModel。
5. `IslandWords.duration` 的默认参数写成 `IslandWords.language`；`accessibility` 的 switch 现在穷举六个状态，以后加状态会编译失败，现在六个都齐。
