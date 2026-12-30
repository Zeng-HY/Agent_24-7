import UIKit
import XCTest

/// How the pages come and go, ten times as slow as on a phone, for the film ci/walk.sh takes of it. What is in it is looked at by eye: the
/// input box that grows into the panel, the card with the folders, the window that slides in, the capsule of 语音提问.
final class MotionTour: WalkCase {
    private let spoken = "查一下周六上午去苏州的高铁"

    /// From the box to the panel, to the folders and back, away with a finger, and once more with a message that goes out.
    @MainActor func testPanel() {
        let w = launch(unhurried: true, folders: true)
        w.slow(true)
        defer { w.slow(false) }
        w.film("panel opens", 10) { w.touch("main.box") }
        w.film("folders open") { w.touch("new.project") }
        w.film("folder chosen") { w.touch("folder:家里") }
        w.film("folders open again") { w.touch("new.project") }
        w.film("name of a new one") { w.touch("new.folder") }
        w.film("folders close") { w.touch("folder.veil") }
        w.film("models open") { w.touch("new.model") }
        w.film("models close") { w.at(0.5, 0.12).tap() }
        w.film("panel pulled down", 10) { w.panelHead()?.press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.96)) }
        w.slow(false)
        w.tap("main.box")
        w.type("Draft-33", in: w.labelled("首条消息"))
        w.slow(true)
        w.film("message goes out", 14) { w.onPanel("创建并发送").tap() }
    }

    /// Asked for in the middle of a conversation: its page fades under the panel, which goes into the box of the main page. And out of the
    /// list over a page, which slides away meanwhile.
    @MainActor func testPanelOverAPage() {
        let w = launch(unhurried: true, folders: true)
        func page() {
            w.tapElement(w.row("claude:paper"), "a conversation")
            _ = w.ready("page.title", timeout: 15)
            w.settle()
        }
        page()
        w.slow(true)
        defer { w.slow(false) }
        w.film("panel over a page", 10) { w.key("newChat") }
        w.film("panel into the box", 10) { w.panelHead()?.press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.96)) }
        w.slow(false)
        page()
        w.openList()
        let home = w.app.buttons["家里"].firstMatch
        for _ in 0..<4 where !w.inList(home) { w.drag(from: w.at(0.4, 0.7), dy: -220) }
        guard w.hittable(home, "the project 家里") else { return }
        w.slow(true)
        w.film("panel out of the list", 12) { home.press(forDuration: 0.8) }
    }

    /// From one assistant to the next in the panel, and a message that grows: first as fast as on a phone, then slowly.
    @MainActor func testPanelChanges() {
        let w = launch(unhurried: true, folders: true)
        w.tap("main.box")
        w.onTheKeyboard("from the box")
        for slowly in [false, true] {
            w.slow(slowly)
            for app in ["claude", "deepseek", "antigravity", "codex"] {
                w.film("to " + app + (slowly ? " slowly" : ""), slowly ? 7 : 2.5) { w.touch("new.source." + app) }
            }
        }
        w.slow(false)
        w.film("more and more lines", 4) { w.labelled("首条消息").typeText("Draft-33\nDraft-34\nDraft-35\nDraft-36\nDraft-37\nDraft-38") }
        w.film("another one with its words") { w.touch("new.source.deepseek") }
        // Four lines are left. With the fifth the rows under them stand closer together.
        let back = XCUIKeyboardKey.delete.rawValue
        w.labelled("首条消息").typeText(String(repeating: back, count: 9 * 2))
        w.film("a fifth line", 3) { w.labelled("首条消息").typeText("\nDraft-39") }
        w.film("four lines again", 3) { w.labelled("首条消息").typeText(String(repeating: back, count: 9)) }
    }

    /// The window at the right, by its button and by a finger, and the list on the left.
    @MainActor func testWindow() {
        let w = launch(unhurried: true, family: true, levels: true)
        w.slow(true)
        defer { w.slow(false) }
        w.film("list opens") { w.touch("home.directory") }
        w.film("conversation opens", 9) { w.touch("directory.recent.claude:paper") }
        w.film("window opens") { w.touch("page.window") }
        w.film("window closes") { w.at(0.05, 0.5).tap() }
        w.film("window drawn in") { w.at(0.9, 0.5).press(forDuration: 0.05, thenDragTo: w.at(0.15, 0.5)) }
        w.film("subtask opens", 9) { w.touch("page.child.claude:figures") }
        w.film("list over the page") { w.touch("page.directory") }
        w.film("list closes") { w.at(0.97, 0.5).tap() }
        w.film("list once more") { w.touch("page.directory") }
        w.film("main page out of the list") { w.touch("directory.new") }
        w.film("conversation opens from the main page", 9) { w.touch("main.suggestion.0") }
    }

    /// The capsule: as it comes, while it reads, with the words, as they go out. First as fast as on a phone, then slowly.
    @MainActor func testCapsule() {
        let w = launch(voice: spoken, unhurried: true)
        for slowly in [false, true] {
            w.slow(slowly)
            let more: TimeInterval = slowly ? 6 : 2
            w.film("capsule comes", more) { w.key("voice") }
            w.film("words read", more + 2) { w.key("voice") }
            w.film("words go out", more + 4) { w.key("voice") }
        }
        w.film("capsule comes again", 6) { w.key("voice") }
        w.film("thrown away", 6) { w.touch("voice.cancel") }
        w.slow(false)
    }
}
