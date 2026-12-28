import Foundation
import TeleplyModel

/// The phone's own first page (docs/ios-desk/design.md): what stands on it, and words that go out without opening anything.
extension AppModel {
    // MARK: What it shows

    /// This computer can carry the first page. False: an older one, whose conversations are shown the way they always were.
    public var carriesHome: Bool { fixture ? demoHome : desk.offered ?? !shelf.older }

    /// The made-up computer has a first page of its own; the one the recording is made with has none.
    var demoHome: Bool { services.demoDesk && recording == nil }

    /// The rows are from this phone's memory; the computer has not answered yet.
    public var homeFromMemory: Bool { !desk.on }

    /// The first page right now: the computer's own rows, or this phone's memory of them until those are there.
    public var home: HomeBoard {
        homeBoard(desk.on ? desk.book : shelf.book, record: { self.desk.record($0) }, hidden: hidden, away: awayRows, jobs: dockJobs)
    }

    /// What is drawn on a thing's paper.
    public func face(of thing: HomeThing) -> PaperFace {
        paperFace(name: thing.name, item: thing.top, record: thing.record, kept: shelf.faces[thing.top.key])
    }

    /// Each conversation's project, by its key, from the projects the computer lists (`tree`). Empty until they were read
    /// ([loadProjects]).
    public var projectNames: [String: String] {
        var names = chatsByKey.mapValues(\.folder).filter { !$0.value.isEmpty }
        for (key, rec) in desk.book.live where !rec.folder.isEmpty { names[key] = rec.folder }
        return names
    }

    public func loadProjects() {
        refreshLayout()
        loadTree()
    }

    /// The row a conversation stands in, when it is among those the computer sent.
    public func row(of key: String) -> DeskRow? {
        let book = desk.on ? desk.book : shelf.book
        if let row = book.list.first(where: { row in row.items.contains { $0.key == key } }) { return row }
        return placeOf[key].flatMap { book.rows[$0] }
    }

    /// The open conversation the way the first page knows it. Nil when none is open, and on the page of one the computer still
    /// makes.
    public var openItem: DeskItem? {
        guard screen == .reading, let chat, !isNewPage(chat.id) else { return nil }
        let key = rowKey(chat)
        return row(of: key)?.items.first { $0.key == key } ?? DeskItem(key: key, title: chat.title, at: chat.updated)
    }

    /// All conversations of a row, those the row itself carries when the computer cannot be asked.
    public func conversations(of row: DeskRow) async -> [DeskItem] {
        guard let owner = homePlace, owner.device == desk.device else { return row.items }
        let response = try? await client.desk(device: owner.device, route: "thing", query: [("id", row.id)])
        guard !Task.isCancelled, owner == homePlace else { return [] }
        guard let response, response.ok else { return row.items }
        let items = HomeDirectory.expanded(response.data["items"], row: row)
        for item in items { placeOf[item.key] = row.id }
        return items
    }

    public var homePlace: ChatKey? {
        device.map { ChatKey(scope: scope, device: $0.id, app: "@desk", chat: "all") }
    }

    // MARK: What it does

    /// 收起来: the whole row goes at once and can come back for four seconds ([putBack]). A computer that refuses brings it back
    /// with the reason in `notice`.
    public func putAway(_ row: DeskRow) {
        putAwayTimer?.cancel()
        let owner = homePlace
        awayRows.insert(row.id)
        putAwayNow = row
        putAwayTimer = Task { [weak self, pacer = services.pacer] in
            do { try await pacer.wait(.seconds(4)) } catch { return }
            guard !Task.isCancelled, let self, owner == self.homePlace, self.putAwayNow == row else { return }
            self.putAwayNow = nil
        }
        Task {
            guard owner == homePlace else { return }
            let result = await desk.hide(row.id, true)
            guard !result.ok, owner == homePlace else { return }
            awayRows.remove(row.id)
            if putAwayNow == row { putAwayNow = nil }
            notice = result.text
        }
    }

    /// The row put away a moment ago, for the bar's 撤回; nil after four seconds.
    public var justPutAway: DeskRow? { putAwayNow }
    public func putBack() {
        putAwayTimer?.cancel()
        guard let row = putAwayNow else { return }
        let owner = homePlace
        awayRows.remove(row.id)
        putAwayNow = nil
        Task {
            guard owner == homePlace else { return }
            let result = await desk.hide(row.id, false)
            if !result.ok, owner == homePlace { notice = result.text }
        }
    }

    /// Opens a made file: its conversation, and the file over it.
    public func openMade(_ made: HomeMade, onFailure: ((String) -> Void)? = nil) {
        guard let device, !expired else { return }
        let target = ChatKey(scope: scope, device: device.id, app: made.item.app, chat: made.item.chat)
        let session = clientGeneration
        open(made.item)
        let generation = sideBySide ? readingGeneration : pageGeneration
        let end = services.now() + 5_000
        func failed(_ message: String) {
            if let onFailure { onFailure(message) } else { notice = message }
        }
        Task {
            while current(generation), session == clientGeneration, !expired,
                  scope == target.scope, self.device?.id == target.device {
                let here = screen == .reading && app == target.app && chat?.id == target.chat
                if here, let error {
                    failed(error)
                    return
                }
                let left = end - services.now()
                if left <= 0 {
                    // A stalled history read also holds the progress line. Leave the iPad list's lane alone.
                    if generation == readingGeneration { cancelReadingWork() } else { cancelWork() }
                    live()
                    failed(Labels.pick("打开文件超时，请重试", english: "Opening the file timed out. Try again."))
                    return
                }
                if here, workspace.key == target, workspace.ready {
                    guard made.file.open, !made.file.rest else {
                        workspace.panel("files")
                        return
                    }
                    workspace.openLinkedFile(made.file.path)
                    if let read = workspace.linkRead {
                        await read.value
                        guard current(generation), session == clientGeneration, !expired, !read.isCancelled,
                              workspace.key == target, workspace.linkRead == read else { return }
                        if let error = workspace.error { failed(error) }
                    }
                    return
                }
                do { try await services.pacer.wait(.milliseconds(min(left, 50))) } catch { return }
            }
        }
    }

    /// Opens a conversation of the first page; one the computer is still making opens its own page.
    public func open(_ going: HomeGoing) {
        if let item = going.item { open(item) } else if let job = going.job { openJob(job) }
    }

    /// 停下 of a capsule.
    public func stop(_ going: HomeGoing) {
        guard let item = going.item else { return }
        onDesk { await $0.stop(item.key) }
    }

    // MARK: Saying something

    /// Where a new thing goes when nobody says otherwise: the assistant this phone began something with last on this computer
    /// and the folder it used last for it. [app]: that assistant. Nil while the computer's assistants are not known.
    public func freshTarget(app: String? = nil) -> SayTarget? {
        let apps = sideChatApps
        guard let first = apps.first else { return nil }
        let recent = freshSettings
        let wanted = app ?? recent["app"].string()
        let target = apps.contains(wanted) ? wanted : first
        let allowed = catalog.caps(target).newProjectless
        let previous = fixture ? nil : groupingDefaults.stringArray(forKey: "teleply.new.folders." + target)?.first
        let folder = recent["folders"][target].array.first?.string() ?? previous ?? ""
        let loose = allowed && (recent["projectless"][target].bool() || folder.isEmpty)
        return .fresh(app: target, folder: loose ? "" : folder, projectless: loose)
    }

    private var freshKey: String { "teleply.fresh." + (device?.id ?? "") }

    private var freshSettings: JSONValue {
        guard let owner = homePlace else { return [:] }
        if fixture { return workspace.demo[owner] ?? [:] }
        guard let saved = groupingDefaults.dictionary(forKey: freshKey) else { return [:] }
        let folders = saved["folders"] as? [String: [String]] ?? [:]
        let loose = saved["projectless"] as? [String: Bool] ?? [:]
        return ["app": .string(saved["app"] as? String ?? ""),
                "folders": .object(folders.mapValues { .array($0.map(JSONValue.string)) }),
                "projectless": .object(loose.mapValues(JSONValue.bool))]
    }

    /// The assistants a new conversation can begin with, the one used last first.
    public var freshApps: [String] {
        let last = freshSettings["app"].string()
        let apps = sideChatApps
        return apps.contains(last) ? [last] + apps.filter { $0 != last } : apps
    }

    /// The folders this phone used last for [app] on this computer, the newest first, at most six.
    public func freshFolders(_ app: String) -> [(path: String, name: String)] {
        freshSettings["folders"][app].array.prefix(6).map { ($0.string(), lastPathPart($0.string())) }
    }

    /// Remembers what a new conversation was begun with.
    public func rememberFresh(app: String, folder: String, projectless: Bool) {
        guard let owner = homePlace else { return }
        let previous = freshSettings
        var folders = previous["folders"].object
        var loose = previous["projectless"].object
        if !folder.isEmpty && !projectless {
            let rest = previous["folders"][app].array.filter { $0.string() != folder }
            folders[app] = .array([.string(folder)] + Array(rest.prefix(5)))
        }
        loose[app] = .bool(projectless)
        if fixture {
            workspace.demo[owner] = ["app": .string(app), "folders": .object(folders), "projectless": .object(loose)]
        } else {
            let saved: [String: Any] = ["app": app, "folders": folders.mapValues { $0.array.map { $0.string() } },
                                        "projectless": loose.mapValues { $0.bool() }]
            groupingDefaults.set(saved, forKey: freshKey)
        }
    }

    /// The assistants the conversation of [item] can be handed to: those the computer has, without its own.
    public func others(than item: DeskItem) -> [String] { sideChatApps.filter { $0 != item.app } }

    /// Gives [words] to the computer without opening anything: nil when it took them, else why not. SayBox calls it.
    func deliver(_ words: SayBox.Words) async -> String? {
        let changed = Labels.pick("电脑换了，没有发出去", english: "The computer changed; not sent")
        guard let owner = homePlace, !expired, !owner.scope.isEmpty else { return changed }
        if let from = sayBox.places[words.id], from.scope != owner.scope || from.device != owner.device { return changed }
        let text = words.text
        switch words.target {
        case .chat(let item, let quote):
            let key = ChatKey(scope: owner.scope, device: owner.device, app: item.app, chat: item.chat)
            return await conversation.say(key, text: quoted(quote) + text, request: words.id, record: desk.record(item.key)) {
                self.sayBox.uncertain(words.id)
            }
        case .answer(let item, let qid):
            guard desk.record(item.key)?.cards.contains(where: { $0.qid == qid }) == true else {
                return Labels.pick("问题已经不在了，没有发", english: "The question is gone; not sent")
            }
            let outcome = await desk.answer(item.key, qid, DeskSay(text: text))
            return outcome.ok ? nil : outcome.text
        case .fresh(let app, let folder, let projectless):
            let loose = catalog.caps(app).newProjectless && (folder.isEmpty || projectless)
            guard !folder.isEmpty || loose else {
                return String(format: Labels.pick("%@ 要先选一个项目", english: "%@ needs a project first"), catalog.name(app))
            }
            let path = loose ? "" : folder
            var body: [String: JSONValue] = ["request_id": .string(words.id), "app": .string(app), "folder": .string(path),
                                              "text": .string(text), "attachments": [], "references": []]
            if loose { body["projectless"] = true }
            let progress = Labels.pick("正在创建对话…", english: "Creating conversation…")
            let job = NewJob(request: words.id, app: app, folder: path, projectless: loose, label: lastPathPart(path), text: text,
                             body: .object(body), pending: ["state": "creating", "message": .string(progress)], created: services.now())
            jobs.submit(job)
            rememberFresh(app: app, folder: path, projectless: loose)
            return nil
        case .hand(let item, let target, let quote):
            let body: JSONValue
            if let frozen = words.handBody {
                body = frozen
            } else {
                var passage = quote
                if passage.isEmpty { passage = await desk.said(item.key) ?? "" }
                guard !Task.isCancelled, homePlace == owner, !expired else { return changed }
                let record = desk.record(item.key)
                if passage.isEmpty { passage = record?.latest ?? "" }
                body = sideChatRequestBody(parent: chat(of: item), parentCwd: record?.cwd ?? "", app: target, text: text,
                                           quote: String(passage.prefix(sideChatQuoteLimit)), requestID: words.id)
                sayBox.rememberHand(body, for: words.id)
            }
            let parent = body["parent"]
            var source = Chat(id: parent["id"].string(), title: parent["title"].string())
            source.app = parent["app"].string()
            source.folder = parent["folder"].string()
            do {
                let result = try await client.createSideChat(device: owner.device, body: body)
                // The old computer has already accepted the request. Never insert its child into another list.
                guard homePlace == owner else { return nil }
                _ = try addSideChat(result, source: source, targetApp: target, text: text, device: owner.device)
                return nil
            } catch {
                let failure = (error as? SideChatFailure) ?? SideChatFailure.classify(error)
                if failure.kind == .inProgress || failure.kind == .noReply { sayBox.uncertain(words.id) }
                return failure.message
            }
        }
    }

    private func addSideChat(_ result: JSONValue, source: Chat, targetApp: String, text: String, device: String) throws -> Chat {
        let childID = result["id"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !childID.isEmpty else { throw SideChatFailure(kind: .badRequest, message: "没建成，请改一下再试") }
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
        promoteChat(device: device, app: child.app, chat: child.id, createdRow: child)
        return child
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
        let child = try addSideChat(result, source: source, targetApp: targetApp, text: text, device: device.id)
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

    func copy(of words: SayBox.Words, in key: ChatKey) async -> Submission? {
        if let record = conversation.submissions.first(where: { $0.request == words.id && $0.key == key }) { return record }
        if let record = conversation.demo[words.id], record.request == words.id, record.key == key { return record }
        let saved = await services.store.submissions(key)
        return saved.first { $0.request == words.id && $0.key == key }
    }

    /// Words that were taken back or did not go out stand in the box of the conversation they were for, after what is written
    /// there already; those for a new thing in the box of 新建对话.
    public func keepAsDraft(_ words: SayBox.Words) {
        guard let place = sayBox.places[words.id] ?? sayBox.here() else { return }
        let synthetic = place.scope == "fixture" || (fixture && place.scope == scope)
        let chat: String
        switch words.target {
        case .chat(let item, _), .answer(let item, _): chat = item.chat
        case .fresh, .hand: chat = "@new"
        }
        let key = ChatKey(scope: place.scope, device: place.device, app: words.target.app, chat: chat)
        func appended(to draft: String) -> String {
            let before = draft.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            return before.isEmpty ? words.text : before + "\n\n" + words.text
        }
        if chat == "@new" {
            Task {
                var stored = workspace.demo[key] ?? [:]
                if !synthetic, workspace.cache[key] == nil {
                    let text = await services.store.detail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "workspace")
                    stored = text.map(jsonValue) ?? [:]
                }
                if workspace.key == key, !workspace.ready { await workspace.read?.value }
                var next = (workspace.cache[key] ?? stored).object
                next["first_message"] = .string(appended(to: next["first_message"]?.string() ?? ""))
                workspace.modes[key] = synthetic
                await workspace.persist(key, .object(next))
            }
        } else if case .answer = words.target, conversation.key == key, conversation.ready {
            conversation.replaceDraft(appended(to: conversation.draft))
            noteDraft(key, conversation.draft)
        } else {
            Task {
                // A message with an uncertain receipt must remain recoverable only from its original submission.
                var refused: Submission?
                if case .chat = words.target, let record = await copy(of: words, in: key) {
                    guard labelled(record, "未接收") else { return }
                    refused = record
                }
                let stored = synthetic || (conversation.key == key && conversation.ready) ? "" : await services.store.draft(key)
                if conversation.key == key, conversation.ready {
                    conversation.replaceDraft(appended(to: conversation.draft))
                    noteDraft(key, conversation.draft)
                } else {
                    let next = appended(to: conversation.memory[key] ?? stored)
                    conversation.memory[key] = next
                    conversation.draftVersions[key, default: 0] += 1
                    if !synthetic { await services.store.setDraft(key, next) }
                    noteDraft(key, next)
                }
                guard var refused else { return }
                if conversation.synthetic == synthetic {
                    conversation.dismiss(refused)
                } else {
                    // A switch to or from the demo changed where dismiss would save the old receipt.
                    refused.label = removedLabel
                    await conversation.save(refused, synthetic)
                }
            }
        }
    }
}

extension AppModel {
    public var homeAway: Set<String> { awayRows }

    public var homeChats: [String: Chat] {
        var known = chatsByKey
        for group in tree["apps"].array {
            for project in group["projects"].array {
                for item in project["items"].array {
                    guard var chat = try? parseChat(item) else { continue }
                    if chat.app.isEmpty { chat.app = group["app"].string() }
                    if chat.folder.isEmpty { chat.folder = project["folder"].string() }
                    let key = rowKey(chat)
                    if var current = known[key] {
                        if current.folder.isEmpty { current.folder = chat.folder }
                        if current.created == 0 { current.created = chat.created }
                        if chat.children.count > current.children.count { current.children = chat.children }
                        current.childCount = max(current.childCount, chat.childCount)
                        known[key] = current
                    } else { known[key] = chat }
                }
            }
        }
        for parent in Array(known.values) {
            for var child in parent.children + parent.branches {
                if child.app.isEmpty { child.app = parent.app }
                if child.parent.isEmpty { child.parent = parent.id; child.parentApp = parent.app }
                let key = rowKey(child)
                if known[key] == nil { known[key] = child }
            }
        }
        return known
    }

    public func homeDirectory(order: HomeOrder, group: HomeSort, extra: [String: [DeskItem]],
                              previous: [String: [String]], known: [String: Chat]? = nil) -> HomeDirectory {
        let book = desk.on ? desk.book : shelf.book
        return HomeDirectory(book: book, record: { self.desk.record($0) }, chats: known ?? homeChats,
                             hidden: hidden, away: awayRows, down: desk.down, extra: extra,
                             previous: previous, order: order, group: group, jobs: dockJobs)
    }
}
