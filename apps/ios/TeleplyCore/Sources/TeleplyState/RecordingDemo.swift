import Foundation
import TeleplyDemo
import TeleplyIsland
import TeleplyModel

/// One locally owned activity per recording. Its adapter keeps the ActivityKit handle.
@MainActor public protocol RecordingCard: AnyObject {
    func start(_ identity: IslandIdentity, _ state: IslandState) throws
    func update(_ state: IslandState, alert: Bool) async
    func close() async
}

public enum RecordingEntry {
    public nonisolated static func visible(debug: Bool, verifiedSandbox: Bool) -> Bool {
        debug || verifiedSandbox
    }
}

@MainActor public final class RecordingDemo {
    public typealias Grant = @MainActor (@escaping @MainActor @Sendable () -> Void) -> (@MainActor () -> Void)
    let sample: DemoStore
    let world: DemoWorld
    private let card: any RecordingCard
    private let pacer: any Pacer
    private let now: @Sendable () -> Int64
    private let grant: Grant
    private var timer: Task<Void, Never>?
    private var release: (@MainActor () -> Void)?
    private var deadline: Int64?
    private var closed = false
    private(set) var phase = RecordingPhase.preparing
    var changed: (() -> Void)?

    init(english: Bool, card: any RecordingCard, pacer: any Pacer,
         now: @escaping @Sendable () -> Int64, grant: @escaping Grant) {
        sample = DemoStore(english: english, recordingTurn: Int(now() / 1000) - 40)
        world = DemoWorld(store: sample)
        self.card = card
        self.pacer = pacer
        self.now = now
        self.grant = grant
    }

    func start() throws {
        let pc = sample.recordingComputer
        try card.start(IslandIdentity(device: pc.id, app: "codex", chat: DemoStore.retryID,
                                      computer: pc.label, title: sample.approvalTitle), state(.working))
    }

    private func state(_ status: IslandStatus) -> IslandState {
        let waiting = status == .waiting
        let seconds = Int(now() / 1000)
        return IslandState(status: status, since: phase == .preparing ? sample.turn : seconds,
                           turn: sample.turn, askType: waiting ? "permission" : nil,
                           choices: waiting ? 2 : nil, askText: waiting ? sample.approvalNotice :
                            (status == .done ? sample.recordingDoneNotice : sample.recordingWorkingNotice),
                           step: status == .working ? "run" : nil, ended: status == .done ? seconds : nil)
    }

    func background() {
        guard !closed, phase == .preparing, deadline == nil else { return }
        schedule(after: 6)
    }

    func resume() {
        guard !closed, let deadline, timer == nil else { return }
        arm(milliseconds: max(0, deadline - now()))
    }

    func answer(allow: Bool) {
        guard !closed, phase == .waiting else { return }
        releaseGrant()
        change(allow ? .testing : .stopped)
        if allow {
            let working = state(.working)
            schedule(after: 8)
            Task {
                guard !closed, phase == .testing else { return }
                await card.update(working, alert: false)
            }
        } else { close() }
    }

    private func change(_ next: RecordingPhase) {
        phase = next
        world.setRecordingPhase(next)
        changed?()
    }

    private func schedule(after seconds: Int64) {
        deadline = now() + seconds * 1000
        arm(milliseconds: seconds * 1000)
    }

    private func arm(milliseconds: Int64) {
        release = grant { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
            self?.releaseGrant()
        }
        let expected = phase
        timer = Task {
            do { try await pacer.wait(.milliseconds(milliseconds)) } catch { return }
            guard !Task.isCancelled, !closed, phase == expected else { return }
            deadline = nil
            let next: RecordingPhase = expected == .preparing ? .waiting : .done
            change(next)
            await card.update(state(next == .waiting ? .waiting : .done), alert: true)
            if phase == next {
                releaseGrant()
                timer = nil
            }
        }
    }

    private func releaseGrant() {
        release?()
        release = nil
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        timer = nil
        releaseGrant()
        Task { await card.close() }
    }
}

extension AppModel {
    public func openRecording(english: Bool, card: any RecordingCard, grant: @escaping RecordingDemo.Grant) {
        let session = RecordingDemo(english: english, card: card, pacer: services.pacer,
                                    now: services.now, grant: grant)
        openDemo(transport: DemoTransport(world: session.world))
        recording = session
        let computer = session.sample.recordingComputer
        account = Account(devices: [computer], email: "")
        listSource = "all"
        listStatus = "all"
        listSort = "updated"
        session.changed = { [weak self, weak session] in
            guard let self, let session, self.recording === session,
                  let store = session.world.store else { return }
            guard let row = try? parseChat(store.retryRow) else { return }
            if let index = self.chats.firstIndex(where: { $0.id == row.id && $0.app == row.app }) {
                self.chats[index] = row
            }
            guard self.screen == .reading, self.chat?.id == row.id, self.app == row.app,
                  self.device?.id == computer.id else { return }
            self.chat = row
            self.messages = store.retryMessages.compactMap { try? parseMessage($0) }
            let key = ChatKey(scope: self.scope, device: computer.id, app: row.app, chat: row.id)
            self.conversation.applyState(key, store.retryControl)
        }
        select(computer)
        do { try session.start() } catch { self.error = describe(error) }
    }

    public func openRecordingLink(_ target: PushTarget) -> Bool {
        guard let recording, target.device == recording.sample.recordingComputer.id,
              target.chat == DemoStore.retryID, target.app == "codex" else { return false }
        if let row = try? parseChat(recording.world.store?.retryRow ?? .null) { open(row) }
        return true
    }

    public func answerRecording(_ question: String, allow: Bool) -> Bool {
        guard let recording, question == "retry-tests", app == "codex", chat?.id == DemoStore.retryID else { return false }
        recording.answer(allow: allow)
        return true
    }
}
