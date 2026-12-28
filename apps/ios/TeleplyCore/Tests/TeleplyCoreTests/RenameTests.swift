import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

@MainActor
struct RenameTests {
    @Test func normalizesAndChecksTitleLength() {
        #expect(renameTitle("  新  名字 ") == "新 名字")
        #expect(renameTitle("   ") == nil)
        let limit = String(repeating: "字", count: 80)
        #expect(renameTitle(limit) == limit)
        #expect(renameTitle(limit + "字") == nil)
    }

    @Test func renameNeedsAnAdvertisedCapability() {
        let manifest = AgentCatalogTests.agents(
            #"{"id":"codex","capabilities":{"rename":true}}"#, #"{"id":"deepseek"}"#)
        let catalog = AgentCatalogSnapshot.fromServer(manifest)
        #expect(catalog.can("codex", { $0.rename }))
        #expect(!catalog.can("deepseek", { $0.rename }))
        #expect(!AgentCatalogSnapshot.builtin.can("codex", { $0.rename }))
    }

    @Test func onlyAnEnabledRowPostsItsName() async throws {
        let transport = WatchedTransport()
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        let row = try #require(model.chats.first { $0.id == "question" })
        model.catalog = .builtin
        model.renameChat(row, title: "未授权")
        model.catalog = .fromServer(AgentCatalogTests.agents(#"{"id":"codex","capabilities":{"rename":true}}"#))
        model.renameChat(row, title: "  新  名字 ")
        let deadline = ContinuousClock.now + .seconds(2)
        while model.notice != "已改名" && ContinuousClock.now < deadline { await Task.yield() }
        #expect(model.notice == "已改名")
        let requests = await transport.log.items.filter { $0.url.path.hasSuffix("/api/chat/rename") }
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.method == .post)
        let body = try JSONValue.parse(request.body ?? Data())
        #expect(body == ["app": .string(row.app), "id": .string(row.id), "title": "新 名字"])
    }
}
