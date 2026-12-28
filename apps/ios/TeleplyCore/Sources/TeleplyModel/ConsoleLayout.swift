public struct LayoutGroup: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let items: [String]
    public let sort: String

    public init(id: String, name: String, items: [String], sort: String = "manual") {
        self.id = id
        self.name = name
        self.items = items
        self.sort = sort
    }
}

public struct ConsoleLayout: Sendable, Equatable {
    public var pinned: [String] = []
    public var pinnedSort = "manual"
    public var groups: [LayoutGroup] = []
    public var chainLatest: [String: String] = [:]
    public init() {}

    public func groupOf(_ key: String) -> LayoutGroup? { groups.first { $0.items.contains(key) } }
    public func isPinned(_ key: String) -> Bool { pinned.contains(key) }
    public func placed() -> Set<String> { Set(pinned + groups.flatMap(\.items)) }
}

public func parseConsoleLayout(_ json: JSONValue) -> ConsoleLayout {
    func keys(_ value: JSONValue) -> [String] {
        value.array.compactMap { if case .string(let key) = $0 { return key }; return nil }
    }
    func sort(_ value: JSONValue) -> String { value == "updated" ? "updated" : "manual" }
    var layout = ConsoleLayout()
    layout.pinned = keys(json["pinned"])
    layout.pinnedSort = sort(json["pinned_sort"])
    for group in json["groups"].array {
        guard case .string(let id) = group["id"], !id.isEmpty else { continue }
        let name: String
        if case .string(let text) = group["name"] { name = text } else { name = "" }
        layout.groups.append(LayoutGroup(id: id, name: name, items: keys(group["items"]), sort: sort(group["sort"])))
    }
    for chain in json["chains"].array {
        guard case .string(let latest) = chain["latest"], !latest.isEmpty else { continue }
        for key in keys(chain["keys"]) where layout.chainLatest[key] == nil { layout.chainLatest[key] = latest }
    }
    return layout
}

/// `layout_revision` in /api/status: goes up with every change of pins and groups; nil from a computer that does not say it.
public func parseLayoutRevision(_ json: JSONValue) -> Int64? {
    guard case .number(let number) = json["layout_revision"] else { return nil }
    return Int64(exactly: number)
}

public func parseLayoutRows(_ json: JSONValue) -> [String: Chat] {
    json["rows"].object.compactMapValues { try? parseChat($0) }
}

public func layoutStatusMatches(_ filter: String, _ status: String) -> Bool { filter == "all" || filter == status }

public struct MineSection: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let rows: [Chat]
    public let group: LayoutGroup?
}

public func mineSections(chats: [Chat], layout: ConsoleLayout, rows: [String: Chat], hidden: Set<String>,
                         source: String, status: String, more: Bool) -> [MineSection] {
    let sources = listSourceIDs(source)
    var byKey = rows
    for chat in chats { byKey[rowKey(chat)] = chat }
    func visible(_ keys: [String], _ sort: String) -> [Chat] {
        let found = keys.compactMap { hidden.contains($0) ? nil : byKey[$0] }.filter {
            (sources.isEmpty || sources.contains($0.app)) && layoutStatusMatches(status, $0.status)
        }
        return sort == "updated" ? found.sorted { $0.updated > $1.updated } : found
    }
    var sections: [MineSection] = []
    let pins = visible(layout.pinned, layout.pinnedSort)
    if !pins.isEmpty { sections.append(MineSection(id: "__pinned__", title: "置顶", rows: pins, group: nil)) }
    for group in layout.groups {
        sections.append(MineSection(id: group.id, title: group.name, rows: visible(group.items, group.sort), group: group))
    }
    let placed = layout.placed()
    let others = chats.filter { chat in
        let key = rowKey(chat)
        return !hidden.contains(key) && !placed.contains(key) && layout.chainLatest[key].map(placed.contains) != true
    }
    if more || !others.isEmpty { sections.append(MineSection(id: "__other__", title: "其他对话", rows: others, group: nil)) }
    return sections
}

public func mineListItems(_ sections: [MineSection], folded: Set<String>, expanded: Set<String>, more: [String: [Chat]]) -> [ListItem] {
    var items: [ListItem] = []
    let newGroup = ListItem(id: "new-group", kind: .newGroup)
    for section in sections {
        let other = section.id == "__other__"
        if other { items.append(newGroup) }
        let closed = !other && folded.contains(section.id)
        items.append(ListItem(id: "section:" + section.id, kind: .section(id: section.id, title: section.title,
                              count: other ? nil : section.rows.count, folded: other ? nil : closed, group: section.group)))
        if closed { continue }
        if section.group?.items.isEmpty == true {
            items.append(ListItem(id: "empty:" + section.id, kind: .emptyGroup(section.id)))
        }
        for (index, chat) in section.rows.enumerated() {
            items.append(ListItem(id: "chat:" + rowKey(chat), kind: .chat(chat, first: index == 0)))
            items += childListItems(chat, expanded: expanded, more: more)
        }
    }
    if sections.last?.id != "__other__" { items.append(newGroup) }
    return items
}

public let listGroups: [(value: String, label: String)] = [
    ("mine", "我的分组"), ("none", "不分组"), ("project", "按项目"), ("app", "按来源应用")
]

public func validListGroup(_ value: String) -> String { listGroups.contains { $0.value == value } ? value : "mine" }

public func layoutMeta(_ chat: Chat) -> JSONValue {
    var fields: [String: JSONValue] = ["app": .string(chat.app), "id": .string(chat.id), "title": .string(chat.title)]
    if !chat.folder.isEmpty { fields["folder"] = .string(chat.folder) }
    return .object(fields)
}
