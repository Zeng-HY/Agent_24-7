import SwiftUI
import UIKit

// The first page and the conversation page with plain rows instead of what they show: the same stack, bars, anchors and animations.
// Each button does one thing that moves the page and then writes down where the watched rows really stood, frame by frame.

@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup {
            switch UserDefaults.standard.string(forKey: "page") {
            case "chat": ChatPage()
            case "talk": TalkPage()
            case "dark": DarkStart()
            case "final": FinalPage()
            case "glue": GluePage()
            case "menu": MenuPage()
            default: HomePage()
            }
        }
    }
}

let move = Animation.spring(response: 0.38, dampingFraction: 0.86)
let grow = Animation.spring(response: 0.32, dampingFraction: 0.88)

// MARK: Where a row stands on the screen

struct Marker: UIViewRepresentable {
    let id: String
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        Markers.all[id] = Weak(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { Markers.all[id] = Weak(view) }
}

final class Weak {
    weak var view: UIView?
    init(_ view: UIView) { self.view = view }
}

enum Markers {
    static var all: [String: Weak] = [:]
    static func y(_ id: String) -> CGFloat? {
        guard let view = all[id]?.view, let window = view.window else { return nil }
        let own = view.layer.presentation() ?? view.layer
        let whole = window.layer.presentation() ?? window.layer
        return own.convert(CGPoint.zero, to: whole).y
    }
}

final class Sampler: NSObject {
    private var link: CADisplayLink?
    private var ids: [String] = []
    private var start = CACurrentMediaTime()
    private var seen: [String: [(CFTimeInterval, CGFloat)]] = [:]
    private static let moments: [Double] = [0, 17, 34, 50, 67, 100, 133, 167, 200, 250, 300, 400, 600, 1200]

    func begin(_ ids: [String]) {
        link?.invalidate()
        self.ids = ids
        seen = [:]
        start = CACurrentMediaTime()
        tick()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        let now = (CACurrentMediaTime() - start) * 1000
        for id in ids { if let y = Markers.y(id) { seen[id, default: []].append((now, y)) } }
    }

    /// Where each row stood at those moments, and how far it ever went.
    func end() -> String {
        link?.invalidate()
        link = nil
        return ids.map { id in
            guard let all = seen[id], !all.isEmpty else { return "\(id) gone" }
            let path = Self.moments.map { at in String(Int((all.last { $0.0 <= at + 1 } ?? all[0]).1.rounded())) }.joined(separator: " ")
            let ys = all.map(\.1)
            return "\(id): \(path) [\(Int(ys.min()!.rounded()))..\(Int(ys.max()!.rounded()))]"
        }.joined(separator: "  ")
    }
}

// MARK: The first page

nonisolated struct Box: Equatable {
    var y: CGFloat = 0, height: CGFloat = 0, inset: CGFloat = 0, gap: CGFloat = 0, top: CGFloat = 0, end: CGFloat = 0
    init() {}
    init(_ g: ScrollGeometry) {
        y = g.contentOffset.y
        height = g.contentSize.height
        inset = g.contentInsets.bottom
        gap = height - g.visibleRect.maxY + inset
        top = g.visibleRect.minY + g.contentInsets.top
        end = g.visibleRect.maxY - g.contentInsets.bottom
    }
}

@Observable
final class Bench {
    /// 0: as the app has it: the lower end keeps its place at the lower end. 1 and 2: the upper place is kept always; when the end has moved
    /// away, the list goes after it, 1 by its edge, 2 by numbers. 3: at the lower end it sticks to the bar, but while rows change places the
    /// upper place is kept and the list goes after its end, as in 1. 4 and 5: at the lower end it always sticks to the bar, unless a finger is
    /// on it or something was unfolded; what rows do is animated together with the place of the list, 4 by an animation around the whole
    /// scroll view, 5 by a change made inside withAnimation.
    let way = UserDefaults.standard.integer(forKey: "way")
    var rows = (0..<(UserDefaults.standard.object(forKey: "rows") == nil ? 24 : UserDefaults.standard.integer(forKey: "rows"))).map { "r\($0)" }
    /// Ways 4 and 5: a finger moves the list, or it still glides on.
    var finger = false
    /// Way 3: rows are changing places right now.
    var moving = false
    var open: [String: Int] = [:]
    var staysTop = false
    var scrolledAway = false
    var ask = false
    var capsules = UserDefaults.standard.object(forKey: "capsules") == nil ? 2 : UserDefaults.standard.integer(forKey: "capsules")
    let edge = CGFloat(UserDefaults.standard.integer(forKey: "edge"))
    /// Goes up with every change that shall be animated; rows that come at the old end do not count.
    var changes = 0
    /// This change only added rows at the old end.
    var older = false
    var note = "0"
    var position = ScrollPosition(idType: String.self, edge: .bottom)
    @ObservationIgnored var count = 0
    @ObservationIgnored var last = ""
    @ObservationIgnored var lift: CGFloat?
    @ObservationIgnored var frames: [String: CGRect] = [:]
    @ObservationIgnored var box = Box()
    @ObservationIgnored var phase: ScrollPhase = .idle
    @ObservationIgnored let sampler = Sampler()

    var anchor: UnitPoint {
        if way == 0 { return scrolledAway || staysTop ? .top : .bottom }
        if way == 3 { return !older && (scrolledAway || staysTop || moving) ? .top : .bottom }
        if way >= 4 { return scrolledAway || staysTop || finger ? .top : .bottom }
        return older ? .bottom : .top
    }

    /// Rows come, go or change places.
    func shift(_ change: () -> Void) { if way == 5 { withAnimation(move) { change() } } else { change() } }

    var facts: String { "gap \(Int(box.gap)) y \(Int(box.y)) h \(Int(box.height))" }

    func act(_ name: String, _ watch: [String], _ change: () -> Void) {
        let before = facts
        sampler.begin(watch)
        change()
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            count += 1
            note = "\(count)|\(name)|\(before) -> \(facts)|\(sampler.end())"
            moving = false
            older = false
        }
    }

    /// The row, its neighbours, and the outermost ones on the screen.
    func near(_ id: String) -> [String] {
        let shown = shown
        guard let at = rows.firstIndex(of: id) else { return [id] }
        var out: [String] = []
        for one in [shown.first, at > 0 ? rows[at - 1] : nil, id, at + 1 < rows.count ? rows[at + 1] : nil, shown.last] {
            if let one, !out.contains(one) { out.append(one) }
        }
        return out
    }

    /// Rows that stand whole between the bars, from the top.
    var shown: [String] { rows.filter { id in frames[id].map { $0.minY >= box.top - 1 && $0.maxY <= box.end + 1 } ?? false } }

    func unfold(_ name: String, _ id: String, _ lines: Int) {
        let frame = frames[id] ?? .zero, tall = CGFloat(lines) * 44
        let below = box.end - frame.maxY, above = frame.minY - box.top
        last = id
        older = false
        act("\(name) \(id) tall \(Int(tall)) below \(Int(below)) above \(Int(above))", near(id)) {
            if way == 0 {
                withAnimation(move) {
                    staysTop = tall <= below || tall > above
                    open[id] = lines
                    if tall > below && tall > above { position.scrollTo(id: id, anchor: .top) }
                }
            } else {
                moving = true
                // Just as far as it needs to be seen whole, and never with its name off the screen.
                lift = min(max(0, tall - below), max(0, above))
                staysTop = true
                withAnimation(move) { open[id] = lines }
            }
        }
    }

    func fold() {
        let id = last, tall = CGFloat(open[id] ?? 0) * 44
        older = false
        act("fold \(id)", near(id)) {
            if way == 0 {
                withAnimation(move) {
                    staysTop = box.gap >= 8
                    open[id] = nil
                }
            } else {
                let drop = max(0, tall - max(0, box.gap))
                lift = 0
                moving = true
                staysTop = box.gap - tall >= 8
                withAnimation(move) {
                    open[id] = nil
                    if way == 2, drop > 0 { position.scrollTo(y: box.top - drop) }
                }
            }
        }
    }

    func question() {
        older = false
        act(ask ? "question goes" : "question comes", near(middle(0.3))) {
            let drop = max(0, 188 - max(0, box.gap))
            withAnimation(grow) {
                if way == 2, ask, drop > 0 { position.scrollTo(y: box.top - drop) }
                ask.toggle()
            }
        }
    }

    /// The question opens while the list stands further up: back to the lower end with it.
    func home() {
        older = false
        act("home with the question", near(middle(0.3))) {
            withAnimation(grow) {
                ask = true
                scrolledAway = false
                staysTop = false
                if way == 0 || way == 4 { position.scrollTo(edge: .bottom) }
            }
            // As it is when the bar opens the question by itself, and the list only hears of it.
            if way == 5 { DispatchQueue.main.async { withAnimation(move) { self.position.scrollTo(edge: .bottom) } } }
        }
    }

    func middle(_ part: Double) -> String {
        let shown = shown
        return shown.isEmpty ? "" : shown[min(shown.count - 1, Int(Double(shown.count) * part))]
    }

    func scrolled(_ old: Box, _ new: Box) {
        box = new
        if old.gap >= 8 && new.gap < 8 { staysTop = false }
        if moving, old.height != new.height { moving = false }
        if way >= 4 {
            if lift != nil, old.height != new.height { follow(new) }
        }
        guard phase == .interacting || phase == .decelerating else {
            if way > 0, way < 4, old.height != new.height || old.inset != new.inset { follow(new) }
            return
        }
        guard old.inset == new.inset, old.height == new.height else { return }
        if new.y < old.y && new.gap > 36 { scrolledAway = true }
        if new.y > old.y && new.gap < 8 { scrolledAway = false }
    }

    /// The finger is gone and the list lies still.
    func landed() {
        guard way >= 4, !scrolledAway, !staysTop, box.gap > 1 else { return }
        withAnimation(move) { position.scrollTo(edge: .bottom) }
    }

    /// The list knows its new size now.
    private func follow(_ new: Box) {
        if let lift {
            self.lift = nil
            if lift > 0 { withAnimation(move) { position.scrollTo(y: new.top + lift) } }
            if new.gap - lift < 8 { staysTop = false }
            return
        }
        guard !scrolledAway, !staysTop, new.gap > 1 else { return }
        withAnimation(move) {
            if way == 1 { position.scrollTo(edge: .bottom) } else { position.scrollTo(y: new.top + new.gap) }
        }
    }
}

/// The animation of the rows, on the rows or around the scroll view.
struct RowsMove: ViewModifier {
    let on: Bool
    let value: Int

    func body(content: Content) -> some View {
        if on { content.animation(move, value: value) } else { content }
    }
}

struct HomePage: View {
    @State private var bench = Bench()

    var body: some View {
        list
            .safeAreaBar(edge: .bottom, spacing: 0) {
                Color.black.frame(height: bench.ask ? 260 : 72).clipShape(RoundedRectangle(cornerRadius: 28)).padding(.horizontal, 14)
            }
            .overlay(alignment: .bottom) { buttons }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(bench.rows, id: \.self) { id in
                    ProbeRow(bench: bench, id: id).transition(.opacity)
                }
            }
            .scrollTargetLayout()
            .modifier(RowsMove(on: bench.way < 4, value: bench.way == 0 ? bench.rows.count * 1000 + bench.changes : bench.changes))
            .coordinateSpace(.named("papers"))
            .padding(.horizontal, 6)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($bench.position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(bench.anchor, for: .sizeChanges)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: Box.self) { Box($0) } action: { old, new in bench.scrolled(old, new) }
        .onScrollPhaseChange { _, next in
            bench.phase = next
            guard bench.way >= 4 else { return }
            let finger = next == .tracking || next == .interacting || next == .decelerating
            if bench.finger != finger { bench.finger = finger }
            if next == .idle { bench.landed() }
        }
        .modifier(RowsMove(on: bench.way == 4, value: bench.changes))
        .accessibilityIdentifier("list")
        .safeAreaBar(edge: .top, spacing: 0) {
            Color.gray.opacity(bench.capsules == 0 ? 0 : 0.3).frame(height: max(bench.edge, CGFloat(bench.capsules) * 56))
        }
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            Text(verbatim: bench.note).font(.system(size: 6)).foregroundStyle(Color.white).lineLimit(2).accessibilityIdentifier("note")
            HStack(spacing: 2) {
                button("fit") { bench.unfold("fit", bench.middle(0.5), 3) }
                button("nofit") { bench.unfold("nofit", bench.shown.last ?? "", 3) }
                button("half") { bench.unfold("half", bench.shown.dropLast().last ?? "", 3) }
                button("neither") { bench.unfold("neither", bench.middle(0.5), 14) }
                button("fold") { bench.fold() }
                button("older") {
                    bench.act("older rows", bench.near(bench.middle(0.5))) {
                        bench.older = true
                        bench.rows.insert(contentsOf: (0..<10).map { "o\($0)" }, at: 0)
                    }
                }
                button("gone") {
                    let id = bench.middle(0.5)
                    bench.act("gone \(id)", bench.near(id)) {
                        bench.older = false
                        bench.moving = true
                        let drop = max(0, 68 - max(0, bench.box.gap))
                        if bench.way == 2, drop > 0 { withAnimation(move) { bench.position.scrollTo(y: bench.box.top - drop) } }
                        bench.shift {
                            bench.changes += 1
                            bench.rows.removeAll { $0 == id }
                        }
                    }
                }
                button("above") {
                    bench.act("a row above the glass goes", bench.near(bench.middle(0.5))) {
                        bench.older = true
                        if bench.way == 0 { bench.changes += 1 }
                        bench.rows.removeFirst()
                    }
                }
                button("both") {
                    bench.act("older rows and a new one", bench.near(bench.middle(0.5))) {
                        bench.older = true
                        bench.shift {
                            if bench.way >= 4 { bench.changes += 1 }
                            bench.rows.insert(contentsOf: (0..<10).map { "b\($0)" }, at: 0)
                            bench.rows.append("bn")
                        }
                    }
                }
                button("fill") {
                    bench.act("the first rows of all", ["r0", "r20", "r23"]) {
                        bench.older = true
                        bench.rows = (0..<24).map { "r\($0)" }
                    }
                }
                button("new") {
                    bench.act("a new row", bench.near(bench.shown.last ?? "")) {
                        bench.older = false
                        bench.moving = true
                        bench.shift {
                            bench.changes += 1
                            bench.rows.append("n\(bench.changes)")
                        }
                    }
                }
                button("swap") {
                    let id = bench.middle(0.5)
                    bench.act("swap \(id)", bench.near(id)) {
                        bench.older = false
                        bench.moving = true
                        bench.shift {
                            bench.changes += 1
                            bench.rows.removeAll { $0 == id }
                            bench.rows.append(id)
                        }
                    }
                }
                // Something is done: a capsule goes and a row comes, both at once.
                button("done") {
                    bench.act("done", bench.near(bench.shown.last ?? "")) {
                        bench.older = false
                        bench.moving = true
                        withAnimation(move) { bench.capsules = bench.capsules == 2 ? 1 : 2 }
                        bench.shift {
                            bench.changes += 1
                            bench.rows.append("d\(bench.changes)")
                        }
                    }
                }
                // The question comes while a finger is on the list.
                button("later") {
                    Task {
                        try? await Task.sleep(for: .seconds(2.2))
                        bench.question()
                    }
                }
                button("rest") { bench.act("nothing", bench.near(bench.middle(0.5))) {} }
                button("ask") { bench.question() }
                button("home") { bench.home() }
                button("cap") {
                    bench.act(bench.capsules == 2 ? "a capsule goes" : "a capsule comes", bench.near(bench.middle(0.6))) {
                        bench.older = false
                        withAnimation(move) { bench.capsules = bench.capsules == 2 ? 1 : 2 }
                    }
                }
            }
        }
    }

    private func button(_ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(verbatim: name).font(.system(size: 7)).frame(width: 26, height: 34).background(Color.yellow) }
            .accessibilityIdentifier("do." + name)
    }
}

struct ProbeRow: View {
    let bench: Bench
    let id: String

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: id)
                .frame(maxWidth: .infinity).frame(height: 68)
                .background(Marker(id: id))
                .background(Color(white: 0.93))
                .border(Color.gray.opacity(0.3))
            if let lines = bench.open[id] {
                VStack(spacing: 0) {
                    ForEach(0..<lines, id: \.self) { n in Text(verbatim: "\(id) \(n)").frame(maxWidth: .infinity).frame(height: 44) }
                }
                .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("papers")) } action: { bench.frames[id] = $0 }
    }
}

// MARK: The conversation page

@Observable
final class Talk {
    let way = UserDefaults.standard.integer(forKey: "way")
    var parts = 20
    var words = 4
    var held = false
    var following = true
    var note = "0"
    var strip = false
    var position = ScrollPosition(idType: String.self)
    @ObservationIgnored var count = 0
    @ObservationIgnored var box = Box()
    @ObservationIgnored let sampler = Sampler()
    var facts: String { "gap \(Int(box.gap)) y \(Int(box.y)) h \(Int(box.height)) edge \(position.edge == nil ? "-" : "bottom") user \(position.isPositionedByUser)" }

    func act(_ name: String, _ seconds: Double = 1.3, _ change: () -> Void) {
        let before = facts
        sampler.begin(["p17", "p18"])
        change()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            count += 1
            note = "\(count)|\(name)|\(before)|\(facts)|\(sampler.end())"
        }
    }

    func hold() {
        held = true
        if way == 1 { position = ScrollPosition(idType: String.self) }
        if way == 2 { position.scrollTo(y: box.y) }
    }

    func stream() {
        Task { for _ in 0..<6 { try? await Task.sleep(for: .milliseconds(150)); words += 3 } }
    }
}

struct ChatPage: View {
    @State private var talk = Talk()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<talk.parts, id: \.self) { n in
                    Text(verbatim: "p\(n) " + String(repeating: "some words that stand there ", count: n == talk.parts - 1 ? talk.words : 6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .background(alignment: .top) { Marker(id: "p\(n)").frame(height: 4) }
                        .id("p\(n)")
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollPosition($talk.position, anchor: .top)
        .defaultScrollAnchor(talk.following && !talk.held ? .bottom : .top, for: .sizeChanges)
        .onScrollGeometryChange(for: Box.self) { Box($0) } action: { _, new in talk.box = new }
        .onAppear { talk.position.scrollTo(edge: .bottom) }
        .accessibilityIdentifier("list")
        .safeAreaBar(edge: .top, spacing: 0) { Color.gray.opacity(0.3).frame(height: 60) }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if talk.strip { Color.orange.frame(height: 90) }
                Color.black.frame(height: 72)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    button("free") { talk.act("free") { talk.stream() } }
                    button("held") { talk.act("held") { talk.hold(); talk.stream() } }
                    button("part") { talk.act("part") { talk.parts += 1 } }
                    button("strip") { talk.act("strip") { withAnimation(grow) { talk.strip.toggle() } } }
                    button("release") { talk.act("release") { talk.held = false; talk.position.scrollTo(edge: .bottom) } }
                }
                Text(verbatim: talk.note).font(.system(size: 6)).lineLimit(3).accessibilityIdentifier("note")
            }
            .background(Color.white)
        }
    }

    private func button(_ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(verbatim: name).font(.system(size: 9)).frame(width: 50, height: 34).background(Color.yellow) }
            .accessibilityIdentifier("do." + name)
    }
}

// MARK: A black page over a light one, and the clock above it

extension EnvironmentValues { @Entry var night: Binding<Bool> = .constant(false) }

struct DarkStart: View {
    @State private var path: [Int] = []
    /// Way 8: the window itself turns dark with the page.
    @State private var night = false

    var body: some View {
        let root = UserDefaults.standard.string(forKey: "root")
        NavigationStack(path: $path) {
            List(0..<30, id: \.self) { n in Text(verbatim: "light \(n)") }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Int.self) { _ in DarkPage() }
        }
        .environment(\.night, $night)
        .preferredColorScheme(night ? .dark : root == "light" ? .light : nil)
        .task {
            try? await Task.sleep(for: .seconds(0.8))
            path = [1]
        }
    }
}

struct DarkPage: View {
    private let way = UserDefaults.standard.integer(forKey: "way")
    @State private var dark = true
    @Environment(\.night) private var night

    var body: some View {
        let page = ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<40, id: \.self) { n in Text(verbatim: "p\(n) some words that stand there").foregroundStyle(Color.primary) }
            }
            .frame(maxWidth: .infinity)
        }
        .background(dark ? Color.black : Color.white)
        .safeAreaBar(edge: .top) { Text(verbatim: "").frame(height: 0) }
        .safeAreaBar(edge: .bottom) { Button { dark.toggle() } label: { Color.gray.frame(height: 60) }.accessibilityIdentifier("do.turn") }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar { ToolbarItem(placement: .principal) { Text(verbatim: "way \(way)") } }
        .environment(\.colorScheme, dark ? .dark : .light)
        switch way {
        case 1: page.toolbarBackgroundVisibility(dark ? .visible : .automatic, for: .navigationBar).toolbarColorScheme(dark ? .dark : nil, for: .navigationBar)
        case 2: page.toolbarBackground(dark ? Color.black : Color.white, for: .navigationBar).toolbarBackgroundVisibility(dark ? .visible : .automatic, for: .navigationBar)
                .toolbarColorScheme(dark ? .dark : nil, for: .navigationBar)
        case 3, 4, 5: page.toolbarColorScheme(dark ? .dark : nil, for: .navigationBar).background { BarStyle(dark: dark, way: way) }
        case 6: page.toolbarColorScheme(dark ? .dark : nil, for: .navigationBar).background { ClockWindow(dark: dark) }
        case 7: page.preferredColorScheme(dark ? .dark : nil)
        case 8: page.onChange(of: dark, initial: true) { night.wrappedValue = dark }.onDisappear { night.wrappedValue = false }
        default: page.toolbarColorScheme(dark ? .dark : nil, for: .navigationBar)
        }
    }
}

struct BarStyle: UIViewControllerRepresentable {
    let dark: Bool
    let way: Int

    func makeUIViewController(context: Context) -> Child { Child() }
    func updateUIViewController(_ child: Child, context: Context) { child.set(dark, way) }

    final class Child: UIViewController {
        private var dark = false, way = 0

        func set(_ dark: Bool, _ way: Int) {
            self.dark = dark
            self.way = way
            apply(dark)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply(dark)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            apply(false)
        }

        private func apply(_ on: Bool) {
            guard let nav = navigationController else { return }
            switch way {
            case 3: nav.navigationBar.barStyle = on ? .black : .default
            case 4: nav.navigationBar.overrideUserInterfaceStyle = on ? .dark : .unspecified
            default:
                var top: UIViewController = self
                while let next = top.parent, !(next is UINavigationController) { top = next }
                top.overrideUserInterfaceStyle = on ? .dark : .unspecified
            }
            nav.setNeedsStatusBarAppearanceUpdate()
        }
    }
}

struct ClockWindow: UIViewRepresentable {
    let dark: Bool

    func makeUIView(context: Context) -> Post { Post() }
    func updateUIView(_ view: Post, context: Context) { view.dark = dark; view.apply() }

    final class Clock: UIViewController {
        var light = false { didSet { setNeedsStatusBarAppearanceUpdate() } }
        override var preferredStatusBarStyle: UIStatusBarStyle { light ? .lightContent : .default }
    }

    final class Post: UIView {
        var dark = false
        private var cover: UIWindow?
        private let clock = Clock()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { cover?.isHidden = true; cover = nil } else { apply() }
        }

        func apply() {
            if cover == nil, let scene = window?.windowScene {
                let cover = UIWindow(windowScene: scene)
                cover.windowLevel = .normal + 1
                cover.isUserInteractionEnabled = false
                cover.backgroundColor = .clear
                clock.view.backgroundColor = .clear
                cover.rootViewController = clock
                cover.isHidden = false
                self.cover = cover
            }
            clock.light = dark
        }
    }
}
