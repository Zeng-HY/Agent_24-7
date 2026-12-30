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
        for _ in 0..<4 where !(ours.exists && ours.isHittable) { shortcuts.swipeUp() }
        guard w.wait(ours, "遥应 in Shortcuts") else { return print(shortcuts.debugDescription.prefix(20_000)) }
        ours.tap()
        Thread.sleep(forTimeInterval: 2)
        w.snap("shortcuts-ours")
        let voice = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "语音提问", "Ask by Voice")).firstMatch
        guard w.wait(voice, "语音提问 in Shortcuts") else { return print(shortcuts.debugDescription.prefix(20_000)) }
        // The app sleeps behind the other one until the system runs its key. A tired machine takes half a minute to do so (12-30).
        until(.runningBackgroundSuspended, w.app, 20)
        voice.tap()
        until(.runningBackground, w.app, 45)
        Thread.sleep(forTimeInterval: 3)
        w.snap("shortcuts-voice")
        XCTAssertNotEqual(w.app.state, .runningForeground, "语音提问 brought the app to the front")
        let refusal = springboard.alerts.firstMatch
        if refusal.exists { return XCTFail("The simulator refuses: \(refusal.label)") }
        voice.tap()
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("shortcuts-voice-sending")
        until(.runningBackgroundSuspended, w.app, 30)
        w.app.activate()
        _ = w.ready("home", timeout: 15)
        // With the words in it the capsule lies over the way to the list.
        w.gone("voice.capsule", "The question did not go out", timeout: 30)
        w.tap("home.directory")
        _ = w.wait(w.words("苏州"), "the conversation begun behind", timeout: 15)
        w.snap("shortcuts-list")
    }

    @MainActor private func until(_ state: XCUIApplication.State, _ app: XCUIApplication, _ seconds: TimeInterval) {
        let from = Date()
        while app.state != state, -from.timeIntervalSinceNow < seconds { Thread.sleep(forTimeInterval: 0.3) }
        print("STATE \(state.rawValue) wanted, \(app.state.rawValue) after \(-from.timeIntervalSinceNow) s")
    }
}
