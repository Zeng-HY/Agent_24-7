import Foundation

/// Where a question spoken with the system key stands. The app, its small black capsule, and the card on the Dynamic Island and the
/// lock screen all go by this.
public enum VoicePhase: String, Codable, Hashable, Sendable {
    /// Waits for the first sound of the microphone.
    case preparing
    case recording
    /// The words are being made out.
    case reading
    /// They can be taken back for a moment. Only in the app, where they are on screen.
    case counting
    case sending
    case sent
    /// Not sent; the words stand in the draft of a new conversation.
    case kept
    /// Nothing to send.
    case failed

    public var listening: Bool { self == .preparing || self == .recording }
    public var over: Bool { self == .sent || self == .kept || self == .failed }
}

/// What the card shows. It never carries the words themselves: a locked phone lies there for everybody to read.
public struct VoiceCardState: Codable, Hashable, Sendable {
    public var phase: VoicePhase
    /// When the first sound came.
    public var since: Date
    /// Why it did not go out, in the phone's language.
    public var note: String?

    public init(phase: VoicePhase, since: Date, note: String? = nil) {
        self.phase = phase
        self.since = since
        self.note = note
    }
}

/// The few words of the card. What a mark shows is only said aloud, never written beside it.
public enum VoiceCardWords {
    /// What the card is about. The sentence under it says the rest.
    public static var title: String { IslandWords.english ? "Ask by Voice" : "语音提问" }

    public static func state(_ phase: VoicePhase) -> String {
        let english = IslandWords.english
        switch phase {
        case .preparing: return english ? "Getting the microphone" : "正在打开麦克风"
        case .recording: return english ? "Recording" : "录音中"
        case .reading: return english ? "Transcribing" : "正在认字"
        case .counting, .sending: return english ? "Sending" : "正在发送"
        case .sent: return english ? "Sent" : "已发送"
        case .kept, .failed: return english ? "Not sent" : "没有发出"
        }
    }

    public static var cancel: String { IslandWords.english ? "Discard" : "不要了" }
    public static var finish: String { IslandWords.english ? "Send" : "说完了，发送" }
    /// The app went away with the recording, or with words that were on their way.
    public static func lost(_ phase: VoicePhase) -> String {
        if phase.listening { return IslandWords.english ? "Recording stopped" : "录音已停止" }
        return IslandWords.english ? "Check in Teleply" : "打开遥应看看"
    }
}

/// What a tap on the card opens: teleply://ask?s=<the question>.
public enum VoiceLink {
    public static func url(_ session: String) -> URL? {
        var link = URLComponents()
        link.scheme = "teleply"
        link.host = "ask"
        link.queryItems = [URLQueryItem(name: "s", value: session)]
        return link.url
    }

    public static func session(_ url: URL) -> String? {
        guard url.scheme == "teleply", let link = URLComponents(url: url, resolvingAgainstBaseURL: false), link.host == "ask",
              let session = link.queryItems?.first(where: { $0.name == "s" })?.value, UUID(uuidString: session) != nil else { return nil }
        return session
    }
}
