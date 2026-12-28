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
    case ready(left: Int, maxRecording: Int, resumes: Bool = false)
    case segment(Int, String)
    case final(String, seconds: Double, left: Int, fixes: [VoiceFix] = [])
    case tidy(String, seconds: Double, fixes: [VoiceFix] = [])
    case tidyFailed(String)
    case error(String, message: String)

    public init?(_ value: JSONValue) {
        let text = value["text"].string()
        switch value["type"].string() {
        case "ready": self = .ready(left: value["left_s"].int(), maxRecording: value["max_rec_s"].int(), resumes: value["resume"].int() == 1)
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

    mutating func observe(_ db: Float) -> (speech: Bool, quiet: Bool, sound: Bool) {
        floor = db < floor ? db : floor + (db - floor) * 0.01
        return (db >= max(floor + 6, -62), db <= floor + 3.2, db > floor + 3.2 && db >= -62)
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
    private static let minimumSoundWindows = 5
    private static let minimumSoundRange: Float = 4
    private var keptSound = 0
    /// This segment's windows so far: the level, and whether it was above the quiet line.
    private var segmentWindows: [(level: Float, sound: Bool)] = []

    /// Soft speech on a quiet microphone: at least 5 windows above the quiet line, and levels that move (4 dB or more
    /// between the loudest and the quietest window); a steady fan or hum does not.
    private static func softSpeech(_ windows: ArraySlice<(level: Float, sound: Bool)>) -> Bool {
        guard windows.filter({ $0.sound }).count >= minimumSoundWindows,
              let high = windows.map({ $0.level }).max(), let low = windows.map({ $0.level }).min() else { return false }
        return high - low >= minimumSoundRange
    }

    public init() {}

    public mutating func noteWords(at position: Int) {
        guard position > (wordPositions.last ?? start) else { return }
        wordPositions.append(position)
    }

    private mutating func segment(endingAt end: Int, speechCount: Int, soft: Bool) -> Range<Int>? {
        guard end > start else { return nil }
        defer { wordPositions.removeAll { $0 <= end } }
        if speechCount < Self.minimumSpeechWindows {
            // Early results may belong to the preceding segment.
            if wordPositions.contains(where: { $0 > start + voiceRate && $0 <= end }) {
                keptPhone += 1
            } else if soft {
                // 12-06, iPad: 33 of 74 s were taken for silence; soft speech sits between the quiet and speech lines.
                keptSound += 1
            } else {
                dropped += 1
                return nil
            }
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
            segmentWindows.append((level, activity.sound))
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
            let own = segmentWindows.dropLast(carried.count)
            if let range = segment(endingAt: cut, speechCount: speechWindows - carriedSpeech, soft: Self.softSpeech(own)) {
                cuts.append(range)
            }
            speechWindows = carriedSpeech
            segmentWindows = Array(segmentWindows.suffix(carried.count))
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
        let tail = segment(endingAt: end, speechCount: speechWindows, soft: Self.softSpeech(segmentWindows[...]))
        let stats: [String: JSONValue] = [
            "windows": .number(Double(windows)), "speech": .number(Double(speech)),
            "dropped": .number(Double(dropped)), "kept_ph": .number(Double(keptPhone)),
            "kept_snd": .number(Double(keptSound)),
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

/// 0.3.0 servers (ready.resume = 1): a new connection of the same recording sends the words of the segments already
/// transcribed, from seq 0 on without a gap, and their seconds; uploading carries on at [next]. nil when seq 0 has no
/// words back yet.
public func cloudResume(parts: [Int: String], seconds: [Double]) -> (frame: JSONValue, next: Int)? {
    var next = 0
    while next < 120, next < seconds.count, parts[next] != nil { next += 1 }
    guard next > 0 else { return nil }
    let texts = (0..<next).map { JSONValue.string(String((parts[$0] ?? "").prefix(2000))) }
    let total = (seconds[0..<next].reduce(0, +) * 10).rounded(.down) / 10
    return (.object(["type": .string("resume"), "parts": .array(texts), "seconds": .number(total)]), next)
}

/// The wait before the next connection while the network is down: 1, 2, 4, 8, then 10 s.
public func cloudReconnectDelay(attempt: Int) -> Duration {
    switch attempt {
    case ...1: .seconds(1)
    case 2: .seconds(2)
    case 3: .seconds(4)
    case 4: .seconds(8)
    default: .seconds(10)
    }
}

/// The language the iPhone's own recogniser should use for words like [text] (what Pro sent back): en-US when it
/// is mostly English words, zh-CN when mostly Han characters, nil when mixed or under 8 of them in all.
public func phoneRecognizerLanguage(for text: String) -> String? {
    var han = 0
    var words = 0
    var inWord = false
    for scalar in text.unicodeScalars {
        let value = scalar.value
        let latin = (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
        if latin && !inWord { words += 1 }
        inWord = latin
        if (0x3400...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) { han += 1 }
    }
    let total = han + words
    guard total >= 8 else { return nil }
    let share = Double(han) / Double(total)
    if share < 0.25 { return "en-US" }
    if share > 0.75 { return "zh-CN" }
    return nil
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
    public var defaultMode = false
    public var english = false

    public init() {}

    public func endStats(segmenter: VoiceSegmenter, sent: Int, connectMS: Int, passMS: Int,
                         tries: Int, gainDB: Double, reconnects: Int = 0) -> JSONValue {
        var fields = segmenter.endStats(sent: sent).object
        let integers = ["connect_ms": connectMS, "pass_ms": passMS, "tries": tries,
                        "ph_tasks": tasks, "ph_ends": ends, "ph_err": lastError, "ph_dev": onDevice ? 1 : 0,
                        "ph_parts": parts, "ph_chars": characters, "ph_quiet": pauses, "in_ch": channels,
                        "rc": reconnects, "mic_def": defaultMode ? 1 : 0, "ph_en": english ? 1 : 0]
        for (key, value) in integers { fields[key] = .number(Double(value)) }
        fields["gain_db"] = .number((gainDB * 10).rounded() / 10)
        return .object(fields)
    }
}
