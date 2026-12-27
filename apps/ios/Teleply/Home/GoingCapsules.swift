import SwiftUI
import TeleplyModel
import TeleplyState

struct GoingCapsules: View {
    let model: AppModel
    let state: HomeState
    let going: [HomeGoing]
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still

    private var arrival: AnyTransition {
        if still { return .opacity }
        return .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }

    var body: some View {
        let shown = Array(going.prefix(going.count > 4 ? 3 : 4))
        CapsuleGrid(gap: Look.capsuleGap) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, one in
                GoingCapsule(model: model, state: state, going: one,
                             wide: going.count <= 4 && index == shown.count - 1 && index % 2 == 0)
                    .accessibilityIdentifier("home.capsule.\(index)")
                    .transition(arrival)
            }
            if going.count > 4 { more }
        }
        .padding(.horizontal, Look.side)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: going.map(\.id))
    }

    private var more: some View {
        Button(action: state.tap(stage) {
            state.sort = .state
            state.turn(toAll: true)
        }) {
            Text(verbatim: LF("还有 %lld 件在做", going.count - 3))
                .scaledFont(16, .semibold, relativeTo: .callout)
                .foregroundStyle(Look.onBlack)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: Look.capsule)
                .background(Look.black, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Look.blackEdge, lineWidth: 1) }
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("home.capsule.3")
        .transition(arrival)
    }
}

/// Two beside each other; the last of an odd number takes the whole width.
private nonisolated struct CapsuleGrid: Layout {
    let gap: CGFloat

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, height: CGFloat)] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            let range = first..<min(first + 2, subviews.count)
            let cellWidth = range.count == 1 ? width : (width - gap) / 2
            return (range, range.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height }.max() ?? 0)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        let lines = rows(width, subviews)
        return CGSize(width: width, height: lines.map(\.height).reduce(0, +) + gap * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in rows(bounds.width, subviews) {
            let cellWidth = line.range.count == 1 ? bounds.width : (bounds.width - gap) / 2
            for (column, index) in line.range.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + gap), y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: cellWidth, height: line.height))
            }
            y += line.height + gap
        }
    }
}

extension HomeGoing {
    var homeRing: AgentDisc.Ring {
        if job?.problem == true { return .none }
        if let part { return .part(part) }
        return .turning
    }
}

private struct GoingCapsule: View {
    let model: AppModel
    let state: HomeState
    let going: HomeGoing
    let wide: Bool
    @Environment(HoldStage.self) private var stage
    @Environment(\.homePictures) private var pictures
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Button(action: state.tap(stage) { model.open(going) }) {
            words
                .foregroundStyle(Look.ink)
                .background(Look.track, in: RoundedRectangle(cornerRadius: 24))
                .overlay {
                    words.foregroundStyle(Look.onBlack)
                        .background(Look.black)
                        .mask(alignment: .leading) { progress }
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .leading) {
                    AgentDisc(app: going.app, size: 48, ring: going.homeRing)
                        .homePicture("going|" + going.id, in: pictures)
                        .accessibilityHidden(true)
                }
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Look.blackEdge, lineWidth: 1) }
                .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(PressScaleStyle())
        .holdToSay { _ in homeTarget(going, model, state) }
    }

    private var progress: some View {
        GeometryReader { proxy in
            let width = max(48, proxy.size.width * CGFloat(going.part ?? 1))
            RoundedRectangle(cornerRadius: 24)
                .frame(width: width)
                .animation(still ? nil : .linear(duration: 1), value: going.part)
        }
    }

    private var words: some View {
        HStack(spacing: 10) {
            if typeSize.isAccessibilitySize || going.job?.problem == true {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    detail
                }
            } else {
                name
                detail
            }
            if wide && going.started > 0 { elapsed }
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, 53).padding(.trailing, 16)
        .padding(.vertical, 4)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: Look.capsule, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var name: some View {
        let layout = typeSize.isAccessibilitySize && !wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            : AnyLayout(HStackLayout(spacing: 3))
        return layout {
            Text(verbatim: going.name)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : wide ? 1 : 2)
            if going.others > 0 {
                Text(verbatim: "+\(going.others)").lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .scaledFont(16, .semibold, relativeTo: .callout)
    }

    @ViewBuilder
    private var detail: some View {
        if going.job?.problem == true {
            Text("没发出去").scaledFont(14.5, relativeTo: .subheadline).foregroundStyle(Look.danger)
        } else if wide {
            Text(verbatim: going.line)
                .scaledFont(14.5, relativeTo: .subheadline)
                .lineLimit(2)
                .opacity(0.72)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var elapsed: some View {
        let offset = model.desk.book.offset
        let start = Date(timeIntervalSince1970: Double(going.started - offset) / 1_000)
        return Text(start, style: .timer)
            .scaledFont(13.5, relativeTo: .caption)
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.5)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 64, alignment: .trailing)
            .layoutPriority(1)
            .opacity(0.72)
    }
}
