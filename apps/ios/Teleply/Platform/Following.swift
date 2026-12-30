import SwiftUI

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
        content.onChange(of: value, initial: true) { place.take() }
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

    /// SwiftUI may also call late, with a value that is no longer true. What counts is the one drawn last.
    func take() {
        guard let newest else { return }
        let old = taken ?? newest
        taken = newest
        action?(old, newest)
    }

    private func look() {
        looking = false
        guard newest != taken else { return }
        #if DEBUG
        Stalls.note("LATE \(Date().timeIntervalSince1970) \(Value.self)")
        #endif
        take()
    }
}
