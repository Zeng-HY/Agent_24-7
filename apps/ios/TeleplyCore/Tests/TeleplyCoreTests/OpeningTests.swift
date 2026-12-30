import Foundation
import Observation
import Synchronization
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// The demo computer with its live stream; from [hold] on, the pages it is asked for wait at the gate.
private final class SlowPageTransport: RelayStreamingTransport {
    let demo = DemoTransport()
    let gate = HistoryGate()
    private let holding = Mutex(false)
    private let asked = Mutex<[String]>([])

    func hold() { holding.withLock { $0 = true } }

    /// How often the state of [chat] was read or its stream opened.
    func followed(_ chat: String) -> Int { asked.withLock { all in all.count { $0 == chat } } }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.url.path.hasSuffix("/api/chat"), holding.withLock({ $0 }) { await gate.wait() }
        if request.url.path.hasSuffix("/control"), let chat = queryValue(request, "id") { asked.withLock { $0.append(chat) } }
        return try await demo.send(request)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        if request.url.path.hasSuffix("/api/events"), let chat = queryValue(request, "id") { asked.withLock { $0.append(chat) } }
        return try await demo.stream(request)
    }
}

/// A conversation on its way to the screen, and a page that becomes one.
@MainActor
struct OpeningTests {
    /// SwiftUI draws the new page in the middle of the change of the draft's owner. What that page reads there is still the owner before,
    /// and only a later change makes it read again.
    @Test func whoReadsInTheMiddleOfTheChangeIsToldOnceMore() async throws {
        let model = makeSideBySideApp(transport: SlowPageTransport())
        await signInOnA(model)
        let first = try demoChat(model)
        let read = Mutex<[String?]>([])
        @Sendable func watch() {
            MainActor.assumeIsolated {
                withObservationTracking {
                    let chat = model.workspace.key?.chat
                    read.withLock { $0.append(chat) }
                } onChange: { if read.withLock({ $0.count }) < 9 { watch() } }
            }
        }
        watch()
        model.open(first)
        await model.settle()
        #expect(model.workspace.key?.chat == first.id && read.withLock { $0.last } == first.id)
    }

    private func until(_ done: () async -> Bool) async {
        for _ in 0..<500 where !(await done()) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Before, the box stayed the one before until the page was read: a second or two in which words went to the wrong place.
    @Test func theBoxIsTheNextOnesAtOnce() async throws {
        let transport = SlowPageTransport()
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        let first = try demoChat(model)
        let second = try #require(model.chats.first { $0.app == first.app && $0.id != first.id })
        model.open(first)
        await model.settle()
        await until { model.conversation.ready && transport.followed(first.id) > 0 }
        model.conversation.edit("for the first")

        transport.hold()
        model.open(second)
        await until { model.conversation.key?.chat == second.id }
        #expect(model.pageOpening && model.messages.isEmpty && model.conversation.draft.isEmpty)
        await until { model.conversation.ready }
        model.conversation.edit("for the second")
        // What the computer says as it happens would come before the page it belongs to.
        #expect(transport.followed(second.id) == 0 && !model.conversation.foreground)
        // Nothing goes out either; the words stay.
        model.conversation.send()
        #expect(!model.conversation.submitting && model.conversation.draft == "for the second")

        await transport.gate.release()
        await model.settle()
        #expect(!model.pageOpening && model.conversation.foreground)
        await until { transport.followed(second.id) > 0 }
        #expect(transport.followed(second.id) > 0 && model.conversation.draft == "for the second")
        model.open(first)
        await model.settle()
        await until { model.conversation.ready }
        #expect(model.conversation.key?.chat == first.id && model.conversation.draft == "for the first")
    }

    @Test func aReadThatIsGivenUpHoldsNothingBack() async throws {
        let transport = SlowPageTransport()
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        let first = try demoChat(model)
        let second = try #require(model.chats.first { $0.app == first.app && $0.id != first.id })
        transport.hold()
        model.open(first)
        await until { model.pageOpening }
        model.open(second)
        await until { model.conversation.key?.chat == second.id }
        #expect(model.pageOpening)
        await transport.gate.release()
        await model.settle()
        #expect(!model.pageOpening && model.chat?.id == second.id && model.conversation.key?.chat == second.id)
        await until { model.conversation.foreground }
        #expect(model.conversation.foreground)
    }

    /// A notification and the last time the app was used know only the number and the name.
    @Test func aConversationSaysWhoseItIs() async throws {
        let model = makeApp()
        await signInOnA(model)
        let app = model.app
        let id = try demoChat(model).id
        model.operation(.reading) { g in try await model.readChat(g, Chat(id: id, title: "对话")) }
        await model.settle()
        #expect(model.chat?.app == app && model.shownItem?.app == app)
    }

    // MARK: A page that becomes its conversation

    @Test func whoeverWritesOnTheFirstPageWritesOn() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "codex")
        model.workspace.edit("first_message", "写一个测试")
        model.workspace.create()
        await model.workspace.settle()
        await model.settle()
        await model.jobs.settle()
        await until { model.conversation.ready }
        let page = model.conversation.key
        #expect(isNewPage(page?.chat))
        model.conversation.edit(" half a word")
        let reset = model.conversation.draftReset
        await demo.look(model)
        await demo.look(model)
        let made = model.conversation.key
        #expect(made?.chat == "fixture-new-1" && model.grew(from: page, to: made))
        #expect(model.conversation.ready && model.conversation.draft == " half a word" && model.conversation.draftReset == reset)
        #expect(!model.grew(from: made, to: page) && !model.grew(from: page, to: nil))
    }

    @Test func theWordsChangeHandsAsTheyStand() async throws {
        let store = LocalStore(folder: temporaryFolder())
        let chat = ChatModel(pacer: IdlePacer(), store: store)
        let client = RelayClient(origin: .default, transport: RecordingTransport { _ in RelayResponse(status: 404) }, vault: MemoryCookieVault())
        let from = ChatKey(scope: "s", device: "d", app: "codex", chat: "new:1")
        let to = ChatKey(scope: "s", device: "d", app: "codex", chat: "made")
        func bind(_ key: ChatKey) { chat.bind(key, client: client, clientGeneration: 1, active: false, synthetic: false) { _, _ in } }
        bind(from)
        await chat.settle()
        chat.edit(" one word\n")
        let reset = chat.draftReset
        await chat.moveDraft(from: from, to: to)
        bind(to)
        // Nothing to wait for, nothing put into the field anew: the cursor and a half written word stay.
        #expect(chat.ready && chat.draft == " one word\n" && chat.draftReset == reset)
        chat.edit(" one word\nand more")
        await chat.settle()
        #expect(chat.draft == " one word\nand more" && chat.draftReset == reset)
        await chat.flushDraft()
        #expect(await store.draft(to) == " one word\nand more")
        #expect(await store.draft(from).isEmpty)

        // Words that stood there already come first.
        let other = ChatKey(scope: "s", device: "d", app: "codex", chat: "other")
        await store.setDraft(other, "already there  \n")
        await chat.moveDraft(from: to, to: other)
        bind(other)
        #expect(chat.ready && chat.draft == "already there\none word\nand more")
        await chat.flushDraft()
        #expect(await store.draft(other) == "already there\none word\nand more")
        // Nothing written: what the next page finds is what the phone keeps for it.
        let empty = ChatKey(scope: "s", device: "d", app: "codex", chat: "new:2")
        bind(empty)
        await chat.settle()
        await chat.moveDraft(from: empty, to: other)
        bind(other)
        #expect(chat.draft == "already there\none word\nand more")
    }

    // MARK: A first message in the panel and on its page

    private func signedIn(_ transport: FirstMessageTransport) async -> AppModel {
        let model = makeSideBySideApp(transport: transport)
        await signInOnA(model)
        await model.workspace.read?.value
        return model
    }

    /// The computer does not answer: the panel can be shut, and what comes later does not send anything.
    @Test func thePanelCanBeShutWhileTheComputerIsAsked() async throws {
        let transport = FirstMessageTransport()
        let gate = HistoryGate()
        transport.answer("/api/chat/new/draft") { _ in
            await gate.wait()
            return nil
        }
        let model = await signedIn(transport)
        let work = model.workspace
        model.startNew(app: "codex")
        await model.applying?.value
        work.chooseFolder("", projectless: true)
        work.edit("first_message", "keep me")
        work.create()
        #expect(work.busy)
        work.close()
        #expect(!work.busy && work.pane == nil)
        await gate.release()
        await work.settle()
        #expect(model.jobs.jobs.isEmpty && work.saved["first_message"] == "keep me" && work.error == nil && !work.busy)
        work.panel("new")
        work.create()
        await work.settle()
        #expect(model.jobs.jobs.map(\.text) == ["keep me"])
    }

    /// The panel goes to another assistant from one frame to the next: what this phone kept of it was read before.
    @Test func anotherAssistantStandsInThePanelAtOnce() async throws {
        let model = await signedIn(FirstMessageTransport())
        let work = model.workspace, first = model.app
        let other = try #require(model.sideChatApps.first { $0 != first })
        let key = ChatKey(scope: model.scope, device: DemoData.computerA, app: other, chat: "@new")
        func keep(_ kind: String, _ value: JSONValue) async {
            await model.services.store.setDetail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: kind, value: jsonText(value))
        }
        let lists: JSONValue = ["folders": ["items": [["path": "D:/kept", "name": "kept"]]]]
        await keep("workspace", ["folder": "D:/kept", "uploads": [["local": "a", "status": "uploading"]]])
        await keep("new_lists", lists)
        model.startNew()
        await model.applying?.value
        #expect(work.pane == "new" && work.key?.app == first)
        work.edit("first_message", "take me along")
        work.readAhead(model.sideChatApps)
        await work.ahead?.value
        model.switchNewSource(to: other)
        // Nothing has been waited for.
        #expect(work.key == key && work.ready && work.pane == "new" && model.pendingNew == nil)
        #expect(work.saved["first_message"] == "take me along" && work.saved["folder"] == "D:/kept" && work.newData == lists)
        // The app was stopped in the middle of that one.
        #expect(work.saved["uploads"][0]["status"] == "failed")
        work.edit("uploads", [])
        model.switchNewSource(to: first)
        #expect(work.key?.app == first && work.ready && work.pane == "new" && work.saved["first_message"] == "take me along")
        #expect(work.cache[key]?["first_message"] == "")
        await work.settle()
    }

    /// Words that reach a draft while it is read ahead stay in it.
    @Test func whatIsReadAheadTakesNothingBack() async throws {
        let model = await signedIn(FirstMessageTransport())
        let work = model.workspace, first = model.app
        for app in model.sideChatApps where app != first {
            let key = ChatKey(scope: model.scope, device: DemoData.computerA, app: app, chat: "@new")
            work.readAhead([app])
            await model.keepNew("spoken", key: key)
            await work.ahead?.value
            #expect(work.cache[key]?["first_message"] == "spoken")
            work.readAhead([app])
            await work.ahead?.value
            #expect(work.cache[key]?["first_message"] == "spoken")
            let written = await model.services.store.detail(scope: key.scope, device: key.device, app: app, chat: "@new", kind: "workspace")
            #expect(written.map(jsonValue)?["first_message"] == "spoken")
        }
    }

    @Test func sendingAgainDoesNotWaitForALook() async throws {
        let transport = FirstMessageTransport()
        let gate = HistoryGate()
        transport.answer("/api/chat/new/state") { _ in
            await gate.wait()
            return .json(#"{"state":"unconfirmed"}"#)
        }
        let model = await signedIn(transport)
        let id = "0123456789abcdef0123456789abcdef"
        let job = NewJob(request: id, app: "codex", folder: "", projectless: true, label: "", text: "again",
                         body: ["request_id": .string(id), "app": "codex", "folder": "", "projectless": true, "text": "again"],
                         pending: ["state": "unconfirmed", "can_submit": true], created: Int64(Date().timeIntervalSince1970 * 1000))
        model.jobs.put(job)
        model.jobs.check(job)
        await until { transport.times("/api/chat/new/state") == 1 }
        #expect(model.jobs.checking == [id])
        model.sendJobAgain(job)
        #expect(model.jobs.checking.isEmpty && model.jobs.sending == [id] && model.jobs.current(id)?.state == "creating")
        await until { model.jobs.sending.isEmpty }
        let state = model.jobs.current(id)?.state
        #expect(state != nil && state != "unconfirmed")
        // The answer to the look that was given up changes nothing any more.
        let checking = model.jobs.checking
        await gate.release()
        try await Task.sleep(for: .milliseconds(100))
        #expect(checking == [id] && model.jobs.jobs.count == 1)
    }

    @Test func aMessageDoesNotGoBackOverAnotherOne() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "codex")
        model.workspace.edit("first_message", "fail")
        model.workspace.create()
        await model.workspace.settle()
        await model.jobs.settle()
        await model.settle()
        let job = try #require(model.jobs.jobs.first)
        model.back()
        await model.settle()
        await model.workspace.settle()
        model.workspace.edit("first_message", "another one")
        model.openJob(job)
        await model.settle()
        #expect(!(await model.restoreJob(job)))
        #expect(model.chat?.id == job.preview && model.screen == .reading && model.pendingNew == nil && model.notice != nil)
        #expect(model.jobs.current(job.request) != nil)
        // Spaces alone are no message.
        model.back()
        await model.settle()
        await model.workspace.settle()
        model.workspace.edit("first_message", " \n")
        #expect(await model.restoreJob(job))
        await model.settle()
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.workspace.saved["first_message"] == "fail" && model.jobs.jobs.isEmpty)
    }
}
