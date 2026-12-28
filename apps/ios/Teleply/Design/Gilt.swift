import SwiftUI

/// Shared by the list, the conversation and the new-conversation sheet.
/// Gold indicates an active function. The paper itself follows the user's appearance.
enum Gilt {
    static let gold = Color(red: 231.0 / 255, green: 191.0 / 255, blue: 67.0 / 255)
    static let motion = Animation.spring(response: 0.37, dampingFraction: 0.94)
}

struct GiltDisc: View {
    let symbol: String
    let label: String
    var active = false
    var size: CGFloat = 44
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(active ? Color.black : Color.primary)
                .frame(width: size, height: size)
                .background {
                    if opaque || active {
                        Circle().fill(active ? Gilt.gold : Color(uiColor: .secondarySystemBackground))
                    } else {
                        Color.clear.glassEffect(.regular.interactive(), in: Circle())
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
