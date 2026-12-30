import UIKit
import XCTest

/// The walks through the sample computer begin here. Only the login, the system's own menus and the text boxes are looked for by
/// their words; everything else goes by the names in the views.
class WalkCase: XCTestCase {
    private var missed = 0

    /// What the screen shows when something is missed, and once more four seconds later: still on its way, or really wrong.
    override func record(_ issue: XCTIssue) {
        missed += 1
        if missed <= 2, Thread.isMainThread {
            let test = name.split(separator: " ").last.map { String($0.filter { $0.isLetter || $0.isNumber }) } ?? "test"
            let page = "missed-\(test)-\(missed)"
            MainActor.assumeIsolated {
                keepPicture(XCUIScreen.main.screenshot(), page + "-now", in: self)
                Thread.sleep(forTimeInterval: 4)
                keepPicture(XCUIScreen.main.screenshot(), page + "-later", in: self)
            }
        }
        super.record(issue)
    }

    /// [voice]: a hold hears these words; empty, it hears nothing at all.
    /// [unhurried]: the sample's tasks keep running while a slow simulator is being looked at.
    /// [family]: some conversations of the sample stand under others.
    /// [levels]: open conversations of the sample offer levels too.
    /// [folders]: one project of the sample has lost its folder, and another folder goes away when a message comes for it.
    /// [living]: the dust of the gold bar moves. It rests otherwise, so that the finger need not wait and pictures can be compared.
    /// [share]: so many files are at hand for the system's share sheet; [pictures]: photos instead of recordings.
    /// [mixed]: they are handed over in every way another app may choose, not only as files; [said]: the sheet asks what they are.
    /// [countdown]: so many seconds the words of 语音提问 stand there before they go out.
    /// [deaf]: SwiftUI says nothing of the keyboard to the panel of a new conversation.
    @MainActor func launch(_ variant: String = "light", voice: String? = nil, unhurried: Bool = false, failFast: Bool = false,
                           family: Bool = false, levels: Bool = false, folders: Bool = false, living: Bool = false,
                           share: Int = 0, pictures: Bool = false, mixed: Bool = false, said: Bool = false,
                           countdown: Int = 0, deaf: Bool = false, hiccup: Double = 0) -> Walk {
        continueAfterFailure = !failFast
        // The walk before this one may have left it lying down.
        if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        // Xcode has the app repeat every line of the system's log to it. The tester's own questions write one for each element they
        // look at, and on a busy machine the app stood still for half a minute over them (12-29).
        app.launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        let english = variant == "en"
        var arguments = ["-TeleplyDemo", "-TeleplyAppearance", variant.hasPrefix("dark") ? "dark" : "light",
                         "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN"]
        if let voice {
            arguments += voice.isEmpty ? ["-TeleplyDemoSilentHold"] : ["-TeleplyFakeVoice", voice]
        }
        if unhurried { arguments.append("-TeleplyUnhurried") }
        if family { arguments.append("-TeleplyDemoFamily") }
        if levels { arguments.append("-TeleplyDemoLevels") }
        if folders { arguments.append("-TeleplyDemoFolders") }
        if !living { arguments.append("-TeleplyStillDust") }
        if share > 0 { arguments += ["-TeleplyShareWalk", String(share)] }
        if pictures { arguments.append("-TeleplySharePictures") }
        if mixed { arguments.append("-TeleplyShareMixed") }
        if said { arguments.append("-TeleplyShareSaid") }
        if countdown > 0 { arguments += ["-TeleplyCountdown", String(countdown)] }
        if deaf { arguments.append("-TeleplyDeafPanel") }
        if hiccup > 0 { arguments += ["-TeleplyHiccup", String(hiccup)] }
        if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
            arguments += ["-TeleplyStalls", folder + "/stalls.txt"]
        }
        if variant == "inbox" { arguments.append("-TeleplyTestInbox") }
        if variant == "example" { arguments.append("-TeleplyExampleNote") }
        if variant == "pdf" { arguments.append("-TeleplyTestPDF") }
        if variant == "large" { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launchArguments = arguments
        app.launch()
        let walk = Walk(self, app, variant)
        let enter = english ? "Open Sample" : "进入示例"
        let login = app.buttons[enter].firstMatch
        guard walk.wait(login, enter, timeout: 40) else { return walk }
        walk.tapElement(login, enter)
        let computer = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", english ? "Home PC" : "家里的电脑")).firstMatch
        // Whichever comes first. A tired machine took 22 s over the list of computers, and the walk went on without one (12-30).
        let end = Date(timeIntervalSinceNow: 90)
        while !walk.element("home").exists, !computer.exists, Date() < end { Thread.sleep(forTimeInterval: 0.5) }
        if !walk.element("home").exists { walk.tapElement(computer, "computer") }
        _ = walk.ready("home", timeout: 30)
        _ = walk.ready("main.suggestion.0", timeout: 40)
        if UIDevice.current.userInterfaceIdiom == .phone, walk.listStands { XCTFail("The list stands open at the start") }
        walk.settle()
        return walk
    }
}

/// A picture of the whole screen: with the results, and as a file in the folder SHOTS_DIR names.
@MainActor private func keepPicture(_ shot: XCUIScreenshot, _ page: String, in test: XCTestCase) {
    let system = ProcessInfo.processInfo.operatingSystemVersion
    let name = "desk-\(page)-iOS\(system.majorVersion).\(system.minorVersion)"
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    test.add(attachment)
    if let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty {
        do { try shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
        catch { print("Could not save \(name): \(error)") }
    }
}

@MainActor final class Walk {
    let test: XCTestCase
    let app: XCUIApplication
    let variant: String

    init(_ test: XCTestCase, _ app: XCUIApplication, _ variant: String) {
        self.test = test
        self.app = app
        self.variant = variant
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func words(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func labelled(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func settle() { Thread.sleep(forTimeInterval: 0.45) }

    func wait(_ target: XCUIElement, _ name: String, timeout: TimeInterval = 12) -> Bool {
        // Looked at first: waiting takes a second even for what is there already. And looked at last: a machine that stands still for
        // many seconds has hardly looked at all in the time it had.
        guard target.exists || target.waitForExistence(timeout: timeout) || target.exists else {
            XCTFail("Missing \(name)")
            return false
        }
        return true
    }

    func ready(_ id: String, timeout: TimeInterval = 12) -> XCUIElement? {
        let target = element(id)
        return wait(target, id, timeout: timeout) ? target : nil
    }

    /// Where something stands that goes away by itself after a few seconds. On a tired machine it may be gone before it is measured, and that
    /// is no fault of the app.
    func brief(_ id: String, timeout: TimeInterval = 4) -> CGRect? {
        let target = element(id)
        guard target.waitForExistence(timeout: timeout) else { return nil }
        return (try? target.snapshot())?.frame
    }

    func gone(_ id: String, _ what: String, timeout: TimeInterval = 12) {
        let target = element(id)
        if !target.exists || target.waitForNonExistence(timeout: timeout) { return }
        Thread.sleep(forTimeInterval: 1)
        if target.exists { XCTFail(what) }
    }

    /// Where [target] rests, its middle inside of the window. The tester has a question of its own for what a finger can reach. For
    /// seconds after something was closed it calls covered what a finger reaches at once, and it ended whole walks over it (12-29): it is
    /// not asked. What really lies under something else shows in the next step.
    private func rest(_ target: XCUIElement) -> CGRect? {
        var last = CGRect.null
        for _ in 0..<40 {
            if target.exists {
                let now = target.frame
                if now == last, seen(now) { return now }
                last = now
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    private func seen(_ frame: CGRect) -> Bool { !frame.isEmpty && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }

    /// It stands in the part of a list between its head and its foot.
    func inList(_ target: XCUIElement) -> Bool {
        guard target.exists else { return false }
        let frame = target.frame
        return !frame.isEmpty && app.frame.insetBy(dx: 0, dy: 120).contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    func hittable(_ target: XCUIElement, _ name: String) -> Bool {
        guard wait(target, name) else { return false }
        guard rest(target) != nil else {
            XCTFail("Cannot tap \(name)")
            return false
        }
        return true
    }

    func tapElement(_ target: XCUIElement, _ name: String) {
        guard wait(target, name) else { return }
        guard let frame = rest(target) else { return XCTFail("Cannot tap \(name)") }
        point(frame.midX, frame.midY).tap()
        settle()
    }

    func tap(_ id: String) { tapElement(element(id), id) }
    func tapLabel(_ label: String) { tapElement(app.buttons[label].firstMatch, label) }

    func type(_ text: String, in box: XCUIElement) {
        tapElement(box, "text field")
        let tip = app.buttons["Continue"].firstMatch
        if tip.exists { tapElement(tip, "the keyboard's own hint") }
        box.typeText(text)
        settle()
    }

    /// Slowly over the glass and still at the end, so that nothing glides on.
    func drag(from start: XCUICoordinate, dx: CGFloat = 0, dy: CGFloat = 0) {
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.4)
        settle()
    }

    /// A place in the window, both from 0 to 1.
    func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// A place in the window, in points.
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { at(0, 0).withOffset(CGVector(dx: x, dy: y)) }

    /// A quick pull that begins in the middle of [target].
    func pull(_ target: XCUIElement, dx: CGFloat = 0, dy: CGFloat = 0) {
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
        settle()
    }

    /// Presses a system key ("voice", "newChat", …): the app hears of it as it would from the system, and nothing is touched on screen.
    func key(_ action: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(("com.pocketagentdesk.teleply.key." + action) as CFString), nil, nil, true)
        settle()
    }

    /// The simulator's own slow animations, ten times as slow. The clocks of the app go on as ever.
    func slow(_ on: Bool) {
        typealias Register = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> UInt32
        typealias SetState = @convention(c) (Int32, UInt64) -> UInt32
        typealias Post = @convention(c) (UnsafePointer<CChar>) -> UInt32
        let here = UnsafeMutableRawPointer(bitPattern: -2), name = "com.apple.UIKit.SimulatorSlowMotionAnimationState"
        guard let register = dlsym(here, "notify_register_check"), let state = dlsym(here, "notify_set_state"),
              let post = dlsym(here, "notify_post") else { return XCTFail("No notifications") }
        var token: Int32 = 0
        guard unsafeBitCast(register, to: Register.self)(name, &token) == 0 else { return XCTFail("No slow animations") }
        _ = unsafeBitCast(state, to: SetState.self)(token, on ? 1 : 0)
        _ = unsafeBitCast(post, to: Post.self)(name)
        Thread.sleep(forTimeInterval: 0.5)
        if let drag = dlsym(here, "UIAnimationDragCoefficient") {
            print("Animations take \(unsafeBitCast(drag, to: (@convention(c) () -> Float).self)()) times as long")
        }
    }

    /// One movement of the film: its name and its time stand in the log, and it has [seconds] to come to rest.
    func film(_ name: String, _ seconds: TimeInterval = 7, _ action: () -> Void) {
        print(String(format: "FILM %.3f %@", Date().timeIntervalSince1970, name))
        action()
        Thread.sleep(forTimeInterval: seconds)
        print(String(format: "FILM %.3f -", Date().timeIntervalSince1970))
    }

    /// A finger on [id], by its place and at once.
    func touch(_ id: String) {
        guard let frame = ready(id)?.frame else { return }
        point(frame.midX, frame.midY).tap()
    }

    // MARK: The gold bar

    /// Where the bar [id] draws its stop [index] of [count]: the knob's middle stands 18 points inside either end.
    private func stop(_ id: String, _ index: Int, of count: Int) -> XCUICoordinate? {
        guard let bar = ready(id) else { return nil }
        let frame = bar.frame
        return point(frame.minX + 18 + (frame.width - 36) * CGFloat(index) / CGFloat(max(1, count - 1)), frame.midY)
    }

    func tapStop(_ id: String, _ index: Int, of count: Int) {
        stop(id, index, of: count)?.tap()
        settle()
    }

    func slide(_ id: String, from: Int, to: Int, of count: Int) {
        guard let start = stop(id, from, of: count), let end = stop(id, to, of: count) else { return }
        let before = element(id).value as? String
        for _ in 0..<2 {
            let begun = Date()
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            settle()
            // A machine that takes that long over one finger may lose it on the way (12-30). Only then it is sent once more.
            guard Date().timeIntervalSince(begun) > 5, element(id).value as? String == before else { return }
        }
    }

    /// The model row and the bar under it say the same.
    func shows(_ place: String, _ model: String, _ level: String, bar: String? = nil, _ what: String) {
        let label = "模型与推理强度：\(model) \(level)"
        let row = element(place + ".model")
        guard wait(row, place + ".model") else { return }
        if row.label != label && !row.wait(for: \.label, toEqual: label, timeout: 8) {
            XCTFail("\(what): “\(row.label)” instead of “\(label)”")
        }
        let rail = element(place + ".effort")
        guard wait(rail, place + ".effort") else { return }
        let value = rail.value as? String ?? ""
        if value != (bar ?? level) { XCTFail("\(what): the bar says “\(value)” instead of “\(bar ?? level)”") }
    }

    // MARK: The panel of a new conversation

    /// The panel's own button, never the main page's behind it.
    func onPanel(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT identifier BEGINSWITH %@", label, "main.")).firstMatch
    }

    /// In the table of models. [open]: the table stands there already.
    func pickModel(_ name: String, open: Bool = false) {
        if !open { tap("new.model") }
        tapLabel(name)
        let row = app.buttons["自动"].firstMatch
        if row.exists && !row.waitForNonExistence(timeout: 8) { XCTFail("The table of models stayed after \(name)") }
        settle()
    }

    /// The free strip over the panel's assistants, once the panel has come to rest. On a tired machine it may still be under the screen, and
    /// a pull that begins there is the phone's own sign for another app (12-30).
    func panelHead() -> XCUICoordinate? {
        let source = element("new.source.codex")
        guard wait(source, "new.source.codex") else { return nil }
        var place = source.frame
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.4)
            guard source.exists else { return nil }
            let now = source.frame
            if now == place, now.maxY < app.frame.maxY - 60 { break }
            place = now
        }
        // Lying down the panel begins right at the edge, where a pull brings the notifications of the phone.
        return point(app.frame.midX, max(60, place.minY - 16))
    }

    func closePanel() {
        let source = element("new.source.codex")
        for _ in 0..<3 where source.exists {
            guard let head = panelHead() else { break }
            head.press(forDuration: 0.05, thenDragTo: at(0.5, 0.96))
            settle()
            if source.waitForNonExistence(timeout: 2) { break }
        }
        if source.exists { XCTFail("The panel did not close") }
        settle()
    }

    /// The panel stands at the foot of the screen, without a keyboard. [covered]: under the list of folders its head is not to be found.
    func onTheGround(_ what: String, covered: Bool = false) {
        noKeyboard(what)
        guard let foot = ready("new.send")?.frame else { return }
        let below = app.frame.maxY - foot.maxY
        if below < 14 || below > 60 { XCTFail("\(what): the panel's foot ends \(Int(below)) points over the edge of the screen") }
        guard !covered, let head = ready("new.source.codex")?.frame else { return }
        if head.minY < app.frame.height * 0.3 { XCTFail("\(what): the panel reaches up to \(Int(head.minY))") }
    }

    /// The keyboard is there and the panel's foot stands on it: not under it, and not so high that it covers the lines above.
    func onTheKeyboard(_ what: String) {
        let keys = app.keyboards.firstMatch, send = element("new.send")
        guard keys.waitForExistence(timeout: 40) else { return XCTFail("No keyboard: \(what)") }
        guard wait(send, "new.send, \(what)") else { return }
        var gap: CGFloat = 0
        for _ in 0..<10 {
            gap = keys.frame.minY - send.frame.maxY
            if gap >= -2 && gap <= 60 { return }
            settle()
        }
        XCTFail("\(what): the foot of the panel stands \(Int(gap)) points over the keyboard")
    }

    /// Every row of a new conversation can be seen over the button that sends: long words push none of them under it. In the largest type
    /// they may.
    func inSight(_ what: String) {
        guard !UIScreen.main.traitCollection.preferredContentSizeCategory.isAccessibilityCategory else { return }
        let send = element("new.send").frame.minY
        var over: CGFloat = 0
        for id in ["new.project", "new.model", "new.effort", "new.permission"] {
            let row = element(id)
            guard row.exists else { continue }
            let frame = row.frame
            if frame.maxY > send + 1 { XCTFail("\(what): \(id) ends at \(Int(frame.maxY)), the button that sends begins at \(Int(send))") }
            if frame.minY < over - 8 { XCTFail("\(what): \(id) begins at \(Int(frame.minY)), over the end of the one before at \(Int(over))") }
            over = frame.maxY
        }
    }

    // MARK: The pages

    /// From an open conversation back to the main page: the list, and the pencil at its foot.
    func backToMain() {
        settle()
        tap("page.directory")
        tap("directory.new")
        _ = ready("main.box", timeout: 8)
        gone("page.title", "The conversation is still there")
        settle()
    }

    /// The list on the left is open. The tester also finds what is hidden from VoiceOver: the head and the foot of the closed list are there
    /// for it at any time (12-30). Only the rows are not.
    var listStands: Bool { element("directory.recent").exists }

    /// The list on the left, all the way in.
    func openList() {
        tap(element("page.directory").exists ? "page.directory" : "home.directory")
        _ = hittable(element("directory.recent"), "the list on the left")
        settle()
    }

    /// From an open conversation to the list on the left, and the row of [key] in 最近.
    func row(_ key: String) -> XCUIElement {
        if !listStands { tap(element("page.directory").exists ? "page.directory" : "home.directory") }
        let row = element("directory.recent." + key)
        _ = hittable(row, key)
        return row
    }

    /// The row of [key] under its [project] in the list on the left, for one that is not among the recent ones.
    func row(_ key: String, in project: String) -> XCUIElement {
        if !listStands { tap(element("page.directory").exists ? "page.directory" : "home.directory") }
        let row = element("directory.chat." + key), folder = app.buttons[project].firstMatch
        func reach(_ target: XCUIElement) {
            for _ in 0..<4 where !inList(target) { drag(from: at(0.4, 0.7), dy: -220) }
        }
        if !row.exists {
            reach(folder)
            tapElement(folder, project)
        }
        reach(row)
        _ = hittable(row, key)
        return row
    }

    /// [what] was not meant to open anything. What it opened is left again, so that the rest can still be looked at.
    func stillMain(_ what: String) {
        if element("page.title").exists {
            XCTFail("\(what) also opened a conversation")
            backToMain()
        }
        if app.sheets.firstMatch.exists || app.alerts.firstMatch.exists || element("new.send").exists {
            XCTFail("\(what) also opened a panel")
        }
    }

    func noKeyboard(_ what: String) {
        if app.keyboards.firstMatch.exists { XCTFail("\(what) left the keyboard on the screen") }
    }

    // MARK: Pictures

    func pressAndSnap(_ target: XCUIElement, _ name: String, _ page: String) {
        guard hittable(target, name) else { return }
        duringHold(page, duration: 6, delay: 1.2)
        target.press(forDuration: 6)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func duringHold(_ page: String, duration: TimeInterval, delay: TimeInterval) {
        let start = Date()
        // The timer must run during the synchronous gesture. Only the screen and attachment belong to the main actor.
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            DispatchQueue.main.async { [self] in
                let shot = XCUIScreen.main.screenshot()
                if Date().timeIntervalSince(start) >= duration { XCTFail("Late hold screenshot: \(page)") }
                save(shot, page)
            }
        }
    }

    func snap(_ page: String) { save(XCUIScreen.main.screenshot(), page) }

    /// How much of the empty room over the gold bar is warmer than grey: its light and its dust. Without them it is nothing.
    func warmth() -> Double {
        let now = air()
        let warm = stride(from: 0, to: now.count, by: 4).filter { Int(now[$0]) - Int(now[$0 + 2]) > 6 }.count
        return Double(warm) / Double(max(1, now.count / 4))
    }

    /// How much of it changes within a moment: the dust that floats.
    func stir() -> Double {
        let before = air()
        Thread.sleep(forTimeInterval: 0.7)
        let after = air()
        guard before.count == after.count else { return 0 }
        let moved = stride(from: 0, to: after.count, by: 4).filter { i in
            (0..<3).contains { abs(Int(before[i + $0]) - Int(after[i + $0])) > 8 }
        }.count
        return Double(moved) / Double(max(1, after.count / 4))
    }

    /// The room between the last row and the model's name, four bytes a point.
    private func air() -> [UInt8] {
        guard let image = UIImage(data: XCUIScreen.main.screenshot().pngRepresentation)?.cgImage else { return [] }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { room -> Bool in
            guard let context = CGContext(data: room.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [] }
        return Array(bytes[(height * 64 / 100 * width * 4)..<(height * 79 / 100 * width * 4)])
    }

    private func save(_ shot: XCUIScreenshot, _ page: String) { keepPicture(shot, "\(page)-\(variant)", in: test) }
}
