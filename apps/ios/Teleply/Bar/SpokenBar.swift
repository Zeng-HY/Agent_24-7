import SwiftUI
import TeleplyModel
import TeleplyState

/// What SpokenBar shows at a place right now. A card takes the place of the page's own bottom; a line stands above it.
enum SpokenStand { case card, line, none }

func spokenStand(_ model: AppModel, _ stage: HoldStage, _ page: HomeState, at place: BarPlace, beside: Bool) -> SpokenStand {
    .none
}

/// Words said to a conversation that is not open, on the main page and in the list: the three seconds in which they can be taken
/// back, the box to change them in, and the one line about what just happened.
struct SpokenBar: View {
    let model: AppModel
    let place: BarPlace

    var body: some View { EmptyView() }
}
