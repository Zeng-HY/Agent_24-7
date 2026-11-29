import Foundation

public struct VoiceUsage: Equatable, Sendable {
    public let used: Int
    public let cap: Int
    public let resets: String

    public init(_ value: JSONValue) {
        used = max(0, value["used_s"].int())
        cap = max(0, value["cap_s"].int())
        resets = value["resets"].string()
    }
}

extension Account {
    public init(devices: [Computer], state: JSONValue) {
        self.init(devices: devices, email: state["email"].string())
        plan = state["plan"].string(or: "free")
        // Relay timestamps are epoch seconds. Also accept millisecond dates from account state.
        let expiry = state["pro_until"].double()
        proUntil = expiry >= 1_000_000_000_000 ? expiry / 1000 : expiry
        voice = VoiceUsage(state["voice"])
    }

    public func hasProVoice(enabled: Bool, now: Double) -> Bool {
        enabled && plan == "pro" && proUntil.isFinite && proUntil > now
    }
}

public func voiceRoute(status: JSONValue, cloud: Bool) -> VoiceRoute {
    cloud ? .cloud : voiceRoute(status: status)
}

public struct VoicePass: Sendable {
    public let token: String
    public let url: URL
    public let expiry: Double

    public init?(_ value: JSONValue) {
        token = value["pass"].string()
        expiry = value["exp"].double()
        guard !token.isEmpty, expiry.isFinite, expiry > 0,
              let endpoint = URL(string: value["url"].string()), endpoint.scheme == "wss",
              endpoint.host != nil else { return nil }
        url = endpoint
    }

    public func fresh(now: Double) -> Bool { expiry - now >= 180 }
}

public enum CloudVoiceMessage: Equatable, Sendable {
    case ready(left: Int, maxRecording: Int)
    case segment(Int, String)
    case final(String, seconds: Double, left: Int)
    case tidy(String, seconds: Double)
    case tidyFailed(String)
    case error(String, message: String)

    public init?(_ value: JSONValue) {
        let text = value["text"].string()
        switch value["type"].string() {
        case "ready": self = .ready(left: value["left_s"].int(), maxRecording: value["max_rec_s"].int())
        case "segment": self = .segment(value["seq"].int(), text)
        case "final": self = .final(text, seconds: value["seconds"].double(), left: value["left_s"].int())
        case "tidy": self = .tidy(text, seconds: value["seconds"].double())
        case "tidy_failed": self = .tidyFailed(value["message"].string())
        case "error": self = .error(value["code"].string(), message: value["message"].string())
        default: return nil
        }
    }
}

/// Fixed 100 ms windows make cuts independent of microphone callback sizes.
public struct VoiceSegmenter: Sendable {
    private static let window = voiceRate / 10
    private static let minimum = 3 * voiceRate
    private static let maximum = 25 * voiceRate
    private static let quietWindows = 7
    private static let searchWindows = 10
    private static let threshold: Float = 0.18
    private static let speechThreshold: Float = 0.45
    private static let minimumSpeechWindows = 3
    private var speechWindows = 0
    private var pending: [Int16] = []
    private var recent: [Float] = []
    private var quiet = 0
    private var start = 0
    private var scanned = 0

    public init() {}

    public mutating func feed(_ samples: [Int16]) -> [Range<Int>] {
        pending.append(contentsOf: samples)
        var cuts: [Range<Int>] = []
        var offset = 0
        while offset + Self.window <= pending.count {
            let next = offset + Self.window
            let level = voiceLevel(Array(pending[offset..<next]))
            offset = next
            scanned += Self.window
            if level > Self.speechThreshold { speechWindows += 1 }
            recent.append(level)
            if recent.count > Self.searchWindows { recent.removeFirst() }
            quiet = level <= Self.threshold ? quiet + 1 : 0
            let length = scanned - start
            let cut: Int
            if length >= Self.minimum && quiet >= Self.quietWindows {
                cut = scanned
            } else if length >= Self.maximum {
                let index = recent.indices.min { recent[$0] < recent[$1] } ?? 0
                cut = scanned - (recent.count - 1 - index) * Self.window
            } else { continue }
            let carried = recent.suffix((scanned - cut) / Self.window)
            let carriedSpeech = carried.filter { $0 > Self.speechThreshold }.count
            if speechWindows - carriedSpeech >= Self.minimumSpeechWindows {
                cuts.append(start..<cut)
            }
            speechWindows = carriedSpeech
            start = cut
            if cut == scanned { quiet = 0 }
        }
        pending.removeFirst(offset)
        return cuts
    }

    public mutating func finish() -> Range<Int>? {
        let end = scanned + pending.count
        defer { self = Self() }
        return speechWindows >= Self.minimumSpeechWindows ? start..<end : nil
    }
}
