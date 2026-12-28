import SwiftUI
import TeleplyModel
import TeleplyState

struct ChildButton: View {
    let model: AppModel
    let topic: HomeTopic
    let glass: Bool
    @Environment(HomeState.self) private var page
    @Environment(Chrome.self) private var chrome

    var body: some View {
        let count = max(page.directory.children[topic.id]?.count ?? 0, topic.childCount)
        let partial = topic.row.map { row in page.directory.partial.contains { $0.id == row.id } } ?? false
        if count > 0 || partial {
            Button {
                if chrome.drawer { chrome.closeDrawer() }
                page.childrenOf = topic
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.turn.down.right")
                    if count > 0 { Text(verbatim: String(count)).monospacedDigit() }
                    if let activity = page.directory.childActivity[topic.id] {
                        HomeIndicator(topic: activity, compact: true)
                    }
                    if partial && count == 0 { Image(systemName: "ellipsis") }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, glass ? 14 : 0)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .background { if glass { Color.clear.glassEffect(.regular, in: Capsule()) } }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: partial && count == 0 ? L("展开对话") : LF("%lld 个子任务", count)))
            .accessibilityIdentifier("home.unfold." + (topic.row?.id ?? topic.id))
        }
    }
}

struct HomeChildren: View {
    let model: AppModel
    let parent: HomeTopic
    let choose: (Chat) -> Void
    @Environment(HomeState.self) private var page
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = false
    @State private var loading = false
    @State private var retry = 0
    @FocusState private var focused: Bool

    private var partial: Bool {
        guard let row = parent.row else { return false }
        return page.directory.partial.contains { $0.id == row.id }
    }

    private var source: Chat { page.known?[parent.id] ?? model.chat(of: parent.item) }

    private func destination(_ topic: HomeTopic) -> Chat {
        let chat = source
        let all = chat.children + chat.branches + (model.moreKids[parent.id] ?? [])
        if var child = all.first(where: { $0.id == topic.item.chat && ($0.app.isEmpty || $0.app == topic.item.app) }) {
            if child.app.isEmpty { child.app = topic.item.app }
            return childDestination(child, parent: chat)
        }
        return model.chat(of: topic.item)
    }

    private var children: [HomeTopic] {
        var topics = page.directory.children[parent.id] ?? []
        let chat = source
        var seen = Set(topics.map(\.id))
        for child in chat.children + chat.branches + (model.moreKids[parent.id] ?? []) {
            let key = (child.app.isEmpty ? parent.item.app : child.app) + ":" + child.id
            guard seen.insert(key).inserted, !model.hidden.contains(key) else { continue }
            var item = DeskItem(key: key, title: child.title, at: child.updated, line: child.preview)
            item.parent = parent.id
            item.kind = child.kind
            topics.append(HomeTopic(item, record: model.desk.record(key), chat: child, down: model.desk.down))
        }
        return topics.sorted { $0.at > $1.at }
    }

    var body: some View {
        let all = children
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let count = max(parent.childCount, all.count)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(all.filter { $0.matches(terms) }) { child in
                    Button { choose(destination(child)) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    SourceMark(app: child.item.app, size: 17)
                                    Text(verbatim: child.title).scaledFont(17.5, .semibold).lineLimit(2)
                                }
                                Text(verbatim: child.line).scaledFont(14.5).foregroundStyle(HomeInk.dim).lineLimit(2)
                            }
                            Spacer()
                            if child.status == .quiet {
                                Text(verbatim: DeskWords.clock(child.at, now: model.desk.clock))
                                    .font(.subheadline).foregroundStyle(HomeInk.dim)
                            } else { HomeIndicator(topic: child, compact: true) }
                        }
                        .frame(minHeight: 66).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("home.line." + child.id)
                }
                if loading { ProgressView() }
                else if partial || all.count < count {
                    Button("显示更多") { retry += 1 }.frame(minHeight: 44)
                } else if all.isEmpty { Text("没有子任务").foregroundStyle(HomeInk.dim) }
            }
            .padding(.horizontal, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .top) {
            HStack {
                GiltDisc(symbol: "chevron.left", label: L("返回")) { dismiss() }
                Spacer()
                Label(String(count), systemImage: "arrow.turn.down.right").font(.headline)
                    .accessibilityLabel(Text(verbatim: LF("%lld 个子任务", count)))
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }
        .safeAreaBar(edge: .bottom) {
            HStack {
                GiltDisc(symbol: searching ? "xmark" : "magnifyingglass", label: L(searching ? "关闭" : "搜索"), size: 50) {
                    searching.toggle()
                    query = ""
                    focused = searching
                }
                if searching {
                    TextField("搜索", text: $query).focused($focused)
                        .padding(.horizontal, 14).frame(minHeight: 50).glassEffect(.regular, in: Capsule())
                        .onAppear { focused = true }
                } else { Spacer() }
            }.padding(.horizontal, 18)
        }
        .background(HomeInk.paper).buttonStyle(.plain)
        .accessibilityIdentifier("home.group." + (parent.row?.id ?? parent.id))
        .task(id: retry) {
            loading = true
            if partial, let row = parent.row { await page.fetch(row, model: model) }
            guard !Task.isCancelled else { return }
            let chat = source
            if parent.row?.id.hasPrefix("thread:") != true,
               chat.children.count + (model.moreKids[parent.id]?.count ?? 0) < chat.childCount && all.count < count {
                model.moreChildren(chat)
            }
            loading = false
        }
    }
}
