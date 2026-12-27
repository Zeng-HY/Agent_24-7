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
/// Written by the app's own FingerWatch; the rest of the app's HoldStage that a list needs.
@Observable final class HoldStage {
    var busy = false { didSet { if oldValue, !busy { ended = Date() } } }
    @ObservationIgnored private(set) var touched = false
    @ObservationIgnored private var spent = false
    @ObservationIgnored private var lifted = Date.distantPast
    @ObservationIgnored private var hushed = Date.distantPast
    @ObservationIgnored private var ended = Date.distantPast
    func fingerDown() { (touched, spent) = (true, false); Trace.add("finger") }
    func spend() { spent = true }
    func fingerUp() { (touched, lifted) = (false, Date()); Trace.add("finger gone") }
    func hush() { hushed = Date() }
    var tapsAllowed: Bool {
        guard !busy, Date().timeIntervalSince(ended) > 0.3, Date().timeIntervalSince(hushed) > 0.35 else { return false }
        return !spent || (!touched && Date().timeIntervalSince(lifted) > 1)
    }
}
@Observable final class HomeState {
    struct Unfolded: Equatable { var lines: Int }
    var scrolledAway = false
    var all = false
    var open: [String: Unfolded] = [:]
    @ObservationIgnored var moved = Date.distantPast
    @ObservationIgnored var still = false
    @ObservationIgnored var questionHeight: CGFloat = 0
    @ObservationIgnored var arrange: ((DeskRow, Int, @escaping () -> Void) -> Void)?
    func close() {}
    func toggle(_ row: DeskRow, _ lines: Int) {
        moved = Date()
        guard open[row.id] == nil else {
            arrange?(row, 0) { self.open[row.id] = nil }
            return
        }
        arrange?(row, lines) { self.open[row.id] = Unfolded(lines: lines) }
    }
}
@Observable final class Desk {
    enum Screen { case list, reading }
    var home = HomeBoard()
    var screen = Screen.list
    var justPutAway: DeskRow?
    let sideBySide = false
    init() {
        // As when it is opened from the lock screen.
        if UserDefaults.standard.string(forKey: "auto") == "begins" { screen = .reading }
        let rows = UserDefaults.standard.integer(forKey: "rows")
        home.things = (0..<(rows == 0 ? 24 : rows)).map { HomeThing("r\($0)") }
    }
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
                        .background(Marker(id: "that page"))
                        .onAppear { Trace.add("that page appears") }
                        .onDisappear { Trace.add("that page has gone") }
                }
        }
        .background { FingerWatch(stage: stage) }
        .overlay(alignment: .bottom) { FinalButtons(model: model, state: state, stage: stage) }
    }
}

/// As the app's black bar is built: what is above its row is measured first, then the bar grows, and the list with it. While a page slides
/// over this one or away from it, it keeps to what it showed.
private struct Bar: View {
    let model: Desk
    let state: HomeState
    let slides: Bool
    @State private var wanted: CGFloat = 0
    @State private var stood = Stood<Int, Int>()

    var body: some View {
        let asks = stood.shown(model.home.asks, of: 0, still: slides) > 0 && !state.scrolledAway
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) { if asks { Color.white.opacity(0.2).frame(height: 188) } }
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in withAnimation(Look.grow) { wanted = height } }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: wanted, alignment: .bottom)
            .clipped()
            Color.clear.frame(height: 72).background(Marker(id: "foot"))
        }
        .background(Color.black)
        .background(Marker(id: "bar"))
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, 14)
        .onChange(of: model.home.asks, initial: true) { state.questionHeight = model.home.asks > 0 ? 188 : 0 }
        .onAppear { Trace.add("bar appears") }
        .onDisappear { Trace.add("bar disappears") }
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
        let _ = (state.arrange = arrange)
        // With two columns this page stays beside the conversation; folded away it is only pushed out of sight.
        let covered = model.screen == .reading && !model.sideBySide
        // Before [cover]: right before this page is seen again it is drawn as it then shall be.
        let hold = !state.all && keeper.holds
        let cover = keeper.cover(covered)
        // 全部 has no rows to hold: while a page slides away from it, it stays as it was drawn.
        let board = keeper.board(model.home, busy: stage.busy || cover == .leaving || state.all && cover == .back, hold: hold,
                                 covered: cover == .covered, put: model.justPutAway?.id)
        // The bar keeps to what it says for as long.
        let slides = keeper.slides || keeper.peeks
        let _ = Trace.add("body \(cover) \(hold ? "held" : "free") \(board.things.count) rows")
        ZStack {
            if state.all {
                Color.white
            } else {
                page(board, hold: hold).transition(.opacity)
            }
        }
        .transaction { change in
            guard cover == .covered || cover == .back else { return }
            change.animation = nil
            change.disablesAnimations = true
        }
        .onAppear {
            Trace.add("appears")
            // Also when a finger only draws the conversation aside.
            keeper.appears()
            // A conversation may have opened with the finger still on the list.
            keeper.phase = .idle
            stir(0.12)
        }
        .onDisappear {
            Trace.add("disappears")
            // Nothing of it is seen any more: now everything is brought up to date.
            keeper.disappears()
            state.close()
            turns += 1
        }
        .onChange(of: covered) {
            guard !covered else { return }
            // The second of two quick taps on ‹ was not meant for what lies here.
            stage.hush()
            Task {
                var asked = ContinuousClock.now, late = 0
                repeat {
                    try? await Task.sleep(for: .milliseconds(100))
                    // The app stood still: only now does the other page begin to slide. iOS says so too, but not when that page was turned
                    // back before it quite covered this one.
                    if late < 3, asked.duration(to: ContinuousClock.now) > .milliseconds(150) {
                        late += 1
                        keeper.begins()
                    }
                    asked = ContinuousClock.now
                } while keeper.slides
                // First the bar says what it has to say, then what waited comes in.
                keeper.works = true
                turns += 1
                stir(0.2)
            }
        }
        .onChange(of: keeper.changes) { state.moved = Date() }
        .onChange(of: board.going) { state.moved = Date() }
        .onChange(of: still, initial: true) { state.still = still }
        .onChange(of: stage.busy) { _, busy in
            // After a hold the bar goes first, then what waited comes in. Said when it begins: the page is drawn before this is asked.
            keeper.works = true
            stir(busy ? 0.3 : 0.2)
        }
        .onChange(of: state.scrolledAway) { _, folded in
            Trace.add(folded ? "the question folds" : "the question opens")
            guard !folded else { return }
            if keeper.phase == .decelerating {
                // It still glides on from a flick and would fold the question again. Sent one point down it stands still; asked for the very
                // place where it lies, iOS may do nothing at all (measured).
                keeper.scroll.top += FinalButtons.step
                keeper.scroll.end += FinalButtons.step
                position.scrollTo(y: keeper.scroll.top)
                keeper.phase = .idle
            }
            guard !keeper.fingers else { return }
            // The question was opened by its disc: the list goes to its lower end with it. [home] has sent it there already.
            if keeper.away || keeper.travels, keeper.gap >= 8 { return toEnd() }
            // It lies there already, and sticks to the bar again before that grows. First the question, then what waited.
            (keeper.away, keeper.glides, keeper.works) = (false, true, true)
            stir(0.2)
            refresh()
        }
        .onChange(of: state.all) { _, all in
            state.close()
            if !all { home() }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { Bar(model: model, state: state, slides: slides) }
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
            Trace.add("geometry h \(Int(new.height)) top \(Int(new.top)) end \(Int(new.end)) of \(Int(keeper.whole))\(old.inset == new.inset ? "" : " bar")\(cut == 0 ? "" : " cut \(Int(cut))")")
            scrolled(old, new)
        }
        .onScrollPhaseChange { _, next in
            Trace.add("phase \(next)")
            if next == .decelerating, FinalButtons.disc {
                FinalButtons.disc = false
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    Trace.add("the disc is tapped, folded \(state.scrolledAway), step \(Int(FinalButtons.step))")
                    state.scrolledAway = false
                }
            }
            // What iOS calls animating is a movement of the list's own.
            keeper.phase = next == .animating ? .idle : next
            if next == .interacting {
                state.close()
                (keeper.glides, keeper.works, keeper.tries) = (false, false, 0)
            }
            stir(0.12)
            refresh()
        }
        // Around the scroll view: the rows and the place of the list move as one.
        .animation(still ? nil : Look.move, value: keeper.changes)
        .accessibilityIdentifier("list")
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                Color.gray.opacity(0.3).frame(height: CGFloat((board.going + 1) / 2) * 56)
            }
            .frame(maxWidth: 560)
            // Without anything in it the papers would run on under the clock and not fade there.
            .frame(minHeight: 1)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                keeper.header = height
                if !keeper.holds { keeper.headerRested = height }
            }
            // One capsule less would move the list under the finger. One more hangs over it.
            .frame(height: hold ? keeper.headerRested : nil, alignment: .top)
            .animation(still ? nil : Look.move, value: hold)
        }
        .onChange(of: board.things.count, initial: true) {
            FinalButtons.glass = { keeper.rowsSeen }
            // As if a finger had taken it there.
            FinalButtons.send = { far in position.scrollTo(y: keeper.scroll.top + keeper.gap - far) }
            FinalButtons.edge = { withAnimation(Look.move) { position.scrollTo(edge: .bottom) } }
            FinalButtons.away = { keeper.away }
            FinalButtons.grab = { stop() }
            FinalButtons.rest = { down in
                if down { stage.fingerDown() } else { stage.fingerUp() }
                keeper.phase = down ? .tracking : .idle
                stir(0.12)
                refresh()
            }
            FinalButtons.more = { row, lines, open in arrange(row, lines, open) }
            FinalButtons.computer = {
                keeper.landing?.cancel()
                keeper = BoardKeeper(after: keeper)
                home()
            }
        }
    }

    private func papers(_ board: HomeBoard) -> some View {
        let open = keeper.open(state.open)
        return VStack(spacing: 0) {
            ForEach(board.things.prefix(HomeBoard.drawn).reversed()) { thing in
                FinalRow(thing: thing, lines: open[thing.row.id]?.lines ?? 0) {
                    if stage.tapsAllowed, Date().timeIntervalSince(state.moved) > 0.35 { state.toggle(thing.row, FinalButtons.lines) }
                } hold: { on in
                    if on { stage.spend() }
                    stage.busy = on
                }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home.papers")) } action: { keeper.frames[thing.id] = $0 }
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keeper.rows = $0; Trace.add("rows \(Int($0))") }
        // Not containerRelativeFrame: on iOS 26.5 that is wrong for up to three seconds after the glass has changed (measured).
        .frame(minHeight: ground, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keeper.whole = $0; Trace.add("whole \(Int($0))") }
        .coordinateSpace(.named("home.papers"))
        .padding(.horizontal, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.bottom, -cut)
    }

    private func askForRows() {}

    /// The words in a line of an unfolded row; the line itself is at least 44 points high.
    @ScaledMetric(relativeTo: .body) private var words: CGFloat = 20
    /// So much of its lower end the scroll view is not told of while the list travels. It is drawn all the same.
    @State private var cut: CGFloat = 0
    /// The papers are never shorter than this: as high as the glass was when the list last lay still at its end. So there always is a
    /// lower end for it to stick to.
    @State private var ground: CGFloat = 0

    // MARK: Where the list stands

    /// The list never moves by itself (design §3.1). At its lower end it sticks to the bar and takes in what is new. Anywhere else no row
    /// comes, goes or changes its height, and what stands above keeps its place, until a finger brings the list back to its end.
    private func scrolled(_ old: PaperScroll, _ new: PaperScroll) {
        let same = old.height == new.height && old.inset == new.inset && old.head == new.head
        keeper.scroll = new
        // The bar has grown, or a capsule went: something else lies under the finger now.
        if abs(old.inset - new.inset) > 0.5 || abs(old.head - new.head) > 0.5 { state.moved = Date() }
        let gap = keeper.gap
        if let next = keeper.next, abs(new.height + cut - keeper.whole) < 0.5 {
            // Now the scroll view knows how much there is.
            keeper.next = nil
            next()
        } else if keeper.undrawn, !keeper.dragged {
            // What was decided a moment ago is not drawn yet: this is a last word about how it was before (measured on iOS 26.2).
        } else if same, keeper.dragged || !keeper.glides || old.y - new.y > 4 && new.height - new.end >= 8 {
            // The person moves it: with a finger, by a tap on the clock, with VoiceOver. By itself it goes up only from below the end that the
            // scroll view knows of.
            if keeper.travels { stop() }
            keeper.glides = false
            // Nothing comes in before it lies still.
            keeper.works = true
            keeper.away = gap >= 8
            if new.y < old.y && gap > 36 + state.questionHeight { state.scrolledAway = true }
        } else if !keeper.dragged {
            keeper.glides = true
            // Not while heights change: how high the papers are and where the glass ends is not said in one word.
            if same, gap < 8 { keeper.away = false }
        }
        stir(same ? 0.12 : 0.45)
        refresh()
    }

    /// A row unfolds by [lines], or folds (0), once [open] is called. Its name stays where it is and what lies below makes room. Where not
    /// all of it would be seen the list goes up with it, but its name never leaves the glass; and if it grows by more than all that lies
    /// below it, the list goes to its end.
    private func arrange(_ row: DeskRow, _ lines: Int, _ open: @escaping () -> Void) {
        keeper.works = true
        // Another one has only just been unfolded: first the scroll view hears of all that is there.
        guard !keeper.travels else {
            stir(0.45)
            return arrive { arrange(row, lines, open) }
        }
        guard keeper.scrolledOnce else {
            // In a turn of its own: told its place in the same breath as rows that grow, the scroll view says nothing any more (measured).
            scrollOnce()
            keeper.next = { arrange(row, lines, open) }
            return stir(0.12)
        }
        stir(0.45)
        guard lines > 0, let frame = keeper.frames[row.place] else { return glide(open) }
        let gap = keeper.gap, glass = keeper.scroll.end - keeper.scroll.top
        let grows = CGFloat(lines) * max(44, words)
        let below = keeper.whole - frame.maxY
        // A list that was held stops a little above its end: what waits, and the folded question, must not come in because of this.
        let all = gap + grows - (grows <= below ? below : keeper.away ? 10 : 0)
        let up = max(0, min(all, frame.minY - keeper.scroll.top))
        // Nothing stays empty above the rows while some of them lie below.
        let rest = max(0, min(gap + grows - up, keeper.rows + grows - glass))
        keeper.away = rest >= 8
        keeper.undrawn = true
        // Rows that are shorter than the ground stand at its lower end and grow upwards into it: they can only be held by that end.
        guard up > 1 || keeper.whole - keeper.rows > 1 else { return glide(open) }
        travel(to: keeper.away ? rest : 0, open)
    }

    /// The list goes to its end (0), or so far above it, in one movement with [change]. There is only one way to move the rows and the place
    /// of the list by the same clock (measured; asked for a place, the list runs ahead of its rows): at its end it sticks to that end while
    /// it grows. So it is told that it ends where the glass ends, and then that it has grown by as much as it shall go up.
    private func travel(to rest: CGFloat, _ change: @escaping () -> Void = {}) {
        (keeper.works, keeper.glides, keeper.travels) = (true, true, true)
        stir(0.45)
        let far = keeper.gap
        tell(far) {
            if abs(far - rest) >= 8 { state.moved = Date() }
            keeper.undrawn = true
            withAnimation(state.still ? nil : Look.move) {
                // The page is drawn along with it. Only then does the scroll view hear by which end it is to hold on: 「还有 N 个」 changes
                // nothing but its own row.
                turns += 1
                cut = rest
                change()
            }
            stir(0.45)
        }
    }

    /// It is there. That it goes on below is only said again now; nothing is seen of it.
    private func arrive(_ then: @escaping () -> Void = {}) {
        keeper.travels = false
        keeper.away = cut >= 8
        if keeper.away { scrollOnce() }
        tell(0, then)
    }

    /// Until a list has been scrolled for the first time, iOS 27 keeps it at its end, whatever it is told about growing (measured; iOS 26
    /// does not). So it is scrolled once by the app, to the place where it lies.
    private func scrollOnce() {
        guard !keeper.scrolledOnce else { return }
        keeper.scrolledOnce = true
        position.scrollTo(y: keeper.scroll.top)
    }

    /// To its end at once, over a point or two. In two ways by turns: the same word twice may not be heard.
    private func closeGap() {
        if position.edge == nil { position.scrollTo(edge: .bottom) } else { position.scrollTo(y: keeper.scroll.top + keeper.gap) }
    }

    /// The scroll view is not told of so much of the lower end; [then] as soon as it knows.
    private func tell(_ less: CGFloat, _ then: @escaping () -> Void) {
        guard abs(cut - less) > 0.3 else { return then() }
        keeper.next = then
        cut = less
        stir(0.12)
    }

    /// The person takes hold of it on its way.
    private func stop() {
        let next = keeper.next
        keeper.next = nil
        next?()
        (keeper.next, keeper.travels) = (nil, false)
        cut = 0
    }

    /// To its lower end. Nothing comes in meanwhile.
    private func toEnd() {
        keeper.away = false
        travel(to: 0)
    }

    private func glide(_ action: () -> Void) {
        state.moved = Date()
        withAnimation(state.still ? nil : Look.move) {
            // As in [travel].
            turns += 1
            action()
        }
    }

    /// Something moves, or may still move for so many seconds. Nothing tells when a list lies still: a size changes at once and is then drawn
    /// on its way, and iOS does not always say that a glide has ended (measured). So it lies still when nothing was heard of it for a while.
    private func stir(_ seconds: Double) {
        keeper.calm = max(keeper.calm, ContinuousClock.now.advanced(by: .seconds(seconds)))
        guard keeper.landing == nil else { return }
        keeper.landing = Task {
            var late = 0
            while keeper.calm > ContinuousClock.now, !Task.isCancelled {
                let due = keeper.calm
                try? await Task.sleep(until: due, clock: .continuous)
                // It woke much too late: the whole app stood still, and any glide with it.
                if late < 3, due.duration(to: ContinuousClock.now) > .milliseconds(40) {
                    late += 1
                    keeper.calm = max(keeper.calm, ContinuousClock.now.advanced(by: .milliseconds(120)))
                }
            }
            // Another computer has another keeper, and that one waits for itself.
            guard !Task.isCancelled else { return }
            keeper.landing = nil
            landed()
        }
    }

    /// Nothing moves any more.
    private func landed() {
        // 全部 has no list. [home] begins anew when this page comes back.
        guard !state.all else { return }
        guard !keeper.slides, !keeper.peeks, !stage.busy else { return stir(0.3) }
        // First a journey comes to its end, also under a finger that only rests on the list.
        if let next = keeper.next {
            // Nobody said that its length has changed.
            keeper.next = nil
            next()
            return stir(0.12)
        }
        if keeper.travels {
            // The app may have stood still before anything of the way was drawn.
            if !keeper.undrawn {
                arrive()
                refresh()
            }
            return stir(0.12)
        }
        if keeper.fingers {
            guard !stage.touched else { return stir(0.3) }
            keeper.phase = .idle
        }
        let glass = (keeper.scroll.end - keeper.scroll.top).rounded(.down)
        // Nothing is seen of it: the rows stand at the lower end of the ground, and the list lies there, or the rows are higher than it. In a
        // turn of its own, as in [arrange]: no row comes in with it.
        if !keeper.scrolledOnce, glass > 0, keeper.whole >= glass, keeper.gap < 8 {
            keeper.works = true
            scrollOnce()
            return stir(0.12)
        }
        // Where all the rows fit the glass there is nothing to look for further up: that list is never held.
        if keeper.gap < 8 || keeper.rows <= glass { keeper.away = false }
        if !keeper.away, keeper.gap > 0.5, keeper.tries < (keeper.gap < 2.5 ? 3 : 2) {
            // A finger let go of it close to its end, or what came in did not take it along. Two journeys at most, and the last point or two
            // once more: this must not go on for ever.
            keeper.tries += 1
            guard keeper.gap < 2.5 else { return toEnd() }
            // iOS 27 ends every glide a point or two too early (measured), and the list no longer sticks to an end it does not touch.
            closeGap()
            return stir(0.12)
        }
        keeper.away = keeper.gap >= 8
        keeper.tries = 0
        keeper.glides = false
        keeper.works = false
        if !keeper.away, state.scrolledAway {
            // First the question opens again, then what waited comes in.
            state.scrolledAway = false
            keeper.works = true
            stir(0.2)
        }
        // Nothing is seen of this either.
        if keeper.gap < 8 || keeper.whole > ground, ground != glass { ground = glass }
        askForRows()
        refresh()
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
        cut = 0
        keeper.rest()
        position.scrollTo(edge: .bottom)
        stir(0.12)
    }
}

private nonisolated struct PaperScroll: Equatable {
    var y: CGFloat = 0
    var height: CGFloat = 0
    /// How much of the glass the capsules cover, and the bar.
    var head: CGFloat = 0
    var inset: CGFloat = 0
    /// What is seen between them, in the papers' own measure.
    var top: CGFloat = 0
    var end: CGFloat = 0

    init() {}
    init(_ geometry: ScrollGeometry) {
        y = geometry.contentOffset.y
        height = geometry.contentSize.height
        head = geometry.contentInsets.top
        inset = geometry.contentInsets.bottom
        // What is shorter than the glass hangs on the bar, though iOS counts from the top of the glass then (measured).
        let lift = max(0, geometry.visibleRect.height - head - inset - height)
        top = geometry.visibleRect.minY + head - lift
        end = geometry.visibleRect.maxY - inset - lift
    }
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

    /// Only what fingers do; never .animating.
    var phase: ScrollPhase = .idle
    /// The list was taken away from its lower end, by the person or by something unfolded. It stays there.
    var away = false
    /// It moves by itself, because rows came or went, the bar grew, or it was sent somewhere; also when the page has just come. Where it
    /// stands says nothing then about where the person wants it.
    var glides = true
    /// A row unfolds or folds, the list goes to its end, or it does not lie still yet: no other row comes or goes until that is over.
    var works = false
    /// It is on its way to its end or to a place above it, and is told less of its length than there is.
    var travels = false
    /// What follows as soon as the scroll view knows how long the list is now.
    var next: (() -> Void)?
    /// Where it is to go has not been drawn yet.
    var undrawn = false
    /// How often it was sent to its end and did not get there.
    var tries = 0
    /// It has been scrolled for the first time.
    var scrolledOnce = false
    /// From then on it lies still, if nothing else happens; [landing] waits for it.
    var calm = ContinuousClock.now
    var landing: Task<Void, Never>?
    var scroll = PaperScroll()
    /// How high the papers are, whatever the scroll view is told of them, and the rows in them. They are higher than their rows where
    /// these do not fill the glass.
    var whole: CGFloat = 0
    var rows: CGFloat = 0
    /// How far the papers go on below the glass.
    var gap: CGFloat { whole - scroll.end }
    /// Where the rows stand on the papers.
    var frames: [String: CGRect] = [:]
    /// How high the capsules are, and how high they were when the list last lay at its lower end.
    var header: CGFloat = 0
    var headerRested: CGFloat?

    /// A finger is on the list, or it still glides on from one.
    var fingers: Bool { phase != .idle }
    /// The same, and the finger has moved it.
    var dragged: Bool { phase == .interacting || phase == .decelerating }
    /// The rows stay as they are: under a finger, while something else moves, or anywhere but at the lower end. [away] alone says that:
    /// how high the papers are and where the glass ends is not said in one word.
    var holds: Bool { travels || fingers || works || slides || peeks || away }

    /// At its lower end the list sticks to the bar, but not under a finger.
    var glued: Bool { travels || !away && !fingers }
    private(set) var drawnGlued = true
    func draw() -> Bool {
        (drawnGlued, undrawn) = (glued, false)
        return drawnGlued
    }

    /// [old] was for another computer. What it was told of the page is only said again when it changes.
    init(after old: BoardKeeper? = nil) {
        guard let old else { return }
        (header, seen, over) = (old.header, old.seen, old.over)
        (scroll, whole, rows, frames) = (old.scroll, old.whole, old.rows, old.frames)
    }

    /// As when the app has just been opened.
    func rest() {
        (away, glides, works, travels, undrawn, scrolledOnce, tries) = (false, true, false, false, false, false, 0)
        next = nil
        phase = .idle
    }

    // MARK: A conversation over this page

    enum Cover { case none, leaving, covered, back }
    /// A conversation is open over this page. It is still [leaving] until iOS says that nothing of this page is seen any more.
    private var over = false
    private var leaving = false
    /// Since when it goes away again.
    private var returns: Date?
    /// Some of this page is on the glass.
    private var seen = false
    /// A finger draws the conversation aside, and this page is seen beside it. Whether it goes away is not known yet.
    var peeks: Bool { over && seen && !leaving }
    /// It slides, there or back.
    var slides: Bool { leaving || returns.map { Date().timeIntervalSince($0) < 0.55 } ?? false }

    func appears() {
        seen = true
        begins()
    }

    /// Only now it really begins to slide back, however long the app needed for that.
    func begins() { if returns != nil { returns = Date() } }

    func disappears() { (seen, leaving) = (false, false) }

    /// While the other page slides nothing moves: what was new counts as read from the tap on, and its row would shrink and leave its place.
    /// Once it covers this page everything is brought up to date; at the latest right before this page is seen again.
    func cover(_ now: Bool) -> Cover {
        if now {
            if !over { (over, leaving, returns) = (true, seen, nil) }
            return leaving ? .leaving : seen ? .back : .covered
        }
        if over {
            (over, leaving, returns) = (false, false, Date())
            return seen ? .back : .covered
        }
        if !slides { returns = nil }
        return returns == nil ? .none : .back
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
            // Put away a moment ago: its place is kept, so that it can be taken back at once, even if the list is held by then.
            let place = rested.things.firstIndex { $0.row.id == put && live.row($0.row.id) == nil }
            let thing = place.map { rested.things[$0] }
            gone = []
            rested = live
            rested.more = live.earlier
            rested.things = Array(live.things.prefix(HomeBoard.drawn))
            if let place, let thing {
                rested.things.insert(thing, at: min(place, rested.things.count))
                gone = [thing.row.id]
            }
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
    func row(_ id: String) -> HomeThing? { things.first { $0.row.id == id } }
}

private extension BoardKeeper {
    /// The rows that stand whole on the glass, from the top, and the one right above it. Rows that are gone leave a frame behind.
    var rowsSeen: (whole: [String], above: String?, facts: String) {
        let there = frames.filter { Markers.y($0.key) != nil }
        let whole_ = self.whole
        let whole = there.filter { $0.value.minY >= scroll.top - 1 && $0.value.maxY <= scroll.end + 1 }.sorted { $0.value.minY < $1.value.minY }.map(\.key)
        let above = there.filter { $0.value.maxY <= scroll.top - 30 }.max { $0.value.minY < $1.value.minY }?.key
        let words = [away ? "away" : "", glides ? "glides" : "", works ? "works" : "", tries > 0 ? "tries \(tries)" : "", travels ? "travels" : "", next == nil ? "" : "next", fingers ? "fingers" : "",
                     holds ? "held" : "", waiting ? "waiting" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        return (whole, above, "gap \(Int(gap.rounded())) top \(Int(scroll.top.rounded())) end \(Int(scroll.end.rounded())) of \(Int(whole_.rounded())) rows \(Int(rows.rounded())) \(words)")
    }
}

/// A long press as the app has it: 0.33 s, ten points, and while it lasts nothing else moves.
private struct Press: UIGestureRecognizerRepresentable {
    let hold: (Bool) -> Void
    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.33
        press.allowableMovement = 10
        return press
    }
    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        switch press.state {
        case .began: hold(true)
        case .ended, .cancelled, .failed: hold(false)
        default: break
        }
    }
}

struct FinalRow: View {
    let thing: HomeThing
    let lines: Int
    let fold: () -> Void
    let hold: (Bool) -> Void
    /// The further lines are the row's own affair, as 「还有 N 个」 is.
    @State private var further = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: thing.id + (thing.fresh ? " new" : "")).frame(maxWidth: .infinity)
                Button(action: fold) { Text(verbatim: "14").frame(width: 60, height: 44).background(Color(white: 0.8)) }
                    .accessibilityIdentifier("fold." + thing.id)
            }
            .frame(height: 68)
            .contentShape(Rectangle())
            .gesture(Press(hold: hold))
            .background(Marker(id: thing.id)).background(Color(white: 0.93)).border(Color.gray.opacity(0.3))
            if thing.fresh && !thing.made.isEmpty { Text(verbatim: "files").frame(height: 44) }
            if lines > 0 {
                VStack(spacing: 0) { ForEach(0..<(lines + further), id: \.self) { n in Text(verbatim: "\(thing.id) \(n)").frame(maxWidth: .infinity).frame(height: 44) } }
                    .transition(.opacity)
            }
        }
        .onChange(of: lines, initial: true) {
            further = 0
            FinalButtons.mine[thing.id] = { n in FinalButtons.more(thing.row, n) { further += n } }
        }
    }
}

struct FinalButtons: View {
    let model: Desk
    let state: HomeState
    let stage: HoldStage
    static var glass: () -> (whole: [String], above: String?, facts: String) = { ([], nil, "") }
    /// Takes the list so far away from its end, and to its end in one glide.
    static var send: (CGFloat) -> Void = { _ in }
    static var edge: () -> Void = {}
    static var away: () -> Bool = { false }
    /// As when a finger takes hold of it on its way.
    static var grab: () -> Void = {}
    static var computer: () -> Void = {}
    /// A finger lies down on the list, or is lifted, without moving it.
    static var rest: (Bool) -> Void = { _ in }
    static var more: (DeskRow, Int, @escaping () -> Void) -> Void = { _, _, _ in }
    static var mine: [String: (Int) -> Void] = [:]
    static var lines = 6
    /// The page itself taps the disc 0.2 s after a finger let the list glide on.
    static var disc = false
    /// How far down the list is sent to hold it fast. 0: to where it lies.
    static var step: CGFloat = 1
    @State private var note = "0"
    @State private var count = 0
    @State private var serial = 0
    @State private var follower = Follower()
    @State private var kept: (Int, HomeThing)?

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: note).font(.system(size: 5)).foregroundStyle(Color.white).lineLimit(1).accessibilityIdentifier("note")
            HStack(spacing: 4) {
                ForEach(["watch", "stop", "later", "rows", "tall", "talk", "ask", "disc", "disc0", "end"], id: \.self) { button($0) }
            }
        }
        .task { await alone() }
    }

    /// For a finger: what it did is between "watch" and "stop".
    private func button(_ name: String) -> some View {
        Button {
            note = "at work"
            Task {
                switch name {
                case "watch": begin()
                case "stop": write("a finger", "")
                case "later":
                    await wait(2.2)
                    change("ask", nil, nil)
                    await wait(1.4)
                    change("new", nil, nil)
                case "rows": for _ in 0..<5 { await wait(0.8); change("new", nil, nil) }
                case "tall": Self.lines = 13
                case "ask": change("ask", nil, nil)
                case "disc", "disc0": (Self.disc, Self.step) = (true, name == "disc" ? 1 : 0)
                case "end":
                    state.scrolledAway = false
                    await wait(0.8)
                    Self.send(0)
                case "talk": model.screen = .reading
                default: break
                }
                note = "end \(count)"
            }
        } label: {
            Text(verbatim: name).font(.system(size: 9)).frame(width: 34, height: 34).background(Color.yellow)
        }
        .accessibilityIdentifier("do." + name)
    }

    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// The page plays by itself: the steps the launch names in "auto", on a list that first goes up "away" points.
    private func alone() async {
        guard let name = UserDefaults.standard.string(forKey: "auto") else { return }
        await wait(name == "soon" ? 0.1 : 2)
        let far = UserDefaults.standard.integer(forKey: "away")
        if far > 0 {
            Self.send(CGFloat(far))
            await wait(1)
        }
        await play(name)
        Notes.done()
    }

    private func play(_ name: String) async {
        switch name {
        case "live":
            for one in ["new", "new", "leaves", "again", "seen", "cap", "cap", "done", "ask", "ask", "put", "back", "above", "older", "three", "new and ask", "ask"] { await step(one) }
        case "held":
            for one in ["new", "leaves", "again", "seen", "cap", "cap", "done", "ask", "ask", "above", "put", "back", "older", "at its end again"] { await step(one) }
            for one in ["put", "up", "back"] { await step(one) }
        case "unfold": for part in [0.0, 0.5, 0.99] { for lines in [3, 6, 13] { await unfold(part, lines) } }
        case "cover": await cover()
        case "disc":
            await step("ask")
            for far in [60.0, 300, 900] {
                Self.send(far)
                await wait(1)
                state.scrolledAway = true
                await wait(1)
                await step("disc", 1.6)
            }
            // Tapped while a row unfolds.
            state.scrolledAway = true
            await wait(1)
            await unfold(0.5, 13, "disc", 0.4)
        case "stale":
            for long in [true, false] {
                Self.send(300)
                await wait(1)
                if long { Self.edge() } else { Self.send(0) }
                await wait(1.2)
                await unfold(0.5, 3)
                await step("new")
                await unfold(0.99, 3)
            }
        case "gaps":
            for far in [0.34, 0.67, 1, 2, 3, 5, 7] {
                Self.send(far)
                await wait(0.04)
                await step("new", 1.25, " \(far) above the end")
            }
        case "quick":
            // Another row 0.4 s after the first: no finger is heard sooner.
            for part in [0.5, 0.99] { await two(part) }
            // A question comes while it is on its way, and a finger takes hold of it.
            await unfold(0.99, 13, "ask", 0.15)
            await unfold(0.99, 13, "new", 0.15)
            await unfold(0.99, 13, "grab", 0.1)
            await unfold(0.5, 13, "grab", 0.2)
            // A finger lies down on it on its way and stays there; then a question comes.
            for part in [0.5, 0.99] { await rests(part) }
        case "more":
            for (part, lines, further) in [(0.99, 3, 2), (0.8, 3, 2), (0.5, 3, 2), (0.5, 13, 2), (0.99, 12, 40)] { await more(part, lines, further) }
        case "all":
            // 全部 and back, with the list far up and the question folded.
            await step("ask")
            Self.send(600)
            await wait(1)
            state.scrolledAway = true
            await wait(1)
            await step("to all", 1)
            watch(["r0", "r1", "r2", "r5"])
            change("home again", nil, nil)
            await wait(1.6)
            write("home again", "")
            await wait(0.4)
            await unfold(0.99, 3)
        case "soon":
            // The app has opened only a moment ago: the list was never scrolled yet.
            await unfold(0.5, 13)
            for one in ["new", "ask", "ask"] { await step(one) }
            await unfold(0.99, 3)
            // 全部 and back, and a row is tapped right away.
            await step("to all", 1)
            change("home again", nil, nil)
            await wait(0.15)
            await unfold(0.5, 13)
            await step("new")
        case "begins":
            // The app has begun with a conversation.
            change("new", nil, nil)
            await wait(0.8)
            watch(["n1", "r0", "r1", "r4"])
            change("first time back", nil, nil)
            await wait(0.3)
            change("new", nil, nil)
            await wait(1.6)
            write("back for the first time, another comes while it slides", "")
            await wait(0.5)
            await step("new")
        case "computer":
            // Another computer while the list is on its way; then what a page over it does right afterwards.
            await unfold(0.99, 13, "computer", 0.1)
            await wait(0.6)
            await unfold(0.99, 3)
            await step("computer")
            await cover()
        case "small":
            for one in ["new", "leaves", "ask", "ask", "cap", "cap"] { await step(one) }
            for part in [0.0, 0.5, 0.99] { for lines in [3, 13] { await unfold(part, lines) } }
            // A finger lies on the short list when the question comes, then it is lifted.
            begin(nil)
            Self.rest(true)
            await wait(0.3)
            change("ask", nil, nil)
            await wait(1)
            write("held: a finger lies on it, a question comes", "")
            begin(nil)
            Self.rest(false)
            await wait(1.2)
            write("that finger is lifted", "")
            await step("ask")
        case "old":
            // The question comes, and right away the list is drawn up a little: the papers are still as high as the glass was before.
            change("ask", nil, nil)
            await wait(0.3)
            Self.send(20)
            await wait(1.2)
            for part in [0.0, 0.5, 0.99] { for lines in [2, 6] { await unfold(part, lines) } }
            await step("ask")
            // At its end, before the papers have followed.
            change("ask", nil, nil)
            await wait(0.4)
            await unfold(0.5, 3)
        default: await step(name)
        }
    }

    private func near(_ id: String?) -> [String] {
        let shown = Self.glass().whole
        var out: [String] = []
        let at = id.flatMap { shown.firstIndex(of: $0) } ?? shown.count / 2
        for n in [0, at - 1, at, at + 1, shown.count - 1] where shown.indices.contains(n) && !out.contains(shown[n]) { out.append(shown[n]) }
        return out
    }

    private func begin(_ id: String? = nil) { watch(near(id)) }

    private func watch(_ ids: [String]) {
        follower.begin(ids + ["bar", "foot"])
        Trace.begin()
    }

    private func write(_ name: String, _ before: String) {
        count += 1
        Notes.write(name, "\(before) -> \(Self.glass().facts)", follower.end())
    }

    private func step(_ name: String, _ seconds: Double = 1.25, _ more: String = "") async {
        let glass = Self.glass(), middle = glass.whole.isEmpty ? nil : glass.whole[glass.whole.count / 2]
        begin(middle)
        change(name, middle, glass.above)
        await wait(seconds)
        write(name + more + (["leaves", "put", "again"].contains(name) ? " " + (middle ?? "") : ""), glass.facts)
        await wait(0.45)
    }

    private func change(_ name: String, _ middle: String?, _ above: String?) {
        switch name {
        case "new", "done", "three", "new and ask":
            if name == "done" { model.home.going = max(1, model.home.going - 2) }
            for _ in 0..<(name == "three" ? 3 : 1) {
                serial += 1
                model.home.things.insert(HomeThing("n\(serial)", fresh: true, made: [0]), at: 0)
            }
            if name == "new and ask" { model.home.asks = 1 }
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
        case "to all": withAnimation(Look.grow) { state.all = true }
        case "home again": withAnimation(Look.grow) { state.all = false }
        case "first time back": model.screen = .list
        case "at its end again": Self.send(0)
        case "grab": Self.grab()
        case "computer":
            serial += 1
            state.open = [:]
            state.scrolledAway = false
            model.home.things = (0..<14).map { HomeThing("c\(serial)-\($0)") }
            Self.computer()
        case "up": Self.send(200)
        default: break
        }
    }

    /// Unfolds the row that stands at that part of the glass, and folds it again.
    private func unfold(_ part: Double, _ lines: Int, _ also: String? = nil, _ after: Double = 0) async {
        var opened = ""
        for name in ["unfold", "fold"] {
            let glass = Self.glass(), whole = glass.whole
            guard name == "fold" || !whole.isEmpty else { return }
            let id = name == "fold" ? opened : whole[min(whole.count - 1, Int(Double(whole.count) * part))]
            guard let row = model.home.things.first(where: { $0.id == id })?.row else { return }
            opened = id
            begin(id)
            state.toggle(row, lines)
            if let also {
                await wait(after)
                change(also, nil, nil)
            }
            await wait(1.3)
            write("\(name) \(id) \(lines) lines, row \((whole.firstIndex(of: id) ?? -1) + 1) of \(whole.count)\(also.map { ", then " + $0 } ?? "")", glass.facts)
            await wait(0.4)
        }
    }

    /// A row is unfolded and then shows its further lines, which the page does not hear of by itself.
    private func more(_ part: Double, _ lines: Int, _ further: Int) async {
        let whole = Self.glass().whole
        guard !whole.isEmpty else { return }
        let id = whole[min(whole.count - 1, Int(Double(whole.count) * part))]
        guard let row = model.home.things.first(where: { $0.id == id })?.row else { return }
        state.toggle(row, lines)
        await wait(1.4)
        let glass = Self.glass()
        begin(id)
        Self.mine[id]?(further)
        await wait(1.4)
        write("\(further) more lines in \(id), row \((whole.firstIndex(of: id) ?? -1) + 1) of \(whole.count) with \(lines)", glass.facts)
        state.toggle(row, lines)
        await wait(1.4)
    }

    /// A finger lies down on the list while a row unfolds and stays there; a question comes; then it is lifted.
    private func rests(_ part: Double) async {
        let whole = Self.glass().whole
        guard !whole.isEmpty else { return }
        let id = whole[min(whole.count - 1, Int(Double(whole.count) * part))]
        guard let row = model.home.things.first(where: { $0.id == id })?.row else { return }
        state.toggle(row, 3)
        await wait(0.15)
        Self.rest(true)
        await wait(1.2)
        begin(id)
        change("ask", nil, nil)
        await wait(1)
        write("held: a finger lies there since \(id) unfolded, a question comes", Self.glass().facts)
        begin(id)
        Self.rest(false)
        await wait(1.2)
        write("that finger is lifted", Self.glass().facts)
        change("ask", nil, nil)
        await wait(1)
        state.toggle(row, 3)
        await wait(1.4)
    }

    /// Two rows one right after the other, and folded again the same way.
    private func two(_ part: Double) async {
        let whole = Self.glass().whole
        guard whole.count > 2 else { return }
        let at = max(1, min(whole.count - 1, Int(Double(whole.count) * part)))
        let rows = [whole[at], whole[at - 1]].compactMap { id in model.home.things.first { $0.id == id }?.row }
        for name in ["unfold", "fold"] {
            let glass = Self.glass()
            begin(rows[0].id)
            for row in rows {
                state.toggle(row, 6)
                await wait(0.4)
            }
            await wait(1.2)
            write("\(name) \(rows[0].id) and \(rows[1].id) 0.4 s later", glass.facts)
            await wait(0.4)
        }
    }

    /// A conversation is opened from a new row, things happen under it, and it is closed again.
    private func cover() async {
        for name in ["new", "new"] { change(name, nil, nil); await wait(0.8) }
        for early in [false, true] {
            var glass = Self.glass()
            watch(glass.whole.suffix(4).map { $0 })
            model.screen = .reading
            change("seen", nil, nil)
            await wait(0.2)
            change("new", nil, nil)
            await wait(early ? 0.1 : 0.7)
            if !early { write("a conversation opens, the row is read, another comes", glass.facts) }
            change("cap", nil, nil)
            change("new", nil, nil)
            await wait(early ? 0 : 0.5)
            glass = Self.glass()
            // Under the other page no row stands on the screen: they are followed by their names from the moment they are seen again.
            watch(model.home.things.prefix(7).map(\.id))
            model.screen = .list
            await wait(0.2)
            change("new", nil, nil)
            // Words said a moment ago, or a question: the bar has something new to say, too.
            change("ask", nil, nil)
            await wait(1.8)
            write(early ? "turned back at once, another comes and a question goes" : "back, another and a question come while it slides", glass.facts)
            await wait(0.8)
        }
    }
}
