import SwiftUI
import TeleplyModel
import TeleplyState

/// Something stands on the page's bar that has to be seen now (the three seconds, a failure, words for somebody else): then the
/// page shows the bar even while its card is open, and the card comes back afterwards.
func pageBarSpeaks(_ model: AppModel, _ stage: HoldStage, beside: Bool) -> Bool { false }

/// The black bar of a conversation at rest (docs/ios-desk/design.md §7.2), in the place of the input card. [typing] true: the
/// card stands there instead, with the keyboard. [plus]: the ＋ with its menu, drawn by the page, which has the files.
struct PageBar<Plus: View>: View {
    let model: AppModel
    @Binding var typing: Bool
    @ViewBuilder let plus: Plus

    var body: some View { EmptyView() }
}
