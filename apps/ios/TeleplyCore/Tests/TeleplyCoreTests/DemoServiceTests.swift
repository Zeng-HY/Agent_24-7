import Foundation
import Testing
@testable import TeleplyDemo
@testable import TeleplyModel

/// The local demo answers the app's own relay client the way the Android demo answers its screens.
struct DemoServiceTests {
    let a = String(repeating: "a", count: 32)
    let b = String(repeating: "b", count: 32)

    func client(_ world: DemoWorld = DemoWorld()) -> RelayClient {
        RelayClient(origin: .default, transport: DemoTransport(world: world), vault: MemoryCookieVault())
    }

    @Test func signsInWithAnythingAndListsThreeComputers() async throws {
        let demo = client()
        await #expect(throws: ServiceFailure(status: 401)) { _ = try await demo.account() }
        try await demo.login(name: "任何账号", password: "任何密码")
        #expect(try await demo.account().devices.map(\.label) == ["测试电脑 A", "测试电脑 B", "离线电脑"])
        try await demo.select(device: a)
        do { try await demo.select(device: String(repeating: "c", count: 32)); Issue.record("offline should fail") } catch let failure as ServiceFailure {
            #expect(failure.code == "device_offline")
        }
    }

    @Test func computerBHasNoClaudeAnywhere() async throws {
        let demo = client()
        let rows = try await demo.chatList(device: b, app: "all")
        #expect(!rows.items.contains { $0.app == "claude" })
        #expect(treeApps(try await demo.projects(device: b)) == ["codex", "deepseek"])
        #expect(treeApps(try await demo.projects(device: a)) == ["codex", "claude", "deepseek"])
    }

    /// The website's pictures come from this demo, and the site names no other AI product (user 11-04).
    @Test(arguments: [false, true]) func theWebsitesDemoHasDeepSeekAlone(english: Bool) async throws {
        let world = DemoWorld(site: DemoSite(english: english))
        let demo = client(world)
        try await demo.login(name: "x", password: "y")
        #expect(try await demo.account().devices.map(\.label).first == (english ? "Home PC" : "书房的电脑"))
        let rows = try await demo.chatList(device: a, app: "all")
        #expect(rows.items.count == 6 && rows.items.allSatisfy { $0.app == "deepseek" } && !rows.hasMore)
        #expect(treeApps(try await demo.projects(device: a)) == ["deepseek"])

        // What the screens read, as the computer answers: nothing of another product.
        let transport = DemoTransport(world: world)
        var said = ""
        func read(_ route: String, _ query: [String: String] = [:]) {
            said += String(decoding: transport.computer(a, route, query).body, as: UTF8.self)
        }
        read("/api/chats", ["app": "all"])
        read("/api/chat/projects")
        read("/api/deepseek/models")
        for row in rows.items {
            read("/api/chat", ["app": "deepseek", "id": row.id])
            read("/api/deepseek/state", ["app": "deepseek", "id": row.id])
            read("/api/chat/files", ["app": "deepseek", "id": row.id])
        }
        for name in ["codex", "claude", "openai", "anthropic", "gpt", "opus", "sonnet"] {
            #expect(!said.lowercased().contains(name), "the demo said \(name)")
        }

        // Each conversation has only its own card.
        #expect(try await demo.history(device: a, app: "deepseek", chat: "site-question").items.count == 4)
        #expect(world.control(app: "deepseek", chat: "site-question")["questions"].array.count == 1)
        #expect(world.control(app: "deepseek", chat: "site-question")["interactions"].array.isEmpty)
        #expect(world.control(app: "deepseek", chat: "site-approval")["interactions"].array.count == 1)
        #expect(world.control(app: "deepseek", chat: "site-done")["questions"].array.isEmpty)
        #expect(world.control(app: "deepseek", chat: "running-demo")["running"].bool())
    }

    @Test(arguments: [false, true]) func storeConversations(english: Bool) async throws {
        let world = DemoWorld(store: DemoStore(english: english))
        let demo = client(world)
        let page = try await demo.chatList(device: a, app: "all")
        #expect(page.items.count >= 6 && !page.hasMore)
        #expect(page.items.prefix(3).map(\.app) == ["claude", "codex", "antigravity"])
        #expect(page.items.first?.title == (english ? "Resolve note conflicts" : "处理笔记冲突"))
        #expect(treeApps(try await demo.projects(device: a)) == ["codex", "claude", "antigravity"])
        for row in page.items {
            #expect(!row.id.isEmpty && !row.title.isEmpty && !row.folder.isEmpty && !row.preview.isEmpty)
            let history = try await demo.history(device: a, app: row.app, chat: row.id)
            #expect(!history.items.isEmpty && history.items.allSatisfy { !$0.text.isEmpty })
        }
        let prompt = world.control(app: "claude", chat: "conflict")["prompt"]
        #expect(prompt["choices"].array.count == 2)
        let card = world.control(app: "codex", chat: "retry")["questions"].array.first
        #expect(card?["command"].string() == "npm test -- retry")
        #expect(world.control(app: "antigravity", chat: "index")["turn_started"].int64() > 0)
    }

    @Test(arguments: [false, true]) func storeFileAndAssistantDirectory(english: Bool) async throws {
        let demo = client(DemoWorld(store: DemoStore(english: english)))
        let agents = try await demo.agents(device: a)
        #expect(agents?.contains { $0.id == "antigravity" && !$0.legacy } == true)
        let files = try await demo.detail(device: a, route: "chat/files", query: [("app", "codex"), ("id", "retry")])
        let file = try #require(files["items"].array.first)
        #expect(file["name"].string() == (english ? "retry-checks.md" : "重试检查.md"))
        let content = try await demo.detail(device: a, route: "file/text", query: [("file", file["id"].string())])
        #expect(content["text"].string().contains(english ? "Acceptance criteria" : "验收条件"))
    }

    @Test func listPagesAndSpecialInputs() async throws {
        let demo = client()
        let first = try await demo.chatList(device: a, app: "all")
        #expect(first.items.first?.title == "原生阅读示例" && first.cursor == "page2" && first.hasMore)
        #expect(first.items.first { $0.id == "deepseek-demo" }?.childCount == 3)
        #expect(try await demo.chatList(device: a, app: "all", cursor: "page2").items.map(\.id) == ["older"])
        #expect(try await demo.chatList(device: a, app: "all", query: "performance").items.map(\.id) == ["performance"])
        await #expect(throws: ServiceFailure(status: 503, detail: "本地示例：服务暂时不可用")) { _ = try await demo.chatList(device: a, app: "all", query: "error") }
        #expect(try await demo.chatList(device: a, app: "all", status: "waiting").items.allSatisfy { $0.status == "waiting" })
    }

    @Test func historyCarriesMetaAndTheLongConversation() async throws {
        let demo = client()
        let page = try await demo.history(device: a, app: "codex", chat: "demo")
        #expect(page.meta["title"].string() == "原生阅读示例" && page.meta["runtime"]["percent"].int() == 46)
        #expect(page.items.map(\.id) == ["m1", "m1b", "m1c", "m2", "m3"])
        #expect(page.items[2].status == "completed" && page.items[2].details["title"].string() == "修改 测试.txt")
        #expect(page.cursor == "m1" && page.hasMore)
        #expect(try await demo.history(device: a, app: "codex", chat: "performance").items.count == 200)
        #expect(try await demo.history(device: a, app: "codex", chat: "demo", before: "m1").items.map(\.id) == ["m0"])
        let next = try await demo.history(device: a, app: "claude", chat: "claude-next")
        #expect(next.items.first { $0.role == "next" }?.details["ask"].string() == "接下来做什么？")
    }

    @Test func stateReadsAreRecordedWithFreshness() async throws {
        let world = DemoWorld()
        let demo = client(world)
        let codex = try await demo.control(device: a, app: "codex", chat: "demo")
        _ = try await demo.control(device: a, app: "claude", chat: "claude-demo", fresh: false)
        #expect(codex.questions)
        #expect(world.stateReads.map(\.fresh) == [true, false])
    }

    @Test func aBrokenDemoNetworkFailsComputerCallsOnly() async throws {
        let world = DemoWorld()
        world.network = .offline
        let demo = client(world)
        try await demo.login(name: "x", password: "y")
        #expect(try await demo.account().devices.count == 3)
        await #expect(throws: DemoTransport.Offline.self) { _ = try await demo.chatList(device: a, app: "all") }
    }
}
