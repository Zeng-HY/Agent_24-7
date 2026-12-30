import ActivityKit
import TeleplyIsland

/// The card of a question spoken with the system key (语音提问): only which one it is. How it stands is [VoiceCardState], and the words
/// are never in it. Both the app and the extension compile this file.
nonisolated struct VoiceAttributes: ActivityAttributes {
    typealias ContentState = VoiceCardState
    var session: String
}
