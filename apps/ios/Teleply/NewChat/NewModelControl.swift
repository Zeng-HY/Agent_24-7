import SwiftUI
import TeleplyModel
import TeleplyState

struct NewModelControl: View {
    let workspace: WorkspaceModel
    @State private var showing = false
    @State private var tracking: Int?
    private var options: NewChatOptions { workspace.newOptions }
    private var goal: Bool { options.mode == "goal" && options.offers("goal") }
    private var title: String {
        let model = options.model
        if model.isObject { return model["label"].string(or: model["id"].string()) }
        let label = options.options["default_model_label"].string()
        return label.isEmpty ? L("默认模型") : label
    }

    private func effortLabel(_ row: JSONValue) -> String {
        let id = row["id"].string()
        let label = row["label"].string(or: id)
        if options.app == "claude" { return claudeEffortLabel(label) }
        return options.app == "codex" ? effortName(id) : label
    }

    var body: some View {
        let levels = options.efforts
        let names = levels.map { effortLabel($0) } + (options.offers("goal") ? [Labels.pick("一直做", english: "Goal")] : [])
        let selected = goal ? names.indices.last : levels.firstIndex { $0["id"].string() == options.effort }
        let live = tracking.flatMap { names.indices.contains($0) ? $0 : nil } ?? selected
        let level = live.map { names[$0] } ?? (levels.isEmpty ? "" : L("默认"))
        let atGoal = options.offers("goal") && live == names.indices.last
        VStack(spacing: 8) {
            if !options.models.isEmpty || !options.options["default_model_label"].string().isEmpty {
                HStack(spacing: 8) {
                    Button { showing = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "cpu").foregroundStyle(.secondary).frame(width: 24)
                            Text(title).multilineTextAlignment(.leading)
                            if !level.isEmpty { Text(level).fontWeight(.semibold).layoutPriority(1) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(options.models.isEmpty)
                    .accessibilityLabel(Text(LF("模型与推理强度：%@", "\(title) \(level)")))
                    .accessibilityIdentifier("new.model")
                    .popover(isPresented: $showing, arrowEdge: .bottom) {
                        NewModelTable(workspace: workspace, showing: $showing)
                            .presentationCompactAdaptation(.popover)
                    }
                    if options.offersFast {
                        GiltDisc(symbol: "bolt.fill", label: "Fast", active: options.fast) { workspace.toggleNewFast() }
                            .accessibilityAddTraits(options.fast ? .isSelected : [])
                            .accessibilityIdentifier("new.fast")
                    }
                }
            }
            if !levels.isEmpty {
                NewChoiceRail(label: L("推理强度"), names: names, selected: selected, gold: true,
                              ultra: level.lowercased() == "ultra" || atGoal, fast: options.fast, goal: atGoal,
                              preview: { tracking = $0 }) { i in
                    if levels.indices.contains(i) { workspace.selectNewEffort(levels[i]) }
                    else if !goal { workspace.toggleNewMode("goal") }
                }
                .accessibilityIdentifier("new.effort")
            } else if options.offers("goal") {
                GiltDisc(symbol: "infinity", label: Labels.pick("一直做", english: "Goal"), active: goal) {
                    workspace.toggleNewMode("goal")
                }
                .accessibilityIdentifier("new.mode.goal")
            }
            let note = options.options["note"].string()
            if !note.isEmpty { Text(L(note)).font(.footnote).foregroundStyle(.secondary) }
        }
        .disabled(workspace.busy || !workspace.ready)
    }
}

/// Derive the rows only from the names the computer supplies. A label without a
/// separable version remains a single full-name row.
private struct NewModelTable: View {
    let workspace: WorkspaceModel
    @Binding var showing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Family {
        let name: String
        var versions: [JSONValue]
    }

    private func title(_ row: JSONValue) -> String {
        row["label"].string(or: row["id"].string())
    }

    private func split(_ row: JSONValue) -> (String, String) {
        let name = title(row)
        guard let range = name.range(of: #"\b[0-9]+(?:\.[0-9]+)*\b"#, options: .regularExpression) else { return ("", name) }
        let family = name.replacingCharacters(in: range, with: "").replacingOccurrences(of: "- ", with: " ")
            .replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        return family.isEmpty ? ("", name) : (family, String(name[range]))
    }

    private var families: [Family] {
        var rows: [Family] = []
        for model in workspace.newOptions.models {
            let name = split(model).0
            if !name.isEmpty, let i = rows.firstIndex(where: { $0.name == name }) {
                rows[i].versions.append(model)
            } else {
                rows.append(Family(name: name, versions: [model]))
            }
        }
        return rows
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                pick([:], label: L("自动"))
                ForEach(Array(families.enumerated()), id: \.offset) { _, family in
                    if family.versions.count == 1 || typeSize.isAccessibilitySize {
                        ForEach(Array(family.versions.enumerated()), id: \.offset) { _, row in
                            pick(row, label: title(row))
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(family.name).fontWeight(.medium).frame(width: 104, alignment: .leading)
                            ScrollView(.horizontal) {
                                HStack(spacing: 2) {
                                    ForEach(Array(family.versions.enumerated()), id: \.offset) { _, row in pick(row, label: split(row).1) }
                                }
                            }
                            .scrollIndicators(.hidden)
                        }
                    }
                }
                if !workspace.saved["new_effort"].string().isEmpty {
                    Button(L("默认") + " · " + L("推理强度")) {
                        workspace.edit("new_effort", "")
                        showing = false
                    }.frame(minHeight: 44)
                }
            }
            .padding(12)
        }
        .frame(width: 300, height: min(380, CGFloat(families.count + 2) * 48 + 24))
        .font(.body)
    }

    private func pick(_ row: JSONValue, label: String) -> some View {
        let on = row["id"].string() == workspace.saved["new_model"].string()
        return Button {
            if !on || !row.isObject { workspace.selectNewModel(row) }
            showing = false
        } label: {
            Text(label).fontWeight(on ? .semibold : .regular)
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .background(Color.secondary.opacity(on ? 0.13 : 0), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(row.isObject && !row["id"].string().isEmpty ? title(row) : label))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct NewPermissionControl: View {
    let workspace: WorkspaceModel
    @Binding var confirming: JSONValue?
    @State private var tracking: Int?
    @Environment(\.dynamicTypeSize) private var typeSize

    private func title(_ row: JSONValue) -> String {
        row["name"].string(or: row["label"].string(or: row["value"].string()))
    }

    var body: some View {
        let options = workspace.newOptions
        let rows = options.permissionRows
        let picked = confirming?["value"].string() ?? workspace.saved["new_permission"].string()
        let current = picked.isEmpty ? options.permissions["effective_value"].string() : picked
        let index = rows.firstIndex { $0["value"].string() == current }
        let live = tracking.flatMap { rows.indices.contains($0) ? $0 : nil } ?? index
        let label = live.map { title(rows[$0]) } ?? options.permissions["default_label"].string(or: L("默认权限"))
        if !rows.isEmpty {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button {
                    if confirming != nil { confirming = nil }
                    else { workspace.setNewPermission([:]) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "shield").foregroundStyle(.secondary).frame(width: 24)
                        Text(label).foregroundStyle(confirming == nil ? Color.primary : Color.red)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LF("权限：%@", label)))
                .accessibilityHint(Text(confirming == nil ? L("默认权限") : L("取消")))
                NewChoiceRail(label: L("权限"), names: rows.map { title($0) }, selected: index, pending: confirming != nil,
                              preview: { tracking = $0 }, confirm: {
                    guard let choice = confirming, workspace.newOptions.permissionRows.contains(choice) else { return }
                    workspace.setNewPermission(choice, confirmed: true)
                    confirming = nil
                }) { i in
                    guard rows.indices.contains(i) else { return }
                    if NewChatOptions.dangerous(rows[i]) { confirming = rows[i] }
                    else { confirming = nil; workspace.setNewPermission(rows[i]) }
                }
                .frame(width: typeSize.isAccessibilitySize ? nil : min(164, CGFloat(rows.count) * 26 + 6))
                .accessibilityIdentifier("new.permission")
            }
            if let choice = confirming {
                Text(label + " · " + choice["description"].string(or: L("确认选择此权限")))
                    .font(.footnote).foregroundStyle(.red)
                    .onTapGesture { confirming = nil }
                    .onAppear { AccessibilityNotification.Announcement(label + "，" + L("确认选择此权限")).post() }
            }
        }
    }
}
