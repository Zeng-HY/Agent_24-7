import SwiftUI
import TeleplyModel
import TeleplyState

/// The sheet belongs to HomeView. Answering can move the whole row out of the bar into a capsule.
struct HomeGroupButton: View {
    let row: DeskRow
    var fullLabel = false
    @Environment(\.homeGroup) private var group
    @Environment(HoldStage.self) private var stage

    var body: some View {
        Button(action: stage.tap { group.wrappedValue = row }) {
            HStack(spacing: 3) {
                Text(verbatim: fullLabel ? LF("%lld 个对话", row.count) : String(row.count))
                    .monospacedDigit()
                Image(systemName: "chevron.down")
            }
            .scaledFont(13, .medium, relativeTo: .caption)
            .lineLimit(1).minimumScaleFactor(0.5)
            .frame(width: fullLabel ? nil : 44)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Text(LF("%lld 个对话", row.count)))
        .accessibilityIdentifier("home.unfold." + row.id)
    }
}

struct HomeGroupSheet: View {
    let model: AppModel
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var all: [DeskItem] = []
    @State private var loading = false
    @State private var retry = 0

    private var row: DeskRow? {
        guard model.desk.on, !model.expired else { return nil }
        return model.desk.book.rows[id]?.without(model.hidden)
    }

    var body: some View {
        NavigationStack {
            if let row {
                members(row)
                    .navigationTitle(Text(verbatim: row.name))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { dismiss() }
                        }
                    }
            }
        }
        .onChange(of: row == nil, initial: true) { _, gone in if gone { dismiss() } }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func members(_ row: DeskRow) -> some View {
        let partial = row.count > row.items.count
        let entries = thingEntries(row, partial ? all : [], hidden: model.hidden)
        return List {
            ForEach(entries) { entry in
                member(entry)
                    .listRowBackground(Look.desk)
            }
            if entries.count < row.count {
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Button("重试") { retry += 1 }.frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Look.desk)
        .accessibilityIdentifier("home.group." + id)
        // A step or a timer tick must not start another fetch.
        .task(id: [String(retry), String(row.count)] + row.items.map(\.key).sorted()) {
            all = []
            guard partial else { return }
            loading = true
            let items = await model.conversations(of: row)
            guard !Task.isCancelled else { return }
            all = items
            loading = false
        }
    }

    private func member(_ entry: ThingEntry) -> some View {
        let item = entry.item
        let record = model.desk.record(item.key)
        let open = {
            dismiss()
            model.open(item)
        }
        return VStack(alignment: .leading, spacing: 0) {
            ThingLine(model: model, entry: entry, holds: false, open: open)
            if let card = record?.cards.first {
                VStack(alignment: .leading, spacing: 8) {
                    HomeQuestion(card: card, open: open)
                    HomeChoices(model: model, item: item, card: card, owner: model.desk.bindingID, open: open)
                }
                .id([String(model.desk.bindingID), item.key, card.qid, card.id])
                .buttonStyle(PressScaleStyle())
                .foregroundStyle(Look.onBlack)
                .padding(12)
                .background(Look.black, in: RoundedRectangle(cornerRadius: Look.rowRadius))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("home.question." + item.key)
            }
            ForEach(record?.made ?? []) { file in
                if file.rest {
                    Button(action: open) {
                        Text(verbatim: LF("另外 %lld 个在 %@", file.count, file.name))
                            .scaledFont(14).foregroundStyle(Look.ink)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(PressScaleStyle())
                } else {
                    MadeChip(file: file) {
                        dismiss()
                        model.openMade(HomeMade(item: item, file: file))
                    }
                    .padding(.vertical, 5)
                    .accessibilityIdentifier("home.made." + item.key + "." + String(file.n))
                }
            }
        }
    }
}
