import SwiftUI
import TeleplyModel
import TeleplyState

/// The first page of the new look (docs/ios-desk/design.md §3): what runs stands black at the top, what is done lies as white
/// paper, the newest nearest to the thumb, and the black bar under it takes everything that is said. 全部 (§5) is the same page
/// with everything laid out.
struct HomeView: View {
    let model: AppModel
    /// Room the window's own controls take at the top-left (iPadOS 26); 0 on a phone or full screen.
    var windowControlsInset: CGFloat = 0
    @State private var state = HomeState()

    var body: some View {
        Color.clear
            .safeAreaBar(edge: .bottom) { HomeBar(model: model, state: state) }
            .background(Look.desk)
            .toolbar(.hidden, for: .navigationBar)
    }
}
