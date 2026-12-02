import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

@MainActor
struct SideChatForkTests {
    @Test func manifestAndReadOnlyOverride() throws {
        let old = try #require(parseAgentInfo(["id": "claude"]))
        #expect(!old.caps.fork)
        let agent = try #require(parseAgentInfo(["id": "claude", "capabilities": ["fork": true, "send_modes": ["send"]]]))
        #expect(agent.caps.fork)
        let control = parseControl(["capabilities_now": ["fork": false, "send_modes": []],
                                    "capability_notes": ["send": "只读"]])
        #expect(!control.narrowed(agent.caps).fork)
        #expect(control.narrowed(agent.caps).sendModes.isEmpty)
        #expect(control.sendDisabled)
        #expect(control.note("send") == "只读")
    }

    @Test func explicitFalseForkStillReadsUnifiedClaudeState() async throws {
        let agent = try #require(parseAgentInfo(["id": "claude", "capabilities": ["fork": false]]))
        let transport = RecordingTransport { _ in .json(#"{"capabilities_now":{"send_modes":[]}}"#) }
        let client = RelayClient(origin: .default, transport: transport, vault: MemoryCookieVault())
        let control = try await client.control(device: String(repeating: "a", count: 32), app: "claude",
                                               chat: "aside", catalog: .fromServer([agent]))
        let requests = await transport.log.items
        #expect(requests.first?.url.path.hasSuffix("/api/agents/claude/state") == true)
        #expect(control.sendDisabled)
    }

    @Test func claudeSideChatRejectsSendWhileAway() async throws {
        let flow = AgentUnifiedFlowTests()
        let (model, watched) = flow.makeModel(DemoWorld())
        await flow.enterA(model)
        var side = Chat(id: "btw-side", title: "Aside")
        side.app = "claude"
        side.kind = "side_chat"
        model.open(side)
        await model.settle()
        await flow.until { model.conversation.ready && model.conversation.control.available }
        let key = try #require(model.conversation.key)
        model.conversation.applyState(key, ["available": true, "capabilities_now": ["send_modes": [], "fork": false],
                                            "capability_notes": ["send": "只读"]])
        #expect(!model.offersSend() && !model.canFork)
        #expect(model.sendBlockedNote() == "只读")
        model.conversation.replaceDraft("keep")
        model.conversation.send()
        await model.conversation.settleSends()
        #expect(model.conversation.draft == "keep")
        let requests = await watched.log.items
        #expect(!requests.contains { $0.url.path.hasSuffix("/send") })
    }

    @Test func forkRequest() async throws {
        let transport = RecordingTransport { _ in .json("{}") }
        let client = RelayClient(origin: .default, transport: transport, vault: MemoryCookieVault())
        let device = String(repeating: "a", count: 32)
        let body: JSONValue = ["id": "source", "prompt": "question", "request_id": "same", "environment": "same-directory"]
        _ = try await client.agentFork(device: device, agent: "codex", body: body)
        do {
            _ = try await client.agentFork(device: device, agent: "../codex", body: body)
            Issue.record("Invalid agent was accepted")
        } catch is ReadFailure {}
        let requests = await transport.log.items
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.method == .post)
        #expect(request.url.path == "/d/\(device)/api/agents/codex/fork")
        #expect(request.headers["X-Teleply-Protocol"] == "2")
        #expect(request.headers["Content-Type"] == "application/json; charset=utf-8")
        #expect(request.headers["Origin"] != nil)
        #expect(request.deadline == 65)
        let payload = try JSONValue.parse(try #require(request.body))
        #expect(payload == body)
    }

    @Test(arguments: [false, true])
    func openForkAndRecoverPrompt(partial: Bool) async throws {
        let world = DemoWorld(testingAgent: true)
        world.state.withLock { $0.forkPromptFailure = partial }
        let flow = AgentUnifiedFlowTests()
        let (model, watched) = flow.makeModel(world)
        await flow.enterA(model)
        try await flow.open(model, "test-waiting")
        let request = UUID()
        try await model.forkChat(prompt: "question", requestID: request)
        await model.settle()
        await flow.until { model.conversation.ready }
        let child = try #require(model.chat)
        #expect(child.parent == "test-waiting" && child.kind == "fork")
        #expect(!child.parentTitle.isEmpty)
        #expect(model.conversation.draft == (partial ? "question" : ""))
        if partial { #expect(model.forkPromptNote == "offline") }
        let posts = await watched.log.items.filter { $0.url.path.hasSuffix("/fork") }
        #expect(posts.count == 1)
        let post = try #require(posts.first?.body)
        let payload = try JSONValue.parse(post)
        #expect(payload["request_id"].string() == request.uuidString)
        model.openParent()
        await model.settle()
        #expect(model.chat?.branches.map(\.id) == [child.id])
        #expect(model.chat?.branchCount == 1)
        let projectRows = model.tree["apps"].array.flatMap { $0["projects"].array }.flatMap { $0["items"].array }
        let row = try #require(projectRows.first { $0["id"].string() == "test-waiting" })
        let parent = try parseChat(row)
        #expect(parent.branchCount == 1 && parent.branches.first?.id == child.id)

        // A manual repeat using the same sheet draft must resolve to the same child.
        try await model.forkChat(prompt: "question", requestID: request)
        await model.settle()
        #expect(model.chat?.id == child.id)
        let repeats = await watched.log.items.filter { $0.url.path.hasSuffix("/fork") }
        #expect(repeats.count == 2)
        let repeated = try JSONValue.parse(try #require(repeats.last?.body))
        #expect(repeated == payload)
    }
}
