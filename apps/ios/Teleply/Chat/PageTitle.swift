import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

struct PageTitle: View {
    let model: AppModel
    let phoneScheme: ColorScheme
    @State private var showing = false

    var body: some View {
        let item: DeskItem? = model.openItem
        let row: DeskRow? = item.flatMap { model.row(of: $0.key) }
        let rec: DeskRecord? = model.desk.record(of: model.conversation.key)
        let names = [row?.name ?? "", rec?.title ?? "", model.chat?.title ?? "", item?.title ?? ""]
        let name = names.first { !$0.isEmpty } ?? L("对话")
        let app = item?.app ?? rec?.app ?? model.app
        let label = HStack(spacing: 7) {
            SourceMark(app: app, size: 17, color: .primary)
            Text(verbatim: name).font(.headline).lineLimit(1).truncationMode(.middle)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: Labels.sourceName(app, catalog: model.catalog) + " " + name))
        .accessibilityAddTraits(.isHeader)
        if let row, row.count > 1 {
            Button { showing = true } label: { label }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("page.title")
                .popover(isPresented: $showing) {
                    TitleConversations(model: model, row: row, showing: $showing)
                        .id(row.id)
                        .presentationBackground(Look.float)
                        .presentationCompactAdaptation(.popover)
                }
                .phoneLook(phoneScheme)
        } else {
            label.accessibilityIdentifier("page.title")
        }
    }
}

private struct TitleConversations: View {
    let model: AppModel
    let row: DeskRow
    @Binding var showing: Bool
    @State private var all: [DeskItem]?
    @State private var tall: CGFloat?

    var body: some View {
        let entries: [ThingEntry] = thingEntries(row, all ?? row.items, hidden: model.hidden)
        let here: String? = model.openItem?.key
        let height: CGFloat = CGFloat(entries.count) * 44 + 16
        ScrollView {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    ThingLine(model: model, entry: entry, here: entry.item.key == here, holds: false) {
                        showing = false
                        model.open(entry.item)
                    }
                }
            }
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .frame(width: 300, height: min(tall ?? height, limit))
        .scrollBounceBehavior(.basedOnSize)
        .task(id: row.id) {
            let items: [DeskItem] = await model.conversations(of: row)
            if !Task.isCancelled { all = items }
        }
    }

    private var limit: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow
        return (window?.bounds.height ?? 640) * 0.6
    }
}
