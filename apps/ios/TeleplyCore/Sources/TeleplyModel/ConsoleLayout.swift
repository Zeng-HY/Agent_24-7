import Foundation

public struct ConsoleLayoutMeta: Sendable, Equatable {
    public var app: String
    public var id: String
    public var title: String
    public var folder: String
    public var cwd: String

    public init(app: String,
                id: String,
                title: String,
                folder: String = "",
                cwd: String = "") {
        self.app = app
        self.id = id
        self.title = title
        self.folder = folder
        self.cwd = cwd
    }
}

public struct ConsoleGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var color: String
    public var items: [String]
    public var sort: String
    public var collapsed: Bool

    public init(id: String,
                name: String,
                color: String = "blue",
                items: [String] = [],
                sort: String = "manual",
                collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.color = color
        self.items = items
        self.sort = sort
        self.collapsed = collapsed
    }
}

public struct ConsoleLayout: Sendable, Equatable {
    public var version: Int
    public var updatedAt: Int64
    public var pinned: [String]
    public var pinnedSort: String
    public var pinnedCollapsed: Bool
    public var groups: [ConsoleGroup]
    public var metaCache: [String: ConsoleLayoutMeta]
    public var rows: [String: Chat]
    public var revision: Int64

    public init(version: Int = 1,
                updatedAt: Int64 = 0,
                pinned: [String] = [],
                pinnedSort: String = "manual",
                pinnedCollapsed: Bool = false,
                groups: [ConsoleGroup] = [],
                metaCache: [String: ConsoleLayoutMeta] = [:],
                rows: [String: Chat] = [:],
                revision: Int64) {
        self.version = version
        self.updatedAt = updatedAt
        self.pinned = pinned
        self.pinnedSort = pinnedSort
        self.pinnedCollapsed = pinnedCollapsed
        self.groups = groups
        self.metaCache = metaCache
        self.rows = rows
        self.revision = revision
    }
}

public struct ConsoleSectionEntry: Sendable, Equatable, Identifiable {
    public let key: String
    public let app: String
    public let fallbackTitle: String
    public let chat: Chat?
    public var id: String { key }

    public init(key: String,
                app: String,
                fallbackTitle: String,
                chat: Chat?) {
        self.key = key
        self.app = app
        self.fallbackTitle = fallbackTitle
        self.chat = chat
    }
}

public struct ConsoleSection: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let color: String
    public let isPinned: Bool
    public let defaultCollapsed: Bool
    public let entries: [ConsoleSectionEntry]

    public init(id: String,
                title: String,
                color: String,
                isPinned: Bool,
                defaultCollapsed: Bool,
                entries: [ConsoleSectionEntry]) {
        self.id = id
        self.title = title
        self.color = color
        self.isPinned = isPinned
        self.defaultCollapsed = defaultCollapsed
        self.entries = entries
    }
}

public func parseLayoutRevision(_ json: JSONValue) -> Int64? {
    guard case .number(let n) = json["layout_revision"] else { return nil }
    return Int64(exactly: n)
}

public func splitConversationKey(_ key: String) -> (app: String, id: String) {
    guard let colon = key.firstIndex(of: ":") else { return ("", key) }
    return (String(key[..<colon]), String(key[key.index(after: colon)...]))
}

private func layoutKeys(_ value: JSONValue) -> [String] {
    var seen = Set<String>()
    return value.array.compactMap {
        guard case .string(let raw) = $0 else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && seen.insert(key).inserted ? key : nil
    }
}

public func parseConsoleLayout(_ json: JSONValue) -> ConsoleLayout? {
    guard json["rows"].isObject, case .number(let n) = json["revision"], let revision = Int64(exactly: n) else { return nil }
    let rows = json["rows"].object.compactMapValues { value -> Chat? in
        guard let chat = try? parseChat(value), !chat.app.isEmpty, !chat.id.isEmpty else { return nil }
        return chat
    }
    let meta = json["meta_cache"].object.compactMapValues { value -> ConsoleLayoutMeta? in
        guard value.isObject else { return nil }
        return ConsoleLayoutMeta(app: value["app"].string(), id: value["id"].string(), title: value["title"].string(),
                                 folder: value["folder"].string(), cwd: value["cwd"].string())
    }
    let groups = json["groups"].array.compactMap { value -> ConsoleGroup? in
        let id = value["id"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isObject, !id.isEmpty else { return nil }
        let color = value["color"].string()
        return ConsoleGroup(id: id, name: value["name"].string().trimmingCharacters(in: .whitespacesAndNewlines),
                            color: color.isEmpty ? "blue" : color, items: layoutKeys(value["items"]),
                            sort: value["sort"].string() == "updated" ? "updated" : "manual", collapsed: value["collapsed"].bool())
    }
    return ConsoleLayout(version: json["version"].int(or: 1), updatedAt: json["updated_at"].int64(),
                         pinned: layoutKeys(json["pinned"]), pinnedSort: json["pinned_sort"].string() == "updated" ? "updated" : "manual",
                         pinnedCollapsed: json["pinned_collapsed"].bool(), groups: groups, metaCache: meta, rows: rows, revision: revision)
}

public func sortedConsoleEntries(keys: [String], sort: String, rows: [String: Chat],
                                 metaCache: [String: ConsoleLayoutMeta]) -> [ConsoleSectionEntry] {
    let entries = keys.map { key in
        let parts = splitConversationKey(key)
        let chat = rows[key]
        let meta = metaCache[key]
        let app = [chat?.app, meta?.app, parts.app].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let title = meta?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ConsoleSectionEntry(key: key, app: app, fallbackTitle: title.isEmpty ? (parts.id.isEmpty ? key : parts.id) : title, chat: chat)
    }
    return sort == "updated" ? entries.sorted { ($0.chat?.updated ?? 0) > ($1.chat?.updated ?? 0) } : entries
}

public func visibleConsoleSections(layout: ConsoleLayout?, query: String, status: String, source: String) -> [ConsoleSection] {
    guard let layout, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, status == "all" else { return [] }
    let allowed = source == "all" ? nil : listSourceIDs(source)
    var sections: [ConsoleSection] = []
    func append(_ id: String, _ title: String, _ color: String, pinned: Bool, collapsed: Bool, keys: [String], sort: String) {
        let entries = sortedConsoleEntries(keys: keys, sort: sort, rows: layout.rows, metaCache: layout.metaCache).filter { entry in
            allowed.map { !entry.app.isEmpty && $0.contains(entry.app) } ?? true
        }
        if !entries.isEmpty {
            sections.append(ConsoleSection(id: id, title: title, color: color, isPinned: pinned, defaultCollapsed: collapsed, entries: entries))
        }
    }
    append("__pinned__", "置顶", "", pinned: true, collapsed: layout.pinnedCollapsed, keys: layout.pinned, sort: layout.pinnedSort)
    for group in layout.groups {
        append(group.id, group.name.isEmpty ? "未命名分组" : group.name, group.color, pinned: false,
               collapsed: group.collapsed, keys: group.items, sort: group.sort)
    }
    return sections
}

public func consolePinRequestBody(chat: Chat) -> JSONValue {
    var meta: [String: JSONValue] = ["app": .string(chat.app), "id": .string(chat.id), "title": .string(chat.title.isEmpty ? "新对话" : chat.title)]
    if !chat.folder.isEmpty { meta["folder"] = .string(chat.folder) }
    return ["action": "move_item", "key": .string(rowKey(chat)), "target_kind": "pinned", "index": 0, "meta": .object(meta)]
}

public func consoleUnpinRequestBody(key: String) -> JSONValue {
    ["action": "unpin_item", "key": .string(key)]
}
