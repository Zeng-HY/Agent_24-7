import SwiftUI
import TeleplyModel

/// A file a turn made, small, under its row on the first page: its kind and its name (docs/ios-desk/design.md §3.5).
struct MadeChip: View {
    let file: DeskMade
    let open: () -> Void

    var body: some View { EmptyView() }
}

/// The same as a card of its own at the end of the conversation (design.md §7.4).
struct MadeCard: View {
    let file: DeskMade
    var picture: () async -> Data? = { nil }
    let open: () -> Void

    var body: some View { EmptyView() }
}
