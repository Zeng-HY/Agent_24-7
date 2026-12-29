import Foundation
import Synchronization
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private final class PickClock: Sendable {
    private let value = Mutex<Int64>(0)
    var time: Int64 { value.withLock { $0 } }
    func advance(_ interval: Int64) { value.withLock { $0 += interval } }
}

@MainActor
struct NewPickTests {
    private let key = ChatKey(scope: "account", device: String(repeating: "a", count: 32), app: "codex", chat: "@new")
    private let a: JSONValue = ["id": "A", "label": "First", "supports_fast": true, "default_effort": "high",
                                "efforts": [["id": "low"], ["id": "medium"], ["id": "high"],
                                            ["id": "xhigh"], ["id": "max"], ["id": "ultra"]]]
    private let b: JSONValue = ["id": "B", "default_effort": "high", "efforts": [["id": "low"], ["id": "medium"], ["id": "high"]]]
    private let c: JSONValue = ["id": "C", "default_effort": "high"]

    private func workspace() async -> WorkspaceModel {
        let client = RelayClient(origin: .default, transport: RecordingTransport { _ in RelayResponse(status: 404) },
                                 vault: MemoryCookieVault())
        let w = WorkspaceModel()
        w.bind(key, client: client, clientGeneration: 1, synthetic: true)
        await w.settle()
        w.newData = ["models": ["default_model_id": "A", "default_effort_id": "medium", "models": [a, b, c],
                                "teleply_new": ["goal": true, "fast": true]]]
        w.newOptionsCurrent = true
        return w
    }

    private func settings(_ w: WorkspaceModel) throws -> JSONValue? {
        var body: [String: JSONValue] = [:]
        try w.newOptions.apply(to: &body)
        return body["settings"]
    }

    @Test func untouchedShowsDesktopLevelAndOmitsSettings() async throws {
        let w = await workspace()
        #expect(w.newOptions.effort == "medium" && w.newPick.selected == 1)
        #expect(try settings(w) == nil)
    }

    @Test func fastKeepsItsPlaceWhileTheListIsOnItsWay() async throws {
        let w = await workspace()
        #expect(w.newPick.offersFast && !w.newPick.expectsFast)
        w.newOptionsCurrent = false
        #expect(!w.newPick.offersFast && w.newPick.expectsFast)
        // A tap meanwhile changes nothing.
        w.toggleNewFast()
        #expect(w.saved["new_speed"].isNull)
        w.selectNewModel(b)
        #expect(!w.newPick.expectsFast)
    }

    @Test func choosingOnlyModelCarriesAndSendsVisibleLevel() async throws {
        let w = await workspace()
        w.selectNewModel(b)
        #expect(w.newOptions.effort == "medium" && w.newPick.selected == 1)
        #expect(try settings(w) == ["model": "B", "effort": "medium"])
    }

    @Test func unsupportedUltraFallsBackThenReturns() async throws {
        let w = await workspace()
        w.pickNewLevel(5)
        w.selectNewModel(b)
        #expect(w.saved["new_effort"].isNull && w.newOptions.effort == "high")
        #expect(try settings(w) == ["model": "B", "effort": "high"])
        w.selectNewModel(a)
        #expect(w.newOptions.effort == "ultra" && w.newPick.selected == 5)
        #expect(try settings(w) == ["model": "A", "effort": "ultra"])
    }

    @Test func noLevelsHidesRailAndSendsNullWithoutLosingPick() async throws {
        let w = await workspace()
        w.pickNewLevel(0)
        w.selectNewModel(c)
        #expect(w.newPick.names.isEmpty && w.newPick.level().isEmpty)
        #expect(try settings(w) == ["model": "C", "effort": .null])
        w.selectNewModel(a)
        #expect(w.newOptions.effort == "low")
        #expect(try settings(w) == ["model": "A", "effort": "low"])
    }

    @Test func automaticClearsPicksAndRestoresDesktop() async throws {
        let w = await workspace()
        w.pickNewLevel(5)
        w.toggleNewFast()
        w.selectNewModel([:])
        for field in ["new_model", "new_model_label", "new_effort", "new_effort_pick", "new_speed"] {
            #expect(!w.saved.has(field))
        }
        #expect(w.newOptions.model == a && w.newOptions.effort == "medium")
        #expect(try settings(w) == nil)
    }

    @Test func fastPinsDesktopLevelUntilModelDropsFast() async throws {
        let w = await workspace()
        w.toggleNewFast()
        #expect(w.newOptions.effort == "medium" && w.saved["new_effort_pick"].isNull)
        #expect(try settings(w) == ["model": "A", "effort": "medium", "speed": "fast"])
        w.selectNewModel(a)
        #expect(w.newPick.fast)
        w.selectNewModel(b)
        #expect(!w.saved.has("new_speed"))
    }

    @Test func effortWithoutPinnedModelComparesWithDesktopUntilReset() async {
        let w = await workspace()
        w.edit("new_effort", "high")
        #expect(w.newOptions.changedEffort)
        w.resetNewEffort()
        #expect(!w.newOptions.changedEffort && w.newOptions.effort == "medium")
        w.pickNewLevel(2)
        #expect(w.newOptions.defaultEffort == "high" && !w.newOptions.changedEffort)
        w.pickNewLevel(5)
        #expect(w.newOptions.changedEffort)
        w.resetNewEffort()
        #expect(!w.newOptions.changedEffort && !w.saved.has("new_effort_pick"))
    }

    @Test func demoModelsOfferDistinctLevelsAndResetHighToMedium() async throws {
        let desk = DemoDesk()
        let w = await workspace()
        let basic = ["low", "medium", "high"]
        let cases = [
            ("claude", ["sonnet", "opus"], [basic, basic + ["xhigh", "max"]]),
            ("deepseek", ["chat", "reasoner"], [["off", "low", "high", "max"], ["low", "high", "max"]]),
            ("codex", ["standard", "mini"], [basic + ["xhigh", "max", "ultra"], basic])
        ]
        for (app, ids, levels) in cases {
            let response = try #require(desk.get("/api/chat/new/options", ["app": app]))
            let data = try JSONValue.parse(response.body)
            let models = data["models"].array
            #expect(models.map { $0["id"].string() } == ids)
            #expect(data["default_model_id"].string() == ids[0])
            for (index, row) in models.enumerated() {
                #expect(NewChatOptions.efforts(of: row).map { $0["id"].string() } == levels[index])
                #expect(row["default_effort"].string() == (app == "codex" ? "medium" : "high"))
                #expect(row["supports_fast"].bool() == (app == "codex" && index == 0))
            }
            if app == "codex" {
                #expect(data["default_effort_id"] == "medium")
                w.newData = ["models": data]
                w.pickNewLevel(2)
                #expect(w.newOptions.effort == "high" && w.newOptions.changedEffort)
                w.resetNewEffort()
                #expect(w.newOptions.effort == "medium" && !w.newOptions.changedEffort)
            }
        }
    }

    @Test func restoredUltraSurvivesAnotherCapableModelAndClearsOnReset() async throws {
        let w = await workspace()
        var other = a.object
        other["id"] = "D"
        w.newData = ["models": ["models": [a, b, .object(other)]]]
        let job = NewJob(request: "draft", app: "codex", folder: "", projectless: true, label: "", text: "again",
                         body: ["settings": ["model": "A", "effort": "ultra"]], pending: ["state": "failed"], created: 1)
        let restored = w.restoreNew(job)
        #expect(restored && w.saved["new_effort_pick"] == "ultra")
        w.selectNewModel(.object(other))
        #expect(try settings(w) == ["model": "D", "effort": "ultra"])
        w.selectNewModel(b)
        w.selectNewModel(a)
        #expect(w.newOptions.effort == "ultra")
        w.resetNewChoices()
        #expect(!w.saved.has("new_effort_pick"))
    }

    @Test func goalAtEndGivesWayToMedium() async {
        let w = await workspace()
        w.pickNewLevel(w.newPick.names.count - 1)
        #expect(w.newPick.goal() && w.newOptions.mode == "goal")
        w.pickNewLevel(1)
        #expect(!w.newPick.goal() && w.newOptions.mode.isEmpty && w.newOptions.effort == "medium")
    }

    @Test func cachedListDistinguishesMissingFromUnknown() async throws {
        let w = await workspace()
        w.selectNewModel(b)
        w.newOptionsCurrent = false
        #expect(w.newOptions.issue == nil)
        w.newData = ["models": ["models": [a]]]
        #expect(w.newOptions.issue != nil)
        w.newData = [:]
        #expect(w.newOptions.issue == nil)
        #expect(try settings(w) == ["model": "B", "effort": "medium"])
    }

    private func timed(_ clock: PickClock) async -> (WorkspaceModel, RecordingTransport, RelayClient) {
        let transport = RecordingTransport { request in
            switch request.url.lastPathComponent {
            case "draft": return .json(#"{"request_id":"0123456789abcdef0123456789abcdef"}"#)
            case "folders": return .json(#"{"items":[]}"#)
            case "options" where clock.time < 960_000: return .json(#"{"models":[{"id":"A"}]}"#)
            default: return RelayResponse(status: 503)
            }
        }
        let client = RelayClient(origin: .default, transport: transport, vault: MemoryCookieVault())
        let w = WorkspaceModel(now: { clock.time })
        w.bind(key, client: client, clientGeneration: 1, synthetic: true)
        await w.settle()
        return (w, transport, client)
    }

    @Test func reopeningUsesFreshListsThenWaitsAndInvalidatesOnFailure() async {
        let clock = PickClock()
        let (w, transport, _) = await timed(clock)
        w.panel("new")
        await w.settle()
        #expect(w.newOptionsCurrent && !w.newOptionsReading)
        w.close()
        clock.advance(300_000)
        w.panel("new")
        #expect(w.newOptionsCurrent && w.newOptionsReading && !w.newOptionsPending)
        await w.settle()
        w.close()
        clock.advance(660_000)
        w.panel("new")
        #expect(!w.newOptionsCurrent && w.newOptionsPending)
        await w.settle()
        #expect(!w.newOptionsCurrent && !w.newOptionsPending && w.newNote != nil)
        #expect(w.newReadAt[key] == nil && w.newAskedAt[key] == nil)
        let requests = await transport.log.items
        #expect(requests.filter { $0.url.lastPathComponent == "options" }.count == 3)
    }

    @Test func mainPageThrottlesOnlyOnSameConnectionAndNeverAsksForDraft() async {
        let clock = PickClock()
        let (w, transport, client) = await timed(clock)
        for _ in 0..<3 {
            w.prepareNew()
            await w.settle()
        }
        let first = await transport.log.items
        #expect(first.count == 1)
        clock.advance(61_000)
        w.prepareNew()
        await w.settle()
        let second = await transport.log.items
        #expect(second.count == 2)
        w.prepareNew(force: true)
        await w.settle()
        let forced = await transport.log.items
        #expect(forced.count == 3)
        w.bind(nil, client: client, clientGeneration: 1, synthetic: true)
        w.bind(key, client: client, clientGeneration: 1, synthetic: true)
        #expect(w.newOptionsCurrent)
        await w.settle()
        w.bind(key, client: client, clientGeneration: 2, synthetic: true)
        #expect(!w.newOptionsCurrent)
        await w.settle()
        w.prepareNew()
        await w.settle()
        let requests = await transport.log.items
        #expect(requests.count == 4 && requests.allSatisfy { $0.url.path.hasSuffix("/chat/new/options") })
        #expect(w.pane == nil && w.saved["new_id"].isNull)
    }

    @Test func aimingMovesWordsWithoutOpeningButKeepsAttachedDraftInPlace() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await model.loadTreeAndSettle()
        await demo.openSheet(model, app: "codex")
        let w = model.workspace
        w.close()
        let original = try #require(w.key)
        w.edit("first_message", "one sentence")
        let moved = model.aimNew(at: "claude")
        #expect(moved)
        await model.applying?.value
        await w.settle()
        #expect(w.key?.app == "claude" && w.saved["first_message"] == "one sentence")
        #expect(w.pane == nil && w.current(original)["first_message"].string().isEmpty)
        let unavailable = model.aimNew(at: "missing")
        #expect(!unavailable && w.key?.app == "claude" && w.saved["first_message"] == "one sentence")
        for field in ["uploads", "references"] {
            w.edit(field, [["id": "file"]])
            let before = w.saved
            let switched = model.aimNew(at: "codex")
            #expect(!switched && w.saved == before && w.key?.app == "claude")
            #expect(w.pane == nil && model.pendingNew == nil)
            w.edit(field, [])
        }
    }
}
