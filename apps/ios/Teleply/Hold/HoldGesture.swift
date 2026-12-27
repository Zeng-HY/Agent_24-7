import SwiftUI
import UIKit

/// What this very view holds. A view that goes away under the finger lets go here, for nobody tells its recognizer any more.
@MainActor private final class HoldHand {
    var token: UUID?

    func open(_ stage: HoldStage, interrupted: Bool) {
        let mine = token
        token = nil
        // A second finger, or a press that found no target, cannot release somebody else's hold.
        if let mine, mine == stage.held?.token { stage.release(interrupted: interrupted) }
    }
}

/// UIKit lets the pan or the edge swipe win while this recognizer is still possible.
private struct HoldGesture: UIGestureRecognizerRepresentable {
    let stage: HoldStage
    let hand: HoldHand
    let after: TimeInterval
    let size: CGSize
    let target: (CGPoint) -> HoldTarget?

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let stage: HoldStage
        let converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter
        var target: (CGPoint) -> HoldTarget? = { _ in nil }
        var item: HoldTarget?

        init(stage: HoldStage, converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter) {
            self.stage = stage
            self.converter = converter
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // A long press in a text box is the system's: the loupe, choosing words, pasting.
            var view = touch.view
            while let one = view {
                if one is UITextView || one is UITextField { return false }
                view = one.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            // Nothing to hold here: the touch stays with whatever lies there.
            item = target(converter.localLocation)
            return item != nil && stage.mayHold()
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // A row is a button whose own recognizer is under way since the touch began. A scroll or a pull is not shared.
            !(other is UIPanGestureRecognizer || other is UILongPressGestureRecognizer)
        }
    }

    func makeCoordinator(converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter) -> Coordinator {
        Coordinator(stage: stage, converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer(target: nil, action: nil)
        press.minimumPressDuration = after
        press.allowableMovement = Look.holdSlack
        context.coordinator.target = target
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) {
        if press.minimumPressDuration != after { press.minimumPressDuration = after }
        context.coordinator.target = target
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let owner = context.coordinator
        switch press.state {
        case .began:
            hand.token = nil
            guard let item = owner.item else { return }
            owner.item = nil
            let local = context.converter.localLocation
            let point = context.converter.location(in: .global)
            let part = item.part ?? CGRect(origin: .zero, size: size)
            let frame = part.offsetBy(dx: point.x - local.x, dy: point.y - local.y)
            hand.token = stage.begin(item, frame: frame, start: point)
        case .changed:
            guard let token = hand.token, token == stage.held?.token else { return }
            stage.move(context.converter.location(in: .global))
        case .ended:
            hand.open(stage, interrupted: false)
        case .cancelled, .failed:
            hand.open(stage, interrupted: true)
        default: break
        }
    }
}

private struct HoldModifier: ViewModifier {
    @Environment(HoldStage.self) private var stage: HoldStage?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switches
    @State private var size: CGSize = .zero
    @State private var hand = HoldHand()
    let after: TimeInterval
    let target: (CGPoint) -> HoldTarget?

    func body(content: Content) -> some View {
        if let stage {
            let view = content
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .gesture(HoldGesture(stage: stage, hand: hand, after: after, size: size, target: target))
                .onDisappear { hand.open(stage, interrupted: true) }
            if (voiceOver || switches), size != .zero, let item = target(CGPoint(x: size.width / 2, y: size.height / 2)) {
                actions(on: view, item: item, stage: stage)
            } else {
                view
            }
        } else {
            content
        }
    }

    private func actions(on view: some View, item: HoldTarget, stage: HoldStage) -> some View {
        let menu = item.actions.reduce(AnyView(view)) { result, action in
            AnyView(result.accessibilityAction(named: Text(verbatim: action.title), action.run))
        }
        return AnyView(menu.accessibilityAction(named: Text("说一句")) {
            stage.typed = HeldWords(target: item.what, text: "")
        })
    }
}

extension View {
    /// Hold it and speak. If [target] returns nil at the finger's position, the gesture never begins.
    /// A long press inside a text field or text view belongs to the system. [after]: Look.readTime on what one reads.
    func holdToSay(after: TimeInterval = Look.holdTime, _ target: @escaping (CGPoint) -> HoldTarget?) -> some View {
        modifier(HoldModifier(after: after, target: target))
    }
}
