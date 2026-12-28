import Foundation
import Testing
@testable import TeleplyState

/// The App Store rating prompt's moment (12-04): three replies or approvals that got through, once a version.
@MainActor
struct ReviewPromptTests {
    func freshDefaults() -> UserDefaults {
        let name = "teleply-review-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func threeSuccessesAskOnceAVersion() {
        let defaults = freshDefaults()
        let first = ReviewPrompt(defaults: defaults, version: "1.0.1")
        first.succeeded()
        first.succeeded()
        #expect(!first.due)
        first.succeeded()
        #expect(first.due)
        first.shown()
        #expect(!first.due)
        for _ in 0..<5 { first.succeeded() }
        #expect(!first.due)
        // The same version after a restart was asked already.
        let again = ReviewPrompt(defaults: defaults, version: "1.0.1")
        for _ in 0..<3 { again.succeeded() }
        #expect(!again.due)
        // The next version counts from zero.
        let next = ReviewPrompt(defaults: defaults, version: "1.0.2")
        next.succeeded()
        next.succeeded()
        #expect(!next.due)
        next.succeeded()
        #expect(next.due)
    }

    @Test func theCountOutlivesARestart() {
        let defaults = freshDefaults()
        let before = ReviewPrompt(defaults: defaults, version: "1.0.1")
        before.succeeded()
        before.succeeded()
        let after = ReviewPrompt(defaults: defaults, version: "1.0.1")
        #expect(!after.due)
        after.succeeded()
        #expect(after.due)
    }

    @Test func withoutAVersionItNeverAsks() {
        let prompt = ReviewPrompt(defaults: freshDefaults(), version: "")
        for _ in 0..<5 { prompt.succeeded() }
        #expect(!prompt.due)
    }
}
