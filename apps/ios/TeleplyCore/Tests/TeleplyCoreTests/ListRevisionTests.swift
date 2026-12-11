import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private struct RevisionPacer: Pacer {
    func wait(_ duration: Duration) async throws {
        if duration == .seconds(3) { try await FastPacer().wait(duration) }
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
    @Test func revisionChangeRefreshesListImmediately() async throws {
        let server = RevisionListTransport(1)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        model.listJustRead = true
        await signInOnA(model)
        defer { model.setForeground(false) }
        for _ in 0..<100 where model.listRevision != 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.listRevision == 1)
        let baseline = await server.reads
        try await Task.sleep(for: .milliseconds(120))
        #expect(await server.reads == baseline)
        await server.change()
        for _ in 0..<100 where model.listRevision != 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.chats.first?.title == "Revised")
        #expect(await server.reads == baseline + 1)
    }

    @Test func missingRevisionOnOldComputerDoesNothingExtra() async throws {
        let server = RevisionListTransport(nil)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        await signInOnA(model)
        defer { model.setForeground(false) }
        for _ in 0..<100 {
            if await server.checks >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let baseline = await server.reads
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.checks >= 3)
        #expect(model.listRevision == nil)
        #expect(await server.reads == baseline)
    }

    @Test func stopsPollingOffListOrInBackground() async throws {
        let server = RevisionListTransport(1)
        let model = makeSideBySideApp(transport: server, pacer: RevisionPacer())
        await signInOnA(model)
        model.open(try demoChat(model))
        await model.settle()
        let narrow = await server.checks
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.checks == narrow)
        model.setSideBySide(true)
        try await Task.sleep(for: .milliseconds(150))
        let wide = await server.checks
        #expect(wide > narrow)
        model.setForeground(false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.checks == wide)
    }
}
