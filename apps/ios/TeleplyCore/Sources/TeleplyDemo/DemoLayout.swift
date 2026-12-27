import TeleplyModel

struct DemoConsoleLayout {
    var pinned: [String]
    var groups: [(id: String, name: String, items: [String], sort: String)]
    var nextGroup = 1

    init(_ page: [JSONValue]) {
        let keys = page.filter { !$0["group"].bool() && $0["kind"].string().isEmpty }.map(Self.key)
        pinned = Array(keys.prefix(1))
        groups = [("grp_demo", "示例分组", Array(keys.dropFirst().prefix(1)), "manual")]
    }

    static func key(_ row: JSONValue) -> String { row["app"].string() + ":" + row["id"].string() }

    var fields: [String: JSONValue] {
        ["pinned": .array(pinned.map(JSONValue.string)), "pinned_sort": "manual", "chains": [],
         "groups": .array(groups.map { ["id": .string($0.id), "name": .string($0.name),
                                         "items": .array($0.items.map(JSONValue.string)), "sort": .string($0.sort)] })]
    }
}

extension DemoWorld {
    func consoleLayout(rows: Bool) -> JSONValue {
        let page = firstPage()
        return state.withLock { state in
            let layout = state.consoleLayout ?? DemoConsoleLayout(page)
            state.consoleLayout = layout
            var fields = layout.fields
            if rows {
                let keys = Set(layout.pinned + layout.groups.flatMap { $0.items })
                var found: [String: JSONValue] = [:]
                for row in page where keys.contains(DemoConsoleLayout.key(row)) { found[DemoConsoleLayout.key(row)] = row }
                fields["rows"] = .object(found)
            }
            return .object(fields)
        }
    }

    func consoleLayoutAction(_ body: JSONValue) -> (status: Int, reply: JSONValue) {
        let page = firstPage()
        return state.withLock { state in
            var layout = state.consoleLayout ?? DemoConsoleLayout(page)
            let key = body["key"].string()
            let name = body["name"].string()
            let missing: JSONValue = ["error": "找不到这个分组"]
            var created: String?
            switch body["action"].string() {
            case "create_group":
                let id = "grp_fx" + String(layout.nextGroup)
                layout.nextGroup += 1
                layout.groups.insert((id, name, [], "manual"), at: 0)
                created = id
            case "rename_group", "delete_group":
                guard let i = layout.groups.firstIndex(where: { $0.id == body["group_id"].string() }) else { return (400, missing) }
                if body["action"] == "delete_group" { layout.groups.remove(at: i) }
                else { layout.groups[i].name = name }
            case "unpin_item":
                layout.pinned.removeAll { $0 == key }
            case "move_item":
                layout.pinned.removeAll { $0 == key }
                for i in layout.groups.indices { layout.groups[i].items.removeAll { $0 == key } }
                switch body["target_kind"].string() {
                case "pinned": layout.pinned.append(key)
                case "group":
                    guard let i = layout.groups.firstIndex(where: { $0.id == body["target_id"].string() }) else { return (400, missing) }
                    layout.groups[i].items.append(key)
                case "ungrouped": break
                default: return (400, ["error": "不支持的布局操作"])
                }
            default: return (400, ["error": "不支持的布局操作"])
            }
            state.consoleLayout = layout
            state.layoutRevision += 1
            var fields = layout.fields
            if let created { fields["created_group_id"] = .string(created) }
            return (200, .object(fields))
        }
    }
}
