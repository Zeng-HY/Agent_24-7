import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

struct NotificationGuide: ViewModifier {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("guide.notification") private var seen = false
    @State private var shown = false
    @State private var checking = true
    @State private var working = false
    @State private var island = false
    @State private var failure: String?

    private var eligible: Bool {
        model.screen == .chats && model.device != nil && model.account != nil && !model.expired &&
            !chrome.settings && scenePhase == .active && !model.fixture && !LaunchOptions.skipsGuidance
    }

    func body(content: Content) -> some View {
        content.environment(\.guideTipsAllowed, model.recording == nil && !checking && !shown)
        .task(id: eligible) {
            guard eligible, !seen else { checking = false; return }
            checking = true
            let permission = await SystemPush().permission()
            guard !Task.isCancelled, eligible else { return }
            checking = false
            guard Onboarding.notification(seen: seen, notAsked: permission == .notAsked,
                                          preview: LaunchOptions.skipsGuidance) else { return }
            shown = true
        }
        .sheet(isPresented: $shown) {
            VStack(spacing: 16) {
                Image(systemName: island ? "iphone" : "bell.badge").font(.largeTitle)
                Text(island ? LK("也打开灵动岛吗？") : LK("要在锁屏上看到助手的提醒吗？"))
                    .font(.title2.bold())
                if !island { Text("助手等你批准、做完的时候，用通知叫你。") }
                if let failure {
                    Text(L(failure)).foregroundStyle(.secondary)
                    Button("完成") { shown = false }
                } else if working { ProgressView() }
                else {
                    Button(island ? LK("打开灵动岛") : LK("打开通知")) {
                        working = true
                        Task { await enable() }
                    }.buttonStyle(PillStyle(kind: .primary))
                    Button("以后再说") { shown = false }
                }
            }
            .multilineTextAlignment(.center).padding(24)
            .presentationDetents([.medium, .large])
            .interactiveDismissDisabled(working)
            .onAppear { seen = true }
        }
    }

    private func enable() async {
        defer { working = false }
        if island {
            await model.islandSetWanted(true)
            shown = false
            return
        }
        let islandAvailable = islandDisplayAvailable
        if islandAvailable { SystemIsland.holdUntilGuideChoice() }
        await model.pushTurnOn()
        if model.push.phase != .on, let note = model.push.note {
            failure = note
            return
        }
        await model.islandReadEnabled()
        guard model.push.phase == .on, model.island.enabled == true, !SystemIsland().wanted(),
              islandAvailable else { shown = false; return }
        island = true
    }

    private var islandDisplayAvailable: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { scene in
            scene.windows.contains { window in
                let inset = window.safeAreaInsets
                return window.isKeyWindow && max(inset.top, max(inset.left, inset.right)) >= 59
            }
        }
    }
}
