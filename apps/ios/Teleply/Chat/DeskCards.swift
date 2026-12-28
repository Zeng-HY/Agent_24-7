import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * The open conversation as the computer keeps it (Android DeskChatUi.kt): what stands above the input, the card that waits
 * for an answer, and the model and permission buttons. What they say is worked out in TeleplyModel (DeskPage.swift).
 */

// A task scheduled by a tap must not follow a switch to another computer.
extension AppModel {
    func deskAction(_ owner: Int, _ work: @escaping (DeskLink) async -> DeskOutcome) {
        onDesk { desk in
            guard desk.bindingID == owner else { return DeskOutcome(false) }
            return await work(desk)
        }
    }
}

// MARK: Above the input

/// The question that waits or the turn that runs, and under it the words the assistant has not read yet.
struct DeskAbove: View {
    @Environment(\.newLook) private var newLook
    let model: AppModel
    let rec: DeskRecord
    /// The waiting card is on the screen: the question is said there and nowhere else, and here stands how far the turn is.
    let seen: Bool
    /// To the waiting card.
    let onAsk: () -> Void

    var body: some View {
        if rec.state == "waiting", !((newLook || seen) && !rec.cards.isEmpty) {
            DeskAsk(model: model, rec: rec, onAsk: onAsk)
        } else if !newLook, rec.works {
            DeskPill(model: model, rec: rec)
        }
        DeskWaiting(model: model, rec: rec)
            .id([String(model.desk.bindingID), rec.key, rec.turn])
    }
}

/// The square that stops the turn that runs.
struct DeskStop: View {
    let model: AppModel
    let rec: DeskRecord
    let ink: Color

    var body: some View {
        let owner = model.desk.bindingID
        Button {
            model.deskAction(owner) { await $0.stop(rec.key, turn: rec.turn) }
        } label: {
            ZStack {
                Circle().fill(ink.opacity(0.18)).frame(width: 28, height: 28)
                RoundedRectangle(cornerRadius: 2).fill(ink).frame(width: 10, height: 10)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.9))
        .accessibilityLabel(Text("停下"))
    }
}

/// Something waits for an answer, and its card is not on the screen: a tap goes there. The square ends the turn instead.
private struct DeskAsk: View {
    @Environment(\.newLook) private var newLook
    let model: AppModel
    let rec: DeskRecord
    let onAsk: () -> Void
    @State private var late = false

    var body: some View {
        let name = Labels.sourceName(rec.app, catalog: model.catalog)
        // The question itself may come a moment after the word that one waits. One that never comes is answered on the computer.
        let go = rec.cards.isEmpty ? (late ? "电脑上打开 ›" : "") : "去回答 ›"
        HStack(spacing: 0) {
            Button {
                if !rec.cards.isEmpty { onAsk() } else if late { model.workspace.openOnComputer() }
            } label: {
                HStack(spacing: 10) {
                    DeskDot(kind: .waiting)
                    Text(verbatim: DeskWords.bar(rec, name))
                        .noteFont()
                        .foregroundStyle(Palette.noteInk)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !go.isEmpty {
                        Text(LK(go))
                            .noteFont(.semibold)
                            .foregroundStyle(Palette.askGo)
                            .fixedSize()
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, rec.canStop ? 2 : 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(PressScaleStyle())
            if !newLook, rec.canStop, !rec.stopping { DeskStop(model: model, rec: rec, ink: Palette.noteInk) }
        }
        .background(Palette.noteFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task(id: rec.key + (rec.cards.isEmpty ? "|" + rec.turn : "")) {
            late = false
            guard rec.cards.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(1_500))
            if !Task.isCancelled { late = true }
        }
    }
}

/// The one card of a running turn, always in the same place above the input: what it does now, which step that is, how long it
/// has been at it, and the square that stops it. A tap unfolds the steps of its plan in place. It never comes twice.
private struct DeskPill: View {
    let model: AppModel
    let rec: DeskRecord
    /// The turn whose steps are unfolded.
    @State private var unfolded = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let light = Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255)
    private static let dark = Color(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255)
    private static let darker = Color(red: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255)

    var body: some View {
        let turn = rec.key + "|" + rec.turn
        let open = rec.plan != nil && unfolded == turn
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { unfolded = open ? "" : turn }
                } label: {
                    line(open)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(rec.plan != nil)
                .accessibilityRemoveTraits(rec.plan == nil ? .isButton : [])
                .accessibilityValue(Text(L(rec.plan == nil ? "" : open ? "已展开" : "已收起")))
                if rec.canStop, !rec.stopping { DeskStop(model: model, rec: rec, ink: Self.light) }
            }
            if open, let plan = rec.plan { steps(plan) }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .background(scheme == .dark ? Self.darker : Self.dark, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func line(_ open: Bool) -> some View {
        let name = Labels.sourceName(rec.app, catalog: model.catalog), offset = model.desk.book.offset
        return HStack(spacing: 10) {
            ring
            TimelineView(.periodic(from: Date.now, by: 30)) { context in
                let say = DeskWords.pill(rec, name, unfolded: open, now: Int64(context.date.timeIntervalSince1970 * 1_000) + offset)
                HStack(spacing: 10) {
                    Text(verbatim: say.words)
                        .smallBodyFont()
                        .foregroundStyle(Self.light)
                        .lineLimit(open ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                    if !say.side.isEmpty {
                        Text(verbatim: say.side)
                            .captionFont()
                            .foregroundStyle(Self.light.opacity(0.65))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.trailing, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var ring: some View {
        if let plan = rec.plan, !rec.stopping {
            ZStack {
                Circle().stroke(Self.light.opacity(0.25), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(plan.done) / CGFloat(plan.total))
                    .stroke(Self.light, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
        } else if rec.state == "waiting" {
            Circle().fill(Self.light).frame(width: 8, height: 8).frame(width: 14, height: 14)
        } else {
            DeskRing(size: 14, color: Self.light)
        }
    }

    @ViewBuilder
    private func steps(_ plan: DeskPlan) -> some View {
        let list = VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(plan.items.enumerated()), id: \.offset) { _, step in
                let state = stepState(step.state), here = state == "now"
                let mark: (symbol: String, size: CGFloat) = switch state {
                case "done": ("checkmark", 11)
                case "failed": ("xmark", 11)
                case "skipped": ("minus", 11)
                default: ("circle.fill", here ? 8 : 6)
                }
                let ink: Color = state == "failed" ? Color(red: 1, green: 0x9A / 255, blue: 0x9A / 255) : Self.light.opacity(here ? 1 : 0.7)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: mark.symbol)
                        .font(.system(size: mark.size, weight: .semibold))
                        .foregroundStyle(state == "todo" ? Self.light.opacity(0.4) : ink)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(verbatim: step.text)
                        .smallBodyFont(here ? .medium : .regular)
                        .foregroundStyle(state == "failed" ? Self.light : ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The mark alone would leave one guessing: it says so.
                    if state == "failed" || state == "skipped" {
                        Text(verbatim: stepWord(state))
                            .captionFont()
                            .foregroundStyle(ink)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: step.text + DeskWords.colon + stepWord(state)))
            }
        }
        .padding(.trailing, 8)
        .padding(.bottom, 12)
        // Many steps scroll in a window of their own, or the card would push the conversation off the screen.
        if plan.items.count > (typeSize.isAccessibilitySize ? 2 : 6) {
            ScrollView { list }.frame(height: 260)
        } else {
            list
        }
    }
}

/// What was said to it and it has not read yet. One it reads with its next step only says so; one that waits for the end of
/// the turn can be given at once; one left over from a stopped turn is sent, or thrown away.
private struct DeskWaiting: View {
    let model: AppModel
    let rec: DeskRecord
    @State private var going: Set<String> = []
    private struct Command {
        let item: DeskQueued
        let turn: String
        let key: ChatKey
    }
    @State private var ending: Command?

    var body: some View {
        let chat = model.conversation, name = Labels.sourceName(rec.app, catalog: model.catalog)
        if !rec.queue.isEmpty || chat.killNote != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rec.queue) { words in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: words.text)
                            .smallBodyFont()
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                        // What becomes of it, and its buttons beside that; below it where the letters are too large.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 0) {
                                why(words)
                                Spacer(minLength: 8)
                                buttons(words)
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                why(words)
                                HStack(spacing: 0) { buttons(words) }
                            }
                        }
                    }
                }
                if let note = chat.killNote {
                    Text(L(note))
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .contain)
            .alert("结束这条命令？", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { command in
                Button("取消", role: .cancel) {}
                Button("结束命令", role: .destructive) {
                    guard chat.key == command.key, chat.control.turn == command.turn, current(command.item) else { return }
                    chat.killCommand()
                }
            } message: { _ in
                Text(LF("%@ 正在跑的这条命令会被结束，它的结果作废；你的话会马上交给 %@。", name, name))
            }
        }
    }

    private func why(_ words: DeskQueued) -> some View {
        Text(verbatim: DeskWords.why(words))
            .noteFont()
            .foregroundStyle(Palette.muted)
    }

    @ViewBuilder
    private func buttons(_ words: DeskQueued) -> some View {
        let chat = model.conversation, held = words.moment == "held"
        if words.moment != "step", words.can.contains("now") {
            Button(LK(held ? "现在发" : "现在就给")) { give(words) }
                .buttonStyle(PillStyle(kind: .text, minHeight: 44))
                .disabled(going.contains(words.id))
        }
        if words.can.contains("drop") {
            Button(LK(held ? "不要了" : "撤回")) {
                guard current(words), going.insert(words.id).inserted else { return }
                model.takeBack(rec.key, words) { going.remove(words.id) }
            }
            .buttonStyle(PillStyle(kind: .text, minHeight: 44))
            .disabled(going.contains(words.id))
        }
        if words.moment == "step", chat.control.canKillCommand, let key = chat.key {
            Button("结束这条命令，马上插话") {
                if current(words) { ending = Command(item: words, turn: chat.control.turn, key: key) }
            }
            .buttonStyle(PillStyle(kind: .text, minHeight: 44))
            .disabled(chat.killing)
        }
    }

    private func current(_ words: DeskQueued) -> Bool {
        guard let live = model.desk.record(of: model.conversation.key) else { return false }
        return live.key == rec.key && live.turn == rec.turn && live.queue.contains(words)
    }

    private func give(_ words: DeskQueued) {
        guard current(words), going.insert(words.id).inserted else { return }
        let key = model.conversation.key
        model.onDesk { desk in
            defer { going.remove(words.id) }
            guard key == model.conversation.key, current(words) else { return DeskOutcome(false) }
            let outcome = await desk.queued(rec.key, words.id, now: true)
            // Left over from a stopped turn, it goes out as a new message of the computer's: this phone's copy is done with.
            if outcome.ok, key == model.conversation.key, words.moment == "held", !words.rid.isEmpty,
               let sent = model.conversation.submissions.first(where: { $0.request == words.rid }) {
                model.conversation.dismiss(sent)
            }
            return outcome
        }
    }
}

// MARK: The card that waits

/// The question, approval or finished plan that waits, where it was asked: at the end of the conversation. One card stands,
/// the others are counted.
struct DeskCardStage: View {
    let model: AppModel
    let rec: DeskRecord
    /// The one on the screen stays while it stands, whatever else is asked meanwhile.
    @State private var standing = ""
    @Environment(\.newLook) private var newLook

    var body: some View {
        if let card = rec.cards.first(where: { $0.qid == standing }) ?? rec.cards.first {
            let owner = model.desk.bindingID
            let view = DeskCardView(model: model, rec: rec, card: card, more: rec.cards.count - 1, owner: owner, half: DeskHalf(card))
                .id([String(owner), rec.key, card.qid, card.id])
            Group {
                if card.kind == "approval" { view.guideTip(.approval) } else { view }
            }
            .padding(.top, newLook ? 0 : 16)
            .onChange(of: card.qid, initial: true) { standing = card.qid }
        }
    }
}

/// One card for all assistants. A question with one answer is answered by the tap; several are put together first.
private struct DeskCardView: View {
    let model: AppModel
    let rec: DeskRecord
    let card: DeskCard
    /// How many stand behind it.
    let more: Int
    let owner: Int
    @State var half: DeskHalf
    @TapGuard private var tap
    @State private var born = Date()
    @State private var sure = ""
    @State private var whole = false
    @Environment(\.newLook) private var newLook
    @Environment(PageConfirmation.self) private var confirmation
    @State private var buttonID = UUID()
    @State private var handFrame = CGRect.zero
    @Environment(\.colorScheme) private var scheme

    /// It has only just come: a tap now was meant for what stood there before.
    private var young: Bool { Date().timeIntervalSince(born) <= DeskAnswers.deaf }
    private var idle: Bool { card.sending.isEmpty && !rec.needsCheck(model.desk) }

    private func say(_ words: DeskSay, danger: Bool = false) {
        guard idle, !young else { return }
        confirmation.clear()
        if danger && sure != words.mark {
            sure = words.mark
            return
        }
        sure = ""
        model.deskAction(owner) { desk in
            guard let key = model.conversation.key, desk.record(of: key)?.key == rec.key else { return DeskOutcome(false) }
            let result = await desk.answer(rec.key, card.qid, words, pendingID: card.id)
            // DemoDesk commits a refusal and its reply together. Its desk feed retires the card,
            // but synthetic chats have no message stream to bring that reply into the open page.
            if result.ok, model.fixture, model.carriesHome, card.kind == "approval", words.option == "deny",
               desk.bindingID == owner, model.conversation.key == key, desk.record(of: key)?.turn == rec.turn,
               model.screen == .reading, !model.busy, !model.expired, model.anchor == nil {
                model.latest()
            }
            return model.conversation.key == key && owner == desk.bindingID ? result : DeskOutcome(false)
        }
    }

    private func short(_ face: DeskFace) -> Bool {
        !newLook && face.short && !face.questions[0].options.contains(where: \.danger)
    }

    var body: some View {
        let told = card.kind == "plan_choice" && saidAlready(card.detail, model.messages)
        let face = DeskFace(card, more: more, half: half, told: told)
        VStack(alignment: .leading, spacing: 10) {
            if !face.say.isEmpty || !face.note.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if newLook, card.kind == "approval" {
                        Image(systemName: "terminal").foregroundStyle(.secondary)
                    }
                    Text(verbatim: L(face.say))
                        .scaledFont(newLook && card.kind != "approval" ? 20 : 15, .medium, relativeTo: .callout, lineHeight: 1.6)
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    if !face.note.isEmpty {
                        Text(verbatim: face.note)
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                            .fixedSize()
                    }
                }
            }
            if !face.body.isEmpty {
                Text(verbatim: face.body)
                    .processFont()
                    .foregroundStyle(Palette.muted)
            }
            if !face.detail.isEmpty { detail(face.detail) }
            if card.kind == "approval", !card.cwd.isEmpty {
                Text(verbatim: card.cwd)
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if newLook, let options = DeskWords.quick(card),
               let question = face.questions.first, options.allSatisfy(\.description.isEmpty) {
                actionRow(options)
                if face.box(question, card) { box(question) }
            } else {
                ForEach(face.questions) { question in
                    VStack(alignment: .leading, spacing: 8) { part(question, face) }
                }
                if let hand = card.hand { handButton(hand) }
            }
            let gather = face.gather && !face.questions.isEmpty, quiet = !short(face) && !card.skip.isEmpty
            if gather || quiet || !card.nav.isEmpty || !card.answerable || card.textWhere == "vendor_app" {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { tools(face, gather, quiet) }
                    VStack(alignment: .leading, spacing: 8) { tools(face, gather, quiet) }
                }
            }
            if !card.answerable {
                Text(LF("这个要在电脑上的 %@ 里回答。", Labels.sourceName(rec.app, catalog: model.catalog)))
                    .noteFont()
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, newLook ? 4 : 16)
        .padding(.vertical, newLook ? 0 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(newLook ? Color.clear : Palette.noteFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .disabled(!idle)
        .onChange(of: card.hand) { confirmation.clear(buttonID) }
        .onChange(of: idle) { confirmation.clear(buttonID) }
        .onDisappear { confirmation.clear(buttonID) }
        .task(id: sure) {
            guard !sure.isEmpty else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { sure = "" }
        }
        .onChange(of: half) { sure = "" }
        .onChange(of: card.sending) { sure = "" }
    }

    private func actionRow(_ options: [DeskOption]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions(options) }
            VStack(alignment: .trailing, spacing: 8) { actions(options) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 6)
    }

    @ViewBuilder private func actions(_ options: [DeskOption]) -> some View {
        ForEach(options) { option in
            let primary = !option.danger && (card.hand.map { $0.optionKey == option.key } ?? (card.kind != "approval" && option.key == options.first(where: { !$0.danger })?.key))
            let title = sure == option.key ? LF("再点一次，%@", L(option.label)) : L(option.label)
            Button(action: tap { say(DeskSay(option: option.key), danger: option.danger) }) {
                HStack(spacing: 5) {
                    if card.sending == option.key { ProgressView() }
                    else if primary { Image(systemName: "checkmark") }
                    Text(verbatim: title).font(.body.weight(.semibold))
                }
                .padding(.horizontal, 14).frame(minHeight: 50)
                .foregroundStyle(option.danger ? Color.red : primary ? Color(uiColor: .systemBackground) : Color.primary)
                .background(primary ? Color.primary : Color.primary.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        if let hand = card.hand { handButton(hand) }
    }

    private func handButton(_ hand: DeskHand) -> some View {
        let armed = confirmation.matches(buttonID)
        let words = DeskSay(hand: hand, confirmed: hand.confirm)
        return Button(action: tap {
            guard idle, !young, let live = model.desk.record(of: model.conversation.key),
                  live.key == rec.key, live.cards.contains(where: { $0.id == card.id && $0.qid == card.qid && $0.hand == hand }) else { return }
            if hand.confirm && !confirmation.matches(buttonID) {
                sure = ""
                confirmation.arm(buttonID, inside: handFrame)
                return
            }
            say(words)
        }) {
            HStack(spacing: 6) {
                if card.sending == words.mark { ProgressView().tint(.black) }
                else { Image(systemName: "checkmark.shield") }
                Text(verbatim: armed ? L("再点一次") : hand.label)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(Gilt.gold, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("page.answer.hand")
        .accessibilityHint(Text("允许这一步，并更改这条对话以后的权限"))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            handFrame = rect
            confirmation.move(buttonID, to: rect)
        }
    }

    /// What the card is about. A plan is prose, and only its beginning shows at first, for the answers stand under it; a
    /// command or the names of files stand as they are, the first twelve lines.
    @ViewBuilder
    private func detail(_ text: String) -> some View {
        if card.kind == "plan_choice" {
            MarkdownView(source: text)
                .frame(maxHeight: whole ? nil : 260, alignment: .top)
                .clipped()
            Button(LK(whole ? "收起计划" : "展开完整计划")) { whole.toggle() }
                .buttonStyle(PillStyle(kind: .text, minHeight: 44))
        } else {
            let lines = text.components(separatedBy: "\n")
            Text(verbatim: whole ? text : lines.prefix(12).joined(separator: "\n"))
                .scaledFont(newLook ? 17 : 13, design: .monospaced, lineHeight: 1.4)
                .foregroundStyle(Palette.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(newLook ? 0 : 10)
                .background(newLook ? Color.clear : Palette.sheet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if lines.count > 12 {
                Button(whole ? L("收起") : LF("展开全部 %lld 行", lines.count)) { whole.toggle() }
                    .buttonStyle(PillStyle(kind: .text, minHeight: 44))
            }
        }
    }

    @ViewBuilder
    private func part(_ question: DeskQuestion, _ face: DeskFace) -> some View {
        if face.many {
            Text(verbatim: question.text.isEmpty ? question.header : question.text)
                .scaledFont(15, .medium, relativeTo: .callout, lineHeight: 1.6)
                .foregroundStyle(Palette.ink)
        }
        if face.many || question.multi {
            ForEach(question.options) { option in
                OptionCard(title: L(option.label), detail: option.description, selected: half.has(question, option), enabled: idle, multiple: question.multi) {
                    if !young { half.tap(question, option) }
                }
            }
        } else if short(face) {
            DeskAnswers(card: card, options: question.options) { say(DeskSay(option: $0)) }
        } else {
            ForEach(question.options) { choice($0) }
        }
        if face.box(question, card) { box(question) }
    }

    /// An answer that comes with an explanation: a line of its own, the tap is the answer.
    private func choice(_ option: DeskOption) -> some View {
        let going = card.sending == option.key
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button(action: tap { say(DeskSay(option: option.key), danger: option.danger) }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    let label = L(option.label)
                    let title = sure == option.key && idle ? LF("再点一次，%@", label) : label
                    Text(verbatim: label)
                        .opacity(title == label ? 1 : 0)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .overlay(alignment: .leading) {
                            if title != label { Text(verbatim: title).lineLimit(2).minimumScaleFactor(0.6) }
                        }
                        .accessibilityLabel(Text(verbatim: title))
                        .buttonFont()
                        .foregroundStyle(option.danger ? Palette.danger : Palette.ink)
                    if !option.description.isEmpty {
                        Text(verbatim: option.description)
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if going { DeskRing(size: 14, color: Palette.muted) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .background(Palette.sheet, in: shape)
            .overlay { shape.stroke(scheme == .dark ? Palette.controlBorder : Palette.line, lineWidth: 1) }
            .contentShape(shape)
            .opacity(idle || going ? 1 : 0.5)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!idle)
    }

    private func box(_ question: DeskQuestion) -> some View {
        let words = Binding(get: { half.text(question) }, set: { half.write(question, $0) })
        let hint = question.secret ? "写在这里，不会显示出来" : question.options.isEmpty ? "写你的回答" : "也可以自己写"
        return Group {
            if question.secret {
                SecureField("", text: words, prompt: Text(LK(hint)).foregroundStyle(Palette.muted))
            } else {
                TextField("", text: words, prompt: Text(LK(hint)).foregroundStyle(Palette.muted), axis: .vertical)
                    .lineLimit(1...4)
            }
        }
        .fieldBox(multiline: !question.secret)
        .disabled(!idle)
        .accessibilityLabel(Text(LK(hint)))
    }

    @ViewBuilder
    private func tools(_ face: DeskFace, _ gather: Bool, _ quiet: Bool) -> some View {
        if gather {
            let danger = face.questions.contains { question in
                question.options.contains { $0.danger && half.has(question, $0) }
            }
            let title = danger && !sure.isEmpty ? LF("再点一次，%@", L("就这样")) : L("就这样")
            Button(idle ? title : L("正在送…"), action: tap { say(half.say(card), danger: danger) })
                .buttonStyle(PillStyle(kind: .primary))
                .disabled(!idle || !face.questions.allSatisfy { half.done($0) })
        }
        if card.answerable {
            // Claude's own card has pages: these only turn them.
            ForEach(card.nav) { page in
                Button(LK(page.label), action: tap { say(DeskSay(option: page.key)) })
                    .buttonStyle(PillStyle())
                    .disabled(!idle)
            }
            if card.textWhere == "vendor_app" {
                Button("想自己写？电脑上打开") { model.workspace.openOnComputer() }
                    .buttonStyle(PillStyle(kind: .text))
            }
        } else {
            Button("电脑上打开") { model.workspace.openOnComputer() }
                .buttonStyle(PillStyle())
        }
        if quiet { DeskSkip(card: card) { say(DeskSay(option: $0)) } }
    }
}

// MARK: Model and permission

/// The model and permission buttons, from what the computer offers for this very conversation. A choice counts at once; when
/// it does not, the menu says from when.
struct DeskChips: View {
    let model: AppModel
    let rec: DeskRecord
    let narrow: Bool
    let owner: Int
    /// The permission that asks before it is taken.
    @State private var asking: DeskValue?

    var body: some View {
        let menu = model.desk.choices(rec.key)
        let words = deskModelWords(rec, saved: model.workspace.saved)
        Menu {
            models(menu)
        } label: {
            ChipLabel(text: words, narrow: narrow)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The system turns a menu that opens upward around; the models stay first.
        .menuOrder(.fixed)
        .accessibilityLabel(Text("模型：\(words)"))
        if let permission = rec.pick("permission") {
            Menu {
                permissions(menu, permission)
            } label: {
                ChipLabel(text: permission.label, selected: permission.value == "plan", narrow: narrow)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .menuOrder(.fixed)
            .accessibilityLabel(Text("权限：\(permission.label)"))
            .alert(LF("确认改成「%@」？", asking?.label ?? ""), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { value in
                Button("取消", role: .cancel) {}
                Button("确认选择此权限") {
                    guard model.desk.choices(rec.key)?.permissions.contains(value) == true else { return }
                    choose(["permission": DeskPick(value.value, value.label)], confirmed: true)
                }
            } message: { value in
                Text(verbatim: value.hint)
            }
        }
    }

    private func choose(_ picks: [String: DeskPick], confirmed: Bool = false) {
        model.deskAction(owner) { desk in
            guard desk.record(of: model.conversation.key)?.key == rec.key else { return DeskOutcome(false) }
            return await desk.set(rec.key, picks, confirmed: confirmed).value
        }
    }

    @ViewBuilder
    private func models(_ menu: DeskChoices?) -> some View {
        let now = rec.pick("model")
        if let menu, !menu.models.isEmpty {
            let here = menu.models.first { $0.value == now?.value }
            Section(menu.heading("model")) {
                if let now, here == nil { CheckRow(title: now.label, on: true) {} }
                ForEach(menu.models) { one in
                    CheckRow(title: one.label, detail: one.hint.isEmpty ? nil : one.hint, on: one.value == now?.value) {
                        if one.value != now?.value {
                            choose(DeskChoices.whole(one, effort: rec.pick("effort")?.value, speed: rec.pick("speed")?.value))
                        }
                    }
                }
            }
            .onAppear { model.desk.askChoices(rec.key) }
            if let here, !here.efforts.isEmpty { steps("推理", "effort", here.efforts, rec.pick("effort")?.value ?? "") }
            if let here, here.speeds.count > 1 { steps("速度", "speed", here.speeds, rec.pick("speed")?.value ?? DeskChoices.plainSpeed) }
        } else {
            unread
        }
    }

    /// The values of one thing side by side.
    private func steps(_ title: String, _ what: String, _ values: [DeskValue], _ now: String) -> some View {
        Section(LK(title)) {
            Picker(LK(title), selection: Binding(get: { now }, set: { value in
                if let one = values.first(where: { $0.value == value }) { choose([what: DeskPick(one.value, one.label)]) }
            })) {
                ForEach(values) { one in
                    Text(verbatim: L(one.label)).tag(one.value)
                }
            }
            .pickerStyle(.palette)
        }
    }

    @ViewBuilder
    private func permissions(_ menu: DeskChoices?, _ now: DeskPick) -> some View {
        if let menu, !menu.permissions.isEmpty {
            Section(menu.heading("permission")) {
                ForEach(menu.permissions) { one in
                    let same = one.value == now.value, note = menu.note(one, current: same)
                    CheckRow(title: one.label, detail: note.isEmpty ? nil : note, on: same) {
                        if same { return }
                        if one.danger { asking = one } else { choose(["permission": DeskPick(one.value, one.label)]) }
                    }
                }
            }
            .onAppear { model.desk.askChoices(rec.key) }
        } else {
            unread
        }
    }

    private var unread: some View {
        Text("正在读这台电脑上的选项…")
            .onAppear { model.desk.askChoices(rec.key) }
    }
}
