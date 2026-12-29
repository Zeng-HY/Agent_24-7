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
        w.film("panel pulled down", 10) {
            guard let source = w.ready("new.source.codex")?.frame else { return }
            w.point(source.midX, source.minY - 16).press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.96))
        }
        w.slow(false)
        w.tap("main.box")
        w.type("Draft-33", in: w.labelled("首条消息"))
        w.slow(true)
        w.film("message goes out", 14) { w.onPanel("创建并发送").tap() }
    }

    @MainActor func testEnds0() { ends(nil) }
    @MainActor func testEnds1() { ends(0) }
    @MainActor func testHidden0() { hidden(0) }
    @MainActor func testHidden1() { hidden(1) }
    @MainActor func testHidden2() { hidden(2) }
    @MainActor func testHidden3() { hidden(3) }
    @MainActor func testHidden4() { hidden(4) }
    @MainActor func testHidden5() { hidden(5) }

    /// Started afresh again and again: does it end when the panel opens?
    @MainActor private func ends(_ way: Int?) {
        for round in 1...9 {
            let w = launch(unhurried: true, folders: true, way: way)
            print("NOTE round \(round)")
            w.touch("main.box")
            Thread.sleep(forTimeInterval: 3)
            guard w.app.state == .runningForeground else { XCTFail("Ended at the first opening of round \(round)"); continue }
            w.at(0.5, 0.055).tap()
            Thread.sleep(forTimeInterval: 2)
            w.touch("main.box")
            Thread.sleep(forTimeInterval: 2)
            if w.app.state != .runningForeground { XCTFail("Ended at the second opening of round \(round)") }
        }
    }

    @MainActor private func hidden(_ way: Int) {
        let w = launch(family: true, list: way)
        func seen(_ when: String) {
            Thread.sleep(forTimeInterval: 3)
            let all = ["drawer", "all.computer", "directory.search", "directory.settings", "directory.recent", "home", "home.directory", "main.box",
                       "page.directory", "page.title", "page.window", "page.details.open", "page.pin", "page.rename"]
            print("NOTE list way \(way) \(when): " + all.filter { w.element($0).exists }.joined(separator: " "))
        }
        seen("at the start")
        w.tap("home.directory")
        seen("list open")
        w.at(0.97, 0.5).tap()
        seen("list closed")
        w.tap("home.directory")
        w.tap("directory.recent.claude:paper")
        seen("in a conversation")
        w.tap("page.window")
        seen("window open")
        w.at(0.05, 0.5).tap()
        seen("window closed")
    }

    @MainActor func testNotes0() { notes(0) }
    @MainActor func testNotes1() { notes(1) }
    @MainActor func testNotes2() { notes(2) }
    @MainActor func testNotes3() { notes(3) }
    @MainActor func testNotes9() { notes(9) }
    @MainActor func testSlowNotes9() { notes(9, slowly: true) }

    @MainActor private func notes(_ way: Int, slowly: Bool = false) {
        let w = launch(unhurried: true, folders: true, way: way)
        func step(_ name: String, _ seconds: TimeInterval, _ action: () -> Void) {
            print(String(format: "NOTE %.3f way %d %@", ProcessInfo.processInfo.systemUptime, way, name))
            action()
            Thread.sleep(forTimeInterval: slowly ? seconds * 3 : seconds)
        }
        if slowly { w.slow(true) }
        defer { if slowly { w.slow(false) } }
        step("opens", 4) { w.touch("main.box") }
        step("closes by a tap beside it", 3) { w.at(0.5, 0.055).tap() }
        step("opens again", 4) { w.touch("main.box") }
        step("pulled a little", 3) {
            guard let source = w.ready("new.source.codex")?.frame else { return }
            let start = w.point(source.midX, source.minY - 16)
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        step("pulled down", 3) {
            guard let source = w.ready("new.source.codex")?.frame else { return }
            w.point(source.midX, source.minY - 16).press(forDuration: 0.05, thenDragTo: w.at(0.5, 0.96))
        }
        if slowly { w.slow(false) }
        step("opens once more", 4) { w.touch("main.box") }
        w.type("Draft-33", in: w.labelled("首条消息"))
        if slowly { w.slow(true) }
        step("goes out", 4) { w.onPanel("创建并发送").tap() }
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
