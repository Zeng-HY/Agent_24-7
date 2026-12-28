import SwiftUI
import TeleplyModel
import TeleplyState

extension EnvironmentValues {
    @Entry var homeAnimating = true
}

struct HomeIndicator: View {
    let topic: HomeTopic
    var compact = false
    var offset: Int64 = 0
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.homeAnimating) private var animate

    var body: some View {
        let size: CGFloat = compact ? 18 : 50
        Group {
            switch topic.status {
            case .waiting:
                // The circle does not grow with the text, so neither does the mark in it.
                Image(systemName: "questionmark").font(.system(size: compact ? 12 : 22, weight: .bold))
                    .foregroundStyle(HomeInk.paper).frame(width: size, height: size)
                    .background(HomeInk.text, in: Circle())
                    .accessibilityLabel("等你回答")
            case .checking:
                Image(systemName: "arrow.clockwise").foregroundStyle(HomeInk.dim)
                    .frame(width: size, height: size).overlay(Circle().stroke(HomeInk.dim, lineWidth: 2))
                    .accessibilityLabel("待核实，再问一次")
            case .running:
                progress.frame(width: size, height: size)
            case .quiet:
                EmptyView()
            }
        }
    }

    private var progress: some View {
        let plan = topic.record?.plan?.count
        let total = plan?.total ?? 0
        let part = total > 0 ? CGFloat(plan?.done ?? 0) / CGFloat(total) : 0.24
        let stopping = topic.record?.stopping == true
        let rotate = animate && !still && (total <= 0 || stopping)
        return ZStack {
            Circle().strokeBorder(HomeInk.track, lineWidth: 3)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rotate)) { time in
                let turns = rotate ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : 0
                Circle().inset(by: 1.5).trim(from: 0, to: stopping ? 0.35 : max(0.03, min(1, part)))
                    .stroke(Gilt.gold, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(360 * turns - 90))
            }
            if !compact {
                if stopping { Image(systemName: "stop").accessibilityLabel("正在停下") }
                else if let plan, total > 0 { Text(verbatim: plan.short) }
                else {
                    TimelineView(.periodic(from: .now, by: 60)) { time in
                        let start = topic.record?.started ?? 0
                        let elapsed = Int64(time.date.timeIntervalSince1970 * 1000) + offset - start
                        if start > 0 && elapsed >= 60_000 {
                            Text(verbatim: "\(elapsed / 60_000)" + (Labels.pick("分", english: "m")))
                        } else { Image(systemName: "ellipsis") }
                    }
                }
            }
        }
        .scaledFont(14, .semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: topic.line + (plan.map { " " + $0.short } ?? "")))
    }
}

/// How far a conversation is, as a ring only: around the mark on the main page, at the end of a line in the list. Without steps
/// to count a short arc goes round.
struct TopicRing: View {
    let topic: HomeTopic
    var size: CGFloat = 18
    var line: CGFloat = 2.7

    var body: some View {
        let plan = topic.record?.plan?.count
        let total = plan?.total ?? 0
        let part: CGFloat? = total > 0 ? CGFloat(plan?.done ?? 0) / CGFloat(total) : nil
        WorkRing(part: part, stopping: topic.record?.stopping == true, size: size, line: line)
    }
}

/// The gold ring by itself. [part] nil: nothing to count, a short arc goes round.
struct WorkRing: View {
    let part: CGFloat?
    var stopping = false
    var size: CGFloat = 18
    var line: CGFloat = 2.7
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.homeAnimating) private var animate

    var body: some View {
        let rotate = animate && !still && (part == nil || stopping)
        ZStack {
            Circle().inset(by: line / 2).stroke(HomeInk.track, lineWidth: line)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rotate)) { time in
                let turns = rotate ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : 0
                Circle().inset(by: line / 2).trim(from: 0, to: stopping ? 0.35 : max(0.03, min(1, part ?? 0.24)))
                    .stroke(Gilt.gold, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(360 * turns - 90))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
