import SwiftUI
import TeleplyModel
import TeleplyState

/// 助手顺序, from the quick settings of the list.
struct AssistantOrderSheet: View {
    let model: AppModel
    let state: HomeState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let apps = state.sources(model)
        NavigationStack {
            List(apps, id: \.self) { app in
                HStack(spacing: 4) {
                    SourceMark(app: app, size: 20).padding(.trailing, 6)
                    Text(verbatim: model.catalog.name(app)).font(.body).layoutPriority(1)
                    Spacer(minLength: 0)
                    moveButton(app, up: true, disabled: app == apps.first)
                    moveButton(app, up: false, disabled: app == apps.last)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 10))
            }
            .listStyle(.plain)
            .navigationTitle(L("助手顺序"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { state.resetAssistantOrder(model) } label: {
                        Image(systemName: "arrow.counterclockwise").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(state.assistantOrder.ids.isEmpty)
                    .accessibilityLabel(Text(verbatim: L("恢复默认顺序")))
                    .accessibilityIdentifier("home.sources.order.reset")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text("完成"))
                    .accessibilityIdentifier("home.sources.order.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func moveButton(_ app: String, up: Bool, disabled: Bool) -> some View {
        Button {
            state.moveAssistant(app, by: up ? -1 : 1, model: model)
        } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: LF(up ? "上移 %@" : "下移 %@", model.catalog.name(app))))
        .accessibilityIdentifier("home.sources.order." + (up ? "up." : "down.") + app)
    }
}
