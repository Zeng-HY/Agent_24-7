import Foundation
import Observation
import TeleplyModel

/// What this phone remembers of each computer's first page (docs/ios-desk/design.md §3.6): the rows as they last stood, so that
/// the page is there the moment the app opens, and the face of each paper, because a record leaves the computer's memory a day
/// after it was looked at. Names, times, numbers and kinds only: no sentence of an answer is ever kept (spec B01).
@Observable
public final class PaperShelf {
    /// The rows as they last stood: `live` is empty and so is every `line`. Not `ready` when nothing is kept.
    public private(set) var book = DeskBook()
    /// By a conversation's key.
    public private(set) var faces: [String: PaperFace] = [:]
    /// The computer had no such page when it was last asked: an older one.
    public private(set) var older = false

    @ObservationIgnored let store: LocalStore?
    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let now: @Sendable () -> Int64

    init(store: LocalStore?, pacer: any Pacer, now: @escaping @Sendable () -> Int64) {
        self.store = store
        self.pacer = pacer
        self.now = now
    }

    /// Called with every change of the page; does something only when the account or the computer changed. "" forgets what is
    /// shown. [store] false: the demo, whose memory lives as long as the app.
    func bind(scope: String, device: String, store: Bool) {}

    /// The computer's picture changed: remembered a moment later, at most every ten seconds.
    func note(_ book: DeskBook, offered: Bool?, record: (String) -> DeskRecord?) {}
}
