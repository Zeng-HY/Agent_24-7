import XCTest

final class ProbeTests: XCTestCase {
    @MainActor private func launch(_ more: [String]) -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = more
        app.launch()
        _ = app.staticTexts["note"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 0.6)
        return app
    }

    private var folder: URL? {
        ProcessInfo.processInfo.environment["SHOTS_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// Straight into a file: the log cuts long lines.
    private func write(_ line: String) {
        guard let url = folder?.appendingPathComponent("paths.txt") else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
            try? handle.close()
        } else {
            try? Data((line + "\n").utf8).write(to: url)
        }
    }

    @MainActor private func say(_ app: XCUIApplication, _ title: String, _ name: String) {
        let note = app.staticTexts["note"]
        let before = note.label
        app.buttons["do." + name].tap()
        let end = Date().addingTimeInterval(6)
        while note.label == before, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        write("\(title)|\(note.label)")
    }

    @MainActor private func shot(_ name: String) {
        guard let folder else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// Slowly, so that the list does not glide on.
    @MainActor private func away(_ app: XCUIApplication, _ far: CGFloat, _ times: Int = 1) {
        for _ in 0..<times {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: far)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        Thread.sleep(forTimeInterval: 0.6)
    }

    @MainActor private func paths(_ way: Int) {
        let end = launch(["-way", String(way)])
        for name in ["new", "new", "swap", "ask", "ask", "cap", "cap", "fit", "fold", "nofit", "fold", "half", "fold", "neither", "fold", "older"] {
            say(end, "way\(way) end", name)
        }
        let middle = launch(["-way", String(way)])
        away(middle, 260, 2)
        for name in ["new", "ask", "ask", "cap", "cap", "fit", "fold", "nofit", "fold", "half", "fold", "neither", "fold", "home"] {
            say(middle, "way\(way) middle", name)
        }
        // Not far enough up for the question to go without the list following.
        let little = launch(["-way", String(way)])
        say(little, "way\(way) little", "ask")
        away(little, 110)
        say(little, "way\(way) little", "ask")
    }

    @MainActor func testPaths0() { paths(0) }
    @MainActor func testPaths1() { paths(1) }
    @MainActor func testPaths2() { paths(2) }
    @MainActor func testPaths3() { paths(3) }

    /// Rows that leave, rows above the glass, lists that do not fill it.
    @MainActor private func more(_ way: Int) {
        let end = launch(["-way", String(way)])
        for name in ["gone", "gone", "both", "above", "gone"] { say(end, "way\(way) end", name) }
        let middle = launch(["-way", String(way)])
        away(middle, 260, 2)
        for name in ["gone", "above", "above", "home"] { say(middle, "way\(way) middle", name) }
        let short = launch(["-way", String(way), "-rows", "4"])
        for name in ["new", "gone", "swap", "fit", "fold", "ask", "ask", "cap", "cap", "older"] { say(short, "way\(way) short", name) }
        let empty = launch(["-way", String(way), "-rows", "0"])
        for name in ["fill", "new"] { say(empty, "way\(way) empty", name) }
    }

    @MainActor func testMore0() { more(0) }
    @MainActor func testMore1() { more(1) }
    @MainActor func testMore2() { more(2) }
    @MainActor func testMore3() { more(3) }

    @MainActor func testPaths4() { paths(4) }
    @MainActor func testPaths5() { paths(5) }
    @MainActor func testMore4() { more(4) }
    @MainActor func testMore5() { more(5) }

    /// Something is done; and the question comes while a finger holds the list a little above its end.
    @MainActor private func finger(_ way: Int) {
        let end = launch(["-way", String(way)])
        for name in ["done", "done"] { say(end, "way\(way) end", name) }
        let note = end.staticTexts["note"]
        for far in [CGFloat(24), 90] {
            let before = note.label
            end.buttons["do.later"].tap()
            let from = end.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: far)), withVelocity: .slow, thenHoldForDuration: 4)
            let limit = Date().addingTimeInterval(3)
            while note.label == before, Date() < limit { Thread.sleep(forTimeInterval: 0.2) }
            write("way\(way) finger \(Int(far))|\(note.label)")
            Thread.sleep(forTimeInterval: 1.2)
            say(end, "way\(way) finger \(Int(far)) let go", "rest")
            shot("finger-\(way)-\(Int(far))")
            say(end, "way\(way) finger \(Int(far))", "ask")
        }
    }

    @MainActor func testFinger3() { finger(3) }
    @MainActor func testFinger4() { finger(4) }
    @MainActor func testFinger5() { finger(5) }

    // MARK: The list as it goes into the app

    @MainActor private func final(_ title: String) -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-page", "final", "-title", title]
        if let folder { app.launchEnvironment["SHOTS_DIR"] = folder.path }
        app.launch()
        _ = app.staticTexts["note"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        return app
    }

    /// Starts one of its series and waits until it is over.
    @MainActor private func play(_ app: XCUIApplication, _ name: String, _ seconds: TimeInterval = 90) {
        app.buttons["do." + name].tap()
        Thread.sleep(forTimeInterval: 0.6)
        let note = app.staticTexts["note"], end = Date().addingTimeInterval(seconds)
        while !note.label.hasPrefix("end"), Date() < end { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssert(note.label.hasPrefix("end"), "\(name) did not come to its end")
    }

    @MainActor func testFinalLive() { play(final("live"), "live") }

    @MainActor func testFinalHeld() {
        let app = final("held")
        away(app, 260, 2)
        play(app, "held")
        shot("final-held")
        // Back to its end by hand: what waited comes in.
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
        play(app, "rest")
        shot("final-end")
    }

    @MainActor func testFinalUnfold() { play(final("unfold at the end"), "unfold") }
    @MainActor func testFinalUnfoldNear() {
        let app = final("unfold near the end")
        away(app, 74)
        play(app, "unfold")
    }
    @MainActor func testFinalUnfoldMiddle() {
        let app = final("unfold in the middle")
        away(app, 260, 2)
        play(app, "unfold")
    }

    @MainActor func testFinalCover() { play(final("cover at the end"), "cover") }
    @MainActor func testFinalCoverHeld() {
        let app = final("cover while held")
        away(app, 130)
        play(app, "cover")
    }

    /// The question and a new row come while a finger holds the list a little above its end, and at its end.
    @MainActor func testFinalFinger() {
        for far in [CGFloat(0), 24, 90, 300] {
            let app = final("finger \(Int(far))")
            app.buttons["do.later"].tap()
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: far + 12)), withVelocity: .slow, thenHoldForDuration: 5.5)
            Thread.sleep(forTimeInterval: 1.5)
            play(app, "rest")
            shot("final-finger-\(Int(far))")
        }
    }

    /// Rows under the clock when no capsule stands at the top.
    @MainActor func testEdges() {
        for edge in [0, 1, 8, 16] {
            let app = launch(["-way", "0", "-capsules", "0", "-edge", String(edge)])
            away(app, 260)
            shot("edge-\(edge)")
        }
    }

    /// The clock over a black page that was pushed over a light one, in a window that is told to be light.
    @MainActor func testClock() {
        for way in 0...8 {
            let app = XCUIApplication()
            app.launchArguments = ["-page", "dark", "-root", "light", "-way", String(way)]
            app.launch()
            _ = app.staticTexts["way \(way)"].waitForExistence(timeout: 6)
            Thread.sleep(forTimeInterval: 1)
            shot("clock-\(way)-black")
            app.buttons["do.turn"].firstMatch.tap()
            Thread.sleep(forTimeInterval: 0.8)
            shot("clock-\(way)-white")
            app.buttons["do.turn"].firstMatch.tap()
            Thread.sleep(forTimeInterval: 0.8)
            app.navigationBars.buttons.firstMatch.tap()
            Thread.sleep(forTimeInterval: 1)
            shot("clock-\(way)-back")
        }
    }

    /// The conversation page: following, and something comes into its bar.
    @MainActor func testTalk() {
        let app = launch(["-way", "0", "-page", "chat"])
        for name in ["free", "strip", "strip", "part"] { say(app, "talk following", name) }
    }
}
