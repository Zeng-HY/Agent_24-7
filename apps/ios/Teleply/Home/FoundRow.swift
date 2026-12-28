import SwiftUI
import TeleplyModel
import TeleplyState

/// One conversation the search found.
struct FoundRow: View {
    let model: AppModel
    let topic: HomeTopic
    let index: Int
    let terms: [String]
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(MadeOpening.self) private var opening

    var body: some View {
        Button(action: stage.tap { model.open(topic.item) }) {
            HStack(spacing: 6) {
                SourceMark(app: topic.item.app, size: 17)
                Text(verbatim: topic.title)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.found.\(index)")
        .holdToSay(after: 0.38) { _ in homeTarget(topic, model, page, opening) }
    }
}
