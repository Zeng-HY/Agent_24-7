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
