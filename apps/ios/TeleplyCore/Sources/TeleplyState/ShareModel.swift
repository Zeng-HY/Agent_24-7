import Foundation
import Observation
import TeleplyModel

/// Reads one file after the other: several large pictures at once take more memory than such a page gets.
private actor ShareReader {
    func copy(_ file: URL) throws -> AttachmentCopy { try AttachmentCopy.localFile(file, shrink: true) }
}

/// The page in the system's share sheet: a new conversation about the files another app hands over, begun the way the panel does it.
/// It begins with what the app left (ShareDesk) and works with the panel's own draft (WorkspaceModel), which here lives as long as
/// the page. Until the computer has the message, files and words also lie where the app finds them.
@Observable
public final class ShareModel {
    /// Why nothing can go out from here. The files can still be left for the app.
    public enum Barrier: Sendable {
        /// The app was never opened, or not since it learned this.
        case unknown
        case signedOut
    }

    public enum Stage: Sendable {
        case open
        /// The rest of the files goes up, then the message goes out.
        case sending
        case sent
        /// No answer came. The app looks after it.
        case unsure
        case keeping
        case kept
    }

    public struct Item: Identifiable, Sendable, Equatable {
        public let id: Int
        public internal(set) var name: String
        /// Its copy in the shared folder; nil while the other app still brings it.
        public internal(set) var file: URL?
        /// The draft's row for it, once it goes up.
        var row: String?
        /// Why it does not go along, in a few words.
        public internal(set) var problem: String?
        /// The same in a sentence that names it: its tile may be out of sight.
        var reason: String?
        /// Trying again would not help: it has to be taken out.
        var stuck = false
        /// A picture's small copy while nothing of it is on its way up: its tile keeps its face.
        var face: URL?
        /// What its tile said when the page was closed. The page fades as it stands.
        var last: ItemState?
    }

    public enum ItemState: Sendable { case going, ready, failed }

    public let workspace: WorkspaceModel
    public private(set) var desk: ShareDesk?
    public private(set) var barrier: Barrier?
    public private(set) var stage = Stage.open
    public private(set) var items: [Item] = []
    public private(set) var app = ""
    /// What is wrong, in one sentence.
    public var said: String? { items.first { $0.reason != nil }?.reason ?? note }
    /// What is wrong with the whole of it.
    private var note: String?

    @ObservationIgnored let jobs: NewChatJobs
    @ObservationIgnored private let inbox: MediaInbox?
    @ObservationIgnored private let folder: ShareFolder?
    @ObservationIgnored private let vault: any CookieVault
    @ObservationIgnored private let transport: (ShareDesk) -> any RelayTransport
    @ObservationIgnored private let pacer: any Pacer
    /// How long an answer is waited for, and how long the word that the conversation stands.
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let grace: Duration
    /// How long the other app may bring nothing at all before that is said.
    @ObservationIgnored private let quiet: Duration
    @ObservationIgnored private var client: RelayClient?
    @ObservationIgnored private var batch: String?
    /// Goes up with every other assistant: what still runs for the one before counts no longer.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var lifts: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var entering: Task<Void, Never>?
    @ObservationIgnored private let reader = ShareReader()
    /// Sending or 存到遥应, from the tap to its end.
    @ObservationIgnored public private(set) var working: Task<Void, Never>?
    /// The words as they were at that tap.
    @ObservationIgnored private var outgoing = ""
    /// While it sends, the app leaves the files alone (MediaInbox.hold).
    @ObservationIgnored private var beating: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// The message is with the computer, and the app will look after it.
    @ObservationIgnored private var posted = false
    @ObservationIgnored private var made: NewJob?
    /// The draft the message was made of.
    @ObservationIgnored private var before: JSONValue = [:]
    /// Words on their way from one assistant's draft to another's.
    private var carried = ""

    /// [container]: the folder both can reach.
    public init(container: URL?, vault: any CookieVault, pacer: any Pacer = RealPacer(), patience: Duration = .seconds(25),
                grace: Duration = .seconds(3), quiet: Duration = .seconds(30), transport: @escaping (ShareDesk) -> any RelayTransport) {
        inbox = container.flatMap { try? MediaInbox(container: $0) }
        folder = container.map(ShareFolder.init)
        self.vault = vault
        self.pacer = pacer
        self.patience = patience
        self.grace = grace
        self.quiet = quiet
        self.transport = transport
        workspace = WorkspaceModel()
        jobs = NewChatJobs(pacer: pacer)
        workspace.created = { [weak self] job in self?.took(job) }
    }

    // MARK: Where it begins

    /// Reads what the app left. Again after somebody went there to sign in.
    public func begin() {
        guard desk == nil || barrier != nil, stage == .open else { return }
        guard let next = folder?.desk(), let origin = try? ServiceOrigin(next.origin), let first = next.apps.first else {
            barrier = .unknown
            return
        }
        let client = RelayClient(origin: origin, transport: transport(next), vault: vault)
        guard next.demo || client.sessionCookie()?.header(at: Date()) != nil else {
            barrier = .signedOut
            return
        }
        desk = next
        self.client = client
        barrier = nil
        note = nil
        let catalog = next.catalog
        AgentCatalogSnapshot.current = catalog
        workspace.catalog = catalog
        jobs.catalog = catalog
        jobs.bind(scope: next.scope, device: next.device, client: client, synthetic: false)
        jobs.setForeground(true)
        enter(next.apps.contains(next.app) ? next.app : first)
    }

    public var apps: [String] { desk?.apps ?? [] }
    public var catalog: AgentCatalogSnapshot { desk?.catalog ?? .builtin }

    /// The order of the card's folders.
    public func turns(_ app: String) -> [String] { desk?.sides[app]?.turns ?? [] }

    private func enter(_ app: String, wish: FolderWish? = nil) {
        guard let desk, let client else { return }
        turn += 1
        self.app = app
        let key = ChatKey(scope: desk.scope, device: desk.device, app: app, chat: "@new")
        if workspace.cache[key] == nil {
            workspace.modes[key] = false
            workspace.cache[key] = desk.sides[app]?.draft ?? [:]
            workspace.lists[key] = desk.sides[app]?.lists ?? [:]
        }
        workspace.bind(key, client: client, clientGeneration: 1, synthetic: false)
        let turn = turn
        entering = Task {
            await workspace.read?.value
            guard self.turn == turn, workspace.key == key else { return }
            if !carried.isEmpty { workspace.edit("first_message", .string(carried)) }
            carried = ""
            workspace.panel("new")
            if let wish { workspace.wishFolder(wish) }
            for item in items { lift(item.id) }
        }
    }

    /// Another assistant: words, files and a folder chosen on purpose go along.
    public func choose(_ next: String) {
        guard stage == .open, barrier == nil, next != app, apps.contains(next), workspace.ready, !workspace.busy else { return }
        let words = words
        var wish = workspace.folderAim
        wish?.ask = false
        wish?.missing = false
        // What went up belongs to the draft of the one before.
        halt()
        if !words.isEmpty { workspace.edit("first_message", "") }
        carried = words
        note = nil
        enter(next, wish: wish)
    }

    // MARK: The words and the files

    public var words: String {
        workspace.ready ? workspace.saved["first_message"].string() : carried
    }

    public func write(_ words: String) {
        guard stage == .open else { return }
        workspace.edit("first_message", .string(words))
    }

    /// What the other app hands over, by its names and in its order. The files themselves arrive one by one, each copied into the
    /// folder that is returned.
    public func expect(_ names: [String]) -> (inbox: MediaInbox, batch: String)? {
        guard batch == nil, !names.isEmpty, let inbox, let id = try? inbox.begin() else {
            note = Labels.pick("这些文件读不出来", english: "These files can’t be read.")
            return nil
        }
        AttachmentCopy.sweep()
        batch = id
        items = names.prefix(MediaInbox.fileLimit).enumerated().map { Item(id: $0, name: $1) }
        if names.count > MediaInbox.fileLimit {
            note = Labels.pick("一次最多 20 个，后面的没有带上", english: "Up to 20 files at a time. The rest were left out.")
        }
        return (inbox, id)
    }

    public func arrived(_ id: Int, _ file: URL) {
        guard let at = items.firstIndex(where: { $0.id == id }) else {
            // Taken out while it was still on its way.
            if let batch { inbox?.remove(at: id, from: batch) }
            return
        }
        items[at].file = file
        items[at].name = file.lastPathComponent
        lift(id)
    }

    /// [called]: what it turned out to be called; 语音备忘录 does not say before.
    public func lost(_ id: Int, _ error: any Error, called: String? = nil) {
        guard let at = items.firstIndex(where: { $0.id == id }) else { return }
        if let called, !called.isEmpty { items[at].name = called }
        let name = items[at].name
        items[at].stuck = true
        switch error {
        case MediaInbox.Failure.tooLarge:
            items[at].problem = Labels.pick("超过 64 MB", english: "Over 64 MB")
            items[at].reason = Labels.pick("「\(name)」超过 64 MB，带不上", english: "“\(name)” is over 64 MB and can’t come along.")
        case MediaInbox.Failure.empty:
            items[at].problem = Labels.pick("是空的", english: "Empty")
            items[at].reason = Labels.pick("「\(name)」是空的，带不上", english: "“\(name)” is empty and can’t come along.")
        default:
            items[at].problem = Labels.pick("读不出来", english: "Can’t be read")
            items[at].reason = Labels.pick("「\(name)」读不出来，可以先存到「文件」，再从那里分享", english: "“\(name)” can’t be read. Save it to Files and share it from there.")
        }
    }

    public func remove(_ id: Int) {
        guard stage == .open, let at = items.firstIndex(where: { $0.id == id }) else { return }
        lifts.removeValue(forKey: id)?.cancel()
        if let row = items[at].row { workspace.removeUpload(row) }
        items.remove(at: at)
        if let batch { inbox?.remove(at: id, from: batch) }
        note = nil
    }

    public func state(_ item: Item) -> ItemState {
        if let last = item.last { return last }
        if item.problem != nil { return .failed }
        if barrier != nil || stage == .keeping || stage == .kept { return item.file == nil ? .going : .ready }
        guard let row = item.row else { return .going }
        return workspace.saved["uploads"].array.contains { $0["local"].string() == row && $0["status"].string() == "ready" } ? .ready : .going
    }

    /// A picture's small copy, for its tile.
    public func preview(_ item: Item) -> URL? {
        guard let row = item.row else { return item.face }
        let name = workspace.saved["uploads"].array.first { $0["local"].string() == row }?["preview"].string() ?? ""
        return name.isEmpty ? item.face : WorkspaceModel.photoFolder.appendingPathComponent(name)
    }

    /// Puts one file up under the draft's number. What does not get through is tried twice more, after a while.
    private func lift(_ id: Int) {
        guard barrier == nil, stage == .open || stage == .sending, lifts[id] == nil, let client, let key = workspace.key, workspace.ready,
              let at = items.firstIndex(where: { $0.id == id }), let file = items[at].file, items[at].row == nil, !items[at].stuck else { return }
        items[at].problem = nil
        items[at].reason = nil
        let turn = turn
        lifts[id] = Task {
            defer { if self.turn == turn { lifts[id] = nil } }
            var tries = 0
            while true {
                let copy: AttachmentCopy
                do {
                    copy = try await reader.copy(file)
                } catch {
                    fail(id, turn, Labels.pick("读不出来", english: "Can’t be read"), because: describe(error), stuck: true)
                    return
                }
                guard current(id, turn) != nil else { return workspace.discardCopies([copy]) }
                workspace.error = nil
                guard let row = workspace.enqueueAttachment(copy.file, name: copy.file.lastPathComponent, image: copy.image, preview: copy.preview,
                                                            for: key, client: client) else {
                    fail(id, turn, Labels.pick("没带上", english: "Left out"), because: workspace.error ?? "", stuck: true)
                    return
                }
                if let at = current(id, turn) { items[at].row = row }
                await workspace.uploadTasks[row]?.value
                guard let at = current(id, turn) else { return }
                let line = workspace.saved["uploads"].array.first { $0["local"].string() == row } ?? [:]
                guard line["status"].string() != "ready" else { return }
                items[at].face = preview(items[at])
                workspace.removeUpload(row)
                workspace.error = nil
                items[at].row = nil
                tries += 1
                guard signedIn() else { return }
                guard tries < 3 else {
                    fail(id, turn, Labels.pick("没传上去", english: "Not uploaded"), because: line["error"].string(), stuck: false)
                    return
                }
                do { try await pacer.wait(.seconds(2 * tries)) } catch { return }
                guard current(id, turn) != nil else { return }
            }
        }
    }

    private func current(_ id: Int, _ turn: Int) -> Int? {
        guard self.turn == turn, !Task.isCancelled else { return nil }
        return items.firstIndex { $0.id == id }
    }

    private func fail(_ id: Int, _ turn: Int, _ words: String, because reason: String, stuck: Bool) {
        guard let at = current(id, turn) else { return }
        workspace.error = nil
        items[at].problem = words
        items[at].reason = reason.isEmpty ? nil : reason
        items[at].stuck = stuck
    }

    /// Nothing goes up any more, and what did counts no longer. The files stay, and a picture's tile keeps its face. With [closing] the page
    /// is on its way out: it takes a moment to fade, and nothing on it changes any more.
    private func halt(closing: Bool = false) {
        turn += 1
        for lift in lifts.values { lift.cancel() }
        lifts = [:]
        for at in items.indices {
            items[at].face = preview(items[at])
            if closing { items[at].last = state(items[at]) }
            if let row = items[at].row { workspace.removeUpload(row) }
            guard !closing else { continue }
            items[at].row = nil
            if !items[at].stuck {
                items[at].problem = nil
                items[at].reason = nil
            }
        }
    }

    /// The service turned the sign-in away meanwhile: the files can only be left for the app.
    private func signedIn() -> Bool {
        guard let client, desk?.demo != true, client.sessionCookie() == nil else { return true }
        halt()
        barrier = .signedOut
        if stage == .sending { stage = .open }
        return false
    }

    // MARK: Out

    /// A folder that is not there does not hold the button: the page asks about it first (workspace.wish).
    public var canSend: Bool {
        guard stage == .open, barrier == nil, workspace.ready, workspace.pane == "new", !workspace.busy, !items.contains(where: \.stuck) else {
            return false
        }
        let options = workspace.newOptions, saved = workspace.saved
        let blank = words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let placed = workspace.wish != nil || options.offersDefault || !saved["folder"].string().isEmpty || !saved["new_folder"].string().isEmpty
        return (!blank || options.mode != "goal" && !items.isEmpty) && placed && options.issue == nil
    }

    /// The person may go as soon as the computer has it; what comes of it afterwards the app says.
    public func send() {
        guard canSend, workspace.wish == nil else { return }
        stage = .sending
        note = nil
        outgoing = words
        working = Task {
            defer { calm() }
            guard await gather() else { return }
            // From here on nothing is lost, whatever becomes of this page.
            if let batch, !items.isEmpty {
                beat(batch)
                try? inbox?.finish(batch, words: outgoing)
            }
            for item in items { lift(item.id) }
            while let lift = lifts.values.first { await lift.value }
            guard stage == .sending, !Task.isCancelled else { return }
            guard items.allSatisfy({ state($0) == .ready }) else {
                stage = .open
                return
            }
            await hand()
        }
    }

    /// As long as this page works the app offers nobody what goes out from here.
    private func beat(_ batch: String) {
        inbox?.hold(batch)
        beating = Task {
            while true {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !Task.isCancelled else { return }
                inbox?.hold(batch)
            }
        }
    }

    private func calm() {
        beating?.cancel()
        beating = nil
        if let batch { inbox?.release(batch) }
    }

    /// Waits for what the other app still brings, as long as it brings something.
    private func gather() async -> Bool {
        let pause = Duration.milliseconds(60)
        var missing = items.count + 1, still = Duration.zero
        while let late = items.first(where: { $0.file == nil && $0.problem == nil }) {
            let left = items.filter { $0.file == nil && $0.problem == nil }.count
            still = left < missing ? .zero : still + pause
            missing = left
            guard still < quiet else {
                note = Labels.pick("「\(late.name)」还没拿到，再等等，或者先拿掉它", english: "“\(late.name)” hasn’t arrived. Wait a little, or take it out.")
                stage = .open
                return false
            }
            do { try await Task.sleep(for: pause) } catch { return false }
        }
        guard !Task.isCancelled else { return false }
        guard !items.contains(where: \.stuck) || stage != .sending else {
            stage = .open
            return false
        }
        return true
    }

    private func hand() async {
        if let batch, !items.isEmpty, inbox?.has(batch) != true {
            // The app was opened meanwhile, and there they went into a message already.
            stage = .kept
            return
        }
        order()
        made = nil
        before = workspace.saved
        workspace.create()
        await workspace.work?.value
        guard !Task.isCancelled else { return }
        guard let desk, let job = made else {
            guard signedIn() else { return }
            note = workspace.error ?? Labels.pick("没发出去", english: "Not sent")
            workspace.error = nil
            stage = .open
            return
        }
        posted = true
        folder?.add(slip(job, desk))
        jobs.onScreen = job.preview
        jobs.submit(job)
        await follow(job.request)
    }

    private func slip(_ job: NewJob, _ desk: ShareDesk) -> SharedJob {
        SharedJob(scope: desk.scope, device: desk.device, job: job, batch: items.isEmpty ? nil : batch)
    }

    /// The message names the files as the tiles stand here, whichever of them was up first.
    private func order() {
        guard let key = workspace.key else { return }
        let uploads = workspace.saved["uploads"].array
        let sorted = items.compactMap { item in uploads.first { $0["local"].string() == item.row } }
        guard sorted.count == uploads.count, sorted != uploads else { return }
        var draft = workspace.saved.object
        draft["uploads"] = .array(sorted)
        workspace.keep(key, .object(draft))
    }

    /// The draft went into [job]. The page goes on showing it, and has it again should the computer say no.
    private func took(_ job: NewJob) {
        guard let key = workspace.key else { return }
        var draft = before.object
        draft["new_id"] = .string(job.request)
        workspace.keep(key, .object(draft))
        made = job
    }

    /// Until it is known what became of it. Only the time this page is at work counts: the system may hold it up for minutes.
    private func follow(_ request: String) async {
        let pause = Duration.milliseconds(80)
        var waited = Duration.zero, answered: Duration?, again = false
        while true {
            guard let job = jobs.current(request), !Task.isCancelled else { return }
            if !jobs.sending.contains(request) {
                switch job.state {
                case "accepted": return gone(job)
                case "failed": return refused(job)
                case "unconfirmed":
                    // Turned away at the door: it never came to the computer.
                    guard signedIn() else {
                        posted = false
                        folder?.remove(request)
                        return jobs.drop(job)
                    }
                    // It has the message and only cannot say what became of a setting: the app shows that.
                    if job.pending["needs_settings_check"].bool() { return gone(job) }
                    // The computer says itself that nothing came, and the number stays the same.
                    if job.pending["can_submit"].bool(), !again {
                        again = true
                        jobs.retry(job)
                    }
                default:
                    if answered == nil { answered = waited }
                }
            }
            if let answered, waited - answered > grace { return gone(job) }
            if stage == .sending, waited > patience {
                if answered != nil { return gone(job) }
                // The page may go now. As long as it stays it goes on looking.
                if let desk { folder?.update(slip(job, desk)) }
                stage = .unsure
            }
            do { try await Task.sleep(for: pause) } catch { return }
            waited += pause
        }
    }

    private func gone(_ job: NewJob) {
        if let desk { folder?.update(slip(job, desk)) }
        if let batch { inbox?.discard(batch) }
        for row in workspace.saved["uploads"].array { workspace.dropPreview(row["preview"].string()) }
        stage = .sent
    }

    /// The computer would not take it: everything stands here again. Its number may have been used up, and with it what went up.
    private func refused(_ job: NewJob) {
        guard folder?.has(job.request) != false else {
            // The app was opened meanwhile and shows it there.
            stage = .unsure
            return
        }
        posted = false
        folder?.remove(job.request)
        jobs.drop(job)
        guard signedIn() else { return }
        note = job.trouble(plain: workspace.newOptions.offersDefault, catalog: catalog)?.title ?? Labels.pick("没发出去", english: "Not sent")
        stage = .open
        guard !job.refused, let key = workspace.key else { return }
        halt()
        var draft = workspace.saved.object
        draft["new_id"] = nil
        workspace.keep(key, .object(draft))
        for item in items { lift(item.id) }
    }

    /// There is at least one file to keep, or it is still on its way here.
    public var canKeep: Bool { stage == .open && items.contains { $0.file != nil || $0.problem == nil } }

    /// 存到遥应: files and words wait in the app, which adds them to whatever conversation the person opens.
    public func keep() {
        guard canKeep, let batch, let inbox else { return }
        stage = .keeping
        note = nil
        outgoing = words
        halt()
        working = Task {
            // Not kept after all: the page goes on where it was.
            defer { if stage == .open { for item in items { lift(item.id) } } }
            guard await gather() else { return }
            do {
                try inbox.finish(batch, words: outgoing)
                stage = .kept
            } catch {
                note = Labels.pick("这些文件读不出来", english: "These files can’t be read.")
                stage = .open
            }
        }
    }

    /// The page goes: with ✕, by itself, or with the other app. What was on its way out waits in the app then, words and all; what the
    /// computer has already the app looks after.
    public func cancel() {
        let last = stage
        working?.cancel()
        looking?.cancel()
        halt(closing: true)
        jobs.setForeground(false)
        guard let batch, let inbox else { return }
        calm()
        switch last {
        case .kept: break
        case .sending where !posted, .keeping:
            do { try inbox.finish(batch, words: outgoing) } catch { inbox.discard(batch) }
        case .open, .sending, .sent, .unsure: inbox.discard(batch)
        }
    }

    /// Back in front after a while elsewhere: connections and what they carried may be gone.
    public func resume() {
        if let connections = client?.transport as? any RelayConnectionFlushing {
            for pool in ConnectionPool.allCases { connections.flushConnections(pool, because: .foreground) }
        }
        jobs.setForeground(false)
        jobs.setForeground(true)
        if barrier != nil { return look() }
        guard stage == .open else { return }
        if workspace.newNote != nil { workspace.panel("new") }
        for item in items where item.problem != nil { lift(item.id) }
    }

    /// The app writes what this page needs while it leaves the screen, and that may take a moment longer than the way back here.
    private func look() {
        begin()
        looking?.cancel()
        looking = Task {
            for _ in 0..<12 where barrier != nil {
                do { try await pacer.wait(.milliseconds(500)) } catch { return }
                guard !Task.isCancelled else { return }
                begin()
            }
        }
    }
}
