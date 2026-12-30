import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

// DeskComputer already understands desk paths. Give it the entire original device path for the other routes.
private struct HomeTransport: RelayStreamingTransport {
    let computer: DeskComputer

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.url.path.contains("/api/desk/") { return try await computer.send(request) }
        var parts = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        parts?.path = "/api/desk" + request.url.path
        guard let url = parts?.url else { throw DeskComputer.Cut() }
        var copy = request
        copy.url = url
        return try await computer.send(copy)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream { try await computer.stream(request) }
}

@MainActor
struct HomeFlowTests {
    let computer = DeskComputer()
    let time = HandPacer()
    let store = LocalStore(folder: temporaryFolder())
    let pc = String(repeating: "a", count: 32)
    let id = String(repeating: "c", count: 32)
    let item = DeskItem(key: "codex:a", title: "Draft")
    let suite = UUID().uuidString

    private var key: ChatKey { ChatKey(scope: "scope", device: pc, app: "codex", chat: "a") }
    private func bodies(_ route: String) -> [JSONValue] {
        if route.hasPrefix("desk/") { return computer.bodies(String(route.dropFirst(5))) }
        return computer.bodies("d/" + pc + "/api/" + route)
    }

    private func model(_ record: String = DeskComputer.rec()) throws -> AppModel {
        let transport = HomeTransport(computer: computer), clock = time
        let defaults = try #require(UserDefaults(suiteName: suite))
        let services = AppServices(store: store, vault: MemoryCookieVault(), transport: transport, demo: { transport },
                                   pacer: clock, now: { clock.now })
        let model = AppModel(services: services, groupingDefaults: defaults)
        model.scope = key.scope
        model.device = Computer(id: pc, label: "Desk", connectable: true)
        model.screen = .chats
        model.foreground = false
        model.agentsFor = pc
        model.agentsAsking = true
        model.sources = SourceInfo(device: pc, apps: ["codex", "claude", "deepseek"])
        model.live()
        model.desk.take(DeskFrame(name: "snapshot", data: jsonValue(DeskComputer.picture([record]))), pc)
        return model
    }

    private func answerFiles() {
        computer.answers { route, query in
            if route.hasSuffix("/api/chat") {
                return DeskComputer.yes(#","app":"\#(query["app"].string())","id":"\#(query["id"].string())","messages":[]"#)
            }
            if route.hasSuffix("/chat/files") {
                return DeskComputer.yes(#","items":[{"id":"other","name":"report.pdf","path":"a/report.pdf"},{"id":"chosen","name":"report.pdf","path":"b/report.pdf"}]"#)
            }
            return DeskComputer.yes()
        }
    }

    @Test(arguments: [false, true])
    func madeTimeoutAndRetryUseTheSelectedSource(wide: Bool) async throws {
        let model = try model()
        model.setSideBySide(wide)
        let made = HomeMade(item: DeskItem(key: "claude:b"), file: DeskMade(name: "report.pdf", path: "b/report.pdf", kind: "pdf"))
        let clock = time
        computer.answers { route, _ in
            if route.hasSuffix("/api/chat") { try await clock.wait(.seconds(30)) }
            return DeskComputer.yes()
        }
        var failures: [String] = []
        model.openMade(made) { failures.append($0) }
        try #require(await soon { self.time.wakes(in: 30_000) })
        await time.advance(4_999)
        #expect(failures.isEmpty && model.busy)
        await time.advance(1)
        #expect(failures.count == 1 && !model.busy)
        #expect(bodies("chat/files").isEmpty)

        answerFiles()
        model.openMade(made) { failures.append($0) }
        await model.settle()
        await model.workspace.settle()
        await time.advance(50)
        await model.workspace.settle()
        let request = try #require(bodies("chat/files").first)
        #expect(request["app"].string() == "claude" && request["id"].string() == "b")
        #expect(model.workspace.pane == "file" && model.workspace.data["id"].string() == "chosen")
        #expect(failures.count == 1 && bodies("chat/files").count == 1)
    }

    @Test func madeWaitCannotFollowAnotherComputer() async throws {
        let model = try model()
        let clock = time
        computer.answers { route, _ in
            if route.hasSuffix("/api/chat") { try await clock.wait(.seconds(30)) }
            return DeskComputer.yes()
        }
        var failed = false
        model.openMade(HomeMade(item: item, file: DeskMade(name: "a.pdf", path: "a.pdf", kind: "pdf"))) { _ in failed = true }
        try #require(await soon { self.time.wakes(in: 30_000) })
        model.device = nil
        model.live()
        await time.advance(5_000)
        #expect(!failed && bodies("chat/files").isEmpty)
        model.cancelWork()
    }

    @Test func restrictedMadeOnlyListsConversationFiles() async throws {
        let model = try model()
        answerFiles()
        model.openMade(HomeMade(item: item, file: DeskMade(name: "tool.exe", path: "tool.exe", kind: "file", open: false)))
        await model.settle()
        await model.workspace.settle()
        await time.advance(50)
        await model.workspace.settle()
        #expect(model.workspace.key == key && model.workspace.pane == "files")
        #expect(bodies("chat/files").count == 1 && bodies("file/meta").isEmpty)
    }

    @Test func chatKeepsDraftAndUsesTheSameReceipt() async throws {
        computer.answers { route, body in
            guard route.hasSuffix("/codex/send") else { return DeskComputer.yes() }
            return DeskComputer.yes(#","request_id":"\#(body["request_id"].string())","accepted":true"#)
        }
        let model = try model()
        await store.setDraft(key, "half")
        let words = SayBox.Words(id: id, target: .chat(item, quote: "part"), text: "continue")
        #expect(await model.deliver(words) == nil)
        let body = try #require(bodies("codex/send").first)
        #expect(body["id"].string() == "a" && body["request_id"].string() == id)
        #expect(body["intent"].string() == "steer" && body["text"].string() == "> part\n\ncontinue")
        #expect(body["attachments"] == [] && body["references"] == [] && body.has("client_sent_ms"))
        #expect(model.chat == nil && model.conversation.key == nil)
        #expect(await store.draft(key) == "half")
        #expect(await model.deliver(words) == nil)
        let saved = await store.submissions(key)
        #expect(saved.map(\.request) == [id])
        #expect(bodies("codex/send").count == 1)
    }

    @Test func homeDraftNeverTravelsWithAChangedRecipient() async throws {
        let model = try model()
        let box = model.sayBox
        let a = SayTarget.chat(item, quote: "")
        let b = SayTarget.chat(DeskItem(key: "codex:b", title: item.title), quote: "")
        let first = try #require(box.address(a))
        box[first] = "only A"
        box.append("voice B", to: b)
        box.append("edited", to: b)
        let second = try #require(box.address(b))
        #expect(box[second] == "voice B edited")
        #expect(!box.sendDraft(first, to: b))
        #expect(box.sendDraft(second, to: b))
        #expect(await soon { !bodies("codex/send").isEmpty })
        let sent = try #require(bodies("codex/send").first)
        #expect(sent["id"].string() == "b" && sent["text"].string() == "voice B edited")
        #expect(box[first] == "only A")
        #expect(box.address(.chat(DeskItem(key: item.key, title: "renamed"), quote: "")) == first)
        let question = try #require(box.address(.answer(item, qid: "one")))
        box[question] = "answer"
        #expect(question != first && question != box.address(.answer(item, qid: "two")))
        #expect(box.address(.hand(item, to: "claude", quote: "")) != box.address(.hand(item, to: "deepseek", quote: "")))
        #expect(box.address(.fresh(app: "claude", folder: "p", projectless: false)) !=
                box.address(.fresh(app: "claude", folder: "q", projectless: false)))
        model.scope = "other"
        #expect(!box.sendDraft(first, to: a))
        model.scope = key.scope
        model.device = Computer(id: "other", label: "Desk", connectable: true)
        #expect(!box.sendDraft(first, to: a))
        model.device = Computer(id: pc, label: "Desk", connectable: true)
        #expect(box.address(a) == first && box[first] == "only A")
    }

    @Test(arguments: [false, true])
    func lostReplyChecksReceiptBeforeRetry(edit: Bool) async throws {
        let model = try model()
        let box = model.sayBox
        let target = SayTarget.chat(item, quote: "quote")
        let address = try #require(box.address(target))
        box[address] = "other unsent words"
        computer.answers { route, body in
            if route.hasSuffix("/codex/send") { throw DeskComputer.Cut() }
            return DeskComputer.yes(#","request_id":"\#(body["request_id"].string())","state":"accepted""#)
        }
        box.propose(target, "once", open: false, wait: false)
        #expect(await soon { box.words?.uncertain == true })
        let lost = try #require(box.words)
        if edit {
            #expect(box.edit(lost))
            #expect(box[address] == "once")
            box[address] = "changed"
            #expect(box.needsConfirmation(address))
            #expect(!box.sendDraft(address, to: target))
            box[address] = " once\n"
            #expect(!box.needsConfirmation(address))
            #expect(box.sendDraft(address, to: target))
        } else {
            box.retry()
        }
        #expect(await soon { box.sent?.id == lost.id })
        #expect(box[address] == "other unsent words")
        #expect(bodies("codex/send").count == 1)
        #expect(bodies("codex/receipt").map { $0["request_id"].string() } == [lost.id])
        let saved = await store.submissions(key)
        #expect(saved.count == 1 && saved.first?.request == lost.id)
    }

    @Test func droppedEditUncoversTheEarlierDraft() async throws {
        let model = try model()
        let box = model.sayBox
        let target = SayTarget.chat(item, quote: "quote")
        let address = try #require(box.address(target))
        box[address] = "other unsent words"
        computer.answers { route, _ in
            if route.hasSuffix("/codex/send") { throw DeskComputer.Cut() }
            return DeskComputer.yes()
        }
        box.propose(target, "once", open: false, wait: false)
        #expect(await soon { box.words?.uncertain == true })
        let lost = try #require(box.words)
        #expect(box.edit(lost))
        #expect(box[address] == "once")
        box[address] = "changed"
        box.drop(address)
        #expect(box[address] == "other unsent words")
        #expect(!box.needsConfirmation(address))
        box.drop(address)
        #expect(box[address].isEmpty)
        #expect(bodies("codex/send").count == 1)
    }

    @Test func editedOriginalReplaysIntentAndTimestampWhenReceiptIsUnavailable() async throws {
        let model = try model()
        let box = model.sayBox
        let target = SayTarget.chat(item, quote: "excerpt")
        box.propose(target, "once", open: false, wait: false)
        #expect(await soon { box.words?.uncertain == true })
        let lost = try #require(box.words)
        #expect(box.edit(lost))
        let address = try #require(box.address(target))
        await time.advance(200)
        model.desk.take(DeskFrame(name: "snapshot", data: jsonValue(DeskComputer.picture([DeskComputer.rec("done", 2)], seq: 2))), pc)
        computer.answers { route, body in
            if route.hasSuffix("/codex/receipt") { throw DeskComputer.Cut() }
            return DeskComputer.yes(#","request_id":"\#(body["request_id"].string())","accepted":true"#)
        }
        #expect(box.sendDraft(address, to: target))
        #expect(await soon { box.sent?.id == lost.id })
        let posts = bodies("codex/send")
        #expect(posts.count == 2 && posts.first == posts.last)
    }

    @Test(arguments: [false, true])
    func handReplaysFrozenParentAndQuote(edit: Bool) async throws {
        let model = try model(DeskComputer.rec("done", 1, #","cwd":"old""#))
        let box = model.sayBox
        let target = SayTarget.hand(item, to: "claude", quote: "")
        computer.answers { route, _ in
            if route == "said" { return DeskComputer.yes(#","text":"first answer""#) }
            throw DeskComputer.Cut()
        }
        box.propose(target, "review", open: false, wait: false)
        #expect(await soon { box.words?.uncertain == true })
        let lost = try #require(box.words)
        let next = DeskComputer.rec("done", 2, #","cwd":"new","latest":"new answer""#)
        model.desk.take(DeskFrame(name: "snapshot", data: jsonValue(DeskComputer.picture([next], seq: 2))), pc)
        computer.answers { route, _ in
            if route == "said" { return DeskComputer.yes(#","text":"new answer""#) }
            return DeskComputer.yes(#","id":"child","app":"claude","repeated":true"#)
        }
        if edit {
            #expect(box.edit(lost))
            let address = try #require(box.address(target))
            #expect(box.sendDraft(address, to: target))
        } else {
            box.retry()
        }
        #expect(await soon { box.sent?.id == lost.id })
        let posts = bodies("console/sidechat/create")
        #expect(posts.count == 2 && posts.first == posts.last)
        #expect(posts.first?["quote"].string() == "first answer" && bodies("desk/said").count == 1)
        #expect(model.chats.filter { $0.id == "child" && $0.parent == "a" }.count == 1)
    }

    @Test func answersOnlyWhileTheCardIsHere() async throws {
        let model = try model(DeskComputer.asking)
        let words = SayBox.Words(id: id, target: .answer(item, qid: "codex:a:q"), text: "yes")
        #expect(await model.deliver(words) == nil)
        let body = try #require(bodies("desk/answer").first)
        #expect(body["key"].string() == item.key && body["qid"].string() == "codex:a:q")
        #expect(body["pending_id"].string() == "p1" && body["text"].string() == "yes")
        #expect(await model.deliver(words) != nil)
        #expect(bodies("desk/answer").count == 1 && model.chat == nil)
    }

    @Test func newJobAndItsFolder() async throws {
        let model = try model()
        defer { model.groupingDefaults.removePersistentDomain(forName: suite) }
        computer.answers { _, _ in DeskComputer.yes(#","state":"creating""#) }
        let target = SayTarget.fresh(app: "claude", folder: "samples/notes", projectless: false)
        #expect(await model.deliver(SayBox.Words(id: id, target: target, text: "start")) == nil)
        #expect(model.home.going.last?.job?.label == "notes")
        await model.jobs.settle()
        let body = try #require(bodies("chat/new").first)
        #expect(body["request_id"].string() == id && body["text"].string() == "start")
        #expect(body["app"].string() == "claude" && body["folder"].string() == "samples/notes")
        #expect(body["attachments"] == [] && body["references"] == [])
        #expect(!body.has("settings") && !body.has("permission") && model.chat == nil)
        #expect(model.freshTarget() == target && model.freshApps.first == "claude")
        for n in 1...7 { model.rememberFresh(app: "claude", folder: "samples/\(n)", projectless: false) }
        model.rememberFresh(app: "claude", folder: "samples/4", projectless: false)
        #expect(model.freshFolders("claude").map { $0.name } == ["4", "7", "6", "5", "3", "2"])
        let missing = SayTarget.fresh(app: "deepseek", folder: "", projectless: false)
        #expect(await model.deliver(SayBox.Words(id: "missing", target: missing, text: "wait")) != nil)
        #expect(bodies("chat/new").count == 1)
    }

    @Test func handKeepsTheParentClosed() async throws {
        computer.answers { route, _ in
            if route == "said" { return DeskComputer.yes(#","text":"Full answer""#) }
            return DeskComputer.yes(#","id":"child","app":"claude""#)
        }
        let model = try model(DeskComputer.rec("done", 1, #","cwd":"samples","latest":"short""#))
        let words = SayBox.Words(id: id, target: .hand(item, to: "claude", quote: ""), text: "review")
        #expect(await model.deliver(words) == nil)
        #expect(bodies("desk/said").first?["key"].string() == item.key)
        let body = try #require(bodies("console/sidechat/create").first)
        #expect(body["parent"]["id"].string() == "a" && body["parent"]["cwd"].string() == "samples")
        #expect(body["app"].string() == "claude" && body["request_id"].string() == id)
        #expect(body["quote"].string() == "Full answer" && body["text"].string() == "review")
        #expect(model.chats.contains { $0.id == "child" && $0.parent == "a" })
        #expect(model.screen == .chats && model.chat == nil)
    }

    @Test func switchKeepsWordsOnTheOldComputer() async throws {
        let model = try model()
        await store.setDraft(key, "half")
        model.sayBox.propose(.chat(item, quote: ""), "more", open: false)
        model.device = nil
        model.live()
        await time.advance(3_000)
        // Advancing the fake send clock doesn't drain the independent LocalStore write.
        // Wait for that write, then check the exact stored content and absence of a send.
        let deadline = ContinuousClock.now + .seconds(2)
        while await store.draft(key) == "half", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await store.draft(key) == "half\n\nmore")
        #expect(bodies("codex/send").isEmpty && model.drafts.isEmpty)
    }

    @Test func backgroundAndUnknownReceipt() async throws {
        let model = try model(DeskComputer.rec("idle"))
        model.sayBox.propose(.chat(item, quote: ""), "go", open: false)
        model.setForeground(false)
        #expect(await soon {
            if case .failed = model.sayBox.words?.stage { return true }
            return false
        })
        let request = try #require(model.sayBox.words?.id)
        #expect(isValidSideChatRequestID(request))
        #expect(bodies("codex/send").first?["intent"].string() == "auto")
        computer.answers { _, _ in DeskComputer.yes(#","request_id":"\#(request)","accepted":true"#) }
        model.sayBox.retry()
        #expect(await soon { model.sayBox.sent?.id == request })
        let records = await store.submissions(key)
        #expect(records.map(\.request) == [request])
        #expect(bodies("codex/send").map { $0["request_id"].string() } == [request, request])
    }

    @Test func newDraftKeepsTheExistingWorkspace() async throws {
        let model = try model()
        let start = ChatKey(scope: key.scope, device: pc, app: "claude", chat: "@new")
        let saved: JSONValue = ["first_message": "before", "folder": "samples"]
        await store.setDetail(scope: start.scope, device: pc, app: start.app, chat: start.chat, kind: "workspace", value: jsonText(saved))
        model.sayBox.propose(.hand(item, to: "claude", quote: ""), "after", open: false)
        model.device = nil
        model.live()
        #expect(await soon { model.workspace.cache[start] != nil })
        await model.workspace.writing?.value
        let raw = await store.detail(scope: start.scope, device: pc, app: start.app, chat: start.chat, kind: "workspace")
        let restored = jsonValue(raw ?? "")
        #expect(restored["first_message"].string() == "before\n\nafter" && restored["folder"].string() == "samples")
        #expect(bodies("console/sidechat/create").isEmpty)
    }

    @Test func anotherSendWaitsForItsTurn() async throws {
        let model = try model()
        model.conversation.inFlight.insert(key)
        let words = SayBox.Words(id: id, target: .chat(item, quote: ""), text: "next")
        let waiting = Task { await model.deliver(words) }
        #expect(await soon { time.wakes(in: 100) })
        await time.advance(100)
        #expect(bodies("codex/send").isEmpty)
        model.conversation.inFlight.remove(key)
        computer.answers { _, body in DeskComputer.yes(#","request_id":"\#(body["request_id"].string())","accepted":true"#) }
        await time.advance(100)
        let problem = await waiting.value
        #expect(problem == nil && bodies("codex/send").count == 1)
    }

    @Test func hideUndoAndRefusal() async throws {
        let model = try model(DeskComputer.rec("done"))
        let row = try #require(model.home.things.first?.row)
        model.putAway(row)
        #expect(model.home.things.isEmpty && model.justPutAway?.id == row.id)
        #expect(await soon { bodies("desk/hide").count == 1 })
        model.putBack()
        #expect(await soon { bodies("desk/hide").count == 2 })
        #expect(bodies("desk/hide").map { $0["on"].bool() } == [true, false])
        #expect(model.home.things.count == 1 && model.justPutAway == nil)
        computer.answers { _, _ in DeskComputer.no(400, "No") }
        model.putAway(row)
        #expect(await soon { model.notice != nil })
        #expect(model.home.things.count == 1 && model.justPutAway == nil)
    }

    @Test func takingAFailureDismissesItsCopy() async throws {
        computer.answers { _, _ in .json(#"{"not_submitted":true,"error":"refused"}"#, status: 400) }
        let model = try model()
        model.sayBox.propose(.chat(item, quote: ""), "try", open: false, wait: false)
        #expect(await soon {
            if case .failed = model.sayBox.words?.stage { return true }
            return false
        })
        let taken = try #require(model.sayBox.take())
        await calm()
        let saved = await store.submissions(key)
        #expect(saved.first?.request == taken.id && saved.first?.label == removedLabel)
    }

    @Test func aDisplacedFailureLeavesOneCopy() async throws {
        computer.answers { _, _ in .json(#"{"not_submitted":true,"error":"refused"}"#, status: 400) }
        let model = try model()
        let target = SayTarget.chat(item, quote: "")
        model.sayBox.propose(target, "try", open: false, wait: false)
        #expect(await soon {
            if case .failed = model.sayBox.words?.stage { return true }
            return false
        })
        let request = try #require(model.sayBox.words?.id)
        model.sayBox.propose(target, "next", open: false, wait: true)
        #expect(await soon { model.drafts[item.key] == "try" })
        await calm()
        #expect(await store.draft(key) == "try")
        let saved = await store.submissions(key)
        #expect(saved.count == 1 && saved.first?.request == request && saved.first?.label == removedLabel)
        #expect(model.sayBox.words?.text == "next" && model.sayBox.words?.stage == .counting)
    }

    @Test func anUncertainOneStaysWhereItIs() async throws {
        computer.answers { _, _ in DeskComputer.yes() }
        let model = try model()
        let target = SayTarget.chat(item, quote: "")
        model.sayBox.propose(target, "try", open: false, wait: false)
        #expect(await soon {
            if case .failed = model.sayBox.words?.stage { return true }
            return false
        })
        let request = try #require(model.sayBox.words?.id)
        let before = await store.submissions(key)
        #expect(before.first?.request == request && before.first?.label == unknownReceiptLabel)
        model.sayBox.propose(target, "next", open: false, wait: true)
        await calm()
        #expect(await store.draft(key) == "")
        #expect(model.drafts[item.key] == nil)
        let after = await store.submissions(key)
        #expect(after == before)
        #expect(model.sayBox.words?.text == "next" && model.sayBox.words?.stage == .counting)
    }

    @Test func takingBackTwiceKeepsTheSecondFourSeconds() async throws {
        let model = try model(DeskComputer.rec("done"))
        let row = try #require(model.home.things.first?.row)
        model.putAway(row)
        await time.advance(2_000)
        model.putBack()
        #expect(model.justPutAway == nil)
        model.putAway(row)
        await time.advance(2_500)
        #expect(model.justPutAway == row)
        await time.advance(1_500)
        #expect(model.justPutAway == nil)
    }
}
