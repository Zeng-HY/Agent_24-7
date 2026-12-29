import SwiftUI
import TeleplyModel
import TeleplyState

enum RelatedAsk: String, Identifiable {
    case all, find
    var id: String { rawValue }
}

/// All conversations under the open one, the newest first. The field finds one by its name, its line, its assistant or a name it
/// had before.
struct RelatedSheet: View {
    let model: AppModel
    let searching: Bool
    /// Shuts this sheet and the window under it.
    let leave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var all: [DeskItem]?
    @State private var filter = ""
    @State private var finding = false
    @State private var loading = false
    @State private var retry = 0

    var body: some View {
        let family = model.family(all: all ?? [])
        let list = family?.list
        let entries = list?.newest(filter) { model.desk.record($0) } ?? []
        NavigationStack {
            List {
                ForEach(entries) { entry in
                    Button {
                        guard let family else { return }
                        leave()
                        model.open(entry, of: family)
                    } label: {
                        RelatedLine(entry: entry, record: model.desk.record(entry.id), down: model.desk.down, now: model.desk.clock,
                                    assistant: model.catalog.name(entry.app))
                    }
                    .accessibilityIdentifier("related." + entry.id)
                }
                .relatedRow()
                if entries.isEmpty && !loading {
                    Text(verbatim: filter.isEmpty ? L("没有子任务") : Labels.pick("没有匹配的子任务", english: "No matching subtasks"))
                        .foregroundStyle(HomeInk.dim).frame(maxWidth: .infinity, minHeight: 88)
                        .relatedRow()
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44).relatedRow()
                } else if let family, family.list.total > family.list.entries.count {
                    Button {
                        if family.list.moreChildren { model.moreChildren(family.parent) }
                        if family.list.partial { retry += 1 }
                    } label: {
                        Text("显示更多").foregroundStyle(HomeInk.dim).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                    .relatedRow()
                }
            }
            .listStyle(.plain)
            .buttonStyle(.plain)
            .foregroundStyle(HomeInk.text)
            .navigationTitle(Text(verbatim: relatedTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.backward") }
                        .accessibilityLabel(Text("返回"))
                        .accessibilityIdentifier("related.back")
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Text(verbatim: relatedTitle).font(.headline)
                        Text(verbatim: String(list?.total ?? 0)).font(.headline.weight(.regular)).monospacedDigit()
                            .foregroundStyle(HomeInk.dim)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
            .searchable(text: $filter, isPresented: $finding)
            .onAppear { if searching { finding = true } }
            .task(id: "\(family?.row?.id ?? "")|\(family?.row?.count ?? 0)|\(retry)") { await load(family?.row) }
        }
    }

    /// The computer sends the first conversations of a row; the others are asked for here.
    private func load(_ row: DeskRow?) async {
        guard let row, row.count > row.items.count else { loading = false; return }
        loading = true
        let items = await model.conversations(of: row)
        guard !Task.isCancelled else { return }
        loading = false
        if !items.isEmpty { all = items }
    }
}

extension View {
    /// A row of conversations on a sheet: no line above or below it.
    func relatedRow() -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowBackground(Color.clear)
    }
}

/// One conversation on a sheet: whose it is, its name and its last line, when, and how it stands.
struct RelatedLine: View {
    let entry: RelatedEntry
    let record: DeskRecord?
    let down: Bool
    let now: Int64
    let assistant: String
    /// Where only what goes on has a sign, as in the list.
    var quiet = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let name = entry.name(record)
        let mark = entry.mark(record, down: down)
        let line = mark == .checking ? "" : entry.line(record)
        let time = DeskWords.clock(entry.time(record), now: now)
        let large = size.isAccessibilitySize
        HStack(alignment: .top, spacing: 12) {
            SourceMark(app: entry.app, size: 17).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: name).scaledFont(16, .medium).lineLimit(large ? 4 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !large { stamp(time) }
                }
                if large { stamp(time) }
                if !line.isEmpty && line != name {
                    Text(verbatim: line).scaledFont(14, relativeTo: .subheadline).foregroundStyle(HomeInk.dim)
                        .lineLimit(large ? 3 : 2)
                }
            }
            if !quiet || mark != .done { StateSign(mark: mark, part: record?.part).frame(height: 22) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [assistant, name, quiet && mark == .done ? "" : mark.words, time, line]
            .filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    @ViewBuilder private func stamp(_ time: String) -> some View {
        if !time.isEmpty {
            Text(verbatim: time).scaledFont(13.5, relativeTo: .footnote).monospacedDigit().foregroundStyle(HomeInk.dim).fixedSize()
        }
    }
}
