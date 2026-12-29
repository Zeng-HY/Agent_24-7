import XCTest

/// The page in the system's share sheet (12-29): files handed over the way 语音备忘录 does it, and a conversation begun about them without
/// leaving the other app. The app itself stands in for that one (ShareWalk): the page speaks its language and has its look. The system's own
/// sheet speaks the phone's, so nothing here is looked for by its words.
final class ShareTour: WalkCase {
    /// To the home screen and back: only what the app leaves behind then is known to the page.
    @MainActor private func leave(_ w: Walk) {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        w.app.activate()
        _ = w.ready("home", timeout: 20)
        w.settle()
    }

    /// The system's sheet, and 遥应 in it: on a new phone maybe only behind 更多.
    @MainActor private func open(_ w: Walk, _ name: String? = nil) -> Bool {
        w.key("share")
        func find(_ words: [String], _ seconds: TimeInterval) -> XCUIElement? {
            let all = w.app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", words))
            let end = Date(timeIntervalSinceNow: seconds)
            repeat {
                if let one = all.allElementsBoundByIndex.last(where: { $0.exists && $0.isHittable }) { return one }
                Thread.sleep(forTimeInterval: 0.5)
            } while Date() < end
            return nil
        }
        var ours = find(["遥应", "Teleply"], 20)
        if let name { w.snap(name) }
        if ours == nil, let more = find(["更多", "More"], 5) {
            more.tap()
            ours = find(["遥应", "Teleply"], 12)
        }
        guard let ours else {
            XCTFail("遥应 is not in the share sheet")
            print(w.app.debugDescription.prefix(30_000))
            return false
        }
        ours.tap()
        guard w.element("share.close").waitForExistence(timeout: 40) else {
            XCTFail("The page did not come up")
            print(w.app.debugDescription.prefix(30_000))
            return false
        }
        return true
    }

    /// All [count] files stand on the page, went up to the computer, and every one of them could be read.
    @MainActor private func came(_ w: Walk, _ count: Int, _ seconds: TimeInterval = 60) {
        _ = w.ready("share.item.\(count - 1)", timeout: 30)
        let rising = w.app.staticTexts.matching(NSPredicate(format: "label IN %@", ["上传中", "Uploading"])).firstMatch
        let end = Date(timeIntervalSinceNow: seconds)
        var calm = 0
        while calm < 2, Date() < end {
            calm = rising.exists ? 0 : calm + 1
            Thread.sleep(forTimeInterval: 1)
        }
        if calm < 2 { XCTFail("The files are still on their way") }
        for words in ["读不出来", "Can’t be read"] where w.words(words).exists { XCTFail("A file could not be read") }
    }

    @MainActor func testRecordingsBecomeAConversation() { recordings("light") }
    @MainActor func testDark() { recordings("dark") }
    @MainActor func testEnglish() { recordings("en") }

    /// Three recordings: one is taken out again, the rest go with words, another folder and another level.
    @MainActor private func recordings(_ look: String) {
        let w = launch(look, share: 3)
        leave(w)
        guard open(w, "share-sheet") else { return }
        _ = w.ready("new.effort", timeout: 20)
        came(w, 3)
        w.snap("share-page")
        w.tapElement(w.element("share.item.1").buttons.firstMatch, "the ✕ of the second recording")
        w.gone("share.item.1", "The second recording stayed")
        w.type("Draft-31", in: w.element("share.words"))
        w.snap("share-words")
        w.tap("new.project")
        _ = w.ready("folder.card")
        w.snap("share-folders")
        w.tap("folder.veil")
        w.gone("folder.card", "The card stayed")
        w.tapStop("new.effort", 2, of: 4)
        w.snap("share-level")
        w.tap("new.model")
        w.snap("share-models")
        // Beside the table, between the two buttons above.
        w.at(0.5, 0.12).tap()
        w.settle()
        w.tap("new.send")
        w.snap("share-sending")
        w.gone("new.send", "The page did not close after sending", timeout: 40)
        w.settle()
        w.snap("share-after")
    }

    @MainActor func testWaysConfig() { ways("config") }
    @MainActor func testWaysItems() { ways("items") }

    @MainActor private func ways(_ set: String) {
        let w = launch(share: 8, ways: set)
        leave(w)
        guard open(w) else { return }
        Thread.sleep(forTimeInterval: 40)
        w.snap("ways-" + set)
        w.tap("share.close")
        Thread.sleep(forTimeInterval: 2)
    }

    /// Files come in whatever way the other app hands them over. Words and files go along to another assistant.
    @MainActor func testAnotherAssistant() {
        let w = launch(share: 3, mixed: true)
        leave(w)
        guard open(w) else { return }
        came(w, 3)
        w.snap("share-mixed")
        w.type("Draft-32", in: w.element("share.words"))
        for source in ["claude", "deepseek", "antigravity"] {
            w.tap("new.source." + source)
            Thread.sleep(forTimeInterval: 2)
            XCTAssertTrue((w.element("share.words").value as? String)?.contains("Draft-32") == true, "The words are gone at " + source)
            for item in 0..<3 { XCTAssertTrue(w.element("share.item.\(item)").exists, "Recording \(item) is gone at " + source) }
            w.snap("share-" + source)
        }
        w.tap("share.close")
        w.gone("share.words", "✕ did not close the page")
    }

    /// Before the app was ever left the page knows nothing: it keeps the files. Afterwards 存到遥应 is there too.
    @MainActor func testKeptForLater() {
        let w = launch(share: 2)
        guard open(w) else { return }
        _ = w.ready("share.line", timeout: 20)
        Thread.sleep(forTimeInterval: 2)
        w.snap("share-unknown")
        w.tap("share.keep")
        w.gone("share.keep", "The page did not close after 存到遥应", timeout: 20)
        leave(w)
        guard open(w) else { return }
        _ = w.ready("new.send", timeout: 20)
        w.tap("share.keep")
        w.snap("share-kept")
        w.gone("share.keep", "The page did not close after 存到遥应", timeout: 20)
    }

    /// The largest photos do not cost the page its life.
    @MainActor func testPictures() {
        let w = launch(share: 4, pictures: true)
        leave(w)
        guard open(w) else { return }
        came(w, 4, 90)
        w.snap("share-pictures")
        guard w.ready("new.send") != nil else { return }
        w.tap("new.send")
        w.gone("new.send", "The page did not close after sending", timeout: 60)
    }
}
