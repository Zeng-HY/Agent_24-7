import AVFoundation
import Speech
import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// 设置 → 通知: native Teleply push switch, Live Activity (Dynamic Island) switch, and system notification settings.
struct NotifySettingsView: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let push = model.push
        List {
            Section {
                Toggle("推送通知", isOn: Binding(get: { push.phase == .on || (model.pushWanted && push.syncError != nil) }, set: { switchTo($0) }))
                    .tint(.green)
                    .disabled(push.working || push.phase == .checking || push.phase == .unavailable)
                if model.pushWanted, let failure = push.syncError {
                    Text(L("通知登记失败") + "：" + L(failure)).foregroundStyle(.red)
                    Button("重新登记") { Task { await model.pushTurnOn() } }.disabled(push.working)
                }
                if push.phase == .on {
                    Button("发一条测试通知") { Task { await model.testNotification() } }.disabled(push.working)
                    if push.working { ProgressView() }
                }
                Toggle("灵动岛", isOn: Binding(get: { model.island.wanted }, set: { on in
                    Task { await model.islandSetWanted(on) }
                }))
                .tint(.green)
                .disabled(push.phase != .on || model.island.working || model.island.enabled == false)
            } footer: {
                if let note = push.note {
                    Text(L(note))
                        .task(id: note) { AccessibilityNotification.Announcement(L(note)).post() }
                } else if push.phase == .unavailable {
                    Text("服务器还没开通遥应通知")
                } else if model.island.enabled == false {
                    Text(L(UIDevice.current.userInterfaceIdiom == .pad
                            ? "这台 iPad 没有可用的实时活动。"
                            : "系统里关了遥应的实时活动：到系统设置 → 遥应 里打开。"))
                }
            }
            .listRowBackground(Palette.controlFill)
            Section {
                Button("系统通知设置") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                }
                .foregroundStyle(Palette.ink)
            }
            .listRowBackground(Palette.controlFill)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.pushRefresh()
            await model.islandReadEnabled()
        }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.pushRefresh() } } }
    }

    private func switchTo(_ on: Bool) {
        if on && model.push.phase == .denied {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        Task {
            if on { await model.pushTurnOn() } else { await model.pushTurnOff() }
            await model.islandLaunch()
        }
    }
}

/// 设置 → 语音输入: Pro transcription quota (when available), 录音后自动整理, and 语音词典.
struct VoiceSettingsView: View {
    let model: AppModel
    @State private var tidy = VoiceSettings.tidy
    @State private var route: VoiceRoute?

    var body: some View {
        List {
            Section {
                if model.proVoiceAvailable, let voice = model.account?.voice {
                    let left = max(0, voice.cap - voice.used)
                    Text(left >= 3600 ? LF("Pro 转写 · 本月还剩 %lld 小时", left / 3600)
                                      : LF("Pro 转写 · 本月还剩 %lld 分钟", left / 60))
                    Toggle("用我的电脑转写", isOn: Binding(get: { model.useComputerVoice },
                                                       set: { model.useComputerVoice = $0 }))
                }
                Toggle(isOn: $tidy) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("录音后自动整理")
                        Text("口语自动整理为书面语，可撤销")
                            .captionFont()
                            .foregroundStyle(Palette.muted)
                    }
                }
                .disabled(route == VoiceRoute.phone)
                .onChange(of: tidy) { VoiceSettings.tidy = tidy }
                NavigationLink("语音词典") {
                    VoiceTermsView(model: model).id(model.scope + "/" + (model.device?.id ?? ""))
                }
            } footer: {
                Text(L(footer))
            }
            .listRowBackground(Palette.controlFill)
            .tint(.green)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("语音输入")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.device?.id) {
            await model.refreshVoiceUsage()
            route = await model.voiceRoute()
        }
        .onChange(of: model.cloudVoiceAvailable) { Task { route = await model.voiceRoute() } }
    }

    private var footer: String {
        if route == .cloud { return "说话时由 iPhone 即时出字，松手后换成 Pro 转写。" }
        if route == VoiceRoute.phone {
            return "当前电脑未开启语音服务，将使用 iPhone 系统识别。"
        }
        if route == VoiceRoute.phoneThenComputer {
            return "说话时先由 iPhone 即时出字，松手后自动替换为电脑转写结果。"
        }
        return "录音交由电脑识别，不保存在手机上，结果仅填入输入框。"
    }
}

/// Counts how many permissions among notifications, microphone, speech, and camera are explicitly denied.
@MainActor
func deniedPermissionCount() async -> Int {
    var count = 0
    if await SystemPush().permission() == .denied { count += 1 }
    if AVAudioApplication.shared.recordPermission == .denied { count += 1 }
    let speech = SFSpeechRecognizer.authorizationStatus()
    if speech == .denied || speech == .restricted { count += 1 }
    let camera = AVCaptureDevice.authorizationStatus(for: .video)
    if camera == .denied || camera == .restricted { count += 1 }
    return count
}

/// 设置 → 系统权限: status of each permission; tapping opens 遥应 in system Settings.
struct PermissionSettingsView: View {
    @State private var tick = 0
    @State private var notifications = "…"
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = tick
        List {
            Section {
                row("通知", notifications)
                    .task(id: tick) { notifications = await notificationStatus() }
                row("麦克风", microphone)
                row("语音识别", speech)
                row("相机", camera)
            }
            .listRowBackground(Palette.controlFill)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("系统权限")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { if scenePhase == .active { tick += 1 } }
    }

    /// Read from the system each time (it can only be changed there); the others are read as the rows draw.
    private func notificationStatus() async -> String {
        switch await SystemPush().permission() {
        case .allowed: return "已允许"
        case .denied: return "未允许"
        case .notAsked: return "还没问过"
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        } label: {
            LabeledContent {
                Text(L(value))
            } label: {
                Text(L(name))
            }
            .foregroundStyle(Palette.ink)
        }
        .accessibilityHint(Text("打开系统设置"))
    }

    private var microphone: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return "已允许"
        case .denied: return "未允许"
        default: return "还没问过"
        }
    }

    private var speech: String {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return "已允许"
        case .denied, .restricted: return "未允许"
        default: return "还没问过"
        }
    }

    private var camera: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "已允许"
        case .denied, .restricted: return "未允许"
        default: return "还没问过"
        }
    }
}
