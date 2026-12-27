import Foundation
import TeleplyModel

/// The made-up world of the phone's own first page (docs/ios-desk/design.md §9): what a 0.29 computer would send about it, and
/// what happens when it is asked something. Nothing in it is anybody's.
public final class DemoDesk: Sendable {
    public let english: Bool

    public init(english: Bool = false) {
        self.english = english
    }
}
