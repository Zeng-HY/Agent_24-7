import SwiftUI
import TeleplyModel
import TeleplyState

/// A model or mode chip (web .composer-chip): a clear capsule, 12 pt / 500 (11 pt on screens under 370 pt), a
/// small arrow, at most 150 pt wide; plan mode takes the selected colours. The label of a system menu.
struct ChipLabel: View {
    let text: String
    var selected = false
    var narrow = false

    var body: some View {
        HStack(spacing: 2) {
            Text(LK(text))
                .scaledFont(narrow ? 11 : 12, .medium, relativeTo: .caption)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(selected ? Palette.selectedInk : Palette.muted)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        // As wide as the words, at most 150 pt: a flexible width let the row stretch both chips apart.
        .frame(maxWidth: 150, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .background(selected ? Palette.selectedFill : .clear, in: Capsule())
        .contentShape(Capsule())
    }
}

/// A menu row with a tick when chosen and an optional second line (系统菜单 puts the second Text under the first).
struct CheckRow: View {
    let title: String
    var detail: String?
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if on {
                Label {
                    Text(L(title))
                    if let detail { Text(L(detail)) }
                } icon: {
                    Image(systemName: "checkmark")
                }
            } else {
                Text(L(title))
                if let detail { Text(L(detail)) }
            }
        }
    }
}

struct AgentChoiceMenus: View {
    let workspace: WorkspaceModel
    let settings: [String]
    let narrow: Bool
    @State private var confirming: JSONValue?

    var body: some View {
        ForEach(["model", "permission"], id: \.self) { kind in
            let choice = workspace.choices[kind]
            if settings.contains(kind), choice.isObject {
                Menu {
                    let state = agentModelChoiceState(choice)
                    CheckRow(title: L("默认（电脑当前设置）"), on: kind == "model" ? state.inherited : choice["current"].string().isEmpty) {
                        workspace.chooseAgent(kind, value: "")
                    }
                    ForEach(Array(choice["options"].array.enumerated()), id: \.offset) { _, option in
                        if kind == "model" {
                            let id = option["id"].string()
                            CheckRow(title: option["label"].string(), on: !state.inherited && id == state.activeModelID) {
                                let supported = option["efforts"].array.contains { $0["id"].string() == state.activeEffort }
                                workspace.chooseAgent(kind, value: id, effort: supported ? state.activeEffort : option["default_effort"].string())
                            }
                        } else {
                            let value = option["value"].string()
                            CheckRow(title: option["name"].string(), detail: option["description"].string(), on: choice["current"].string() == value) {
                                if option["confirm"].bool() { confirming = option }
                                else { workspace.chooseAgent(kind, value: value) }
                            }
                        }
                    }
                    if kind == "model", !state.efforts.isEmpty {
                        Section("推理强度") {
                            Picker("推理强度", selection: Binding(get: { state.activeEffort }, set: { level in
                                workspace.chooseAgent(kind, value: state.activeModelID, effort: level)
                            })) {
                                ForEach(state.efforts, id: \.id) { effort in
                                    Text(effort.label.isEmpty ? effort.id : effort.label).tag(effort.id)
                                }
                            }
                            .pickerStyle(.palette)
                        }
                    }
                } label: {
                    let label = choice["current_label"].string()
                    ChipLabel(text: label.isEmpty ? (kind == "model" ? "默认模型" : "默认权限") : label, narrow: narrow)
                }
                .menuOrder(.fixed)
                .disabled(workspace.busy)
            }
        }
        .alert(LF("确认改成「%@」？", confirming?["name"].string() ?? ""),
               isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { option in
            Button("取消", role: .cancel) {}
            Button("确认选择此权限") { workspace.chooseAgent("permission", value: option["value"].string(), confirmed: true) }
        } message: { option in
            Text(option["description"].string())
        }
    }
}

/// The model chip's menu (spec 4.3, B17): the models with a tick on the current one, then the current model's
/// effort steps in one row. Codex binds the choice to the next message; Claude and DeepSeek switch on the computer
/// and the status line says how it went. Claude's and DeepSeek's lists show at once as last read and are checked
/// behind; only 刷新电脑上的列表 has the computer open Claude's menus again.
struct ModelMenu: View {
    let model: AppModel

    var body: some View {
        let app = model.workspace.key?.app ?? model.app
        let raw = model.conversation.control.raw
        let current = raw["settings"]
        Group {
            switch app {
            case "codex": codex(raw: raw, current: current)
            case "claude": claude(current: current)
            default: deepseek(current: current)
            }
        }
        .onAppear { model.workspace.loadChoices(model: current["model"].string()) }
        .onDisappear { if app == "claude" { model.workspace.closeClaudeMenu() } }
        .disabled(model.workspace.busy)
    }

    @ViewBuilder
    private func codex(raw: JSONValue, current: JSONValue) -> some View {
        let saved = model.workspace.saved
        let chosen = saved["settings"].isObject ? saved["settings"] : current
        let actions = model.codexMobileActions
        let models = raw["catalog"]["models"].array
        if models.isEmpty {
            Text("暂无可选模型")
        }
        ForEach(Array(models.enumerated()), id: \.offset) { _, row in
            let id = row["id"].string()
            CheckRow(title: row["name"].string().isEmpty ? id : row["name"].string(), on: id == chosen["model"].string()) {
                guard id != chosen["model"].string() else { return }
                let next = codexSettingsSelectingModel(row, from: chosen, allowPersistent: actions.commands.contains("persistent"))
                model.conversation.dismissCommandNotice()
                model.workspace.selectSettings(next, expected: current)
            }
        }
        let activeModelID = chosen["model"].string().isEmpty ? current["model"].string() : chosen["model"].string()
        let activeModelRow = codexModelRow(id: activeModelID, catalog: raw["catalog"])
        let efforts = actions.selectableEfforts(for: activeModelID, catalog: raw["catalog"])
        if !efforts.isEmpty {
            Section("推理强度") {
                Picker("推理强度", selection: Binding(get: { chosen["effort"].string() }, set: { effort in
                    let next = codexSettingsSelectingEffort(effort, from: chosen, model: activeModelRow)
                    let notice = effort.lowercased() == "persistent" ? CodexActionCopy.persistentSelectedNotice() : nil
                    model.conversation.dismissCommandNotice()
                    model.workspace.selectSettings(next, expected: current, notice: notice)
                })) {
                    ForEach(efforts, id: \.self) { effort in
                        Text(verbatim: effortName(effort)).tag(effort)
                    }
                }
                .pickerStyle(.palette)
            }
        }
    }

    @ViewBuilder
    private func claude(current: JSONValue) -> some View {
        let workspace = model.workspace
        let catalog = workspace.choices["source_catalog"]
        if !catalog.isObject {
            // Only a conversation never read before waits here: the computer opens Claude's menus once.
            Text(L(workspace.choicesError ?? "正在读取电脑上的模型列表，读好后再点开"))
        } else {
            let expected = catalog["model_id"].string()
            ForEach(Array(catalog["model"].array.enumerated()), id: \.offset) { _, row in
                let on = row["selected"].bool()
                CheckRow(title: row["name"].string(), on: on) {
                    if !on { workspace.claudeSetting(kind: "model", name: row["name"].string(), value: true, expected: expected) }
                }
            }
            ForEach(Array(catalog["fast"].array.enumerated()), id: \.offset) { _, row in
                let on = row["selected"].bool()
                CheckRow(title: row["name"].string(), on: on) {
                    workspace.claudeSetting(kind: "fast", name: row["name"].string(), value: .bool(!on), expected: expected)
                }
            }
            let efforts = catalog["effort"].array
            // One slider with steps, or none. A bare `nil` in `c ? v : nil` is JSONValue.null, which `if let` binds:
            // every list of named efforts then strode by 0 and the app quit (0.5.0, 10-27 crash log). The optional's
            // own none is spelled out, and the step is checked again right before striding.
            let range: JSONValue? = efforts.count == 1 && efforts[0]["range"]["step"].double() > 0 ? efforts[0]["range"] : JSONValue?.none
            if let range, range["step"].double() > 0 {
                // The desktop shows effort as one slider with steps.
                let steps = stride(from: range["min"].double(), through: range["max"].double(), by: range["step"].double()).prefix(20).map { $0 }
                Section("推理强度") {
                    Picker("推理强度", selection: Binding(get: { efforts[0]["value"].double() }, set: { value in
                        workspace.claudeSetting(kind: "effort", name: efforts[0]["name"].string(), value: .number(value), expected: expected)
                    })) {
                        ForEach(Array(steps.enumerated()), id: \.element) { index, value in
                            Text(claudeStepLabel(range, value: value, index: index)).tag(value)
                        }
                    }
                    .pickerStyle(.palette)
                }
            } else if !efforts.isEmpty {
                Section("推理强度") {
                    Picker("推理强度", selection: Binding(get: { efforts.first { $0["selected"].bool() }?["name"].string() ?? "" }, set: { name in
                        workspace.claudeSetting(kind: "effort", name: name, value: true, expected: expected)
                    })) {
                        // "High (default)": the first word is the level.
                        ForEach(lowFirst(efforts.map { $0["name"].string() }) { $0.split(separator: " ").first.map(String.init) ?? $0 }, id: \.self) { name in
                            Text(claudeEffortLabel(name)).tag(name)
                        }
                    }
                    .pickerStyle(.palette)
                }
            }
            Section {
                if workspace.choices["refreshing"].bool() && workspace.choicesBusy {
                    Text("正在电脑上重新读取…")
                } else if let error = workspace.choicesError {
                    Text(L(error))
                } else if catalog["borrowed"].bool() {
                    Text("先用同一模型的列表；这个对话现在的选项点「刷新」核对。")
                } else if catalog["updated_at"].int64() > 0 {
                    Text("列表读于 \(Self.time(catalog["updated_at"].int64()))；选了以后应用到这个对话。")
                }
                Button {
                    workspace.loadChoices(fresh: true, model: current["model"].string())
                } label: {
                    Text("刷新电脑上的列表")
                    Text("会在电脑上打开 Claude 的模型菜单读一遍")
                }
                .disabled(workspace.choices["refreshing"].bool() && workspace.choicesBusy)
            }
        }
    }

    @ViewBuilder
    private func deepseek(current: JSONValue) -> some View {
        let workspace = model.workspace
        let catalog = workspace.choices["source_catalog"]
        if !catalog.isObject {
            Text(L(workspace.choicesError ?? "正在读取电脑上的模型…"))
        } else {
            let groups = catalog["groups"].array
            let picks = groups.flatMap { group in group["models"].array.map { (provider: group["id"].string(), group: group["name"].string(), model: $0) } }
            let selected = picks.first { $0.model["id"].string() == current["model"].string() }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section(groups.count > 1 ? group["name"].string() : "") {
                    ForEach(Array(group["models"].array.enumerated()), id: \.offset) { _, row in
                        let on = row["id"].string() == current["model"].string()
                        CheckRow(title: row["name"].string().isEmpty ? row["id"].string() : row["name"].string(), on: on) {
                            guard !on else { return }
                            // Keeps the current effort when the new model has it; otherwise the computer picks its default.
                            let effort = current["reasoningEffort"].string()
                            let has = row["reasoning"]["efforts"].array.contains { $0["id"].string() == effort }
                            choose(provider: group["id"].string(), model: row["id"].string(), effort: has ? effort : nil)
                        }
                    }
                }
            }
            if let selected {
                let efforts = lowFirst(selected.model["reasoning"]["efforts"].array) { $0["id"].string() }
                if !efforts.isEmpty {
                    Section("推理强度") {
                        Picker("推理强度", selection: Binding(get: { current["reasoningEffort"].string() }, set: { effort in
                            choose(provider: selected.provider, model: selected.model["id"].string(), effort: effort)
                        })) {
                            ForEach(Array(efforts.enumerated()), id: \.offset) { _, step in
                                Text(step["name"].string().isEmpty ? step["id"].string() : step["name"].string()).tag(step["id"].string())
                            }
                        }
                        .pickerStyle(.palette)
                    }
                }
            }
            Section {
                if workspace.choices["refreshing"].bool() && workspace.choicesBusy {
                    Text("正在电脑上重新读取…")
                } else if let error = workspace.choicesError {
                    Text(L(error))
                }
                Button {
                    workspace.loadChoices(fresh: true)
                } label: {
                    Text("刷新电脑上的列表")
                }
                .disabled(workspace.choices["refreshing"].bool() && workspace.choicesBusy)
            }
        }
    }

    private func choose(provider: String, model id: String, effort: String?) {
        var settings: [String: JSONValue] = ["provider": .string(provider), "model": .string(id)]
        if let effort, !effort.isEmpty { settings["reasoningEffort"] = .string(effort) }
        model.workspace.action("deepseek/model", ["settings": .object(settings)])
    }

    /// "10月24日 11:59" (Android M月d日 HH:mm).
    static func time(_ milliseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

/// The mode chip's menu: Codex 普通执行 / 计划, Claude the desktop's modes, DeepSeek the permissions (some are
/// confirmed first, [confirm]).
struct ModeMenu: View {
    let model: AppModel
    let confirm: (JSONValue) -> Void

    var body: some View {
        let app = model.workspace.key?.app ?? model.app
        let raw = model.conversation.control.raw
        let current = raw["settings"]
        Group {
            switch app {
            case "codex":
                let saved = model.workspace.saved
                let chosen = saved["settings"].isObject ? saved["settings"] : current
                let mode = chosen["mode"].string().isEmpty ? "default" : chosen["mode"].string()
                ForEach([("default", "普通执行", nil), ("plan", "计划", "先出计划，你确认后再执行")] as [(String, String, String?)], id: \.0) { value, label, detail in
                    CheckRow(title: L(label), detail: detail.map(L), on: mode == value) {
                        guard mode != value else { return }
                        var next = chosen.object
                        next["mode"] = .string(value)
                        model.workspace.selectSettings(.object(next), expected: current)
                    }
                }
            case "claude":
                let options = raw["mode_options"].array
                if options.isEmpty { Text("暂无可选模式") }
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    let name = option["name"].string()
                    let on = current["mode"].string() == name
                    CheckRow(title: option["label"].string().isEmpty ? name : option["label"].string(), on: on) {
                        if !on { model.workspace.claudeSetting(kind: "mode", name: name) }
                    }
                }
            default:
                let permissions = model.workspace.choices["permissions"]
                if !permissions.isObject {
                    Text(L(model.workspace.choicesError ?? "正在读取电脑上的权限…"))
                } else {
                    ForEach(Array(permissions["options"].array.enumerated()), id: \.offset) { _, option in
                        let on = raw["permission"].string() == option["value"].string()
                        let detail = option["description"].string()
                        CheckRow(title: option["name"].string(), detail: detail.isEmpty ? nil : detail, on: on) {
                            guard !on else { return }
                            if option["confirm"].bool() {
                                confirm(option)
                            } else {
                                model.workspace.action("deepseek/permission", ["preset": .string(option["value"].string()), "confirmed": false])
                            }
                        }
                    }
                    Section {
                        if model.workspace.choices["refreshing"].bool() && model.workspace.choicesBusy {
                            Text("正在电脑上重新读取…")
                        } else if let error = model.workspace.choicesError {
                            Text(L(error))
                        }
                        Button {
                            model.workspace.loadChoices(fresh: true)
                        } label: {
                            Text("刷新电脑上的列表")
                        }
                        .disabled(model.workspace.choices["refreshing"].bool() && model.workspace.choicesBusy)
                    }
                }
            }
        }
        .onAppear { if app == "deepseek" { model.workspace.loadChoices() } }
        .disabled(model.workspace.busy)
    }
}
