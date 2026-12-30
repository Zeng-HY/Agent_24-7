import Foundation
import TeleplyModel

/// Selection and validation share the exact same options snapshot. Cached names are useful
/// while opening the sheet, but a cached teleply_new must never enable an extended request.
public struct NewChatOptions {
    public let app: String
    public let options: JSONValue
    public let permissions: JSONValue
    public let saved: JSONValue
    let caps: AgentCapabilities
    let current: Bool

    init(app: String, data: JSONValue, saved: JSONValue, caps: AgentCapabilities, current: Bool) {
        self.app = app
        options = data["models"]
        permissions = app == "deepseek" ? data["permissions"] : data["models"]["permissions"]
        self.saved = saved
        self.caps = caps
        self.current = current
    }

    public func offers(_ name: String) -> Bool {
        current && options["teleply_new"][name] == .bool(true)
    }

    /// Where the computer makes them, in its own words.
    public var folderParent: String { options["teleply_new"]["parent_label"].string() }

    /// It may begin in no project; the computer makes a folder for it by itself (默认文件夹).
    public var offersDefault: Bool { caps.newProjectless }

    /// The computer says nothing about making folders, an older Teleply there: the line stays and a tap says why.
    public var folderSilent: Bool { current && ["codex", "claude"].contains(app) && !options.has("teleply_new") }

    public var models: [JSONValue] {
        guard caps.settings.contains("model") else { return [] }
        return options["models"].array.filter { !$0["id"].string().isEmpty }
    }

    public var model: JSONValue {
        let explicit = saved["new_model"].string()
        let id = explicit.isEmpty ? options["default_model_id"].string() : explicit
        if id.isEmpty, models.count == 1 { return models[0] }
        return models.first { $0["id"].string() == id } ?? .null
    }

    /// The model's name for the main page and the panel. A chosen one that is not in the list keeps its own name: never the
    /// default's in its place.
    public var modelTitle: String {
        if model.isObject { return model["label"].string(or: model["id"].string()) }
        let picked = saved["new_model"].string()
        if !picked.isEmpty { return saved["new_model_label"].string(or: picked) }
        let label = options["default_model_label"].string()
        if !label.isEmpty { return label }
        return models.isEmpty ? "" : Labels.pick("默认模型", english: "Default Model")
    }

    /// A level was chosen that is not the one this model starts with.
    public var changedEffort: Bool {
        let picked = saved["new_effort"].string()
        return !picked.isEmpty && picked != defaultEffort
    }

    public var efforts: [JSONValue] { Self.efforts(of: model) }

    static func efforts(of row: JSONValue) -> [JSONValue] {
        lowFirst(row["efforts"].array.filter {
            let id = $0["id"].string().lowercased()
            return !id.isEmpty && id != "persistent"
        }) { $0["id"].string() }
    }

    public var effort: String {
        let explicit = saved["new_effort"].string()
        return explicit.isEmpty ? defaultEffort : explicit
    }

    public var defaultEffort: String {
        let desktop = options["default_effort_id"].string()
        if saved["new_model"].string().isEmpty, efforts.contains(where: { $0["id"].string() == desktop }) {
            return desktop
        }
        let fallback = model["default_effort"].string()
        return efforts.contains { $0["id"].string() == fallback } ? fallback : ""
    }

    public var mode: String { saved["new_mode"].string() }
    public var fast: Bool { saved["new_speed"].string() == "fast" }

    public var offersFast: Bool { offersFast(model) }

    /// The computer's list of this time is still on its way, and the last one had Fast for this model: its button keeps its place,
    /// so that nothing moves when the answer comes.
    public var expectsFast: Bool { !current && options["teleply_new"]["fast"] == .bool(true) && takesFast(model) }

    public func offersFast(_ row: JSONValue) -> Bool { offers("fast") && takesFast(row) }

    private func takesFast(_ row: JSONValue) -> Bool {
        guard row.isObject else { return false }
        let names = ["id", "label", "model_id", "name"].map { row[$0].string().lowercased() }
        if names.contains(where: { $0.range(of: #"opus[\s._-]*5[._-]6(?!\d)"#, options: .regularExpression) != nil }) { return false }
        if let support = row.object["supports_fast"] { return support == .bool(true) }
        return row["service_tiers"].array.contains {
            ["fast", "priority"].contains($0["id"].string(or: $0.string()).lowercased())
        }
    }

    public var permissionRows: [JSONValue] {
        guard caps.offersNewPermission(app) else { return [] }
        let rows = permissions["options"].array.filter {
            let value = $0["value"].string()
            return !value.isEmpty && value != "plan"
        }
        return riskyLast(rows, risky: Self.dangerous)
    }

    public static func dangerous(_ row: JSONValue) -> Bool {
        row["confirm"].bool() || row["danger"].bool()
    }

    public static func folderIssue(_ name: String) -> String? {
        guard !name.isEmpty, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.utf16.count <= 255, !name.hasSuffix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)) == nil else {
            return Labels.pick("只填一个文件夹名，不能含路径、首尾空格或结尾的点", english: "Enter one folder name without a path, surrounding spaces or a final period.")
        }
        let stem = String(name.prefix { $0 != "." }).trimmingCharacters(in: .whitespaces).uppercased()
        if stem.range(of: #"^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|CLOCK\$|COM[0-9¹²³]|LPT[0-9¹²³])$"#, options: .regularExpression) != nil {
            return Labels.pick("这是 Windows 保留名，请换一个", english: "Windows reserves this name. Choose another.")
        }
        return nil
    }

    /// A removed choice stays visible as a problem until the user changes it.
    public var issue: String? {
        let folder = saved["new_folder"].string()
        if !folder.isEmpty {
            if !offers("create_folder") { return Labels.pick("请重新选择项目，电脑未确认可以新建文件夹", english: "Choose a project again. Folder creation isn’t confirmed.") }
            if let error = Self.folderIssue(folder) { return error }
        }
        let picked = saved["new_model"].string()
        if !picked.isEmpty, model.isNull, current || !models.isEmpty || !caps.settings.contains("model") {
            return Labels.pick("之前选的模型不可用，请重新选择", english: "Select an available model.")
        }
        let level = saved["new_effort"].string()
        if !level.isEmpty, current || model.isObject, !efforts.contains(where: { $0["id"].string() == level }) {
            return Labels.pick("请重新选择推理强度", english: "Choose an available reasoning level.")
        }
        if !mode.isEmpty && (!["plan", "goal", "managed"].contains(mode) || !offers(mode)) {
            return Labels.pick("电脑未确认所选执行方式，请重新选择", english: "The computer hasn’t confirmed this mode. Choose again.")
        }
        let speed = saved["new_speed"].string()
        if !speed.isEmpty && (!offersFast || !["fast", "standard"].contains(speed)) {
            return Labels.pick("当前模型未开放速度设置，请重新选择", english: "Speed settings aren’t available for this model.")
        }
        let value = saved["new_permission"].string()
        if !value.isEmpty {
            guard current, let row = permissionRows.first(where: { $0["value"].string() == value }),
                  !Self.dangerous(row) || saved["permission_confirmed"] == .bool(true) else {
                return Labels.pick("请重新选择并确认权限", english: "Choose and confirm permissions again.")
            }
        }
        return nil
    }

    func apply(to body: inout [String: JSONValue]) throws {
        if let issue { throw ReadFailure(issue) }
        if !saved["new_folder"].string().isEmpty {
            body["folder"] = ""
            body["projectless"] = nil
            body["new_folder"] = saved["new_folder"]
        }
        var settings: [String: JSONValue] = [:]
        let speed = saved["new_speed"].string()
        // A speed/effort chosen on the desktop default belongs to that specific model.
        if !saved["new_model"].string().isEmpty || !saved["new_effort"].string().isEmpty || !speed.isEmpty {
            let picked = saved["new_model"].string()
            let level = effort
            settings["model"] = picked.isEmpty ? model["id"] : .string(picked)
            settings["effort"] = level.isEmpty ? .null : .string(level)
        }
        switch mode {
        case "plan": settings["mode"] = "plan"
        case "managed": settings["managed"] = true
        case "goal":
            guard !saved["first_message"].string().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReadFailure(Labels.pick("请输入目标", english: "Enter a goal."))
            }
            settings["goal"] = true
        default: break
        }
        if !speed.isEmpty { settings["speed"] = .string(speed) }
        if !settings.isEmpty { body["settings"] = .object(settings) }
        if !saved["new_permission"].string().isEmpty {
            body["permission"] = saved["new_permission"]
            body["permission_confirmed"] = .bool(saved["permission_confirmed"].bool())
        }
    }
}

extension WorkspaceModel {
    public var newOptions: NewChatOptions {
        let app = key?.app ?? ""
        return NewChatOptions(app: app, data: newData, saved: saved, caps: catalog.caps(app), current: newOptionsCurrent)
    }

    private func updateNew(_ change: (inout [String: JSONValue]) -> Void) {
        guard let key, key.chat == "@new", ready, !busy else { return }
        var next = current(key).object
        change(&next)
        keep(key, .object(next))
        error = nil
    }

    public func resetNewChoices() {
        updateNew { fields in
            for field in ["new_model", "new_model_label", "new_effort", "new_effort_pick", "new_speed", "new_mode", "new_folder",
                          "new_permission", "new_permission_name", "permission_confirmed"] { fields[field] = nil }
        }
    }

    public func selectNewModel(_ row: JSONValue) {
        let options = newOptions
        updateNew { fields in
            guard !row["id"].string().isEmpty else {
                for field in ["new_model", "new_model_label", "new_effort", "new_effort_pick", "new_speed"] {
                    fields[field] = nil
                }
                return
            }
            // An unsupported level falls back only until a model offers the user's pick again.
            let pick = options.saved["new_effort_pick"].string()
            let wanted = pick.isEmpty ? options.effort : pick
            let available = NewChatOptions.efforts(of: row).contains { $0["id"].string() == wanted }
            fields["new_model"] = row["id"]
            fields["new_model_label"] = row["label"]
            fields["new_effort"] = available ? .string(wanted) : nil
            if !options.offersFast(row) { fields["new_speed"] = nil }
        }
    }

    public func selectNewEffort(_ row: JSONValue) {
        let options = newOptions
        guard options.efforts.contains(row) else { return }
        updateNew { fields in
            fields["new_model"] = options.model["id"]
            fields["new_model_label"] = options.model["label"]
            fields["new_effort"] = .string(row["id"].string())
            fields["new_effort_pick"] = fields["new_effort"]
            if options.mode == "goal" { fields["new_mode"] = nil }
        }
    }

    /// 默认 · 推理强度 in the table: back to the level this model starts with.
    public func resetNewEffort() {
        updateNew { fields in
            fields["new_effort"] = nil
            fields["new_effort_pick"] = nil
        }
    }

    public func toggleNewFast() {
        let options = newOptions
        guard options.offersFast else { return }
        updateNew { fields in
            fields["new_model"] = options.model["id"]
            fields["new_model_label"] = options.model["label"]
            if options.saved["new_effort"].string().isEmpty, !options.effort.isEmpty {
                fields["new_effort"] = .string(options.effort)
            }
            fields["new_speed"] = options.fast ? "standard" : "fast"
        }
    }

    public func toggleNewMode(_ mode: String) {
        let options = newOptions
        guard ["plan", "managed", "goal"].contains(mode), options.offers(mode) else { return }
        updateNew { fields in
            fields["new_mode"] = options.mode == mode ? nil : .string(mode)
            if mode == "plan" && options.app == "claude" {
                fields["new_permission"] = nil
                fields["new_permission_name"] = nil
                fields["permission_confirmed"] = nil
            }
        }
    }
}
