import UIKit
import XCTest
#if canImport(AppIntentsTesting)
import AppIntentsTesting
#endif

/// Here the system itself runs the keys, not the walk (12-29): whether it finds them, whether they run while another app is in front, and
/// whether 语音提问 may show its card from there. A real microphone behind another app can only be tried on a phone.
final class KeyIntents: WalkCase {
    private let spoken = "查一下周六上午去苏州的高铁"

    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// iOS 27 runs an app's intents for a test.
    @MainActor func testSystemRunsTheKeys() async throws {
        #if canImport(AppIntentsTesting)
        guard #available(iOS 27.0, *) else { throw XCTSkip("Needs iOS 27") }
        let w = launch(voice: spoken, unhurried: true)
        let keys = IntentDefinitions(bundleIdentifier: "com.pocketagentdesk.teleply").intents
        func run(_ name: String) async {
            do { _ = try await keys[name].makeIntent().run() } catch { XCTFail("The system did not run \(name): \(error)") }
        }
        await run("PendingChatsIntent")
        _ = w.ready("quickTask.claude:trip", timeout: 20)
        w.snap("intent-pending")
        await run("NewChatIntent")
        _ = w.ready("new.source.codex", timeout: 20)
        w.snap("intent-new")
        w.closePanel()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        await run("VoiceAskIntent")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(w.app.state, .runningForeground, "语音提问 brought the app to the front")
        w.snap("intent-voice")
        await run("VoiceAskIntent")
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("intent-voice-sending")
        Thread.sleep(forTimeInterval: 5)
        await run("OpenTeleplyIntent")
        XCTAssertTrue(w.app.wait(for: .runningForeground, timeout: 15), "打开遥应 did not open it")
        w.tap("home.directory")
        _ = w.wait(w.words("苏州"), "the conversation begun behind", timeout: 15)
        w.snap("intent-list")
        #else
        throw XCTSkip("Needs Xcode 27")
        #endif
    }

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
        voice.tap()
        Thread.sleep(forTimeInterval: 3)
        w.snap("shortcuts-voice")
        XCTAssertNotEqual(w.app.state, .runningForeground, "语音提问 brought the app to the front")
        let refusal = springboard.alerts.firstMatch
        if refusal.exists { return XCTFail("The simulator refuses: \(refusal.label)") }
        voice.tap()
        Thread.sleep(forTimeInterval: 1.5)
        w.snap("shortcuts-voice-sending")
        Thread.sleep(forTimeInterval: 4)
        w.app.activate()
        w.tap("home.directory")
        _ = w.wait(w.words("苏州"), "the conversation begun behind", timeout: 15)
        w.snap("shortcuts-list")
    }
}
