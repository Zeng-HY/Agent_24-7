import Foundation
import Observation
import TeleplyModel

/// What was just said and is about to go out (docs/ios-desk/design.md §6): for three seconds it stands over the black bar and
/// can be stopped or changed, then it goes. One at a time; the next one sends the first at once. Words never get lost: what did
/// not go out stays here with the reason until somebody decides, or lies in the conversation's own box ([keep]).
@Observable
public final class SayBox {
    public enum Stage: Sendable, Equatable {
        /// The three seconds run; [Words.until] says when they end.
        case counting
        /// On its way to the computer.
        case going
        /// It did not get there, and why, in the phone's language.
        case failed(String)
    }

    public struct Words: Sendable, Equatable, Identifiable {
        /// The request's number, 32 hexadecimal digits: a second try is the same request, not another one.
        public let id: String
        public var target: SayTarget
        public var text: String
        public var stage: Stage
        /// This phone's clock, milliseconds.
        public var until: Int64
        /// A better transcript may still come; the words do not go before it is there or given up ([patience]).
        public var open: Bool
        var handBody: JSONValue?
        public internal(set) var uncertain = false

        public init(id: String, target: SayTarget, text: String, stage: Stage = .counting, until: Int64 = 0, open: Bool = false) {
            self.id = id
            self.target = target
            self.text = text
            self.stage = stage
            self.until = until
            self.open = open
        }
    }

    /// What got through a moment ago, for the bar's one line. Gone after two seconds.
    public struct Sent: Sendable, Equatable, Identifiable {
        public let id: String
        public var target: SayTarget
    }

    /// The stable address excludes changing titles, timestamps and progress.
    public struct Address: Hashable, Sendable {
        enum Destination: Hashable, Sendable {
            case chat(String, String)
            case answer(String, String)
            case hand(String, String, String)
            case fresh(String, String, Bool)
        }
        let scope: String
        let device: String
        let destination: Destination
    }

    public func address(_ target: SayTarget) -> Address? {
        guard let place = here() else { return nil }
        let destination: Address.Destination = switch target {
        case .chat(let item, let quote): .chat(item.key, quote)
        case .answer(let item, let qid): .answer(item.key, qid)
        case .hand(let item, let app, let quote): .hand(item.key, app, quote)
        case .fresh(let app, let folder, let loose): .fresh(app, folder, loose)
        }
        return Address(scope: place.scope, device: place.device, destination: destination)
    }

    /// Editing a lost receipt temporarily covers any unsent draft for the same recipient.
    private struct Draft {
        var text = ""
        var original: Words?
        var covered = ""
    }
    private var drafts: [Address: Draft] = [:]

    public subscript(address: Address) -> String {
        get { drafts[address]?.text ?? "" }
        set {
            if newValue.isEmpty && drafts[address]?.original == nil { drafts[address] = nil }
            else { drafts[address, default: Draft()].text = newValue }
        }
    }

    public func append(_ text: String, to target: SayTarget) {
        guard let key = address(target), !text.isEmpty else { return }
        self[key] = [self[key], text].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public func edit(_ current: Words) -> Bool {
        guard words == current, let key = address(current.target),
              places[current.id]?.scope == key.scope, places[current.id]?.device == key.device,
              let taken = take() else { return false }
        if taken.uncertain {
            drafts[key] = Draft(text: taken.text, original: taken, covered: self[key])
        } else {
            append(taken.text, to: taken.target)
        }
        return true
    }

    public func needsConfirmation(_ address: Address) -> Bool {
        guard let original = drafts[address]?.original else { return false }
        return original.text != self[address].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public func sendDraft(_ key: Address, to target: SayTarget, confirmed: Bool = false) -> Bool {
        guard address(target) == key, let draft = drafts[key],
              !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              confirmed || !needsConfirmation(key) else { return false }
        drafts[key] = draft.covered.isEmpty ? nil : Draft(text: draft.covered)
        if let original = draft.original, original.text == draft.text.trimmingCharacters(in: .whitespacesAndNewlines) {
            places[original.id] = here()
            words = original
            retry()
        } else {
            propose(target, draft.text, open: false, wait: false)
        }
        return true
    }

    /// 不发: the unsent words for this recipient go. What an edited lost receipt covered stands there again.
    public func drop(_ address: Address) {
        guard let draft = drafts[address] else { return }
        drafts[address] = draft.covered.isEmpty ? nil : Draft(text: draft.covered)
    }

    /// Save the actual wire payload before the first create, while the parent still has its original answer.
    func rememberHand(_ body: JSONValue, for id: String) {
        if words?.id == id { words?.handBody = body }
    }

    func uncertain(_ id: String) {
        if words?.id == id { words?.uncertain = true }
    }

    public private(set) var words: Words?
    public private(set) var sent: Sent?

    /// How long words can be taken back; how long changed words stand at least; how long a transcript is waited for.
    public static let wait = Duration.seconds(3)
    public static let again = Duration.seconds(1)
    public static let patience = Duration.seconds(12)

    /// Gives the words to the computer: nil when it took them, else why not (AppModel.deliver).
    @ObservationIgnored var deliver: (Words) async -> String? = { _ in nil }
    /// Puts words that cannot stay here into the box of the conversation they were for (AppModel.keepAsDraft).
    @ObservationIgnored var keep: (Words) -> Void = { _ in }
    @ObservationIgnored var here: () -> (scope: String, device: String)? = { nil }
    @ObservationIgnored var forget: (Words) -> Void = { _ in }
    /// Milliseconds the words can be taken back; only the simulated finger gets more than [wait] (LaunchOptions.unhurried).
    @ObservationIgnored public var stay: Int64 = 3_000
    /// A finger lies on the glass (HoldStage.touched): it may be on its way to 不发, so the words do not go from under it.
    @ObservationIgnored public var touched: () -> Bool = { false }
    private(set) var places: [String: (scope: String, device: String)] = [:]
    @ObservationIgnored private var proposed: Int64 = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var deliveries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored let newID: @Sendable () -> String

    init(pacer: any Pacer, now: @escaping @Sendable () -> Int64, newID: @escaping @Sendable () -> String) {
        self.pacer = pacer
        self.now = now
        self.newID = newID
    }

    /// The finger was lifted, or the send button tapped. [open]: the words may still get better ([improve], [settle]).
    /// [wait] false: typed words, sent with a tap of their own, go at once.
    public func propose(_ target: SayTarget, _ text: String, open: Bool, wait: Bool = true) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let old = words {
            switch old.stage {
            case .counting: go()
            case .failed: keep(old); places[old.id] = nil
            case .going: break
            }
        }
        proposed = now()
        let id = newID()
        places[id] = here()
        words = Words(id: id, target: target, text: clean, until: open ? 0 : proposed + stay, open: open)
        if wait { schedule() } else { go() }
    }

    private func schedule() {
        timer?.cancel()
        guard let current = words else { return }
        let deadline = current.open ? proposed + 12_000 : current.until
        timer = Task { [weak self, pacer, now] in
            let left = deadline - now()
            if left > 0 {
                do { try await pacer.wait(.milliseconds(left)) } catch { return }
            }
            // Three seconds more at most: a thumb that only lies there does not keep them for good.
            var rests = current.open ? 0 : 30
            while rests > 0, self?.touched() == true {
                do { try await pacer.wait(.milliseconds(100)) } catch { return }
                rests -= 1
            }
            guard !Task.isCancelled, let self, self.words?.id == current.id else { return }
            if current.open { self.settle() } else { self.go() }
        }
    }

    /// A better transcript of the same words. They stand at least [again] longer.
    public func improve(_ text: String) {
        guard words?.stage == .counting, words?.open == true else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { words?.text = clean }
    }

    /// Nothing gets better any more.
    public func settle() {
        guard words?.stage == .counting, words?.open == true else { return }
        words?.open = false
        words?.until = max(now() + 1_000, proposed + stay)
        schedule()
    }

    /// Another assistant or folder while the three seconds run.
    public func aim(_ target: SayTarget) {
        if words?.stage == .counting { words?.target = target }
    }

    /// 不发, or 改一下: the words are taken out and given back, and nothing goes out. Nil once they are on their way.
    @discardableResult
    public func take() -> Words? {
        guard let current = words, current.stage != .going else { return nil }
        timer?.cancel()
        if case .failed = current.stage, !current.uncertain { forget(current) }
        words = nil
        places[current.id] = nil
        return current
    }

    /// Now: a tap on the words, or the app leaves the front.
    public func go() {
        guard var current = words, current.stage != .going else { return }
        timer?.cancel()
        current.stage = .going
        current.open = false
        words = current
        let generation = generation
        deliveries[current.id] = Task { [self] in
            defer { deliveries[current.id] = nil }
            let origin = places[current.id], present = here()
            let reason: String?
            if origin?.scope != present?.scope || origin?.device != present?.device || generation != self.generation {
                reason = Labels.pick("电脑换了，没有发出去", english: "The computer changed; not sent")
            } else {
                reason = await deliver(current)
            }
            if let reason {
                if words?.id == current.id {
                    words?.stage = .failed(reason)
                    return
                }
                current.stage = .failed(reason)
                keep(current)
            } else {
                if words?.id == current.id { words = nil }
                if generation == self.generation { acknowledge(current) }
            }
            places[current.id] = nil
        }
    }

    private func acknowledge(_ current: Words) {
        sent = Sent(id: current.id, target: current.target)
        expiry?.cancel()
        expiry = Task { [weak self, pacer] in
            do { try await pacer.wait(.seconds(2)) } catch { return }
            if !Task.isCancelled, self?.sent?.id == current.id { self?.sent = nil }
        }
    }

    /// 再试: the same request once more.
    public func retry() {
        if case .failed = words?.stage { go() }
    }

    /// Another computer or account: nothing of the old one goes out any more; what stood here is kept as a draft.
    func clear() {
        generation += 1
        for delivery in deliveries.values { delivery.cancel() }
        timer?.cancel()
        expiry?.cancel()
        if let current = words, current.stage != .going {
            keep(current)
            places[current.id] = nil
        }
        words = nil
        sent = nil
    }
}
