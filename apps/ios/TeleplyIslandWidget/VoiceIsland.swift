import ActivityKit
import AppIntents
import SwiftUI
import TeleplyIsland
import WidgetKit

/// 语音提问 while another app is in front: small beside the camera, and a card on the lock screen and when the island is held down. It
/// shows how the question stands and what can be done, never the words: a locked phone lies there for everybody to read.
struct VoiceIsland: Widget {
    init() { IslandWords.language = Locale.current.language.languageCode?.identifier == "en" ? "en" : "zh-Hans" }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceAttributes.self) { context in
            VoiceCard(sight: VoiceSight(context))
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(VoiceLink.url(context.attributes.session))
        } dynamicIsland: { context in
            let sight = VoiceSight(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VoiceCard(sight: sight).padding(.horizontal, 2).padding(.bottom, 2)
                }
            } compactLeading: {
                VoiceMark(sight: sight, size: 15).padding(.leading, 3)
            } compactTrailing: {
                if sight.running {
                    VoiceClock(sight: sight, size: 14).frame(maxWidth: 40).padding(.trailing, 2)
                } else if sight.busy {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .accessibilityHidden(true)
                }
            } minimal: {
                VoiceMark(sight: sight, size: 14)
            }
            .widgetURL(VoiceLink.url(context.attributes.session))
            .keylineTint(VoiceSight.gold)
        }
    }
}

/// How a question stands, for each of the sizes.
private struct VoiceSight {
    static let gold = Color(red: 231.0 / 255, green: 191.0 / 255, blue: 67.0 / 255)

    let session: String
    let state: VoiceCardState
    /// The app went away in the middle of it: nobody listens any more.
    let lost: Bool

    init(_ context: ActivityViewContext<VoiceAttributes>) {
        session = context.attributes.session
        state = context.state
        lost = context.isStale && !context.state.phase.over
    }

    var listening: Bool { state.phase.listening && !lost }
    var running: Bool { state.phase == .recording && !lost }
    var busy: Bool { !lost && !state.phase.listening && !state.phase.over }

    var symbol: String {
        if lost { return state.phase.listening ? "stop.fill" : "exclamationmark.circle" }
        switch state.phase {
        case .preparing, .recording: return "waveform"
        case .reading, .counting, .sending: return "arrow.up"
        case .sent: return "checkmark"
        case .kept, .failed: return "exclamationmark.circle"
        }
    }

    var words: String { lost ? VoiceCardWords.lost(state.phase) : state.note ?? VoiceCardWords.state(state.phase) }
}

private struct VoiceMark: View {
    let sight: VoiceSight
    let size: CGFloat

    var body: some View {
        Image(systemName: sight.symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(VoiceSight.gold.opacity(sight.state.phase == .preparing && !sight.lost ? 0.5 : 1))
            .accessibilityLabel(Text(verbatim: sight.words))
    }
}

/// Counts by itself; five minutes are the most.
private struct VoiceClock: View {
    let sight: VoiceSight
    let size: CGFloat

    var body: some View {
        let since = sight.state.since
        Text(timerInterval: since...since.addingTimeInterval(300), countsDown: false)
            .font(.system(size: size, weight: .medium))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .foregroundStyle(.white)
    }
}

/// ✕ and the gold button while it listens; afterwards only what became of it.
private struct VoiceCard: View {
    let sight: VoiceSight

    var body: some View {
        if sight.listening {
            HStack(spacing: 12) {
                Button(intent: CancelVoiceIntent(session: sight.session)) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(Color.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: VoiceCardWords.cancel))
                Spacer(minLength: 0)
                VoiceMark(sight: sight, size: 24)
                if sight.running {
                    VoiceClock(sight: sight, size: 24).frame(width: 64)
                } else {
                    Text(verbatim: "0:00").font(.system(size: 24, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.5))
                        .frame(width: 64, alignment: .trailing)
                }
                Spacer(minLength: 0)
                Button(intent: FinishVoiceIntent(session: sight.session)) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 46, height: 46)
                        .background(VoiceSight.gold, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: VoiceCardWords.finish))
            }
        } else {
            HStack(spacing: 10) {
                VoiceMark(sight: sight, size: 20)
                if sight.lost || sight.state.note != nil {
                    Text(verbatim: sight.words)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .accessibilityHidden(true)
                } else if sight.busy {
                    Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 46)
        }
    }
}
