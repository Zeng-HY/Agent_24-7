import UIKit
import XCTest

/// Here the system itself runs the keys, not the walk (12-29): whether it finds them, whether they run while another app is in front, and
/// whether 语音提问 may show its card from there. A real microphone behind another app can only be tried on a phone. AppIntentsTesting
/// would do it on iOS 27, but the one in Xcode 27.1 does not load in its own simulator, and then no walk of this bundle runs there.
final class KeyIntents: WalkCase {
    private let spoken = "查一下周六上午去苏州的高铁"

    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// The Shortcuts app shows every key and runs 语音提问 while it is in front itself. Simulators from iOS 26.4 on refuse to run them.
    @MainActor func testShortcutsApp() throws {
        let w = launch(voice: spoken, unhurried: true)
        XCUIDevice.shared.press(.home)
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        for _ in 0..<3 {
            let next = shortcuts.buttons.matching(NSPredicate(format: "label IN %@", ["继续", "Continue", "好", "OK"])).firstMatch
            if next.waitForExistence(timeout: 6) { next.tap() } else { break }
        }
        Thread.sleep(forTimeInterval: 2)
        w.snap("shortcuts")
        let ours = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["遥应", "Teleply"])).firstMatch
        // The system takes its time to read the keys of an app that has just been installed, and Shortcuts asks for them as it opens.
        for round in 0..<4 {
            if round > 0 {
                shortcuts.terminate()
                shortcuts.launch()
                Thread.sleep(forTimeInterval: 2)
            }
            for _ in 0..<4 where !(ours.exists && ours.isHittable) { shortcuts.swipeUp() }
            if ours.exists || ours.waitForExistence(timeout: 10) { break }
        }
        guard w.wait(ours, "遥应 in Shortcuts") else { return print(shortcuts.debugDescription.prefix(20_000)) }
        ours.tap()
        Thread.sleep(forTimeInterval: 2)
        w.snap("shortcuts-ours")
        let voice = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "语音提问", "Ask by Voice")).firstMatch
        guard w.wait(voice, "语音提问 in Shortcuts") else { return print(shortcuts.debugDescription.prefix(20_000)) }
        // The app sleeps behind the other one until the system runs its key.
        until(.runningBackgroundSuspended, w.app, 20)
        let recordings = told("recording"), readings = told("reading"), sent = told("sent")
        voice.tap()
        // A tired machine ran the key half a minute after the tap, and a second tap before that was lost (12-30).
        let records = tells("recording", beyond: recordings, 120)
        w.snap("shortcuts-voice")
        XCTAssertNotEqual(w.app.state, .runningForeground, "语音提问 brought the app to the front")
        let refusal = springboard.alerts.firstMatch
        if refusal.exists { return XCTFail("The simulator refuses: \(refusal.label)") }
        guard records else { return XCTFail("语音提问 does not record behind Shortcuts") }
        // A few words, and time for Shortcuts to be done with the first press.
        Thread.sleep(forTimeInterval: 4)
        voice.tap()
        if !tells("reading", beyond: readings, 45) { voice.tap() }
        guard tells("reading", beyond: readings, 45) else { return XCTFail("The second press of 语音提问 ends nothing") }
        w.snap("shortcuts-voice-sending")
        guard tells("sent", beyond: sent, 60) else { return XCTFail("The question did not go out behind Shortcuts") }
        XCTAssertNotEqual(w.app.state, .runningForeground, "Sending brought the app to the front")
        until(.runningBackgroundSuspended, w.app, 30)
        w.app.activate()
        _ = w.ready("home", timeout: 15)
        // With the words in it the capsule lies over the way to the list.
        w.gone("voice.capsule", "The question did not go out", timeout: 30)
        w.tap("home.directory")
        _ = w.wait(w.words("苏州"), "the conversation begun behind", timeout: 15)
        w.snap("shortcuts-list")
    }

    /// How often the app has written that a question stands at [phase] (PhoneParts.trace).
    @MainActor private func told(_ phase: String) -> Int {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty,
              let notes = try? Data(contentsOf: URL(fileURLWithPath: folder + "/stalls.txt")) else { return 0 }
        return String(decoding: notes, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("VOICE ") && $0.hasSuffix(" " + phase) }.count
    }

    @MainActor private func tells(_ phase: String, beyond before: Int, _ seconds: TimeInterval) -> Bool {
        let from = Date()
        while told(phase) <= before {
            guard -from.timeIntervalSinceNow < seconds else { return false }
            Thread.sleep(forTimeInterval: 0.3)
        }
        print("VOICE \(phase) after \(-from.timeIntervalSinceNow) s")
        return true
    }

    @MainActor private func until(_ state: XCUIApplication.State, _ app: XCUIApplication, _ seconds: TimeInterval) {
        let from = Date()
        while app.state != state, -from.timeIntervalSinceNow < seconds { Thread.sleep(forTimeInterval: 0.3) }
        print("STATE \(state.rawValue) wanted, \(app.state.rawValue) after \(-from.timeIntervalSinceNow) s")
    }
}
