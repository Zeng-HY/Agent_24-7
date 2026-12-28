import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// The scroll view must get a vertical drag from the start. A SwiftUI drag that decides after it begins
/// would already have taken those touches away.
struct SidePan: UIGestureRecognizerRepresentable {
    let stage: HoldStage
    var closingRow = false
    /// Initial horizontal velocity, positive to the right.
    let begins: (CGFloat) -> Bool
    let change: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat, Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let stage: HoldStage
        var begins: (CGFloat) -> Bool
        private var downX: CGFloat?

        init(stage: HoldStage, begins: @escaping (CGFloat) -> Bool) {
            self.stage = stage
            self.begins = begins
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextView || current is UITextField || current is UISlider { return false }
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                if current === gestureRecognizer.view { break }
                view = current.superview
            }
            downX = touch.location(in: nil).x
            return true
        }

        // A child panel already open on the right must get the first chance to close.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            guard other is UIPanGestureRecognizer, let outer = recognizer.view, let inner = other.view,
                  outer !== inner, !(inner is UIScrollView) else { return false }
            return inner.isDescendant(of: outer)
        }

        // Only about 49 pt separate the button centre from the screen edge. Count the
        // distance travelled while UIKit was still deciding whether this was a pan.
        func includeLeadIn(_ pan: UIPanGestureRecognizer) {
            guard let downX else { return }
            let dx = pan.location(in: nil).x - downX
            if dx > 0 { pan.setTranslation(CGPoint(x: dx, y: 0), in: nil) }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !stage.busy, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            return abs(speed.x) > abs(speed.y) * 1.3 && begins(speed.x)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(stage: stage, begins: begins)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.begins = begins
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.state == .began, closingRow { context.coordinator.includeLeadIn(recognizer) }
        let x = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began:
            stage.spend()
            change(x)
        case .changed: change(x)
        case .ended: finish(x, recognizer.velocity(in: nil).x, false)
        case .cancelled, .failed: finish(x, 0, true)
        default: break
        }
    }
}

struct PullAside: ViewModifier {
    let model: AppModel
    let state: HomeState
    let row: DeskRow
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var width: CGFloat = 0
    @State private var start: CGFloat?
    @State private var distance: CGFloat = 0
    @State private var leaving = false

    private var open: Bool { state.pulled == row.place }
    private var reveal: CGFloat { start == nil ? (open ? 86 : 0) : distance }

    func body(content: Content) -> some View {
        content
            .background(reveal > 0 ? Look.desk : Color.clear)
            .offset(x: -reveal)
            .background(alignment: .trailing) {
                if reveal > 0 {
                    away.padding(.trailing, 4)
                        .opacity(min(1, reveal / 60))
                        .allowsHitTesting(open && start == nil)
                        .accessibilityHidden(voiceOver)
                }
            }
            .clipShape(Rectangle().inset(by: reveal > 0 ? 0 : -40))
            // A tap elsewhere, scrolling or pulling another row also closes this one.
            .animation(still || start != nil ? nil : Look.move, value: open)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(SidePan(stage: stage, closingRow: open, begins: { $0 < 0 || open },
                             change: { change(-$0) }, finish: { x, _, cancelled in finish(-x, cancelled) }))
            .onDisappear {
                if start != nil, !leaving { finish(0, true) }
            }
    }

    private var away: some View {
        Button(action: stage.tap {
            guard open, start == nil, state.settled else { return }
            leave()
        }) {
            VStack(spacing: 3) {
                Image(systemName: "archivebox").resizable().scaledToFit().frame(width: 18, height: 18)
                Text("收起来").scaledFont(12, relativeTo: .caption).lineLimit(1).minimumScaleFactor(0.5)
            }
            .foregroundStyle(Look.onBlack)
            .frame(width: 78).frame(minHeight: 44, maxHeight: .infinity)
            .background(Look.pair(0x6B6E75, 0x54575E), in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressScaleStyle())
        .padding(.vertical, 5)
        .accessibilityIdentifier("home.away." + row.id)
    }

    private func change(_ travel: CGFloat) {
        if start == nil || leaving {
            leaving = false
            start = open ? 86 : 0
            stage.busy = true
            state.pulled = nil
        }
        let x = max(0, (start ?? 0) + travel)
        distance = x > 86 ? 86 + (x - 86) * 0.6 : x
    }

    private func finish(_ travel: CGFloat, _ cancelled: Bool) {
        guard let initial = start, !leaving else { return }
        let x = initial + travel
        stage.busy = false
        // Dismissing the keyboard while dragging would move the list under the finger.
        if state.typing { state.rest() }
        if !cancelled && width > 0 && x > width * 0.36 { return leave() }
        withAnimation(still ? nil : Look.move) {
            state.pulled = !cancelled && x >= 42 ? row.place : nil
            start = nil
            distance = 0
        }
    }

    /// Keep the current offset through the fade, including when the button was tapped.
    private func leave() {
        if start == nil { (start, distance) = (86, 86) }
        state.pulled = nil
        leaving = true
        model.putAway(row)
        Task {
            // The computer may have refused, leaving this row on screen.
            try? await Task.sleep(for: .milliseconds(500))
            guard leaving else { return }
            leaving = false
            withAnimation(still ? nil : Look.move) { (start, distance) = (nil, 0) }
        }
    }
}
