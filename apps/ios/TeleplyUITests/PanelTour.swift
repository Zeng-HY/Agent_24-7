import UIKit
import XCTest

/// The panel of a new conversation, again and again: it grows out of the box, its foot stands on the keyboard each time, and it never
/// stops half-way (12-29: a keyboard that came while the panel was still on its way did both).
final class PanelTour: WalkCase {
    @MainActor func testOpensAgainAndAgain() {
        let w = launch(unhurried: true)
        for round in 1...5 {
            w.tap("main.box")
            w.onTheKeyboard("from the box, round \(round)")
            if round == 1 { w.snap("panel-box") }
            w.closePanel()
            w.noKeyboard("Closing the panel, round \(round)")
        }
        for round in 1...2 {
            w.tap("home.directory")
            w.tap("directory.settings")
            w.tap("home.settings.full")
            _ = w.wait(w.app.navigationBars["设置"].firstMatch, "the settings", timeout: 15)
            w.key("newChat")
            w.onTheKeyboard("by the key, round \(round)")
            if round == 1 { w.snap("panel-key") }
            w.closePanel()
            if w.element("directory.recent").isHittable { w.at(0.97, 0.5).tap() }
            w.settle()
        }
    }
}
