import Foundation
import TeleplyModel

/// Reading one conversation (spec 4.3; Android ReaderViewModel readChat, older, search). However it is opened (a row,
/// a relaunch, a notification, 回到最新), a conversation shows its latest page from the bottom (user 10-27: "保持每次
/// 点开对话都在最新的地方"); only a found message moves the page elsewhere, until it is opened again. Reading places
/// are no longer kept.
extension AppModel {
    public func openParent() {
        guard let chat, !chat.parent.isEmpty else { return }
        var parent = Chat(id: chat.parent, title: chat.parentTitle)
        parent.app = chat.parentApp.isEmpty ? app : chat.parentApp
        open(parent)
    }

    public var sideChatApps: [String] {
        let pool = knownApps ?? (app.isEmpty ? [] : [app])
        return pool.filter { catalog.can($0, { $0.new }) }
    }

    public var defaultSideChatApp: String {
        sideChatApps.contains(app) ? app : (sideChatApps.first ?? app)
    }

    public var canOpenSideChat: Bool {
        guard layoutRevision != nil, let device, let chat, !chat.id.isEmpty, !chat.group,
              let key = conversation.key, key.device == device.id, key.scope == scope,
              key.chat == chat.id, key.app == app, key.chat != "@new", !isNewPage(key.chat) else { return false }
        return !sideChatApps.isEmpty
    }

    public func createSideChat(app targetApp: String, text: String, quote: String, requestID: String) async throws {
        let invalid = SideChatFailure(kind: .badRequest, message: "没建成，请改一下再试")
        guard let device, let source = chat, canOpenSideChat else { throw invalid }
        let origin = ChatKey(scope: scope, device: device.id, app: app, chat: source.id)
        let body = sideChatRequestBody(parent: source, parentCwd: pageMeta["cwd"].string(), app: targetApp,
                                       text: text, quote: quote, requestID: requestID)
        let result: JSONValue
        do {
            result = try await client.createSideChat(device: device.id, body: body)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw SideChatFailure.classify(error)
        }
        let childID = result["id"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !childID.isEmpty else { throw invalid }
        let rawTitle = result["title"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = oneLine(text, limit: 50)
        var child = Chat(id: childID, title: rawTitle.isEmpty ? (fallbackTitle.isEmpty ? "侧边对话" : fallbackTitle) : rawTitle)
        child.app = result["app"].string().isEmpty ? targetApp : result["app"].string()
        child.folder = result["folder"].string().isEmpty ? source.folder : result["folder"].string()
        child.kind = result["kind"].string().isEmpty ? "side_chat" : result["kind"].string()
        child.parent = result["parent"].string().isEmpty ? source.id : result["parent"].string()
        child.parentApp = result["parent_app"].string().isEmpty ? source.app : result["parent_app"].string()
        child.parentTitle = source.title
        child.status = "running"
        promoteChat(device: device.id, app: child.app, chat: child.id, createdRow: child)
        guard conversation.key == origin, chat?.id == source.id, screen == .reading, self.device?.id == device.id else { return }
        loadTree(force: true)
        operation(.reading) { [weak self] g in
            guard let self else { return }
            await self.useSource(child.app)
            try await self.readChat(g, child)
            guard self.current(g) else { return }
            self.live()
        }
    }

    public var canFork: Bool {
        guard let key = conversation.key, key.chat == chat?.id, key.app == app,
              key.device == device?.id, key.scope == scope else { return false }
        return capabilities().fork
    }

    public func forkChat(prompt: String, requestID: UUID) async throws {
        guard let device, let source = chat, canFork else { throw ReadFailure("当前对话无法分叉") }
        let origin = ChatKey(scope: scope, device: device.id, app: app, chat: source.id)
        let result: JSONValue
        do {
            result = try await client.agentFork(device: device.id, agent: origin.app, body: [
                "id": .string(source.id), "request_id": .string(requestID.uuidString),
                "prompt": .string(prompt), "environment": "same-directory"
            ])
        } catch let failure as ServiceFailure where failure.status == 404 {
            throw ReadFailure("此电脑端不支持分叉，请更新电脑端")
        }
        guard result["ok"].bool(), result["app"].string() == origin.app,
              result["parent"].string() == source.id else { throw ReadFailure("无法确认分叉结果") }
        guard !result["id"].string().isEmpty else { throw ReadFailure("无法确认分叉结果") }
        var child = Chat(id: result["id"].string(), title: result["title"].string())
        child.app = origin.app
        child.kind = "fork"
        child.parent = source.id
        child.parentTitle = source.title
        let unfinished = !prompt.isEmpty && !result["prompt_sent"].bool()
        if unfinished {
            await conversation.keepForkDraft(prompt, for: ChatKey(scope: origin.scope, device: origin.device, app: origin.app, chat: child.id))
        }
        guard conversation.key == origin, chat?.id == source.id, screen == .reading, self.device?.id == device.id else { return }
        loadTree(force: true)
        operation(.reading) { [weak self] g in
            guard let self else { return }
            let reason = result["prompt_error"].string()
            let note = reason.isEmpty ? "分叉已创建，请重新发送首条消息" : reason
            try await self.readChat(g, child, forkNote: unfinished ? note : nil)
            guard self.current(g) else { return }
            self.live()
            try? await self.loadChats(g)
        }
    }

    /// Opens a row: the list and the sidebar mix sources, so opening another source's row switches source.
    public func open(_ chat: Chat) {
        // Opened from the list: a job that made it is done with (web route).
        if let made = jobs.jobs.first(where: { job in
            job.accepted && job.createdID == chat.id && (job.pending["app"].string().isEmpty ? job.app : job.pending["app"].string()) == chat.app
        }) {
            jobs.drop(made)
        }
        operation(.reading) { [weak self] g in
            guard let self else { return }
            await self.useSource(chat.app)
            try await self.readChat(g, chat)
        }
    }

    /// 打开新建对话 under a Codex reply that made a conversation (web remote.html: the conversation is read first, and
    /// only then opened; it may not be in the list yet). Read failing, this page stays and says why.
    public func openCreated(_ id: String) {
        operation(.reading) { [weak self] g in
            guard let self, let device = self.device else { return }
            do {
                _ = try await self.client.history(device: device.id, app: "codex", chat: id, around: nil)
            } catch let failure as ServiceFailure where failure.status == 401 {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ReadFailure("暂时无法打开这个对话：" + describe(error))
            }
            guard self.current(g) else { return }
            var chat = Chat(id: id, title: "新建对话")
            chat.app = "codex"
            await self.useSource(chat.app)
            try await self.readChat(g, chat)
        }
    }

    /// Points reading at [app] when it changes (the list's rows carry their own source).
    func useSource(_ source: String) async {
        guard isValidAgentId(source), source != app else { return }
        app = source
        clearReading()
        if !fixture { await services.store.setSource(source) }
    }

    /// Which runs of steps stand open in [key]: what was unfolded by hand still is when the conversation is opened again. The
    /// last 40 are kept.
    public func folds(of key: ChatKey?) -> StepFolds {
        guard let key else { return StepFolds() }
        let found = stepFolds.firstIndex { $0.key == key }.map { stepFolds.remove(at: $0).folds } ?? StepFolds()
        stepFolds.append((key, found))
        if stepFolds.count > 40 { stepFolds.removeFirst() }
        return found
    }

    /// The conversation's latest page, shown from the bottom (no [anchor]).
    func readChat(_ g: Int, _ chat: Chat, forkNote: String? = nil) async throws {
        guard let device else { return }
        let same = self.chat?.id == chat.id
        screen = .reading
        self.chat = chat
        if let handoff, handoff.id != chat.id || handoff.app != app { self.handoff = nil }
        if !same {
            forkPromptNote = forkNote
            messages = []
            wholeMessages = [:]
            cursor = nil
            olderAvailable = false
            newerAvailable = false
            anchor = nil
            pageMeta = [:]
        }
        hits = []
        searched = false
        searchQuery = ""
        let page = try await client.history(device: device.id, app: app, chat: chat.id)
        guard current(g) else { return }
        messages = keepWhole(page.items, wholeMessages)
        cursor = page.cursor
        olderAvailable = page.hasMore
        newerAvailable = page.hasNewer
        anchor = nil
        scrollRevision += 1
        if page.meta.has("parent") { self.chat?.parent = page.meta["parent"].string() }
        if page.meta.has("parent_title") { self.chat?.parentTitle = page.meta["parent_title"].string() }
        if page.meta.has("kind") { self.chat?.kind = page.meta["kind"].string() }
        if page.meta.has("branches") { self.chat?.branches = try page.meta["branches"].array.map(parseChat) }
        if page.meta.has("branch_count") || page.meta.has("branches") {
            let count = max(self.chat?.branches.count ?? 0, page.meta["branch_count"].int())
            self.chat?.branchCount = count
        }
        pageMeta = page.meta
        if let title = Self.pageTitle(page.meta) { self.chat?.title = title }
        await persistSelection(scope: scope, device: device.id, chat: chat.id, title: self.chat?.title ?? chat.title)
    }

    /// The service's own title for an opened conversation, when it gives one.
    static func pageTitle(_ meta: JSONValue) -> String? {
        let title = meta["title"].string()
        return title.isEmpty ? nil : title
    }

    /// 加载更早消息.
    public func older() {
        operation(.reading) { [weak self] g in
            guard let self, let cursor = self.cursor, let device = self.device, let chat = self.chat else { return }
            let page = try await self.client.history(device: device.id, app: self.app, chat: chat.id, before: cursor)
            guard self.current(g) else { return }
            if page.reset {
                self.error = "历史位置已变化，请回到最新消息后重试。"
                return
            }
            self.messages = keepWhole(mergeMessages(self.messages, page.items, prepend: true), self.wholeMessages)
            self.cursor = page.cursor
            self.olderAvailable = page.hasMore
        }
    }

    /// 回到最新.
    public func latest() {
        operation(.reading) { [weak self] g in
            guard let self, let chat = self.chat else { return }
            try await self.readChat(g, chat)
        }
    }

    /// 展开全文: the whole of a message the page cut short, kept whole when the page is read again.
    public func expand(_ message: Message) {
        operation(.reading) { [weak self] g in
            guard let self, let device = self.device, let chat = self.chat else { return }
            let full = try await self.client.message(device: device.id, app: self.app, chat: chat.id, message: message.id)
            guard self.current(g) else { return }
            self.wholeMessages[full.id] = full
            self.messages = keepWhole(self.messages, self.wholeMessages)
        }
    }

    /// 复制 · 选择文字 · 分享 of a message: its whole words, read from the computer first when the page cut it short
    /// (web reading-ui.js fullText). [use] runs only when nothing newer was asked meanwhile.
    public func whole(_ message: Message, _ use: @escaping (Message) -> Void) {
        guard message.truncated else { return use(message) }
        operation(.reading) { [weak self] g in
            guard let self, let device = self.device, let chat = self.chat else { return }
            let full = try await self.client.message(device: device.id, app: self.app, chat: chat.id, message: message.id)
            guard self.current(g) else { return }
            use(full)
        }
    }

    /// 查找消息 inside the open conversation.
    public func searchHistory(_ words: String, more: Bool = false) {
        operation(.reading) { [weak self] g in
            guard let self, let device = self.device, let chat = self.chat else { return }
            let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw ReadFailure("请输入要查找的内容。") }
            if !more {
                self.hits = []
                self.hitCursor = nil
                self.hitMore = false
                self.searched = false
                self.searchQuery = words
            }
            let page = try await self.client.search(device: device.id, app: self.app, chat: chat.id, query: words, cursor: more ? self.hitCursor : nil)
            guard self.current(g) else { return }
            var seen = Set<String>()
            self.hits = ((more ? self.hits : []) + page.items).filter { seen.insert($0.id).inserted }
            self.hitCursor = page.cursor
            self.hitMore = page.hasMore
            self.searched = true
        }
    }

    /// Opens the conversation around a found message: the page goes to it, until the conversation is opened again.
    public func jump(to message: Message) {
        operation(.reading) { [weak self] g in
            guard let self, let device = self.device, let chat = self.chat else { return }
            let page = try await self.client.history(device: device.id, app: self.app, chat: chat.id, around: message.id)
            guard self.current(g) else { return }
            self.messages = keepWhole(page.items, self.wholeMessages)
            self.cursor = page.cursor
            self.olderAvailable = page.hasMore
            self.newerAvailable = page.hasNewer
            self.anchor = ChatRecord.Position(message: message.id, offset: 0)
            self.scrollRevision += 1
            self.hits = []
            self.searched = false
            self.pageMeta = page.meta
        }
    }

    /// A live frame for the conversation on screen merges in; a frame for another one is dropped. One that changes no
    /// message writes nothing (as ChatModel.take).
    func apply(_ frame: LiveFrame, for key: ChatKey) {
        guard screen == .reading, app == key.app, scope == key.scope, device?.id == key.device, chat?.id == key.chat else { return }
        // 0.6.6: the model and the context as the computer has them now, so the ring follows a compaction while the
        // page is open (it used to keep the number the page opened with). DeepSeek's live pages carry no context (its
        // ring comes with the state), so a runtime without one leaves the page's alone.
        if let meta = frame.meta, meta["runtime"].has("context_state"), meta["runtime"] != pageMeta["runtime"] {
            var next = pageMeta.object
            next["runtime"] = meta["runtime"]
            pageMeta = .object(next)
        }
        // 11-16: 查找消息 stops at a historical page; the newest rows of a live frame do not belong under it.
        if anchor != nil { return }
        // A snapshot that shares no row with the list is the page now — the first read failed or was cancelled, and
        // the live stream's snapshot filled in. Its own pagination comes with it, so the outbox can tell that older
        // rows are unread (a snapshot used to look like the whole record, and old sent bubbles stayed under it).
        if frame.snapshot, !frame.messages.isEmpty {
            let known = Set(messages.map(\.id))
            if !frame.messages.contains(where: { known.contains($0.id) }) {
                messages = keepWhole(frame.messages, wholeMessages)
                olderAvailable = frame.hasMore
                cursor = frame.nextCursor
                newerAvailable = false
            }
        }
        let merged = keepWhole(mergeLive(messages, frame.messages), wholeMessages)
        if merged != messages { messages = merged }
    }
}
