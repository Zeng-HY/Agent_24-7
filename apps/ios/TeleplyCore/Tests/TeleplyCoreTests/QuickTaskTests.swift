import Foundation
import Testing
import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

@MainActor
struct QuickTaskTests {
    private func phone(_ transport: any RelayTransport) async -> AppModel {
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                  transport: transport, demo: { DemoTransport() }, pacer: IdlePacer(),
                                                  newScope: { "quick" }),
                             groupingDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        await AppModelTests().signedInOnA(model)
        return model
    }

    @Test func quickFiltersLeaveTheMainListAlone() async throws {
        let model = await phone(PagedListTransport(rows: [
            .init(id: "a", status: "running", updated: 9),
            .init(id: "b", status: "waiting", updated: 8),
            .init(id: "c", status: "idle", updated: 7)
        ]))
        let original = model.chats
        let pending = try await model.quickTasks(action: "pending")
        #expect(pending.items.map(\.id) == ["b"])
        let direct = await model.quickDestination(action: "pending", first: pending)
        #expect(direct?.id == "b")
        let running = try await model.quickTasks(action: "running")
        #expect(running.items.map(\.id) == ["a"])
        let manual = await model.quickDestination(action: "running", first: running)
        #expect(manual == nil)
        #expect(model.chats == original)
        #expect(model.listStatus == "all")
    }

    @Test func hiddenRowsAndPartialPagesCannotTriggerADirectOpen() async throws {
        let model = await phone(PagedListTransport("abc", status: "waiting"))
        model.hidden.insert("codex:a")
        let page = try await model.quickTasks(action: "pending")
        #expect(page.items.map(\.id) == ["b"])
        let direct = await model.quickDestination(action: "pending", first: page)
        #expect(direct == nil)
        let more = try await model.quickTasks(action: "pending", cursor: page.cursor)
        #expect(more.items.map(\.id) == ["c"])
        let empty = try await model.quickTasks(action: "running")
        #expect(empty.items.isEmpty)
    }

    @Test func resumeRequiresTheExactRowEvenOutsideTheFirstPage() async throws {
        let model = await phone(PagedListTransport("ab"))
        let first = Page<Chat>(items: [], cursor: "older", hasMore: true)
        let absent = await model.quickDestination(action: "resume", first: first)
        #expect(absent == nil)
        var old = Chat(id: "b", title: "Old")
        old.app = "codex"
        model.rememberMainReading(old)
        let match = await model.quickDestination(action: "resume", first: first)
        #expect(match?.id == "b")
        old = Chat(id: "gone", title: "Deleted")
        old.app = "codex"
        model.rememberMainReading(old)
        let missing = await model.quickDestination(action: "resume", first: first)
        #expect(missing == nil)
    }

    @Test func theLastConversationOpensWithoutAskingFirst() async throws {
        let model = await phone(PagedListTransport("abc"))
        #expect(!model.resumeLast())
        var last = Chat(id: "b", title: "Last")
        last.app = "codex"
        model.open(last)
        await model.settle()
        #expect(model.lastMainRow == "codex:b" && model.screen == .reading)
        // Already there: it stays, and nothing is read again.
        let revision = model.scrollRevision
        #expect(model.resumeLast() && !model.busy && model.scrollRevision == revision)
        model.back()
        await model.settle()
        #expect(model.screen == .chats)
        #expect(model.resumeLast())
        await model.settle()
        #expect(model.screen == .reading && model.chat?.id == "b")
        model.back()
        await model.settle()
        // One this phone does not know has to be looked for, and one put away is not opened.
        var gone = Chat(id: "gone", title: "Gone")
        gone.app = "codex"
        model.rememberMainReading(gone)
        #expect(!model.resumeLast())
        model.rememberMainReading(last)
        model.hidden.insert("codex:b")
        #expect(!model.resumeLast() && model.screen == .chats)
    }

    /// The sample does as a real computer does, and saves nothing.
    @Test func theSampleKnowsItsLastConversationToo() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                  transport: DemoTransport(), demo: { DemoTransport() }, pacer: IdlePacer(),
                                                  newScope: { "sample" }),
                             groupingDefaults: defaults)
        model.openDemo()
        model.login(name: "x", password: "y")
        await model.settle()
        model.select(try #require(model.account?.devices.first))
        await model.settle()
        #expect(!model.resumeLast())
        let row = try #require(model.chats.first { $0.parent.isEmpty && $0.kind.isEmpty && !$0.group && $0.readable != false })
        model.open(row)
        await model.settle()
        #expect(model.screen == .reading)
        model.back()
        await model.settle()
        #expect(model.resumeLast())
        await model.settle()
        #expect(model.screen == .reading && model.chat?.id == row.id)
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("teleply.lastMain") })
    }

    @Test func onlyAnExplicitSuccessfulMainReadReplacesTheBookmark() async throws {
        let model = await phone(CutMessageTransport())
        var main = Chat(id: "read", title: "Main")
        main.app = "codex"
        model.open(main)
        await model.settle()
        #expect(model.lastMainRow == "codex:read")
        var newer = Chat(id: "background", title: "Newer")
        newer.app = "codex"
        newer.updated = 1000
        model.operation(.reading) { g in try await model.readChat(g, newer) }
        await model.settle()
        var child = newer
        child.parent = main.id
        model.open(child)
        await model.settle()
        let page = Page(items: [newer, main], cursor: nil, hasMore: false)
        let resume = await model.quickDestination(action: "resume", first: page)
        #expect(resume == main)
        let device = model.device
        model.device = Computer(id: "other", label: "Other", connectable: true)
        #expect(model.lastMainRow == nil)
        model.device = device
        let scope = model.scope
        model.scope = "other"
        #expect(model.lastMainRow == nil)
        model.scope = scope
        #expect(model.lastMainRow == "codex:read")
        main.readable = false
        let denied = await model.quickDestination(action: "resume", first: Page(items: [main], cursor: nil, hasMore: false))
        #expect(denied == nil)
        model.hidden.insert("codex:read")
        let archived = await model.quickDestination(action: "resume", first: page)
        #expect(archived == nil)
    }
}
