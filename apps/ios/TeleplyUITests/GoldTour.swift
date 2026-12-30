import UIKit
import XCTest

/// The gold look of 12-28: the main page with its bar, the panel of a new conversation and the list on the left. Compared with the
/// draft by eye; what must hold whatever it looks like is checked here.
final class GoldTour: WalkCase {
    /// The levels of the sample's first Codex model, as the bar names them, and 一直做 behind them.
    private let standard = ["低", "中", "高", "极高", "最高", "Ultra", "一直做"]

    @MainActor func testPlanStartsWithEmptyDraft() {
        let w = launch(unhurried: true, failFast: true)
        w.tap("main.box")
        w.tap("new.plan")
        guard let goal = w.ready("plan.goal") else { return }
        XCTAssertFalse(w.element("plan.confirm").isEnabled)
        w.type("核对预算", in: goal)
        w.tap("plan.back")
        w.gone("plan.goal", "The plan stayed open")
        let draft = w.labelled("首条消息")
        guard w.wait(draft, "the panel's box") else { return }
        XCTAssertEqual(draft.value as? String, "核对预算", "The goal is not in the draft")
    }

    // MARK: Models and levels

    /// The bar and the words beside the model follow each other on the main page: tapped at every stop, then pulled.
    @MainActor func testLevelOnTheMainPage() {
        let w = launch(unhurried: true)
        w.shows("main", "Standard", "中", "At first")
        for (i, level) in standard.enumerated() {
            w.tapStop("main.effort", i, of: standard.count)
            w.shows("main", "Standard", level, "Tapped at \(level)")
            if [0, 2, 4, 6].contains(i) { w.snap("level-\(i)") }
        }
        for (from, to) in [(6, 0), (0, 5), (5, 3), (3, 4)] {
            w.slide("main.effort", from: from, to: to, of: standard.count)
            w.shows("main", "Standard", standard[to], "Pulled from \(standard[from]) to \(standard[to])")
        }
        // Pulled a little and let go: it falls back to the stop it is nearest to.
        if let bar = w.ready("main.effort") {
            let step = (bar.frame.width - 36) / CGFloat(standard.count - 1)
            w.point(bar.frame.minX + 18 + step * 4, bar.frame.midY)
                .press(forDuration: 0.08, thenDragTo: w.point(bar.frame.minX + 18 + step * 3.7, bar.frame.midY), withVelocity: .slow, thenHoldForDuration: 0.3)
            w.settle()
            w.shows("main", "Standard", "最高", "Pulled a third of a step")
        }
        w.stillMain("The gold bar")
    }

    /// The point the user named: a change of model keeps the level that was picked by hand wherever the new model has it, falls back to
    /// that model's own where it does not, and finds it again on the way back. The panel and the main page never differ.
    @MainActor func testModelsKeepTheLevel() {
        let w = launch(unhurried: true)
        w.tapStop("main.effort", 4, of: 7)
        w.shows("main", "Standard", "最高", "Picked on the main page")
        // The model's name opens the panel, and the table by itself.
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.snap("models")
        w.pickModel("Mini", open: true)
        w.shows("new", "Mini", "中", "Mini has no 最高")
        w.snap("model-mini")
        w.pickModel("Standard")
        w.shows("new", "Standard", "最高", "Back at the model that has it")
        w.pickModel("Mini")
        w.tapStop("new.effort", 2, of: 4)
        w.shows("new", "Mini", "高", "Picked for Mini")
        w.pickModel("Standard")
        w.shows("new", "Standard", "高", "Both have 高")
        w.slide("new.effort", from: 2, to: 3, of: 7)
        w.shows("new", "Standard", "极高", "Pulled in the panel")
        w.snap("panel-level")
        w.closePanel()
        w.shows("main", "Standard", "极高", "The main page after the panel")

        w.tap("main.fast")
        XCTAssertTrue(w.element("main.fast").isSelected, "Fast stayed off")
        w.shows("main", "Standard", "极高", "Fast changed the level")
        w.snap("fast")
        w.tap("main.box")
        XCTAssertTrue(w.ready("new.fast")?.isSelected == true, "Fast is off in the panel")

        // Every assistant keeps its own.
        w.tap("new.source.claude")
        w.shows("new", "Sonnet", "高", "Claude's own")
        w.pickModel("Opus")
        w.tapStop("new.effort", 4, of: 5)
        w.shows("new", "Opus", "最高", "Picked for Opus")
        w.pickModel("Sonnet")
        w.shows("new", "Sonnet", "高", "Sonnet has no 最高")
        w.pickModel("Opus")
        w.shows("new", "Opus", "最高", "Back at Opus")
        w.closePanel()
        w.shows("main", "Opus", "最高", "The main page shows Claude's")
        w.snap("main-claude")
        w.tap("main.box")
        w.tap("new.source.codex")
        w.shows("new", "Standard", "极高", "Back at Codex")
        XCTAssertTrue(w.element("new.fast").isSelected, "Codex lost its Fast")
        w.tap("new.source.deepseek")
        w.shows("new", "Chat", "high", "DeepSeek's own")
        // This one names its levels from much to little, and what needs a second tap first; the bars go from little to much.
        w.tap("new.source.antigravity")
        w.shows("new", "Pro", "High", "Antigravity's own")
        w.snap("panel-antigravity")
        w.tapStop("new.effort", 0, of: 3)
        w.shows("new", "Pro", "Low", "Antigravity's lowest stands at the left")
        w.closePanel()
        w.shows("main", "Pro", "Low", "The main page shows Antigravity's")
        w.snap("main-antigravity")
    }

    /// What lets an assistant work without asking stands at the far right and wants a second tap; a tap anywhere else takes it back.
    @MainActor func testPermissionWantsASecondTap() {
        let w = launch(unhurried: true)
        w.tap("main.box")
        w.tap("new.source.antigravity")
        w.shows("new", "Pro", "High", "Antigravity's own")
        func says(_ name: String, _ what: String) {
            if !w.labelled("权限：" + name).waitForExistence(timeout: 6) { XCTFail("\(what): the permission is not “\(name)”") }
        }
        says("运行命令前问你", "At first")
        guard let rail = w.ready("new.permission")?.frame else { return }
        w.tapStop("new.permission", 1, of: 2)
        if let sure = w.brief("new.permission.confirm") {
            XCTAssertEqual(sure.midY, rail.midY, accuracy: 9, "The question moved the rail away from the finger")
            w.snap("permission-pending")
        }
        w.at(0.5, 0.35).tap()
        w.gone("new.permission.confirm", "A tap beside it did not take it back")
        says("运行命令前问你", "Taken back")
        // The second tap has to come within four seconds: nothing is looked for in between, and a tired machine gets another chance.
        guard let end = w.ready("new.permission")?.frame else { return }
        let last = w.point(end.maxX - 15, end.midY)
        for _ in 0..<3 where w.element("new.permission.confirm").exists || !w.labelled("权限：全自动").exists {
            last.tap()
            last.tap()
            Thread.sleep(forTimeInterval: 1)
        }
        w.gone("new.permission.confirm", "The second tap did not settle it")
        says("全自动", "After the second tap")
        w.snap("permission-risky")
        last.tap()
        w.settle()
        XCTAssertFalse(w.element("new.permission.confirm").exists, "It asks again about what was settled")
        says("全自动", "Tapped once more")
        w.tapStop("new.permission", 0, of: 2)
        says("运行命令前问你", "Back")
        XCTAssertFalse(w.element("new.permission.confirm").exists, "It asks about the one that asks before it works")
    }

    /// What is sent is what the bar showed, and the next new conversation starts from there.
    @MainActor func testSendsWhatItShows() {
        let w = launch(unhurried: true, failFast: true)
        w.tap("main.model")
        w.pickModel("Mini", open: true)
        w.tapStop("new.effort", 2, of: 4)
        w.shows("new", "Mini", "高", "Before sending")
        w.type("整理发布会预算", in: w.labelled("首条消息"))
        w.snap("panel-typed")
        w.tapElement(w.onPanel("创建并发送"), "send")
        details(of: w)
        guard let sent = w.ready("page.model", timeout: 15) else { return }
        // The sample keeps the very values it was sent.
        XCTAssertTrue(sent.label.contains("mini") && sent.label.contains("high"), "Sent: \(sent.label)")
        w.snap("sent-details")
        w.at(0.05, 0.5).tap()
        w.gone("page.details.open", "The details stayed open")
        w.backToMain()
        w.shows("main", "Mini", "高", "The next one starts from the last choice")
        // The level nobody touched is sent as well: it is what the page shows.
        w.tap("main.box")
        w.pickModel("自动")
        w.shows("new", "Standard", "中", "自动 goes back to the computer's own")
        w.type("再列一份清单", in: w.labelled("首条消息"))
        w.tapElement(w.onPanel("创建并发送"), "send")
        details(of: w)
        guard let plain = w.ready("page.model", timeout: 15) else { return }
        XCTAssertTrue(plain.label.lowercased().contains("standard"), "Sent: \(plain.label)")
        w.snap("sent-default")
    }

    /// The page of a new conversation has no window until the computer has made it.
    @MainActor private func details(of w: Walk) {
        guard w.wait(w.element("page.window"), "the conversation, made", timeout: 20) else { return }
        w.tap("page.window")
        _ = w.ready("page.details.open")
    }

    /// An open conversation has the same gold bar in its window: another level, another model, and the level goes along where it can.
    @MainActor func testLevelInsideAConversation() {
        let w = launch(unhurried: true, levels: true)
        w.tap("main.suggestion.2")
        _ = w.ready("page.title")
        w.tap("page.window")
        _ = w.ready("page.details.open")
        // One line, whatever it says: at an old width a name breaks into two.
        @MainActor func says(_ words: [String], _ level: String, _ what: String) {
            guard let row = w.ready("page.model"), let bar = w.ready("page.effort") else { return }
            for _ in 0..<15 where !words.allSatisfy({ row.label.contains($0) }) { Thread.sleep(forTimeInterval: 1) }
            let label = row.label
            XCTAssertTrue(words.allSatisfy { label.contains($0) }, "\(what): “\(label)” instead of \(words)")
            XCTAssertEqual(bar.value as? String, level, what)
            XCTAssertEqual(row.frame.height, 44, accuracy: 2, what)
        }
        // The other models unfold under the line and fold again with the choice.
        @MainActor func pick(_ value: String) {
            w.tap("page.model")
            w.tap("page.model." + value)
            w.gone("page.model." + value, "The models stayed unfolded")
        }
        says(["Standard", "中"], "中", "At first")
        w.snap("details")
        w.tapStop("page.effort", 2, of: 6)
        says(["Standard", "高"], "高", "A tap on the third stop")
        w.tap("page.model")
        _ = w.ready("page.model.mini")
        XCTAssertTrue(w.element("page.model.standard").isSelected, "The model in use is not marked")
        w.snap("details-models")
        w.tap("page.model.mini")
        says(["Mini", "高"], "高", "Another model keeps the level")
        w.snap("details-mini")
        pick("standard")
        says(["Standard", "高"], "高", "And back")
        w.tapStop("page.effort", 5, of: 6)
        says(["Standard", "Ultra"], "Ultra", "The last stop")
        w.snap("details-ultra")
        pick("mini")
        says(["Mini", "中"], "中", "A model without that level takes its own")
        w.at(0.05, 0.5).tap()
        w.gone("page.details.open", "The details stayed open")
        w.backToMain()
    }

    // MARK: The plus and the microphone

    /// The plus stands right of the microphone, in the same row, and what it offers comes up in both places.
    @MainActor func testPlusBesideTheMicrophone() {
        let w = launch(unhurried: true)
        w.snap("main")
        if let add = w.ready("main.add"), let box = w.ready("main.box") {
            XCTAssertEqual(add.frame.midY, box.frame.midY, accuracy: 1)
            XCTAssertLessThan(add.frame.maxX, box.frame.minX + 1)
        }
        w.tap("main.box")
        let mic = w.onPanel("语音输入"), plus = w.onPanel("添加附件或引用")
        guard w.wait(plus, "plus") else { return }
        w.snap("panel")
        if mic.exists {
            XCTAssertEqual(plus.frame.midY, mic.frame.midY, accuracy: 1, "Not in one row")
            XCTAssertEqual(plus.frame.minX, mic.frame.maxX, accuracy: 1, "Not right beside the microphone")
            XCTAssertLessThan(plus.frame.maxX, w.app.frame.midX, "Too far to the right")
        } else {
            XCTFail("No microphone in the panel")
        }
        w.tapElement(plus, "plus")
        let photos = w.app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "手机照片", "照片和视频")).firstMatch
        _ = w.wait(photos, "the menu of the plus")
        w.snap("panel-plus")
        _ = w.wait(w.app.buttons["引用对话"].firstMatch, "引用对话")
        w.at(0.5, 0.08).tap()
        w.settle()
        if photos.exists { w.at(0.5, 0.2).tap() }
        w.settle()
        w.closePanel()
        // From the main page the menu comes by itself.
        w.tap("main.add")
        _ = w.wait(photos, "the menu asked for on the main page", timeout: 15)
        w.snap("main-plus")
    }

    /// What the plus offers opens all the way, asked for on the main page and in the panel, and what is picked stands in the draft.
    @MainActor func testQuoteAConversation() {
        let w = launch(unhurried: true)
        w.tap("main.add")
        guard list("引用对话", of: w) else { return }
        w.snap("quote-list")
        // The sample computer has one thing to quote.
        let first = w.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "固定引用")).firstMatch
        w.tapElement(first, "a conversation to quote")
        _ = w.wait(w.labelled("移除引用 固定引用"), "the quoted conversation in the draft")
        w.snap("quote-picked")
        w.tapElement(w.onPanel("添加附件或引用"), "plus")
        guard list("从电脑选择文件", of: w) else { return }
        w.tapElement(w.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "固定目录")).firstMatch, "the folder")
        w.snap("computer-folder")
        w.tapElement(w.app.buttons["引用此文件夹"].firstMatch, "引用此文件夹")
        _ = w.wait(w.labelled("移除引用 fixture"), "the folder in the draft")
        w.snap("folder-picked")
        w.tapElement(w.onPanel("添加附件或引用"), "plus")
        guard list("引用技能", of: w) else { return }
        w.snap("skills")
    }

    /// The menu of the plus stands open; [name] in it opens its list.
    @MainActor private func list(_ name: String, of w: Walk) -> Bool {
        let choice = w.app.buttons[name].firstMatch
        guard w.wait(choice, name) else { return false }
        w.tapElement(choice, name)
        return w.wait(w.app.navigationBars[name].firstMatch, "the list of " + name, timeout: 20)
    }

    /// The microphone of the main page opens the panel, which asks to listen.
    @MainActor func testMicrophoneOfTheMainPage() {
        let w = launch(unhurried: true)
        w.tap("main.mic")
        _ = w.ready("new.source.codex")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<2 {
            let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "好", "Allow", "OK"])).firstMatch
            if allow.waitForExistence(timeout: 3) { allow.tap() }
        }
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("main-mic")
        XCTAssertTrue(w.element("new.source.codex").exists)
    }

    // MARK: Writing

    /// What is written in the panel stands on the main page, and is still there when the panel opens again.
    @MainActor func testDraftStandsOnTheMainPage() {
        let w = launch(unhurried: true)
        w.tap("main.box")
        w.onTheKeyboard("in the panel, from the box")
        w.snap("typing")
        let field = w.labelled("首条消息")
        w.type("帮我列一份搬家清单", in: field)
        w.closePanel()
        guard let box = w.ready("main.box") else { return }
        XCTAssertTrue(box.label.contains("帮我列一份搬家清单"), "The main page shows “\(box.label)”")
        w.noKeyboard("Closing the panel")
        w.snap("main-draft")
        w.tap("main.box")
        w.onTheKeyboard("opened again, with words in it")
        XCTAssertTrue((field.value as? String)?.contains("帮我列一份搬家清单") == true, "The draft is gone")
    }

    // MARK: The list on the left

    @MainActor func testList() {
        let w = launch(unhurried: true)
        w.tap("home.directory")
        guard w.ready("directory.recent.claude:trip") != nil else { return }
        w.snap("list")
        // 用量: one button, grown out of it and gone back into it.
        if let usage = w.ready("directory.usage") {
            let before = w.element("directory.recent.claude:trip").frame
            w.tapElement(usage, "usage")
            _ = w.ready("directory.usage.panel")
            w.settle()
            w.snap("list-usage")
            w.tap("directory.usage")
            w.gone("directory.usage.panel", "The usage stayed open")
            XCTAssertEqual(before, w.element("directory.recent.claude:trip").frame, "The usage moved the list")
            w.tap("directory.usage")
            w.at(0.4, 0.3).tap()
            w.settle()
            w.gone("directory.usage.panel", "A tap beside it does not close the usage")
            if !w.listStands { XCTFail("That tap also opened a conversation") }
        }
        w.tap("directory.recent")
        w.gone("directory.recent.claude:trip", "最近 did not fold")
        w.snap("list-folded")
        w.tap("directory.recent")
        _ = w.ready("directory.recent.claude:trip")
        // A project unfolds in place.
        let home = w.app.buttons["家里"].firstMatch
        if w.hittable(home, "the project 家里") {
            home.tap()
            w.settle()
            _ = w.ready("directory.chat.deepseek:gift")
            w.snap("list-project")
            home.tap()
            w.settle()
        }
        w.tap("directory.settings")
        _ = w.ready("home.settings.full")
        w.snap("list-settings")
    }

    /// One assistant, two of them, and all again.
    @MainActor func testFilter() {
        let w = launch(unhurried: true)
        w.tap("home.directory")
        let trip = "directory.recent.claude:trip", gift = "directory.recent.deepseek:gift", cust = "directory.recent.codex:cust"
        for id in [trip, gift, cust] { _ = w.ready(id) }
        w.tap("directory.filter")
        for app in ["codex", "claude", "deepseek", "antigravity"] {
            guard let source = w.ready("directory.source." + app) else { return }
            XCTAssertFalse(source.isSelected, "\(app) is picked at first")
        }
        w.snap("filter")
        w.tap("directory.source.codex")
        w.gone(trip, "Claude stands there with only Codex picked")
        w.gone(gift, "DeepSeek stands there with only Codex picked")
        _ = w.ready(cust)
        XCTAssertTrue(w.element("directory.source.codex").isSelected)
        w.snap("filter-codex")
        w.tap("directory.source.claude")
        for id in [trip, cust] { _ = w.ready(id) }
        XCTAssertFalse(w.element(gift).exists, "DeepSeek stands there with Codex and Claude picked")
        w.snap("filter-codex-claude")
        // Folded away, the choice holds, and the button says so.
        w.tap("directory.filter")
        w.gone("directory.source.codex", "The row of marks stayed")
        XCTAssertFalse(w.element(gift).exists, "Folding the row dropped the filter")
        w.snap("filter-folded")
        // The main page keeps its three rows whatever the list shows.
        w.at(0.97, 0.5).tap()
        w.settle()
        XCTAssertTrue(w.element("main.suggestion.1").label.contains("妈妈生日"), w.element("main.suggestion.1").label)
        w.tap("home.directory")
        w.tap("directory.filter")
        w.tap("directory.source.codex")
        w.tap("directory.source.claude")
        for id in [trip, gift, cust] { _ = w.ready(id) }
    }

    /// The number stands in its row; a tap on it unfolds the conversations under it, and nothing else moves.
    @MainActor func testNumberUnfolds() {
        let w = launch(unhurried: true, family: true)
        w.tap("home.directory")
        let number = w.element("home.unfold.recent.claude:paper"), row = w.element("directory.recent.claude:paper")
        guard w.hittable(number, "the number"), w.hittable(row, "thesis") else { return }
        XCTAssertEqual(number.label, "2 个子任务")
        XCTAssertEqual(number.frame.midY, row.frame.midY, accuracy: 1, "The number has a line of its own")
        XCTAssertEqual(row.frame.height, 44, accuracy: 1)
        let above = w.element("directory.recent.deepseek:gift").frame.minY
        w.snap("children-closed")
        w.tapElement(number, "the number")
        guard let first = w.ready("directory.child.claude:extension"), w.ready("directory.child.claude:figures") != nil else { return }
        XCTAssertEqual(first.frame.minY, row.frame.maxY, accuracy: 1.5, "A gap under the row")
        XCTAssertEqual(first.frame.height, 40, accuracy: 1)
        XCTAssertEqual(above, w.element("directory.recent.deepseek:gift").frame.minY, accuracy: 0.5)
        XCTAssertFalse(w.element("page.title").exists, "The number also opened the conversation")
        w.snap("children-open")
        w.tapElement(number, "the number again")
        w.gone("directory.child.claude:extension", "It does not fold")
        // A conversation under another opens from here, and the list then stands at it.
        w.tapElement(number, "the number")
        w.tap("directory.child.claude:figures")
        _ = w.ready("page.title", timeout: 15)
        Thread.sleep(forTimeInterval: 1)
        w.tap("page.directory")
        _ = w.ready("directory.child.claude:figures")
        w.snap("children-lit")
    }

    @MainActor func testSearch() {
        let w = launch(unhurried: true)
        w.tap("home.directory")
        w.tap("directory.search")
        w.type("合同", in: w.element("home.field"))
        guard let hit = w.ready("home.found.0", timeout: 15) else { return }
        XCTAssertTrue(hit.label.contains("租房合同"), hit.label)
        w.snap("search")
        w.tapElement(hit, "租房合同")
        guard let title = w.ready("page.title", timeout: 15) else { return }
        XCTAssertTrue(title.label.contains("租房合同"), title.label)
    }

    // MARK: From page to page

    /// Main page, conversation, list, another conversation, the list's pencil, main page.
    @MainActor func testRoundTrip() {
        let w = launch(unhurried: true)
        for (i, name) in ["日本行程", "妈妈生日", "客户表"].enumerated() {
            guard let row = w.ready("main.suggestion.\(i)") else { return }
            XCTAssertTrue(row.label.contains(name), "Row \(i): \(row.label)")
        }
        w.tap("main.suggestion.2")
        guard let title = w.ready("page.title", timeout: 15) else { return }
        XCTAssertTrue(title.label.contains("客户表"), title.label)
        w.snap("page")
        // The list stands ready under the page, at the open conversation.
        Thread.sleep(forTimeInterval: 0.8)
        let lit = w.row("codex:cust")
        XCTAssertTrue(lit.isSelected, "The open conversation is not marked")
        w.snap("list-lit")
        w.tap("directory.recent.claude:paper")
        expect(title, "毕业论文", "The thesis did not open")
        w.snap("page-thesis")
        w.backToMain()
        w.shows("main", "Sonnet", "高", "The pencil keeps the assistant of the conversation")
        Thread.sleep(forTimeInterval: 1)
        w.snap("main-after")
        let warmth = w.warmth()
        XCTAssertGreaterThan(warmth, 0.02, "The light and the dust over the bar did not come back")
        // A swipe to the right brings the list, one to the left puts it away.
        w.drag(from: w.at(0.12, 0.3), dx: w.app.frame.width * 0.68)
        _ = w.hittable(w.element("directory.recent"), "the list after a swipe")
        w.drag(from: w.at(0.93, 0.5), dx: -w.app.frame.width * 0.68)
        _ = w.hittable(w.element("main.box"), "the main page after a swipe")
        w.stillMain("The swipes")
    }

    /// A page that was slid aside and came back takes a finger at once. The tester itself calls its buttons covered for seconds then
    /// (up to 12 after the window), so the finger goes to where the button stood before.
    @MainActor func testFingerRightAfterADrawer() {
        let w = launch(unhurried: true, levels: true)
        w.tap("main.suggestion.2")
        let button = w.element("page.window")
        guard w.hittable(button, "page.window") else { return }
        let place = button.frame
        for (round, drawer) in ["page.window", "page.directory", "page.window", "page.directory"].enumerated() {
            w.tap(drawer)
            let window = drawer == "page.window"
            if window { _ = w.ready("page.details.open") } else { _ = w.hittable(w.element("directory.recent"), "the list") }
            // The strip of the page that is still to be seen.
            w.at(window ? 0.05 : 0.95, 0.5).tap()
            Thread.sleep(forTimeInterval: 0.6)
            w.point(place.midX, place.midY).tap()
            if !w.element("page.details.open").waitForExistence(timeout: 5) { XCTFail("The button did nothing after \(drawer), round \(round)") }
            w.settle()
            w.at(0.05, 0.5).tap()
            w.gone("page.details.open", "The window stayed open after \(drawer), round \(round)")
            w.settle()
        }
    }

    @MainActor private func expect(_ target: XCUIElement, _ words: String, _ what: String) {
        let there = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", words), object: target)
        if XCTWaiter.wait(for: [there], timeout: 15) != .completed { XCTFail("\(what): \(target.label)") }
    }

    /// Held, a suggestion or a row of the list hears what is said to it; the words stand there for a moment and can be taken back.
    @MainActor func testHold() {
        let w = launch(voice: "第四天早上改成十点再出门", unhurried: true)
        w.pressAndSnap(w.element("main.suggestion.0"), "main.suggestion.0", "hold")
        _ = w.ready("say.stop", timeout: 15)
        w.snap("hold-said")
        w.tap("say.stop")
        w.stillMain("A hold on a suggestion")
        _ = w.hittable(w.element("main.box"), "the box after it was taken back")
        w.tap("home.directory")
        w.pressAndSnap(w.row("deepseek:rent"), "a row of the list", "hold-list")
        _ = w.ready("say.stop", timeout: 15)
        w.snap("hold-list-said")
        w.tap("say.change")
        guard let field = w.ready("home.field", timeout: 15) else { return }
        XCTAssertTrue((field.value as? String)?.contains("第四天早上") == true, "The words did not come into the box")
        w.snap("hold-list-change")
        w.tap("home.send")
        w.gone("home.field", "The box stayed after sending")
        w.stillMain("Sending from the list")
        w.snap("hold-list-sent")
    }

    /// The dust floats, and goes on after the panel, after a conversation and after the list.
    @MainActor func testLivingDust() {
        let w = launch(unhurried: true, living: true)
        w.tapStop("main.effort", 4, of: 7)
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("dust-1")
        Thread.sleep(forTimeInterval: 0.7)
        w.snap("dust-2")
        w.shows("main", "Standard", "最高", "With the dust moving")
        floats(w, "at first")
        w.tap("main.box")
        Thread.sleep(forTimeInterval: 1)
        w.snap("dust-panel")
        w.closePanel()
        floats(w, "after the panel")
        w.tap("main.suggestion.2")
        guard w.ready("page.title", timeout: 15) != nil else { return }
        w.backToMain()
        floats(w, "after a conversation")
        w.snap("dust-back")
        _ = w.row("codex:cust")
        w.drag(from: w.at(0.93, 0.5), dx: -w.app.frame.width * 0.68)
        _ = w.hittable(w.element("main.box"), "the main page after the list")
        floats(w, "after the list")
    }

    @MainActor private func floats(_ w: Walk, _ when: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let stir = w.stir()
        print("The dust \(when): \(stir)")
        XCTAssertGreaterThan(stir, 0.0005, "The dust stands still \(when)")
    }

    // MARK: Other looks

    @MainActor private func looks(_ variant: String) {
        let w = launch(variant, unhurried: true)
        w.tapStop("main.effort", 4, of: 7)
        w.snap("main")
        w.tap("main.box")
        w.onTheKeyboard("in this look")
        w.snap("panel-keyboard")
        w.closePanel()
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.snap("models")
        w.pickModel("Standard", open: true)
        w.snap("panel")
        w.closePanel()
        w.openList()
        _ = w.ready("directory.recent.claude:trip")
        w.snap("list")
        if w.element("directory.usage").exists {
            w.tap("directory.usage")
            _ = w.ready("directory.usage.panel")
            w.settle()
            w.snap("list-usage")
            w.tap("directory.usage")
        }
        w.tap("directory.filter")
        w.tap("directory.source.codex")
        w.snap("filter-codex")
        w.tap("directory.recent.codex:cust")
        _ = w.ready("page.title", timeout: 15)
        w.snap("page")
    }

    @MainActor func testDark() { looks("dark") }

    @MainActor func testEnglish() {
        let w = launch("en", unhurried: true)
        w.snap("main")
        w.tap("main.box")
        w.onTheKeyboard("in English")
        w.snap("panel")
        w.closePanel()
        w.openList()
        _ = w.ready("directory.recent.claude:trip")
        w.snap("list")
    }

    @MainActor func testLargestText() {
        let w = launch("large", unhurried: true)
        w.snap("main")
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.snap("models")
        w.pickModel("Standard", open: true)
        w.snap("panel")
        w.closePanel()
        w.tap("main.box")
        w.onTheKeyboard("with the largest text")
        w.snap("panel-keyboard")
        w.app.terminate()
        let list = launch("large", unhurried: true, family: true)
        list.openList()
        _ = list.ready("directory.recent.claude:trip")
        list.snap("list")
    }

    @MainActor func testLandscape() {
        let w = launch("landscape", unhurried: true)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.2)
        w.snap("main")
        _ = w.hittable(w.element("main.box"), "the box, lying down")
        _ = w.hittable(w.element("main.effort"), "the bar, lying down")
        w.tap("main.box")
        w.onTheKeyboard("lying down")
        w.snap("panel-keyboard")
        w.closePanel()
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.pickModel("Standard", open: true)
        w.snap("panel")
        let bar = w.element("new.effort").frame, send = w.element("new.send").frame
        XCTAssertTrue(bar.height > 20 && bar.maxY <= send.minY + 1, "Lying down, the gold bar is under the buttons: \(bar), \(send)")
        w.closePanel()
        _ = w.hittable(w.element("main.box"), "the box after the panel, lying down")
    }

    @MainActor func testPad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires an iPad")
        let w = launch("pad", unhurried: true, family: true)
        Thread.sleep(forTimeInterval: 1)
        w.snap("columns")
        for id in ["directory.recent.claude:trip", "main.box", "main.model"] { _ = w.ready(id) }
        w.tapStop("main.effort", 4, of: 7)
        w.shows("main", "Standard", "最高", "On an iPad")
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.snap("models")
        w.pickModel("Mini", open: true)
        w.shows("new", "Mini", "中", "On an iPad")
        w.snap("panel")
    }
}
