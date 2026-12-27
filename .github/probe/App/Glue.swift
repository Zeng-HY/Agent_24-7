import SwiftUI

// What a scroll view does by itself, one question at a time, with plain rows. It plays alone, nobody touches it.

@Observable
final class Glue {
    struct Row: Identifiable, Equatable {
        var id: String
        var lines = 0
    }

    var rows: [Row] = []
    var room: CGFloat = 0
    var bar = false
    /// Which place it shall keep when a size changes: its upper one, or its end.
    var top = false
    var changes = 0
    var round = 0
    var position = ScrollPosition(idType: String.self, edge: .bottom)
    @ObservationIgnored var box = Box()
    /// Once, as soon as the scroll view knows that something has grown.
    @ObservationIgnored var grown: (() -> Void)?
    @ObservationIgnored private let follower = Follower()

    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private var facts: String { "gap \(Int(box.gap.rounded())) top \(Int(box.top.rounded())) h \(Int(box.height.rounded()))" }
    private func grows(_ id: String, _ lines: Int) {
        if let at = rows.firstIndex(where: { $0.id == id }) { rows[at].lines = lines }
    }

    func heard(_ old: Box, _ new: Box) {
        box = new
        if new.height > old.height || new.inset > old.inset, let next = grown {
            grown = nil
            next()
        }
    }

    func play() async {
        await wait(1)
        let changes = ["top, a row grows", "top, room below", "bottom, a new row", "bottom, the bar grows"]
        for start in ["fresh", "edge long", "edge short", "edge plain", "y long", "y plain", "lifted and folded"] {
            for act in changes { await run(start, "", act) }
        }
        for start in ["fresh", "edge long", "edge plain"] {
            for pin in ["pin y", "pin new", "pin y before"] { for act in changes.prefix(2) { await run(start, pin, act) } }
        }
        for start in ["pin new, then", "pin y, then"] { for act in changes.suffix(2) { await run(start, "", act) } }
        for gap in [1, 2, 3, 5, 7, 12] { for act in changes.suffix(2) { await run("gap \(gap)", "", act) } }
        for act in changes + ["top, a row grows much", "bottom, a row grows much", "room lift much"] { await run("short", "", act) }
        for start in ["fresh", "gap 100", "gap 500"] { for act in ["id lift", "room lift"] { await run(start, "", act) } }
        for act in ["edge with the bar", "edge, then the bar", "the bar, then edge"] { await run("gap 300", "", act) }
        for act in ["edge", "edge plain", "y"] { await run("gap 5", "", act) }
        // Right after it was brought down two points at once.
        for start in ["edge plain short", "y plain short"] { for act in changes { await run(start, "", act) } }
        for start in ["edge short"] { for act in changes.prefix(2) { await run(start, "pin y", act) } }
        for start in ["edge 5", "edge 12", "edge 30", "edge 60"] { await run(start, "", "top, room below") }
        // It rests somewhere else by now, and is told the same place again.
        for act in ["edge again", "y again"] { await run(act == "y again" ? "y plain" : "edge plain", "", act) }
        // Text that comes in by and by, without any movement asked for; the second time it is sent to its end every time.
        for act in ["bottom, it grows by and by", "bottom, by and by, and the word edge"] { for start in ["fresh", "edge plain"] { await run(start, "", act) } }
        // Two glides, each told its end afterwards.
        await run("fresh", "", "bottom, two rows, both corrected")
        Notes.done()
    }

    private func prepare(_ start: String) async {
        let end = box.top + box.gap
        switch start {
        case "edge long", "edge short", "edge plain", "y long", "y plain", "edge plain short", "y plain short":
            position.scrollTo(y: end - (start.hasSuffix("short") ? 2 : 300))
            await wait(0.3)
            switch start {
            case "edge plain", "edge plain short": position.scrollTo(edge: .bottom)
            case "y plain", "y plain short": position.scrollTo(y: end)
            case "y long": withAnimation(move) { position.scrollTo(y: end) }
            default: withAnimation(move) { position.scrollTo(edge: .bottom) }
            }
            await wait(1)
        case "edge 5", "edge 12", "edge 30", "edge 60":
            position.scrollTo(y: end - CGFloat(Int(start.dropFirst(5)) ?? 0))
            await wait(0.4)
            withAnimation(move) { position.scrollTo(edge: .bottom) }
            await wait(1)
        case "lifted and folded":
            let id = whole()[whole().count / 2]
            lift(id, 13)
            await wait(1.2)
            withAnimation(move) { grows(id, 0) }
            await wait(1)
            top = false
            await wait(0.2)
        case "pin new, then": position = ScrollPosition(idType: String.self); await wait(0.3)
        case "pin y, then": position.scrollTo(y: box.top); await wait(0.3)
        default:
            if start.hasPrefix("gap ") {
                position.scrollTo(y: end - CGFloat(Int(start.dropFirst(4)) ?? 0))
                await wait(0.4)
            }
        }
    }

    /// The rows that stand whole on the glass, from the top. No row is unfolded then.
    private func whole() -> [String] {
        var out: [String] = []
        var y: CGFloat = 0
        for id in names() {
            if y >= box.top - 1, y + 68 <= box.end + 1 { out.append(id) }
            y += 68
        }
        return out
    }

    /// From the top.
    private func names() -> [String] { Array(rows.map { $0.id }.reversed()) }

    private func lift(_ id: String, _ lines: Int) {
        guard let at = names().firstIndex(of: id) else { return }
        let minY = CGFloat(at) * 68
        let needed: CGFloat = minY + 68 + CGFloat(lines) * 44 - box.end
        let target: CGFloat = box.top + min(max(0, needed), max(0, minY - box.top))
        top = true
        grown = {
            withAnimation(move) {
                self.room = 0
                self.grows(id, lines)
                self.position.scrollTo(y: target)
            }
        }
        room = CGFloat(lines) * 44
        Trace.add("lift to \(Int(target))")
    }

    private func run(_ start: String, _ pin: String, _ act: String) async {
        rows = (0..<(start == "short" ? 5 : 24)).map { Row(id: "r\($0)") }
        (room, bar, top, changes) = (0, false, false, 0)
        grown = nil
        position = ScrollPosition(idType: String.self, edge: .bottom)
        round += 1
        await wait(0.5)
        await prepare(start)
        if pin == "pin y before" { position.scrollTo(y: box.top); await wait(0.3) }
        let shown = whole(), at = shown.count / 2
        guard !shown.isEmpty else { return }
        var ids: [String] = []
        for n in [0, at - 1, at, at + 1, shown.count - 1] where shown.indices.contains(n) && !ids.contains(shown[n]) { ids.append(shown[n]) }
        let before = facts
        follower.begin(ids + ["bar"])
        Trace.begin()
        if pin == "pin y" { position.scrollTo(y: box.top) }
        if pin == "pin new" { position = ScrollPosition(idType: String.self) }
        perform(act, shown[at], shown[shown.count - 1])
        await wait(1.25)
        Notes.write("\(start) · \(pin.isEmpty ? "" : pin + " · ")\(act) (\(shown[at]))", "\(before) -> \(facts)", follower.end())
    }

    private func perform(_ act: String, _ middle: String, _ last: String) {
        switch act {
        case "top, a row grows": top = true; withAnimation(move) { grows(middle, 3) }
        case "top, a row grows much": top = true; withAnimation(move) { grows(middle, 13) }
        case "bottom, a row grows much": withAnimation(move) { grows(middle, 13) }
        case "top, room below": top = true; room = 264
        case "bottom, a new row": rows.insert(Row(id: "n"), at: 0); changes += 1
        case "bottom, the bar grows": withAnimation(grow) { bar = true }
        case "id lift":
            top = true
            withAnimation(move) {
                grows(last, 6)
                position.scrollTo(id: last + " end", anchor: .bottom)
            }
        case "room lift": lift(last, 6)
        case "room lift much": lift(middle, 13)
        case "edge with the bar": withAnimation(grow) { position.scrollTo(edge: .bottom); bar = true }
        case "edge, then the bar":
            withAnimation(move) { position.scrollTo(edge: .bottom) }
            DispatchQueue.main.async { withAnimation(grow) { self.bar = true } }
        case "the bar, then edge":
            grown = { withAnimation(move) { self.position.scrollTo(edge: .bottom) } }
            withAnimation(grow) { bar = true }
        case "edge": withAnimation(move) { position.scrollTo(edge: .bottom) }
        case "edge plain": position.scrollTo(edge: .bottom)
        case "y": withAnimation(move) { position.scrollTo(y: box.top + box.gap) }
        case "edge again":
            top = true
            room = 264
            Task { await wait(0.5); Trace.add("again"); position.scrollTo(edge: .bottom) }
        case "y again":
            let before = box.top
            grows(middle, 3)
            Task { await wait(0.5); Trace.add("again"); position.scrollTo(y: before) }
        case "bottom, it grows by and by", "bottom, by and by, and the word edge":
            Task {
                for _ in 0..<10 {
                    grows(last, (rows.first { $0.id == last }?.lines ?? 0) + 1)
                    if act.hasSuffix("edge") { position.scrollTo(edge: .bottom) }
                    await wait(0.09)
                }
            }
        case "bottom, two rows, both corrected":
            Task {
                for n in 0..<2 {
                    rows.insert(Row(id: "n\(n)"), at: 0)
                    changes += 1
                    await wait(0.45)
                    Trace.add("corrected")
                    if position.edge == nil { position.scrollTo(edge: .bottom) } else { position.scrollTo(y: box.top + box.gap) }
                    await wait(0.1)
                }
            }
        default: break
        }
    }
}

struct GluePage: View {
    @State private var glue = Glue()

    var body: some View {
        ZStack { GlueList(glue: glue).id(glue.round) }
            .task { await glue.play() }
    }
}

private struct GlueList: View {
    @Bindable var glue: Glue

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(glue.rows.reversed()) { row in
                    VStack(spacing: 0) {
                        Text(verbatim: row.id).frame(maxWidth: .infinity).frame(height: 68)
                            .background(Marker(id: row.id)).background(Color(white: 0.93)).border(Color.gray.opacity(0.3))
                        if row.lines > 0 {
                            VStack(spacing: 0) { ForEach(0..<row.lines, id: \.self) { n in Text(verbatim: "\(row.id) \(n)").frame(height: 44) } }
                                .transition(.opacity)
                        }
                        Color.clear.frame(height: 0).id(row.id + " end")
                    }
                    .transition(.opacity)
                }
                Color.clear.frame(height: glue.room)
            }
        }
        .scrollPosition($glue.position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(glue.top ? .top : .bottom, for: .sizeChanges)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Box.self) { Box($0) } action: { old, new in
            Trace.add("geometry h \(Int(new.height)) top \(Int(new.top)) gap \(Int(new.gap))")
            glue.heard(old, new)
        }
        .onScrollPhaseChange { _, next in Trace.add("phase \(next)") }
        .onChange(of: glue.position) { _, now in
            var words = "position"
            if now.edge != nil { words += " edge" }
            if let y = now.y { words += " y \(Int(y))" }
            if now.viewID != nil { words += " id" }
            Trace.add(words)
        }
        .animation(move, value: glue.changes)
        .safeAreaBar(edge: .top, spacing: 0) { Color.gray.opacity(0.3).frame(height: 56) }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Color.black.frame(height: glue.bar ? 260 : 72).background(Marker(id: "bar"))
                .clipShape(RoundedRectangle(cornerRadius: 28)).padding(.horizontal, 14)
        }
    }
}
