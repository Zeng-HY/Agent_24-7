import UIKit
import XCTest

/// Walks through an open conversation and what comes back from it: stopping, answering, files, drafts and what one finger may do there.
/// The main page, the panel of a new conversation and the list have their own (GoldTour).
final class DeskTour: WalkCase {
    @MainActor private func open(_ suggestion: Int, _ name: String, in w: Walk) {
        w.tap("main.suggestion.\(suggestion)")
        guard let title = w.ready("page.title", timeout: 15) else { return }
        XCTAssertTrue(title.label.contains(name), title.label)
    }

    /// The thesis is not among the three rows of the main page: it is opened from the list.
    @MainActor private func thesis(in w: Walk) {
        w.tapElement(w.row("claude:paper"), "thesis")
        _ = w.ready("page.title", timeout: 15)
        _ = w.ready("page.made.0", timeout: 15)
    }

    /// An experiment: conversations opened from the list and from the main page, as it is and with the echo.
    @MainActor func testOpenings() {
        continueAfterFailure = true
        for round in 0..<16 {
            let app = XCUIApplication(), echo = round % 4 >= 2, list = round % 2 == 0
            app.launchArguments = ["-TeleplyDemo", "-TeleplyStillDust", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                                   "-TeleplyEcho", echo ? "YES" : "NO"]
            app.launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
            app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
            if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
                app.launchArguments += ["-TeleplyStalls", folder + "/stalls.txt"]
            }
            app.launch()
            print("ROUND \(round) \(list ? "list" : "main") echo \(echo) at \(Date().timeIntervalSince1970)")
            let enter = app.buttons["进入示例"].firstMatch
            guard enter.waitForExistence(timeout: 40) else { XCTFail("No start in round \(round)"); continue }
            enter.tap()
            let all = app.descendants(matching: .any)
            let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "家里的电脑")).firstMatch
            if !all["home"].firstMatch.exists, computer.waitForExistence(timeout: 20) { computer.tap() }
            guard all["main.suggestion.2"].firstMatch.waitForExistence(timeout: 60) else { XCTFail("No main page in round \(round)"); continue }
            Thread.sleep(forTimeInterval: 1)
            if list {
                all["home.directory"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 0.6)
                let row = all["directory.recent.claude:paper"].firstMatch
                guard row.waitForExistence(timeout: 30) else { XCTFail("No row in round \(round)"); continue }
                row.tap()
            } else {
                all["main.suggestion.2"].firstMatch.tap()
            }
            XCTAssertTrue(all["page.title"].firstMatch.waitForExistence(timeout: 60), "No conversation in round \(round)")
            Thread.sleep(forTimeInterval: 4)
        }
    }

    // MARK: Files

    @MainActor func testInboxRequiresADestination() {
        let w = launch("inbox", unhurried: true, failFast: true)
        guard let files = w.ready("incoming.files")?.frame else { return }
        XCTAssertFalse(w.element("incoming.attach").exists)
        w.snap("inbox-main")
        XCTAssertGreaterThanOrEqual(files.minY, w.element("home.directory").frame.maxY - 1, "The files lie over the way to the list")
        w.tap("main.box")
        _ = w.ready("incoming.attach", timeout: 15)
        w.snap("inbox-panel")
        w.closePanel()
        w.tap("main.suggestion.2")
        guard let there = w.ready("incoming.attach", timeout: 15)?.frame else { return }
        XCTAssertGreaterThanOrEqual(there.minY, w.element("page.directory").frame.maxY - 1, "The files lie over the conversation's head")
        w.snap("inbox")
        w.tap("incoming.attach")
        XCTAssertTrue(w.element("incoming.files").waitForNonExistence(timeout: 15))
        XCTAssertTrue(w.labelled("输入消息").waitForExistence(timeout: 20), "The box stays closed over the files it has just taken")
        XCTAssertTrue(w.words("会议录音").waitForExistence(timeout: 10), "The files are not in the box")
        w.settle()
        w.snap("inbox-attached")
    }

    /// Files that waited go into a new conversation. Under them and many lines every row of the panel is still in sight.
    @MainActor func testInboxIntoThePanel() {
        let w = launch("inbox", unhurried: true)
        _ = w.ready("incoming.files")
        w.tap("main.box")
        w.onTheKeyboard("from the box")
        // The files belong to the assistant they were given to.
        w.tap("new.source.antigravity")
        w.settle()
        w.tap("incoming.attach")
        XCTAssertTrue(w.element("incoming.files").waitForNonExistence(timeout: 15), "The files still wait")
        XCTAssertTrue(w.words("会议录音").waitForExistence(timeout: 10), "The files are not in the panel")
        let field = w.labelled("首条消息")
        w.type("Draft-61", in: field)
        w.onTheKeyboard("with files")
        w.inSight("one line and files")
        for line in 2...6 {
            field.typeText("\nDraft-6\(line)")
            w.settle()
            w.onTheKeyboard("\(line) lines and files")
            w.inSight("\(line) lines and files")
            if line != 5 { w.snap("panel-files-\(line)") }
        }
        w.closePanel()
    }

    /// What somebody who only looks round is told stands under the head, not over it.
    @MainActor func testExampleNote() {
        let w = launch("example", unhurried: true)
        guard let note = w.ready("home.example")?.frame else { return }
        w.snap("example")
        XCTAssertGreaterThanOrEqual(note.minY, w.element("home.directory").frame.maxY - 1, "The note lies over the way to the list")
    }

    @MainActor func testResultPDFWithoutAListing() {
        let w = launch("pdf", unhurried: true, failFast: true)
        w.tapElement(w.row("claude:paper"), "thesis")
        guard let card = w.ready("page.made.0", timeout: 15) else { return }
        XCTAssertTrue(card.label.contains("参考文献.pdf"), card.label)
        XCTAssertLessThan(card.frame.height, 76)
        w.snap("pdf-result")
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
        XCTAssertTrue(w.app.buttons["文件菜单"].firstMatch.waitForExistence(timeout: 18))
        w.settle()
        w.snap("pdf-preview")
    }

    @MainActor private func page(_ variant: String) {
        let w = launch(variant)
        w.tapElement(w.row("claude:paper"), "thesis")
        _ = w.ready("page.title", timeout: 15)
        _ = w.ready("page.made.0", timeout: 15)
        w.snap("page")
        w.tap("page.title")
        _ = w.ready("page.details.open")
        w.snap("page-title")
        w.at(0.05, 0.5).tap()
        w.settle()
        _ = w.ready("page.made.0")
        w.tap("page.made.0")
        // The viewer's own button: the conversation's bar may stay in the tree below it for a while.
        XCTAssertTrue(w.app.buttons["文件菜单"].firstMatch.waitForExistence(timeout: 20), "File did not open")
        // The ring and its words are one element, and that is no text.
        _ = w.app.descendants(matching: .any)["正在打开…"].firstMatch.waitForNonExistence(timeout: 40)
        Thread.sleep(forTimeInterval: 1)
        w.snap("page-file")
    }

    @MainActor func testPage() { page("light") }
    @MainActor func testPageDark() { page("dark") }

    // MARK: The head of a conversation

    @MainActor func testTitleAndDrawer() {
        let w = launch(unhurried: true, failFast: true)
        thesis(in: w)
        w.tap("page.title")
        _ = w.ready("page.details.open")
        w.at(0.05, 0.5).tap()
        w.settle()
        XCTAssertTrue(w.element("page.details.open").waitForNonExistence(timeout: 15))
        guard let heading = w.ready("page.title") else { return }
        heading.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        _ = w.ready("page.details.open")
        w.drag(from: w.at(0.25, 0.75), dx: w.app.frame.width * 0.6)
        XCTAssertTrue(w.element("page.details.open").waitForNonExistence(timeout: 15))
        w.drag(from: w.at(0.18, 0.55), dx: w.app.frame.width * 0.64)
        _ = w.ready("directory.settings")
        w.snap("reading-list")
        w.at(0.96, 0.5).tap()
        w.settle()
        w.backToMain()
    }

    @MainActor func testProgressFollowsTheFold() {
        let w = launch(unhurried: true, failFast: true)
        open(2, "客户表", in: w)
        _ = w.ready("page.stop")
        let progress = w.element("page.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 15))
        w.snap("progress")
        let rows = w.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "page.process."))
        guard rows.firstMatch.waitForExistence(timeout: 15), let row = rows.allElementsBoundByIndex.last else {
            XCTFail("No activity header"); return
        }
        w.tapElement(row, "expand activity")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 15))
        XCTAssertTrue(w.element("page.stop").exists)
        w.snap("progress-open")
        w.tapElement(row, "collapse activity")
        XCTAssertTrue(progress.waitForExistence(timeout: 15))
        w.tap("page.steps")
        _ = w.ready("page.step.0")
        w.snap("progress-steps")
    }

    /// A draft belongs to its conversation: the pencil leaves it there, and the main page starts empty.
    @MainActor func testDraftStaysWithItsConversation() {
        let w = launch(unhurried: true, failFast: true)
        thesis(in: w)
        w.tap("page.bar.text")
        let draft = "Draft-271"
        w.type(draft, in: w.labelled("输入消息"))
        w.snap("draft")
        w.backToMain()
        guard let box = w.ready("main.box", timeout: 15) else { return }
        XCTAssertFalse(box.label.contains(draft), "The draft came along to the main page")
        w.tap("main.box")
        guard let source = w.ready("new.source.claude") else { return }
        XCTAssertTrue(source.isSelected, "The new conversation belongs to another assistant")
        XCTAssertFalse(w.app.textViews.matching(NSPredicate(format: "value == %@", draft)).firstMatch.exists)
        w.closePanel()
        thesis(in: w)
        let restored = w.app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@ OR label == %@", draft, draft)).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 15))
        w.snap("draft-restored")
    }

    // MARK: Work and questions

    @MainActor func testStopRunningTurn() {
        let w = launch(unhurried: true, failFast: true)
        open(2, "客户表", in: w)
        _ = w.ready("page.stop")
        w.tap("page.steps")
        // A step is one element: its words, and how far it is as its value.
        let step = w.element("page.step.0")
        guard w.wait(step, "completed first step of customer list") else { return }
        XCTAssertTrue(step.label.hasPrefix("看一遍有哪些列"), step.label)
        XCTAssertFalse((step.value as? String ?? "").isEmpty, "The step does not say how far it is")
        w.snap("stop-before")
        w.tap("page.stop")
        XCTAssertTrue(w.element("page.stop").waitForNonExistence(timeout: 15))
        XCTAssertTrue(step.waitForNonExistence(timeout: 15))
        let idle = w.app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                     "page.bar.text", "按住，接着说")).firstMatch
        _ = w.wait(idle, "idle input after stop", timeout: 15)
        w.snap("stop-after")
        w.backToMain()
        // Nothing runs there any more: its row says so and carries no ring.
        let row = w.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "main.suggestion.", "客户表")).firstMatch
        if row.exists { XCTAssertTrue(row.label.contains("停下了"), "Expected a stopped turn, got \(row.label)") }
        w.snap("stop-main")
    }

    @MainActor func testDenyDiskApproval() {
        // The initial questions are choices, not approvals. Only a follow-up to codex:disk asks for permission.
        let w = launch(voice: "请先确认旧游戏文件夹", unhurried: true, failFast: true)
        w.tapElement(w.row("codex:disk"), "C drive")
        guard let bar = w.ready("page.bar.text", timeout: 15), w.hittable(bar, "C drive input") else { return }
        bar.press(forDuration: 1.6)
        // The local voice countdown takes 12 s, then the first step takes 3 s. Wait for the actual decision.
        let deny = w.app.buttons["不允许"].firstMatch
        let question = w.words("允许删除这两个旧游戏文件夹吗？")
        let once = w.app.buttons["允许一次"].firstMatch
        let always = w.app.buttons["以后都允许"].firstMatch
        let receipt = "两个文件夹都没删。"
        _ = w.wait(deny, "disk approval", timeout: 90)
        _ = w.wait(question, "disk question")
        _ = w.wait(once, "one-time option")
        _ = w.wait(always, "permanent option")
        _ = w.ready("page.stop")
        XCTAssertFalse(w.words(receipt).exists)
        w.snap("deny-before")
        w.tapElement(deny, "deny")
        XCTAssertTrue(deny.waitForNonExistence(timeout: 15))
        XCTAssertTrue(w.element("page.stop").waitForNonExistence(timeout: 15))
        XCTAssertFalse(question.exists || once.exists || always.exists, "Approval still on screen")
        // The initial reply already says nothing was deleted. Require the new exchange, not that earlier text.
        _ = w.wait(w.words(receipt), "denial acknowledged", timeout: 15)
        _ = w.wait(w.words("不允许"), "recorded denial")
        XCTAssertFalse(w.words("腾出 41 GB").exists, "The approved action ran after denial")
        w.snap("deny-receipt")
        w.backToMain()
        // An allowed cleanup would run for three more seconds. Observe that window even on a fast phone.
        Thread.sleep(forTimeInterval: 4)
        w.tapElement(w.row("codex:disk"), "reopen C drive")
        _ = w.ready("page.bar.text")
        _ = w.wait(w.words(receipt), "denial in reloaded history")
        XCTAssertFalse(deny.exists || question.exists || w.element("page.stop").exists)
        XCTAssertFalse(w.words("腾出 41 GB").exists, "History shows files moved to the Recycle Bin")
    }

    /// The question of the first row is answered in its conversation, and the main page then shows it at work.
    @MainActor func testAnswerAQuestion() {
        let w = launch(unhurried: true)
        open(0, "日本行程", in: w)
        w.snap("question")
        w.tapElement(w.app.buttons["只留奈良"].firstMatch, "只留奈良")
        _ = w.ready("page.stop", timeout: 15)
        w.snap("question-answered")
        w.backToMain()
        w.snap("question-main")
    }

    /// Both entrances of a plan share the draft of the panel.
    @MainActor func testPlan() {
        let w = launch(unhurried: true, failFast: true)
        let goal = "整理发布会预算", extra = "复核场地费用"
        w.tap("main.box")
        w.type(goal, in: w.labelled("首条消息"))
        w.tap("new.plan")
        _ = w.wait(w.words(goal), "original goal", timeout: 15)
        guard let third = w.ready("plan.step.3") else { return }
        let thirdLabel = third.label
        XCTAssertFalse(w.element("plan.step.4").exists)
        w.tap("plan.add")
        // Wait for the editor to arrive, then inspect the button itself, never an "Other" wrapper.
        let title = w.element("plan.title")
        let save = w.app.buttons["plan.save"].firstMatch
        guard w.hittable(title, "plan.title"), w.wait(save, "plan.save button") else { return }
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 15), "An empty step can be saved")
        w.type(extra, in: title)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 15), "A valid step cannot be saved")
        w.tapElement(save, "plan.save")
        XCTAssertTrue(save.waitForNonExistence(timeout: 15))
        guard let fourth = w.ready("plan.step.4") else { return }
        XCTAssertEqual(third.label, thirdLabel)
        XCTAssertTrue(fourth.label.contains(extra))
        w.snap("plan-added")
        w.tap("plan.confirm")
        XCTAssertTrue(w.element("plan.confirm").waitForNonExistence(timeout: 15))
        _ = w.ready("page.bar", timeout: 15)
        _ = w.wait(w.words("分工建议（主助手 Codex"), "planned message for the selected lead")
        w.snap("plan-sent")
    }

    // MARK: One finger does one thing

    @MainActor func testFingerPage() {
        let w = launch(voice: "缺页码的那 3 条，再帮我查一遍", unhurried: true)
        thesis(in: w)
        let card = w.element("page.made.0")
        if w.hittable(card, "page.made.0") { card.press(forDuration: 1.6) }
        _ = w.ready("say.stop", timeout: 15)
        if !w.element("page.bar").exists { XCTFail("A hold on a file also opened it") }
        w.tap("say.stop")
        // Far to the right while it is held, as to another assistant: the page must not go back with the finger.
        let words = w.app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "47 条都改好了")).firstMatch
        if w.hittable(words, "the answer") {
            let from = words.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            w.duringHold("finger-page-slide", duration: 5.4, delay: 2.4)
            from.press(forDuration: 0.8, thenDragTo: from.withOffset(CGVector(dx: 210, dy: 0)), withVelocity: .default, thenHoldForDuration: 4)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            _ = w.ready("say.stop", timeout: 15)
            if !w.element("page.title").exists { XCTFail("Sliding to an assistant also went back") }
            w.tap("say.stop")
        }
        w.snap("finger-page-after")
    }

    /// A button of the bar stays a button however long it is pressed, also after a file was looked at: nobody listens.
    @MainActor func testPlusAfterAFile() {
        let w = launch(voice: "这句不该被听见", unhurried: true)
        thesis(in: w)
        w.tap("page.made.0")
        guard w.wait(w.app.buttons["文件菜单"].firstMatch, "the file", timeout: 20) else { return }
        w.settle()
        w.tapElement(w.app.navigationBars.buttons.firstMatch, "back from the file")
        _ = w.ready("page.made.0", timeout: 15)
        w.settle()
        let plus = w.app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "添加附件或引用", "main.add")).firstMatch
        w.pressAndSnap(plus, "the plus of the bar", "plus-held")
        XCTAssertFalse(w.element("say.stop").waitForExistence(timeout: 4), "Held, the plus began to listen")
        let choice = w.app.buttons["照片和视频"].firstMatch
        if w.wait(choice, "the menu of the plus") { XCTAssertLessThan(choice.frame.minX, plus.frame.maxX, "Its menu stands away from the plus") }
        w.snap("plus-after")
    }

    /// Opening a menu of the input card is not leaving the card; leaving it empty brings the bar back.
    @MainActor func testFingerCard() {
        let w = launch()
        thesis(in: w)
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
        if !w.element("page.bar.text").waitForExistence(timeout: 15) { XCTFail("Left empty, the card stayed") }
        w.noKeyboard("Leaving the card")
        w.snap("finger-card-after")
    }
}
