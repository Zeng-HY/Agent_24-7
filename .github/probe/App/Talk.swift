import SwiftUI

// The page of a conversation with plain messages: the same stack, anchors, bars and rules as ConversationView. It plays by itself.

@Observable
final class TalkScript {
    struct Piece: Identifiable, Equatable {
        var id: String
        var lines: Int
        var steps = 0
        var open = false
    }
    enum Low { case bar, card }

    var pieces: [Piece] = []
    /// A new number is a new page: its scroll view has never been scrolled.
    var round = 0
    /// The messages were read: the page goes to its end.
    var loaded = 0
    var revision = 0
    var sent = 0
    var ask = false
    var low = Low.bar
    /// Something is held: the page keeps still.
    var held = false
    /// How the page behaves when something in it is tapped: [before] as it was thought at first; [told] it is told to stay where it lies;
    /// [plain] it is told nothing, but it never went to its end in an animation when that lay near.
    enum Form: String, CaseIterable { case before, told, plain }
    @ObservationIgnored var form = Form.before
    @ObservationIgnored var facts: () -> String = { "" }
    @ObservationIgnored var whole: () -> [String] = { [] }
    /// The person drags it up by so much and lets go; takes the pill down; taps the line of a turn's steps; asks for older messages.
    @ObservationIgnored var up: (CGFloat) -> Void = { _ in }
    @ObservationIgnored var pill: () -> Void = {}
    @ObservationIgnored var fold: (String) -> Void = { _ in }
    @ObservationIgnored var expand: (String) -> Void = { _ in }
    @ObservationIgnored var older: () -> Void = {}
    @ObservationIgnored private let follower = Follower()
    @ObservationIgnored private var serial = 0

    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// [tapped]: the line that has to stay where it is.
    private func step(_ name: String, _ seconds: Double = 1.2, tapped: String? = nil, _ act: () -> Void) async {
        let shown = whole(), before = facts()
        var ids: [String] = tapped.map { [$0] } ?? []
        for n in [0, shown.count / 2, shown.count - 1] where shown.indices.contains(n) && !ids.contains(shown[n]) { ids.append(shown[n]) }
        follower.begin(ids + ["bar"])
        Trace.begin()
        act()
        await wait(seconds)
        Notes.write(name, "\(before) -> \(facts())", follower.end())
        await wait(0.3)
    }

    private func text(_ times: Int, _ every: Double = 0.1) {
        Task {
            for _ in 0..<times {
                pieces[pieces.count - 1].lines += 1
                revision += 1
                await wait(every)
            }
        }
    }

    private func come(_ lines: Int) {
        serial += 1
        pieces.append(Piece(id: "n\(serial)", lines: lines))
        revision += 1
    }

    func play() async {
        await wait(1)
        // A short one: only its steps make it longer than the glass.
        form = .plain
        await step("a short one is read") {
            pieces = [Piece(id: "s0", lines: 1), Piece(id: "s1", lines: 3, steps: 24)]
            loaded += 1
        }
        for time in ["", " again"] {
            await step("short: its steps unfold" + time, tapped: "s1") { fold("s1") }
            await step("short: text comes" + time, 1.2, tapped: "s1") { text(5) }
            await step("short: its steps fold" + time, tapped: "s1") { fold("s1") }
        }
        // A long one that was only just opened, and its last steps are tapped at once.
        pieces = []
        round += 1
        await wait(0.5)
        await step("a long one is read") {
            pieces = (0..<24).map { Piece(id: "m\($0)", lines: 2 + $0 % 5, steps: $0 % 4 == 3 ? 12 : 0) }
            loaded += 1
        }
        await step("just opened: its steps unfold", tapped: "m23") { fold("m23") }
        await step("just opened: text comes", 1.2, tapped: "m23") { text(5) }
        await step("just opened: its steps fold", tapped: "m23") { fold("m23") }
        pieces = []
        round += 1
        await wait(0.5)
        form = .before
        await step("the messages are read") {
            pieces = (0..<24).map { Piece(id: "m\($0)", lines: 2 + $0 % 5, steps: $0 % 4 == 3 ? 12 : 0) }
            loaded += 1
        }
        await step("it has opened at its end") {}
        await step("text comes, ten lines", 1.4) { text(10) }
        await step("text comes fast, twenty lines", 1.4) { text(20, 0.03) }
        await step("a message comes") { come(4) }
        await step("a question comes into the bar") { ask = true }
        await step("text comes under the question", 1.4) { text(10) }
        await step("the question goes and a message comes") { ask = false; come(3) }
        await step("the question and text at once", 1.4) { ask = true; text(8) }
        await step("the question goes") { ask = false }
        await step("the box to write in comes") { low = .card }
        await step("text comes over the box", 1.2) { text(6) }
        await step("sent: the bubble comes and the bar is back", 1.4) { low = .bar; come(1); sent += 1 }
        await step("the box and back at once", 1.4) {
            low = .card
            Task { await wait(0.12); low = .bar }
        }
        // The line of a turn's steps is tapped while the page lies at its end; [told]: the page is told first to stay where it lies.
        for one in Form.allCases {
            form = one
            let id = "t-\(one)"
            pieces.append(Piece(id: id, lines: 7, steps: 12))
            revision += 1
            await wait(0.6)
            // As in the app: the page hears of it first, the bubble comes a moment later.
            await step("sent before · \(one)", 1.4) {
                sent += 1
                Task { await wait(0.05); come(1) }
            }
            await step("its steps unfold · \(one)", tapped: id) { fold(id) }
            await step("text comes meanwhile · \(one)", 1.2, tapped: id) { text(5) }
            await step("its steps fold · \(one)", tapped: id) { fold(id) }
            await step("text comes again · \(one)", 1.2) { text(5) }
        }
        // Only one step: the end stays in sight, and the page goes on following.
        pieces.append(Piece(id: "one", lines: 5, steps: 1))
        revision += 1
        await wait(0.6)
        await step("one single step unfolds", tapped: "one") { fold("one") }
        await step("text comes after the single step", 1.2) { text(5) }
        await step("one single step folds", tapped: "one") { fold("one") }
        // 展开全文: the rest of a message is read first and comes half a second later.
        pieces.append(Piece(id: "long", lines: 8))
        revision += 1
        await wait(0.6)
        await step("a message is read whole", 1.6, tapped: "long") { expand("long") }
        await step("the pill, after the whole message", 1.6) { pill() }
        pieces.append(Piece(id: "last", lines: 7, steps: 12))
        revision += 1
        await wait(0.6)
        await step("its steps unfold, after the pill", tapped: "last") { fold("last") }
        await step("its steps fold, after the pill", tapped: "last") { fold("last") }
        // Sent, and the box gives its place back to the bar in the same breath: first as one change, then as in the app.
        for time in ["at once", "the bubble later"] {
            low = .card
            await wait(0.6)
            await step("sent, and the bar is back · \(time)", 1.4) {
                low = .bar
                sent += 1
                if time == "at once" { come(1) } else { Task { await wait(0.05); come(1) } }
            }
            await step("its steps unfold after that · \(time)", tapped: "last") { fold("last") }
            await step("its steps fold after that · \(time)", tapped: "last") { fold("last") }
        }
        // Sent while the end lies a little further down.
        pieces.append(Piece(id: "again", lines: 5, steps: 1))
        revision += 1
        await wait(0.6)
        fold("again")
        await wait(0.6)
        await step("sent with the end 28 below", 1.4) { come(1); sent += 1 }
        await step("its steps unfold, after that", tapped: "last") { fold("last") }
        await step("its steps fold, after that", tapped: "last") { fold("last") }
        // A turn is over: its steps fold by themselves and the answer comes.
        pieces.append(Piece(id: "turn", lines: 1, steps: 9, open: true))
        revision += 1
        await wait(0.8)
        await step("the turn is over, its steps fold, the answer comes") {
            pieces[pieces.count - 1].open = false
            pieces[pieces.count - 1].lines = 6
            revision += 1
        }
        // Reading further up.
        up(500)
        await wait(1)
        await step("read above: text comes", 1.4) { text(10) }
        await step("read above: a question comes into the bar") { ask = true }
        await step("read above: the question goes") { ask = false }
        await step("read above: the box to write in comes") { low = .card }
        await step("read above: the bar is back") { low = .bar }
        await step("older messages come in above") { older() }
        await step("the pill, and text comes on the way", 1.6) { pill(); text(6) }
        await step("a message comes at the end again") { come(2) }
        // A little above its end, as a finger leaves it: it goes there.
        for far in [3.0, 30] {
            up(far)
            await wait(0.8)
            await step("left \(Int(far)) above its end: a message comes") { come(2) }
        }
        // Something is held.
        held = true
        await wait(0.3)
        await step("held: text comes", 1.2) { text(5) }
        await step("let go") { held = false }
        Notes.done()
    }
}

struct TalkPage: View {
    @State private var talk = TalkScript()

    var body: some View {
        ZStack { TalkScroll(talk: talk).id(talk.round) }
            .task { await talk.play() }
    }
}

private struct TalkScroll: View {
    let talk: TalkScript
    @State private var position = ScrollPosition(idType: String.self)
    @State private var following = true
    @State private var nearBottom = true
    @State private var phase: ScrollPhase = .idle
    @State private var keepTop: String?
    @State private var behind = false
    @State private var box = Box()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(talk.pieces) { piece in
                    TalkPiece(piece: piece).equatable()
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 820)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position, anchor: .top)
        .defaultScrollAnchor(following && !talk.held ? .bottom : .top, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY - geometry.contentInsets.bottom >= geometry.contentSize.height - 48
        } action: { _, bottom in
            nearBottom = bottom
            Trace.add(bottom ? "near" : "far")
        }
        .onScrollGeometryChange(for: Box.self) { Box($0) } action: { _, new in
            box = new
            Trace.add("geometry h \(Int(new.height)) top \(Int(new.top)) gap \((new.gap * 10).rounded() / 10)")
        }
        .onScrollPhaseChange { _, next in
            phase = next
            Trace.add("phase \(next)")
            if next == .tracking || next == .interacting { following = false }
            if next == .idle {
                if talk.held { behind = true; return }
                if nearBottom { rests() }
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) { Color.gray.opacity(0.3).frame(height: 44) }
        .safeAreaBar(edge: .bottom, spacing: 0) { TalkLow(talk: talk) }
        .onAppear {
            restore()
            talk.facts = { "gap \((box.gap * 10).rounded() / 10) top \(Int(box.top.rounded())) h \(Int(box.height.rounded())) \(following ? "follows" : "reads")" }
            talk.whole = { talk.pieces.map(\.id).filter { id in Markers.y(id).map { $0 > 110 && $0 < 640 } ?? false } }
            talk.up = { far in
                // As after a finger: it has moved the page, and then it lies still.
                following = false
                position.scrollTo(y: box.top + box.gap - far)
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    if nearBottom { rests() }
                }
            }
            talk.pill = {
                following = true
                toEnd()
            }
            talk.fold = { id in fold(id) }
            talk.expand = { id in expand(id) }
            talk.older = {
                keepTop = talk.pieces.first?.id
                talk.pieces = (0..<10).map { TalkScript.Piece(id: "o\($0)", lines: 3) } + talk.pieces
            }
        }
        .onChange(of: talk.loaded) { restore() }
        .onChange(of: talk.revision) { follow() }
        .onChange(of: talk.sent) {
            following = true
            toEnd()
        }
        .onChange(of: talk.pieces.first?.id) { keepPlace() }
        .onChange(of: talk.held) { _, now in if !now { catchUp() } }
    }

    private func rests() {
        following = true
        position.scrollTo(edge: .bottom)
        Trace.add("rests at its end")
    }

    private func toEnd() {
        // Over a few points iOS never ends the movement, and the page then keeps to its end whatever it is told.
        if nearBottom, talk.form == .plain { return position.scrollTo(edge: .bottom) }
        withAnimation(.easeOut(duration: 0.3)) { position.scrollTo(edge: .bottom) }
    }

    private func restore() {
        position.scrollTo(edge: .bottom)
        following = true
    }

    private func follow() {
        if talk.held { behind = true; return }
        if following && phase == .idle { position.scrollTo(edge: .bottom) }
    }

    private func keepPlace() {
        guard !talk.held, let keep = keepTop, talk.pieces.first?.id != keep else { return }
        keepTop = nil
        following = false
        position.scrollTo(id: keep, anchor: .top)
    }

    private func catchUp() {
        keepPlace()
        guard behind else { return }
        behind = false
        if nearBottom { rests() } else { follow() }
    }

    /// What was tapped stays under the finger and makes room below it. With its end still in sight the page goes on following.
    private func fold(_ id: String) {
        guard let at = talk.pieces.firstIndex(where: { $0.id == id }) else { return }
        stays()
        withAnimation(.easeOut(duration: 0.2)) { talk.pieces[at].open.toggle() }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            if nearBottom, phase == .idle, !talk.held { following = true }
        }
    }

    private func expand(_ id: String) {
        stays()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if let at = talk.pieces.firstIndex(where: { $0.id == id }) { talk.pieces[at].lines += 60 }
        }
    }

    private func stays() {
        following = false
        if talk.form == .told { position.scrollTo(y: box.top) }
    }
}

private struct TalkPiece: View, Equatable {
    let piece: TalkScript.Piece

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(piece.id) \(piece.steps > 0 ? "steps \(piece.steps)" : "")").frame(height: 36)
                .background(alignment: .top) { Marker(id: piece.id).frame(height: 4) }
            if piece.open { ForEach(0..<piece.steps, id: \.self) { n in Text(verbatim: "step \(n)").frame(height: 28) } }
            ForEach(0..<piece.lines, id: \.self) { n in Text(verbatim: "\(piece.id) some words that stand there \(n)").frame(height: 24) }
        }
        .id(piece.id)
    }
}

/// The black bar, which measures its question first and then grows; and the box to write in, which stands in its place.
private struct TalkLow: View {
    let talk: TalkScript
    @State private var wanted: CGFloat = 0
    @State private var stands: TalkScript.Low?

    var body: some View {
        ZStack(alignment: .bottom) {
            if (stands ?? talk.low) == .card {
                Color.blue.opacity(0.3).frame(height: 100).padding(.horizontal, 12).padding(.bottom, 8).transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) { if talk.ask { Color.white.opacity(0.2).frame(height: 188) } }
                            .frame(maxWidth: .infinity)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in withAnimation(grow) { wanted = height } }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: wanted, alignment: .bottom)
                    .clipped()
                    Color.clear.frame(height: 56)
                }
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 28))
                .padding(.horizontal, 14)
                .transition(.opacity)
            }
        }
        .background(Marker(id: "bar"))
        .onChange(of: talk.low, initial: true) { old, now in
            if old == now { stands = now } else { withAnimation(.easeInOut(duration: 0.2)) { stands = now } }
        }
    }
}
