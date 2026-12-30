import SwiftUI
import TeleplyModel
import TeleplyState

/// What the page shows of an assistant's draft. It keeps the last one while the workspace belongs to an open conversation.
private struct MainDraft: Equatable {
    var pick = NewPick()
    var words = ""
}

/// Where things stand in the page's own space: the dust goes round the words and is gone before the rows above end.
private struct MainMarks: Equatable {
    var box = CGRect.zero
    var rows: CGFloat = 0
    var words = [CGRect](repeating: .zero, count: 4)
}

private struct MainRead: Equatable {
    let key: ChatKey?
    let ready: Bool
    let online: Bool
    let foreground: Bool
}

/// The page the app opens on: a greeting, three conversations to go on with, and the box for a new one.
struct MainPage: View {
    let model: AppModel
    var inset: CGFloat = 0
    /// The list stands beside it (iPad): no button for it.
    var beside = false

    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @Environment(MadeOpening.self) private var opening
    @Environment(IncomingMedia.self) private var inbox
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.scenePhase) private var scenePhase
    @State private var drafts: [String: MainDraft] = [:]
    @State private var tracking: Int?
    @State private var marks = MainMarks()

    private var live: MainDraft? {
        let workspace = model.workspace
        guard workspace.key?.chat == "@new", workspace.key?.app == model.app, workspace.ready else { return nil }
        return MainDraft(pick: workspace.newPick, words: workspace.saved["first_message"].string())
    }

    var body: some View {
        let workspace = model.workspace
        let draft = live
        let shown = draft ?? drafts[model.app] ?? MainDraft()
        let stand = spokenStand(model, stage, page, at: .main, beside: beside)
        let read = MainRead(key: workspace.key, ready: workspace.key?.chat == "@new" && workspace.ready && workspace.pane == nil,
                            online: model.device?.connectable != false && !(model.desk.on && model.desk.down),
                            foreground: scenePhase == .active)
        GeometryReader { proxy in
            let width = min(proxy.size.width, 560)
            let foot: CGFloat = proxy.safeAreaInsets.bottom == 0 ? 14 : 5
            VStack(spacing: 0) {
                top
                VStack(spacing: 0) {
                    middle.frame(maxHeight: .infinity).zIndex(1)
                    SpokenBar(model: model, place: .main)
                    if stand != .card {
                        base(shown, width: width).padding(.top, 18).padding(.bottom, foot)
                    }
                }
                .frame(width: width)
                .coordinateSpace(.named("main"))
                .frame(maxWidth: .infinity)
            }
            .animation(still ? nil : Gilt.motion, value: inbox.first?.id)
        }
        .background(HomeInk.paper.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: page.typing == .main ? [] : .bottom)
        .environment(\.homeAnimating, model.screen == .chats && !chrome.drawer && workspace.pane == nil && model.pendingNew == nil)
        .onChange(of: draft, initial: true) { _, value in
            if let value { drafts[value.pick.app] = value }
        }
        .following(read) { _, value in
            if value.ready && value.online && value.foreground { workspace.prepareNew() }
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home")
    }

    @ViewBuilder private var top: some View {
        HStack(spacing: 0) {
            if !beside {
                GiltDisc(symbol: "line.3.horizontal", label: L("目录"), action: stage.tap {
                    guard !stage.busy, !stage.dictating else { return }
                    dismissHomeKeyboard()
                    chrome.openDrawer()
                })
                .keyboardShortcut("s", modifiers: [.command, .control])
                .accessibilityIdentifier("home.directory")
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 18)
        .padding(.leading, inset)
        HomeNotes(model: model)
        if model.onlyExample {
            NoteBar(text: "这是示例，装好电脑端就能连你自己的电脑", tone: .info, action: "去登录", onAction: model.leaveDemoForLogin)
                .accessibilityIdentifier("home.example")
        }
        // Not away: the page behind the panel must not move.
        IncomingStrip(model: model, place: .main).opacity(model.panelUp ? 0 : 1)
    }

    private var middle: some View {
        ViewThatFits(in: .vertical) {
            rows.fixedSize(horizontal: false, vertical: true)
            ScrollView { rows }.scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if page.typing == .main {
                Color.clear.contentShape(Rectangle()).onTapGesture { dismissHomeKeyboard() }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 24) {
            TimelineView(.everyMinute) { time in
                Text(verbatim: greeting(time.date))
                    .scaledFont(30, .semibold).tracking(0.3)
                    .foregroundStyle(HomeInk.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .accessibilityAddTraits(.isHeader)
            }
            if !page.suggested.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(page.suggested.enumerated()), id: \.element.id) { index, suggestion in
                        SuggestionRow(model: model, suggestion: suggestion, index: index, opening: opening)
                    }
                }
            }
        }
        .transaction { if still { $0.animation = nil } }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("main")).maxY } action: { marks.rows = $0 }
    }

    private func greeting(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case ..<5: L("夜深了")
        case ..<11: L("早上好")
        case ..<13: L("中午好")
        case ..<18: L("下午好")
        default: L("晚上好")
        }
    }

    private func open(_ entry: NewEntry) {
        let workspace = model.workspace
        guard !chrome.drawer, model.screen == .chats, !model.expired, model.pendingNew == nil, workspace.pane == nil else { return }
        chrome.newFromBox = true
        chrome.newEntry = entry
        model.startNew(app: model.app)
    }

    private var needsFastInfo: Bool { live != nil && model.workspace.needsFastInfo }

    private func base(_ shown: MainDraft, width: CGFloat) -> some View {
        let pick = shown.pick
        let rail = pick.levels > 0 && pick.names.count > 1
        // In the order of `marks.words`. One that is not there keeps the place it had, and the dust need not go round it.
        let there = [true, true, !pick.level(at: tracking).isEmpty, pick.offersFast || pick.expectsFast || needsFastInfo]
        return VStack(spacing: 0) {
            modelRow(pick)
            if rail {
                NewEffortRail(workspace: model.workspace, pick: pick, pull: chrome.pull, tracking: $tracking)
                    .accessibilityIdentifier("main.effort")
            }
            box(shown.words).padding(.top, 10)
        }
        .padding(.horizontal, 18)
        .background(alignment: .bottom) {
            if rail && marks.box != .zero {
                let lift = marks.box.maxY - 335
                let words = zip(marks.words, there).filter { $0.1 && $0.0 != .zero }.map { $0.0.offsetBy(dx: 0, dy: -lift) }
                ZStack(alignment: .bottom) {
                    GoldGlow(pull: chrome.pull, width: width)
                    GoldHaze(pull: chrome.pull, width: width, words: words, low: marks.rows - lift).offset(y: -95)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func modelRow(_ pick: NewPick) -> some View {
        let app = model.app
        let name = pick.title.isEmpty ? Labels.sourceName(app, catalog: model.catalog) : pick.title
        let level = pick.level(at: tracking)
        return HStack(spacing: 0) {
            Button(action: stage.tap { open(pick.choosable ? .choose : .write) }) {
                HStack(spacing: 11) {
                    SourceMark(app: app, size: 20).mainMark($marks.words[0])
                    HStack(spacing: 9) {
                        Text(verbatim: name).scaledFont(17).mainMark($marks.words[1])
                        if !level.isEmpty {
                            Text(verbatim: level).scaledFont(17, .semibold).mainMark($marks.words[2]).layoutPriority(1)
                        }
                    }
                    .lineLimit(1)
                }
                .foregroundStyle(HomeInk.text)
                .padding(.leading, 6)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: LF("模型与推理强度：%@", name + " " + level)))
            .accessibilityIdentifier("main.model")
            if pick.offersFast || pick.expectsFast || needsFastInfo {
                NewFastButton(available: pick.offersFast || pick.expectsFast, active: pick.fast,
                              action: stage.tap { model.workspace.toggleNewFast() })
                    .disabled(live == nil)
                    .mainMark($marks.words[3])
                    .padding(.trailing, -4)
                    .accessibilityIdentifier("main.fast")
            }
        }
    }

    private func box(_ words: String) -> some View {
        let app = model.app
        let add = !model.isGeneric(app) || model.catalog.caps(app).newAttachments
        let preview = String(words.prefix(120).map { $0.isNewline ? Character(" ") : $0 })
        return HStack(spacing: 0) {
            if add {
                Button(action: stage.tap { open(.add) }) {
                    Image(systemName: "plus").frame(width: 46, height: 46).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: L("添加附件或引用")))
                .accessibilityIdentifier("main.add")
            }
            Button(action: stage.tap { open(.write) }) {
                Text(verbatim: preview.isEmpty ? L("想做什么？") : preview)
                    .scaledFont(17).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(preview.isEmpty ? HomeInk.dim : HomeInk.text)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("main.box")
            if stage.ears.route != nil {
                Button(action: stage.tap { open(.speak) }) {
                    Image(systemName: "mic").frame(width: 46, height: 46).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: L("语音输入")))
                .accessibilityIdentifier("main.mic")
            }
        }
        .font(.system(size: 19, weight: .medium))
        .foregroundStyle(HomeInk.text)
        .buttonStyle(.plain)
        .padding(.leading, add ? 6 : 18)
        .padding(.trailing, 6)
        .background {
            if opaque { Capsule().fill(Color(uiColor: .secondarySystemBackground)) }
            else { Color.clear.glassEffect(.regular, in: .capsule) }
        }
        .mainMark($marks.box)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chrome.box = $0 }
    }
}

private extension View {
    /// Not taken back when the view goes. Back from a conversation it stands where it stood, and nothing would tell the place again.
    func mainMark(_ rect: Binding<CGRect>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("main")) } action: { rect.wrappedValue = $0 }
    }
}

private struct SuggestionRow: View {
    let model: AppModel
    let suggestion: HomeSuggestion
    let index: Int
    let opening: MadeOpening
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage

    var body: some View {
        Button(action: stage.tap {
            switch suggestion {
            case .topic(let topic, _): model.open(topic.item)
            case .job(let going): model.open(going)
            }
        }) {
            HStack(alignment: .top, spacing: 13) {
                switch suggestion {
                case .topic(let topic, let active):
                    let current = active ?? topic
                    mark(topic.item.app).overlay {
                        if current.status == .running { TopicRing(topic: current, size: 49, line: 3) }
                    }
                    title(topic.item.app, topic.title, current.line, waiting: current.status == .waiting, unread: current.unread)
                    trailing(current)
                case .job(let going):
                    // Stopped short of the computer: its reason stands in the row, and nothing turns any more.
                    let trouble = going.job?.trouble(catalog: model.catalog)
                    mark(going.app).overlay { if trouble == nil { WorkRing(part: nil, size: 49, line: 3) } }
                    title(going.app, going.name, going.job.map { said(newJobInline($0, catalog: model.catalog)) } ?? going.line, waiting: trouble != nil)
                    if let trouble { StateSign(mark: trouble.failed ? .failed : .waiting).frame(minHeight: 24) }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 66)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("main.suggestion.\(index)")
        .holdToSay(after: 0.38) { _ in
            switch suggestion {
            case .topic(let topic, _): return homeTarget(topic, model, page, opening)
            case .job(let going): return homeTarget(going, model, page)
            }
        }
    }

    private func mark(_ app: String) -> some View {
        Circle().fill(HomeInk.under).frame(width: 46, height: 46)
            .overlay { SourceMark(app: app, size: 21) }
            .accessibilityHidden(true)
    }

    private func title(_ app: String, _ name: String, _ line: String, waiting: Bool = false, unread: Bool = false) -> some View {
        let spoken = unread ? LF("%@，做完了，还没看", name) : name
        let parts = [Labels.sourceName(app, catalog: model.catalog), spoken, line]
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: name).scaledFont(17, .semibold).foregroundStyle(HomeInk.text)
            if !line.isEmpty {
                Text(verbatim: line).scaledFont(14.5).foregroundStyle(waiting || unread ? HomeInk.text : HomeInk.dim)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    @ViewBuilder private func trailing(_ topic: HomeTopic) -> some View {
        switch topic.status {
        case .waiting, .checking:
            if let mark = topic.mark { StateSign(mark: mark).frame(minHeight: 24).layoutPriority(1) }
        case .running:
            if let plan = topic.record?.plan?.count, plan.total > 0 { detail(plan.short) }
            else { minutes(topic.record?.started ?? 0) }
        case .quiet:
            detail(DeskWords.clock(topic.at, now: model.desk.clock))
        }
    }

    private func minutes(_ started: Int64) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { time in
            let elapsed = Int64(time.date.timeIntervalSince1970 * 1000) + model.desk.book.offset - started
            if started > 0 && elapsed >= 60_000 {
                detail("\(elapsed / 60_000)" + Labels.pick("分", english: "m"))
            }
        }
        .fixedSize()
        .layoutPriority(1)
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(14).foregroundStyle(HomeInk.dim).monospacedDigit()
            .lineLimit(1).frame(minHeight: 24).layoutPriority(1)
    }
}
