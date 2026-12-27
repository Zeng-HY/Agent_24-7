import SwiftUI
import TeleplyModel
import TeleplyState

/// What is not on the page: 收起来的 and 自动任务, the conversations programs of the computer began (design.md §5.4).
struct AsideSheet: View {
    enum Kind: String, Identifiable {
        case away, programs
        var id: String { rawValue }
    }

    let model: AppModel
    let kind: Kind

    @Environment(\.dismiss) private var dismiss
    @State private var words = ""
    @State private var hits: [DeskHit] = []
    @State private var loading = true
    @State private var offline = false
    @State private var retry = 0
    @State private var restoring: Set<String> = []
    @State private var restored: Set<String> = []
    @State private var problem = ""

    var body: some View {
        NavigationStack {
            results
                .navigationTitle(Text(LK(kind == .away ? "收起来的" : "自动任务")))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { dismiss() }
                    }
                }
                .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always))
        }
    }

    private var results: some View {
        List(hits) { hit in
            AsideRow(hit: hit, away: kind == .away, offset: model.desk.book.offset,
                     restoring: restoring.contains(hit.row), open: {
                dismiss()
                model.open(hit.item)
            }, restore: {
                Task { await putBack(hit.row) }
            })
            .opacity(restored.contains(hit.row) ? 0 : 1)
            .allowsHitTesting(!restored.contains(hit.row))
            .listRowBackground(Look.desk)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Look.desk)
        .overlay(alignment: .top) { DelayedProgressLine(busy: loading && hits.isEmpty) }
        .overlay {
            if !loading && !offline && hits.isEmpty {
                Text(LK(kind == .away ? "没有收起来的" : "没有自动任务"))
                    .scaledFont(17).foregroundStyle(Look.dim)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if offline {
                HStack {
                    Text("电脑离线，请在电脑上打开遥应。")
                        .scaledFont(14, relativeTo: .subheadline)
                        .foregroundStyle(Look.ink)
                    Button("重试") { retry += 1 }
                        .buttonStyle(PillStyle(kind: .text))
                }
                .padding(.horizontal, Look.side)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !problem.isEmpty {
                Text(verbatim: problem)
                    .scaledFont(14).foregroundStyle(Palette.danger)
                    .lineLimit(1).padding(.horizontal)
            }
        }
        .task(id: words) { await search(words) }
        .id(retry)
    }

    private func search(_ query: String) async {
        loading = true
        offline = false
        problem = ""
        try? await Task.sleep(for: .milliseconds(250))
        for attempt in 0..<5 {
            guard !Task.isCancelled else { return }
            let found = await model.desk.find(query, limit: 200, hidden: kind == .away, program: kind == .programs)
            guard !Task.isCancelled, words == query else { return }
            guard let found else {
                loading = false
                offline = true
                return
            }
            // An unfinished reply can still be empty while the computer reads the conversations.
            let again = found.pending && attempt < 4
            if !again || !found.hits.isEmpty {
                hits = found.hits.prefix(200).filter { !restored.contains($0.row) }
            }
            loading = again
            if !again { return }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func putBack(_ row: String) async {
        guard !restored.contains(row), restoring.insert(row).inserted else { return }
        defer { restoring.remove(row) }
        problem = ""
        let answer = await model.desk.hide(row, false)
        guard answer.ok else {
            problem = answer.text
            return
        }
        // Several matches can be conversations of the same row. The computer restores all of them at once.
        withAnimation(.easeOut(duration: 0.2)) { _ = restored.insert(row) }
        try? await Task.sleep(for: .milliseconds(200))
        hits.removeAll { $0.row == row }
    }
}

private struct AsideRow: View {
    let hit: DeskHit
    let away: Bool
    let offset: Int64
    let restoring: Bool
    let open: () -> Void
    let restore: () -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                              : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button(action: open) {
                layout {
                    HStack(spacing: 10) {
                        AgentBadge(app: hit.item.app, size: 34)
                        details
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    if !away {
                        status.scaledFont(13, relativeTo: .footnote).foregroundStyle(Look.dim).layoutPriority(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            if away {
                Button(action: restore) {
                    Text("放回来")
                        .scaledFont(14, .medium)
                        .foregroundStyle(Look.ink)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(restoring)
                .layoutPriority(1)
            }
        }
    }

    private var details: some View {
        let item = hit.item
        let name = hit.name.isEmpty ? item.title : hit.name
        let line = item.matter.isEmpty || item.matter == name ? item.line : item.matter
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: name)
                .scaledFont(17).foregroundStyle(Look.ink)
                .lineLimit(type.isAccessibilitySize ? 2 : 1)
            if !line.isEmpty {
                Text(verbatim: line)
                    .scaledFont(14, relativeTo: .subheadline)
                    .foregroundStyle(Look.dim).lineLimit(type.isAccessibilitySize ? 2 : 1)
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = Int64(context.date.timeIntervalSince1970 * 1_000) + offset
                Text(verbatim: DeskWords.clock(item.at, now: now))
                    .scaledFont(13, relativeTo: .footnote).monospacedDigit()
                    .foregroundStyle(Look.dim).lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder private var status: some View {
        switch hit.state {
        case "running": Text("在做")
        case "done": Text("做完了")
        case "failed": Text("没做成").foregroundStyle(Palette.danger)
        default: EmptyView()
        }
    }
}
