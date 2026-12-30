import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/*
 * The panel of a new conversation on a phone. The main page's input box grows upwards and becomes the panel, and the panel goes back into
 * the box. The system's sheet has a motion of that kind too, but it draws the box together to a ball first, and a keyboard that came during
 * it left the panel a whole keyboard too high or too low (12-29). So here the panel is drawn and moved by the app itself, in a page over the
 * pages that shows nothing of its own. On an iPad it stays the system's sheet.
 */

/// What the panel and its contents tell each other. There is none in the system's sheet.
@Observable
final class PanelStand {
    /// It has come to rest. A page or a menu over it cannot open before.
    fileprivate(set) var stands = false
    /// It is on its way out: nothing in it asks for the keyboard any more.
    fileprivate(set) var leaves = false
    /// Something in it is not to be pulled away: an open card, files on their way.
    var locked = false
    /// Puts away the card that lies open in it. A tap beside the panel does that first.
    @ObservationIgnored var shut: (() -> Void)?
    /// How tall its three parts are: files that have arrived, the rows, the foot.
    var strip: CGFloat = 0
    private(set) var rows: CGFloat = 0
    var foot: CGFloat = 0
    /// When another assistant was tapped in it.
    @ObservationIgnored private var turned: ContinuousClock.Instant?

    func turns() { turned = .now }

    /// Its rows are [tall] now. With the words in it the panel grows in the same moment, or they would be pushed down first; to the rows of
    /// another assistant it goes, unless motions are to be [still].
    func take(rows tall: CGFloat, still: Bool) {
        let goes = stands && !still && turned.map { ContinuousClock.now - $0 < .seconds(1) } == true
        if goes { withAnimation(Gilt.motion) { rows = tall } } else { rows = tall }
    }
}

/// Over the pages as long as the workspace holds the draft of a new conversation open.
struct NewPanelHost: ViewModifier {
    let model: AppModel
    @Binding var shown: Bool
    @Environment(Chrome.self) private var chrome
    @State private var covered = false

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            content
                .fullScreenCover(isPresented: $covered, onDismiss: {
                    // Not put away by this app: then the draft must not count as open, or no tap would open it again.
                    if !covered, shown { shown = false }
                }) {
                    GrownPanel(model: model, shown: $shown) { cover(false) }
                        .presentationBackground(.clear)
                }
                .onChange(of: shown, initial: true) { if shown { cover(true) } }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { PanelAnchor.hear($0) }
                .onAppear {
                    // The main page stands there at once, and the conversation fades over it. It used to slide away under the panel, and
                    // SwiftUI then missed the keyboard: half of the panel stood behind the keys (12-30).
                    model.leavePage = { [chrome] change in
                        // A list on its way off the page is motion enough.
                        if !chrome.overPage { LastPicture.fade() }
                        Self.quietly(change)
                    }
                }
        } else {
            content.sheet(isPresented: $shown) {
                NewChatSheet(model: model)
                    .safeAreaInset(edge: .top, spacing: 0) { IncomingStrip(model: model, place: .new) }
            }
        }
    }

    /// The only motion is the panel's own.
    private func cover(_ on: Bool) { Self.quietly { covered = on } }

    private static func quietly(_ change: () -> Void) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet, change)
    }
}

/// All that a window shows until now, as a picture that fades over what comes. The keyboard lies in a window of its own and moves by itself.
private enum LastPicture {
    static func fade(in one: UIWindow? = nil) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = one ?? scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              let picture = window.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = window.bounds
        picture.isUserInteractionEnabled = false
        window.addSubview(picture)
        Task {
            // The page under it is only being built now. A motion that began before that would be half over when it is first seen.
            try? await Task.sleep(for: .milliseconds(34))
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { picture.alpha = 0 } completion: { _ in
                picture.removeFromSuperview()
            }
        }
    }
}

private struct GrownPanel: View {
    let model: AppModel
    @Binding var shown: Bool
    /// Nothing of it is to be seen any more.
    let gone: () -> Void

    @Environment(Chrome.self) private var chrome
    @Environment(\.newLook) private var newLook
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var stand = PanelStand()
    @State private var anchor = PanelAnchor()
    /// The box it comes out of or goes back into. Nil: it comes up from below the screen.
    @State private var box: CGRect?
    /// 0: there; 1: in its place.
    @State private var part: CGFloat = 0
    /// How far a finger holds it down.
    @State private var down: CGFloat = 0
    /// The height of a keyboard SwiftUI has not told the panel of. 0: it has, or there is none.
    @State private var missed: CGFloat = 0
    @State private var dim = 0.0
    @State private var paper = 0.0
    @State private var words = 0.0
    /// Counts the ways in and out: what one of them meant to do at its end is not wanted any more once the next has begun.
    @State private var turn = 0

    var body: some View {
        GeometryReader { free in
            // Where the status bar ends and where the keyboard or the home indicator begins.
            let safe = free.frame(in: .global)
            GeometryReader { all in
                let window = all.frame(in: .global)
                let under = anchor.under(window.maxY - safe.maxY, missed: missed)
                let place = anchor.place(PanelPlace(window.size, top: safe.minY - window.minY, under: under, needs: needs), stays: stand.leaves)
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(.black)
                        .opacity((scheme == .dark ? 0.27 : 0.19) * dim)
                        .contentShape(Rectangle())
                        .onTapGesture { if let shut = stand.shut { shut() } else { leave() } }
                        .accessibilityHidden(true)
                    PanelRest(place: place, window: window.size, box: box?.offsetBy(dx: -window.minX, dy: -window.minY), part: part,
                              down: down, paper: paper, words: words, panel: panel)
                }
            }
            .ignoresSafeArea()
        }
        .background { PanelAnchorView(anchor: anchor) }
        .environment(stand)
        .onAppear(perform: prepare)
        .task {
            // One frame with everything in its place, still unseen: to lay it out takes longest, and that would swallow the beginning.
            try? await Task.sleep(for: .milliseconds(16))
            come()
        }
        .onChange(of: shown) {
            if shown { come() } else { vanish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            PanelAnchor.hear(note)
            // What it has missed it may go on missing.
            if missed > 0 { withAnimation(Self.keys) { missed = anchor.said } }
            compare()
        }
        .onDisappear {
            chrome.newMoves = false
            anchor.comparing?.cancel()
        }
    }

    /// The panel goes up and down with the keyboard by what SwiftUI says of it. When SwiftUI misses one, half of the panel stands behind the
    /// keys. So a moment after each change it is compared with what the system said last. That alone may be out of date: somebody has to be
    /// writing in the panel, too.
    private func compare() {
        anchor.comparing?.cancel()
        anchor.comparing = Task {
            for wait in [50, 150, 300, 500, 1000] {
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                // A page over the panel has a keyboard of its own.
                guard !anchor.covered else { continue }
                let keys = anchor.writes ? anchor.said : 0
                let late = anchor.told < keys - 20 ? keys : 0
                #if DEBUG
                anchor.write(late)
                #endif
                if late != missed { withAnimation(Self.keys) { missed = late } }
            }
        }
    }

    /// The keyboard's own motion.
    private static let keys = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)

    private var needs: CGFloat { stand.strip + stand.rows + stand.foot }

    private var panel: some View {
        NewChatSheet(model: model)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) { IncomingStrip(model: model, place: .new) }
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stand.strip = $0 }
            }
            .overlay(alignment: .top) { grabber }
            // The second tap of a finger that meant the box does not reach what has just come up under it.
            .overlay { if !stand.stands { Color.clear.contentShape(Rectangle()) } }
            .contentShape(Rectangle())
            .gesture(PanelPull(begins: { stand.stands && !stand.locked }, change: { if !stand.leaves { down = max(0, $0) } },
                               finish: { far, speed, broken in
                guard !stand.leaves else { return }
                // A question or a file can come while the finger is still down: then it goes back up.
                let gone = !broken && stand.stands && !stand.locked && (far > 110 || (speed > 900 && far > 12))
                if gone { leave() } else { withAnimation(Gilt.motion) { down = 0 } }
            }))
            .accessibilityAction(.escape) { leave() }
    }

    private var grabber: some View {
        Button { leave() } label: {
            Capsule().fill(Color(uiColor: .tertiaryLabel))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .frame(width: 96, height: 24, alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("关闭"))
        .accessibilityIdentifier("new.close")
    }

    // MARK: In and out

    /// The main page lies under it with its box in sight.
    private var onPage: CGRect? { newLook && model.screen == .chats && !chrome.drawer ? chrome.box : nil }

    private func prepare() {
        chrome.newMoves = true
        if still {
            part = 1
        } else if chrome.newFromBox, let place = onPage {
            box = place
        } else {
            (paper, words) = (1, 1)
        }
        chrome.newFromBox = false
    }

    private func come() {
        guard shown else { return vanish() }
        begin(out: false)
        anchor.hidden = false
        let mine = turn
        withAnimation(.linear(duration: still ? 0.15 : 0.3)) { dim = 1 }
        withAnimation(.linear(duration: still ? 0.15 : 0.08)) { paper = 1 }
        withAnimation(still ? .linear(duration: 0.15) : .linear(duration: 0.18).delay(0.09)) { words = 1 }
        withAnimation(still ? .linear(duration: 0.15) : .goldEase(0.36), completionCriteria: .logicallyComplete) {
            part = 1
            down = 0
        } completion: {
            guard turn == mine else { return }
            chrome.newMoves = false
            stand.stands = true
            compare()
        }
    }

    /// Put away by hand: back into the box, or down when there is none. The workspace hears of it at the end, so that nothing changes on
    /// the way and nothing else has to be worked out meanwhile.
    private func leave() {
        guard shown, stand.stands, !stand.locked else { return }
        begin(out: true)
        dismissHomeKeyboard()
        let mine = turn
        if still {
            withAnimation(.linear(duration: 0.15)) { (paper, words) = (0, 0) }
        } else {
            box = onPage
            withAnimation(.goldEase(0.3)) { part = 0 }
            if box != nil {
                withAnimation(.linear(duration: 0.1)) { words = 0 }
                withAnimation(.linear(duration: 0.08).delay(0.22)) { paper = 0 }
            }
        }
        withAnimation(.linear(duration: still ? 0.15 : 0.3), completionCriteria: .logicallyComplete) { dim = 0 } completion: {
            guard turn == mine else { return }
            if shown { shown = false }
            end()
        }
    }

    /// The workspace has closed it: the message is on its way, or something else takes its place. Its words and files are taken out of it in
    /// the same moment, and the page under it is another one already. So the panel itself goes at once, and what the screen showed a moment
    /// ago fades over the new page.
    private func vanish() {
        guard !stand.leaves else { return }
        begin(out: true)
        LastPicture.fade(in: anchor.view?.window)
        anchor.hidden = true
        dismissHomeKeyboard()
        gone()
    }

    private func begin(out: Bool) {
        turn += 1
        chrome.newMoves = true
        stand.stands = false
        stand.leaves = out
    }

    private func end() {
        chrome.newMoves = false
        gone()
    }
}

/// The panel's place in the window, for what only UIKit can do.
private final class PanelAnchor {
    weak var view: UIView?
    var comparing: Task<Void, Never>?
    /// What SwiftUI says the keyboard or the home indicator takes from below.
    private(set) var told: CGFloat = 0
    /// Where the keyboard comes to rest on the screen, as the system said last. It may have come before the panel did.
    private static var end = CGRect.zero
    private var last: PanelPlace?
    #if DEBUG
    private var written = ""

    /// For the walks: whether SwiftUI and the system agree.
    func write(_ late: CGFloat) {
        let line = "KEYS SwiftUI \(Int(told)), said \(Int(said)), \(writes ? "somebody" : "nobody") writes, made up \(Int(late))"
        if line != written { Stalls.note(line) }
        written = line
    }
    #endif

    /// How much of the window stays free under the panel's rows.
    func under(_ told: CGFloat, missed: CGFloat) -> CGFloat {
        self.told = told
        #if DEBUG
        if LaunchOptions.deafPanel { self.told = min(told, view?.window?.safeAreaInsets.bottom ?? 0) }
        #endif
        return max(self.told, missed)
    }

    static func hear(_ note: Notification) {
        end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .zero
    }

    /// How much of the window the keyboard takes from below by what the system has said.
    var said: CGFloat {
        guard Self.end.height > 0, let window = view?.window, let screen = window.windowScene?.screen else { return 0 }
        return max(0, window.bounds.maxY - window.convert(Self.end, from: screen.coordinateSpace).minY)
    }

    /// The words of the panel have the keyboard.
    var writes: Bool { page?.view.hasKeyboard == true }

    /// The page over the pages that the panel lies in.
    private var page: UIViewController? {
        var one: UIResponder? = view
        while let next = one?.next, !(one is UIViewController) { one = next }
        return one as? UIViewController
    }

    /// Something lies over the panel: a page of the system, a menu, a question.
    var covered: Bool { page?.presentedViewController != nil }

    /// Where the panel rests. On its way out it [stays] what it was: the keyboard goes at the same time, and would take it along.
    func place(_ now: PanelPlace, stays: Bool) -> PanelPlace {
        if let last, stays { return last }
        last = now
        return now
    }

    /// Nothing of the page over the pages is to be seen: the system lets it slide down over the next page, veil and all, even when it is
    /// asked to take it away at once (12-30).
    var hidden = false {
        didSet { page?.view.alpha = hidden ? 0 : 1 }
    }
}

private extension UIView {
    /// Itself or something in it is what is being written in.
    var hasKeyboard: Bool { isFirstResponder || subviews.contains { $0.hasKeyboard } }
}

private struct PanelAnchorView: UIViewRepresentable {
    let anchor: PanelAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Where the panel stands at rest, in points of the window: its upper and lower edge and its width, and how much of its foot stays free for
/// the home indicator or for the keyboard, which lies over the paper.
private nonisolated struct PanelPlace: VectorArithmetic {
    private var all = SIMD8<Double>()

    var top: CGFloat { all[0] }
    var bottom: CGFloat { all[1] }
    var width: CGFloat { all[2] }
    var inset: CGFloat { all[3] }
    var keyboard: CGFloat { all[4] }

    /// [top]: where the window's free part begins. [under]: what the keyboard or the home indicator takes from below. [needs]: the height of
    /// what stands in the panel.
    init(_ window: CGSize, top free: CGFloat, under: CGFloat, needs: CGFloat) {
        let under = max(0, under), keyboard = under > 100 ? under : 0
        // With the keyboard the paper goes down to the edges of the screen; the keys lie on it.
        let edge: CGFloat = keyboard > 0 ? 0 : 8
        let bottom = window.height - edge, inset = max(0, under - edge)
        // The very first time the window may still have no size at all.
        let tall = max(0, min(max(499, needs.rounded(.up)) + inset, bottom - max(free, 8)))
        let width = keyboard > 0 && window.width - 16 <= Self.widest ? window.width : max(0, min(window.width - 16, Self.widest))
        all[0] = bottom - tall
        all[1] = bottom
        all[2] = width
        all[3] = inset
        all[4] = keyboard
    }

    private init(_ all: SIMD8<Double>) { self.all = all }

    static let widest: CGFloat = 560
    static var zero: PanelPlace { PanelPlace(SIMD8()) }
    static func + (a: PanelPlace, b: PanelPlace) -> PanelPlace { PanelPlace(a.all + b.all) }
    static func - (a: PanelPlace, b: PanelPlace) -> PanelPlace { PanelPlace(a.all - b.all) }
    mutating func scale(by factor: Double) { all *= factor }
    var magnitudeSquared: Double { (all * all).sum() }
}

/// The keyboard moves the place where the panel rests. As a motion of its own it adds to the growth instead of cutting it short.
private struct PanelRest<Panel: View>: View, nonisolated Animatable {
    var place: PanelPlace
    let window: CGSize
    let box: CGRect?
    let part: CGFloat
    let down: CGFloat
    let paper: Double
    let words: Double
    let panel: Panel

    nonisolated var animatableData: PanelPlace {
        get { place }
        set { place = newValue }
    }

    var body: some View {
        PanelGrowth(part: part, down: down, place: place, window: window, box: box, paper: paper, words: words, panel: panel)
    }
}

/// The panel [part] of the way from the box to its place. What is in it is laid out once, as it stands at the end, and rises with the upper
/// edge; the paper lets more and more of it be seen.
private struct PanelGrowth<Panel: View>: View, nonisolated Animatable {
    var part: CGFloat
    var down: CGFloat
    let place: PanelPlace
    let window: CGSize
    let box: CGRect?
    let paper: Double
    let words: Double
    let panel: Panel

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(part, down) }
        set { (part, down) = (newValue.first, newValue.second) }
    }

    private var grown: CGFloat { min(1, max(0, part)) }
    private var tall: CGFloat { place.bottom - place.top }

    /// The paper's edges at this moment.
    private var edges: CGRect {
        let rest = CGRect(x: (window.width - place.width) / 2, y: place.top + down, width: place.width, height: tall)
        let from = box ?? rest.offsetBy(dx: 0, dy: window.height - place.top + 30)
        let grown = grown
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * grown }
        return CGRect(x: between(from.minX, rest.minX), y: between(from.minY, rest.minY),
                      width: between(from.width, rest.width), height: between(from.height, rest.height))
    }

    var body: some View {
        let now = edges
        let shape = RoundedRectangle(cornerRadius: box == nil ? 46 : 28 + 18 * grown, style: .continuous)
        sheet(now)
            .frame(width: now.width, height: now.height)
            .overlay(alignment: .top) {
                panel
                    .safeAreaPadding(.bottom, place.inset)
                    .environment(\.panelKeyboard, place.keyboard)
                    .frame(width: max(0, min(window.width - 16, PanelPlace.widest)), height: tall)
                    .geometryGroup()
                    // A field that cannot be seen at all does not take the keyboard.
                    .opacity(max(0.01, words))
            }
            .clipShape(shape)
            .background {
                // Round the box there is none yet: it comes with the last of the growth.
                shape.fill(NewPaper.color)
                    .shadow(color: .black.opacity(0.16), radius: 22, y: 6)
                    .opacity(paper * (box == nil ? 1 : max(0, 10 * grown - 9)))
            }
            .offset(x: now.minX, y: now.minY)
            .frame(width: window.width, height: window.height, alignment: .topLeading)
    }

    /// The paper is whole from the first moment. Only where the box stands it comes and goes by [paper], over the box's own words. The same
    /// two shapes with a box and without one: SwiftUI hands what is put on an `if` to each of its sides, and the whole panel would be made
    /// anew, without what it was opened for, whenever the box comes or goes (12-30).
    private func sheet(_ now: CGRect) -> some View {
        let whole = Path(CGRect(origin: .zero, size: now.size))
        let place = box?.offsetBy(dx: -now.minX, dy: -now.minY)
        // A point under the other one, so that no seam is ever seen.
        let hole = place.map { Path(roundedRect: $0.insetBy(dx: 1, dy: 1), cornerRadius: 27, style: .continuous) }
        return ZStack {
            (hole.map { whole.subtracting($0) } ?? whole).fill(NewPaper.color)
                .opacity(hole == nil ? paper : 1)
            (place.map { Path(roundedRect: $0, cornerRadius: 28, style: .continuous) } ?? Path()).fill(NewPaper.color)
                .opacity(paper)
        }
    }
}

/// Down with the whole panel, from its head, its empty places, and from its rows while they stand at their top. What scrolls waits until this
/// is settled.
private struct PanelPull: UIGestureRecognizerRepresentable {
    let begins: () -> Bool
    let change: (CGFloat) -> Void
    /// How far, how fast, and whether it was broken off.
    let finish: (CGFloat, CGFloat, Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var begins: () -> Bool
        private var scrolls: [UIScrollView] = []

        init(_ begins: @escaping () -> Bool) { self.begins = begins }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            scrolls = []
            var view = touch.view
            while let current = view, current !== recognizer.view {
                if let scroll = current as? UIScrollView { scrolls.append(scroll) }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, begins() else { return false }
            let speed = pan.velocity(in: nil)
            guard speed.y > 1.3 * abs(speed.x) else { return false }
            return scrolls.allSatisfy { $0.contentOffset.y <= 0.5 - $0.adjustedContentInset.top }
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer, let own = recognizer.view else { return false }
            return scroll !== own && scroll.isDescendant(of: own)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(begins) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.begins = begins
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let far = recognizer.translation(in: nil).y
        switch recognizer.state {
        case .began, .changed: change(far)
        case .ended: finish(far, recognizer.velocity(in: nil).y, false)
        case .failed, .cancelled: finish(far, 0, true)
        default: break
        }
    }
}
