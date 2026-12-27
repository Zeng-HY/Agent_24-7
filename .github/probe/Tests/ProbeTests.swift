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

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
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
