import Foundation
import TeleplyIsland

/// 语音提问, the system key: one press to speak, the next to send. What it goes by, without microphone, screen or network.
public enum VoiceKey {
    public enum Press: Equatable, Sendable { case begin, finish, sendNow, ignore }

    /// What a press does while the question before stands at [phase]. [since]: the time since the press before; the system can
    /// deliver one press twice.
    public static func press(on phase: VoicePhase?, since: Duration) -> Press {
        guard let phase else { return .begin }
        guard since >= .milliseconds(650) else { return .ignore }
        switch phase {
        case .preparing, .recording: return .finish
        case .reading: return .ignore
        case .counting: return .sendNow
        case .sending, .sent, .kept, .failed: return .begin
        }
    }

    /// What ended a recording.
    public enum End: Equatable, Sendable {
        /// The key once more, or the gold button.
        case pressed
        /// ✕.
        case dropped
        /// The microphone never gave a sound.
        case noSound
        /// Sound, and nobody spoke.
        case nothing
        /// Nobody can make out what is said.
        case deaf
        /// Somebody spoke, then nobody for a minute.
        case silence
        case limit
        /// The sound stopped coming.
        case stalled
        /// A call, an alarm or another app took the microphone.
        case interrupted

        /// Only somebody who said so sends. Everything else that was said is kept, not thrown away.
        public var sends: Bool { self == .pressed }
        public var keeps: Bool {
            switch self {
            case .silence, .limit, .stalled, .interrupted: true
            case .pressed, .dropped, .noSound, .nothing, .deaf: false
            }
        }
    }

    /// Listens for the ends nobody pressed.
    public struct Watch: Sendable {
        public static let firstSound = Duration.seconds(3)
        public static let gap = Duration.seconds(3)
        public static let nothing = Duration.seconds(20)
        public static let silence = Duration.seconds(60)
        public static let limit = Duration.seconds(300)

        private let began: ContinuousClock.Instant
        private var sound: ContinuousClock.Instant?
        private var spoken: ContinuousClock.Instant?
        private var gate = SpeechGate()
        private var rest: [Int16] = []
        private var loud = 0

        public init(began: ContinuousClock.Instant = .now) { self.began = began }

        /// A microphone hears something in the quietest room; one that the system keeps shut gives nothing, or nothing but zeros.
        public var heard: Bool { sound != nil }
        public var spoke: Bool { spoken != nil }

        public mutating func feed(_ samples: [Int16], at now: ContinuousClock.Instant = .now) {
            guard samples.contains(where: { $0 != 0 }) else { return }
            sound = now
            rest += samples
            let window = voiceRate / 10
            while rest.count >= window {
                let speech = gate.observe(voiceDecibels(Array(rest.prefix(window)))).speech
                rest.removeFirst(window)
                guard speech else { continue }
                loud += 1
                // A click or a cough is no word.
                if loud >= 3 { spoken = now }
            }
        }

        /// A recogniser made out a word: a soft voice counts too.
        public mutating func words(at now: ContinuousClock.Instant = .now) { spoken = now }

        public func end(at now: ContinuousClock.Instant = .now) -> End? {
            guard let sound else { return now - began >= Self.firstSound ? .noSound : nil }
            if now - began >= Self.limit { return .limit }
            if now - sound >= Self.gap { return .stalled }
            guard let spoken else { return now - began >= Self.nothing ? .nothing : nil }
            return now - spoken >= Self.silence ? .silence : nil
        }
    }

    /// Whether the microphone may be opened while the app is not in front. Nobody but the system knows: some versions of iOS refuse.
    /// Refused twice by the same system and the same app, the key opens the app at once instead of trying a third time, for a day.
    public struct Behind: Codable, Equatable, Sendable {
        static let life = 86_400.0

        public private(set) var system: String
        public private(set) var refusals = 0
        /// The last time, in seconds since 1970.
        public private(set) var at = 0.0

        public init(system: String) { self.system = system }

        public var worthTrying: Bool { refusals < 2 }

        public mutating func refused(on system: String, at now: Double) {
            self = known(on: system, at: now)
            refusals += 1
            at = now
        }

        /// What is known of [system]. A new version starts afresh, and so does another day: it may only have been a bad moment.
        public func known(on system: String, at now: Double) -> Behind {
            self.system == system && (0..<Self.life).contains(now - at) ? self : Behind(system: system)
        }
    }
}
