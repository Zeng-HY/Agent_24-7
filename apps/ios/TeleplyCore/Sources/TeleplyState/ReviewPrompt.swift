import Foundation
import Observation

/// The App Store's own rating prompt (12-04): asked for at most once per app version, after this phone got three
/// things through to the computer: a reply the computer took, or an approval or answer it accepted. Apple decides
/// whether the prompt really shows (a few times a year at most, never in TestFlight builds); the app only names the
/// moment. The count is kept on this phone across launches. The local demo never counts (AppModel.noteSuccess).
@Observable
public final class ReviewPrompt {
    public static let needed = 3
    static let countKey = "teleply.review.successes"
    static let askedKey = "teleply.review.asked_version"

    let defaults: UserDefaults
    let version: String
    /// True once the moment came: the screen asks StoreKit, then calls `shown()`.
    public private(set) var due = false

    public init(defaults: UserDefaults = .standard,
                version: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "") {
        self.defaults = defaults
        self.version = version
    }

    /// One more reply or approval went through.
    public func succeeded() {
        guard !version.isEmpty, !due, defaults.string(forKey: Self.askedKey) != version else { return }
        let count = defaults.integer(forKey: Self.countKey) + 1
        defaults.set(count, forKey: Self.countKey)
        if count >= Self.needed { due = true }
    }

    /// The prompt was asked for: not again in this version, and the next version counts from zero.
    public func shown() {
        due = false
        defaults.set(version, forKey: Self.askedKey)
        defaults.set(0, forKey: Self.countKey)
    }
}
