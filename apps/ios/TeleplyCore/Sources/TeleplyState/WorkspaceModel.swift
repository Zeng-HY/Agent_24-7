import Foundation
import Observation
import TeleplyModel

/// Which action a pending one is, to refuse the same action twice while the first is unknown.
func actionIdentity(_ route: String, _ body: JSONValue) -> String {
    let id = ["question_id", "event_id", "call_id", "token", "tool_id", "title"].lazy.map { body[$0].string() }.first { !$0.isEmpty }
    return route + ":" + (id ?? body["kind"].string())
}

/// What 核对上次操作 says of a Claude desktop option whose reply was lost, from what Claude shows now.
func claudeChoiceCheck(_ raw: JSONValue, catalog: AgentCatalogSnapshot) -> String {
    pendingCards(app: "claude", raw: raw, catalog: catalog).isEmpty
        ? "电脑上已经没有在等的选项，上次的选择已处理。"
        : "电脑上的 Claude 还在等你选；上次那一下可能没送到，请再选一次。"
}

/// What goes with a conversation's next message and the source's own choices (Android WorkspaceController):
/// settings bound to the next message (Codex), the model, effort, mode and permission menus (Claude, DeepSeek)
/// with their lists kept on this phone, answers being chosen in the timeline's cards, actions posted to the
/// computer and their one-line results, Claude's timeline buttons.
@Observable
public final class WorkspaceModel {
    public internal(set) var key: ChatKey?
    public internal(set) var ready = false
    /// An action or a Claude setting is with the computer; one at a time.
    public internal(set) var busy = false
    public var error: String?
    /// The last action's one-line result (设置已绑定下一条消息…), for the composer's status line.
    public internal(set) var result = ""
    /// This conversation's saved workspace (Android "workspace" detail): settings and expected_settings bound to
    /// the next message, pending_action and action_history, the answers being chosen in its cards.
    public internal(set) var saved: JSONValue = [:]
    /// The menus' lists: source_catalog (Claude's or DeepSeek's models), permissions (DeepSeek), refreshing.
    public internal(set) var choices: JSONValue = [:]
    public internal(set) var choicesBusy = false
    public internal(set) var choicesError: String?
    /// Where each Claude timeline button stands (next-step box, task card), by card: pressing:label, done:what was
    /// done, error:why.
    public internal(set) var cards: [String: String] = [:]

    /// One Claude button at a time: its click waits for the computer's window.
    public var pressing: Bool { cards.values.contains { $0.hasPrefix("pressing:") } }

    // The panes (Android pane): "new" (新建对话), "files" (对话文件), "file" (a file's page) and "diff" (本轮差异);
    // a picker opens over the conversation or the new-conversation sheet: "chat" and "skill" (引用), "remote" (从电脑
    // 选择文件) and "file" (a computer file's page over it). [data] is what the open one lists.
    public internal(set) var pane: String?
    public internal(set) var picker: String?
    public internal(set) var paneBusy = false
    public internal(set) var paneError: String?
    public internal(set) var data: JSONValue = [:]
    /// What the new-conversation sheet lists (folders, models, permissions): this phone's copy first, the
    /// computer's when it comes (spec 4.4, 8.4).
    public internal(set) var newData: JSONValue = [:]
    public let newPlan = NewChatPlan()
    /// A line under the sheet: a list that did not come this time, or photos that could not follow a draft back.
    public internal(set) var newNote: String?
    /// A file page's text (text files) and its copy on this phone: a picture, a PDF, or another file the page shows
    /// itself (showsInPage), up to 20 MB.
    public internal(set) var fileText = ""
    /// What `/api/file/text` said about a cut text (§5.4): whether it is the start only, and the whole size.
    public internal(set) var fileTextTruncated = false
    public internal(set) var fileTextTotalSize: Int64 = 0
    public internal(set) var fileTextPaged = false
    public internal(set) var fileTextNextOffset: Int64?
    public internal(set) var fileTextLines = 0
    public internal(set) var fileTextChunks: [TextChunk] = []
    public internal(set) var fileTextChunkLoading = false
    public internal(set) var fileTextChunkError: String?
    public internal(set) var fileTextChunkInvalidOffset = false
    public internal(set) var fileTextSession = 0
    @ObservationIgnored var fileChunkTask: Task<Void, Never>?
    @ObservationIgnored var currentFileSpec: JSONValue?

    public var fileTextBarState: TextChunkBarState {
        textChunkBarState(everPaged: fileTextPaged, nextOffset: fileTextNextOffset, totalSize: fileTextTotalSize,
                          loading: fileTextChunkLoading, error: fileTextChunkError, invalidOffset: fileTextChunkInvalidOffset)
    }

    public internal(set) var preview: URL?
    /// A kept original on this phone (§7): it stays in the cache after the page goes, unlike [preview], which is a
    /// temporary copy deleted with the page.
    public internal(set) var previewFile: URL?
    /// The pictures the viewer is showing, in their order, and the one it opened at (§6.2); while the pane is "picture".
    public internal(set) var pictureFiles: [FileRef] = []
    public internal(set) var pictureIndex = 0
    /// Why a file page shows less than it could (its preview did not load); the file can still be saved.
    public internal(set) var fileNote = ""
    /// A copy for 保存到文件, 分享 or 快速查看 being downloaded, and how far it got (正在下载 37%).
    public internal(set) var transferring = false
    public internal(set) var transfer = ""
    /// The computer folder a file's page was opened from, as listed, for the way back.
    public internal(set) var folderListing: JSONValue = [:]
    /// 0.6.6: the box's / list and $ list for the conversation in use (WorkspaceModel+Suggestions).
    public internal(set) var suggestions = ComposerLists()
    @ObservationIgnored var suggestionReads: [ComposerTrigger.Kind: Task<Void, Never>] = [:]

    /// A first message sent: it becomes a job and the sheet is free again at once (web 10-16).
    @ObservationIgnored public var created: (NewJob) -> Void = { _ in }
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored var paneRead: Task<Void, Never>?
    @ObservationIgnored var paneGeneration = 0
    @ObservationIgnored var copyTask: Task<URL, any Error>?
    /// A file link in an answer being looked up among the conversation's files.
    @ObservationIgnored var linkRead: Task<Void, Never>?
    public internal(set) var resolvingFile: String?
    /// The sheet's lists by its workspace (kept on this phone as "new_lists").
    @ObservationIgnored var lists: [ChatKey: JSONValue] = [:]
    @ObservationIgnored var newReads: [String: Task<Void, Never>] = [:]
    /// The request id the sheet asks for as it opens (tests wait for it).
    @ObservationIgnored var newIDRead: Task<Void, Never>?
    /// The new conversation's request id being asked for, one per workspace.
    @ObservationIgnored var draftIDs: [ChatKey: Task<String, any Error>] = [:]
    /// The conversation's files as listed for an HTML page's own resources, read once per conversation.
    @ObservationIgnored var listing: (key: ChatKey, items: [JSONValue])?
    /// Uploads under way by their row's local id; removing the row stops its upload.
    @ObservationIgnored var uploadTasks: [String: Task<Void, Never>] = [:]
    /// The last of the large ones, and the last few of the others: whoever comes next goes up behind them.
    @ObservationIgnored var heavyLine: Task<Void, Never>?
    @ObservationIgnored var lightLine: [Task<Void, Never>] = []
    // A selection may still be copying from Photos when its page has disappeared.
    var attachmentImports: [ChatKey: UUID] = [:]
    @ObservationIgnored var importFailures: [ChatKey: String] = [:]
    public var importingAttachments: Bool { key.flatMap { attachmentImports[$0] } != nil }
    /// 诊断测速 (开发者选项): an upload's time and what it came to.
    @ObservationIgnored public var timed: (_ label: String, _ elapsed: Duration, _ outcome: String) -> Void = { _, _, _ in }

    /// After an action reached the source, so the conversation reads its state again.
    @ObservationIgnored public var changed: () -> Void = {}
    /// An approval or an answer the computer took (12-04: counts towards the App Store rating prompt).
    @ObservationIgnored public var answered: () -> Void = {}
    /// The actions that answer the assistant (approvals, questions, Claude's own choices), not settings.
    static let answerRoutes: Set<String> = ["codex/answer", "claude/choose", "deepseek/approval", "deepseek/answer", "generic/answer"]
    /// A state the computer sent back with an action (Claude settings), shown at once.
    @ObservationIgnored public var stateRead: (ChatKey, JSONValue) -> Void = { _, _ in }

    @ObservationIgnored let store: LocalStore?
    @ObservationIgnored let newID: @Sendable () -> String
    @ObservationIgnored var client: RelayClient?
    @ObservationIgnored var clientGeneration = -1
    /// The assistants of the computer in use, as AppModel last read them: this model's own copy (handoff 第三段), so
    /// its menus, actions, uploads and new-conversation fields never read the process-wide snapshot.
    @ObservationIgnored public internal(set) var catalog: AgentCatalogSnapshot = .builtin
    @ObservationIgnored var synthetic = false
    @ObservationIgnored var generation = 0
    @ObservationIgnored var read: Task<Void, Never>?
    @ObservationIgnored var choiceRead: Task<Void, Never>?
    @ObservationIgnored var work: Task<Void, Never>?
    @ObservationIgnored var cache: [ChatKey: JSONValue] = [:]
    /// The drafts of the assistants the panel can go to, being read.
    @ObservationIgnored var ahead: Task<Void, Never>?
    @ObservationIgnored var demo: [ChatKey: JSONValue] = [:]
    /// Whether each workspace belongs to the local demo (kept in memory) or a real computer (kept in the store).
    @ObservationIgnored var modes: [ChatKey: Bool] = [:]
    /// Workspace writes under way, one after another; each writes the latest value of its conversation.
    @ObservationIgnored var writing: Task<Void, Never>?
    /// Lists kept on this phone (0.8): Claude's model lists by conversation and the computer's latest; DeepSeek's.
    public internal(set) var catalogs: [String: JSONValue] = [:]
    @ObservationIgnored var catalogReadAt: [String: Date] = [:]
    @ObservationIgnored private var prefetchedCatalogs: Set<String> = []

    static let deepSeekListsFresh: TimeInterval = 86_400
    static let claudeListFresh: TimeInterval = 600
    public internal(set) var newOptionsCurrent = false
    /// The lists of a new conversation are being read.
    public internal(set) var newOptionsReading = false
    /// When an assistant's lists last came, and when the main page last asked for them; each on which connection.
    @ObservationIgnored var newReadAt: [ChatKey: (at: Int64, connection: Int)] = [:]
    @ObservationIgnored var newAskedAt: [ChatKey: (at: Int64, connection: Int)] = [:]
    /// The same for the folders of the assistants that list them apart (WorkspaceModel+Folders).
    var foldersCurrent = false
    var foldersReading = false
    @ObservationIgnored var foldersReadAt: [ChatKey: (at: Int64, connection: Int)] = [:]
    /// The folder wanted, while it is not known which of the computer's that is; the panel asks when there is none.
    public internal(set) var wish: FolderWish?
    /// The folder chosen on purpose since the panel opened, not the one it opened with: it goes along to another assistant.
    @ObservationIgnored var folderAim: FolderWish?
    /// Where the draft was to work before a wanted folder was taken over without the computer's word for it.
    @ObservationIgnored var folderBefore: (path: String, projectless: Bool, name: String)?
    static let newListFresh: Int64 = 600_000
    static let newListAgain: Int64 = 60_000

    func newListIsFresh(_ key: ChatKey) -> Bool { isRecent(newReadAt[key]) }
    func foldersAreFresh(_ key: ChatKey) -> Bool { isRecent(foldersReadAt[key]) }

    private func isRecent(_ last: (at: Int64, connection: Int)?) -> Bool {
        guard let last, last.connection == clientGeneration else { return false }
        return (0..<Self.newListFresh).contains(now() - last.at)
    }

    func isFresh(_ name: String, _ seconds: TimeInterval) -> Bool {
        guard let at = catalogReadAt[name] else { return false }
        return Date().timeIntervalSince(at) < seconds
    }

    init(store: LocalStore? = nil, newID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
         now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.store = store
        self.newID = newID
        self.now = now
    }

    /// Waits for reads and actions under way (tests).
    public func settle() async {
        await read?.value
        await choiceRead?.value
        await work?.value
        await paneRead?.value
        await linkRead?.value
        await paneRead?.value
        await newIDRead?.value
        for list in Array(newReads.values) { await list.value }
        for upload in Array(uploadTasks.values) { await upload.value }
        await writing?.value
    }

    /// See AppModel.live().
    func tellAgain() {
        withMutation(keyPath: \.key) {}
        withMutation(keyPath: \.ready) {}
        withMutation(keyPath: \.saved) {}
    }

    func bind(_ next: ChatKey?, client: RelayClient, clientGeneration: Int, synthetic: Bool) {
        if next == key && clientGeneration == self.clientGeneration { return }
        cancelFileLookup()
        // Only a source change inside the same sheet carries the steps along with the goal.
        if next?.scope != key?.scope || next?.device != key?.device || (next?.app != key?.app && pane != "new") {
            newPlan.reset()
        } else {
            newPlan.cancel()
        }
        read?.cancel()
        choiceRead?.cancel()
        paneRead?.cancel()
        for task in newReads.values { task.cancel() }
        newReads = [:]
        generation += 1
        paneGeneration += 1
        pane = nil
        picker = nil
        paneBusy = false
        paneError = nil
        data = [:]
        folderListing = [:]
        dropFile()
        pictureFiles = []
        pictureIndex = 0
        listing = nil
        newData = next.flatMap { lists[$0] } ?? [:]
        let g = generation
        key = next
        self.client = client
        self.clientGeneration = clientGeneration
        newOptionsReading = false
        newOptionsCurrent = next.map { $0.chat == "@new" && newListIsFresh($0) } ?? false
        foldersReading = false
        foldersCurrent = next.map { $0.chat == "@new" && foldersAreFresh($0) } ?? false
        forgetFolder()
        self.synthetic = synthetic
        ready = false
        busy = false
        error = nil
        result = ""
        saved = [:]
        choices = [:]
        choicesBusy = false
        choicesError = nil
        cards = [:]
        guard let next else { return }
        let sameDraft = modes[next] == synthetic
        modes[next] = synthetic
        // A new conversation's draft that this phone holds in memory, lists and all, stands there at once: when the panel goes to another
        // assistant, none of its rows is empty in between, and its words keep the keyboard.
        if sameDraft, next.chat == "@new", let draft = cache[next], synthetic || lists[next] != nil {
            read = nil
            stand(next, draft)
            return
        }
        read = Task { [weak self] in
            guard let self else { return }
            var stored = await self.kept(next, synthetic: synthetic)
            // The sheet's lists of last time, so it opens with them; the computer's come in behind.
            if next.chat == "@new", !synthetic { await self.takeLists(next) }
            // Claude's model lists of last time, this conversation's and the computer's latest, for the model menu.
            if next.app == "claude" && !synthetic {
                for (name, owner) in [(self.catalogKey(next), next), (self.lastCatalogKey(next), self.lastCatalog(next))] where self.catalogs[name] == nil {
                    if let text = await self.store?.detail(scope: owner.scope, device: owner.device, app: owner.app, chat: owner.chat, kind: "claude_catalog") {
                        self.catalogs[name] = jsonValue(text)
                    }
                }
            }
            guard g == self.generation else { return }
            // Any in-process draft may have acquired files or a request id
            // during the store read. Only an interrupted launch lacks a live copy.
            if sameDraft, let latest = self.cache[next], next.chat == "@new" || latest.has("uploads") {
                stored = latest
            }
            self.stand(next, stored)
        }
    }

    private func stand(_ next: ChatKey, _ stored: JSONValue) {
        cache[next] = stored
        saved = stored
        newData = lists[next] ?? [:]
        ready = true
        if let problem = importFailures.removeValue(forKey: next) { error = problem }
        loadAgentChoices()
    }

    /// What this phone wrote down of [next].
    private func kept(_ next: ChatKey, synthetic: Bool) async -> JSONValue {
        var stored: JSONValue
        if synthetic {
            stored = demo[next] ?? [:]
        } else {
            let text = await store?.detail(scope: next.scope, device: next.device, app: next.app, chat: next.chat, kind: "workspace")
            stored = text.map(jsonValue) ?? [:]
        }
        // An upload the app stopped in the middle of did not finish; it says so instead of waiting forever.
        if stored["uploads"].array.contains(where: { ["uploading", "checking"].contains($0["status"].string()) }), case .object(var fields) = stored {
            fields["uploads"] = .array(stored["uploads"].array.map { row in
                guard ["uploading", "checking"].contains(row["status"].string()), case .object(var upload) = row else { return row }
                upload["status"] = "failed"
                upload["error"] = "上传中断，请重新选择文件"
                return .object(upload)
            })
            stored = .object(fields)
        }
        return stored
    }

    /// The panel's lists as this phone wrote them down, unless they are in memory already.
    private func takeLists(_ next: ChatKey) async {
        guard lists[next] == nil,
              let text = await store?.detail(scope: next.scope, device: next.device, app: next.app, chat: next.chat, kind: "new_lists"),
              lists[next] == nil else { return }
        lists[next] = jsonValue(text)
    }

    /// The panel stands, and can go to any of [apps]: what this phone keeps of their drafts and lists is read before anybody asks for it.
    public func readAhead(_ apps: [String]) {
        guard let key, key.chat == "@new", ready else { return }
        let synthetic = synthetic
        ahead?.cancel()
        ahead = Task { [weak self] in
            for app in apps where app != key.app {
                guard let self, !Task.isCancelled else { return }
                await self.readAhead(ChatKey(scope: key.scope, device: key.device, app: app, chat: "@new"), synthetic: synthetic)
            }
        }
    }

    private func readAhead(_ next: ChatKey, synthetic: Bool) async {
        func free() -> Bool { modes[next] == nil || modes[next] == synthetic }
        guard free() else { return }
        if !synthetic { await takeLists(next) }
        if lists[next] == nil { lists[next] = [:] }
        guard cache[next] == nil else { return }
        let draft = await kept(next, synthetic: synthetic)
        // It may have been opened or written to meanwhile.
        guard cache[next] == nil, free() else { return }
        modes[next] = synthetic
        cache[next] = draft
    }

    func loadAgentChoices() {
        guard let key, let client, key.chat != "@new", !catalog.isLegacy(key.app),
              catalog.caps(key.app).settings.contains(where: { ["model", "permission"].contains($0) }) else { return }
        let g = generation
        choiceRead = Task {
            do {
                let reply = try await client.agentChoices(device: key.device, agent: key.app, chat: key.chat)
                guard generation == g else { return }
                choices = reply
            } catch {
                guard generation == g else { return }
                choices = [:]
                if (error as? ServiceFailure)?.status != 404 { self.error = describe(error) }
            }
        }
    }

    public func chooseAgent(_ kind: String, value: String, effort: String = "", confirmed: Bool = false) {
        guard let key, let client, ready, !busy, !catalog.isLegacy(key.app),
              catalog.caps(key.app).settings.contains(kind), choices[kind].isObject else { return }
        if kind == "permission", !confirmed,
           choices[kind]["options"].array.contains(where: { $0["value"].string() == value && $0["confirm"].bool() }) { return }
        var body: [String: JSONValue] = ["id": .string(key.chat), "kind": .string(kind),
                                         "value": .string(value), "confirmed": .bool(confirmed)]
        if !effort.isEmpty { body["effort"] = .string(effort) }
        let payload: JSONValue = .object(body)
        busy = true
        error = nil
        let g = generation
        work = Task {
            defer { if generation == g { busy = false } }
            do {
                let reply = try await client.agentChoose(device: key.device, agent: key.app, body: payload)
                guard generation == g else { return }
                choices = reply["choices"]
                result = reply["message"].string()
            } catch {
                guard generation == g else { return }
                if (error as? ServiceFailure)?.status == 404 { choices = [:] }
                else { self.error = describe(error) }
            }
        }
    }

    func current(_ key: ChatKey) -> JSONValue {
        cache[key] ?? [:]
    }

    /// Keeps [value] as [key]'s workspace now and writes it after the writes under way; the last write always
    /// carries the latest value, so fast edits never land out of order.
    func keep(_ key: ChatKey, _ value: JSONValue) {
        cache[key] = value
        if self.key == key { saved = value }
        let previous = writing
        let synthetic = modes[key] ?? self.synthetic
        writing = Task { [weak self] in
            await previous?.value
            guard let self, let latest = self.cache[key] else { return }
            if synthetic {
                self.demo[key] = latest
            } else {
                await self.store?.setDetail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "workspace", value: jsonText(latest))
            }
        }
    }

    /// Keeps [value] and waits until it is written.
    func persist(_ key: ChatKey, _ value: JSONValue) async {
        keep(key, value)
        await writing?.value
    }

    /// An answer being chosen in a card, or a field of the new conversation's draft: kept at once, written behind
    /// (Android edit). Refused only while an action or a create of this conversation is with the computer.
    public func edit(_ field: String, _ value: JSONValue) {
        guard let key, ready, !busy else { return }
        var next = current(key).object
        next[field] = value
        keep(key, .object(next))
    }

    // MARK: What goes with the next message

    /// A model, effort or mode picked from a Codex chip: bound to the next message, checked by Codex against
    /// [expected] (what the conversation had when it was picked).
    public func selectSettings(_ settings: JSONValue, expected: JSONValue, notice: String? = nil) {
        guard let key else { return }
        var next = current(key).object
        next["settings"] = settings
        next["expected_settings"] = expected
        result = notice ?? "设置已绑定下一条消息，尚未发送"
        keep(key, .object(next))
    }

    /// The model, effort and mode bound to the next message, and what they were chosen against (Codex).
    public func boundSettings() -> JSONValue {
        guard let key else { return [:] }
        let saved = current(key)
        var bound: [String: JSONValue] = [:]
        if saved["settings"].isObject { bound["settings"] = saved["settings"] }
        if saved["expected_settings"].isObject { bound["expected_settings"] = saved["expected_settings"] }
        return .object(bound)
    }

    /// What a send carries besides its words: the pictures (by their ids on the computer), the references and the
    /// other files, and the bound settings. Refuses while a file is still going up or failed (spec 8.1).
    public func sendExtras() throws -> JSONValue {
        guard let key else { throw ReadFailure("没有活动会话") }
        guard ready else { throw ReadFailure("附件和设置仍在恢复，请稍候") }
        guard !importingAttachments else { throw ReadFailure("附件和设置仍在恢复，请稍候") }
        let saved = current(key)
        guard Self.attachmentCount(saved) <= Self.attachmentLimit else { throw ReadFailure(Self.attachmentLimitMessage) }
        let uploads = saved["uploads"].array
        let pictures = uploads.filter { $0["image"].bool() }
        guard pictures.reduce(Int64(0), { $0 + $1["meta"]["original_size"].int64() }) <= 50 * 1024 * 1024 else { throw ReadFailure("图片合计不能超过50MB") }
        guard uploads.allSatisfy({ $0["status"].string() == "ready" }) else { throw ReadFailure("存在未完成或失败的附件，请重选或移除后再发送") }
        var extras: [String: JSONValue] = [
            "attachments": .array(pictures.map { $0["meta"]["id"] }),
            "references": .array(saved["references"].array + uploads.filter { !$0["image"].bool() }.map { $0["meta"] }),
        ]
        for (name, value) in boundSettings().object { extras[name] = value }
        return .object(extras)
    }

    /// What went with a send leaves the card: its files and references, and the settings, which bound that one
    /// message only (the chips show the computer's again). Its receipt now takes the status line.
    func clearSent(_ key: ChatKey, _ extras: JSONValue) {
        let saved = current(key)
        let sent = Set((extras["attachments"].array.map { $0.string() } + extras["references"].array.map { $0["id"].string() })
            .filter { !$0.isEmpty })
        for row in saved["uploads"].array where sent.contains(row["meta"]["id"].string()) { dropPreview(row["preview"].string()) }
        var next = saved.object
        next["uploads"] = .array(saved["uploads"].array.filter { !sent.contains($0["meta"]["id"].string()) })
        next["references"] = .array(saved["references"].array.filter { !sent.contains($0["id"].string()) })
        if extras.has("settings") {
            next["settings"] = nil
            next["expected_settings"] = nil
        }
        if self.key == key { result = "" }
        keep(key, .object(next))
    }

    /// 恢复提交快照: what a send carried, back on the card: its references, its pictures (checked on the computer;
    /// one it no longer has says so and is never left out quietly), its settings.
    func restoreSent(_ key: ChatKey, _ body: JSONValue) throws {
        guard self.key == key, ready else { throw ReadFailure("当前会话已变化，未恢复附件") }
        let saved = current(key)
        guard saved["uploads"].array.isEmpty && saved["references"].array.isEmpty else { throw ReadFailure("已有新附件或引用，请先处理它们，再恢复提交快照") }
        let pictures = body["attachments"].array.map { $0.string() }
        var next = saved.object
        next["references"] = .array(body["references"].array)
        next["uploads"] = .array(pictures.map { id -> JSONValue in
            ["local": .string(newID()), "name": "恢复的图片", "image": true, "status": "checking", "meta": ["id": .string(id)]]
        })
        if body["settings"].isObject { next["settings"] = body["settings"] }
        if body["expected_settings"].isObject { next["expected_settings"] = body["expected_settings"] }
        keep(key, .object(next))
        guard !pictures.isEmpty, let client else { return }
        Task { [weak self] in
            let found = (try? await client.detail(device: key.device, route: "codex/attachments", query: [("id", key.chat), ("ids", pictures.joined(separator: ","))]))?["items"].array ?? []
            guard let self, self.key == key else { return }
            let now = self.current(key)
            var fields = now.object
            fields["uploads"] = .array(now["uploads"].array.map { row in
                guard row["status"].string() == "checking", case .object(var upload) = row else { return row }
                if let meta = found.first(where: { $0["id"].string() == row["meta"]["id"].string() }) {
                    upload["status"] = "ready"
                    upload["meta"] = meta
                    upload["name"] = meta["name"]
                } else {
                    upload["status"] = "failed"
                    upload["error"] = "原图片无法恢复，请重选或移除；不会省略附件发送"
                }
                return .object(upload)
            })
            self.keep(key, .object(fields))
        }
    }

    // MARK: The chips' lists (spec 8.4, B17)

    func catalogKey(_ key: ChatKey) -> String { "claude|\(key.scope)|\(key.device)|\(key.chat)" }
    func lastCatalogKey(_ key: ChatKey) -> String { "claude-last|\(key.scope)|\(key.device)" }
    func lastCatalog(_ key: ChatKey) -> ChatKey { ChatKey(scope: key.scope, device: key.device, app: "@catalog", chat: "claude") }

    /// What the menus showed last (web savedCatalog): this conversation's list, or the latest on the same model
    /// with its picks unknown; DeepSeek's models and permissions as read last.
    func remembered(_ key: ChatKey, model: String) -> [String: JSONValue] {
        var shown: [String: JSONValue] = [:]
        if key.app == "claude" {
            if let own = catalogs[catalogKey(key)] {
                shown["source_catalog"] = own
            } else if !model.isEmpty, let last = catalogs[lastCatalogKey(key)], last["model_id"].string() == model {
                var borrowed = last.object
                borrowed["fast"] = .array(last["fast"].array.map { row in
                    var fields = row.object
                    fields["selected"] = .null
                    return .object(fields)
                })
                borrowed["effort"] = .array(last["effort"].array.map { row in
                    var fields = row.object
                    fields["selected"] = false
                    if fields["range"]?.isObject == true, case .object(var range)? = fields["range"] {
                        range["value"] = .null
                        fields["range"] = .object(range)
                    }
                    return .object(fields)
                })
                borrowed["borrowed"] = true
                shown["source_catalog"] = .object(borrowed)
            }
        }
        if key.app == "deepseek" {
            if let models = catalogs["deepseek-models|\(key.device)"] { shown["source_catalog"] = models }
            if let permissions = catalogs["deepseek-permissions|\(key.device)"] { shown["permissions"] = permissions }
        }
        return shown
    }

    func keepCatalog(_ key: ChatKey, _ catalog: JSONValue) async {
        var own = catalog.object
        own["borrowed"] = nil
        own["cached"] = nil
        let value = JSONValue.object(own)
        catalogs[catalogKey(key)] = value
        catalogs[lastCatalogKey(key)] = value
        guard !synthetic else { return }
        let last = lastCatalog(key)
        await store?.setDetail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "claude_catalog", value: jsonText(value))
        await store?.setDetail(scope: last.scope, device: last.device, app: last.app, chat: last.chat, kind: "claude_catalog", value: jsonText(value))
    }

    /// Reads Claude's model list once in the background when the computer supports quiet catalog reads
    /// (`catalog_quiet: true`), so the list is already loaded when the user opens the model menu.
    public func prefetchClaudeCatalog(_ key: ChatKey, model: String, quiet: Bool) {
        let name = catalogKey(key)
        guard quiet,
              key.app == "claude",
              key.chat != "@new",
              self.key == key,
              !choicesBusy,
              !prefetchedCatalogs.contains(name),
              !isFresh(name, Self.claudeListFresh) else { return }
        prefetchedCatalogs.insert(name)
        loadChoices(model: model)
    }

    /// The model and mode menus' lists: shown at once as last read, then asked of the computer, which answers
    /// from the list it keeps. [fresh] (刷新电脑上的列表) has it open Claude's menus on the desktop again. Codex
    /// needs none: its catalog comes with the conversation state. A new assistant has no such menus here (3.4).
    public func loadChoices(fresh: Bool = false, model: String = "") {
        guard let key, let client, key.app != "codex", catalog.isLegacy(key.app) else { return }
        choiceRead?.cancel()
        var shown = remembered(key, model: model)
        if fresh { shown["refreshing"] = true }
        choices = .object(shown)
        if key.app == "deepseek", !fresh,
           isFresh("deepseek-models|\(key.device)", Self.deepSeekListsFresh),
           isFresh("deepseek-permissions|\(key.device)", Self.deepSeekListsFresh) {
            choicesBusy = false
            choicesError = nil
            return
        }
        if key.app == "claude", !fresh,
           catalogs[catalogKey(key)] != nil,
           isFresh(catalogKey(key), Self.claudeListFresh) {
            if var cached = shown["source_catalog"]?.object {
                cached["cached"] = true
                shown["source_catalog"] = .object(cached)
                choices = .object(shown)
            }
            choicesBusy = false
            choicesError = nil
            return
        }
        choicesBusy = true
        choicesError = nil
        choiceRead = Task { [weak self] in
            var data = shown
            data["refreshing"] = nil
            do {
                if key.app == "claude" {
                    let catalog = try await client.detail(device: key.device, route: "claude/catalog", body: ["id": .string(key.chat), "fresh": .bool(fresh)])
                    await self?.keepCatalog(key, catalog)
                    if let self { self.catalogReadAt[self.catalogKey(key)] = Date() }
                    data["source_catalog"] = catalog
                }
                if key.app == "deepseek" {
                    let models = try await client.detail(device: key.device, route: "deepseek/models")
                    self?.catalogs["deepseek-models|\(key.device)"] = models
                    self?.catalogReadAt["deepseek-models|\(key.device)"] = Date()
                    let permissions = try await client.detail(device: key.device, route: "deepseek/permissions", query: [("app", key.app)])
                    self?.catalogs["deepseek-permissions|\(key.device)"] = permissions
                    self?.catalogReadAt["deepseek-permissions|\(key.device)"] = Date()
                    data["source_catalog"] = models
                    data["permissions"] = permissions
                }
                guard let self, self.key == key, !Task.isCancelled else { return }
                self.choices = .object(data)
                self.choicesBusy = false
            } catch is CancellationError {
            } catch {
                guard let self, self.key == key else { return }
                self.choicesError = describe(error)
                self.choicesBusy = false
            }
        }
    }

    /// A model, effort, speed or mode picked from a Claude chip (web claude-ui.js change): applied on the computer,
    /// which sends back the state and mostly the updated list; only without a list is the desktop read again.
    public func claudeSetting(kind: String, name: String, value: JSONValue = .null, expected: String = "") {
        guard let key, let client, key.app == "claude", !busy else { return }
        busy = true
        error = nil
        result = ""
        work = Task { [weak self] in
            var again = false
            do {
                var body: [String: JSONValue] = ["id": .string(key.chat), "kind": .string(kind), "name": .string(name), "value": value]
                if !expected.isEmpty { body["expected_model"] = .string(expected) }
                let reply = try await client.detail(device: key.device, route: "claude/setting", body: .object(body))
                guard let self else { return }
                if reply["state"].isObject { self.stateRead(key, reply["state"]) } else { self.changed() }
                if reply["catalog"].isObject {
                    await self.keepCatalog(key, reply["catalog"])
                    if self.key == key {
                        var choices = self.choices.object
                        choices["source_catalog"] = reply["catalog"]
                        self.choices = .object(choices)
                    }
                } else {
                    again = kind != "mode"
                }
                let text = reply["text"].string()
                if self.key == key {
                    self.result = text.isEmpty
                        ? (kind == "mode"
                            ? String(format: NSLocalizedString("已切换到「%@」", bundle: .main, comment: ""), name)
                            : "已应用到这个 Claude 对话")
                        : text
                }
            } catch {
                if self?.key == key { self?.error = describe(error) }
            }
            if self?.key == key { self?.busy = false }
            if again { self?.loadChoices(fresh: true) }
        }
    }

    /// Leaves no menu open on the computer once the phone's model menu closed (web claude-ui.js closeMenu).
    public func closeClaudeMenu() {
        guard let key, let client, key.app == "claude" else { return }
        Task { _ = try? await client.detail(device: key.device, route: "claude/close-menu", body: ["id": .string(key.chat)]) }
    }

    // MARK: Actions on the computer

    /// An answer, approval, desktop choice or setting, posted at once as the web does (spec 8.4): the computer checks
    /// it still applies and turns a stale one away. Only a reply lost on the way stays to be checked; it is never
    /// sent again by itself.
    public func action(_ route: String, _ body: JSONValue) {
        guard let key, let client, !busy else { return }
        busy = true
        error = nil
        result = ""
        let catalog = catalog
        work = Task { [weak self] in
            guard let self else { return }
            var posted = false
            do {
                guard route != "claude/choose" || !body["token"].string().isEmpty else { throw ReadFailure("桌面选项已变化，请刷新") }
                guard self.key == key else { throw ReadFailure("来源或会话已切换，未提交") }
                var payload = body.object
                payload["id"] = .string(key.chat)
                payload["request_id"] = .string(self.newID())
                let previous = self.current(key)["pending_action"]
                if previous.isObject && previous["status"].string() != "done"
                    && actionIdentity(previous["route"].string(), previous["body"]) == actionIdentity(route, .object(payload)) {
                    throw ReadFailure("上次操作结果仍待核对，请刷新来源状态后处理")
                }
                var next = self.current(key).object
                if previous.isObject { next["action_history"] = .array(self.current(key)["action_history"].array + [previous]) }
                // When it was posted (ms): a Claude desktop option can only land within two minutes (settleStaleChoice).
                let at = JSONValue.number(Double(self.now()))
                next["pending_action"] = ["route": .string(route), "body": .object(payload), "status": "unknown", "at": at]
                await self.persist(key, .object(next))
                posted = true
                let reply: JSONValue
                if !catalog.isLegacy(key.app) {
                    // A new assistant's answers go to its own address (handoff 3.4): the route names the action, the
                    // body carries the card and this request's id.
                    reply = try await client.agentAnswer(device: key.device, agent: key.app, body: .object(payload))
                } else {
                    reply = route == "codex/answer"
                        ? try await client.command(device: key.device, app: key.app, route: "answer", body: .object(payload),
                                                   catalog: catalog)
                        : try await client.detail(device: key.device, route: route, body: .object(payload))
                }
                var done = self.current(key).object
                done["pending_action"] = ["route": .string(route), "body": .object(payload), "status": "done", "at": at]
                await self.persist(key, .object(done))
                let text = reply["text"].string()
                if self.key == key { self.result = text.isEmpty ? "操作已返回，请刷新核对实际状态" : text }
                self.changed()
                if Self.answerRoutes.contains(route) { self.answered() }
            } catch {
                // Turned away by the computer (4xx: answered elsewhere, expired, changed): nothing happened there, so
                // it is not left to be checked.
                let refused = (error as? ServiceFailure).map { (400..<500).contains($0.status) } ?? false
                if posted && refused {
                    var next = self.current(key).object
                    next["pending_action"] = nil
                    await self.persist(key, .object(next))
                }
                if self.key == key { self.error = describe(error) }
                if posted && refused { self.changed() }
            }
            if self.key == key { self.busy = false }
        }
    }

    /// A button of Claude's next-step box or of a task card, pressed on the computer as if clicked there (web
    /// pressNext, pressTask). The computer checks the box or card still waits with that very button, so a press
    /// that comes too late is refused there instead of landing elsewhere; a refusal leaves the buttons for another
    /// try.
    public func claudeButton(card: String, route: String, body: JSONValue, label: String) {
        guard let key, let client, key.app == "claude", ["claude/next", "claude/task"].contains(route), !pressing else { return }
        cards[card] = "pressing:" + label
        error = nil
        work = Task { [weak self] in
            do {
                var payload = body.object
                payload["id"] = .string(key.chat)
                let reply = try await client.detail(device: key.device, route: route, body: .object(payload))
                guard let self, self.key == key else { return }
                let text = reply["text"].string()
                let done = text.isEmpty
                    ? String(format: NSLocalizedString("已在电脑上点了「%@」", bundle: .main, comment: ""),
                             NSLocalizedString(label, bundle: .main, comment: ""))
                    : text
                self.cards[card] = "done:" + done
                self.changed()
            } catch {
                guard let self, self.key == key else { return }
                self.cards[card] = "error:" + describe(error)
            }
        }
    }

    /// 核对上次操作: reads back whether an action whose reply was lost took effect; never sends it again. A Claude
    /// desktop option (claude/choose) has no receipt, and its token works on the computer for two minutes only: what
    /// Claude shows now is put on the page and settles it, saying whether Claude still waits for a choice.
    public func checkAction() {
        guard let key, let client, !busy else { return }
        let pending = current(key)["pending_action"]
        guard pending.isObject else { return }
        error = nil
        let catalog = catalog
        work = Task { [weak self] in
            do {
                let route = pending["route"].string()
                let body = pending["body"]
                var confirmed = false
                var line: String
                if route == "codex/answer" {
                    let receipt = try await client.receipt(device: key.device, app: key.app, chat: key.chat,
                                                           request: body["request_id"].string(), catalog: catalog)
                    confirmed = ["accepted", "rejected"].contains(receipt["state"].string())
                    line = "回答回执：" + receipt["state"].string()
                } else {
                    let actual = try await client.control(device: key.device, app: key.app, chat: key.chat,
                                                          catalog: catalog).raw
                    switch route {
                    case "deepseek/permission":
                        confirmed = actual["permission"].string() == body["preset"].string()
                    case "deepseek/model":
                        confirmed = body["settings"].isObject && body["settings"].object.allSatisfy { actual["settings"][$0.key] == $0.value }
                    case "claude/choose":
                        // Shown as read, so a choice still waiting comes with tokens that work now.
                        self?.stateRead(key, actual)
                        confirmed = true
                    case "generic/answer":
                        // A new assistant's card: it is answered once the computer no longer waits on it.
                        let card = body["question_id"].string()
                        confirmed = !genericCards(actual).contains { $0["id"].string() == card }
                    default:
                        confirmed = false
                    }
                    line = route == "claude/choose" ? claudeChoiceCheck(actual, catalog: catalog)
                        : route == "generic/answer"
                        ? (confirmed ? "电脑上已经没有在等这张卡片，上次的回答已处理。" : "电脑上还在等这张卡片；上次那一下可能没送到，请再答一次。")
                        : confirmed ? "已读回所选设置" : "此来源没有独立动作回执，请核对刷新后的实际状态；不会自动重试。"
                }
                guard let self else { return }
                if confirmed { self.settle(key, pending) }
                if self.key == key { self.result = line }
            } catch {
                if self?.key == key { self?.error = describe(error) }
            }
        }
    }

    /// How long the computer takes a Claude desktop option's token (claude_control.py choose): 120 s.
    static let choiceLife: Int64 = 120_000

    /// The conversation's Claude state was read: a desktop option (claude/choose) whose reply was lost more than two
    /// minutes ago can no longer land, since its token has run out on the computer, so it is settled with no tap and
    /// 上次操作的结果还没确认 goes. One kept by a build before 10-27 has no time and goes the same way. Nothing is sent
    /// again; Codex's answers and DeepSeek's settings wait for 核对上次操作 as before.
    public func settleStaleChoice(_ key: ChatKey) {
        guard key.app == "claude", self.key == key, ready, !busy else { return }
        let pending = current(key)["pending_action"]
        guard pending["route"].string() == "claude/choose", pending["status"].string() == "unknown" else { return }
        let at = pending["at"]
        guard at.isNull || now() - at.int64() > Self.choiceLife else { return }
        settle(key, pending)
    }

    /// Marks [pending] done, as a reply would have (the next action moves it to action_history); not when another
    /// action has taken its place meanwhile.
    func settle(_ key: ChatKey, _ pending: JSONValue) {
        guard current(key)["pending_action"] == pending else { return }
        var done = pending.object
        done["status"] = "done"
        var next = current(key).object
        next["pending_action"] = .object(done)
        keep(key, .object(next))
    }

    /// 电脑上打开: the computer shows this conversation in its desktop app. Not a message; nothing is sent.
    /// 11-17: when Codex did not take the conversation it says why in the state that follows, shown instead of a red
    /// error, so the state is read again at once. A new assistant has its own address for it (handoff 3.4).
    /// [said] takes what came of it where no line of the input would show it.
    public func openOnComputer(said: ((String) -> Void)? = nil) {
        guard let key, let client, !busy else { return }
        busy = true
        error = nil
        result = ""
        let catalog = catalog
        work = Task { [weak self] in
            do {
                let reply: JSONValue
                if !catalog.isLegacy(key.app) {
                    reply = try await client.agentOpen(device: key.device, agent: key.app, chat: key.chat, catalog: catalog)
                } else {
                    reply = try await client.detail(device: key.device, route: "chat/open", body: ["app": .string(key.app), "id": .string(key.chat)])
                }
                let text = reply["text"].string()
                if self?.key == key {
                    let words = text.isEmpty ? "已在电脑上打开" : text
                    if let said { said(words) } else { self?.result = words }
                    // Read again at once, so the chips and the send button follow (web: openOnPC, then refresh).
                    self?.changed()
                }
            } catch {
                if self?.key == key {
                    if let failure = error as? ServiceFailure, failure.code == "codex_not_taken" {
                        said?(describe(error))
                        self?.changed()
                    } else if let said {
                        said(describe(error))
                    } else {
                        self?.error = describe(error)
                    }
                }
            }
            if self?.key == key { self?.busy = false }
        }
    }

    /// The composer showed the one-line result; it goes.
    public func clearResult() {
        result = ""
    }
}
