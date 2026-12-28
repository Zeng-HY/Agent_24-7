import SwiftUI
import TeleplyModel
import TeleplyState

/// The turn's results stay with the answer even after the first page no longer calls them new.
struct PageMade: View {
    let model: AppModel
    let item: DeskItem
    let files: [DeskMade]
    let references: [FileRef]
    @Environment(HoldStage.self) private var stage: HoldStage?

    var body: some View {
        VStack(spacing: 8) {
            ForEach(files) { file in
                result(file)
                    .accessibilityIdentifier("page.made.\(file.n)")
            }
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func result(_ file: DeskMade) -> some View {
        if file.rest {
            Button {
                model.workspace.panel("files")
            } label: {
                Text(verbatim: LF("另外 %lld 个在 %@", file.count, file.name))
                    .scaledFont(16)
                    .foregroundStyle(Look.ink)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
        } else {
            MadeCard(file: file, loading: model.workspace.resolvingFile == file.path,
                     picture: { await model.desk.picture(item.key, file.n) }) {
                guard stage?.tapsAllowed != false else { return }
                // Even a file with no preview can be saved or shared from its page.
                model.workspace.openResultFile(file, references: references)
            }
            .holdToSay { _ in
                HoldTarget(id: item.key + "|made|" + file.id, what: .chat(item, quote: file.name),
                           name: file.name, radius: 20)
            }
        }
    }
}
