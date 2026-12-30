import AppIntents
import Foundation

/// What Siri understands and the Shortcuts app shows of the system keys (Shared/Controls/SystemKeys.swift).
nonisolated struct TeleplyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: VoiceAskIntent(),
            phrases: ["用\(.applicationName)语音提问"],
            shortTitle: LocalizedStringResource("语音提问", table: "Controls"),
            systemImageName: "mic"
        )
        AppShortcut(
            intent: NewChatIntent(),
            phrases: ["在\(.applicationName)新建对话"],
            shortTitle: LocalizedStringResource("新建对话", table: "Controls"),
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: CameraAskIntent(),
            phrases: ["用\(.applicationName)拍照提问"],
            shortTitle: LocalizedStringResource("拍照提问", table: "Controls"),
            systemImageName: "camera"
        )
        AppShortcut(
            intent: PhotosAskIntent(),
            phrases: ["用\(.applicationName)发图提问"],
            shortTitle: LocalizedStringResource("发图提问", table: "Controls"),
            systemImageName: "photo.on.rectangle"
        )
        AppShortcut(
            intent: ResumeChatIntent(),
            phrases: ["在\(.applicationName)继续对话"],
            shortTitle: LocalizedStringResource("继续对话", table: "Controls"),
            systemImageName: "bubble.left.and.bubble.right"
        )
        AppShortcut(
            intent: PendingChatsIntent(),
            phrases: ["查看\(.applicationName)待处理对话"],
            shortTitle: LocalizedStringResource("待处理", table: "Controls"),
            systemImageName: "tray"
        )
        AppShortcut(
            intent: RunningChatsIntent(),
            phrases: ["查看\(.applicationName)进行中的对话"],
            shortTitle: LocalizedStringResource("进行中", table: "Controls"),
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: OpenTeleplyIntent(),
            phrases: ["打开\(.applicationName)"],
            shortTitle: LocalizedStringResource("打开遥应", table: "Controls"),
            systemImageName: "arrow.up.forward.app"
        )
    }
}
