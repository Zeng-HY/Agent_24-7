import SwiftUI
import UIKit
import TeleplyModel
import TeleplyState

/// Projects a new conversation went to from this phone, newest first (web lbr_new_folder; Android new_folders_): the next one
/// starts there, and they come first in the card. A convenience of this phone only.
enum RecentFolders {
    static func list(_ app: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: "teleply.new.folders." + app) ?? []
    }

    static func remember(_ app: String, _ path: String) {
        guard !path.isEmpty else { return }
        UserDefaults.standard.set(Array(([path] + list(app).filter { $0 != path }).prefix(8)), forKey: "teleply.new.folders." + app)
    }
}

/// The attachment presenter stays at the same structural position for the whole sheet.
/// An asynchronous source list must not rebind a draft while a system picker is open.
struct NewChatSheet: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    /// The phone's own panel round it (GrownPanel); none in the system's sheet.
    @Environment(PanelStand.self) private var stand: PanelStand?
    @State private var appeared = false
    @State private var sense = PanelSense()
    @State private var choosing = false
    @State private var speaking = false
    @State private var entering: NewEntry?
    @State private var attachments = AttachmentSession()
    @State private var voice = VoiceInput()
    @State private var pick = FolderPick()
    @State private var memo = FolderMemo()
    /// Somebody has begun to write here: from now on a question about the folder waits in its row.
    @State private var touched = false
    @State private var confirming: JSONValue?
    @State private var retainedBy = ""
    /// How tall the box of the words is, and one line of them.
    @State private var written: CGFloat = 0
    @ScaledMetric(relativeTo: .title3) private var oneLine: CGFloat = 25
    @FocusState private var typing: Bool
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.accessibilityReduceMotion) private var still

    /// On a phone that lies down everything stands closer together, or the gold bar would lie under the buttons.
    private var low: Bool { height == .compact }
    private var workspace: WorkspaceModel { model.workspace }
    /// The panel has come to rest: a page or a menu can open over it.
    private var stands: Bool { stand?.stands ?? appeared }
    /// What it was asked for by, as soon as that can begin.
    private var due: NewEntry? {
        stand?.leaves == true ? nil : entering.flatMap { stands || !$0.waits(inSheet: stand == nil) ? $0 : nil }
    }
    private var held: Bool { attachments.busy || pick.shown }
    /// The assistants it can go to, once it has come to rest: nothing is to be worked out while it moves.
    private var others: [String] { ready && stands ? model.sideChatApps : [] }
    /// Everything but the words rests while the message goes out and while a question about the permission stands open. A field that is
    /// switched off lets go of the keyboard, and the panel would move away with it: under the finger, or in its last moment (12-30). What
    /// is typed while the message goes out the draft does not take.
    private var resting: Bool { workspace.busy || confirming != nil }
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
    private var attached: Bool { !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty }
    private var permits: Bool { ready && !(app == "claude" && options.mode == "plan") }
    /// Over the keyboard there is no room for five lines, or for three and files, and for a permission and wide gaps: the permission lay half
    /// under the button that sends (12-30). The rows under the words stand close together then. Without the keyboard, too, or they would
    /// move whenever it comes or goes.
    private var crowded: Bool {
        !low && permits && !options.permissionRows.isEmpty && NewPaper.lines(in: written, of: oneLine) > (attached ? 2.5 : 4.5)
    }
    private var gap: CGFloat { crowded ? 0 : low ? 4 : 12 }
    /// With files and a fourth line that is not enough yet (NewPaper.squeeze).
    private var tight: Bool { crowded && attached && NewPaper.lines(in: written, of: oneLine) > 3.5 }
    /// Wanted, and not found among the computer's folders yet.
    private var wish: FolderWish? { ready ? workspace.wish : nil }
    private var folders: [NewFolder] {
        memo.list(workspace.newFolderRows, app: app, chosen: wish == nil ? folder : "") { model.folderTurns(app, kept: RecentFolders.list(app)) }
    }
    private var canCreate: Bool {
        let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let uploads = saved["uploads"].array
        // A folder that is not there does not hold the button: it asks.
        return available && !pick.shown && confirming == nil && workspace.newPlan.reviewing == nil
            && (hasWords || (options.mode != "goal" && (!uploads.isEmpty || !saved["references"].array.isEmpty)))
            && !uploads.contains { $0["status"].string() != "ready" }
            && (wish != nil || !folder.isEmpty || !creating.isEmpty || projectless) && options.issue == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: crowded ? 0 : 6) {
                VStack(alignment: .leading, spacing: gap) {
                    sources.disabled(resting)
                    // The words stay where they are.
                    message.padding(.top, crowded ? 12 : 0)
                    notices.disabled(resting)
                    folderRow.disabled(resting)
                    NewModelControl(workspace: workspace, showing: $choosing, tight: tight).disabled(resting)
                        .padding(.top, NewPaper.squeeze(tight))
                }
                .overlay { cancelSurface }
                if permits {
                    NewPermissionControl(workspace: workspace, confirming: $confirming)
                        .disabled(!available)
                        .padding(.top, NewPaper.squeeze(tight))
                }
            }
            .padding(.horizontal, NewPaper.side)
            .padding(.top, 24)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stand?.take(rows: $0, still: still) }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions.overlay { cancelSurface }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stand?.foot = $0 }
        }
        .accessibilityHidden(pick.shown)
        .overlay {
            if pick.shown { NewFolderCard(workspace: workspace, pick: pick, folders: folders) { typing = true } }
        }
        .modifier(SheetLook(sheet: stand == nil, card: pick.shown))
        // Install a presenter on this stable sheet, not the selected model's changing row.
        // Keep the entire batch with this draft, including the interval before its first upload.
        .modifier(AttachmentPresenter(model: model, session: attachments))
        .interactiveDismissDisabled(held)
        .onChange(of: held, initial: true) { stand?.locked = held }
        .onChange(of: pick.shown, initial: true) { tellCard() }
        .onChange(of: others, initial: true) { workspace.readAhead(others) }
        .onChange(of: workspace.key) { confirming = nil; pick.drop() }
        .onChange(of: workspace.newData) { recheckPermission() }
        .onChange(of: ready ? chrome.newEntry : nil, initial: true) { _, entry in
            guard let entry else { return }
            chrome.newEntry = nil
            // A system key can come in the middle of something.
            pick.drop()
            confirming = nil
            choosing = false
            speaking = false
            entering = entry
        }
        .task(id: due) { await enter() }
        // Once by itself, and only while nobody writes; the keyboard comes after the answer.
        .onChange(of: asks, initial: true) {
            guard asks else { return }
            workspace.folderAsked()
            openFolders(.ask, returns: true)
        }
        .background {
            NewSheetAppearance(sense: sense) { appeared = true }
        }
        .onDisappear {
            appeared = false
            touched = false
            confirming = nil
            chrome.newEntry = nil
        }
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
            if let owner = workspace.newPlan.reviewing { NewPlanSheet(model: model, owner: owner, folders: askFolder) }
        }
    }

    /// With the folders open a tap beside the panel puts those away, not the panel.
    private func tellCard() {
        if pick.shown { stand?.shut = { [pick] in pick.shut() } } else { stand?.shut = nil }
    }

    /// What comes from the computer meanwhile takes a question back only together with the permission it is about.
    private func recheckPermission() {
        if let choice = confirming, !options.permissionRows.contains(choice) { confirming = nil }
    }

    private func enter() async {
        guard let entry = due, !Task.isCancelled else { return }
        do {
            switch entry {
            case .write:
                // A folder that is still looked for may have to be asked about: the keyboard waits for that a moment.
                let until = ContinuousClock.now + .milliseconds(1200)
                while let wish = workspace.wish, !wish.missing, ContinuousClock.now < until {
                    try await Task.sleep(for: .milliseconds(30))
                }
                guard workspace.wish?.missing != true || workspace.wish?.ask != true else { break }
                try await write()
            case .folders:
                openFolders(.list, returns: false)
            case .rename:
                openFolders(.name, returns: false)
            case .speak:
                speaking = true
                try await Task.sleep(for: .seconds(3))
                if speaking {
                    speaking = false
                    typing = true
                }
            case .choose:
                if ready && workspace.newPick.choosable { choosing = true }
            case .add:
                if available, !attachments.busy, let key = workspace.key {
                    attachments.menu = AttachmentSession.MenuTarget(key: key, app: app, onNew: true)
                }
            case .camera, .photos:
                try await picture(entry == .camera ? .camera : .images)
            }
        } catch { return }
        entering = nil
    }

    /// The first message gets the keyboard. A field that has only just come may not take it at the first asking, or lose it again at once:
    /// so it is asked until it has kept it for a moment.
    private func write() async throws {
        var kept = 0
        for _ in 0..<50 where kept < 4 {
            guard !pick.shown, !choosing, !voice.active, !workspace.busy, attachments.menu == nil, !sense.covered,
                  stand?.leaves != true else { return }
            kept = typing ? kept + 1 : 0
            typing = true
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    /// 拍照提问, 发图提问: the camera or the photos at once, and afterwards the keyboard for what is asked about them.
    private func picture(_ source: AttachmentSession.Source) async throws {
        typing = false
        // What a newer assistant takes is known once the computer has said so.
        let until = ContinuousClock.now + .seconds(8)
        while let key = workspace.key, !model.canAttachFiles(to: key), !model.catalog.fromServer, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(80))
        }
        guard ready, !attachments.busy, let key = workspace.key else { return }
        guard model.canAttachFiles(to: key) else {
            workspace.error = "此助手不支持附带材料，请返回检查"
            return
        }
        attachments.open(source, for: key, model: model)
        guard attachments.shown != nil else { return }
        // Under a page that is still on its way out no field takes the keyboard.
        while attachments.shown != nil || sense.covered { try await Task.sleep(for: .milliseconds(60)) }
        if ready { try await write() }
    }

    /// It is not among the computer's folders, and nobody was asked yet.
    private var asks: Bool {
        guard let wish, wish.missing, wish.ask, stands, entering == nil, !touched, !workspace.busy else { return false }
        return !pick.shown && !voice.active && !voice.pending && !speaking && !choosing && confirming == nil
            && !attachments.busy && attachments.menu == nil && workspace.picker == nil && workspace.newPlan.reviewing == nil
    }

    /// Unfolds the card and puts the keyboard away; the words get it back afterwards when they had it.
    private func openFolders(_ page: FolderPage, returns: Bool? = nil) {
        guard ready, !workspace.busy, !pick.shown else { return }
        pick.returns = returns ?? typing
        typing = false
        confirming = nil
        pick.open(page)
    }

    /// Nothing goes out before it is settled where to.
    private func askFolder() {
        openFolders(wish?.missing == true ? .ask : .list)
    }

    private func send() {
        guard canCreate else { return }
        guard wish == nil else { return askFolder() }
        if !model.fixture { RecentFolders.remember(app, folder) }
        workspace.create()
    }

    @ViewBuilder private var cancelSurface: some View {
        if confirming != nil {
            Color.clear.contentShape(Rectangle()).onTapGesture { confirming = nil }
                .accessibilityHidden(true)
        }
    }

    private var sources: some View {
        NewSourceRow(apps: model.sideChatApps, app: app, catalog: model.catalog) { source in
            guard ready, !voice.active, workspace.picker == nil else { return }
            retainedBy = attached ? model.catalog.name(app) : ""
            stand?.turns()
            model.switchNewSource(to: source)
        }
        .disabled(!ready || voice.active || attachments.busy || workspace.importingAttachments)
    }

    private var draft: Binding<String> {
        let key = workspace.key
        return Binding(get: { text }, set: { words in
            guard ready, workspace.key == key else { return }
            if words != text { touched = true }
            workspace.edit("first_message", .string(words))
        })
    }

    private var message: some View {
        let key = workspace.key
        let lines: ClosedRange<Int> = low ? 1...6 : attached ? 2...5 : 2...6
        let least: CGFloat = attached ? 0 : low ? 36 : 92
        return VStack(alignment: .leading, spacing: 4) {
            TextField("", text: draft, prompt: Text("想做什么？"), axis: .vertical)
                .font(.title3)
                .lineSpacing(6)
                .tint(Gilt.gold)
                .lineLimit(lines)
                .focused($typing)
                .disabled(!ready || voice.active)
                .accessibilityLabel(Text("首条消息"))
                .frame(maxWidth: .infinity, minHeight: least, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { written = $0 }
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { typing = true } }
            if ready {
                AttachmentTiles(workspace: workspace, saved: saved, wide: true).disabled(resting)
                if let key {
                    DraftVoiceControls(model: model, voice: voice, text: draft, title: "", folder: folder, currentKey: {
                        guard workspace.key == key, workspace.pane == "new", workspace.ready, !workspace.busy else { return nil }
                        return key
                    }, speak: $speaking, lead: -15.5) { mic in
                        AnyView(AttachButton(model: model, app: app, enabled: available, onNew: true, lead: mic ? 2.5 : nil))
                    }
                    .disabled(resting)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: low ? 84 : 140, alignment: .topLeading)
        .padding(.horizontal, NewPaper.indent)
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
        NewDraftNotices(workspace: workspace, error: ready ? workspace.error : nil, ready: ready)
    }

    private var folderRow: some View {
        NewFolderPlace(workspace: workspace, folders: folders, ready: ready, pick: pick, open: askFolder)
            .disabled(!available)
    }

    private var actions: some View {
        NewFoot(workspace: workspace, available: available, can: canCreate, sending: workspace.busy ? .busy : .open, steps: {
            typing = false
            workspace.reviewPlan()
        }, send: send)
            .disabled(confirming != nil)
    }
}

/// What only the system's sheet is told.
private struct SheetLook: ViewModifier {
    let sheet: Bool
    let card: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if sheet {
            content
                // The card's list scrolls; without the card a drag upwards still makes the panel larger.
                .presentationContentInteraction(card ? .scrolls : .automatic)
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(510), .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(46)
                .presentationBackground { NewPaper() }
        } else {
            content
        }
    }
}

/// The panel's own controller, asked whether something lies over the panel or is still leaving it.
private final class PanelSense {
    weak var controller: UIViewController?
    var covered: Bool { controller?.presentedViewController != nil }
}

/// Present the system camera only after UIKit has completed the sheet transition.
private struct NewSheetAppearance: UIViewControllerRepresentable {
    let sense: PanelSense
    let appeared: () -> Void

    final class Observer: UIViewController {
        var appeared: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared?()
        }
    }

    func makeUIViewController(context: Context) -> Observer {
        let observer = Observer()
        observer.appeared = appeared
        observer.view.isUserInteractionEnabled = false
        sense.controller = observer
        return observer
    }

    func updateUIViewController(_ controller: Observer, context: Context) {
        controller.appeared = appeared
    }
}
