import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private struct SideChatTestTransport: RelayStreamingTransport {
    let watched = WatchedTransport()
    var sideReply: @Sendable (RelayResponse) throws -> RelayResponse = { $0 }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let response = try await watched.send(request)
        return request.url.path.hasSuffix("/api/console/sidechat/create") ? try sideReply(response) : response
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        try await watched.stream(request)
    }
}

@MainActor
struct SideChatCreateTests {
    private func reading(_ transport: SideChatTestTransport = SideChatTestTransport()) async throws -> AppModel {
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        let device = try #require(model.device)
        await model.checkListRevision(device: device.id)
        let row = try #require(model.chats.first { $0.app == "codex" && !$0.group })
        model.open(row)
        await model.settle()
        await AgentUnifiedFlowTests().until { model.conversation.ready && model.layoutRevision != nil }
        return model
    }

    @Test func sideChatQuoteTruncatesOver4000WithEllipsis() {
        let full = String(repeating: "🙂", count: 4000)
        #expect(sideChatQuote(full) == full)
        #expect(sideChatQuote(full + "x") == full + "…")
    }

    @Test func sideChatDraftRequestIDLifecycle() {
        var draft = SideChatDraftState(app: "codex", text: "question", quote: "quote")
        let first = draft.prepareRequestID()
        #expect(isValidSideChatRequestID(first))
        let same = draft.prepareRequestID()
        #expect(same == first)
        draft.app = "claude"
        let otherApp = draft.prepareRequestID()
        draft.text += "?"
        let otherText = draft.prepareRequestID()
        draft.quote = ""
        let otherQuote = draft.prepareRequestID()
        draft.noteBadRequest()
        let retry = draft.prepareRequestID()
        #expect(Set([first, otherApp, otherText, otherQuote, retry]).count == 5)
        draft.noteUncertain()
        let locked = draft.prepareRequestID()
        #expect(draft.locked && locked == retry)
    }

    @Test func canOpenSideChatRequiresRealChatAndLayoutRevision() async throws {
        let model = try await reading()
        #expect(model.canOpenSideChat)
        model.layoutRevision = nil
        #expect(!model.canOpenSideChat)
        model.layoutRevision = 1
        model.chat?.group = true
        #expect(!model.canOpenSideChat)
        var new = Chat(id: "@new", title: "")
        new.app = model.app
        model.open(new)
        await model.settle()
        #expect(!model.canOpenSideChat)
    }

    @Test func createSideChatSuccessOpensAndPromotesNewChat() async throws {
        let server = SideChatTestTransport { response in
            var fields = try JSONValue.parse(response.body).object
            fields.removeValue(forKey: "title")
            return RelayResponse(status: response.status, body: try JSONValue.object(fields).encoded())
        }
        let model = try await reading(server)
        let parent = try #require(model.chat)
        let cwd = model.pageMeta["cwd"].string()
        let question = String(repeating: "a", count: 55)
        let rid = newSideChatRequestID()
        try await model.createSideChat(app: "codex", text: question, quote: "quote", requestID: rid)
        let promoted = try #require(model.chats.first)
        #expect(promoted.parent == parent.id && promoted.title == String(question.prefix(50)))
        await model.settle()
        #expect(model.chat?.id == promoted.id && model.chats.first?.id == promoted.id)
        #expect(model.messages.first?.text == question)
        let posts = await server.watched.log.items.filter { $0.url.path.hasSuffix("/api/console/sidechat/create") }
        #expect(posts.count == 1)
        let post = try #require(posts.first)
        #expect(post.method == .post && post.deadline == 100)
        let body = try JSONValue.parse(try #require(post.body))
        let expectedParent: JSONValue = ["id": .string(parent.id), "app": .string(parent.app), "title": .string(parent.title),
                                         "cwd": .string(cwd), "folder": .string(parent.folder)]
        #expect(body["parent"] == expectedParent && body["mode"] == "side_chat")
        #expect(body["request_id"].string() == rid && body["quote"] == "quote" && body["settings"] == [:])
    }

    @Test func demoSideChatIdempotencyAndConflict() async throws {
        let server = SideChatTestTransport()
        let model = try await reading(server)
        let device = try #require(model.device).id
        let parent = try #require(model.chat)
        let world = server.watched.demo.world
        let rid = newSideChatRequestID()
        func submit(_ text: String, _ request: String) -> (status: Int, reply: JSONValue) {
            let body = sideChatRequestBody(parent: parent, parentCwd: "", app: parent.app, text: text, quote: "", requestID: request)
            return world.createSideChat(device: device, body: body)
        }
        let first = submit("question", rid)
        let second = submit("question", rid)
        #expect(first.status == 200 && second.status == 200 && second.reply["repeated"].bool())
        #expect(first.reply["id"] == second.reply["id"])
        try await model.createSideChat(app: parent.app, text: "question", quote: "", requestID: rid)
        await model.settle()
        #expect(model.chat?.id == first.reply["id"].string())
        let conflict = submit("edited", rid)
        #expect(conflict.status == 400 && conflict.reply["error"] == "此请求已经提交，不能用同一编号发送不同内容")
        #expect(submit("question", "invalid").status == 400)
    }

    private func checkFailure(_ expected: SideChatFailure,
                              reply: @escaping @Sendable (RelayResponse) throws -> RelayResponse) async throws {
        let server = SideChatTestTransport(sideReply: reply)
        let model = try await reading(server)
        do {
            try await model.createSideChat(app: model.app, text: "question", quote: "", requestID: newSideChatRequestID())
            Issue.record("Expected side chat creation to throw")
        } catch let error as SideChatFailure {
            #expect(error == expected)
        }
        let posts = await server.watched.log.items.filter { $0.url.path.hasSuffix("/api/console/sidechat/create") }
        #expect(posts.count == 1)
    }

    @Test func createSideChat504ClassifiesAsInProgress() async throws {
        try await checkFailure(.init(kind: .inProgress, message: "电脑还在创建，稍后点「再试一次」查看结果（不会重复建）")) { _ in
            .json("{}", status: 504)
        }
    }

    @Test func createSideChatTimeoutAndNetworkClassifyAsNoReply() async throws {
        for code in [URLError.Code.timedOut, .notConnectedToInternet] {
            try await checkFailure(.init(kind: .noReply, message: "没收到电脑的回复。点「再试一次」，不会重复建。")) { _ in
                throw URLError(code)
            }
        }
    }

    @Test func createSideChat400And404Classification() async throws {
        try await checkFailure(.init(kind: .badRequest, message: "detail")) { _ in .json(#"{"error":" detail "}"#, status: 400) }
        try await checkFailure(.init(kind: .badRequest, message: "没建成，请改一下再试")) { _ in .json("{}", status: 400) }
        try await checkFailure(.init(kind: .unsupported, message: "这台电脑的遥应版本还不支持开侧边对话，请先更新电脑端")) { _ in
            .json("{}", status: 404)
        }
    }
}
