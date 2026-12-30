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
            if w.listStands { w.at(0.97, 0.5).tap() }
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

    /// Over an open conversation: by the key, out of the words on its page, by the words of a spoken question, and by a project held in the
    /// list. The conversation used to slide away under the panel, which then stood behind the keyboard (12-30).
    @MainActor func testFromAConversation() {
        let spoken = "查一下周六上午去苏州的高铁"
        let w = launch(voice: spoken, unhurried: true, folders: true, countdown: 60)
        func page() {
            w.tapElement(w.row("claude:paper"), "a conversation")
            _ = w.ready("page.title", timeout: 15)
            w.settle()
        }
        page()
        w.key("newChat")
        w.onTheKeyboard("by the key")
        w.gone("page.title", "The conversation is still there")
        w.snap("panel-from-page")
        w.closePanel()
        w.stillMain("The panel over a conversation")
        // What was being written there stays there.
        let draft = "Draft-33"
        page()
        w.tap("page.bar.text")
        w.type(draft, in: w.labelled("输入消息"))
        w.key("newChat")
        w.onTheKeyboard("out of the words on a page")
        let field = w.labelled("首条消息")
        XCTAssertFalse((field.value as? String)?.contains(draft) == true, "The words of the page came along into the panel")
        w.closePanel()
        page()
        let kept = w.app.descendants(matching: .any).matching(NSPredicate(format: "value == %@ OR label == %@", draft, draft)).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 15), "The words of the page are gone")
        w.key("voice")
        guard w.ready("voice.listening", timeout: 15) != nil else { return }
        Thread.sleep(forTimeInterval: 1.6)
        w.key("voice")
        w.tap("voice.words")
        w.onTheKeyboard("by the words of a spoken question")
        XCTAssertTrue((field.value as? String)?.contains(spoken) == true, "The panel holds “\(field.value ?? "")”")
        w.snap("panel-from-page-words")
        w.closePanel()
        page()
        w.openList()
        let home = w.app.buttons["家里"].firstMatch
        for _ in 0..<4 where !w.inList(home) { w.drag(from: w.at(0.4, 0.7), dy: -220) }
        guard w.hittable(home, "the project 家里") else { return }
        home.press(forDuration: 0.8)
        w.onTheKeyboard("by a project held in the list")
        XCTAssertEqual(w.element("new.project").value as? String, "家里")
        w.snap("panel-from-page-project")
        w.closePanel()
    }

    /// SwiftUI says nothing of the keyboard: the panel asks the system itself, and goes up and down with it.
    @MainActor func testFindsTheKeyboardItself() {
        let w = launch(unhurried: true, deaf: true)
        for round in 1...2 {
            w.tap("main.box")
            w.onTheKeyboard("unheard, round \(round)")
            w.tap("new.project")
            _ = w.ready("folder.card")
            _ = w.app.keyboards.firstMatch.waitForNonExistence(timeout: 15)
            w.settle()
            w.onTheGround("unheard, under the folders, round \(round)", covered: true)
            w.tap("folder.veil")
            w.gone("folder.card", "The card stayed")
            w.onTheKeyboard("unheard, after the folders, round \(round)")
            w.closePanel()
            w.noKeyboard("Closing the panel, round \(round)")
        }
    }

    /// From one assistant to the next: the words go along, the keyboard never leaves them, and the foot stands on it each time.
    @MainActor func testAnotherAssistant() {
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        w.onTheKeyboard("from the box")
        let field = w.labelled("首条消息")
        var words = "Draft-33"
        w.type(words, in: field)
        for app in ["claude", "deepseek", "antigravity", "codex"] {
            w.tap("new.source." + app)
            // Typed at once, without a finger on the field: that needs the keyboard to have stayed.
            field.typeText("-" + app)
            words += "-" + app
            w.onTheKeyboard("at " + app)
            XCTAssertTrue((field.value as? String)?.hasPrefix(words) == true, "At \(app) the panel holds “\(field.value ?? "")”")
            w.snap("panel-" + app)
        }
        w.closePanel()
    }

    /// Long words, the keyboard and a permission: every row stays in sight over the panel's foot, and the words stay where they are.
    @MainActor func testManyLines() {
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        w.onTheKeyboard("from the box")
        let field = w.labelled("首条消息")
        w.tap("new.source.deepseek")
        for line in 1...7 {
            field.typeText(line == 1 ? "Draft-51" : "\nDraft-5\(line)")
            w.settle()
            w.onTheKeyboard("\(line) lines")
            w.inSight("\(line) lines")
            if line == 1 || line == 4 || line == 5 { w.snap("panel-lines-\(line)") }
        }
        for app in ["antigravity", "codex", "claude", "deepseek"] {
            w.tap("new.source." + app)
            w.settle()
            w.onTheKeyboard("seven lines at " + app)
            w.inSight("seven lines at " + app)
            w.snap("panel-lines-" + app)
        }
        // Two of them are taken back.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9 * 4))
        w.settle()
        w.inSight("three lines")
        w.snap("panel-lines-less")
        w.closePanel()
        w.tap("main.box")
        w.onTheKeyboard("once more")
        w.inSight("once more")
        w.closePanel()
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
        // Beside the panel, too, a tap puts the card away first and leaves the panel where it is.
        w.point(w.app.frame.midX, 90).tap()
        w.gone("folder.card", "The card stayed without a keyboard")
        w.onTheGround("after a tap beside the open folders")
        w.closePanel()
    }
}
