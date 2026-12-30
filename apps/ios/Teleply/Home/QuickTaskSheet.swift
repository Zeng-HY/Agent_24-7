import SwiftUI
import TeleplyModel
import TeleplyState

/// 待处理, 进行中, and 继续对话 when the conversation read last is not known here any more. A single one that waits, and the last one
/// itself, open at once.
struct QuickTaskSheet: View {
    let model: AppModel
    let action: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var owner: ChatKey?
    @State private var rows: [Chat] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var failure: String?
    @State private var request = 0
    @State private var finished = false

    private var title: String {
        switch action {
        case "pending": Labels.pick("待处理", english: "Waiting for you")
        case "running": Labels.pick("进行中", english: "In progress")
        default: Labels.pick("最近对话", english: "Recent conversations")
        }
    }

    private var emptyTitle: String {
        switch action {
        case "pending": Labels.pick("没有等你处理的", english: "Nothing is waiting for you")
        case "running": Labels.pick("没有正在做的", english: "Nothing in progress")
        default: Labels.pick("还没有对话", english: "No conversations yet")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows, id: \.quickRowID) { row in
                    let key = rowKey(row)
                    Button { open(row) } label: {
                        RelatedLine(entry: RelatedEntry(id: key, child: row, item: nil), record: model.desk.record(key),
                                    down: model.desk.down, now: model.desk.clock, assistant: model.catalog.name(row.app), quiet: true)
                    }
                    .accessibilityIdentifier("quickTask." + key)
                }
                .relatedRow()
                if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 88).relatedRow()
                } else if let failure {
                    VStack(spacing: 4) {
                        Text(verbatim: failure).foregroundStyle(HomeInk.dim)
                        again(Labels.pick("重试", english: "Retry"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .relatedRow()
                } else if cursor != nil {
                    again(L("显示更多")).foregroundStyle(HomeInk.dim).relatedRow()
                } else if rows.isEmpty {
                    Text(verbatim: emptyTitle).foregroundStyle(HomeInk.dim).frame(maxWidth: .infinity, minHeight: 88)
                        .accessibilityIdentifier("quickTask.none")
                        .relatedRow()
                }
            }
            .listStyle(.plain)
            .buttonStyle(.plain)
            .foregroundStyle(HomeInk.text)
            .refreshable { await load(afresh: true) }
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { close() } }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: request) { await load() }
        .onChange(of: model.homePlace) { _, _ in close() }
        .onChange(of: model.expired) { _, expired in if expired { close() } }
        .onChange(of: phase) { _, now in if now == .background { close() } }
        .onChange(of: model.hidden) { _, hidden in rows.removeAll { hidden.contains(rowKey($0)) } }
        .onDisappear { finished = true }
    }

    private func again(_ title: String) -> some View {
        Button { request += 1 } label: {
            Text(verbatim: title).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
    }

    private func close() {
        finished = true
        dismiss()
    }

    private func open(_ row: Chat) {
        guard !finished, phase == .active, owner == model.homePlace, model.quickReadable(row) else { return }
        close()
        model.open(row)
    }

    private func load(afresh: Bool = false) async {
        if owner == nil { owner = model.homePlace }
        guard owner != nil, owner == model.homePlace, !model.expired else { close(); return }
        loading = !afresh
        failure = nil
        defer { loading = false }
        do {
            let page = try await model.quickTasks(action: action, cursor: afresh ? nil : cursor)
            if afresh { rows = [] }
            if !afresh, cursor == nil, let target = await model.quickDestination(action: action, first: page),
               !Task.isCancelled, !finished, phase == .active, owner == model.homePlace, model.quickReadable(target) {
                open(target)
                return
            }
            guard !Task.isCancelled, !finished, owner == model.homePlace else { return }
            var seen = Set(rows.map(rowKey))
            rows += page.items.filter { model.quickReadable($0) && seen.insert(rowKey($0)).inserted }
            cursor = page.hasMore && page.cursor != cursor ? page.cursor : nil
        } catch is CancellationError {
            if !Task.isCancelled { close() }
        } catch {
            failure = describe(error)
        }
    }
}

private extension Chat {
    var quickRowID: String { rowKey(self) }
}
