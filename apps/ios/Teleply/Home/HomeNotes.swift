import SwiftUI
import TeleplyModel
import TeleplyState

/// The progress line and the page share this choice so a failure never looks like a slow first read.
struct HomeNotes: View {
    let model: AppModel

    private enum Note { case down, offline, failed }

    private var note: Note? {
        if model.desk.on && model.desk.down { return .down }
        let message = model.listError ?? (model.screen == .chats ? model.error : nil) ?? ""
        if model.device?.connectable == false || message.contains("离线") || message.localizedCaseInsensitiveContains("offline") {
            return .offline
        }
        if !message.isEmpty { return .failed }
        return nil
    }

    var shown: Bool { note != nil }

    var body: some View {
        switch note {
        case .down:
            NoteBar(text: "和电脑断开了，正在重新连", tone: .connection)
        case .offline, .failed:
            NoteBar(text: note == .offline ? "电脑离线，请在电脑上打开遥应。" : "暂时无法读取对话，请检查网络后重试。",
                    tone: .error, action: "重试", onAction: model.retryList)
                .accessibilityIdentifier("home.retry")
        case nil:
            EmptyView()
        }
    }
}
