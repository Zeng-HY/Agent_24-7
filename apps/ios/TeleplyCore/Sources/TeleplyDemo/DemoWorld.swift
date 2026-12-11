import Foundation
import Synchronization
import TeleplyModel

/// 开发者选项 → 示例网络 (Android FixtureNetwork): how the demo computer answers, to see the app on a slow or
/// broken connection. Only computer routes (/d/…) wait or fail; the account service answers at once.
public enum DemoNetwork: String, Sendable, CaseIterable {
    case instant, normal, slow, offline

    public var label: String {
        switch self {
        case .instant: return "立即"
        case .normal: return "一般"
        case .slow: return "慢"
        case .offline: return "断开"
        }
    }

    public var delay: Duration {
        switch self {
        case .normal: return .milliseconds(400)
        case .slow: return .milliseconds(2_500)
        case .instant, .offline: return .zero
        }
    }
}

/// The local demo's shared state (Android FixtureWorld): deliberately synthetic, never a real service or real
/// credentials. Phase 1 holds what reading needs; answers, queues and archiving arrive with phases 2 and 3.
public final class DemoWorld: Sendable {
    struct State {
        var layoutPinned = ["codex:demo"]
        var layoutGroups = [(id: "grp_demo", name: "重点项目", color: "blue", sort: "manual", collapsed: false,
                             items: ["claude:claude-demo", "codex:missing-demo"])]
        var layoutMetaCache: [String: JSONValue] = ["codex:missing-demo": ["app": "codex", "id": "missing-demo", "title": "旧的示例讨论"]]
        var layoutRevision: Int64 = 1
        var forks: [String: JSONValue] = [:]
        var forkPromptFailure = false
        var inferByDevice: [String: Bool] = [:]
        var unlinkedDevices = Set<String>()
        var signedIn = false
        var network = DemoNetwork.instant
        var devices = [
            Computer(id: DemoData.computerA, label: "测试电脑 A", connectable: true),
            Computer(id: DemoData.computerB, label: "测试电脑 B", connectable: true),
            Computer(id: DemoData.offline, label: "离线电脑", connectable: false),
        ]
        /// State reads asked of the demo computer (source, conversation, fresh): polls must not ask for fresh ones.
        var stateReads: [(app: String, chat: String, fresh: Bool)] = []
        // What sending changes (Android FixtureWorld): a turn per source, its queue, receipts by request id.
        var running: [String: Bool] = [:]
        var turns: [String: String] = [:]
        /// 0.6.4: when each source's running turn began, Unix seconds.
        var turnStarted: [String: Int] = [:]
        var turnCount = 0
        var queues: [String: [Queued]] = [:]
        var receipts: [String: JSONValue] = [:]
        // Claude has no receipts: Enter in its box, then its record is looked at (chat/check).
        var claudeOffset: Int64 = 0
        var claudeChecks: [Int64: Int] = [:]
        var claudeModel = "Opus 4.7"
        var claudeEffort = "高"
        var claudeMode = "default"
        /// Claude's model lists the computer keeps, by conversation, oldest first.
        var claudeCatalogs: [(chat: String, catalog: JSONValue)] = []
        var desktopMenuReads = 0
        /// 11-17: the demo computer's one Codex reset credit has been used.
        var codexResetUsed = false
        var deepseekModel = "deepseek-v4"
        var deepseekEffort = "high"
        var deepseekPermission = "workspace"
        // What answering changes (Android FixtureWorld): the cards each source shows until they are dealt with.
        var codexAnswered = false
        var storeChoice = "t-choice-1"
        var claudeStep = 0
        var deepseekDecided = false
        var nextPressed = ""
        var tasksDone: Set<String> = []
        var planDone = false
        // New conversations: requests by id, and the conversations they made (newest last).
        var newRequests: [String: JSONValue] = [:]
        var drafts = 0
        var sideChatRequests: [String: (signature: String, result: JSONValue)] = [:]
        var sideChatCount = 0
        var created: [(row: JSONValue, text: String)] = []
        // Archived and deleted conversations, as "app:id".
        var archived: [String] = []
        var deleted: Set<String> = []
        // 遥应通知: the phones' tokens the demo service keeps, and whether it could send at all.
        var pushTokens: Set<String> = []
        var pushAvailable = true
        // Notifications (Bark) and voice.
        var bark = ""
        var recent: [JSONValue] = []
        var dictionaries: [String: DemoVoiceDictionary] = [:]
        var voicePieces = 0
        // The fake testing helper's own addresses (handoff 3.7): the cards it has answered, the sends it has taken,
        // where each request stands, and the conversations its new-conversation steps made.
        var testingAnswered: Set<String> = []
        var testingStopped = false
        var testingSends: [String: JSONValue] = [:]
        var testingSelections: [String: JSONValue] = [:]
        var testingCreates: [String: JSONValue] = [:]
        var testingNew = 0
        // 11-27: 插话等待示例's one command was ended by 结束这条命令，马上插话.
        var steerKilled = false
    }

    let state = Mutex(State())

    /// Set for the website's pictures: this computer has DeepSeek alone, in the phone's language (DemoSite).
    public let site: DemoSite?
    private let storeSnapshot: Mutex<DemoStore?>
    public var store: DemoStore? { storeSnapshot.withLock { $0 } }

    public func setRecordingPhase(_ phase: RecordingPhase) {
        storeSnapshot.withLock { $0?.recording = phase }
    }
    /// The fake `testing` helper is offered too (handoff 3.7): off by default, so the demo answers exactly as it did
    /// before the 0.9.0 work (the screenshot tour's rows and tree must match 0.8.0). `-TeleplyDemoAgents` turns it on.
    public let testingChoicesAvailable: Bool
    public let testingAgent: Bool
    /// 文件预览示例 is listed too (file-preview design §6.1): off by default, so the screenshot tour's rows stay as they
    /// were. `-TeleplyDemoFiles` turns it on.
    public let filesDemo: Bool
    /// 插话等待示例 is listed too (design 11-27 §4.2, §4.3): off by default, so the screenshot tour's rows stay as they
    /// were. `-TeleplyDemoSteer` turns it on; a test may say so itself.
    public let steerDemo: Bool

    public init(site: DemoSite? = nil, store: DemoStore? = nil, testingAgent: Bool = false, testingChoicesAvailable: Bool = true, filesDemo: Bool = false, steerDemo: Bool = SteerDemo.on) {
        self.site = site
        self.storeSnapshot = Mutex(store)
        self.testingChoicesAvailable = testingChoicesAvailable
        self.testingAgent = testingAgent
        self.filesDemo = filesDemo
        self.steerDemo = steerDemo
        if store?.recording != nil { state.withLock { $0.signedIn = true } }
        if let devices = store?.computers ?? site?.computers { state.withLock { $0.devices = devices } }
    }

    public var network: DemoNetwork {
        get { state.withLock { $0.network } }
        set { state.withLock { $0.network = newValue } }
    }

    public var stateReads: [(app: String, chat: String, fresh: Bool)] {
        state.withLock { $0.stateReads }
    }

    /// The desktop apps each demo computer has; 测试电脑 B has no Claude, like a tester's (Android 0.9.1). 测试电脑 A
    /// also has the fake testing helper when this demo was opened with it (handoff 3.7); otherwise exactly as before.
    func apps(of device: String) -> [String] {
        if let store { return store.apps }
        if site != nil { return ["deepseek"] }
        var apps = device == DemoData.computerB ? ["codex", "deepseek"] : DemoData.builtinApps
        if testingAgent, device == DemoData.computerA { apps.append("testing") }
        return apps
    }

    /// Times the demo computer opened Claude's menus on its desktop (only 刷新 or a first read should).
    public var desktopMenuReads: Int {
        state.withLock { $0.desktopMenuReads }
    }

    // MARK: What the demo computer does when asked (Android FixtureWorld)

    /// A source's state as /api/{app}/state reports it, with the turn, queue and settings that sending changed.
    func control(app: String, chat: String) -> JSONValue {
        if let store { return state.withLock { store.state(chat: chat, selected: $0.storeChoice) } }
        return state.withLock { state in Self.control(state, app: app, chat: chat, site: site, steer: steerDemo) }
    }

    private static func control(_ state: State, app: String, chat: String, site: DemoSite? = nil,
                                steer: Bool = false) -> JSONValue {
        let queued = state.queues[app] ?? []
        let fixtureRunning = chat == "running-demo"  // 0.6.4: the list's running row, also on its page
        let run = state.running[app] == true || fixtureRunning
        let turn = state.turns[app] ?? (fixtureRunning ? "fixture-running" : "")
        var fields = (site?.state(chat: chat) ?? DemoData.state(app: app, chat: chat)).object
        // The cards as far as they have been answered; a conversation the demo just made has nothing waiting.
        let made = state.created.contains { $0.row["id"].string() == chat }
        switch app {
        case _ where made || fixtureRunning || chat == SendDemo.chat || chat == SteerDemo.chat:
            fields["prompt"] = nil
            fields["interactions"] = []
            fields["questions"] = []
        case "claude" where chat == "claude-next":
            fields["tasks"] = .array([DemoData.taskTitle].filter { !state.tasksDone.contains($0) }.map(JSONValue.string))
        case "claude":
            if state.claudeStep == 1 { fields["prompt"] = DemoData.claudeSecond }
            if state.claudeStep >= 2 { fields["prompt"] = nil }
        case "deepseek":
            if state.deepseekDecided { fields["interactions"] = [] }
        default:
            if chat == "plan-demo" {
                fields["plan"] = ["id": "plan-item-1", "turn_id": "plan-turn", "text": .string(DemoData.plan), "ready": .bool(!state.planDone && !run)]
            } else if state.codexAnswered, case .object(var card)? = fields["questions"]?.array.first {
                card["status"] = "answered"
                card["editable"] = true
                fields["questions"] = [.object(card)]
            }
        }
        fields["running"] = .bool(run)
        fields["active_turn_id"] = .string(run ? turn : "")
        fields["turn_id"] = .string(turn)
        let started = fixtureRunning ? DemoData.startedSeconds
            : (state.turnStarted[app] ?? Int(Date().timeIntervalSince1970))
        fields["turn_started"] = .number(Double(run ? started : 0))
        fields["turn_ended"] = .number(0)
        fields["step"] = .string(run ? "run" : "")
        fields["queue_available"] = true
        fields["recent_turns"] = turn.isEmpty ? [] : [["id": .string(turn), "status": .string(run ? "inProgress" : "interrupted")]]
        switch app {
        case "claude":
            var settings = fields["settings"]?.object ?? [:]
            settings["model"] = .string(claudeID(state.claudeModel))
            settings["mode"] = .string(state.claudeMode)
            fields["settings"] = .object(settings)
            fields["model_label"] = .string(state.claudeModel)
            fields["effort_label"] = .string(state.claudeEffort)
            fields["mode_label"] = .string(["default": "默认", "acceptEdits": "自动接受修改", "plan": "计划"][state.claudeMode] ?? state.claudeMode)
            fields["stop_token"] = .string(run ? "t-stop" : "")
            fields["queued"] = .array(queued.map { ["id": .string($0.id), "text": .string($0.text), "token": .string("t-steer-" + $0.id)] })
        case "deepseek":
            var settings = fields["settings"]?.object ?? [:]
            settings["model"] = .string(state.deepseekModel)
            settings["reasoningEffort"] = .string(state.deepseekEffort)
            fields["settings"] = .object(settings)
            fields["permission"] = .string(state.deepseekPermission)
            fields["permission_name"] = .string(site?.permissionName ?? ["read": "仅可查看", "workspace": "工作区内修改", "full": "完全权限"][state.deepseekPermission] ?? state.deepseekPermission)
            fields["queued"] = .array(queued.map { ["id": .string($0.id), "text": .string($0.text), "status": .string($0.status)] })
        default:
            fields["queued"] = .array(queued.map { ["id": .string($0.id), "text": .string($0.text), "status": .string($0.status)] })
        }
        // 11-27 (design §4.2, §4.3; handoff 11-27 §6.3): 插话等待示例's turn runs one command, and its state is the one
        // that says a command may be ended (`kill_command`, and `command` itself). Once the demo ended that command the
        // state has none, and the turn goes on — the line keeps waiting, the button is gone. 停止这一轮 turns it off as on
        // any other demo conversation.
        if steer, chat == SteerDemo.chat {
            let runs = state.running["codex"] != false
            fields["running"] = .bool(runs)
            fields["active_turn_id"] = .string(runs ? "steer-turn" : "")
            fields["turn_id"] = "steer-turn"
            fields["turn_started"] = .number(Double(DemoData.startedSeconds))
            fields["step"] = .string(runs ? "run" : "")
            fields["recent_turns"] = [["id": "steer-turn", "status": .string(runs ? "inProgress" : "interrupted")]]
            var caps = fields["capabilities_now"]?.object ?? [:]
            caps["kill_command"] = .bool(true)
            fields["capabilities_now"] = .object(caps)
            if runs, !state.steerKilled {
                fields["command"] = ["running": true, "since_ms": .number(Double(DemoData.now)), "can_kill": true]
            } else {
                fields["command"] = nil
            }
        }
        return .object(fields)
    }

    /// 结束这条命令，马上插话 (design §4.3; the demo's own answer): 插话等待示例's one command is ended and its turn goes on.
    /// Any other conversation is refused the way the computer refuses — 409, no command, `not_submitted`.
    func killCommand(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            guard steerDemo, body["id"].string() == SteerDemo.chat, !state.steerKilled else {
                return (409, ["error": "这个对话没有正在跑的命令，不能结束", "not_submitted": true, "server_ms": .number(3)])
            }
            state.steerKilled = true
            return (200, ["ok": true, "killed": true, "killed_pids": .array([.number(4_242)]),
                          "text": "已结束命令，这一轮继续", "server_ms": .number(12)])
        }
    }

    /// A send, stop or queue action, with the status the computer answers. Claude takes a message by Enter in its
    /// box; "测试电脑草稿" (or "draft") plays a box on the computer that already holds a letter typed there, until it
    /// is replaced.
    func command(app: String, route: String, body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            if app == "claude" && route == "send" {
                if ["测试电脑草稿", "draft"].contains(body["text"].string()) && body["replace_draft"].string().isEmpty {
                    return (400, ["error": "电脑上 Claude 的输入框里已经有「e」，没有发出", "code": "desktop_draft", "not_submitted": true, "draft": "e"])
                }
                state.claudeOffset += 100
                state.claudeChecks[state.claudeOffset] = 0
                return (200, ["ok": true, "pressed": true, "offset": .number(Double(state.claudeOffset)),
                              "running": .bool(state.running["claude"] == true), "text": "已提交，等待 Claude 读取"])
            }
            let rid = body[route == "stop" ? "operation_id" : "request_id"].string()
            var queue = state.queues[app] ?? []
            let delivery: String
            if !body["plan_id"].string().isEmpty { state.planDone = true }
            switch route {
            case "answer":
                state.codexAnswered = true
                delivery = "accepted"
            case "stop":
                state.running[app] = false
                delivery = "accepted"
            case "queue-action":
                queue.removeAll { $0.id == body["message_id"].string() }
                delivery = body["action"].string() == "promote" ? "accepted" : "cancelled"
            default:
                if body["intent"].string() == "queue" {
                    queue.append(Queued(id: rid, text: body["text"].string(), status: "queued"))
                    delivery = "queued"
                } else {
                    if state.running[app] != true {
                        state.turnCount += 1
                        state.turns[app] = "fixture-turn-\(state.turnCount)"
                        state.turnStarted[app] = Int(Date().timeIntervalSince1970)
                    }
                    state.running[app] = true
                    delivery = "accepted"
                }
            }
            state.queues[app] = queue
            let result: JSONValue = ["request_id": .string(rid), "accepted": true, "delivery_state": .string(delivery)]
            state.receipts[rid] = ["request_id": .string(rid), "state": .string(delivery), "result": result]
            return (200, result)
        }
    }

    func receipt(_ request: String) -> JSONValue? {
        state.withLock { $0.receipts[request] }
    }

    // MARK: The fake testing helper's own addresses (handoff 3.7; agents/testing.py)

    /// GET /api/agents/testing/state?id=…: 测试对话 A 在跑, 测试对话 B 等你处理 (with one generic approval card),
    /// anything else idle. `capabilities_now` mirrors the manifest, so the app's own narrowing runs on the demo too.
    func testingState(_ chat: String) -> JSONValue {
        state.withLock { state in
            let answered = state.testingAnswered.contains(DemoData.testingApprovalID)
            let running = chat == "test-running" && !state.testingStopped
            let waiting = chat == "test-waiting" && !answered
            return [
                "available": true,
                "running": .bool(running),
                "status": .string(running ? "running" : waiting ? "waiting" : "idle"),
                "turn_id": "",
                "turn_started": .number(Double(running ? DemoData.startedSeconds : 0)),
                "turn_ended": 0,
                "step": .string(running ? "run" : ""),
                "settings": [:], "runtime": [:], "tasks": [],
                "questions": .array(waiting ? [DemoData.testingApprovalCard] : []),
                "queued": [], "queue_available": false, "stop_token": "",
                "capabilities_now": DemoData.testingCapsNow,
                "capability_notes": [:],
            ]
        }
    }

    /// POST /api/agents/testing/send: taken once, queued while a turn runs (as Antigravity's own send does).
    func testingSend(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            let id = body["id"].string()
            let text = body["text"].string()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !body["attachments"].array.isEmpty else {
                return (400, ["error": "消息不能为空", "not_submitted": true])
            }
            guard id == "test-running" || id == "test-waiting" || state.forks.values.contains(where: { $0["id"].string() == id }) else { return (404, ["error": "找不到这个对话"]) }
            let rid = body["request_id"].string()
            let busy = id == "test-running" && !state.testingStopped
            state.testingSends[rid] = ["delivered": true, "queued": .bool(busy), "stage": .string(busy ? "queued" : "accepted")]
            return (200, ["ok": true, "accepted": true, "pressed": false, "offset": 0, "request_id": .string(rid),
                          "text": .string(busy ? "测试助手正在跑，这条会等这一轮做完再交给它" : "已交给测试助手"),
                          "delivery_state": .string(busy ? "queued" : "accepted"),
                          "accepted_at": .number(Double(Int64(Date().timeIntervalSince1970 * 1000)))])
        }
    }

    /// GET /api/agents/testing/receipt?request_id=…: a send is delivered at once; an unknown id says so.
    func testingReceipt(_ request: String) -> JSONValue {
        state.withLock { state in
            guard let sent = state.testingSends[request] else {
                return ["state": "unknown", "request_id": .string(request), "delivered": false, "queued": false, "stage": ""]
            }
            return ["state": .string(sent["delivered"].bool() ? "accepted" : "unknown"), "request_id": .string(request),
                    "delivered": sent["delivered"], "queued": sent["queued"], "stage": sent["stage"]]
        }
    }

    /// POST /api/agents/testing/stop: only 测试对话 A runs.
    func testingStop(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            guard body["id"].string() == "test-running", !state.testingStopped else {
                return (409, ["error": "这个对话没在跑"])
            }
            state.testingStopped = true
            return (200, ["ok": true, "text": "已停止测试助手这一轮"])
        }
    }

    /// POST /api/agents/testing/answer: the one card, once, with one of its own options.
    func testingAnswer(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            let card = body["question_id"].string()
            guard card == DemoData.testingApprovalID else { return (404, ["error": "没有这张卡片"]) }
            guard !state.testingAnswered.contains(card) else { return (409, ["error": "这张卡片已经答过了"]) }
            let choice = body["answers"]["decision"].array.first?.string() ?? ""
            guard DemoData.testingApprovalOptions.contains(choice) else { return (400, ["error": "回答的选项不对"]) }
            state.testingAnswered.insert(card)
            return (200, ["ok": true, "accepted": true, "text": .string("已交给测试助手：\(choice)")])
        }
    }

    /// GET /api/agents/testing/options: one project, a model with an effort, and a permission that needs confirmation.
    func testingOptions() -> JSONValue {
        ["models": [["id": "sample", "label": "示例模型", "efforts": [["id": "high", "label": "高"]], "default_effort": "high"]],
         "default_model_label": "默认（电脑当前设置）", "note": "",
         "permissions": ["options": [["value": "auto", "name": "全自动", "description": "运行命令前不询问", "confirm": true]],
                         "default_label": "默认权限", "note": ""],
         "projects": [["id": "p-testing", "name": "测试项目", "folders": ["D:/fixture/测试项目"]]],
         "default_project": "p-testing"]
    }

    func testingChoices(_ selection: JSONValue) -> JSONValue {
        let options = testingOptions()
        return ["model": ["current": .string(selection["model"].string()), "effort": .string(selection["effort"].string()),
                          "current_label": selection["model"].string().isEmpty ? "默认模型" : "示例模型（高）",
                          "options": options["models"]],
                "permission": ["current": .string(selection["permission"].string()),
                               "current_label": selection["permission"].string().isEmpty ? "默认权限" : "全自动",
                               "options": options["permissions"]["options"]],
                "applies": "next_message", "note": ""]
    }

    func testingChoose(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            let id = body["id"].string()
            let kind = body["kind"].string()
            let value = body["value"].string()
            guard (kind == "permission" && (value.isEmpty || (value == "auto" && body["confirmed"].bool())))
                    || (kind == "model" && (value.isEmpty || value == "sample")) else {
                return (400, ["error": "权限或模型选项无效"])
            }
            var selected = state.testingSelections[id]?.object ?? [:]
            selected[kind] = .string(value)
            if kind == "model" { selected["effort"] = value.isEmpty ? "" : "high" }
            state.testingSelections[id] = .object(selected)
            return (200, ["ok": true, "message": "下一条消息起生效", "choices": testingChoices(.object(selected))])
        }
    }

    func testingFork(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            let request = body["request_id"].string()
            if let prior = state.forks[request] { return (200, prior) }
            let prompt = body["prompt"].string()
            let sent = !prompt.isEmpty && !state.forkPromptFailure
            let id = "test-fork-" + request
            let reply: JSONValue = ["ok": true, "app": "testing", "id": .string(id), "parent": body["id"],
                                    "kind": "fork", "title": body["prompt"], "readable": true,
                                    "prompt_sent": .bool(sent), "prompt_error": .string(state.forkPromptFailure ? "offline" : "")]
            state.forks[request] = reply
            state.created.append((row: reply, text: sent ? prompt : ""))
            return (200, reply)
        }
    }

    /// POST /api/agents/testing/create: one conversation per request id, with its first words as the title.
    func testingCreate(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            let rid = body["request_id"].string()
            guard !rid.isEmpty else { return (400, ["error": "请求编号不对", "not_submitted": true]) }
            if let known = state.testingCreates[rid] { return (200, known) }
            guard body["permission"].string().isEmpty || (body["permission"].string() == "auto" && body["permission_confirmed"].bool()) else {
                return (400, ["error": "权限或模型选项无效", "not_submitted": true])
            }
            let text = body["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !body["attachments"].array.isEmpty || !body["references"].array.isEmpty else { return (400, ["error": "新建对话要先写一句话", "not_submitted": true]) }
            let folder = body["folder"].string()
            guard !folder.isEmpty || body["projectless"].bool() else {
                return (400, ["error": "测试助手的新对话要选一个项目", "not_submitted": true])
            }
            state.testingNew += 1
            let id = "test-new-\(state.testingNew)"
            let title = String(text.prefix(20))
            let row = DemoData.row(id, title, folder, "新对话", "idle", "testing",
                                   Int64(Date().timeIntervalSince1970 * 1000))
            state.created.append((row: row, text: text))
            let reply: JSONValue = ["request_id": .string(rid), "state": "accepted", "app": "testing", "id": .string(id),
                                    "title": .string(title), "folder": .string(folder), "message": "对话已建好"]
            state.testingCreates[rid] = reply
            return (200, reply)
        }
    }

    /// GET /api/agents/testing/create/state?request_id=…: accepted once created, unconfirmed before that.
    func testingCreateState(_ request: String) -> JSONValue {
        state.withLock { state in
            state.testingCreates[request] ?? ["request_id": .string(request), "state": "unconfirmed", "message": "没确认这次建好没有"]
        }
    }

    /// Claude read the message on the second look; while it runs, the first two looks find it queued.
    func claudeCheck(offset: Int64) -> JSONValue {
        state.withLock { state in
            let looks = (state.claudeChecks[offset] ?? 0) + 1
            state.claudeChecks[offset] = looks
            let queued = state.running["claude"] == true && looks < 3
            return ["delivered": .bool(!queued && looks >= 2), "queued": .bool(queued)]
        }
    }

    /// A desktop option tapped on the computer: 停止 (t-stop), 立即补充 (t-steer-…), or a choice or 下一题 / 提交 of
    /// its question (t-choice-…, t-nav-…), which moves the question on.
    func claudeChoose(token: String) -> JSONValue {
        state.withLock { state in
            if store != nil, token.hasPrefix("t-choice-") {
                state.storeChoice = token
            } else if token == "t-stop" {
                state.running["claude"] = false
            } else if token.hasPrefix("t-steer-") {
                let id = String(token.dropFirst("t-steer-".count))
                state.queues["claude"]?.removeAll { $0.id == id }
            } else if token.hasPrefix("t-choice-") || token.hasPrefix("t-nav-") {
                state.claudeStep = min(state.claudeStep + 1, 2)
            }
            return ["ok": true, "text": "本地示例：已在电脑上点选"]
        }
    }

    /// A button of the next-step box: pressed once; after that the box is gone (409, as the computer says).
    func claudeNext(label: String) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            guard state.nextPressed.isEmpty else { return (409, ["error": "这个框已经不在了：回复过了，或者已经是新的一轮。刷新看看"]) }
            state.nextPressed = label
            return (200, ["ok": true, "text": .string("本地示例：已在电脑上点了「\(label)」")])
        }
    }

    /// 开始 / 在这里做 / 不要了 on a task card; a card already dealt with is refused.
    func claudeTask(title: String, button: String) -> (status: Int, reply: JSONValue) {
        state.withLock { state in
            guard !state.tasksDone.contains(title) else { return (409, ["error": "电脑上这张任务卡片已经处理过了，或者不在了"]) }
            state.tasksDone.insert(title)
            let done = ["start": "开始了", "here": "点了「Do it here」", "dismiss": "关掉了"][button] ?? "处理了"
            return (200, ["ok": true, "text": .string("本地示例：已在电脑上" + done + (button == "start" ? "，新对话会出现在列表里" : ""))])
        }
    }

    /// 拒绝 / 仅允许本次: the approval is decided; allowed, DeepSeek carries on.
    func deepseekApproval(event: String, choice: String) -> JSONValue {
        state.withLock { state in
            if event == "e-approval-1" {
                state.deepseekDecided = true
                if choice == "allowed-once" { state.running["deepseek"] = true }
            }
            return ["ok": true]
        }
    }

    /// The first list page as things stand: the conversations made here first, then the fixed rows, those whose
    /// state answering changed saying so (Android FixtureWorld.firstPage).
    func layoutRevision() -> Int64 { state.withLock { $0.layoutRevision } }

    func consoleLayout(device: String, includeRows: Bool) -> JSONValue {
        guard site == nil, store == nil else { return ["version": 1, "pinned": [], "groups": [], "meta_cache": [:]] }
        let page = includeRows ? firstPage() : []
        let apps = self.apps(of: device)
        return state.withLock { state in
            let groups: [JSONValue] = state.layoutGroups.map { group in
                ["id": .string(group.id), "name": .string(group.name), "color": .string(group.color),
                 "sort": .string(group.sort), "collapsed": .bool(group.collapsed), "items": .array(group.items.map(JSONValue.string))]
            }
            var fields: [String: JSONValue] = ["version": 1, "pinned": .array(state.layoutPinned.map(JSONValue.string)),
                                               "groups": .array(groups), "meta_cache": .object(state.layoutMetaCache)]
            if includeRows {
                let keys = Set(state.layoutPinned + state.layoutGroups.flatMap { $0.items })
                var rows: [String: JSONValue] = [:]
                for row in page where apps.contains(row["app"].string()) {
                    let key = row["app"].string() + ":" + row["id"].string()
                    if keys.contains(key) { rows[key] = row }
                }
                fields["rows"] = .object(rows)
                fields["revision"] = .number(Double(state.layoutRevision))
            }
            return .object(fields)
        }
    }

    func createSideChat(device: String, body: JSONValue) -> (status: Int, reply: JSONValue) {
        let requestID = body["request_id"].string()
        guard body["request_id"] == .null || body["request_id"] == .string("") ||
                (body["request_id"] == .string(requestID) && isValidSideChatRequestID(requestID)) else {
            return (400, ["error": "请求编号格式不对，尚未创建侧边对话", "not_submitted": true])
        }
        let text = body["text"].string()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (400, ["error": "请输入侧边对话内容", "not_submitted": true])
        }
        let parent = body["parent"]
        let app = body["app"].string()
        let parts = [parent["app"].string(), parent["id"].string(), app, body["mode"].string(), text, body["quote"].string()]
        let signature = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return state.withLock { state in
            let key = device + ":" + requestID
            if !requestID.isEmpty, let previous = state.sideChatRequests[key] {
                guard previous.signature == signature else {
                    return (400, ["error": "此请求已经提交，不能用同一编号发送不同内容", "not_submitted": true])
                }
                var fields = previous.result.object
                fields["repeated"] = true
                return (200, .object(fields))
            }
            state.sideChatCount += 1
            let id = "side-\(state.sideChatCount)"
            let title = oneLine(text, limit: 50)
            let result: JSONValue = ["ok": true, "app": .string(app), "id": .string(id),
                                     "title": .string(title.isEmpty ? "侧边对话" : title), "cwd": parent["cwd"],
                                     "folder": parent["folder"], "kind": "side_chat", "parent": parent["id"], "parent_app": parent["app"]]
            var row = result.object
            row["status"] = "running"
            state.created.append((.object(row), text))
            if !requestID.isEmpty { state.sideChatRequests[key] = (signature, result) }
            return (200, result)
        }
    }

    func mutateConsoleLayout(device: String, body: JSONValue) -> (Int, JSONValue) {
        let key = body["key"].string()
        let changed = state.withLock { state in
            switch body["action"].string() {
            case "move_item" where body["target_kind"].string() == "pinned":
                for index in state.layoutGroups.indices { state.layoutGroups[index].items.removeAll { $0 == key } }
                state.layoutPinned.removeAll { $0 == key }
                state.layoutPinned.insert(key, at: 0)
                if body["meta"].isObject { state.layoutMetaCache[key] = body["meta"] }
            case "unpin_item":
                state.layoutPinned.removeAll { $0 == key }
            default: return false
            }
            state.layoutRevision += 1
            return true
        }
        return changed ? (200, consoleLayout(device: device, includeRows: false)) : (400, [:])
    }

    func firstPage() -> [JSONValue] {
        if let store { return store.rows }
        return state.withLock { state in
            let listed: [JSONValue] = (site?.rows ?? DemoData.firstPage).map { row in
                var fields = row.object
                switch row["id"].string() {
                case "demo":
                    if state.running["codex"] == true {
                        fields["status"] = "running"
                        fields["turn_started"] = .number(Double(state.turnStarted["codex"] ?? Int(DemoData.now / 1000)))
                        fields["step"] = "run"
                    }
                case "claude-demo":
                    if state.claudeStep >= 2 {
                        fields["status"] = "idle"
                        fields["preview"] = "已选好格式"
                    }
                case "deepseek-demo":
                    if state.deepseekDecided {
                        fields["status"] = "running"
                        fields["preview"] = "已处理批准"
                    }
                case "plan-demo":
                    if state.planDone {
                        fields["preview"] = "已按计划开始"
                        if state.running["codex"] == true { fields["status"] = "running" }
                    }
                case "test-running":
                    // The fake testing helper's own addresses move its rows too (handoff 3.7).
                    if state.testingStopped {
                        fields["status"] = "idle"
                        fields["preview"] = "已停止"
                    }
                case "test-waiting":
                    if state.testingAnswered.contains(DemoData.testingApprovalID) {
                        fields["status"] = "idle"
                        fields["preview"] = "已处理批准"
                    }
                default:
                    break
                }
                return .object(fields)
            }
            let extra: [JSONValue] = (site == nil && filesDemo ? [DemoData.previewRow] : []) + (SendDemo.on ? [SendDemo.row] : [])
                + (steerDemo ? [SteerDemo.row] : [])
            let forks = Array(state.forks.values)
            return (Array(state.created.map(\.row).reversed()) + listed + extra).filter { row in
                let key = row["app"].string() + ":" + row["id"].string()
                return !state.archived.contains(key) && !state.deleted.contains(key)
            }.map { row in
                guard !forks.isEmpty else { return row }
                let children = forks.filter { $0["parent"] == row["id"] && $0["app"] == row["app"] }
                guard !children.isEmpty else { return row }
                var fields = row.object
                fields["branches"] = .array(children)
                fields["branch_count"] = .number(Double(children.count))
                return .object(fields)
            }
        }
    }

    // MARK: Notifications and voice (Android FixtureWorld, Bark instead of ntfy)

    func notifyState() -> JSONValue {
        state.withLock { state in
            ["configured": .bool(!state.bark.isEmpty), "server": .string(state.bark.isEmpty ? "" : "api.day.app"), "recent": .array(state.recent)]
        }
    }

    /// A Bark address saved (and one pushed to try it), or cleared with an empty one.
    func setBark(_ address: String) -> JSONValue {
        state.withLock { state in
            state.bark = address.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.bark.isEmpty { return ["ok": true, "text": "本地示例：已关掉"] }
            Self.remember(&state, "本地示例：试推了一条")
            return ["ok": true, "text": "本地示例：已保存，刚推了一条"]
        }
    }

    func notifyTest() -> JSONValue {
        state.withLock { state in
            Self.remember(&state, "本地示例：试推了一条")
            return ["ok": true, "text": "本地示例：刚推了一条，看看手机"]
        }
    }

    private static func remember(_ state: inout State, _ text: String) {
        state.recent.insert(["time": "12:00", "text": .string(text)], at: 0)
        state.recent = Array(state.recent.prefix(5))
    }

    /// The computer's recogniser, played: the words come a few at a time, then the whole sentence.
    func voice(_ route: String) -> JSONValue {
        state.withLock { state in
            switch route {
            case "voice/stream/start":
                state.voicePieces = 0
                return ["sid": "fixture-voice", "rate": .number(Double(voiceRate))]
            case "voice/stream/chunk":
                state.voicePieces += 1
                let words = Array(DemoData.heard)
                let count = min(state.voicePieces * 2, words.count)
                return ["final": .string(String(words[..<count])), "partial": .string(String(words[count..<min(count + 2, words.count)]))]
            case "voice/stream/end":
                return ["text": .string(DemoData.heard), "fixes": []]
            case "voice", "voice/stream/cloud":
                return ["text": .string(DemoData.heard), "raw": .string(DemoData.heard), "tidied": false, "fixes": []]
            default:
                return ["ok": true]
            }
        }
    }

    // MARK: Archiving (Android FixtureWorld)

    func archive(app: String, id: String) -> (status: Int, reply: JSONValue) {
        guard let row = firstPage().first(where: { $0["app"].string() == app && $0["id"].string() == id }) else { return (404, [:]) }
        if row["status"].string() == "running" { return (400, ["error": "这个对话正在运行，先停止这一轮再归档"]) }
        state.withLock { $0.archived.append(app + ":" + id) }
        return (200, ["ok": true, "app": .string(app), "id": .string(id), "archived": true])
    }

    func unarchive(app: String, id: String) -> JSONValue {
        state.withLock { $0.archived.removeAll { $0 == app + ":" + id } }
        return ["ok": true, "app": .string(app), "id": .string(id), "archived": false]
    }

    // MARK: 用量 (11-17; Android FixtureWorld.usage)

    /// Codex read live with one reset credit, Claude's one limit from its window, and — only when the fake helper is
    /// offered — its two windows under protocol 2 `agents.testing`.
    func usage() -> JSONValue {
        let used = state.withLock { $0.codexResetUsed }
        var report: [String: JSONValue] = [
            "codex": codexUsage(used: used),
            "claude": [
                "available": true, "source": "window", "as_of": .number(Double(DemoData.now)),
                "text": "Usage: 35% of 5-hour limit, Resets at 12:20 PM",
                "windows": .array([[
                    "kind": "5h", "label": "5-hour limit", "name": "5 小时",
                    "used_percent": .number(35), "resets_at": .null, "resets_text": "12:20",
                ]]),
                "minimized": false,
            ],
            "now": .number(Double(DemoData.now)),
        ]
        if testingAgent {
            report["agents"] = .object(["testing": .object([
                "available": true, "source": "live", "as_of": .number(Double(DemoData.now)),
                "windows": .array([
                    .object(["kind": "5h", "name": "测试助手 · 5 小时", "used_percent": .number(35),
                             "resets_at": .number(Double(DemoData.now / 1000 + 3_600)), "resets_text": ""]),
                    .object(["kind": "weekly", "name": "测试助手 · 每周", "used_percent": .number(70),
                             "resets_at": .null, "resets_text": "周五 10:00"]),
                ]),
            ])])
        }
        return .object(report)
    }

    private func codexUsage(used: Bool) -> JSONValue {
        let nowSeconds = DemoData.now / 1000
        let items: JSONValue = used ? .array([]) : .array([[
            "id": "fixture-credit",
            "title": "Full reset",
            "description": "Thanks for using Codex! You've been granted one free rate limit reset.",
            "granted_at": .number(Double(nowSeconds - 86400)),
            "expires_at": .number(Double(nowSeconds + 30 * 86400)),
        ]])
        return [
            "available": true, "source": "live", "as_of": .number(Double(DemoData.now)), "plan": "pro",
            "windows": .array([[
                "kind": "weekly", "minutes": .number(10080), "name": "每周",
                "used_percent": .number(Double(used ? 0 : 84)),
                "resets_at": .number(Double(nowSeconds + 34 * 3600)),
            ]]),
            "reached": .null,
            "resets": ["available": .number(Double(used ? 0 : 1)), "items": items],
            "ordinary_usage_allowed": true,
        ]
    }

    /// One reset credit, only after the phone's confirmation; the demo has exactly one.
    func usageReset(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        guard body["confirmed"].bool() else {
            return (400, ["ok": false, "error": "要先在手机上确认", "text": "要先在手机上确认", "code": "not_confirmed"])
        }
        state.withLock { $0.codexResetUsed = true }
        return (200, ["ok": true, "outcome": "reset", "text": "已用掉 1 次重置，Codex 用量恢复了", "usage": codexUsage(used: true)])
    }

    func archivedList() -> JSONValue {
        let (archived, deleted) = state.withLock { ($0.archived, $0.deleted) }
        let order = ["codex", "deepseek", "claude"]
        let all = Array(state.withLock { $0.created.map(\.row) }) + DemoData.firstPage
        let rows = all.filter { archived.contains($0["app"].string() + ":" + $0["id"].string()) && !deleted.contains($0["app"].string() + ":" + $0["id"].string()) }
            .sorted { (order.firstIndex(of: $0["app"].string()) ?? 3) < (order.firstIndex(of: $1["app"].string()) ?? 3) }
        return ["items": .array(rows.map { row in
            ["app": row["app"], "id": row["id"], "title": row["title"], "folder": row["folder"], "archived_at": .number(Double(DemoData.now / 1000 - 120)),
             "can_delete": .bool(row["app"].string() == "codex")]
        }), "problems": [], "apps": ["codex", "deepseek", "claude"], "deletable": ["codex"]]
    }

    func delete(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        guard body["confirmed"].bool() else { return (400, ["error": "删除要先在手机上确认"]) }
        let results: [JSONValue] = state.withLock { state in
            body["items"].array.map { item in
                let key = item["app"].string() + ":" + item["id"].string()
                if item["app"].string() == "codex" && state.archived.contains(key) {
                    state.deleted.insert(key)
                    state.archived.removeAll { $0 == key }
                    return ["app": item["app"], "id": item["id"], "ok": true]
                }
                return ["app": item["app"], "id": item["id"], "ok": false, "error": "这种对话还不能删除"]
            }
        }
        let done = results.filter { $0["ok"].bool() }.count
        return (200, ["ok": .bool(done == results.count), "results": .array(results), "deleted": .number(Double(done))])
    }

    /// The next-step button pressed so far ("" before), which the conversation then shows as sent.
    var nextPressed: String {
        state.withLock { $0.nextPressed }
    }

    // MARK: New conversations (Android FixtureWorld)

    func folders(app: String) -> JSONValue {
        app == "deepseek"
            ? DemoData.parse(#"{"items":[{"path":"D:/fixture","name":"固定测试项目","sources":["DeepSeek 工作区"]}]}"#)
            : DemoData.parse(#"{"items":[{"path":"D:/fixture","name":"固定测试项目","sources":["Codex 项目"]},{"path":"D:/fixture-docs","name":"文档项目","sources":["Claude 项目"]},{"path":"D:/fixture-site","name":"网站项目","sources":["Codex 对话"]}]}"#)
    }

    func newDraft() -> JSONValue {
        state.withLock { state in
            state.drafts += 1
            let hex = String(state.drafts, radix: 16)
            return ["request_id": .string(String(repeating: "0", count: max(0, 32 - hex.count)) + hex)]
        }
    }

    /// A first message: the demo computer makes it in three looks (opening the app, sending, done). "测试失败" (or
    /// "fail") plays one that did not go out, until 继续发送.
    func createNew(_ body: JSONValue) -> JSONValue {
        state.withLock { state in
            let rid = body["request_id"].string()
            let fail = ["测试失败", "fail"].contains(body["text"].string())
            if state.newRequests[rid] == nil { state.newRequests[rid] = ["body": body, "checks": 0, "fail": .bool(fail)] }
            return fail ? Self.failedNew(rid) : Self.creating(rid)
        }
    }

    private static func creating(_ rid: String) -> JSONValue {
        ["request_id": .string(rid), "state": "creating", "timing": ["active": ["name": "desktop_open"]]]
    }

    private static func failedNew(_ rid: String) -> JSONValue {
        ["request_id": .string(rid), "state": "failed", "not_submitted": true, "can_retry": true, "message": "本地示例：电脑上的应用没有响应，首条消息没有发出"]
    }

    func newState(_ rid: String) -> JSONValue {
        state.withLock { state in
            guard case .object(var row)? = state.newRequests[rid] else { return ["request_id": .string(rid), "state": "draft"] }
            if row["fail"]?.bool() == true { return Self.failedNew(rid) }
            let looks = Int(row["checks"]?.int64() ?? 0) + 1
            row["checks"] = .number(Double(looks))
            state.newRequests[rid] = .object(row)
            if looks == 1 { return Self.creating(rid) }
            if looks == 2 { return ["request_id": .string(rid), "state": "dispatching", "timing": ["active": ["name": "send_text"]]] }
            let body = row["body"] ?? [:]
            var id = row["id"]?.string() ?? ""
            if id.isEmpty {
                id = "fixture-new-\(state.created.count + 1)"
                let words = oneLine(body["text"].string(), limit: 30)
                let folder = body["projectless"].bool() ? "" : Self.lastPart(body["folder"].string())
                let app = body["app"].string().isEmpty ? "codex" : body["app"].string()
                let made = DemoData.row(id, words.isEmpty ? "新对话" : words, folder, String(body["text"].string().prefix(40)), "idle", app, DemoData.now)
                state.created.append((made, body["text"].string()))
                row["id"] = .string(id)
                state.newRequests[rid] = .object(row)
            }
            let chat = state.created.first { $0.row["id"].string() == id }!.row
            return ["request_id": .string(rid), "state": "accepted", "app": chat["app"], "id": .string(id), "title": chat["title"], "folder": chat["folder"]]
        }
    }

    func retryNew(_ rid: String) -> JSONValue {
        state.withLock { state in
            if case .object(var row)? = state.newRequests[rid] {
                row["fail"] = false
                state.newRequests[rid] = .object(row)
            }
            return Self.creating(rid)
        }
    }

    /// What a conversation made here was started with; nil for the fixed ones.
    func createdText(_ chat: String) -> String? {
        state.withLock { state in state.created.first { $0.row["id"].string() == chat }?.text }
    }

    private static func lastPart(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    static func claudeID(_ name: String) -> String {
        name.hasPrefix("Sonnet") ? "sonnet" : "opus"
    }

    /// Claude's model list as the computer keeps it: kept unless [fresh] or the model changed; a conversation never
    /// read borrows the latest one on the same model, its picks unknown.
    func claudeCatalog(chat: String, fresh: Bool) -> JSONValue {
        state.withLock { state in
            let model = Self.claudeID(state.claudeModel)
            if !fresh, let kept = state.claudeCatalogs.last(where: { $0.chat == chat })?.catalog, kept["model_id"].string() == model {
                var copy = kept.object
                copy["cached"] = true
                return .object(copy)
            }
            if !fresh, let other = state.claudeCatalogs.last(where: { $0.catalog["model_id"].string() == model })?.catalog {
                var copy = other.object
                copy["cached"] = true
                copy["borrowed"] = true
                copy["effort"] = .array(other["effort"].array.map { step in
                    var fields = step.object
                    fields["selected"] = false
                    return .object(fields)
                })
                return .object(copy)
            }
            state.desktopMenuReads += 1
            let now = Self.catalogNow(state)
            state.claudeCatalogs.append((chat, now))
            return now
        }
    }

    private static func catalogNow(_ state: State) -> JSONValue {
        ["model_id": .string(claudeID(state.claudeModel)), "updated_at": .number(Double(DemoData.now)), "cached": false,
         "model": .array(["Opus 4.7", "Sonnet 4.6"].map { ["name": .string($0), "selected": .bool($0 == state.claudeModel)] }),
         "effort": .array(["高", "中", "低"].map { ["name": .string($0), "selected": .bool($0 == state.claudeEffort)] })]
    }

    /// A Claude setting applied "on the computer": the state and the list come back, nothing is read again.
    func claudeSetting(chat: String, kind: String, name: String) -> JSONValue {
        state.withLock { state in
            switch kind {
            case "model":
                state.claudeModel = name
                state.claudeEffort = "高"
            case "effort":
                state.claudeEffort = name
            case "mode":
                state.claudeMode = name
            default:
                break
            }
            var result: [String: JSONValue] = ["ok": true, "text": "本地示例：已在电脑上换好", "state": Self.control(state, app: "claude", chat: chat)]
            if kind != "mode" {
                let now = Self.catalogNow(state)
                state.claudeCatalogs.append((chat, now))
                result["catalog"] = now
            }
            return .object(result)
        }
    }

    func deepseekModel(_ settings: JSONValue) {
        state.withLock { state in
            if settings.has("model") { state.deepseekModel = settings["model"].string() }
            if settings.has("reasoningEffort") { state.deepseekEffort = settings["reasoningEffort"].string() }
        }
    }

    func deepseekPermission(_ preset: String) {
        state.withLock { $0.deepseekPermission = preset }
    }
}

/// The demo's fixed content, word for word as Android FixtureApi so screenshots of both apps compare.
enum DemoData {
    static let chunkedFile: JSONValue = ["id": "fixture-chunked", "name": "大日志.log", "kind": "text",
                                         "view": "text", "size": 6_291_456]

    static func chunkedPage(offset: String) -> JSONValue? {
        let text: String
        let next: JSONValue
        let lines: JSONValue
        switch offset {
        case "0":
            text = "one\ntwo\nthree\n"
            next = 2_097_152
            lines = 3
        case "2097152":
            text = "four\nfive\nsix\n"
            next = 4_194_304
            lines = 3
        case "4194304":
            text = "seven\neight"
            next = .null
            lines = 2
        default: return nil
        }
        let padding = String(repeating: ".", count: 2_097_152 - text.utf8.count)
        return ["text": .string(padding + text), "lines": lines, "total_size": 6_291_456, "next_offset": next,
                "truncated": .bool(next != .null)]
    }

    /// Fixed clock so the demo reads the same every time (2026-10-24 12:00 UTC), in milliseconds.
    static let now: Int64 = 1_792_843_200_000
    /// 0.6.4: the running sample's turn began this many seconds before the demo opened (the phone's clock, not `now`).
    static let startedSeconds = Int(Date().timeIntervalSince1970) - 192
    static let computerA = String(repeating: "a", count: 32)
    static let computerB = String(repeating: "b", count: 32)
    static let offline = String(repeating: "c", count: 32)
    /// The three assistants the demo computers have always had (A and the offline one); B has no Claude.
    static let builtinApps = ["codex", "claude", "deepseek"]
    static let ungrouped = "ungrouped"
    static let taskTitle = "整理发布清单"

    static func row(_ id: String, _ title: String, _ folder: String, _ preview: String, _ status: String, _ app: String,
                    _ updated: Int64, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(id), "title": .string(title), "folder": .string(folder), "preview": .string(preview),
                                           "status": .string(status), "app": .string(app), "updated": .number(Double(updated)), "created": .number(Double(updated))]
        fields.merge(extra) { _, new in new }
        return .object(fields)
    }

    static let deepseekChildren: [JSONValue] = [
        row("sa-1", "检查日志", "", "", "running", "deepseek", now - 1_700_000, ["kind": "subagent", "parent": "deepseek-demo", "parent_title": "DeepSeek 批准示例"]),
        row("ds-run-1", "每日构建（脚本）", "", "", "idle", "deepseek", now - 3_600_000, ["kind": "script", "parent": "deepseek-demo", "parent_title": "DeepSeek 批准示例"]),
        row("ds-run-2", "清理缓存（脚本）", "", "", "idle", "deepseek", now - 7_200_000, ["kind": "script", "parent": "deepseek-demo", "parent_title": "DeepSeek 批准示例"]),
    ]

    /// The first list page (Android FixtureWorld.all()), newest first.
    static let firstPage: [JSONValue] = [
        row("demo", "原生阅读示例", "测试项目", "Markdown、表格和代码", "idle", "codex", now - 60_000),
        // 0.6.4: a running row for the screenshots and the timer test: 3 分 12 秒 before this build's clock.
        row("running-demo", "运行中示例", "测试项目", "正在跑命令", "running", "codex", now - 120_000,
            // The timer runs on the phone's clock, so this sample starts three minutes before the app opens, not
            // before the fixed demo date (which made the screenshot read 120 小时).
            ["turn_started": .number(Double(startedSeconds)), "step": "run"]),
        row("claude-demo", "Claude 选项示例", "测试项目", "请选择发布说明的格式", "waiting", "claude", now - 600_000),
        row("deepseek-demo", "DeepSeek 批准示例", "固定测试项目", "批准这一步吗？", "waiting", "deepseek", now - 1_800_000,
            ["children": .array(Array(deepseekChildren.prefix(2))), "child_count": 3, "child_running": 1]),
        // 3.7: the fake testing helper's two rows, as agents/testing.py has them (while it runs, and waiting). They are
        // listed only when the demo was opened with the helper (DemoWorld(testingAgent:), -TeleplyDemoAgents).
        row("test-running", "测试对话 A", "测试项目", "正在跑测试", "running", "testing", now - 2_400_000,
            ["turn_started": .number(Double(startedSeconds)), "step": "run"]),
        row("test-waiting", "测试对话 B", "", "等你选择", "waiting", "testing", now - 3_000_000),
        row("question", "只读问题记录", "测试项目", "问题卡在时间线里作答", "waiting", "codex", now - 7_200_000),
        row("claude-next", "Claude 下一步示例", "测试项目", "下一步按钮和任务卡片", "idle", "claude", now - 9_000_000),
        row("plan-demo", "Codex 计划示例", "测试项目", "计划待确认", "idle", "codex", now - 10_800_000),
        row(ungrouped, "未分组的会话", "", "不在 DeepSeek 工作区里，多是脚本或命令行开的一次性会话", "idle", "deepseek", now - 14_400_000,
            ["group": true, "children": [row("ds-stray-1", "整理下载目录（脚本）", "", "", "idle", "deepseek", now - 14_400_000, ["kind": "script"])], "child_count": 1]),
    ]

    static let older = row("older", "更早的对话", "测试项目", "第二页", "idle", "codex", now - 86_400_000 * 3)

    /// 文件预览示例 (file-preview design §6.1): an older row, listed only with -TeleplyDemoFiles. Names, paths and
    /// contents are all made up.
    static let previewRow = row("file-preview", "文件预览示例", "测试项目", "回答里的图片、文件条和原因", "idle", "codex", now - 86_400_000 * 3)

    /// The files the example answer names: a picture drawn in place (PNG and SVG), a linked PDF, R source and
    /// spreadsheet, two pictures the agent presented, an inline-code path and one written in the words.
    static let previewFiles: [FileRef] = [
        FileRef(id: "fp-chart", name: "图表.png", path: "D:\\fixture\\file-preview\\chart.png", kind: "image", view: "image",
                size: 462, state: "current", version: "v1", width: 1200, height: 800, thumb: true, via: ["image"]),
        FileRef(id: "fp-logo", name: "标志.svg", path: "D:\\fixture\\file-preview\\logo.svg", kind: "download", view: "svg",
                size: 300, state: "current", version: "v1", width: 240, height: 120, thumb: true, via: ["image"]),
        FileRef(id: "fp-contract", name: "合同.pdf", path: "D:\\fixture\\file-preview\\contract.pdf", kind: "pdf", view: "pdf",
                size: 36_864, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-analysis", name: "分析.R", path: "D:\\fixture\\file-preview\\analysis.R", kind: "text", view: "code",
                size: 1_200, state: "current", version: "v1", line: 2, lang: "r", via: ["link"]),
        FileRef(id: "fp-budget", name: "预算表.xlsx", path: "D:\\fixture\\file-preview\\budget.xlsx", kind: "download", view: "table",
                size: 2_293, state: "current", version: "v1", via: ["link"], preview: "pdf"),
        FileRef(id: "fp-pages", name: "多页说明.pdf", path: "D:\\fixture\\file-preview\\pages.pdf", kind: "pdf", view: "pdf",
                size: 2_687, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-huge", name: "超长图.png", path: "D:\\fixture\\file-preview\\huge.png", kind: "image", view: "image",
                size: 41_943_040, state: "current", version: "v1", width: 6000, height: 4000, thumb: true, via: ["image"]),
        FileRef(id: "fp-gif", name: "动图.gif", path: "D:\\fixture\\file-preview\\anim.gif", kind: "download", view: "image",
                size: 5_391, state: "current", version: "v1", width: 320, height: 200, thumb: true, via: ["image"]),
        FileRef(id: "fp-shot-1", name: "截图一.png", path: "D:\\fixture\\file-preview\\shot-1.png", kind: "image", view: "image",
                size: 462, state: "current", version: "v1", width: 1080, height: 720, thumb: true, via: ["presented"]),
        FileRef(id: "fp-shot-2", name: "截图二.png", path: "D:\\fixture\\file-preview\\shot-2.png", kind: "image", view: "image",
                size: 462, state: "updated", version: "v2", width: 1080, height: 720, thumb: true, via: ["presented"]),
        FileRef(id: "fp-run", name: "run.R", path: "D:\\fixture\\file-preview\\run.R", kind: "text", view: "code",
                size: 620, state: "current", version: "v1", lang: "r", texts: ["D:\\fixture\\file-preview\\run.R"], via: ["code"]),
        FileRef(id: "fp-report", name: "报告.txt", path: "D:\\fixture\\file-preview\\report.txt", kind: "text", view: "text",
                size: 480, state: "current", version: "v1", texts: ["D:/fixture/file-preview/report.txt"], via: ["path"]),
        FileRef(id: "fp-longlog", name: "长日志.log", path: "D:\\fixture\\file-preview\\long.log", kind: "text", view: "text",
                size: 300_000, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-csv", name: "数据.csv", path: "D:\\fixture\\file-preview\\data.csv", kind: "text", view: "table",
                size: 4_000, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-audio", name: "提示音.mp3", path: "D:\\fixture\\file-preview\\tone.mp3", kind: "download", view: "audio",
                size: 2_420, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-video", name: "演示视频.mp4", path: "D:\\fixture\\file-preview\\clip.mp4", kind: "download", view: "video",
                size: 2_311, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-zip", name: "资料.zip", path: "D:\\fixture\\file-preview\\files.zip", kind: "download", view: "archive",
                size: 435, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-markdown", name: "说明.md", path: "D:\\fixture\\file-preview\\notes.md", kind: "text", view: "markdown",
                size: 1_500, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-html", name: "页面.html", path: "D:\\fixture\\file-preview\\page.html", kind: "text", view: "html",
                size: 1_200, state: "current", version: "v1", via: ["link"]),
        // 11-26 P3: a Word file the phone's own converter cannot show, and the answer's PDF of the same name, so the
        // failure page and 看 PDF 版 can be looked at without a real computer. Its bytes are not a Word file at all.
        FileRef(id: "fp-heavy-docx", name: "季度报告.docx", path: "D:\\fixture\\file-preview\\quarter.docx", kind: "download",
                view: "download", size: 420, state: "current", version: "v1", via: ["link"]),
        FileRef(id: "fp-heavy-pdf", name: "季度报告.pdf", path: "D:\\fixture\\file-preview\\quarter.pdf", kind: "pdf", view: "pdf",
                size: 1_024, state: "current", version: "v1", via: ["link"]),
    ]

    /// The answer, written the way a newer computer marks it up: pictures in place, links that match `files`, an
    /// inline-code path, a path in the words, a page anchor, a localhost address and two reasons.
    static let previewAnswer = #"""
    文件都在这儿。

    ![月度图表](D:/fixture/file-preview/chart.png)

    ![标志](D:/fixture/file-preview/logo.svg)

    ![超长图](D:/fixture/file-preview/huge.png)

    ![动图](D:/fixture/file-preview/anim.gif)

    [合同.pdf](D:/fixture/file-preview/contract.pdf) 和 [分析.R](D:/fixture/file-preview/analysis.R) 也放好了。

    [多页说明.pdf](D:/fixture/file-preview/pages.pdf) 有三页。

    [长日志](D:/fixture/file-preview/long.log)、[数据.csv](D:/fixture/file-preview/data.csv)、[提示音.mp3](D:/fixture/file-preview/tone.mp3)、[演示视频.mp4](D:/fixture/file-preview/clip.mp4)、[资料.zip](D:/fixture/file-preview/files.zip)、[说明.md](D:/fixture/file-preview/notes.md)、[页面.html](D:/fixture/file-preview/page.html)。

    还有一份大文件 [季度报告.docx](D:/fixture/file-preview/quarter.docx)，同一份的 [季度报告.pdf](D:/fixture/file-preview/quarter.pdf) 也在。

    生成的脚本是 `D:\fixture\file-preview\run.R`，说明写在 D:/fixture/file-preview/report.txt。

    [#本轮记录](#本轮记录) 只是页内文字，[开发服务器](http://localhost:3000) 在电脑上。

    没找到的是 [旧图](out/old.png)，网络上的 [共享报表](//nas/share/report.pdf) 看不了。
    """#

    /// The example conversation: an answer with files and reasons, and an older computer's answer without them.
    static let previewMessages: [JSONValue] = [
        message("fp-1", "user", "看一下这几个文件。"),
        previewAnswerMessage,
        message("fp-3", "assistant", "这是老电脑的回复，没有 files：\n\n[说明.md](D:/fixture/old/说明.md)"),
    ]

    /// The answer with its files and reasons, written as the computer sends a message.
    private static let previewAnswerMessage: JSONValue = .object([
        "id": .string("fp-2"),
        "role": .string("assistant"),
        "text": .string(previewAnswer),
        "files": .array(previewFiles.map { $0.pageJSON }),
        "file_notes": .array([
            .object(["href": .string("out/old.png"), "reason": .string("not_found"),
                     "text": .string("电脑上没找到这个文件")]),
            .object(["href": .string("//nas/share/report.pdf"), "reason": .string("not_local"),
                     "text": .string("文件在网络位置或别的电脑上")]),
        ]),
    ])

    /// The example's own words: an R script, and the note the answer says it wrote.
    static let previewSource = "# 固定示例：按天汇总\ncounts <- table(demo[[\"day\"]])\nprint(counts)\n"
    static let previewReport = "文件预览示例\n\n这是一段固定的说明文字，用来检查文字页。\n所有名字和路径都是编造的。\n"

    /// Over 200 KB of made-up log, for the code page's no-highlighting line.
    static let previewLongLog: String = {
        var text = "# 固定示例日志\n"
        for line in 1...3_600 {
            text += "2026-11-25 12:00:\(String(format: "%02d", line % 60))  [fixture] step \(line) finished in \(line % 97) ms\n"
        }
        return text
    }()

    /// A GBK file the demo computer already decoded: quotes, a comma and a newline inside quotes, and a doubled quote.
    static let previewCSV = """
    name,note,amount
    "张三","第一行
    第二行",12.5
    "李四","带,逗号",3
    "王五","引号""在里",7
    """

    /// A Markdown file whose picture is beside it, and an HTML page whose stylesheet is beside it (§5.6).
    static let previewMarkdown = """
    # 固定说明

    这是 **Markdown** 文件，图片在同目录。

    ![同目录图片](pic.png)

    段落后面还有字。
    """

    static let previewHTML = """
    <link rel="stylesheet" href="style.css">
    <h1>固定页面</h1>
    <p>样式表在同一个文件夹里，通过附属资源接口取。</p>
    """

    static let previewCSS = "h1 { color: #2563eb; } p { font-size: 17px; }"

    /// The zip's listing: a folder first, then files by path.
    static let previewZip: JSONValue = [
        "entries": .array([
            ["name": "docs/", "size": 0, "packed": 0, "modified": 1_764_020_000_000, "dir": true],
            ["name": "docs/readme.txt", "size": 16, "packed": 16, "modified": 1_764_020_060_000, "dir": false],
            ["name": "chart.png", "size": 8, "packed": 8, "modified": 1_764_020_120_000, "dir": false],
            ["name": "run.R", "size": 9, "packed": 9, "modified": 1_764_020_180_000, "dir": false],
        ]),
        "total": 4,
        "truncated": false,
    ]


    static func previewFile(_ id: String) -> FileRef? { previewFiles.first { $0.id == id } }

    static func message(_ id: String, _ role: String, _ text: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(id), "role": .string(role), "text": .string(text)]
        fields.merge(extra) { _, new in new }
        return .object(fields)
    }

    /// [nextPressed]: the next-step button pressed so far; the box then keeps its recap and the words show as sent.
    static func messages(app: String, chat: String, nextPressed: String = "", steer: Bool = false) -> [JSONValue] {
        // 文件预览示例 (file-preview design §6.1), listed only with -TeleplyDemoFiles: names, paths and contents all
        // made up.
        if chat == "file-preview" { return previewMessages }
        // 发送恢复示例, listed only with -TeleplyDemoSend (handoff 11-26 §3.2): a message with pictures of its own.
        if chat == SendDemo.chat, SendDemo.on { return SendDemo.messages }
        // 插话等待示例, listed only with -TeleplyDemoSteer (design 11-27 §4.2): a turn running one command.
        if chat == SteerDemo.chat, steer { return SteerDemo.messages }
        if app == "claude" && chat == "claude-next" {
            let plan: JSONValue = .array([("读现有测试", "completed"), ("补发布说明的测试", "completed"), ("跑一遍全部测试", "in_progress"), ("更新说明文档", "pending")]
                .map { ["text": .string($0.0), "status": .string($0.1)] })
            var next: [String: JSONValue] = ["tool_id": "wrap-1", "recap": "补了 3 个测试，全部通过；说明文档还没改。", "ask": "接下来做什么？",
                                             "actions": [["label": "接着改说明文档", "message": "接着改说明文档"], ["label": "先停在这里", "message": "先停在这里"]]]
            if nextPressed.isEmpty { next["open"] = true }
            var rows = [
                message("n1", "user", "把发布说明的测试补齐。", ["origin": "other_chat"]),
                message("n2", "assistant", "先列一下要做的几步。", ["phase": "commentary"]),
                message("n3", "plan", "计划 2/4", ["items": plan]),
                message("n4", "tool", "运行 测试", ["tool": "shell", "title": "运行 npm test", "tool_status": "completed"]),
                message("n5", "assistant", "测试补好了，全部通过。说明文档还没改。"),
                message("n6", "next", "这一轮做完了", next),
            ]
            if !nextPressed.isEmpty { rows.append(message("n7", "user", nextPressed)) }
            rows.append(message("n8", "task", taskTitle, ["tool_id": "task-1", "title": .string(taskTitle), "offer": false,
                                                          "brief": "把这次改动整理成发布清单：列出新增的测试、受影响的页面、需要人工确认的地方，并附上每一项的验证方法。改完发给我看。"]))
            return rows
        }
        switch app {
        case "claude":
            return [
                // Sent with a picture from the phone: the computer's record of that send is in the state (`images`).
                message("c1", "user", "[图片] 帮我把这次的发布说明整理一下。", ["time": "2026-10-20T08:00:00.000Z"]),
                message("c2", "assistant", "我先看一下现有的文档和最近的提交。", ["phase": "commentary"]),
                message("c3", "tool", "读取 docs/release.md", ["tool": "read", "title": "读取 docs/release.md", "tool_status": "completed"]),
                message("c4", "assistant", "有两种写法，请在下面选一种。", ["kind": "question"]),
            ]
        case "deepseek":
            return [
                message("d0", "user", "把发布说明翻译成英文，做成 Word。"),
                message("d0b", "assistant", "成果文件：\n翻译稿.docx", ["kind": "deliverables", "presented_files": [["path": "D:\\fixture\\翻译稿.docx", "description": "英文译稿"]]]),
                message("d1", "user", "清理一下构建缓存。"),
                message("d2", "assistant", "需要运行一个命令删除构建目录，等你批准。", ["phase": "commentary"]),
                message("subagent:sa-1", "subagent", "子智能体：检查日志", ["child": "sa-1", "label": "检查日志", "status": "running"]),
            ]
        case "testing":
            // The fake testing helper's record, word for word as agents/testing.py has it.
            if chat == "test-waiting" {
                return [message("t3", "user", "选一个方案"),
                        message("t4", "assistant", "请选择 A 或 B", ["kind": "question"])]
            }
            return [message("t1", "user", "跑一下测试"), message("t2", "assistant", "正在跑")]
        default:
            if chat == "plan-demo" {
                return [
                    message("p1", "user", "先给我一个计划，确认后再改。"),
                    message("p2", "assistant", "我先读一下相关代码。", ["phase": "commentary"]),
                    message("plan-item-1", "assistant", plan),
                ]
            }
            return [
                message("m1", "user", "请展示原生 Markdown 阅读。"),
                message("m1b", "assistant", "先读取示例文件，再整理成阅读示例。", ["phase": "commentary"]),
                message("m1c", "tool", "修改 测试.txt", ["tool": "edit", "title": "修改 测试.txt", "tool_status": "completed",
                                                       "changes": [["path": "测试.txt", "ref": "fixture-diff"]]]),
                message("m2", "assistant", example),
                message("m3", "assistant", "请选择后续方案。", ["kind": "question"]),
            ]
        }
    }

    /// 200 messages for scrolling, anchors and large text (list search "performance").
    static let performance: [JSONValue] = (1...200).map { i in
        message("perf-\(i)", i % 4 == 0 ? "user" : "assistant",
                "## 固定消息 \(i)\n" + String(repeating: "这是用于滚动、锚点和字号检查的脱敏测试内容。", count: 16) + "\n```kotlin\nval fixture = \(i)\n```",
                ["order": .number(Double(i))])
    }

    static func runtime(_ app: String) -> JSONValue {
        let seconds = Double(now / 1000)
        switch app {
        case "deepseek":
            return ["model": "deepseek-v4", "effort": "high", "model_time": .number(seconds - 300), "used_tokens": 212_000, "context_window": 256_000,
                    "percent": 83, "context_state": "available", "usage_time": .number(seconds - 120), "source": "session"]
        case "claude":
            return ["model": "opus", "effort": "high", "model_time": .number(seconds - 900), "used_tokens": 61_000, "context_window": 200_000,
                    "percent": 31, "context_state": "available", "usage_time": .number(seconds - 600), "source": "desktop"]
        default:
            return ["model": "fixture-model", "effort": "medium", "model_time": .number(seconds - 60), "used_tokens": 118_000, "context_window": 258_000,
                    "percent": 46, "context_state": "available", "usage_time": .number(seconds - 30), "source": "session"]
        }
    }

    static func tree(device: String, apps: [String], more: String?, rows: [JSONValue] = firstPage, deepseekProject: String = "固定测试项目") -> JSONValue {
        func item(_ row: JSONValue) -> JSONValue {
            row
        }
        func project(_ key: String, _ name: String, _ items: [JSONValue], projectless: Bool = false) -> JSONValue {
            ["key": .string(key), "name": .string(name), "count": .number(Double(items.count)), "folder": .string(projectless ? "" : "D:/fixture"),
             "projectless": .bool(projectless), "updated": .number(Double(now)), "items": .array(items)]
        }
        func only(_ app: String) -> [JSONValue] {
            rows.filter { $0["app"].string() == app && !$0["group"].bool() && $0["kind"].string() != "fork" }.map(item)
        }
        var codex = only("codex")
        if (more ?? "").contains("p-test") { codex.append(item(older)) }
        let groups: [JSONValue] = [
            ["app": "codex", "name": "Codex", "count": .number(Double(codex.count)),
             "projects": [project("p-test", "测试项目", codex), project("p-none", "其他对话", [], projectless: true)]],
            ["app": "claude", "name": "Claude", "count": .number(Double(only("claude").count)), "projects": [project("p-claude", "测试项目", only("claude"))]],
            ["app": "deepseek", "name": "DeepSeek", "count": .number(Double(only("deepseek").count)), "projects": [project("p-deepseek", deepseekProject, only("deepseek"))]],
            ["app": "testing", "name": "测试助手", "count": .number(Double(only("testing").count)), "projects": [project("p-testing", "测试项目", only("testing"))]],
        ]
        // Only the apps this computer has, even with none of their conversations (remote.py filters the same way).
        return ["now": .number(Double(now)), "apps": .array(groups.filter { apps.contains($0["app"].string()) })]
    }

    /// GET /api/agents as the demo computer answers (docs §三): only the assistants this computer has. The three old
    /// ones' words and colours are ignored by the app, which keeps its own; the fake testing helper shows that a new
    /// assistant needs no build of the app (handoff 3.2, 3.7).
    static func agents(_ apps: [String]) -> JSONValue {
        ["schema": 1, "protocol": 2, "list_apps": "multi", "agents": .array(agentManifests.filter { apps.contains($0["id"].string()) })]
    }

    /// One manifest per assistant, word for word as docs §三 describes them. `testing` matches agents/testing.py.
    static let agentManifests: [JSONValue] = [
        parse(##"{"id":"antigravity","name":{"zh":"Antigravity","en":"Antigravity"},"order":40,"color":"#4285F4","color_dark":"#8AB4F8","icon":{"kind":"builtin","key":"generic"},"legacy":false,"min_protocol":2,"schema":1,"capabilities":{"list":true,"read":true,"search":true,"open":false,"stop":true,"queue":false,"steer":false,"approve":true,"answer":false,"new":true,"new_projectless":false,"new_permission":false,"archive":false,"restore":false,"delete":false,"usage":false,"waiting":true,"attachments":true,"slash_commands":false,"settings":[],"send_modes":["send"],"statuses":["running","waiting","idle","unknown"]},"params":{"state_timeout_s":40,"send_timeout_s":60,"open_timeout_s":45,"new_timeout_s":140,"refresh_ms":2500,"max_images":5,"max_image_bytes":20971520,"max_text":20000},"ui":{"card_layout":"generic.v1","waiting_text":"等待你处理"}}"##),
        parse(##"{"schema":1,"id":"codex","name":{"zh":"Codex","en":"Codex"},"order":10,"color":"#1E222A","color_dark":"#EEEEEE","icon":{"kind":"builtin","key":"codex"},"legacy":true,"min_protocol":1,"capabilities":{"list":true,"read":true,"search":true,"open":true,"stop":true,"queue":true,"steer":true,"approve":true,"answer":true,"new":true,"new_projectless":true,"new_permission":false,"archive":true,"restore":true,"delete":true,"usage":true,"waiting":true,"attachments":true,"slash_commands":true,"settings":["model","effort"],"send_modes":["send","steer","queue"],"statuses":["running","waiting","idle","unknown"]},"params":{"state_timeout_s":40,"send_timeout_s":60,"open_timeout_s":45,"new_timeout_s":60,"refresh_ms":2500,"max_images":5,"max_image_bytes":52428800,"max_text":20000},"ui":{"card_layout":"codex.v1","waiting_text":"等你处理"}}"##),
        parse(##"{"schema":1,"id":"claude","name":{"zh":"Claude","en":"Claude"},"order":20,"color":"#D97757","color_dark":"#D97757","icon":{"kind":"builtin","key":"claude"},"legacy":true,"min_protocol":1,"capabilities":{"list":true,"read":true,"search":true,"open":true,"stop":true,"queue":false,"steer":true,"approve":true,"answer":true,"new":true,"new_projectless":true,"new_permission":false,"archive":true,"restore":true,"delete":false,"usage":true,"waiting":true,"attachments":true,"slash_commands":true,"settings":["model","effort","permission","mode"],"send_modes":["send","steer"],"statuses":["running","waiting","idle","unknown"]},"params":{"state_timeout_s":20,"send_timeout_s":60,"open_timeout_s":45,"new_timeout_s":70,"refresh_ms":5000,"max_images":5,"max_image_bytes":52428800,"max_text":20000},"ui":{"card_layout":"claude.v1","waiting_text":"等待你处理"}}"##),
        parse(##"{"schema":1,"id":"deepseek","name":{"zh":"DeepSeek","en":"DeepSeek"},"order":30,"color":"#4D6BFE","color_dark":"#4D6BFE","icon":{"kind":"builtin","key":"deepseek"},"legacy":true,"min_protocol":1,"capabilities":{"list":true,"read":true,"search":true,"open":true,"stop":true,"queue":true,"steer":true,"approve":true,"answer":true,"new":true,"new_projectless":false,"new_permission":true,"archive":true,"restore":true,"delete":false,"usage":false,"waiting":true,"attachments":true,"slash_commands":true,"settings":["model","permission"],"send_modes":["send","steer","queue"],"statuses":["running","waiting","idle","unknown"]},"params":{"state_timeout_s":40,"send_timeout_s":60,"open_timeout_s":45,"new_timeout_s":60,"refresh_ms":2500,"max_images":5,"max_image_bytes":52428800,"max_text":20000},"ui":{"card_layout":"deepseek.v1","waiting_text":"等待你处理"}}"##),
        parse(##"{"schema":1,"id":"testing","name":{"zh":"测试助手","en":"Test Helper"},"order":99,"color":"#7C3AED","color_dark":"#A78BFA","icon":{"kind":"builtin","key":"generic"},"legacy":false,"min_protocol":2,"capabilities":{"fork":true,"list":true,"read":true,"search":true,"open":true,"stop":true,"queue":true,"steer":true,"approve":true,"answer":true,"new":true,"new_projectless":true,"new_permission":false,"new_permission_options":true,"new_attachments":true,"archive":true,"restore":true,"delete":true,"usage":true,"waiting":true,"attachments":true,"slash_commands":true,"settings":["model","permission"],"send_modes":["send","steer","queue"],"statuses":["running","waiting","idle","unknown"]},"params":{"state_timeout_s":2,"send_timeout_s":5,"open_timeout_s":45,"new_timeout_s":60,"refresh_ms":1000,"max_images":5,"max_image_bytes":20971520,"max_text":20000},"ui":{"card_layout":"generic.v1","waiting_text":"等待你处理"}}"##),
    ]

    static func parse(_ text: String) -> JSONValue {
        (try? JSONValue.parse(Data(text.utf8))) ?? [:]
    }

    /// The fake testing helper's one generic card, word for word as agents/testing.py builds it (docs §五): an
    /// approval to run `npm test`, three choices, no time limit (`expires_at` 0 waits as long as the computer does).
    static let testingApprovalID = "approval-7"
    static let testingApprovalOptions = ["允许一次", "本对话里这条都允许", "拒绝"]
    static let testingApprovalCard: JSONValue = .object([
        "id": .string(testingApprovalID), "status": "pending", "kind": "approval", "turn_id": "turn-3",
        "title": "测试助手想运行命令", "detail": .string("npm test\n在 D:\\fixture\\测试项目"),
        "questions": .array([.object([
            "id": .string("decision"), "header": "",
            "question": "允许运行这条命令吗？",
            "options": .array(testingApprovalOptions.map { .object(["label": .string($0), "description": ""]) }),
            "isOther": false, "isSecret": false, "isMultiple": false,
        ])]),
        "answer_revision": "", "expires_at": 0,
    ])

    /// The testing helper's capabilities as its state reports them (`capabilities_now`), all of its manifest's on.
    static let testingCapsNow: JSONValue = [
        "list": true, "read": true, "search": true, "open": true, "stop": true, "queue": true, "steer": true,
        "approve": true, "answer": true, "new": true, "new_projectless": true, "new_permission": false, "new_permission_options": true, "new_attachments": true,
        "archive": true, "restore": true, "delete": true, "usage": true, "waiting": true, "attachments": true,
        "slash_commands": true, "settings": ["model", "permission"], "send_modes": ["send", "steer", "queue"],
        "statuses": ["running", "waiting", "idle", "unknown"],
    ]

    static let codexState = parse(#"{"available":true,"settings":{"model":"fixture-model","effort":"medium","mode":"default","service_tier":null},"catalog":{"models":[{"id":"fixture-model","name":"测试模型","efforts":["low","medium"],"default_effort":"medium"}]},"questions":[{"id":"fixture-question","answer_revision":"v1","status":"pending","kind":"native","turn_id":"fixture-question-turn","questions":[{"id":"q1","header":"方案","question":"选择固定测试方案","options":[{"label":"方案A","description":"固定选项"},{"label":"方案B","description":"另一选项"}]}]}]}"#)

    static let claudeState = parse(#"{"available":true,"settings":{"model":"opus","effort":"high","mode":"default"},"model_label":"Opus 4.7","effort_label":"高","mode_label":"默认","mode_options":[{"name":"default","label":"默认"},{"name":"acceptEdits","label":"自动接受修改"},{"name":"plan","label":"计划"}],"action_revision":"r1","prompt":{"title":"发布说明用哪种格式？","progress":"1/2","choices":[{"label":"简洁要点","description":"每条改动一行","token":"t-choice-1","pressed":true},{"label":"完整段落","description":"按版本分节，适合对外发布","token":"t-choice-2"}],"nav":[],"other":{"name":"Other"}},"images":[{"request_id":"fixture-send-1","images":[{"id":"fixture-picture-1","name":"发布说明截图.png","url":"/api/codex/image?id=fixture-picture-1","thumbnail":"/api/codex/image?thumb=1&id=fixture-picture-1"}],"text":"帮我把这次的发布说明整理一下。","created":1792483190,"status":"accepted"}]}"#)

    /// The conversation files of the demo (Android FixtureWorld.FILES): a page, a picture beside it, a Markdown note;
    /// and a Word file whose PDF the computer offers (preview pdf, Windows dev.26), which this phone does not ask for.
    static let files: [JSONValue] = [
        ["id": "fixture-html", "name": "安全预览.html", "path": "D:\\fixture\\安全预览.html", "kind": "text", "state": "current", "size": 900],
        ["id": "fixture-png", "name": "logo.png", "path": "D:\\fixture\\images\\logo.png", "kind": "image", "state": "current", "size": 462],
        ["id": "fixture-md", "name": "说明.md", "path": "D:\\fixture\\说明.md", "kind": "text", "state": "current", "size": 200],
        ["id": "fixture-report", "name": "发布说明.docx", "path": "D:\\fixture\\发布说明.docx", "kind": "download", "state": "current",
         "size": .number(Double(docx.count)), "preview": "pdf"],
    ]

    /// What DeepSeek presented as a turn's result (deliverables/presented, Android 1.0.2): a small Word file that
    /// the computer lists for that message only.
    static let deliverable: JSONValue = ["id": "fixture-docx", "name": "翻译稿.docx", "path": "D:\\fixture\\翻译稿.docx", "kind": "download",
                                         "state": "current", "size": .number(Double(docx.count)), "message_id": "d0b"]

    /// 翻译稿.docx: a real Word file (1106 bytes), so Quick Look shows it.
    static let docx = Data(base64Encoded: """
        UEsDBBQAAAAIAAAAWl3JTxqw6wAAAK4BAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbH1QvU7DMBDeeQrLK4odGBBCSTrwMwJDeYCTfUks7LPlc0
        v79jht6YAK4933q69b7YIXW8zsIvXyRrVSIJloHU29/Fi/NPdScAGy4CNhL/fIcjVcdet9QhZVTNzLuZT0oDWbGQOwigmpImPMAUo986QTmE+Y
        UN+27Z02kQpSacriIYfuCUfY+CKed/V9LJLRsxSPR+KS1UtIyTsDpeJ6S/ZXSnNKUFV54PDsEl9XgtQXExbk74CT7q0uk51F8Q65vEKoLP0Vs9
        U2mk2oSvW/zYWecRydwbN+cUs5GmSukwevzkgARz/99WHu4RtQSwMEFAAAAAgAAABaXbmBRHGwAAAAKgEAAAsAAABfcmVscy8ucmVsc43POw7C
        MAwG4J1TRN5pWgaEUJMuCKkrKgeIEjeNaB5KwqO3JwMDIAZG278/y233sDO5YUzGOwZNVQNBJ70yTjM4D8f1DkjKwikxe4cMFkzQ8VV7wlnksp
        MmExIpiEsMppzDntIkJ7QiVT6gK5PRRytyKaOmQciL0Eg3db2l8d0A/mGSXjGIvWqADEvAf2w/jkbiwcurRZd/nPhKFFlEjZnB3UdF1atdFRYo
        b+nHi/wJUEsDBBQAAAAIAAAAWl3OeekWXwEAAGwCAAARAAAAd29yZC9kb2N1bWVudC54bWydUr1KA0EQ7n2KYSsFzUaFIEfu0kgq8Tc+wOZukj
        tyt7vsbBLjK1jZp7SwELQTFAz4LGp8DOcuGBG0SfMNs7Pzfd/ObLN1UeQwQkeZ0aHYrtUFoI5Nkul+KM477a09AeSVTlRuNIZigiRa0VpzHCQm
        HhaoPTCDpmAcitR7G0hJcYqFopqxqLnWM65QnlPXl2PjEutMjEQsUORyp15vyEJlWkRM2TXJpIy2BFfBcRW6skS6hHEwUnkodhuCT+SyXpkIyK
        qYLVqHhG6EIjrFHBUhHBqPBOsdpzTlyvNTN8pmv6Co0P7W/YdwPnv+vL+e387g9RE+pnfv04f5zdPby9VqdJ00I+hlOS5GTJBp4HGBguVw9xHt
        GeIAqi7tMQHF9zwB58Pc11ZTPtLgUwSb8lKZDcpdVfInwywewIExg01gS2UtVhq6bFGNWNwbaLNhArZJqXKY/OVAfu9S/vyT6AtQSwECFAAUAA
        AACAAAAFpdyU8asOsAAACuAQAAEwAAAAAAAAAAAAAAgAEAAAAAW0NvbnRlbnRfVHlwZXNdLnhtbFBLAQIUABQAAAAIAAAAWl25gURxsAAAACoB
        AAALAAAAAAAAAAAAAACAARwBAABfcmVscy8ucmVsc1BLAQIUABQAAAAIAAAAWl3OeekWXwEAAGwCAAARAAAAAAAAAAAAAACAAfUBAAB3b3JkL2
        RvY3VtZW50LnhtbFBLBQYAAAAAAwADALkAAACDAwAAAAA=
        """, options: .ignoreUnknownCharacters) ?? Data()

    /// 季度报告.docx of 文件预览示例: named .docx, but not a Word file at all, so the system's converter makes its
    /// own error page of it and the failure page (design 4.1) can be looked at. Made-up words only.
    static let heavyDocx = "这不是 Word 文件，只是用来检查失败页的固定内容。\n"

    /// A file picked from the demo computer (从电脑选择文件): its ticket and its text.
    static let computerFile = "固定测试内容"

    static func textFile(_ id: String) -> String {
        switch id {
        case "fixture-md": return markdownFile
        case "fixture-html": return htmlFile
        case "fp-run", "fp-analysis": return previewSource
        case "fp-report": return previewReport
        case "fp-longlog": return previewLongLog
        case "fp-csv": return previewCSV
        case "fp-markdown": return previewMarkdown
        case "fp-html": return previewHTML
        default: return "固定测试内容"
        }
    }

    static let htmlFile = """
    <script>fetch('https://example.invalid/secret').catch(() => {})</script>
    <h1>固定 HTML 页面</h1>
    <p>这一页在手机上按网页显示：脚本照常运行，网上的资源照常加载。</p>
    <p id="script-state">脚本没有运行</p>
    <script>document.getElementById('script-state').textContent = '脚本已运行'</script>
    <p><img src="images/logo.png" alt="同目录下的图片"></p>
    <table border="1" cellpadding="6"><tr><th>项目</th><th>结果</th></tr><tr><td>脚本</td><td>运行</td></tr><tr><td>同目录的图片</td><td>从电脑上取</td></tr></table>
    <p><a href="https://developer.apple.com/">点链接用浏览器打开</a></p>
    """

    static let markdownFile = "# 说明\n\n这是一个 **Markdown** 文件，默认用阅读视图显示。\n\n- 第一条\n- 第二条\n\n> 也可以切到「查看源码」看原文。"

    static let png = "iVBORw0KGgoAAAANSUhEUgAAAGAAAAAoCAIAAACO8WhuAAABlUlEQVR42u3QhzICAAAGYM9CyB4hMyF7JDOrsreydyIzhczISNll772P4zjHcRzHOY7jOOcNPIe7/3uETys+6Tcu+Sc25ZuT+sVJ+2Snf7Ay3lmZbzFZr9Hcl2jec1T2U2TOY2TuQ0TePTP/jllwG154E1Z0HVZ8FVpyGVJ6EVx2Hlx+FsQ/ZVScMATHgZVH9KpDuvAgoHrPv2bXv3bbr27Tt37Dt2HNR7Tq3bjsLV7ykix4Ns17NM96tMy4S6dorRpam9qtfdy1Y8y1c8Sla5gqU1G7lc49Coq8n9Lb59Qnd+zvcRyQOSi67Ac77JTtdqpW2yEpebiZPCKxGRVbj4msxxusJupI6lqSptpyUmgxVWkxLTCf4ZvNlpnNlZrOF5ssFBkvFhgv5Rst5xqu5Biu8gzWuMT1TOJGuv5mmt5Wit52su5OImE3gbAXp7Mfq33A1j5kaSEIQQhCEIIQhCAEIQhBCEIQghCEIAQhCEEIQhCCEIQgBCEIQQhCEIIQhCAEIQhBCEIQghCEIAQhCEEI+m9BfzQ+a2t+SvdoAAAAAElFTkSuQmCC"

    /// One page, for 文件预览示例's linked PDF.
    static let pdf = """
        JVBERi0xLjQKJeLjz9MKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5
        cGUgL1BhZ2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAg
        UiAvTWVkaWFCb3ggWzAgMCA2MDAgNDIwXSAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA1IDAgUiA+PiA+PiAvQ29udGVudHMgNCAwIFIg
        Pj4KZW5kb2JqCjQgMCBvYmoKPDwgL0xlbmd0aCA0NzEgPj4Kc3RyZWFtCjAuOTMgMC45NSAxIHJnIDI0IDI0IDU1MiAzNzIgcmUgZgowLjE1
        IDAuMzkgMC45MiByZyAyNCAzNDAgNTUyIDU2IHJlIGYKQlQgL0YxIDIyIFRmIDEgMSAxIHJnIDQ0IDM2MCBUZCAoUXVhcnRlcmx5IHJlcG9y
        dCAtIGRlbW8pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMzAwIFRkIChDb252ZXJ0ZWQgZnJvbSBQb3dlclBvaW50
        IG9uIHRoZSBjb21wdXRlci4pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMjcwIFRkICgxLiBXb3JkIGFuZCBFeGNl
        bCBmaWxlcyBzaG93IG9uIHRoZSBwaG9uZS4pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMjQ1IFRkICgyLiBQb3dl
        cnBvaW50IHNob3dzIGFzIHRoZSBjb21wdXRlcidzIFBERi4pIFRqIEVUCkJUIC9GMSAxMSBUZiAwLjQ1IDAuNDcgMC41MiByZyA0NCA2MCBU
        ZCAoVGVsZXBseSBsb2NhbCBkZW1vKSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjUgMCBvYmoKPDwgL1R5cGUgL0ZvbnQgL1N1YnR5cGUg
        L1R5cGUxIC9CYXNlRm9udCAvSGVsdmV0aWNhID4+CmVuZG9iagp4cmVmCjAgNgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUg
        MDAwMDAgbiAKMDAwMDAwMDA2NCAwMDAwMCBuIAowMDAwMDAwMTIxIDAwMDAwIG4gCjAwMDAwMDAyNDcgMDAwMDAgbiAKMDAwMDAwMDc2
        OSAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDYgL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjgzOQolJUVPRgo=
        """

    /// The spreadsheet 文件预览示例 links, the same fixed workbook the demo has always had.
    static let xlsx = """
        UEsDBBQAAAAIAAAAXF0gOnD8BAEAALUCAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbLWSzU7DMBCEX8XytYqd9oAQStIDP0fgUB5gcTaJFf/J65b07XHSigMqICQ4reyZ2W9kudpO1rADRtLe1XwtSs7QKd9q19f8ZfdQXHNGCVwLxjus+RGJb5tqdwxILGcd1XxIKdxISWpACyR8QJeVzkcLKR9jLwOoEXqUm7K8ksq7hC4Vad7Bm+oOO9ibxO6nfH3qEdEQZ7cn48yqOYRgtIKUdXlw7SdKcSaInFw8NOhAq2zg8iJhVr4GnHNP+WGibpE9Q0yPYLNLTka++Ti+ej+K75dcaOm7TitsvdrbHBEUIkJLA2KyRixTWNBu9TN/MZNcxvqPi3zs/2WPzX/3kMu3a94BUEsDBBQAAAAIAAAAXF2Y2uuLrgAAACcBAAALAAAAX3JlbHMvLnJlbHONz8EOgjAMBuBXWXqXgQdjDIOLMeFq8AHmVgYB1mWbCm/vjmI8eGz69/vTsl7miT3Rh4GsgCLLgaFVpAdrBNzay+4ILERptZzIooAVA9RVecVJxnQS+sEFlgwbBPQxuhPnQfU4y5CRQ5s2HflZxjR6w51UozTI93l+4P7TgK3JGi3AN7oA1q4O/7Gp6waFZ1KPGW38UfGVSLL0BqOAZeIv8uOdaMwSCrwq+ebB6g1QSwMEFAAAAAgAAABcXVcH+1XZAAAASQEAAA8AAAB4bC93b3JrYm9vay54bWyNUDtOw0AQvcpqerKOiwhZttMgpPThAIt3HK/inbFmll9PTQs1B4CGM/G5BRtCpNBRze/Ne2+mXt7G0VyjaGBqYD4rwCB17ANtGrhYn5+cgtHkyLuRCRu4Q4VlW9+wbC+ZtyavkzYwpDRV1mo3YHQ64wkpT3qW6FIuZWN1EnReB8QUR1sWxcJGFwj2DJX8h4P7PnR4xt1VREp7EsHRpWxehzAptPWPgv5GQy5m01/P9x8vj/mQXW/l851gpAo5kZWfg/2L/nx9e396OEKXR+hyh7YHEXv4Q/sNUEsDBBQAAAAIAAAAXF0+3Jc4ugAAALUBAAAaAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHO9kMsKwkAMRX9lyN6m7UJEOroRwa3oBwzT9IGdB5Px0b93EBQLXbhyFZJLTg6ptg8ziBsF7p2VUGQ5CLLa1b1tJZxP+8UKBEdlazU4SxJGYthuqiMNKqYV7nrPIjEsS+hi9GtE1h0ZxZnzZFPSuGBUTG1o0St9US1hmedLDN8MmDLFoZYQDnUB4jR6+oXtmqbXtHP6asjGmRN4d+HCHVFMUBVaihI+I8ZXKbJEBZyXKf8sU75lcPLuzRNQSwMEFAAAAAgAAABcXTR9GXekAQAAGAQAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWyVk89KwzAAxl+l5KQMly5JZYw0Ylu8eVIfoGyZK67paMKmNz1N/IPiTRzIwIMnb4IKvo2d+ha26+y22h68pV++L/l9TUI3Dv2u1ueh9AJhglpVBxoXzaDliX0T7O1urdWBJpUrWm43ENwER1yCDUYHQXggO5wrLc4LaYKOUr0GhLLZ4b4rq0GPi3imHYS+q+LPcB/KXsjd1jTkdyHS9XXou54AjE41x1Uuo2Ew0MKYI1abyWCzBjRlAk90PcF3VBjrnmRUse/x6+fdE4WKUZgosDlLWGWJj5fjyei0IGGXJt4uihNOWSK6Pv16Gi8nYNwpK4ayYqhkicnoMjobR7ePRd2SeJ9hpFPYX2xQojuJ3mYWqtiIwnbiWSdzzxIZzshwWbn7++j6Mrq5iB6Gk3HRf7HwlCNPl6o1I0+HUzpcsfGMbtGzREcyOlJ6vOdf7++T55Pv4VURGkkhUNXI0c0m6jk4ksKRik1mcFhfyC7RGRmd8Y+LkXIZ03129rZXLNSwyOrvZvgv6dxqo4adWUk9zz43OqjhZMY6+tsALjw+mL1q9gNQSwMEFAAAAAgAAABcXXpfSxtAAQAAmgEAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0Mi54bWx1kMtKw0AUhl9lmL2dtgsRSVIE9QXUBxjSsQ0mM2VmsHUnpVC11guIlzYuLBaKVHDhpfb6MCaTuOorOO2iuOniwDn/4ef/zjEyJc8Fh4QLh1ETphJJCAi1WdahORPu7W6vrEEgJKZZ7DJKTHhEBMxYRpHxA5EnRALtp8KEeSkL6wgJO088LBKsQKje7DPuYalHnkOiwAnOzk2ei9LJ5CrysEOhZcy1TSyxZXBWBFxzaNWeNRspCKQJHeo6lOxIrnVHWIa0lN8N/bfouR+Ma9NhI548BL0XsFWyiQvUbTUYfIZ+R53WlN8PemdR811dtNX9WBumw/OgV48Gl/GkGt18xJXreNRV9dbPcdlA0jLQLADZujTMgii9IEovIYrK3zrp97EVNSrhVzsY+fFTJ7yqh6934Ul1eQD6dz5a/NX6A1BLAQIUABQAAAAIAAAAXF0gOnD8BAEAALUCAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQAFAAAAAgAAABcXZja64uuAAAAJwEAAAsAAAAAAAAAAAAAAIABNQEAAF9yZWxzLy5yZWxzUEsBAhQAFAAAAAgAAABcXVcH+1XZAAAASQEAAA8AAAAAAAAAAAAAAIABDAIAAHhsL3dvcmtib29rLnhtbFBLAQIUABQAAAAIAAAAXF0+3Jc4ugAAALUBAAAaAAAAAAAAAAAAAACAARIDAAB4bC9fcmVscy93b3JrYm9vay54bWwucmVsc1BLAQIUABQAAAAIAAAAXF00fRl3pAEAABgEAAAYAAAAAAAAAAAAAACAAQQEAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwECFAAUAAAACAAAAFxdel9LG0ABAACaAQAAGAAAAAAAAAAAAAAAgAHeBQAAeGwvd29ya3NoZWV0cy9zaGVldDIueG1sUEsFBgAAAAAGAAYAiwEAAFQHAAAAAA==
        """

    static let heard = "好的帮我把发布说明里的升级步骤补上"
    static let tidied = "好的，帮我把发布说明里的升级步骤补上。"

    static let claudeSecond = parse(#"{"title":"要不要附上升级步骤？","progress":"2/2","choices":[{"label":"附上","description":"在末尾列出升级步骤","token":"t-choice-3"},{"label":"不附","description":"只写改动","token":"t-choice-4"}],"nav":[{"name":"Submit","label":"提交","token":"t-nav-submit"}],"other":{"name":"Other"}}"#)

    static let deepseekState = parse(#"{"available":true,"settings":{"provider":"deepseek","model":"deepseek-v4","reasoningEffort":"high"},"permission":"workspace","permission_name":"工作区内修改","interactions":[{"event":"approval/request","eventId":"e-approval-1","request":{"toolName":"shell","reason":"rm -rf build/","displayReason":"删除 build 目录（构建缓存）"}}],"questions":[]}"#)

    static func state(app: String, chat: String) -> JSONValue {
        switch app {
        case "claude":
            guard chat == "claude-next", case .object(var fields) = claudeState else { return claudeState }
            fields["prompt"] = nil
            fields["on_screen"] = true
            fields["tasks"] = [.string(taskTitle)]
            return .object(fields)
        case "deepseek":
            return deepseekState
        default:
            guard chat == "plan-demo", case .object(var fields) = codexState else { return codexState }
            fields["questions"] = []
            fields["plan"] = ["id": "plan-item-1", "turn_id": "plan-turn", "text": .string(plan), "ready": true]
            return .object(fields)
        }
    }

    static let deepseekModels = parse(#"{"groups":[{"id":"deepseek","name":"DeepSeek","models":[{"id":"deepseek-v4","name":"DeepSeek V4","reasoning":{"efforts":[{"id":"high","name":"高"},{"id":"low","name":"低"}]}}]}]}"#)
    static let deepseekPermissions = parse(#"{"options":[{"value":"read","name":"仅可查看","description":"只读文件，不修改"},{"value":"workspace","name":"工作区内修改","description":"只改工作区里的文件"},{"value":"full","name":"完全权限","description":"可以修改电脑上的任何文件","confirm":true}]}"#)

    static let plan = """
    ## 计划：补齐发布说明
    1. 读 `docs/release.md` 和最近 10 次提交，列出缺的条目。
    2. 按版本分节补写，每条改动一行。
    3. 加一节「升级步骤」，写明需要人工确认的地方。
    4. 跑一遍文档检查，确认链接都能打开。

    改动只在 `docs/` 下，不碰代码。
    """

    static let example = """
    # 原生阅读示例
    这是一段**固定测试数据**，用于检查阅读与返回。没有连接真实服务。

    ## 检查项目
    - 中文段落与字号
    - 局部横向滚动
      - 子列表保持层级
    1. 打开对话
    2. 返回列表

    > 引用内容不会改变复制的原文。

    ```kotlin
    val deviceId = "explicit-device-scope"
    val message = "A deliberately long line to verify horizontal scrolling without moving the whole conversation page."
    ```

    | 项目 | 结果 | 说明 |
    | --- | --- | --- |
    | 身份 | 独立 | 账号 / 电脑 / Codex / 会话 |
    | 阅读 | 只读 | 没有发送与批准入口 |

    [Android 开发文档](https://developer.android.com/)
    """
}
