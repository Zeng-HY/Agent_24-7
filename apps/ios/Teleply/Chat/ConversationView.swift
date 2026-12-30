import SwiftUI
import TeleplyModel
import TeleplyState

/// The conversation page (spec 4.3; Android ChatScreen): the title with project and source, 停止这一轮, the context
/// ring and ⋯ in the title bar; the messages scroll under it and under the glass input card. It always opens at the
/// latest messages (user 10-27). Following the bottom only while the reader is there; reading above keeps its place
/// and "有新消息 ↓" appears (B09). A redraw leaves unchanged messages alone (TimelineItem, TimelineMemo), and the ⋯
/// menu keeps what it opens to itself (ConversationMenu): a long conversation stays quick (10-27). In a wide iPad
/// window its title bar's leading button folds the list away (11-27). From a computer that has 遥应二代 what runs, what waits
/// and what was not read yet come from its own record of the conversation (DeskCards.swift), not from the source's state.
struct ConversationView: View {
    let model: AppModel
    /// The window is wide enough for the list beside this conversation (iPad, 11-27): only then is the list's fold
    /// button in this page's title bar.
    let wide: Bool
    /// 对话列表收起 (11-27), kept by the window (RootView); the title bar's button toggles it.
    @Binding var listCollapsed: Bool
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var holdStage: HoldStage?
    @Environment(\.newLook) private var newLook
    @State private var typing = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var details = false
    @State private var confirmation = PageConfirmation()
    @State private var attachments = AttachmentSession()
    @Environment(\.scenePhase) private var scenePhase
    private var motion: Animation? { still ? nil : Gilt.motion }
    @State private var position = ScrollPosition(idType: String.self)
    /// 11-16: following new output, and whether it is unseen while reading above (Android ReadingFollow).
    @State private var reading = ReadingFollow()
    @State private var nearBottom = true
    @State private var phase: ScrollPhase = .idle
    @State private var restored = false
    private struct SideChatLaunch: Identifiable {
        let id = UUID()
        let quote: String
    }
    @State private var sideChatLaunch: SideChatLaunch?
    @State private var selecting: Message?
    /// A long message's whole words, read from the computer for 分享.
    @State private var sharing: String?
    /// The first message before 加载更早消息, kept in view when the older ones arrive above it.
    @State private var keepTop: String?
    /// 从电脑选择文件 was tapped in an empty 对话文件: the picker opens when that sheet has gone.
    @State private var pickAfterFiles = false
    /// The messages' roles, the pictures sent with them and the waiting cards, kept between redraws.
    @State private var memo = TimelineMemo()
    /// DemoLive (11-17 scroll probe): what last moved or flagged the page, newest last.
    @State private var trail: [String] = []
    /// 开发者选项 → 显示滚动诊断: the probe line on a real phone too (11-17).
    @AppStorage("TeleplyScrollProbe") private var probeSetting = false
    /// When this page instance was made: a new time after a jump means the page itself was made anew.
    @State private var born = Date()
    /// Probe only: the scroll view's latest numbers (ProbeGeometry).
    @State private var geo = ProbeGeometry()
    /// The question bar's tap moves VoiceOver to the first card too (spec 7).
    @AccessibilityFocusState private var cardFocused: Bool
    /// A grey note tapped in an answer: its whole reason shows over the page (§6.4).
    @State private var answerReason: FileNote?

    private var transcript: some View {
        let control = model.conversation.control
        let rec = model.desk.record(of: model.conversation.key)
        // Each by itself and with its type: inside the page's long chain below they cost the compiler over a minute.
        let works: Bool = rec.map { $0.works && !$0.needsCheck(model.desk) } ?? control.running
        let asks: Bool = rec.map { !$0.cards.isEmpty } ?? control.questions
        let state: JSONValue = rec.map { besideDesk(control.raw, app: $0.app) } ?? control.raw
        let approving: Bool? = rec.map { $0.cards.first?.kind == "approval" }
        // The roles, the pictures sent with messages as the computer kept them (state `images`; web
        // message-projection.js) and the waiting cards, worked out again only when they change.
        let folds: StepFolds = model.folds(of: model.conversation.key)
        let timeline = memo.update(messages: model.messages, app: model.app, cardsApp: model.conversation.key?.app ?? model.app,
                                   raw: state, running: works, asking: asks, approving: approving, catalog: model.catalog, folds: folds)
        let progress = ProcessReading.progress(model.messages, rec: rec, running: works && !asks && !model.newerAvailable)
        let progressOpen = progress.index.map { timeline.roles[$0].isOpen(folds) } ?? false
        let firstAsk: String? = rec?.cards.first?.qid ?? timeline.cards.first?.id
        let askPlace: String = rec == nil ? "interactions" : "desk-card"
        let saysNotice = (rec != nil || isNewPage(model.chat?.id)) && (!wide || column.collapsed)
        let madeItem: DeskItem? = newLook && !model.newerAvailable && rec?.works == false && rec?.made.isEmpty == false ? model.openItem : nil
        let answer: Message? = madeItem == nil ? nil : lastAnswer(timeline.roles)
        let references: [FileRef] = answer?.files ?? []
        let represented = Set((rec?.made ?? []).compactMap { $0.reference(in: references)?.id })
        // TurnStatus presents the live plan. Leave the original message in history after the turn.
        let above: String? = rec.flatMap { $0.works && $0.plan != nil && (!newLook || $0.state == "running") ? planOfTurn(model.messages) : nil }
        let busy = model.busy
        let actions = MessageActions(select: { message in model.whole(message) { selecting = $0 } }, expand: { model.expand($0) },
                                     diff: { model.workspace.diff($0) }, files: { model.workspace.filesOf(message: $0) },
                                     thread: { model.openCreated($0) }, picture: { await model.workspace.sentPicture($0, whole: $1) },
                                     thumb: { await model.workspace.answerThumb($0, width: $1) },
                                     pictures: { model.workspace.openPictures($0, index: $1) },
                                     whole: { model.whole($0, $1) }, share: { sharing = $0 }, busy: busy,
                                     canSideChat: model.canOpenSideChat, sideChat: { sideChatLaunch = SideChatLaunch(quote: $0) },
                                     say: { _, passage in model.openItem.map { .chat($0, quote: passage.text) } })
        // Sends still on their way that the record does not show yet (Android outbox). 0.6.5: a send taken by the
        // computer (已接收 etc.) stays here until the record has it, so it no longer disappears for 88 seconds while
        // Codex compacts a long conversation. While the page is still being read, only what goes out now is known to be missing.
        let all: [Submission] = model.conversation.submissions
        let submissions: [Submission] = busy && model.messages.isEmpty ? all.filter { $0.label == "提交中" } : all
        let outbox: [Submission] = besideQueue(outboxSends(submissions, messages: model.messages,
                                                           now: Int64(Date().timeIntervalSince1970 * 1000), olderUnread: model.olderAvailable),
                                               rec, old: control.queued)
        let cards = timeline.cards
        return ScrollView {
            // A plain stack, not a lazy one: with LazyVStack the area above the input card went blank after the
            // keyboard came up (0.3.0 screenshots on iOS 26.5, two runs of three). Pages hold 60 messages, the
            // long demo 200; how that scrolls on a phone is T04.
            VStack(alignment: .leading, spacing: 0) {
                historyTools
                newFirst
                ForEach(Array(zip(model.messages, timeline.roles)), id: \.0.id) { message, role in
                    if message.id != above {
                        TimelineItem(model: model, message: message, role: role, raw: role.readsState ? control.raw : [:],
                                     pictures: timeline.pictures[message.id] ?? [],
                                     open: role.isOpen(folds), busy: role.waitsWhileBusy(message) && busy,
                                     canSideChat: actions.canSideChat, representedFiles: message.id == answer?.id ? represented : [],
                                     fold: { key, open in folds.turn(key, open: open) }, actions: actions)
                            .equatable()
                    }
                }
                if let madeItem, let rec {
                    PageMade(model: model, item: madeItem, files: rec.made, references: references)
                        .id("made|" + String(rec.ended))
                }
                // Questions and approvals where the source asked: at the end of its turn (spec 4.3).
                if !cards.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(cards) { card in
                            if card.id == cards.first?.id, rec == nil {
                                InlineCardView(model: model, card: card)
                                    .accessibilityFocused($cardFocused)
                            } else {
                                InlineCardView(model: model, card: card)
                            }
                        }
                    }
                    .padding(.top, 16)
                    .id("interactions")
                }
                if !newLook, let rec {
                    DeskCardStage(model: model, rec: rec)
                        .accessibilityFocused($cardFocused)
                        .id("desk-card")
                }
                if model.newerAvailable {
                    Button("回到最新") {
                        reading = reading.opened(following: true)
                        model.latest()
                    }
                    .buttonStyle(PillStyle())
                    .disabled(model.busy)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                }
                ForEach(outbox.reversed()) { record in
                    SentBubble(model: model, record: record, actions: actions)
                        .padding(.top, 16)
                }
                // 0.6.4: where the answer will appear, like the GPT app's 正在思考, with the turn's own timer.
                // 0.6.6: 正在压缩上下文 while the source compacts, with the compaction's own start when it says. With a record of
                // the computer's, what runs stands above the input instead.
                if let index = progress.visibleIndex(open: progressOpen) {
                    ProcessParagraph(message: model.messages[index], actions: actions)
                }
                if newLook, let rec, rec.needsCheck(model.desk) || rec.stopping || rec.state == "stopped" || rec.state == "running" {
                    TurnStatus(model: model, rec: rec, hideStep: progress.replacesStep)
                        .id("turn|" + rec.key + "|" + rec.turn)
                } else if control.compacting {
                    ThinkingRow(step: "compact", started: control.compactStarted > 0 ? control.compactStarted : model.turnStarted)
                        .id("thinking")
                } else if rec == nil, works, !asks {
                    ThinkingRow(step: model.turnStep, started: model.turnStarted)
                        .id("thinking")
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 820)
            .padding(.horizontal, newLook ? 24 : 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position, anchor: .top)
        .defaultScrollAnchor(reading.following ? .bottom : .top, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        // Near the bottom: the end of what shows above the input card is within 48 points of the content's end. 11-17,
        // measured on iOS 26.5: containerSize is only the height between the bars (606 of 956) while contentOffset is
        // the top of the whole bounds, so the old sum (offset + container − bottom inset) stopped 350 points short of
        // the end and the page never read as near the bottom. The visible rect is the whole bounds: less the bottom
        // bar, its end is the content's end when the page is at the bottom.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY - geometry.contentInsets.bottom >= geometry.contentSize.height - 48
        } action: { _, bottom in
            nearBottom = bottom
            probe(bottom ? "near" : "far")
        }
        // Probe only: the scroll view's own numbers, to see how it measures its bottom (11-17). Otherwise they stay the same, and nothing
        // is asked for in every frame.
        .onScrollGeometryChange(for: ProbeGeometry.self) { [probing] geometry in
            guard probing else { return ProbeGeometry() }
            return ProbeGeometry(offset: Int(geometry.contentOffset.y), size: Int(geometry.contentSize.height),
                                 box: Int(geometry.containerSize.height), top: Int(geometry.contentInsets.top),
                                 bottom: Int(geometry.contentInsets.bottom), seenTop: Int(geometry.visibleRect.minY),
                                 seenBottom: Int(geometry.visibleRect.maxY))
        } action: { _, value in
            if probing { geo = value }
        }
        // The fingers themselves decide: starting to drag stops following at once (a programmatic scroll into
        // .animating does not). At rest near the bottom it follows again and finishes the scroll there.
        .onScrollPhaseChange { _, next in
            phase = next
            probe(String(describing: next))
            if next == .tracking || next == .interacting {
                reading = reading.dragged()
            } else if next == .idle, nearBottom {
                reading = reading.opened(following: true)
                position.scrollTo(edge: .bottom)
                probe("idle↓")
            }
        }
        .background(newLook ? Color(uiColor: .systemBackground) : Palette.page)
        .overlay(alignment: .top) { if probing { probeLine } }
        .onAppear { probe("appear") }
        .onDisappear { probe("gone") }
        .safeAreaBar(edge: .top) {
            VStack(alignment: .leading) {
                if newLook { pageHeader(control) }
                // There the way back stands in the window at the right.
                if !newLook, let chat = model.chat, chat.branchLabel != nil, !chat.parent.isEmpty {
                    Button(chat.parentTitle.isEmpty ? L("返回主对话") : LF("返回主对话 · %@", chat.parentTitle)) {
                        model.openParent()
                    }
                }
                notes(control: control)
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 0) {
                // Why an answer, a choice or a stop did not get through. A list beside this page says it itself.
                // The window at the right says it above its own buttons while it covers this page.
                if saysNotice && !details {
                    NoticeToast(text: model.notice) { model.notice = nil }
                        .padding(.bottom, model.notice == nil ? 0 : 10)
                }
                newMessagesPill
                if !stuck {
                    InputArea(model: model, seen: nearBottom, typing: $typing) {
                        withAnimation(motion) { position.scrollTo(id: askPlace, anchor: .top) }
                        cardFocused = true
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .attachmentDrop(model: model, app: model.conversation.key?.app ?? model.app)
        .toolbar { if !newLook { toolbar(control: control) } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .onChange(of: model.scrollRevision, initial: true) { restore() }
        .onChange(of: model.conversation.revision) { follow() }
        .onChange(of: works) { if $0 { follow() } }
        .onChange(of: firstAsk) { _ in follow() }
        // 11-16: a send follows the bottom again; its bubble then arrives under the same following.
        .onChange(of: model.conversation.sent) {
            guard $0 > 0 else { return }
            reading = reading.sent()
            withAnimation(motion) { position.scrollTo(edge: .bottom) }
            probe("sent↓")
        }
        .onChange(of: model.messages.first?.id) { keepPlace() }
    }

    // Keep the presenter independent of timeline updates and keyboard/toolbar replacement.
    private var presentedPage: some View {
        transcript
        .modifier(PageLook(model: model, typing: $typing, details: $details))
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { confirmation.touched($0.location) })
        .onChange(of: details, initial: true) {
            Stalls.tell("window: stands \(details)")
            confirmation.clear()
            chrome.conversationDetails = details
        }
        .onDisappear { confirmation.clear(); chrome.conversationDetails = false }
        // The window at the right puts itself away (DetailDrawer), so that one already on its way out is not cut off.
        .onChange(of: model.conversation.key) { confirmation.clear(); attachments.leaveIfGone(model) }
        .onChange(of: model.screen) {
            confirmation.clear()
            if model.screen != .reading { attachments.cancel() }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { confirmation.clear() } }
        .environment(confirmation)
        .sheet(item: $sideChatLaunch) { SideChatSheet(model: model, initialQuote: $0.quote) }
        .sheet(item: $selecting) { message in SelectTextSheet(text: MarkdownReader.tidy(message.text)) }
        .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
            if let sharing {
                ShareSheet(items: [sharing]) { _ in }
                    .presentationDetents([.medium, .large])
            }
        }
        // A file an answer links to opens its page, to look at or save (web: the link downloads it). A newer
        // computer's entry opens its own page with that very row; a grey note shows its whole reason (§6.1, §6.4).
        .environment(\.openURL, OpenURLAction { url in
            if let note = answerNote(url) {
                answerReason = note
                return .handled
            }
            if let file = answerItem(url) {
                model.workspace.openAnswerFile(file)
                return .handled
            }
            guard let path = MarkdownReader.fileLinkPath(url) else { return .systemAction }
            model.workspace.openLinkedFile(path)
            return .handled
        })
        .alert("这个文件为什么打不开",
               isPresented: Binding(get: { answerReason != nil }, set: { if !$0 { answerReason = nil } }),
               presenting: answerReason) { _ in
            Button("知道了", role: .cancel) { answerReason = nil }
        } message: { note in
            Text(note.full)
        }
    }

    private var filesShown: Binding<Bool> {
        Binding(get: { model.workspace.pane == "files" }, set: { showing in
            if !showing && model.workspace.pane == "files" { model.workspace.close() }
        })
    }

    var body: some View {
        presentedPage.sheet(isPresented: filesShown,
               onDismiss: {
                   // 从电脑选择文件 from an empty 对话文件: its sheet comes once this one has gone.
                   if pickAfterFiles {
                       pickAfterFiles = false
                       model.workspace.openPicker("remote")
                   }
               }) {
            FilesSheet(model: model) {
                pickAfterFiles = true
                model.workspace.close()
            }
        }
        .sheet(isPresented: Binding(get: { model.workspace.picker != nil && model.workspace.key?.chat != "@new" },
                                    set: { if !$0 { model.workspace.closePicker() } })) {
            PickerSheet(model: model)
        }
        // 看图页 (§6.2): full screen over the conversation, its own close button and downward swipe.
        .fullScreenCover(isPresented: Binding(get: { model.workspace.pane == "picture" },
                                             set: { if !$0 && model.workspace.pane == "picture" { model.workspace.close() } })) {
            PictureViewerPage(model: model)
        }
        // Never attach this to a particular bar, editor, or the changing list of waiting cards.
        .modifier(AttachmentPresenter(model: model, session: attachments))
    }

    // MARK: Title bar

    private func pageHeader(_ control: Control) -> some View {
        HStack(spacing: 8) {
            if wide {
                // The list is a column of its own there; the button folds it away.
                GiltDisc(symbol: "sidebar.left", label: L(listCollapsed ? "展开对话列表" : "收起对话列表")) {
                    listCollapsed.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .accessibilityIdentifier("page.directory")
            } else {
                GiltDisc(symbol: "line.3.horizontal", label: L("目录")) {
                    guard holdStage?.busy != true, holdStage?.dictating != true,
                          model.workspace.pane == nil, !details else { return }
                    dismissHomeKeyboard()
                    chrome.openDrawer()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .accessibilityIdentifier("page.directory")
            }
            conversationHeading
            if model.desk.record(of: model.conversation.key) == nil, canStop(control) {
                StopPill(enabled: control.available && !model.conversation.submitting && !model.workspace.busy) {
                    if model.app == "claude" {
                        model.workspace.action("claude/choose", ["token": control.raw["stop_token"]])
                    } else { model.conversation.stop() }
                }
            }
            if isNewPage(model.chat?.id) {
                // Nothing to show about it yet. The place stays, so that the title does not move when there is.
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } else {
                GiltDisc(symbol: "square.on.square", label: Labels.pick("对话窗口", english: "Conversation window"), action: showDetails)
                    .accessibilityIdentifier("page.window")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
    }

    /// Whose it is and its name, from the button on the left to the one on the right. A tap opens the window too.
    private var conversationHeading: some View {
        let title = model.shownTitle.isEmpty ? L("对话") : model.shownTitle
        let app = [model.chat?.app, model.app].compactMap { $0 }.first { !$0.isEmpty } ?? model.app
        let words = HStack(spacing: 7) {
            SourceMark(app: app, size: 18)
            Text(verbatim: title).font(.headline).lineLimit(1)
        }
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        return Group {
            if isNewPage(model.chat?.id) {
                words.accessibilityElement(children: .ignore)
            } else {
                Button(action: showDetails) { words }.buttonStyle(.plain)
            }
        }
        .accessibilityLabel(Text(verbatim: model.catalog.name(app) + " " + title))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("page.title")
    }

    private func showDetails() {
        Stalls.tell("window: asked, busy \(holdStage?.busy == true) drawer \(chrome.drawer) pane \(model.workspace.pane ?? "-") open \(details)")
        guard holdStage?.busy != true, !chrome.drawer, model.workspace.pane == nil else { return }
        dismissHomeKeyboard()
        withAnimation(motion) { details = true }
    }

    @ToolbarContentBuilder
    private func toolbar(control: Control) -> some ToolbarContent {
        // 11-27 (design §11.1.4): 对话列表收起, where an iPad app keeps its sidebar button — the title bar's very
        // leading place, and it stays there folded or not. Only a wide window with a conversation open has it; the
        // words follow what the button does now, the shortcut list keeps one name for the pair.
        if column.buttonShown {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    listCollapsed.toggle()
                } label: {
                    Label("显示/隐藏对话列表", systemImage: "sidebar.left")
                        .labelStyle(.iconOnly)
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .accessibilityLabel(Text(L(column.collapsed ? "展开对话列表" : "收起对话列表")))
            }
        }
        // The middle of the bar takes what the back button and the right side leave; the title sits left in it, so it
        // starts beside the back button (spec 4.3) without a fixed width.
        ToolbarItem(placement: .principal) {
            ConversationTitle(model: model)
        }
        .sharedBackgroundVisibility(.hidden)
        // A new conversation's page has nothing to stop and no menu yet (web .new-provisional).
        if !isNewPage(model.chat?.id) {
            conversationTools(control: control)
        }
    }

    /// Where the list and its fold button stand (design §11.1): the button is the wide window's, on an open
    /// conversation only, and its words say which way it goes.
    private var column: ListColumnLayout {
        listColumnLayout(wide: wide, setting: listCollapsed, screen: model.screen)
    }

    @ToolbarContentBuilder
    private func conversationTools(control: Control) -> some ToolbarContent {
        // With a record of the computer's the stop stands beside what runs, above the input.
        if model.desk.record(of: model.conversation.key) == nil, canStop(control) {
            ToolbarItem(placement: .topBarTrailing) {
                StopPill(enabled: control.available && !model.conversation.submitting && !model.workspace.busy) {
                    let token = control.raw["stop_token"].string()
                    if model.app == "claude" {
                        model.workspace.action("claude/choose", ["token": .string(token)])
                    } else {
                        model.conversation.stop()
                    }
                }
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        ToolbarItem(placement: .topBarTrailing) {
            ConversationMenu(model: model)
        }
    }

    /// 停止这一轮 shows while the source runs; Claude stops with the token its desktop gives. The three always had
    /// it; a new assistant also needs `stop` now (handoff 3.4).
    private func canStop(_ control: Control) -> Bool {
        let app = model.conversation.key?.app ?? model.app
        if app == "codex" {
            if control.turn.isEmpty { return false }
            if control.capabilitiesNow.isObject, control.capabilitiesNow.has("stop"), !control.capabilitiesNow["stop"].bool() {
                return false
            }
        }
        return control.running && model.offersStop(app)
            && (app != "claude" || !control.raw["stop_token"].string().isEmpty)
    }

    @ViewBuilder
    private func notes(control: Control) -> some View {
        VStack(spacing: 0) {
            DelayedProgressLine(busy: model.busy)
            if model.fixture && model.recording == nil && !LaunchOptions.storeShots {
                NoteBar(text: "示例模式，未连接电脑", tone: .info)
            }
            if let note = model.forkPromptNote, !model.conversation.draft.isEmpty {
                NoteBar(text: L(note), tone: .error)
            }
            if let error = model.error {
                NoteBar(text: error, tone: .error, action: "重试", actionEnabled: !model.busy, onAction: model.retry)
            }
            let connection = model.conversation.connection
            if model.desk.down, model.desk.record(of: model.conversation.key) != nil {
                NoteBar(text: "和电脑断开了，正在重新连", tone: .connection)
            } else if connection.contains("中断") || connection.contains("失效") {
                NoteBar(text: connection, tone: .connection)
            }
            if newLook { IncomingStrip(model: model, place: .conversation).opacity(model.panelUp ? 0 : 1) }
        }
    }

    // MARK: Messages

    private func lastAnswer(_ roles: [TimelineRole]) -> Message? {
        for index in roles.indices.reversed() {
            if case .user = roles[index] { return nil }
            if case .answer = roles[index] { return model.messages[index] }
        }
        return nil
    }

    @ViewBuilder
    private var historyTools: some View {
        VStack(spacing: 0) {
            if model.olderAvailable {
                Button("加载更早消息") {
                    keepTop = model.messages.first?.id
                    model.older()
                }
                .buttonStyle(PillStyle(kind: .text))
                .disabled(model.busy)
            }
            if model.newerAvailable {
                Text("下方还有更新的消息。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .padding(.vertical, 8)
            }
            if !model.busy && model.messages.isEmpty && !isNewPage(model.chat?.id) && handoff == nil {
                Text("暂无消息")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .padding(24)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// A first message whose conversation the computer has not made yet ends up here (web new-chat-ui.js): the page
    /// shows it with where it stands; once made, the conversation shows it until its record has it.
    @ViewBuilder
    private var newFirst: some View {
        if isNewPage(model.chat?.id) {
            if let job = firstJob {
                NewFirstMessage(text: job.text, status: job.problem ? "" : newJobInline(job, catalog: model.catalog))
                NewTroubleCard(model: model, job: job)
            } else {
                Text("请回到对话列表查看结果。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        } else if let handoff {
            NewFirstMessage(text: handoff.text, status: "")
        }
    }

    /// What this page stands for while its conversation does not exist yet.
    private var firstJob: NewJob? {
        guard isNewPage(model.chat?.id) else { return nil }
        return model.jobs.jobs.first { $0.preview == model.chat?.id }
    }

    /// Nothing can follow a first message that did not go out: its card asks what to do.
    private var stuck: Bool { isNewPage(model.chat?.id) && firstJob?.problem != false }

    /// The first message of a conversation just made, until its record shows a message of the user's.
    private var handoff: NewHandoff? {
        guard let handoff = model.handoff, handoff.id == model.chat?.id, handoff.app == model.app,
              !model.messages.contains(where: { $0.role == "user" }) else { return nil }
        return handoff
    }

    @ViewBuilder
    private var newMessagesPill: some View {
        if newLook, !nearBottom || model.newerAvailable {
            GiltDisc(symbol: "arrow.down", label: L(reading.unseen ? "有新消息，回到底部" : "回到底部")) {
                reading = reading.opened(following: true)
                if model.newerAvailable { model.latest() }
                else { withAnimation(motion) { position.scrollTo(edge: .bottom) } }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 18)
            .padding(.bottom, 10)
        } else if reading.unseen && !reading.following {
            Button {
                reading = reading.opened(following: true)
                if model.newerAvailable {
                    model.latest()
                } else {
                    withAnimation(motion) { position.scrollTo(edge: .bottom) }
                }
            } label: {
                Label("有新消息", systemImage: "arrow.down")
                    .buttonFont()
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.bottom, 12)
            .accessibilityLabel(Text("有新消息，回到底部"))
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    // MARK: Reading position (B09)

    /// Opening (or 回到最新): the bottom. A found message (查找消息): that message at the top.
    private func restore() {
        guard !model.messages.isEmpty else { return }
        model.folds(of: model.conversation.key).arrive()
        if let anchor = model.anchor, model.messages.contains(where: { $0.id == anchor.message }) {
            position.scrollTo(id: anchor.message, anchor: .top)
            reading = reading.opened(following: false)
            probe("restore@")
        } else {
            position.scrollTo(edge: .bottom)
            reading = reading.opened(following: !model.newerAvailable)
            probe("restore↓")
        }
        // nearBottom is the scroll view's own measure only. Set here by hand (until 11-17) it stayed true while the
        // measure never changed, and every drag up went back to the bottom when the finger stopped (the user's iPhone).
        restored = true
    }

    /// New output: follow it at the bottom; reading above only says there is more below.
    private func follow() {
        guard restored, !model.messages.isEmpty else { return }
        if reading.following && !model.newerAvailable && phase == .idle {
            position.scrollTo(edge: .bottom)
            probe("follow↓")
        } else {
            reading = reading.arrived(newer: model.newerAvailable, scrolling: phase != .idle)
        }
    }

    /// Older messages came in above: the message that was first stays where the reader saw it, and the page reads
    /// above from then on (11-16).
    private func keepPlace() {
        guard let keep = keepTop, model.messages.first?.id != keep else { return }
        keepTop = nil
        reading = reading.dragged()
        position.scrollTo(id: keep, anchor: .top)
        probe("keep")
    }

    /// The probe line is on: the simulator check (DemoLive) or 开发者选项 → 显示滚动诊断.
    private var probing: Bool { DemoLive.on || probeSetting }

    /// Probe only: notes what moved or flagged the page, the last ten (11-17 scroll probe).
    private func probe(_ event: String) {
        guard probing else { return }
        trail = Array((trail + [event]).suffix(10))
    }

    /// Probe only: following, near the bottom, the unseen mark, the scroll phase, the frame count, the open count
    /// (scrollRevision) and when this page was made, then what last moved the page (11-17).
    private var probeLine: some View {
        let flags = "follow \(reading.following ? "Y" : "N") near \(nearBottom ? "Y" : "N") unseen \(reading.unseen ? "Y" : "N")"
        let where_ = "phase \(String(describing: phase)) rev \(model.conversation.revision) sr \(model.scrollRevision)"
        let made = "page " + born.formatted(date: .omitted, time: .standard)
        let numbers = "off \(geo.offset) size \(geo.size) box \(geo.box) in \(geo.top)/\(geo.bottom) seen \(geo.seenTop)-\(geo.seenBottom)"
        let line: String = flags + " " + where_ + " " + made + "\n" + numbers + "\n" + trail.joined(separator: " ")
        return Text(verbatim: line)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.black)
            .padding(6)
            .background(Color.yellow.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
            .padding(.top, 140)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
            .accessibilityIdentifier("scroll-probe")
    }
}

private struct PageLook: ViewModifier {
    let model: AppModel
    @Binding var typing: Bool
    @Binding var details: Bool
    @Environment(\.newLook) private var newLook
    @Environment(\.homeBeside) private var homeBeside
    @Environment(\.colorScheme) private var scheme
    @Environment(HoldStage.self) private var stage: HoldStage?

    func body(content: Content) -> some View {
        if newLook {
            content
                .modifier(DetailDrawer(model: model, open: $details))
                .environment(\.phoneScheme, scheme)
                .toolbar(.hidden, for: .navigationBar)
                .onChange(of: model.conversation.key) { old, next in
                    Stalls.tell("page: the conversation changed from \(old?.chat ?? "-") to \(next?.chat ?? "-"), typing \(typing)")
                    if !model.grew(from: old, to: next) { typing = false }
                }
                .onChange(of: typing) { Stalls.tell("page: typing \(typing)") }
                .onChange(of: stage?.typed?.id, initial: true) { takeWords() }
                .onChange(of: model.conversation.ready) { takeWords() }
        } else {
            content
        }
    }

    private func takeWords() {
        guard let stage, let typed = stage.typed else { return }
        guard typed.goOn(model.openItem) else {
            if !homeBeside { typing = false }
            return
        }
        // replaceDraft ignores edits until the computer's draft has been read.
        let chat: ChatModel = model.conversation
        guard chat.ready else { return }
        let quote: String
        if case .chat(_, let passage)? = typed.target { quote = passage } else { quote = "" }
        let old: String = chat.draft
        let gap: String = old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n\n"
        chat.replaceDraft(old + gap + quoted(quote) + typed.text)
        typing = true
        chat.focusInput(hint: "")
        stage.typed = nil
    }
}

/// 11-17 scroll probe: the scroll view's offset, content height, container height, insets and visible rect, in points.
private struct ProbeGeometry: Equatable {
    var offset = 0, size = 0, box = 0, top = 0, bottom = 0, seenTop = 0, seenBottom = 0
}

/// The context ring and ⋯ in the title bar, with what they open: 会话状态 (from the ring), 查找消息, 常用提示语 and
/// 待核对发送记录. A view of its own with its own state, so that opening one redraws this, not the page with its
/// messages (the ⋯ of a long DeepSeek conversation answered slowly, 10-27).
struct ConversationMenu: View {
    let model: AppModel
    /// Shuts the window it stands in, once something was chosen that shows on the page under it.
    var leave: () -> Void = {}
    @Environment(\.phoneScheme) private var phoneScheme
    /// In the window at the right, which has the files and the related conversations on lines of their own.
    @Environment(\.newLook) private var newLook
    @State private var forkShown = false
    @State private var sideChatShown = false
    @State private var branchesShown = false
    @State private var runtimeShown = false
    @State private var searchShown = false
    @State private var pendingShown = false
    @State private var promptsShown = false
    @State private var usageShown = false

    var body: some View {
        let control = model.conversation.control
        let runtime = runtimeOf(app: model.app, control: control.raw, page: model.runtime)
        HStack(spacing: 0) {
            if let percent = contextPercent(runtime) {
                ContextRing(percent: percent, compacting: control.compacting, size: newLook ? 28 : 26) { runtimeShown = true }
            }
            Menu {
                if model.canOpenSideChat {
                    Button("开侧边对话", systemImage: "bubble.left.and.text.bubble.right") { sideChatShown = true }
                }
                if model.canFork {
                    Button(L("从这里另开对话")) { forkShown = true }
                }
                if !newLook, model.chat?.branches.isEmpty == false || model.chat?.parent.isEmpty == false {
                    Button(L("查看相关对话")) { branchesShown = true }
                }
                // The three keep their menu exactly; a new one usually opens no desktop window and has no 用量
                // (handoff 3.4).
                if model.offersOpenOnComputer() {
                    Button("电脑上打开", systemImage: "arrow.up.forward.app") {
                        if newLook { model.openOnComputer() } else { model.workspace.openOnComputer() }
                    }
                        .disabled(model.workspace.busy)
                }
                Button("会话状态", systemImage: "info.circle") {
                    // The menu closes first; the panel then opens from the ring.
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        runtimeShown = true
                    }
                }
                Button("查找消息", systemImage: "magnifyingglass") { searchShown = true }
                // 11-17: DeepSeek has no plan limits, so no 用量 for its conversations.
                if model.showsUsage() {
                    Button("用量", systemImage: "clock") { usageShown = true }
                }
                if !newLook {
                    Button("对话文件", systemImage: "doc.on.doc") { model.workspace.panel("files") }
                }
                Button("常用提示语", systemImage: "text.quote") { promptsShown = true }
                let unconfirmed = model.conversation.submissions.filter { ["提交中", "送达状态待确认"].contains($0.label) }.count
                if unconfirmed > 0 {
                    Button {
                        pendingShown = true
                    } label: {
                        Label("待核对发送记录（\(unconfirmed)）", systemImage: "clock")
                    }
                }
                let folder = folderLine
                if !folder.isEmpty {
                    Section {
                        Text(folder)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(newLook ? .system(size: 18, weight: .semibold) : nil)
                    .frame(width: newLook ? 44 : 32, height: newLook ? 44 : 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("对话菜单"))
        }
        .sheet(isPresented: $sideChatShown) { SideChatSheet(model: model, initialQuote: "") }
        .sheet(isPresented: $forkShown) { ForkQuestionSheet(model: model) }
        .sheet(isPresented: $branchesShown) {
            NavigationStack {
                List {
                    if model.chat?.parent.isEmpty == false {
                        Button(L("返回主对话")) {
                            branchesShown = false
                            model.openParent()
                        }
                    }
                    ForEach(model.chat?.branches ?? []) { child in
                        Button {
                            branchesShown = false
                            model.openChild(child, parent: model.chat)
                        } label: {
                            HStack {
                                Text(L(child.branchLabel ?? "子会话")).font(.caption)
                                Text(child.title)
                            }
                        }
                    }
                }
                .navigationTitle(L("查看相关对话"))
            }
        }
        .popover(isPresented: $runtimeShown) {
            RuntimePanel(app: model.app, control: control.raw, runtime: runtime)
                .presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented: $searchShown) { SearchSheet(model: model, found: leave) }
        .sheet(isPresented: $pendingShown) { PendingSheet(model: model) }
        .sheet(isPresented: $promptsShown) { PromptLibrarySheet(model: model, used: leave) }
        .sheet(isPresented: $usageShown) { NavigationStack { UsageView(model: model) } }
        .phoneLook(phoneScheme)
    }

    /// The folder the conversation runs in, grey at the menu's bottom (the web has it after the first two rows).
    private var folderLine: String {
        let meta = model.pageMeta
        let cwd = meta["cwd"].string()
        if !cwd.isEmpty { return cwd }
        let folder = meta["folder"].string()
        return folder.isEmpty ? model.chat?.folder ?? "" : folder
    }
}

/// 停止这一轮 (web .stop-turn): a red square on a light red circle in the title bar, kept apart from the ring and ⋯.
private struct StopPill: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Palette.stopInk.opacity(enabled ? 1 : 0.45))
                .frame(width: 12, height: 12)
                .frame(width: 36, height: 36)
                .background(Palette.stopFill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text("停止这一轮"))
        .accessibilityHint(Text(L(enabled ? "" : "暂时不能控制这个来源")))
    }
}

/// The title and, under it, the project and source (web #cvTitle, #cvMeta), left beside the back button. The bar has room for
/// two lines: a name that is longer than one takes both (12-23).
private struct ConversationTitle: View {
    let model: AppModel

    var body: some View {
        let folder = model.chat?.folder.isEmpty == false ? model.chat?.folder ?? "" : model.pageMeta["folder"].string()
        let meta = [folder, Labels.sourceName(model.app, catalog: model.catalog)].filter { !$0.isEmpty }.joined(separator: " · ")
        let title = Text(model.chat?.title ?? L("对话")).foregroundStyle(Palette.ink)
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 2) {
                title
                    .chatTitleFont()
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if !meta.isEmpty {
                    // As wide as there is room: how long it is does not decide between the two.
                    Text(meta)
                        .captionFont()
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            title
                .scaledFont(15, .semibold, relativeTo: .headline)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
