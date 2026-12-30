import SwiftUI
import UIKit
import TeleplyModel
import TeleplyState

@MainActor
func dismissHomeKeyboard() {
    Stalls.tell("the app puts the keyboard away")
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// What a list runs into above the buttons at the foot of the left list and of the window at the right. [foot]: the buttons'
/// distance from the safe area.
struct HomeFog: View {
    let foot: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: [
                .init(color: HomeInk.under.opacity(0), location: 0),
                .init(color: HomeInk.under.opacity(0.4), location: 22.0 / 62),
                .init(color: HomeInk.under.opacity(0.9), location: 46.0 / 62),
                .init(color: HomeInk.under, location: 1)
            ], startPoint: .top, endPoint: .bottom).frame(height: 62)
            HomeInk.under.ignoresSafeArea(edges: .bottom).frame(height: foot + 66)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
