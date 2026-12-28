import QuickLook
import SwiftUI
import TeleplyIsland
import TeleplyModel
import TeleplyState
import UIKit

/// A run of process steps that folds under its first step's header (design language §8; Android TimelineItem).
/// Plain data, compared by TimelineItem from any isolation.
nonisolated struct ProcessGroup: Equatable, Sendable {
    /// The run's name (StepFolds).
    let key: String
    /// How many there are, without the lines a program put in (isNote).
    let steps: Int
    let failed: Bool
    /// The run is the current turn's and the source is working on it: the summary keeps updating.
    let live: Bool
    /// The run ends in a question or approval waiting for an answer.
    let waiting: Bool
    /// 11-16: what waits is Codex's approval, so the header says 需要你批准.
    let approval: Bool
    /// 0.6.4: the turn's own start and end, Unix seconds; 0 when the computer did not say.
    let turnStarted: Int
    let turnEnded: Int
}

/// What a message is in the timeline, in the order Android decides it.
nonisolated enum TimelineRole: Equatable, Sendable {
    case receipt
    case user
    /// [working]: its turn is under way.
    case checklist(working: Bool)
    case next
    case task
    case subagent
    case codexPlan(JSONValue)
    case process(ProcessGroup, first: Bool)
    case question(approval: Bool)
    case event
    case answer(afterUser: Bool)

    /// Only a task card reads the source's state (whether the computer dealt with it); the others get none, so a
    /// state that changes elsewhere leaves them alone.
    var readsState: Bool {
        if case .task = self { return true }
        return false
    }

    /// A live transcript stays folded until the reader chooses to inspect it.
    @MainActor func isOpen(_ folds: StepFolds) -> Bool {
        guard case .process(let group, _) = self else { return false }
        return folds.isOpen(group.key, live: false)
    }

    /// Only an answer (展开全文, 打开新建对话) and a long message of the user's (展开全文) have buttons that wait while
    /// the page is busy; the others need not be drawn again when that changes.
    func waitsWhileBusy(_ message: Message) -> Bool {
        switch self {
        case .answer: return true
        case .user, .process: return message.truncated
        default: return false
        }
    }
}

/// Every message's role, computed once per change of the page (a long conversation has hundreds). [approving]: what waits is
/// an approval, where the computer keeps a record that says so; nil: the source's state says it. [folds] knows the runs again.
func timelineRoles(_ messages: [Message], app: String, raw: JSONValue, running: Bool, asking: Bool, approving: Bool? = nil,
                   folds: StepFolds) -> [TimelineRole] {
    let count = messages.count
    let receipts = messages.map(ProcessReading.receipt)
    let process = messages.indices.map { receipts[$0] || isProcess(messages[$0]) }
    var runOf = [Int: TimelineRole]()
    let lastUser = messages.lastIndex { $0.role == "user" } ?? -1
    let approvalWaits = approving ?? raw["questions"].array.contains {
        $0["status"].string() == "pending" && $0["kind"].string() == "approval"
    }
    let planNow = running ? planOfTurn(messages) : nil
    let lastAnswer = messages.indices.last { !process[$0] && messages[$0].role != "event" } ?? -1
    var start = 0
    while start < count {
        guard process[start] else { start += 1; continue }
        var end = start
        while end + 1 < count, process[end + 1],
              messages[end + 1].turnStarted == 0 || messages[start].turnStarted == 0
                || messages[end + 1].turnStarted == messages[start].turnStarted { end += 1 }
        let visible = (start...end).filter { !receipts[$0] }
        if let first = visible.first {
            let last = start > lastUser && end >= lastAnswer
            let group = ProcessGroup(key: folds.run(messages[start...end]),
                                     steps: visible.filter { !isNote(messages[$0]) }.count,
                                     failed: visible.contains { messages[$0].status == "failed" },
                                     live: running && last, waiting: asking && last,
                                     approval: approvalWaits && asking && last,
                                     turnStarted: Int(messages[first].turnStarted), turnEnded: Int(messages[end].turnEnded))
            for index in visible { runOf[index] = .process(group, first: index == first) }
        }
        start = end + 1
    }
    return messages.enumerated().map { index, message in
        switch message.role {
        case "user": return .user
        case "plan": return .checklist(working: message.id == planNow)
        case "next": return .next
        case "task": return .task
        case "subagent": return .subagent
        default: break
        }
        if app == "codex", let plan = codexPlan(raw, for: message) { return .codexPlan(plan) }
        if receipts[index] { return .receipt }
        if let role = runOf[index] { return role }
        if message.kind.contains("question") || message.kind.contains("approval") { return .question(approval: message.kind.contains("approval")) }
        if message.role == "event" { return .event }
        return .answer(afterUser: index > 0 && messages[index - 1].role == "user")
    }
}

/// What the page works out from its messages and the source's state: each message's role, the pictures sent with
/// messages, the cards waiting for an answer. Worked out again only when what each rests on changed; the state polls
/// (DeepSeek every 2.5 s), the ⋯ menu and the page's own taps redraw the page far more often (a long DeepSeek
/// conversation was slow to open and to use, 10-27). An unchanged array or state compares in no time.
final class TimelineMemo {
    struct Result {
        var roles: [TimelineRole] = []
        var pictures: [String: [SentPicture]] = [:]
        var cards: [InlineCard] = []
    }

    private var rolesFor: (messages: [Message], app: String, plan: JSONValue, running: Bool, asking: Bool, approving: Bool?, folds: StepFolds)?
    private var picturesFor: (messages: [Message], records: JSONValue)?
    private var cardsFor: (app: String, raw: JSONValue, catalog: AgentCatalogSnapshot)?
    private var result = Result()

    /// [app] is the source in use (roles read its plan), [cardsApp] the conversation's own (its cards); [catalog] is
    /// the AppModel's copy of the computer's assistants (a card's kind depends on whether it is a new one).
    func update(messages: [Message], app: String, cardsApp: String, raw: JSONValue, running: Bool, asking: Bool, approving: Bool? = nil,
                catalog: AgentCatalogSnapshot, folds: StepFolds) -> Result {
        // The roles read only Codex's plan from the state.
        let plan = app == "codex" ? raw["plan"] : .null
        if !(rolesFor.map { $0.messages == messages && $0.app == app && $0.plan == plan && $0.running == running && $0.asking == asking && $0.approving == approving && $0.folds === folds } ?? false) {
            result.roles = timelineRoles(messages, app: app, raw: raw, running: running, asking: asking, approving: approving, folds: folds)
            rolesFor = (messages, app, plan, running, asking, approving, folds)
        }
        let records = raw["images"]
        if !(picturesFor.map { $0.messages == messages && $0.records == records } ?? false) {
            result.pictures = sentPictures(messages: messages, records: records.array)
            picturesFor = (messages, records)
        }
        if !(cardsFor.map { $0.app == cardsApp && $0.raw == raw && $0.catalog == catalog } ?? false) {
            result.cards = inlineCards(app: cardsApp, raw: raw, catalog: catalog)
            cardsFor = (cardsApp, raw, catalog)
        }
        return result
    }
}

/// What a message's long press and buttons can do on the page.
struct MessageActions {
    var select: (Message) -> Void
    var expand: (Message) -> Void
    /// 本轮差异 of a step that changed files: the diff page by its reference.
    var diff: (String) -> Void = { _ in }
    /// 查看成果文件 under a DeepSeek deliverables message: 对话文件 for that message, by its id.
    var files: (String) -> Void = { _ in }
    /// 打开新建对话 under a Codex reply that made a conversation: that conversation, by its id.
    var thread: (String) -> Void = { _ in }
    /// A picture sent with a message: its small copy, or the whole one (true), as a file on this phone.
    var picture: (SentPicture, Bool) async -> URL? = { _, _ in nil }
    /// A picture in an answer's words (§6.1): the computer's thumb at about this width, as bytes.
    var thumb: ((FileRef, Int) async -> Data?)? = nil
    /// The answer's pictures in their order (§6.2), and the one a tap opened: the full-screen viewer.
    var pictures: (_ pictures: [FileRef], _ index: Int) -> Void = { _, _ in }
    /// A message's whole words, read from the computer first when the page cut it short (复制 · 选择文字 · 分享).
    var whole: (Message, @escaping (Message) -> Void) -> Void = { message, use in use(message) }
    /// 分享 of words read just now: the system share sheet.
    var share: (String) -> Void = { _ in }
    var busy: Bool
    var canSideChat = false
    var sideChat: (String) -> Void = { _ in }
    var say: (Message, Passage) -> SayTarget? = { _, _ in nil }
}

/// One message in the timeline (spec 4.3; Android TimelineItem). Equatable, used with .equatable(): a redraw of the
/// page leaves a message alone unless what it shows changed (10-27). [actions] and [fold] are left out of the
/// comparison; they do the same each time. Cards that read the model (next step, task, plan) follow it themselves.
struct TimelineItem: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var still
    let model: AppModel
    let message: Message
    let role: TimelineRole
    /// The source's state, for a role that reads it (TimelineRole.readsState); empty for the others.
    let raw: JSONValue
    /// Pictures sent with a user message, as the computer kept them.
    var pictures: [SentPicture] = []
    /// A run of steps: whether it is open (TimelineRole.isOpen); [fold] opens or closes a run by its key.
    var open = false
    /// model.busy for an item whose buttons wait while it is set (TimelineRole.waitsWhileBusy), else false: compared,
    /// so such an item is drawn again with [actions] as they are now.
    var busy = false
    var canSideChat = false
    var representedFiles: Set<String> = []
    var fold: (String, Bool) -> Void = { _, _ in }
    let actions: MessageActions

    /// Only the Sendable fields, so it may be called from any isolation (SwiftUI's own EquatableView).
    nonisolated static func == (lhs: TimelineItem, rhs: TimelineItem) -> Bool {
        lhs.message == rhs.message && lhs.role == rhs.role && lhs.raw == rhs.raw
            && lhs.pictures == rhs.pictures && lhs.open == rhs.open && lhs.busy == rhs.busy && lhs.canSideChat == rhs.canSideChat
            && lhs.representedFiles == rhs.representedFiles
    }

    var body: some View {
        switch role {
        case .receipt: EmptyView()
        case .user:
            VStack(alignment: .trailing, spacing: 0) {
                OriginLabel(message: message)
                    .padding(.trailing, 4)
                // The record has it, so it has arrived: nothing needs to be said below it.
                UserBubble(message: message, actions: actions, pictures: pictures)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 20)
        case .checklist(let working):
            ChecklistCard(message: message, working: working)
        case .next:
            NextStepCard(message: message, model: model)
        case .task:
            TaskCard(message: message, raw: raw, model: model)
        case .subagent:
            SubagentCard(message: message)
        case .codexPlan(let plan):
            CodexPlanCard(plan: plan, model: model)
        case .process(let group, let first):
            VStack(alignment: .leading, spacing: 0) {
                if first {
                    ProcessHeader(group: group, open: open) {
                        withAnimation(still ? nil : .easeOut(duration: 0.2)) { fold(group.key, !open) }
                    }
                }
                if open {
                    HStack(spacing: 0) {
                        Rectangle().fill(Palette.line).frame(width: 1)
                            .padding(.leading, 7)
                        ProcessStep(message: message, actions: actions)
                            .padding(.leading, 12)
                            .padding(.vertical, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(still ? .identity : .opacity)
                }
            }
            .padding(.top, first ? 16 : 0)
        case .question(let approval):
            VStack(alignment: .leading, spacing: 4) {
                Text(approval ? LK("批准请求") : LK("问题"))
                    .captionFont(.medium)
                    .foregroundStyle(Palette.askGo)
                MarkdownView(source: message.text)
            }
            .padding(.top, 16)
        case .event:
            Text(message.text)
                .captionFont()
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
        case .answer(let afterUser):
            AnswerBlock(message: message, actions: actions, representedFiles: representedFiles)
                .padding(.top, afterUser ? 20 : 16)
        }
    }
}

/// Kept in the scrollable transcript so a long update cannot displace the composer.
struct ProcessParagraph: View {
    let message: Message
    let actions: MessageActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: message.text)
                .bodyFont().fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .accessibilityIdentifier("page.progress")
            if message.truncated {
                Button(L("展开全文")) { actions.expand(message) }
                    .buttonStyle(PillStyle(kind: .text)).disabled(actions.busy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
    }
}

/// The fold's header: a light chevron and "处理过程 · N 步" (正在处理 while live, 需要你回答 while waiting).
private struct ProcessHeader: View {
    @Environment(\.newLook) private var newLook
    let group: ProcessGroup
    let open: Bool
    let toggle: () -> Void

    /// 0.6.4: a finished turn says how long it thought, from the record's own start and end.
    private var title: Text {
        // Nothing but lines a program put in: there are no steps to count.
        if group.steps == 0 { return Text(LK(group.approval ? "需要你批准" : group.waiting ? "需要你回答" : group.live ? "正在处理" : "处理过程")) }
        if group.approval { return Text("需要你批准 · \(group.steps) 步") }
        if group.waiting { return Text("需要你回答 · \(group.steps) 步") }
        if group.live { return Text("正在处理 · \(group.steps) 步") }
        if group.turnStarted > 0, group.turnEnded >= group.turnStarted {
            return Text(verbatim: IslandWords.thoughtLine(started: group.turnStarted, ended: group.turnEnded))
        }
        return Text("处理过程 · \(group.steps) 步")
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                if newLook { Image(systemName: "clock").foregroundStyle(.secondary) }
                title
                    .processFont()
                    .foregroundStyle(group.waiting && !newLook ? Palette.askGo : Palette.muted)
                    .monospacedDigit()
                if group.failed {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.danger)
                        .accessibilityLabel(Text("失败"))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .frame(minHeight: 44)
            .padding(.trailing, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(L(open ? "已展开" : "已收起")))
        .accessibilityIdentifier("page.process." + group.key)
    }
}

/// The expanded log keeps every action, including failed commands, full text and diff links.
private struct ProcessStep: View {
    let message: Message
    let actions: MessageActions

    private var title: String {
        let label = message.details["title"].string()
        return message.role == "tool" && !label.isEmpty ? label : message.text
    }

    var body: some View {
        let failed = message.status == "failed"
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if message.role == "tool" { mark.frame(width: 19) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title).processFont()
                        .foregroundStyle(failed ? Palette.danger : message.role == "tool" ? Palette.ink : Palette.muted)
                    if !message.text.isEmpty && message.text != title {
                        Text(verbatim: message.text).processFont().foregroundStyle(Palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                if failed { Text("失败").captionFont().foregroundStyle(Palette.danger) }
                else if let date = ProcessReading.eventDate(message) {
                    Text(date, format: .dateTime.hour().minute()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            ForEach(Array(message.details["changes"].array.enumerated()), id: \.offset) { _, change in
                let ref = change["ref"].string()
                Button { actions.diff(ref) } label: {
                    Text(LF("本轮差异：%@", change["path"].string()))
                        .processFont()
                        .foregroundStyle(ref.isEmpty ? Palette.muted : Palette.accent)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(ref.isEmpty)
            }
            if message.files?.isEmpty == false {
                Button("查看成果文件", systemImage: "doc.on.doc") { actions.files(message.id) }
                    .buttonStyle(PillStyle(kind: .text))
            }
            if message.truncated {
                Button(L("展开全文")) { actions.expand(message) }
                    .buttonStyle(PillStyle(kind: .text)).disabled(actions.busy)
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch message.status {
        case "running": ProcessPointer().accessibilityLabel(Text(verbatim: stepWord("now")))
        case "completed": Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel(Text(verbatim: stepWord("done")))
        case "failed": Image(systemName: "xmark").foregroundStyle(Palette.danger).accessibilityHidden(true)
        case "no_matches": Text("∅")
        default: Circle().fill(.secondary).frame(width: 6, height: 6)
        }
    }
}

/// The user's message (web .bub.user): accent with white text on light; #1E1E1E with #EEEEEE text and a #333 edge
/// on dark; 20 pt corners, 10 / 16 pt padding, at most 88% wide.
struct UserBubble: View {
    let message: Message
    let actions: MessageActions
    /// Pictures sent with it, from the computer's copies (web codex-ui.js renderImages).
    var pictures: [SentPicture] = []
    @Environment(\.newLook) private var newLook
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        bubble.frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var bubble: some View {
        let dark = scheme == .dark
        let ink = newLook ? Color.primary : Palette.onBubble
        let fill = newLook ? Look.pair(0xF1F0EE, 0x252421) : Palette.bubble
        // With its pictures shown, their marks go from the words: Claude's [图片] prefix and DeepSeek's [N 张图片]
        // suffix (11-26: a message may carry its own pictures too, handoff §3.2).
        let words = pictures.isEmpty ? message.text : wordsWithoutPictureMarks(message.text)
        return TrailingFraction(fraction: 0.88) {
            let content = VStack(alignment: .leading, spacing: 8) {
                if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MarkdownView(source: words,
                                 look: MarkdownLook(link: dark || newLook ? Palette.accent : .white, code: dark || newLook ? Palette.codeFill : .white.opacity(0.18), onBubble: !newLook),
                                 fill: false)
                        .foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !pictures.isEmpty {
                    SentPictureGrid(pictures: pictures, load: actions.picture)
                }
                // A long message the page cut short: 展开全文 inside the bubble (web .bub.user .message-actions).
                if message.truncated {
                    Button { actions.expand(message) } label: {
                        Text(message.length > 0 ? LF("展开全文（%lld 字）", message.length) : L("展开全文"))
                            .captionFont()
                            .foregroundStyle(ink)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .background(ink.opacity(0.18), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(actions.busy)
                    .opacity(actions.busy ? 0.35 : 1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(newLook ? Color.clear : Palette.bubbleEdge, lineWidth: 1))
            if newLook {
                content.holdToSay(after: 0.38) { _ in
                    HoldTarget(id: message.id + "|me", what: nil, name: String(words.prefix(20)),
                               actions: actions.held(message), radius: 20)
                }
            } else {
                content
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contextMenu { MessageMenu(message: message, actions: actions, shown: { $0 }) }
            }
        }
    }
}

/// What was sent from here and the record does not show yet, and below it where it stands: the one place that says so (Android
/// SentBubble). When nobody knows whether the computer got it, what can be done about that is there too; nothing is sent again
/// by itself.
struct SentBubble: View {
    let model: AppModel
    let record: Submission
    let actions: MessageActions
    /// 移除 asks first: it takes the copy off the phone only (handoff 11-26 §3.1 point 4).
    @State private var removing = false

    var body: some View {
        let chat = model.conversation
        VStack(alignment: .trailing, spacing: 4) {
            UserBubble(message: Message(id: record.request, role: "user", text: record.text), actions: actions)
            if record.label == "提交中" {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    words(sendingSeconds(createdMs: record.created, now: context.date))
                }
            } else {
                words(0)
            }
            if inDoubt(record) { recovery(chat) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .alert("只从手机上去掉这条？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { chat.dismiss(record) }
        } message: {
            Text("只从手机上去掉这条。如果电脑其实收到了，它仍会出现在对话里。")
        }
    }

    private func words(_ seconds: Int) -> some View {
        Text(verbatim: sendWords(record, Labels.sourceName(record.app, catalog: model.catalog), seconds: seconds))
            .captionFont()
            .foregroundStyle(inDoubt(record) ? Palette.warning : Palette.muted)
            .padding(.trailing, 4)
    }

    @ViewBuilder
    private func recovery(_ chat: ChatModel) -> some View {
        // The computer answered that it does not know: an older one, or one that cannot read its own list.
        let unknown = chat.mayBeMissing(record), checking = chat.checking.contains(record.request), free = chat.draft.isEmpty
        let note = chat.checkNotes[record.request].map(checkResultSentence) ?? (unknown ? L("电脑查不到这条的记录，可能没收到。") : "")
        if !note.isEmpty { aside(note) }
        HStack(spacing: 2) {
            Button(LK(checking ? "正在核对…" : "核对")) { chat.check(record) }
                .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                .disabled(chat.submitting || checking)
                .accessibilityLabel(Text("核对电脑收到这条没有"))
            if unknown {
                Button("恢复草稿") { chat.restoreAndRemove(record) }
                    .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                    .disabled(chat.submitting || !free)
            }
            Button("移除") { removing = true }
                .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                .accessibilityLabel(Text("移除这条待确认的记录"))
        }
        if unknown, !free { aside(L("输入框里有字，先清空才能恢复")) }
    }

    private func aside(_ text: String) -> some View {
        Text(verbatim: text)
            .captionFont()
            .foregroundStyle(Palette.muted)
            .multilineTextAlignment(.trailing)
            .padding(.trailing, 4)
    }
}

/// Pictures sent with a message, from the computer's copies (web .sent-images): 110 × 100 with 14 pt corners, two to
/// a row; a tap opens the whole picture in Quick Look.
private struct SentPictureGrid: View {
    let pictures: [SentPicture]
    let load: (SentPicture, Bool) async -> URL?
    @State private var looking: URL?

    var body: some View {
        let rows = stride(from: 0, to: pictures.count, by: 2).map { Array(pictures[$0..<min($0 + 2, pictures.count)]) }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row) { picture in
                        SentPictureTile(picture: picture, load: load) { looking = $0 }
                    }
                }
            }
        }
        .quickLookPreview($looking)
    }
}

private struct SentPictureTile: View {
    @Environment(\.newLook) private var newLook
    private var ink: Color { newLook ? .primary : Palette.onBubble }
    let picture: SentPicture
    let load: (SentPicture, Bool) async -> URL?
    let open: (URL) -> Void
    @State private var image: UIImage?
    @State private var opening = false

    var body: some View {
        Button {
            guard !opening else { return }
            opening = true
            Task {
                if let whole = await load(picture, true) { open(whole) }
                opening = false
            }
        } label: {
            // The picture fills the tile and is cut to it, so it neither grows the tile nor reaches past it.
            Color.clear
                .frame(width: 110, height: 100)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 20))
                            .foregroundStyle(ink.opacity(0.7))
                    }
                }
                .overlay {
                    if opening {
                        ProgressView()
                            .tint(ink)
                    }
                }
                .background(ink.opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(LF("查看 %@", picture.name)))
        // Drawn small from the computer's copy, away from the screen.
        .task(id: picture.id) {
            guard image == nil, let small = await load(picture, false) else { return }
            image = await UIImage(contentsOfFile: small.path)?.byPreparingThumbnail(ofSize: CGSize(width: 220, height: 200))
        }
    }
}

/// An answer: open text, no card (web .bub.assistant). Its long-press preview shows only the first lines.
private struct AnswerBlock: View {
    let message: Message
    let actions: MessageActions
    let representedFiles: Set<String>
    @Environment(\.newLook) private var newLook
    @State private var passages = Passages()
    @State private var width: CGFloat = 0

    private func target(_ point: CGPoint) -> HoldTarget? {
        guard let passage = passages.at(point.y) else { return nil }
        let part = CGRect(x: -6, y: passage.top - 4, width: width + 12, height: passage.height + 8)
        return HoldTarget(id: message.id + "|" + passage.place, what: actions.say(message, passage),
                          name: String(passage.text.prefix(20)), actions: actions.held(message, passage: passage),
                          part: part, radius: 8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OriginLabel(message: message)
            // The answer's pictures, in its order, for the viewer a tap opens (§6.2).
            let pictures = messagePictures(message)
            let openPicture: (FileRef) -> Bool = { file in
                guard let index = pictures.firstIndex(where: { $0.id == file.id }) else { return false }
                actions.pictures(pictures, index)
                return true
            }
            if newLook {
                MarkdownView(source: message.text, files: message.files, notes: message.fileNotes,
                             thumb: actions.thumb, openPicture: openPicture, passages: passages)
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .holdToSay(after: 0.38) { point in target(point) }
            } else {
                MarkdownView(source: message.text, files: message.files, notes: message.fileNotes,
                             thumb: actions.thumb, openPicture: openPicture)
                    .contentShape(Rectangle())
                    .contextMenu {
                        // Copied and shared as shown, without Codex's own notes.
                        MessageMenu(message: message, actions: actions, shown: { MarkdownReader.tidy($0) })
                    } preview: {
                        MarkdownView(source: message.text)
                            .foregroundStyle(Palette.ink)
                            .padding(16)
                            .frame(width: 320, alignment: .topLeading)
                            .frame(maxHeight: 360, alignment: .top)
                            .clipped()
                            .background(Palette.page)
                    }
            }
            // The files this answer names that are not drawn where it put them (§6.1): a line each, at most five.
            AnswerFileStrip(message: message, representedFiles: representedFiles,
                            thumb: actions.thumb, openPicture: openPicture) { actions.files($0) }
            // A conversation the reply made (web remote.html renderAssistantText): a button each under the text.
            ForEach(Array(MarkdownReader.createdThreads(message.text).enumerated()), id: \.offset) { _, thread in
                if thread.ready {
                    Button { actions.thread(thread.id) } label: {
                        Label("打开新建对话", systemImage: "bubble.left.and.bubble.right")
                            .buttonFont()
                            .foregroundStyle(Palette.selectedInk)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Palette.selectedFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(actions.busy)
                    .padding(.top, 12)
                } else {
                    Text("新对话正在准备中")
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 12)
                }
            }
            // The files DeepSeek presented as the turn's result (Android 1.0.2), to open or save.
            if message.kind == "deliverables" {
                Button("查看成果文件", systemImage: "doc.on.doc") { actions.files(message.id) }
                    .buttonStyle(PillStyle(kind: .text))
            }
            if message.truncated {
                Button(message.length > 0 ? LF("展开全文（%lld 字）", message.length) : L("展开全文")) { actions.expand(message) }
                    .buttonStyle(PillStyle(kind: .text))
                    .disabled(actions.busy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension MessageActions {
    /// Only the passage is already complete. Whole answers lose the assistant's private notes, as in the old menu.
    func held(_ message: Message, passage: Passage? = nil) -> [HoldAction] {
        var menu: [HoldAction] = []
        if let passage {
            menu.append(HoldAction(id: "copy", title: L("拷贝这段"), symbol: "doc.on.doc") {
                UIPasteboard.general.string = passage.text
            })
        }
        menu.append(HoldAction(id: "copyAll", title: L("拷贝整条"), symbol: "doc.on.clipboard") {
            whole(message) { UIPasteboard.general.string = passage == nil ? $0.text : MarkdownReader.tidy($0.text) }
        })
        menu.append(HoldAction(id: "select", title: L("选几个字"), symbol: "selection.pin.in.out") {
            select(message)
        })
        menu.append(HoldAction(id: "share", title: L("分享"), symbol: "square.and.arrow.up") {
            whole(message) { share(passage == nil ? $0.text : MarkdownReader.tidy($0.text)) }
        })
        return menu
    }
}

/// 复制 · 选择文字 · 分享 (web message menu, static/reading-ui.js): a message the page cut short is read whole first.
private struct MessageMenu: View {
    let message: Message
    let actions: MessageActions
    /// The words as copied and shared: an answer's without Codex's own notes.
    let shown: (String) -> String

    var body: some View {
        Button("复制", systemImage: "doc.on.doc") {
            actions.whole(message) { UIPasteboard.general.string = shown($0.text) }
        }
        Button("选择文字", systemImage: "selection.pin.in.out") { actions.select(message) }
        if message.truncated {
            Button("分享", systemImage: "square.and.arrow.up") {
                actions.whole(message) { actions.share(shown($0.text)) }
            }
        } else {
            ShareLink(item: shown(message.text)) {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
        if actions.canSideChat {
            Button("侧边提问", systemImage: "bubble.left.and.text.bubble.right") {
                actions.whole(message) { actions.sideChat(shown($0.text)) }
            }
        }
    }
}

/// Places its one view at the trailing edge, at most [fraction] of the offered width (the bubble's 88%).
struct TrailingFraction: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let width = proposal.width ?? .infinity
        let limit = width.isFinite ? width * fraction : nil
        let size = view.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        return CGSize(width: width.isFinite ? width : size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = view.sizeThatFits(ProposedViewSize(width: bounds.width * fraction, height: nil))
        view.place(at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY), proposal: ProposedViewSize(size))
    }
}
