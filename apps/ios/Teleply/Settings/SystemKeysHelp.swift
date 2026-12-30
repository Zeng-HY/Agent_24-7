import ActivityKit
import AVFAudio
import SwiftUI
import TeleplyModel
import UIKit

/// 设置 → 系统快捷操作: where the system keys can be put (Shared/Controls/SystemKeys.swift), and what keeps 语音提问 from working.
struct SystemKeysHelp: View {
    @Environment(\.scenePhase) private var phase
    /// Goes up when somebody comes back, perhaps from the system's settings: they are read anew.
    @State private var visits = 0

    var body: some View {
        let _ = visits
        List {
            Group {
                Section {
                    Text(verbatim: Labels.pick("按一下开始说，再按一下就发出去，正在看的页面不会动。", english: "Press to speak, press again to send. The page you are reading stays put."))
                    if AVAudioApplication.shared.recordPermission == .denied {
                        missing(Labels.pick("麦克风没有打开，录不了音", english: "Microphone access is off, so nothing can be recorded"))
                    }
                    if !ActivityAuthorizationInfo().areActivitiesEnabled {
                        missing(Labels.pick("实时活动没有打开，在别的 App 里按会先跳到遥应", english: "Live Activities are off, so pressing it in another app opens Teleply first"))
                    }
                } header: {
                    Text(verbatim: Labels.pick("语音提问", english: "Ask by Voice"))
                }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Section("操作按钮") {
                        Text("在支持操作按钮的 iPhone 上，打开“设置”中的“操作按钮”，切换到“控制”，然后选择遥应的操作。")
                    }
                }
                Section("控制中心") {
                    Text("长按控制中心的空白处，轻点“添加控制”，搜索“遥应”并选择操作。")
                }
                Section("锁定屏幕") {
                    Text("长按锁定屏幕，轻点“自定”，移除底部的一个控制，再轻点加号选择遥应。")
                }
                Section("Siri") {
                    Text(verbatim: Labels.pick("说“用遥应语音提问”或“在遥应新建对话”。", english: "Say “Ask a question by voice in Teleply” or “Start a new chat in Teleply”."))
                }
            }
            .listRowBackground(Palette.controlFill)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("系统快捷操作")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase) { if phase == .active { visits += 1 } }
    }

    /// One thing the system does not allow, and the way to where it is changed.
    private func missing(_ text: String) -> some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.danger)
                Text(verbatim: text).foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
            }
        }
        .accessibilityHint(Text("打开系统设置"))
    }
}
