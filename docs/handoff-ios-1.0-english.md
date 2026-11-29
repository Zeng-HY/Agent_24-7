# iOS 1.0：英文界面补全

分支 `ios-100-en`，工作树 `D:\Personal\agent_remote_lanes\ios-100-en`，起点 `ios-1.0` d31d5f3。这个起点已经是 1.0：含 ios-094 的注册修复、上架截图和版本号。这一路不改版本号、README、`project.yml`。

## 1 现象

- 1.0 要上 App Store 海外区，商品页是中英文两套。手机系统语言是英文时，App 用 `apps/ios/Teleply/Resources/Localizable.xcstrings` 里的英文；目录里没有的，界面上直接显示中文原文。
- 11-29 查了一遍：`apps/ios/Teleply` 里有 94 个中文字面量在目录里没有条目（不含带插值的）。会显示出来的例子：
  - 文件：`DocumentPreview`（打不开时那一页、「看 PDF 版」）、`PictureViewer`、`MediaViewer`、`TableViewer`、`ZipViewer`、`FilePages`；
  - 发送：`ChatSheets`（电脑没收到、重发、只从手机上去掉）、`ComposerView`（插话、排队、结束命令）；
  - 卡片：`QuestionCards`（Codex 想运行命令、允许一次）、`GenericCards`（批准、提交、自己填写）；
  - 其他：`AnswerPictures`、`ConversationView`（收起/展开对话列表的按钮名）、`UsageView`、`ArchivedView`、`NotifyVoiceSettings`、`NewChatSheet`、`ChatListView`。
- 没查过、也要查的三类：
  - 带插值的字符串，比如 `Text("已等 \(n) 秒")`；
  - `TeleplyState` 里会显示到界面上的文字（错误、提示）；
  - 灵动岛和小组件 `apps/ios/TeleplyIslandWidget`，它有自己的 `Localizable.xcstrings`。
- 查的办法：把每个 `.swift` 里含汉字的字面量，跟目录的键比一遍。审核的人用的就是这个办法。

## 2 要做的

1. **每一处会显示的中文都有英文**，写进对应的 `Localizable.xcstrings`。VoiceOver 读的 `accessibilityLabel`、`accessibilityHint` 也算。
2. **运行时真的去查目录。**
   - `Text("字面量")`、`Button("字面量")`、`Label("字面量", …)`、`.navigationTitle("…")`、`accessibilityLabel(Text("…"))` 会自己查目录，补条目就行。
   - 拿 String 变量显示的，比如 `Text(word)`、`NoteBar(text: word)`、收 String 的自定义控件，不会查目录：补了条目也不生效。要改成 `Text(LK(word))` 或 `L(word)`，两个函数在 `Teleply/Design/Localized.swift`。先看控件内部是不是已经查了，比如 `AccountTextButton` 内部已经用 `LK`。
   - 带插值的，SwiftUI 的键把插值换成 `%@`、`%lld`。例如目录里已有的 `" · %lld 个运行中"` 对应 `" · %lld running"`。条目要用这种键。用 String 拼出来的句子，改成 `String(format: L("…%@…"), …)` 一类的写法。
   - 拼接的碎片，比如 `" · 已更新"`、`"打开 " + 名字`：整句做成一个带占位的键，不要把碎片分开翻。
   - 英文要分单复数的地方，用目录的复数变体；或者换一种不分单复数的说法。
   - `TeleplyState` 在 Swift 包里，`String(localized:)` 在那里查的是包自己的资源，不是 App 的目录。所以 `TeleplyState` 照旧返回中文原文，由界面用 `LK`/`L` 去查。目前「连不上服务器，请检查网络后重试。」就是这么做的。
3. **不翻的：**
   - 只在调试版出现的东西：`#if DEBUG` 里的，以及 `SettingsView` 里写着「只在这个调试版里有」的几项；
   - 诊断记录导出的正文（`Diagnostics`），那是给我们自己看的；
   - 产品名：Teleply、Codex、Claude、DeepSeek、Antigravity；
   - 电脑传来的原文：对话内容、电脑或中转的报错原话、文件名。
4. **用词跟目录里已有的英文一致：**
   - 我的电脑 My Computers；对话 Conversation；新建对话 New Conversation；
   - 运行中 Running；等待处理 Pending；等你 Waiting；空闲 Idle；
   - 仅允许本次 Allow Once；拒绝 Deny；停止这一轮 Stop This Turn；
   - 送达状态待确认 Delivery Unconfirmed；
   - 保存到文件 Save to Files；用其他应用打开 Open in Another App；重试 Try Again；
   - 用量 Usage；灵动岛 Dynamic Island；压缩上下文 Compact context；归档 Archive；复制 Copy；发送 Send。
   - 目录里没有的词，先在目录里搜含这个词的长句，看已经怎么翻。还没有的：插话 Steer（Codex 自己的叫法）；排队 Queue；批准 Approve；终端 Terminal；实时活动 Live Activity（苹果的官方叫法）。
   - 大小写：按钮和标题每个词首字母大写，跟目录现有的一样；句子和提示用普通句子写法。
5. **防止以后再漏。**新建 `apps/ios/scripts/check-strings.py`：
   - 列出 `apps/ios/Teleply` 和 `apps/ios/TeleplyIslandWidget` 里不在对应目录里的中文字面量；
   - 例外写在 `apps/ios/scripts/strings-allowlist.txt`，一行一个，后面用 `#` 写为什么不翻；
   - 有漏的就退出码 1，打印文件、行号和原文；
   - 在 `ci-check.sh` 编译模式的开头调用它。
   本机有 Python，没有 Swift。改完先在本机跑这个脚本，应当没有漏。
6. 截图测试不用改。改完以后，审核的人会重拍上架截图。

## 3 可以改的文件

- `apps/ios/Teleply/**`：只为本地化改，也就是换成 `LK`/`L`、把插值和拼接做成整句。不改逻辑和布局。
- `apps/ios/TeleplyCore/Sources/TeleplyState/*`：只限会显示到界面上的文字，同上。
- `apps/ios/TeleplyIslandWidget/**`：同上。
- 两个 `Localizable.xcstrings`；`apps/ios/Teleply/Resources/*/InfoPlist.strings`（缺英文才改）。
- 新建 `apps/ios/scripts/check-strings.py`、`apps/ios/scripts/strings-allowlist.txt`；`apps/ios/scripts/ci-check.sh` 只加一行调用。
- 已有测试比对的中文原文如果变了，测试照着改。中文原文最好不变。

## 4 规矩

照 `docs/handoff-1126-fixes.md` 第 9 节。另外：

- 这台电脑没有 Swift，不要下载或安装任何软件。推送、Codemagic、TestFlight 由审核的人做。
- `.xcstrings` 是 JSON，用脚本改：`json.load` → 加条目 → `json.dumps(indent=2, ensure_ascii=False)` 再加一个换行。改之前先确认原文件读进来再写回去一字不差。新条目加在末尾就行。
- 上几批在 Codemagic 上编不过的写法，别再犯：
  - `compactMap(SomeType.init)` 在有两个同名构造时有歧义，要用闭包；
  - 应用目标默认在主线程，给系统协议写的类型要加 `nonisolated`。
  这一路还要注意：`LocalizedStringKey` 不能当 String 用；`Text(verbatim:)` 不查目录；`String(format:)` 的占位要和参数类型对上（整数用 `%lld`、字符串用 `%@`）。

## 5 结果

**结论**：第 2 节的字面量补完了；`check-strings.py` 在本机跑过，0 条漏；这台电脑没有 Swift，**没编译、没跑测试、没跑截图**，等 Codemagic。

**补了多少条**

- 第一次跑脚本：107 条（92 条纯字面量 + 15 条带插值）。
- `Teleply/Resources/Localizable.xcstrings`：849 → 1000 条，新增 151 条。
- `TeleplyIslandWidget/Localizable.xcstrings`：6 → 7 条，新增 1 条（`遥应 · %@`）。
- 新增条目都带 `en`；单复数敏感的两处（`可用重置`、`需要你批准 · %lld 步`）改成不分单复数的写法或加了复数变体。

**改了哪些显示方式**

- 收 String 的控件改成内部查目录：`CardStatus`、`CardNote`、`CheckRow`、`ChoiceRowLabel`、`CodePanel` 的 `copyLabel`、附件 Tile 的 status、文件页的 `fileNote`/`transfer`、各处 `Text(error)`/`Text(note)`。`AccountTextButton` 和 `NoteBar` 原本就查目录，没动。
- 三元表达式不再落到 String 的 verbatim 重载：`Text`/`Button`/`accessibility*` 里 `cond ? "…" : "…"` 改用 `LK(...)` 或 `L(...)`，例如展开/收起、运行中/已完成、隐藏/显示、附件搜索提示、保存/分享菜单。
- 拼接句整句化：在 `Localized.swift` 新增 `LF(_:_:)`，把 `" · 已更新"`、`"打开 " + 名字`、`"读不到 " + 原因`、`"第 N 行：" + 内容`、`"删除（N）"`、`"归档于 " + 时间` 等改成一条带 `%@`/`%lld` 的整句。
- 带插值的状态/辅助句在显示处用 `LF` 重建：发送等待、结束命令确认、本轮差异、展开全文、表格截断、上下文用量、检查清单进度。
- `TeleplyState` 里 7 句带数字/名字的句子（新建对话读项目失败、图片数量/大小、下载进度、Claude 设置、卡片已点）用 `String(format: NSLocalizedString(…, bundle: .main))` 拼；显式指向 App 目录。测试在包里跑时主 bundle 取不到目录，仍返回中文，旧断言不变。
- `Text(verbatim:)` 改成会查目录的 `Text(...)`：上下文环的无障碍标签和大内容视图；发送等待、结束命令确认不再用 `verbatim`。
- 灵动岛：`遥应 · <电脑>` 用扩展自己的目录查 `遥应 · %@`；其余岛词仍走 `IslandWords` 现有的中英切换。
- 另外新增 `checkResultSentence`，把「已核对：」加回执标签（回执标签已由 `Hints` 译成英文）拼成整句再查一次。

**例外清单**（`apps/ios/scripts/strings-allowlist.txt`，5 条）

- `内置命令`：`SuggestionRow` 只拿它比对电脑返回的 `scope`，不显示。
- `已核对：`：核对行的前缀，只在代码里拼；整句由 `checkResultSentence` 查目录。
- `按窄窗口显示`、`窗口`、`把界面按手机宽度显示，检查窄窗口的列表和推出的对话。只在这个调试版里有。`：`#if DEBUG` 的 iPad 调试项，不上架。

**脚本最后一次输出**

```
check-strings: 902 Chinese string literal(s), all covered (5 allowlisted).
```

**怎么核对的**

- 本机没有 Swift：没编译、没跑测试、没跑模拟器或 Codemagic。
- 改了 35 个 Swift 文件，全部过了括号/字符串配平脚本（放在工作区子文件夹，不进仓库）：0 处不闭合。
- 两个 `.xcstrings` 先用 `json.load` 读入，确认 `json.dumps(indent=2, ensure_ascii=False) + "\n"` 与原文件逐字节相同后才写；新条目都加在末尾。目录的 diff 只有新增，0 行删除。
- 新代码里没有原始字符串，没有新依赖；没改版本号、README、`project.yml`。

**没做什么 / 知道的缺口**

- 没推送、没合并、没跑 Codemagic/TestFlight、没上真机。
- 没改 `TeleplyModel`（不在第 3 节可改范围）。那里有几类句子是辅助函数拼好的：用量页的日期/重置行（`resetLine`/`resetExpiryLine`/`sourceLine`）、新建对话的进度和顶部条（`newJobProgress`/`newJobDock`/`newJobState`）、会话状态页脚（`footer`）。界面只能整句查目录，带日期/数量的那些仍是中文；要补齐得改 `TeleplyModel`，等指示。
- 调试页（`#if DEBUG`）和诊断记录正文按第 2 节第 3 条没翻。

**最担心编不过的几处**

1. `LF` 的 `CVarArg...` 配 `String(format:)`：`%lld` 收到 `Int`/`Int64`、`%@` 收到 `String` 的地方很多（`ArchivedView` 的删除、`GenericCards` 的展开行数、`ChatRows` 的子对话数、`UsageView` 的重置次数），本机不能编译核对。
2. `Text(LK(...))` / `Button(LK(...))` 的重载：`LK` 返回 `LocalizedStringKey`；三元里同时出现 `L(...)`（String）和 `LK(...)` 的地方都按分支写开了，但 `Button` 的 `StringProtocol` 与 `LocalizedStringKey` 两个初始化器只能等编译器确认。
3. `NotifyVoiceSettings` 里 `LabeledContent { … } label: { … }` 的双闭包初始化器。
4. `TeleplyState` 里 `NSLocalizedString(…, bundle: .main)` 与 `String(format:)` 在 Swift 6 MainActor 默认隔离的包里能否直接编译；`swift test` 时主 bundle 不是 App，仍返回中文。
5. `RuntimePanel.contextAccessibility` 的 `Int?` map/coalesce，和 `ChatRows.detailBody` 用 `hasPrefix(" · ")` 去掉前缀的假设（英文译文也保留了这个前缀）。
6. 灵动岛扩展里 `NSLocalizedString(…, bundle: .main)` 取的是扩展自己的目录；如果 Xcode 把扩展的 `.xcstrings` 编到别处，英文会回退中文，只能等 Codemagic 看。
