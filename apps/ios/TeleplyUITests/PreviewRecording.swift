import XCTest

final class PreviewRecording: XCTestCase {
    @MainActor func testPreviewChinese() { record(english: false) }
    @MainActor func testPreviewEnglish() { record(english: true) }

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

    @MainActor private func record(english: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func systemLabel(_ text: String) -> XCUIElement {
            system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        let title = english ? "Test offline retries" : "验证断网重试"
        app.launchArguments = ["-TeleplyRecordingDemo", "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                               "-AppleLocale", english ? "en_US" : "zh_CN"]
        app.launch()
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        require(row.waitForExistence(timeout: 30), "Conversation list did not appear")
        let notice = systemLabel("Apple Intelligence")
        for _ in 0..<30 where notice.exists { sleep(1) }
        require(!notice.exists, "System notice still covers the list")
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
            let bottom = system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            bottom.press(forDuration: 0.1, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
            require(app.wait(for: .runningForeground, timeout: 30), "Card tap and unlock did not open the app")
        }
        let allow = app.buttons.matching(NSPredicate(format: "label IN %@", english ? ["Allow Once"] : ["允许一次", "仅允许本次"])).firstMatch
        require(allow.waitForExistence(timeout: 30), "Approval button missing after opening card")
        snapshot("Approval card")
        sleep(2)
        allow.tap()
        sleep(3)
        lock("Second lock")
        require(systemLabel(english ? "All done" : "做完了").waitForExistence(timeout: 30), "Completion missing on lock screen")
        require(card.waitForExistence(timeout: 5), "Completed card title missing")
        snapshot("Completed")
        sleep(3)
    }
}
