import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import TeleplyModel

/// What the computer in use offers (Android SourceInfo): the desktop apps it has, as its sidebar tree reports
/// them. [apps] nil: not known yet for [device]. [cached]: this phone's copy from an earlier visit, shown while
/// the computer is asked again. [failed]: why it could not be asked this time.
public struct SourceInfo: Equatable, Sendable {
    public var device = ""
    public var apps: [String]?
    public var loading = false
    public var failed: String?
    public var cached = false

    public init(device: String = "", apps: [String]? = nil, loading: Bool = false, failed: String? = nil, cached: Bool = false) {
        self.device = device
        self.apps = apps
        self.loading = loading
        self.failed = failed
        self.cached = cached
    }
}

/// What the app needs from the phone. The app passes the real ones; tests pass the demo service and fakes.
public struct AppServices: Sendable {
    public var store: LocalStore
    public var vault: any CookieVault
    /// Talks to whatever address a request names (URLSession on the phone).
    public var transport: any RelayTransport
    /// A fresh local demo (开发者选项 → 打开本地示例).
    public var demo: @Sendable () -> any RelayTransport
    public var pacer: any Pacer
    /// Teleply's own service (spec 4.8): used until another address is set under 开发者选项.
    public var defaultOrigin: ServiceOrigin
    public var newScope: @Sendable () -> String
    /// A send's request id (Android UUID.randomUUID()).
    public var newID: @Sendable () -> String
    /// Milliseconds, for when a send was made.
    public var now: @Sendable () -> Int64
    /// The system's notification switch and push token (遥应通知, AppModel+Push).
    public var push: any PushPlatform
    /// The system's Live Activities (灵动岛, AppModel+Island).
    public var island: any IslandPlatform
    /// The phone's first preferred language (Locale.preferredLanguages.first): it picks the site of a phone that never
    /// ran the app (shared contract 12-07, item 5; AppModel.chooseNewInstallSite). Nil: nothing is picked and such a
    /// phone starts on [defaultOrigin] as before; tests leave it nil unless they test the choice.
    public var newInstallLanguage: (@Sendable () -> String)?
    /// The local demo shows the phone's own first page: its computer has one (DemoDesk). False: the demo as it was, for the
    /// pictures of the old look.
    public var demoDesk = false
    /// The folder shared with the page in the system's share sheet (ShareDesk). Nil: there is none, as in most tests.
    public var share: ShareFolder?
    /// The page may show the sample too, for the pictures made of it.
    public var shareDemo = false

    public init(store: LocalStore, vault: any CookieVault, transport: any RelayTransport, demo: @escaping @Sendable () -> any RelayTransport,
                pacer: any Pacer = RealPacer(), defaultOrigin: ServiceOrigin = .default,
                newScope: @escaping @Sendable () -> String = { UUID().uuidString },
                newID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                push: any PushPlatform = NoPush(), island: any IslandPlatform = NoIsland(),
                newInstallLanguage: (@Sendable () -> String)? = nil) {
        self.store = store
        self.vault = vault
        self.transport = transport
        self.demo = demo
        self.pacer = pacer
        self.defaultOrigin = defaultOrigin
        self.newScope = newScope
        self.newID = newID
        self.now = now
        self.push = push
        self.island = island
        self.newInstallLanguage = newInstallLanguage
    }
}

/// The app's pages and where it stands (Android ReaderViewModel), on the main actor. Each user action runs as one
/// operation; a newer one cancels the older (with the list beside the conversation, the list's own actions and the
/// conversation's are separate lanes, see [operation]), and an answer that comes back for a page no longer shown is
/// dropped.
@Observable
public final class AppModel {
    public enum Screen: String, Sendable {
        case launch, login, devices, chats, reading
    }

    /// What an action does. A phone runs one action at a time; with the list beside the conversation (sideBySide)
    /// the list's own actions and the conversation's keep their own lane (see [operation]).
    public enum WorkLane: Sendable, Hashable {
        case page, reading, list
    }

    // Where the app stands
    public internal(set) var screen = Screen.launch
    /// The window is wide enough for the list and the conversation side by side (iPad only; the view decides).
    public internal(set) var sideBySide = false
    public internal(set) var origin: ServiceOrigin
    /// A random id per sign-in that keeps this phone's records apart; kept across a sign-in that ran out when the
    /// same account comes back (it owns the same computer), since the relay gives no stable account id.
    @ObservationIgnored public var voiceIdentityChanged: @MainActor () -> Void = {}
    /// Changes the page without the motion of a page that comes: it happens under the panel of a new conversation.
    @ObservationIgnored public var underPanel: @MainActor (() -> Void) -> Void = { $0() }
    /// An open conversation makes way for the main page, because the panel of a new conversation comes up.
    @ObservationIgnored public var leavePage: @MainActor (() -> Void) -> Void = { $0() }
    /// The page is about to be another conversation's. The phone's list, which lies over the page, does not want that seen as a motion.
    @ObservationIgnored public var turnPage: @MainActor (() -> Void) -> Void = { $0() }
    public internal(set) var scope = "" {
        didSet { if !oldValue.isEmpty && oldValue != scope { voiceIdentityChanged() } }
    }
    /// The source in use: where opening a conversation reads from.
    public internal(set) var app = "codex"
    public internal(set) var theme = "system"
    public internal(set) var account: Account? {
        didSet {
            if let oldValue, oldValue.email != account?.email { voiceIdentityChanged() }
            if oldValue?.email != account?.email || account == nil {
                lastReachable.removeAll()
                lastPresenceRead = nil
            }
            if let account { recordReachable(account) }
            if oldValue?.email != account?.email || account == nil { resetVoicePass() }
            if oldValue != account && cloudVoiceAvailable { requestVoiceRenewal() }
        }
    }
    public internal(set) var voiceEnabled = false {
        didSet {
            if !oldValue && voiceEnabled && cloudVoiceAvailable { requestVoiceRenewal() }
        }
    }
    @ObservationIgnored public var warmVoiceServer: (URL) -> Void = { _ in }
    @ObservationIgnored var voiceWarmTimes: [String: ContinuousClock.Instant] = [:]
    public var useComputerVoice = UserDefaults.standard.bool(forKey: "teleply.voice.useComputer") {
        didSet {
            UserDefaults.standard.set(useComputerVoice, forKey: "teleply.voice.useComputer")
            if useComputerVoice { resetVoicePass() } else { requestVoiceRenewal() }
        }
    }
    @ObservationIgnored var cachedVoicePass: VoicePass?
    @ObservationIgnored var voicePassRequest: Task<VoicePass, Error>?
    @ObservationIgnored var voiceRenewal: Task<Void, Never>?
    @ObservationIgnored var passEpoch = 0
    public internal(set) var device: Computer? {
        didSet {
            if oldValue?.id != device?.id { layoutError = nil }
            if device != nil { absent = nil }
        }
    }
    /// The computer that was wanted and could not be reached.
    @ObservationIgnored var absent: String?
    public internal(set) var serverVersion = ""
    /// 注册开没开 (GET /account/config; design 11-29): unknown until the relay answers once. A failed read changes
    /// nothing, so 登录 shows 重新检查是否开放注册 rather than 暂未开放注册 (AppModel+Signup).
    public internal(set) var signupFlag = SignupFlag.unknown
    /// A quiet read of /account/config is under way (while nothing is known, 登录 shows 正在确认是否开放注册…).
    public internal(set) var signupReading = false
    /// The sign-in ran out; the place is kept for after signing in again.
    public internal(set) var expired = false
    public internal(set) var busy = false
    /// The list read again after 返回 (12-06): it draws the progress line but leaves the rows usable, since a tap
    /// starts another action, which cancels it. Before, every row stayed greyed until the read was back.
    public internal(set) var listRefreshing = false
    public var error: String?
    /// The list's own failure while it is beside a conversation (the page's [error] stays the conversation's).
    public internal(set) var listError: String?
    /// A short line that comes and goes (归档、恢复…).
    public var notice: String?
    /// The local demo: nothing is saved and no real service is asked.
    public internal(set) var recording: RecordingDemo?
    public internal(set) var fixture = false
    /// The conversation of the sample read last, for 继续对话; a real computer's is kept on the phone.
    @ObservationIgnored var sampleLast: String?

    // The list (AppModel+List)
    public internal(set) var chats: [Chat] = []
    public internal(set) var query = ""
    public internal(set) var listSource = "all"
    public internal(set) var listSort = "updated"
    public internal(set) var listStatus = "all"
    public internal(set) var listGroup = "mine"
    public internal(set) var layout: ConsoleLayout?
    public internal(set) var layoutDevice = ""
    public internal(set) var layoutRows: [String: Chat] = [:]
    public internal(set) var layoutError: String?
    public internal(set) var layoutBusy = false
    public internal(set) var listCursor: String?
    public internal(set) var listMore = false
    public internal(set) var hidden: Set<String> = []
    public internal(set) var layoutRevision: Int64?
    /// Words typed on this phone and not sent, by row, as the list shows them after a red [草稿] (WeChat; user
    /// 10-26): read from this phone once per computer, then following each conversation's box as it is left.
    public internal(set) var drafts: [String: String] = [:]
    /// The bar under the list after a swipe: 对话已归档 with 撤销 (AppModel+Archive).
    public internal(set) var undo: ArchiveUndo?
    /// The row just put away and those the computer has not taken off its page yet (AppModel+Home).
    var putAwayNow: DeskRow?
    @ObservationIgnored var putAwayTimer: Task<Void, Never>?
    var awayRows: Set<String> = []
    var placeOf: [String: String] = [:]
    @ObservationIgnored private var homeOwner: ChatKey?
    @ObservationIgnored let groupingDefaults: UserDefaults
    public internal(set) var groupDelegated: Bool
    public internal(set) var delegationInfer: Bool?
    public internal(set) var delegationInferBusy = false
    public internal(set) var delegationError: String?
    @ObservationIgnored var groupingRevision = 0
    @ObservationIgnored var delegationRevision = 0
    public internal(set) var moreKids: [String: [Chat]] = [:]
    public internal(set) var sources = SourceInfo()
    public internal(set) var tree: JSONValue = [:]
    public internal(set) var treeError: String?
    /// The assistants this computer offers (GET /api/agents, handoff 3.2): the three built-ins until it answers, and
    /// also what an older computer (404) keeps. Names, colours, marks and capability bits all come from here.
    public internal(set) var catalog = AgentCatalogSnapshot.builtin

    // Reading (AppModel+Reading)
    public internal(set) var forkPromptNote: String?
    public internal(set) var chat: Chat?
    /// The work that reads the page of a conversation just opened (its generation); 0 when none does. See [pageOpening].
    var opening = 0
    @ObservationIgnored var sourceSave: Task<Void, Never>?
    public internal(set) var messages: [Message] = []
    public internal(set) var cursor: String?
    public internal(set) var olderAvailable = false
    public internal(set) var newerAvailable = false
    /// A found message the page goes to (查找消息); nil: the bottom.
    public internal(set) var anchor: ChatRecord.Position?
    /// Goes up when the page should scroll to [anchor] (or the bottom) again.
    public internal(set) var scrollRevision = 0
    /// Which runs of steps stand open in the last conversations, the one used last at the end ([folds]).
    @ObservationIgnored var stepFolds: [(key: ChatKey, folds: StepFolds)] = []
    /// The page's own fields: title, folder, cwd, status and runtime.
    public internal(set) var pageMeta: JSONValue = [:]
    /// The conversation's runtime (context ring, 会话状态).
    public var runtime: JSONValue { pageMeta["runtime"] }
    /// 0.6.4: the running turn's start, from the source's state (a poll) or the page that was read. 0 when unknown.
    public var turnStarted: Int {
        let live = conversation.control.turnStarted
        return live > 0 ? live : Int(pageMeta["turn_started"].int())
    }
    /// 0.6.4: edit | run | search | read for the running turn, when the computer knows it.
    public var turnStep: String {
        let live = conversation.control.step
        return live.isEmpty ? pageMeta["step"].string() : live
    }
    /// dev.102: resolved Codex mobile actions and mode state for the currently open conversation.
    public var codexMobileActions: CodexMobileActions {
        CodexMobileActions.resolve(control: conversation.control,
                                   saved: workspace.saved,
                                   composerCommands: workspace.currentComposerCommands)
    }
    public internal(set) var hits: [Message] = []
    public internal(set) var hitCursor: String?
    public internal(set) var hitMore = false
    public internal(set) var searched = false
    public internal(set) var searchQuery = ""

    // New conversations (AppModel+New)
    /// A new conversation waiting for its sheet.
    public internal(set) var pendingNew: NewTarget?
    /// A conversation just made from its job: its first message shows until the record has it.
    public internal(set) var handoff: NewHandoff?

    /// 遥应二代: what is going on on the computer, pushed by it (AppModel+Desk); an older computer has none of it.
    public let desk: DeskLink
    /// What was just said and is about to go out (AppModel+Home).
    public let sayBox: SayBox
    /// What this phone remembers of the first page.
    public let shelf: PaperShelf
    /// The open conversation's live connection and its composer.
    public let conversation: ChatModel
    /// What goes with the open conversation's next message (or the new conversation's first), the source's own
    /// menus and actions, and the panes.
    public let workspace: WorkspaceModel
    /// The first messages of the computer in use under way.
    public let jobs: NewChatJobs
    /// The App Store rating prompt's moment (12-04): three replies or approvals that got through, once a version.
    public let review = ReviewPrompt()
    /// 遥应通知 on this phone (AppModel+Push).
    public let push = PushModel()
    /// 灵动岛 on this phone (AppModel+Island).
    public let island = IslandModel()
    /// 登录's other forms and 删除账号 (AppModel+Account).
    public let forms = AccountForms()

    @ObservationIgnored let services: AppServices
    @ObservationIgnored var client: RelayClient
    /// Goes up whenever [client] is replaced, so the live connection can tell an old client from a new one.
    @ObservationIgnored var clientGeneration = 0
    @ObservationIgnored var work: Task<Void, Never>?
    @ObservationIgnored var readingWork: Task<Void, Never>?
    @ObservationIgnored var listWork: Task<Void, Never>?
    /// The newest action of each lane; [current] tells whether one is still wanted. Numbers are unique across lanes,
    /// so a cancelled action of one lane can never pass for another lane's newest.
    @ObservationIgnored var generationCounter = 0
    @ObservationIgnored var pageGeneration = 0
    @ObservationIgnored var readingGeneration = 0
    @ObservationIgnored var listGeneration = 0
    /// The lanes with work under way; [busy] while any is.
    var busyLanes: Set<WorkLane> = []
    @ObservationIgnored var pendingRestore: Place?
    @ObservationIgnored var foreground = true
    @ObservationIgnored var renewedSinceBackground = false
    @ObservationIgnored var devicePoll: Task<Void, Never>?
    @ObservationIgnored var lastPresenceRead: Date?
    @ObservationIgnored private var lastReachable: [String: Date] = [:]
    @ObservationIgnored var readingPresence = false
    public let directoryQuota = DirectoryQuota()
    @ObservationIgnored var listPoll: Task<Void, Never>?
    /// Back from a conversation the list is read by back() itself; the 10 s read then starts with a wait.
    @ObservationIgnored var listJustRead = false
    @ObservationIgnored var listRefreshTask: Task<Void, Never>?
    @ObservationIgnored var listRevisionPoll: Task<Void, Never>?
    @ObservationIgnored var listRevision: Int64?
    @ObservationIgnored var listRevisionDevice = ""
    @ObservationIgnored var promotions: [String: ChatPromotion] = [:]
    @ObservationIgnored var promotionDevice = ""
    @ObservationIgnored var listMergeAsked = 0
    @ObservationIgnored var listMergeApplied = 0
    @ObservationIgnored var modeSeen: [String: Bool] = [:]
    @ObservationIgnored var treeTask: Task<Void, Never>?
    @ObservationIgnored var treeToken = 0
    /// The catalog kept for each computer this phone entered (AppModel+List), and the read under way for the one in use.
    @ObservationIgnored let agentCatalog = AgentCatalog()
    @ObservationIgnored var agentsTask: Task<Void, Never>?
    /// The computer [catalog] belongs to; "" before one is entered.
    @ObservationIgnored var agentsFor = ""
    /// When that computer was last asked for its assistant list (services.now(), ms); nil: not since the app came to
    /// the front. 12-10: a list that is missing is asked for again (AppModel+List.askAgentsAgainIfMissing).
    @ObservationIgnored var agentsAskedAt: Int64?
    /// That ask is still under way (up to 30 s: 10 for the computer's version, 20 for the list): the next is not
    /// started over it, so a slow answer is never cut short.
    @ObservationIgnored var agentsAsking = false
    @ObservationIgnored var treeMore: [String: Int] = [:]
    @ObservationIgnored var treeAt: Date?
    /// Clears the page just left once its slide-out is over.
    @ObservationIgnored var leaving: Task<Void, Never>?
    @ObservationIgnored var undoSerial = 0
    /// How each computer's voice goes, and when it was last asked (ms; see AppModel+Archive).
    @ObservationIgnored var voiceRoutes: [String: VoiceRouteDecision] = [:]
    var termCache: (scope: String, device: String, dictionary: VoiceDictionary)?
    /// When the voice dictionary was last read from the computer; set in AppModel+Archive, hence internal(set).
    public internal(set) var termReadAt: Date?
    @ObservationIgnored var termRevision = 0

    /// Archives under way by row; 撤销 waits for its own to finish first.
    @ObservationIgnored var layoutReadingDevice: String?
    @ObservationIgnored var layoutReadAt: Int64 = 0
    @ObservationIgnored var layoutRead: Task<Void, Never>?
    @ObservationIgnored var layoutWrite: Task<Void, Never>?
    @ObservationIgnored var archiving: [String: Task<Bool, Never>] = [:]
    /// The new conversation's sheet being filled and opened (tests wait for it).
    @ObservationIgnored var applying: Task<Void, Never>?
    /// The restore 撤销 started (tests wait for it).
    @ObservationIgnored var restoring: Task<Void, Never>?
    /// The sign-in and computer [drafts] were read for, and the rows changed since that read began.
    @ObservationIgnored var draftsFor: String?
    @ObservationIgnored var draftsTouched: Set<String> = []
    /// Messages of the open conversation that 展开全文 made whole, by id: a later read keeps them whole.
    @ObservationIgnored var wholeMessages: [String: Message] = [:]
    /// When /account/config last answered for the address in use, and the quiet read under way (AppModel+Signup).
    @ObservationIgnored var signupAnsweredAt: Date?
    @ObservationIgnored var signupTask: Task<Void, Never>?
    /// Goes up when a read starts and when an address is dropped, so a late answer is not taken for the new one.
    @ObservationIgnored var signupReads = 0

    public init(services: AppServices, groupingDefaults: UserDefaults = .standard) {
        self.groupingDefaults = groupingDefaults
        groupDelegated = groupingDefaults.bool(forKey: "teleply.groupDelegated")
        listGroup = validListGroup(groupingDefaults.string(forKey: "teleply.listGroup") ?? "mine")
        self.services = services
        origin = services.defaultOrigin
        client = RelayClient(origin: services.defaultOrigin, transport: services.transport, vault: services.vault)
        let conversation = ChatModel(pacer: services.pacer, store: services.store, newID: services.newID, now: services.now)
        let workspace = WorkspaceModel(store: services.store, newID: services.newID, now: services.now)
        conversation.extras = { try workspace.sendExtras() }
        conversation.boundSettings = { workspace.boundSettings() }
        conversation.sentExtras = { key, extras in workspace.clearSent(key, extras) }
        conversation.restoreExtras = { key, body in try workspace.restoreSent(key, body) }
        // A tap waiting on the computer holds the state polls (web claude-ui.js `choosing`).
        conversation.pollPaused = { workspace.busy || workspace.pressing || conversation.submitting }
        workspace.changed = { conversation.refreshControl() }
        workspace.stateRead = { key, raw in conversation.applyState(key, raw) }
        // A Claude desktop option whose reply was lost goes quietly once its token can no longer land.
        conversation.controlRead = { key in
            workspace.settleStaleChoice(key)
            let raw = conversation.control.raw
            workspace.prefetchClaudeCatalog(key, model: raw["settings"]["model"].string(), quiet: raw["catalog_quiet"].bool())
            if key.app == "codex", raw["available"].bool(), !raw["mobile_actions"].isObject {
                workspace.ensureComposerCommands()
            }
        }
        self.conversation = conversation
        self.workspace = workspace
        jobs = NewChatJobs(pacer: services.pacer, store: services.store, now: services.now)
        let desk = DeskLink(pacer: services.pacer, now: services.now, newID: services.newID)
        self.desk = desk
        sayBox = SayBox(pacer: services.pacer, now: services.now, newID: { services.newID().replacingOccurrences(of: "-", with: "") })
        shelf = PaperShelf(store: services.store, pacer: services.pacer, now: services.now)
        conversation.deskRecord = { desk.record(of: $0) }
        conversation.settled = { await desk.settled($0.app + ":" + $0.chat) }
        // A turn began, waits or is over: what only the old state knows (a goal, the context) is read again too.
        desk.turned = { conversation.refreshControl(fresh: false) }
        desk.past = { [weak self] in self?.noticesPast($0) }
        desk.drawn = { [weak self] in
            guard let self else { return }
            let desk = self.desk
            self.shelf.note(desk.book, offered: desk.offered, record: { desk.record($0) })
            if !self.awayRows.isEmpty { self.awayRows.formIntersection(desk.book.order) }
        }
        sayBox.here = { [weak self] in
            guard let self, let device = self.device, !self.scope.isEmpty else { return nil }
            return (self.scope, device.id)
        }
        sayBox.forget = { [weak self] words in
            guard let self, case .chat(let item, _) = words.target, let place = self.sayBox.places[words.id] else { return }
            let key = ChatKey(scope: place.scope, device: place.device, app: item.app, chat: item.chat)
            Task {
                guard let record = await self.copy(of: words, in: key), labelled(record, "未接收") else { return }
                self.conversation.dismiss(record)
            }
        }
        sayBox.deliver = { [weak self] words in await self?.deliver(words) }
        sayBox.keep = { [weak self] words in self?.keepAsDraft(words) }
        conversation.canLearnVoice = { [weak self] key in
            guard let self, key.scope == self.scope, key.device == self.device?.id else { return false }
            return self.voiceDictionary?.structured == true
        }
        workspace.created = { [weak self] job in self?.jobCreated(job) }
        conversation.draftLeft = { [weak self] key, words in self?.noteDraft(key, words) }
        // A send the computer took: the island for that conversation starts (阶段一), and it counts towards the
        // rating prompt (12-04), as does an approval or answer the computer accepted.
        conversation.acknowledgedSend = { [weak self] record in
            self?.promoteChat(device: record.device, app: record.app, chat: record.chat)
            self?.islandSendStarted(record)
            self?.noteSuccess()
        }
        workspace.answered = { [weak self] in self?.noteSuccess() }
        jobs.settle = { [weak self] job in
            guard let self, self.screen == .reading, self.chat?.id == job.preview else { return }
            self.finishJob(job)
        }
        // 0.6.2: a first message from 新建对话 is a send too, so its conversation gets an island when it is accepted.
        jobs.accepted = { [weak self] job in
            let made = job.pending["app"].string()
            let app = made.isEmpty ? job.app : made
            let title = job.pending["title"].string()
            let words = oneLine(job.text, limit: 50)
            var row = Chat(id: job.createdID, title: !title.isEmpty ? title : words.isEmpty ? "新对话" : words)
            let folder = job.pending["folder"].string()
            row.folder = folder.isEmpty ? job.label : folder
            row.app = app
            row.status = "running"
            self?.promoteChat(device: self?.device?.id ?? "", app: app, chat: job.createdID, createdRow: row)
            self?.islandNewChatStarted(job)
            self?.noteSuccess()
        }
    }

    /// A reply or an approval got through: one step towards the rating prompt. Never in the demo or its recording.
    func noteSuccess() {
        guard !fixture, recording == nil else { return }
        review.succeeded()
    }

    // MARK: Operations

    /// Runs one user action. On a phone a newer one cancels it, as before. With the list beside the conversation,
    /// the list's own actions and the conversation's run in their own lanes: a search on the left no longer cancels
    /// the conversation loading on the right, and neither cancels the other; a page action (signing in, another
    /// computer, 新建对话) still cancels everything. Errors become the page's message; a 401 goes to 登录 with the
    /// place kept. What the page said before goes as it starts.
    func operation(_ lane: WorkLane = .page, _ block: @escaping (Int) async throws -> Void) {
        if sideBySide {
            switch lane {
            case .page:
                cancelLanes()
                pageGeneration = nextGeneration()
                work = run(.page, pageGeneration, block)
            case .reading:
                readingWork?.cancel()
                readingGeneration = nextGeneration()
                readingWork = run(.reading, readingGeneration, block)
            case .list:
                listWork?.cancel()
                listGeneration = nextGeneration()
                listWork = run(.list, listGeneration, block)
            }
        } else {
            // The phone's one action at a time: any new action cancels what ran before, whatever lane it names.
            cancelLanes()
            pageGeneration = nextGeneration()
            work = run(.page, pageGeneration, block)
        }
    }

    /// Cancels every lane's work and forgets its place (a page action, 退出, the demo).
    private func cancelLanes() {
        work?.cancel()
        readingWork?.cancel()
        listWork?.cancel()
        pageGeneration = 0
        readingGeneration = 0
        listGeneration = 0
        busyLanes = []
        busy = false
        listRefreshing = false
    }

    private func run(_ lane: WorkLane, _ g: Int, _ block: @escaping (Int) async throws -> Void) -> Task<Void, Never> {
        busyLanes.insert(lane)
        busy = true
        if lane == .list && sideBySide { listError = nil } else { error = nil }
        if lane == .page { forms.said = nil }
        return Task { [weak self] in
            do {
                try await block(g)
            } catch is CancellationError {
            } catch {
                self?.fail(g, lane, error)
            }
            guard let self, self.current(g) else { return }
            self.busyLanes.remove(lane)
            self.busy = !self.busyLanes.isEmpty
            self.live()
        }
    }

    private func nextGeneration() -> Int {
        generationCounter += 1
        return generationCounter
    }

    func current(_ g: Int) -> Bool {
        g != 0 && (g == pageGeneration || g == readingGeneration || g == listGeneration) && !Task.isCancelled
    }

    /// The conversation on the screen was opened just now and its page is still on the way: one can write in its box already, and
    /// send as soon as the page is there. Work that something newer took the place of does not count.
    public var pageOpening: Bool {
        opening != 0 && (opening == pageGeneration || opening == readingGeneration || opening == listGeneration)
    }

    func fail(_ g: Int, _ lane: WorkLane, _ failure: any Error) {
        guard current(g) else { return }
        let said = describe(failure)
        if lane == .list && sideBySide { listError = said } else { error = said }
        if (failure as? ServiceFailure)?.status == 401 {
            // 登录 says why, whatever lane found it.
            error = said
            screen = .login
            expired = true
        }
    }

    /// Waits until the page's work, the conversation's and the list's (and a sidebar read it started) are done: for
    /// tests and the launch screen.
    public func settle() async {
        while let running = work {
            await running.value
            if work == running { break }
        }
        while let running = readingWork {
            await running.value
            if readingWork == running { break }
        }
        while let running = listWork {
            await running.value
            if listWork == running { break }
        }
        await listRefreshTask?.value
        await treeTask?.value
        while let running = agentsTask {
            await running.value
            if agentsTask == running { break }
        }
        while let running = signupTask {
            await running.value
            if signupTask == running { break }
        }
        await leaving?.value
    }

    func cancelWork() {
        cancelLanes()
        error = nil
        listError = nil
    }

    /// The conversation's load is no longer wanted (back to the list); the list's own work stays.
    func cancelReadingWork() {
        readingWork?.cancel()
        readingGeneration = 0
        busyLanes.remove(.reading)
        if busyLanes.isEmpty { busy = false }
    }

    func useClient(_ next: RelayClient) {
        client = next
        termCache = nil
        termRevision += 1
        resetVoicePass()
        voiceEnabled = false
        clientGeneration += 1
    }

    /// Back to nothing held for another account, service or the demo; the appearance and source stay.
    func clearAll() {
        modeSeen = [:]
        resetListRevision()
        recording?.close()
        recording = nil
        termCache = nil
        termRevision += 1
        account = nil
        device = nil
        absent = nil
        expired = false
        chats = []
        query = ""
        listCursor = nil
        listMore = false
        hidden = []
        drafts = [:]
        draftsFor = nil
        delegationRevision += 1
        delegationError = nil
        delegationInfer = nil
        delegationInferBusy = false
        groupingRevision += 1
        moreKids = [:]
        sources = SourceInfo()
        tree = [:]
        treeError = nil
        treeTask?.cancel()
        agentsTask?.cancel()
        agentsTask = nil
        agentsFor = ""
        agentsAskedAt = nil
        agentsAsking = false
        catalog = AgentCatalogSnapshot.builtin
        AgentCatalogSnapshot.current = catalog
        shareCatalog()
        treeMore = [:]
        treeAt = nil
        pendingNew = nil
        undo = nil
        listError = nil
        forms.reset()
        clearReading()
    }

    func clearReading() {
        forkPromptNote = nil
        chat = nil
        messages = []
        wholeMessages = [:]
        cursor = nil
        olderAvailable = false
        newerAvailable = false
        anchor = nil
        pageMeta = [:]
        hits = []
        hitCursor = nil
        hitMore = false
        searched = false
        searchQuery = ""
        handoff = nil
    }

    func persistSelection(scope: String, device: String, chat: String = "", title: String = "") async {
        guard !fixture else { return }
        // Whose it is goes first: written after this, it would take the conversation away again.
        await sourceSave?.value
        await services.store.setSelection(scope: scope, device: device, chat: chat, title: title)
    }

    // MARK: Launch and sign-in (spec 4.8)

    /// As the app opens: the saved service, or the default one, with the mark shown meanwhile (web booting). A phone
    /// that never ran the app gets its site first (chooseNewInstallSite).
    @ObservationIgnored private var waitingForScene = false

    /// An intent can create the app without presenting a single window.
    public func prepareSceneLaunch() {
        guard screen == .launch, !busy else { return }
        foreground = false
        waitingForScene = true
    }

    public func activateScene() {
        // A way in that a system key began behind and that got stuck there is begun anew in front. Not once somebody is signed in: it
        // would sign them out for a moment, and with that throw away what they are just saying.
        var stuck = false
        if let startedBehind, account == nil {
            stuck = entrance == .closed && error != nil || entrance == .opening && .now - startedBehind > .seconds(10)
        }
        let first = waitingForScene || stuck
        waitingForScene = false
        startedBehind = nil
        setForeground(true)
        if first { start() }
    }

    @ObservationIgnored private var startedBehind: ContinuousClock.Instant?

    /// A system key works while no window of the app is in front. An app that only just started goes in without waiting for one; one
    /// that lay there begins with new connections, as if it came to the front.
    public func wakeBehind() {
        guard !foreground else { return }
        if waitingForScene {
            waitingForScene = false
            startedBehind = .now
            start()
        } else {
            willComeToFront()
            // Coming to the front later still renews them.
            renewedSinceBackground = false
        }
    }

    /// Words said with the system key wait on this phone for a draft (KeyErrand).
    @ObservationIgnored var unsent = true
    /// They are being written into one.
    @ObservationIgnored var placing = false
    /// First messages from the share sheet may lie in the shared folder (ShareDesk); the last look at it.
    @ObservationIgnored var sharedWaiting = true
    @ObservationIgnored var adopting: Task<Void, Never>?
    /// The slips of those that are on their way to the computer: they only lie here in case the app does not live to see them there.
    @ObservationIgnored var holding: Set<String> = []
    /// They stand in the draft of a new conversation with this assistant now.
    @ObservationIgnored public var unsentPlaced: @MainActor (String) -> Void = { _ in }

    public func start() {
        operation { [weak self] g in
            await self?.chooseNewInstallSite()
            try await self?.begin(g)
        }
    }

    /// 重试 on 登录 after the service could not be reached; also leaving the demo.
    public func relaunch() {
        start()
    }

    func begin(_ g: Int, resumeSession: Bool = true, stayOnLogin: Bool = false) async throws {
        await moveToDomain()
        let place = await services.store.place()
        guard current(g) else { return }
        pendingRestore = place
        clearAll()
        fixture = false
        app = place.app.isEmpty ? "codex" : place.app
        theme = place.theme
        scope = place.scope
        origin = (try? ServiceOrigin(place.origin)) ?? services.defaultOrigin
        // 服务所在地 changed on 登录, or 登录's second try (enterSite): 登录 stays, its button turning, rather than the
        // launch mark coming back for a moment.
        if !(stayOnLogin && screen == .login) { screen = .launch }
        useClient(RelayClient(origin: origin, transport: services.transport, vault: services.vault))
        // Another address starts from "not known yet": what the old one said no longer counts (design 11-29 §2.4).
        forgetSignup()
        try await restore(g, resumeSession: resumeSession)
    }

    /// 新装时默认的站 (shared contract 12-07, item 5). A phone that never ran the app has no place.json (none moved aside
    /// as unreadable either) and no sign-in kept for 中国大陆, 海外 or the former IP. Its site then comes from its first
    /// preferred language, 中国大陆 for one starting with "zh" and 海外 otherwise, saved as an address, never blank, so
    /// the choice is made once. Every other phone keeps what it has: a blank address still means the compiled default,
    /// 中国大陆 (item 4). A keychain that cannot be read now (locked since the phone started) leaves the choice for the
    /// next launch, as moveToDomain does. Nothing is chosen while AppServices.newInstallLanguage is nil.
    func chooseNewInstallSite() async {
        guard let language = services.newInstallLanguage else { return }
        let saved = await services.store.placeEverSaved()
        guard !saved else { return }
        do {
            for kept in [ServiceSite.cn.origin, ServiceSite.global.origin, ServiceOrigin.formerDefault] {
                if try services.vault.read(kept.key) != nil { return }
            }
        } catch {
            return
        }
        await services.store.setOrigin(ServiceSite.forNewInstall(language: language()).address)
    }

    /// Teleply's own service moved from its IP to its domain (docs/handoff-domain.md), and the relay answers on both
    /// for the same accounts. Once on each phone: one on the IP (saved, or nothing saved while the IP was the default)
    /// goes to the default again, and its sign-in moves from the IP's keychain entry to the domain's, so nobody signs
    /// in again. The place, drafts and records stay: they belong to the sign-in, not the address, and push and island
    /// tokens belong to the account on the relay. A keychain that cannot be read now (locked since the phone started)
    /// leaves the move for the next launch. Once done, an address set by hand under 开发者选项, the IP too, stays.
    func moveToDomain() async {
        let place = await services.store.place()
        guard !place.movedToDomain else { return }
        let former = ServiceOrigin.formerDefault, next = services.defaultOrigin
        let onFormer = place.origin.isEmpty || (try? ServiceOrigin(place.origin)) == former
        if onFormer, next != former {
            do {
                if let cookie = try services.vault.read(former.key) {
                    // A sign-in the domain has already (tried there by hand) is the newer one.
                    if try services.vault.read(next.key) == nil { try services.vault.write(next.key, cookie) }
                    try services.vault.write(former.key, nil)
                }
            } catch {
                return
            }
        }
        await services.store.setMovedToDomain(origin: onFormer ? "" : place.origin)
    }

    /// Where the app stands at launch (web account page): not signed in → 登录; signed in → the computer used last
    /// when it is online, the only computer when there is one, otherwise 我的电脑. A service out of reach stays on
    /// 登录 with why.
    func restore(_ g: Int, resumeSession: Bool = true) async throws {
        let config: AccountConfig
        do {
            config = try await client.accountConfig()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard current(g) else { return }
            screen = .login
            self.error = "连不上服务器，请检查网络后重试。"
            return
        }
        guard current(g) else { return }
        voiceEnabled = config.voiceEnabled
        serverVersion = config.version
        noteSignup(config)
        screen = .login
        guard resumeSession else { pendingRestore = nil; return }
        let place = pendingRestore
        if let saved = place?.device, !saved.isEmpty { device = Computer(id: saved, label: "待核对电脑", connectable: false) }
        if let saved = place?.chat, !saved.isEmpty { chat = Chat(id: saved, title: place?.title ?? "") }
        let account: Account
        do {
            account = try await client.account()
        } catch let failure as ServiceFailure where failure.status == 401 {
            // Not signed in: 登录. Signed in before on this phone: it ran out, and the place is kept for after.
            guard current(g) else { return }
            expired = device != nil
            return
        }
        guard current(g) else { return }
        let wanted = place?.device ?? ""
        let found = account.devices.first { $0.id == wanted } ?? (wanted.isEmpty && account.devices.count == 1 ? account.devices.first : nil)
        let kept = place?.scope ?? ""
        let scope = kept.isEmpty ? services.newScope() : kept
        self.account = account
        self.scope = scope
        device = nil
        absent = found?.id
        clearReading()
        screen = .devices
        expired = false
        if let found, found.connectable {
            try await client.select(device: found.id)
            guard current(g) else { return }
            let known = await cachedSources(scope: scope, device: found.id)
            let stored = await rememberedListSource(scope: scope, device: found.id)
            guard current(g) else { return }
            listSource = fittedListSource(stored ?? "all", known: known, multi: agentCatalog.snapshotIfAny(for: found.id)?.multiList ?? true)
            device = found
            screen = .chats
            sources = SourceInfo(device: found.id, apps: known, loading: true, cached: known != nil)
            loadTree(force: true)
            if found.id == wanted, let saved = place?.chat, !saved.isEmpty {
                try await readChat(g, Chat(id: saved, title: (place?.title ?? "").isEmpty ? "对话" : place?.title ?? ""))
            } else {
                try await loadChats(g)
            }
            if found.id != wanted { await persistSelection(scope: scope, device: found.id) }
        }
        pendingRestore = nil
    }

    /// 登录 with the account name or email and the password; the password is used once and not kept.
    public var rememberedAccount: String {
        fixture ? "" : groupingDefaults.string(forKey: "teleply.account." + origin.key) ?? ""
    }

    public func login(name: String, password: String) {
        operation { [weak self] g in try await self?.signIn(g, name: name, password: password) }
    }

    func signIn(_ g: Int, name: String, password: String) async throws {
        do {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !password.isEmpty else { throw ReadFailure("请输入账号与密码。") }
            do {
                try await client.login(name: name, password: password)
            } catch let failure as ServiceFailure where failure.isBadLogin {
                // 账号或密码错误 on 中国大陆 or 海外: the account may be on the other site (shared contract 12-07, item 7).
                // One try there per tap; whatever stops it, only the first site's own words are said.
                guard let other = await otherSiteTakes(name: name, password: password) else { throw failure }
                guard current(g) else { return }
                try await enterSite(g, other.origin, resumeSession: false)
                guard current(g) else { return }
                try await signedIn(g, identifier: name)
                guard current(g) else { return }
                say(other == .global ? "你的账号在海外站，已经切换过去" : "你的账号在中国大陆站，已经切换过去")
                return
            }
            guard current(g) else { return }
            try await signedIn(g, identifier: name)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 登录 failed (a wrong password or a lost connection): ask /account/config again while 注册 is unknown.
            signupAfterFailedLogin()
            throw error
        }
    }

    /// 登录's second try (shared contract 12-07, item 7): only from 中国大陆 or 海外, never from an address set by hand
    /// or in the local demo, with the same name and password, waiting at most otherSiteDeadline seconds. The site that
    /// took the sign-in (RelayClient.login has kept it in the keychain under that site's address); nil when it did not,
    /// whatever the reason (its own 账号或密码错误, no answer in time, no network, a limit).
    func otherSiteTakes(name: String, password: String) async -> ServiceSite? {
        guard !fixture, let here = ServiceSite.of(origin) else { return nil }
        let other = here.other
        let probe = RelayClient(origin: other.origin, transport: services.transport, vault: services.vault)
        do {
            try await probe.login(name: name, password: password, deadline: Self.otherSiteDeadline)
            return other
        } catch {
            return nil
        }
    }

    /// How long 登录's second try waits for the other site, in seconds (shared contract 12-07, item 7).
    static let otherSiteDeadline: TimeInterval = 8

    /// The relay gave a sign-in (登录, or 验证 and 保存密码 with the emailed code): back where the app was when the same
    /// account came back after its sign-in ran out, otherwise 我的电脑.
    func signedIn(_ g: Int, identifier: String? = nil) async throws {
        let account = try await client.account()
        guard current(g) else { return }
        if account.plan == "pro", !fixture {
            let config = try? await client.accountConfig()
            guard current(g) else { return }
            voiceEnabled = config?.voiceEnabled ?? false
        }
        let remembered = (identifier ?? (forms.email.isEmpty ? account.email : forms.email)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !fixture && !remembered.isEmpty { groupingDefaults.set(remembered, forKey: "teleply.account." + origin.key) }
        forms.reset()
        // A computer id belongs to exactly one account: the same computer means the same account came back.
        let previousDevice = device, previousChat = chat
        let sameOwner = expired && previousDevice != nil && account.devices.contains { $0.id == previousDevice?.id }
        let scope = sameOwner ? self.scope : services.newScope()
        if sameOwner, let verified = account.devices.first(where: { $0.id == previousDevice?.id }) {
            self.account = account
            device = verified
            expired = false
            screen = previousChat != nil ? .reading : .chats
            if messages.isEmpty, verified.connectable {
                try await client.select(device: verified.id)
                guard current(g) else { return }
                if sources.device != verified.id {
                    let known = await cachedSources(scope: scope, device: verified.id)
                    let stored = await rememberedListSource(scope: scope, device: verified.id)
                    guard current(g) else { return }
                    listSource = fittedListSource(stored ?? "all", known: known, multi: agentCatalog.snapshotIfAny(for: verified.id)?.multiList ?? true)
                    sources = SourceInfo(device: verified.id, apps: known, loading: true, cached: known != nil)
                }
                if knownApps == nil || sources.failed != nil { loadTree(force: true) }
                if let previousChat { try await readChat(g, previousChat) } else { try await loadChats(g) }
            }
        } else {
            clearAll()
            self.account = account
            self.scope = scope
            screen = .devices
        }
        requestVoiceRenewal()
        await persistSelection(scope: scope, device: sameOwner ? previousDevice?.id ?? "" : "",
                               chat: sameOwner ? previousChat?.id ?? "" : "", title: sameOwner ? previousChat?.title ?? "" : "")
    }

    /// 退出登录 (web account menu): the service forgets the sign-in and this phone's 遥应通知, this phone its cookie
    /// and where it was.
    public func logout() {
        operation { [weak self] g in
            guard let self else { return }
            await self.signOut(g)
        }
    }

    /// 退出登录's steps, in order. 服务所在地 runs them too before it moves a signed-in phone to the other site
    /// (switchSite; shared contract 12-07, item 3: changing sites is signing out, then signing in there).
    func signOut(_ g: Int) async {
        await pushSignOut()
        try? await client.logout()
        forgetUnsent()
        if !fixture { services.share?.forget() }
        // 退出登录 leaves nothing of the answer caches on this phone (§7).
        AnswerCaches.clearAll(caches: WorkspaceModel.cachesRoot)
        await persistSelection(scope: scope, device: "")
        guard current(g) else { return }
        agentCatalog.forget()
        clearAll()
        screen = .login
    }

    // MARK: 我的电脑

    /// 我的电脑, read again; the computer in use stays unless the account no longer has it.
    public func showComputers() {
        operation { [weak self] g in
            guard let self else { return }
            self.screen = .devices
            let account = try await self.client.account()
            guard self.current(g) else { return }
            if let device = self.device, !account.devices.contains(where: { $0.id == device.id }) {
                self.resetListRevision()
                self.device = nil
                self.chats = []
                self.clearReading()
            }
            self.account = account
        }
    }

    /// 连接: routes to this computer and shows its list. Another computer starts from its own apps (this phone's
    /// copy, else unknown), never the last one's.
    public func select(_ computer: Computer) {
        operation { [weak self] g in
            guard let self else { return }
            guard computer.connectable else { throw ReadFailure("电脑已离线，请稍后刷新。") }
            let same = self.sources.device == computer.id
            let known = same ? self.sources.apps : await self.cachedSources(scope: self.scope, device: computer.id)
            let stored = await self.rememberedListSource(scope: self.scope, device: computer.id)
            guard self.current(g) else { return }
            let filter = fittedListSource(stored ?? self.listSource, known: known, multi: self.agentCatalog.snapshotIfAny(for: computer.id)?.multiList ?? true)
            self.resetListRevision()
            // Old content goes before selecting, even if the new selection fails.
            self.delegationRevision += 1
            self.delegationInfer = nil
            self.delegationInferBusy = false
            self.delegationError = nil
            self.device = nil
            self.absent = computer.id
            self.chats = []
            self.clearReading()
            self.query = ""
            self.listCursor = nil
            self.listMore = false
            self.tree = [:]
            self.treeError = nil
            self.listSource = filter
            self.sources = SourceInfo(device: computer.id, apps: known, loading: true, cached: known != nil && !same)
            self.treeTask?.cancel()
            self.treeMore = [:]
            self.treeAt = nil
            try await self.client.select(device: computer.id)
            guard self.current(g) else { return }
            self.device = computer
            self.screen = .chats
            self.loadTree(force: true)
            await self.persistSelection(scope: self.scope, device: computer.id)
            try await self.loadChats(g)
        }
    }

    /// 重命名 a computer; the list is read again.
    public func renameDevice(_ computer: Computer, label: String) {
        operation { [weak self] g in
            guard let self else { return }
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { throw ReadFailure("请输入电脑名称。") }
            try await self.client.renameDevice(computer.id, label: label)
            let account = try await self.client.account()
            guard self.current(g) else { return }
            self.account = account
            if let device = self.device { self.device = account.devices.first { $0.id == device.id } ?? device }
        }
    }

    /// 移除: the computer loses remote access (its files stay); the list is read again.
    public func removeDevice(_ computer: Computer) {
        operation { [weak self] g in
            guard let self else { return }
            try await self.client.revokeDevice(computer.id)
            // 移除 leaves nothing kept of this computer's answers on the phone (§7).
            AnswerCaches.clearComputer(caches: WorkspaceModel.cachesRoot, computer: computer.id)
            let account = try await self.client.account()
            guard self.current(g) else { return }
            self.account = account
            if self.absent == computer.id { self.absent = nil }
            if self.device?.id == computer.id {
                self.resetListRevision()
                self.device = nil
                self.chats = []
            }
        }
    }

    // The relay supplies reachability, not a disconnect timestamp. Keep only the last
    // affirmative observation in this login, never the time an offline reply arrived.
    private func recordReachable(_ latest: Account) {
        let read = Date()
        lastReachable = lastReachable.filter { key, _ in latest.devices.contains { $0.id == key } }
        for computer in latest.devices where computer.connectable { lastReachable[computer.id] = read }
    }

    public func lastOnline(_ computer: Computer) -> Date? {
        computer.connectable ? nil : lastReachable[computer.id]
    }

    /// Both the switcher and the current chat use these values. Never change the selected
    /// computer or reset a conversation because a network read failed.
    public func refreshDevicePresence() async {
        guard foreground, !expired, !fixture, let previous = account, !readingPresence,
              Date().timeIntervalSince(lastPresenceRead ?? .distantPast) >= 3 else { return }
        readingPresence = true
        defer { readingPresence = false }
        let site = origin, owner = scope, generation = clientGeneration
        guard let latest = try? await client.account(), !Task.isCancelled, foreground,
              !expired, !fixture, origin == site, scope == owner, clientGeneration == generation,
              latest.email == previous.email, account == previous else { return }
        lastPresenceRead = Date()
        if previous != latest { account = latest } else { recordReachable(latest) }
        if var selected = device {
            if let current = latest.devices.first(where: { $0.id == selected.id }) {
                if current != selected { device = current }
            } else if selected.connectable {
                selected.connectable = false
                device = selected
            }
        }
    }

    func pollDevices(_ on: Bool) {
        guard on else {
            devicePoll?.cancel()
            devicePoll = nil
            lastPresenceRead = nil
            return
        }
        guard devicePoll == nil else { return }
        devicePoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let pacer = self?.services.pacer else { return }
                do { try await pacer.wait(.seconds(15)) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.refreshDevicePresence()
            }
        }
    }

    // MARK: The phone, the service and the demo

    /// Renews connections once per return from the background, before foreground callbacks start requests.
    public func willComeToFront() {
        guard !foreground, !renewedSinceBackground else { return }
        if let connections = client.transport as? any RelayConnectionFlushing {
            for pool in ConnectionPool.allCases {
                connections.flushConnections(pool, because: .foreground)
            }
        }
        renewedSinceBackground = true
    }

    /// The app came to the front or went to the background (not a brief pull of Control Center).
    public func setForeground(_ active: Bool) {
        if !active, sayBox.words?.stage == .counting { sayBox.go() }
        if active { recording?.resume() } else { recording?.background() }
        if active && !foreground {
            willComeToFront()
            Task { [weak self] in await self?.refreshDevicePresence() }
            // 12-10: back at the front, a missing assistant list is asked for at once, not after the 30 s wait; an ask
            // left from before going away (its connection just flushed) does not hold the new one up.
            agentsAskedAt = nil
            agentsAsking = false
        }
        if active { sharedWaiting = true } else { renewedSinceBackground = false }
        foreground = active
        if active { requestVoiceRenewal() } else { voiceRenewal?.cancel() }
        if !active {
            Task { await conversation.flushDraft() }
            Task { await leaveDesk() }
        }
        // Back at the front on 登录: ask again if 注册 was never known or its answer is ten minutes old (design 11-29).
        if active, screen == .login { signupPageShown() }
        live()
    }

    /// Binds what should be running to what is shown: the open conversation's live connection, the list's 10 s
    /// read and 我的电脑's 15 s read, the new conversations' looks, all only in the foreground. Off a conversation,
    /// the workspace holds the new conversation's draft ("@new"). A new conversation's page has no state yet:
    /// drafts only.
    public func live() {
        let place = (conversation.key, workspace.key)
        let owner = device.map { ChatKey(scope: scope, device: $0.id, app: "@desk", chat: "all") }
        if owner != homeOwner {
            sayBox.clear()
            awayRows = []
            putAwayTimer?.cancel()
            putAwayNow = nil
            placeOf = [:]
            homeOwner = owner
        }
        shelf.bind(scope: scope, device: device?.id ?? "", store: !fixture)
        syncCatalog()
        var key: ChatKey?
        if screen == .reading, !expired, let device, let chat { key = ChatKey(scope: scope, device: device.id, app: app, chat: chat.id) }
        let newPage = isNewPage(key?.chat)
        pollList(foreground && listShown && device != nil && !expired)
        pollListRevision(foreground && listShown && device != nil && !expired)
        pollDevices(foreground && account != nil && !expired && !fixture)
        directoryQuota.bind(self, active: foreground && !expired)
        conversation.bind(key, client: client, clientGeneration: clientGeneration, active: foreground && !newPage && !pageOpening, synthetic: fixture) { [weak self] frame, key in
            self?.apply(frame, for: key)
        }
        let draft = device.flatMap { device in expired ? nil : ChatKey(scope: scope, device: device.id, app: app, chat: key?.chat ?? "@new") }
        workspace.bind(draft, client: client, clientGeneration: clientGeneration, synthetic: fixture)
        jobs.bind(scope: scope, device: expired ? nil : device?.id, client: client, synthetic: fixture)
        jobs.setForeground(foreground)
        jobs.onScreen = newPage ? key?.chat : nil
        let linked = expired || fixture && !demoHome ? nil : device?.id
        desk.bind(device: linked, client: client, foreground: foreground, place: linked.map { [origin.header, scope, $0].joined(separator: " ") } ?? "")
        desk.look(key.map { newPage || linked == nil ? "" : $0.app + ":" + $0.chat } ?? "")
        if foreground, !newPage, let key { noticesPast([key.app + ":" + key.chat]) }
        placeUnsent()
        adoptShared()
        // SwiftUI can draw a new page in the middle of one of these changes, just before the new value stands. What is drawn there keeps
        // the old one, and nobody tells it (12-30: the plus of a conversation belonged to the draft of the main page, and its photos went
        // away as they came). So everything is said once more: now, and after the reads that began here have said the first thing.
        guard place != (conversation.key, workspace.key) else { return }
        conversation.tellAgain()
        workspace.tellAgain()
        Task {
            conversation.tellAgain()
            workspace.tellAgain()
        }
    }

    /// The window grew into two columns (the list beside the conversation) or came back to one page. The layout is
    /// the view's; what changes here is what runs: beside an open conversation the list's 10 s read runs too.
    public func setSideBySide(_ on: Bool) {
        guard sideBySide != on else { return }
        sideBySide = on
        live()
    }

    /// The conversation list is on screen: the page itself, or the left column beside an open conversation.
    var listShown: Bool { screen == .chats || (sideBySide && screen == .reading) }

    /// The list's own action is running (beside a conversation, the conversation's work does not hold the 10 s read).
    var listBusy: Bool { busyLanes.contains(.list) }

    /// The 10 s list read waits while the list's own action or a page action runs; beside a conversation it keeps
    /// running while that conversation loads.
    var listPollHeld: Bool { busyLanes.contains(.page) || busyLanes.contains(.list) }

    /// What the list disables its rows and chips for: its own actions and page actions, or on a phone whatever is
    /// under way. A conversation loading beside it leaves the list usable.
    public var listPageBusy: Bool { sideBySide ? listPollHeld : busy && !listRefreshing }

    /// 外观: 跟随系统 / 浅色 / 深色.
    public func setAppearance(_ value: String) {
        theme = value
        guard !fixture else { return }
        Task { await services.store.setTheme(value) }
    }

    /// 连接这个服务 (开发者选项 → 服务地址): only a service that answers replaces the one in use, and the app then
    /// starts on it as at launch. One out of reach keeps the page with why.
    public func connect(_ address: String) {
        operation { [weak self] g in
            guard let self else { return }
            let next = try ServiceOrigin(address)
            let probe = RelayClient(origin: next, transport: self.services.transport, vault: self.services.vault)
            do {
                _ = try await probe.accountConfig()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ReadFailure("连不上这个服务，请检查地址和网络后重试。")
            }
            let saved = (try? ServiceOrigin(await self.services.store.place().origin)) ?? self.services.defaultOrigin
            if saved != next { await self.services.store.setOrigin(next.header) }
            try await self.begin(g)
        }
    }

    /// 服务所在地 (shared contract 12-07, items 3 and 6), on 登录 and under 服务地址: [origin] is the address of 中国大陆 or
    /// 海外; any other address is ignored here (连接这个服务 takes those). As with 连接这个服务, only a site that answers
    /// /account/config replaces the one in use, and one that does not keeps the page with why. Signed in, the phone then
    /// signs out first, the way 退出登录 does (item 3: changing sites is signing out, then signing in there); a site
    /// that did not answer leaves the sign-in as it was. The app then starts on the new site as at launch: with the
    /// sign-in kept for it, if any, and on 登录 with the email last used there (rememberedAccount). The site in use asks
    /// nothing, unless the local demo is open.
    public func switchSite(to origin: String) {
        guard let next = try? ServiceOrigin(origin), let site = ServiceSite.of(next), fixture || next != self.origin else { return }
        operation { [weak self] g in
            guard let self else { return }
            let probe = RelayClient(origin: next, transport: self.services.transport, vault: self.services.vault)
            do {
                _ = try await probe.accountConfig()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ReadFailure(site == .global ? "连不上海外站，请检查网络后重试。" : "连不上中国大陆站，请检查网络后重试。")
            }
            if self.account != nil, !self.fixture {
                await self.signOut(g)
                guard self.current(g) else { return }
            }
            try await self.enterSite(g, next, resumeSession: true)
        }
    }

    /// Onto [next], an address that has just answered: saved the way 连接这个服务 saves one (setOrigin, so the saved
    /// computer and conversation, which belong to the old address, go), then the app starts on it as at launch, 登录
    /// staying on screen if it is there. [resumeSession] false: no kept sign-in is used and 登录 waits there (登录's
    /// second try then goes on with signedIn).
    func enterSite(_ g: Int, _ next: ServiceOrigin, resumeSession: Bool) async throws {
        let saved = (try? ServiceOrigin(await services.store.place().origin)) ?? services.defaultOrigin
        if saved != next { await services.store.setOrigin(next.header) }
        try await begin(g, resumeSession: resumeSession, stayOnLogin: true)
    }

    /// 打开本地示例 (开发者选项): fixed data, no real service, nothing saved; 登录 accepts anything.
    public func openDemo() { openDemo(transport: services.demo()) }

    func openDemo(transport: any RelayTransport) {
        cancelWork()
        clearAll()
        fixture = true
        sampleLast = nil
        scope = "fixture"
        serverVersion = "fixture"
        forgetSignup()
        useClient(RelayClient(origin: services.defaultOrigin, transport: transport, vault: MemoryCookieVault()))
        screen = .login
        live()
    }

    public func leaveDemoForLogin() {
        guard fixture else { return }
        operation { [weak self] g in try await self?.begin(g, resumeSession: false) }
    }

    /// The system back (or the page's own 返回).
    public func back() {
        switch screen {
        case .login where fixture:
            relaunch()
        case .reading:
            // The navigation stack pops at once, so the screen changes now; the page keeps what it showed until its
            // slide-out is over, unless it is opened again meanwhile.
            screen = .chats
            listJustRead = true
            if sideBySide { cancelReadingWork() }
            live()
            leaving?.cancel()
            leaving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled, self.screen != .reading else { return }
                self.clearReading()
            }
            operation(sideBySide ? .list : .page) { [weak self] g in
                guard let self else { return }
                defer { if self.current(g) { self.listRefreshing = false } }
                await self.persistSelection(scope: self.scope, device: self.device?.id ?? "")
                // Back in the list it is read again (web closeConv → loadConvs): a conversation made meanwhile shows.
                if self.chats.isEmpty { try await self.loadChats(g) } else { try? await self.mergeFirstPage(g) }
            }
            listRefreshing = true
        case .devices where device != nil:
            cancelWork()
            screen = .chats
            live()
        default:
            break
        }
    }

    /// 测一下连接 (开发者选项 → 诊断测速): one status read of the computer in use, as the web words the outcome. Its
    /// version also tells whether the computer was updated, which asks its assistant list again (handoff 3.2).
    public func checkStatus() async -> String {
        guard let device else { return "没有选择电脑" }
        do {
            let status = try await client.json(client.get(RelayClient.devicePath(device.id, "/api/status"), deadline: 10))
            let ui = status["ui_version"].string()
            let version = ui.isEmpty ? status["version"].string() : ui
            if !version.isEmpty, version != agentCatalog.version(for: device.id) {
                refreshAgents(device: device.id, force: true)
            }
            return "成功"
        } catch let failure as ServiceFailure {
            return "HTTP \(failure.status)"
        } catch let failure as URLError where failure.code == .timedOut {
            return "超过10秒"
        } catch {
            return "网络失败"
        }
    }

    /// The page's 重试.
    public func retry() {
        switch screen {
        case .devices: showComputers()
        case .chats: searchChats(query)
        case .reading: if let chat { open(chat) }
        case .login, .launch: if account == nil && !fixture { relaunch() }
        }
    }

    /// The list's own 重试: beside a conversation its failures are its own, not the page's.
    public func retryList() {
        if listError != nil { searchChats(query) } else { retry() }
    }
}
