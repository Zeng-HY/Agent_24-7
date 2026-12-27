import SwiftUI
import TeleplyModel
import TeleplyState

struct GoingCapsules: View {
    let model: AppModel
    let state: HomeState
    let going: [HomeGoing]
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var positions

    private var arrival: AnyTransition {
        if still { return .opacity }
        return .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }

    var body: some View {
        let count = min(4, going.count)
        VStack(spacing: Look.capsuleGap) {
            ForEach(0..<((count + 1) / 2), id: \.self) { row in
                let start = row * 2
                let pair = going[start..<min(start + 2, count)]
                HStack(spacing: Look.capsuleGap) {
                    ForEach(Array(pair.enumerated()), id: \.element.id) { index, one in
                        if going.count > 4 && start + index == 3 {
                            more
                        } else {
                            GoingCapsule(model: model, state: state, going: one, wide: pair.count == 1)
                                .homePicture(one.id, in: still ? nil : positions)
                                .accessibilityIdentifier("home.capsule.\(start + index)")
                                .transition(arrival)
                        }
                    }
                }
                .transition(arrival)
            }
        }
        .padding(.horizontal, Look.side)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: going.map(\.id))
    }

    private var more: some View {
        Button(action: stage.tap {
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
        Button(action: stage.tap { model.open(going) }) {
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
        .overlay(alignment: .trailing) {
            if let group {
                HomeGroupButton(row: group)
                    .foregroundStyle(Look.onBlack)
                    .background(Look.black, in: Circle())
                    .padding(.trailing, 2)
            }
        }
    }

    private var group: DeskRow? {
        guard let row = going.row, row.count > 1 else { return nil }
        return row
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
            if typeSize.isAccessibilitySize || going.job?.problem == true || (wide && group != nil) {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    detail
                }
            } else {
                name
                detail
            }
            if wide && going.started > 0 && !(group != nil && typeSize.isAccessibilitySize) { elapsed }
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, 53).padding(.trailing, group == nil ? 16 : 48)
        .padding(.vertical, 4)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: Look.capsule, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var name: some View {
        let layout = typeSize.isAccessibilitySize && !wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            : AnyLayout(HStackLayout(spacing: 3))
        return layout {
            Text(verbatim: going.name)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
            if group == nil && going.others > 0 {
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
