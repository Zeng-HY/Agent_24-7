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
