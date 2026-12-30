import Foundation

/// What a system key, the Action button or Siri asked for: kept while the app comes up, carried out once, and dropped after half a
/// minute. It is never a lasting command. Time goes on while the phone sleeps.
public struct ControlHandoff: Sendable {
    public struct Request: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let action: String
        let started: ContinuousClock.Instant
        /// Carried out inside the panel of a new conversation.
        public var isInput: Bool { ["newChat", "camera", "photos"].contains(action) }
    }

    /// 打开遥应 only brings the app to the front. "place" comes from a tap on a spoken question, not from a key: its conversation.
    public static let actions: Set<String> = ["open", "newChat", "camera", "photos", "resume", "pending", "running", "place"]
    static let life = Duration.seconds(30)

    /// Waits until the app is ready for it.
    public private(set) var pending: Request?
    private var last: Request?

    public init() {}

    public mutating func cancel() { pending = nil }

    /// The newest one counts. The system can deliver one press twice.
    public mutating func submit(_ action: String, now: ContinuousClock.Instant = .now) {
        guard Self.actions.contains(action) else { return }
        if let last, last.action == action, now - last.started < .milliseconds(800) { return }
        let request = Request(id: UUID(), action: action, started: now)
        last = request
        pending = action == "open" ? nil : request
    }

    /// How long the one that waits has been waiting. Nil when none does, or not any more.
    public mutating func age(now: ContinuousClock.Instant = .now) -> Duration? {
        guard let request = pending else { return nil }
        let age = now - request.started
        guard age < Self.life else {
            cancel()
            return nil
        }
        return age
    }

    /// Its turn, once.
    public mutating func take() -> Request? {
        defer { cancel() }
        return pending
    }
}

/// How far the app is on its way in.
public enum Entrance: Equatable, Sendable {
    /// It still asks the service who is signed in and which computer it was.
    case opening
    /// Signed in, with a computer.
    case open
    /// Somebody has to sign in or choose a computer first, and the page on screen says so.
    case closed
}

extension AppModel {
    public var entrance: Entrance {
        if hasComputer, screen == .chats || screen == .reading || screen == .devices { return .open }
        return busy || screen == .launch ? .opening : .closed
    }
}

/// What the voice key finds, whatever page is on screen.
enum VoiceWay: Equatable, Sendable {
    /// There is a computer, or the app is on its way to one.
    case open
    /// Signed in on this phone, and the service or the computer is out of reach: what is said waits.
    case away
    case signedOut
    case noComputer
}

extension AppModel {
    /// Somebody is signed in and has a computer, on whatever page.
    var hasComputer: Bool { (account != nil || fixture) && device != nil && !expired }

    var voiceWay: VoiceWay {
        if expired { return .signedOut }
        if hasComputer || busy || screen == .launch { return .open }
        guard account != nil else { return error != nil && signInKept ? .away : .signedOut }
        return absent == nil ? .noComputer : .away
    }

    /// Whether this phone still has the sign-in the service could not be asked about. A locked phone cannot say.
    private var signInKept: Bool {
        do { return try services.vault.read(origin.key) != nil } catch { return true }
    }

    /// Once more to the service or the computer that could not be reached, as at launch; only nobody is signed out for a moment, which
    /// would throw away what is just being said.
    func findComputer() {
        guard !busy else { return }
        guard account != nil else { return start() }
        operation { [weak self] g in
            guard let self else { return }
            let latest = try await self.client.account()
            guard self.current(g) else { return }
            self.account = latest
            if let computer = latest.devices.first(where: { $0.id == self.absent }), computer.connectable { self.select(computer) }
        }
    }
}

/// What stands between a request and its turn, and what is done about it. A press is never lost without a word: it waits for what is
/// over in a moment, puts away what only lies on top, and says why when neither helps.
public struct ControlStage: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case wait, clear, go, drop
        case refuse(Refusal)
    }

    public enum Refusal: Equatable, Sendable {
        /// The microphone is open; the words come first.
        case recording
        /// Something is on its way that must not be cut off.
        case busy
    }

    /// The window is in front.
    public var active = true
    public var entrance = Entrance.open
    /// A page is just coming up or going away.
    public var moving = false
    public var recording = false
    /// A question of the app or of the system is on screen.
    public var asking = false
    public var sending = false
    /// A page over the pages that can be put away.
    public var covered = false
    /// A page over the pages that has to be finished by hand.
    public var locked = false
    static let patience = Duration.seconds(5)

    public init() {}

    /// [held]: how long something has been on its way.
    public func step(held: Duration = .zero) -> Step {
        guard active, entrance != .opening else { return .wait }
        guard entrance == .open else { return .drop }
        if recording { return .refuse(.recording) }
        if moving || asking { return .wait }
        if sending { return held < Self.patience ? .wait : .refuse(.busy) }
        if locked { return .refuse(.busy) }
        return covered ? .clear : .go
    }
}
