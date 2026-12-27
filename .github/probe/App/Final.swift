import SwiftUI
import UIKit

// The list of the first page with plain rows: its functions and its keeper are those that go into the app, word for word
// (made by a script from the prepared code). Only the rows, the bars and the buttons are stand-ins. Everything it does is written down.

// MARK: Stand-ins

enum Look {
    static let move = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let grow = Animation.spring(response: 0.32, dampingFraction: 0.88)
}
nonisolated struct DeskItem: Equatable { var key: String }
nonisolated struct DeskRow: Equatable, Identifiable {
    var id: String
    var count = 1
    var items: [DeskItem]
    var place: String { id }
}
nonisolated struct HomeThing: Equatable, Identifiable {
    var row: DeskRow
    var fresh = false
    var made: [Int] = []
    var top: DeskItem { row.items[0] }
    var id: String { row.place }
    var count: Int { row.count }
    init(_ id: String, fresh: Bool = false, made: [Int] = []) {
        row = DeskRow(id: id, items: [DeskItem(key: id)])
        self.fresh = fresh
        self.made = made
    }
}
nonisolated struct HomeBoard: Equatable {
    var asks = 0
    var going = 2
    var things: [HomeThing] = []
    var more = false
}
@Observable final class HoldStage { var busy = false }
@Observable final class HomeState {
    struct Unfolded: Equatable { var lines: Int }
    var scrolledAway = false
    var open: [String: Unfolded] = [:]
    @ObservationIgnored var moved = Date.distantPast
    @ObservationIgnored var questionHeight: CGFloat = 0
    @ObservationIgnored var arrange: ((DeskRow, Int) -> Void)?
    func close() {}
    func toggle(_ row: DeskRow, _ lines: Int) {
        let folding = open[row.id] != nil
        moved = Date()
        withAnimation(Look.move) {
            arrange?(row, folding ? 0 : lines)
            open[row.id] = folding ? nil : Unfolded(lines: lines)
        }
    }
}
@Observable final class Desk {
    enum Screen { case list, reading }
    var home = HomeBoard(things: (0..<24).map { HomeThing("r\($0)") })
    var screen = Screen.list
    var justPutAway: DeskRow?
}

/// What was asked for and what came of it, in milliseconds from the last button on.
enum Trace {
    static var start = CACurrentMediaTime()
    static var lines: [String] = []
    static func begin() { start = CACurrentMediaTime(); lines = [] }
    static func add(_ what: String) { if lines.count < 60 { lines.append("\(Int((CACurrentMediaTime() - start) * 1000)) \(what)") } }
}

// MARK: The page

struct FinalPage: View {
    @State private var model = Desk()
    @State private var state = HomeState()
    @State private var stage = HoldStage()

    var body: some View {
        NavigationStack {
            FinalHome(model: model, state: state, stage: stage)
                .navigationDestination(isPresented: Binding(get: { model.screen == .reading }, set: { if !$0 { model.screen = .list } })) {
                    Color.white.overlay { Text(verbatim: "a conversation") }.navigationBarBackButtonHidden(false)
                }
        }
        .overlay(alignment: .bottom) { FinalButtons(model: model, state: state) }
    }
}

struct FinalHome: View {
    let model: Desk
    let state: HomeState
    let stage: HoldStage
    @State private var keeper = BoardKeeper()
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var turns = 0
    private let still = false

    var body: some View {
        let _ = turns
        let covered = model.screen == .reading
        // Before [cover]: right before this page is seen again it is drawn as it then shall be.
        let hold = keeper.holds
        let cover = keeper.cover(covered)
        let board = keeper.board(model.home, busy: stage.busy || cover == .leaving, hold: hold, covered: cover == .covered,
                                 put: model.justPutAway?.id)
        let _ = Trace.add("body \(cover) \(hold ? "held" : "free") \(board.things.count) rows")
        ZStack {
            page(board, hold: hold)
        }
        .transaction { change in
            guard cover == .covered || cover == .back else { return }
            change.animation = nil
            change.disablesAnimations = true
        }
        .onChange(of: covered) {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                turns += 1
                landed()
            }
        }
        .onChange(of: keeper.changes) { state.moved = Date() }
        .onChange(of: stage.busy) { _, busy in if !busy { landed() } }
        .onChange(of: state.scrolledAway) { _, away in
            guard !away else { return }
            keeper.away = false
            keeper.wanted = nil
            if !keeper.fingers { goAfter() }
        }
        .onChange(of: position) { _, now in
            var words = "position"
            if now.edge != nil { words += " edge" }
            if let y = now.y { words += " y \(Int(y))" }
            if now.isPositionedByUser { words += " by hand" }
            Trace.add(words)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            let asks = model.home.asks > 0 && !state.scrolledAway
            Color.black.frame(height: asks ? 260 : 72).clipShape(RoundedRectangle(cornerRadius: 28)).padding(.horizontal, 14)
                .animation(Look.grow, value: asks)
                .onChange(of: model.home.asks, initial: true) { state.questionHeight = model.home.asks > 0 ? 188 : 0 }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func page(_ board: HomeBoard, hold: Bool) -> some View {
        ScrollView {
            papers(board)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(keeper.draw() ? .bottom : .top, for: .sizeChanges)
        .scrollDisabled(stage.busy)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: PaperScroll.self) { PaperScroll($0) } action: { old, new in
            Trace.add("geometry h \(Int(new.height)) top \(Int(new.top)) gap \(Int(new.gap))")
            scrolled(old, new)
        }
        .onScrollPhaseChange { before, next in
            Trace.add("phase \(next)")
            keeper.phase = next
            if next == .interacting {
                state.close()
                keeper.chased = nil
                keeper.wanted = nil
            }
            if next == .idle { landed(later: before == .animating) } else { refresh() }
        }
        .animation(still ? nil : Look.move, value: keeper.changes)
        .onAppear {
            Trace.add("appears")
            keeper.phase = .idle
            keeper.chased = nil
            state.arrange = arrange
            landed()
        }
        .accessibilityIdentifier("list")
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                Color.gray.opacity(0.3).frame(height: CGFloat((board.going + 1) / 2) * 56)
            }
            .frame(maxWidth: 560)
            .frame(minHeight: 1)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                keeper.header = height
                if !keeper.holds { keeper.headerRested = height }
            }
            .frame(height: hold ? keeper.headerRested : nil, alignment: .top)
            .animation(still ? nil : Look.move, value: hold)
        }
        .onChange(of: board.things.count, initial: true) {
            FinalButtons.glass = { [keeper] in keeper.seen }
            FinalButtons.send = { far in
                keeper.away = true
                position.scrollTo(y: keeper.scroll.top - far)
            }
        }
    }

    private func papers(_ board: HomeBoard) -> some View {
        let open = keeper.open(state.open)
        return VStack(spacing: 0) {
            ForEach(board.things.prefix(HomeBoard.drawn).reversed()) { thing in
                FinalRow(thing: thing, lines: open[thing.row.id]?.lines ?? 0)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home.papers")) } action: { keeper.frames[thing.id] = $0 }
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named("home.papers"))
        .padding(.horizontal, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func askForRows() {}

    /// A line of an unfolded row.
    @ScaledMetric(relativeTo: .subheadline) private var line: CGFloat = 44

    // MARK: Where the list stands

    /// The list never moves by itself (design §3.1). At its lower end it sticks to the bar and takes in what is new. Anywhere else no row
    /// comes, goes or changes its height, and what stands above keeps its place, until a finger brings the list back to its end.
    private func scrolled(_ old: PaperScroll, _ new: PaperScroll) {
        let same = old.height == new.height && old.inset == new.inset && old.head == new.head
        keeper.scroll = new
        // The bar has grown, or a capsule went: something else lies under the finger now.
        if abs(old.inset - new.inset) > 8 || abs(old.head - new.head) > 8 { state.moved = Date() }
        if old.height != new.height, let row = keeper.unfolding {
            unfolded(row, old, new)
        } else if keeper.fingers {
            // A question that folds changes the visible end even under a finger that lies still.
            if same {
                keeper.away = new.gap >= 8
                if new.y < old.y && new.gap > 36 + state.questionHeight { state.scrolledAway = true }
            }
        } else if keeper.phase == .idle && new.gap < 8 && keeper.wanted == nil {
            keeper.away = false
        }
        if !same { landSoon() }
        refresh()
    }

    /// A row is about to unfold by [lines], or to fold (0); called inside the animation of it. Its name stays where it is and what lies
    /// below makes room. When it grows by more than all that lies below it, the list goes to its end with it.
    private func arrange(_ row: DeskRow, _ lines: Int) {
        keeper.unfolding = nil
        keeper.wanted = nil
        guard lines > 0, let frame = keeper.frames[row.place] else { return }
        let toEnd = CGFloat(lines) * line > keeper.scroll.height - frame.maxY
        keeper.unfolding = Unfolding(row: frame, held: keeper.away && keeper.scroll.gap >= 8, toEnd: toEnd)
        keeper.away = !toEnd
        if toEnd && keeper.scroll.gap > 1 { position.scrollTo(edge: .bottom) }
        landSoon()
    }

    /// It has grown: the list goes up just as far as it takes to see all of it, and never so far that its name leaves the glass.
    private func unfolded(_ was: Unfolding, _ old: PaperScroll, _ new: PaperScroll) {
        keeper.unfolding = nil
        let end = new.height - (new.end - new.top)
        // It was held: what waits, and the folded question, must not come in because of this. It stops a little above its end.
        let last = was.held ? end - 10 : end
        let whole = was.toEnd ? last : min(last, new.top + max(0, new.height - old.height - (new.end - was.row.maxY)))
        let target = min(whole, max(was.row.minY, old.top))
        keeper.away = end - target >= 8
        if !keeper.away {
            goAfter()
        } else if was.toEnd || target - new.top > 1 {
            // Even when it stands there already: it may be on its way to the end.
            keeper.wanted = target
            glide { position.scrollTo(y: target) }
        }
    }

    private func goAfter() {
        guard !keeper.away, !stage.busy, keeper.scroll.gap > 1 else { return }
        glide { position.scrollTo(edge: .bottom) }
    }

    private func glide(_ action: () -> Void) { withAnimation(still ? nil : Look.move, action) }

    /// The list lies still, or the finger that held something is gone. [later]: long enough after it was sent somewhere. The finger of the
    /// tap that unfolds a row can be said to be gone before that row has grown.
    private func landed(later: Bool = false) {
        guard keeper.phase == .idle, !keeper.slides, keeper.unfolding == nil else { return }
        if let wanted = keeper.wanted {
            let there = !keeper.away || abs(wanted - keeper.scroll.top) <= 2
            guard there || later else { return landSoon() }
            keeper.wanted = nil
            // The scroll view does not always do what it is asked right after its content grew.
            if !there { return glide { position.scrollTo(y: wanted) } }
        }
        let gap = keeper.scroll.gap
        if gap < 8 { keeper.away = false }
        if !keeper.away {
            if gap <= 1 { keeper.chased = nil }
            if gap > 1, gap != keeper.chased {
                // Only once for the same gap: were it never to close, this would never end.
                keeper.chased = gap
                goAfter()
            } else if state.scrolledAway {
                state.scrolledAway = false
            }
        }
        askForRows()
        refresh()
    }

    /// A size has changed, and no phase tells when that is over.
    private func landSoon() {
        keeper.landing?.cancel()
        keeper.landing = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            keeper.unfolding = nil
            landed(later: true)
        }
    }

    /// Draws the page again when the list is held otherwise than it was drawn, or when what waited may come in.
    private func refresh() {
        var again = keeper.glued != keeper.drawnGlued
        if keeper.waiting || keeper.header != keeper.headerRested, !stage.busy, !keeper.holds {
            keeper.headerRested = keeper.header
            again = true
        }
        if again { turns += 1 }
    }

    /// To the lower end with the question open, as if the app had just been opened.
    private func home() {
        state.scrolledAway = false
        keeper.rest()
        position.scrollTo(edge: .bottom)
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

/// Where a row stood before it was unfolded, whether the list was held then, and whether it was sent to its end with it.
private struct Unfolding {
    var row: CGRect
    var held: Bool
    var toEnd: Bool
}

/// What the list of the first page shows and where it stands. No observation: neither remembering the last board nor following a drag
/// should draw all the rows again.
private final class BoardKeeper {
    private var last = HomeBoard()
    private var busy = false
    /// The rows the list keeps to while it is held; no more than are drawn, or another one would come in for each that goes.
    private var rested = HomeBoard()
    /// Put away since then, by the person: only these go at once.
    private var gone = Set<String>()
    private var unfolded: [String: HomeState.Unfolded] = [:]
    /// Something new waits until the list is back at its lower end.
    private(set) var waiting = false
    /// Goes up when rows on the glass come, go or change places: only that is animated.
    private(set) var changes = 0

    var phase: ScrollPhase = .idle
    /// The list was taken away from its lower end, by a finger or by something unfolded. It stays there.
    var away = false
    var unfolding: Unfolding?
    /// Where the list was sent for something unfolded, until it lies there.
    var wanted: CGFloat?
    /// The gap the list last went after when it came to rest.
    var chased: CGFloat?
    var landing: Task<Void, Never>?
    var scroll = PaperScroll()
    var frames: [String: CGRect] = [:]
    /// How high the capsules are, and how high they were when the list last lay at its lower end.
    var header: CGFloat = 0
    var headerRested: CGFloat?

    /// A finger is on the list, or it still glides on from one.
    var fingers: Bool { phase == .tracking || phase == .interacting || phase == .decelerating }
    /// The list is on its way, or lies anywhere but at its lower end, or a page slides away over it.
    var holds: Bool { phase != .idle || unfolding != nil || wanted != nil || slides || (away && scroll.gap >= 8) }

    /// At its lower end the list sticks to the bar, but not under a finger.
    var glued: Bool { !away && !fingers }
    private(set) var drawnGlued = true
    func draw() -> Bool {
        drawnGlued = glued
        return glued
    }

    /// As when the app has just been opened.
    func rest() {
        away = false
        unfolding = nil
        wanted = nil
        chased = nil
        phase = .idle
    }

    // MARK: A conversation over this page

    enum Cover { case none, leaving, covered, back }
    /// Since when a conversation lies over this page, and since when it goes away again.
    private var covering: Date?
    private var opening: Date?
    /// It still slides, there or back.
    var slides: Bool { [covering, opening].contains { $0.map { Date().timeIntervalSince($0) < 0.55 } ?? false } }

    /// While the other page slides nothing moves: what was new counts as read from the tap on, and its row would shrink and leave its place.
    /// Once it covers this page everything is brought up to date; at the latest right before this page is seen again.
    func cover(_ now: Bool) -> Cover {
        if now {
            if covering == nil { (covering, opening) = (Date(), nil) }
            return slides ? .leaving : .covered
        }
        if covering != nil {
            let whole = !slides
            (covering, opening) = (nil, Date())
            return whole ? .covered : .back
        }
        if !slides { opening = nil }
        return opening == nil ? .none : .back
    }

    // MARK: What is drawn

    /// While [busy] exactly what was drawn before. While [hold] the same rows in the same order, as high as they were; what is said in them
    /// is the newest. [covered]: nobody sees it, so the rows on the glass are brought up to date all the same; one above it would move them.
    /// [put]: the row put away a moment ago.
    func board(_ live: HomeBoard, busy: Bool, hold: Bool, covered: Bool, put: String?) -> HomeBoard {
        // The app can also begin with a conversation: then nothing was drawn here yet.
        self.busy = busy && last != HomeBoard()
        if self.busy { return last }
        let before = last
        last = live
        if let put { gone.insert(put) }
        if hold, !rested.things.isEmpty {
            let now = Dictionary(live.things.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if covered {
                var there = Set<String>()
                rested.things = rested.things.compactMap { onGlass($0.id) ? newest($0, now, live) : $0 }.filter { there.insert($0.id).inserted }
            }
            last.more = rested.more
            last.things = rested.things.compactMap { old in
                if gone.contains(old.row.id) {
                    guard put != old.row.id, now[old.id] != nil else { return nil }
                    gone.remove(old.row.id)
                }
                // One that runs again stays as it was until the list is back at its end.
                guard var thing = now[old.id] else { return old }
                // These make a row higher: its files, and the conversations an unfolded one lists.
                thing.made = old.made
                if !old.made.isEmpty { thing.fresh = old.fresh }
                (thing.row.count, thing.row.items) = (old.row.count, old.row.items)
                return thing
            }
        } else {
            gone = []
            rested = live
            rested.more = live.earlier
            rested.things = Array(live.things.prefix(HomeBoard.drawn))
        }
        waiting = last != live
        compare(before)
        return last
    }

    /// The thing as it is now. One that got its second conversation goes by another id: it is found by the one it had.
    private func newest(_ old: HomeThing, _ now: [String: HomeThing], _ live: HomeBoard) -> HomeThing? {
        now[old.id] ?? live.things.first { one in one.row.items.contains { $0.key == old.top.key } }
    }

    private func onGlass(_ id: String) -> Bool { frames[id].map { $0.maxY > scroll.top && $0.minY < scroll.end } ?? false }

    /// Both lists begin with the lowest row. As far as they are the same from there on, nothing has moved.
    private func compare(_ before: HomeBoard) {
        let old = marks(before), new = marks(last)
        guard old != new else { return }
        let same = zip(old, new).prefix { $0 == $1 }.count
        // What changed lies above the glass, or these are the first rows of all: nothing that is seen moves.
        let unseen = same == old.count || same > 0 && (frames[before.things[same - 1].id]?.minY ?? .infinity) <= scroll.top
        if !unseen { changes += 1 }
    }

    /// A row with files is higher.
    private func marks(_ board: HomeBoard) -> [String] {
        board.things.prefix(HomeBoard.drawn).map { $0.fresh && !$0.made.isEmpty ? $0.id + "|files" : $0.id }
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

private extension BoardKeeper {
    /// The rows that stand whole on the glass, from the top, and the one right above it.
    var seen: (whole: [String], above: String?, facts: String) {
        let whole = frames.filter { $0.value.minY >= scroll.top - 1 && $0.value.maxY <= scroll.end + 1 }.sorted { $0.value.minY < $1.value.minY }.map(\.key)
        let above = frames.filter { $0.value.maxY <= scroll.top - 30 }.max { $0.value.minY < $1.value.minY }?.key
        return (whole, above, "gap \(Int(scroll.gap.rounded())) top \(Int(scroll.top.rounded())) h \(Int(scroll.height.rounded())) away \(away) waiting \(waiting)")
    }
}

struct FinalRow: View {
    let thing: HomeThing
    let lines: Int

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: thing.id + (thing.fresh ? " new" : "")).frame(maxWidth: .infinity).frame(height: 68)
                .background(Marker(id: thing.id)).background(Color(white: 0.93)).border(Color.gray.opacity(0.3))
            if thing.fresh && !thing.made.isEmpty { Text(verbatim: "files").frame(height: 44) }
            if lines > 0 {
                VStack(spacing: 0) { ForEach(0..<lines, id: \.self) { n in Text(verbatim: "\(thing.id) \(n)").frame(maxWidth: .infinity).frame(height: 44) } }
                    .transition(.opacity)
            }
        }
    }
}

struct FinalButtons: View {
    let model: Desk
    let state: HomeState
    static var glass: () -> (whole: [String], above: String?, facts: String) = { ([], nil, "") }
    /// Takes the list so far away from its end, as if by a finger.
    static var send: (CGFloat) -> Void = { _ in }
    @State private var note = "0"
    @State private var count = 0
    @State private var serial = 0
    @State private var sampler = Sampler()

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: note).font(.system(size: 5)).foregroundStyle(Color.white).lineLimit(2).accessibilityIdentifier("note")
            HStack(spacing: 4) {
                ForEach(["live", "held", "unfold", "cover", "rest", "later", "disc"], id: \.self) { button($0) }
            }
        }
        .task { await alone() }
    }

    private func button(_ name: String) -> some View {
        Button { suite { await play(name) } } label: {
            Text(verbatim: name).font(.system(size: 9)).frame(width: 44, height: 34).background(Color.yellow)
        }
        .accessibilityIdentifier("do." + name)
    }

    private func play(_ name: String) async {
        switch name {
        case "live": for one in ["new", "new", "leaves", "again", "seen", "cap", "cap", "done", "ask", "ask", "put", "back", "above", "older"] { await step(one) }
        case "held": for one in ["new", "leaves", "again", "seen", "cap", "cap", "done", "ask", "ask", "above", "put", "back", "older"] { await step(one) }
        case "unfold": for part in [0.0, 0.5, 0.99] { for lines in [3, 6, 13] { await unfold(part, lines) } }
        case "cover": await cover()
        case "later":
            try? await Task.sleep(for: .seconds(2.2))
            await step("ask", 1.4)
            await step("new", 1.2)
        default: await step(name)
        }
    }

    /// Without a finger, for iOS 27, whose simulators hang as soon as a test touches them: the steps the launch names in "auto", on a list
    /// that first goes up "away" points.
    private func alone() async {
        guard let name = UserDefaults.standard.string(forKey: "auto") else { return }
        try? await Task.sleep(for: .seconds(2))
        let far = UserDefaults.standard.integer(forKey: "away")
        if far > 0 {
            Self.send(CGFloat(far))
            try? await Task.sleep(for: .seconds(1))
        }
        await play(name)
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        try? Data("done".utf8).write(to: URL(fileURLWithPath: folder).appendingPathComponent("done"))
    }

    private func suite(_ run: @escaping () async -> Void) {
        note = "at work"
        Task {
            await run()
            note = "end \(count)"
        }
    }

    /// Straight into a file on the computer the simulator runs on.
    private func write(_ name: String, _ before: String) {
        count += 1
        let title = UserDefaults.standard.string(forKey: "title") ?? ""
        let line = "\(title)|\(count)|\(name)|\(before) -> \(Self.glass().facts)|\(sampler.end())|\(Trace.lines.joined(separator: "; "))\n"
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("final.txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func near(_ id: String?) -> [String] {
        let shown = Self.glass().whole
        var out: [String] = []
        let at = id.flatMap { shown.firstIndex(of: $0) } ?? shown.count / 2
        for n in [0, at - 1, at, at + 1, shown.count - 1] where shown.indices.contains(n) && !out.contains(shown[n]) { out.append(shown[n]) }
        return out
    }

    private func step(_ name: String, _ seconds: Double = 1.25) async {
        let glass = Self.glass(), middle = glass.whole.isEmpty ? nil : glass.whole[glass.whole.count / 2]
        sampler.begin(near(middle))
        Trace.begin()
        change(name, middle, glass.above)
        try? await Task.sleep(for: .seconds(seconds))
        write(name + (name == "leaves" || name == "put" || name == "again" ? " " + (middle ?? "") : ""), glass.facts)
        try? await Task.sleep(for: .seconds(0.45))
    }

    private func change(_ name: String, _ middle: String?, _ above: String?) {
        switch name {
        case "new", "done":
            serial += 1
            if name == "done" { model.home.going = max(1, model.home.going - 2) }
            model.home.things.insert(HomeThing("n\(serial)", fresh: true, made: [0]), at: 0)
        case "leaves": model.home.things.removeAll { $0.id == middle }
        case "above": model.home.things.removeAll { $0.id == above }
        case "again":
            if let at = model.home.things.firstIndex(where: { $0.id == middle }) { model.home.things.insert(model.home.things.remove(at: at), at: 0) }
        case "seen":
            if let at = model.home.things.firstIndex(where: { $0.fresh }) {
                var thing = model.home.things.remove(at: at)
                (thing.fresh, thing.made) = (false, [])
                model.home.things.insert(thing, at: min(3, model.home.things.count))
            }
        case "cap": model.home.going = model.home.going == 2 ? 4 : 2
        case "ask": model.home.asks = model.home.asks == 0 ? 1 : 0
        case "put":
            guard let at = model.home.things.firstIndex(where: { $0.id == middle }) else { return }
            model.justPutAway = model.home.things[at].row
            kept = (at, model.home.things.remove(at: at))
        case "back":
            model.justPutAway = nil
            if let kept { model.home.things.insert(kept.1, at: min(kept.0, model.home.things.count)) }
            kept = nil
        case "older": model.home.things += (0..<10).map { HomeThing("o\(serial)-\($0)") }
        case "disc": state.scrolledAway = false
        default: break
        }
    }

    @State private var kept: (Int, HomeThing)?

    /// Unfolds the row that stands at that part of the glass, and folds it again.
    private func unfold(_ part: Double, _ lines: Int) async {
        for name in ["unfold", "fold"] {
            let glass = Self.glass(), whole = glass.whole
            guard !whole.isEmpty else { return }
            let id = name == "fold" ? (state.open.keys.first ?? "") : whole[min(whole.count - 1, Int(Double(whole.count) * part))]
            guard let row = model.home.things.first(where: { $0.id == id })?.row else { return }
            sampler.begin(near(id))
            Trace.begin()
            state.toggle(row, lines)
            try? await Task.sleep(for: .seconds(1.3))
            write("\(name) \(id) \(lines) lines, row \((whole.firstIndex(of: id) ?? -1) + 1) of \(whole.count)", glass.facts)
            try? await Task.sleep(for: .seconds(0.4))
        }
    }

    /// A conversation is opened from a new row, things happen under it, and it is closed again.
    private func cover() async {
        for name in ["new", "new"] { change(name, nil, nil); try? await Task.sleep(for: .seconds(0.8)) }
        for early in [false, true] {
            var glass = Self.glass()
            sampler.begin(glass.whole.suffix(4).map { $0 })
            Trace.begin()
            model.screen = .reading
            change("seen", nil, nil)
            try? await Task.sleep(for: .seconds(0.2))
            change("new", nil, nil)
            try? await Task.sleep(for: .seconds(early ? 0.1 : 0.7))
            if !early { write("a conversation opens, the row is read, another comes", glass.facts) }
            change("cap", nil, nil)
            change("new", nil, nil)
            try? await Task.sleep(for: .seconds(early ? 0 : 0.5))
            glass = Self.glass()
            sampler.begin(glass.whole.suffix(4).map { $0 })
            Trace.begin()
            model.screen = .list
            try? await Task.sleep(for: .seconds(0.2))
            change("new", nil, nil)
            try? await Task.sleep(for: .seconds(1.3))
            write(early ? "turned back at once, another comes" : "back, another comes while it slides", glass.facts)
            try? await Task.sleep(for: .seconds(0.8))
        }
    }
}
