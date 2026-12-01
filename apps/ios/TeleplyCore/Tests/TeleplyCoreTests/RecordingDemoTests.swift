import Foundation
import Synchronization
import Testing
import TeleplyDemo
import TeleplyIsland
import TeleplyModel
@testable import TeleplyState

private final class RecordingClock: Pacer, Sendable {
    private struct State {
        var elapsed: Duration = .zero
        var requested: Duration?
    }
    private let state = Mutex(State())
    var requested: Duration? { state.withLock { $0.requested } }
    func advance(_ seconds: Int) { state.withLock { $0.elapsed += .seconds(seconds) } }
    func wait(_ duration: Duration) async throws {
        let end = state.withLock {
            $0.requested = duration
            return $0.elapsed + duration
        }
        while state.withLock({ $0.elapsed < end }) {
            try Task.checkCancellation()
            await Task.yield()
        }
    }
}

@MainActor private final class RecordedCard: RecordingCard {
    var identity: IslandIdentity?
    var states: [IslandState] = []
    var alerts: [Bool] = []
    var closed = false
    func start(_ identity: IslandIdentity, _ state: IslandState) {
        self.identity = identity
        states.append(state)
    }
    func update(_ state: IslandState, alert: Bool) async {
        states.append(state)
        alerts.append(alert)
    }
    func close() async { closed = true }
}

@MainActor struct RecordingDemoTests {
    private func until(_ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !ready(), ContinuousClock.now < limit { await Task.yield() }
        try #require(ready())
    }

    @Test func timingAndAlerts() async throws {
        let clock = RecordingClock(), card = RecordedCard()
        var grants = 0
        let session = RecordingDemo(english: true, card: card, pacer: clock, now: { 100_000 }) { _ in
            grants += 1
            return { grants -= 1 }
        }
        defer { session.close() }
        try session.start()
        #expect(card.states.first?.turn == 60)
        #expect(clock.requested == nil)
        session.background()
        try await until { clock.requested == .seconds(6) }
        clock.advance(5)
        #expect(session.phase == .preparing)
        clock.advance(1)
        try await until { card.alerts == [true] && grants == 0 }
        #expect(session.world.store?.retryControl["questions"].array.first?["command"].string() == "npm test -- retry")
        session.answer(allow: true)
        try await until { card.alerts == [true, false] && clock.requested == .seconds(8) }
        #expect(session.world.store?.retryControl["running"].bool() == true)
        clock.advance(7)
        #expect(session.phase == .testing)
        clock.advance(1)
        try await until { card.alerts == [true, false, true] && grants == 0 }
        #expect(card.states.map(\.status) == [.working, .waiting, .working, .done])
        #expect(session.world.store?.retryMessages.last?["role"].string() == "assistant")
        #expect(session.world.store?.retryRow["status"].string() == "idle")
    }

    @Test func declineClosesCard() async throws {
        let clock = RecordingClock(), card = RecordedCard()
        let session = RecordingDemo(english: false, card: card, pacer: clock, now: { 100_000 }) { _ in {} }
        try session.start()
        session.background()
        try await until { clock.requested == .seconds(6) }
        clock.advance(6)
        try await until { card.states.last?.status == .waiting }
        session.answer(allow: false)
        try await until { card.closed }
        #expect(session.world.store?.retryRow["status"].string() == "stopped")
        #expect(session.world.store?.retryControl["questions"].array.isEmpty == true)
        #expect(card.alerts == [true])
    }

    @Test func restartingReplacesOnlyOwnedCard() async throws {
        let model = makeApp()
        let first = RecordedCard(), second = RecordedCard()
        model.openRecording(english: false, card: first) { _ in {} }
        model.setForeground(false)
        model.openRecording(english: true, card: second) { _ in {} }
        try await until { first.closed && model.screen == .chats && !model.busy }
        #expect(second.closed == false)
        #expect(model.recording?.phase == .preparing)
        #expect(model.chats.first { $0.id == DemoStore.retryID }?.status == "running")
        let identity = try #require(second.identity)
        let url = try #require(IslandURL.open(identity))
        let target = try #require(PushTarget(url: url))
        #expect(model.openRecordingLink(target))
        try await until { model.screen == .reading && !model.busy }
        #expect(model.chat?.id == DemoStore.retryID)
        model.leaveDemoForLogin()
        try await until { second.closed }
    }

    @Test func entryVisibility() {
        #expect(RecordingEntry.visible(debug: true, verifiedSandbox: false))
        #expect(RecordingEntry.visible(debug: false, verifiedSandbox: true))
        #expect(!RecordingEntry.visible(debug: false, verifiedSandbox: false))
        #expect(DemoStore(english: false).retryRow["status"].string() == "waiting")
    }
}
