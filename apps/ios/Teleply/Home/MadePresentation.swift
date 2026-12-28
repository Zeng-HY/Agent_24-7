import SwiftUI
import TeleplyModel
import TeleplyState

extension HomeMade {
    @MainActor func source(in model: AppModel) -> String {
        let app = Labels.sourceName(item.app, catalog: model.catalog)
        let title = item.matter.isEmpty ? item.title : item.matter
        return title.isEmpty ? app : app + " · " + title
    }
}

/// Shared by the home row and the hold menu in 全部. The file may belong to a different chat than the title.
@Observable
final class MadeOpening {
    struct Failure {
        let made: HomeMade
        let message: String
        let page: ChatKey?
    }

    var sheet: HomeThing?
    var failure: Failure?

    static func page(_ model: AppModel) -> ChatKey? {
        guard let device = model.device, !model.expired else { return nil }
        let chat = model.screen == .reading ? model.chat?.id : nil
        return ChatKey(scope: model.scope, device: device.id, app: model.app, chat: chat ?? "")
    }

    func open(_ made: HomeMade, in model: AppModel) {
        failure = nil
        model.openMade(made) { [weak self] message in
            self?.failure = Failure(made: made, message: message, page: Self.page(model))
        }
    }
}

/// Keep retry above the navigation stack: on a phone the home row is already off screen when the wait ends.
struct MadePresentation: ViewModifier {
    let model: AppModel
    @State private var opening = MadeOpening()
    @State private var selection: (made: HomeMade, page: ChatKey)?

    func body(content: Content) -> some View {
        @Bindable var files = opening
        content
            .environment(opening)
            .sheet(item: $files.sheet, onDismiss: selected) { thing in
                MadeList(model: model, thing: thing) { made in
                    guard let page = MadeOpening.page(model), selection == nil else { return }
                    selection = (made, page)
                    opening.sheet = nil
                }
            }
            .alert(Text(verbatim: opening.failure?.made.file.name ?? ""),
                   isPresented: Binding(get: { opening.failure != nil }, set: { if !$0 { opening.failure = nil } }),
                   presenting: opening.failure) { failure in
                Button("重试") {
                    guard let page = MadeOpening.page(model), page == failure.page else { return }
                    opening.open(failure.made, in: model)
                }
                .accessibilityIdentifier("home.made.retry")
                Button("取消", role: .cancel) {}
            } message: { failure in
                Text(verbatim: failure.message)
            }
            .onChange(of: MadeOpening.page(model)) { _, page in
                if opening.failure?.page != page { opening.failure = nil }
                selection = nil
                opening.sheet = nil
            }
    }

    // Let the list finish dismissing before the conversation presents its own file page.
    private func selected() {
        guard let chosen = selection else { return }
        selection = nil
        guard chosen.page == MadeOpening.page(model) else { return }
        opening.open(chosen.made, in: model)
    }
}

private struct MadeList: View {
    let model: AppModel
    let thing: HomeThing
    let select: (HomeMade) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(thing.made) { made in
                Button { select(made) } label: {
                    HStack(spacing: 14) {
                        PaperView(face: .file(kind: made.file.kind), name: made.file.name, app: made.item.app, size: .title)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: made.file.name)
                                .scaledFont(16).foregroundStyle(Look.ink)
                                .lineLimit(2).truncationMode(.middle)
                            Text(verbatim: made.source(in: model))
                                .scaledFont(14, relativeTo: .subheadline).foregroundStyle(Look.dim)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").foregroundStyle(Look.dim).accessibilityHidden(true)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("home.file." + made.item.key + ".\(made.file.n)")
                .listRowBackground(Look.float)
            }
            .scrollContentBackground(.hidden)
            .background(Look.desk)
            .navigationTitle(Text(verbatim: thing.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
