import SwiftUI
import TeleplyModel
import TeleplyState

struct NewPlanSheet: View {
    let model: AppModel
    let owner: ChatKey
    /// Where to is not settled yet: the panel asks.
    let folders: () -> Void
    @State private var editing: NewChatPlan.Step?
    @State private var writingGoal: Bool

    init(model: AppModel, owner: ChatKey, folders: @escaping () -> Void) {
        self.model = model
        self.owner = owner
        self.folders = folders
        let draft = model.workspace.saved["first_message"].string()
        _writingGoal = State(initialValue: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var workspace: WorkspaceModel { model.workspace }
    private var plan: NewChatPlan { workspace.newPlan }
    private var lead: String { model.catalog.name(owner.app) }
    private var goal: String { workspace.saved["first_message"].string() }
    private var folder: String { workspace.saved["folder"].string() }
    private var extras: Int { workspace.saved["references"].array.count + workspace.saved["uploads"].array.count }

    private var current: Bool {
        workspace.key == owner && owner.device == model.device?.id && owner.scope == model.scope
            && plan.reviewing == owner && workspace.ready && workspace.pane == "new" && !model.expired
    }

    private var obstacle: String? {
        let apps = model.freshApps
        if !apps.contains(owner.app) { return L("请返回重选主助手") }
        if plan.steps.contains(where: { !apps.contains($0.assistant ?? owner.app) }) {
            return L("有助手已不可用，请重新选择")
        }
        if let issue = workspace.newOptions.issue { return issue }
        if workspace.wish == nil && folder.isEmpty && workspace.saved["new_folder"].string().isEmpty
            && !model.catalog.caps(owner.app).newProjectless { return L("请返回选择项目") }
        if extras > 0 && !model.catalog.isLegacy(owner.app) && !model.catalog.caps(owner.app).newAttachments {
            return L("此助手不支持附带材料，请返回检查")
        }
        if workspace.saved["uploads"].array.contains(where: { $0["status"].string() != "ready" }) {
            return L("附件尚未就绪，请返回检查")
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if current {
                    VStack(alignment: .leading, spacing: 12) {
                        summary
                        HStack {
                            Text("执行顺序").font(.subheadline).foregroundStyle(Look.dim)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button { editing = NewChatPlan.Step() } label: {
                                Label("加一步", systemImage: "plus").font(.subheadline.weight(.medium))
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("plan.add")
                        }
                        .padding(.horizontal, 6)
                        steps
                    }
                    .padding(.horizontal, Look.side)
                    .padding(.vertical, 8)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Look.desk)
            .safeAreaInset(edge: .bottom) { footer }
            .navigationTitle("策划")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $editing) { step in
                let index = plan.steps.firstIndex { $0.id == step.id }
                PlanStepEditor(model: model, owner: owner, step: step, position: index ?? plan.steps.count,
                               adding: index == nil)
                    .id(step.id)
            }
            .disabled(workspace.busy)
        }
        .tint(Look.ink)
        .interactiveDismissDisabled(workspace.busy)
        .presentationDragIndicator(.visible)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("原始目标").font(.headline).accessibilityAddTraits(.isHeader)
            if writingGoal {
                TextField("想做什么？", text: Binding(get: { goal }, set: { value in
                    guard current, !workspace.busy else { return }
                    workspace.edit("first_message", .string(value))
                }), axis: .vertical)
                .lineLimit(2...6)
                .accessibilityIdentifier("plan.goal")
            } else {
                Text(verbatim: goal).font(.body).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                SourceMark(app: owner.app, size: 22, color: Look.markOnBlack(owner.app))
                Text(verbatim: LF("主助手 · %@", lead))
                Spacer(minLength: 0)
                if extras > 0 {
                    Label("\(extras)", systemImage: "paperclip")
                        .accessibilityLabel(Text("共 \(extras) 项参考材料"))
                }
                Text("共 \(plan.steps.count) 步")
            }
            .font(.subheadline)
            .foregroundStyle(Look.onBlackDim)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Look.onBlack)
        .background(Look.black, in: RoundedRectangle(cornerRadius: Look.rowRadius))
    }

    private var steps: some View {
        VStack(spacing: 0) {
            ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 { Divider().padding(.leading, 52) }
                let app = step.assistant ?? owner.app
                let available = model.freshApps.contains(app)
                Button { editing = step } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: String(index + 1)).font(.subheadline.monospacedDigit())
                            .padding(6).frame(minWidth: 28, minHeight: 28)
                            .background(Look.desk, in: Circle())
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: step.title).font(.body.weight(.medium))
                            HStack(spacing: 5) {
                                SourceMark(app: app, size: 16)
                                Text(verbatim: available ? model.catalog.name(app) : LF("%@（不可用）", model.catalog.name(app)))
                                    .font(.subheadline)
                            }
                            .foregroundStyle(available ? Look.dim : Palette.danger)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Look.dim)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.step.\(index + 1)")
                .accessibilityHint(Text("修改步骤、助手和顺序"))
            }
        }
        .background(Look.float, in: RoundedRectangle(cornerRadius: Look.rowRadius))
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let issue = obstacle ?? workspace.error {
                Text(verbatim: said(issue)).font(.footnote).foregroundStyle(Palette.danger)
            }
            Text(verbatim: LF("只发给 %@，分工是建议，不会自动外派。", lead))
                .font(.footnote).foregroundStyle(Look.dim)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(spacing: 8) { actions }
            }
        }
        .multilineTextAlignment(.center)
        .padding(Look.side)
        .background(Look.desk)
    }

    @ViewBuilder private var actions: some View {
        Button { plan.cancel() } label: {
            Text("改要求").font(.headline).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 20).frame(minHeight: 54)
                .background(Look.float, in: Capsule())
        }
        .accessibilityIdentifier("plan.back")
        Button {
            guard current, obstacle == nil, !workspace.busy else { return }
            guard workspace.wish == nil else {
                plan.cancel()
                return folders()
            }
            if !model.fixture { RecentFolders.remember(owner.app, folder) }
            workspace.confirmPlan(for: owner, apps: model.freshApps)
        } label: {
            Text(workspace.busy ? L("提交中") : L("确认开始"))
                .font(.headline).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 54)
                .foregroundStyle(Look.onBlack)
                .background(Look.black, in: Capsule())
        }
        .disabled(!current || obstacle != nil || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("plan.confirm")
    }
}

private struct PlanStepEditor: View {
    let model: AppModel
    let owner: ChatKey
    @State var step: NewChatPlan.Step
    @State var position: Int
    let adding: Bool
    @Environment(\.dismiss) private var dismiss

    private var canSave: Bool {
        let workspace = model.workspace
        guard workspace.key == owner, workspace.newPlan.reviewing == owner, !workspace.busy,
              !step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let assistant = step.assistant else { return true }
        return assistant != owner.app && model.freshApps.contains(assistant)
    }

    var body: some View {
        let plan = model.workspace.newPlan
        let choices = model.freshApps.filter { $0 != owner.app }
        let count = plan.steps.count + (adding ? 1 : 0)
        Form {
            Section("这一步做什么") {
                TextField("输入这一步的目标", text: $step.title, axis: .vertical)
                    .lineLimit(2...8)
                    .accessibilityIdentifier("plan.title")
            }
            Section("建议分工") {
                Picker("助手", selection: $step.assistant) {
                    Text(verbatim: LF("主助手 · %@", model.catalog.name(owner.app))).tag(String?.none)
                    ForEach(choices, id: \.self) { app in
                        Text(verbatim: model.catalog.name(app)).tag(Optional(app))
                    }
                    if let app = step.assistant, !choices.contains(app) {
                        Text(verbatim: LF("%@（不可用）", model.catalog.name(app))).tag(Optional(app)).disabled(true)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("plan.assistant")
            }
            Picker("执行顺序", selection: $position) {
                ForEach(0..<count, id: \.self) { index in
                    Text("第 \(index + 1) 步").tag(index)
                }
            }
            .accessibilityIdentifier("plan.position")
            if !adding, count > 1 {
                Button("移除这一步", role: .destructive) {
                    plan.remove(step)
                    dismiss()
                }
                .accessibilityIdentifier("plan.remove")
            }
        }
        .navigationTitle(adding ? L("增加一步") : L("修改步骤"))
        .navigationBarTitleDisplayMode(.inline)
        // Keep the action on the form, above the keyboard. The navigation toolbar can expose
        // the identifier on its enabled container even when the actual action is disabled.
        .safeAreaInset(edge: .bottom) {
            Button {
                guard canSave else { return }
                plan.save(step, at: position)
                dismiss()
            } label: {
                Text("完成").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(canSave ? Look.onBlack : Look.dim)
                    .background(canSave ? Look.black : Look.track, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("plan.save")
            .disabled(!canSave)
            .padding(Look.side)
            .background(Look.desk)
        }
        .disabled(plan.reviewing != owner || model.workspace.key != owner)
    }
}
