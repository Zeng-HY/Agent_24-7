import SwiftUI
import TeleplyModel
import TeleplyState

extension EnvironmentValues {
    @Entry var homeAnimating = true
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
