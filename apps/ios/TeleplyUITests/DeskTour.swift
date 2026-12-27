import UIKit
import XCTest

/// Keep the rest of a tour useful when one control is missing. Only the login, system menus and existing composer
/// use their visible labels. The first page and the conversation use the names in design §10.
final class DeskTour: XCTestCase {
    @MainActor private func launch(_ variant: String = "light", voice: String? = nil) -> Walk {
        continueAfterFailure = true
        let app = XCUIApplication()
        let english = variant == "en"
        var arguments = ["-TeleplyDemo", "-TeleplyAppearance", variant == "dark" ? "dark" : "light",
                         "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN",
                         "-teleply.home.sort", "state"]
        if let voice { arguments += ["-TeleplyFakeVoice", voice] }
        if variant == "large" { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launchArguments = arguments
        app.launch()
        let walk = Walk(self, app, variant)
        walk.tapLabel(english ? "Open Sample" : "进入示例")
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", english ? "Home PC" : "家里的电脑")).firstMatch
        if computer.waitForExistence(timeout: 2) { walk.tapElement(computer, "computer") }
        _ = walk.ready("home")
        _ = walk.ready("home.thing.obj:paper")
        walk.settle()
        return walk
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
        w.tapLabel("撤回")
        _ = w.ready("home.thing.deepseek:rent")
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
        _ = w.ready("say.line", timeout: 2)
        w.snap("hold-countdown")
        w.tap("say.change")
        _ = w.ready("home.field")
        w.snap("hold-edit")

        let hand = launch(voice: "第四天早上改成十点再出门")
        hand.trip()
        hand.dragToAssistant()
        _ = hand.ready("say.line", timeout: 2)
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
        _ = w.ready("say.line", timeout: 2)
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
        // The title panel covers at most the top sixty percent of the window.
        if w.wait(w.app, "window") {
            w.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.83)).tap()
            w.settle()
        }
        _ = w.ready("page.made.0")
        w.snap("page-card")
        w.tap("page.made.0")
        if !w.element("page.bar").waitForNonExistence(timeout: 4) { XCTFail("File did not open") }
        Thread.sleep(forTimeInterval: 1)
        w.snap("page-file")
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

    @MainActor func testPad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires a two-column iPad")
        let w = launch("pad", voice: "第四天早上改成十点再出门")
        w.snap("pad-columns")
        w.tap("home.thing.obj:paper")
        _ = w.ready("page.title")
        w.snap("pad-reading")
        w.pressAndSnap("home.thing.deepseek:rent", "pad-hold")
        _ = w.ready("say.line", timeout: 2)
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

    func settle() { Thread.sleep(forTimeInterval: 0.45) }

    func wait(_ target: XCUIElement, _ name: String, timeout: TimeInterval = 5) -> Bool {
        guard target.waitForExistence(timeout: timeout) else {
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
        guard target.wait(for: \.isHittable, toEqual: true, timeout: 3) else {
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

    func putAway(shots: Bool = true) {
        let row = element("home.thing.deepseek:rent")
        guard hittable(row, "lease") else { return }
        let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let to = row.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.25)
        settle()
        if shots { snap("home-swipe") }
        tapLabel("收起来")
        _ = wait(app.buttons["撤回"].firstMatch, "Take Back", timeout: 2)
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

    private func duringHold(_ page: String, duration: TimeInterval, delay: TimeInterval) {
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
