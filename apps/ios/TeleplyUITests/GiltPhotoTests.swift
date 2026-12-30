import XCTest

/// Run against the sample computer. Never send the draft to a connected assistant.
final class GiltPhotoTests: XCTestCase {
    @MainActor private func photoMenu(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@", "手机照片", ["手机照片", "照片和视频"])).firstMatch
    }

    /// The plus of the text box in front, never the main page's behind the panel.
    @MainActor private func plus(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "添加附件或引用", "main.add")).firstMatch
    }

    /// The text box of the thesis, or with [new] the panel of a new conversation.
    @MainActor private func emptyEditor(new: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-TeleplyDemo", "-TeleplyStillDust", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        // As in the other walks (Walk.swift): nothing of the system's log, and what holds the app up goes into a file.
        app.launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            app.launchArguments += ["-TeleplyStalls", folder + "/stalls.txt"]
        }
        app.launch()
        func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 20) || element.exists)
            element.tap()
        }
        tap(button("进入示例"))
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "家里的电脑")).firstMatch
        if computer.waitForExistence(timeout: 5) { computer.tap() }
        let all = app.descendants(matching: .any)
        if new {
            tap(all["main.box"].firstMatch)
            XCTAssertTrue(all["new.source.codex"].firstMatch.waitForExistence(timeout: 20))
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(plus(app).waitForExistence(timeout: 20))
            return app
        }
        tap(all["home.directory"].firstMatch)
        Thread.sleep(forTimeInterval: 0.6)
        tap(all["directory.recent.claude:paper"].firstMatch)
        let input = button("page.bar.text")
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 0.6)
        input.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "输入消息"))
            .firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(plus(app).waitForExistence(timeout: 20))
        return app
    }

    /// An experiment: does the picker come every time, from the phone's first minutes on?
    @MainActor func testAgainAndAgain() {
        let app = emptyEditor()
        continueAfterFailure = true
        // For comparison: a sheet of the app's own, out of the same menu.
        plus(app).tap()
        let computer = app.buttons["从电脑选择文件"].firstMatch
        XCTAssertTrue(computer.waitForExistence(timeout: 20))
        computer.tap()
        let title = app.navigationBars["从电脑选择文件"].firstMatch
        print("CONTROL: the app's own sheet \(title.waitForExistence(timeout: 30) ? "came" : "did not come")")
        snapshot("again-own")
        if title.exists { title.buttons.firstMatch.tap() }
        Thread.sleep(forTimeInterval: 2)
        for round in 1...8 {
            guard plus(app).waitForExistence(timeout: 20) else { XCTFail("No plus in round \(round)"); break }
            plus(app).tap()
            guard photoMenu(app).waitForExistence(timeout: 20) else { XCTFail("No menu in round \(round)"); continue }
            photoMenu(app).tap()
            let asked = Date()
            guard wayOut(app, within: 30) != nil else {
                print("ROUND \(round): nothing came")
                snapshot("again-\(round)")
                XCTFail("Nothing came in round \(round)")
                continue
            }
            print("ROUND \(round): it came after \(Date().timeIntervalSince(asked))")
            Thread.sleep(forTimeInterval: 5)
            guard let exit = wayOut(app, within: 5) else { XCTFail("No way out in round \(round)"); break }
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: exit.midX, dy: exit.midY)).tap()
            let end = Date(timeIntervalSinceNow: 20)
            while wayOut(app, within: 0) != nil, Date() < end { Thread.sleep(forTimeInterval: 0.5) }
        }
    }

    @MainActor func testEmptyEditorSurvivesPickingThenCancelAndReopen() {
        let app = emptyEditor()
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 12))
            element.tap()
        }
        for i in 0..<2 {
            tap(plus(app))
            if i == 0 {
                Thread.sleep(forTimeInterval: 0.6)
                captureForInbox()
            }
            Thread.sleep(forTimeInterval: 0.8)
            tap(photoMenu(app))
            guard wayOut(app, within: 60) != nil else {
                snapshot("missing-picker")
                return XCTFail("The photos did not come up")
            }
            // Its pictures and its bar settle first.
            Thread.sleep(forTimeInterval: 10)
            guard let exit = wayOut(app, within: 5) else {
                snapshot("missing-cancel")
                return XCTFail("No visible picker exit")
            }
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: exit.midX, dy: exit.midY)).tap()
            let end = Date(timeIntervalSinceNow: 20)
            while wayOut(app, within: 0) != nil, Date() < end { Thread.sleep(forTimeInterval: 0.5) }
            if wayOut(app, within: 0) != nil {
                snapshot("stayed")
                return XCTFail("The photos stayed")
            }
            XCTAssertTrue(plus(app).waitForExistence(timeout: 12))
        }
        snapshot("cancelled")
    }

    /// Where the picker's way out is seen, at the upper left. It reports a second one for a layout that is not shown, its notice about
    /// private access has a 关闭 of its own, and to ask the tester what a finger can reach failed a whole walk on a tired machine (12-30):
    /// so it is taken by its place.
    @MainActor private func wayOut(_ app: XCUIApplication, within seconds: TimeInterval) -> CGRect? {
        let exits = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"]))
        let end = Date(timeIntervalSinceNow: seconds)
        while true {
            let places = exits.allElementsBoundByIndex.compactMap { try? $0.snapshot().frame }
            if let seen = places.first(where: { $0.width > 20 && $0.height > 20 && $0.minX >= 0 && $0.minY > 40 && $0.midX < 110 && $0.midY < 180 }) {
                return seen
            }
            if Date() >= end { return nil }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    #if targetEnvironment(simulator)
    @MainActor private func snapshot(_ name: String) {
        let env = ProcessInfo.processInfo.environment
        guard env["GILT_SAMPLE_PHOTOS"] == "1", let dir = env["SHOTS_DIR"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("desk-photos-" + name + ".png")
        do { try XCUIScreen.main.screenshot().pngRepresentation.write(to: url) }
        catch { XCTFail("Could not save simulator evidence: \(error)") }
    }

    @MainActor private func captureForInbox() {
        let env = ProcessInfo.processInfo.environment
        guard env["GILT_SAMPLE_PHOTOS"] == "1", let dir = env["SHOTS_DIR"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("desk-gilt-media-light.png")
        do { try XCUIScreen.main.screenshot().pngRepresentation.write(to: url) }
        catch { XCTFail("Could not save the attachment menu") }
    }

    @MainActor func testOrderedMultiSelectionStaysPresentedUntilAdd() throws { try pickTwo(new: false) }

    /// The plus right of the microphone, in the panel of a new conversation.
    @MainActor func testPhotosGoIntoANewConversation() throws { try pickTwo(new: true) }

    @MainActor private func pickTwo(new: Bool) throws {
        // Only the CI simulator is seeded. No access to anyone's own Photo Library.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GILT_SAMPLE_PHOTOS"] == "1")
        let app = emptyEditor(new: new), place = new ? "new-" : ""
        plus(app).tap()
        let photos = photoMenu(app)
        XCTAssertTrue(photos.waitForExistence(timeout: 15))
        photos.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
        defer { snapshot(place + "end") }
        XCTAssertTrue(cancel.waitForExistence(timeout: 60))
        // PhotosUI's remote grid exposes Photos as accessibility images, not necessarily cells.
        // Inspect a single immutable snapshot per pass: grid indices change as thumbnails load.
        // While it loads, the keyboard of the text box still lies over it: two of the keys were taken for photos (12-30).
        let screen = app.frame
        var points: [CGPoint] = []
        let deadline = Date().addingTimeInterval(90)
        while points.count < 2 && Date() < deadline {
            Thread.sleep(forTimeInterval: 1)
            guard !app.keyboards.firstMatch.exists, let root = try? app.snapshot() else { continue }
            var pending = [root]
            points.removeAll()
            while let element = pending.popLast() {
                pending.append(contentsOf: element.children.reversed())
                guard element.elementType == .image || element.elementType == .cell else { continue }
                let rect = element.frame
                guard rect.width >= screen.width * 0.18, rect.width <= screen.width * 0.53,
                      abs(rect.width - rect.height) < 12, rect.midY > 150,
                      screen.contains(CGPoint(x: rect.midX, y: rect.midY)),
                      !points.contains(where: { rect.contains($0) }) else { continue }
                points.append(CGPoint(x: rect.midX, y: rect.midY))
                if points.count == 2 { break }
            }
        }
        snapshot(place + "opening")
        print("Seeded simulator picker:", app.debugDescription.suffix(9000))
        XCTAssertEqual(points.count, 2, "Expected two distinct photo thumbnails")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for point in points {
            origin.withOffset(CGVector(dx: point.x - screen.minX, dy: point.y - screen.minY)).tap()
            Thread.sleep(forTimeInterval: 2)
            snapshot(place + "picking")
            // Whether a finger reaches it is not asked: the tester also calls covered what lies open (12-30).
            XCTAssertTrue(cancel.exists, "The picker went after one photo")
        }
        snapshot(place + "selected")
        let add = app.buttons.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                                                   ["添加", "Add", "完成", "Done"], "Add (", "添加 (")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        XCTAssertTrue(add.isEnabled)
        add.tap()
        Thread.sleep(forTimeInterval: 2)
        snapshot(place + "imported")
        print("Mock draft:", app.debugDescription.suffix(5500))
        let all = app.descendants(matching: .any)
        XCTAssertTrue(all["composer.attachment.1"].firstMatch.waitForExistence(timeout: 14))
        XCTAssertTrue(all["composer.attachment.0"].firstMatch.exists)
        XCTAssertFalse(all["composer.attachment.2"].firstMatch.exists)
    }
    #endif
}
