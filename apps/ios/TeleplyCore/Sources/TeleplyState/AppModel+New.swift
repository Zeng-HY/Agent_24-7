import Foundation
import TeleplyModel

/// A new conversation waiting for its sheet (Android NewTarget): from a project's ＋ (its folder), the list's ✎, a
/// source switch inside the sheet ([text] the words carried over, [switching] keeps the sheet up), or 恢复草稿.
public struct NewTarget: Equatable, Sendable {
    public var app: String
    public var folder: String
    public var projectless: Bool
    public var text: String
    public var switching: Bool
    public var restore: NewJob?
    /// The sheet comes up. False: only the draft of the main page changes its assistant.
    public var open = true
    /// The folder it is wanted in, by name; the computer's list says which one that is.
    public var wish: FolderWish?
}

/// A conversation just made from its job: its first message shows until the record has it (web handoff).
public struct NewHandoff: Equatable, Sendable {
    public var app: String
    public var id: String
    public var text: String
}

/// New conversations (spec 4.4; Android ReaderViewModel, web new-chat-ui.js): the sheet opens at once, a first
/// message becomes a job, its page shows the message with a line saying where it stands, and the page becomes the
/// conversation when the computer made it.
extension AppModel {
    /// Opens the new-conversation sheet for [wanted] (the source in use by default); a computer without it starts
    /// in an app it has. Nothing waits here: the sheet opens with what this phone has.
    public func startNew(app wanted: String? = nil, folder: String = "", projectless: Bool = false, text: String = "",
                         switching: Bool = false, restore: NewJob? = nil, open: Bool = true, wish: FolderWish? = nil) {
        let asked = wanted ?? app
        let target = newApp(asked)
        let fromReading = screen == .reading
        // From a conversation: a read of it still under way must not bring its page back over the list.
        if fromReading { cancelWork() }
        let switched = target != app && isValidAgentId(target)
        if switched && !fromReading {
            app = target
            clearReading()
        }
        let keepFolder = target == asked
        // The list's ✎ with the sheet's draft already bound: it opens in this frame.
        if !fromReading && !switched && folder.isEmpty && !projectless && text.isEmpty && restore == nil && wish == nil
            && workspace.ready && workspace.key?.chat == "@new" && workspace.key?.app == target {
            if open { workspace.panel("new") } else { workspace.prepareNew() }
            return
        }
        if fromReading {
            leavePage {
                if switched { self.app = target }
                self.screen = .chats
                self.clearReading()
            }
        }
        pendingNew = NewTarget(app: target, folder: keepFolder ? folder : "", projectless: keepFolder && projectless, text: text,
                               switching: switching, restore: restore, open: open, wish: wish)
        let place = (scope, device?.id ?? "")
        if switched && !fixture { Task { await services.store.setSource(target) } }
        if fromReading { Task { await self.persistSelection(scope: place.0, device: place.1) } }
        live()
        applyPendingNew()
        if fromReading && chats.isEmpty { operation { [weak self] g in try await self?.loadChats(g) } }
    }

    /// Upload tokens belong to the original assistant and draft id. Never carry half
    /// of an attached message to a different assistant or duplicate it on the way back.
    public func switchNewSource(to source: String) {
        guard let key = workspace.key, key.chat == "@new", key.app != source,
              workspace.ready, workspace.pane == "new", !workspace.busy,
              workspace.picker == nil, sideChatApps.contains(source) else { return }
        let saved = workspace.saved
        let attached = !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty
        let words = attached ? "" : saved["first_message"].string()
        if !words.isEmpty { workspace.edit("first_message", "") }
        // A folder chosen on purpose stays the one: the other assistant looks for it among its own, and does not ask by itself.
        var aim = workspace.folderAim
        aim?.ask = false
        aim?.missing = false
        startNew(app: source, text: words, switching: true, wish: aim)
    }

    /// A project of the list on the left was held: a new conversation in its folder, with the assistant used there last.
    /// False when something else is under way.
    @discardableResult public func startIn(_ wish: FolderWish, app: String) -> Bool {
        guard !expired, pendingNew == nil, workspace.pane == nil else { return false }
        startNew(app: app, wish: wish)
        return true
    }

    /// 只看一家, and the first time the main page stands: its draft goes to [source] without the sheet, words and all. False when
    /// it stays where it is, because something is attached or under way.
    @discardableResult public func aimNew(at source: String) -> Bool {
        guard screen == .chats, pendingNew == nil, sideChatApps.contains(source),
              let key = workspace.key, key.chat == "@new", workspace.ready, workspace.pane == nil, !workspace.busy else { return false }
        if key.app == source { return true }
        let saved = workspace.saved
        guard saved["uploads"].array.isEmpty, saved["references"].array.isEmpty, !workspace.importingAttachments else { return false }
        let words = saved["first_message"].string()
        if !words.isEmpty { workspace.edit("first_message", "") }
        startNew(app: source, text: words, open: false)
        return true
    }

    /// Once the workspace holds the new conversation's draft for the target: the project, the carried words or the
    /// restored draft go in, and the sheet opens.
    func applyPendingNew() {
        guard let target = pendingNew else { return }
        // In the open panel, with everything at hand: the next frame shows the other assistant whole.
        if target.switching, workspace.ready { return placeNew() }
        applying = Task { [weak self] in
            await self?.workspace.read?.value
            self?.placeNew()
        }
    }

    private func placeNew() {
        guard let target = pendingNew, let key = workspace.key, key.app == target.app, key.chat == "@new", workspace.ready else { return }
        if let restore = target.restore, workspace.restoreNew(restore) {
            jobs.drop(restore)
        }
        if !target.folder.isEmpty || target.projectless {
            workspace.chooseFolder(target.folder, projectless: target.projectless && target.app != "deepseek")
        }
        if !target.text.isEmpty {
            let draft = workspace.saved["first_message"].string()
            let kept = draft.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            workspace.edit("first_message", .string(kept.isEmpty ? target.text : kept + "\n" + target.text))
        }
        if target.open { workspace.panel("new") } else { workspace.prepareNew() }
        // Once the computer is asked for its folders: nothing is called missing on the word of an older list.
        if let wish = target.wish { workspace.wishFolder(wish) }
        pendingNew = nil
    }

    /// The sheet went away (dragged down or ✕): its draft stays.
    public func consumeNew() {
        pendingNew = nil
    }

    func jobCreated(_ job: NewJob) {
        rememberFresh(app: job.app, folder: job.folder, projectless: job.projectless)
        // The panel closes and the page under it changes in one go: both without a motion of their own.
        underPanel { workspace.close() }
        jobs.submit(job)
        if !job.body["settings"]["managed"].bool() { openPreview(job, underPanel: true) }
    }

    /// Its row: the conversation when ready, else its page, which also says what is wrong with it.
    public func openJob(_ job: NewJob) {
        if job.accepted { finishJob(job) } else { openPreview(job) }
    }

    /// The page of a first message under way: the message, a line under it, and a box to write the next one in.
    func openPreview(_ job: NewJob, underPanel covered: Bool = false) {
        operation { [weak self] g in
            guard let self, self.current(g) else { return }
            self.useSource(job.app)
            let words = oneLine(job.text, limit: 50)
            var chat = Chat(id: job.preview, title: words.isEmpty ? "新对话" : words)
            chat.folder = job.label
            chat.status = "creating"
            chat.app = job.app
            let turn = {
                self.clearReading()
                self.chat = chat
                self.screen = .reading
            }
            if covered { self.underPanel(turn) } else { self.turnPage(turn) }
        }
    }

    /// The page of a first message has become its conversation: nobody went anywhere, so whoever writes there writes on, and
    /// what stands open over it stays open.
    public func grew(from old: ChatKey?, to next: ChatKey?) -> Bool {
        guard isNewPage(old?.chat), let next, let handoff else { return false }
        return handoff.id == next.chat && handoff.app == next.app
    }

    /// The computer made it: its page becomes the conversation, and words written there go along (web finish).
    public func finishJob(_ job: NewJob) {
        let id = job.createdID
        guard !id.isEmpty, let device else { return }
        let made = job.pending["app"].string()
        let app = made.isEmpty ? job.app : made
        let from = ChatKey(scope: scope, device: device.id, app: job.app, chat: job.preview)
        let to = ChatKey(scope: scope, device: device.id, app: app, chat: id)
        operation { [weak self] g in
            guard let self else { return }
            await self.conversation.moveDraft(from: from, to: to)
            self.jobs.drop(job)
            guard self.current(g) else { return }
            self.useSource(app)
            self.handoff = NewHandoff(app: app, id: id, text: job.text)
            let title = job.pending["title"].string()
            let words = oneLine(job.text, limit: 50)
            var chat = Chat(id: id, title: !title.isEmpty ? title : words.isEmpty ? "新对话" : words)
            let folder = job.pending["folder"].string()
            chat.folder = folder.isEmpty ? job.label : folder
            chat.status = "running"
            chat.app = app
            try await self.readChat(g, chat, activeReading: true)
        }
    }

    /// 核对结果: asks the computer where it stands now; never sends it again.
    public func checkJob(_ job: NewJob) {
        if let now = jobs.current(job.request) { jobs.check(now) }
    }

    /// 新建并发送, 用默认文件夹发送: out it goes, into a new folder of that [name] or the default one (empty).
    public func sendJob(_ job: NewJob, into name: String) {
        jobs.into(job, name)
    }

    /// 再发一次: the same request, which the computer makes only once.
    public func sendJobAgain(_ job: NewJob) {
        jobs.again(job)
    }

    /// 打开对话: the conversation the computer reported, even before it was confirmed (web newOpen).
    public func openJobChat(_ job: NewJob) {
        let id = job.createdID
        guard !id.isEmpty else { return }
        if job.accepted {
            finishJob(job)
            return
        }
        let title = job.pending["title"].string()
        let words = oneLine(job.text, limit: 50)
        var chat = Chat(id: id, title: !title.isEmpty ? title : words.isEmpty ? "新对话" : words)
        let folder = job.pending["folder"].string()
        chat.folder = folder.isEmpty ? job.label : folder
        chat.status = "idle"
        chat.app = job.app
        open(chat)
    }

    /// 移除: the phone stops following it; a conversation the computer made still shows in the list.
    public func removeJob(_ job: NewJob) {
        jobs.drop(job)
        if chat?.id == job.preview { back() }
    }

    /// 改一改, 换个文件夹: a first message that did not go out goes back into the panel, to change and send again. False when it
    /// cannot now; its page stays.
    @discardableResult public func restoreJob(_ job: NewJob) async -> Bool {
        guard job.state == "failed", jobs.current(job.request) == job, pendingNew == nil, let device else { return false }
        guard newApp(job.app) == job.app else {
            let name = catalog.name(job.app)
            notice = Labels.pick("电脑上现在没有 \(name)", english: "\(name) isn’t on this computer now")
            return false
        }
        // Two messages cannot stand in one box. Said here, where this one is, instead of opening the other one.
        let place = homePlace
        let draft = await workspace.newDraft(ChatKey(scope: scope, device: device.id, app: job.app, chat: "@new"))
        guard homePlace == place, jobs.current(job.request) == job, pendingNew == nil else { return false }
        guard WorkspaceModel.vacant(draft) else {
            notice = Labels.pick("新对话里还有没发的草稿，先发掉或清空", english: "The new conversation still holds an unsent draft. Send or clear it first")
            return false
        }
        if chat?.id == job.preview { leavePage { back() } }
        startNew(app: job.app, restore: job)
        return true
    }

    /// The jobs to show above the list: those whose page is not the one open.
    public var dockJobs: [NewJob] {
        jobs.jobs.filter { $0.preview != chat?.id }
    }
}
