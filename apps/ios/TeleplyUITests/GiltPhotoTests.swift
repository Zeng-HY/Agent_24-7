import XCTest

/// Run on the simulator with the sample computer. Never select or send a photo.
final class GiltPhotoTests: XCTestCase {
    @MainActor func testEmptyEditorSurvivesPickingThenCancelAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-TeleplyDemo", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 12))
            element.tap()
        }
        tap(button("进入示例"))
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "家里的电脑")).firstMatch
        if computer.waitForExistence(timeout: 3) { computer.tap() }
        let page = app.descendants(matching: .any)["home.thing.obj:paper"].firstMatch
        tap(page)
        let input = button("page.bar.text")
        XCTAssertTrue(input.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 0.6)
        input.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<2 {
            tap(button("添加附件或引用"))
            Thread.sleep(forTimeInterval: 0.8)
            tap(button("手机照片"))
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 8))
            Thread.sleep(forTimeInterval: 10)
            XCTAssertTrue(cancel.isHittable)
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            XCTAssertTrue(button("添加附件或引用").waitForExistence(timeout: 5))
        }
    }
}
