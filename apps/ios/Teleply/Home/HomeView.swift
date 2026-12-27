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
    @State private var left: Date?
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var ready: String?
    @State private var asked: Set<String> = []

    /// The words in a line of an unfolded row; the line itself is at least 44 points high.
    @ScaledMetric(relativeTo: .body) private var words: CGFloat = 20
    /// So much of its lower end the scroll view is not told of while the list travels. It is drawn all the same.
    @State private var cut: CGFloat = 0
    /// The papers are never shorter than this: as high as the glass was when the list last lay still at its end. So there always is a
    /// lower end for it to stick to.
    @State private var ground: CGFloat = 0

    /// Something that waited may be drawn now.
    @State private var turns = 0

    @Environment(\.verticalSizeClass) private var height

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
        ZStack {
            if state.all {
                all(board)
            } else {
                page(board, hold: hold).transition(.opacity)
            }
        }
        // What changed under the other page is simply there when this one comes back.
        .transaction { change in
            guard cover == .covered || cover == .back else { return }
            change.animation = nil
            change.disablesAnimations = true
        }
        .onAppear {
            // Also when a finger only draws the conversation aside.
            keeper.appears()
            // A conversation may have opened with the finger still on the list.
            keeper.phase = .idle
            stir(0.12)
        }
        .onDisappear {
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
        .onChange(of: board.going.map(\.id)) { state.moved = Date() }
        .onChange(of: still, initial: true) { state.still = still }
        .onChange(of: stage.busy) { _, busy in
            // After a hold the bar goes first, then what waited comes in. Said when it begins: the page is drawn before this is asked.
            keeper.works = true
            stir(busy ? 0.3 : 0.2)
        }
        .onChange(of: state.scrolledAway) { _, folded in
            keeper.folded = folded
            guard !folded else { return }
            if keeper.phase == .decelerating {
                // It still glides on from a flick and would fold the question again. Sent one point down it stands still; asked for the very
                // place where it lies, iOS may do nothing at all (measured).
                keeper.scroll.top += 1
                keeper.scroll.end += 1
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
        .environment(\.homeMoving, $moving)
        .environment(\.homePictures, still ? nil : pictures)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: state.all)
        .safeAreaBar(edge: .bottom, spacing: 0) { bottom(slides: slides) }
        .background(Look.desk)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: model.device?.id) { changedComputer() }
        .onChange(of: state.typing) { _, on in if on { state.close() } }
        .onChange(of: model.chat?.id) { if model.sideBySide { state.close() } }
        .onChange(of: phase) { returned() }
        .task(id: model.desk.on ? model.device?.id : nil) { await firstPicture() }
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

    private func all(_ board: HomeBoard) -> some View {
        AllThings(model: model, state: state)
            .environment(\.allBoard, board)
            .environment(\.allInset, windowControlsInset)
            .environment(chrome)
            .transition(.opacity)
    }

    private func bottom(slides: Bool) -> some View {
        VStack(spacing: 10) {
            if state.all && !state.typing && state.find.isEmpty { HomeSortBar(state: state) }
            HomeBar(model: model, state: state, slides: slides)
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
        .defaultScrollAnchor(keeper.draw() ? .bottom : .top, for: .sizeChanges)
        .scrollDisabled(stage.busy)
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: PaperScroll.self) { PaperScroll($0) } action: { old, new in
            scrolled(old, new)
        }
        .onScrollPhaseChange { _, next in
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
            .padding(.top, height == .compact ? 10 : 0)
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
            .padding(.leading, windowControlsInset)
        }
    }

    private func papers(_ board: HomeBoard) -> some View {
        let starts = fileNumbers(board)
        let open = keeper.open(state.open)
        return VStack(spacing: 0) {
            if board.earlier {
                earlier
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
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keeper.rows = $0 }
        // Not containerRelativeFrame: on iOS 26.5 that is wrong for up to three seconds after the glass has changed (measured).
        .frame(minHeight: ground, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keeper.whole = $0 }
        .coordinateSpace(.named("home.papers"))
        .padding(.horizontal, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.bottom, -cut)
    }

    private var earlier: some View {
        Button(action: state.tap(stage) { state.turn(toAll: true) }) {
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

    /// Count visible chips in the computer's order, before reversing the rows for the stack.
    private func fileNumbers(_ board: HomeBoard) -> [String: Int] {
        var starts: [String: Int] = [:]
        var next = 0
        for thing in board.things.prefix(HomeBoard.drawn) where thing.fresh && !thing.made.isEmpty {
            starts[thing.id] = next
            next += min(2, thing.made.count)
        }
        return starts
    }

    private func rest() {
        state.close()
        if state.typing { state.rest() }
    }

    private func changedComputer() {
        state.clear()
        moving = nil
        ready = nil
        asked = []
        keeper.landing?.cancel()
        keeper = BoardKeeper(after: keeper)
        home()
    }

    private func returned() {
        if phase != .active && left == nil { left = Date() }
        guard phase == .active, let since = left else { return }
        left = nil
        guard Date().timeIntervalSince(since) >= 600, !state.typing else { return }
        state.turn(toAll: false)
        state.close()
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
              keeper.gap < 8, !keeper.holds, !state.scrolledAway else { return }
        asked.insert(id)
        if model.desk.asking < 80 { model.desk.show(80) }
    }

    // MARK: Where the list stands

    /// The list never moves by itself (design §3.1). At its lower end it sticks to the bar and takes in what is new. Anywhere else no row
    /// comes, goes or changes its height, and what stands above keeps its place, until a finger brings the list back to its end.
    private func scrolled(_ old: PaperScroll, _ new: PaperScroll) {
        // While a bar grows iOS first says that the glass is lower, and only a moment later that the bar is higher (measured).
        let same = old.height == new.height && old.inset == new.inset && old.head == new.head
            && abs(old.tall - new.tall) < 0.5
        // Its disc has just been tapped, and this page has not heard of it yet: the last words of a flick do not fold the question again.
        let opens = keeper.folded && !state.scrolledAway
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
            if new.y < old.y && gap > 36 + state.questionHeight && !opens { state.scrolledAway = true }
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
        keeper.undrawn = true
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
    /// How high the glass is, with all that covers it.
    var tall: CGFloat = 0
    /// What is seen between them, in the papers' own measure.
    var top: CGFloat = 0
    var end: CGFloat = 0

    init() {}
    init(_ geometry: ScrollGeometry) {
        y = geometry.contentOffset.y
        height = geometry.contentSize.height
        head = geometry.contentInsets.top
        inset = geometry.contentInsets.bottom
        tall = geometry.visibleRect.height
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
    /// The question is folded away, as the page last heard of it.
    var folded = false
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

extension EnvironmentValues {
    @Entry var allBoard = HomeBoard()
    @Entry var allInset: CGFloat = 0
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
