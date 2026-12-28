import UIKit
import XCTest

/// Walks the app on the local demo and keeps one screenshot per page and variant (plan: 云端检查): 登录 when the
/// service is down, the demo's 登录, 我的电脑, the list, the sidebar, a conversation with Markdown and code, 会话状态,
/// sending, Claude's cards; from 0.4.0 the question and approval cards, 新建对话 and its job, 对话文件, a file, 本轮差异,
/// ＋, 左滑归档; 设置 with 已归档对话, and 开发者选项; from 0.4.1 the sidebar swiped out and back, a file picked from the
/// computer, DeepSeek's result file in Quick Look; from 0.4.2 the list's red [草稿]. Each picture is a test attachment;
/// with TEST_RUNNER_SHOTS_DIR on the xcodebuild line it is also written there.
final class ScreenshotTour: XCTestCase {
    @MainActor func testNewAgentPermissionRequiresConfirmation() {
        continueAfterFailure = false
        let app = launch(appearance: "light", extra: ["-TeleplyDemo", "-TeleplyDemoAgents"])
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 10))
            element.tap()
        }
        tap(app.buttons["进入示例"])
        tap(row(app, "测试电脑 A"))
        tap(app.buttons["新建对话"].firstMatch)
        tap(app.segmentedControls.buttons["测试助手"])
        let original = app.buttons["权限：默认权限"].firstMatch
        let automatic = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "全自动")).firstMatch
        tap(original)
        tap(automatic)
        tap(app.alerts.buttons["取消"])
        tap(original)
        tap(automatic)
        tap(app.alerts.buttons["确认选择此权限"])
        XCTAssertTrue(app.buttons["权限：全自动"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testLight() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone tour; the iPad has its own tests")
        try tour(variant: "light", appearance: "light")
    }

    @MainActor func testDark() throws {
        try tour(variant: "dark", appearance: "dark")
    }

    @MainActor func testLargestText() throws {
        try tour(variant: "xxxl", appearance: "light",
                 extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    }

    /// 0.6.2's 灵动岛样子 only, in both lights: the lock-screen card is white on light and dark on dark, so the two
    /// screenshots are what the user looks at. The whole tour takes minutes; this is the one page.
    @MainActor func testIslandLight() throws { try islandPreview(variant: "light", appearance: "light") }
    @MainActor func testIslandDark() throws { try islandPreview(variant: "dark", appearance: "dark") }
    @MainActor func testIslandEnglish() throws { try islandPreview(variant: "en", appearance: "light", language: "en") }

    /// 11-04: the website's pictures (pocketagentdesk.com) on the demo with DeepSeek alone (DemoSite): the site names no
    /// other AI product. Run them alone: codemagic.ps1 -Mode shots -Only "testSiteChinese testSiteEnglish ...".
    @MainActor func testSiteChinese() throws { try siteShots(variant: "site-zh", language: "zh-Hans") }
    @MainActor func testSiteEnglish() throws { try siteShots(variant: "site-en", language: "en") }
    @MainActor func testSiteIslandLight() throws { try islandPreview(variant: "site-zh-light", appearance: "light", site: true) }
    @MainActor func testSiteIslandDark() throws { try islandPreview(variant: "site-zh-dark", appearance: "dark", site: true) }
    @MainActor func testSiteIslandEnglishLight() throws { try islandPreview(variant: "site-en-light", appearance: "light", language: "en", site: true) }
    @MainActor func testSiteIslandEnglishDark() throws { try islandPreview(variant: "site-en-dark", appearance: "dark", language: "en", site: true) }

    /// 11-29 (iOS 1.0, design §2): the App Store pictures. The website's demo (DemoSite), the sample notice left out
    /// (-TeleplyStoreShots), five pages named `store-1…5`; an iPad adds its two columns as `store-6-ipad-split`. Run
    /// them alone: `codemagic.ps1 -Mode shots -Devices "iPhone 17 Pro Max,iPad Pro 13-inch (M5)" -Only
    /// "testStoreShotsChinese testStoreShotsEnglish"`.
    @MainActor func testStoreShotsChinese() throws { try storeShots(language: "zh-Hans") }
    @MainActor func testStoreShotsEnglish() throws { try storeShots(language: "en") }

    @MainActor func testStoreGlobalChinese() { storeGlobal(language: "zh-Hans") }
    @MainActor func testStoreGlobalEnglish() { storeGlobal(language: "en") }

    @MainActor private func storeGlobal(language: String) {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let flags = ["-TeleplyDemo", "-TeleplyDemoStore", "-TeleplyStoreShots", "-TeleplyDemoStoreVoice"]
        let app = launch(appearance: "light", language: language, extra: flags)
        defer { app.terminate() }
        func w(_ zh: String, _ en: String) -> String { word(zh, en, language) }
        func shot(_ page: String) {
            storeSnap(app, page: (pad ? "ipad-" : "") + "global-" + page, variant: w("zh", "en"))
        }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 15))
            element.tap()
        }
        func connect(capture: Bool = false) {
            tap(app.buttons[w("进入示例", "Open Sample")])
            let computer = row(app, w("书房的电脑", "Home PC"))
            XCTAssertTrue(computer.waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts[w("示例模式，未连接电脑",
                                              "Demo mode · No computer connected")].exists)
            if capture { shot("8-devices") }
            computer.tap()
        }
        func unfold() {
            let button = app.buttons[w("展开对话列表", "Show Conversation List")].firstMatch
            if button.exists { button.tap() }
        }
        func list() {
            if pad { unfold() } else { back(app) }
        }
        func restartAtList() {
            app.terminate()
            app.launch()
            connect()
        }
        connect(capture: true)
        let conflict = row(app, w("处理笔记冲突", "Resolve note conflicts"))
        let retry = row(app, w("验证断网重试", "Test offline retries"))
        let index = row(app, w("加快全文搜索", "Speed up note search"))
        XCTAssertTrue(index.waitForExistence(timeout: 10))
        shot("1-list")

        tap(conflict)
        let choice = row(app, w("保留两份", "Keep both copies"))
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        XCTAssertTrue(choice.isSelected)
        shot("2-question")
        list()
        tap(retry)
        let command = app.staticTexts["npm test -- retry"].firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 10))
        shot("3-approval")
        if pad {
            unfold()
            XCTAssertTrue(index.isHittable && command.isHittable)
            shot("10-split")
        }

        tap(app.buttons[w("对话菜单", "Conversation Menu")].firstMatch)
        tap(app.buttons[w("对话文件", "Conversation Files")].firstMatch)
        let file = w("重试检查.md", "retry-checks.md")
        tap(row(app, file))
        XCTAssertTrue(app.navigationBars[file].waitForExistence(timeout: 10))
        let body = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", w("验收条件", "Acceptance criteria"))).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        shot("6-file")

        restartAtList()
        tap(index)
        let process = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", w("正在处理 · 2 步", "Working · 2 steps"))).firstMatch
        XCTAssertTrue(process.waitForExistence(timeout: 15))
        let timer = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", w("正在跑命令 · ", "Running commands · "))).firstMatch
        XCTAssertTrue(timer.waitForExistence(timeout: 10))
        shot("4-running")
        list()
        tap(row(app, w("恢复未保存的草稿", "Recover unsaved drafts")))
        let transcript = w("再测一下断网重连，看看笔记有没有重复。", "Test reconnecting offline, and check for duplicate notes.")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", transcript)).firstMatch.waitForExistence(timeout: 15))
        shot("5-voice")

        restartAtList()
        tap(app.buttons[w("新建对话", "New Conversation")].firstMatch)
        for name in ["Codex", "Claude", "Antigravity"] {
            XCTAssertTrue(app.segmentedControls.buttons[name].waitForExistence(timeout: 10))
        }
        shot("7-assistants")

        restartAtList()
        tap(app.buttons[w("打开导航", "Open Navigation")].firstMatch)
        tap(app.buttons[w("设置", "Settings")].firstMatch)
        for name in [w("开发者选项", "Developer Options"), w("灵动岛样子", "Dynamic Island Style")] {
            let button = app.buttons[name].firstMatch
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            tap(button)
        }
        XCTAssertTrue(app.staticTexts[w("锁屏卡片 · 浅色", "Lock Screen Card · Light")].firstMatch.waitForExistence(timeout: 10))
        shot("9-lock")
    }

    /// 0.9.0 (handoff 第三段): the fake testing helper alone, on the demo opened with -TeleplyDemoAgents — the list
    /// with its rows, its conversation with the generic card, and 新建对话 with it picked. Run them alone:
    /// `codemagic.ps1 -Mode shots -Only "testAgentsLight testAgentsDark"`.
    @MainActor func testAgentsLight() throws { try agentsShots(variant: "light", appearance: "light") }
    @MainActor func testAgentsDark() throws { try agentsShots(variant: "dark", appearance: "dark") }

    /// A button by part of its label: rows, computers and option cards read their whole text as their label.
    @MainActor private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// 0.9.0: the test helper on the demo with -TeleplyDemoAgents (handoff 3.7). Nothing of the other pages changes:
    /// this group is only run with -Only.
    @MainActor private func agentsShots(variant: String, appearance: String) throws {
        continueAfterFailure = true
        let app = launch(appearance: appearance, extra: ["-TeleplyDemo", "-TeleplyDemoAgents"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "测试电脑 A had no 连接")
        connect.tap()

        // The list: the fake helper's conversations are among the demo's rows.
        let waiting = row(app, "测试对话 B")
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "the list never showed 测试对话 B")
        snap(app, page: "agents-list", variant: variant)

        // Its conversation: the generic approval card from its own state.
        waiting.tap()
        let card = app.staticTexts["测试助手想运行命令"].firstMatch
        if card.waitForExistence(timeout: 10) {
            for _ in 0..<3 where !card.isHittable { app.swipeUp() }
            snap(app, page: "agents-conversation", variant: variant)
        }
        // 0.9.1: a new assistant's 用量, from its own `agents.testing` section in /api/usage.
        let menu = app.buttons["对话菜单"].firstMatch
        if menu.waitForExistence(timeout: 5) {
            menu.tap()
            let usage = app.buttons["用量"].firstMatch
            if usage.waitForExistence(timeout: 5) {
                usage.tap()
                sleep(1)
                snap(app, page: "agents-usage", variant: variant)
                app.swipeDown()
            }
        }
        back(app)

        // 新建对话 with the fake helper picked: its project row comes from its own /options.
        let pencil = app.buttons["新建对话"].firstMatch
        if pencil.waitForExistence(timeout: 5) {
            pencil.tap()
            let segment = app.segmentedControls.buttons["测试助手"]
            let source = segment.exists ? segment : app.buttons["测试助手"].firstMatch
            if source.waitForExistence(timeout: 10) {
                source.tap()
                let project = row(app, "测试项目")
                _ = project.waitForExistence(timeout: 10)
                sleep(1)
                snap(app, page: "agents-new-chat", variant: variant)
            }
        }
    }

    /// The simulator's own notice ("Ready for Apple Intelligence", 11-04) covers the top of the page for some seconds.
    @MainActor private func siteSnap(_ app: XCUIApplication, page: String, variant: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notice = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Apple Intelligence")).firstMatch
        for _ in 0..<30 where notice.exists { sleep(1) }
        snap(app, page: page, variant: variant)
    }

    /// The App Store pictures are the whole screen at its own size (no crop, no scale): the same wait as siteSnap,
    /// then screenSnap. An iPad's own screenshot is the one used.
    @MainActor private func storeSnap(_ app: XCUIApplication, page: String, variant: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notice = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Apple Intelligence")).firstMatch
        for _ in 0..<30 where notice.exists { sleep(1) }
        screenSnap(app, page: page, variant: variant)
    }

    @MainActor private func siteShots(variant: String, language: String) throws {
        continueAfterFailure = true
        let app = launch(appearance: "light", language: language, extra: ["-TeleplyDemo", "-TeleplyDemoSite"])
        let enter = app.buttons[word("进入示例", "Open Sample", language)]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        siteSnap(app, page: "site-login", variant: variant)
        enter.tap()
        XCTAssertTrue(app.staticTexts[word("我的电脑", "My Computers", language)].waitForExistence(timeout: 10), "我的电脑 never showed")
        siteSnap(app, page: "site-devices", variant: variant)
        let connect = row(app, word("书房的电脑", "Home PC", language))
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "the demo computer had no connect button")
        connect.tap()

        let question = row(app, word("重做登录页的样式", "Restyle the login page", language))
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the list never showed its rows")
        siteSnap(app, page: "site-list", variant: variant)

        // The question card with an option chosen (the first picture on the home page).
        question.tap()
        let option = row(app, word("保留现在的布局", "Keep the layout", language))
        XCTAssertTrue(option.waitForExistence(timeout: 10), "the question card never showed")
        if option.exists {
            option.tap()
            app.swipeUp()
            siteSnap(app, page: "site-question", variant: variant)
        }
        back(app)

        let approval = row(app, word("清理构建缓存", "Clear the build cache", language))
        XCTAssertTrue(approval.waitForExistence(timeout: 10), "the approval row never showed")
        if approval.exists {
            approval.tap()
            XCTAssertTrue(app.buttons[word("仅允许本次", "Allow Once", language)].waitForExistence(timeout: 10), "the approval card never showed")
            app.swipeUp()
            siteSnap(app, page: "site-approval", variant: variant)
            back(app)
        }

        let runningTitle = word("把接口文档做成 Word", "Turn the API notes into a Word file", language)
        let running = row(app, runningTitle)
        XCTAssertTrue(running.waitForExistence(timeout: 10), "the running row never showed")
        if running.exists {
            running.tap()
            XCTAssertTrue(app.staticTexts[runningTitle].firstMatch.waitForExistence(timeout: 10), "the running conversation never opened")
            siteSnap(app, page: "site-running", variant: variant)
            back(app)
        }

        // A finished turn's reply, then its files.
        let doneTitle = word("修复列表排序", "Fix the list order", language)
        let done = row(app, doneTitle)
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the finished row never showed")
        if done.exists {
            done.tap()
            XCTAssertTrue(app.staticTexts[doneTitle].firstMatch.waitForExistence(timeout: 10), "the finished conversation never opened")
            sleep(1)
            siteSnap(app, page: "site-reply", variant: variant)
            let more = app.buttons[word("对话菜单", "Conversation Menu", language)].firstMatch
            if more.waitForExistence(timeout: 5) {
                more.tap()
                let files = app.buttons[word("对话文件", "Conversation Files", language)].firstMatch
                if files.waitForExistence(timeout: 5) {
                    files.tap()
                    let note = row(app, word("修改说明.md", "change-notes.md", language))
                    XCTAssertTrue(note.waitForExistence(timeout: 10), "对话文件 never listed its files")
                    siteSnap(app, page: "site-files", variant: variant)
                }
            }
        }
        app.terminate()
    }

    /// 11-29 (iOS 1.0, design §2): the five App Store pages, taken from the same demo as the website's pictures with
    /// the sample notice hidden; an iPad adds the two columns. Nothing is cropped or scaled (screenSnap): a 6.9-inch
    /// iPhone gives 1320 x 2868, a 13-inch iPad in portrait 2064 x 2752. The iPad's pictures are named `ipad-…` so
    /// they cannot take the iPhone set's names in build/shots.
    @MainActor private func storeShots(language: String) throws {
        continueAfterFailure = true
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if pad {
            // App Store Connect asks for the 13-inch iPad's portrait pictures; the tour's other iPad tests do the same.
            XCUIDevice.shared.orientation = .portrait
            addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        }
        let variant = (pad ? "ipad-" : "") + (language == "en" ? "en" : "zh")
        let app = launch(appearance: "light", language: language,
                         extra: ["-TeleplyDemo", "-TeleplyDemoSite", "-TeleplyStoreShots"])
        let enter = app.buttons[word("进入示例", "Open Sample", language)]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts[word("我的电脑", "My Computers", language)].waitForExistence(timeout: 10), "我的电脑 never showed")
        // §2.1: the picture must not say it is a sample.
        XCTAssertFalse(app.staticTexts[word("示例模式，未连接电脑",
                                            "Demo mode · No computer connected", language)].exists,
                       "the sample notice is still shown")
        storeSnap(app, page: "store-1-devices", variant: variant)

        let connect = row(app, word("书房的电脑", "Home PC", language))
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "the demo computer had no connect button")
        connect.tap()

        // store-2: 等待处理 and 运行中 are the first two rows (DemoSite.rows).
        let question = row(app, word("重做登录页的样式", "Restyle the login page", language))
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the list never showed its rows")
        let running = row(app, word("把接口文档做成 Word", "Turn the API notes into a Word file", language))
        XCTAssertTrue(running.waitForExistence(timeout: 5), "the list showed no running row")
        storeSnap(app, page: "store-2-list", variant: variant)

        // store-3: the question card with one option chosen (the website's first picture).
        question.tap()
        let option = row(app, word("保留现在的布局", "Keep the layout", language))
        XCTAssertTrue(option.waitForExistence(timeout: 10), "the question card never showed")
        // A left-over fold from an earlier run would take the list away; the two-column pictures want it back.
        if pad { showListIfFolded(app) }
        option.tap()
        app.swipeUp()
        storeSnap(app, page: "store-3-question", variant: variant)
        if pad { showListIfFolded(app) } else { back(app) }

        // store-4: the approval card.
        let approval = row(app, word("清理构建缓存", "Clear the build cache", language))
        XCTAssertTrue(approval.waitForExistence(timeout: 10), "the approval row never showed")
        approval.tap()
        XCTAssertTrue(app.buttons[word("仅允许本次", "Allow Once", language)].waitForExistence(timeout: 10), "the approval card never showed")
        app.swipeUp()
        storeSnap(app, page: "store-4-approval", variant: variant)
        if pad { showListIfFolded(app) } else { back(app) }

        // store-5: the running conversation, its process under way.
        running.tap()
        XCTAssertTrue(app.staticTexts[word("把接口文档做成 Word", "Turn the API notes into a Word file", language)].firstMatch.waitForExistence(timeout: 10),
                      "the running conversation never opened")
        storeSnap(app, page: "store-5-running", variant: variant)

        guard pad else {
            app.terminate()
            return
        }
        // store-6: the iPad's two columns, the list on the left and a conversation on the right. A finished turn shows
        // more of the page than the running one just taken.
        let done = row(app, word("修复列表排序", "Fix the list order", language))
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the finished row never showed")
        done.tap()
        XCTAssertTrue(app.staticTexts[word("修复列表排序", "Fix the list order", language)].firstMatch.waitForExistence(timeout: 10),
                      "the finished conversation never opened")
        showListIfFolded(app)
        sleep(1)
        storeSnap(app, page: "store-6-ipad-split", variant: variant)
        app.terminate()
    }

    /// 11-27: an earlier run may have left the iPad's list folded; the two-column picture needs it beside the
    /// conversation, and the same button unfolds it.
    @MainActor private func showListIfFolded(_ app: XCUIApplication) {
        let unfold = app.buttons["展开对话列表"].firstMatch
        if unfold.waitForExistence(timeout: 1) {
            unfold.tap()
            sleep(1)
        }
    }

    /// 0.6.5: the first main pages in English: sign-in, computers, list, one conversation.
    @MainActor func testEnglishMain() throws { try englishMain() }

    @MainActor private func englishMain() throws {
        continueAfterFailure = true
        let app = launch(appearance: "light", language: "en", extra: ["-TeleplyDemo"])
        let enter = app.buttons["Open Sample"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the English demo sign-in never showed")
        snap(app, page: "02-demo-login", variant: "en")
        enter.tap()
        XCTAssertTrue(app.staticTexts["My Computers"].waitForExistence(timeout: 10), "My Computers never showed")
        snap(app, page: "03-devices", variant: "en")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "the English connect button never showed")
        connect.tap()
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the English list never showed")
        snap(app, page: "04-list", variant: "en")
        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")
        snap(app, page: "08-chat", variant: "en")
        app.terminate()
    }

    @MainActor private func word(_ zh: String, _ en: String, _ language: String) -> String {
        language == "en" ? en : zh
    }

    @MainActor private func islandPreview(variant: String, appearance: String, language: String = "zh-Hans", site: Bool = false) throws {
        continueAfterFailure = true
        let app = launch(appearance: appearance, language: language, extra: site ? ["-TeleplyDemo", "-TeleplyDemoSite"] : ["-TeleplyDemo"])
        let enter = app.buttons[word("进入示例", "Open Sample", language)]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts[word("我的电脑", "My Computers", language)].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = row(app, site ? word("书房的电脑", "Home PC", language) : "测试电脑 A")
        if connect.waitForExistence(timeout: 5) { connect.tap() }
        let menu = app.buttons[word("打开导航", "Open Navigation", language)]
        XCTAssertTrue(menu.waitForExistence(timeout: 15), "the list never showed")
        menu.tap()
        let gear = app.buttons[word("设置", "Settings", language)].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "设置 was not in the sidebar")
        gear.tap()
        XCTAssertTrue(app.navigationBars[word("设置", "Settings", language)].waitForExistence(timeout: 10), "设置 never opened")
        app.swipeUp()
        let developer = app.buttons[word("开发者选项", "Developer Options", language)].firstMatch
        for _ in 0..<3 where !developer.isHittable { app.swipeUp() }
        XCTAssertTrue(developer.isHittable, "开发者选项 could not be reached")
        developer.tap()
        XCTAssertTrue(app.navigationBars[word("开发者选项", "Developer Options", language)].waitForExistence(timeout: 10), "开发者选项 never opened")
        let island = app.buttons[word("灵动岛样子", "Dynamic Island Style", language)].firstMatch
        for _ in 0..<3 where !island.isHittable { app.swipeUp() }
        XCTAssertTrue(island.isHittable, "灵动岛样子 could not be reached")
        island.tap()
        XCTAssertTrue(app.navigationBars[word("灵动岛样子", "Dynamic Island Style", language)].waitForExistence(timeout: 10), "灵动岛样子 never opened")
        // 0.6.2: the lock-screen card in both lights first, then the fixed-width compact island.
        snap(app, page: "27-island-lock-light", variant: variant)
        for (title, page) in [(word("锁屏卡片 · 深色", "Lock Screen Card · Dark", language), "27-island-lock-dark"),
                              (word("紧凑（灵动岛）", "Compact (Dynamic Island)", language), "27-island-compact")] {
            let header = app.staticTexts[title].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 5), "\(title) was not on the page")
            _ = reach(app, header)
            scrollSlowly(app)  // reach stops when the header is only just on screen; its content is under it
            snap(app, page: page, variant: variant)
        }
        app.terminate()
    }

    /// 0.6.4: the list's running row and the conversation page's 正在思考 line, from the demo's fixed running turn.
    @MainActor func testRunningLight() throws { try runningShots(variant: "light", appearance: "light") }
    @MainActor func testRunningEnglish() throws { try runningShots(variant: "en", appearance: "light", language: "en") }

    @MainActor private func runningShots(variant: String, appearance: String, language: String = "zh-Hans") throws {
        continueAfterFailure = true
        let app = launch(appearance: appearance, language: language, extra: ["-TeleplyDemo"])
        let enter = app.buttons[word("进入示例", "Open Sample", language)]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts[word("我的电脑", "My Computers", language)].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        if connect.waitForExistence(timeout: 5) { connect.tap() }
        let running = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "运行中示例")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 10), "the running row never showed")
        snap(app, page: "27-running-list", variant: variant)
        running.tap()
        // The navigation bar's identifier is not the title on this iOS; the page's own title text is.
        XCTAssertTrue(app.staticTexts["运行中示例"].firstMatch.waitForExistence(timeout: 10),
                      "the running conversation never opened")
        snap(app, page: "27-running-chat", variant: variant)
        app.terminate()
    }

    /// 11-17: reading above while output arrives (user, iPhone 0.7.4: every conversation went back to the bottom within
    /// a second). With -TeleplyDemoLive the demo page gets a frame every half second and a yellow probe line (follow,
    /// near the bottom, unseen, scroll phase, frame count, then what last moved the page). A picture at each step, and
    /// the probe's words beside it.
    @MainActor func testScrollHold() throws {
        continueAfterFailure = true
        let app = launch(appearance: "light", extra: ["-TeleplyDemo", "-TeleplyDemoLive"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        if connect.waitForExistence(timeout: 5) { connect.tap() }
        let search = app.textFields["搜索对话标题或文件夹"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "the list's search never showed")
        search.tap()
        search.typeText("performance\n")
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "长会话性能示例")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the 200-message sample never showed")
        row.tap()
        XCTAssertTrue(app.staticTexts["scroll-probe"].firstMatch.waitForExistence(timeout: 10), "the probe line never showed")
        sleep(3)
        probeShot(app, "30-scroll-0-opened")
        // A slow drag down by most of the screen, and the finger lifts without a fling. A third of the screen moved the
        // simulator's page only about 100 points (Codemagic 6afbb0ad), and once less than the 48 that count as the
        // bottom (6afbbbab), where following again is right; this one has to end well above it.
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
        probeShot(app, "30-scroll-1-released")
        sleep(2)
        probeShot(app, "30-scroll-2-two-seconds")
        // The user's iPhone (11-17): at rest after a drag up, the page took itself for near the bottom and went back.
        let afterDrag = app.staticTexts["scroll-probe"].firstMatch.label
        XCTAssertTrue(afterDrag.hasPrefix("follow N"), "a drag up was pulled back to the bottom: \(afterDrag)")
        // Two ordinary flings further back.
        app.swipeDown()
        app.swipeDown()
        sleep(1)
        probeShot(app, "30-scroll-3-flung")
        sleep(3)
        probeShot(app, "30-scroll-4-four-seconds")
        let afterFlings = app.staticTexts["scroll-probe"].firstMatch.label
        XCTAssertTrue(afterFlings.hasPrefix("follow N"), "flings up were pulled back to the bottom: \(afterFlings)")
        // Back down with flings the other way until the page is at its end, then a rest there: at the bottom it follows
        // again. Four flings were not always enough to reach the end (6afbbe06 stopped 235 points short after farther
        // flings up), so up to eight, stopping once the page follows.
        for _ in 0..<8 where !app.staticTexts["scroll-probe"].firstMatch.label.hasPrefix("follow Y") {
            app.swipeUp()
            sleep(1)
        }
        sleep(2)
        probeShot(app, "30-scroll-5-back-down")
        let atBottom = app.staticTexts["scroll-probe"].firstMatch.label
        XCTAssertTrue(atBottom.hasPrefix("follow Y near Y"), "back at the bottom the page did not follow again: \(atBottom)")
        app.terminate()
    }

    /// 11-22: the iPad's two columns on the local demo, in portrait where the pictures come out right: the list on
    /// the left, the conversation on the right; the sidebar over the list column; 会话状态 as a real popover; 对话文件
    /// and a file; 本轮差异; 设置 as a form sheet.
    @MainActor func testIPadTour() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(appearance: "light", extra: ["-TeleplyDemo"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        screenSnap(app, page: "40-ipad-login", variant: "ipad-portrait")

        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        screenSnap(app, page: "41-ipad-devices", variant: "ipad-portrait")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "测试电脑 A had no 连接")
        connect.tap()
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        sleep(1)
        screenSnap(app, page: "42-ipad-list", variant: "ipad-portrait")

        // The sidebar still comes over the list column from the left.
        let menu = app.buttons["打开导航"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "the list's ☰ never showed")
        menu.tap()
        XCTAssertTrue(app.staticTexts["电脑遥控"].waitForExistence(timeout: 5), "the sidebar did not open")
        screenSnap(app, page: "43-ipad-drawer", variant: "ipad-portrait")
        app.buttons["关闭导航"].firstMatch.tap()
        sleep(1)

        // Two columns: the conversation opens on the right, the list stays on the left.
        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")
        XCTAssertTrue(menu.exists, "the list column left when the conversation opened")
        sleep(1)
        screenSnap(app, page: "44-ipad-split", variant: "ipad-portrait")

        // 会话状态 is a real popover on an iPad.
        let ring = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "上下文已用约")).firstMatch
        if ring.waitForExistence(timeout: 5), ring.isHittable {
            ring.tap()
            if app.staticTexts["上下文"].waitForExistence(timeout: 5) {
                screenSnap(app, page: "45-ipad-runtime", variant: "ipad-portrait")
            }
            // Off the popover onto the conversation's title bar: inert, and not a list row that would open another.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.06)).tap()
            _ = app.staticTexts["上下文"].waitForNonExistence(timeout: 3)
            sleep(1)
        }

        // 对话文件 and a file's page in the right column.
        let more = app.buttons["对话菜单"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "the conversation menu never showed")
        let files = app.buttons["对话文件"].firstMatch
        more.tap()
        if !files.waitForExistence(timeout: 3) {
            // The first tap can be taken by the popover that was just closing; one more opens the menu.
            more.tap()
        }
        XCTAssertTrue(files.waitForExistence(timeout: 5), "the conversation menu had no 对话文件")
        files.tap()
        let note = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "说明.md")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "对话文件 never listed 说明.md")
        screenSnap(app, page: "46-ipad-files", variant: "ipad-portrait")
        note.tap()
        XCTAssertTrue(app.navigationBars["说明.md"].waitForExistence(timeout: 10), "the file's page never opened")
        sleep(1)
        screenSnap(app, page: "47-ipad-file", variant: "ipad-portrait")
        back(app)

        // 本轮差异, from the turn's 处理过程 (which may be well above the bottom the page opened at).
        let process = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "处理过程")).firstMatch
        XCTAssertTrue(process.waitForExistence(timeout: 5), "the conversation had no 处理过程")
        for _ in 0..<8 where !process.isHittable { app.swipeDown() }
        XCTAssertTrue(process.isHittable, "处理过程 could not be reached")
        process.tap()
        let diff = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "本轮差异")).firstMatch
        XCTAssertTrue(diff.waitForExistence(timeout: 5), "处理过程 had no 本轮差异")
        if reach(app, diff) {
            diff.tap()
            XCTAssertTrue(app.navigationBars["本轮差异"].waitForExistence(timeout: 10), "本轮差异 never opened")
            sleep(1)
            screenSnap(app, page: "48-ipad-diff", variant: "ipad-portrait")
            back(app)
        }

        // 设置 as a form sheet.
        menu.tap()
        let gear = app.buttons["设置"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 5), "the sidebar had no 设置")
        gear.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5), "设置 never opened")
        screenSnap(app, page: "49-ipad-settings", variant: "ipad-portrait")
        app.terminate()
    }

    /// 11-27 (design §11.3, 线六): the iPad's conversation list folds away in the two columns and comes back — the
    /// list beside the conversation, the conversation alone, then the list again. iPhone skips it; the pictures are
    /// the screen's (an iPad's own screenshot comes out turned in landscape, Apple's forum 665859). It starts from
    /// wherever an earlier run left 对话列表收起: the button itself says which way it goes, so the first picture is
    /// the list beside the conversation either way. Run it alone: `codemagic.ps1 -Mode shots -Only
    /// "testIPadListCollapse" -Device "iPad mini"`.
    @MainActor func testIPadListCollapse() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(appearance: "light", extra: ["-TeleplyDemo"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "测试电脑 A had no 连接")
        connect.tap()
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")

        // An earlier run may have left the list folded: the same button unfolds it, so the pictures and the checks
        // below always start from the list beside the conversation.
        let maybeUnfold = app.buttons["展开对话列表"].firstMatch
        if maybeUnfold.waitForExistence(timeout: 3) {
            maybeUnfold.tap()
            sleep(1)
        }
        let fold = app.buttons["收起对话列表"].firstMatch
        XCTAssertTrue(fold.waitForExistence(timeout: 5), "the wide window's conversation has no 收起对话列表")
        let nav = app.buttons["打开导航"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 5), "the list column is not beside the conversation")
        XCTAssertTrue(nav.isHittable, "the list column is not beside the conversation")
        screenSnap(app, page: "55-ipad-list-open", variant: "ipad-portrait")
        let buttonBefore = fold.frame.minX

        fold.tap()
        let unfold = app.buttons["展开对话列表"].firstMatch
        XCTAssertTrue(unfold.waitForExistence(timeout: 5), "the button did not turn into 展开对话列表")
        // Folded, the list is accessibilityHidden: its ☰ is not in the accessibility tree at all, and reading
        // isHittable of a missing element is a failure of its own. Look for it first.
        XCTAssertFalse(nav.exists && nav.isHittable, "the list column stayed beside the folded conversation")
        screenSnap(app, page: "56-ipad-list-folded", variant: "ipad-portrait")
        // The conversation's title bar starts at the window's left edge now, where the list column used to be.
        XCTAssertLessThan(unfold.frame.minX, buttonBefore - 100, "the conversation did not take the window")

        XCTAssertTrue(unfold.exists, "the folded list has no button to come back")
        unfold.tap()
        XCTAssertTrue(app.buttons["收起对话列表"].firstMatch.waitForExistence(timeout: 5), "the list did not come back")
        screenSnap(app, page: "57-ipad-list-open-again", variant: "ipad-portrait")
        XCTAssertTrue(nav.waitForExistence(timeout: 5), "the unfolded list is not beside the conversation")
        XCTAssertTrue(nav.isHittable, "the unfolded list is not beside the conversation")
        app.terminate()
    }

    /// 11-22: turning the iPad while words are typed: the conversation stays open and the box keeps them (the
    /// pictures of a turned iPad in the simulator are windows on a wallpaper, so this test takes none).
    @MainActor func testIPadRotation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(appearance: "light", extra: ["-TeleplyDemo"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        if connect.waitForExistence(timeout: 5) { connect.tap() }
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")

        let box = composer(app)
        XCTAssertTrue(box.waitForExistence(timeout: 5), "the composer never showed")
        if focus(box) {
            box.typeText("转屏前写的字")
            skipKeyboardTip(app)
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let turned = textBox(app, "输入消息")
        XCTAssertTrue(turned.waitForExistence(timeout: 5), "the composer left after turning the iPad")
        XCTAssertEqual(turned.value as? String, "转屏前写的字", "the draft did not survive turning the iPad")
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.exists, "the conversation left when the iPad turned")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        XCTAssertEqual(textBox(app, "输入消息").value as? String, "转屏前写的字", "the draft did not survive turning back")
        app.terminate()
    }

    /// 11-22: the two columns on an iPad that starts in landscape. The app's own screenshot comes out turned in
    /// landscape (Apple's forum 665859), so these use the screen's.
    @MainActor func testIPadLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(appearance: "light", extra: ["-TeleplyDemo"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        sleep(1)
        print("IPAD landscape launch frame \(app.frame)")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "测试电脑 A had no 连接")
        connect.tap()
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        sleep(1)
        screenSnap(app, page: "50-ipad-landscape-list", variant: "ipad-landscape")
        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")
        sleep(1)
        print("IPAD landscape split frame \(app.frame)")
        screenSnap(app, page: "51-ipad-landscape-split", variant: "ipad-landscape")
        app.terminate()
    }

    /// 11-22: an iPad window that is not wide (Split View, Slide Over, or the debug narrow switch): one page at a
    /// time, the conversation pushed over the list exactly as on a phone, and the draft kept across a turn.
    @MainActor func testIPadNarrow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(appearance: "light", extra: ["-TeleplyDemo", "-TeleplyForceNarrow"])
        let enter = app.buttons["进入示例"]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        enter.tap()
        XCTAssertTrue(app.staticTexts["我的电脑"].waitForExistence(timeout: 10), "我的电脑 never showed")
        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        if connect.waitForExistence(timeout: 5) { connect.tap() }
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        screenSnap(app, page: "52-ipad-narrow-list", variant: "ipad-narrow")

        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].firstMatch.waitForExistence(timeout: 10), "the conversation never opened")
        sleep(1)
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.buttons.element(boundBy: 0).exists, "the narrow window has no back button")
        XCTAssertFalse(app.buttons["打开导航"].firstMatch.isHittable, "the narrow window kept the list beside the conversation")
        screenSnap(app, page: "53-ipad-narrow-chat", variant: "ipad-narrow")

        let box = composer(app)
        if box.waitForExistence(timeout: 5), focus(box) {
            box.typeText("窄窗口的字")
            skipKeyboardTip(app)
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        XCTAssertEqual(textBox(app, "输入消息").value as? String, "窄窗口的字", "the draft did not survive turning the iPad")
        app.swipeDown()  // put the keyboard away before the picture
        sleep(1)
        print("IPAD narrow landscape frame \(app.frame)")
        screenSnap(app, page: "54-ipad-narrow-landscape", variant: "ipad-narrow")
        back(app)
        XCTAssertTrue(app.buttons["打开导航"].firstMatch.waitForExistence(timeout: 5), "back did not return to the list")
        app.terminate()
    }

    /// A picture at once (no settling wait, unlike snap) and the probe line's words beside it.
    @MainActor private func probeShot(_ app: XCUIApplication, _ page: String) {
        let line = app.staticTexts["scroll-probe"].firstMatch
        let words = line.exists ? line.label : "(no probe line)"
        print("PROBE \(page): \(words.replacingOccurrences(of: "\n", with: " | "))")
        let note = XCTAttachment(string: words)
        note.name = page + "-probe"
        note.lifetime = .keepAlways
        add(note)
        let screenshot = app.screenshot()
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let name = "\(page)-light-iOS\(system.majorVersion).\(system.minorVersion)"
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            let base = URL(fileURLWithPath: folder)
            try? screenshot.pngRepresentation.write(to: base.appendingPathComponent(name + ".png"))
            try? words.write(to: base.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        }
    }

    /// One short, slow drag up (about a quarter of the screen), for bringing what is just under the bottom edge into
    /// view without the fling a normal swipe adds.
    @MainActor private func scrollSlowly(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46))
        start.press(forDuration: 0.3, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        sleep(1)
    }

    @MainActor private func tour(variant: String, appearance: String, language: String = "zh-Hans",
                                 extra: [String] = []) throws {
        continueAfterFailure = true

        let offline = launch(appearance: appearance, language: language, extra: extra + ["-TeleplyDemoUnreachable"])
        XCTAssertTrue(offline.buttons["重试"].waitForExistence(timeout: 20), "登录 never offered 重试 when the service was down")
        snap(offline, page: "01-unreachable", variant: variant)
        offline.terminate()

        let app = launch(appearance: appearance, language: language, extra: extra + ["-TeleplyDemo"])
        let enter = app.buttons[word("进入示例", "Open Sample", language)]
        XCTAssertTrue(enter.waitForExistence(timeout: 20), "the demo's 登录 never showed")
        snap(app, page: "02-demo-login", variant: variant)

        enter.tap()
        XCTAssertTrue(app.staticTexts[word("我的电脑", "My Computers", language)].waitForExistence(timeout: 10), "我的电脑 never showed")
        snap(app, page: "03-devices", variant: variant)

        let connect = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "测试电脑 A had no 连接")
        connect.tap()
        let first = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "原生阅读示例")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "the list never showed its rows")
        snap(app, page: "04-list", variant: variant)

        let menu = app.buttons[word("打开导航", "Open Navigation", language)]
        if menu.waitForExistence(timeout: 5) {
            menu.tap()
            if app.staticTexts["电脑遥控"].waitForExistence(timeout: 5) {
                snap(app, page: "05-drawer", variant: variant)
            }
            app.buttons["关闭导航"].firstMatch.tap()
        }

        // 0.4.1: a swipe right from the middle of the list pulls the sidebar out; a swipe left anywhere takes it back.
        sleep(1)
        first.swipeRight()
        XCTAssertTrue(app.staticTexts["电脑遥控"].waitForExistence(timeout: 5), "a swipe right on the list did not open the sidebar")
        if app.staticTexts["电脑遥控"].exists {
            snap(app, page: "27-drawer-swipe", variant: variant)
            app.swipeLeft()
            XCTAssertTrue(app.staticTexts["电脑遥控"].waitForNonExistence(timeout: 5), "a swipe left did not close the sidebar")
            if app.staticTexts["电脑遥控"].exists { app.buttons["关闭导航"].firstMatch.tap() }
        }
        // The swipe started on this row and must not have opened it (0.4.1 tour): no message box. The row's own title
        // reads as static text too, so the title is no sign of the conversation.
        XCTAssertFalse(composer(app).exists, "a swipe on a row opened its conversation")
        sleep(1)

        first.tap()
        XCTAssertTrue(app.staticTexts["原生阅读示例"].waitForExistence(timeout: 10), "the conversation never opened")
        sleep(1)
        snap(app, page: "06-reading", variant: variant)

        let ring = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "上下文已用约")).firstMatch
        if ring.waitForExistence(timeout: 5) {
            ring.tap()
            if app.staticTexts["上下文"].waitForExistence(timeout: 5) {
                snap(app, page: "07-runtime", variant: variant)
            }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            sleep(1)  // the popover closes before the next tap lands
        }

        // Sending on the demo (0.3.0): a send starts a turn (停止这一轮 shows), the next one queues. Typing waits for
        // the box to hold the keyboard focus (build 6adede40: a tap while the popover closed was swallowed).
        let field = composer(app)
        if field.waitForExistence(timeout: 5), focus(field) {
            field.typeText("hello")
            skipKeyboardTip(app)
            app.buttons["发送"].firstMatch.tap()
            if app.buttons["停止这一轮"].waitForExistence(timeout: 5) {
                snap(app, page: "08-sent", variant: variant)
            }
            let queue = app.buttons["发送并排队"].firstMatch
            if focus(field), queue.waitForExistence(timeout: 5) {
                field.typeText("one more")
                queue.tap()
                let promote = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "立即补充")).firstMatch
                if promote.waitForExistence(timeout: 5) {
                    app.swipeDown()
                    snap(app, page: "09-queued", variant: variant)
                }
            }
            let chip = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "模型：")).firstMatch
            if chip.waitForExistence(timeout: 5) {
                chip.tap()
                sleep(1)
                snap(app, page: "10-model-menu", variant: variant)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            }
        }

        // 本轮差异 and ＋ in the same conversation (0.4.0); the conversation files from its ⋯.
        let process = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "处理过程")).firstMatch
        if process.waitForExistence(timeout: 5), reach(app, process, up: false) {
            process.tap()
            let diff = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "本轮差异")).firstMatch
            if diff.waitForExistence(timeout: 5), reach(app, diff) {
                diff.tap()
                if app.navigationBars["本轮差异"].waitForExistence(timeout: 10) {
                    sleep(1)
                    snap(app, page: "14-diff", variant: variant)
                }
                back(app)
            }
        }
        let plus = app.buttons["添加附件或引用"].firstMatch
        if plus.waitForExistence(timeout: 5), plus.isHittable {
            plus.tap()
            sleep(1)
            snap(app, page: "15-plus", variant: variant)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            sleep(1)
        }
        let more = app.buttons["对话菜单"].firstMatch
        if more.waitForExistence(timeout: 5) {
            more.tap()
            let files = app.buttons["对话文件"].firstMatch
            if files.waitForExistence(timeout: 5) {
                files.tap()
                let note = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "说明.md")).firstMatch
                if note.waitForExistence(timeout: 10) {
                    snap(app, page: "16-files", variant: variant)
                    note.tap()
                    if app.navigationBars["说明.md"].waitForExistence(timeout: 10) {
                        sleep(1)
                        snap(app, page: "17-file", variant: variant)
                    }
                    back(app)
                }
            }
        }

        // 0.4.1: ＋ → 从电脑选择文件 → a folder → a file's page; 0.5.6: its ⋯ holds save, Quick Look and 添加到消息.
        if plus.waitForExistence(timeout: 5), plus.isHittable {
            plus.tap()
            let pick = app.buttons["从电脑选择文件"].firstMatch
            if pick.waitForExistence(timeout: 5) {
                pick.tap()
                let place = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "固定目录")).firstMatch
                if place.waitForExistence(timeout: 10) {
                    place.tap()
                    let file = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "遥应下载测试.txt")).firstMatch
                    if file.waitForExistence(timeout: 10) {
                        snap(app, page: "28-computer-folder", variant: variant)
                        file.tap()
                        let menu = app.buttons["文件菜单"].firstMatch
                        XCTAssertTrue(menu.waitForExistence(timeout: 10), "a computer file did not open its page")
                        if menu.exists {
                            snap(app, page: "29-computer-file", variant: variant)
                            menu.tap()
                            let add = app.buttons["添加到消息"].firstMatch
                            XCTAssertTrue(add.waitForExistence(timeout: 5), "the file's ⋯ had no 添加到消息")
                            if add.exists {
                                snap(app, page: "29b-file-menu", variant: variant)
                                add.tap()
                            }
                        }
                    }
                }
            }
        }

        // 0.4.2: words left in the box show on the list after a red [草稿].
        let box = composer(app)
        if box.waitForExistence(timeout: 5), focus(box) {
            box.typeText("还没发出去的话")
        }
        back(app)
        let marked = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "草稿：还没发出去的话")).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 5), "the list showed no 草稿 for a box left with words")
        if marked.exists { snap(app, page: "34-draft", variant: variant) }
        let cards = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Claude 下一步示例")).firstMatch
        if cards.waitForExistence(timeout: 10) {
            cards.tap()
            if app.staticTexts["Claude 下一步示例"].waitForExistence(timeout: 10) {
                app.swipeUp()
                snap(app, page: "11-cards", variant: variant)
            }
            back(app)
        }

        // Answering in the timeline (0.4.0): a Codex question chosen, then answered and folded; DeepSeek's approval;
        // Claude's desktop question.
        let question = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "只读问题记录")).firstMatch
        if question.waitForExistence(timeout: 10) {
            question.tap()
            let option = app.buttons["方案A，固定选项"].firstMatch
            if option.waitForExistence(timeout: 10) {
                option.tap()
                app.swipeUp()
                snap(app, page: "18-question", variant: variant)
                let submit = app.buttons["提交回答"].firstMatch
                if submit.waitForExistence(timeout: 5) {
                    submit.tap()
                    if app.buttons["修改答案"].waitForExistence(timeout: 10) {
                        snap(app, page: "19-answered", variant: variant)
                    }
                }
            }
            back(app)
        }
        let approval = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "DeepSeek 批准示例")).firstMatch
        if approval.waitForExistence(timeout: 10) {
            approval.tap()
            if app.buttons["仅允许本次"].waitForExistence(timeout: 10) {
                app.swipeUp()
                snap(app, page: "20-approval", variant: variant)
            }
            // 0.4.1: DeepSeek's result file: 查看成果文件 under its message, the Word file's page. 0.5.5: the Word file
            // fills the page as the phone shows it, with no Quick Look button.
            let result = app.buttons["查看成果文件"].firstMatch
            if result.waitForExistence(timeout: 5), reach(app, result, up: false) {
                result.tap()
                let word = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "翻译稿.docx")).firstMatch
                XCTAssertTrue(word.waitForExistence(timeout: 10), "查看成果文件 did not list the Word file")
                if word.exists {
                    snap(app, page: "30-deliverables", variant: variant)
                    word.tap()
                    if app.navigationBars["翻译稿.docx"].waitForExistence(timeout: 10) {
                        sleep(5)
                        snap(app, page: "31-word-file", variant: variant)
                        XCTAssertFalse(app.buttons["用快速查看打开"].exists, "the Word file's page still offers Quick Look")
                        back(app)
                    }
                }
            }
            back(app)
        }
        let prompt = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Claude 选项示例")).firstMatch
        if prompt.waitForExistence(timeout: 10) {
            prompt.tap()
            if app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "简洁要点")).firstMatch.waitForExistence(timeout: 10) {
                app.swipeUp()
                snap(app, page: "21-claude-question", variant: variant)
            }
            back(app)
        }

        // 新建对话 (0.4.0): the sheet, then the first message's page.
        let pencil = app.buttons["新建对话"].firstMatch
        if pencil.waitForExistence(timeout: 5) {
            pencil.tap()
            let first = textBox(app, "首条消息")
            if first.waitForExistence(timeout: 10) {
                sleep(1)
                snap(app, page: "22-new-chat", variant: variant)
                if focus(first) {
                    first.typeText("写一个测试")
                    skipKeyboardTip(app)
                    let create = app.buttons["创建并发送"].firstMatch
                    if create.waitForExistence(timeout: 5) {
                        create.tap()
                        if app.staticTexts["写一个测试"].firstMatch.waitForExistence(timeout: 10) {
                            snap(app, page: "23-new-job", variant: variant)
                        }
                        back(app)
                    }
                }
            }
        }

        // 左滑归档 and 撤销: a row on screen, slid left, stops on 归档 (0.4.1: never archived by the slide alone); a tap
        // archives.
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "只读问题记录")).firstMatch
        if row.waitForExistence(timeout: 10), reach(app, row) {
            row.swipeLeft()
            let archive = app.buttons["归档"].firstMatch
            _ = archive.waitForExistence(timeout: 3)
            snap(app, page: "33-swipe-archive", variant: variant)
            if archive.exists, archive.isHittable { archive.tap() }
            if app.buttons["撤销"].waitForExistence(timeout: 5) {
                snap(app, page: "24-undo", variant: variant)
            }
        }

        if menu.waitForExistence(timeout: 5) {
            menu.tap()
            let gear = app.buttons[word("设置", "Settings", language)].firstMatch
            if gear.waitForExistence(timeout: 5) {
                gear.tap()
                if app.navigationBars[word("设置", "Settings", language)].waitForExistence(timeout: 5) {
                    snap(app, page: "12-settings", variant: variant)
                    let archived = app.buttons["已归档对话"].firstMatch
                    if archived.waitForExistence(timeout: 5) {
                        archived.tap()
                        if app.navigationBars["已归档对话"].waitForExistence(timeout: 5) {
                            sleep(1)
                            snap(app, page: "25-archived", variant: variant)
                        }
                        back(app)
                    }
                    app.swipeUp()
                    snap(app, page: "26-settings-more", variant: variant)
                    let developer = app.buttons[word("开发者选项", "Developer Options", language)].firstMatch
                    if developer.waitForExistence(timeout: 5), reach(app, developer) {
                        developer.tap()
                        if app.navigationBars[word("开发者选项", "Developer Options", language)].waitForExistence(timeout: 5) {
                            snap(app, page: "13-developer", variant: variant)
                            let island = app.buttons[word("灵动岛样子", "Dynamic Island Style", language)].firstMatch
                            if island.waitForExistence(timeout: 5), reach(app, island) {
                                island.tap()
                                if app.navigationBars[word("灵动岛样子", "Dynamic Island Style", language)].waitForExistence(timeout: 5) {
                                    sleep(1)
                                    snap(app, page: "27-island", variant: variant)
                                }
                            }
                        }
                    }
                }
            }
        }
        app.terminate()
    }

    /// Scrolls the page (three times at most) until [element] can be tapped: up to reach what is below, down for
    /// what went under the title bar. A tap on an element that cannot be hit ends the whole test.
    @MainActor private func reach(_ app: XCUIApplication, _ element: XCUIElement, up: Bool = true) -> Bool {
        for _ in 0..<3 where !element.isHittable {
            if up { app.swipeUp() } else { app.swipeDown() }
        }
        return element.isHittable
    }

    /// The simulator's first keyboard shows a tip over the keys (QuickPath, "Continue"); it goes.
    @MainActor private func skipKeyboardTip(_ app: XCUIApplication) {
        let tip = app.buttons["Continue"].firstMatch
        if tip.exists, tip.isHittable { tip.tap() }
    }

    /// Taps [field] until it holds the keyboard focus (twice at most); typing without it fails the whole test.
    @MainActor private func focus(_ field: XCUIElement) -> Bool {
        for _ in 0..<2 {
            field.tap()
            sleep(1)
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true { return true }
        }
        return false
    }

    /// The composer's text box: a growing text field is a text view to XCUITest.
    @MainActor private func composer(_ app: XCUIApplication) -> XCUIElement {
        textBox(app, "输入消息")
    }

    /// A text box by its label, a text view or a text field.
    @MainActor private func textBox(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        let kinds = NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", label,
                                XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue)
        return app.descendants(matching: .any).matching(kinds).firstMatch
    }

    @MainActor private func back(_ app: XCUIApplication) {
        let bar = app.navigationBars.firstMatch
        let button = bar.buttons.element(boundBy: 0)
        if button.exists { button.tap() }
        sleep(1)
    }

    @MainActor private func launch(appearance: String, language: String = "zh-Hans", extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        let locale = language == "en" ? "en_US" : "zh_CN"
        app.launchArguments = ["-TeleplyAppearance", appearance, "-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-TeleplyOldLook"] + extra
        app.launch()
        return app
    }

    @MainActor private func snap(_ app: XCUIApplication, page: String, variant: String) {
        sleep(1)  // let the page finish rising into place (0.7 s, spec 5)
        let screenshot = app.screenshot()
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let name = "\(page)-\(variant)-iOS\(system.majorVersion).\(system.minorVersion)"
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// The same picture taken from the screen: an iPad's own screenshot comes out turned (and partly black) in
    /// landscape (Apple's forum 665859), while the screen's does not.
    @MainActor private func screenSnap(_ app: XCUIApplication, page: String, variant: String) {
        sleep(1)
        let screenshot = XCUIScreen.main.screenshot()
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let name = "\(page)-\(variant)-iOS\(system.majorVersion).\(system.minorVersion)"
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }
}
