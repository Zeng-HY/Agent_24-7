import SwiftUI
import TipKit

nonisolated struct GuideTip: Tip {
    enum Kind: String, Sendable {
        case microphone, picture, approval, timer
    }
    let kind: Kind
    let generation: Int
    var id: String { "guide.\(kind.rawValue).\(generation)" }
    var title: Text {
        switch kind {
        case .microphone: Text("按住麦克风说话，松手后可以改文字。")
        case .picture: Text("点加号就能加图片。")
        case .approval: Text("在卡片上选一下，助手就会收到你的决定。")
        case .timer: Text("读秒表示助手这一轮已经运行了多久。")
        }
    }
    var options: [any TipOption] { MaxDisplayCount(1) }
}

extension EnvironmentValues {
    @Entry var guideTipsAllowed = true
}

private struct GuideTipAnchor: ViewModifier {
    let kind: GuideTip.Kind
    @Environment(\.guideTipsAllowed) private var allowed
    @AppStorage("guide.tipGeneration") private var generation = 0
    func body(content: Content) -> some View {
        if LaunchOptions.skipsGuidance || !allowed { content }
        else { content.popoverTip(GuideTip(kind: kind, generation: generation)) }
    }
}

extension View {
    func guideTip(_ kind: GuideTip.Kind) -> some View { modifier(GuideTipAnchor(kind: kind)) }
}
