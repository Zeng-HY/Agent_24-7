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

public func voiceReleaseDeadline(pressed: ContinuousClock.Instant, released: ContinuousClock.Instant) -> ContinuousClock.Instant {
    max(pressed.advanced(by: .seconds(3)), released.advanced(by: .milliseconds(2500)))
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

public struct VoiceFix: Equatable, Sendable {
    public let from: String
    public let to: String

    public static func parse(_ reply: JSONValue) -> [Self] {
        reply["fixes"].array.compactMap {
            guard case .string(let from) = $0["from"], case .string(let to) = $0["to"] else { return nil }
            return Self(from: from, to: to)
        }
    }
}

public enum CloudVoiceMessage: Equatable, Sendable {
    case ready(left: Int, maxRecording: Int)
    case segment(Int, String)
    case final(String, seconds: Double, left: Int, fixes: [VoiceFix] = [])
    case tidy(String, seconds: Double, fixes: [VoiceFix] = [])
    case tidyFailed(String)
    case error(String, message: String)

    public init?(_ value: JSONValue) {
        let text = value["text"].string()
        switch value["type"].string() {
        case "ready": self = .ready(left: value["left_s"].int(), maxRecording: value["max_rec_s"].int())
        case "segment": self = .segment(value["seq"].int(), text)
        case "final": self = .final(text, seconds: value["seconds"].double(), left: value["left_s"].int(), fixes: VoiceFix.parse(value))
        case "tidy": self = .tidy(text, seconds: value["seconds"].double(), fixes: VoiceFix.parse(value))
        case "tidy_failed": self = .tidyFailed(value["message"].string())
        case "error": self = .error(value["code"].string(), message: value["message"].string())
        default: return nil
        }
    }
}

private struct SpeechGate: Sendable {
    private(set) var floor: Float = -51

    mutating func observe(_ db: Float) -> (speech: Bool, quiet: Bool) {
        floor = db < floor ? db : floor + (db - floor) * 0.01
        return (db >= max(floor + 6, -62), db <= floor + 3.2)
    }
}

/// Fixed 100 ms windows make cuts independent of microphone callback sizes.
public struct VoiceSegmenter: Sendable {
    private static let window = voiceRate / 10
    private static let minimum = 3 * voiceRate
    private static let maximum = 25 * voiceRate
    private static let quietWindows = 7
    private static let searchWindows = 10
    private var gate = SpeechGate()
    private var peak: Float = -100
    private var wordPositions: [Int] = []
    private var keptPhone = 0
    private var windows = 0
    private var speech = 0
    private var dropped = 0
    private var finishedStats: [String: JSONValue] = [:]
    private static let minimumSpeechWindows = 3
    private var speechWindows = 0
    private var pending: [Int16] = []
    private var recent: [(level: Float, speech: Bool)] = []
    private var quiet = 0
    private var start = 0
    private var scanned = 0

    public init() {}

    public mutating func noteWords(at position: Int) {
        guard position > (wordPositions.last ?? start) else { return }
        wordPositions.append(position)
    }

    private mutating func segment(endingAt end: Int, speechCount: Int) -> Range<Int>? {
        guard end > start else { return nil }
        defer { wordPositions.removeAll { $0 <= end } }
        if speechCount < Self.minimumSpeechWindows {
            // Early results may belong to the preceding segment.
            guard wordPositions.contains(where: { $0 > start + voiceRate && $0 <= end }) else {
                dropped += 1
                return nil
            }
            keptPhone += 1
        }
        return start..<end
    }

    public mutating func feed(_ samples: [Int16]) -> [Range<Int>] {
        pending.append(contentsOf: samples)
        var cuts: [Range<Int>] = []
        var offset = 0
        while offset + Self.window <= pending.count {
            let next = offset + Self.window
            let level = voiceDecibels(Array(pending[offset..<next]))
            offset = next
            scanned += Self.window
            let activity = gate.observe(level)
            let spoken = activity.speech
            windows += 1
            peak = max(peak, level)
            if spoken {
                speechWindows += 1
                speech += 1
            }
            recent.append((level, spoken))
            if recent.count > Self.searchWindows { recent.removeFirst() }
            quiet = activity.quiet ? quiet + 1 : 0
            let length = scanned - start
            let cut: Int
            if length >= Self.minimum && quiet >= Self.quietWindows {
                cut = scanned
            } else if length >= Self.maximum {
                let index = recent.indices.min { recent[$0].level < recent[$1].level } ?? 0
                cut = scanned - (recent.count - 1 - index) * Self.window
            } else { continue }
            let carried = recent.suffix((scanned - cut) / Self.window)
            let carriedSpeech = carried.filter { $0.speech }.count
            if let range = segment(endingAt: cut, speechCount: speechWindows - carriedSpeech) {
                cuts.append(range)
            }
            speechWindows = carriedSpeech
            start = cut
            if cut == scanned { quiet = 0 }
        }
        pending.removeFirst(offset)
        return cuts
    }

    /// sent counts completed binary sends on this connection, including the recognition fallback.
    public func endStats(sent: Int) -> JSONValue {
        var fields = finishedStats
        fields["sent"] = .number(Double(sent))
        return .object(fields)
    }

    public mutating func finish() -> Range<Int>? {
        let end = scanned + pending.count
        let tail = segment(endingAt: end, speechCount: speechWindows)
        let stats: [String: JSONValue] = [
            "windows": .number(Double(windows)), "speech": .number(Double(speech)),
            "dropped": .number(Double(dropped)), "kept_ph": .number(Double(keptPhone)),
            "peak_db": .number(Double(peak.rounded())), "floor_db": .number(Double(gate.floor.rounded()))
        ]
        self = Self()
        finishedStats = stats
        return tail
    }
}

public struct PauseWatch: Sendable {
    public enum Event: Equatable, Sendable { case quiet, speaking }

    private static let window = voiceRate / 10
    private var pending: [Int16] = []
    private var gate = SpeechGate()
    private var spoken = 0
    private var quiet = 0
    private var paused = false

    public init() {}

    public mutating func feed(_ samples: [Int16]) -> [Event] {
        pending.append(contentsOf: samples)
        var events: [Event] = []
        var offset = 0
        while offset + Self.window <= pending.count {
            let end = offset + Self.window
            let level = voiceDecibels(Array(pending[offset..<end]))
            offset = end
            let activity = gate.observe(level)
            quiet = activity.quiet ? quiet + 1 : 0
            if activity.speech {
                spoken += 1
                if paused {
                    events.append(.speaking)
                    paused = false
                }
            } else if spoken >= 3 && quiet >= 8 {
                events.append(.quiet)
                paused = true
                spoken = 0
            }
        }
        pending.removeFirst(offset)
        return events
    }
}

public func recognitionRestartDelay(heardWords: Bool, emptyInARow: Int, tasks: Int) -> Duration? {
    guard tasks < 30 else { return nil }
    if heardWords { return .zero }
    return emptyInARow < 3 ? .seconds(1) : nil
}

public struct PhoneRecognitionStats: Sendable {
    public var tasks = 0
    public var ends = 0
    public var lastError = 0
    public var onDevice = false
    public var parts = 0
    public var characters = 0
    public var pauses = 0
    public var channels = 0

    public init() {}

    public func endStats(segmenter: VoiceSegmenter, sent: Int, connectMS: Int, passMS: Int,
                         tries: Int, gainDB: Double) -> JSONValue {
        var fields = segmenter.endStats(sent: sent).object
        let integers = ["connect_ms": connectMS, "pass_ms": passMS, "tries": tries,
                        "ph_tasks": tasks, "ph_ends": ends, "ph_err": lastError, "ph_dev": onDevice ? 1 : 0,
                        "ph_parts": parts, "ph_chars": characters, "ph_quiet": pauses, "in_ch": channels]
        for (key, value) in integers { fields[key] = .number(Double(value)) }
        fields["gain_db"] = .number((gainDB * 10).rounded() / 10)
        return .object(fields)
    }
}
