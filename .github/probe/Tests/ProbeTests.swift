import XCTest

final class ProbeTests: XCTestCase {
    @MainActor private func launch(_ way: Int, _ more: [String] = []) -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-way", String(way)] + more
        app.launch()
        _ = app.staticTexts["note"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 0.6)
        return app
    }

    @MainActor private func say(_ app: XCUIApplication, _ title: String, _ name: String) {
        let note = app.staticTexts["note"]
        let before = note.label
        app.buttons["do." + name].tap()
        let end = Date().addingTimeInterval(6)
        while note.label == before, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        let words = note.label
        XCTContext.runActivity(named: "PROBE \(title) | \(words)") { _ in }
    }

    @MainActor private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    /// Slowly, so that the list does not glide on.
    @MainActor private func away(_ app: XCUIApplication, _ times: Int = 1) {
        for _ in 0..<times {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        Thread.sleep(forTimeInterval: 0.6)
    }

    @MainActor private func unfolding(_ way: Int) {
        for place in ["end", "middle"] {
            for name in ["fit", "nofit", "neither"] {
                let app = launch(way)
                if place == "middle" { away(app, 2) }
                say(app, "way\(way) \(place) \(name)", name)
                say(app, "way\(way) \(place) \(name) then fold", "fold")
            }
        }
        let few = launch(way, ["-rows", "4"])
        say(few, "way\(way) few fit", "fit")
        say(few, "way\(way) few then fold", "fold")
    }

    @MainActor func testUnfold0() { unfolding(0) }
    @MainActor func testUnfold1() { unfolding(1) }
    @MainActor func testUnfold2() { unfolding(2) }

    @MainActor func testMoves() {
        for place in ["end", "middle"] {
            for name in ["older", "swap", "ask", "cap", "all"] {
                let app = launch(0)
                if place == "middle" { away(app, 2) }
                say(app, "\(place) \(name)", name)
                if name != "older" && name != "swap" { say(app, "\(place) \(name) back", name) }
            }
        }
    }

    /// The question folds after the list was scrolled up by less than it takes away, and opens again at the lower end.
    @MainActor func testAsk() {
        for (name, dy) in [("a little", 100.0), ("far", 420.0)] {
            let app = launch(0, ["-ask", "YES"])
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 0.6)
            say(app, "up \(name), the question goes", "ask")
        }
        let app = launch(0)
        say(app, "at the end, the question comes", "ask")
        say(app, "at the end, the question goes", "ask")
        say(app, "at the end, the question comes with a scroll to the end", "askend")
        let up = launch(0)
        away(up, 2)
        say(up, "in the middle, the question comes with a scroll to the end", "askend")
    }

    /// Rows under the clock when no capsule stands at the top.
    @MainActor func testEdges() {
        for edge in [0, 1, 8, 16] {
            let app = launch(0, ["-capsules", "0", "-edge", String(edge)])
            away(app, 1)
            shot("edge-\(edge)")
        }
    }

    /// The clock over a black page that was pushed over a light one.
    @MainActor func testClock() {
        for way in 0...7 {
            let app = XCUIApplication()
            app.launchArguments = ["-page", "dark", "-way", String(way)]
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

    @MainActor func testTalk() {
        for way in 0..<3 {
            let app = launch(way, ["-page", "chat"])
            say(app, "talk way\(way) following", "free")
            say(app, "talk way\(way) held, words come", "held")
            say(app, "talk way\(way) held, a passage comes", "part")
            say(app, "talk way\(way) held, a strip comes", "strip")
            say(app, "talk way\(way) let go", "release")
            say(app, "talk way\(way) following again", "free")
        }
    }
}
