# App Store 上架资料（遥应 iPhone 版）

记于 2026-10-31，11-29 为 1.0 更新（支持的助手加上 Antigravity、iPad、截图尺寸）。这里是要填进 App Store Connect 的文字和选项，照着复制即可。首发地区：中国大陆以外（用户 10-31 定：先上外区，国区等 APP 备案）。

## 网址

- 支持网址：`https://pocketagentdesk.com/support`
- 营销网址：`https://pocketagentdesk.com`
- 隐私政策网址：`https://pocketagentdesk.com/privacy`

这三个网址 11-29 都打得开（HTTP 200），提交审核前再打开确认一遍。

## 名称、副标题、类别

| | 简体中文 | English |
|---|---|---|
| 名称 | 遥应 | Teleply |
| 副标题（30 字以内） | 手机上接着用电脑上的 AI 助手 | Coding agents, from your phone |

类别：主要“开发者工具”，次要“效率”。

## 描述

简体中文：

```
遥应把你电脑上 AI 编程助手的对话放到手机上。离开电脑时，也能看它做到了哪一步、回答它的提问、给它发新的要求。

· 看进度：对话在跑、在等你确认、已经做完，一眼就知道；锁屏和灵动岛上也能看到。
· 随手回复：文字、照片、语音都能发，直接进到电脑上的那段对话里。
· 回答提问：助手要你选择或批准时，在手机上直接点。
· 查看文件：打开电脑上的文档、表格和网页预览。
· iPhone 和 iPad 都能用：iPad 上对话列表和对话左右两栏，列表可以收起来。
· 只连你自己的电脑：对话内容在手机和电脑之间转发，服务器不保存。

使用前要在 Windows 电脑上安装遥应电脑端（在 pocketagentdesk.com 下载），用同一个账号绑定。支持电脑上的 Claude Code、Codex、DeepSeek 和 Antigravity。
```

English:

```
Teleply puts the conversations of the AI coding assistants on your computer onto your phone. Away from your desk, see how far they got, answer their questions and send them new instructions.

• Follow progress: running, waiting for you, or done, at a glance — on the Lock Screen and in the Dynamic Island too.
• Reply on the go: text, photos and voice go straight into the conversation on your computer.
• Answer questions: when an assistant asks you to choose or approve, tap the answer on your phone.
• Open files: documents, spreadsheets and web previews from your computer.
• iPhone and iPad: on iPad the conversation list and the conversation sit side by side, and the list can be folded away.
• Only your own computer: conversations travel between your phone and your computer; our server does not keep them.

Teleply needs the Teleply computer app on a Windows PC (download at pocketagentdesk.com), bound to the same account. Works with Claude Code, Codex, DeepSeek and Antigravity on your computer.
```

以后加上中国大陆时，国区的描述和截图里去掉 Claude、Codex 这些名字。

## 关键词（100 字符以内，不写别家的商标）

- 简体中文：`远程,编程助手,AI,电脑,遥控,对话,开发者,代码,通知,灵动岛`
- English：`remote,coding,agent,AI,desktop,developer,code,assistant,companion,notifications`

## App 隐私（“App 隐私”页的问卷）

选“是，我们会从此 App 收集数据”，然后勾这几项。每一项都选：用于“App 功能”；与用户身份关联；不用于跟踪。

| 数据类型 | 实际是什么 |
|---|---|
| 联系信息 → 电子邮件地址 | 注册、登录、找回密码用的邮箱 |
| 标识符 → 用户 ID | 账号编号 |
| 标识符 → 设备 ID | 推送标识（苹果分配，用来发遥应通知） |
| 用户内容 → 其他用户内容 | 灵动岛和锁屏显示的对话标题与状态，最多留一天 |
| 使用数据 → 其他使用数据 | 每台电脑每天的请求次数和流量，用来防滥用 |

不勾的：照片、音频、文件（只转发，不保存）、诊断、位置、浏览记录、购买。App 里的隐私清单 `PrivacyInfo.xcprivacy` 写的是同一份。

## 年龄分级

各类内容都选“无”。“不受限制的网页访问”选“否”：App 里没有地址栏，对话里的链接交给 Safari 打开。问卷里如果问到 AI 生成的内容，照实选“有”：内容来自用户自己电脑上的 AI 助手。

## 审核信息

- 需要登录：是。提交前用一个自己能收信的邮箱注册一个审核专用账号（网页上注册最稳，见下面第 5 步），账号和密码填在这里（这个账号不绑真实电脑）。
- 联系人：你的姓名、电话、邮箱（只给审核员看）。
- 附件：录一段一两分钟的屏幕录像，手机和电脑一起出镜：电脑端绑定、手机上看对话进度、回复一条、答一个提问。上传到“附件”。
- 备注（英文，原样复制）：

```
Teleply is a companion app for the Teleply computer app on Windows. It shows and answers the conversations of AI coding assistants (Claude Code, Codex, DeepSeek, Antigravity) running on the user's own PC. It is not a remote desktop: it never mirrors or controls the PC's screen. Without a bound PC, the account shows an empty "My Computers" list.

To see every feature without a PC, use the built-in sample: on the sign-in screen tap the gear at the top right → Developer Options → Open Local Sample. It runs on fixed sample data and does not connect to any server. The attached video shows the app with a real PC.

Demo account (no PC bound): see the sign-in fields above.
Account deletion: Settings → Account → Delete Account (asks for the password).
Sign-up and password reset are inside the app (email code).
The app uses only standard HTTPS encryption (ITSAppUsesNonExemptEncryption = NO).
```

## 价格与销售范围

- 价格：免费。
- 地区：全选，再去掉“中国大陆”。
- 如果地区里有欧盟：要声明是不是“商家（trader）”，选哪个都能在欧盟上架。
  - 选“是”：要填地址、电话、邮箱并通过验证，还要上传能证明名称和地址的文件；这些会公开在欧盟的商品页。
  - 选“不是”：什么都不用填；欧盟的商品页会注明，欧盟消费者保护法给的权利不适用。
  - 一次都不声明：欧盟地区不会上架。
  - 怎么选由你决定。苹果列的判断因素有：App 赚不赚钱（收费、内购、广告），有没有做商业推广，是不是为经营目的开发的。

## 截图

App 支持 iPad，所以要两组，每组 3 到 10 张，简体中文和英文各一套：
- 6.9 英寸 iPhone：1320 × 2868（iPhone 17 Pro Max 拍）；
- 13 英寸 iPad：2064 × 2752（iPad Pro 13 英寸拍）。

图由界面测试 `testStoreShotsChinese` / `testStoreShotsEnglish`（`-TeleplyStoreShots`，用官网那套编出来的示例，只出现 DeepSeek 这个名字，不显示「本地示例」提示）在 Codemagic 上拍。顺序：我的电脑、对话列表、回答提问、批准、运行中的对话；iPad 多一张左右两栏。灵动岛在模拟器里拍不出真实效果，不放。

## 在 App Store Connect 里怎么填（按顺序，11-29）

网址 appstoreconnect.apple.com →「App」→ 遥应。要填的文字都在本文前面各节，照着复制。

**现在就能做的**

1. **App 信息**（左边栏）
   - 名称、副标题、类别照「名称、副标题、类别」一节填；「内容版权」选否（内容来自用户自己的电脑）。
   - 右上角语言菜单里「添加语言」→ 英文（美国），再填一遍英文名称和副标题。
   - 「年龄分级」点「设置」，照「年龄分级」一节回答。
2. **价格与销售范围**：价格选免费；「App 销售范围」先全选，再取消「中国大陆」。
3. **商务**（英文界面叫 Business）：在页面最上面那一排，和「用户和访问」（Users and Access）在同一排，不在右上角名字的菜单里；只有账户持有人和管理员看得到。
   - 点进去 →「协议」（Agreements）标签页往下翻到「合规」（Compliance）→「数字服务法案」（Digital Services Act）旁边点「完成合规要求」（Complete Compliance Requirements）；
   - 选「这是商家账户」（This is a trader account）或「这不是商家账户」（This is not a trader account），见「价格与销售范围」一节；
   - 也可以先不做：第一次提交审核时，苹果会要你选。
4. **App 隐私**：
   - 隐私政策网址填 `https://pocketagentdesk.com/privacy`；
   - 「数据收集」选「是」，照「App 隐私」一节的表勾 5 项，每项都选「App 功能」「与用户身份关联」「不用于跟踪」，最后点「发布」。
5. **审核账号**：专门给审核员用，在网页上注册最稳：旧版 iPhone App 偶尔会误报「暂未开放注册」，网页没有这个问题。
   - 电脑浏览器打开 `https://app.pocketagentdesk.com` → 点「创建账号」；
   - 邮箱填一个自己能收信、平时不用的，密码至少 12 位 → 点「注册」；
   - 把邮件里的验证码填进去 → 点「验证」；
   - 在 iPhone 上用这个账号登录一次，确认能进；不用绑电脑。
6. **录屏**：用另一部手机拍 1 到 2 分钟，电脑屏幕和手机同框：电脑端绑定、手机上看进度、回复一条、回答一个提问。

**等 1.0 构建和截图到手后做的**

7. **版本页**：左边「iOS App」下面的「1.0 准备提交」。没有的话点「+」新建版本，填 1.0。
   - 「预览和截屏」：
     - 右上角语言选简体中文，「iPhone 6.9 英寸显示屏」拖入 5 张中文图（按 1 到 5 的顺序），「iPad 13 英寸显示屏」拖入 6 张；
     - 语言切到英文，同样拖英文那套。
   - 描述、关键词、支持网址、营销网址照「描述」「关键词」「网址」三节填，中英文各一份；「版权」填「2026 你的名字」。
   - 「构建版本」点「添加构建版本」，选 1.0。
   - 「App 审核信息」：
     - 勾「需要登录」，填第 5 步的账号和密码；
     - 联系人填你的；
     - 备注原样贴「审核信息」一节里那段英文；
     - 「附件」传第 6 步的录屏。
   - 「版本发布」选「手动发布此版本」：审核通过后由你点上架。
8. 右上角「添加以供审核」→「提交至 App 审核」。结果会发邮件，一般 1 到 3 天。被拒时，把苹果写的原文发给 Claude。

## 提交前核对

- 隐私政策、支持网址能打开；
- 用审核账号在 App 里登录、退出、删除账号都走一遍（删除后再注册一个新的审核账号）；
- 本地示例能打开；
- 版本号定为 1.0。
