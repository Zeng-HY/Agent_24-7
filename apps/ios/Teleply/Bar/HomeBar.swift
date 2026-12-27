import SwiftUI
import TeleplyModel
import TeleplyState

/// The black bar of the first page and of 全部 (docs/ios-desk/design.md §4): held, it listens; tapped, it is a text box; what
/// waits for the person stands on it; and it is the one place that answers back.
struct HomeBar: View {
    let model: AppModel
    @Bindable var state: HomeState

    var body: some View { EmptyView() }
}
