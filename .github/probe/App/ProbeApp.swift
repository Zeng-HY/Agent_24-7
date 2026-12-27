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
            case "dark": DarkStart()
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
    private var seen: [String: [CGFloat]] = [:]

    func begin(_ ids: [String]) {
        link?.invalidate()
        self.ids = ids
        seen = [:]
        tick()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        for id in ids { if let y = Markers.y(id) { seen[id, default: []].append(y) } }
    }

    func end() -> String {
        link?.invalidate()
        link = nil
        return ids.map { id in
            guard let all = seen[id], let first = all.first, let last = all.last else { return "\(id) gone" }
            return "\(id) \(Int(first.rounded()))>\(Int(last.rounded())) [\(Int(all.min()!.rounded()))..\(Int(all.max()!.rounded()))]"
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
    /// 0: only the anchor changes; 1: the position is let go of first; 2: the position is set to where it is.
    let way = UserDefaults.standard.integer(forKey: "way")
    var rows = (0..<(UserDefaults.standard.integer(forKey: "rows") == 0 ? 24 : UserDefaults.standard.integer(forKey: "rows"))).map { "r\($0)" }
    var open: [String: Int] = [:]
    var staysTop = false
    var scrolledAway = false
    var ask = UserDefaults.standard.bool(forKey: "ask")
    var capsules = UserDefaults.standard.object(forKey: "capsules") == nil ? 2 : UserDefaults.standard.integer(forKey: "capsules")
    /// The least height of the bar at the top when no capsule stands in it.
    let edge = CGFloat(UserDefaults.standard.integer(forKey: "edge"))
    var all = false
    var note = "0"
    var position = ScrollPosition(idType: String.self, edge: .bottom)
    @ObservationIgnored var count = 0
    @ObservationIgnored var last = ""
    @ObservationIgnored var frames: [String: CGRect] = [:]
    @ObservationIgnored var box = Box()
    @ObservationIgnored var phase: ScrollPhase = .idle
    @ObservationIgnored let sampler = Sampler()

    var facts: String {
        "gap \(Int(box.gap)) y \(Int(box.y)) h \(Int(box.height)) edge \(position.edge == nil ? "-" : "bottom") user \(position.isPositionedByUser) away \(scrolledAway) stays \(staysTop)"
    }

    func act(_ name: String, _ watch: [String], _ change: () -> Void) {
        let before = facts
        sampler.begin(watch)
        change()
        Task {
            try? await Task.sleep(for: .seconds(1.3))
            count += 1
            note = "\(count)|\(name)|\(before)|\(facts)|\(sampler.end())"
        }
    }

    func near(_ id: String) -> [String] {
        guard let at = rows.firstIndex(of: id) else { return [id] }
        return [at > 0 ? rows[at - 1] : nil, id, at + 1 < rows.count ? rows[at + 1] : nil].compactMap { $0 }
    }

    /// Rows that stand whole between the bars, from the top.
    var shown: [String] { rows.filter { id in frames[id].map { $0.minY >= box.top - 1 && $0.maxY <= box.end + 1 } ?? false } }

    func unfold(_ name: String, _ id: String, _ lines: Int) {
        let frame = frames[id] ?? .zero, tall = CGFloat(lines) * 44
        let below = box.end - frame.maxY, above = frame.minY - box.top
        let stays = tall <= below || tall > above
        last = id
        act("\(name) \(id) tall \(Int(tall)) below \(Int(below)) above \(Int(above))", near(id)) {
            withAnimation(move) {
                staysTop = stays
                if stays { hold() }
                open[id] = lines
                if tall > below && tall > above { position.scrollTo(id: id, anchor: .top) }
            }
        }
    }

    /// The position no longer says "at the lower end".
    func hold() {
        if way == 1 { position = ScrollPosition(idType: String.self) }
        if way == 2 { position.scrollTo(y: box.y) }
    }

    func fold() {
        let id = last
        act("fold \(id)", near(id)) {
            withAnimation(move) {
                staysTop = box.gap >= 8
                if staysTop { hold() }
                open[id] = nil
            }
        }
    }

    func scrolled(_ old: Box, _ new: Box) {
        box = new
        if old.gap >= 8 && new.gap < 8 { staysTop = false }
        guard phase == .interacting || phase == .decelerating else { return }
        guard old.inset == new.inset, old.height == new.height else { return }
        if new.y < old.y && new.gap > 36 { scrolledAway = true }
        if new.y > old.y && new.gap < 8 { scrolledAway = false }
    }
}

struct HomePage: View {
    @State private var bench = Bench()

    var body: some View {
        ZStack {
            if bench.all { Color.gray.ignoresSafeArea().transition(.opacity) } else { list.transition(.opacity) }
        }
        .animation(move, value: bench.all)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Color.black.frame(height: bench.ask ? 260 : 72).clipShape(RoundedRectangle(cornerRadius: 28)).padding(.horizontal, 14)
        }
        .overlay(alignment: .top) { buttons }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(bench.rows, id: \.self) { id in
                    ProbeRow(bench: bench, id: id).transition(.opacity)
                }
            }
            .scrollTargetLayout()
            .animation(move, value: bench.rows)
            .coordinateSpace(.named("papers"))
            .padding(.horizontal, 6)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($bench.position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(bench.scrolledAway || bench.staysTop ? .top : .bottom, for: .sizeChanges)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: Box.self) { Box($0) } action: { old, new in bench.scrolled(old, new) }
        .onScrollPhaseChange { _, next in bench.phase = next }
        .accessibilityIdentifier("list")
        .safeAreaBar(edge: .top, spacing: 0) {
            Color.gray.opacity(bench.capsules == 0 ? 0 : 0.3).frame(height: max(bench.edge, CGFloat(bench.capsules) * 56))
        }
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                button("fit") { bench.unfold("fit", middle(0.5), 3) }
                button("nofit") { bench.unfold("nofit", bench.shown.last ?? "", 3) }
                button("neither") { bench.unfold("neither", middle(0.5), 14) }
                button("fold") { bench.fold() }
                button("older") { bench.act("older", bench.near(middle(0.5))) { bench.rows.insert(contentsOf: (0..<10).map { "o\($0)" }, at: 0) } }
                button("swap") {
                    let id = bench.rows[bench.rows.count - 9]
                    bench.act("swap \(id)", bench.near(middle(0.8))) { bench.rows.removeAll { $0 == id }; bench.rows.append(id) }
                }
                button("ask") { bench.act("ask", bench.near(middle(0.3))) { withAnimation(grow) { bench.ask.toggle() } } }
                button("askend") {
                    bench.act("askend", bench.near(middle(0.3))) {
                        withAnimation(grow) { bench.ask.toggle(); bench.scrolledAway = false; bench.position.scrollTo(edge: .bottom) }
                    }
                }
                button("cap") { bench.act("cap", bench.near(middle(0.6))) { withAnimation(move) { bench.capsules = bench.capsules == 2 ? 1 : 2 } } }
                button("all") { bench.act("all", ["r12", bench.rows.last ?? ""]) { withAnimation(grow) { bench.all.toggle() } } }
            }
            Text(verbatim: bench.note).font(.system(size: 6)).lineLimit(3).accessibilityIdentifier("note")
        }
        .background(Color.white)
    }

    private func middle(_ part: Double) -> String {
        let shown = bench.shown
        return shown.isEmpty ? "" : shown[min(shown.count - 1, Int(Double(shown.count) * part))]
    }

    private func button(_ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(verbatim: name).font(.system(size: 9)).frame(width: 40, height: 34).background(Color.yellow) }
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

struct DarkStart: View {
    @State private var path: [Int] = []

    var body: some View {
        NavigationStack(path: $path) {
            List(0..<30, id: \.self) { n in Text(verbatim: "light \(n)") }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Int.self) { _ in DarkPage() }
        }
        .task {
            try? await Task.sleep(for: .seconds(0.8))
            path = [1]
        }
    }
}

struct DarkPage: View {
    private let way = UserDefaults.standard.integer(forKey: "way")
    @State private var dark = true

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
