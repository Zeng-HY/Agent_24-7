import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * The list as it stands on the computer (Android DeskListUi.kt): the same rows with the same names in the same order, and
 * what waits is answered in its row. Which line follows which is worked out in TeleplyModel (DeskPage.swift); the long press
 * and the swipe belong to the page (ChatListView).
 */

/// What the list page keeps about it: the rows unfolded in place, and the row that is being named.
@Observable
final class DeskShelf {
    /// The conversations of an unfolded row: at first those the row itself carries, then all of them.
    private(set) var open: [String: [DeskItem]] = [:]
    var naming: DeskRow?
    var name = ""
    /// When the rows last changed places.
    @ObservationIgnored var moved = Date.distantPast

    func toggle(_ row: DeskRow, _ model: AppModel) {
        let folding = open[row.id] != nil
        withAnimation(.easeOut(duration: 0.2)) { open[row.id] = folding ? nil : row.items }
        guard !folding, row.count > row.items.count else { return }
        Task {
            guard let all = await model.desk.thing(row.id), open[row.id] != nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { open[row.id] = all }
        }
    }

    func rename(_ row: DeskRow) {
        name = row.name
        naming = row
    }

    func clear() {
        open = [:]
        naming = nil
    }
}

/// The page's own part in the computer's list: a new name, and a note of when rows changed places.
struct DeskShelving: ViewModifier {
    let model: AppModel
    @Bindable var shelf: DeskShelf

    func body(content: Content) -> some View {
        content
            .onChange(of: model.desk.book.order) { shelf.moved = Date() }
            .onChange(of: model.device?.id) { shelf.clear() }
            .alert("改名", isPresented: Binding(get: { shelf.naming != nil }, set: { if !$0 { shelf.naming = nil } }), presenting: shelf.naming) { row in
                TextField("名字", text: $shelf.name)
                Button("好") {
                    let name = shelf.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { model.onDesk { await $0.name(row.id, name) } }
                }
                Button("取消", role: .cancel) {}
            }
    }
}

/// A dot before a name, the same three as on the computer: orange waits for you, a turning ring works, blue is over and
/// nobody looked at it yet.
struct DeskDot: View {
    let kind: DeskWords.Kind
    var size: CGFloat = 9

    var body: some View {
        switch kind {
        case .waiting:
            Circle().fill(Palette.questionDot).frame(width: size, height: size).accessibilityLabel(Text("等你回答"))
        case .running:
            DeskRing(size: size + 3).accessibilityLabel(Text("正在做"))
        case .new:
            Circle().fill(Palette.accent).frame(width: size, height: size).accessibilityLabel(Text("做完了，还没看"))
        case .none:
            EmptyView()
        }
    }
}

/// A turning ring, drawn from the time: the system's own one stands still, or is gone, in a list row that is used again.
struct DeskRing: View {
    var size: CGFloat = 12
    var color = Palette.accent
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(still ? 0 : turn * 360))
        }
        .frame(width: size, height: size)
    }
}

/// How long it has waited or worked, or when something last happened. It goes on counting by itself.
struct DeskTime: View {
    let rec: DeskRecord?
    let item: DeskItem
    /// The computer's clock minus this phone's (DeskBook.offset).
    let offset: Int64

    var body: some View {
        TimelineView(.periodic(from: Date.now, by: 30)) { context in
            Text(verbatim: DeskWords.time(rec, item, now: Int64(context.date.timeIntervalSince1970 * 1_000) + offset))
                .captionFont()
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
    }
}

/// 「事情：最新一句」, the matter a little stronger. Words left unsent in the conversation's box stand there instead, except
/// while it asks something.
struct DeskSentence: View {
    let rec: DeskRecord?
    let item: DeskItem
    /// What stands for a matter that is not known.
    var name = ""
    /// It asks: up to three lines, for the question has to be read.
    var asks = false
    var draft: String?

    var body: some View {
        let parts = DeskWords.parts(rec, item, name: name)
        let matter = Text(verbatim: parts.matter + (parts.line.isEmpty ? "" : DeskWords.colon))
            .fontWeight(asks ? .semibold : .regular)
            .foregroundStyle(asks ? Palette.askGo : Palette.ink)
        Group {
            if let draft, !asks {
                Text("\(Text("[草稿]").foregroundStyle(Palette.danger)) \(draft)")
                    .accessibilityLabel(Text(LF("草稿：%@", draft)))
            } else if !parts.matter.isEmpty {
                Text("\(matter)\(Text(verbatim: parts.line))")
            } else if !parts.line.isEmpty {
                Text(verbatim: parts.line)
            }
        }
        .smallBodyFont()
        .foregroundStyle(asks ? Palette.ink : Palette.muted)
        .lineLimit(asks ? 3 : 1)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Answers

/// The answers of a card one tap can give, side by side where they fit, and with them the words that put the question away
/// where it need not be answered. A dangerous one asks for a second tap. The one on its way turns; the others wait. Give it
/// `.id(card.qid + card.id)`: another question means other buttons.
struct DeskAnswers: View {
    let card: DeskCard
    let options: [DeskOption]
    /// When what stands around the buttons last changed its place.
    var moved: () -> Date = { .distantPast }
    /// The key of the answer.
    let answer: (String) -> Void
    @TapGuard private var tap
    @State private var born = Date()
    @State private var sure = ""

    /// A button that has only just come, or changed its place, does not listen for a moment: the tap was meant for what stood
    /// there before.
    static let deaf: TimeInterval = 0.35

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var buttons: some View {
        let idle = card.sending.isEmpty
        ForEach(options) { option in
            let going = card.sending == option.key
            let again = sure == option.key && idle
            Button {
                guard Date().timeIntervalSince(max(born, moved())) > Self.deaf else { return }
                tap { if option.danger, sure != option.key { sure = option.key } else { answer(option.key) } }()
            } label: {
                HStack(spacing: 8) {
                    if going { DeskRing(size: 12, color: Palette.muted) }
                    // The second tap needs longer words. They shrink into the button: were it to grow, the answers could change
                    // from side by side to one above the other, and another one would lie under the finger.
                    Text(verbatim: L(option.label))
                        .opacity(again ? 0 : 1)
                        .overlay {
                            if again {
                                Text(verbatim: LF("再点一次，%@", L(option.label)))
                                    .lineLimit(2).minimumScaleFactor(0.6)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, -10).padding(.vertical, -7)
                            }
                        }
                        // The movement of the press would lay both words over each other for a moment.
                        .animation(nil, value: again)
                }
            }
            .buttonStyle(DeskAnswerStyle(going: going))
            .disabled(!idle)
        }
        DeskSkip(card: card, moved: moved, answer: answer)
    }
}

/// 「不用回答了」: the assistant went on without an answer, and with this nobody is asked any more.
struct DeskSkip: View {
    let card: DeskCard
    var moved: () -> Date = { .distantPast }
    let answer: (String) -> Void
    @TapGuard private var tap
    @State private var born = Date()

    var body: some View {
        if !card.skip.isEmpty {
            Button(LK(card.skip)) {
                if Date().timeIntervalSince(max(born, moved())) > DeskAnswers.deaf { tap { answer("skip") }() }
            }
            .buttonStyle(PillStyle(kind: .text))
            .disabled(!card.sending.isEmpty)
        }
    }
}

/// An answer as a button: up to three lines, for what is allowed with it has to be readable.
struct DeskAnswerStyle: ButtonStyle {
    var going = false

    func makeBody(configuration: Configuration) -> some View { DeskAnswerPill(configuration: configuration, going: going) }
}

private struct DeskAnswerPill: View {
    let configuration: ButtonStyleConfiguration
    let going: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        configuration.label
            .buttonFont()
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(configuration.isPressed ? Palette.pressedRow : Palette.sheet, in: shape)
            .overlay { shape.stroke(scheme == .dark ? Palette.controlBorder : Palette.line, lineWidth: 1) }
            .contentShape(shape)
            .opacity(isEnabled || going ? 1 : 0.45)
    }
}

// MARK: Rows

/// One thing of the list: its name, what goes on in the conversation it is about right now, the answers when it waits, at most
/// two more conversations in which something goes on, and all of them on a tap.
struct DeskRowView: View {
    let model: AppModel
    let shelf: DeskShelf
    let row: DeskRow
    let open: Bool
    @Environment(Chrome.self) private var chrome
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Where the words start: beside the dot.
    private static let indent: CGFloat = 28

    var body: some View {
        let desk = model.desk
        let look = DeskWords.look(row) { desk.record($0) }
        let kind = DeskWords.kind(look.record)
        let card = kind == .waiting ? look.record?.cards.first : nil
        VStack(alignment: .leading, spacing: 0) {
            // The lift that ends a sidebar swipe started on this row is the swipe's (Chrome.tap).
            Button(action: chrome.tap { model.open(look.top) }) {
                VStack(alignment: .leading, spacing: 3) {
                    headline(look.top, look.record, kind)
                    DeskSentence(rec: look.record, item: look.top, asks: kind == .waiting, draft: model.drafts[look.top.key])
                        .padding(.leading, Self.indent - 4)
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(RowPressStyle(radius: 14))
            .disabled(model.listPageBusy)
            if card != nil || !look.rest.isEmpty || row.count > 1 {
                VStack(alignment: .leading, spacing: 0) {
                    if let card { answers(card, look.top) }
                    ForEach(look.rest, id: \.item.key) { other in
                        Button(action: chrome.tap { model.open(other.item) }) {
                            HStack(spacing: 8) {
                                DeskDot(kind: DeskWords.kind(other.record), size: 7)
                                DeskSentence(rec: other.record, item: other.item, name: other.item.title)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(model.listPageBusy)
                    }
                    if row.count > 1 { unfold }
                }
                .padding(.leading, Self.indent)
                .padding(.trailing, 8)
                .padding(.bottom, kind == .waiting ? 10 : 4)
            }
        }
        .background(kind == .waiting ? Palette.noteFill : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.vertical, kind == .waiting ? 3 : 0)
    }

    @ViewBuilder
    private func headline(_ top: DeskItem, _ rec: DeskRecord?, _ kind: DeskWords.Kind) -> some View {
        let name = Text(verbatim: [row.name, top.title].first { !$0.isEmpty } ?? L("还没有名字"))
        // The dot's place stays when there is none, so that the names stand under each other.
        let dot = ZStack { DeskDot(kind: kind) }.frame(width: Self.indent - 4)
        let time = DeskTime(rec: rec, item: top, offset: model.desk.book.offset)
        if typeSize.isAccessibilitySize {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                dot
                VStack(alignment: .leading, spacing: 2) {
                    name.bodyFont(kind == .none ? .regular : .semibold).foregroundStyle(Palette.ink).lineLimit(3)
                    time
                }
            }
        } else {
            HStack(spacing: 0) {
                dot
                name.bodyFont(kind == .none ? .regular : .semibold).foregroundStyle(Palette.ink).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                time.padding(.leading, 8)
            }
        }
    }

    /// The answers right here where one tap can give them; else the way to the card.
    @ViewBuilder
    private func answers(_ card: DeskCard, _ top: DeskItem) -> some View {
        let say: (String) -> Void = { key in
            model.onDesk { await $0.answer(top.key, card.qid, DeskSay(option: key)) }
        }
        if let options = DeskWords.quick(card) {
            DeskAnswers(card: card, options: options, moved: { shelf.moved }, answer: say)
                .id(card.qid + card.id)
        } else {
            HStack(spacing: 8) {
                Button(LK(card.answerable ? "打开回答" : "打开看看"), action: chrome.tap { model.open(top) })
                    .buttonStyle(DeskAnswerStyle())
                    .disabled(model.listPageBusy)
                DeskSkip(card: card, moved: { shelf.moved }, answer: say)
            }
        }
    }

    private var unfold: some View {
        Button(action: chrome.tap { shelf.toggle(row, model) }) {
            Text(verbatim: open ? L("收起 ▴") : LF("一共 %lld 件 ▾", row.count))
                .noteFont(.medium)
                .foregroundStyle(Palette.accent)
                .padding(.vertical, 8)
                .padding(.trailing, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityValue(Text(L(open ? "已展开" : "已收起")))
    }
}

/// One conversation of an unfolded row.
struct DeskInnerRow: View {
    let model: AppModel
    let item: DeskItem
    @Environment(Chrome.self) private var chrome

    var body: some View {
        let rec = model.desk.record(item.key)
        Button(action: chrome.tap { model.open(item) }) {
            HStack(spacing: 8) {
                DeskDot(kind: DeskWords.kind(rec), size: 7)
                DeskSentence(rec: rec, item: item, name: model.chat(of: item).title, draft: model.drafts[item.key])
                DeskTime(rec: rec, item: item, offset: model.desk.book.offset)
            }
            .padding(.leading, 28)
            .padding(.trailing, 8)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(RowPressStyle(radius: 10))
        .disabled(model.listPageBusy)
    }
}

/// A group with nothing in it. It has no row on the computer; here it can still be named, deleted and filled.
struct DeskEmptyGroup: View {
    let group: LayoutGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: group.name)
                .bodyFont()
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
            Text("还是空的。长按一个对话，选「移到分组」放进来")
                .smallBodyFont()
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 28)
        .padding(.trailing, 8)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
