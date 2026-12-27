import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// The scroll view must get a vertical drag from the start. A SwiftUI drag that decides after it begins
/// would already have taken those touches away.
private struct LeftPan: UIGestureRecognizerRepresentable {
    let stage: HoldStage
    let change: (CGFloat) -> Void
    let finish: (CGFloat, Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let stage: HoldStage

        init(stage: HoldStage) { self.stage = stage }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !stage.busy, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            return speed.x < 0 && abs(speed.x) > abs(speed.y) * 1.3
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(stage: stage)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let distance = -recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: change(distance)
        case .ended: finish(distance, false)
        case .cancelled, .failed: finish(distance, true)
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
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(LeftPan(stage: stage, change: change, finish: finish))
            .onDisappear {
                if start != nil { finish(0, true) }
            }
    }

    private var away: some View {
        Button(action: stage.tap {
            guard state.settled else { return }
            state.pulled = nil
            model.putAway(row)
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
        if start == nil {
            start = open ? 86 : 0
            stage.busy = true
            state.pulled = nil
            if state.typing { state.rest() }
        }
        let x = max(0, (start ?? 0) + travel)
        distance = x > 86 ? 86 + (x - 86) * 0.6 : x
    }

    private func finish(_ travel: CGFloat, _ cancelled: Bool) {
        guard let initial = start else { return }
        let x = initial + travel
        let put = !cancelled && width > 0 && x > width * 0.36
        withAnimation(still ? nil : Look.move) {
            state.pulled = !cancelled && !put && x >= 42 ? row.place : nil
            start = nil
            distance = 0
        }
        stage.busy = false
        if put { model.putAway(row) }
    }
}
