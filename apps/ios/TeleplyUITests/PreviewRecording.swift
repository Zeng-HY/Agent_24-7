import XCTest

/// The App Store preview's raw footage (marketing/preview-video/storyboard.md). ci-check.sh `video` runs the warm-up,
/// then the recording of the same language under `simctl io recordVideo`; no other mode runs these tests.
final class PreviewRecording: XCTestCase {
    @MainActor func testPreviewChinese() { record(english: false) }
    @MainActor func testPreviewEnglish() { record(english: true) }
    /// Not filmed. iOS asks on the lock screen card itself whether 遥应 may show Live Activities: 允许 the first time,
    /// then once more "continue to allow?" with 始终允许 (build 6b0ea5f1 filmed the second). Until answered the card's
    /// timer reads "1:--". A fresh simulator also leaves "Ready for Apple Intelligence" on the lock screen.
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

    @MainActor private func unlockToHome() {
        XCUIDevice.shared.press(.home)
        sleep(1)
        swipeUp()
        sleep(1)
    }

    /// The recording demo, open on its list, with the simulator's own notice gone from the top. A launch that comes
    /// up as an ordinary first launch (no demo) is closed and tried again.
    @MainActor private func openDemo(english: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TeleplyRecordingDemo", "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                               "-AppleLocale", english ? "en_US" : "zh_CN"]
        app.launchEnvironment["TELEPLY_RECORDING_DEMO"] = "1"
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", english ? "Test offline retries" : "验证断网重试")).firstMatch
        for attempt in 1...3 {
            app.launch()
            if row.waitForExistence(timeout: 25) { break }
            snapshot("Launch \(attempt) without the demo list")
            require(attempt < 3, "Conversation list did not appear")
            app.terminate()
            sleep(2)
        }
        let notice = systemLabel("Apple Intelligence")
        for _ in 0..<30 where notice.exists { sleep(1) }
        require(!notice.exists, "System notice still covers the list")
        return app
    }

    @MainActor private func clearNotice() {
        let notice = systemLabel("Apple Intelligence")
        guard notice.waitForExistence(timeout: 3) else { return }
        notice.swipeLeft()
        let clear = springboard().buttons.matching(NSPredicate(format: "label IN %@", ["清除", "Clear"])).firstMatch
        if clear.waitForExistence(timeout: 3) { clear.tap() }
        sleep(1)
    }

    @MainActor private func warmUp(english: Bool) {
        continueAfterFailure = false
        // Exact words: 不允许 / Don't Allow sit right next to them.
        let answers = english ? ["Always Allow", "Allow"] : ["始终允许", "总是允许", "允许"]
        for round in 1...3 {
            let app = openDemo(english: english)
            lock("Warm-up lock \(round)")
            let question = springboard().buttons.matching(NSPredicate(format: "label IN %@", answers)).firstMatch
            let asked = question.waitForExistence(timeout: 15)
            if asked {
                question.tap()
                sleep(1)
            }
            clearNotice()
            snapshot("Warm-up round \(round)")
            unlockToHome()
            app.terminate()
            sleep(1)
            if !asked { return }  // a round without a question: the phone has stopped asking
        }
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
        // The card opens the app on its list, which then slides to the conversation; the conversation's buttons are
        // in the page before it is on screen (builds 6b0e9b89 and 6b0ea5f1 showed the card for half a second), so
        // wait for the list to leave, then for the card, then let it be seen.
        let search = app.textFields[english ? "Search conversation titles or folders" : "搜索对话标题或文件夹"]
        let pushed = Date().addingTimeInterval(10)
        while search.exists && search.isHittable && Date() < pushed { usleep(200_000) }
        let allow = app.buttons.matching(NSPredicate(format: "label IN %@", english ? ["Allow Once"] : ["允许一次", "仅允许本次"])).firstMatch
        require(allow.waitForExistence(timeout: 30), "Approval button missing after opening card")
        let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", english ? "Codex Wants to Run" : "Codex 想运行")).firstMatch
        require(heading.waitForExistence(timeout: 10), "Approval card title missing")
        let settle = Date().addingTimeInterval(10)
        while !allow.isHittable && Date() < settle { usleep(200_000) }
        sleep(1)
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
