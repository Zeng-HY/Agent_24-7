import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// The window at the right: the page gives way to it and stays alive under a veil, with its reading place, 64 wide at the edge.
struct DetailDrawer: ViewModifier {
    let model: AppModel
    @Binding var open: Bool
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(PageConfirmation.self) private var confirmation
    @Environment(\.slideInsets) private var edges
    @State private var width: CGFloat = 402
    @State private var travel: CGFloat?
    @State private var rails = RailPlaces()
    @State private var closing = false
    @State private var place = WindowPlace()
    /// What the window showed when another conversation was chosen in it.
    @State private var picture: UIView?

    private var span: CGFloat { min(440, max(0, width - 64)) }
    private var shift: CGFloat { still ? (open ? span : 0) : travel ?? (open ? span : 0) }

    func body(content: Content) -> some View {
        content
            .overlay {
                // Only while the window is out. Clear or not, a veil over the page is what VoiceOver finds there instead of the page.
                if shift > 0 || open || closing {
                    HomeInk.paper.opacity(0.55 * shift / max(1, span)).ignoresSafeArea().allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .slideSurface(edges, radius: 46 * shift / max(1, span), fill: HomeInk.paper)
            .accessibilityHidden(open)
            .allowsHitTesting(!open)
            .offset(x: -shift)
            .background(alignment: .trailing) {
                if shift > 0 || open || closing {
                    ReadingWindow(model: model, rails: rails, close: { settle(false) }, leave: {
                        if !still { picture = place.picture() }
                        settle(false)
                    })
                        .equatable()
                        .background { WindowPlaceView(place: place).ignoresSafeArea() }
                        .overlay {
                            if let picture { WindowPicture(picture: picture).ignoresSafeArea().transition(.identity) }
                        }
                        .frame(width: span)
                        .transition(.asymmetric(insertion: .offset(x: span * 0.32), removal: .identity))
                        .offset(x: (span - shift) * 0.32)
                        .allowsHitTesting(open && travel == nil)
                        .accessibilityHidden(!open)
                        .accessibilityAction(.escape) { settle(false) }
                }
            }
            .slideSurface(edges, radius: 0, fill: HomeInk.under)
            .background(HomeInk.under.ignoresSafeArea(.container))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(Rectangle())
            // Keep the dismiss target in screen coordinates, outside the translated,
            // clipped and disabled conversation. The entire visible strip is tappable.
            .overlay(alignment: .leading) {
                if open && travel == nil {
                    Button { settle(false) } label: {
                        Color.clear.frame(width: max(0, width - span))
                            .frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("返回"))
                    .accessibilityIdentifier("page.details.dismiss")
                }
            }
            .gesture(DetailPan(begins: { velocity, point in
                guard !voiceOver, !stage.busy, !stage.dictating, !isNewPage(model.chat?.id) else { return false }
                return open ? velocity > 0 && !rails.contains(point) : velocity < 0
            }, change: { x in
                stage.spend()
                confirmation.clear()
                if !still { travel = min(span, max(0, (open ? span : 0) - x)) }
            }, finish: { x, speed, cancelled in
                let distance = open ? x : -x
                let quick = open ? speed > 650 : speed < -650
                settle(!cancelled && (distance > span * 0.4 || quick) ? !open : open)
            }))
            .onChange(of: open) { _, showing in if showing { dismissHomeKeyboard() } }
            // Another conversation under it: gone at once. One that is closing already slides on until the page covers it.
            .onChange(of: model.conversation.key) {
                Stalls.tell("window: the conversation changed, open \(open) closing \(closing)")
                travel = nil
                if open { open = false; closing = false }
            }
            .onDisappear { Stalls.tell("window: the page went"); travel = nil; closing = false; picture = nil }
    }

    private func settle(_ next: Bool) {
        // Leave the inspector mounted until the reader covers it, including a cancelled pan.
        Stalls.tell("window: settle \(next) from \(open) shift \(Int(shift))")
        closing = !still && !next && shift > 0
        if next { picture = nil }
        withAnimation(still ? nil : Gilt.motion, completionCriteria: .removed) {
            open = next
            travel = nil
        } completion: {
            Stalls.tell("window: settled, open \(open)")
            if !open && travel == nil { closing = false; picture = nil }
        }
    }
}

/// Where the window stands on the screen, for a picture of it. On its way out it keeps showing that: the next conversation's name, slider and
/// rows fell into place in it while it went (12-30).
@MainActor private final class WindowPlace {
    weak var view: UIView?

    func picture() -> UIView? {
        // A page over the window would be in the picture too.
        guard let view, let window = view.window, window.rootViewController?.presentedViewController == nil else { return nil }
        return window.resizableSnapshotView(from: view.convert(view.bounds, to: window), afterScreenUpdates: false, withCapInsets: .zero)
    }
}

private struct WindowPlaceView: UIViewRepresentable {
    let place: WindowPlace

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        place.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct WindowPicture: UIViewRepresentable {
    let picture: UIView

    func makeUIView(context: Context) -> UIView {
        picture.isUserInteractionEnabled = false
        return picture
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Yield before recognizing, so the directory, vertical scrolling, text selection and horizontal strips still work.
private struct DetailPan: UIGestureRecognizerRepresentable {
    let begins: (CGFloat, CGPoint) -> Bool
    let change: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat, Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var starts: (CGFloat, CGPoint) -> Bool
        var origin = CGPoint.zero
        init(_ starts: @escaping (CGFloat, CGPoint) -> Bool) { self.starts = starts }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            origin = touch.location(in: nil)
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UISlider { return false }
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                if current === recognizer.view { break }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            return abs(speed.x) > 1.4 * abs(speed.y) && starts(speed.x, origin)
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
        context.coordinator.starts = begins
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: change(dx)
        case .ended: finish(dx, recognizer.velocity(in: nil).x, false)
        case .failed, .cancelled: finish(dx, 0, true)
        default: break
        }
    }
}
