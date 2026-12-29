import AppIntents
import SwiftUI
import WidgetKit

// What Control Center, the lock screen and the Action button offer (Shared/Controls/SystemKeys.swift).

struct OpenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.open") {
            ControlWidgetButton(action: OpenTeleplyIntent()) {
                Label { Text(LocalizedStringResource("打开遥应", table: "Controls")) } icon: { Image(systemName: "arrow.up.forward.app") }
            }
        }
        .displayName(LocalizedStringResource("打开遥应", table: "Controls"))
        .description(LocalizedStringResource("打开遥应，保留当前页面。", table: "Controls"))
    }
}

struct NewChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.newChat") {
            ControlWidgetButton(action: NewChatIntent()) {
                Label { Text(LocalizedStringResource("新建对话", table: "Controls")) } icon: { Image(systemName: "square.and.pencil") }
            }
        }
        .displayName(LocalizedStringResource("新建对话", table: "Controls"))
        .description(LocalizedStringResource("打开新建对话页，继续编辑草稿。", table: "Controls"))
    }
}

struct VoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.voice") {
            ControlWidgetButton(action: VoiceAskIntent()) {
                Label { Text(LocalizedStringResource("语音提问", table: "Controls")) } icon: { Image(systemName: "mic") }
            }
        }
        .displayName(LocalizedStringResource("语音提问", table: "Controls"))
        .description(LocalizedStringResource("按一下说话，再按一下发送，不用离开当前的 App。", table: "Controls"))
    }
}

struct CameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.camera") {
            ControlWidgetButton(action: CameraAskIntent()) {
                Label { Text(LocalizedStringResource("拍照提问", table: "Controls")) } icon: { Image(systemName: "camera") }
            }
        }
        .displayName(LocalizedStringResource("拍照提问", table: "Controls"))
        .description(LocalizedStringResource("打开相机，拍照后添加到草稿。", table: "Controls"))
    }
}

struct PhotosControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.photos") {
            ControlWidgetButton(action: PhotosAskIntent()) {
                Label { Text(LocalizedStringResource("发图提问", table: "Controls")) } icon: { Image(systemName: "photo.on.rectangle") }
            }
        }
        .displayName(LocalizedStringResource("发图提问", table: "Controls"))
        .description(LocalizedStringResource("从照片图库选择图片添加到草稿。", table: "Controls"))
    }
}

struct ResumeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.resume") {
            ControlWidgetButton(action: ResumeChatIntent()) {
                Label { Text(LocalizedStringResource("继续对话", table: "Controls")) } icon: { Image(systemName: "bubble.left.and.bubble.right") }
            }
        }
        .displayName(LocalizedStringResource("继续对话", table: "Controls"))
        .description(LocalizedStringResource("返回上次阅读的对话，或查看最近对话。", table: "Controls"))
    }
}

struct PendingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.pending") {
            ControlWidgetButton(action: PendingChatsIntent()) {
                Label { Text(LocalizedStringResource("待处理", table: "Controls")) } icon: { Image(systemName: "tray") }
            }
        }
        .displayName(LocalizedStringResource("待处理", table: "Controls"))
        .description(LocalizedStringResource("查看等待你处理的对话。", table: "Controls"))
    }
}

struct RunningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.pocketagentdesk.teleply.control.running") {
            ControlWidgetButton(action: RunningChatsIntent()) {
                Label { Text(LocalizedStringResource("进行中", table: "Controls")) } icon: { Image(systemName: "play.circle") }
            }
        }
        .displayName(LocalizedStringResource("进行中", table: "Controls"))
        .description(LocalizedStringResource("查看正在执行任务的对话。", table: "Controls"))
    }
}
