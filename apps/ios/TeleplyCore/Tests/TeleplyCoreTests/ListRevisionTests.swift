import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private struct RevisionPacer: Pacer {
    let waits = Mutexed<[Duration]>([])

    func wait(_ duration: Duration) async throws {
        waits.withLock { $0.append(duration) }
        if duration == .seconds(3) || duration == .seconds(1) { try await FastPacer().wait(duration) }
        else { try await IdlePacer().wait(duration) }
    }
}

private actor RevisionListTransport: RelayTransport {
    let demo = WatchedTransport()
    var revision: Int?
    private(set) var checks = 0
    private(set) var reads = 0

    init(_ revision: Int?) { self.revision = revision }
    func change() { revision = 2 }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.url.path.hasSuffix("/api/status"), queryValue(request, "list") == "1" {
            checks += 1
            if let revision { return .json("{\"ok\":true,\"list_revision\":\(revision)}") }
            return .json(#"{"ok":true,"ui_version":"0.8"}"#)
        }
        if request.url.path.hasSuffix("/api/chats") {
            reads += 1
            if revision == 2 {
                return .json(#"{"items":[{"id":"demo","app":"codex","title":"Revised"}],"has_more":false}"#)
            }
        }
        return try await demo.send(request)
    }
}

@MainActor
struct ListRevisionTests {
    /// With all the other tests at once a moment can take seconds.
    private func asked(_ server: RevisionListTransport, _ times: Int) async throws {
        for _ in 0..<500 {
            if await server.checks >= times { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func firstAskComesAtOnce() async throws {
        let server = RevisionListTransport(1)
        let model = makeSideBySideApp(transport: server, pacer: IdlePacer())
        model.listJustRead = true
        await signInOnA(model)
        defer { model.setForeground(false) }
        // Its clock never comes to the second asking, however long a busy machine needs for the first.
        let deadline = ContinuousClock.now + .seconds(10)
        while model.listRevision != 1 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.listRevision == 1)
        #expect(await server.checks == 1)
    }

    @Test func heldListWaitsOneSecondAndDoesNotAsk() async throws {
        let server = RevisionListTransport(1)
        let pacer = RevisionPacer()
        let model = makeSideBySideApp(transport: server, pacer: pacer)
        model.listJustRead = true
        await signInOnA(model)
        model.busyLanes.insert(.list)
        defer {
            model.busyLanes.remove(.list)
            model.setForeground(false)
        }
        try await Task.sleep(for: .milliseconds(60))
        let baseline = await server.checks
        pacer.waits.withLock { $0.removeAll() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await server.checks == baseline)
        #expect(pacer.waits.withLock { $0.contains(.seconds(1)) })
        model.busyLanes.remove(.list)
        // A busy machine may need far longer than the second it has to wait for.
        for _ in 0..<500 {
            if await server.checks > baseline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await server.checks > baseline)
    }

    @Test func revisionChangeRefreshesListImmediately() async throws {
        let server = RevisionListTransport(1)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        model.listJustRead = true
        await signInOnA(model)
        defer { model.setForeground(false) }
        for _ in 0..<500 where model.listRevision != 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.listRevision == 1)
        let baseline = await server.reads
        try await Task.sleep(for: .milliseconds(120))
        #expect(await server.reads == baseline)
        await server.change()
        for _ in 0..<500 where model.listRevision != 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.chats.first?.title == "Revised")
        #expect(await server.reads == baseline + 1)
    }

    @Test func missingRevisionOnOldComputerDoesNothingExtra() async throws {
        let server = RevisionListTransport(nil)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        model.listJustRead = true
        await signInOnA(model)
        defer { model.setForeground(false) }
        try await asked(server, 2)
        let baseline = await server.reads
        try await Task.sleep(for: .milliseconds(150))
        try await asked(server, 3)
        #expect(await server.checks >= 3)
        #expect(model.listRevision == nil)
        #expect(await server.reads == baseline)
    }

    @Test func stopsPollingOffListOrInBackground() async throws {
        let server = RevisionListTransport(1)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        await signInOnA(model)
        defer { model.setForeground(false) }
        model.open(try demoChat(model))
        await model.settle()
        try await Task.sleep(for: .milliseconds(60))
        let narrow = await server.checks
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.checks == narrow)
        model.setSideBySide(true)
        try await asked(server, narrow + 1)
        #expect(await server.checks > narrow)
        model.setForeground(false)
        try await Task.sleep(for: .milliseconds(60))
        let background = await server.checks
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.checks == background)
    }
}
