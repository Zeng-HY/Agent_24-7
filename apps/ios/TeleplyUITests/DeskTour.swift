import UIKit
import XCTest

/// Keep the rest of a tour useful when one control is missing. Only the login, system menus and existing composer
/// use their visible labels. The first page and the conversation use the names in design §10.
final class DeskTour: XCTestCase {
    /// [unhurried]: keep the sample tasks running during accessibility queries on slow simulators.
    @MainActor private func launch(_ variant: String = "light", voice: String? = nil, unhurried: Bool = false,
                                   failFast: Bool = false) -> Walk {
        continueAfterFailure = !failFast
        let app = XCUIApplication()
        let english = variant == "en"
        var arguments = ["-TeleplyDemo", "-TeleplyAppearance", variant == "dark" ? "dark" : "light",
                         "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN",
                         "-teleply.home.sort", "state"]
        if let voice {
            arguments += voice.isEmpty ? ["-TeleplyDemoSilentHold"] : ["-TeleplyFakeVoice", voice]
        }
        if unhurried { arguments.append("-TeleplyUnhurried") }
        if variant == "inbox" { arguments.append("-TeleplyTestInbox") }
        if variant == "pdf" { arguments.append("-TeleplyTestPDF") }
        if variant == "large" { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launchArguments = arguments
        app.launch()
        let walk = Walk(self, app, variant)
        let enter = english ? "Open Sample" : "进入示例"
        let login = app.buttons[enter].firstMatch
        guard walk.wait(login, enter, timeout: 15) else { return walk }
        walk.tapElement(login, enter)
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", english ? "Home PC" : "家里的电脑")).firstMatch
        if !walk.element("home").exists && (computer.exists || computer.waitForExistence(timeout: 12)) {
            walk.tapElement(computer, "computer")
        }
        _ = walk.ready("home", timeout: 15)
        _ = walk.ready("home.thing.obj:paper", timeout: 12)
        walk.settle()
        return walk
    }

    /// Switch layouts in place, visit the directory, then open a draft without posting.
    @MainActor func testGiltInboxRequiresADestination() {
        let w = launch("inbox", unhurried: true, failFast: true)
        _ = w.ready("incoming.files")
        XCTAssertFalse(w.element("incoming.attach").exists)
        w.tap("home.thing.obj:paper")
        _ = w.ready("incoming.attach")
        w.snap("gilt-inbox")
        w.tap("incoming.attach")
        XCTAssertTrue(w.element("incoming.files").waitForNonExistence(timeout: 8))
        w.snap("gilt-inbox-attached")
    }

    @MainActor func testResultPDFWithoutAListing() {
        let w = launch("pdf", unhurried: true, failFast: true)
        w.tap("home.thing.obj:paper")
        guard let card = w.ready("page.made.0", timeout: 12) else { return }
        XCTAssertTrue(card.label.contains("参考文献.pdf"), card.label)
        XCTAssertLessThan(card.frame.height, 76)
        w.snap("gilt-pdf-result")
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
        XCTAssertTrue(w.app.buttons["文件菜单"].firstMatch.waitForExistence(timeout: 18))
        w.settle()
        w.snap("gilt-pdf-preview")
    }

    @MainActor func testGiltFlow() {
        let w = launch(unhurried: true, failFast: true)
        w.snap("gilt-list")
        w.tap("home.all")
        _ = w.ready("home.all.page")
        w.snap("gilt-grid")
        w.drag(from: w.at(0.12, 0.45), dx: w.app.frame.width * 0.68)
        _ = w.ready("home.directory")
        w.snap("gilt-return")
        w.tap("home.directory")
        w.snap("gilt-sidebar")
        _ = w.ready("directory.settings")
        w.tap("directory.settings")
        _ = w.ready("home.settings.full")
        w.snap("gilt-settings")
        w.at(0.18, 0.18).tap()
        w.settle()
        w.tap("directory.recent")
        _ = w.ready("home.new")
        w.tap("home.new")
        _ = w.ready("new.source.codex")
        w.tap("new.source.codex")
        w.snap("gilt-new-before")
        _ = w.ready("new.effort")
        w.tap("new.fast")
        w.snap("gilt-new")
        let first = w.app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "首条消息")).firstMatch
        w.type("Summarize the latest changes", in: first)
        w.snap("gilt-new-send")
    }

    @MainActor func testGiltNavigationAndSourceFilter() {
        let w = launch(unhurried: true, failFast: true)
        XCTAssertFalse(w.element("home.recent").exists, "Demo data must not enter recents")
        func openFilters() {
            let target = w.element("home.tune")
            guard target.waitForExistence(timeout: 10) else { XCTFail("Missing display options"); return }
            if target.wait(for: \.isHittable, toEqual: true, timeout: 6) { target.tap() }
            else {
                let frame = target.frame
                guard frame.width > 0 && frame.height > 0 && w.app.frame.contains(frame) else {
                    w.snap("gilt-filter-missing"); XCTFail("Filter is not in view"); return
                }
                w.app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            }
            _ = w.ready("home.tune.done")
        }
        openFilters()
        let source = w.element("home.source.deepseek")
        XCTAssertTrue(source.isSelected)
        w.tap("home.source.deepseek")
        XCTAssertFalse(source.isSelected)
        XCTAssertTrue(w.element("home.source.claude").isSelected)
        w.snap("gilt-sources")
        w.tap("home.tune.done")
        XCTAssertTrue(w.element("home.thing.deepseek:rent").waitForNonExistence(timeout: 4))
        w.tap("home.all")
        _ = w.ready("home.all.page")
        XCTAssertFalse(w.element("all.tile.thing|deepseek:rent").exists)
        openFilters()
        XCTAssertFalse(source.isSelected)
        w.tap("home.sources.all")
        XCTAssertTrue(source.isSelected)
        w.tap("home.tune.done")
        w.tap("home.all")
        _ = w.ready("home.thing.deepseek:rent")
    }

    @MainActor func testGiltDrawerNavigation() {
        let w = launch(unhurried: true, failFast: true)
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.new")
        w.tap("page.title")
        _ = w.ready("page.details.open")
        w.snap("gilt-title-details")
        w.at(0.05, 0.5).tap()
        w.settle()
        w.snap("gilt-reading")
        XCTAssertTrue(w.element("page.details.open").waitForNonExistence(timeout: 4))
        guard let heading = w.ready("page.title") else { return }
        heading.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        _ = w.ready("page.details.open")
        w.drag(from: w.at(0.25, 0.75), dx: w.app.frame.width * 0.6)
        XCTAssertTrue(w.element("page.details.open").waitForNonExistence(timeout: 4))
        w.drag(from: w.at(0.18, 0.55), dx: w.app.frame.width * 0.64)
        _ = w.ready("directory.settings")
        w.snap("gilt-reading-directory")
        w.at(0.95, 0.5).tap()
        w.settle()
        w.tap("page.new")
        XCTAssertTrue(w.ready("new.source.claude")?.isSelected == true)
    }

    @MainActor func testGiltProgressFollowsTheFold() {
        let w = launch(unhurried: true, failFast: true)
        w.tap("home.thing.codex:cust")
        _ = w.ready("page.stop")
        let progress = w.element("page.progress")
        w.snap("gilt-before-fold")
        XCTAssertTrue(progress.waitForExistence(timeout: 8))
        w.snap("gilt-progress")
        let rows = w.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "page.process."))
        guard rows.firstMatch.waitForExistence(timeout: 4), let row = rows.allElementsBoundByIndex.last else {
            XCTFail("No activity header"); return
        }
        w.tapElement(row, "expand activity")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 4))
        XCTAssertTrue(w.element("page.stop").exists)
        w.snap("gilt-expanded")
        w.tapElement(row, "collapse activity")
        XCTAssertTrue(progress.waitForExistence(timeout: 4))
        w.tap("page.steps")
        _ = w.ready("page.step.0")
        w.snap("gilt-steps")
    }

    @MainActor func testGiltNewLeavesDraftWithOriginalChat() {
        let w = launch(unhurried: true, failFast: true)
        w.tap("home.thing.obj:paper")
        w.tap("page.bar.text")
        let input = w.app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "输入消息")).firstMatch
        let draft = "Draft-271"
        w.type(draft, in: input)
        w.snap("gilt-send")
        w.tap("page.new")
        guard let source = w.ready("new.source.claude") else { return }
        XCTAssertTrue(source.isSelected)
        XCTAssertFalse(w.app.textViews.matching(NSPredicate(format: "value == %@", draft)).firstMatch.exists)
        // Dismiss through the system sheet grabber. Nothing is sent.
        let start = w.app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: w.app.frame.midX, dy: source.frame.minY - 16))
        start.press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.94))
        w.settle()
        XCTAssertTrue(source.waitForNonExistence(timeout: 5))
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.new")
        let restored = w.app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@ OR label == %@", draft, draft)).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        w.snap("gilt-draft-restored")
    }

    @MainActor func testHome() {
        let w = launch()
        w.snap("home")
        Thread.sleep(forTimeInterval: 10)
        w.snap("home-ten")
        if let list = w.ready("home") {
            list.swipeDown()
            w.settle()
            w.snap("home-earlier")
            list.swipeUp()
            w.settle()
        }
        w.tap("home.unfold.obj:paper")
        _ = w.ready("home.line.claude:paper")
        w.snap("home-thesis")
        w.tap("home.unfold.obj:paper")
        w.putAway()
        if !w.element("home.thing.deepseek:rent").waitForNonExistence(timeout: 3) { XCTFail("Put away, the row is still there") }
        w.putAway("home.thing.obj:paper", shots: false, takeBack: true)
        _ = w.ready("home.thing.obj:paper")
        w.snap("home-restored")
    }

    @MainActor func testBar() {
        let w = launch()
        _ = w.ready("home.question")
        if w.element("home.answer.1200").exists { w.tap("home.answer.1200") }
        else { w.tap("home.answer.nara") }
        w.snap("bar-answered")
        w.tap("home.bar.text")
        w.type("毕业论文", in: w.element("home.field"))
        _ = w.ready("home.found.0")
        w.snap("bar-found")
        w.type("，帮我列一份答辩提纲", in: w.element("home.field"))
        if let list = w.ready("home") {
            list.swipeDown()
            w.settle()
        }
        w.snap("bar-draft")
        if !w.element("home.send").exists || !w.element("home.send").isHittable { w.tap("home.bar.text") }
        w.tap("home.send")
        let sent = w.app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "home.capsule.", "毕业论文")).firstMatch
        _ = w.wait(sent, "new capsule")
        w.settle()
        w.snap("bar-sent")
    }

    @MainActor func testHold() {
        let w = launch(voice: "第四天早上改成十点再出门")
        w.trip()
        w.pressAndSnap("all.tile.ask|claude:trip", "hold-speaking")
        _ = w.ready("say.stop", timeout: 2)
        w.snap("hold-countdown")
        w.tap("say.change")
        _ = w.ready("home.field")
        w.snap("hold-edit")

        let hand = launch(voice: "第四天早上改成十点再出门")
        hand.trip()
        hand.dragToAssistant()
        _ = hand.ready("say.stop", timeout: 2)
        hand.snap("hold-handed")

        let quiet = launch()
        if let row = quiet.ready("home.thing.deepseek:rent") { row.press(forDuration: 1) }
        let menu = quiet.app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "hold.menu.")).firstMatch
        _ = quiet.wait(menu, "hold.menu.*")
        quiet.snap("hold-menu")

        let button = launch()
        let plus = button.element("home.new")
        if button.hittable(plus, "home.new") {
            // A card can disappear as soon as the finger lifts.
            DispatchQueue.main.asyncAfter(deadline: .now().advanced(by: .milliseconds(550))) {
                if button.element("hold.card").exists { XCTFail("A slow press on a button began a hold") }
            }
            plus.press(forDuration: 0.8)
            if button.element("hold.card").exists { XCTFail("A slow press on a button began a hold") }
        }
        // The sheet's submit button is present even before there is a message to send.
        _ = button.wait(button.app.buttons["创建并发送"].firstMatch, "Create and Send")
        button.snap("hold-button")

        let typing = launch()
        typing.tap("home.bar.text")
        let field = typing.element("home.field")
        _ = typing.wait(typing.app.keyboards.firstMatch, "keyboard")
        if typing.hittable(field, "home.field") {
            DispatchQueue.main.asyncAfter(deadline: .now().advanced(by: .milliseconds(550))) {
                if typing.element("hold.card").exists { XCTFail("A slow press in the field began a hold") }
            }
            field.press(forDuration: 0.8)
            if !typing.app.keyboards.firstMatch.exists { XCTFail("A slow press in the field dismissed the keyboard") }
            if typing.element("hold.card").exists { XCTFail("A slow press in the field began a hold") }
        }
        typing.snap("hold-field")
    }

    @MainActor func testReadFileFromPaperAndMenu() {
        for menu in [false, true] {
            // The menu requires a silent hold. A first-use permission alert consumes the gesture.
            let w = launch(voice: menu ? "" : nil, unhurried: true)
            w.tap("home.thing.obj:paper")
            _ = w.ready("page.made.0")
            if !w.element("home.thing.obj:paper").isHittable {
                w.at(0.005, 0.5).press(forDuration: 0.05, thenDragTo: w.at(0.85, 0.5))
            }
            w.settle()
            if menu {
                let row = w.element("home.thing.obj:paper")
                guard w.hittable(row, "home.thing.obj:paper") else { return }
                row.press(forDuration: 1)
                guard let file = w.ready("hold.menu.file0") else { return }
                XCTAssertTrue(file.label.contains("第三章 参考文献.docx"), file.label)
                w.tapElement(file, "hold.menu.file0")
            } else {
                w.tap("home.paper.obj:paper")
            }
            _ = w.wait(w.app.buttons["文件菜单"].firstMatch, "Reopened file")
        }
    }

    @MainActor func testPage() {
        page("light")
        let running = launch()
        running.tap("home.capsule.0")
        _ = running.ready("page.stop")
        running.snap("page-working")
        running.tap("page.bar.text")
        running.snap("page-steps")

        let w = launch(voice: "缺页码的那 3 条，再帮我查一遍")
        w.tap("home.thing.obj:paper")
        let bar = w.element("page.bar.text")
        if w.hittable(bar, "page.bar.text") { bar.press(forDuration: 1.6) }
        _ = w.ready("say.stop", timeout: 2)
        w.snap("page-countdown")
        if let stop = w.ready("page.stop") {
            w.snap("page-follow-up")
            if !stop.waitForNonExistence(timeout: 15) { XCTFail("Still working after the last step") }
        }
        _ = w.ready("page.made.0")
        w.settle()
        w.snap("page-finished")
    }

    @MainActor private func page(_ variant: String) {
        let w = launch(variant)
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.title")
        _ = w.ready("page.made.0")
        w.snap("page")
        w.tap("page.title")
        w.snap("page-title")
        _ = w.ready("page.details.open")
        w.at(0.05, 0.5).tap()
        w.settle()
        _ = w.ready("page.made.0")
        w.snap("page-card")
        w.tap("page.made.0")
        if !w.element("page.bar").waitForNonExistence(timeout: 4) { XCTFail("File did not open") }
        Thread.sleep(forTimeInterval: 1)
        w.snap("page-file")
    }

    @MainActor func testAllSearch() {
        for query in ["C", "Customer list · Remove duplicates and group by city"] {
            let w = launch("en", voice: query, unhurried: true)
            w.tap("home.all")
            w.tap("home.bar.text")
            w.type(query, in: w.element("home.field"))
            guard let typed = w.ready("home.found.0") else { return }
            if query.count > 1 { XCTAssertTrue(typed.label.contains("Customer list")) }
            XCTAssertFalse(w.element("home.send").exists)

            w.tap("home.all")
            w.tap("home.all")
            XCTAssertFalse(w.element("home.found.0").exists)
            guard let bar = w.ready("home.bar.text") else { return }
            bar.press(forDuration: 1.2 + 0.07 * Double(query.count))
            guard let spoken = w.ready("home.found.0") else { return }
            XCTAssertTrue(bar.label.contains(query))
            if query.count > 1 { XCTAssertTrue(spoken.label.contains("Customer list")) }
            XCTAssertFalse(w.element("say.stop").exists)
            XCTAssertFalse(w.element("home.send").exists)
        }
    }

    @MainActor func testHomeSearchCutoff() {
        let w = launch("en", unhurried: true)
        w.tap("home.bar.text")
        let field = w.element("home.field")
        w.type("C", in: field)
        XCTAssertFalse(w.element("home.found.0").exists)
        field.typeText("ustomer list Remov")
        guard let hit = w.ready("home.found.0") else { return }
        XCTAssertTrue(hit.label.contains("Customer list"))
        field.typeText("e") // "Customer list Remove" is exactly 20 characters.
        XCTAssertTrue(hit.waitForNonExistence(timeout: 2))
        XCTAssertTrue(w.element("home.send").exists)
    }

    @MainActor func testAll() {
        let w = launch()
        w.putAway(shots: false)
        _ = w.ready("home.all", timeout: 6)
        w.tap("home.all")
        _ = w.ready("home.all.page")
        w.tap("all.sort.state")
        w.snap("all-state")
        w.tap("all.sort.who")
        w.snap("all-who")
        w.tap("all.sort.project")
        w.snap("all-project")
        w.tap("all.computer")
        w.snap("all-menu")
        w.tapLabel("收起来的")
        _ = w.wait(w.app.buttons["放回来"].firstMatch, "Put Back")
        w.snap("all-away")

        let programs = launch()
        programs.tap("home.all")
        programs.tap("all.computer")
        programs.tapLabel("自动任务")
        Thread.sleep(forTimeInterval: 1.3)
        programs.snap("all-programs")
    }

    @MainActor func testHomeDark() { launch("dark").snap("home") }
    @MainActor func testHomeEnglish() { launch("en").snap("home") }
    @MainActor func testHomeLargestText() { launch("large").snap("home") }
    @MainActor func testPageDark() { page("dark") }
    @MainActor func testPageEnglish() { page("en") }

    @MainActor func testHomeLandscape() {
        let w = launch("landscape")
        let old = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = old }
        XCUIDevice.shared.orientation = .landscapeLeft
        w.settle()
        w.snap("home")
    }

    // MARK: Individual iPhone checks for the local DemoDesk (ci-desk.py)

    @MainActor func testSampleHome() {
        let w = launch(unhurried: true, failFast: true)
        _ = w.hittable(w.element("home.thing.obj:paper"), "thesis")
        _ = w.hittable(w.element("home.answer.1200"), "gift decision")
        _ = w.hittable(w.capsule("客户表"), "customer list")
        w.snap("sample-home")
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.made.0", timeout: 10)
        _ = w.wait(w.words("47 条都改好了"), "thesis answer")
        w.snap("sample-chat")
    }

    @MainActor func testStopRunningTurn() {
        // The two capsules change positions. Follow the job by name, then the stopped row by chat key.
        let w = launch(unhurried: true, failFast: true)
        w.tapElement(w.capsule("客户表"), "customer list")
        _ = w.ready("page.stop")
        w.tap("page.steps")
        // PageSteps combines the text and its status into a single accessibility element.
        let step = w.app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label ENDSWITH %@", "看一遍有哪些列", "做完了")).firstMatch
        _ = w.wait(step, "completed first step of customer list")
        w.snap("stop-before")
        w.tap("page.stop")
        XCTAssertTrue(w.element("page.stop").waitForNonExistence(timeout: 8))
        XCTAssertTrue(step.waitForNonExistence(timeout: 5))
        let idle = w.app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                     "page.bar.text", "按住，接着说")).firstMatch
        _ = w.wait(idle, "idle input after stop", timeout: 8)
        w.backToHome()
        let row = w.homeRow("codex:cust")
        XCTAssertTrue(row.label.contains("停下了"), "Expected a stopped turn, got \(row.label)")
        XCTAssertFalse(w.capsule("客户表").exists)
        // On a slow runner the presentation can finish normally after 48 s.
        if !w.capsule("季度汇报").exists {
            let slides = w.homeRow("antigravity:ppt")
            XCTAssertTrue(slides.label.contains("第 5 页换成柱子了"), "Unexpected presentation outcome: \(slides.label)")
        }
        w.snap("stop-after")
    }

    @MainActor func testDenyDiskApproval() {
        // The initial questions are choices, not approvals. Only a follow-up to codex:disk asks for permission.
        let w = launch(voice: "请先确认旧游戏文件夹", unhurried: true, failFast: true)
        w.tapElement(w.homeRow("codex:disk"), "C drive")
        guard let bar = w.ready("page.bar.text"), w.hittable(bar, "C drive input") else { return }
        bar.press(forDuration: 1.6)
        // The local voice countdown takes 12 s, then the first step takes 3 s. Wait for the actual decision.
        let deny = w.app.buttons["不允许"].firstMatch
        let question = w.words("允许删除这两个旧游戏文件夹吗？")
        let once = w.app.buttons["允许一次"].firstMatch
        let always = w.app.buttons["以后都允许"].firstMatch
        let receipt = "两个文件夹都没删。"
        _ = w.wait(deny, "disk approval", timeout: 30)
        _ = w.wait(question, "disk question")
        _ = w.wait(once, "one-time option")
        _ = w.wait(always, "permanent option")
        _ = w.ready("page.stop")
        XCTAssertFalse(w.words(receipt).exists)
        w.snap("deny-before")
        w.tapElement(deny, "deny")
        XCTAssertTrue(deny.waitForNonExistence(timeout: 5))
        XCTAssertTrue(w.element("page.stop").waitForNonExistence(timeout: 8))
        XCTAssertFalse(question.exists || once.exists || always.exists, "Approval still on screen")
        // The initial reply already says nothing was deleted. Require the new exchange, not that earlier text.
        _ = w.wait(w.words(receipt), "denial acknowledged", timeout: 12)
        _ = w.wait(w.words("不允许"), "recorded denial")
        XCTAssertFalse(w.words("腾出 41 GB").exists, "The approved action ran after denial")
        w.snap("deny-receipt")
        w.backToHome()
        let row = w.homeRow("codex:disk")
        XCTAssertTrue(row.label.contains(receipt), "Unexpected disk outcome: \(row.label)")
        // An allowed cleanup would run for three more seconds. Observe that window even on a fast phone.
        XCTAssertFalse(w.capsule("C 盘").waitForExistence(timeout: 4), "Disk cleanup resumed after denial")
        XCTAssertTrue(row.label.contains(receipt), "Disk outcome changed after denial: \(row.label)")
        w.snap("deny-after")
        w.tapElement(row, "reopen C drive")
        _ = w.ready("page.bar.text")
        _ = w.wait(w.words(receipt), "denial in reloaded history")
        XCTAssertFalse(deny.exists || question.exists || w.element("page.stop").exists)
        XCTAssertFalse(w.words("腾出 41 GB").exists, "History shows files moved to the Recycle Bin")
    }

    /// Requires the separate paper button in ThingRow. A first tap goes straight to the named document.
    @MainActor func testOpenUnreadPaper() {
        let w = launch(unhurried: true, failFast: true)
        let name = "第三章 参考文献.docx"
        guard let paper = w.ready("home.paper.obj:paper") else { return }
        XCTAssertEqual(paper.label, name)
        w.tapElement(paper, name)
        _ = w.wait(w.app.navigationBars[name].firstMatch, name, timeout: 12)
        w.snap("paper-document")
        w.tapLabel("文件菜单")
        _ = w.hittable(w.app.buttons["用快速查看打开"].firstMatch, "Quick Look for DOCX")
        w.snap("paper-actions")
    }

    /// Requires NewPlanSheet and the home bar's fresh target. Both entrances must share the same draft.
    @MainActor func testPlanFromHome() {
        let w = launch(unhurried: true, failFast: true)
        let goal = "整理发布会预算", extra = "复核场地费用"
        w.tap("home.bar.text")
        w.type(goal, in: w.element("home.field"))
        w.tap("home.plan")
        _ = w.wait(w.words(goal), "original goal", timeout: 10)
        guard let third = w.ready("plan.step.3") else { return }
        let thirdLabel = third.label
        XCTAssertFalse(w.element("plan.step.4").exists)
        w.tap("plan.add")
        // Wait for the editor to arrive, then inspect the button itself, never an "Other" wrapper.
        let title = w.element("plan.title")
        let save = w.app.buttons["plan.save"].firstMatch
        guard w.hittable(title, "plan.title"), w.wait(save, "plan.save button") else { return }
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 3), "An empty step can be saved")
        w.type(" ", in: title)
        XCTAssertFalse(save.isEnabled, "A whitespace-only step can be saved")
        title.typeText(extra)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5), "A valid step cannot be saved")
        XCTAssertTrue((title.value as? String)?.contains(extra) == true, "Step title did not receive the input")
        w.tapElement(save, "plan.save")
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        guard let fourth = w.ready("plan.step.4") else { return }
        XCTAssertEqual(third.label, thirdLabel)
        XCTAssertTrue(fourth.label.contains(extra))
        w.snap("plan-added")
        w.tap("plan.back")
        XCTAssertTrue(w.element("plan.confirm").waitForNonExistence(timeout: 5))
        w.tap("new.plan")
        _ = w.wait(w.words(goal), "goal after editing")
        _ = w.wait(fourth, "saved fourth step")
        XCTAssertEqual(third.label, thirdLabel)
        XCTAssertTrue(fourth.label.contains(extra))
        w.tap("plan.confirm")
        XCTAssertTrue(w.element("plan.confirm").waitForNonExistence(timeout: 8))
        _ = w.ready("page.bar", timeout: 15)
        _ = w.wait(w.words("分工建议（主助手 Codex"), "planned message for the selected lead")
        _ = w.wait(w.words("[Codex] \(extra)"), "saved step sent to the lead")
        let answer = w.words("好了，先做了一版。")
        guard w.wait(answer, "DemoDesk completed the plan", timeout: 20) else { return }
        XCTAssertTrue(w.app.frame.intersects(answer.frame), "The reply must be visible on the open page")
        XCTAssertTrue(w.element("page.stop").waitForNonExistence(timeout: 5))
        w.snap("plan-sent")
    }

    // MARK: One finger does one thing (design §2.7)

    /// The bar is pulled, wherever on it the finger starts: the button under it hears nothing of that.
    @MainActor func testFingerBar() {
        let w = launch()
        let answer = w.element("home.answer.1200")
        if w.hittable(answer, "home.answer.1200") {
            w.pull(answer, dy: -52)
            if !w.element("home.all.page").waitForExistence(timeout: 3) { XCTFail("Pulled up by an answer, the bar did not open All") }
            w.snap("finger-bar-up")
            if w.element("home.all.page").exists { w.tap("home.all") }
            if !w.element("home.answer.1200").waitForExistence(timeout: 3) { XCTFail("Pulling the bar up also gave the answer") }
        }
        // Too short to be a pull: nothing at all, and certainly no answer.
        for far in [-34, -20, 20] as [CGFloat] {
            guard w.element("home.answer.1200").exists else { break }
            w.pull(w.element("home.answer.1200"), dy: far)
            if !w.element("home.answer.1200").exists { XCTFail("Pulled by \(far), the answer was given") }
            w.stillHome("Pulling an answer by \(far)")
        }
        let text = w.element("home.bar.text")
        if w.hittable(text, "home.bar.text") {
            w.pull(text, dy: -52)
            if !w.element("home.all.page").waitForExistence(timeout: 3) { XCTFail("Pulled up by its words, the bar did not open All") }
            w.noKeyboard("Pulling the bar up")
            w.pull(w.element("home.bar.text"), dy: 52)
            if !w.element("home.question").waitForExistence(timeout: 3) { XCTFail("Pulled down, All did not go back") }
            w.noKeyboard("Pulling All down")
        }
        // The question's own words, which open its conversation when they are tapped.
        if let question = w.ready("home.question") {
            let words = question.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
            words.press(forDuration: 0.05, thenDragTo: words.withOffset(CGVector(dx: 0, dy: 52)))
            w.settle()
            if !question.waitForNonExistence(timeout: 2) { XCTFail("Pulled down, the question did not fold") }
            w.stillHome("Pulling the question down")
            w.snap("finger-bar-down")
        }
    }

    @MainActor func testFingerRows() {
        let w = launch(voice: "押金那条再问细一点", unhurried: true)
        let row = w.element("home.thing.deepseek:rent"), away = w.element("home.away.one:deepseek:rent")
        guard w.hittable(row, "lease") else { return }
        w.pull(row, dx: 150)
        w.stillHome("A swipe to the right")
        w.pull(row, dx: -110)
        if w.wait(away, "Put Away", timeout: 2) {
            w.snap("finger-row-open")
            w.pull(row, dx: 110)
            if away.exists && away.isHittable { XCTFail("A pulled row does not go back the way it came") }
        }
        w.stillHome("Pulling a row back")
        // The same with the finger on the button that has come out.
        w.pull(row, dx: -110)
        if w.wait(away, "Put Away", timeout: 2) {
            // From the centre only 49 pt remain to the screen edge, including pan recognition.
            // Travel across the exposed button without asking XCTest to drag off screen.
            let from = away.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5))
            let to = away.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
            w.settle()
            if !row.exists { XCTFail("Pushed back by its button, the row was put away") }
            if away.exists && away.isHittable { XCTFail("Pushed back by its button, the row stays open") }
        }
        w.stillHome("Pushing a row back by its button")
        // Held and let go: said, and not opened as well.
        row.press(forDuration: 1.6)
        // Querying the entire page first can outlast the countdown on a busy simulator.
        if let stop = w.ready("say.stop", timeout: 2) { w.tapElement(stop, "say.stop") }
        w.stillHome("A hold on a row")
        // With the keyboard up a long press puts it away, and that is all it does.
        w.tap("home.bar.text")
        if w.wait(w.app.keyboards.firstMatch, "keyboard"), w.hittable(row, "lease") {
            row.press(forDuration: 0.9)
            w.settle()
            w.noKeyboard("A long press on a row")
            w.stillHome("A long press that puts the keyboard away")
            if w.element("say.stop").exists { XCTFail("A long press that puts the keyboard away also spoke") }
        }
        w.snap("finger-rows")
    }

    /// A finger that goes sideways does not tap what it started on.
    @MainActor func testFingerSideways() {
        let w = launch(unhurried: true)
        let capsule = w.element("home.capsule.1")
        if w.hittable(capsule, "home.capsule.1") {
            for far in [70, -70] as [CGFloat] {
                w.pull(capsule, dx: far)
                w.stillHome("A swipe of \(far) on a capsule")
            }
        }
        let answer = w.element("home.answer.1200")
        if w.hittable(answer, "home.answer.1200") {
            w.pull(answer, dx: 60)
            if !answer.exists { XCTFail("A swipe on an answer gave it") }
        }
        w.tap("home.unfold.obj:paper")
        let line = w.element("home.line.claude:paper")
        if w.hittable(line, "home.line.claude:paper") {
            for far in [90, -90] as [CGFloat] {
                w.pull(line, dx: far)
                w.stillHome("A swipe of \(far) on an unfolded conversation")
            }
        }
        w.snap("finger-sideways")
        w.trip()
        let tile = w.element("all.tile.ask|claude:trip")
        guard w.hittable(tile, "all.tile.ask|claude:trip") else { return }
        w.pull(tile, dx: -40)
        if w.element("page.title").exists { XCTFail("A swipe to the left on a picture also opened it"); return }
        w.pull(tile, dx: 120)
        if w.element("page.title").exists { XCTFail("A swipe to the right on a picture also opened it"); return }
        if !w.element("home.question").waitForExistence(timeout: 3) { XCTFail("A swipe to the right does not go back from All") }
        w.snap("finger-sideways-after")
    }

    /// The menu of folders takes the keyboard's place for a moment; that is not leaving the text box.
    @MainActor func testFingerFolder() {
        let w = launch()
        w.tap("home.bar.text")
        guard w.wait(w.app.keyboards.firstMatch, "keyboard") else { return }
        w.tap("home.folder")
        Thread.sleep(forTimeInterval: 1)
        w.snap("finger-folder-menu")
        let other = w.app.buttons["无项目"].firstMatch
        if other.exists { other.tap() } else { XCTFail("The menu of folders closed by itself") }
        Thread.sleep(forTimeInterval: 0.8)
        if !w.element("home.field").exists { XCTFail("Choosing a folder closed the text box") }
        w.snap("finger-folder-after")
    }

    /// The rows go exactly as far as the finger, also while the question folds away under them; back at the lower end it opens again.
    @MainActor func testFingerQuestion() {
        // Keep the two demo jobs running during measurement. A completion at the bottom
        // adds a result row between the frame query and the drag. testFingerStay covers arrivals.
        let w = launch(unhurried: true)
        guard w.ready("home.question") != nil else { return }
        let row = w.element("home.thing.obj:paper")
        guard w.hittable(row, "home.thing.obj:paper") else { return }
        var from = row.frame.minY
        for far in [60, 120, 160] as [CGFloat] {
            w.drag(from: w.at(0.5, 0.3), dy: far)
            let to = row.frame.minY
            let moved = to - from
            // A list begins to follow after about ten points.
            if moved < far - 20 || moved > far + 6 { XCTFail("The finger went \(far) down, the rows \(moved)") }
            from = to
            w.snap("finger-question-\(Int(far))")
        }
        if w.element("home.question").exists { XCTFail("Scrolled up, the question did not fold") }
        for _ in 0..<6 where !w.element("home.question").exists { w.drag(from: w.at(0.5, 0.65), dy: -220) }
        if !w.element("home.question").waitForExistence(timeout: 2) { XCTFail("Back at the lower end, the question stayed folded") }
        if !row.isHittable { XCTFail("Back at the lower end, the last row is hidden") }
        w.snap("finger-question-after")
    }

    @MainActor func testFingerPage() {
        let w = launch(voice: "缺页码的那 3 条，再帮我查一遍", unhurried: true)
        w.tap("home.thing.obj:paper")
        let card = w.element("page.made.0")
        if w.hittable(card, "page.made.0") { card.press(forDuration: 1.6) }
        _ = w.ready("say.stop", timeout: 2)
        if !w.element("page.bar").exists { XCTFail("A hold on a file also opened it") }
        w.tap("say.stop")
        // Far to the right while it is held, as to another assistant: the page must not go back with the finger.
        let words = w.app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "47 条都改好了")).firstMatch
        if w.hittable(words, "the answer") {
            let from = words.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            w.duringHold("finger-page-slide", duration: 2.4, delay: 1.7)
            from.press(forDuration: 0.8, thenDragTo: from.withOffset(CGVector(dx: 210, dy: 0)), withVelocity: .default, thenHoldForDuration: 1)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            _ = w.ready("say.stop", timeout: 2)
            if !w.element("page.title").exists { XCTFail("Sliding to an assistant also went back") }
            w.tap("say.stop")
        }
        // The system's own way back is still there.
        let edge = w.app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: w.app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        if !w.element("home.bar").waitForExistence(timeout: 3) { XCTFail("The swipe back is gone") }
        w.stillHome("The swipe back")
    }

    /// The work under a held passage comes to its end: nothing moves, and nothing stays dark.
    @MainActor func testFingerWork() {
        let w = launch(voice: "缺页码的那 3 条，再帮我查一遍", unhurried: true)
        w.tap("home.thing.obj:paper")
        let bar = w.element("page.bar.text")
        if w.hittable(bar, "page.bar.text") { bar.press(forDuration: 1.6) }
        // It works for nine seconds from the moment the words are on their way.
        guard w.ready("page.stop", timeout: 20) != nil else { return }
        let words = w.app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "47 条都改好了")).firstMatch
        if w.hittable(words, "the answer") {
            w.duringHold("finger-work-early", duration: 13, delay: 1.5)
            w.duringHold("finger-work-late", duration: 13, delay: 12)
            words.press(forDuration: 13)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        _ = w.ready("say.stop", timeout: 3)
        w.tap("say.stop")
        w.snap("finger-work-after")
        w.tap("page.made.0")
        if !w.element("page.bar").waitForNonExistence(timeout: 4) { XCTFail("After the hold the page no longer listens") }
    }

    /// Opening a menu of the input card is not leaving the card; leaving it empty brings the bar back.
    @MainActor func testFingerCard() {
        let w = launch()
        w.tap("home.thing.obj:paper")
        w.tap("page.bar.text")
        guard w.wait(w.app.keyboards.firstMatch, "keyboard") else { return }
        let menu = w.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型")).firstMatch
        if w.hittable(menu, "model") {
            menu.tap()
            Thread.sleep(forTimeInterval: 1.2)
            w.snap("finger-card-menu")
            let other = w.app.buttons["Opus"].firstMatch
            if other.exists { other.tap() } else { XCTFail("The menu closed by itself") }
            Thread.sleep(forTimeInterval: 0.8)
            if !menu.exists { XCTFail("Choosing in a menu closed the card") }
        }
        // Down over the messages and on over the keyboard, which goes with the finger.
        w.drag(from: w.at(0.5, 0.25), dy: w.app.frame.height * 0.7)
        if !w.element("page.bar.text").waitForExistence(timeout: 3) { XCTFail("Left empty, the card stayed") }
        w.noKeyboard("Leaving the card")
        w.snap("finger-card-after")
    }

    /// The list as it was before (开发者选项, 用旧界面): the finger that puts a row back must not pull the sidebar out with it.
    @MainActor func testFingerOld() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-TeleplyDemo", "-TeleplyOldLook", "-TeleplyAppearance", "light", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let w = Walk(self, app, "old")
        w.tapLabel("进入示例")
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试电脑 A")).firstMatch
        if w.wait(computer, "computer", timeout: 10) { computer.tap() }
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "只读问题记录")).firstMatch
        guard w.wait(row, "row", timeout: 10) else { return }
        // Well above the lower edge: a drag that begins down there is the system's.
        for _ in 0..<4 where !row.isHittable || row.frame.midY > app.frame.height * 0.75 { w.drag(from: w.at(0.5, 0.7), dy: -220) }
        w.snap("finger-old")
        w.drag(from: row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)), dx: -120)
        w.snap("finger-old-open")
        let archive = app.buttons["归档"].firstMatch
        guard w.wait(archive, "Archive", timeout: 3) else { return }
        w.pull(row, dx: 160)
        if app.staticTexts["电脑遥控"].waitForExistence(timeout: 1.5) { XCTFail("Putting a row back also pulled the sidebar out") }
        if archive.exists && archive.isHittable { XCTFail("The row did not go back") }
        w.snap("finger-old-closed")
        // With every row in its place the same swipe brings the sidebar, as ever, and opens no conversation.
        guard row.isHittable else { return }
        w.pull(row, dx: 200)
        if !app.staticTexts["电脑遥控"].waitForExistence(timeout: 3) { XCTFail("A swipe to the right no longer brings the sidebar") }
        w.snap("finger-old-sidebar")
    }

    /// The second of two quick taps meets something that has only just come.
    @MainActor func testFingerTwice() {
        let w = launch()
        let all = w.element("home.all")
        if w.hittable(all, "home.all") {
            all.doubleTap()
            w.settle()
            if !w.element("home.all.page").exists { XCTFail("Two quick taps went to All and back") }
            w.tap("home.all")
        }
        let unfold = w.element("home.unfold.obj:paper")
        if w.hittable(unfold, "home.unfold.obj:paper") {
            unfold.doubleTap()
            w.settle()
            if !w.element("home.line.claude:extension").exists { XCTFail("Two quick taps unfolded the row and folded it again") }
            w.stillHome("Two quick taps on the number")
        }
        w.snap("finger-twice")
    }

    /// A thing with more conversations than fit: when it unfolds, its own name is still on the screen.
    @MainActor func testFingerUnfold() {
        let w = launch()
        guard let list = w.ready("home") else { return }
        let name = w.element("home.thing.obj:move"), count = w.element("home.unfold.obj:move")
        for _ in 0..<6 where !count.isHittable { list.swipeDown(velocity: .slow) }
        guard w.hittable(count, "home.unfold.obj:move") else { return }
        w.snap("finger-unfold-before")
        count.tap()
        // The computer sends the rest of them a moment later, and the row grows once more.
        Thread.sleep(forTimeInterval: 2.5)
        w.snap("finger-unfold")
        if !name.isHittable { XCTFail("Unfolding pushed its own name off the screen") }
        w.stillHome("Unfolding")
    }

    /// While the list is scrolled up its rows stay where they are, whatever comes to its end; back at the lower end it is all there.
    @MainActor func testFingerStay() {
        let w = launch()
        guard let list = w.ready("home") else { return }
        let row = w.element("home.thing.obj:move")
        for _ in 0..<6 where !row.isHittable { list.swipeDown(velocity: .slow) }
        guard w.hittable(row, "home.thing.obj:move") else { return }
        Thread.sleep(forTimeInterval: 1)
        let before = row.frame.minY
        // The slide is done after 12 seconds, the customer list after 27: both capsules go, and both come to the lower end.
        Thread.sleep(forTimeInterval: 30)
        w.snap("finger-stay")
        if abs(row.frame.minY - before) > 1 { XCTFail("Something came to its end and moved the list under the eyes by \(row.frame.minY - before)") }
        for _ in 0..<6 where !w.element("home.question").exists { list.swipeUp(velocity: .slow) }
        for id in ["home.thing.antigravity:ppt", "home.thing.codex:cust"] where !w.element(id).waitForExistence(timeout: 3) {
            XCTFail("Back at the lower end, \(id) is missing")
        }
        w.snap("finger-stay-after")
    }

    /// Left while the list is scrolled up, the first page comes back at its lower end, with the question open again.
    @MainActor func testFingerBack() {
        let w = launch()
        guard let list = w.ready("home") else { return }
        list.swipeDown(velocity: .slow)
        list.swipeDown(velocity: .slow)
        if !w.element("home.question").waitForNonExistence(timeout: 2) { XCTFail("Scrolled up, the question did not fold") }
        w.tap("home.all")
        _ = w.ready("home.all.page")
        w.tap("home.all")
        if !w.element("home.question").waitForExistence(timeout: 3) { XCTFail("Back from All, the question stayed folded") }
        if !w.element("home.thing.obj:paper").isHittable { XCTFail("Back from All, the list is not at its lower end") }
        w.snap("finger-back")
    }

    /// The finger that stops a gliding list is no hold. The machine may let the list come to rest first, so this is only looked at.
    @MainActor func testFingerGlide() {
        let w = launch(voice: "这句不该出现")
        guard let list = w.ready("home") else { return }
        list.swipeDown(velocity: .fast)
        list.press(forDuration: 0.9)
        w.snap("finger-glide")
    }

    /// Every movement of the new look, one after the other, for a film of them (.github/motion.sh). Nothing is checked here.
    @MainActor func testMotion() {
        let w = launch()
        w.tap("home.all")
        w.tap("all.sort.who")
        w.tap("all.sort.state")
        w.tap("home.all")
        w.tap("home.unfold.obj:paper")
        w.tap("home.unfold.obj:paper")
        w.tap("home.bar.text")
        w.type("论文", in: w.element("home.field"))
        if let list = w.ready("home") { list.swipeDown() }
        w.settle()
        if let list = w.ready("home") { list.swipeUp() }
        w.tap("home.answer.1200")
        w.putAway(shots: false)
        w.tap("home.capsule.0")
        _ = w.ready("page.bar")
        // Black while it works, white when it is through.
        Thread.sleep(forTimeInterval: 16)
        w.tap("page.bar.text")
        if let bar = w.app.navigationBars.buttons.allElementsBoundByIndex.first { bar.tap() }
        w.settle()
    }

    @MainActor func testPad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires a two-column iPad")
        let w = launch("pad", voice: "第四天早上改成十点再出门")
        w.snap("pad-columns")
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.title")
        w.snap("pad-reading")
        w.pressAndSnap("home.thing.deepseek:rent", "pad-hold")
        _ = w.ready("say.stop", timeout: 2)
        w.snap("pad-speaking")
    }
}

@MainActor private final class Walk {
    let tour: DeskTour
    let app: XCUIApplication
    let variant: String

    init(_ tour: DeskTour, _ app: XCUIApplication, _ variant: String) {
        self.tour = tour
        self.app = app
        self.variant = variant
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func words(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func capsule(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "home.capsule.", name)).firstMatch
    }

    func backToHome() {
        tap("page.directory")
        tap("directory.recent")
        _ = ready("home.bar", timeout: 8)
        XCTAssertTrue(element("page.title").waitForNonExistence(timeout: 5))
        settle()
    }

    func homeRow(_ key: String) -> XCUIElement {
        let row = element("home.thing." + key)
        if let list = ready("home") {
            for _ in 0..<5 {
                if row.exists && row.isHittable { break }
                list.swipeDown(velocity: .slow)
                settle()
            }
        }
        _ = hittable(row, key)
        return row
    }

    func settle() { Thread.sleep(forTimeInterval: 0.45) }

    func wait(_ target: XCUIElement, _ name: String, timeout: TimeInterval = 5) -> Bool {
        // Looked at first: waiting takes a second even for what is there already.
        guard target.exists || target.waitForExistence(timeout: timeout) else {
            XCTFail("Missing \(name)")
            return false
        }
        return true
    }

    func ready(_ id: String, timeout: TimeInterval = 5) -> XCUIElement? {
        let target = element(id)
        return wait(target, id, timeout: timeout) ? target : nil
    }

    func hittable(_ target: XCUIElement, _ name: String) -> Bool {
        guard wait(target, name) else { return false }
        guard target.isHittable || target.wait(for: \.isHittable, toEqual: true, timeout: 3) else {
            XCTFail("Cannot tap \(name)")
            return false
        }
        return true
    }

    func tapElement(_ target: XCUIElement, _ name: String) {
        guard hittable(target, name) else { return }
        target.tap()
        settle()
    }

    func tap(_ id: String) { tapElement(element(id), id) }
    func tapLabel(_ label: String) { tapElement(app.buttons[label].firstMatch, label) }

    func type(_ text: String, in box: XCUIElement) {
        guard hittable(box, "text field") else { return }
        box.tap()
        let tip = app.buttons["Continue"].firstMatch
        if tip.exists && tip.isHittable { tip.tap() }
        box.typeText(text)
        settle()
    }

    /// Slowly over the glass and still at the end, so that nothing glides on.
    func drag(from start: XCUICoordinate, dx: CGFloat = 0, dy: CGFloat = 0) {
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.4)
        settle()
    }

    /// A place in the window, both from 0 to 1.
    func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// A quick pull that begins in the middle of [target].
    func pull(_ target: XCUIElement, dx: CGFloat = 0, dy: CGFloat = 0) {
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
        settle()
    }

    /// [what] was not meant to open anything. What it opened is left again, so that the rest can still be looked at.
    func stillHome(_ what: String) {
        if element("page.title").exists {
            XCTFail("\(what) also opened a conversation")
            app.navigationBars.buttons.firstMatch.tap()
            settle()
        }
        if element("home.all.page").exists {
            XCTFail("\(what) also opened All")
            element("home.all").tap()
            settle()
        }
        if app.sheets.firstMatch.exists || app.alerts.firstMatch.exists { XCTFail("\(what) also opened a panel") }
    }

    func noKeyboard(_ what: String) {
        if app.keyboards.firstMatch.exists { XCTFail("\(what) left the keyboard on the screen") }
    }

    /// [takeBack]: 撤回 at once, for it stands there for four seconds only and a picture takes one of them.
    func putAway(_ id: String = "home.thing.deepseek:rent", shots: Bool = true, takeBack: Bool = false) {
        let row = element(id)
        guard hittable(row, id) else { return }
        let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let to = row.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.25)
        settle()
        if shots { snap("home-swipe") }
        tapLabel("收起来")
        let back = app.buttons["撤回"].firstMatch
        guard wait(back, "Take Back", timeout: 2) else { return }
        if takeBack { back.tap() }
        settle()
        if shots { snap("home-away") }
    }

    func trip() {
        // Both questions are tiles even when a different question has waited longer in the bar.
        tap("home.all")
        tap("all.sort.state")
        _ = ready("all.tile.ask|claude:trip")
    }

    func pressAndSnap(_ id: String, _ page: String) {
        let target = element(id)
        guard hittable(target, id) else { return }
        duringHold(page, duration: 2.5, delay: 1.2)
        target.press(forDuration: 2.5)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func duringHold(_ page: String, duration: TimeInterval, delay: TimeInterval) {
        let start = Date()
        // The timer must run during the synchronous gesture. Only the screen and attachment belong to the main actor.
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            DispatchQueue.main.async { [self] in
                let shot = XCUIScreen.main.screenshot()
                if Date().timeIntervalSince(start) >= duration { XCTFail("Late hold screenshot: \(page)") }
                save(shot, page)
            }
        }
    }

    func dragToAssistant() {
        let target = element("all.tile.ask|claude:trip")
        guard hittable(target, "Japan trip") else { return }
        let tile = target.frame
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // A drag needs its destination before the hold creates hold.app.<app>. Aim at the third assistant,
        // one slot right of center. The original assistant is Claude.
        let y: CGFloat = tile.minY > 232 ? tile.minY - 44 : tile.maxY + 44
        let size = app.frame.size
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + 27 / size.width, dy: y / size.height))
        duringHold("hold-handoff", duration: 3.2, delay: 2.2)
        start.press(forDuration: 1.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 2)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func snap(_ page: String) { save(XCUIScreen.main.screenshot(), page) }

    private func save(_ shot: XCUIScreenshot, _ page: String) {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let name = "desk-\(page)-\(variant)-iOS\(system.majorVersion).\(system.minorVersion)"
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        tour.add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            do { try shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
            catch { XCTFail("Could not save \(name): \(error)") }
        }
    }
}
