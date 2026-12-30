import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * The page in the system's share sheet: the app's panel of a new conversation with what another app shared already in it, built of the
 * panel's own parts. What only the app itself has is not here: the microphone, more files, the step editor. What it does is in
 * ShareModel; dealing with the other app is in ShareViewController.
 */
struct SharePage: View {
    let share: ShareModel
    /// What was just begun goes on for a while, even if the other app leaves the screen.
    let hold: () -> Void
    /// Something would be lost: pulling the page down does not put it away.
    let guarded: (Bool) -> Void
    let close: () -> Void

    @State private var pick = FolderPick()
    @State private var memo = FolderMemo()
    @State private var choosing = false
    @State private var confirming: JSONValue?
    /// The height between the head and the foot, below zero until it is known, and the foot's own.
    @State private var room: CGFloat = -1
    @State private var footing: CGFloat = 70
    /// How tall the box of the words is, and one line of them.
    @State private var written: CGFloat = 0
    @ScaledMetric(relativeTo: .title3) private var oneLine: CGFloat = 25
    @FocusState private var typing: Bool
    @Environment(\.plainPaper) private var plain
    @Environment(\.verticalSizeClass) private var height

    /// A phone that lies down (NewChatSheet).
    private var low: Bool { height == .compact }
    private var workspace: WorkspaceModel { share.workspace }
    private var open: Bool { share.stage == .open }
    private var ready: Bool { workspace.key?.app == share.app && workspace.ready && workspace.pane == "new" }
    private var available: Bool { ready && open && !workspace.busy }
    /// Everything but the words rests while a question about the permission stands open. A field that is switched off lets go of the
    /// keyboard, and the place for the second tap would move away with it (NewChatSheet).
    private var resting: Bool { !open || confirming != nil }
    private var folders: [NewFolder] {
        let chosen = workspace.wish == nil ? workspace.saved["folder"].string() : ""
        return memo.list(workspace.newFolderRows, app: share.app, chosen: chosen) { share.turns(share.app) }
    }
    /// Words that were typed here are nowhere else. And with the keyboard up a pull is meant for the keyboard, not for the page.
    private var precious: Bool {
        share.stage == .sending || share.stage == .keeping
            || open && (typing || pick.shown || !share.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        page
            .background { NewPaper.color.ignoresSafeArea() }
            .onChange(of: workspace.key) { confirming = nil; pick.drop() }
            .onChange(of: workspace.newData) { recheckPermission() }
            .onChange(of: typing) { if typing { confirming = nil } }
            .onChange(of: precious, initial: true) { guarded(precious) }
            .onChange(of: share.said) { if let said = share.said { AccessibilityNotification.Announcement(said).post() } }
            .sensoryFeedback(trigger: share.stage) { (_: ShareModel.Stage, now: ShareModel.Stage) -> SensoryFeedback? in
                now == .sent || now == .kept ? .success : nil
            }
            .task(id: confirming) { await forget() }
            .task(id: share.stage) { await ended() }
    }

    /// What comes from the computer meanwhile takes a question back only together with the permission it is about.
    private func recheckPermission() {
        if let choice = confirming, !workspace.newOptions.permissionRows.contains(choice) { confirming = nil }
    }

    /// A permission that was only asked about does not stay half chosen.
    private func forget() async {
        guard confirming != nil else { return }
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        confirming = nil
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: crowded ? 0 : 6) {
            VStack(alignment: .leading, spacing: gap) {
                if share.barrier == nil {
                    NewSourceRow(apps: share.apps, app: share.app, catalog: share.catalog) { share.choose($0) }
                        .disabled(!ready || resting)
                }
                message.padding(.top, crowded ? 12 : 0)
                notices.disabled(resting).fixedSize(horizontal: false, vertical: true)
                // The free room lies between the words and what stands near the thumb, as in the app's panel. It gets what the others
                // leave, not an equal share.
                Color.clear.frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity).contentShape(Rectangle())
                    .onTapGesture { if workspace.ready { typing = true } }
                    .accessibilityHidden(true)
                    .layoutPriority(-1)
                if share.barrier == nil {
                    NewFolderPlace(workspace: workspace, folders: folders, ready: ready, pick: pick, open: askFolder)
                        .disabled(!available || resting)
                    NewModelControl(workspace: workspace, showing: $choosing, tight: tight).disabled(resting)
                        .padding(.top, NewPaper.squeeze(tight))
                }
            }
            .overlay { cancelSurface }
            if permits {
                NewPermissionControl(workspace: workspace, confirming: $confirming)
                    .disabled(!available)
                    .padding(.top, NewPaper.squeeze(tight))
            }
        }
        .padding(.horizontal, NewPaper.side)
        .padding(.vertical, 8)
    }

    private var permits: Bool { share.barrier == nil && ready && !(share.app == "claude" && workspace.newOptions.mode == "plan") }
    /// The rows under long words stand close together, as in the app's panel (NewChatSheet). The bar above takes some of the room here, so
    /// files and four lines are too much for an assistant without a permission, too.
    private var crowded: Bool {
        guard !low, share.barrier == nil, ready else { return false }
        let lines = NewPaper.lines(in: written, of: oneLine), files = !share.items.isEmpty
        return allows ? lines > (files ? 2.5 : 4.5) : files && lines > 3.5
    }
    /// It has a permission to choose.
    private var allows: Bool { permits && !workspace.newOptions.permissionRows.isEmpty }
    private var gap: CGFloat { crowded ? 0 : low ? 4 : 12 }
    private var tight: Bool { crowded && allows && !share.items.isEmpty && NewPaper.lines(in: written, of: oneLine) > 3.5 }

    private var page: some View {
        ScrollView {
            rows.frame(minHeight: max(0, room), alignment: .top)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit($0, $1) }
        // The foot hangs on the same height as the rows, so that both go with the keyboard as one. Left to the system it was at the bottom
        // at once every other time, or the rows were (12-30).
        .overlay(alignment: .top) {
            foot.overlay { cancelSurface }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footing = $0 }
                .padding(.top, max(0, room))
                .opacity(room < 0 ? 0 : 1)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            head.overlay { cancelSurface }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: footing).allowsHitTesting(false).accessibilityHidden(true)
        }
        .accessibilityHidden(pick.shown)
        .overlay {
            if pick.shown {
                // The bar above is higher than the edge of the app's panel.
                NewFolderCard(workspace: workspace, pick: pick, folders: folders, top: 158) { typing = true }
            }
        }
    }

    /// A keyboard that comes takes along what follows it here. One that goes does not, and what follows it needs a movement of its own.
    private func fit(_ old: CGFloat, _ new: CGFloat) {
        if old > 0, new > old + 40 {
            withAnimation(.smooth(duration: 0.3)) { room = new }
        } else {
            room = new
        }
    }

    /// The tick stands for a moment, then the other app has the screen again. Only what had to stay behind is left to be read first.
    private func ended() async {
        switch share.stage {
        case .sent: AccessibilityNotification.Announcement(Labels.pick("已发送", english: "Sent")).post()
        case .kept: AccessibilityNotification.Announcement(Labels.pick("已存到遥应", english: "Saved to Teleply")).post()
        case .unsure: return AccessibilityNotification.Announcement(line ?? "").post()
        default: return
        }
        guard share.said == nil else { return }
        do { try await Task.sleep(for: .milliseconds(share.stage == .sent ? 900 : 1200)) } catch { return }
        close()
    }

    @ViewBuilder private var cancelSurface: some View {
        if confirming != nil {
            Color.clear.contentShape(Rectangle()).onTapGesture { confirming = nil }
                .accessibilityHidden(true)
        }
    }

    // MARK: Above and below

    private var head: some View {
        HStack {
            GiltDisc(symbol: "xmark", label: L("关闭"), action: close)
                .accessibilityIdentifier("share.close")
            Spacer(minLength: 0)
            if share.barrier == nil {
                Button(action: keep) {
                    keeping(Color.primary)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background {
                            if plain {
                                Capsule().fill(Color(uiColor: .secondarySystemBackground))
                            } else {
                                Color.clear.glassEffect(.regular.interactive(), in: .capsule)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(!share.canKeep)
                .opacity(nothing ? 0.4 : 1)
                .accessibilityLabel(Text(verbatim: later))
                .accessibilityIdentifier("share.keep")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background { NewPaper.color.opacity(0.92).ignoresSafeArea(edges: .top) }
    }

    @ViewBuilder private var foot: some View {
        if share.barrier != nil {
            Button(action: keep) {
                keeping(Gilt.gold)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.black, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(!share.canKeep)
            .opacity(nothing ? 0.4 : 1)
            .accessibilityLabel(Text(verbatim: later))
            .accessibilityIdentifier("share.keep")
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        } else {
            let unsure = share.stage == .unsure
            NewFoot(workspace: workspace, available: available,
                    can: unsure || share.canSend && !pick.shown && confirming == nil,
                    sending: share.stage == .sending ? .busy : unsure || share.stage == .sent ? .done : .open,
                    send: unsure ? close : send)
                .disabled(confirming != nil)
        }
    }

    private var later: String { Labels.pick("存到遥应", english: "Save to Teleply") }
    /// None of the files came.
    private var nothing: Bool { open && !share.canKeep }

    /// The files wait in the app, for a conversation that is there already or for another time.
    private func keeping(_ color: Color) -> some View {
        Text(verbatim: later)
            .opacity(share.stage == .keeping || share.stage == .kept ? 0 : 1)
            .overlay {
                if share.stage == .keeping { ProgressView().tint(color) }
                if share.stage == .kept { Image(systemName: "checkmark") }
            }
            .foregroundStyle(color)
            // The movement of the finger's press took the words along: they faded away under the tick (12-30).
            .animation(nil, value: share.stage)
    }

    private func keep() {
        typing = false
        share.keep()
        hold()
    }

    private func send() {
        guard share.canSend else { return }
        // Nothing goes out before it is settled where to.
        guard workspace.wish == nil else { return askFolder() }
        typing = false
        share.send()
        hold()
    }

    private func askFolder() {
        guard available, !pick.shown else { return }
        pick.returns = typing
        typing = false
        confirming = nil
        pick.open(workspace.wish?.missing == true ? .ask : .list)
    }

    // MARK: The message

    private var message: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Without a sign-in there is no draft to write into, only files to keep.
            if share.barrier == nil || workspace.ready { field.disabled(!open) }
            if !share.items.isEmpty { tiles.disabled(resting) }
        }
        // As tall as it has to be. Taller, and with the keyboard up the last row would lie half under the button that sends; pressed
        // together, and the files would stand on the words (12-30).
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, NewPaper.indent)
    }

    private var words: Binding<String> { Binding(get: { share.words }, set: { share.write($0) }) }
    private var lines: ClosedRange<Int> { low ? 1...6 : share.items.isEmpty ? 2...6 : 2...5 }

    private var field: some View {
        TextField("", text: words, prompt: Text("想做什么？"), axis: .vertical)
            .font(.title3)
            .lineSpacing(6)
            .tint(Gilt.gold)
            .lineLimit(lines)
            .focused($typing)
            .disabled(!workspace.ready)
            .accessibilityLabel(Text("首条消息"))
            .accessibilityIdentifier("share.words")
            .frame(maxWidth: .infinity, minHeight: share.items.isEmpty ? 92 : 0, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { written = $0 }
            .background { Color.clear.contentShape(Rectangle()).onTapGesture { typing = true } }
    }

    private var tiles: some View {
        ScrollViewReader { row in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(share.items) { tile($0) }
                }
                .padding(.horizontal, NewPaper.side)
                .padding(.top, 4)
            }
            .scrollIndicators(.hidden)
            // It begins where the other controls do and goes out under the page's edge (AttachmentTiles).
            .padding(.horizontal, -NewPaper.side - NewPaper.indent)
            // What does not come along may lie beyond the edge.
            .onChange(of: failing) { _, next in
                if let next { withAnimation(Gilt.motion) { row.scrollTo(next, anchor: .center) } }
            }
        }
    }

    private var failing: Int? { share.items.first { $0.problem != nil }?.id }

    private func tile(_ item: ShareModel.Item) -> some View {
        let state = share.state(item)
        let rising = state == .going && share.barrier == nil && (open || share.stage == .sending)
        return AttachmentTile(symbol: "doc", name: item.name, status: item.problem ?? (rising ? L("上传中") : nil), failed: state == .failed,
                              removeLabel: LF("移除附件 %@", item.name), markName: item.name, preview: share.preview(item)) {
            share.remove(item.id)
        }
        .accessibilityIdentifier("share.item.\(item.id)")
    }

    @ViewBuilder private var notices: some View {
        NewDraftNotices(workspace: workspace, error: share.said ?? (ready ? workspace.error : nil), ready: ready && share.barrier == nil)
        if let line {
            Text(verbatim: line).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("share.line")
        }
    }

    /// Why nothing goes out from here, or what became of it.
    private var line: String? {
        switch share.barrier {
        case .unknown: return Labels.pick("打开一次遥应，以后就能在这里直接发", english: "Open Teleply once, and you can send from here.")
        case .signedOut: return Labels.pick("在遥应里登录后，就能在这里直接发", english: "Sign in to Teleply, and you can send from here.")
        case nil:
            guard share.stage == .unsure else { return nil }
            return Labels.pick("没等到电脑回话，打开遥应看看", english: "The computer has not answered yet. Look in Teleply.")
        }
    }
}
