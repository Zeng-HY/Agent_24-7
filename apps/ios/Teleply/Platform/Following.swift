import SwiftUI
import TeleplyModel

/// An experiment: the way that led to the first drawing of each part since the app began.
@MainActor private var seen: Set<String> = []
@MainActor @discardableResult func first(_ who: String) -> Int {
    #if DEBUG
    if seen.insert(who).inserted { Stalls.deep("FIRST \(who)") }
    #endif
    return 0
}

/// An experiment: which part of a page is drawn with which conversation, and when it is told of another one.
@MainActor @discardableResult func drawn(_ who: String, _ key: ChatKey?) -> Int {
    #if DEBUG
    Stalls.note("PAGE \(Date().timeIntervalSince1970) \(who) drawn with \(key.map { $0.app + ":" + $0.chat } ?? "none")")
    if who == "photos", key?.chat == "@new" { Stalls.deep("STALE photos") }
    #endif
    return 0
}
@MainActor func told(_ who: String, _ old: ChatKey?, _ new: ChatKey?, _ more: String = "") {
    #if DEBUG
    Stalls.note("PAGE \(Date().timeIntervalSince1970) \(who) TOLD \(old.map { $0.app + ":" + $0.chat } ?? "none") -> \(new.map { $0.app + ":" + $0.chat } ?? "none") \(more)")
    #endif
}

extension View {
    /// `onChange(of:initial:)` for a value put together from many that change one right after the other. From one frame to the next SwiftUI
    /// runs an `onChange` twice at most and leaves out the rest. When that was the last change, the main page stood without its
    /// conversations until something else happened (12-30). Here the last value always arrives, at worst a moment later.
    func following<Value: Equatable>(_ value: Value, _ action: @escaping (_ old: Value, _ new: Value) -> Void) -> some View {
        modifier(Following(value: value, action: action))
    }
}

private struct Following<Value: Equatable>: ViewModifier {
    let value: Value
    let action: (Value, Value) -> Void
    @State private var place = FollowedPlace<Value>()

    func body(content: Content) -> some View {
        // A body is always drawn anew; only what should come after it may be left out.
        let _ = place.expect(value, action)
        content.onChange(of: value, initial: true) { _, new in place.take(new) }
    }
}

@MainActor private final class FollowedPlace<Value: Equatable> {
    private var taken: Value?
    private var newest: Value?
    private var action: ((Value, Value) -> Void)?
    private var looking = false

    func expect(_ value: Value, _ action: @escaping (Value, Value) -> Void) {
        newest = value
        self.action = action
        guard !looking, let taken, taken != value else { return }
        looking = true
        Task { look() }
    }

    func take(_ value: Value) {
        let old = taken ?? value
        taken = value
        action?(old, value)
    }

    private func look() {
        looking = false
        guard let newest, newest != taken else { return }
        #if DEBUG
        Stalls.note("LATE \(Date().timeIntervalSince1970) \(Value.self)")
        #endif
        take(newest)
    }
}
