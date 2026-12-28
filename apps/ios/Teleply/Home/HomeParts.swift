import SwiftUI
import UIKit
import TeleplyModel
import TeleplyState

enum HomeInk {
    static let paper = Look.pair(0xFFFFFF, 0x000000)
    static let under = Look.pair(0xF0EFEC, 0x141412)
    static let text = Look.pair(0x111113, 0xF3F0E9)
    static let dim = Look.pair(0x74716A, 0x98948B)
    static let track = Look.pair(0xE9E7E1, 0x35332F)
}

@MainActor
func dismissHomeKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The pencil of an open conversation: to the main page, whose draft then belongs to the same assistant.
struct NewConversationDisc: View {
    let model: AppModel
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @State private var leaving = false

    var body: some View {
        GiltDisc(symbol: "square.and.pencil", label: L("新建对话")) {
            guard !leaving, !stage.busy, !stage.dictating, !chrome.drawer, model.screen == .reading,
                  !model.expired, model.workspace.pane == nil else { return }
            let chat = model.chat?.id
            leaving = true
            dismissHomeKeyboard()
            page.rest()
            Task { @MainActor in
                defer { leaving = false }
                // Let the IME commit any marked text before the workspace goes back to the new draft.
                await Task.yield()
                await model.conversation.flushDraft()
                guard model.screen == .reading, model.chat?.id == chat else { return }
                model.back()
            }
        }
        .disabled(leaving || model.expired)
        .accessibilityIdentifier("page.new")
    }
}
