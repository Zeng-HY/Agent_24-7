import SwiftUI
import TeleplyModel

/// An assistant at work or with a question: its mark on a black disc (docs/ios-desk/design.md §2.3).
struct AgentDisc: View {
    enum Ring: Equatable {
        case none
        /// It waits for the person: orange.
        case ask
        /// It works, and nobody knows how far it is: an arc that goes round.
        case turning
        /// It works: this much of it is done.
        case part(Double)
        /// Done and not looked at yet: a light disc with a blue dot.
        case fresh
    }

    let app: String
    var size: CGFloat = 48
    var ring = Ring.none
    /// It stands on something black itself (the bar): a little lighter, so that its edge is seen.
    var onBlack = false

    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let dark = onBlack ? Look.solid(0x1D1D22) : Look.black
        let mark = ring == .fresh ? Look.markOnWhite(app) : Look.markOnBlack(app)
        Circle()
            .fill(ring == .fresh ? Color.white : dark)
            .frame(width: size, height: size)
            .overlay { SourceMark(app: app, size: size * 0.46, color: mark) }
            .overlay { decoration }
            .accessibilityHidden(true)
    }

    private func width(_ points: CGFloat) -> CGFloat { max(1.6, points * size / 48) }

    @ViewBuilder private var decoration: some View {
        switch ring {
        case .none:
            EmptyView()
        case .ask:
            let rim = Circle().strokeBorder(Look.ask, lineWidth: width(2.5)).padding(size * 0.05)
            if still {
                rim
            } else {
                let ease = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 0.8), endControlPoint: UnitPoint(x: 0.2, y: 1))
                rim.keyframeAnimator(initialValue: 1.0, repeating: true) { view, scale in
                    view.scaleEffect(CGFloat(scale))
                } keyframes: { _ in
                    KeyframeTrack {
                        LinearKeyframe(1, duration: 1.68)
                        LinearKeyframe(1.13, duration: 0.192, timingCurve: ease)
                        LinearKeyframe(1, duration: 0.192, timingCurve: ease)
                        LinearKeyframe(1.07, duration: 0.144, timingCurve: ease)
                        LinearKeyframe(1, duration: 0.192, timingCurve: ease)
                    }
                }
            }
        case .turning:
            TurningArc(diameter: size * 2 * 0.375, width: width(2.4), still: still)
                .id(still)
        case .part(let part):
            progress(part)
        case .fresh:
            Color.clear.overlay(alignment: .topTrailing) {
                Circle().fill(Look.solid(0x5B9BFF))
                    .frame(width: 10, height: 10)
                    .background(Circle().fill(Look.black).padding(-2))
                    .offset(x: 1, y: -1)
            }
        }
    }

    private func progress(_ part: Double) -> some View {
        let diameter = size * 2 * 0.4375
        let style = StrokeStyle(lineWidth: width(3.4), lineCap: .round)
        return Circle()
            .stroke(.white.opacity(0.24), style: style)
            .overlay {
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, max(0, part))))
                    .stroke(.white, style: style)
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: part)
            }
            .frame(width: diameter, height: diameter)
    }
}

/// Its mark on a small light disc, for the corner of a paper.
struct AgentBadge: View {
    let app: String
    var size: CGFloat = 25

    private var mark: CGFloat {
        switch size {
        case 28: 19
        case 17: 11
        default: 17
        }
    }

    var body: some View {
        let ink = Look.solid(0x141820).opacity(0.18)
        Circle().fill(Color.white.shadow(.drop(color: ink, radius: 5, y: 2)))
            .frame(width: size, height: size)
            .overlay { SourceMark(app: app, size: mark, color: Look.markOnWhite(app)) }
            .overlay(Circle().stroke(ink, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A new arc starts at twelve even when Reduce Motion changes in the middle of a turn.
private struct TurningArc: View {
    let diameter: CGFloat
    let width: CGFloat
    let still: Bool
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 24.0 / 200)
            .stroke(.white, style: StrokeStyle(lineWidth: width, lineCap: .round))
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(turning ? 270 : -90))
            .onAppear {
                guard !still else { return }
                withAnimation(.linear(duration: 2.8).repeatForever(autoreverses: false)) { turning = true }
            }
    }
}
