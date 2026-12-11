import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private actor LayoutTransport: RelayTransport {
    let demo = DemoTransport()
    let entered = HistoryGate()
    let release = HistoryGate()
    var holdNext = false
    var reads = 0
    var posts: [JSONValue] = []
    var postReply: RelayResponse?
    let legacy: Bool

    init(legacy: Bool = false) { self.legacy = legacy }
    func hold() { holdNext = true }
    func answerPost(_ reply: RelayResponse?) { postReply = reply }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if legacy && request.url.path.hasSuffix("/api/status") { return .json("{}") }
        if request.url.path.hasSuffix("/api/console/layout") {
            if request.method == .post {
                posts.append(try JSONValue.parse(request.body ?? Data()))
                if let postReply { return postReply }
            } else {
                reads += 1
                if legacy { return .json(#"{"pinned":[]}"#) }
                if holdNext {
                    holdNext = false
                    await entered.release()
                    await release.wait()
                    return .json(#"{"rows":{},"revision":999}"#)
                }
            }
        }
        return try await demo.send(request)
    }
}

@MainActor
struct ConsoleLayoutTests {
    @Test func parseConsoleLayoutRequiresRowsAndRevision() throws {
        #expect(parseConsoleLayout(["rows": [:]]) == nil)
        #expect(parseConsoleLayout(["revision": 3]) == nil)
        let layout = try #require(parseConsoleLayout(["revision": 3, "rows": ["ok": ["id": "a", "app": "codex"], "bad": false,
                                                                             "empty": ["id": "b"]],
                                                      "pinned": [" a ", "a", " "]]))
        #expect(layout.revision == 3 && layout.pinned == ["a"])
        #expect(Array(layout.rows.keys) == ["ok"])
    }

    @Test func sortedConsoleEntriesRespectsManualAndUpdatedOrder() {
        let keys = ["missing", "b", "c", "a"]
        var newer = Chat(id: "a", title: "")
        newer.updated = 20
        var older = Chat(id: "b", title: "")
        older.updated = 10
        let rows = ["a": newer, "b": older, "c": older]
        #expect(sortedConsoleEntries(keys: keys, sort: "manual", rows: rows, metaCache: [:]).map(\.key) == keys)
        #expect(sortedConsoleEntries(keys: keys, sort: "updated", rows: rows, metaCache: [:]).map(\.key) == ["a", "b", "c", "missing"])
    }

    @Test func visibleConsoleSectionsHidesOnSearchOrStatusAndFiltersBySource() {
        let layout = ConsoleLayout(pinned: ["codex:live", "claude:a"], groups: [
            ConsoleGroup(id: "g", name: "", items: ["codex:gone"]),
            ConsoleGroup(id: "other", name: "", items: ["claude:b"])],
            rows: ["codex:live": Chat(id: "live", title: "Live")], revision: 1)
        func sections(_ query: String, _ status: String) -> [ConsoleSection] {
            visibleConsoleSections(layout: layout, query: query, status: status, source: "codex")
        }
        #expect(sections("x", "all").isEmpty && sections("", "idle").isEmpty)
        let filtered = sections(" ", "all")
        #expect(filtered.map(\.title) == ["置顶", "未命名分组"])
        #expect(filtered.flatMap(\.entries).map(\.key) == ["codex:live", "codex:gone"])
    }

    @Test func missingEntryUsesMetaCacheTitleOrKeySuffix() {
        let entries = sortedConsoleEntries(keys: ["x:1", "x:2", "x:3:4"], sort: "manual", rows: [:],
                                           metaCache: ["x:1": .init(app: "x", id: "1", title: "  Title "),
                                                       "x:2": .init(app: "x", id: "2", title: " ")])
        #expect(entries.map(\.fallbackTitle) == ["Title", "2", "3:4"])
    }

    @Test func loadsLayoutOnFirstPageAndUpdatesOnLayoutRevisionChange() async throws {
        let world = DemoWorld()
        let model = makeSideBySideApp(transport: WatchedTransport(world: world))
        await signInOnA(model)
        model.setForeground(false)
        let id = DemoData.computerA
        let first = try #require(model.consoleLayout)
        #expect(first.pinned == ["codex:demo"] && first.groups.count == 1)
        #expect(first.rows["claude:claude-demo"] != nil && first.rows["codex:missing-demo"] == nil)
        await model.checkListRevision(device: id)
        #expect(model.layoutRevision == 1)
        _ = world.mutateConsoleLayout(device: id, body: consoleUnpinRequestBody(key: "codex:demo"))
        await model.checkListRevision(device: id)
        await model.settle()
        #expect(model.layoutRevision == 2 && model.consoleLayout?.pinned == [])
    }

    @Test func oldComputerWithoutLayoutRevisionOrRowsKeepsLayoutNil() async {
        let transport = LayoutTransport(legacy: true)
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        model.setForeground(false)
        await model.checkListRevision(device: DemoData.computerA)
        #expect(await transport.reads > 0)
        #expect(model.consoleLayout == nil && model.layoutRevision == nil && model.notice == nil && model.listError == nil)
    }

    @Test func pinAndUnpinUpdateLayoutAndShowNotices() async throws {
        let server = LayoutTransport()
        let model = makeSideBySideApp(transport: server)
        await signInOnA(model)
        model.setForeground(false)
        await model.settle()
        let chat = try #require(model.consoleLayout?.rows["claude:claude-demo"])
        let baseline = await server.reads
        model.pinChat(chat)
        await model.settle()
        let body = try #require(await server.posts.last)
        #expect(body["action"] == "move_item" && body["key"].string() == rowKey(chat) && body["index"] == 0)
        #expect(body["target_kind"] == "pinned" && body["meta"]["title"].string() == chat.title)
        #expect(await server.reads == baseline + 1)
        #expect(model.isChatPinned(chat) && model.notice == "已置顶")
        model.unpinChat(chat)
        await model.settle()
        #expect(await server.posts.last == consoleUnpinRequestBody(key: rowKey(chat)))
        #expect(!model.isChatPinned(chat) && model.notice == "已取消置顶")
        let beforeDirect = await server.reads
        await server.answerPost(.json(#"{"rows":{},"revision":99,"pinned":["claude:claude-demo"]}"#))
        model.pinChat(chat)
        await model.settle()
        #expect(model.layoutRevision == 99 && model.isChatPinned(chat))
        #expect(await server.reads == beforeDirect)
        await server.answerPost(.json(#"{"error":"custom detail"}"#, status: 400))
        model.unpinChat(chat)
        await model.settle()
        #expect(model.notice == "custom detail")
        await server.answerPost(.json("{}", status: 400))
        model.unpinChat(chat)
        await model.settle()
        #expect(model.notice == "没取消置顶成功，请再试一次")
        model.pinChat(chat)
        await model.settle()
        #expect(model.notice == "没置顶成功，请再试一次")
    }

    @Test func localCollapseStateOverridesComputerDefaultAndPersistsPerDevice() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let transport = WatchedTransport()
        let services = makeSideBySideApp(transport: transport).services
        let section = ConsoleSection(id: "g", title: "", color: "", isPinned: false, defaultCollapsed: true, entries: [])
        let first = AppModel(services: services, groupingDefaults: defaults)
        first.device = Computer(id: "a", label: "A", connectable: true)
        #expect(first.isConsoleSectionCollapsed(section))
        first.toggleConsoleSection(section)
        let second = AppModel(services: services, groupingDefaults: defaults)
        second.device = first.device
        #expect(!second.isConsoleSectionCollapsed(section))
        second.device = Computer(id: "b", label: "B", connectable: true)
        #expect(second.isConsoleSectionCollapsed(section))
        await first.settle()
        let requests = await transport.log.items
        #expect(!requests.contains { $0.url.path.hasSuffix("/api/console/layout") && $0.method == .post })
    }

    @Test func lateConsoleLayoutResponseIsDroppedAndResetClearsState() async {
        let server = LayoutTransport()
        let model = makeSideBySideApp(transport: server)
        await signInOnA(model)
        model.setForeground(false)
        let id = DemoData.computerA
        await server.hold()
        let first = Task { await model.loadConsoleLayout(device: id) }
        await server.entered.wait()
        await model.loadConsoleLayout(device: id)
        await server.release.release()
        await first.value
        #expect(model.consoleLayout?.revision == 1)
        model.clearAll()
        #expect(model.consoleLayout == nil && model.layoutRevision == nil)
    }
}
