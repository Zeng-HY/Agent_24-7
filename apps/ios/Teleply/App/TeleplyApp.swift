import SwiftUI
import TipKit
import UIKit
import TeleplyIsland
import TeleplyModel
import TeleplyState

@main
struct TeleplyApp: App {
    /// iOS's push token and the notifications tapped (Platform/Push.swift).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        if !LaunchOptions.skipsGuidance { try? Tips.configure([.displayFrequency(.immediate)]) }
        Labels.language = Locale.current.language.languageCode?.identifier == "en" ? "en" : "zh-Hans"
        Hints.language = Labels.language
        IslandWords.language = Labels.language
        // The protocol handshake every request carries: X-Teleply-Client: ios/<version> (handoff 3.1).
        TeleplyClient.version = AppVersion.short
        let vault = KeychainVault()
        // The keychain outlives the app; a reinstall starts signed out (plan: 登录).
        vault.forgetAfterReinstall()
        CrashReports.shared.start()
        DiagnosticsLog.shared.note("启动 遥应 \(AppVersion.display)")
        var services = AppServices(
            store: LocalStore(folder: StoreFolder.url()),
            vault: vault,
            transport: LaunchOptions.transport(),
            demo: { DemoHolder.shared.fresh() },
            push: SystemPush(),
            island: SystemIsland(),
            // 新装时默认的站 (shared contract 12-07, item 5): Chinese → 中国大陆, any other language → 海外.
            newInstallLanguage: { Locale.preferredLanguages.first ?? "" })
        services.demoDesk = !LaunchOptions.oldLook
        services.share = MediaGroup.folder.map(ShareFolder.init)
        services.shareDemo = LaunchOptions.usesDemo && LaunchOptions.shareWalk > 0
        // A walk begins like the first time after an update, when the page knows nothing yet.
        if services.shareDemo { services.share?.clear() }
        let model = AppModel(services: services)
        // Renew before notification taps, Live Activity links or scene-phase handlers can start requests.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                   object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { model.willComeToFront() }
        }
        model.warmVoiceServer = { url in
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            URLSession.shared.dataTask(with: request) { _, _, _ in }.resume()
        }
        PushBridge.shared.attach(model)
        model.conversation.backgroundTime = BackgroundTime.begin
        // 诊断测速 times what carries a message or a file (web: the same requests).
        let timed: (String, Duration, String) -> Void = { label, elapsed, outcome in SpeedLog.shared.add(label, elapsed: elapsed, result: outcome, notify: true) }
        model.conversation.timed = timed
        model.workspace.timed = timed
        model.jobs.timed = timed
        if LaunchOptions.usesDemo {
            model.openDemo()
        } else if !LaunchOptions.recordingDemo {
            model.prepareSceneLaunch()
        }
        // A system key can start the app behind another one, before there is any window.
        QuickActionCoordinator.shared.model = model
        KeyVoice.shared.model = model
        model.voiceIdentityChanged = { KeyVoice.shared.forget() }
        // The phone's own panel fades over the new page (GrownPanel). The iPad's sheet slides away by itself.
        if UIDevice.current.userInterfaceIdiom == .phone {
            model.underPanel = { change in
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet, change)
            }
        }
        model.unsentPlaced = { KeyVoice.shared.placed($0) }
        VoiceCards.clearLeftovers()
        #if DEBUG
        Stalls.watch()
        if LaunchOptions.usesDemo { QuickActionCoordinator.shared.hearWalks() }
        if LaunchOptions.unhurried { KeyVoice.shared.countdown = LaunchOptions.countdown }
        #endif
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
