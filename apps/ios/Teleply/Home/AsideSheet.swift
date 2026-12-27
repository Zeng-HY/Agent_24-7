import SwiftUI
import TeleplyModel
import TeleplyState

/// What is not on the page: 收起来的 and 自动任务, the conversations programs of the computer began (design.md §5.4).
struct AsideSheet: View {
    enum Kind: String, Identifiable {
        case away, programs
        var id: String { rawValue }
    }

    let model: AppModel
    let kind: Kind

    var body: some View { EmptyView() }
}
