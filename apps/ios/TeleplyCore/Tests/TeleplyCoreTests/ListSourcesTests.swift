import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

struct ListSourcesTests {
    let device = String(repeating: "a", count: 32)
    let a = String(repeating: "a", count: 32)
    let b = String(repeating: "b", count: 32)
    let four = ["codex", "claude", "deepseek", "antigravity"]

    @Test func toggleFromAllPicksOne() {
        #expect(toggledListSource(current: "all", tapped: "codex", known: four, multi: true) == "codex")
    }

    @Test func toggleAddsAndRemoves() {
        #expect(toggledListSource(current: "codex", tapped: "claude", known: four, multi: true) == "codex,claude")
        #expect(toggledListSource(current: "codex,claude", tapped: "codex", known: four, multi: true) == "claude")
        #expect(toggledListSource(current: "claude", tapped: "claude", known: four, multi: true) == "all")
    }

    @Test func everyKnownAppIsAll() {
        #expect(toggledListSource(current: "codex,claude,deepseek", tapped: "antigravity", known: four, multi: true) == "all")
    }

    @Test func orderFollowsTheComputer() {
        #expect(toggledListSource(current: "claude", tapped: "codex", known: four, multi: true) == "codex,claude")
    }

    @Test func singleChoiceOnOldComputers() {
        #expect(toggledListSource(current: "codex", tapped: "claude", known: four, multi: false) == "claude")
    }

    @Test func fitKeepsKnownAndTrimsForOldComputers() {
        #expect(fittedListSource("codex,claude", known: ["claude", "deepseek"], multi: true) == "claude")
        #expect(fittedListSource("codex,claude", known: ["codex", "claude"], multi: false) == "codex")
        #expect(fittedListSource("x", known: ["codex"], multi: true) == "all")
        #expect(fittedListSource("codex,claude", known: nil, multi: true) == "codex,claude")
    }

    @Test func validListSources() {
        #expect(isValidListSource("all"))
        #expect(isValidListSource("codex"))
        #expect(isValidListSource("codex,claude"))
        #expect(!isValidListSource(""))
        #expect(!isValidListSource("codex,"))
        #expect(!isValidListSource("Codex"))
        #expect(!isValidListSource("a,b,c,d,e,f,g,h,i"))
    }

    @Test func chatListAcceptsEverySelectedApp() async throws {
        let transport = RecordingTransport { _ in
            .json(#"{"items":[{"id":"a","app":"codex","title":"A"},{"id":"b","app":"claude","title":"B"}],"has_more":false}"#)
        }
        let client = RelayClient(origin: .default, transport: transport)
        let page = try await client.chatList(device: device, app: "codex,claude")
        #expect(page.items.map(\.app) == ["codex", "claude"])
        let sent = try #require(await transport.log.items.first)
        #expect(queryValue(sent, "app") == "codex,claude")

        let unexpected = RelayClient(origin: .default, transport: RecordingTransport { _ in
            .json(#"{"items":[{"id":"c","app":"deepseek","title":"C"}],"has_more":false}"#)
        })
        await #expect(throws: ReadFailure("来源应用不匹配")) {
            _ = try await unexpected.chatList(device: device, app: "codex,claude")
        }
    }

    @Test func agentsFlagReachesTheSnapshot() async throws {
        let multiClient = RelayClient(origin: .default, transport: RecordingTransport { _ in
            .json(#"{"schema":1,"protocol":2,"list_apps":"multi","agents":[{"id":"codex","order":10}]}"#)
        })
        let multiReply = try #require(try await multiClient.agentsWithFlags(device: device))
        #expect(multiReply.multiList)
        let catalog = AgentCatalog()
        let multiSnapshot = catalog.store(multiReply.agents, for: device, version: "1.0", multiList: multiReply.multiList)
        #expect(multiSnapshot.multiList)
        #expect(catalog.snapshot(for: device).multiList)

        let singleClient = RelayClient(origin: .default, transport: RecordingTransport { _ in
            .json(#"{"schema":1,"protocol":2,"agents":[{"id":"codex","order":10}]}"#)
        })
        let singleReply = try #require(try await singleClient.agentsWithFlags(device: device))
        #expect(!singleReply.multiList)
        let singleSnapshot = catalog.store(singleReply.agents, for: device, version: "1.0", multiList: singleReply.multiList)
        #expect(!singleSnapshot.multiList)

        let oldClient = RelayClient(origin: .default, transport: RecordingTransport { _ in
            .json(#"{"error":"没有这个地址"}"#, status: 404)
        })
        let oldReply = try await oldClient.agentsWithFlags(device: device)
        #expect(oldReply == nil)
    }

    @MainActor @Test func listSourceIsRememberedPerComputer() async throws {
        let store = LocalStore(folder: temporaryFolder())
        let model = makeApp(store: store)
        model.start()
        await model.settle()
        model.login(name: "账号", password: "密码")
        await model.settle()

        let computerA = try #require(model.account?.devices.first { $0.id == a })
        let computerB = try #require(model.account?.devices.first { $0.id == b })
        model.select(computerA)
        await model.settle()
        #expect(model.multiList)

        model.listDisplay(source: "codex,claude")
        await model.settle()
        #expect(model.listSource == "codex,claude")
        let savedA = await store.detail(scope: "scope-1", device: a, app: "codex", chat: "@sources", kind: "listSource")
        #expect(savedA == "codex,claude")

        model.select(computerB)
        await model.settle()
        #expect(model.listSource == "codex")
        let savedB = await store.detail(scope: "scope-1", device: b, app: "codex", chat: "@sources", kind: "listSource")
        #expect(savedB == nil)

        model.select(computerA)
        await model.settle()
        #expect(model.listSource == "codex,claude")
        #expect(model.chats.allSatisfy { $0.app == "codex" || $0.app == "claude" })
    }

    @MainActor @Test func claudeCatalogIsPrefetchedOnceWhenQuiet() async throws {
        let key = ChatKey(scope: "scope-1", device: a, app: "claude", chat: "claude-chat")
        let transport = RecordingTransport { request in
            if request.url.path.hasSuffix("/api/claude/catalog") {
                return .json(#"{"model_id":"claude-opus-5-5","model":[{"name":"Opus","selected":true}],"fast":[],"effort":[]}"#)
            }
            return RelayResponse(status: 404)
        }
        let workspace = WorkspaceModel(store: LocalStore(folder: temporaryFolder()))
        workspace.bind(key, client: RelayClient(origin: .default, transport: transport),
                       clientGeneration: 0, synthetic: false)
        await workspace.settle()

        workspace.prefetchClaudeCatalog(key, model: "claude-opus-5-5", quiet: true)
        workspace.prefetchClaudeCatalog(key, model: "claude-opus-5-5", quiet: true)
        await workspace.settle()

        let requests = await transport.log.items.filter { $0.url.path.hasSuffix("/api/claude/catalog") }
        #expect(requests.count == 1)
        let body = try JSONValue.parse(requests[0].body ?? Data())
        #expect(body["fresh"] == .bool(false))

        let quietOffTransport = RecordingTransport { request in
            if request.url.path.hasSuffix("/api/claude/catalog") {
                return .json(#"{"model_id":"claude-opus-5-5","model":[],"fast":[],"effort":[]}"#)
            }
            return RelayResponse(status: 404)
        }
        let quietOffWorkspace = WorkspaceModel(store: LocalStore(folder: temporaryFolder()))
        quietOffWorkspace.bind(key, client: RelayClient(origin: .default, transport: quietOffTransport),
                               clientGeneration: 0, synthetic: false)
        await quietOffWorkspace.settle()

        quietOffWorkspace.prefetchClaudeCatalog(key, model: "claude-opus-5-5", quiet: false)
        await quietOffWorkspace.settle()

        let quietOffRequests = await quietOffTransport.log.items.filter { $0.url.path.hasSuffix("/api/claude/catalog") }
        #expect(quietOffRequests.isEmpty)
    }
}
