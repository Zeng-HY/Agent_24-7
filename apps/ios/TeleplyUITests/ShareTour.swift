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
        return choose(w, name)
    }

    /// Whatever bears one of these words and can be reached.
    @MainActor private func find(_ w: Walk, _ words: [String], _ seconds: TimeInterval) -> XCUIElement? {
        let all = w.app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", words))
        let end = Date(timeIntervalSinceNow: seconds)
        // To ask whether something can be reached while it is not yet in its place is a failure of its own.
        func stands(_ place: CGRect) -> Bool {
            place.width > 1 && place.height > 1 && w.app.frame.contains(CGPoint(x: place.midX, y: place.midY))
        }
        repeat {
            if let one = all.allElementsBoundByIndex.last(where: { $0.exists && stands($0.frame) && $0.isHittable }) { return one }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < end
        return nil
    }

    @MainActor private func choose(_ w: Walk, _ name: String? = nil) -> Bool {
        var ours = find(w, ["遥应", "Teleply"], 20)
        if let name { w.snap(name) }
        if ours == nil, let more = find(w, ["更多", "More"], 5) {
            more.tap()
            ours = find(w, ["遥应", "Teleply"], 12)
        }
        guard let ours else {
            XCTFail("遥应 is not in the share sheet")
            print(w.app.debugDescription.prefix(30_000))
            return false
        }
        ours.tap()
        // On a tired machine the system needed two minutes to start the page (12-30).
        guard w.element("share.close").waitForExistence(timeout: 180) else {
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

    /// The files stand under the words and not on them, however little height the keyboard leaves.
    @MainActor private func apart(_ w: Walk, _ what: String) {
        let words = w.element("share.words").frame, file = w.element("share.item.0").frame
        XCTAssertTrue(words.height > 20 && file.minY >= words.maxY - 1, "\(what): the files stand on the words, \(file) on \(words)")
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
        apart(w, "With the keyboard up")
        w.tap("new.project")
        _ = w.ready("folder.card")
        w.snap("share-folders")
        w.tap("folder.veil")
        w.gone("folder.card", "The card stayed")
        w.tapStop("new.effort", 2, of: 4)
        w.snap("share-level")
        w.tap("new.model")
        // The tester does not wait for what moves in here. The first row of the table says that it is open.
        let first = w.app.buttons.matching(NSPredicate(format: "label IN %@", ["自动", "Auto"])).firstMatch
        if !first.waitForExistence(timeout: 20) { XCTFail("The table of models did not open") }
        Thread.sleep(forTimeInterval: 1)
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
            apart(w, source)
        }
        // In the largest type the last row reaches under the gold arrow while the keyboard is up, and a tap there would send. It is pulled up.
        if let rail = w.ready("new.permission")?.frame, rail.maxY > w.element("new.send").frame.minY,
           w.element("new.send").frame.intersects(rail) {
            let file = w.element("share.item.0").frame
            w.drag(from: w.point(w.app.frame.midX, file.maxY + 14), dy: -120)
        }
        // The dangerous permission wants a second tap on the very same place: with the keyboard up, too, nothing moves away under the finger.
        if let rail = w.ready("new.permission")?.frame {
            XCTAssertFalse(rail.intersects(w.element("new.send").frame), "The permission cannot be pulled out from under the arrow")
            let risky = w.point(rail.maxX - 15, rail.midY)
            risky.tap()
            if let sure = w.brief("new.permission.confirm") {
                XCTAssertEqual(sure.midY, rail.midY, accuracy: 9, "The question moved the rail away from the finger")
                w.snap("share-permission")
            }
            Thread.sleep(forTimeInterval: 4)
            w.gone("new.permission.confirm", "The question stayed")
            // The question stands for four seconds, and on a tired machine two taps of the tester are seven apart (12-30): every other time
            // both come in one go.
            for turn in 0..<4 where !w.labelled("权限：全自动").exists {
                if turn % 2 == 0 {
                    risky.tap()
                    risky.tap()
                } else {
                    risky.doubleTap()
                }
                Thread.sleep(forTimeInterval: 1)
            }
            XCTAssertTrue(w.labelled("权限：全自动").exists, "The second tap did not settle it")
        }
        // Long words push no row under the arrow either.
        w.tapElement(w.element("share.words"), "the words")
        for line in 3...6 {
            w.element("share.words").typeText("\nDraft-3\(line)")
            w.settle()
            apart(w, "\(line - 1) lines")
            w.inSight("\(line - 1) lines")
        }
        w.snap("share-lines")
        w.tap("new.source.codex")
        w.settle()
        w.inSight("five lines at codex")
        w.snap("share-lines-codex")
        w.tap("share.close")
        w.gone("share.words", "✕ did not close the page")
    }

    /// Some apps hand over no file but where it lies, and call that a recording. The recording has to come, not the line about it: what came,
    /// and how large it is, stands in share-notes.txt.
    @MainActor func testAddressesOfRecordings() {
        for said in [false, true] {
            let w = launch(share: 4, mixed: !said, said: said)
            leave(w)
            guard open(w) else { return }
            came(w, 4)
            w.snap(said ? "share-said" : "share-addresses")
            for item in 0..<4 {
                let tile = w.element("share.item.\(item)")
                let words = tile.label + tile.descendants(matching: .any).allElementsBoundByIndex.map(\.label).joined(separator: " ")
                XCTAssertTrue(words.contains("录音 \(item + 1)"), "Recording \(item + 1) is called \(words)")
            }
            w.tap("share.close")
            w.gone("share.words", "✕ did not close the page")
        }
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

    /// With the keyboard up, or with words in it, a pull takes the keyboard away and not the page.
    @MainActor func testPulledDown() {
        let w = launch(share: 2)
        leave(w)
        guard open(w) else { return }
        _ = w.ready("new.send", timeout: 20)
        for written in [false, true] {
            w.tap("share.words")
            if !w.app.keyboards.firstMatch.waitForExistence(timeout: 15) { XCTFail("No keyboard") }
            if written { w.element("share.words").typeText("Draft-33") }
            pull(w)
            Thread.sleep(forTimeInterval: 3)
            guard w.element("share.words").exists else {
                return XCTFail(written ? "A pull took the page away, and its words" : "A pull took the page away together with the keyboard")
            }
            w.snap(written ? "share-pulled-words" : "share-pulled")
        }
        w.tap("share.close")
        w.gone("share.words", "✕ did not close the page")
    }

    /// Lying down there is hardly any height over the keyboard: what is being written has to be seen all the same.
    @MainActor func testLyingDown() {
        let w = launch(share: 2)
        leave(w)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        Thread.sleep(forTimeInterval: 3)
        guard open(w) else { return }
        _ = w.ready("new.send", timeout: 20)
        w.snap("share-lying")
        let bar = w.element("new.effort").frame, send = w.element("new.send").frame
        XCTAssertTrue(bar.height > 20 && bar.midY < send.minY, "The gold bar lies under the buttons: \(bar), \(send)")
        w.type("Draft-35", in: w.element("share.words"))
        Thread.sleep(forTimeInterval: 1)
        w.snap("share-lying-words")
        let words = w.element("share.words").frame
        let head = w.element("share.close").frame.maxY, foot = w.element("new.send").frame.minY
        XCTAssertTrue(words.midY > head && words.midY < foot, "The words lie under something: \(words), \(head)–\(foot)")
        w.tap("share.close")
        w.gone("share.words", "✕ did not close the page")
    }

    /// Quickly from the free room under the files to the lower edge.
    @MainActor private func pull(_ w: Walk) {
        guard let file = w.ready("share.item.0")?.frame else { return }
        w.point(w.app.frame.midX, file.maxY + 14).press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.97))
    }

    /// For the eye, ten times as slow (MotionTour): how the page comes, what opens in it, and how it goes.
    @MainActor func testFilm() {
        let w = launch(unhurried: true, folders: true, share: 2)
        leave(w)
        w.key("share")
        guard let ours = find(w, ["遥应", "Teleply"], 30)?.frame else { return XCTFail("遥应 is not in the share sheet") }
        w.slow(true)
        defer { w.slow(false) }
        w.film("page in the share sheet", 14) { w.point(ours.midX, ours.midY).tap() }
        w.film("its folders open") { w.touch("new.project") }
        w.film("its folder chosen") { w.touch("folder:家里") }
        w.film("its models open") { w.touch("new.model") }
        w.film("its models close") { w.at(0.5, 0.12).tap() }
        w.film("its other assistant") { w.touch("new.source.claude") }
        w.film("its file taken out") {
            guard let away = w.ready("share.item.1")?.buttons.firstMatch.frame else { return }
            w.point(away.midX, away.midY).tap()
        }
        // Whatever takes the keyboard away or brings it back: the rows near the thumb go with it.
        w.film("its keyboard", 9) { w.touch("share.words") }
        w.film("its folders over the keyboard", 8) { w.touch("new.project") }
        w.film("its keyboard back again", 8) { w.touch("folder.veil") }
        w.film("its keyboard pulled down", 9) { pull(w) }
        w.film("its keyboard once more", 9) { w.touch("share.words") }
        w.film("its message goes out", 14) { w.touch("new.send") }
    }

    /// For the eye, and as fast as it really is: how the page goes away.
    @MainActor func testFilmGoing() {
        let w = launch(unhurried: true, share: 2)
        leave(w)
        let ways: [(name: String, writes: Bool, button: String)] = [
            ("sent with words", true, "new.send"), ("sent without words", false, "new.send"), ("kept", false, "share.keep"),
            ("closed over the keyboard", true, "share.close"), ("closed", false, "share.close")
        ]
        for way in ways {
            guard open(w) else { return }
            came(w, 2)
            if way.writes { w.type("Draft-36", in: w.element("share.words")) }
            Thread.sleep(forTimeInterval: 1)
            w.film(way.name, 5) { w.touch(way.button) }
            w.gone("share.close", "The page did not close: " + way.name, timeout: 30)
        }
    }

    // MARK: Out of the phone's own apps

    /// The sample has been opened and left. Then one of the phone's own apps comes up, past its words of welcome.
    @MainActor private func other(_ bundle: String) -> Walk {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launch()
        let w = Walk(self, app, "light")
        for _ in 0..<5 {
            guard let on = find(w, ["继续", "Continue", "以后", "Not Now", "稍后再说", "好", "OK", "允许", "Allow"], 7) else { break }
            on.tap()
            Thread.sleep(forTimeInterval: 2)
        }
        return w
    }

    @MainActor private func tapped(_ w: Walk, _ words: [String], _ seconds: TimeInterval = 15) -> Bool {
        guard let one = find(w, words, seconds) else {
            XCTFail("Missing \(words)")
            print(w.app.debugDescription.prefix(40_000))
            return false
        }
        one.tap()
        Thread.sleep(forTimeInterval: 1.5)
        return true
    }

    /// Two pictures out of 照片.
    @MainActor func testOutOfPhotos() {
        leave(launch())
        let w = other("com.apple.mobileslideshow")
        w.snap("photos-1")
        guard tapped(w, ["选择", "Select"], 30) else { return }
        let pictures = w.app.images.matching(identifier: "PXGGridLayout-Info")
        guard pictures.element(boundBy: 1).waitForExistence(timeout: 20) else {
            print(w.app.debugDescription.prefix(40_000))
            return XCTFail("No pictures")
        }
        for at in 0..<2 {
            // By their place: the tester says of every picture in this grid that it cannot be reached.
            let frame = pictures.element(boundBy: at).frame
            w.point(frame.midX, frame.midY).tap()
        }
        w.snap("photos-2")
        guard tapped(w, ["共享", "分享", "Share"]), choose(w, "photos-3") else { return }
        came(w, 2, 120)
        w.snap("share-photos")
        w.tap("share.close")
    }

    /// Two recordings out of 文件: a list, 选择, and the sign for sharing, as in 语音备忘录.
    @MainActor func testOutOfFiles() {
        leave(launch())
        var w = other("com.apple.DocumentsApp")
        guard let place = phoneFolder() else { return XCTFail("The phone's own folder is not to be found") }
        for name in ["会议录音 1.m4a", "会议录音 2.m4a"] {
            do { try Data(repeating: 7, count: 300_000).write(to: place.appendingPathComponent(name)) } catch { XCTFail("\(error)") }
        }
        w = other("com.apple.DocumentsApp")
        w.snap("files-1")
        guard tapped(w, ["浏览", "Browse"]) else { return }
        w.snap("files-2")
        if find(w, ["会议录音 1", "会议录音 1.m4a", "会议录音 1, m4a"], 3) == nil { _ = tapped(w, ["我的 iPhone", "我的iPhone", "On My iPhone"]) }
        w.snap("files-3")
        guard tapped(w, ["更多", "More", "更多选项"]), tapped(w, ["选择", "Select"]) else { return }
        let rows = w.app.cells.matching(NSPredicate(format: "label CONTAINS %@ OR identifier CONTAINS %@", "会议录音", "会议录音"))
        guard rows.element(boundBy: 1).waitForExistence(timeout: 15) else {
            print(w.app.debugDescription.prefix(40_000))
            return XCTFail("The recordings are not in the list")
        }
        for at in 0..<2 { rows.element(boundBy: at).tap() }
        w.snap("files-4")
        guard tapped(w, ["共享", "分享", "Share"]), choose(w, "files-5") else { return }
        came(w, 2, 120)
        w.snap("share-files")
        w.tap("share.close")
    }

    /// 我的 iPhone in 文件. The tester may write there: on a simulator every app's folder is only a folder of the machine.
    private func phoneFolder() -> URL? {
        var data = URL(fileURLWithPath: NSHomeDirectory())
        while data.lastPathComponent != "Containers", data.pathComponents.count > 2 { data.deleteLastPathComponent() }
        let groups = data.appendingPathComponent("Shared/AppGroup")
        for group in (try? FileManager.default.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil)) ?? [] {
            let about = NSDictionary(contentsOf: group.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist"))
            guard about?["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage" else { continue }
            let place = group.appendingPathComponent("File Provider Storage")
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            return place
        }
        return nil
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
