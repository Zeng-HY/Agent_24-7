import Foundation
import Testing
@testable import TeleplyDemo
@testable import TeleplyModel
@testable import TeleplyState

/// A computer whose old state says one thing ([state]) while its own record of the conversation says another: every
/// message is taken in, and kept for the test.
final class TwoVoices: RelayStreamingTransport, @unchecked Sendable {
    let log = RequestLog()
    let state: String

    init(_ state: String) { self.state = state }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let path = request.url.path
        if path.hasSuffix("/state") { return .json(state) }
        guard path.hasSuffix("/send") || path.hasSuffix("/kill-command") else { return RelayResponse(status: 404) }
        await log.add(request)
        let body = (try? JSONValue.parse(request.body ?? Data())) ?? [:]
        return .json(#"{"ok":true,"accepted":true,"delivery_state":"accepted","request_id":"\#(body["request_id"].string())"}"#)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        RelayStream(status: 200, chunks: AsyncThrowingStream<[UInt8], any Error>.makeStream().stream)
    }

    func sent() async -> [(path: String, body: JSONValue)] {
        await log.items.map { ($0.url.path, (try? JSONValue.parse($0.body ?? Data())) ?? [:]) }
    }
}

/// How a message goes out when the computer keeps a record of the conversation (ChatModel, AppModel+Desk; Android
/// DeskChatTest): the record says whether it works, whatever the old state says.
@MainActor
struct DeskSendTests {
    static let idle = #"{"available":true,"running":false,"active_turn_id":"","turn_id":"old","queue_available":false}"#
    static let away = #"{"available":false,"on_screen":false,"reason":"电脑上没有打开这个对话","running":false,"active_turn_id":"","turn_id":"old"}"#
    static let running = #"{"available":true,"running":true,"active_turn_id":"old","turn_id":"old","queue_available":true}"#

    private func open(_ computer: TwoVoices, _ rec: DeskRecord?, app: String = "codex") async -> ChatModel {
        let ids = Mutexed(0)
        let model = ChatModel(pacer: IdlePacer(), store: nil, newID: { ids.withLock { $0 += 1; return "request-\($0)" } }, now: { 10_000 })
        model.deskRecord = { _ in rec }
        model.bind(ChatKey(scope: "account", device: String(repeating: "a", count: 32), app: app, chat: "a"),
                   client: RelayClient(origin: .default, transport: computer), clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        #expect(await soon { model.ready && model.control.raw.isObject && !model.control.raw.object.isEmpty })
        return model
    }

    private func say(_ model: ChatModel, _ words: String, later: Bool = false) async {
        model.edit(words)
        model.send(queue: later)
        await model.settleSends()
    }

    /// [turn]: a turn that a message of ours began goes by that message's number; the assistant has a number of its own.
    private func record(_ state: String, turn: String = "sent:request-0", app: String = "codex") -> DeskRecord {
        var rec = DeskRecord(key: app + ":a", state: state)
        rec.turn = turn
        return rec
    }

    @Test func wordsReachTheTurnThatRunsWhateverTheOldStateSays() async {
        let computer = TwoVoices(Self.away)
        let model = await open(computer, record("running"))
        #expect(model.sendKey == SendKeyModes(steers: true, queues: true))
        await say(model, "顺便看看日志")
        await say(model, "做完再跑一遍测试", later: true)
        let sent = await computer.sent()
        #expect(sent.map(\.body).map { $0["intent"].string() } == ["steer", "after_turn"])
        #expect(sent.allSatisfy { !$0.body.has("expected_turn") }, "the screen's name for the turn means nothing to the assistant")
    }

    @Test func wordsToSomethingFinishedThatStillAsksBeginANewTurn() async {
        let computer = TwoVoices(Self.running)
        var rec = record("waiting")
        rec.ended = 5
        let model = await open(computer, rec)
        #expect(model.sendKey == SendKeyModes(), "nothing runs that could take words in")
        await say(model, "用蓝的")
        let body = await computer.sent().first?.body ?? [:]
        #expect(body["intent"].string() == "auto" && !body.has("expected_turn"))
    }

    @Test func theCommandThatRunsIsEndedByTheAssistantsOwnNumber() async {
        let computer = TwoVoices(#"{"available":true,"running":true,"active_turn_id":"old","turn_id":"old","command":{"running":true,"can_kill":true},"capabilities_now":{"kill_command":true,"send_modes":["send"]}}"#)
        let model = await open(computer, record("running"))
        #expect(model.control.canKillCommand)
        model.killCommand()
        #expect(await soon { !model.killing })
        let sent = await computer.sent()
        #expect(sent.first?.path.hasSuffix("/kill-command") == true && sent.first?.body["turn_id"].string() == "old")
    }

    @Test func claudesWordsForAfterTheTurnGoWhereTheComputerKeepsThem() async {
        let computer = TwoVoices(Self.running)
        let model = await open(computer, record("running", app: "claude"), app: "claude")
        await say(model, "顺便看看日志")
        await say(model, "做完再跑一遍测试", later: true)
        let sent = await computer.sent()
        #expect(sent.map(\.body).map { $0["intent"].string() } == ["steer", "after_turn"])
        #expect(sent.count == 2 && sent[0].path.hasSuffix("/api/chat/send") && sent[1].path.hasSuffix("/api/agents/claude/send"), "the old address would type them at once")
    }

    @Test func anOlderComputerIsSpokenToAsBefore() async {
        let computer = TwoVoices(Self.running)
        let model = await open(computer, nil)
        await say(model, "顺便看看日志")
        await say(model, "做完再跑一遍测试", later: true)
        let sent = await computer.sent()
        #expect(sent.map(\.body).map { $0["intent"].string() } == ["steer", "queue"])
        #expect(sent.allSatisfy { $0.body["expected_turn"].string() == "old" && $0.path.hasSuffix("/api/codex/send") })
    }

    @Test func aMessageWaitsForTheModelChosenJustBefore() async {
        let computer = TwoVoices(Self.idle)
        let model = await open(computer, record("idle"))
        let (gate, arrived) = AsyncStream<Void>.makeStream(), asked = Mutexed(0)
        model.settled = { _ in
            asked.withLock { $0 += 1 }
            for await _ in gate {}
        }
        model.edit("用新的模型做")
        model.send()
        #expect(await soon { asked.withLock { $0 } == 1 })
        await calm()
        #expect(await computer.sent().isEmpty && model.submissions.first?.label == "提交中")
        arrived.finish()
        await model.settleSends()
        #expect(await computer.sent().count == 1)
    }

    // MARK: Taking words back

    @Test func wordsTakenBackStandInTheBoxAgain() async throws {
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: WatchedTransport(world: DemoWorld()), demo: { DemoTransport() }, pacer: IdlePacer(),
                                                   newScope: { "scope-1" }))
        model.start()
        await model.settle()
        model.login(name: "账号", password: "密码")
        await model.settle()
        model.select(try #require(model.account?.devices.first { $0.connectable }))
        await model.settle()
        let chat = try #require(model.chats.first { $0.app == "codex" && $0.kind.isEmpty })
        model.open(chat)
        await model.settle()
        #expect(await soon { model.conversation.ready })
        model.conversation.replaceDraft("")
        let key = rowKey(chat), words = DeskQueued(id: "q", rid: "r", text: "再查一遍", moment: "after")
        model.takenBack(key, words)
        #expect(model.conversation.draft == "再查一遍" && model.notice == nil)
        model.conversation.replaceDraft("先写了一半 \n")
        model.takenBack(key, words)
        #expect(model.conversation.draft == "先写了一半\n再查一遍", "below what is written there")
        model.takenBack(key, DeskQueued(id: "h", text: "这句不要了", moment: "held"))
        #expect(model.conversation.draft == "先写了一半\n再查一遍" && model.notice == "不发了")
        model.takenBack("codex:another", words)
        #expect(model.conversation.draft == "先写了一半\n再查一遍" && model.notice == "撤回了")
    }
}
