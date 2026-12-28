import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

/// Synthetic Codex transport for offline tests of dev.102 mobile actions, standalone commands,
/// `intent == "start"` vs `intent == "command"`, compaction notices, and stop turn guards.
private final class MobileActionsComputer: RelayStreamingTransport, @unchecked Sendable {
    struct TimeoutError: Error {}

    private let stateBox: Mutexed<JSONValue>
    private let commandsBox: Mutexed<[JSONValue]>
    private let sendHandlerBox: Mutexed<@Sendable (JSONValue) throws -> JSONValue>
    private let recordedBox = Mutexed<[(path: String, body: JSONValue)]>([])
    private let streamsBox = Mutexed<[AsyncThrowingStream<[UInt8], any Error>.Continuation]>([])

    init(state: JSONValue, commands: [JSONValue] = [],
         onSend: @escaping @Sendable (JSONValue) throws -> JSONValue) {
        self.stateBox = Mutexed(state)
        self.commandsBox = Mutexed(commands)
        self.sendHandlerBox = Mutexed(onSend)
    }

    func setState(_ next: JSONValue) {
        stateBox.withLock { $0 = next }
    }

    var recorded: [(path: String, body: JSONValue)] {
        recordedBox.withLock { $0 }
    }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let path = request.url.path
        let parsedBody = request.body.flatMap { try? JSONValue.parse($0) } ?? [:]
        recordedBox.withLock { $0.append((path, parsedBody)) }

        if path.hasSuffix("/api/codex/state") {
            let state = stateBox.withLock { $0 }
            return RelayResponse(status: 200, headers: ["content-type": "application/json"], body: try state.encoded())
        }
        if path.hasSuffix("/api/composer/commands") {
            let items = commandsBox.withLock { $0 }
            let reply: JSONValue = ["items": .array(items)]
            return RelayResponse(status: 200, headers: ["content-type": "application/json"], body: try reply.encoded())
        }
        if path.hasSuffix("/api/codex/send") {
            let handler = sendHandlerBox.withLock { $0 }
            let reply = try handler(parsedBody)
            return RelayResponse(status: 200, headers: ["content-type": "application/json"], body: try reply.encoded())
        }
        if path.hasSuffix("/api/codex/stop") {
            let reply: JSONValue = ["ok": true, "accepted": true, "ended": true, "turn_id": parsedBody["turn_id"]]
            return RelayResponse(status: 200, headers: ["content-type": "application/json"], body: try reply.encoded())
        }
        if path.hasSuffix("/api/codex/receipt") {
            return .json(#"{"state":"unknown"}"#)
        }
        return RelayResponse(status: 404)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        let (chunks, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        streamsBox.withLock { $0.append(continuation) }
        return RelayStream(status: 200, chunks: chunks)
    }
}

@MainActor
struct CodexMobileActionsTests {
    private let device = String(repeating: "b", count: 32)
    private var key: ChatKey { ChatKey(scope: "scope", device: device, app: "codex", chat: "thread-1") }
    private var otherKey: ChatKey { ChatKey(scope: "scope", device: device, app: "codex", chat: "thread-2") }

    private let catalog: JSONValue = [
        "models": [
            ["id": "gpt-5.4", "name": "GPT-5.4", "efforts": ["low", "medium", "high", "persistent"], "default_effort": "high"],
            ["id": "gpt-5.3", "name": "GPT-5.3", "efforts": ["low", "medium", "high"], "default_effort": "medium"],
            ["id": "edge-model", "name": "Edge", "efforts": ["low", "persistent"], "default_effort": "persistent"],
        ]
    ]

    private func until(_ done: () async -> Bool) async {
        for _ in 0..<2_000 {
            if await done() { return }
            await Task.yield()
        }
    }

    @Test func parsesMobileActionsAndSeparatesCapabilityManagedFromTurnManaged() {
        let state = parseControl([
            "available": true,
            "running": true,
            "managed": true,
            "route": "apptools",
            "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": [
                "commands": ["compact", "plan", "goal", "persistent"],
                "managed": false,
                "goal_known": true,
                "goal": ["objective": "整理测试报告", "status": "active"],
            ],
        ])
        let actions = CodexMobileActions.resolve(control: state, saved: [:], composerCommands: nil)
        #expect(actions.hasMobileActions)
        #expect(actions.commands == ["compact", "plan", "goal", "persistent"])
        #expect(!actions.supportsManaged)
        #expect(actions.turnManaged)
        #expect(actions.goalKnown)
        #expect(actions.goal == CodexGoal(objective: "整理测试报告", status: "active"))
        #expect(!actions.canRunIdleCommand)
        #expect(!actions.canCompact)
        #expect(!actions.canPauseGoal)

        let idleManaged = parseControl([
            "available": true,
            "running": false,
            "managed": false,
            "route": "apptools",
            "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": [
                "commands": ["compact", "plan", "goal", "persistent"],
                "managed": true,
                "goal_known": false,
                "goal": .null,
            ],
        ])
        let resolved = CodexMobileActions.resolve(control: idleManaged, saved: [:], composerCommands: nil)
        #expect(resolved.supportsManaged)
        #expect(!resolved.turnManaged)
        #expect(!resolved.goalKnown)
        #expect(resolved.goal == nil)
        #expect(resolved.canRunIdleCommand)
    }

    @Test func mergesGoalAndPersistentOnlyWhenModelAndCommandsBothSupportPersistent() {
        let persistentModelState = parseControl([
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": [
                "commands": ["compact", "plan", "goal", "persistent"],
                "managed": true,
                "goal_known": true,
                "goal": .null,
            ],
        ])
        let merged = CodexMobileActions.resolve(control: persistentModelState, saved: [:], composerCommands: nil)
        #expect(merged.supportsPersistent)
        #expect(merged.mergesGoalWithPersistent)
        #expect(!merged.supportsGoal)
        #expect(merged.selectableEfforts(for: "gpt-5.4", catalog: catalog).contains("persistent"))
        #expect(effortName("persistent") == "∞")
        #expect(Labels.effort("persistent") == "∞")

        // Saved non-persistent model switches capability evaluation to the saved model.
        let savedOtherModel: JSONValue = ["settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"]]
        let nonPersistent = CodexMobileActions.resolve(control: persistentModelState, saved: savedOtherModel, composerCommands: nil)
        #expect(!nonPersistent.supportsPersistent)
        #expect(!nonPersistent.mergesGoalWithPersistent)
        #expect(nonPersistent.supportsGoal)
        #expect(!nonPersistent.selectableEfforts(for: "gpt-5.3", catalog: catalog).contains("persistent"))

        // Model supports persistent in catalog, but route commands do NOT include persistent: must NOT enable it.
        let noPersistentCommand = parseControl([
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": [
                "commands": ["compact", "plan", "goal"],
                "managed": false,
                "goal_known": true,
                "goal": .null,
            ],
        ])
        let restricted = CodexMobileActions.resolve(control: noPersistentCommand, saved: [:], composerCommands: nil)
        #expect(!restricted.supportsPersistent)
        #expect(restricted.supportsGoal)
        #expect(!restricted.selectableEfforts(for: "gpt-5.4", catalog: catalog).contains("persistent"))
    }

    @Test func oldComputerWithoutMobileActionsUsesComposerCommandsAndCapabilitiesNow() {
        let oldState = parseControl([
            "available": true,
            "running": false,
            "route": "legacy",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
        ])
        // Before composer/commands returns, nothing command-based is force-enabled.
        let unloaded = CodexMobileActions.resolve(control: oldState, saved: [:], composerCommands: nil)
        #expect(!unloaded.hasMobileActions)
        #expect(unloaded.commands.isEmpty)
        #expect(!unloaded.supportsCompact)
        #expect(!unloaded.supportsGoal)
        #expect(!unloaded.supportsPersistent)
        #expect(!unloaded.supportsManaged)
        #expect(unloaded.canPlan)

        // Old computer returns only /compact from composer/commands.
        let compactOnly = CodexMobileActions.resolve(
            control: oldState,
            saved: [:],
            composerCommands: [["name": "compact", "text": "/compact", "title": "压缩上下文"]]
        )
        #expect(compactOnly.supportsCompact)
        #expect(!compactOnly.supportsGoal)
        #expect(!compactOnly.supportsPersistent)
        #expect(!compactOnly.supportsManaged)

        // Old computer / apptools without runtime: capabilities_now disables slash_commands and mode.
        let disabledState = parseControl([
            "available": true,
            "running": false,
            "route": "apptools",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
            "capabilities_now": ["slash_commands": false, "settings": ["model", "effort"]],
        ])
        let blocked = CodexMobileActions.resolve(
            control: disabledState,
            saved: [:],
            composerCommands: [["name": "compact", "text": "/compact"]]
        )
        #expect(!blocked.supportsCompact)
        #expect(!blocked.canPlan)
        #expect(!blocked.supportsGoal)
        #expect(!blocked.supportsPersistent)
        #expect(!blocked.supportsManaged)
    }

    @Test func planPersistentAndManagedTransitionsAreMutuallyExclusiveAndReturnValidDefaultEffort() {
        let gpt54 = codexModelRow(id: "gpt-5.4", catalog: catalog)
        let gpt53 = codexModelRow(id: "gpt-5.3", catalog: catalog)
        let edge = codexModelRow(id: "edge-model", catalog: catalog)

        #expect(validDefaultCodexEffort(for: gpt54) == "high")
        #expect(validDefaultCodexEffort(for: edge) == "low")
        #expect(validDefaultCodexEffort(for: nil) == "high")

        let base: JSONValue = ["model": "gpt-5.4", "effort": "medium", "mode": "default"]
        let persistentOn = codexSettingsSelectingPersistent(true, from: base, model: gpt54)
        #expect(persistentOn["effort"].string() == "persistent")
        #expect(persistentOn["mode"].string() == "default")
        #expect(!persistentOn.has("managed"))

        // Switching to Plan exits Persistent and returns model's valid default effort.
        let planOn = codexSettingsSelectingPlan(true, from: persistentOn, model: gpt54)
        #expect(planOn["mode"].string() == "plan")
        #expect(planOn["effort"].string() == "high")
        #expect(!planOn.has("managed"))

        // Cancelling Plan returns mode="default".
        let planOff = codexSettingsSelectingPlan(false, from: planOn, model: gpt54)
        #expect(planOff["mode"].string() == "default")
        #expect(planOff["effort"].string() == "high")

        // Selecting Persistent from Plan clears Plan mode.
        let persistentFromPlan = codexSettingsSelectingEffort("persistent", from: planOn, model: gpt54)
        #expect(persistentFromPlan["effort"].string() == "persistent")
        #expect(persistentFromPlan["mode"].string() == "default")

        // Selecting Managed clears Plan & exits Persistent; cancelling Managed removes the key.
        let managedOn = codexSettingsSelectingManaged(true, from: persistentOn, model: gpt54)
        #expect(managedOn["managed"].bool())
        #expect(managedOn["mode"].string() == "default")
        #expect(managedOn["effort"].string() == "high")
        let managedOff = codexSettingsSelectingManaged(false, from: managedOn, model: gpt54)
        #expect(!managedOff.has("managed"))

        // Switching from a persistent model to a non-persistent model exits Persistent to valid default effort.
        let switched = codexSettingsSelectingModel(gpt53!, from: persistentOn, allowPersistent: true)
        #expect(switched["model"].string() == "gpt-5.3")
        #expect(switched["effort"].string() == "medium")

        // Model chip label uses ∞ when persistent effort is chosen.
        let labels = chipLabels(app: "codex", raw: ["catalog": catalog, "settings": base], saved: ["settings": persistentOn])
        #expect(labels.model == "GPT-5.4 · ∞")
    }

    @Test func goalControlsGateOnIdleAndGoalState() {
        func resolveGoal(running: Bool = false, compacting: Bool = false, goalKnown: Bool, goal: JSONValue) -> CodexMobileActions {
            let state = parseControl([
                "available": true,
                "running": .bool(running),
                "compacting": .bool(compacting),
                "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
                "catalog": catalog,
                "mobile_actions": [
                    "commands": ["compact", "plan", "goal", "persistent"],
                    "managed": true,
                    "goal_known": .bool(goalKnown),
                    "goal": goal,
                ],
            ])
            return CodexMobileActions.resolve(control: state, saved: [:], composerCommands: nil)
        }

        let unknown = resolveGoal(goalKnown: false, goal: .null)
        #expect(unknown.supportsGoal && unknown.canQueryGoalStatus && unknown.canStartGoal)
        #expect(!unknown.canPauseGoal && !unknown.canResumeGoal && !unknown.canClearGoal)

        let active = resolveGoal(goalKnown: true, goal: ["objective": "修完所有测试", "status": "active"])
        #expect(active.canPauseGoal && !active.canResumeGoal && active.canClearGoal)

        let paused = resolveGoal(goalKnown: true, goal: ["objective": "修完所有测试", "status": "paused"])
        #expect(!paused.canPauseGoal && paused.canResumeGoal && paused.canClearGoal)

        let complete = resolveGoal(goalKnown: true, goal: ["objective": "修完所有测试", "status": "complete"])
        #expect(!complete.canPauseGoal && !complete.canResumeGoal && complete.canClearGoal)

        let running = resolveGoal(running: true, goalKnown: true, goal: ["objective": "修完所有测试", "status": "active"])
        #expect(!running.canPauseGoal && !running.canClearGoal && !running.canQueryGoalStatus && !running.canStartGoal && !running.canCompact)

        let compacting = resolveGoal(compacting: true, goalKnown: true, goal: ["objective": "修完所有测试", "status": "active"])
        #expect(!compacting.canPauseGoal && !compacting.canClearGoal && !compacting.canCompact)
    }

    @Test func slashCommandInterceptionDistinguishesModesStandaloneCommandsAndRealTasks() {
        let gpt54 = codexModelRow(id: "gpt-5.4", catalog: catalog)
        let gpt53 = codexModelRow(id: "gpt-5.3", catalog: catalog)
        let persistentActions = CodexMobileActions.resolve(control: parseControl([
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.4", "effort": "persistent", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": ["commands": ["compact", "plan", "goal", "persistent"], "managed": true],
        ]), saved: [:], composerCommands: nil)

        // Bare /plan exits persistent to model default effort.
        if case .selectSettings(let settings, _, _) = codexSlashCommand(
            "/plan", actions: persistentActions, running: false, compacting: false,
            chosen: ["model": "gpt-5.4", "effort": "persistent", "mode": "default"], model: gpt54
        ) {
            #expect(settings["mode"].string() == "plan")
            #expect(settings["effort"].string() == "high")
        } else {
            Issue.record("Expected /plan to select plan settings")
        }

        // Bare /goal on persistent model is synonymous with /persistent.
        if case .selectSettings(let settings, _, _) = codexSlashCommand(
            "/goal", actions: persistentActions, running: false, compacting: false,
            chosen: ["model": "gpt-5.4", "effort": "high", "mode": "plan"], model: gpt54
        ) {
            #expect(settings["effort"].string() == "persistent")
            #expect(settings["mode"].string() == "default")
        } else {
            Issue.record("Expected bare /goal on persistent model to enable persistent")
        }

        // Tasks with arguments pass through (`nil`) as real sends (`intent == "start"`).
        #expect(codexSlashCommand("/plan 重构输入区", actions: persistentActions, running: false, compacting: false,
                                  chosen: ["model": "gpt-5.4", "effort": "high"], model: gpt54) == nil)
        #expect(codexSlashCommand("/persistent 跑完所有测试", actions: persistentActions, running: false, compacting: false,
                                  chosen: ["model": "gpt-5.4", "effort": "high"], model: gpt54) == nil)
        #expect(codexSlashCommand("/goal 持续验证", actions: persistentActions, running: false, compacting: false,
                                  chosen: ["model": "gpt-5.4", "effort": "high"], model: gpt54) == nil)

        // Non-persistent model refuses /persistent and routes /goal status cleanly.
        let goalActions = CodexMobileActions.resolve(control: parseControl([
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": ["commands": ["compact", "plan", "goal", "persistent"], "managed": true, "goal_known": true, "goal": .null],
        ]), saved: [:], composerCommands: nil)
        if case .refuse = codexSlashCommand("/persistent", actions: goalActions, running: false, compacting: false,
                                            chosen: ["model": "gpt-5.3", "effort": "medium"], model: gpt53) {
        } else {
            Issue.record("Expected /persistent to be refused on non-persistent model")
        }
        #expect(codexSlashCommand("/goal", actions: goalActions, running: false, compacting: false,
                                  chosen: ["model": "gpt-5.3", "effort": "medium"], model: gpt53) == .runCommand("/goal status"))
        if case .refuse = codexSlashCommand("/goal pause", actions: goalActions, running: false, compacting: false,
                                            chosen: ["model": "gpt-5.3", "effort": "medium"], model: gpt53) {
        } else {
            Issue.record("Expected /goal pause without an existing goal to be refused")
        }
        #expect(codexSlashCommand("/compact", actions: goalActions, running: false, compacting: false,
                                  chosen: ["model": "gpt-5.3", "effort": "medium"], model: gpt53) == .runCommand("/compact"))
    }

    @Test func intentStartWithCommandKeepsOutboxBubbleWhileIntentCommandDoesNot() async {
        // Pure helper checks: intent="start" is a real turn, intent="command" and legacy command-only are bubbleless.
        let startResult: JSONValue = ["accepted": true, "delivery_state": "accepted", "intent": "start", "command": "/plan"]
        let commandResult: JSONValue = ["accepted": true, "delivery_state": "accepted", "intent": "command", "command": "/compact", "text": "已请求原生压缩，等待完成。"]
        let legacyCompact: JSONValue = ["accepted": true, "command": "/compact"]

        #expect(!isCommandOnlyReply(startResult))
        #expect(isCommandOnlyReply(commandResult))
        #expect(isCommandOnlyReply(legacyCompact))

        #expect(receiptLabel(state: "accepted", result: startResult, action: "send") == "已接收")
        #expect(receiptLabel(state: "accepted", result: commandResult, action: "send") == "已送达")
        #expect(receiptLabel(state: "accepted", result: legacyCompact, action: "send") == "已送达")

        // End-to-end ChatModel + Outbox verification for `/plan 写方案`.
        let store = LocalStore(folder: temporaryFolder())
        let state: JSONValue = [
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
        ]
        let computer = MobileActionsComputer(state: state) { body in
            let rid = body["request_id"].string()
            return [
                "ok": true,
                "accepted": true,
                "delivery_state": "accepted",
                "request_id": .string(rid),
                "intent": "start",
                "command": "/plan",
                "text": "已交给 Codex",
                "evidence": ["source": "codex_app_server"],
            ]
        }
        let ids = Mutexed(0)
        let chat = ChatModel(pacer: IdlePacer(), store: store,
                             newID: { ids.withLock { $0 += 1; return "req-\($0)" } }, now: { 1_800_000_000_000 })
        chat.bind(key, client: RelayClient(origin: .default, transport: computer),
                  clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        await until { chat.ready && chat.control.available }

        chat.edit("/plan 写方案")
        chat.send()
        await chat.settleSends()

        let record = chat.submissions.first
        #expect(record?.label == "已接收")
        let payload = jsonValue(record?.body ?? "{}")
        let command = payload[SendNote.command]
        #expect(command.isNull)
        #expect(outboxSends(chat.submissions, messages: [], now: 1_800_000_010_000).map(\.request) == ["req-1"])
    }

    @Test func standaloneCompactPreservesDraftAttachmentsSettingsAndTracksNativeNoticeLifecycle() async {
        let store = LocalStore(folder: temporaryFolder())
        let idleState: JSONValue = [
            "available": true,
            "running": false,
            "compacting": false,
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": ["commands": ["compact", "plan", "goal", "persistent"], "managed": true, "goal_known": true, "goal": .null],
        ]
        let compactingState: JSONValue = [
            "available": true,
            "running": true,
            "compacting": true,
            "compact_started": 1_765_000_000,
            "step": "compact",
            "managed": true,
            "active_turn_id": "compact-turn",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
            "mobile_actions": ["commands": ["compact", "plan", "goal", "persistent"], "managed": true, "goal_known": true, "goal": .null],
        ]
        let computer = MobileActionsComputer(state: idleState) { body in
            let rid = body["request_id"].string()
            return [
                "ok": true,
                "accepted": true,
                "delivery_state": "accepted",
                "request_id": .string(rid),
                "intent": "command",
                "command": "/compact",
                "text": "已请求原生压缩，等待完成。",
            ]
        }

        let ids = Mutexed(0)
        let client = RelayClient(origin: .default, transport: computer)
        let chat = ChatModel(pacer: IdlePacer(), store: store,
                             newID: { ids.withLock { $0 += 1; return "cmd-\($0)" } }, now: { 1_800_000_000_000 })
        let workspace = WorkspaceModel(store: store, newID: { "w-1" }, now: { 1_800_000_000_000 })
        chat.extras = { try workspace.sendExtras() }
        chat.boundSettings = { workspace.boundSettings() }
        chat.sentExtras = { k, extras in workspace.clearSent(k, extras) }

        workspace.bind(key, client: client, clientGeneration: 0, synthetic: false)
        chat.bind(key, client: client, clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        await until { chat.ready && workspace.ready && chat.control.available }

        // Put a real draft, a reference, and bound Plan settings in place before compacting.
        chat.edit("不要吞掉我的草稿")
        await chat.flushDraft()
        workspace.addReference(["id": "ref-1", "kind": "skill", "name": "review"])
        workspace.selectSettings(["model": "gpt-5.4", "effort": "high", "mode": "plan"],
                                 expected: idleState["settings"])
        await workspace.settle()

        // Cross-conversation guard: wrong key must do nothing.
        chat.runCommand("/compact", for: otherKey)
        await chat.settleSends()
        #expect(computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }.isEmpty)

        // Transition server to compacting right after the command is received.
        computer.setState(compactingState)
        chat.runCommand("/compact", for: key)
        await chat.settleSends()

        let sends = computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }
        #expect(sends.count == 1)
        let sentBody = sends[0].body
        #expect(sentBody["id"].string() == key.chat)
        #expect(sentBody["request_id"].string() == "cmd-1")
        #expect(sentBody["text"].string() == "/compact")
        #expect(sentBody["intent"].string() == "auto")
        #expect(!sentBody.has("attachments"))
        #expect(!sentBody.has("references"))
        #expect(!sentBody.has("settings"))
        #expect(!sentBody.has("expected_settings"))

        // Draft (memory & disk), references, and bound settings MUST remain intact.
        #expect(chat.draft == "不要吞掉我的草稿")
        #expect(await store.draft(key) == "不要吞掉我的草稿")
        #expect(workspace.saved["references"].array.count == 1)
        #expect(workspace.boundSettings()["settings"]["mode"].string() == "plan")
        // Never enters chat outbox bubbles.
        #expect(outboxSends(chat.submissions, messages: [], now: 1_800_000_005_000).isEmpty)
        #expect(chat.commandNotice == "已请求原生压缩，等待完成。")
        #expect(!chat.commandNoticeFailed)
        #expect(chat.control.compacting)
        #expect(chat.compactStatus == .compacting(started: 1_765_000_000))

        // Compaction completes with native_notice / native_notice_id / native_failed=false.
        chat.applyState(key, [
            "available": true,
            "running": false,
            "compacting": false,
            "native_notice_id": "notice-ok-1",
            "native_failed": false,
            "native_notice": "上下文压缩完成",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
        ])
        #expect(chat.compactStatus == .succeeded("上下文压缩完成"))
        #expect(chat.commandNotice == "上下文压缩完成")
        #expect(!chat.commandNoticeFailed)

        // Same native_notice_id does not re-emit after dismiss.
        chat.dismissCommandNotice()
        chat.applyState(key, [
            "available": true,
            "running": false,
            "compacting": false,
            "native_notice_id": "notice-ok-1",
            "native_failed": false,
            "native_notice": "上下文压缩完成",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
        ])
        #expect(chat.commandNotice == nil)

        // A new native_failed notice reports unconfirmed compaction.
        chat.applyState(key, [
            "available": true,
            "running": false,
            "compacting": false,
            "native_notice_id": "notice-fail-2",
            "native_failed": true,
            "native_notice": "压缩已结束，未确认成功",
            "settings": ["model": "gpt-5.4", "effort": "high", "mode": "default"],
            "catalog": catalog,
        ])
        #expect(chat.compactStatus == .unconfirmed("压缩已结束，未确认成功"))
        #expect(chat.commandNotice == "压缩已结束，未确认成功")
        #expect(chat.commandNoticeFailed)
    }

    @Test func unconfirmedStandaloneCommandNeverAutoResendsAndRefusesWhileRunning() async {
        let store = LocalStore(folder: temporaryFolder())
        let idleState: JSONValue = [
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
            "catalog": catalog,
        ]
        let computer = MobileActionsComputer(state: idleState) { _ in
            throw MobileActionsComputer.TimeoutError()
        }
        let ids = Mutexed(0)
        let chat = ChatModel(pacer: IdlePacer(), store: store,
                             newID: { ids.withLock { $0 += 1; return "cmd-\($0)" } }, now: { 1_800_000_000_000 })
        chat.bind(key, client: RelayClient(origin: .default, transport: computer),
                  clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        await until { chat.ready && chat.control.available }

        chat.edit("保留草稿")
        chat.runCommand("/compact", for: key)
        await chat.settleSends()

        #expect(computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }.count == 1)
        #expect(chat.submissions.first?.label == unknownReceiptLabel)
        #expect(chat.compactStatus == .unconfirmed(CodexActionCopy.compactUnconfirmed()))
        #expect(chat.commandNoticeFailed)
        #expect(chat.draft == "保留草稿")
        #expect(outboxSends(chat.submissions, messages: [], now: 1_800_000_005_000).isEmpty)

        // Second tap while previous /compact is unconfirmed must NOT resend.
        chat.runCommand("/compact", for: key)
        await chat.settleSends()
        #expect(computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }.count == 1)

        // Running conversation must refuse idle-only commands.
        chat.applyState(key, ["available": true, "running": true, "active_turn_id": "t-live", "settings": idleState["settings"]])
        chat.runCommand("/goal status", for: key)
        await chat.settleSends()
        #expect(computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }.count == 1)
    }

    @Test func sendGoalStartsRealTurnKeepingMainDraftAndStopRequiresActiveTurnID() async {
        let store = LocalStore(folder: temporaryFolder())
        let state: JSONValue = [
            "available": true,
            "running": false,
            "settings": ["model": "gpt-5.3", "effort": "medium", "mode": "default"],
            "catalog": catalog,
        ]
        let computer = MobileActionsComputer(state: state) { body in
            let rid = body["request_id"].string()
            return [
                "ok": true,
                "accepted": true,
                "delivery_state": "accepted",
                "request_id": .string(rid),
                "intent": "start",
                "command": "/goal",
                "text": "已交给 Codex",
            ]
        }
        let ids = Mutexed(0)
        let chat = ChatModel(pacer: IdlePacer(), store: store,
                             newID: { ids.withLock { $0 += 1; return "goal-\($0)" } }, now: { 1_800_000_000_000 })
        chat.bind(key, client: RelayClient(origin: .default, transport: computer),
                  clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        await until { chat.ready && chat.control.available }

        chat.edit("主输入框的草稿")
        await chat.flushDraft()
        chat.sendGoal("把所有单元测试补全", for: key)
        await chat.settleSends()

        let sends = computer.recorded.filter { $0.path.hasSuffix("/api/codex/send") }
        #expect(sends.count == 1)
        #expect(sends[0].body["text"].string() == "/goal 把所有单元测试补全")
        #expect(chat.draft == "主输入框的草稿")
        #expect(await store.draft(key) == "主输入框的草稿")
        // intent == "start" stays in outbox as a real user message bubble.
        #expect(outboxSends(chat.submissions, messages: [], now: 1_800_000_005_000).map(\.request) == ["goal-1"])

        // Stop on Codex refuses when turn_id is empty, and sends exact turn_id when present.
        chat.applyState(key, ["available": true, "running": true, "active_turn_id": "", "settings": state["settings"]])
        chat.stop()
        await chat.settleSends()
        #expect(computer.recorded.filter { $0.path.hasSuffix("/api/codex/stop") }.isEmpty)

        chat.applyState(key, ["available": true, "running": true, "active_turn_id": "turn-42", "settings": state["settings"]])
        chat.stop()
        await chat.settleSends()
        let stops = computer.recorded.filter { $0.path.hasSuffix("/api/codex/stop") }
        #expect(stops.count == 1)
        #expect(stops[0].body["turn_id"].string() == "turn-42")
    }

    @Test func copySupportsBothChineseAndEnglish() {
        #expect(CodexActionCopy.panelTitle(language: "zh-Hans") == "模式与操作")
        #expect(CodexActionCopy.panelTitle(language: "en") == "Mode & Actions")
        #expect(CodexActionCopy.persistentTitle(language: "zh-Hans") == "∞ 持续模式")
        #expect(CodexActionCopy.persistentTitle(language: "en") == "∞ Persistent")
        #expect(CodexActionCopy.compactConfirmButton(language: "zh-Hans") == "开始压缩")
        #expect(CodexActionCopy.compactConfirmButton(language: "en") == "Compact")
        #expect(CodexActionCopy.compactSubtitle(percent: 64, status: .idle, language: "en").contains("64%"))
        #expect(CodexActionCopy.compactSubtitle(percent: 64, status: .idle, language: "zh-Hans").contains("64%"))
    }
}
