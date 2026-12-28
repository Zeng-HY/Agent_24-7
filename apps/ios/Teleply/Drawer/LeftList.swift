import SwiftUI
import TeleplyModel
import TeleplyState

/// The list on the left: under the page of a phone, a column of its own on an iPad.
struct LeftList: View {
    let model: AppModel
    var inset: CGFloat = 0
    /// It stands beside the page for good.
    var column = false

    var body: some View {
        HomeInk.under.ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("drawer")
    }
}
