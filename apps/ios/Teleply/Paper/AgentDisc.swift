import SwiftUI
import TeleplyModel

/// An assistant at work or with a question: its mark on a black disc (docs/ios-desk/design.md §2.3).
struct AgentDisc: View {
    enum Ring: Equatable {
        case none
        /// It waits for the person: orange.
        case ask
        /// It works, and nobody knows how far it is: an arc that goes round.
        case turning
        /// It works: this much of it is done.
        case part(Double)
        /// Done and not looked at yet: a light disc with a blue dot.
        case fresh
    }

    let app: String
    var size: CGFloat = 48
    var ring = Ring.none
    /// It stands on something black itself (the bar): a little lighter, so that its edge is seen.
    var onBlack = false

    var body: some View { EmptyView() }
}

/// Its mark on a small light disc, for the corner of a paper.
struct AgentBadge: View {
    let app: String
    var size: CGFloat = 25

    var body: some View { EmptyView() }
}
