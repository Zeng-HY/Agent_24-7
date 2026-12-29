import UIKit
import XCTest

/// The panel of a new conversation with its keyboard, opened again and again in one of several ways (12-29): whether its foot stands on
/// the keyboard each time, and whether it ever stops half-way.
final class PanelTrial: WalkCase {
    @MainActor private func trial(_ way: Int) {
        let w = launch(unhurried: true, way: way)
        for round in 1...5 {
            w.touch("main.box")
            check(w, "way\(way)-box\(round)")
            w.closePanel()
            if w.app.keyboards.firstMatch.exists { print("PANEL way\(way)-box\(round): the keyboard is still there") }
        }
        for round in 1...2 {
            w.tap("home.directory")
            w.tap("directory.settings")
            w.tap("home.settings.full")
            _ = w.wait(w.app.navigationBars["设置"].firstMatch, "the settings", timeout: 15)
            w.key("newChat")
            check(w, "way\(way)-key\(round)")
            w.closePanel()
            if w.element("directory.recent").isHittable { w.at(0.97, 0.5).tap() }
            w.settle()
        }
    }

    @MainActor private func check(_ w: Walk, _ name: String) {
        let began = Date(), keys = w.app.keyboards.firstMatch, send = w.element("new.send")
        guard send.waitForExistence(timeout: 30) else { return XCTFail("\(name): no panel") }
        guard keys.waitForExistence(timeout: 30) else { return XCTFail("\(name): no keyboard") }
        let there = Date().timeIntervalSince(began)
        Thread.sleep(forTimeInterval: 2.5)
        let gap = keys.frame.minY - send.frame.maxY, top = w.element("new.source.codex").frame.minY
        print(String(format: "PANEL %@: after %.1f s, foot %.0f over the keyboard, top at %.0f", name, there, gap, top))
        w.snap("panel-" + name)
        if gap < -2 || gap > 60 { XCTFail(String(format: "%@: the foot stands %.0f over the keyboard", name, gap)) }
    }

    @MainActor func testWay0() { trial(0) }
    @MainActor func testWay1() { trial(1) }
    @MainActor func testWay2() { trial(2) }
    @MainActor func testWay3() { trial(3) }
    @MainActor func testWay4() { trial(4) }
}
