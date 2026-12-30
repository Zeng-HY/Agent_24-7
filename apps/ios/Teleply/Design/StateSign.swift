import SwiftUI
import TeleplyModel

/// The sign of [mark], 18 across: a solid golden dot waits for the person, a gold ring works, a small blue dot was not read yet.
/// A thin tick stands only where a conversation lists what it gave away. [part]: how far the ring is.
struct StateSign: View {
    let mark: StateMark
    var part: Double? = nil
    var name: String? = nil

    var body: some View {
        Group {
            switch mark {
            case .waiting: Circle().fill(Gilt.gold).frame(width: 10, height: 10)
            case .unread: Circle().fill(Look.fresh).frame(width: 8, height: 8)
            case .running, .stopping: WorkRing(part: part.map { CGFloat($0) }, stopping: mark == .stopping)
            case .checking: Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)).foregroundStyle(HomeInk.dim)
            case .failed: Image(systemName: "exclamationmark.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.danger)
            case .stopped: Image(systemName: "stop").font(.system(size: 13, weight: .medium)).foregroundStyle(HomeInk.dim)
            case .done: Image(systemName: "checkmark").font(.system(size: 13, weight: .regular)).foregroundStyle(HomeInk.dim)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name ?? mark.words))
    }
}
