import SwiftUI
import TeleplyModel
import TeleplyState

/// The conversation list (spec 4.1; Android ChatListScreen): ☰, "对话" and the computer in the title bar, ✎ on
/// the right; under it the source chips with ⋯ 列表显示, the search capsule and the rows. Read again every 10 s
/// while shown (the model does that); rows merge in without moving what was read. From a computer that has 遥应二代 the
/// rows are the computer's own list (DeskList.swift), as long as nothing is searched, filtered or sorted another way.
///
/// The title bar is drawn by the page (spec 4.1 allows it when the system bar cannot lay it out): in the system
/// bar's leading slot the title got one character's width on a real iPhone (0.2.0, user 10-26), "对话" stacked
/// and the computer cut to its first letter. It sits in the top safe-area bar, so rows still fade under it.
struct ChatListView: View {
    let model: AppModel
    /// Room the window's own controls take at the top-left (iPadOS 26); 0 on a phone or full screen.
    var windowControlsInset: CGFloat = 0
    @Environment(Chrome.self) private var chrome
    @State private var query = ""
    @State private var renaming: Chat?
    @State private var renameText = ""
    @State private var folds = ListFolds()

    @State private var layoutFolds = LayoutFolds()
    @State private var shelf = DeskShelf()
    @State private var moving: Chat?
    @State private var naming: NameRequest?
    @State private var name = ""
    @State private var deleting: LayoutGroup?

    var body: some View {
        List {
            SourceChips(model: model)
                .plainRow()
            SearchLine(query: $query) { model.searchChats(query) }
                .plainRow()
            if !model.dockJobs.isEmpty {
                NewJobDock(model: model)
                    .plainRow()
            }
            rows
        }
        .alert("重命名对话", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { chat in
            TextField("名字", text: $renameText)
            Button("保存") {
                model.renameChat(chat, title: renameText)
                renaming = nil
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) { renaming = nil }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .background(Palette.page)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaBar(edge: .top) {
            VStack(spacing: 0) {
                header
                notes
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                UndoBar(model: model)
                NoticeToast(text: localizedNotice) { model.notice = nil }
            }
            .padding(.bottom, 16)
            .animation(.easeOut(duration: 0.25), value: model.undo)
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $moving) { chat in
            MoveToGroupSheet(model: model, chat: chat)
        }
        .groupNameAlert($naming, text: $name, busy: model.layoutBusy) { value, request in
            if let group = request.group { model.renameGroup(group, to: value) }
            else { model.createGroup(value) }
        }
        .alert("删除分组「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { group in
            Button("删除", role: .destructive) { model.deleteGroup(group) }.disabled(model.layoutBusy)
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("里面的对话不会被删除，会回到「其他对话」。")
        }
        .task(id: query) {
            guard query != model.query else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled, query != model.query { model.searchChats(query) }
        }
        .modifier(DeskShelving(model: model, shelf: shelf))
        .onChange(of: model.query) { if model.query.isEmpty { query = "" } }
        .onChange(of: model.device?.id) {
            query = model.query
            moving = nil
            deleting = nil
            naming = nil
            layoutFolds.load(model.device?.id ?? "")
        }
        // A list made again (the window became one column, or two) starts from the words it is filtered by.
        .onAppear {
            if query != model.query { query = model.query }
            layoutFolds.load(model.device?.id ?? "")
        }
    }

    private var localizedNotice: String? {
        guard let notice = model.notice, notice.hasPrefix("没改成：") else { return model.notice }
        return L("没改成：") + L(String(notice.dropFirst("没改成：".count)))
    }

    // MARK: Title bar

    /// ☰, then "对话" with the computer under it taking the room left, then ✎ (Android ListTopBar: 16 pt sides,
    /// 12 pt between).
    private var header: some View {
        HStack(spacing: 12) {
            GlassIconButton(symbol: "line.3.horizontal", label: "打开导航") { chrome.openDrawer() }
            ListTitle(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            GlassIconButton(symbol: "square.and.pencil", label: "新建对话") {
                model.startNew(app: listSourceIDs(model.listSource).first ?? model.app)
            }
            .disabled(model.device == nil || model.knownApps?.isEmpty == true)
        }
        .padding(.leading, 16 + windowControlsInset)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
    }

    private static let stateNotes = ["running": "只显示运行中的对话", "waiting": "只显示等待处理的对话", "idle": "只显示已结束的对话"]

    /// The list's own failure beside a conversation, or the page's on a phone (where the list is the page).
    private var failure: String? {
        model.listError ?? (model.screen == .chats ? model.error : nil)
    }

    @ViewBuilder
    private var notes: some View {
        VStack(spacing: 0) {
            DelayedProgressLine(busy: model.listPageBusy || model.listRefreshing)
            if model.fixture && model.recording == nil && !LaunchOptions.storeShots {
                NoteBar(text: "示例模式，未连接电脑", tone: .info)
            }
            // 11-02: the island's 还有 N 个 leaves the list on one state, with nothing on the page to say so.
            if let note = Self.stateNotes[model.listStatus] {
                NoteBar(text: note, tone: .info, action: "显示全部", actionEnabled: !model.listPageBusy) { model.listDisplay(status: "all") }
            }
            if model.desk.on, model.desk.down {
                NoteBar(text: "和电脑断开了，正在重新连", tone: .connection)
            } else if let error = failure {
                let offline = model.device?.connectable == false || error.contains("离线") || error.localizedCaseInsensitiveContains("offline")
                NoteBar(text: offline ? "电脑离线，请在电脑上打开遥应。" : "暂时无法读取对话，请检查网络后重试。", tone: .error, action: "重试", actionEnabled: !model.listPageBusy, onAction: model.retryList)
                FailureDetails(error: error)
            }
        }
    }

    // MARK: Rows

    /// The computer's own list where it is there to be had. For a moment nothing is known of that yet: then nothing shows,
    /// rather than one list and after it another.
    @ViewBuilder
    private var rows: some View {
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        if model.showsDesk, !typed {
            ForEach(deskLines(model.desk.book, open: shelf.open, hidden: model.hidden, old: model.chatsByKey, groups: model.shownLayout?.groups ?? [],
                              expanded: folds.keys, moreKids: model.moreKids)) { line in
                deskLine(line)
                    .plainRow()
            }
        } else if typed || !model.awaitsDesk {
            oldRows
        }
    }

    @ViewBuilder
    private func deskLine(_ line: DeskLine) -> some View {
        switch line.kind {
        case .parting:
            Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 4).padding(.vertical, 8)
        case .row(let row, let open):
            DeskRowView(model: model, shelf: shelf, row: row, open: open)
                .contextMenu { deskMenu(row) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if let single = row.single { archiving(model.chat(of: single)) }
                }
        case .inner(let item):
            DeskInnerRow(model: model, item: item)
                .contextMenu { groupMenu(model.chat(of: item)) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { archiving(model.chat(of: item)) }
        case .child(let item):
            row(item)
        case .more:
            // The end of what is here: the computer sends more rows with its next picture.
            let count = model.desk.book.order.count
            DeskRing(size: 16, color: Palette.muted)
                .frame(maxWidth: .infinity)
                .padding(16)
                .accessibilityLabel(Text("正在读取"))
                .task(id: count) { model.desk.show(count + DeskLink.moreRows) }
        case .nothing:
            if !model.listPageBusy, failure == nil { EmptyList(model: model, searching: false) {} }
        case .emptyGroup(let group):
            DeskEmptyGroup(group: group)
                .contextMenu { groupTools(group) }
        case .newGroup:
            newGroup
        }
    }

    /// Long press on a row: pin it and name it, on the computer too; put its one conversation into a group.
    @ViewBuilder
    private func deskMenu(_ row: DeskRow) -> some View {
        Button(LK(row.pinned ? "取消置顶" : "置顶")) { model.onDesk { await $0.pin(row.id, !row.pinned) } }
        Button("改名…") { shelf.rename(row) }
        if let single = row.single { groupMenu(model.chat(of: single)) }
        if let group = model.shownLayout?.groups.first(where: { "grp:" + $0.id == row.id }) {
            Button("删除分组", role: .destructive) { deleting = group }.disabled(model.layoutBusy)
        }
    }

    @ViewBuilder
    private func groupMenu(_ chat: Chat) -> some View {
        if chat.kind.isEmpty {
            Group {
                Button("移到分组…") {
                    if model.shownLayout == nil { model.refreshLayout(force: true) }
                    moving = chat
                }
                if model.shownLayout?.groupOf(rowKey(chat)) != nil {
                    Button("移出分组") { model.removeFromGroup(chat) }
                }
            }.disabled(model.layoutBusy)
        }
    }

    @ViewBuilder
    private func groupTools(_ group: LayoutGroup) -> some View {
        Button("改名…") {
            name = group.name
            naming = NameRequest(group: group, moving: nil)
        }.disabled(model.layoutBusy)
        Button("删除分组", role: .destructive) { deleting = group }.disabled(model.layoutBusy)
    }

    private var newGroup: some View {
        Button("＋ 新建分组", action: chrome.tap {
            name = ""
            naming = NameRequest(group: nil, moving: nil)
        }).foregroundStyle(Palette.accent).disabled(model.layoutBusy)
    }

    /// 归档 behind a row (see [row]).
    @ViewBuilder
    private func archiving(_ chat: Chat) -> some View {
        if !chat.group && chat.kind.isEmpty && model.catalog.can(chat.app, { $0.archive }) {
            Button {
                model.archive(chat)
            } label: {
                Label("归档", systemImage: "archivebox")
            }
            .tint(Color(red: 0x63 / 255, green: 0x66 / 255, blue: 0xF1 / 255))
        }
    }

    @ViewBuilder
    private var oldRows: some View {
        if model.listGroup == "mine", model.shownLayout == nil, let error = model.layoutError {
            Text(LF("读不到电脑上的分组：%@", L(error))).noteFont().foregroundStyle(Palette.muted).plainRow()
        }
        if model.chats.isEmpty && !sections.contains(where: { $0.group != nil || !$0.rows.isEmpty }) {
            if !model.listPageBusy && failure == nil {
                EmptyList(model: model, searching: !query.trimmingCharacters(in: .whitespaces).isEmpty) {
                    query = ""
                    model.clearListFilters()
                }
                .plainRow()
            }
        } else {
            ForEach(items) { item in
                row(item)
                    .plainRow()
            }
            if model.listMore {
                Button("加载更多对话", action: chrome.tap { model.moreChats() })
                    .buttonStyle(PillStyle())
                    .disabled(model.listPageBusy)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    .plainRow()
            } else if mineActive && (model.listSource != "all" || model.listStatus != "all")
                        && sections.allSatisfy({ $0.rows.isEmpty }) && !model.listPageBusy && failure == nil {
                // The groups stay on screen; under them, what Android says too: nothing matches, and 清除筛选.
                EmptyList(model: model, searching: false) {
                    query = ""
                    model.clearListFilters()
                }
                .plainRow()
            }
        }
    }

    @ViewBuilder
    private func row(_ item: ListItem) -> some View {
        switch item.kind {
        case let .section(id, title, count, folded, group):
            let label = HStack {
                if let folded { Text(verbatim: folded ? "▸" : "▾") }
                // Its own key: the heading is "Pinned" in English, while the menu's 置顶 is "Pin".
                if id == "__pinned__" { Text("置顶（段标题）") }
                else if id == "__other__" { Text("其他对话") }
                else { Text(verbatim: title) }
                Spacer()
                if let count { Text(verbatim: String(count)) }
            }
            .noteFont().foregroundStyle(Palette.muted)
            .padding(.leading, 8).padding(.top, 16).padding(.bottom, 4)
            .contentShape(Rectangle())
            if folded != nil {
                Button(action: chrome.tap { layoutFolds.toggle(id) }) { label }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let group { groupTools(group) }
                    }
            } else { label }
        case .emptyGroup:
            Text("长按对话，选「移到分组」放进来").noteFont().foregroundStyle(Palette.muted).padding(.leading, 8)
        case .newGroup:
            newGroup
        case .heading(let name):
            Text(name)
                .noteFont()
                .foregroundStyle(Palette.muted)
                .padding(.leading, 8)
                .padding(.top, 16)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
        case .chat(let chat, let first):
            let key = rowKey(chat)
            // The lift that ends a sidebar swipe started on this row is the swipe's (Chrome.tap).
            Button(action: chrome.tap {
                if chat.group {
                    withAnimation(.easeOut(duration: 0.2)) { folds.toggle(key) }
                } else if !chat.kind.isEmpty {
                    model.openChild(chat, parent: nil)
                } else {
                    model.open(chat)
                }
            }) {
                ChatRow(chat: chat, first: first, open: chat.group ? folds.keys.contains(key) : nil, draft: model.drafts[key],
                        catalog: model.catalog)
            }
            .buttonStyle(RowPressStyle())
            .disabled(model.listPageBusy)
            .contextMenu {
                if !chat.group && chat.kind.isEmpty {
                    if model.catalog.can(chat.app, { $0.rename }) {
                        Button {
                            renameText = chat.title
                            renaming = chat
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                    }
                    Group {
                        if model.shownLayout?.isPinned(key) == true {
                            Button("取消置顶") { model.unpin(chat) }
                        } else { Button("置顶") { model.pin(chat) } }
                    }.disabled(model.layoutBusy)
                    groupMenu(chat)
                }
            }
            // 左滑归档 (spec 4.1, web archive-ui.js): a slide uncovers 归档 and stops there; a tap on it archives. No full
            // swipe: the system's takes a flick as one too, and a conversation went at a brush (user 10-26). 撤销 stays
            // under the list for six seconds. VoiceOver finds it among the row's actions.
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { archiving(chat) }
        case .fold(let chat, let depth):
            let key = rowKey(chat)
            FoldRow(depth: depth, open: folds.keys.contains(key), count: chat.childCount, running: chat.childRunning, toggle: chrome.tap {
                withAnimation(.easeOut(duration: 0.2)) { folds.toggle(key) }
            })
        case .child(let parent, let child, let depth):
            Button(action: chrome.tap { model.openChild(child, parent: parent) }) {
                ChildRow(chat: child, parent: parent, depth: depth, catalog: model.catalog)
            }
            .buttonStyle(RowPressStyle())
            .disabled(model.listPageBusy)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if child.kind == "delegated" {
                    Button("移出") { model.unlinkDelegated(child) }
                }
            }
        case .more(let parent, let left, let depth):
            Button(action: chrome.tap { model.moreChildren(parent) }) {
                Text("再显示 \(min(50, left)) 个（共 \(parent.childCount) 个）")
                    .noteFont()
                    .foregroundStyle(Palette.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 24 + CGFloat(depth - 1) * 12)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            }
            .buttonStyle(RowPressStyle())
        }
    }

    /// The rows in order (Android chatRows): group headings when grouping, a fold row under a conversation with
    /// children, and its open children with 再显示.
    private var mineActive: Bool { model.listGroup == "mine" && model.query.isEmpty && model.shownLayout != nil }

    private var sections: [MineSection] {
        guard mineActive, let layout = model.shownLayout else { return [] }
        return mineSections(chats: model.chats, layout: layout, rows: model.layoutRows, hidden: model.hidden,
                            source: model.listSource, status: model.listStatus, more: model.listMore)
    }

    private var items: [ListItem] {
        if mineActive { return mineListItems(sections, folded: layoutFolds.ids, expanded: folds.keys, more: model.moreKids) }
        let name: (Chat) -> String
        switch model.listGroup {
        case "project": name = { $0.folder.isEmpty ? L("未分组") : $0.folder }
        case "app": name = { Labels.sourceName($0.app, catalog: model.catalog) }
        default: name = { _ in "" }
        }
        let ordered = ["none", "mine"].contains(model.listGroup) ? model.chats
            : model.chats.enumerated().sorted { (name($0.element), $0.offset) < (name($1.element), $1.offset) }.map(\.element)
        var result: [ListItem] = []
        var previous: String?
        for (index, chat) in ordered.enumerated() {
            let heading = name(chat)
            if !heading.isEmpty, heading != previous { result.append(ListItem(id: "group:" + heading, kind: .heading(heading))) }
            previous = heading
            let key = rowKey(chat)
            result.append(ListItem(id: "chat:" + key, kind: .chat(chat, first: index == 0)))
            result += childListItems(chat, expanded: folds.keys, more: model.moreKids)
        }
        return result
    }
}

@Observable
private final class LayoutFolds {
    private(set) var device = ""
    private(set) var ids: Set<String> = []

    func load(_ device: String) {
        guard self.device != device else { return }
        self.device = device
        ids = Set(UserDefaults.standard.stringArray(forKey: "teleply.layoutFolds." + device) ?? [])
    }

    func toggle(_ id: String) {
        if !ids.insert(id).inserted { ids.remove(id) }
        UserDefaults.standard.set(Array(ids), forKey: "teleply.layoutFolds." + device)
    }
}

private struct NameRequest: Identifiable {
    let id = UUID()
    let group: LayoutGroup?
    let moving: Chat?
}

private extension View {
    func groupNameAlert(_ request: Binding<NameRequest?>, text: Binding<String>, busy: Bool,
                        done: @escaping (String, NameRequest) -> Void) -> some View {
        alert(Text(request.wrappedValue?.group == nil ? LK("新建分组") : LK("分组改名")),
              isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } }),
              presenting: request.wrappedValue) { item in
            TextField("分组名称", text: text)
            Button("好") { done(text.wrappedValue, item) }
                .disabled(busy || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
        .onChange(of: text.wrappedValue) {
            if text.wrappedValue.count > 60 { text.wrappedValue = String(text.wrappedValue.prefix(60)) }
        }
    }
}

/// The groups a conversation can be put into; the first page of the new look opens it too.
struct MoveToGroupSheet: View {
    let model: AppModel
    let chat: Chat
    @Environment(\.dismiss) private var dismiss
    @State private var naming: NameRequest?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.shownLayout?.groups ?? []) { group in
                    let current = group.items.contains(rowKey(chat))
                    Button {
                        model.moveToGroup(chat, group)
                        dismiss()
                    } label: {
                        HStack {
                            Text(verbatim: group.name)
                            Spacer()
                            if current { Text("当前") } else { Text("\(group.items.count) 个对话") }
                        }
                    }.disabled(current || model.layoutBusy)
                }
                Button("＋ 新建分组…") {
                    name = ""
                    naming = NameRequest(group: nil, moving: chat)
                }.disabled(model.layoutBusy || model.shownLayout == nil)
            }
            .navigationTitle("移到分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { dismiss() } }
            .groupNameAlert($naming, text: $name, busy: model.layoutBusy) { value, request in
                model.createGroup(value, moving: request.moving)
                dismiss()
            }
            .task {
                if let error = await model.pendingLayoutError() {
                    model.notice = "没改成：" + error
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Open folds of children, kept on this phone (web lbr_conv_folds).
@Observable
final class ListFolds {
    private(set) var keys: Set<String>

    init() {
        keys = Set(UserDefaults.standard.stringArray(forKey: "teleply.list.folds") ?? [])
    }

    func toggle(_ key: String) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        UserDefaults.standard.set(Array(keys).sorted(), forKey: "teleply.list.folds")
    }
}

extension View {
    /// A list row drawn by the page itself: no system separator, inset or background.
    func plainRow() -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
    }
}

/// "对话" with the computer under it (web .app-heading): a menu of the account's computers when there is more
/// than one, ending with 账号与电脑.
private struct ListTitle: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("对话")
                .titleFont()
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            let devices = model.account?.devices ?? []
            let label = model.device?.label ?? L("电脑上的工作，随时继续")
            if devices.count > 1 {
                Menu {
                    Picker("切换电脑", selection: selection) {
                        ForEach(devices) { device in
                            if device.connectable {
                                Text(device.label).tag(device.id)
                            } else {
                                Text(LF("%@（电脑离线）", device.label)).tag(device.id)
                            }
                        }
                    }
                    .pickerStyle(.inline)
                    Section {
                        Button("账号与电脑", systemImage: "desktopcomputer") { model.showComputers() }
                    }
                } label: {
                    Text(label + " ⌄")
                        .captionFont(.medium)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LF("切换电脑，当前是%@", model.device?.label ?? L("未选择"))))
            } else {
                Text(label)
                    .captionFont(.medium)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Picking a computer connects to it; an offline one says so instead of switching.
    private var selection: Binding<String> {
        Binding(get: { model.device?.id ?? "" }, set: { id in
            guard id != model.device?.id, let device = model.account?.devices.first(where: { $0.id == id }) else { return }
            if device.connectable { model.select(device) } else { model.notice = "电脑离线，请在电脑上打开遥应。" }
        })
    }
}

/// 全部 and a chip for each app this computer has, then ⋯ 列表显示 (spec 4.1). Only the computer's own apps: while
/// they are not known yet, only 全部 (and a filter already chosen) with a short note. The chips keep their full
/// width and scroll sideways; the edge they pass under fades while there is more that way. ⋯ stays put.
private struct SourceChips: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @State private var room = EdgeRoom()
    @State private var frame = CGRect.null

    var body: some View {
        let known = model.knownApps
        let apps = known ?? listSourceIDs(model.listSource)
        let options = [("all", L("全部"))] + apps.map { ($0, Labels.sourceName($0, catalog: model.catalog)) }
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(options, id: \.0) { value, label in
                            SourceChip(label: label, selected: value == "all" ? model.listSource == "all" : listSourceIDs(model.listSource).contains(value),
                                       action: chrome.tap {
                                model.listDisplay(source: toggledListSource(current: model.listSource, tapped: value, known: known ?? [], multi: model.multiList))
                                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(value) }
                            })
                            .disabled(model.listPageBusy)
                            .id(value)
                        }
                        if known == nil, model.device != nil {
                            if model.sources.failed != nil, !model.sources.loading {
                                Button("读不到这台电脑的应用 · 重试", action: model.retrySources)
                                    .noteFont()
                                    .foregroundStyle(Palette.accent)
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 40)
                            } else {
                                Text("正在读取这台电脑的应用…")
                                    .noteFont()
                                    .foregroundStyle(Palette.muted)
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 40)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: EdgeRoom.self) { geometry in
                    EdgeRoom(back: geometry.contentOffset.x > 1,
                             forward: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1)
                } action: { _, now in
                    withAnimation(.easeOut(duration: 0.15)) { room = now }
                }
                .mask(fade)
                // While they scroll, a swipe on them is theirs; the sidebar does not come out over it.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0; claim() }
                .onChange(of: room) { claim() }
                .onDisappear { chrome.noPull = .null }
                .onAppear { proxy.scrollTo(listSourceIDs(model.listSource).first ?? "all") }
                .onChange(of: model.listSource) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(listSourceIDs(model.listSource).first ?? "all") } }
            }
            ListDisplayMenu(model: model)
        }
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func claim() {
        chrome.noPull = room.back || room.forward ? frame : .null
    }

    private var fade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(room.back ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 24)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .black.opacity(room.forward ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 24)
        }
    }
}

private struct EdgeRoom: Equatable {
    var back = false
    var forward = false
}

/// A source chip at its full width (web .seg button): accent with its text colour when chosen, otherwise the
/// button colour with an edge on dark.
private struct SourceChip: View {
    let label: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(label)
                .buttonFont()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(selected ? Palette.onAccent : Palette.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(selected ? Palette.accent : Palette.controlFill, in: Capsule())
                .overlay {
                    if scheme == .dark && !selected { Capsule().stroke(Palette.controlBorder, lineWidth: 1) }
                }
                .padding(.vertical, 2)
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// ⋯ 列表显示 (spec 4.1): 分组, 排序, 状态 and 来源, each a picker whose options open as a submenu with the
/// current one ticked.
private struct ListDisplayMenu: View {
    let model: AppModel

    var body: some View {
        let known = model.knownApps
        let apps = known ?? listSourceIDs(model.listSource)
        Menu {
            Picker("分组", selection: Binding(get: { model.listGroup }, set: { model.listDisplay(group: $0) })) {
                Text(LK(model.desk.on ? "和电脑上一样" : "我的分组")).tag("mine")
                Text("不分组").tag("none")
                Text("按项目").tag("project")
                Text("按来源应用").tag("app")
            }
            .pickerStyle(.menu)
            Picker("排序", selection: Binding(get: { model.listSort }, set: { model.listDisplay(sort: $0) })) {
                Text("最近活动").tag("updated")
                Text("创建时间").tag("created")
            }
            .pickerStyle(.menu)
            Picker("状态", selection: Binding(get: { model.listStatus }, set: { model.listDisplay(status: $0) })) {
                Text("全部").tag("all")
                Text("运行中").tag("running")
                Text("等待处理").tag("waiting")
                Text("已结束").tag("idle")
            }
            .pickerStyle(.menu)
            if model.multiList {
                Menu("来源") {
                    CheckRow(title: "全部应用", on: model.listSource == "all") {
                        model.listDisplay(source: "all")
                    }
                    ForEach(apps, id: \.self) { app in
                        CheckRow(title: Labels.sourceName(app, catalog: model.catalog), on: listSourceIDs(model.listSource).contains(app)) {
                            model.listDisplay(source: toggledListSource(current: model.listSource, tapped: app, known: known ?? [], multi: true))
                        }
                    }
                }
            } else {
                Picker("来源", selection: Binding(get: { model.listSource }, set: { model.listDisplay(source: $0) })) {
                    Text("全部应用").tag("all")
                    ForEach(apps, id: \.self) { app in
                        Text(Labels.sourceName(app, catalog: model.catalog)).tag(app)
                    }
                }
                .pickerStyle(.menu)
            }
            if known == nil {
                Text(L(model.sources.failed != nil && !model.sources.loading ? "读不到这台电脑上有哪些应用，可在列表上方重试" : "正在读取这台电脑上的应用…"))
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 30, height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(Text("列表显示选项"))
    }
}

/// The search capsule under the chips (web placeholder). Searches as typing stops, or on the keyboard's search key.
private struct SearchLine: View {
    @Binding var query: String
    let search: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("搜索对话标题或文件夹").foregroundStyle(Palette.muted))
                .bodyFont()
                .foregroundStyle(Palette.ink)
                .tint(Palette.accent)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit(search)
                .accessibilityLabel(Text("搜索对话标题或文件夹"))
            if !query.isEmpty {
                Button {
                    query = ""
                    search()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.muted)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel(Text("清除搜索"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .background(Palette.controlFill, in: Capsule())
        .overlay {
            if scheme == .dark { Capsule().stroke(Palette.controlBorder, lineWidth: 1) }
        }
        .padding(.bottom, 8)
    }
}

/// The bar under the list after an archive (web .undo-bar): 对话已归档 and the title, 撤销 for six seconds; while
/// Claude still reads the archive back, 正在归档… and no 撤销 yet.
private struct UndoBar: View {
    let model: AppModel

    var body: some View {
        if let undo = model.undo {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(undo.waiting ? "正在归档…" : "对话已归档"))
                        .smallBodyFont()
                        .foregroundStyle(.white)
                    Text(undo.chat.title)
                        .captionFont()
                        .foregroundStyle(Color(red: 0xAA / 255, green: 0xB3 / 255, blue: 0xC5 / 255))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("撤销") { model.undoArchive() }
                    .scaledFont(15, .bold, relativeTo: .callout)
                    .foregroundStyle(Color(red: 0x9F / 255, green: 0xB8 / 255, blue: 0xFF / 255).opacity(undo.waiting ? 0.4 : 1))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(undo.waiting)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(Color(red: 0x1F / 255, green: 0x24 / 255, blue: 0x30 / 255), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: 520)
            .padding(.horizontal, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .task(id: "\(undo.serial)|\(undo.waiting)") {
                AccessibilityNotification.Announcement(L(undo.waiting ? "正在归档" : "对话已归档")).post()
                guard !undo.waiting else { return }
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { model.dropUndo(undo.serial) }
            }
        }
    }
}

/// No rows (spec 8.2; Android EmptyList): which filters apply, with 清除筛选; a computer without any of the apps
/// says so with 重试 instead.
private struct EmptyList: View {
    let model: AppModel
    let searching: Bool
    let clear: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if model.knownApps?.isEmpty == true {
                Text("这台电脑上没有找到桌面应用")
                    .headingFont()
                    .foregroundStyle(Palette.ink)
                Text("在电脑上安装 Codex、Claude 或 DeepSeek 桌面版，再点「重试」。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                Button("重试", action: model.retrySources)
                    .buttonStyle(PillStyle())
            } else {
                Text("没有找到对话")
                    .headingFont()
                    .foregroundStyle(Palette.ink)
                if !conditions.isEmpty {
                    Text(LF("当前条件：%@", conditions.joined(separator: L("，"))))
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    if model.device != nil {
                        Button("新建对话") { model.startNew(app: listSourceIDs(model.listSource).first ?? model.app) }
                            .buttonStyle(PillStyle(kind: .primary))
                    }
                    if searching || model.listSource != "all" || model.listStatus != "all" {
                        Button("清除筛选", action: clear)
                            .buttonStyle(PillStyle())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private var conditions: [String] {
        var parts: [String] = []
        if model.listSource != "all" {
            parts.append(LF("来源：%@", listSourceIDs(model.listSource).map { Labels.sourceName($0, catalog: model.catalog) }.joined(separator: "、")))
        }
        let states = ["running": "运行中", "waiting": "等待处理", "idle": "已结束"]
        if model.listStatus != "all" { parts.append(LF("状态：%@", L(states[model.listStatus] ?? ""))) }
        if searching { parts.append(LF("搜索：%@", model.query)) }
        return parts
    }
}
