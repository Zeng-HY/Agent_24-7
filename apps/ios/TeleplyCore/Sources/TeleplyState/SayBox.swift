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

        public init(id: String, target: SayTarget, text: String, stage: Stage = .counting, until: Int64 = 0, open: Bool = false) {
            self.id = id
            self.target = target
            self.text = text
            self.stage = stage
            self.until = until
            self.open = open
        }
    }

    /// What got through a moment ago, for the bar's one line. Gone after four seconds.
    public struct Sent: Sendable, Equatable, Identifiable {
        public let id: String
        public var target: SayTarget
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
    public func propose(_ target: SayTarget, _ text: String, open: Bool, wait: Bool = true) {}

    /// A better transcript of the same words. They stand at least [again] longer.
    public func improve(_ text: String) {}

    /// Nothing gets better any more.
    public func settle() {}

    /// Another assistant or folder while the three seconds run.
    public func aim(_ target: SayTarget) {}

    /// 不发, or 改一下: the words are taken out and given back, and nothing goes out. Nil once they are on their way.
    @discardableResult
    public func take() -> Words? { nil }

    /// Now: a tap on the words, or the app leaves the front.
    public func go() {}

    /// 再试: the same request once more.
    public func retry() {}

    /// Another computer or account: nothing of the old one goes out any more; what stood here is kept as a draft.
    func clear() {}
}
