import Foundation
import TeleplyModel

/// The folder a new conversation will work in (Android WorkspaceController): chosen by hand, named as a new one, or wanted
/// before it is known which of the computer's folders it is.
extension WorkspaceModel {
    /// The computer's folders, as the panel's card lists them.
    public var newFolderRows: [JSONValue] { newData["folders"]["items"].array }

    /// They are what the computer has now, not what this phone kept of the last time.
    public var newFoldersCurrent: Bool {
        guard let key, key.chat == "@new" else { return false }
        return catalog.isLegacy(key.app) ? foldersCurrent : newOptionsCurrent
    }

    /// They are being read right now.
    public var newFoldersReading: Bool {
        guard let key, key.chat == "@new" else { return false }
        return catalog.isLegacy(key.app) ? foldersReading : newOptionsReading
    }

    /// 项目 of a new conversation: a folder, or 无项目. Chosen skills belong to the old folder and are dropped (web).
    public func chooseFolder(_ path: String, projectless: Bool) {
        chooseDestination(path, projectless: projectless, name: "")
    }

    /// Chosen by hand, one of the computer's; empty for the default folder.
    public func pickFolder(_ path: String) {
        guard let key, key.chat == "@new", ready, !busy else { return }
        folderBefore = nil
        folderAim = path.isEmpty ? FolderWish("") : FolderWish(folderTail(path), places: [path])
        chooseDestination(path, projectless: path.isEmpty, name: "")
    }

    public func chooseNewFolder(_ name: String) {
        guard let key, key.chat == "@new", ready, !busy else { return }
        let options = newOptions
        guard options.offers("create_folder"), NewChatOptions.folderIssue(name) == nil else { return }
        // Teleply has made one of that name before: that one it is.
        let made = folderPlace(options.folderParent) + "/" + name.lowercased()
        if let old = newFolderRows.map({ $0["path"].string() }).first(where: { folderPlace($0) == made }) {
            pickFolder(old)
            return
        }
        folderBefore = nil
        folderAim = FolderWish(name, make: true)
        chooseDestination("", projectless: false, name: name)
    }

    /// A new conversation is wanted in a folder known by its name. The draft keeps its own one until this is settled.
    func wishFolder(_ wanted: FolderWish) {
        guard let key, key.chat == "@new", ready, !busy else { return }
        folderAim = wanted
        folderBefore = nil
        if wanted.name.isEmpty {
            // An assistant that only works in its own folders keeps the one it has.
            if catalog.caps(key.app).newProjectless { chooseDestination("", projectless: true, name: "") }
            return
        }
        wish = wanted
        settleFolder()
    }

    /// The question has come up by itself once.
    public func folderAsked() {
        wish?.ask = false
    }

    /// The panel's folder line: the name on it. Nil while there is nothing to say yet, or nothing is chosen where something has to be.
    public func folderName(_ folders: [NewFolder]) -> String? {
        if let wish { return wish.name }
        let saved = saved, making = saved["new_folder"].string(), folder = saved["folder"].string()
        if !making.isEmpty { return making }
        if !folder.isEmpty { return folders.first { $0.id == folderPlace(folder) }?.name ?? folderTail(folder) }
        // One of those there are is taken in a moment.
        guard newOptions.offersDefault, saved["projectless"].bool() || newData["folders"].isObject && folders.isEmpty else { return nil }
        return Labels.pick("默认文件夹", english: "Default folder")
    }

    /// Nothing is chosen, something has to be, and nothing will be by itself any more.
    public func folderHint(_ folders: [NewFolder]) -> Bool {
        folderName(folders) == nil && !newOptions.offersDefault && newData["folders"].isObject && (newFoldersCurrent || !newFoldersReading)
    }

    /// The new folder that is made when the first message goes out; empty for none.
    public var folderMaking: String { wish == nil ? saved["new_folder"].string() : "" }

    /// A draft without a folder begins in the one used last. DeepSeek's workspaces are only ever chosen by hand.
    public func takeFirstFolder(_ folders: [NewFolder]) {
        guard let key, key.chat == "@new", pane == "new", ready, !busy, key.app != "deepseek", wish == nil, saved["folder"].string().isEmpty,
              saved["new_folder"].string().isEmpty, !saved["projectless"].bool(), let first = folders.first,
              !ownFolders(key.app) || newFoldersCurrent else { return }
        chooseFolder(first.path, projectless: false)
    }

    /// Finds the wanted folder among the computer's. The list may be the one of the last time: it answers at once, and the
    /// computer's own, a moment later, can still say otherwise. A folder of the draft that has gone since is asked about too.
    func settleFolder() {
        guard let key, key.chat == "@new", ready, !busy else { return }
        let rows = newFolderRows
        // What this phone has is good enough to choose from. Nothing is called missing while the computer is being asked.
        let certain = newFoldersCurrent && !newFoldersReading
        let own = ownFolders(key.app)
        let wanted: FolderWish
        if let wish {
            wanted = wish
        } else {
            let chosen = saved["folder"].string(), place = folderPlace(chosen)
            guard certain, !rows.isEmpty, !chosen.isEmpty, own || ["codex", "claude"].contains(key.app),
                  !rows.contains(where: { folderPlace($0["path"].string()) == place }) else { return }
            if let aim = folderAim, aim.places.contains(where: { folderPlace($0) == place }) {
                wanted = aim
            } else {
                wanted = FolderWish(folderTail(chosen), places: [chosen])
            }
        }
        if let found = wanted.among(rows) ?? (certain || own ? nil : wanted.likely()) {
            if certain {
                folderBefore = nil
            } else if folderBefore == nil {
                folderBefore = (saved["folder"].string(), saved["projectless"].bool(), saved["new_folder"].string())
            }
            if let aim = folderAim, !aim.places.contains(found) { folderAim?.places = [found] + aim.places }
            chooseDestination(found, projectless: false, name: "")
        } else if wanted.make, newOptions.offers("create_folder") {
            chooseDestination("", projectless: false, name: wanted.name)
        } else if wanted.make, newOptionsReading {
            // Whether one can be made comes with the models.
            return
        } else if certain || !newFoldersReading && !rows.isEmpty {
            if let before = folderBefore {
                folderBefore = nil
                chooseDestination(before.path, projectless: before.projectless, name: before.name)
            }
            wish = wanted
            wish?.missing = true
        }
    }

    /// Nothing is wanted any more: the panel went away, or another assistant's draft came in.
    func forgetFolder() {
        wish = nil
        folderAim = nil
        folderBefore = nil
    }

    private func chooseDestination(_ path: String, projectless: Bool, name: String) {
        guard let key, key.chat == "@new", ready, !busy else { return }
        wish = nil
        let saved = current(key)
        if saved["new_folder"].string() == name && saved["folder"].string() == path && saved["projectless"].bool() == projectless { return }
        paneRead?.cancel()
        paneGeneration += 1
        var next = saved.object
        next["new_folder"] = name.isEmpty ? nil : .string(name)
        next["folder"] = .string(path)
        next["projectless"] = .bool(projectless)
        next["references"] = .array(saved["references"].array.filter { $0["kind"].string() != "skill" })
        keep(key, .object(next))
    }
}
