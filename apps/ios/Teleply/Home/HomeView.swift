import SwiftUI
import TeleplyModel
import TeleplyState

/// The first page of the new look (docs/ios-desk/design.md §3): what runs stands black at the top, what is done lies as white
/// paper, the newest nearest to the thumb, and the black bar under it takes everything that is said. 全部 (§5) is the same page
/// with everything laid out.
struct HomeView: View {
    let model: AppModel
    /// Room the window's own controls take at the top-left (iPadOS 26); 0 on a phone or full screen.
    var windowControlsInset: CGFloat = 0
    @State private var state = HomeState()
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var pictures
    @State private var keeper = BoardKeeper()
    @State private var moving: Chat?
    @State private var group: DeskRow?
    @State private var readingTop: CGFloat?
    @State private var left: Date?
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var ready: String?
    @State private var asked: Set<String> = []

    var body: some View {
        let board = keeper.board(model.home, busy: stage.busy, reading: readingTop != nil && !state.all)
        ZStack {
            if state.all {
                AllThings(model: model, state: state)
                    .environment(\.allBoard, board)
                    .environment(\.allInset, windowControlsInset)
                    .environment(chrome)
                    .transition(.opacity)
            } else {
                page(board).transition(.opacity)
            }
        }
        .environment(\.homeMoving, $moving)
        .environment(\.homePictures, still ? nil : pictures)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: state.all)
        .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
        .environment(\.homeGroup, $group)
        .background(Look.desk)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: board.things.map(\.id)) { state.moved = Date() }
        .onChange(of: model.homePlace) { changedComputer() }
        .onChange(of: state.typing) { _, on in if on { state.pulled = nil } }
        .onChange(of: model.chat?.id) { state.pulled = nil }
        .onChange(of: state.all) {
            state.pulled = nil
            readingTop = nil
            state.scrolledAway = false
            position.scrollTo(edge: .bottom)
        }
        .onChange(of: phase) { returned() }
        .task(id: model.desk.on ? model.device?.id : nil) { await firstPicture() }
        .onChange(of: model.scope) { group = nil }
        .sheet(item: $group) { row in
            HomeGroupSheet(model: model, id: row.id)
                .environment(state)
        }
        .sheet(item: $moving) { chat in MoveToGroupSheet(model: model, chat: chat) }
        .alert("改名", isPresented: naming, presenting: state.naming) { row in
            TextField("名字", text: $state.name).accessibilityIdentifier("home.rename.name")
            Button("好") {
                let name = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.onDesk { await $0.name(row.id, name) } }
            }
            .accessibilityIdentifier("home.rename.ok")
            Button("取消", role: .cancel) {}.accessibilityIdentifier("home.rename.cancel")
        }
    }

    private var naming: Binding<Bool> {
        Binding(get: { state.naming != nil }, set: { if !$0 { state.naming = nil } })
    }

    private var bottom: some View {
        VStack(spacing: 10) {
            if state.all && !state.typing && state.find.isEmpty { HomeSortBar(state: state) }
            HomeBar(model: model, state: state)
        }
        .frame(maxWidth: 560)
    }

    private func page(_ board: HomeBoard) -> some View {
        let notes = HomeNotes(model: model)
        let empty = board.things.isEmpty && board.asks.isEmpty && board.going.isEmpty
        let loading = model.homeFromMemory && empty && !notes.shown
        return ScrollView {
            papers(board)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(readingTop != nil || state.scrolledAway ? .top : .bottom, for: .sizeChanges)
        .scrollDisabled(stage.busy)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: PaperScroll.self) { PaperScroll($0) } action: { old, new in
            scrolled(old, new)
        }
        .onScrollPhaseChange { _, next, context in
            keeper.phase = next
            if next == .interacting {
                if readingTop == nil { readingTop = keeper.top }
                rest()
            }
            if next == .idle {
                // Wait for idle before restoring arrivals. Never interrupt a drag with a programmatic scroll.
                keeper.bottom = PaperScroll(context.geometry).gap < 8
                if keeper.bottom { followBottom() }
                askForRows()
            }
        }
        .overlay {
            if empty && !model.homeFromMemory && !notes.shown {
                Text("还没有事。按住下面的黑条，说一件")
                    .scaledFont(17).foregroundStyle(Look.dim)
                    .multilineTextAlignment(.center).padding(.horizontal, Look.side)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { rest() }
        .accessibilityIdentifier("home")
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                notes
                if loading { DelayedProgressLine(busy: loading) }
                GoingCapsules(model: model, state: state, going: board.going)
            }
            .frame(maxWidth: 560)
            .padding(.leading, windowControlsInset)
            // Even with no capsules, paint all the way through the system status area.
            .frame(maxWidth: .infinity, minHeight: 1)
            .background(Look.desk, ignoresSafeAreaEdges: .top)
            .frame(minHeight: readingTop, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keeper.top = $0 }
        }
        .transaction { transaction in
            // A taller header (e.g. reconnecting) can still grow without sliding the paper below it.
            if readingTop != nil { transaction.scrollContentOffsetAdjustmentBehavior = .disabled }
        }
    }

    private func papers(_ board: HomeBoard) -> some View {
        let starts = fileNumbers(board)
        return VStack(spacing: 0) {
            if board.more || board.things.count > 80 {
                Button(action: stage.tap { state.turn(toAll: true) }) {
                    Text("更早的在「全部」里 ›")
                        .scaledFont(14, relativeTo: .subheadline)
                        .foregroundStyle(Look.dim)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("home.earlier")
            }
            ForEach(board.things.prefix(80).reversed()) { thing in
                let entries = state.open[thing.row.id].map { thingEntries(thing.row, $0, hidden: model.hidden) }
                ThingRow(model: model, state: state, thing: thing, face: model.face(of: thing),
                         draft: model.drafts[thing.top.key], entries: entries, offset: model.desk.book.offset,
                         madeFrom: starts[thing.id] ?? 0)
                    .equatable()
                    .transition(.opacity)
            }
        }
        .scrollTargetLayout()
        .animation(still ? nil : Look.move, value: board.things.map(\.id))
        .padding(.horizontal, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    /// Count visible chips in the computer's order, before reversing the rows for the stack.
    private func fileNumbers(_ board: HomeBoard) -> [String: Int] {
        var starts: [String: Int] = [:]
        var next = 0
        for thing in board.things.prefix(80) where !thing.unreadMade.isEmpty {
            starts[thing.id] = next
            next += 1
        }
        return starts
    }

    private func rest() {
        state.pulled = nil
        if state.typing { state.rest() }
    }

    private func followBottom() {
        guard readingTop != nil || state.scrolledAway else { return }
        readingTop = nil
        state.scrolledAway = false
        position.scrollTo(edge: .bottom)
    }

    private func changedComputer() {
        readingTop = nil
        state.clear()
        group = nil
        moving = nil
        ready = nil
        asked = []
        keeper = BoardKeeper()
        position.scrollTo(edge: .bottom)
    }

    private func returned() {
        if phase != .active && left == nil { left = Date() }
        guard phase == .active, let since = left else { return }
        left = nil
        guard Date().timeIntervalSince(since) >= 600, !state.typing else { return }
        state.turn(toAll: false)
        state.pulled = nil
        readingTop = nil
        state.scrolledAway = false
        position.scrollTo(edge: .bottom)
    }

    private func firstPicture() async {
        guard model.desk.on, let id = model.device?.id, !asked.contains(id) else { return }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard !Task.isCancelled, model.device?.id == id else { return }
        ready = id
        askForRows()
    }

    private func askForRows() {
        guard let id = ready, id == model.device?.id, !asked.contains(id), model.desk.on,
              !state.all, keeper.bottom, keeper.phase == .idle, !state.scrolledAway else { return }
        asked.insert(id)
        if model.desk.asking < 80 { model.desk.show(80) }
    }

    private func scrolled(_ old: PaperScroll, _ new: PaperScroll) {
        keeper.bottom = new.gap < 8
        if keeper.phase == .idle { askForRows() }
        guard keeper.phase == .interacting || keeper.phase == .decelerating else { return }
        // A folding question changes the visible end even with a stationary finger.
        guard old.top == new.top, old.inset == new.inset, old.height == new.height else { return }
        if new.y < old.y && new.gap > 36 { state.scrolledAway = true }
    }
}

private nonisolated struct PaperScroll: Equatable {
    let y: CGFloat
    let height: CGFloat
    let top: CGFloat
    let inset: CGFloat
    let gap: CGFloat

    init(_ geometry: ScrollGeometry) {
        y = geometry.contentOffset.y
        height = geometry.contentSize.height
        top = geometry.contentInsets.top
        inset = geometry.contentInsets.bottom
        gap = height - geometry.visibleRect.maxY + inset
    }
}

/// No observation: neither remembering the last board nor tracking a drag should invalidate all the rows.
private final class BoardKeeper {
    private var last = HomeBoard()
    var top: CGFloat = 1
    var bottom = true
    var phase: ScrollPhase = .idle

    func board(_ live: HomeBoard, busy: Bool, reading: Bool) -> HomeBoard {
        guard !busy else { return last }
        if reading {
            // Keep the order under the finger. Apply removals and live text, defer arrivals to the bottom.
            let current = Dictionary(live.things.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            last.things = last.things.compactMap { current[$0.id] }
            last.asks = live.asks
            last.going = live.going
        } else {
            last = live
        }
        return last
    }
}

extension EnvironmentValues {
    @Entry var allBoard = HomeBoard()
    @Entry var allInset: CGFloat = 0
    @Entry var homeGroup: Binding<DeskRow?> = .constant(nil)
    @Entry var homeMoving: Binding<Chat?> = .constant(nil)
    @Entry var homePictures: Namespace.ID? = nil
}

extension View {
    /// Only the pictures travel. The row's tap area stays in the list.
    @ViewBuilder
    func homePicture(_ id: String, in pictures: Namespace.ID?) -> some View {
        if let pictures {
            matchedGeometryEffect(id: id, in: pictures)
        } else {
            self
        }
    }
}
