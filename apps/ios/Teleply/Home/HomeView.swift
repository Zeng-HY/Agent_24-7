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
    /// Redraw once when deferred rows or header measurements can be applied.
    @State private var turns = 0
    @State private var left: Date?
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var ready: String?
    @State private var asked: Set<String> = []

    var body: some View {
        let _ = turns
        let hold = !state.all && keeper.holds
        let board = keeper.board(model.home, busy: stage.busy, hold: hold)
        return observedBoard(board, hold: hold)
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

    private func observedBoard(_ board: HomeBoard, hold: Bool) -> some View {
        reactivePage(board, hold: hold)
        .onChange(of: model.homePlace) { changedComputer() }
        .onChange(of: state.typing) { _, on in if on { state.pulled = nil } }
        .onChange(of: model.chat?.id) { state.pulled = nil }
        .onChange(of: state.all) { _, all in
            state.pulled = nil
            if !all { home() }
        }
        .onChange(of: phase) { returned() }
        .task(id: model.desk.on ? model.device?.id : nil) { await firstPicture() }
        .onChange(of: model.scope) { group = nil }
    }

    private func reactivePage(_ board: HomeBoard, hold: Bool) -> some View {
        let ids: [String] = board.going.map(\.id)
        return homeSurface(board, hold: hold)
        .onChange(of: keeper.changes) { state.moved = Date() }
        .onChange(of: ids) { state.moved = Date() }
        .onChange(of: still, initial: true) { state.still = still }
        .onChange(of: stage.busy) { _, busy in if !busy { landed() } }
        .onChange(of: state.scrolledAway) { _, away in
            // The question was opened by its disc: the list goes to its lower end with it.
            guard !away else { return }
            keeper.away = false
            if keeper.phase == .idle || keeper.phase == .animating { goAfter() }
        }
    }

    private func homeSurface(_ board: HomeBoard, hold: Bool) -> some View {
        ZStack {
            if state.all {
                AllThings(model: model, state: state)
                    .environment(\.allBoard, board)
                    .environment(\.allInset, windowControlsInset)
                    .environment(chrome)
                    .transition(.opacity)
            } else {
                page(board, hold: hold).transition(.opacity)
            }
        }
        .environment(\.homeMoving, $moving)
        .environment(\.homePictures, still ? nil : pictures)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: state.all)
        .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
        .environment(\.homeGroup, $group)
        .background(Look.desk)
        .toolbar(.hidden, for: .navigationBar)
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

    private func page(_ board: HomeBoard, hold: Bool) -> some View {
        let notes = HomeNotes(model: model)
        let empty = board.things.isEmpty && board.asks.isEmpty && board.going.isEmpty
        let loading = model.homeFromMemory && empty && !notes.shown
        return ScrollView {
            papers(board)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(keeper.above ? .bottom : .top, for: .sizeChanges)
        .scrollDisabled(stage.busy)
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: PaperScroll.self) { PaperScroll($0) } action: { old, new in
            scrolled(old, new)
        }
        .onScrollPhaseChange { _, next, context in
            keeper.phase = next
            if next == .interacting {
                keeper.landing?.cancel()
                keeper.unfolding = nil
                state.pulled = nil
            }
            if next == .idle {
                keeper.scroll = PaperScroll(context.geometry)
                landed()
            }
        }
        .onAppear {
            keeper.phase = .idle
            keeper.chased = nil
            state.arrange = arrange
            landed()
        }
        .onDisappear {
            keeper.landing?.cancel()
            state.arrange = nil
        }
        .overlay {
            if empty && !model.homeFromMemory && !notes.shown {
                Text("还没有事。按住下面的黑条，说一件")
                    .scaledFont(17).foregroundStyle(Look.dim)
                    .multilineTextAlignment(.center).padding(.horizontal, Look.side)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if stage.tapsAllowed { rest() } }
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
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                keeper.header = height
                if !keeper.holds { keeper.headerRested = height }
            }
            // One capsule less would move the list under the finger. One more hangs over it.
            .frame(height: hold ? keeper.headerRested : nil, alignment: .top)
            .background(Look.desk, ignoresSafeAreaEdges: .top)
        }
        .transaction { transaction in
            if keeper.holds { transaction.scrollContentOffsetAdjustmentBehavior = .disabled }
        }
    }

    private func papers(_ board: HomeBoard) -> some View {
        let starts = fileNumbers(board)
        let open = keeper.open(state.open)
        return VStack(spacing: 0) {
            if board.earlier {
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
            ForEach(board.things.prefix(HomeBoard.drawn).reversed()) { thing in
                let unfolded = open[thing.row.id]
                ThingRow(model: model, state: state, thing: thing, face: model.face(of: thing),
                         draft: model.drafts[thing.top.key],
                         entries: unfolded.map { thingEntries(thing.row, $0.items, hidden: model.hidden) },
                         whole: unfolded?.whole ?? true, offset: model.desk.book.offset, madeFrom: starts[thing.id] ?? 0)
                    .equatable()
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home.papers")) } action: { keeper.frames[thing.id] = $0 }
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named("home.papers"))
        // Only what comes, goes or changes places on the glass. Older rows above it would jump on their way.
        .animation(still ? nil : Look.move, value: keeper.changes)
        .padding(.horizontal, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    /// Count visible chips in the computer's order, before reversing the rows for the stack.
    private func fileNumbers(_ board: HomeBoard) -> [String: Int] {
        var starts: [String: Int] = [:]
        var next = 0
        for thing in board.things.prefix(HomeBoard.drawn) where !thing.unreadMade.isEmpty {
            starts[thing.id] = next
            next += 1
        }
        return starts
    }

    private func rest() {
        state.pulled = nil
        if state.typing { state.rest() }
    }

    private func changedComputer() {
        keeper.landing?.cancel()
        state.clear()
        group = nil
        moving = nil
        ready = nil
        asked = []
        keeper = BoardKeeper()
        home()
    }

    private func returned() {
        if phase != .active && left == nil { left = Date() }
        guard phase == .active, let since = left else { return }
        left = nil
        guard Date().timeIntervalSince(since) >= 600, !state.typing else { return }
        state.turn(toAll: false)
        state.pulled = nil
        home()
    }

    private func firstPicture() async {
        guard model.desk.on, let id = model.device?.id, !asked.contains(id) else { return }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard !Task.isCancelled, model.device?.id == id else { return }
        ready = id
        askForRows()
    }

    private func askForRows() {
        guard let id = ready, id == model.device?.id, !asked.contains(id), model.desk.on, !state.all,
              keeper.scroll.gap < 8, !keeper.holds, !state.scrolledAway else { return }
        asked.insert(id)
        if model.desk.asking < 80 { model.desk.show(80) }
    }

    // MARK: Where the list stands

    /// The list never moves by itself: when something on it grows or shrinks, what stands above keeps its place. While it lies at its
    /// lower end and that end has gone further down, it goes after it (design §3.1).
    private func scrolled(_ old: PaperScroll, _ new: PaperScroll) {
        let same = old.height == new.height && old.inset == new.inset && old.head == new.head
        keeper.scroll = new
        // The bar has grown, or a capsule went: something else lies under the finger now.
        if abs(old.inset - new.inset) > 8 || abs(old.head - new.head) > 8 { state.moved = Date() }
        if keeper.above {
            keeper.above = false
            turns += 1
        }
        if old.height != new.height, let row = keeper.unfolding {
            keeper.unfolding = nil
            // Just as far up as it takes to see all of it, and never so far that its name leaves the screen.
            let lift = min(max(0, new.height - old.height - (new.end - row.maxY)), max(0, row.minY - new.top))
            keeper.away = new.gap - lift >= 8
            if keeper.away {
                if lift > 0 { glide { position.scrollTo(y: new.top + lift) } }
                return
            }
        }
        if keeper.phase == .idle || keeper.phase == .animating {
            if new.gap < 8 { atEnd() }
            if !same { goAfter() }
            catchUp()
        } else if same, keeper.phase == .interacting || keeper.phase == .decelerating {
            // A finger moves it. A question that folds changes the visible end even under a finger that lies still.
            keeper.away = new.gap >= 8
            if new.y < old.y && new.gap > 36 + state.questionHeight { state.scrolledAway = true }
        }
    }

    private func atEnd() {
        keeper.away = false
        keeper.chased = nil
        if state.scrolledAway { state.scrolledAway = false }
    }

    private func goAfter() {
        guard !keeper.away, !stage.busy, keeper.scroll.gap > 1 else { return }
        glide { position.scrollTo(edge: .bottom) }
    }

    private func glide(_ action: () -> Void) { withAnimation(still ? nil : Look.move, action) }

    /// The list has come to rest, or the finger that held something is gone.
    private func landed() {
        guard keeper.phase == .idle, !state.all, !stage.busy else { return }
        keeper.unfolding = nil
        let gap = keeper.scroll.gap
        if gap < 8 { atEnd() }
        // Only once for the same gap: were it never to close, this would never end.
        if !keeper.away, gap > 1, gap != keeper.chased {
            keeper.chased = gap
            goAfter()
        }
        askForRows()
        catchUp()
    }

    /// What waited while the list was held comes in, all at once.
    private func catchUp() {
        guard keeper.waiting || keeper.header != keeper.headerRested, !stage.busy, !keeper.holds else { return }
        keeper.headerRested = keeper.header
        turns += 1
    }

    /// To the lower end with the question open, as if the app had just been opened.
    private func home() {
        keeper.landing?.cancel()
        state.scrolledAway = false
        keeper.away = false
        keeper.above = false
        keeper.unfolding = nil
        keeper.phase = .idle
        position.scrollTo(edge: .bottom)
    }

    /// A row is about to unfold. It stays where it is and pushes away what lies below it; only when there is not enough room does the
    /// list go up, once it knows its new size ([scrolled]).
    private func arrange(_ row: DeskRow) {
        keeper.landing?.cancel()
        let atBottom = keeper.scroll.gap < 8 && keeper.lastRow == row.place
        keeper.above = false
        keeper.away = true
        keeper.unfolding = keeper.frames[row.place]
        keeper.landing = Task {
            // Should nothing have grown, the list must not wait for it any longer.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // A bottom anchor requested during layout can still refer to the old bottom.
            // Check the actual expanded frame once, leaving its title above the children.
            if atBottom, keeper.phase == .idle, !stage.busy, state.open[row.id] != nil,
               let frame = keeper.frames[row.place] {
                let scroll = keeper.scroll
                let lift = min(frame.maxY - scroll.end, frame.minY - scroll.top)
                if lift > 1 {
                    keeper.unfolding = nil
                    keeper.away = scroll.gap - lift >= 8
                    glide { position.scrollTo(y: scroll.top + lift) }
                    return
                }
            }
            landed()
        }
    }
}

private nonisolated struct PaperScroll: Equatable {
    var y: CGFloat = 0
    var height: CGFloat = 0
    /// How much of the glass the capsules cover, and the bar.
    var head: CGFloat = 0
    var inset: CGFloat = 0
    /// What is seen between them, in the content's own measure, and how far the content goes on below that.
    var top: CGFloat = 0
    var end: CGFloat = 0
    var gap: CGFloat = 0

    init() {}
    init(_ geometry: ScrollGeometry) {
        y = geometry.contentOffset.y
        height = geometry.contentSize.height
        head = geometry.contentInsets.top
        inset = geometry.contentInsets.bottom
        top = geometry.visibleRect.minY + head
        end = geometry.visibleRect.maxY - inset
        gap = height - end
    }
}

/// What the list of the first page shows and where it stands. No observation: neither remembering the last board nor following a drag
/// should draw all the rows again.
private final class BoardKeeper {
    private var last = HomeBoard()
    var lastRow: String? { last.things.first?.id }
    var landing: Task<Void, Never>?
    private var busy = false
    /// What stood there when the list last lay at its lower end; no more than are drawn, or another one would come in for each that goes.
    private var rested = HomeBoard()
    private var unfolded: [String: HomeState.Unfolded] = [:]
    /// Something new waits until the list is back there.
    private(set) var waiting = false
    /// Goes up when rows on the glass come, go or change places: only that is animated.
    private(set) var changes = 0
    /// The last change of the rows lay above the glass, or brought the first ones of all: what is seen must not move.
    var above = false

    var phase: ScrollPhase = .idle
    /// The person took the list away from its lower end, with a finger or by unfolding something. It stays there.
    var away = false
    /// Where a row stood before it was unfolded, until the list knows its new size.
    var unfolding: CGRect?
    /// The gap the list last went after when it came to rest.
    var chased: CGFloat?
    var scroll = PaperScroll()
    var frames: [String: CGRect] = [:]
    /// How high the capsules are, and how high they were when the list last lay at its lower end.
    var header: CGFloat = 0
    var headerRested: CGFloat?

    /// The list is on its way, or lies anywhere but at its lower end.
    var holds: Bool { phase != .idle || unfolding != nil || (away && scroll.gap >= 8) }

    /// What is drawn: while [busy] exactly what was drawn before. While [hold], every row keeps its place and its height; what is said in it is always the newest.
    func board(_ live: HomeBoard, busy: Bool, hold: Bool) -> HomeBoard {
        // The app can also begin with a conversation: then nothing was drawn here yet.
        self.busy = busy && last != HomeBoard()
        if self.busy { return last }
        let before = last
        last = live
        if hold, !rested.things.isEmpty {
            let now = Dictionary(live.things.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var used = Set(rested.things.map(\.id))
            last.more = rested.more
            last.things = rested.things.compactMap { old in
                // A thing that gets its second conversation goes by another id: it is found by the one it had.
                guard var thing = now[old.id] ?? live.things.first(where: { one in
                    one.row.items.contains { $0.key == old.top.key } && used.insert(one.id).inserted
                }) else { return nil }
                // File actions still see all results. Only new inline chips wait for the bottom.
                if old.unreadMade.isEmpty { thing.unreadMade = [] }
                if thing.count > old.count { (thing.row.count, thing.row.items) = (old.row.count, old.row.items) }
                return thing
            }
        } else {
            rested = live
            rested.more = live.earlier
            rested.things = Array(live.things.prefix(HomeBoard.drawn))
        }
        waiting = last != live
        compare(before)
        return last
    }

    /// Both lists begin with the lowest row. As far as they are the same from there on, nothing has moved.
    private func compare(_ before: HomeBoard) {
        let old = marks(before), new = marks(last)
        guard old != new || before.earlier != last.earlier else { return }
        let same = zip(old, new).prefix { $0 == $1 }.count
        above = same == old.count || same > 0 && (frames[before.things[same - 1].id]?.minY ?? .infinity) <= scroll.top
        if !above { changes += 1 }
    }

    /// A row with files is higher.
    private func marks(_ board: HomeBoard) -> [String] {
        board.things.prefix(HomeBoard.drawn).map { !$0.unreadMade.isEmpty ? $0.id + "|files" : $0.id }
    }

    /// The rows unfolded in place; as long as [board] keeps still, those of the same moment.
    func open(_ live: [String: HomeState.Unfolded]) -> [String: HomeState.Unfolded] {
        if !busy { unfolded = live }
        return unfolded
    }
}

private extension HomeBoard {
    /// More rows than these are only in 全部.
    static let drawn = 80
    var earlier: Bool { more || things.count > Self.drawn }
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
