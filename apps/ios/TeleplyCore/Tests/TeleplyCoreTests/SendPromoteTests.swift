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

private actor LatePageTransport: RelayTransport {
    let demo = DemoTransport()
    let firstArrived = HistoryGate()
    let releaseFirst = HistoryGate()
    private var sequence: Int?

    func holdNextPage() { sequence = 0 }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        guard request.url.path.hasSuffix("/api/chats"), let count = sequence else {
            return try await demo.send(request)
        }
        sequence = count + 1
        if count == 0 {
            await firstArrived.release()
            await releaseFirst.wait()
        }
        var row = DemoData.firstPage[0].object
        row["title"] = count == 0 ? "Old page" : "New page"
        return DemoTransport.json(["items": [.object(row)], "has_more": false])
    }
}

@MainActor
struct SendPromoteTests {
    private func promotionModel() async -> AppModel {
        let model = makeSideBySideApp(transport: WatchedTransport())
        model.listJustRead = true
        await signInOnA(model)
        return model
    }

    @Test func staleFirstPageKeepsPromotedRowFirst() async throws {
        let model = await promotionModel()
        let device = try #require(model.device).id
        let rows = model.chats
        let target = try #require(rows.dropFirst().first)
        model.promoteChat(device: device, app: target.app, chat: target.id)
        #expect(model.chats.first?.id == target.id)
        let kept = model.withPromotions(rows, page: rows, device: device)
        #expect(kept.first?.id == target.id)
        #expect(model.promotions[rowKey(target)] != nil)
        var fresh = rows
        fresh[1].updated += 1
        #expect(model.withPromotions(fresh, page: fresh, device: device) == fresh)
        #expect(model.promotions.isEmpty)
    }

    @Test func newConversationStaysFirstUntilListed() async throws {
        let model = await promotionModel()
        let device = try #require(model.device).id
        let rows = model.chats
        var new = Chat(id: "promotion-new", title: "New")
        new.app = "codex"
        model.promoteChat(device: device, app: new.app, chat: new.id, createdRow: new)
        #expect(model.chats.first?.id == new.id)
        #expect(model.withPromotions(rows, page: rows, device: device).first?.id == new.id)
        let listed = rows + [new]
        #expect(model.withPromotions(listed, page: listed, device: device) == listed)
        #expect(model.promotions.isEmpty)
    }

    @Test func expiredPromotionIsForgotten() async throws {
        let model = await promotionModel()
        let device = try #require(model.device).id
        let rows = model.chats
        let target = try #require(rows.dropFirst().first)
        let mark = ChatPromotion(app: target.app, id: target.id, stamp: model.services.now(),
                                 before: target.updated, created: nil, expires: model.services.now() - 1)
        model.promotions[mark.key] = mark
        model.promotionDevice = device
        #expect(model.withPromotions(rows, page: [], device: device) == rows)
        #expect(model.promotions.isEmpty)
    }

    @Test func promotionsDoNotFollowToAnotherComputer() async throws {
        let model = await promotionModel()
        model.promotionDevice = try #require(model.device).id
        let rows = model.chats
        var new = Chat(id: "promotion-new", title: "New")
        new.app = "codex"
        let now = model.services.now()
        let mark = ChatPromotion(app: new.app, id: new.id, stamp: now, before: nil, created: new, expires: now + promotionKeepMs)
        model.promotions[mark.key] = mark
        #expect(model.withPromotions(rows, page: [], device: "other") == rows)
        #expect(model.promotions.isEmpty)
    }

    @Test func archivingAPromotedRowForgetsIt() async throws {
        let model = await promotionModel()
        let device = try #require(model.device).id
        let row = try #require(model.chats.first { $0.id == "demo" && $0.app == "codex" })
        model.promoteChat(device: device, app: row.app, chat: row.id)
        #expect(model.promotions[rowKey(row)] != nil)
        model.archive(row)
        #expect(model.promotions[rowKey(row)] == nil)
    }

    @Test func olderFirstPageArrivingLateIsDropped() async throws {
        let server = LatePageTransport()
        let model = makeSideBySideApp(transport: server)
        model.listJustRead = true
        await signInOnA(model)
        _ = try #require(model.device)
        await server.holdNextPage()
        let first = Task { try await model.mergeFirstPage() }
        await server.firstArrived.wait()
        do {
            try await model.mergeFirstPage()
        } catch {
            await server.releaseFirst.release()
            throw error
        }
        let newer = model.chats
        #expect(newer.first?.title == "New page")
        await server.releaseFirst.release()
        try await first.value
        #expect(model.chats == newer)
    }

    @Test func retryAcceptedAtOnceFiresAcceptedOnce() async throws {
        let watched = WatchedTransport(world: DemoWorld(testingAgent: true))
        let model = makeSideBySideApp(transport: watched)
        await signInOnA(model)
        await model.jobs.settle()
        let request = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let body: JSONValue = ["app": "testing", "request_id": .string(request), "text": "test", "projectless": true]
        let job = NewJob(request: request, app: "testing", folder: "", projectless: true, label: "", text: "test",
                         body: body, pending: ["state": "failed", "not_submitted": true, "can_retry": true],
                         created: model.services.now())
        model.jobs.put(job)
        var callbacks: [String] = []
        let original = model.jobs.accepted
        defer { model.jobs.accepted = original }
        model.jobs.accepted = { accepted in
            original(accepted)
            callbacks.append(accepted.createdID)
        }
        model.jobs.retry(job)
        await model.jobs.settle()
        let accepted = try #require(model.jobs.current(request))
        #expect(accepted.accepted)
        #expect(callbacks == [accepted.createdID])
        for _ in 0..<2 {
            model.jobs.check(accepted)
            await model.jobs.settle()
        }
        #expect(callbacks == [accepted.createdID])
    }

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
