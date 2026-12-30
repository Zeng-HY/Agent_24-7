import SwiftUI
import TeleplyIsland
import TeleplyModel
import TeleplyState
import UIKit

/// Where the capsule of 语音提问 stands: in a small window of its own, so that it lies over pages, sheets and menus alike. That window
/// takes only the touches on the black shape and never the keyboard; everything else goes to the page below as if it were not there.
@Observable
final class VoiceCapsule {
    static let shared = VoiceCapsule()

    fileprivate private(set) var top: CGFloat = 24
    fileprivate private(set) var width: CGFloat = 390
    fileprivate private(set) var dark = false
    @ObservationIgnored private var window: CapsuleWindow?
    @ObservationIgnored private weak var main: UIWindow?
    /// What a black shape has just grown to, until it takes touches there, too.
    @ObservationIgnored private var grown: [String: CGRect] = [:]

    /// [main]: the app's own window, whenever it is there or has another size or look.
    func stand(over main: UIWindow) {
        guard let scene = main.windowScene, !(main is CapsuleWindow) else { return }
        self.main = main
        let window = window ?? make(scene)
        if window.windowScene !== scene { window.windowScene = scene }
        if window.isHidden { window.isHidden = false }
        let safe = main.safeAreaInsets.top
        let frame = CGRect(x: main.frame.minX, y: main.frame.minY, width: main.bounds.width, height: safe + 220)
        if window.frame != frame { window.frame = frame }
        // Right under the island, over the title of a page. A phone that lies on its side has nothing there.
        let top = safe > 0 ? max(safe - 4, 24) : 12, width = main.bounds.width, dark = main.traitCollection.userInterfaceStyle == .dark
        if self.top != top { self.top = top }
        if self.width != width { self.width = width }
        if self.dark != dark { self.dark = dark }
    }

    /// Looks where it stands. A phone that is turned takes along a window smaller than the screen, and may do so after the app's own window
    /// has told of its new size: the capsule was nowhere to be seen then (12-29).
    fileprivate func again() {
        if let main { stand(over: main) }
    }

    private func make(_ scene: UIWindowScene) -> CapsuleWindow {
        let next = CapsuleWindow(windowScene: scene)
        next.windowLevel = .alert + 1
        next.backgroundColor = .clear
        let host = CapsuleHost(rootView: CapsuleStage(place: self))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        next.rootViewController = host
        window = next
        return next
    }

    /// Nil: that one has gone. While one takes the place of another both are there for a moment.
    /// [words]: with them the black gets as wide as the page, and its ✕ comes to lie over the way to the list. A finger that was on its way
    /// there would throw the question away, so for a little while the page below still has the touches where the black was not before.
    fileprivate func shaped(_ id: String, _ shape: CGRect?, words: Bool = false) {
        guard words, let shape, window?.shapes[id]?.contains(shape) == false else {
            grown[id] = nil
            window?.shapes[id] = shape
            return
        }
        let waits = grown[id] != nil
        grown[id] = shape
        guard !waits else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, let last = self.grown.removeValue(forKey: id) else { return }
            self.window?.shapes[id] = last
        }
    }
}

private final class CapsuleWindow: UIWindow {
    /// The black shapes in this window; nothing else of it is there for a finger.
    var shapes: [String: CGRect] = [:]
    override var canBecomeKey: Bool { false }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        shapes.values.contains { $0.insetBy(dx: -4, dy: -4).contains(point) }
    }
}

private final class CapsuleHost: UIHostingController<CapsuleStage> {
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { _ in VoiceCapsule.shared.again() }
    }
}

/// On the app's window: tells the capsule where it stands and that the app has left the screen.
struct VoiceCapsuleHost: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .background { WindowSense { VoiceCapsule.shared.stand(over: $0) }.accessibilityHidden(true) }
            .onChange(of: phase) { if phase == .background { KeyVoice.shared.left() } }
    }
}

/// Tells of the window it lies in, whenever that has another size, inset or look.
private struct WindowSense: UIViewRepresentable {
    let tell: (UIWindow) -> Void

    final class Sense: UIView {
        var tell: (UIWindow) -> Void = { _ in }
        override func didMoveToWindow() { super.didMoveToWindow(); say() }
        override func layoutSubviews() { super.layoutSubviews(); say() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); say() }
        func say() { if let window { tell(window) } }
    }

    func makeUIView(context: Context) -> Sense {
        let view = Sense()
        view.tell = tell
        view.isUserInteractionEnabled = false
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Sense, _: UITraitCollection) in view.say() }
        return view
    }

    func updateUIView(_ view: Sense, context: Context) { view.tell = tell }
}

private struct CapsuleStage: View {
    let place: VoiceCapsule
    @State private var voice = KeyVoice.shared
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .top) {
            if let ask = voice.ask {
                AskCapsule(ask: ask, place: place, still: still)
                    .id(ask.id)
                    .transition(arrival)
            } else if let hint = voice.hint {
                HintCapsule(hint: hint, place: place)
                    .id(hint.id)
                    .transition(arrival)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, place.top)
        .animation(still ? .easeOut(duration: 0.2) : Look.grow, value: voice.ask?.id)
        .animation(still ? .easeOut(duration: 0.2) : Look.grow, value: voice.hint)
        .onChange(of: voice.ask?.id) { place.again() }
        .onChange(of: voice.hint) { place.again() }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Out of the island and back into it.
    private var arrival: AnyTransition {
        still ? .opacity : .scale(scale: 0.55, anchor: .top).combined(with: .opacity).combined(with: .offset(y: -14))
    }
}

/// ✕, what it hears, the gold button. The button keeps its place from the first word until the question goes out.
private struct AskCapsule: View {
    let ask: KeyAsk
    let place: VoiceCapsule
    let still: Bool

    var body: some View {
        // With the words it covers the two round buttons at the head of a page as a whole, on the widest phone too.
        AtMost(width: ask.phase == .counting ? min(416, place.width - 24) : min(320, place.width - 40)) {
            HStack(spacing: 6) {
                if ask.phase.listening || ask.phase == .reading || ask.phase == .counting { cross }
                middle
                if ask.phase.listening || ask.phase == .counting { send }
            }
            .padding(6)
        }
        .modifier(CapsuleBlack(id: ask.id, place: place, words: ask.phase == .counting))
        .contentShape(Rectangle())
        .onTapGesture { if ask.phase.over { QuickActionCoordinator.shared.follow(ask.id) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.capsule")
        // It is centred in here and not by the stage: only what the animation encloses moves with it, or the left edge would jump.
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(still ? .easeOut(duration: 0.2) : Look.grow, value: ask.phase)
        .onChange(of: ask.phase) { speak() }
    }

    private var cross: some View {
        Button { KeyVoice.shared.cancel(ask.id) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Look.onBlackDim)
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Text(verbatim: VoiceCardWords.cancel))
        .accessibilityIdentifier("voice.cancel")
    }

    private var send: some View {
        Button { ask.phase == .counting ? KeyVoice.shared.send(ask.id) : KeyVoice.shared.finish(ask.id) } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Look.black)
                .frame(width: 40, height: 40)
                .background(Gilt.gold.opacity(ask.phase == .preparing ? 0.45 : 1), in: Circle())
                .padding(ask.phase == .counting ? 5 : 0)
                .overlay { if let until = ask.until { CapsuleRing(until: until, span: ask.span, still: still) } }
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(ask.phase == .preparing)
        .accessibilityLabel(Text(verbatim: VoiceCardWords.finish))
        .accessibilityIdentifier("voice.send")
    }

    @ViewBuilder private var middle: some View {
        switch ask.phase {
        case .preparing, .recording:
            HStack(spacing: 12) {
                CapsuleWave(levels: ask.levels, live: ask.phase == .recording)
                TimelineView(.periodic(from: ask.since, by: 1)) { context in
                    let seconds = ask.phase == .recording ? max(0, Int(context.date.timeIntervalSince(ask.since) + 0.05)) : 0
                    Text(verbatim: String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .scaledFont(15, .medium)
                        .monospacedDigit()
                        .foregroundStyle(ask.phase == .recording ? Look.onBlack : Look.onBlackDim)
                }
            }
            .padding(.trailing, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: VoiceCardWords.state(ask.phase)))
            .accessibilityIdentifier("voice.listening")
        case .reading, .sending:
            DeskRing(size: 22, color: Gilt.gold)
                .frame(width: ask.phase == .reading ? 62 : 78, height: 40)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: VoiceCardWords.state(ask.phase)))
                .accessibilityIdentifier("voice.busy")
        case .counting: words
        case .sent:
            Image(systemName: "checkmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Gilt.gold)
                .frame(width: 78, height: 40)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: VoiceCardWords.state(.sent)))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("voice.sent")
        case .kept, .failed:
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 17, weight: .medium)).foregroundStyle(Look.danger)
                Text(verbatim: ask.note ?? VoiceCardWords.state(ask.phase)).scaledFont(15, .medium).foregroundStyle(Look.onBlack).lineLimit(3)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("voice.note")
        }
    }

    /// Whom it goes to and where, and the words. A tap on them stops the ring: they can be changed first.
    private var words: some View {
        Button {
            Task { if await KeyVoice.shared.change(ask.id) { QuickActionCoordinator.shared.follow(ask.id) } }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                if let app = ask.errand.key?.app {
                    HStack(spacing: 5) {
                        SourceMark(app: app, size: 13, color: Look.markOnBlack(app))
                        if let folder = ask.errand.folder, !folder.isEmpty {
                            Text(verbatim: folder).scaledFont(13).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .foregroundStyle(Look.onBlackDim)
                }
                Text(verbatim: ask.words).scaledFont(15, .medium).foregroundStyle(Look.onBlack).lineLimit(2).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityHint(Text(verbatim: Labels.pick("改一下", english: "Edit")))
        .accessibilityIdentifier("voice.words")
    }

    /// Nothing is said while it still listens: the microphone would hear it.
    private func speak() {
        guard !ask.phase.listening else { return }
        let more = ask.phase == .counting ? ask.words + " " + LF("%lld 秒后发出去", Int(ask.span.rounded())) : ask.note ?? VoiceCardWords.state(ask.phase)
        AccessibilityNotification.Announcement(more).post()
    }
}

private struct HintCapsule: View {
    let hint: KeyVoice.Hint
    let place: VoiceCapsule

    var body: some View {
        AtMost(width: min(340, place.width - 32)) {
            Text(verbatim: hint.text)
                .scaledFont(15, .medium)
                .foregroundStyle(Look.onBlack)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
        }
        .modifier(CapsuleBlack(id: hint.id.uuidString, place: place))
        .contentShape(Rectangle())
        .onTapGesture { if let about = hint.about { QuickActionCoordinator.shared.follow(about) } }
        .accessibilityAddTraits(hint.about == nil ? [] : .isButton)
        .accessibilityIdentifier("voice.hint")
        .onAppear { AccessibilityNotification.Announcement(hint.text).post() }
    }
}

/// As wide as what is in it, but not wider than [width].
private nonisolated struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The black itself: no edge drawn round it, on a dark page a little lighter than the page.
private struct CapsuleBlack: ViewModifier {
    let id: String
    let place: VoiceCapsule
    var words = false

    func body(content: Content) -> some View {
        content
            // What fades away or in while it changes its width stays inside the black.
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(place.dark ? Look.buttonHeld : Look.black)
                    .shadow(color: .black.opacity(place.dark ? 0.5 : 0.24), radius: 14, y: 6)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place.shaped(id, $0, words: words) }
            .onDisappear { place.shaped(id, nil) }
    }
}

/// What it hears, the newest at the right.
private struct CapsuleWave: View {
    let levels: [Float]
    let live: Bool
    private static let bars = 18

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(Self.bars), shown = Array(levels.suffix(Self.bars))
            for index in 0..<Self.bars {
                let slot = index + shown.count - Self.bars
                let level = live && slot >= 0 ? min(1, CGFloat(shown[slot]) * 1.25) : 0
                let height = max(3, level * size.height)
                let bar = CGRect(x: CGFloat(index) * step + (step - 2.6) / 2, y: (size.height - height) / 2, width: 2.6, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.3), with: .color(Gilt.gold.opacity(live ? 1 : 0.4)))
            }
        }
        .frame(width: 84, height: 26)
    }
}

/// Runs full round the gold button; then the words go out by themselves.
private struct CapsuleRing: View {
    let until: Date
    let span: Double
    let still: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: still ? 1 : nil)) { context in
            let left = until.timeIntervalSince(context.date)
            let part = min(1, max(0, 1 - (still ? left.rounded(.up) : left) / span))
            ZStack {
                Circle().stroke(Gilt.gold.opacity(0.28), lineWidth: 2.6)
                Circle().trim(from: 0, to: CGFloat(part))
                    .stroke(Gilt.gold, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1.3)
        }
        .accessibilityHidden(true)
    }
}
