import SwiftUI
import TeleplyModel
import TeleplyState

enum HomePanel { case settings, usage }

/// The feed belongs to the workspace, not to either side of the slide. CoW values avoid
/// walking the book for each frame of a drag or each keystroke.
private struct HomeInput: Equatable {
    let place: ChatKey?
    let binding: Int
    let book: DeskBook
    let clicks: DeskClicks
    let open: String
    let live: Bool
    let down: Bool
    let hidden: Set<String>
    let away: Set<String>
    let jobs: [NewJob]
    let layout: [String: Chat]
    let chats: [Chat]
    let tree: JSONValue
    let extra: [String: [DeskItem]]
    let apps: [String]?

    @MainActor init(_ model: AppModel, _ state: HomeState) {
        place = model.homePlace
        binding = model.desk.bindingID
        live = model.desk.on
        var feed = model.desk.on ? model.desk.book : model.shelf.book
        // Heartbeat clock adjustments never change membership or order.
        feed.offset = 0
        book = feed
        clicks = model.desk.clicks
        open = model.desk.open
        down = model.desk.down
        hidden = model.hidden
        away = model.homeAway
        jobs = model.dockJobs
        layout = model.layoutRows
        chats = model.chats
        tree = model.tree
        extra = state.extra
        apps = model.knownApps
    }
}

/// When the draft of the main page may have to change its assistant.
private struct HomeAim: Equatable {
    let single: String?
    let app: String
    let apps: [String]
    let ready: Bool

    @MainActor init(_ model: AppModel, _ state: HomeState) {
        let workspace = model.workspace
        single = state.filter.single
        app = model.app
        apps = model.sideChatApps
        ready = model.screen == .chats && model.pendingNew == nil && workspace.key?.chat == "@new" && workspace.ready
            && workspace.pane == nil
    }
}

struct HomeFeed: ViewModifier {
    let model: AppModel
    @State private var state = HomeState()
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var selection: Chat?
    /// The only assistant shown that the draft already went to. A conversation opened and left afterwards keeps its own.
    @State private var aimed: String?
    /// Something came while everything moved, and now it stands.
    private var due: Bool { state.needsUpdate && !state.scrolling && !state.sliding && !stage.busy }

    func body(content: Content) -> some View {
        @Bindable var page = state
        content
            .environment(state)
            .onChange(of: still, initial: true) { state.still = still }
            .following(HomeInput(model, state)) { old, new in
                let changed = old.place != new.place || old.binding != new.binding || old.book.run != new.book.run
                if old.place != new.place || state.owner != new.place {
                    chrome.closeDrawer()
                    selection = nil
                    aimed = nil
                    state.clear()
                    state.bindSources(model)
                } else if changed {
                    state.extra = [:]
                } else if !state.extra.isEmpty, old.book.rows != new.book.rows {
                    state.extra = state.extra.filter { old.book.rows[$0.key]?.count == new.book.rows[$0.key]?.count }
                }
                if state.known == nil || old.layout != new.layout || old.chats != new.chats || old.tree != new.tree {
                    state.known = model.homeChats
                }
                if stage.busy && !changed && old.down == new.down { state.needsUpdate = true }
                else { state.refresh(model, force: changed || old.down != new.down) }
            }
            .following(due) { _, now in if now { state.refresh(model) } }
            .following(HomeAim(model, state)) { _, now in aim(now) }
            .task(id: model.homePlace) {
                guard model.homePlace != nil else { return }
                model.loadProjects()
            }
            .sheet(item: $page.childrenOf, onDismiss: {
                if let item = selection {
                    selection = nil
                    if model.openItem?.key != rowKey(item) { model.open(item) }
                }
            }) { parent in
                HomeChildren(model: model, parent: parent) { item in
                    selection = item
                    state.childrenOf = nil
                }
                .environment(state)
            }
            .sheet(item: $page.moving) { chat in MoveToGroupSheet(model: model, chat: chat) }
            .alert("改名", isPresented: Binding(get: { state.naming != nil }, set: { if !$0 { state.naming = nil } }),
                   presenting: state.naming) { row in
                TextField("名字", text: $page.name).accessibilityIdentifier("home.rename.name")
                Button("好") {
                    let name = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { model.onDesk { await $0.name(row.id, name) } }
                }.accessibilityIdentifier("home.rename.ok")
                Button("取消", role: .cancel) {}.accessibilityIdentifier("home.rename.cancel")
            }
    }

    /// 只看一家 also decides where a new conversation begins, once per choice. An assistant that cannot begin one gives way to the
    /// one used last.
    private func aim(_ now: HomeAim) {
        if now.single == nil { aimed = nil }
        guard now.ready else { return }
        if let single = now.single, single != aimed, now.apps.contains(single) {
            if model.aimNew(at: single) { aimed = single }
        } else if !now.apps.isEmpty, !now.apps.contains(now.app), let first = model.freshApps.first {
            model.aimNew(at: first)
        }
    }
}
