import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// One finger does one thing (docs/ios-desk/design.md §2.7). This stands in the window and only looks on: it tells [HoldStage] when
/// a finger comes down, when it has done something that is no tap, and when the last one is gone. It takes no touch from anybody.
struct FingerWatch: UIViewRepresentable {
    let stage: HoldStage

    func makeUIView(context: Context) -> Post { Post(Watch(stage: stage)) }

    func updateUIView(_ view: Post, context: Context) {}

    /// Lies in the page only to learn which window that is in.
    final class Post: UIView {
        private let watch: Watch

        fileprivate init(_ watch: Watch) {
            self.watch = watch
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not from a file") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watch.view?.removeGestureRecognizer(watch)
            watch.forget()
            window?.addGestureRecognizer(watch)
        }
    }

    fileprivate final class Watch: UIGestureRecognizer, UIGestureRecognizerDelegate {
        /// Points. A finger that went further does not tap any more; a list scrolls from about ten on.
        private static let slack: CGFloat = 14
        private let stage: HoldStage
        private var starts: [ObjectIdentifier: CGPoint] = [:]
        /// Touches that land on a list which still glides: they stop it and do nothing else.
        private var stops: Set<ObjectIdentifier> = []

        init(stage: HoldStage) {
            self.stage = stage
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// Asked before the list under the finger hears of the touch and stops.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let one = view {
                if let list = one as? UIScrollView, list.isDecelerating { stops.insert(ObjectIdentifier(touch)) }
                view = one.superview
            }
            return true
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            // A touch whose end was never told here must not keep the whole window deaf.
            let there = (event.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }.map { ObjectIdentifier($0) }
            starts = starts.filter { there.contains($0.key) }
            if starts.isEmpty { stage.fingerDown() }
            for touch in touches {
                starts[ObjectIdentifier(touch)] = touch.location(in: nil)
                if stops.contains(ObjectIdentifier(touch)) { stage.spend() }
            }
            // Two fingers already down before the shade appeared cannot start a hold or tap its menu.
            if starts.count > 1 { stage.spend() }
            stops = []
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { measure(touches) }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

        override func reset() {
            super.reset()
            forget()
        }

        func forget() {
            stops = []
            guard !starts.isEmpty else { return }
            starts = [:]
            stage.fingerUp()
        }

        private func measure(_ touches: Set<UITouch>) {
            for touch in touches {
                guard let start = starts[ObjectIdentifier(touch)] else { continue }
                let point = touch.location(in: nil)
                if hypot(point.x - start.x, point.y - start.y) > Self.slack { stage.spend() }
            }
        }

        private func lift(_ touches: Set<UITouch>) {
            measure(touches)
            for touch in touches { starts[ObjectIdentifier(touch)] = nil }
            guard starts.isEmpty else { return }
            stage.fingerUp()
            state = .failed
        }
    }
}
