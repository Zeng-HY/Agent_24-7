import SwiftUI
import TeleplyModel
import TeleplyState

/// One conversation of a thing in one line: whose it is, what it is about, when (design.md §3.4). Under an unfolded row of the
/// first page, and in the panel behind the title of a conversation.
struct ThingLine: View {
    let model: AppModel
    let entry: ThingEntry
    /// The conversation on the screen.
    var here = false
    /// It can be held to speak; not in a sheet or a popover, which stands above the layer that draws a hold.
    var holds = true
    let open: () -> Void

    var body: some View { EmptyView() }
}
