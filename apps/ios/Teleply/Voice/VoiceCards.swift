// ActivityKit's `Activity` is not Sendable-annotated in this SDK; every call here stays on the main actor anyway (as in Island.swift).
@preconcurrency import ActivityKit
import Foundation
import TeleplyIsland

/// The cards of 语音提问 on the Dynamic Island and the lock screen. What happens to them happens in the order it was asked for.
final class VoiceCards {
    private var cards: [String: Activity<VoiceAttributes>] = [:]
    private var last: Task<Void, Never>?
    /// How many there were. Of two at a time the newer one is on the island.
    private var count = 0

    /// Those of an earlier run of the app: nobody listens behind them any more. What did not go out may lie on the lock screen for its
    /// ten minutes.
    static func clearLeftovers() {
        for card in Activity<VoiceAttributes>.activities where card.activityState == .active || card.activityState == .stale {
            Task { await card.end(nil, dismissalPolicy: .immediate) }
        }
    }

    var allowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func show(_ session: String, _ state: VoiceCardState, swiped: @escaping @MainActor () -> Void) throws {
        count += 1
        let card = try Activity.request(attributes: VoiceAttributes(session: session), content: content(state), pushType: nil)
        cards[session] = card
        Task { [weak self] in
            for await state in card.activityStateUpdates where state == .dismissed || state == .ended {
                // One that the app has taken away itself is not among them any more.
                if self?.cards.removeValue(forKey: session) != nil, state == .dismissed { swiped() }
                return
            }
        }
    }

    func update(_ session: String, _ state: VoiceCardState, aloud: Bool) {
        guard let card = cards[session] else { return }
        let next = content(state)
        // The island shows the card itself; these words are for the watch.
        let alert = aloud ? AlertConfiguration(title: "\(VoiceCardWords.title)", body: "\(state.note ?? VoiceCardWords.state(state.phase))", sound: .default) : nil
        then { await card.update(next, alertConfiguration: alert) }
    }

    /// [state] stays on the lock screen for ten minutes; without it the card goes at once.
    func end(_ session: String, _ state: VoiceCardState?) {
        let kept = cards.removeValue(forKey: session)
        guard let card = kept ?? Activity<VoiceAttributes>.activities.first(where: { $0.attributes.session == session }) else { return }
        guard let state else { return then { await card.end(nil, dismissalPolicy: .immediate) } }
        let next = content(state)
        then { await card.end(next, dismissalPolicy: .after(Date().addingTimeInterval(600))) }
    }

    /// One step after the other. The app may be about to sleep when the last one comes: it stays awake until that is done.
    private func then(_ step: @escaping @MainActor () async -> Void) {
        let before = last, release = BackgroundTime.begin {}
        last = Task {
            await before?.value
            await step()
            release()
        }
    }

    /// An app that went away with the recording cannot say so any more: the card then says it by itself.
    private func content(_ state: VoiceCardState) -> ActivityContent<VoiceCardState> {
        let life: TimeInterval? = state.phase.over ? nil : state.phase.listening ? 25 : 45
        return ActivityContent(state: state, staleDate: life.map { Date().addingTimeInterval($0) }, relevanceScore: 1_000 + Double(count))
    }
}
