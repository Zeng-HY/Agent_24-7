import SwiftUI
import TeleplyModel
import TeleplyState

struct NewModelControl: View {
    let workspace: WorkspaceModel
    @Binding var showing: Bool
    /// There is no room left between the model and its level (NewPaper.squeeze).
    var tight = false
    @State private var tracking: Int?
    private var options: NewChatOptions { workspace.newOptions }

    var body: some View {
        let pick = workspace.newPick
        let level = pick.level(at: tracking)
        VStack(spacing: tight ? 0 : 8) {
            if !pick.title.isEmpty {
                HStack(spacing: 8) {
                    Button { showing = true } label: {
                        HStack(spacing: 14) {
                            StarsIcon().foregroundStyle(.secondary)
                            HStack(spacing: 11) {
                                Text(pick.title).multilineTextAlignment(.leading)
                                if !level.isEmpty { Text(level).fontWeight(.semibold).layoutPriority(1) }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!pick.choosable)
                    .accessibilityLabel(Text(LF("模型与推理强度：%@", "\(pick.title) \(level)")))
                    .accessibilityIdentifier("new.model")
                    .popover(isPresented: $showing, arrowEdge: .bottom) {
                        NewModelTable(workspace: workspace, showing: $showing)
                            .presentationCompactAdaptation(.popover)
                    }
                    if pick.offersFast || pick.expectsFast || workspace.needsFastInfo {
                        NewFastButton(available: pick.offersFast || pick.expectsFast, active: pick.fast) { workspace.toggleNewFast() }
                            .padding(.trailing, -4)
                            .accessibilityIdentifier("new.fast")
                    }
                }
            }
            if pick.levels > 0 && pick.names.count > 1 {
                NewEffortRail(workspace: workspace, pick: pick, tracking: $tracking)
                    .accessibilityIdentifier("new.effort")
            } else if options.offers("goal") {
                GiltDisc(symbol: "infinity", label: Labels.pick("一直做", english: "Goal"), active: pick.goal()) {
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
        let families = families
        // 自动, one line for each, and the way back to the model's own level when another is chosen.
        let lines = 1 + (typeSize.isAccessibilitySize ? workspace.newOptions.models.count : families.count)
            + (workspace.newOptions.changedEffort ? 1 : 0)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                pick([:], label: L("自动"), alone: true)
                ForEach(Array(families.enumerated()), id: \.offset) { _, family in
                    if family.versions.count == 1 || typeSize.isAccessibilitySize {
                        ForEach(Array(family.versions.enumerated()), id: \.offset) { _, row in
                            pick(row, label: title(row), alone: true)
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
                if workspace.newOptions.changedEffort {
                    Button {
                        workspace.resetNewEffort()
                        showing = false
                    } label: {
                        Text(verbatim: L("默认") + " · " + L("推理强度")).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 300, height: min(380, CGFloat(lines) * 46 + 22))
        .font(.body)
    }

    /// [alone]: the only one in its line, which then belongs to it as a whole.
    private func pick(_ row: JSONValue, label: String, alone: Bool = false) -> some View {
        let on = row["id"].string() == workspace.saved["new_model"].string()
        return Button {
            if !on || !row.isObject { workspace.selectNewModel(row) }
            showing = false
        } label: {
            Text(label).fontWeight(on ? .semibold : .regular)
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .background(Color.secondary.opacity(on ? 0.13 : 0), in: Capsule())
                .frame(maxWidth: alone ? .infinity : nil, alignment: .leading)
                .contentShape(Rectangle())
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
    @Environment(\.accessibilityReduceMotion) private var still

    private func title(_ row: JSONValue) -> String {
        row["name"].string(or: row["label"].string(or: row["value"].string()))
    }

    /// The warning stands beside the rail. A line under it would lift the rail away from the finger that has to tap it once more; only the
    /// largest type has the rail in a line of its own.
    private func words(_ label: String) -> some View {
        let asked: Bool = confirming != nil
        let fade: Animation? = still ? nil : .easeOut(duration: 0.16)
        return VStack(alignment: .leading, spacing: 1) {
            Text(label)
            if let choice = confirming, !typeSize.isAccessibilitySize { warning(choice, label).transition(.opacity) }
        }
        .foregroundStyle(asked ? Color.red : Color.primary)
        .animation(fade, value: asked)
    }

    /// What the permission asked about allows.
    private func warning(_ choice: JSONValue, _ label: String) -> some View {
        Text(verbatim: choice["description"].string(or: L("确认选择此权限")))
            .font(.footnote)
            .onAppear { AccessibilityNotification.Announcement(label + "，" + L("确认选择此权限")).post() }
    }

    var body: some View {
        let options = workspace.newOptions
        let rows = options.permissionRows
        let kept = workspace.saved["new_permission"].string()
        let picked = confirming?["value"].string() ?? kept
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
                    HStack(spacing: 14) {
                        Image(systemName: "shield").foregroundStyle(.secondary).frame(width: 21)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        words(label)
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
                    let row = rows[i]
                    if !NewChatOptions.dangerous(row) {
                        confirming = nil
                        workspace.setNewPermission(row)
                    } else if row["value"].string() != kept {
                        confirming = row
                    } else {
                        // It was settled already. Not `c ? nil : row`: that nil is JSONValue.null, which asks about nothing.
                        confirming = nil
                    }
                }
                .frame(width: typeSize.isAccessibilitySize ? nil : min(164, CGFloat(rows.count) * 26 + 6))
            }
            if let choice = confirming, typeSize.isAccessibilitySize {
                warning(choice, label).foregroundStyle(.red).onTapGesture { confirming = nil }
            }
        }
    }
}

extension WorkspaceModel {
    /// Older desktops advertise a model but no new-chat speed contract.
    var needsFastInfo: Bool {
        let data = newOptions
        return newOptionsCurrent && data.app == "codex" && data.model.isObject
            && data.options.object["teleply_new"] == nil
    }
}

struct NewFastButton: View {
    let available: Bool
    let active: Bool
    let action: () -> Void
    @State private var explaining = false

    var body: some View {
        let on = available && active
        Button {
            if available { action() } else { explaining = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(on ? Gilt.gold : Color.secondary)
                Text(verbatim: "Fast")
                    .foregroundStyle(on ? Color.primary : Color.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background(on ? Gilt.gold.opacity(0.16) : Color.clear, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Fast"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .alert("Fast", isPresented: $explaining) {
            Button("好", role: .cancel) {}
        } message: {
            Text(Labels.pick("电脑端更新以后，新对话才有 Fast", english: "Update Teleply on the computer to use Fast here"))
        }
    }
}
