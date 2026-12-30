import SwiftUI
import TeleplyModel
import TeleplyState

/// The input area (spec 4.3, 8.1; Android InputArea), top to bottom: what waits or runs, the queue tray, what never reached the
/// computer, then the input card. It has no background of its own: messages slide away behind the card (the page puts it in a
/// bottom safe-area bar). Where the computer keeps a record of the conversation (遥应二代), what waits, what runs and what was
/// not read yet come from that (DeskAbove).
struct InputArea: View {
    let model: AppModel
    /// The end of the conversation is on the screen, and with it a waiting card.
    var seen = false
    var typing: Binding<Bool> = .constant(true)
    @Environment(AttachmentSession.self) private var attachments
    @State private var voice = VoiceInput()
    @State private var folded = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(PageConfirmation.self) private var confirmation
    @State private var keys = false
    /// A draft can stay open for reading while the keyboard is down. Let the bar give it back that way.
    @State private var quiet = false
    @Environment(\.newLook) private var newLook
    @Environment(\.homeBeside) private var homeBeside
    @Environment(HoldStage.self) private var stage: HoldStage?
    /// The question bar's tap: to the first card in the timeline.
    var onAsk: () -> Void = {}

    var body: some View {
        let chat = model.conversation
        let rec = model.desk.record(of: chat.key)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // Words the computer keeps until the assistant takes them are not a send that failed: they stand in [DeskAbove].
        let lost = unsent(chat.submissions, now: now).filter { !keptThere($0, rec, now: now) }
        content(chat, rec, lost)
            .onChange(of: chat.key) { old, next in
                folded = false
                if !model.grew(from: old, to: next) { quiet = false }
            }
            .onChange(of: chat.focus) { quiet = false; typing.wrappedValue = true }
            .onChange(of: rec?.cards.first?.id) { folded = false }
            .onChange(of: voice.active) { stage?.dictating = voice.active }
            .onDisappear { stage?.dictating = false }
    }

    @ViewBuilder
    private func content(_ chat: ChatModel, _ rec: DeskRecord?, _ lost: [Submission]) -> some View {
        if newLook, let stage {
            VStack(spacing: 8) {
                if let rec, let receipt = model.desk.receipts[rec.key] {
                    PermissionNotice(model: model, receipt: receipt)
                }
                Group {
                    if let rec {
                        DeskAbove(model: model, rec: rec, seen: seen, onAsk: onAsk)
                    } else {
                        if !seen { AskBar(model: model, onAsk: onAsk) }
                        QueueTray(model: model)
                        SteerWaitBar(model: model)
                    }
                    ForEach(lost.prefix(2)) { UnsentBar(model: model, record: $0) }
                }
                .padding(.horizontal, Look.side)
                let show = rec?.cards.isEmpty == false && !folded && !typing.wrappedValue
                    && !voice.active && !voice.pending && !attachments.busy && !stage.busy
                    && !pageBarSpeaks(model, stage, beside: homeBeside)
                if let rec, !rec.cards.isEmpty {
                    if !show {
                        Button {
                            confirmation.clear()
                            folded = false
                            typing.wrappedValue = false
                        } label: {
                            Label(DeskWords.bar(rec, Labels.sourceName(rec.app, catalog: model.catalog)), systemImage: "questionmark")
                                .lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44)
                        }
                        .disabled(voice.active || voice.pending || attachments.busy)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    AnswerDock(model: model, rec: rec) { folded = true; confirmation.clear() }
                        .frame(height: show ? nil : 0)
                        .clipped()
                        .allowsHitTesting(show)
                        .accessibilityHidden(!show)
                }
                if !show { pageInput(chat, stage) }
            }
            .frame(maxWidth: 820)
            .animation(still ? nil : Gilt.motion, value: chat.submissions.first?.label)
        } else {
            VStack(spacing: 8) {
                if let rec {
                    DeskAbove(model: model, rec: rec, seen: seen, onAsk: onAsk)
                } else {
                    // Its card is on the screen: said there, and not a second time here.
                    if !seen { AskBar(model: model, onAsk: onAsk) }
                    QueueTray(model: model)
                    // 11-27 (design §4.2): what an interjection the computer took is waiting for, and the button that ends just
                    // the command so it goes in as soon as it stops (§4.3).
                    SteerWaitBar(model: model)
                }
                // Where any other message stands is said under its own bubble (SentBubble).
                ForEach(lost.prefix(2)) { UnsentBar(model: model, record: $0) }
                ComposerCard(model: model, voice: voice)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 820)
            .animation(still ? nil : Gilt.motion, value: chat.submissions.first?.label)
        }
    }

    private func pageInput(_ chat: ChatModel, _ stage: HoldStage) -> some View {
        let app: String = chat.key?.app ?? model.app
        let speaks: Bool = pageBarSpeaks(model, stage, beside: homeBeside)
        let saved: JSONValue = model.workspace.saved
        // Reopening a draft must reveal its files even when there is no text and no keyboard.
        let attached = model.workspace.key == chat.key && model.workspace.ready &&
            (model.workspace.importingAttachments || !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty)
        // The page of a first message has the bar from the beginning: nothing changes its height when the computer has made the conversation.
        let card: Bool = ((typing.wrappedValue || attached) && (!speaks || voice.active)) || !model.offersSend(app)
        let files = PageAttachments(key: model.workspace.key, ready: model.workspace.ready,
                                    uploads: saved["uploads"].array.count, references: saved["references"].array.count)
        return ZStack(alignment: .bottom) {
            if card {
                ComposerCard(model: model, voice: voice, focus: typing.wrappedValue && !quiet,
                             rested: { typing.wrappedValue = false }, keys: { up in
                                 keys = up
                                 // Said before the page becomes its conversation: afterwards the box would be another one, and the
                                 // keyboard gone.
                                 if up, isNewPage(model.chat?.id) { typing.wrappedValue = true }
                             })
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            } else {
                PageBar(model: model, voice: voice, typing: typing, picking: attachments.busy) {
                    AttachButton(model: model, app: app, enabled: model.workspace.ready && !isNewPage(model.chat?.id), onBlack: true)
                }
                .transition(.opacity)
            }
        }
        .animation(still ? nil : Gilt.motion, value: card)
        .onChange(of: files) { old, next in
            // Restoring another conversation's saved attachments is not a tap on the plus.
            if old.key == next.key, next.key == chat.key, old.ready, next.ready, !voice.active,
               next.uploads > old.uploads || next.references > old.references {
                typing.wrappedValue = true
            }
        }
        .onChange(of: speaks) { _, now in
            if now { quiet = typing.wrappedValue && !keys }
        }
        .onChange(of: typing.wrappedValue) { _, now in
            if !now { quiet = false }
        }
    }

    private nonisolated struct PageAttachments: Equatable {
        let key: ChatKey?
        let ready: Bool
        let uploads: Int
        let references: Int
    }
}

/// A message that never reached the assistant (web: 没发出去 ›; Android UnsentBar): which one, by its first words, why, and what
/// can be done. Turned away by the computer (未接收): Claude's box there holding other text offers to send again replacing exactly
/// that text. Never got there (电脑没收到): 重发 under its own request id, which the computer de-duplicates. 恢复草稿 puts it back
/// in the box; 移除 takes the record away. Nothing is sent again by itself.
private struct UnsentBar: View {
    let model: AppModel
    let record: Submission

    var body: some View {
        let chat = model.conversation, missing = record.label == missingLabel
        let notes = (try? JSONValue.parse(Data(record.body.utf8))) ?? [:]
        let box = missing ? "" : notes[SendNote.desktopDraft].string()
        let imageModel: JSONValue? = !missing && notes[SendNote.sendCode].string() == "image_unsupported"
            ? notes[SendNote.imageModels].array.first : nil
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: unsentWords(record))
                .noteFont()
                .foregroundStyle(Palette.stopInk)
                .lineLimit(4)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) { actions(chat: chat, missing: missing, box: box, imageModel: imageModel) }
                VStack(alignment: .leading, spacing: 0) { actions(chat: chat, missing: missing, box: box, imageModel: imageModel) }
            }
            // The button stays visible when the box has words; this says why it cannot be used (11-26).
            if !chat.draft.isEmpty {
                Text("输入框里有字，先清空才能恢复")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .padding(.leading, 2)
                    .padding(.bottom, 4)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.stopFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func actions(chat: ChatModel, missing: Bool, box: String, imageModel: JSONValue?) -> some View {
        if let imageModel {
            Button(LF("换成 %@ 再发", imageModel["name"].string())) {
                chat.resendWithModel(record, provider: imageModel["provider"].string(), model: imageModel["model"].string())
            }
            .buttonStyle(PillStyle(kind: .text, minHeight: 36))
            .disabled(chat.submitting || !chat.control.available)
        }
        if !box.isEmpty {
            let shown = box.count > 8 ? String(box.prefix(8)) + "…" : box
            Button("换掉电脑上的「\(shown)」再发") { chat.resendReplacing(record) }
                .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                .disabled(chat.submitting || !chat.control.available)
                .accessibilityLabel(Text("换掉电脑上 Claude 输入框里的「\(box)」，再发这条消息"))
        }
        if missing {
            // The same request id and the same request body go again; the computer de-duplicates by both.
            Button("重发") { chat.resend(record) }
                .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                .disabled(chat.control.sendDisabled || chat.submitting || !(chat.control.available || sendsWhileAway(record.app)))
                .accessibilityLabel(Text("用原来的请求编号重发这条消息"))
        }
        Button("恢复草稿") { chat.restoreAndRemove(record) }
            .buttonStyle(PillStyle(kind: .text, minHeight: 36))
            .disabled(chat.submitting || !chat.draft.isEmpty)
        Button("移除") { chat.dismiss(record) }
            .buttonStyle(PillStyle(kind: .text, minHeight: 36))
            .accessibilityLabel(Text("移除这条没发出去的记录"))
    }
}

/// Queued messages right above the card (spec 4.3 队列条): each can be handed to the running turn now (立即补充) or
/// withdrawn (⋯). Claude's come from its desktop with tokens; 撤回 is not offered there.
private struct QueueTray: View {
    let model: AppModel

    private struct Row: Identifiable {
        let id: String
        let text: String
        let token: String
    }

    var body: some View {
        let chat = model.conversation
        let app = chat.key?.app ?? model.app
        let rows = app == "claude"
            ? chat.control.raw["queued"].array.map { Row(id: $0["id"].string(), text: $0["text"].string(), token: $0["token"].string()) }
            : chat.control.queued.map { Row(id: $0.id, text: $0.text, token: "") }
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        Image(systemName: "clock")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .accessibilityHidden(true)
                        Text(row.text)
                            .smallBodyFont()
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                        if app != "claude" || !row.token.isEmpty {
                            Button("立即补充") {
                                if app == "claude" {
                                    model.workspace.action("claude/choose", ["token": .string(row.token)])
                                } else {
                                    chat.promote(row.id)
                                }
                            }
                            .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                            .disabled(!chat.control.running || chat.submitting || model.workspace.busy)
                            .accessibilityLabel(Text("立即补充：\(row.text)"))
                        }
                        if app != "claude" {
                            Menu {
                                Button("撤回这条", systemImage: "arrow.uturn.backward", role: .destructive) { chat.cancel(row.id) }
                                    .disabled(!chat.control.queueAvailable || chat.submitting)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(Palette.muted)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text("这条排队消息的更多操作"))
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 4)
                }
            }
            .padding(.vertical, 4)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

/// 11-27 (design §4.2, §4.3): while an interjection the computer took (已接收, `intent: steer`) still waits for the step
/// the source is on, a grey line over the input says what it waits for — 等 Codex 做完这一步再插进去 · 已等 N 秒 — with N the
/// phone's own seconds from the computer's answer. When that step is a command the store may end (`command.can_kill` and
/// `kill_command`, handoff 11-27 §6.3), the same row offers 结束这条命令，马上插话, which asks first. The line goes when the
/// send is delivered or taken off the list, and the button goes once nothing runs.
private struct SteerWaitBar: View {
    let model: AppModel
    @State private var confirming = false
    /// A fixed origin, so the seconds tick without restarting the schedule at each redraw.
    private static let start = Date(timeIntervalSince1970: 0)

    var body: some View {
        let chat = model.conversation
        let app = chat.key?.app ?? model.app
        let name = Labels.sourceName(app, catalog: model.catalog)
        // The note of a tap stays a few seconds even when the line it belonged to is already gone (the words may go in
        // the moment the command stops).
        if chat.steerWait != nil || chat.killNote != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let waiting = chat.steerWait {
                    HStack(spacing: 4) {
                        TimelineView(.periodic(from: Self.start, by: 1)) { _ in
                            Text(LF("等 %@ 做完这一步再插进去 · 已等 %lld 秒", name,
                                    max(0, chat.steerWaitSeconds(waiting))))
                                .noteFont()
                                .foregroundStyle(Palette.muted)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if chat.control.canKillCommand {
                            Button("结束这条命令，马上插话") { confirming = true }
                                .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                                .disabled(chat.killing)
                        }
                    }
                }
                if let note = chat.killNote {
                    Text(L(note))
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .lineLimit(3)
                        .padding(.leading, 2)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .contain)
            .alert("结束这条命令？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("结束命令", role: .destructive) { chat.killCommand() }
            } message: {
                Text(LF("%@ 正在跑的这条命令会被结束，它的结果作废；你的话会马上交给 %@。", name, name))
            }
        }
    }
}

/// The editor uses the same system glass as the resting field. Keep the legacy surface on older servers.
private struct ComposerGround: ViewModifier {
    @Environment(\.newLook) private var newLook
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        if newLook {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background { shape.fill(Palette.sheet).shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.1), radius: 14, y: 4) }
                .overlay { shape.strokeBorder(scheme == .dark ? Palette.controlBorder : Palette.line, lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

/// The input card (spec 4.3): opaque, 26 pt corners (ComposerGround). The status line on top, the text,
/// then the model and mode chips and send. ⌘↩ sends from a hardware keyboard; Return makes a new line. While
/// the source runs, send queues (发送并排队, B05).
struct ComposerCard: View {
    let model: AppModel
    let voice: VoiceInput
    var focus = false
    @Environment(\.newLook) private var newLook
    var rested: (() -> Void)? = nil
    var keys: ((Bool) -> Void)? = nil
    @Environment(\.phoneScheme) private var phoneScheme
    @Environment(AttachmentSession.self) private var attachments: AttachmentSession?
    @State private var restTask: Task<Void, Never>?
    @State private var text = ""
    /// Where the cursor is, so voice's words go there.
    @State private var selection: TextSelection?
    @State private var confirming: JSONValue?
    @State private var actionsShown = false
    @State private var confirmingCompactKey: ChatKey?
    @State private var compactFromBox = false
    @State private var goalSheetKey: ChatKey?
    /// The words a / or $ list row put in the box: the list stays away until they change.
    @State private var picked: String?
    @FocusState private var focused: Bool
    /// The card's width: under 370 pt the chips use 11 pt (web .composer-chip).
    @State private var width: CGFloat = 400
    @Environment(\.dynamicTypeSize) private var typeSize

    private var editorContent: some View {
        let chat = model.conversation
        let rec = model.desk.record(of: chat.key)
        let saved = model.workspace.saved
        let app = chat.key?.app ?? model.app
        // 11-27 (design §4.1): while the source runs, a tap sends an interjection (插话) when the assistant takes one; a
        // hold on the key may queue instead when it takes both. Off a running turn both are false and the key is as it
        // always was. The three keep exactly the buttons they had; only a new assistant goes by what it can do now.
        let key = chat.sendKey
        let words = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let extras = !saved["uploads"].array.isEmpty || !saved["references"].array.isEmpty
        // Claude's message goes while the computer shows another conversation: the computer opens it (web sendConv). A computer
        // with a record of the conversation takes words at any time.
        let reachable = model.offersSend(app) && (chat.control.available || rec != nil || sendsWhileAway(app))
        let filesReady = model.workspace.ready && model.workspace.key == chat.key && !model.workspace.importingAttachments
            && saved["uploads"].array.allSatisfy { $0["status"].string() == "ready" }
        // Words can be written while the page is on its way; they go once it is there.
        let canSend = filesReady && attachments?.busy != true && chat.ready && reachable && !chat.submitting
            && !model.pageOpening && (!words.isEmpty || extras) && words.count <= 20_000
        // A new conversation's page: words only, sent once the conversation exists; no files or chips yet.
        let newPage = isNewPage(chat.key?.chat)
        let codexPlanHint = !newPage && app == "codex" && chat.hint.isEmpty && model.codexMobileActions.activeMode == .plan
        let prompt = newPage ? L("可以先写下一条，创建完成后发送")
            : codexPlanHint ? CodexActionCopy.planInputHint()
            : chat.hint.isEmpty ? L("输入消息…") : L(chat.hint)
        let trigger = listAsked(newPage: newPage)
        return VStack(alignment: .leading, spacing: 0) {
            StatusLine(model: model, voice: voice)
            if !newPage, app == "codex", !voice.active, model.codexMobileActions.supportsGoal,
               let goal = model.codexMobileActions.goal {
                Button { actionsShown = true } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "target").foregroundStyle(Palette.accent)
                        Text(verbatim: goal.objective).lineLimit(1).foregroundStyle(Palette.ink)
                        Spacer(minLength: 0)
                        Text(verbatim: CodexActionCopy.goalStatusLabel(goal.status))
                            .foregroundStyle(Palette.muted).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.up").foregroundStyle(Palette.muted)
                    }
                    .captionFont(.medium).padding(.horizontal, 10)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            // While recording, the card shows what is heard in place of the box (web: the box becomes the recorder).
            if voice.active {
                VoiceLive(voice: voice)
            } else {
                if !newPage { AttachmentTiles(workspace: model.workspace, saved: saved, control: chat.control.raw) }
                if let trigger {
                    SuggestionList(model: model, trigger: trigger) { pick($0, trigger) }
                }
                TextField("", text: $text, selection: $selection, prompt: Text(verbatim: prompt).foregroundStyle(Palette.muted), axis: .vertical)
                    .bodyFont()
                    .foregroundStyle(Palette.ink)
                    .tint(newLook ? Gilt.gold : Palette.accent)
                    .lineLimit(1...8)
                    .focused($focused)
                    .disabled(!chat.ready)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .accessibilityLabel(Text("输入消息"))
            }
            // The microphone keeps its place in this row whatever the rest shows: a hold starts on it, and a view that
            // left would take the gesture with it (the recording would never end).
            HStack(alignment: .bottom, spacing: 4) {
                Group {
                    if voice.active {
                        VoiceBar(voice: voice)
                    } else if newPage {
                        // A new conversation's page: words only, sent once the conversation exists.
                        Spacer(minLength: 0)
                    } else {
                        HStack(spacing: 4) {
                            // The page bar is replaced while typing. Keep stop beside the attachment menu.
                            if newLook, let rec { TurnDisc(model: model, rec: rec, size: 44) }
                            controls
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MicButton(model: model, voice: voice, cursor: cursor)
                    .guideTip(.microphone)
                if !voice.active {
                    sendButton(tapQueues: key.tapQueues && !newPage, steers: key.steers && !newPage,
                               queues: key.queues && !newPage, enabled: canSend && !newPage)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .modifier(ComposerGround())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .sensoryFeedback(.impact(weight: .light), trigger: chat.acknowledged)
        .onChange(of: trigger) { _, next in model.workspace.suggest(next) }
        .onChange(of: text) {
            if text != chat.draft { chat.edit(text) }
            // Somebody writes: what takes long on the computer is made ready meanwhile (at most every 45 s).
            if let rec, !text.isEmpty { model.desk.warm(rec.key) }
        }
        .onChange(of: chat.draftReset, initial: true) { if text != chat.draft { text = chat.draft; selection = TextSelection(insertionPoint: text.endIndex) } }
        .onChange(of: chat.key) {
            // The words of a page that became its conversation stand there already: the cursor stays where it is.
            if text != chat.draft {
                text = chat.draft
                selection = TextSelection(insertionPoint: text.endIndex)
            }
            actionsShown = false
            confirmingCompactKey = nil
            compactFromBox = false
            goalSheetKey = nil
        }
    }

    private var editorWithFocus: some View {
        let chat = model.conversation
        return editorContent
        .onChange(of: chat.ready, initial: true) {
            Stalls.tell("box: ready \(chat.ready), wants the keyboard \(focus)")
            if focus, chat.ready { focused = true }
        }
        .onChange(of: focused) {
            #if DEBUG
            Stalls.note("BOX \(Date().timeIntervalSince1970) \(focused ? "has" : "lost") the keyboard")
            #endif
            scheduleRest()
            keys?(focused)
        }
        .onChange(of: focus) { _, now in
            if now, chat.ready { focused = true }
        }
        .onChange(of: attachments?.busy) { scheduleRest() }
        .onChange(of: model.workspace.picker == nil) { scheduleRest() }
        .onChange(of: voice.active || voice.pending || voice.pill != nil) { scheduleRest() }
        .onDisappear { Stalls.tell("box: went"); restTask?.cancel() }
        .onChange(of: chat.focus) { focused = true }
        // A file or 本轮差异 goes over the page: the keyboard goes first, or it comes back over the card on return
        // (0.4.0 screenshots: the card stayed under the keyboard).
        .onChange(of: model.workspace.pane) { _, pane in
            if pane == "file" || pane == "diff" { focused = false }
        }
    }

    var body: some View {
        editorWithFocus
        .alert(confirmTitle, isPresented: confirmShown, presenting: confirming) { option in
            Button("取消", role: .cancel) {}
            Button("确认选择此权限") {
                model.workspace.action("deepseek/permission", ["preset": .string(option["value"].string()), "confirmed": true])
            }
        } message: { option in
            Text(option["description"].string())
        }
        .alert(CodexActionCopy.compactConfirmTitle(), isPresented: compactConfirmShown, presenting: confirmingCompactKey) { targetKey in
            Button(role: .cancel) {
                compactFromBox = false
            } label: {
                Text(verbatim: CodexActionCopy.cancel())
            }
            Button {
                let clearTypedCompact = compactFromBox && text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/compact"
                compactFromBox = false
                guard model.conversation.key == targetKey else { return }
                if clearTypedCompact {
                    text = ""
                    model.conversation.edit("")
                }
                model.conversation.runCommand("/compact", for: targetKey)
            } label: {
                Text(verbatim: CodexActionCopy.compactConfirmButton())
            }
        } message: { _ in
            let runtime = runtimeOf(app: "codex", control: model.conversation.control.raw, page: model.runtime)
            Text(verbatim: CodexActionCopy.compactConfirmMessage(percent: contextPercent(runtime)))
        }
        .sheet(isPresented: goalSheetShown) {
            if let targetKey = goalSheetKey {
                CodexGoalSheet(model: model, targetKey: targetKey)
                    .phoneLook(phoneScheme)
            }
        }
    }

    /// A brief loss of focus while a menu opens should leave the text field in place.
    private func scheduleRest() {
        guard let rested else { return }
        restTask?.cancel()
        guard !focused else { return }
        let key: ChatKey? = model.conversation.key
        restTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, model.conversation.key == key, !focused, attachments?.busy != true,
                  !voice.active, !voice.pending, voice.pill == nil,
                  text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  model.conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  confirming == nil, !actionsShown, confirmingCompactKey == nil, goalSheetKey == nil,
                  model.workspace.picker == nil else { return }
            let saved: JSONValue = model.workspace.saved
            guard saved["uploads"].array.isEmpty, saved["references"].array.isEmpty else { return }
            #if DEBUG
            Stalls.note("BOX \(Date().timeIntervalSince1970) folds")
            #endif
            rested()
        }
    }

    /// ＋ and the chips, left of the microphone and send. Chips that do not fit slide sideways in their row
    /// (Android); at the largest text sizes they take their own line above ＋. Send keeps its size.
    private var controls: some View {
        let app = model.conversation.key?.app ?? model.app
        let showsAttach = model.offersAttachments(app)
        let row = ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) { chips }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    row
                    if showsAttach { AttachButton(model: model, app: app, enabled: model.workspace.ready).guideTip(.picture) }
                }
            } else {
                HStack(spacing: 4) {
                    if showsAttach { AttachButton(model: model, app: app, enabled: model.workspace.ready).guideTip(.picture) }
                    row
                }
            }
        }
    }

    /// 0.6.6 (user 10-31): / at the start of the box lists the source's commands, $ at a word's start its skills
    /// (DeepSeek takes none). Only at a plain cursor, and not again for the words a row just put there.
    private func listAsked(newPage: Bool) -> ComposerTrigger? {
        let chat = model.conversation
        guard focused, chat.ready, !newPage, !voice.active, text != picked else { return nil }
        let spot = cursor()
        guard spot.0 == spot.1, let found = composerTrigger(text, cursor: spot.1) else { return nil }
        let app = chat.key?.app ?? model.app
        // What the three always offered: `/` to all, `$` to all but DeepSeek. A new assistant asks its manifest.
        if found.kind == .command, !model.allowsCommands(app) { return nil }
        if found.kind == .skill, !model.allowsSkills(app) { return nil }
        return found
    }

    /// A row of the / or $ list (0.6.6): the command goes into the box with the cursor after it; a skill goes with the
    /// message as 引用技能 adds it, and the typed $word leaves the box.
    private func pick(_ row: JSONValue, _ trigger: ComposerTrigger) {
        let next = trigger.kind == .command ? pickCommand(text, trigger, command: row) : dropTrigger(text, trigger)
        if trigger.kind == .skill { model.workspace.addReference(row) }
        text = next.text
        picked = next.text
        selection = TextSelection(insertionPoint: next.text.index(next.text.startIndex, offsetBy: min(next.cursor, next.text.count)))
    }

    /// The cursor or selection in the box, in characters; the end of the draft when it cannot be told.
    private func cursor() -> (Int, Int) {
        let draft = text
        guard let selection, case .selection(let range) = selection.indices,
              let lower = String.Index(range.lowerBound, within: draft), let upper = String.Index(range.upperBound, within: draft),
              lower <= upper, upper <= draft.endIndex else { return (draft.count, draft.count) }
        return (draft.distance(from: draft.startIndex, to: lower), draft.distance(from: draft.startIndex, to: upper))
    }

    private var chips: some View {
        let app = model.conversation.key?.app ?? model.app
        let raw = model.conversation.control.raw
        let labels = chipLabels(app: app, raw: raw, saved: model.workspace.saved)
        let narrow = width + 24 < 370
        let rec = model.desk.record(of: model.conversation.key)
        let modeName = app == "deepseek" ? L("权限") : L("模式")
        let generic = model.isGeneric(app)
        return Group {
            if let rec, rec.pick("model") != nil {
                DeskChips(model: model, rec: rec, narrow: narrow, owner: model.desk.bindingID)
                    .id(model.conversation.key)
                // 计划, ∞, 目标 and 压缩 go the way they always went.
                if app == "codex", !chipAway(app: app, raw: raw) { codexControls(narrow: narrow) }
            } else if chipAway(app: app, raw: raw) && model.offersOpenOnComputer(app) {
                // Not open on the computer: the chip opens it there; its menus would act on another conversation
                // (web codex-ui.js, claude-ui.js "away").
                Button { model.workspace.openOnComputer() } label: {
                    ChipLabel(text: "电脑上打开", narrow: narrow)
                }
                .buttonStyle(.plain)
                .disabled(model.workspace.busy)
                .accessibilityLabel(Text("电脑上打开这个对话"))
            } else if !generic {
                modelChip(labels: labels, narrow: narrow)
                if app == "codex" {
                    if model.offersMode(app) || model.codexMobileActions.hasAnyAction || raw["capabilities_now"]["slash_commands"].bool() {
                        codexControls(narrow: narrow)
                    }
                } else if model.offersMode(app) {
                    modeChip(labels: labels, narrow: narrow, modeName: modeName)
                }
            } else if let key = model.workspace.key, key == model.conversation.key {
                AgentChoiceMenus(workspace: model.workspace, settings: model.catalog.caps(app).settings, narrow: narrow)
                    .id(key)
            }
        }
    }

    private func modelChip(labels: (model: String, mode: String, plan: Bool), narrow: Bool) -> some View {
        Menu {
            ModelMenu(model: model)
        } label: {
            ChipLabel(text: labels.model, narrow: narrow)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The system turns a menu that opens upward around; the models stay first (spec 4.3).
        .menuOrder(.fixed)
        .accessibilityLabel(Text("模型：\(labels.model)"))
    }

    private func modeChip(labels: (model: String, mode: String, plan: Bool), narrow: Bool, modeName: String) -> some View {
        Menu {
            ModeMenu(model: model) { confirming = $0 }
        } label: {
            ChipLabel(text: labels.mode, selected: labels.plan, narrow: narrow)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The system turns a menu that opens upward around; the models stay first (spec 4.3).
        .menuOrder(.fixed)
        .accessibilityLabel(Text("\(modeName)：\(labels.mode)"))
        .accessibilityValue(Text(L(labels.plan ? "计划模式" : "")))
    }

    @ViewBuilder
    private func codexControls(narrow: Bool) -> some View {
        let chat = model.conversation
        let actions = model.codexMobileActions
        let raw = chat.control.raw
        let current = raw["settings"]
        let chosen = model.workspace.saved["settings"].isObject ? model.workspace.saved["settings"] : current
        let modelRow = codexModelRow(id: actions.modelID, catalog: raw["catalog"])
        let compacting = chat.control.compacting || chat.compactStatus.isActive

        if actions.activeMode == .plan {
            Button {
                let next = codexSettingsSelectingPlan(false, from: chosen, model: modelRow)
                chat.dismissCommandNotice()
                model.workspace.selectSettings(next, expected: current, notice: CodexActionCopy.planCancelledNotice())
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: CodexActionCopy.planTitle())
                        .scaledFont(narrow ? 11 : 12, .medium, relativeTo: .caption)
                        .lineLimit(1)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(Palette.selectedInk)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(Palette.selectedFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.workspace.busy || !chat.control.available)
            .accessibilityLabel(Text(verbatim: CodexActionCopy.cancelPlanAccessibility()))
        } else if actions.activeMode == .managed {
            Button {
                let next = codexSettingsSelectingManaged(false, from: chosen, model: modelRow)
                chat.dismissCommandNotice()
                model.workspace.selectSettings(next, expected: current, notice: CodexActionCopy.managedCancelledNotice())
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: CodexActionCopy.managedPill())
                        .scaledFont(narrow ? 11 : 12, .medium, relativeTo: .caption)
                        .lineLimit(1)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(Palette.selectedInk)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(Palette.selectedFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.workspace.busy || !chat.control.available)
            .accessibilityLabel(Text(verbatim: CodexActionCopy.cancelManagedAccessibility()))
        }

        let highlighted = actions.activeMode != .default || actions.goal != nil || compacting || actions.turnManaged
        Button {
            if !actions.hasMobileActions { model.workspace.ensureComposerCommands() }
            actionsShown = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: compacting ? "arrow.2.circlepath" : "gearshape")
                    .font(.system(size: narrow ? 14 : 15, weight: .medium))
                    .foregroundStyle(highlighted ? Palette.selectedInk : Palette.muted)
                    .frame(width: 34, height: 32)
                    .background(highlighted ? Palette.selectedFill : .clear, in: Capsule())
                    .contentShape(Capsule())
                if actions.goal != nil && !compacting {
                    Circle()
                        .fill(actions.goal?.isPaused == true ? Palette.warning : Palette.accent)
                        .frame(width: 6, height: 6)
                        .offset(x: -5, y: 5)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(model.workspace.busy || !chat.control.available)
        .accessibilityLabel(Text(verbatim: CodexActionCopy.gearAccessibility()))
        .popover(isPresented: $actionsShown) {
            CodexActionsPanel(
                model: model,
                onRequestCompact: { targetKey in
                    compactFromBox = false
                    confirmingCompactKey = targetKey
                },
                onRequestGoalInput: { targetKey in
                    goalSheetKey = targetKey
                }
            )
            .phoneLook(phoneScheme)
            .presentationCompactAdaptation(typeSize.isAccessibilitySize ? PresentationAdaptation.sheet : .popover)
        }
    }

    private func triggerSend(queue: Bool) {
        guard attachments?.busy != true else { return }
        let chat = model.conversation
        let app = chat.key?.app ?? model.app
        if app == "codex", !queue {
            let raw = chat.control.raw
            let current = raw["settings"]
            let chosen = model.workspace.saved["settings"].isObject ? model.workspace.saved["settings"] : current
            let actions = model.codexMobileActions
            let modelRow = codexModelRow(id: actions.modelID, catalog: raw["catalog"])
            if let slash = codexSlashCommand(chat.draft, actions: actions, running: model.desk.record(of: chat.key)?.works ?? chat.control.running,
                                             compacting: chat.control.compacting, chosen: chosen, model: modelRow) {
                switch slash {
                case .selectSettings(let settings, let notice, let hint):
                    chat.dismissCommandNotice()
                    model.workspace.selectSettings(settings, expected: current, notice: notice)
                    text = ""
                    chat.edit("")
                    chat.focusInput(hint: hint)
                    return
                case .runCommand(let cmd):
                    if cmd == "/compact" {
                        compactFromBox = true
                        confirmingCompactKey = chat.key
                    } else {
                        text = ""
                        chat.edit("")
                        chat.runCommand(cmd, for: chat.key)
                    }
                    return
                case .refuse(let reason):
                    chat.error = reason
                    return
                }
            }
        }
        model.conversation.send(queue: queue)
    }

    /// 11-27 (design §4.1, S1): a tap sends an interjection while the source runs, unless the assistant only queues; a
    /// hold on the key offers 排队到这一轮结束后再发 only when it takes both (SendKeyModes). Off a running turn the label
    /// and the menu are exactly what they always were.
    @ViewBuilder
    private func sendButton(tapQueues: Bool, steers: Bool, queues: Bool, enabled: Bool) -> some View {
        let target = model.conversation.key
        let turn = model.desk.record(of: target)?.turn
        let button = Button {
            if enabled, target == model.conversation.key { triggerSend(queue: tapQueues) }
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(enabled && !model.conversation.submitting ? Gilt.gold : Palette.muted)
                .opacity(model.conversation.submitting ? 0.5 : 1)
                .frame(width: 40, height: 40)
                .background(enabled && !model.conversation.submitting ? Color.black : Palette.controlFill, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.88))
        .disabled(!enabled)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(Text(L(steers ? "发送（插话）" : tapQueues ? "发送并排队" : "发送")))
        .accessibilityHint(Text(L(steers && queues ? "按住可排队" : "")))
        .accessibilityValue(Text(L(model.conversation.submitting ? "提交中" : "")))
        if steers && queues {
            button.contextMenu {
                Button("排队到这一轮结束后再发") {
                    guard enabled, target == model.conversation.key, model.conversation.sendKey.holdQueues,
                          turn == model.desk.record(of: target)?.turn else { return }
                    triggerSend(queue: true)
                }
            }
        } else {
            button
        }
    }

    private var confirmTitle: String {
        LF("确认改成「%@」？", confirming?["name"].string() ?? "")
    }

    private var confirmShown: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private var compactConfirmShown: Binding<Bool> {
        Binding(get: { confirmingCompactKey != nil }, set: { if !$0 { confirmingCompactKey = nil; compactFromBox = false } })
    }

    private var goalSheetShown: Binding<Bool> {
        Binding(get: { goalSheetKey != nil }, set: { if !$0 { goalSheetKey = nil } })
    }
}

/// 0.6.6 (user 10-31): what fits the typed / or $, right above the words: the source's commands, or its skills. A tap
/// puts the command in the box, or adds the skill as 引用技能 does. Five rows at most; more letters narrow them.
private struct SuggestionList: View {
    let model: AppModel
    let trigger: ComposerTrigger
    let pick: (JSONValue) -> Void

    var body: some View {
        let lists = model.workspace.suggestions
        // Skills are searched on the computer as the words change; until the new answer comes, the last one narrowed here.
        let all = composerMatches((trigger.kind == .command ? lists.commands : lists.skills) ?? [], query: trigger.query, limit: 100)
        let rows = Array(all.prefix(5))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Button { pick(row) } label: { SuggestionRow(row: row, kind: trigger.kind) }
                    .buttonStyle(.plain)
            }
            if rows.isEmpty || all.count > rows.count {
                Text(note(lists, more: all.count - rows.count))
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(LK(trigger.kind == .command ? "可用的命令" : "可用的技能")))
    }

    private func note(_ lists: ComposerLists, more: Int) -> LocalizedStringKey {
        if more > 0 { return "还有 \(more) 个，接着输入可以筛选" }
        if lists.busy.contains(trigger.kind) { return "正在读取…" }
        if let failed = lists.failed { return LK(failed) }
        if trigger.kind == .skill { return "没有找到匹配的技能" }
        return lists.commands?.isEmpty == true ? "这个对话没有能从手机用的命令" : "没有找到匹配的命令"
    }
}

/// One command or skill: what is typed for it in code letters, its name in words, then what it does.
private struct SuggestionRow: View {
    let row: JSONValue
    let kind: ComposerTrigger.Kind

    var body: some View {
        let typed = kind == .skill ? "$" + row["name"].string()
            : row["text"].string().isEmpty ? "/" + row["name"].string() : row["text"].string()
        // The computer's own words for its built-in commands are in the String Catalog; a skill's are its author's.
        let own = kind == .command && row["scope"].string() == "内置命令"
        let title = row["title"].string()
        let detail = row["detail"].string().isEmpty ? row["description"].string() : row["detail"].string()
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: typed)
                    .scaledFont(15, .medium, design: .monospaced, relativeTo: .callout)
                    .foregroundStyle(Palette.ink)
                if !title.isEmpty {
                    words(title, own)
                        .smallBodyFont()
                        .foregroundStyle(Palette.ink)
                }
                if !row["input"].string().isEmpty {
                    words(row["input"].string(), own)
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                }
            }
            .lineLimit(1)
            if !detail.isEmpty {
                words(detail, own)
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func words(_ text: String, _ own: Bool) -> Text {
        own ? Text(LK(text)) : Text(verbatim: text)
    }
}

/// The status line at the top of the card (spec 4.3): an error, a setting's result, or how another press went (停止 …). Where a
/// message stands is said under its bubble, not here. Takes no room when there is nothing to say. An action whose result is
/// unknown offers 核对上次操作.
private struct StatusLine: View {
    let model: AppModel
    var voice: VoiceInput?

    var body: some View {
        if let voice, let pill = voice.pill {
            VoicePillLine(voice: voice, pill: pill)
        } else {
            lines
        }
    }

    @ViewBuilder
    private var lines: some View {
        let chat = model.conversation
        let workspace = model.workspace
        let app = chat.key?.app ?? model.app
        let lastSubmission = chat.submissions.first { $0.label != removedLabel }
        // With a record of the computer's no conversation is away.
        let recorded = model.desk.record(of: chat.key) != nil
        let receipt = lastSubmission.flatMap { $0.action == "send" || recorded && $0.label != "提交中" ? nil : $0.label }
        let unknown = workspace.saved["pending_action"]["status"].string() == "unknown"
        // The computer's words on why the next message cannot go, in place of an old receipt (user 10-27); 11-17:
        // they also win over a kept result of 电脑上打开. A new assistant's state says the same in capability_notes.
        let away = recorded ? nil : awayReason(app: app, raw: chat.control.raw)
        let blocked = model.sendBlockedNote(app)
        let commandNote = away == nil ? (chat.commandNotice ?? "") : ""
        let text = blocked ?? statusLineText(chatError: chat.error, workspaceError: workspace.error, note: commandNote,
                                             result: workspace.result, unknown: unknown, away: away, receipt: receipt)
        let isError = chat.error != nil || workspace.error != nil
        let isWarning = !isError && chat.commandNoticeFailed && !commandNote.isEmpty && text == commandNote
        let opens = blocked == nil && away != nil && text == away
        let liveSending: (created: Int64, agentName: String)? = {
            guard text == "提交中", let sub = lastSubmission, sub.label == "提交中",
                  blocked == nil, !isError, commandNote.isEmpty, workspace.result.isEmpty, !unknown, away == nil else { return nil }
            return (sub.created, Labels.sourceName(sub.app, catalog: model.catalog))
        }()
        if let text {
            HStack(spacing: 4) {
                if let liveSending {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = sendingSeconds(createdMs: liveSending.created, now: context.date)
                        Text(seconds < 2 ? LF("正在交给 %@…", liveSending.agentName) : LF("正在交给 %@… %lld 秒", liveSending.agentName, seconds))
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                } else {
                    Text(L(text))
                        .noteFont()
                        .foregroundStyle(isError ? Palette.danger : isWarning ? Palette.warning : Palette.muted)
                        // The computer's reason whole: it says what to do.
                        .lineLimit(opens || blocked != nil ? 3 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
                if unknown {
                    Button("核对上次操作") { workspace.checkAction() }
                        .buttonStyle(PillStyle(kind: .text, minHeight: 32))
                        .disabled(workspace.busy)
                } else if opens {
                    Button("电脑上打开") { workspace.openOnComputer() }
                        .buttonStyle(PillStyle(kind: .text, minHeight: 32))
                        .disabled(workspace.busy)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 2)
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
            .task(id: text) { AccessibilityNotification.Announcement(text).post() }
        }
    }
}
