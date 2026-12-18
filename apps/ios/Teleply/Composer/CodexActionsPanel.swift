import SwiftUI
import TeleplyModel
import TeleplyState

/// Native compact panel opened from the Codex composer's gear/mode button.
/// Shows only capabilities reported by the computer (`control.raw.mobile_actions` on dev.102+, or actual
/// `composer/commands` and `capabilities_now` on older computers). Never force-enables unsupported controls.
struct CodexActionsPanel: View {
    let model: AppModel
    let onRequestCompact: (ChatKey) -> Void
    let onRequestGoalInput: (ChatKey) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let chat = model.conversation
        let workspace = model.workspace
        let raw = chat.control.raw
        let current = raw["settings"]
        let chosen = workspace.saved["settings"].isObject ? workspace.saved["settings"] : current
        let actions = model.codexMobileActions
        let modelRow = codexModelRow(id: actions.modelID, catalog: raw["catalog"])
        let runtime = runtimeOf(app: "codex", control: raw, page: model.runtime)
        let percent = contextPercent(runtime)
        let effectiveCompact: CompactStatus = chat.control.compacting
            ? .compacting(started: chat.control.compactStarted)
            : chat.compactStatus
        let compacting = chat.control.compacting || effectiveCompact.isActive
        let loadingCommands = !actions.hasMobileActions && workspace.suggestions.busy.contains(.command)
        let showModes = actions.canPlan || actions.supportsPersistent || actions.supportsManaged
        let showCompact = actions.supportsCompact || compacting || effectiveCompact != .idle

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    Text(verbatim: CodexActionCopy.panelTitle())
                        .headingFont()
                        .foregroundStyle(Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if typeSize.isAccessibilitySize {
                        Button(role: .close) { dismiss() }
                    }
                }

                if chat.control.running && actions.turnManaged {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                            .accessibilityHidden(true)
                        Text(verbatim: CodexActionCopy.turnManagedBadge())
                            .captionFont(.medium)
                            .foregroundStyle(Palette.selectedInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.selectedFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if showModes {
                    modeSection(actions: actions, chosen: chosen, current: current, modelRow: modelRow)
                }

                if actions.supportsGoal {
                    goalSection(actions: actions, chat: chat)
                }

                if showCompact {
                    compactSection(actions: actions, chat: chat, percent: percent, status: effectiveCompact, compacting: compacting)
                }

                if loadingCommands {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(verbatim: CodexActionCopy.loadingActions())
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.vertical, 4)
                } else if !showModes && !actions.supportsGoal && !showCompact {
                    Text(verbatim: CodexActionCopy.noActionsAvailable())
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .padding(.vertical, 4)
                }
            }
            .padding(16)
        }
        .frame(minWidth: typeSize.isAccessibilitySize ? nil : 288,
               idealWidth: typeSize.isAccessibilitySize ? nil : 316,
               maxWidth: typeSize.isAccessibilitySize ? .infinity : 350,
               alignment: .leading)
        .onAppear {
            if !actions.hasMobileActions {
                workspace.ensureComposerCommands()
            }
        }
    }

    @ViewBuilder
    private func modeSection(actions: CodexMobileActions, chosen: JSONValue, current: JSONValue, modelRow: JSONValue?) -> some View {
        let workspace = model.workspace
        let rows = modeRows(actions: actions)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: CodexActionCopy.nextTurnSection())
                .captionFont(.medium)
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 44)
                    }
                    Button {
                        applyMode(row.mode, currentlySelected: row.selected, chosen: chosen, current: current, modelRow: modelRow)
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: row.symbol)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(row.selected ? Palette.selectedInk : Palette.muted)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.title)
                                    .smallBodyFont(.medium)
                                    .foregroundStyle(row.selected ? Palette.selectedInk : Palette.ink)
                                    .multilineTextAlignment(.leading)
                                Text(verbatim: row.detail)
                                    .captionFont()
                                    .foregroundStyle(Palette.muted)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if row.selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.selectedInk)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle(radius: 0, pressed: Palette.groupPressed))
                    .disabled(workspace.busy || !model.conversation.control.available)
                    .accessibilityAddTraits(row.selected ? .isSelected : [])
                }
            }
            .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private struct ModeRowItem: Identifiable {
        let id: String
        let mode: CodexMode
        let symbol: String
        let title: String
        let detail: String
        let selected: Bool
    }

    private func modeRows(actions: CodexMobileActions) -> [ModeRowItem] {
        var rows: [ModeRowItem] = []
        if actions.canPlan {
            rows.append(ModeRowItem(
                id: "plan",
                mode: .plan,
                symbol: "list.bullet.clipboard",
                title: CodexActionCopy.planModeTitle(),
                detail: CodexActionCopy.planDetail(),
                selected: actions.activeMode == .plan
            ))
        }
        if actions.supportsPersistent {
            rows.append(ModeRowItem(
                id: "persistent",
                mode: .persistent,
                symbol: "infinity",
                title: CodexActionCopy.persistentTitle(),
                detail: CodexActionCopy.persistentDetail(),
                selected: actions.activeMode == .persistent
            ))
        }
        if actions.supportsManaged {
            rows.append(ModeRowItem(
                id: "managed",
                mode: .managed,
                symbol: "bolt.circle",
                title: CodexActionCopy.managedTitle(),
                detail: CodexActionCopy.managedDetail(),
                selected: actions.activeMode == .managed
            ))
        }
        return rows
    }

    private func applyMode(_ mode: CodexMode, currentlySelected: Bool, chosen: JSONValue, current: JSONValue, modelRow: JSONValue?) {
        let turnOn = !currentlySelected
        let next: JSONValue
        let notice: String
        switch mode {
        case .plan:
            next = codexSettingsSelectingPlan(turnOn, from: chosen, model: modelRow)
            notice = turnOn ? CodexActionCopy.planSelectedNotice() : CodexActionCopy.planCancelledNotice()
        case .persistent:
            next = codexSettingsSelectingPersistent(turnOn, from: chosen, model: modelRow)
            notice = turnOn ? CodexActionCopy.persistentSelectedNotice() : CodexActionCopy.persistentCancelledNotice()
        case .managed:
            next = codexSettingsSelectingManaged(turnOn, from: chosen, model: modelRow)
            notice = turnOn ? CodexActionCopy.managedSelectedNotice() : CodexActionCopy.managedCancelledNotice()
        case .default:
            next = codexSettingsSelectingPlan(false, from: chosen, model: modelRow)
            notice = CodexActionCopy.planCancelledNotice()
        }
        model.conversation.dismissCommandNotice()
        model.workspace.selectSettings(next, expected: current, notice: notice)
        dismiss()
    }

    @ViewBuilder
    private func goalSection(actions: CodexMobileActions, chat: ChatModel) -> some View {
        let key = chat.key
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: CodexActionCopy.goalSection())
                .captionFont(.medium)
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 10) {
                if let goal = actions.goal {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: CodexActionCopy.goalStatusLabel(goal.status))
                            .captionFont(.semibold)
                            .foregroundStyle(goalStatusInk(goal.status))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(goalStatusFill(goal.status), in: Capsule())
                        Text(verbatim: goal.objective)
                            .smallBodyFont()
                            .foregroundStyle(Palette.ink)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(verbatim: actions.goalKnown ? CodexActionCopy.goalNone() : CodexActionCopy.goalUnknown())
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { goalButtons(actions: actions, chat: chat, key: key) }
                    VStack(alignment: .leading, spacing: 6) { goalButtons(actions: actions, chat: chat, key: key) }
                }

                if !actions.canRunIdleCommand {
                    Text(verbatim: CodexActionCopy.idleOnlyHint())
                        .captionFont()
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private func goalButtons(actions: CodexMobileActions, chat: ChatModel, key: ChatKey?) -> some View {
        Button {
            guard let key else { return }
            dismiss()
            onRequestGoalInput(key)
        } label: {
            Text(verbatim: CodexActionCopy.setGoalButton(hasGoal: actions.goal != nil))
        }
        .buttonStyle(PillStyle(kind: .secondary, minHeight: 34))
        .disabled(!actions.canStartGoal || chat.submitting || key == nil)

        Button {
            guard let key else { return }
            dismiss()
            chat.runCommand("/goal status", for: key)
        } label: {
            Text(verbatim: CodexActionCopy.checkGoalButton())
        }
        .buttonStyle(PillStyle(kind: .text, minHeight: 34))
        .disabled(!actions.canQueryGoalStatus || chat.submitting || key == nil)

        if actions.goal?.isActive == true {
            Button {
                guard let key else { return }
                dismiss()
                chat.runCommand("/goal pause", for: key)
            } label: {
                Text(verbatim: CodexActionCopy.pauseGoalButton())
            }
            .buttonStyle(PillStyle(kind: .text, minHeight: 34))
            .disabled(!actions.canPauseGoal || chat.submitting || key == nil)
        }

        if actions.goal?.isPaused == true {
            Button {
                guard let key else { return }
                dismiss()
                chat.runCommand("/goal resume", for: key)
            } label: {
                Text(verbatim: CodexActionCopy.resumeGoalButton())
            }
            .buttonStyle(PillStyle(kind: .text, minHeight: 34))
            .disabled(!actions.canResumeGoal || chat.submitting || key == nil)
        }

        if actions.goal != nil {
            Button {
                guard let key else { return }
                dismiss()
                chat.runCommand("/goal clear", for: key)
            } label: {
                Text(verbatim: CodexActionCopy.clearGoalButton())
            }
            .buttonStyle(PillStyle(kind: .danger, minHeight: 34))
            .disabled(!actions.canClearGoal || chat.submitting || key == nil)
        }
    }

    @ViewBuilder
    private func compactSection(actions: CodexMobileActions, chat: ChatModel, percent: Int?,
                                status: CompactStatus, compacting: Bool) -> some View {
        let key = chat.key
        let canTap = actions.canCompact && !chat.submitting && key != nil
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: CodexActionCopy.contextSection())
                .captionFont(.medium)
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 4)
            Button {
                guard let key else { return }
                dismiss()
                onRequestCompact(key)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    ContextRingGlyph(percent: percent, compacting: compacting, size: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: CodexActionCopy.compactTitle())
                            .smallBodyFont(.medium)
                            .foregroundStyle(Palette.ink)
                        Text(verbatim: CodexActionCopy.compactSubtitle(percent: percent, status: status))
                            .captionFont()
                            .foregroundStyle(compactSubtitleColor(status))
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if compacting {
                        ProgressView()
                            .controlSize(.small)
                    } else if canTap {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle(radius: 14, pressed: Palette.groupPressed))
            .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .disabled(!canTap)
        }
    }

    private func goalStatusInk(_ status: String) -> Color {
        switch status.lowercased() {
        case "active": return Palette.selectedInk
        case "paused": return Palette.warning
        case "complete": return Palette.success
        default: return Palette.muted
        }
    }

    private func goalStatusFill(_ status: String) -> Color {
        switch status.lowercased() {
        case "active": return Palette.selectedFill
        case "paused": return Palette.noteFill
        default: return Palette.panel
        }
    }

    private func compactSubtitleColor(_ status: CompactStatus) -> Color {
        switch status {
        case .requesting, .compacting: return Palette.accent
        case .succeeded: return Palette.success
        case .unconfirmed: return Palette.warning
        case .idle: return Palette.muted
        }
    }
}

/// Compact sheet for entering a Codex `/goal <objective>` task on models without Persistent.
/// Preserves the user's unrelated composer draft, attachments, and references.
struct CodexGoalSheet: View {
    let model: AppModel
    let targetKey: ChatKey
    @State private var objective = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chat = model.conversation
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        let sameChat = chat.key == targetKey
        let canSubmit = sameChat && !trimmed.isEmpty && trimmed.count <= 19_900
            && !["status", "pause", "resume", "clear"].contains(trimmed.lowercased())
            && chat.control.available && !chat.control.running && !chat.control.compacting && !chat.submitting

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("", text: $objective, prompt: Text(verbatim: CodexActionCopy.goalSheetPlaceholder()).foregroundStyle(Palette.muted), axis: .vertical)
                        .lineLimit(2...6)
                        .focused($focused)
                        .fieldBox(focused: focused, multiline: true)
                    Text(verbatim: CodexActionCopy.goalSheetNote())
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                    Button {
                        guard canSubmit else { return }
                        chat.sendGoal(trimmed, for: targetKey)
                        dismiss()
                    } label: {
                        Text(verbatim: CodexActionCopy.startGoalButton())
                    }
                    .buttonStyle(PillStyle(kind: .primary, wide: true))
                    .disabled(!canSubmit)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(CodexActionCopy.goalSheetTitle())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(Palette.sheet)
        .onAppear {
            if objective.isEmpty, sameChat { objective = model.codexMobileActions.goal?.objective ?? "" }
            focused = true
        }
    }
}
