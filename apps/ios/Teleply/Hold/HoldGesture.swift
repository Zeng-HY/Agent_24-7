import SwiftUI
import UIKit

/// SwiftUI can remove the pressed view without delivering a final recognizer action.
@MainActor private final class HoldHand {
    var token: UUID?

    func finish(_ stage: HoldStage, lifted: Bool) {
        defer { token = nil }
        guard let token, token == stage.held?.token else { return }
        if lifted { stage.release() } else { stage.dismiss() }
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
            guard stage.held == nil else { return false }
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
            hand.finish(stage, lifted: true)
        case .cancelled, .failed:
            hand.finish(stage, lifted: false)
        default: break
        }
    }
}

/// A hold that does its one thing at once: no words, no menu. Everything else under the finger goes on as with the other hold.
private struct QuickHold: UIGestureRecognizerRepresentable {
    let stage: HoldStage
    let after: TimeInterval
    let run: () -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let stage: HoldStage
        var run: () -> Void = {}

        init(stage: HoldStage) { self.stage = stage }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { stage.mayHold() }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer || other is UILongPressGestureRecognizer)
        }
    }

    func makeCoordinator(converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter) -> Coordinator {
        Coordinator(stage: stage)
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer(target: nil, action: nil)
        press.minimumPressDuration = after
        press.allowableMovement = Look.holdSlack
        context.coordinator.run = run
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) {
        context.coordinator.run = run
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        guard press.state == .began else { return }
        // The lift that follows is no tap on what lies here.
        stage.spend()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        context.coordinator.run()
    }
}

private struct QuickHoldModifier: ViewModifier {
    @Environment(HoldStage.self) private var stage: HoldStage?
    let name: String
    let after: TimeInterval
    let run: () -> Void

    func body(content: Content) -> some View {
        if let stage {
            content.gesture(QuickHold(stage: stage, after: after, run: run))
                .accessibilityAction(named: Text(verbatim: name), run)
        } else {
            content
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
                .onDisappear { hand.finish(stage, lifted: false) }
            if voiceOver || switches {
                // What there is to choose changes while [content] stays the same one: a recording that runs in it must not end with that.
                view.accessibilityActions {
                    if size != .zero, let item = target(CGPoint(x: size.width / 2, y: size.height / 2)) { actions(item, stage) }
                }
            } else {
                view
            }
        } else {
            content
        }
    }

    @ViewBuilder private func actions(_ item: HoldTarget, _ stage: HoldStage) -> some View {
        Button("说一句") { stage.typed = HeldWords(target: item.what, text: "") }
        ForEach(item.actions) { action in
            Button { action.run() } label: { Text(verbatim: action.title) }
        }
    }
}

extension View {
    /// Hold it and speak. If [target] returns nil at the finger's position, the gesture never begins.
    /// A long press inside a text field or text view belongs to the system. [after]: Look.readTime on what one reads.
    func holdToSay(after: TimeInterval = Look.holdTime, _ target: @escaping (CGPoint) -> HoldTarget?) -> some View {
        modifier(HoldModifier(after: after, target: target))
    }

    /// Holding it does [run]. [name]: the same for VoiceOver, in the phone's language.
    func holdToRun(_ name: String, after: TimeInterval = 0.38, _ run: @escaping () -> Void) -> some View {
        modifier(QuickHoldModifier(name: name, after: after, run: run))
    }
}
