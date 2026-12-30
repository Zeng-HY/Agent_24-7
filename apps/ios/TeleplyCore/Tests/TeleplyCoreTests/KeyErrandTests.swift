import Foundation
import Synchronization
import Testing
import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// The demo computer, with its own answers to the addresses a test names.
final class FirstMessageTransport: RelayTransport {
    let demo: DemoTransport
    let answers = Mutex<[String: @Sendable (Int) async throws -> RelayResponse?]>([:])
    let asked = Mutex<[String: Int]>([:])

    init(world: DemoWorld = DemoWorld()) { demo = DemoTransport(world: world) }

    func answer(_ path: String, _ reply: @escaping @Sendable (Int) async throws -> RelayResponse?) {
        answers.withLock { $0[path] = reply }
    }

    func times(_ path: String) -> Int { asked.withLock { $0[path] ?? 0 } }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let path = request.url.path
        for (tail, reply) in answers.withLock({ $0 }) where path.hasSuffix(tail) {
            let turn = asked.withLock { counts in
                counts[tail, default: 0] += 1
                return counts[tail] ?? 0
            }
            if let response = try await reply(turn) { return response }
        }
        return try await demo.send(request)
    }
}

@MainActor
struct KeyErrandTests {
    private let store = LocalStore(folder: temporaryFolder())
    private let vault = MemoryCookieVault()
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private let world = DemoWorld()

    /// The app on this phone; begun anew it finds the sign-in and the place of the one before.
    private func phone(_ transport: (any RelayTransport)? = nil) -> AppModel {
        AppModel(services: AppServices(store: store, vault: vault, transport: transport ?? DemoTransport(world: world),
                                       demo: { DemoTransport() }, pacer: IdlePacer(), newScope: { "scope-1" }), groupingDefaults: defaults)
    }

    private func signedIn(_ transport: (any RelayTransport)? = nil) async -> AppModel {
        let model = phone(transport)
        await AppModelTests().signedInOnA(model)
        await model.workspace.read?.value
        return model
    }

    @Test func goesWhereThePanelWouldGoAndLeavesItsDraftAlone() async throws {
        let model = await signedIn()
        model.workspace.chooseFolder("D:\\work\\one", projectless: false)
        model.workspace.edit("first_message", "half a thought")
        model.workspace.edit("new_mode", "plan")
        model.workspace.edit("new_speed", "fast")
        let draft = model.workspace.saved, screen = model.screen
        let errand = KeyErrand(model)
        errand.prepare()
        let outcome = await errand.send("  what is new  ")
        #expect(outcome == .sent)
        let job = try #require(errand.request.flatMap(model.jobs.current))
        #expect(job.text == "what is new" && job.app == model.app && job.folder == "D:\\work\\one" && !job.projectless)
        #expect(errand.folder == "one" && errand.key?.chat == "@new")
        #expect(job.body["text"] == "what is new" && job.body["attachments"].array.isEmpty && job.body["references"].array.isEmpty)
        // What was chosen for the panel's own next message is not taken away from it.
        #expect(!job.body["settings"].has("mode") && !job.body["settings"].has("speed"))
        #expect(model.workspace.saved == draft && model.screen == screen && model.workspace.pane == nil)
        #expect(await errand.follow(for: .seconds(8)) == .sent && !errand.onScreen)
        model.openJob(job)
        await model.settle()
        #expect(errand.onScreen || model.jobs.current(job.request) == nil)
    }

    /// 我的电脑 is on screen, and the computer is still the one in use.
    @Test func whateverPageIsOpen() async throws {
        let model = await signedIn()
        model.showComputers()
        await model.settle()
        #expect(model.screen == .devices && model.entrance == .open && model.voiceWay == .open)
        let errand = KeyErrand(model)
        #expect(await errand.send("from another page") == .sent && model.screen == .devices)
    }

    @Test func keepsTheChosenModelAndDropsADangerousApproval() async throws {
        let model = await signedIn()
        model.workspace.openNew()
        for _ in 0..<100 where !model.workspace.newOptionsCurrent { try await Task.sleep(for: .milliseconds(20)) }
        let options = model.workspace.newOptions
        let row = try #require(options.models.last)
        model.workspace.selectNewModel(row)
        model.workspace.setNewPermission(["value": "danger", "name": "All", "danger": true], confirmed: true)
        let errand = KeyErrand(model)
        #expect(await errand.send("hello") == .sent)
        let job = try #require(errand.request.flatMap(model.jobs.current))
        #expect(job.body["settings"]["model"] == row["id"])
        #expect(!job.body.has("permission") && !job.body.has("permission_confirmed"))
    }

    @Test func aStartWithoutAWindow() async throws {
        let first = await signedIn()
        #expect(first.device != nil)
        await first.workspace.writing?.value
        let model = phone()
        model.prepareSceneLaunch()
        #expect(model.entrance == .opening && !model.busy)
        model.wakeBehind()
        let errand = KeyErrand(model)
        errand.prepare()
        #expect(await errand.send("spoken with the phone in the pocket") == .sent)
        #expect(!model.foreground && model.entrance == .open)
        await model.settle()
        // The window comes later and finds everything done.
        model.activateScene()
        #expect(model.foreground && !model.busy && model.screen != .launch)
        #expect(errand.request.flatMap(model.jobs.current) != nil)
    }

    @Test func aWayInThatGotStuckBehindIsBegunAnew() async throws {
        await signedIn().workspace.writing?.value
        let transport = FirstMessageTransport(world: world)
        let down = Mutex(true)
        transport.answer("/account/config") { _ in
            if down.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return nil
        }
        let model = phone(transport)
        var told: [String] = []
        model.unsentPlaced = { told.append($0) }
        model.prepareSceneLaunch()
        model.wakeBehind()
        let errand = KeyErrand(model)
        errand.prepare()
        // The first asking has to be over before the words come, however busy the machine is.
        for _ in 0..<500 where transport.times("/account/config") < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        let outcome = await errand.send("not lost")
        #expect(outcome == .kept(Labels.pick("没连上，先记在手机上", english: "No connection. Kept on this phone.")))
        // Once while somebody spoke, once more for the words.
        #expect(model.error != nil && model.screen == .login && model.voiceWay == .away && transport.times("/account/config") == 2)
        down.withLock { $0 = false }
        model.activateScene()
        await model.settle()
        #expect(model.error == nil && model.voiceWay == .open)
        for _ in 0..<100 where told.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.workspace.saved["first_message"].string() == "not lost" && told == [model.app])
    }

    @Test func theLineIsBackWhenTheWordsAreThere() async throws {
        let first = await signedIn()
        await first.workspace.writing?.value
        let transport = FirstMessageTransport(world: world)
        transport.answer("/account/config") { turn in
            if turn == 1 { throw URLError(.notConnectedToInternet) }
            return nil
        }
        let model = phone(transport)
        model.prepareSceneLaunch()
        model.wakeBehind()
        let errand = KeyErrand(model)
        errand.prepare()
        for _ in 0..<100 where model.voiceWay != .away { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.voiceWay == .away)
        // Whether it was known before the words were there or only while they wait: it is tried once more.
        #expect(await errand.send("a tunnel in between") == .sent)
    }

    @Test func aComputerThatIsOffline() async throws {
        let transport = FirstMessageTransport()
        let model = await signedIn(transport)
        let home = try #require(model.device)
        // Another one was tapped, and it does not answer: that one is wanted from now on.
        let away = Computer(id: String(repeating: "c", count: 32), label: "Laptop", connectable: true)
        model.select(away)
        await model.settle()
        #expect(model.device == nil && model.absent == away.id && model.voiceWay == .away)
        model.select(home)
        await model.settle()
        #expect(model.absent == nil && model.voiceWay == .open)
        // The service says that it is gone. Nobody waits half a minute for that.
        transport.answer("/api/chat/new/draft") { _ in .json(#"{"error":"gone","code":"device_offline"}"#, status: 409) }
        let errand = KeyErrand(model)
        let began = ContinuousClock.now
        let outcome = await errand.send("said into the air", within: .seconds(30))
        #expect(outcome == .kept(Labels.pick("电脑没连上，先放在新对话里", english: "The computer can’t be reached. Kept in a new conversation.")))
        #expect(.now - began < .seconds(12) && transport.times("/api/chat/new/draft") == 4)
    }

    @Test func anAppThatDoesNotLiveToSeeIt() async throws {
        let first = await signedIn()
        let errand = KeyErrand(first)
        errand.hold("cut off in the middle")
        first.unsent = true
        first.live()
        try await Task.sleep(for: .milliseconds(200))
        #expect(first.workspace.saved["first_message"].string().isEmpty)
        let model = phone()
        model.start()
        await model.settle()
        for _ in 0..<100 where model.workspace.saved["first_message"].string().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.workspace.saved["first_message"].string() == "cut off in the middle")
        for _ in 0..<100 where defaults.object(forKey: "teleply.voice.unsent") != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(defaults.object(forKey: "teleply.voice.unsent") == nil)
        // What went its way leaves nothing behind.
        let second = KeyErrand(model)
        second.hold("arrives")
        #expect(defaults.object(forKey: "teleply.voice.unsent") != nil)
        #expect(await second.send("arrives") == .sent)
        #expect(defaults.object(forKey: "teleply.voice.unsent") == nil && model.workspace.saved["first_message"].string() == "cut off in the middle")
    }

    @Test func wordsWaitForTheSignIn() async throws {
        let model = phone()
        model.prepareSceneLaunch()
        model.wakeBehind()
        let errand = KeyErrand(model)
        let outcome = await errand.send("before the sign-in")
        #expect(outcome == .kept(Labels.pick("还没登录，先记在手机上", english: "Not signed in. Kept on this phone.")))
        #expect(errand.key == nil)
        model.activateScene()
        await AppModelTests().signedInOnA(model)
        for _ in 0..<100 where model.workspace.saved["first_message"].string().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.workspace.saved["first_message"].string() == "before the sign-in")
        // Once, also when more comes while they are being written down, and they leave this phone after that.
        model.keepUnsent("again")
        model.keepUnsent("and again")
        for _ in 0..<100 where defaults.object(forKey: "teleply.voice.unsent") != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(defaults.object(forKey: "teleply.voice.unsent") == nil)
        #expect(model.workspace.saved["first_message"].string() == "before the sign-in\n\nagain\n\nand again")
    }

    @Test func aComputerThatDoesNotAnswerLosesNothing() async throws {
        let transport = FirstMessageTransport()
        let model = await signedIn(transport)
        model.workspace.edit("first_message", "written before")
        transport.answer("/api/chat/new/draft") { _ in throw URLError(.timedOut) }
        let errand = KeyErrand(model)
        let outcome = await errand.send("said now", within: .seconds(1))
        #expect(outcome == .kept(Labels.pick("电脑没连上，先放在新对话里", english: "The computer can’t be reached. Kept in a new conversation.")))
        #expect(model.workspace.saved["first_message"].string() == "written before\n\nsaid now")
        #expect(model.jobs.jobs.isEmpty)
        // Out, and then silence: it is not in the draft too, or it would go twice.
        transport.answer("/api/chat/new/draft") { _ in nil }
        transport.answer("/api/chat/new") { _ in
            try await Task.sleep(for: .seconds(30))
            throw URLError(.timedOut)
        }
        let second = KeyErrand(model)
        guard case .unsure = await second.send("on its way", within: .seconds(1)) else {
            Issue.record("A message nobody confirmed was called something else")
            return
        }
        #expect(second.request.flatMap(model.jobs.current) != nil)
        #expect(!model.workspace.saved["first_message"].string().contains("on its way"))
    }

    @Test func aRefusalAndANumberTheComputerNeverSaw() async throws {
        let transport = FirstMessageTransport()
        let model = await signedIn(transport)
        model.workspace.chooseFolder("D:\\work\\gone", projectless: false)
        transport.answer("/api/chat/new") { _ in .json(#"{"state":"failed","message":"文件夹已移除"}"#) }
        let refused = KeyErrand(model)
        guard case .refused(let why) = await refused.send("into a folder that is gone") else {
            Issue.record("Not refused")
            return
        }
        #expect(why.contains("gone") && refused.request.flatMap(model.jobs.current)?.refused == true)

        // The network broke on the way out, and the computer says it has nothing: the same number goes once more.
        transport.answer("/api/chat/new") { turn in
            if turn == 2 { throw URLError(.networkConnectionLost) }
            return nil
        }
        transport.answer("/api/chat/new/state") { turn in
            turn == 1 ? .json(#"{"state":"draft"}"#) : nil
        }
        let again = KeyErrand(model)
        #expect(await again.send("through a tunnel") == .sent)
        #expect(transport.times("/api/chat/new") == 3)
    }

    @Test func theComputerChangedMeanwhile() async throws {
        let model = await signedIn()
        let errand = KeyErrand(model)
        errand.prepare()
        for _ in 0..<200 where errand.folder == nil { try await Task.sleep(for: .milliseconds(20)) }
        let key = try #require(errand.key)
        let other = Computer(id: String(repeating: "b", count: 32), label: "Other", connectable: true)
        model.device = other
        let outcome = await errand.send("for the first one")
        #expect(outcome == .kept(Labels.pick("电脑换了，先记在手机上", english: "Another computer now. Kept on this phone.")))
        #expect(model.jobs.jobs.isEmpty)
        // They stand where somebody finds them: with the computer in use.
        let there = ChatKey(scope: key.scope, device: other.id, app: model.newApp(model.app), chat: "@new")
        for _ in 0..<100 {
            if await model.workspace.newDraft(there).has("first_message") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await model.workspace.newDraft(there)["first_message"].string() == "for the first one")
        #expect(await model.workspace.newDraft(key)["first_message"].string().isEmpty)
    }
}
