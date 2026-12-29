import Foundation
import TeleplyModel

/// The panes and the new-conversation sheet (spec 4.4; Android WorkspaceController, web new-chat-ui.js).
extension WorkspaceModel {
    /// Opens a pane; the new-conversation sheet opens at once with what this phone has.
    public func panel(_ name: String) {
        paneRead?.cancel()
        paneGeneration += 1
        dropFile()
        pane = name
        data = [:]
        paneBusy = false
        paneError = nil
        if name == "new" {
            newNote = nil
            openNew()
        } else {
            refresh(name)
        }
    }

    /// Closes whichever pane is open; the drafts stay.
    public func close() {
        // The panel may go while the computer is still asked for the message's number: nothing was sent, the words stay.
        if pane == "new", busy {
            work?.cancel()
            busy = false
        }
        // A list or the steps that lie over the panel go with it, and do not come up with the next one.
        if pane == "new", picker != nil { closePicker() }
        newPlan.cancel()
        forgetFolder()
        paneRead?.cancel()
        paneGeneration += 1
        pane = nil
        data = [:]
        paneBusy = false
        paneError = nil
        pictureFiles = []
        pictureIndex = 0
        dropFile()
    }

    /// Refresh every time, keeping recent capabilities from this connection while the reply is in flight.
    func openNew() {
        guard let key, let client, key.chat == "@new" else { return }
        newOptionsCurrent = newListIsFresh(key)
        foldersCurrent = foldersAreFresh(key)
        if catalog.isLegacy(key.app) {
            loadNewFolders()
            let caps = catalog.caps(key.app)
            loadNewModels()
            if key.app == "deepseek", caps.newPermission { loadNewPermissions() }
        } else {
            loadAgentOptions()
        }
        // After the reads began: a folder is not called missing on the word of an older list.
        settleFolder()
        newIDRead = Task { [weak self] in _ = try? await self?.ensureNewID(key, client) }
    }

    /// The main page shows the draft's model and level without the sheet: the same lists, no request id.
    public func prepareNew(force: Bool = false) {
        guard let key, key.chat == "@new", client != nil, ready, pane == nil else { return }
        let time = now()
        if !force, let last = newAskedAt[key], last.connection == clientGeneration,
           (0..<Self.newListAgain).contains(time - last.at) { return }
        newAskedAt[key] = (time, clientGeneration)
        loadNewModels()
    }

    /// The lists are being read and the last ones are not from this visit: a choice is not called missing meanwhile.
    public var newOptionsPending: Bool {
        !newOptionsCurrent && newOptionsReading
    }

    private func receivedNewOptions(_ key: ChatKey) {
        newReadAt[key] = (now(), clientGeneration)
        newOptionsCurrent = true
    }

    private func failedNewOptions(_ key: ChatKey) {
        newOptionsCurrent = false
        newReadAt[key] = nil
        newAskedAt[key] = nil
    }

    /// The folders of the last time stay, and what is wanted is settled with them.
    private func failedNewFolders(_ key: ChatKey) {
        foldersCurrent = false
        foldersReadAt[key] = nil
        settleFolder()
    }

    public func loadNewFolders() {
        if isGenericNew() { loadAgentOptions(); return }
        loadNewList("folders") { key, client in try await client.detail(device: key.device, route: "chat/folders", query: [("app", key.app)]) }
    }

    /// The models a new conversation may start on; the computer answers from what its menus showed before (cheap).
    public func loadNewModels() {
        if isGenericNew() { loadAgentOptions(); return }
        loadNewList("models") { key, client in try await client.detail(device: key.device, route: "chat/new/options", query: [("app", key.app)]) }
    }

    public func loadNewPermissions() {
        guard key?.app == "deepseek" else { loadNewModels(); return }
        loadNewList("permissions") { key, client in try await client.detail(device: key.device, route: "deepseek/permissions") }
    }

    /// Whether the new-conversation sheet is for an assistant with its own addresses (handoff 3.4).
    func isGenericNew() -> Bool {
        guard let key, key.chat == "@new" else { return false }
        return !catalog.isLegacy(key.app)
    }

    /// A new assistant's 新建对话 lists, read once and filling both the project row and the model row: its own
    /// `/options` names the projects (each folder shown under its project's name) and says what the model is.
    public func loadAgentOptions() {
        guard let key, let client, key.chat == "@new", newReads["options"] == nil,
              !catalog.isLegacy(key.app) else { return }
        let binding = generation
        let synthetic = synthetic
        newOptionsReading = true
        newReads["options"] = Task { [weak self] in
            do {
                let options = try await client.agentOptions(device: key.device, agent: key.app)
                guard let self, self.generation == binding else { return }
                self.newReads["options"] = nil
                self.newOptionsReading = false
                guard self.key == key else { return }
                var next = (self.lists[key] ?? [:]).object
                next["folders"] = Self.projectFolders(options)
                next["models"] = options
                self.receivedNewOptions(key)
                self.lists[key] = .object(next)
                self.newData = .object(next)
                self.newNote = nil
                self.settleFolder()
                if !synthetic {
                    await self.store?.setDetail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "new_lists",
                                                value: jsonText(.object(next)))
                }
            } catch {
                guard let self, self.generation == binding else { return }
                self.newReads["options"] = nil
                self.newOptionsReading = false
                guard self.key == key, !Task.isCancelled, !(error is CancellationError) else { return }
                self.failedNewOptions(key)
                self.settleFolder()
                self.newNote = String(format: NSLocalizedString("电脑上的项目这次没读到：%@，先用手机上记着的", bundle: .main, comment: ""),
                                      describe(error))
            }
        }
    }

    func loadNewList(_ name: String, _ read: @escaping (ChatKey, RelayClient) async throws -> JSONValue) {
        guard let key, let client, key.chat == "@new", newReads[name] == nil else { return }
        let binding = generation
        let synthetic = synthetic
        if name == "models" { newOptionsReading = true }
        if name == "folders" { foldersReading = true }
        newReads[name] = Task { [weak self] in
            do {
                let value = try await read(key, client)
                guard let self, self.generation == binding else { return }
                self.newReads[name] = nil
                if name == "models" { self.newOptionsReading = false }
                if name == "folders" { self.foldersReading = false }
                guard self.key == key else { return }
                var next = (self.lists[key] ?? [:]).object
                next[name] = value
                self.lists[key] = .object(next)
                if name == "models" { self.receivedNewOptions(key) }
                if name == "folders" {
                    self.foldersReadAt[key] = (self.now(), self.clientGeneration)
                    self.foldersCurrent = true
                }
                self.newData = .object(next)
                self.settleFolder()
                if !synthetic {
                    await self.store?.setDetail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "new_lists", value: jsonText(.object(next)))
                }
            } catch {
                guard let self, self.generation == binding else { return }
                self.newReads[name] = nil
                if name == "models" { self.newOptionsReading = false }
                if name == "folders" { self.foldersReading = false }
                guard self.key == key, !(error is CancellationError) else { return }
                if name != "permissions" && Task.isCancelled { return }
                if name == "models" { self.failedNewOptions(key) }
                if name == "folders" { self.failedNewFolders(key) }
                let what = name == "folders" ? NSLocalizedString("项目文件夹", bundle: .main, comment: "")
                    : name == "models" ? NSLocalizedString("模型列表", bundle: .main, comment: "")
                    : NSLocalizedString("权限选项", bundle: .main, comment: "")
                self.newNote = String(format: NSLocalizedString("电脑上的%@这次没读到：%@，先用手机上记着的", bundle: .main, comment: ""),
                                      what, describe(error))
            }
        }
    }

    /// The draft's request id: asked once, kept with the draft until the first message goes.
    func ensureNewID(_ key: ChatKey, _ client: RelayClient) async throws -> String {
        let old = current(key)["new_id"].string()
        if !old.isEmpty { return old }
        if let asking = draftIDs[key] { return try await asking.value }
        let asking = Task { () async throws -> String in
            defer { self.draftIDs[key] = nil }
            let reply = try await client.detail(device: key.device, route: "chat/new/draft", body: [:], deadline: 10)
            let id = reply["request_id"].string()
            guard id.utf8.count == 32, id.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
                throw ReadFailure("电脑给的请求编号不对，请重试")
            }
            // Install before *any* waiter resumes (sheet, upload or send).
            // A late waiter must never put the consumed id back into a fresh draft.
            var next = self.current(key).object
            next["new_id"] = .string(id)
            self.keep(key, .object(next))
            return id
        }
        draftIDs[key] = asking
        return try await asking.value
    }

    /// 创建并发送 (web new-chat-ui.js send, 10-16): the draft becomes a job of its own and the sheet starts afresh at
    /// once, keeping the source, project and picks; the job is sent and followed outside the sheet, so nothing here
    /// waits on the computer but the draft's request id.
    public func create() {
        guard newPlan.reviewing == nil else { return }
        create(plannedMessage: nil)
    }

    // Do not rewrite first_message. A failed preflight must leave an editable goal, without appended steps.
    func create(plannedMessage: String?) {
        guard let key, let client, ready, key.chat == "@new", !busy else { return }
        let binding = generation
        busy = true
        error = nil
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let rid = try await self.ensureNewID(key, client)
                guard !Task.isCancelled, self.key == key, self.generation == binding else { return }
                let saved = self.current(key)
                let extras = try self.sendExtras()
                let text = plannedMessage ?? saved["first_message"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                let allowsExtras = self.catalog.isLegacy(key.app) || self.catalog.caps(key.app).newAttachments
                guard allowsExtras || (saved["uploads"].array.isEmpty && saved["references"].array.isEmpty) else {
                    throw ReadFailure("此助手不支持附带材料，请返回检查")
                }
                let references = extras["references"]
                let images = saved["uploads"].array.filter { $0["image"].bool() && $0["meta"].isObject }.map { $0["meta"] }
                guard !text.isEmpty || !images.isEmpty || !references.array.isEmpty else { throw ReadFailure("请输入首条消息") }
                let catalog = self.catalog
                let caps = catalog.caps(key.app)
                let generic = !catalog.isLegacy(key.app)
                guard caps.new else { throw ReadFailure("请返回重选主助手") }
                // The panel asks before it comes this far.
                if self.pane == "new", self.wish != nil { throw ReadFailure(Labels.pick("先选好放在哪个文件夹", english: "Choose a folder first.")) }
                let newFolder = saved["new_folder"].string()
                let folder = newFolder.isEmpty ? saved["folder"].string() : ""
                let projectless = newFolder.isEmpty && caps.newProjectless && (saved["projectless"].bool() || folder.isEmpty)
                guard !folder.isEmpty || projectless || !newFolder.isEmpty else {
                    throw ReadFailure(generic
                        ? String(format: NSLocalizedString("%@ 的新对话要选一个项目", bundle: .main, comment: ""), catalog.name(key.app))
                        : "DeepSeek 要选一个工作区")
                }
                if !folder.isEmpty, !projectless, ownFolders(key.app), self.pane == "new" {
                    guard self.newFoldersCurrent, self.newFolderRows.contains(where: { $0["path"].string() == folder }) else {
                        throw ReadFailure(Labels.pick("请从电脑现有的工作区中选择", english: "Choose an existing workspace on this computer."))
                    }
                }
                var body: [String: JSONValue] = ["request_id": .string(rid), "app": .string(key.app), "folder": .string(projectless ? "" : folder),
                                                 "text": .string(text), "attachments": extras["attachments"],
                                                 "references": references]
                if projectless { body["projectless"] = true }
                try self.newOptions.apply(to: &body)
                let name = self.newData["folders"]["items"].array.first { $0["path"].string() == folder }?["name"].string() ?? ""
                let job = NewJob(request: rid, app: key.app, folder: projectless ? "" : folder, projectless: projectless,
                                 label: !newFolder.isEmpty ? newFolder : (projectless ? "" : (name.isEmpty ? folderTail(folder) : name)), text: text,
                                 references: references, images: .array(images), body: .object(body),
                                 pending: ["state": "creating", "message": "正在创建对话…"], created: self.now(),
                                 makes: self.newOptions.offers("create_folder"))
                // The sheet starts afresh: same source, project and picks; the words, files and request id go with the job.
                var fresh = saved.object
                for field in ["new_id", "first_message", "uploads", "references", "new_folder", "new_mode", "new_speed"] { fresh[field] = nil }
                // A dangerous approval belongs only to the request just made.
                if saved["permission_confirmed"].bool() {
                    for field in ["new_permission", "new_permission_name", "permission_confirmed"] { fresh[field] = nil }
                }
                // Hand off in the same actor turn. No gap where switching panes can
                // lose both the request and the words after the draft was cleared.
                self.keep(key, .object(fresh))
                self.busy = false
                self.created(job)
                // The steps go last: their page is put away with the panel under it, not by itself before.
                self.newPlan.reset()
            } catch {
                if Task.isCancelled { return }
                if self.key == key && self.generation == binding { self.error = "还没发出，草稿还在：" + describe(error) }
            }
            if self.key == key && self.generation == binding { self.busy = false }
        }
    }

    /// Nothing was written or attached there yet.
    static func vacant(_ draft: JSONValue) -> Bool {
        draft["uploads"].array.isEmpty && draft["references"].array.isEmpty
            && draft["first_message"].string().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 改一改 (web restore): a first message that was not sent goes back into the sheet to change and send again. Its pictures
    /// went up under its request number: they come along while the computer has not taken that one, else the sheet says so.
    @discardableResult public func restoreNew(_ job: NewJob) -> Bool {
        guard let key, key.chat == "@new", key.app == job.app else { return false }
        let existing = current(key)
        guard Self.vacant(existing) else {
            error = Labels.pick("已有草稿，未覆盖。处理完草稿后，可从列表再次恢复首句。", english: "Existing draft kept. Finish it before restoring the failed message from the list.")
            return false
        }
        var next = existing.object
        newPlan.reset()
        next["first_message"] = .string(job.text)
        next["folder"] = .string(job.folder)
        next["projectless"] = .bool(job.projectless)
        next["new_folder"] = job.body["new_folder"]
        let settings = job.body["settings"]
        next["new_model"] = settings["model"]
        next["new_model_label"] = nil
        next["new_effort"] = settings["effort"]
        next["new_effort_pick"] = settings["effort"]
        next["new_speed"] = settings["speed"]
        next["new_mode"] = settings["goal"].bool() ? "goal" : (settings["managed"].bool() ? "managed" : settings["mode"])
        next["new_permission"] = job.body["permission"]
        next["new_permission_name"] = nil
        next["permission_confirmed"] = false
        next["references"] = job.references.array.isEmpty ? [] : job.references
        next["uploads"] = .array(!job.refused ? [] : job.images.array.map { meta in
            let name = meta["name"].string()
            return ["local": .string(newID()), "name": .string(name.isEmpty ? Labels.pick("图片", english: "Image") : name),
                    "image": true, "status": "ready", "meta": meta]
        })
        next["new_id"] = job.refused ? .string(job.request) : nil
        keep(key, .object(next))
        if !job.refused, !job.images.array.isEmpty { error = Labels.pick("照片没有跟着恢复，请重新添加", english: "Add the photos again.") }
        return true
    }

    /// 权限 for a new conversation; an empty option is 默认权限.
    public func setNewPermission(_ option: JSONValue, confirmed: Bool = false) {
        let dangerous = NewChatOptions.dangerous(option)
        guard let key, key.chat == "@new", ready, !busy, !dangerous || confirmed else { return }
        var next = current(key).object
        next["new_permission"] = .string(option["value"].string())
        next["new_permission_name"] = .string(option["name"].string())
        next["permission_confirmed"] = .bool(dangerous && confirmed)
        keep(key, .object(next))
    }

    /// A pane's list read again (references, computer files, conversation files).
    public func refresh(_ name: String? = nil, query: String = "", offset: String = "0", fresh: Bool = false) {
        let name = name ?? pane ?? ""
        if name == "new" {
            loadNewFolders()
            return
        }
        readPane(name, query: query, offset: offset, fresh: fresh)
    }
}
