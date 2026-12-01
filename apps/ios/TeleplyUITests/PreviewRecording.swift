import XCTest

/// The App Store preview's raw footage (marketing/preview-video/storyboard.md). ci-check.sh `video` runs the warm-up,
/// then the recording of the same language under `simctl io recordVideo`; no other mode runs these tests.
final class PreviewRecording: XCTestCase {
    @MainActor func testPreviewChinese() { record(english: false) }
    @MainActor func testPreviewEnglish() { record(english: true) }
    /// Not filmed. iOS asks once, on the lock screen card itself, whether 遥应 may show Live Activities (until then the
    /// card's timer reads "1:--"), and a fresh simulator leaves "Ready for Apple Intelligence" on the lock screen;
    /// build 6b0e9b89 filmed both.
    @MainActor func testWarmUpChinese() { warmUp(english: false) }
    @MainActor func testWarmUpEnglish() { warmUp(english: true) }

    @MainActor private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func require(_ condition: Bool, _ step: String) {
        guard !condition else { return }
        snapshot(step)
        XCTFail(step)
    }

    @MainActor private func lock(_ step: String) {
        let device = XCUIDevice.shared
        let selector = NSSelectorFromString("pressLockButton")
        require(device.responds(to: selector), "\(step): XCUIDevice does not expose pressLockButton")
        _ = device.perform(selector)
    }

    @MainActor private func springboard() -> XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    @MainActor private func systemLabel(_ text: String) -> XCUIElement {
        springboard().descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// A swipe up from the bottom edge: unlocks a phone without a passcode, does nothing on the home screen.
    @MainActor private func swipeUp() {
        let system = springboard()
        let bottom = system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
        bottom.press(forDuration: 0.1, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
    }

    /// The recording demo, open on its list, with the simulator's own notice gone from the top.
    @MainActor private func openDemo(english: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TeleplyRecordingDemo", "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                               "-AppleLocale", english ? "en_US" : "zh_CN"]
        app.launch()
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", english ? "Test offline retries" : "验证断网重试")).firstMatch
        require(row.waitForExistence(timeout: 30), "Conversation list did not appear")
        let notice = systemLabel("Apple Intelligence")
        for _ in 0..<30 where notice.exists { sleep(1) }
        require(!notice.exists, "System notice still covers the list")
        return app
    }

    @MainActor private func warmUp(english: Bool) {
        continueAfterFailure = false
        let app = openDemo(english: english)
        lock("Warm-up lock")
        let system = springboard()
        // The exact word: 不允许 / Don't Allow sit right next to it.
        let allow = system.buttons.matching(NSPredicate(format: "label == %@", english ? "Allow" : "允许")).firstMatch
        if allow.waitForExistence(timeout: 20) {
            allow.tap()
            sleep(1)
        }
        let notice = systemLabel("Apple Intelligence")
        if notice.waitForExistence(timeout: 3) {
            notice.swipeLeft()
            let clear = system.buttons.matching(NSPredicate(format: "label IN %@", ["清除", "Clear"])).firstMatch
            if clear.waitForExistence(timeout: 3) { clear.tap() }
            sleep(1)
        }
        snapshot("Warm-up lock screen")
        require(!system.buttons.matching(NSPredicate(format: "label == %@", english ? "Allow" : "允许")).firstMatch.exists,
                "The Live Activities question is still on the lock screen")
        // Leave the phone unlocked on the home screen for the recording's own launch.
        XCUIDevice.shared.press(.home)
        sleep(1)
        swipeUp()
        sleep(1)
        app.terminate()
    }

    @MainActor private func record(english: Bool) {
        continueAfterFailure = false
        let app = openDemo(english: english)
        let title = english ? "Test offline retries" : "验证断网重试"
        snapshot("Conversation list")
        sleep(2)

        lock("First lock")
        let card = systemLabel(title)
        require(systemLabel(english ? "Codex is waiting to run the tests" : "Codex 正在等你批准测试")
            .waitForExistence(timeout: 30), "Lock screen did not show the approval request")
        require(card.waitForExistence(timeout: 5), "Waiting card title missing")
        snapshot("Waiting for approval")
        sleep(2)
        card.tap()
        if !app.wait(for: .runningForeground, timeout: 3) {
            swipeUp()
            require(app.wait(for: .runningForeground, timeout: 30), "Card tap and unlock did not open the app")
        }
        let allow = app.buttons.matching(NSPredicate(format: "label IN %@", english ? ["Allow Once"] : ["允许一次", "仅允许本次"])).firstMatch
        require(allow.waitForExistence(timeout: 30), "Approval button missing after opening card")
        // The button is in the page before the card has slid in and been drawn (build 6b0e9b89 showed the card for
        // about a second): wait for the card's own title and a tappable button, then let it be seen.
        let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", english ? "Codex Wants to Run" : "Codex 想运行")).firstMatch
        require(heading.waitForExistence(timeout: 10), "Approval card title missing")
        let settle = Date().addingTimeInterval(10)
        while !allow.isHittable && Date() < settle { usleep(200_000) }
        snapshot("Approval card")
        sleep(3)
        allow.tap()
        sleep(3)
        lock("Second lock")
        require(systemLabel(english ? "All done" : "做完了").waitForExistence(timeout: 30), "Completion missing on lock screen")
        require(card.waitForExistence(timeout: 5), "Completed card title missing")
        snapshot("Completed")
        sleep(3)
    }
}
