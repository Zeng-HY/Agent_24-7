import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState

@MainActor
struct NewFirstSendTests {
    private let rid = "0123456789abcdef0123456789abcdef"

    private func snapshot(_ model: JSONValue, flags: JSONValue = ["fast": true], current: Bool = true,
                          saved: JSONValue = [:]) -> NewChatOptions {
        let options: JSONValue = ["teleply_new": flags, "models": [model], "default_model_id": model["id"]]
        return NewChatOptions(app: "codex", data: ["models": options], saved: saved,
                              caps: AgentCatalogSnapshot.builtin.caps("codex"), current: current)
    }

    @Test func fastNeedsBothGatesAndPersistentIsNeverAGoal() {
        let row: JSONValue = ["id": "astra", "service_tiers": [["id": "priority"]],
                              "efforts": [["id": "ultra"], ["id": "persistent"]]]
        #expect(snapshot(row).offersFast)
        #expect(snapshot(row).efforts == [["id": "ultra"]])
        #expect(!snapshot(row).offers("goal"))
        #expect(!snapshot(row, flags: [:]).offersFast)
        #expect(!snapshot(row, flags: ["fast": "true"]).offersFast)
        #expect(!snapshot(row, current: false).offersFast)
        #expect(!snapshot(["id": "m"]).offersFast)
        #expect(!snapshot(["id": "m", "service_tiers": ["standard"]]).offersFast)
        #expect(!snapshot(["id": "m", "supports_fast": false, "service_tiers": ["fast"]]).offersFast)
        #expect(snapshot(["id": "m", "supports_fast": true]).offersFast)
        #expect(!snapshot(["id": "claude-opus-5-6", "supports_fast": true]).offersFast)
        #expect(!snapshot(["id": "default", "label": "Opus 5.6", "service_tiers": ["fast"]]).offersFast)
        #expect(snapshot(row, saved: ["new_effort": "persistent"]).issue != nil)
    }

    @Test func legacyAndDefaultBodiesStayUnchanged() throws {
        let variants: [JSONValue] = [[:], ["fast": true, "plan": true, "goal": true, "managed": true]]
        for flags in variants {
            var body: [String: JSONValue] = ["folder": "", "projectless": true, "text": "hello"]
            let original = body
            try snapshot(["id": "m", "supports_fast": true], flags: flags).apply(to: &body)
            #expect(body == original)
        }
        let stale: [JSONValue] = [["new_folder": "docs"], ["new_mode": "goal"], ["new_speed": "standard"],
                                  ["new_mode": "managed"], ["new_mode": "plan"], ["new_model": "missing"]]
        for invalid in stale {
            #expect(snapshot(["id": "m"], flags: [:], saved: invalid).issue != nil)
        }
        for name in ["", "a/b", "..", ". ", "C:\\data", "name.", "CON.txt", "prn", "com2", "LPT¹.doc", "a|b", "a:b", " aux"] {
            #expect(NewChatOptions.folderIssue(name) != nil)
        }
        #expect(NewChatOptions.folderIssue("手表 1.0") == nil)
    }

    @Test func actualCreateAndStateRoutesKeepTheSelectedSettings() async throws {
        let transport = RecordingTransport { request in
            switch request.url.lastPathComponent {
            case "draft": return .json(#"{"request_id":"0123456789abcdef0123456789abcdef"}"#)
            case "folders": return .json(#"{"items":[]}"#)
            case "options":
                return .json(#"{"teleply_new":{"create_folder":true,"parent_label":"Work","plan":true,"managed":true,"goal":true,"fast":true},"default_model_id":"astra","models":[{"id":"astra","service_tiers":[{"id":"priority"}],"efforts":[{"id":"ultra"}]}]}"#)
            case "new": return .json(#"{"state":"creating","request_id":"0123456789abcdef0123456789abcdef"}"#)
            case "state":
                return .json(#"{"state":"accepted","id":"made","app":"codex","folder":"手表","settings":{"speed":"standard","goal":true}}"#)
            default: return RelayResponse(status: 404)
            }
        }
        let client = RelayClient(origin: .default, transport: transport, vault: MemoryCookieVault())
        let key = ChatKey(scope: "account", device: String(repeating: "a", count: 32), app: "codex", chat: "@new")
        let jobs = NewChatJobs(pacer: IdlePacer())
        jobs.bind(scope: key.scope, device: key.device, client: client, synthetic: true)
        await jobs.settle()
        let w = WorkspaceModel()
        w.created = { jobs.submit($0) }
        w.bind(key, client: client, clientGeneration: 1, synthetic: true)
        await w.settle()
        w.panel("new")
        await w.settle()
        w.chooseFolder("", projectless: true)
        w.chooseNewFolder("手表")
        w.edit("first_message", "保留这一整句。")
        w.edit("uploads", [["status": "ready", "image": true, "meta": ["id": "photo"]]])
        w.selectNewEffort(try #require(w.newOptions.efforts.first))
        w.toggleNewFast()
        w.toggleNewMode("plan")
        var request: [String: JSONValue] = [:]
        try w.newOptions.apply(to: &request)
        #expect(request["settings"] == ["model": "astra", "effort": "ultra", "speed": "fast", "mode": "plan"])
        w.toggleNewMode("managed")
        request = [:]
        try w.newOptions.apply(to: &request)
        #expect(request["settings"] == ["model": "astra", "effort": "ultra", "speed": "fast", "managed": true])
        w.toggleNewMode("goal")
        w.toggleNewFast()
        w.newOptionsCurrent = false
        w.create()
        await w.settle()
        #expect(w.error != nil && jobs.jobs.isEmpty && w.saved["uploads"][0]["meta"]["id"] == "photo")
        w.newOptionsCurrent = true
        w.create()
        await w.settle()
        await jobs.settle()
        let sent = await transport.log.items
        let posts = sent.filter { $0.url.path.hasSuffix("/api/chat/new") }
        #expect(posts.count == 1)
        let body = try JSONValue.parse(try #require(posts.first?.body))
        #expect(body["request_id"].string() == rid)
        #expect(body["folder"] == "" && body["new_folder"] == "手表" && body["projectless"].isNull)
        #expect(body["text"] == "保留这一整句。" && body["attachments"] == ["photo"])
        #expect(body["settings"] == ["model": "astra", "effort": "ultra", "speed": "standard", "goal": true])
        #expect(sent.contains { $0.url.path.hasSuffix("/api/chat/new/state") && queryValue($0, "request_id") == rid })
        #expect(jobs.current(rid)?.accepted == true)
        #expect(w.saved["new_folder"].isNull && w.saved["new_mode"].isNull && w.saved["new_speed"].isNull)
    }

    @Test func agentOptionsAndDangerousPermissionsUseTheSameDraftContract() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "deepseek", folder: "D:/fixture")
        let w = model.workspace
        let option: JSONValue = ["value": "full", "danger": true, "name": "完全权限"]
        w.setNewPermission(option)
        #expect(w.saved["new_permission"].string().isEmpty)
        w.setNewPermission(option, confirmed: true)
        var body: [String: JSONValue] = [:]
        try w.newOptions.apply(to: &body)
        #expect(body["permission"] == "full" && body["permission_confirmed"] == true)
        w.edit("permission_confirmed", false)
        #expect(w.newOptions.issue != nil)

        let agent: JSONValue = ["teleply_new": ["fast": false, "goal": false], "models": [["id": "gemini"]],
                                "permissions": ["options": [["value": "turbo", "confirm": true]]]]
        let caps = AgentCapabilities(new: true, newPermissionOptions: true, settings: ["model"])
        let picks: JSONValue = ["new_model": "gemini", "new_permission": "turbo", "permission_confirmed": true]
        let options = NewChatOptions(app: "antigravity", data: ["models": agent], saved: picks, caps: caps, current: true)
        body = [:]
        try options.apply(to: &body)
        #expect(body["settings"] == ["model": "gemini", "effort": .null])
        #expect(body["permission"] == "turbo" && body["permission_confirmed"] == true)
        #expect(!options.offers("create_folder") && !options.offersFast)
    }

    /// Antigravity names what needs a second tap first: on every slider it stands at the far end all the same.
    @Test func whatNeedsASecondTapStandsAtTheFarEnd() {
        let agent: JSONValue = ["permissions": ["options": [["value": "turbo", "confirm": true], ["value": "auto"]]]]
        let caps = AgentCapabilities(new: true, newPermissionOptions: true, settings: ["model"])
        let options = NewChatOptions(app: "antigravity", data: ["models": agent], saved: [:], caps: caps, current: true)
        #expect(options.permissionRows.map { $0["value"].string() } == ["auto", "turbo"])
        let choices = DeskChoices(["permission": ["options": [["value": "turbo", "danger": true], ["value": "auto"], ["value": "read"]]]])
        #expect(choices.permissions.map(\.value) == ["auto", "read", "turbo"])
    }

    @Test func liveStateChecksActualGoalAndTierInsteadOfOfferedCapabilities() {
        var job = NewJob(request: rid, app: "codex", folder: "", projectless: true, label: "", text: "目标",
                         body: ["settings": ["goal": true, "speed": "fast"]], pending: [:], created: 1)
        job.receive(["state": "accepted", "id": "chat"], fromState: true)
        #expect(job.needsLiveSettings && !job.retryable)
        job.verifyLiveSettings(Control(available: true, raw: [
            "settings": ["effort": "persistent", "service_tier": "priority"],
            "mobile_actions": ["goal_known": true, "goal": ["objective": "其他目标"]]
        ]))
        #expect(!job.accepted && job.needsLiveSettings)
        job.verifyLiveSettings(Control(available: true, raw: [
            "mobile_actions": ["goal_known": true, "goal": ["objective": "目标"]]
        ]))
        #expect(job.accepted)
        job.body = ["settings": ["managed": true]]
        job.receive(["state": "accepted", "id": "chat"], fromState: true)
        job.verifyLiveSettings(Control(available: true, raw: ["mobile_actions": ["managed": true]]))
        #expect(!job.accepted)
        job.verifyLiveSettings(Control(available: true, raw: ["managed": true]))
        #expect(job.accepted)
    }

    @Test func attachedDraftSurvivesSwitchAndFailedRestore() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await model.loadTreeAndSettle()
        await demo.openSheet(model, app: "codex")
        let w = model.workspace
        w.edit("first_message", "attached")
        w.edit("uploads", [["status": "ready", "image": true, "meta": ["id": "photo"]]])
        await w.settle()
        let original = w.saved
        let other = try #require(model.sideChatApps.first { $0 != "codex" })
        model.switchNewSource(to: other)
        await model.applying?.value
        await w.settle()
        #expect(w.key?.app == other && w.saved["first_message"].string().isEmpty)
        model.switchNewSource(to: "codex")
        await model.applying?.value
        await w.settle()
        let failed = NewJob(request: rid, app: "codex", folder: "", projectless: true, label: "", text: "failed",
                            body: [:], pending: ["state": "failed"], created: 1)
        let restored = w.restoreNew(failed)
        #expect(!restored && w.saved == original)
    }

    @Test func extendedAcceptanceRequiresTheRightReceiptAndAppliedValues() {
        var job = NewJob(request: rid, app: "claude", folder: "", projectless: false, label: "docs", text: "hello",
                         body: ["new_folder": "docs", "settings": ["mode": "plan"]], pending: ["state": "creating"], created: 1)
        job.receive(["request_id": "another", "state": "accepted", "id": "wrong"], fromState: false)
        #expect(job.problem && job.createdID.isEmpty)
        job.receive(["state": "accepted", "id": "real", "folder": "docs"], fromState: false)
        #expect(!job.accepted)
        job.receive(["state": "accepted", "id": "real"], fromState: true)
        #expect(job.problem && !job.retryable)
        job.receive(["state": "accepted", "id": "real", "settings": ["mode": "default"]], fromState: true)
        #expect(job.problem && !job.retryable)
        job.receive(["state": "accepted", "id": "real", "settings": ["mode": "plan"], "folder": "other"], fromState: true)
        #expect(job.problem)
        job.receive(["state": "accepted", "id": "real", "folder": "docs"], fromState: true)
        #expect(job.accepted)
    }
}
