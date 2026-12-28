import SwiftUI
import TeleplyModel
import TeleplyState

/// The page the app opens on: a greeting, three conversations to go on with, and the box for a new one.
struct MainPage: View {
    let model: AppModel
    var inset: CGFloat = 0
    /// The list stands beside it (iPad): no button for it.
    var beside = false

    var body: some View {
        HomeInk.paper.ignoresSafeArea()
            .toolbar(.hidden, for: .navigationBar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home")
    }
}
