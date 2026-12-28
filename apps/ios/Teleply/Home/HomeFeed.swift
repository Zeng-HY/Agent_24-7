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
    let order: HomeOrder
    let sort: HomeSort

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
        order = state.order
        sort = state.sort
    }
}

struct HomeFeed: ViewModifier {
    let model: AppModel
    @State private var state = HomeState()
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var selection: Chat?

    func body(content: Content) -> some View {
        @Bindable var page = state
        content
            .environment(state)
            .onChange(of: still, initial: true) { state.still = still }
            .onChange(of: HomeInput(model, state), initial: true) { old, new in
                let changed = old.place != new.place || old.binding != new.binding || old.book.run != new.book.run
                if old.place != new.place || state.owner != new.place {
                    chrome.closeDrawer()
                    selection = nil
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
            .onChange(of: state.scrolling || state.sliding || stage.busy) { _, moving in
                if !moving && state.needsUpdate { state.refresh(model) }
            }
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
    }
}
