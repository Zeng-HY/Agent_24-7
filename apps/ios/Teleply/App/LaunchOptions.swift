import Foundation
import SwiftUI
import Synchronization
import TeleplyDemo
import TeleplyModel

/// Launch switches for the screenshot tour (plan: 云端检查). Only debug builds read them; a TestFlight build
/// always talks to the real service and follows the 外观 setting.
enum LaunchOptions {
    nonisolated private static func flag(_ name: String) -> Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(name)
        #else
        return false
        #endif
    }

    static var debugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var skipsGuidance: Bool {
        recordingDemo || usesDemo || unreachable || globalShots || siteShots || storeShots || agentsDemo || filesDemo || forceNarrow || flag("-TeleplyAppearance")
    }

    /// -TeleplyRecordingDemo, or TELEPLY_RECORDING_DEMO=1 in the environment: PreviewRecording sets both (build
    /// 6b0ea5f1's Chinese take came up as an ordinary first launch, introduction and all).
    nonisolated static var recordingDemo: Bool {
        #if DEBUG
        return flag("-TeleplyRecordingDemo") || ProcessInfo.processInfo.environment["TELEPLY_RECORDING_DEMO"] == "1"
        #else
        return false
        #endif
    }

    /// -TeleplyDemo: open on the local demo's 登录 instead of the service.
    static var usesDemo: Bool { flag("-TeleplyDemo") }

    /// -TeleplyDemoUnreachable: the service cannot be reached, for the "连不上服务器" screenshots.
    static var unreachable: Bool { flag("-TeleplyDemoUnreachable") }

    /// -TeleplyDemoSite: the local demo as the website's pictures show it, DeepSeek alone (DemoSite).
    nonisolated static var siteShots: Bool { flag("-TeleplyDemoSite") }

    nonisolated static var globalShots: Bool { flag("-TeleplyDemo") && flag("-TeleplyDemoStore") }
    nonisolated static var storeVoice: Bool { globalShots && flag("-TeleplyDemoStoreVoice") }

    /// -TeleplyStoreShots: the App Store pictures (ScreenshotTour.testStoreShotsChinese/English): the demo's notice
    /// line ("示例模式，未连接电脑") is left out. Debug builds only, like the switches above.
    nonisolated static var storeShots: Bool { flag("-TeleplyStoreShots") }

    /// -TeleplyDemoAgents: the local demo also offers the fake `testing` helper (handoff 3.7), so the new assistant can
    /// be looked at without a real computer. Off by default: the screenshots' rows and tree stay as 0.8.0 had them.
    nonisolated static var agentsDemo: Bool { flag("-TeleplyDemoAgents") }

    /// -TeleplyDemoFiles: the local demo also lists 文件预览示例 (file-preview design §6.1). Off by default, so the
    /// screenshot tour's rows stay as they were.
    nonisolated static var filesDemo: Bool { flag("-TeleplyDemoFiles") }

    /// -TeleplyOldLook: the list as it was before the phone's own first page (docs/ios-desk/design.md §1), for the tour that
    /// was made of it. The website's, the App Store's and the recording's pictures keep it too until they are made anew.
    nonisolated static var oldLook: Bool { flag("-TeleplyOldLook") || siteShots || globalShots || storeShots || recordingDemo }

    /// -TeleplyFakeVoice "<words>": holding something down hears these words instead of the microphone (DeskTour).
    static var fakeVoice: String? {
        #if DEBUG
        // An empty simulated transcript has no levels. nil would request the real microphone.
        if usesDemo && flag("-TeleplyDemoSilentHold") { return "" }
        return UserDefaults.standard.string(forKey: "TeleplyFakeVoice").flatMap { $0.isEmpty ? nil : $0 }
        #else
        return nil
        #endif
    }

    /// -TeleplyUnhurried: for the simulated finger, which needs a second or two for every look at the screen: words just said can be
    /// taken back for twelve seconds, and what the sample's computer is doing at the start takes four times as long.
    nonisolated static var unhurried: Bool { flag("-TeleplyUnhurried") }

    /// -TeleplyStillDust: the gold bar and its dust draw one frame and rest, as with 减弱动态效果, for the simulated finger.
    nonisolated static var stillDust: Bool { flag("-TeleplyStillDust") }

    /// -TeleplyForceNarrow: the iPad screenshot tour's narrow window, drawn as a phone-wide column on an iPad.
    static var forceNarrow: Bool { flag("-TeleplyForceNarrow") }

    /// The phone's language is English, for the words in those pictures.
    nonisolated static var english: Bool { Locale.preferredLanguages.first?.hasPrefix("en") == true }

    /// How the app talks to the service: URLSession with connection recovery and per-request diagnostics; for the screenshots
    /// a demo service that is down.
    static func transport() -> any RelayTransport {
        if unreachable { return DemoTransport(unreachable: true) }
        let sessions = URLSessionTransport(log: .shared)
        return FreshConnections(base: LoggedTransport(base: sessions, log: .shared), pools: sessions)
    }

    /// -TeleplyAppearance light|dark overrides 外观 for the screenshots.
    static var colorScheme: ColorScheme? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "TeleplyAppearance") {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// The local demo's computer for this run of the app (开发者选项 → 本地示例): each opening starts a fresh one;
/// 示例网络 changes how it answers, also for the one in use.
nonisolated final class DemoHolder: Sendable {
    static let shared = DemoHolder()
    private let world = Mutex<DemoWorld?>(nil)
    private let chosen = Mutex(DemoNetwork.instant)

    func fresh() -> any RelayTransport {
        let next = LaunchOptions.siteShots
            ? DemoWorld(site: DemoSite(english: LaunchOptions.english))
            : DemoWorld(store: LaunchOptions.globalShots ? DemoStore(english: LaunchOptions.english) : nil, testingAgent: LaunchOptions.agentsDemo, filesDemo: LaunchOptions.filesDemo,
                        desk: LaunchOptions.oldLook ? nil : DemoDesk(english: LaunchOptions.english, pace: LaunchOptions.unhurried ? 12 : 1))
        next.network = chosen.withLock { $0 }
        world.withLock { $0 = next }
        return DemoTransport(world: next)
    }

    var network: DemoNetwork {
        get { chosen.withLock { $0 } }
        set {
            chosen.withLock { $0 = newValue }
            world.withLock { $0?.network = newValue }
        }
    }
}

enum AppVersion {
    /// "0.2.0（3）": the version and the build number TestFlight shows.
    static var display: String {
        "\(short)（\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")）"
    }

    /// "0.2.0".
    static var short: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}
