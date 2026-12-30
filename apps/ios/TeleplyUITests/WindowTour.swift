import UIKit
import XCTest

/// The window at the right of a conversation, the folders of a new one, and what happens when a folder is not there (12-29). Compared
/// with the draft by eye; what must hold whatever it looks like is checked here.
final class WindowTour: WalkCase {
    /// Opens a conversation from the list, and then its window. [project]: it stands there, not among the recent ones.
    @MainActor private func window(_ key: String, _ title: String, project: String? = nil, in w: Walk) {
        w.tapElement(project.map { w.row(key, in: $0) } ?? w.row(key), key)
        guard let head = w.ready("page.title", timeout: 15) else { return }
        there(head, title, "Another conversation opened")
        Thread.sleep(forTimeInterval: 0.6)
        w.tap("page.window")
        _ = w.ready("page.details.open")
        w.settle()
    }

    @MainActor private func there(_ target: XCUIElement, _ words: String, _ what: String) {
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", words), object: target)
        if XCTWaiter.wait(for: [said], timeout: 15) != .completed { XCTFail("\(what): \(target.label)") }
    }

    // MARK: The window

    /// What stands under a conversation is reached from it, and the way back is there too.
    @MainActor func testSubtasks() {
        let w = launch(unhurried: true, family: true, levels: true)
        window("claude:paper", "毕业论文", in: w)
        w.snap("window")
        for id in ["page.model", "page.permission", "page.files", "page.children", "page.child.claude:extension", "page.child.claude:figures",
                   "page.pin", "page.rename", "page.archive"] { _ = w.ready(id) }
        XCTAssertFalse(w.element("page.parent").exists, "The main conversation has a way back")
        XCTAssertFalse(w.element("page.children.find").exists, "Two subtasks need no search")
        // Who waits elsewhere, and none of those above.
        _ = w.ready("page.other.claude:trip")
        _ = w.ready("page.other.deepseek:gift")
        XCTAssertFalse(w.element("page.other.claude:extension").exists)
        w.tap("page.child.claude:figures")
        guard let head = w.ready("page.title", timeout: 15) else { return }
        there(head, "第二章图表编号", "The subtask did not open")
        w.gone("page.details.open", "The window stayed over the subtask")
        Thread.sleep(forTimeInterval: 0.6)
        w.tap("page.window")
        guard let parent = w.ready("page.parent") else { return }
        XCTAssertTrue(parent.label.contains("毕业论文"), parent.label)
        w.snap("window-subtask")
        w.tapElement(parent, "page.parent")
        there(head, "参考文献", "The way back did not lead back")
        w.gone("page.details.open", "The window stayed over the main conversation")
    }

    @MainActor private func note(_ line: String) { print("ROUND \(Date().timeIntervalSince1970) \(line)") }

    /// An experiment: to a subtask and back, over and over, and the window each time.
    @MainActor func testWindowRounds() {
        continueAfterFailure = true
        let w = launch(unhurried: true, family: true, levels: true)
        window("claude:paper", "毕业论文", in: w)
        var lost = 0
        for round in 1...14 {
            for (row, title, sign) in [("page.child.claude:figures", "第二章图表编号", "page.parent"), ("page.parent", "参考文献", "page.child.claude:figures")] {
                note("\(round) row \(row)")
                w.tap(row)
                guard let head = w.ready("page.title", timeout: 30) else { continue }
                there(head, title, "Another conversation")
                w.gone("page.details.open", "The window stayed")
                // Now sooner, now later after the page has come.
                Thread.sleep(forTimeInterval: [0.0, 0.3, 0.6, 1.2][round % 4])
                note("\(round) window")
                w.tap("page.window")
                if !w.element(sign).waitForExistence(timeout: 12) {
                    lost += 1
                    note("\(round) LOST")
                    w.snap("lost-\(lost)")
                    w.tap("page.window")
                    _ = w.element(sign).waitForExistence(timeout: 12)
                }
                note("\(round) there \(w.element(sign).exists)")
            }
        }
        note("lost \(lost)")
    }

    /// An experiment: the box of the conversation that stands there. True if it came and stayed.
    @MainActor private func box(_ w: Walk, _ round: String, watch seconds: TimeInterval) -> Bool {
        note("\(round) bar")
        w.app.buttons["page.bar.text"].firstMatch.tap()
        let box = w.labelled("输入消息")
        let came = box.waitForExistence(timeout: 60)
        note("\(round) box came \(came)")
        let end = Date(timeIntervalSinceNow: seconds)
        var stays = came
        while stays, Date() < end {
            Thread.sleep(forTimeInterval: 1)
            stays = box.exists
        }
        note("\(round) box stays \(stays)")
        if !stays { w.snap("box-lost-\(round)") }
        return stays
    }

    /// An experiment: the first box after a start, with nothing done to it.
    @MainActor func testBoxFirst() {
        continueAfterFailure = true
        var lost = 0
        for round in 1...10 {
            let w = launch(unhurried: true)
            w.tapElement(w.row("claude:paper"), "claude:paper")
            guard w.ready("page.bar.text", timeout: 30) != nil else { continue }
            Thread.sleep(forTimeInterval: 0.6)
            if !box(w, "first\(round)", watch: 8) { lost += 1 }
        }
        note("lost \(lost)")
    }

    /// An experiment: the same with the app held up while the keyboard comes.
    @MainActor func testBoxHeldUp() {
        continueAfterFailure = true
        var lost = 0
        for (round, seconds) in [15.0, 6, 15, 25, 10, 15, 40, 3].enumerated() {
            let w = launch(unhurried: true, hiccup: seconds)
            w.tapElement(w.row("claude:paper"), "claude:paper")
            guard w.ready("page.bar.text", timeout: 30) != nil else { continue }
            Thread.sleep(forTimeInterval: 0.6)
            if !box(w, "held\(round)-\(Int(seconds))s", watch: 12) { lost += 1 }
        }
        note("lost \(lost)")
    }

    /// An experiment: from conversation to conversation out of the list, and the box of each at once.
    @MainActor func testBoxRounds() {
        continueAfterFailure = true
        let w = launch(unhurried: true)
        var lost = 0
        for round in 1...16 {
            w.tapElement(w.row(round % 2 == 0 ? "codex:cust" : "claude:paper"), "row")
            guard w.ready("page.bar.text", timeout: 30) != nil else { continue }
            Thread.sleep(forTimeInterval: [0.0, 0.3, 0.6, 1.2][round / 2 % 4])
            if !box(w, "round\(round)", watch: 3) { lost += 1 }
        }
        note("lost \(lost)")
    }

    /// An experiment: a finger that stays on the button of the window for longer and longer, and on the bar.
    @MainActor func testLongPresses() {
        continueAfterFailure = true
        let w = launch(unhurried: true, family: true, levels: true)
        w.tapElement(w.row("claude:paper"), "claude:paper")
        guard w.ready("page.window", timeout: 30) != nil else { return }
        Thread.sleep(forTimeInterval: 1)
        for seconds in [0.1, 0.5, 1, 2, 4, 6.5, 6.5] {
            note("press \(seconds) window")
            w.element("page.window").press(forDuration: seconds)
            let there = w.element("page.details.open").waitForExistence(timeout: 12)
            note("press \(seconds) there \(there)")
            w.snap("press-\(Int(seconds * 10))")
            if there {
                w.tap("page.details.dismiss")
                w.gone("page.details.open", "The window stayed")
            }
        }
        for seconds in [0.2, 0.6, 6.0] {
            note("press \(seconds) bar")
            w.app.buttons["page.bar.text"].firstMatch.press(forDuration: seconds)
            let there = w.labelled("输入消息").waitForExistence(timeout: 8)
            note("press \(seconds) box \(there)")
            w.snap("press-bar-\(Int(seconds * 10))")
            if there { break }
        }
    }

    /// An experiment: conversations out of the list, and the window of each.
    @MainActor func testWindowFromTheList() {
        continueAfterFailure = true
        let w = launch(unhurried: true, family: true, levels: true)
        var lost = 0
        for round in 1...14 {
            let (key, title) = [("claude:paper", "毕业论文"), ("codex:cust", "客户表"), ("claude:trip", "日本行程")][round % 3]
            note("\(round) list \(key)")
            w.tapElement(w.row(key), key)
            guard let head = w.ready("page.title", timeout: 30) else { continue }
            there(head, title, "Another conversation")
            Thread.sleep(forTimeInterval: [0.0, 0.3, 0.6, 1.2][round % 4])
            note("\(round) window")
            w.tap("page.window")
            if !w.element("page.details.open").waitForExistence(timeout: 12) {
                lost += 1
                note("\(round) LOST")
                w.snap("lost-list-\(lost)")
                w.tap("page.window")
                _ = w.element("page.details.open").waitForExistence(timeout: 12)
            }
            note("\(round) there \(w.element("page.details.open").exists)")
            w.tap("page.details.dismiss")
            w.gone("page.details.open", "The window stayed")
        }
        note("lost \(lost)")
    }

    /// More than fit: the whole list, a search in it, and a conversation from there. The window goes away with the sheet.
    @MainActor func testAllSubtasks() {
        let w = launch(unhurried: true, family: true)
        window("codex:list", "搬家", project: "家里", in: w)
        w.snap("window-many")
        w.tap("page.children")
        guard w.ready("related.claude:keys") != nil else { return }
        w.snap("related")
        w.tap("related.back")
        w.gone("related.claude:keys", "The list of subtasks stayed")
        w.tap("page.children.find")
        if !w.app.keyboards.firstMatch.waitForExistence(timeout: 12) { XCTFail("The search came without the keyboard") }
        w.app.typeText("冰箱")
        w.gone("related.claude:keys", "The search shows what does not match")
        guard w.ready("related.claude:fridge") != nil else { return }
        w.snap("related-found")
        w.tap("related.claude:fridge")
        guard let head = w.ready("page.title", timeout: 15) else { return }
        there(head, "冰箱怎么搬", "The found one did not open")
        w.gone("page.details.open", "The window stayed")
        w.noKeyboard("Opening a found conversation")
    }

    @MainActor func testPinRenameArchive() {
        let w = launch(unhurried: true, family: true)
        window("claude:cv", "简历", in: w)
        guard let pin = w.ready("page.pin") else { return }
        XCTAssertEqual(pin.label, "置顶")
        w.tapElement(pin, "pin")
        XCTAssertTrue(pin.wait(for: \.label, toEqual: "取消置顶", timeout: 15), pin.label)
        w.tap("page.rename")
        let field = w.app.alerts.textFields.firstMatch
        guard w.wait(field, "the name") else { return }
        w.snap("rename")
        field.typeText("第二版")
        w.tapElement(w.app.alerts.buttons["完成"].firstMatch, "完成")
        XCTAssertTrue(w.element("page.details.open").exists, "The window closed with the new name")
        _ = w.wait(w.words("第二版"), "the new name", timeout: 15)
        w.snap("renamed")
        w.tap("page.archive")
        _ = w.ready("main.box", timeout: 15)
        w.gone("page.title", "The archived conversation is still open")
        let undo = w.app.buttons["撤销"].firstMatch
        _ = w.wait(undo, "撤销")
        w.snap("archived")
        if undo.exists { undo.tap() }
        w.settle()
        XCTAssertTrue(w.row("claude:cv").exists, "It did not come back")
    }

    // MARK: Folders

    /// The row of the panel opens a card with every folder; the default one, a chosen one, a new one.
    @MainActor func testFolders() {
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        guard let row = w.ready("new.project") else { return }
        w.tapElement(row, "the folder")
        _ = w.ready("folder.card")
        w.settle()
        w.snap("folders")
        for id in ["folder:家里", "folder:工作", "folder.default", "new.folder"] { _ = w.ready(id) }
        XCTAssertFalse(w.element("folder:年会").exists, "A folder that is gone is offered")
        w.tap("folder:家里")
        w.gone("folder.card", "The card stayed")
        XCTAssertEqual(row.value as? String, "家里")
        w.tapElement(row, "the folder again")
        XCTAssertTrue(w.ready("folder:家里")?.isSelected == true, "The chosen folder is not marked")
        w.tap("folder.default")
        w.gone("folder.card", "The card stayed after the default folder")
        XCTAssertEqual(row.value as? String, "默认文件夹")
        w.tapElement(row, "the folder, for a new one")
        w.tap("new.folder")
        guard let name = w.ready("new.folder.name") else { return }
        if !w.app.keyboards.firstMatch.waitForExistence(timeout: 12) { XCTFail("No keyboard for the name") }
        XCTAssertFalse(w.element("folder.name.done").isEnabled, "An empty name is taken")
        name.typeText("a:b")
        _ = w.ready("folder.name.issue")
        w.snap("folder-name-wrong")
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "装修")
        w.settle()
        w.snap("folder-name")
        w.tap("folder.name.done")
        w.gone("folder.card", "The card stayed after the name")
        XCTAssertEqual(row.value as? String, "装修")
        w.type("列一份装修要买的东西", in: w.labelled("首条消息"))
        w.snap("folder-new")
        w.tapElement(w.onPanel("创建并发送"), "send")
        _ = w.wait(w.element("page.window"), "the conversation, made", timeout: 20)
        w.tap("page.window")
        _ = w.wait(w.words("装修"), "its folder in the window")
    }

    /// A project held in the list: a new conversation in its folder. One whose folder is gone asks what to do.
    @MainActor func testHoldAProject() {
        let w = launch(unhurried: true, folders: true)
        w.tap("home.directory")
        let home = w.app.buttons["家里"].firstMatch
        guard w.hittable(home, "the project 家里") else { return }
        home.press(forDuration: 0.8)
        guard let row = w.ready("new.project", timeout: 15) else { return }
        w.settle()
        XCTAssertEqual(row.value as? String, "家里")
        XCTAssertTrue(w.element("new.source.deepseek").isSelected, "Not the assistant used there last")
        w.snap("hold-project")
        w.closePanel()
        w.stillMain("The hold on a project")
        w.tap("home.directory")
        let party = w.app.buttons["年会"].firstMatch
        for _ in 0..<4 where !w.inList(party) { w.drag(from: w.at(0.4, 0.7), dy: -260) }
        guard w.hittable(party, "the project 年会") else { return }
        party.press(forDuration: 0.8)
        guard w.ready("folder.ask", timeout: 15) != nil else { return }
        w.settle()
        w.snap("folder-missing")
        w.noKeyboard("The question")
        for id in ["new.folder", "folder.default", "folder.others"] { _ = w.ready(id) }
        w.tap("folder.others")
        _ = w.ready("folder:家里")
        w.snap("folder-others")
        w.tap("folder:工作")
        w.gone("folder.card", "The card stayed after the answer")
        XCTAssertEqual(row.value as? String, "工作")
    }

    /// The folder went away while the message was on its way: the question stands under the message, and its answer sends it.
    @MainActor func testFolderGoneAfterSending() {
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        w.tap("new.project")
        let find = w.element("folder.find")
        if find.exists { w.type("旅行", in: find) }
        w.tap("folder:旅行照片")
        w.gone("folder.card", "The card stayed")
        w.type("把这些照片按日期分开", in: w.labelled("首条消息"))
        w.tapElement(w.onPanel("创建并发送"), "send")
        guard w.ready("new.trouble", timeout: 20) != nil else { return }
        w.settle()
        w.snap("not-sent")
        XCTAssertFalse(w.element("page.window").exists, "A conversation nobody made has a window")
        w.tap("page.directory")
        w.settle()
        w.snap("not-sent-list")
        w.at(0.97, 0.5).tap()
        w.settle()
        w.tap("new.answer.make")
        _ = w.wait(w.element("page.window"), "the conversation after the answer", timeout: 25)
        w.gone("new.trouble", "The question stayed")
        w.snap("not-sent-solved")
    }

    /// The same question answered with another folder: the message goes back into the panel, with the folders open over it.
    @MainActor func testAnotherFolderAfterSending() {
        let words = "把这些照片按日期分开"
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        w.tap("new.project")
        let find = w.element("folder.find")
        if find.exists { w.type("旅行", in: find) }
        w.tap("folder:旅行照片")
        w.gone("folder.card", "The card stayed")
        w.type(words, in: w.labelled("首条消息"))
        w.tapElement(w.onPanel("创建并发送"), "send")
        guard w.ready("new.trouble", timeout: 20) != nil else { return }
        w.tap("new.answer.folder")
        guard w.ready("folder.card", timeout: 20) != nil else { return }
        w.settle()
        w.snap("not-sent-folders")
        w.gone("page.title", "The page of the message stayed under the panel")
        w.tap("folder:工作")
        w.gone("folder.card", "The card stayed after the choice")
        XCTAssertEqual(w.element("new.project").value as? String, "工作")
        w.onTheGround("with the message back in it")
        let field = w.labelled("首条消息")
        XCTAssertEqual(field.value as? String, words)
        w.tapElement(field, "the words")
        w.onTheKeyboard("with the message back in it")
        w.snap("not-sent-again")
        w.tapElement(w.onPanel("创建并发送"), "send")
        _ = w.wait(w.element("page.window"), "the conversation in the other folder", timeout: 25)
        w.gone("new.trouble", "The question came back")
    }

    // MARK: Other looks

    @MainActor private func looks(_ variant: String) {
        let w = launch(variant, unhurried: true, family: true, levels: true, folders: true)
        w.tapElement(w.row("claude:paper"), "thesis")
        _ = w.ready("page.title", timeout: 15)
        Thread.sleep(forTimeInterval: 0.8)
        w.snap("page")
        w.tap("page.window")
        _ = w.ready("page.details.open")
        w.settle()
        w.snap("window")
        w.tap("page.model")
        w.settle()
        w.snap("window-models")
        w.at(0.05, 0.5).tap()
        w.gone("page.details.open", "The window stayed open")
        w.backToMain()
        w.tap("main.box")
        w.tap("new.project")
        _ = w.ready("folder.card")
        w.settle()
        w.snap("folders")
    }

    @MainActor func testWindowDark() { looks("dark") }
    @MainActor func testWindowEnglish() { looks("en") }
    @MainActor func testWindowLargeText() { looks("large") }
}
