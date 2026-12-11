import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private actor SendListTransport: RelayStreamingTransport {
    let watched = WatchedTransport()
    let modern: Bool
    let refuse: Bool
    private(set) var sent = false
    private(set) var reads = 0

    init(modern: Bool, refuse: Bool) {
        self.modern = modern
        self.refuse = refuse
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        try await watched.stream(request)
    }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.url.path.hasSuffix("/api/status"), queryValue(request, "list") == "1", modern {
            return .json(#"{"ok":true,"list_revision":1}"#)
        }
        if request.url.path.hasSuffix("/api/codex/send") {
            sent = true
            if refuse { return .json(#"{"error":"refused","not_submitted":true}"#, status: 400) }
        }
        if request.url.path.hasSuffix("/api/chats") {
            reads += 1
            var target = DemoData.firstPage[0].object
            target["updated"] = sent ? 300 : 100
            var other = DemoData.firstPage[1].object
            other["updated"] = 200
            let rows: [JSONValue] = sent && modern && !refuse ? [.object(target), .object(other)] : [.object(other), .object(target)]
            return DemoTransport.json(["items": .array(rows), "has_more": false])
        }
        return try await watched.send(request)
    }
}

@MainActor
struct SendPromoteTests {
    private func checkSend(modern: Bool, refuse: Bool = false) async throws {
        let transport = SendListTransport(modern: modern, refuse: refuse)
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        let device = try #require(model.device)
        await model.checkListRevision(device: device.id)
        #expect((model.listRevision != nil) == modern)
        let order = model.chats.map(\.id)
        let target = try #require(model.chats.dropFirst().first)
        model.open(target)
        await model.settle()
        for _ in 0..<200 where !model.conversation.ready || !model.conversation.control.available {
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = await transport.reads
        var promotedAtAcknowledgement = false
        let original = model.conversation.acknowledgedSend
        model.conversation.acknowledgedSend = { record in
            original(record)
            promotedAtAcknowledgement = model.chats.first?.id == target.id && (model.chats.first?.updated ?? 0) > target.updated
        }
        defer { model.conversation.acknowledgedSend = original }
        model.conversation.edit("test")
        model.conversation.send()
        await model.conversation.settleSends()
        await model.settle()
        #expect(promotedAtAcknowledgement == !refuse)
        #expect(await transport.sent)
        if refuse {
            #expect(model.chats.map(\.id) == order)
        } else {
            #expect(model.chats.first?.id == target.id)
            #expect((model.chats.first?.updated ?? 0) > target.updated)
        }
        #expect(await transport.reads == before + (modern && !refuse ? 1 : 0))
        model.setForeground(false)
    }

    @Test func sendingMovesConversationToTopAndRefreshesList() async throws {
        try await checkSend(modern: true)
    }

    @Test func failedSendDoesNotMoveConversation() async throws {
        try await checkSend(modern: true, refuse: true)
    }

    @Test func sendingOnOldComputerMovesRowWithoutReload() async throws {
        try await checkSend(modern: false)
    }

    @Test func acceptedNewChatPromotesBothLegacyAndGenericAgents() async throws {
        let model = makeSideBySideApp(transport: WatchedTransport(world: DemoWorld(testingAgent: true)))
        await signInOnA(model)
        await model.jobs.settle()
        var accepted: [String] = []
        let original = model.jobs.accepted
        model.jobs.accepted = { job in
            original(job)
            accepted.append(job.request)
            #expect(model.chats.first?.id == job.createdID)
        }
        defer { model.jobs.accepted = original }
        for app in ["codex", "testing"] {
            let request = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let body: JSONValue = ["app": .string(app), "request_id": .string(request), "text": "test", "projectless": true]
            let job = NewJob(request: request, app: app, folder: "", projectless: true, label: "", text: "test",
                             body: body, pending: [:], created: model.services.now())
            model.jobs.submit(job)
            await model.jobs.settle()
            for _ in 0..<4 {
                let current = try #require(model.jobs.current(request))
                model.jobs.check(current)
                await model.jobs.settle()
            }
            #expect(accepted.filter { $0 == request }.count == 1)
            #expect(model.chats.first?.app == app)
        }
        model.setForeground(false)
    }
}
