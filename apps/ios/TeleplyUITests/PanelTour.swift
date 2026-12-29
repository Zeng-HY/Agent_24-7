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

    /// Everything that puts it away, and a finger that thinks better of it.
    @MainActor func testWaysOut() {
        let w = launch(unhurried: true)
        func open(_ what: String) {
            w.tap("main.box")
            w.onTheKeyboard(what)
        }
        func closed(_ what: String) {
            w.gone("new.send", "The panel stayed: \(what)", timeout: 6)
            w.noKeyboard(what)
            _ = w.hittable(w.element("main.box"), "the box, \(what)")
        }
        open("before its bar")
        w.tap("new.close")
        closed("by its bar")
        open("before a tap beside it")
        w.point(w.app.frame.midX, 90).tap()
        closed("with a tap beside it")
        open("before a short pull")
        guard let head = w.ready("new.source.codex")?.frame else { return }
        w.drag(from: w.point(head.midX, head.minY - 16), dy: 60)
        w.onTheKeyboard("after a short pull")
        XCTAssertEqual(w.element("new.source.codex").frame.minY, head.minY, accuracy: 2, "The panel did not spring back")
        // The rows stand at their top, so a finger on them takes the whole panel along.
        for (name, id) in [("the words", ""), ("the folder", "new.project"), ("the send button", "new.send")] {
            let place = id.isEmpty ? w.labelled("首条消息").frame : w.element(id).frame
            w.point(place.midX, place.midY).press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.97))
            closed("pulled down from \(name)")
            open("after a pull from \(name)")
        }
        w.closePanel()
        closed("pulled down at its head")
    }

    /// The gold bar belongs to the finger on it, and the panel has room for long words.
    @MainActor func testStaysInItsPlace() {
        let w = launch(unhurried: true)
        w.tap("main.box")
        w.onTheKeyboard("from the box")
        guard let head = w.ready("new.source.codex")?.frame.minY else { return }
        w.slide("new.effort", from: 1, to: 5, of: 7)
        w.slide("new.effort", from: 5, to: 2, of: 7)
        XCTAssertEqual(w.element("new.source.codex").frame.minY, head, accuracy: 2, "The panel went along with the finger on the bar")
        w.type(String(repeating: "Draft-41 and a few more words. ", count: 9), in: w.labelled("首条消息"))
        w.onTheKeyboard("with long words")
        w.snap("panel-long")
        w.tap("new.project")
        _ = w.ready("folder.card")
        w.snap("panel-long-folders")
        w.tap("folder.veil")
        w.gone("folder.card", "The card stayed")
        w.onTheKeyboard("after the folders")
        w.closePanel()
        w.tap("main.model")
        _ = w.wait(w.app.buttons["Mini"].firstMatch, "the table of models", timeout: 15)
        w.pickModel("Standard", open: true)
        w.onTheGround("without a keyboard")
        w.snap("panel-ground")
        w.tap("new.project")
        _ = w.ready("folder.card")
        w.snap("panel-ground-folders")
        w.tap("folder.veil")
        w.gone("folder.card", "The card stayed without a keyboard")
        w.closePanel()
    }
}
