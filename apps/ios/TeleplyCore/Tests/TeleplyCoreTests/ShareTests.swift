import Foundation
import Synchronization
import Testing
import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// Waits a moment instead of a while.
private struct BriskPacer: Pacer {
    func wait(_ duration: Duration) async throws { try await Task.sleep(for: .milliseconds(5)) }
}

/// The page in the share sheet, from what the app leaves for it to what the app finds afterwards.
@MainActor
struct ShareTests {
    private let place = temporaryFolder()
    private let store = LocalStore(folder: temporaryFolder())
    private let vault = MemoryCookieVault()
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private let world = DemoWorld()

    private var folder: ShareFolder { ShareFolder(container: place) }
    private var inbox: MediaInbox { get throws { try MediaInbox(container: place) } }

    private func phone(_ transport: (any RelayTransport)? = nil) async -> AppModel {
        var services = AppServices(store: store, vault: vault, transport: transport ?? DemoTransport(world: world),
                                   demo: { DemoTransport() }, pacer: IdlePacer(), newScope: { "scope-1" })
        services.share = folder
        let model = AppModel(services: services, groupingDefaults: defaults)
        await AppModelTests().signedInOnA(model)
        await model.workspace.read?.value
        return model
    }

    /// The page after the app was left, with [names] handed over.
    private func page(_ names: [String] = ["新录音 12.m4a", "会议.m4a"], _ transport: (any RelayTransport)? = nil,
                      patience: Duration = .seconds(20)) async throws -> ShareModel {
        try vault.write(ServiceOrigin.default.key, SessionCookie(value: "signed-in", expires: nil))
        let transport = transport ?? DemoTransport(world: world)
        let share = ShareModel(container: place, vault: vault, pacer: BriskPacer(), patience: patience, grace: .milliseconds(50)) { _ in transport }
        share.begin()
        try hand(names, to: share)
        return share
    }

    private func hand(_ names: [String], to share: ShareModel) throws {
        let (inbox, batch) = try #require(share.expect(names))
        for (id, name) in names.enumerated() {
            let source = place.appendingPathComponent("other-\(id)-" + UUID().uuidString)
            try Data(name.utf8).write(to: source)
            share.arrived(id, try inbox.copy(source, name: name, to: batch, at: id))
        }
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(done(), Comment(rawValue: what))
    }

    private func ready(_ share: ShareModel) async throws {
        try await until("all is up") { !share.items.isEmpty && share.items.allSatisfy { share.state($0) == .ready } }
    }

    @Test func theAppLeavesWhereItStood() async throws {
        let model = await phone()
        model.workspace.chooseFolder("D:\\work\\one", projectless: false)
        model.workspace.edit("first_message", "nobody else reads this")
        model.workspace.edit("new_model", "gpt-test")
        model.workspace.edit("new_mode", "plan")
        model.workspace.edit("new_permission", "full")
        model.workspace.edit("permission_confirmed", true)
        await model.leaveDesk()
        let desk = try #require(folder.desk())
        #expect(desk.origin == ServiceOrigin.default.header && desk.scope == model.scope && desk.device == model.device?.id)
        #expect(desk.app == model.app && desk.apps.contains(desk.app) && desk.apps.allSatisfy(model.sideChatApps.contains))
        let draft = try #require(desk.sides[desk.app]).draft
        #expect(draft["folder"].string() == "D:\\work\\one" && draft["new_model"].string() == "gpt-test")
        #expect(!draft.has("first_message") && !draft.has("new_mode") && !draft.has("new_permission") && !draft.has("permission_confirmed"))
        #expect(desk.catalog.agents == model.catalog.agents)
        #expect(!String(decoding: try JSONEncoder().encode(desk), as: UTF8.self).contains("nobody else"))
        // Signed out, nothing of it stays.
        model.logout()
        await model.settle()
        #expect(folder.desk() == nil)
    }

    @Test func recordingsAndWordsBecomeOneConversation() async throws {
        let model = await phone()
        model.workspace.chooseFolder("D:/fixture", projectless: false)
        await model.leaveDesk()
        let share = try await page(["新录音 12.m4a", "会议.m4a", "不要的.m4a"])
        try await ready(share)
        #expect(share.barrier == nil && share.app == model.app)
        share.remove(2)
        #expect(share.items.map(\.name) == ["新录音 12.m4a", "会议.m4a"])
        share.write("  写个纪要 ")
        #expect(share.canSend)
        share.send()
        #expect(share.stage == .sending && !share.canSend)
        await share.working?.value
        #expect(share.stage == .sent && share.said == nil)
        // What was sent stays on the page until it goes.
        #expect(share.words == "  写个纪要 " && share.items.allSatisfy { share.state($0) == .ready })
        #expect(try inbox.next() == nil)
        let sent = try #require(folder.jobs().first)
        #expect(folder.jobs().count == 1 && sent.scope == model.scope && sent.device == model.device?.id)
        #expect(sent.job.text == "写个纪要" && sent.job.folder == "D:/fixture")
        #expect(sent.job.body["references"].array.map { $0["name"].string() } == ["新录音 12.m4a", "会议.m4a"])

        // In front again, the app looks after it, and begins the next one there too.
        model.setForeground(false)
        model.setForeground(true)
        await model.adopting?.value
        #expect(folder.jobs().isEmpty)
        #expect(model.jobs.current(sent.job.request) != nil || sent.job.accepted)
        #expect(model.freshFolders(sent.job.app).first?.path == "D:/fixture")
    }

    @Test func whatIsStillOnItsWayIsWaitedFor() async throws {
        await phone().leaveDesk()
        // One selection to a page, and one without anything in it is none.
        let share = try await page(["a.m4a"])
        #expect(share.expect(["again.m4a"]) == nil)
        let bare = ShareModel(container: place, vault: vault) { _ in DemoTransport() }
        #expect(bare.expect([]) == nil && bare.said != nil && bare.items.isEmpty)

        let slow = ShareModel(container: place, vault: vault, pacer: BriskPacer(), grace: .milliseconds(50)) { _ in DemoTransport(world: world) }
        slow.begin()
        let (box, id) = try #require(slow.expect(["late.m4a"]))
        try await until("the draft is there") { slow.workspace.pane == "new" }
        slow.write("这段讲了什么")
        try await until("it may go") { slow.canSend }
        slow.send()
        try await Task.sleep(for: .milliseconds(150))
        #expect(slow.stage == .sending)
        let source = place.appendingPathComponent("late")
        try Data("sound".utf8).write(to: source)
        slow.arrived(0, try box.copy(source, name: "late.m4a", to: id, at: 0))
        await slow.working?.value
        #expect(slow.stage == .sent)
        #expect(folder.jobs().first?.job.body["references"].array.count == 1)
    }

    @Test func aFailedUploadIsTriedAgain() async throws {
        await phone().leaveDesk()
        let transport = FirstMessageTransport(world: world)
        transport.answer("/api/files/upload") { turn in
            if turn < 3 { throw URLError(.networkConnectionLost) }
            return nil
        }
        let share = try await page(["a.m4a"], transport)
        try await ready(share)
        #expect(transport.times("/api/files/upload") == 3 && share.said == nil)

        let gone = FirstMessageTransport(world: world)
        gone.answer("/api/files/upload") { turn in
            if turn < 5 { throw URLError(.networkConnectionLost) }
            return nil
        }
        let other = try await page(["b.m4a"], gone)
        try await until("it gave up") { other.items[0].problem != nil }
        #expect(gone.times("/api/files/upload") == 3 && other.said != nil && other.canSend)
        // The button tries again too.
        other.write("听一下")
        other.send()
        await other.working?.value
        #expect(other.stage == .sent && gone.times("/api/files/upload") == 5)
    }

    @Test func anotherAssistantGetsWordsAndFiles() async throws {
        await phone().leaveDesk()
        let share = try await page(["a.m4a"])
        try await ready(share)
        let next = try #require(share.apps.first { $0 != share.app }), first = share.app
        share.write("整理一下")
        share.choose(next)
        #expect(share.app == next && share.words == "整理一下")
        try await ready(share)
        #expect(share.words == "整理一下" && share.workspace.key?.app == next && share.workspace.saved["uploads"].array.count == 1)
        share.choose(first)
        try await ready(share)
        #expect(share.words == "整理一下" && share.workspace.key?.app == first && share.workspace.saved["uploads"].array.count == 1)
    }

    @Test func aRefusalLeavesEverythingWhereItWas() async throws {
        await phone().leaveDesk()
        let transport = FirstMessageTransport(world: world)
        transport.answer("/api/chat/new") { turn in
            turn > 1 ? nil : RelayResponse.json(#"{"error":"Codex 没有打开","not_submitted":true}"#, status: 409)
        }
        let share = try await page(["a.m4a"], transport)
        try await ready(share)
        share.write("写个纪要")
        share.send()
        await share.working?.value
        #expect(share.stage == .open && share.said == "Codex 没有打开" && share.words == "写个纪要" && folder.jobs().isEmpty)
        #expect(share.items.allSatisfy { share.state($0) == .ready } && share.canSend)
        let number = share.workspace.saved["new_id"].string(), ups = transport.times("/api/files/upload")
        #expect(!number.isEmpty)
        // Until it has gone through the app has them too.
        #expect(try inbox.next()?.words == "写个纪要")
        share.send()
        await share.working?.value
        // The number was still free, so nothing went up a second time.
        #expect(share.stage == .sent && folder.jobs().first?.job.request == number && transport.times("/api/files/upload") == ups)
    }

    @Test func aNumberThatIsUsedUpIsReplaced() async throws {
        await phone().leaveDesk()
        let transport = FirstMessageTransport(world: world)
        let numbers = Mutex(0)
        transport.answer("/api/chat/new/draft") { _ in
            let next = numbers.withLock { count in
                count += 1
                return count
            }
            return RelayResponse.json("{\"request_id\":\"" + String(repeating: String(next), count: 32) + "\"}")
        }
        transport.answer("/api/chat/new") { turn in
            turn > 1 ? nil : RelayResponse.json("{\"request_id\":\"" + String(repeating: "1", count: 32) + "\",\"state\":\"failed\",\"message\":\"没建成\"}")
        }
        transport.answer("/api/chat/new/state") { _ in nil }
        let share = try await page(["a.m4a"], transport)
        try await ready(share)
        share.write("写个纪要")
        share.send()
        await share.working?.value
        #expect(share.stage == .open && share.said == "没建成" && share.words == "写个纪要" && share.items.count == 1)
        try await ready(share)
        #expect(share.workspace.saved["new_id"].string() == String(repeating: "2", count: 32))
        #expect(transport.times("/api/files/upload") == 0 || transport.times("/api/files/upload") == 2)
        share.send()
        await share.working?.value
        #expect(share.stage == .sent && folder.jobs().first?.job.request == String(repeating: "2", count: 32))
    }

    @Test func noAnswerIsLeftToTheApp() async throws {
        await phone().leaveDesk()
        let transport = FirstMessageTransport(world: world)
        transport.answer("/api/chat/new") { _ in throw URLError(.networkConnectionLost) }
        transport.answer("/api/chat/new/state") { _ in throw URLError(.networkConnectionLost) }
        let share = try await page(["a.m4a"], transport, patience: .milliseconds(400))
        try await ready(share)
        share.send()
        await share.working?.value
        #expect(share.stage == .unsure && folder.jobs().count == 1)
        #expect(try inbox.next() == nil)
    }

    @Test func whereNobodyIsSignedInTheFilesAreKept() async throws {
        let share = ShareModel(container: place, vault: vault) { _ in DemoTransport() }
        share.begin()
        #expect(share.barrier == .unknown)
        try hand(["a.m4a", "b.m4a"], to: share)
        #expect(!share.canSend && share.items.allSatisfy { share.state($0) == .ready })
        share.keep()
        await share.working?.value
        #expect(share.stage == .kept)
        #expect(try inbox.next()?.files.map(\.lastPathComponent) == ["a.m4a", "b.m4a"])

        // The app was there meanwhile, but its sign-in is over.
        await phone().leaveDesk()
        try vault.write(ServiceOrigin.default.key, nil)
        let other = ShareModel(container: place, vault: vault) { _ in DemoTransport() }
        other.begin()
        #expect(other.barrier == .signedOut)
        try vault.write(ServiceOrigin.default.key, SessionCookie(value: "signed-in", expires: nil))
        other.resume()
        #expect(other.barrier == nil)
    }

    @Test func aSignInThatRunsOutOnTheWayKeepsTheFiles() async throws {
        await phone().leaveDesk()
        let transport = FirstMessageTransport(world: world)
        transport.answer("/api/files/upload") { _ in RelayResponse.json("{}", status: 401) }
        let share = try await page(["a.m4a"], transport)
        try await until("it is noticed") { share.barrier == .signedOut }
        #expect(share.stage == .open && !share.canSend && share.items.count == 1)
        share.keep()
        await share.working?.value
        #expect(share.stage == .kept)
        #expect(try inbox.next()?.files.count == 1)
    }

    @Test func puttingItAwayLeavesNothing() async throws {
        await phone().leaveDesk()
        let share = try await page()
        try await ready(share)
        share.write("还是算了")
        share.cancel()
        #expect(try inbox.next() == nil)
        #expect(folder.jobs().isEmpty)
    }

    @Test func whatCannotComeAlongSaysSo() async throws {
        await phone().leaveDesk()
        let share = ShareModel(container: place, vault: vault, pacer: BriskPacer(), grace: .milliseconds(50)) { _ in DemoTransport(world: world) }
        try vault.write(ServiceOrigin.default.key, SessionCookie(value: "signed-in", expires: nil))
        share.begin()
        _ = try #require(share.expect((0..<23).map { "\($0).m4a" }))
        #expect(share.items.count == 20 && share.said != nil)
        for id in 1..<20 { share.remove(id) }
        share.lost(0, MediaInbox.Failure.tooLarge)
        try await until("the draft is there") { share.workspace.pane == "new" }
        share.write("听一下")
        #expect(share.state(share.items[0]) == .failed && !share.canSend)
        share.remove(0)
        #expect(share.said == nil)
        try await until("words alone may go") { share.canSend }
    }
}
