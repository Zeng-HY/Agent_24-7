import Foundation

/// What can be done about a first message that did not go out.
public enum NewAnswer: String, Sendable, CaseIterable {
    /// A new folder of that name, and out it goes.
    case make
    /// The same into the default folder.
    case plain
    /// Another folder is chosen in the panel.
    case folder
    /// The new folder gets another name.
    case rename
    case again
    case edit
    case check
    case open

    public var words: String {
        switch self {
        case .make: return Labels.pick("新建并发送", english: "Create and send")
        case .plain: return Labels.pick("用默认文件夹发送", english: "Send in the default folder")
        case .folder: return Labels.pick("换个文件夹", english: "Another folder")
        case .rename: return Labels.pick("改个名字", english: "Another name")
        case .again: return Labels.pick("再发一次", english: "Send again")
        case .edit: return Labels.pick("改一改", english: "Edit")
        case .check: return Labels.pick("查一下", english: "Check")
        case .open: return Labels.pick("打开对话", english: "Open conversation")
        }
    }
}

/// What stands between a first message and the computer: the words of its row and its page, and the answers to choose from.
public struct NewTrouble: Sendable, Equatable {
    public var title: String
    public var answers: [NewAnswer]
    /// Red: it cannot go the way it is. Everything else is a question.
    public var failed: Bool

    public init(_ title: String, _ answers: [NewAnswer], failed: Bool = false) {
        self.title = title
        self.answers = answers
        self.failed = failed
    }
}

extension NewJob {
    /// Turned away before the computer took it in: its number is still free, and the pictures under it still count.
    public var refused: Bool { state == "failed" && pending["request_id"].string().isEmpty }

    /// Null while nothing is wrong. [plain]: its assistant can begin in no folder.
    public func trouble(plain: Bool = true, catalog: AgentCatalogSnapshot = .current) -> NewTrouble? {
        guard problem else { return nil }
        var said = (note.isEmpty ? pending["message"].string() : note).trimmingCharacters(in: .whitespacesAndNewlines)
        if said.hasSuffix("。") { said.removeLast() }
        let title = said.isEmpty ? newJobState(self) : said
        func has(_ pattern: String) -> Bool { said.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

        if state == "unconfirmed" {
            return NewTrouble(title, (createdID.isEmpty ? [] : [.open]) + [.check] + (retryable ? [.again] : []))
        }
        let own = ownFolders(app)
        if has("同名文件"), !label.isEmpty {
            return NewTrouble(Labels.pick("电脑上已经有「\(label)」这个名字了", english: "“\(label)” already exists on this computer"),
                              [.rename, .folder])
        }
        if !folder.isEmpty, has("文件夹已移除|项目目录已改变|文件夹不存在|已移除或被替换") {
            let tail = folderTail(folder), place = tail.isEmpty ? label : tail
            let name = Labels.sourceName(app, catalog: catalog)
            var answers: [NewAnswer] = []
            if refused {
                if makes && !own { answers = [.make] } else if plain { answers = [.plain] }
            }
            return NewTrouble(own ? Labels.pick("\(name) 里没有「\(place)」", english: "“\(place)” is not in \(name)")
                                  : Labels.pick("电脑上没有「\(place)」文件夹", english: "No “\(place)” folder on this computer"),
                              answers + [.folder])
        }
        if !projectless, has("文件夹|项目目录|工作区|folder|directory") {
            return NewTrouble(title, [.folder] + (refused || retryable ? [.again] : []))
        }
        return NewTrouble(title, refused ? [.edit, .again] : (retryable ? [.again] : []) + [.edit], failed: true)
    }

    /// The same message on its way once more.
    public func underWay() -> NewJob {
        var job = self
        job.note = ""
        job.pending = ["state": "creating", "message": .string(Labels.pick("正在创建对话…", english: "Creating conversation…"))]
        return job
    }

    /// The same message under the same number, into a new folder of that [name], or the default one (empty).
    public func into(_ name: String) -> NewJob {
        var fields = body.object
        fields["folder"] = ""
        fields["new_folder"] = name.isEmpty ? nil : .string(name)
        fields["projectless"] = name.isEmpty ? true : nil
        var job = self
        job.folder = ""
        job.projectless = name.isEmpty
        job.label = name
        job.body = .object(fields)
        return job.underWay()
    }
}
