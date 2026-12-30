import UIKit
import XCTest

/// The system keys, and 语音提问 with its small black capsule and its card on the island (12-29). A walk presses them with a signal to the
/// app ([Walk.key]), which goes on from there as after a press on the Action button.
final class KeyTour: WalkCase {
    private let spoken = "查一下周六上午去苏州的高铁"

    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// Opens a conversation from the list; its title.
    @MainActor @discardableResult private func page(_ key: String, _ w: Walk) -> String {
        w.tapElement(w.row(key), key)
        guard let head = w.ready("page.title", timeout: 15) else { return "" }
        Thread.sleep(forTimeInterval: 0.8)
        return head.label
    }

    /// Presses 语音提问 and lets it hear something.
    @MainActor private func speak(_ w: Walk) -> Bool {
        w.key("voice")
        guard w.ready("voice.listening", timeout: 15) != nil else { return false }
        Thread.sleep(forTimeInterval: 1.6)
        return true
    }

    /// The words stand on the capsule: the same key sends them at once.
    @MainActor private func send(_ w: Walk, _ name: String? = nil) {
        guard let said = w.ready("voice.words", timeout: 20) else { return }
        XCTAssertTrue(said.label.contains(spoken), said.label)
        if let name {
            w.settle()
            w.snap(name)
        }
        w.key("voice")
        _ = w.wait(w.element("voice.sent"), "voice.sent", timeout: 20)
    }

    // MARK: 语音提问 in the app

    /// One press to speak, the next to stop; the words stand there and then go out. The page that is read does not change.
    @MainActor func testVoiceLeavesThePageAlone() {
        let w = launch(voice: spoken, unhurried: true)
        let title = page("claude:paper", w)
        guard speak(w) else { return }
        w.snap("voice-page")
        // The page is as much at hand as before, and the capsule never takes the keyboard.
        w.tap("page.bar.text")
        w.type("Draft-29", in: w.labelled("输入消息"))
        XCTAssertTrue(w.element("voice.listening").exists, "Writing on the page stopped the recording")
        w.snap("voice-writing")
        w.key("voice")
        send(w, "voice-words")
        w.snap("voice-sent")
        w.gone("voice.capsule", "The capsule stayed")
        XCTAssertEqual(w.element("page.title").label, title)
        let draft = w.app.descendants(matching: .any).matching(NSPredicate(format: "value == %@ OR label == %@", "Draft-29", "Draft-29")).firstMatch
        XCTAssertTrue(draft.exists, "The draft of the page is gone")
        w.tap("page.directory")
        _ = w.wait(w.words("苏州"), "the new conversation in the list", timeout: 15)
        w.snap("voice-list")
    }

    /// Nobody touches it: after the ring it goes out by itself. A tap on ✓ leads to the new conversation.
    @MainActor func testVoiceGoesOutByItself() {
        let w = launch(voice: spoken, unhurried: true)
        guard speak(w) else { return }
        w.snap("voice-main")
        w.tap("voice.send")
        _ = w.ready("voice.words", timeout: 20)
        let sent = w.element("voice.sent")
        guard w.wait(sent, "voice.sent", timeout: 30) else { return }
        // By its place: before the tester has looked at it a second time it has gone.
        w.point(w.app.frame.midX, 84).tap()
        guard let head = w.ready("page.title", timeout: 20) else { return }
        w.settle()
        XCTAssertTrue(w.words("苏州").exists || head.label.contains("苏州"), head.label)
        w.snap("voice-followed")
    }

    /// A tap on the words stops the ring: they go into the draft of a new conversation. ✕ throws them away.
    @MainActor func testWordsCanBeChanged() {
        let w = launch(voice: spoken, unhurried: true, countdown: 60)
        guard speak(w) else { return }
        w.key("voice")
        w.tap("voice.words")
        _ = w.ready("new.source.codex", timeout: 20)
        w.onTheKeyboard("after a tap on the words")
        w.gone("voice.capsule", "The capsule stayed over the panel")
        let field = w.labelled("首条消息")
        XCTAssertTrue((field.value as? String)?.contains(spoken) == true, "The panel holds “\(field.value ?? "")”")
        w.snap("voice-changed")
        w.closePanel()
        guard speak(w) else { return }
        w.tap("voice.cancel")
        w.gone("voice.capsule", "✕ did not take it away")
        guard speak(w) else { return }
        w.key("voice")
        _ = w.ready("voice.words", timeout: 20)
        // For a moment what the capsule has grown by still belongs to the page below.
        Thread.sleep(forTimeInterval: 1.2)
        w.tap("voice.cancel")
        w.gone("voice.capsule", "✕ did not take the words away")
        w.stillMain("✕")
        guard let box = w.ready("main.box") else { return }
        XCTAssertEqual(box.label.components(separatedBy: spoken).count, 2, "The draft holds the words not once: \(box.label)")
    }

    /// Over the panel with its keyboard, over the settings: what lies below stays as it is.
    @MainActor func testVoiceOverSheets() {
        let w = launch(voice: spoken, unhurried: true)
        w.tap("main.box")
        w.onTheKeyboard("in the panel")
        let field = w.labelled("首条消息")
        w.type("Draft-30", in: field)
        guard speak(w) else { return }
        w.snap("voice-panel")
        w.app.typeText("x")
        w.key("voice")
        send(w, "voice-panel-words")
        w.gone("voice.capsule", "The capsule stayed over the panel")
        XCTAssertTrue((field.value as? String)?.contains("Draft-30x") == true, "The panel holds “\(field.value ?? "")”")
        XCTAssertFalse((field.value as? String)?.contains(spoken) == true, "The spoken words are in the draft of the panel too")
        w.closePanel()
        settings(w)
        guard speak(w) else { return }
        w.snap("voice-settings")
        w.tap("voice.cancel")
        XCTAssertTrue(w.app.navigationBars["设置"].firstMatch.exists, "The settings went away")
    }

    // MARK: Behind another app

    /// The home screen, the island held down, its gold button, and the lock screen.
    @MainActor func testVoiceIsland() {
        let w = launch(voice: spoken, unhurried: true)
        guard speak(w) else { return }
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 5)
        w.snap("voice-island")
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 33))
        // The card speaks the phone's language, whatever the app was told.
        let send = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["说完了，发送", "Send"])).firstMatch
        // Once in a while a simulated phone does not answer the first hold (12-30).
        for _ in 1...3 where !send.exists {
            island.press(forDuration: 1.3)
            Thread.sleep(forTimeInterval: 1)
        }
        w.snap("voice-island-open")
        if w.wait(send, "the gold button of the card") { send.tap() }
        Thread.sleep(forTimeInterval: 1.2)
        w.snap("voice-island-sending")
        // Simulators from iOS 26.4 on run no button of a card, just as they refuse the keys in Shortcuts (KeyIntents). Before that a tired
        // one takes up to half a minute (12-30).
        if #unavailable(iOS 26.4) { _ = send.waitForNonExistence(timeout: 40) } else { Thread.sleep(forTimeInterval: 1.5) }
        w.snap("voice-island-after")
        w.app.activate()
        _ = w.ready("home", timeout: 15)
        if w.element("voice.listening").exists {
            if #unavailable(iOS 26.4) {
                w.gone("voice.listening", "The gold button of the card did nothing", timeout: 20)
            } else {
                w.tap("voice.send")
            }
        }
        // With the words in it the capsule lies over the way to the list.
        w.gone("voice.capsule", "The question did not go out", timeout: 30)
        w.tap("home.directory")
        _ = w.wait(w.words("苏州"), "the conversation begun behind", timeout: 15)
        w.snap("voice-island-list")
    }

    /// The card as the lock screen has it, with the question the system asks the first time: it comes down with the notifications, and
    /// no picture can be taken of a phone that is locked.
    @MainActor func testVoiceCard() {
        let w = launch(voice: spoken, unhurried: true)
        guard speak(w) else { return }
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.002))
        top.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)))
        Thread.sleep(forTimeInterval: 2)
        w.snap("voice-card-question")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["始终允许", "总是允许", "允许", "Always Allow", "Allow"])).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("voice-card")
        w.app.activate()
        _ = w.ready("voice.capsule", timeout: 15)
        w.snap("voice-back")
        w.tap("voice.cancel")
    }

    // MARK: The other keys

    @MainActor private func settings(_ w: Walk) {
        if !w.listStands { w.openList() }
        w.tap("directory.settings")
        w.tap("home.settings.full")
        _ = w.wait(w.app.navigationBars["设置"].firstMatch, "the settings", timeout: 15)
        w.settle()
    }

    /// What only lies on top goes away for a key, and comes up again later.
    @MainActor func testKeysPutPagesAway() {
        let w = launch(voice: spoken, unhurried: true)
        settings(w)
        w.key("newChat")
        _ = w.ready("new.source.codex", timeout: 20)
        w.onTheKeyboard("in the panel a key opened")
        XCTAssertFalse(w.app.navigationBars["设置"].firstMatch.exists, "The settings stayed")
        w.snap("key-new")
        // While it listens nothing else happens; its own capsule says so.
        guard speak(w) else { return }
        w.key("running")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(w.element("quickTask.codex:cust").exists, "A key cut off the recording")
        XCTAssertTrue(w.element("voice.listening").exists, "A key ended the recording")
        w.tap("voice.cancel")
        w.closePanel()
        w.stillMain("A key pressed during the recording")
    }

    /// 待处理 and 进行中, from the settings, one after the other, and a conversation out of them.
    @MainActor func testListKeys() {
        let w = launch(voice: spoken, unhurried: true)
        settings(w)
        w.key("pending")
        _ = w.ready("quickTask.claude:trip", timeout: 20)
        _ = w.ready("quickTask.deepseek:gift")
        XCTAssertFalse(w.app.navigationBars["设置"].firstMatch.exists, "The settings stayed under the list")
        w.snap("key-pending")
        w.key("running")
        _ = w.ready("quickTask.codex:cust", timeout: 20)
        XCTAssertFalse(w.element("quickTask.claude:trip").exists, "Both lists at once")
        w.snap("key-running")
        w.tap("quickTask.codex:cust")
        guard let head = w.ready("page.title", timeout: 20) else { return }
        XCTAssertTrue(head.label.contains("客户表"), head.label)
        w.gone("quickTask.codex:cust", "The list stayed over the conversation")
    }

    /// 继续对话 from the main page, from under a window and from a conversation; 打开遥应 changes nothing.
    @MainActor func testResume() {
        let w = launch(voice: spoken, unhurried: true)
        let title = page("claude:trip", w)
        w.backToMain()
        w.key("resume")
        guard let head = w.ready("page.title", timeout: 20) else { return }
        XCTAssertEqual(head.label, title)
        w.settle()
        w.key("resume")
        w.key("open")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(head.label, title)
        w.tap("page.window")
        _ = w.ready("page.details.open")
        w.key("newChat")
        _ = w.ready("new.source.codex", timeout: 20)
        w.onTheKeyboard("in the panel, from a conversation")
        w.snap("key-new-from-page")
        w.key("resume")
        _ = w.ready("page.title", timeout: 20)
        w.gone("new.source.codex", "The panel stayed over the conversation")
        w.noKeyboard("继续对话")
        w.snap("key-resume")
    }

    /// 发图提问 goes into the photos at once; a page of the system is not cut off; back out of it, the keyboard is there.
    @MainActor func testPictureKeys() {
        let w = launch(voice: spoken, unhurried: true)
        w.key("photos")
        _ = w.ready("new.source.codex", timeout: 20)
        // Not the bar at the top of the panel itself.
        let exits = w.app.buttons.matching(NSPredicate(format: "label IN %@ AND identifier != %@", ["取消", "Cancel", "关闭", "Close"], "new.close"))
        guard w.wait(exits.firstMatch, "the photos", timeout: 25) else { return }
        Thread.sleep(forTimeInterval: 4)
        w.snap("key-photos")
        w.key("resume")
        _ = w.wait(w.element("voice.hint"), "why nothing happens", timeout: 12)
        w.snap("key-refused")
        let seen = exits.allElementsBoundByIndex.filter { !$0.frame.isEmpty && w.app.frame.intersects($0.frame) }
        guard let exit = seen.first(where: { $0.isHittable }) ?? seen.first else { return XCTFail("No way out of the photos") }
        exit.tap()
        w.onTheKeyboard("after the photos")
        XCTAssertTrue(w.element("new.source.codex").exists, "The panel went away with the photos")
        w.snap("key-photos-after")
        // A simulator has no camera, and the panel says so.
        w.key("camera")
        _ = w.wait(w.words("没有可用的相机"), "that there is no camera", timeout: 15)
        w.snap("key-camera")
    }

    // MARK: Other looks

    @MainActor private func looks(_ variant: String) {
        let w = launch(variant, voice: variant == "en" ? "Find a Saturday morning train to Suzhou" : spoken, unhurried: true)
        w.tapElement(w.row("claude:paper"), "thesis")
        _ = w.ready("page.title", timeout: 15)
        Thread.sleep(forTimeInterval: 0.8)
        guard speak(w) else { return }
        w.snap("voice-page")
        w.key("voice")
        _ = w.ready("voice.words", timeout: 20)
        w.settle()
        w.snap("voice-words")
        w.key("voice")
        _ = w.wait(w.element("voice.sent"), "voice.sent", timeout: 20)
        w.snap("voice-sent")
        w.gone("voice.capsule", "The capsule stayed")
        w.key("running")
        _ = w.ready("quickTask.codex:cust", timeout: 20)
        w.settle()
        w.snap("key-running")
    }

    @MainActor func testVoiceDark() { looks("dark") }
    @MainActor func testVoiceEnglish() { looks("en") }
    @MainActor func testVoiceLargeText() { looks("large") }

    /// How to put a key on the Action button, Control Center and the lock screen.
    @MainActor func testHelp() {
        let w = launch(unhurried: true)
        settings(w)
        let link = w.app.buttons["系统快捷操作"].firstMatch
        for _ in 0..<6 where !w.inList(link) { w.drag(from: w.at(0.5, 0.75), dy: -300) }
        w.tapElement(link, "系统快捷操作")
        _ = w.wait(w.app.navigationBars["系统快捷操作"].firstMatch, "the page about the keys")
        w.settle()
        w.snap("key-help")
        w.drag(from: w.at(0.5, 0.8), dy: -420)
        w.snap("key-help-end")
    }

    @MainActor func testVoiceLandscape() {
        let w = launch("landscape", voice: spoken, unhurried: true)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.2)
        guard speak(w) else { return }
        w.snap("voice-main")
        inSight(w, "lying down")
        // Turned while it listens, and back again.
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.5)
        inSight(w, "standing again")
        w.snap("voice-turned")
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval: 1.5)
        inSight(w, "on the other side")
        w.tap("voice.cancel")
        w.gone("voice.capsule", "✕ did not take it away")
    }

    /// The capsule stands at the top of the page and in its middle.
    @MainActor private func inSight(_ w: Walk, _ what: String) {
        guard let capsule = w.ready("voice.capsule") else { return }
        let page = w.app.frame, place = capsule.frame
        print("CAPSULE \(what): \(place) in \(page)")
        if !page.contains(place) || abs(place.midX - page.midX) > 3 || place.minY > 100 { XCTFail("\(what), the capsule is at \(place) of \(page)") }
    }

    @MainActor func testVoicePad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires an iPad")
        let w = launch("pad", voice: spoken, unhurried: true)
        Thread.sleep(forTimeInterval: 1)
        guard speak(w) else { return }
        w.snap("voice-pad")
        w.key("voice")
        send(w, "voice-pad-words")
        w.key("pending")
        _ = w.ready("quickTask.claude:trip", timeout: 20)
        w.settle()
        w.snap("key-pad-pending")
    }
}
