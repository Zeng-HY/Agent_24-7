import Foundation
import Synchronization
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// The demo computer with its fake helper ("testing", a new assistant that can send), whose `/api/agents` answers as
/// the test says: out of reach, 404 (taken for an older computer), without the helper (installed after the list was
/// read), not yet (held until the test changes the mode), or as the demo does. Counts how often the list is asked for.
final class SwitchingAgentsTransport: RelayTransport {
    enum Mode: Sendable { case unreachable, missing, withoutTesting, held, answers }
    struct Unreachable: Error {}

    let demo = DemoTransport(world: DemoWorld(testingAgent: true))
    private let state: Mutex<(mode: Mode, asks: Int)>

    init(_ mode: Mode) {
        state = Mutex((mode: mode, asks: 0))
    }

    var asks: Int { state.withLock { $0.asks } }

    func answer(_ mode: Mode) { state.withLock { $0.mode = mode } }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        guard request.url.path.hasSuffix("/api/agents") else { return try await demo.send(request) }
        var mode = state.withLock {
            $0.asks += 1
            return $0.mode
        }
        // An ask still under way: it waits on the computer until the test answers it.
        while mode == .held {
            try await Task.sleep(for: .milliseconds(10))
            mode = state.withLock { $0.mode }
        }
        switch mode {
        case .unreachable:
            throw Unreachable()
        case .missing:
            return .json(#"{"error":"没有这个地址"}"#, status: 404)
        case .withoutTesting:
            let full = try await demo.send(request)
            let json = try JSONValue.parse(full.body)
            var fields = json.object
            fields["agents"] = .array(json["agents"].array.filter { $0["id"].string() != "testing" })
            return RelayResponse(status: full.status, headers: full.headers, body: try JSONValue.object(fields).encoded())
        case .held, .answers:
            return try await demo.send(request)
        }
    }
}

/// 12-10: on an iPhone every Antigravity conversation was named "antigravity" and said 「这个对话现在不能从手机发消息，请在
/// 电脑上处理」, while the computer's own list had Antigravity, ready to send. The list was asked for once per computer
/// entered; an ask that brought no list left the three built-ins until the app was closed. A missing list is now asked
/// for again from live(), the list's 10 s read and the sidebar's read: in the foreground only, at most once every 30 s,
/// at once when the app comes back to the front, never over an ask still under way.
@MainActor
struct AgentCatalogRetryTests {
    let a = String(repeating: "a", count: 32)
    let clock = TestClock()

    func makeModel(_ transport: any RelayTransport) -> AppModel {
        let clock = clock
        return AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                              transport: transport, demo: { DemoTransport() }, pacer: IdlePacer(),
                                              newScope: { "scope-1" }, now: { clock.now }))
    }

    func enterA(_ model: AppModel) async {
        model.start()
        await model.settle()
        model.login(name: "账号", password: "密码")
        await model.settle()
        if let computer = model.account?.devices.first(where: { $0.id == a }) { model.select(computer) }
        await model.settle()
    }

    @Test func aListThatNeverArrivedIsAskedForAgainAndTheNewAssistantCanSend() async {
        let transport = SwitchingAgentsTransport(.unreachable)
        let model = makeModel(transport)
        await enterA(model)
        // What the iPhone showed: the bare id, and no sending.
        #expect(!model.catalog.fromServer)
        #expect(model.catalog.name("testing") == "testing")
        #expect(!model.offersSend("testing"))
        #expect(model.knownApps?.contains("testing") == true)
        let asked = transport.asks
        #expect(asked >= 1)

        transport.answer(.answers)
        model.live()
        await model.settle()
        #expect(transport.asks == asked)  // not within 30 s of the last ask

        clock.advance(30_000)
        model.live()
        await model.settle()
        #expect(transport.asks == asked + 1)
        #expect(model.catalog.fromServer)
        #expect(model.catalog.name("testing") == "测试助手")
        #expect(model.offersSend("testing"))
        #expect(model.sendBlockedNote("testing") == nil)
    }

    @Test func aListTakenForAnOlderComputersIsAskedForAgainAtOnceWhenTheAppComesBack() async {
        let transport = SwitchingAgentsTransport(.missing)
        let model = makeModel(transport)
        await enterA(model)
        #expect(!model.catalog.fromServer)
        #expect(!model.offersSend("testing"))
        let asked = transport.asks

        transport.answer(.answers)
        model.setForeground(false)
        await model.settle()
        #expect(transport.asks == asked)  // going to the background asks nothing
        model.setForeground(true)
        await model.settle()
        #expect(transport.asks == asked + 1)  // back at the front: asked at once, no 30 s wait
        #expect(model.catalog.fromServer)
        #expect(model.offersSend("testing"))
    }

    @Test func aListWithoutAnAssistantTheComputerListsIsAskedForAgain() async {
        let transport = SwitchingAgentsTransport(.withoutTesting)
        let model = makeModel(transport)
        await enterA(model)
        // The computer's own list, read before the helper was installed; its conversations already show.
        #expect(model.catalog.fromServer)
        #expect(!model.catalog.contains("testing"))
        #expect(model.knownApps?.contains("testing") == true)
        let asked = transport.asks

        transport.answer(.answers)
        clock.advance(30_000)
        model.live()
        await model.settle()
        #expect(transport.asks == asked + 1)
        #expect(model.catalog.contains("testing"))
        #expect(model.offersSend("testing"))
    }

    @Test func anOlderComputerIsAskedAtMostOnceEveryThirtySeconds() async {
        let transport = SwitchingAgentsTransport(.missing)
        let model = makeModel(transport)
        await enterA(model)
        let asked = transport.asks
        for _ in 0..<5 { model.live() }
        await model.settle()
        #expect(transport.asks == asked)
        clock.advance(29_999)
        model.live()
        await model.settle()
        #expect(transport.asks == asked)
        clock.advance(1)
        model.live()
        await model.settle()
        #expect(transport.asks == asked + 1)
        // Still the three, and nothing on the page says anything went wrong.
        #expect(model.catalog.order == ["codex", "claude", "deepseek"])
        #expect(!model.catalog.fromServer)
        #expect(model.error == nil && model.treeError == nil)
        #expect(!model.chats.isEmpty)
    }

    @Test func nothingIsAskedForInTheBackground() async {
        let transport = SwitchingAgentsTransport(.unreachable)
        let model = makeModel(transport)
        await enterA(model)
        let asked = transport.asks
        transport.answer(.answers)
        clock.advance(30_000)
        model.setForeground(false)
        model.live()
        await model.settle()
        #expect(transport.asks == asked)  // due, but the app is in the background
        #expect(!model.catalog.fromServer)
        model.setForeground(true)
        await model.settle()
        #expect(transport.asks == asked + 1)
        #expect(model.catalog.fromServer && model.offersSend("testing"))
    }

    @Test func anAskStillUnderWayIsNotCutShortByTheNext() async throws {
        let transport = SwitchingAgentsTransport(.unreachable)
        let model = makeModel(transport)
        await enterA(model)
        let asked = transport.asks
        transport.answer(.held)
        clock.advance(30_000)
        model.live()
        // The new ask reaches the computer and waits there for its answer.
        for _ in 0..<300 where transport.asks == asked { try await Task.sleep(for: .milliseconds(10)) }
        #expect(transport.asks == asked + 1)
        clock.advance(30_000)
        model.live()
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.asks == asked + 1)  // the one under way is left to finish
        transport.answer(.answers)
        await model.settle()
        #expect(transport.asks == asked + 1)
        #expect(model.catalog.fromServer && model.offersSend("testing"))
    }

    @Test func aCompleteListIsNotAskedForAgain() async {
        let transport = SwitchingAgentsTransport(.answers)
        let model = makeModel(transport)
        await enterA(model)
        #expect(model.catalog.fromServer && model.catalog.contains("testing"))
        let asked = transport.asks
        clock.advance(120_000)
        model.live()
        model.setForeground(false)
        model.setForeground(true)
        await model.settle()
        #expect(transport.asks == asked)
    }
}
