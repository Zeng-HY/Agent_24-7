import SwiftUI
import TeleplyModel
import TeleplyState

/// Projects a new conversation went to from this phone, newest first (web lbr_new_folder; Android new_folders_):
/// the next one starts there, and they come first in the menu. A convenience of this phone only.
enum RecentFolders {
    static func list(_ app: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: "teleply.new.folders." + app) ?? []
    }

    static func remember(_ app: String, _ path: String) {
        guard !path.isEmpty else { return }
        UserDefaults.standard.set(Array(([path] + list(app).filter { $0 != path }).prefix(8)), forKey: "teleply.new.folders." + app)
    }

    /// The computer's folders, the recently used ones first.
    static func ordered(_ app: String, _ folders: [JSONValue]) -> [JSONValue] {
        let recent = list(app)
        return folders.enumerated().sorted { a, b in
            let x = recent.firstIndex(of: a.element["path"].string()) ?? Int.max
            let y = recent.firstIndex(of: b.element["path"].string()) ?? Int.max
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }
}

/// The attachment presenter stays at the same structural position for the whole sheet.
/// An asynchronous source list must not rebind a draft while a system picker is open.
struct NewChatSheet: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @State private var choosing = false
    @State private var speaking = false
    @State private var entering: NewEntry?
    @State private var attachments = AttachmentSession()
    @State private var voice = VoiceInput()
    @State private var searching = false
    @State private var folderEntry = false
    @State private var name = ""
    @State private var confirming: JSONValue?
    @State private var retainedBy = ""
    @FocusState private var typing: Bool
    @FocusState private var naming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Namespace private var sourceSelection

    private var opaque: Bool { reduceTransparency || contrast == .increased }
    private var paper: Color { Look.pair(0xFAFAF9, 0x22211F) }

    // Let the system sheet own the backdrop, shadow and corner masking. Keep
    // material behind the whole form, including the keyboard and detent changes.
    @ViewBuilder private var surface: some View {
        if opaque {
            Color(uiColor: .systemBackground)
        } else {
            Rectangle().fill(.thinMaterial)
                .overlay {
                    LinearGradient(colors: [
                        paper.opacity(scheme == .dark ? 0.64 : 0.52),
                        paper.opacity(scheme == .dark ? 0.79 : 0.70)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
    }

    private var workspace: WorkspaceModel { model.workspace }
    private var app: String { model.pendingNew?.app ?? workspace.key?.app ?? model.app }
    private var ready: Bool {
        workspace.key?.app == app && workspace.key?.chat == "@new" && workspace.ready && workspace.pane == "new"
    }
    private var available: Bool {
        ready && !workspace.busy && !voice.active && !attachments.busy && !workspace.importingAttachments && model.sideChatApps.contains(app)
    }
    private var saved: JSONValue { ready ? workspace.saved : ["first_message": .string(model.pendingNew?.text ?? "")] }
    private var options: NewChatOptions { workspace.newOptions }
    private var folder: String { saved["folder"].string() }
    private var creating: String { saved["new_folder"].string() }
    private var text: String { saved["first_message"].string() }
    private var projectless: Bool { model.catalog.caps(app).newProjectless }
    private var canCreate: Bool {
        let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let uploads = saved["uploads"].array
        return available && !folderEntry && confirming == nil && workspace.newPlan.reviewing == nil
            && (hasWords || (options.mode != "goal" && (!uploads.isEmpty || !saved["references"].array.isEmpty)))
            && !uploads.contains { $0["status"].string() != "ready" }
            && (!folder.isEmpty || !creating.isEmpty || projectless) && options.issue == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 12) {
                        sources
                        message
                        notices
                        if !folderEntry {
                            projects
                            NewModelControl(workspace: workspace, showing: $choosing)
                        }
                    }
                    .disabled(workspace.busy || confirming != nil)
                    .overlay { cancelSurface }
                    if ready && !folderEntry && !(app == "claude" && options.mode == "plan") {
                        NewPermissionControl(workspace: workspace, confirming: $confirming)
                            .disabled(!available)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 8)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actions.overlay { cancelSurface }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $searching) { FolderSearch(model: model, app: app) }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(510), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(46)
        .presentationBackground { surface }
        // Install a presenter on this stable sheet, not the selected model's changing row.
        // Keep the entire batch with this draft, including the interval before its first upload.
        .modifier(AttachmentPresenter(model: model, session: attachments, menuAtPlus: true))
        .interactiveDismissDisabled(workspace.busy || attachments.busy)
        .onChange(of: workspace.key) { confirming = nil; folderEntry = false }
        .onChange(of: workspace.newData) { confirming = nil }
        .onChange(of: ready ? chrome.newEntry : nil, initial: true) { _, entry in
            guard let entry else { return }
            chrome.newEntry = nil
            entering = entry
        }
        .task(id: entering) { await enter() }
        .onDisappear { confirming = nil; chrome.newEntry = nil }
        .onChange(of: typing) { if typing { confirming = nil } }
        .task(id: confirming) {
            guard confirming != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            confirming = nil
        }
        .sheet(isPresented: Binding(get: { workspace.picker != nil }, set: { if !$0 { workspace.closePicker() } })) {
            PickerSheet(model: model)
        }
        .sheet(isPresented: Binding(
            get: { ready && workspace.newPlan.reviewing != nil && workspace.newPlan.reviewing == workspace.key },
            set: { if !$0 { workspace.newPlan.cancel() } }
        )) {
            if let owner = workspace.newPlan.reviewing { NewPlanSheet(model: model, owner: owner) }
        }
    }

    private func enter() async {
        guard let entry = entering, !Task.isCancelled else { return }
        do {
            switch entry {
            case .write:
                typing = true
                // The sheet may still be moving when the field first asks for focus.
                try await Task.sleep(for: .milliseconds(400))
                if !typing && ready { typing = true }
            case .speak:
                speaking = true
                try await Task.sleep(for: .seconds(3))
                if speaking {
                    speaking = false
                    typing = true
                }
            case .choose:
                try await Task.sleep(for: .milliseconds(550))
                if ready && workspace.newPick.choosable { choosing = true }
            case .add:
                try await Task.sleep(for: .milliseconds(550))
                if available, !attachments.busy, let key = workspace.key {
                    attachments.menu = AttachmentSession.MenuTarget(key: key, app: app, onNew: true)
                }
            }
        } catch { return }
        entering = nil
    }

    @ViewBuilder private var cancelSurface: some View {
        if confirming != nil {
            Color.clear.contentShape(Rectangle()).onTapGesture { confirming = nil }
                .accessibilityHidden(true)
        }
    }

    private var sources: some View {
        let apps = model.sideChatApps
        return HStack(spacing: 0) {
            ForEach(apps, id: \.self) { source in
                let selected = app == source
                let title = Labels.sourceName(source, catalog: model.catalog)
                Button {
                    guard !selected, ready, !voice.active, !folderEntry, workspace.picker == nil else { return }
                    let attached = !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty
                    retainedBy = attached ? model.catalog.name(app) : ""
                    model.switchNewSource(to: source)
                } label: {
                    HStack(spacing: 6) {
                        SourceMark(app: source, size: 19, color: selected ? .primary : .secondary)
                        if selected && (!typeSize.isAccessibilitySize || apps.count == 1) {
                            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, selected ? 10 : 0)
                    .frame(minWidth: 44, maxWidth: selected && apps.count > 1 ? nil : .infinity, minHeight: 44)
                    .background {
                        if selected {
                            Capsule().fill(Look.pair(0xFFFFFF, 0x504F4B))
                                .padding(.vertical, 2)
                                .shadow(color: .black.opacity(opaque ? 0 : 0.11), radius: 5, y: 2)
                                .matchedGeometryEffect(id: "source", in: sourceSelection)
                        }
                    }
                    .contentShape(Capsule())
                }
                .layoutPriority(selected ? 1 : 0)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("new.source.\(source)")
            }
        }
        .disabled(!ready || voice.active || folderEntry || attachments.busy || workspace.importingAttachments)
        .padding(.horizontal, 3)
        .padding(.vertical, 1)
        .background {
            Capsule().fill(opaque ? Color(uiColor: .secondarySystemFill) : Color.primary.opacity(scheme == .dark ? 0.09 : 0.06))
        }
        .animation(reduced ? nil : Gilt.motion, value: app)
    }

    private var message: some View {
        let key = workspace.key
        let attached = !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty
        let draft = Binding(get: { text }, set: { if ready && workspace.key == key { workspace.edit("first_message", .string($0)) } })
        return VStack(alignment: .leading, spacing: 4) {
            TextField("", text: draft, prompt: Text("想做什么？"), axis: .vertical)
                .font(.title3)
                .lineSpacing(6)
                .tint(Gilt.gold)
                .lineLimit(2...6)
                .focused($typing)
                .disabled(!ready || voice.active)
                .accessibilityLabel(Text("首条消息"))
                .frame(maxWidth: .infinity, minHeight: folderEntry ? 48 : attached ? 0 : 92, alignment: .topLeading)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { typing = true } }
            if ready {
                AttachmentTiles(workspace: workspace, saved: saved)
                if let key {
                    DraftVoiceControls(model: model, voice: voice, text: draft, title: "", folder: folder, currentKey: {
                        guard workspace.key == key, workspace.pane == "new", workspace.ready, !workspace.busy else { return nil }
                        return key
                    }, speak: $speaking, lead: -15.5) { mic in
                        AnyView(AttachButton(model: model, app: app, enabled: available, onNew: true, lead: mic ? 2.5 : nil))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: folderEntry ? 96 : 140, alignment: .topLeading)
        .padding(.horizontal, 4)
        .attachmentDrop(model: model, app: app, onNew: true)
    }

    @ViewBuilder private var notices: some View {
        if model.knownApps == nil {
            let title = Labels.sourceName(app, catalog: model.catalog)
            if model.sources.failed != nil && !model.sources.loading {
                Button("读不到这台电脑上有哪些应用，先用 \(title)。点这里重试") { model.retrySources() }.font(.footnote)
            } else {
                Text("正在读取这台电脑上的应用，先用 \(title)").font(.footnote).foregroundStyle(.secondary)
            }
        } else if !model.sideChatApps.contains(app) {
            Text("请返回重选主助手").font(.footnote).foregroundStyle(.red)
        }
        if !retainedBy.isEmpty {
            Text(Labels.pick("原文和附件保留在 " + retainedBy + " 草稿中", english: "Message and files kept in the " + retainedBy + " draft."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        if ready, let error = workspace.error {
            Text(L(error)).font(.footnote).foregroundStyle(.red)
        }
        if let note = workspace.newNote {
            Button { workspace.panel("new") } label: {
                Label(L(note), systemImage: "arrow.clockwise")
            }.font(.footnote).foregroundStyle(.secondary)
        }
        if ready, !workspace.newOptionsPending, let issue = options.issue {
            Button { workspace.resetNewChoices() } label: {
                Label(issue + " · " + Labels.pick("重置首发设置", english: "Reset choices"), systemImage: "arrow.uturn.backward")
            }.font(.footnote).foregroundStyle(.red)
        }
    }

    private var projects: some View {
        let folders = RecentFolders.ordered(app, workspace.newData["folders"]["items"].array)
        return HStack(spacing: 2.5) {
            Button { searching = true } label: {
                Image(systemName: "folder").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("搜索全部项目…"))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        if !creating.isEmpty {
                            project(creating, path: "@create", selected: true) { editFolder() }
                        } else if folder.isEmpty && !projectless {
                            Capsule().fill(Gilt.gold).frame(width: 20, height: 5)
                                .accessibilityLabel(Text("选择工作区"))
                        }
                        ForEach(Array(folders.enumerated()), id: \.offset) { _, item in
                            let path = item["path"].string()
                            let label = item["name"].string()
                            project(label.isEmpty ? path : label, path: path, selected: folder == path) {
                                workspace.chooseFolder(path, projectless: false)
                            }
                        }
                        if projectless {
                            project(Labels.pick("无", english: "None"), path: "@none", selected: folder.isEmpty && creating.isEmpty) {
                                workspace.chooseFolder("", projectless: true)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .task(id: "\(app)|\(folder)|\(creating)|\(folders.count)") {
                    if !creating.isEmpty { proxy.scrollTo("@create", anchor: .leading) }
                    else if !folder.isEmpty { proxy.scrollTo(folder, anchor: .center) }
                }
            }
            if options.offers("create_folder") {
                Button { editFolder() } label: {
                    Image(systemName: "folder.badge.plus").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(Labels.pick("新建文件夹", english: "New folder")))
                .accessibilityIdentifier("new.folder")
            }
        }
        .padding(.leading, -11.5)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .disabled(!available)
        .task(id: "\(ready)|\(app)|\(folders.first?["path"].string() ?? "")") {
            guard ready, projectless, folder.isEmpty, creating.isEmpty, !saved["projectless"].bool(), let first = folders.first else { return }
            workspace.chooseFolder(first["path"].string(), projectless: false)
        }
    }

    private func project(_ label: String, path: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.body.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .lineLimit(1).frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityValue(Text(path.hasPrefix("@") ? "" : path))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(path)
    }

    private func editFolder() {
        name = creating
        folderEntry = true
    }

    private func acceptFolder() {
        guard options.offers("create_folder"), NewChatOptions.folderIssue(name) == nil else { return }
        workspace.chooseNewFolder(name)
        folderEntry = false
    }

    private var folderInput: some View {
        let parent = options.options["teleply_new"]["parent_label"].string()
        let issue = NewChatOptions.folderIssue(name)
        return VStack(alignment: .leading) {
            if !name.isEmpty, let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
            HStack(spacing: 4) {
                GiltDisc(symbol: "xmark", label: L("取消")) { folderEntry = false }
                if !parent.isEmpty {
                    Text(parent).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                TextField(Labels.pick("文件夹名称", english: "Folder name"), text: $name)
                    .focused($naming).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .frame(minWidth: 90).tint(Gilt.gold).submitLabel(.done).onSubmit { acceptFolder() }
                    .accessibilityIdentifier("new.folder.name")
                Button(action: acceptFolder) {
                    Image(systemName: "checkmark").frame(width: 44, height: 44)
                        .foregroundStyle(Color(uiColor: .systemBackground)).background(Color.primary, in: Circle())
                }
                .accessibilityLabel(Text(Labels.pick("选用文件夹", english: "Use folder")))
                .disabled(issue != nil || !options.offers("create_folder"))
            }
        }
        .onAppear { naming = true }
    }

    private var actions: some View {
        ZStack {
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    if options.mode != "goal" {
                        if options.offers("plan") { modeButton("plan", "checklist", Labels.pick("先出计划", english: "Plan first")) }
                        if options.offers("managed") { modeButton("managed", "desktopcomputer", Labels.pick("电脑后台", english: "Run in background")) }
                    }
                    Button {
                        typing = false
                        workspace.reviewPlan()
                    } label: {
                        Image(systemName: "list.bullet.indent").frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .disabled(!available || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(Text(Labels.pick("编辑步骤", english: "Edit steps")))
                    .accessibilityIdentifier("new.plan")
                }
                .buttonStyle(.plain)
                .padding(3)
                .background {
                    if opaque {
                        Capsule().fill(Color(uiColor: .secondarySystemBackground))
                    } else {
                        Color.clear.glassEffect(.regular, in: .capsule)
                    }
                }
                .shadow(color: .black.opacity(opaque ? 0 : 0.07), radius: 8, y: 3)
                Spacer(minLength: 0)
                Button {
                    guard canCreate else { return }
                    if !model.fixture { RecentFolders.remember(app, folder) }
                    workspace.create()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(NewSendStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canCreate)
                .accessibilityLabel(Text("创建并发送"))
                .accessibilityValue(Text(L(workspace.busy ? "提交中" : "")))
            }
            .opacity(folderEntry ? 0 : 1)
            .disabled(folderEntry || confirming != nil)
            .allowsHitTesting(!folderEntry)
            .accessibilityHidden(folderEntry)
            if folderEntry { folderInput }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            if opaque {
                Color(uiColor: .systemBackground)
            } else {
                LinearGradient(colors: [paper.opacity(0.36), paper.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func modeButton(_ mode: String, _ symbol: String, _ title: String) -> some View {
        let active = options.mode == mode
        return Button { workspace.toggleNewMode(mode) } label: {
            Image(systemName: symbol)
                .foregroundStyle(active ? Color.black : Color.primary)
                .frame(width: 44, height: 44)
                .background { if active { Circle().fill(Gilt.gold).padding(1) } }
                .contentShape(Circle())
        }
        .accessibilityLabel(Text(verbatim: title))
        .disabled(!available)
        .accessibilityIdentifier("new.mode.\(mode)")
        .accessibilityAddTraits(options.mode == mode ? .isSelected : [])
    }
}

/// 搜索全部项目…: every project the computer lists, with a search box (a system menu has no room for one).
private struct FolderSearch: View {
    let model: AppModel
    let app: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let workspace = model.workspace
        let folders = RecentFolders.ordered(app, workspace.newData["folders"]["items"].array)
        let words = query.trimmingCharacters(in: .whitespaces)
        let hits = folders.filter { row in
            words.isEmpty || (row["name"].string() + " " + row["path"].string() + " " + row["sources"].array.map { $0.string() }.joined(separator: " "))
                .localizedCaseInsensitiveContains(words)
        }
        let folder = workspace.saved["folder"].string()
        List {
            if model.catalog.caps(app).newProjectless, words.isEmpty || "无项目".contains(words) {
                pick(title: "无项目", detail: "不放进任何项目", on: folder.isEmpty && workspace.saved["new_folder"].string().isEmpty) { workspace.chooseFolder("", projectless: true) }
            }
            ForEach(Array(hits.enumerated()), id: \.offset) { _, row in
                let path = row["path"].string()
                pick(title: row["name"].string().isEmpty ? path : row["name"].string(), detail: path, on: folder == path) {
                    workspace.chooseFolder(path, projectless: false)
                }
            }
            if hits.isEmpty && !words.isEmpty {
                Text("没有匹配的项目文件夹")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
            }
        }
        .listStyle(.plain)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索项目名称或路径"))
        .navigationTitle("项目")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(title: String, detail: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .bodyFont()
                        .foregroundStyle(Palette.ink)
                    Text(detail)
                        .captionFont()
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if on {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Palette.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct NewSendStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(enabled ? Gilt.gold : Look.pair(0x777777, 0xB8B8B8))
            .frame(width: 54, height: 54)
            .background(enabled ? Color.black : Look.pair(0xE5E5E5, 0x484848), in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

#if DEBUG
#Preview("New conversation · Send") {
    VStack {
        ForEach([ColorScheme.light, .dark], id: \.self) { appearance in
            HStack(spacing: 16) {
                ForEach([false, true], id: \.self) { enabled in
                    Button {} label: { Image(systemName: "arrow.up") }
                        .buttonStyle(NewSendStyle())
                        .disabled(!enabled)
                }
            }
            .padding()
            .background(Look.pair(0xFAFAF9, 0x22211F))
            .environment(\.colorScheme, appearance)
        }
    }
}
#endif
