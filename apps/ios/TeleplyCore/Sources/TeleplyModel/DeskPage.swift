import Foundation

/*
 * What the pages draw from the computer's records, worked out here so that it can be checked without a screen (Android
 * DeskListUi.kt, DeskChatUi.kt): the lines of the list, what a card says and what was chosen of it, the words over the
 * input.
 */

// MARK: The list

/// One line of the list page while it shows the computer's own list.
public struct DeskLine: Sendable, Identifiable {
    public enum Kind: Sendable {
        /// Between what waits, what is pinned and the rest.
        case parting
        /// [open]: its conversations stand under it.
        case row(DeskRow, open: Bool)
        /// One conversation of an unfolded row.
        case inner(DeskItem)
        /// The children of a conversation, the way the ordinary list has them.
        case child(ListItem)
        /// The end of what is here, not of what there is.
        case more
        case nothing
        /// A group with nothing in it has no row on the computer; here it can still be named, deleted and filled.
        case emptyGroup(LayoutGroup)
        case newGroup
    }

    public let id: String
    public let kind: Kind
}

/// The computer's list, line by line. [open]: the rows unfolded in place, with all their conversations. [hidden]: just
/// archived on this phone. [old]: the conversations of the ordinary list, which know their children; [expanded] and
/// [moreKids] are its folds.
public func deskLines(_ book: DeskBook, open: [String: [DeskItem]], hidden: Set<String>, old: [String: Chat],
                      groups: [LayoutGroup], expanded: Set<String>, moreKids: [String: [Chat]]) -> [DeskLine] {
    var lines: [DeskLine] = [], taken = Set<String>(), rank: Int?
    func add(_ id: String, _ kind: DeskLine.Kind) {
        if taken.insert(id).inserted { lines.append(DeskLine(id: id, kind: kind)) }
    }
    func children(of key: String) {
        guard let chat = old[key], chat.childCount > 0 else { return }
        for item in childListItems(chat, expanded: expanded, more: moreKids) { add(item.id, .child(item)) }
    }
    for row in book.list.compactMap({ $0.without(hidden) }) {
        if let rank, rank != row.rank { add("desk-line:\(row.rank)", .parting) }
        rank = row.rank
        let all = open[row.id]
        add("desk:" + row.place, .row(row, open: row.single == nil && all != nil))
        if let single = row.single {
            children(of: single.key)
        } else if let all {
            for item in unfolded(row, all, hidden) {
                add("desk-in:" + row.place + ":" + item.key, .inner(item))
                children(of: item.key)
            }
        }
    }
    if book.more { add("desk-more", .more) } else if rank == nil { add("desk-none", .nothing) }
    for group in groups where group.items.isEmpty && book.rows["grp:" + group.id] == nil {
        add("desk-empty:" + group.id, .emptyGroup(group))
    }
    add("desk-new-group", .newGroup)
    return lines
}

/// All conversations of an unfolded row, the newest first: what the computer listed, and what came to the row since.
func unfolded(_ row: DeskRow, _ all: [DeskItem], _ hidden: Set<String>) -> [DeskItem] {
    var seen = hidden
    return (row.items + all).filter { seen.insert($0.key).inserted }.enumerated()
        .sorted { ($1.element.at, $0.offset) < ($0.element.at, $1.offset) }.map(\.element)
}

extension DeskItem {
    /// The conversation as the rest of the app knows it. [old]: the same one in the ordinary list, which knows its
    /// children and whose branch it is.
    public func asChat(_ rec: DeskRecord?, old: Chat? = nil) -> Chat {
        var found = old ?? Chat(id: chat, title: "")
        let named = [rec?.title ?? "", title, found.title].first { !$0.isEmpty }
        found.title = named ?? Labels.pick("未命名对话", english: "Untitled Conversation")
        found.app = app
        if let folder = rec?.folder, !folder.isEmpty { found.folder = folder }
        found.updated = at
        switch DeskWords.kind(rec) {
        case .waiting: found.status = "waiting"
        case .running: found.status = "running"
        case .new, .none: found.status = "idle"
        }
        return found
    }
}

extension DeskWords {
    /// 「事情：最新一句」 in its two parts; either may be empty. [name]: what stands for a matter that is not known.
    public static func parts(_ rec: DeskRecord?, _ item: DeskItem, name: String = "") -> (matter: String, line: String) {
        let matter = [rec?.matter ?? "", item.matter, name].first { !$0.isEmpty } ?? ""
        return (matter, line(rec, item))
    }
}

// MARK: The open conversation

/// The source's old state as the timeline reads it beside the computer's own record. What waits there are the record's own
/// cards, a finished plan too; of Codex's old question cards only the answered ones stay, whose answer can still be changed.
public func besideDesk(_ raw: JSONValue, app: String) -> JSONValue {
    var kept: [String: JSONValue] = ["images": raw["images"], "tasks": raw["tasks"], "on_screen": raw["on_screen"]]
    if app == "codex" {
        kept["questions"] = .array(raw["questions"].array.filter { $0["status"].string() != "pending" && $0["kind"].string() != "approval" })
    }
    return .object(kept)
}

/// The progress card of the turn that runs, in the conversation: the last one after the last message of yours.
public func planOfTurn(_ messages: [Message]) -> String? {
    let since = messages.lastIndex { $0.role == "user" } ?? -1
    guard let last = messages.lastIndex(where: { $0.role == "plan" }), last > since else { return nil }
    return messages[last].id
}

/// The finished plan stands in the conversation as a message already: its card need not say it all again.
public func saidAlready(_ detail: String, _ messages: [Message]) -> Bool {
    let start = String(DeskWords.oneLine(detail).prefix(80))
    return start.count >= 20 && messages.suffix(6).contains { $0.role == "assistant" && DeskWords.oneLine($0.text).contains(start) }
}

// MARK: Answering a card

/// What is already chosen of a card, or typed into it. It outlives a look at another page.
public struct DeskHalf: Sendable, Equatable {
    private var keys: [String: Set<String>] = [:]
    private var words: [String: String] = [:]

    public init(_ card: DeskCard) {
        for question in card.questions where question.multi {
            keys[question.id] = Set(question.options.filter(\.selected).map(\.key))
        }
    }

    public func has(_ question: DeskQuestion, _ option: DeskOption) -> Bool { keys[question.id]?.contains(option.key) == true }
    public func text(_ question: DeskQuestion) -> String { words[question.id] ?? "" }
    func said(_ question: DeskQuestion) -> String { text(question).trimmingCharacters(in: .whitespacesAndNewlines) }
    public func done(_ question: DeskQuestion) -> Bool { keys[question.id]?.isEmpty == false || !said(question).isEmpty }

    public mutating func tap(_ question: DeskQuestion, _ option: DeskOption) {
        guard question.multi else {
            keys[question.id] = [option.key]
            words[question.id] = nil
            return
        }
        if keys[question.id, default: []].remove(option.key) == nil { keys[question.id, default: []].insert(option.key) }
    }

    /// Own words stand instead of a single choice, and beside several. A text box also says what is in it already.
    public mutating func write(_ question: DeskQuestion, _ text: String) {
        guard text != self.text(question) else { return }
        words[question.id] = text
        if !question.multi { keys[question.id] = nil }
    }

    /// The whole answer; several questions are answered together.
    public func say(_ card: DeskCard) -> DeskSay {
        func chosen(_ question: DeskQuestion) -> [String] { question.options.map(\.key).filter { keys[question.id]?.contains($0) == true } }
        if card.questions.count == 1 {
            let only = card.questions[0], picked = chosen(only)
            return picked.isEmpty ? DeskSay(text: said(only)) : DeskSay(options: picked, text: said(only))
        }
        var answers: [String: DeskSay.Said] = [:]
        for question in card.questions { answers[question.id] = DeskSay.Said(keys: chosen(question), text: said(question)) }
        return DeskSay(answers: answers)
    }
}

/// A waiting card the way the conversation shows it: what its parts say, and how it is answered.
public struct DeskFace: Sendable, Equatable {
    public var say = ""
    /// Beside it: how many stand behind this one, or which of several it is.
    public var note = ""
    public var body = ""
    public var detail = ""
    public var questions: [DeskQuestion]
    /// One question whose answers are short words: they stand side by side, a tap is the answer, 「不用回答了」 beside them.
    public var short = false
    /// Its answers are put together first and sent with a button of their own.
    public var gather = false

    public var many: Bool { questions.count > 1 }

    /// [more]: how many cards stand behind it. [told]: its detail stands in the conversation already.
    public init(_ card: DeskCard, more: Int, half: DeskHalf, told: Bool = false) {
        func same(_ a: String, _ b: String) -> Bool { DeskWords.oneLine(a) == DeskWords.oneLine(b) }
        questions = card.answerable ? card.questions : []
        let only = questions.count == 1 ? questions[0] : nil
        if questions.count > 1 {
            say = questions.contains { same($0.text, card.body) } ? "" : card.body
        } else {
            let own = card.kind == "question" ? [only?.text ?? "", card.body, card.title] : [card.title, card.body]
            say = own.first { !$0.isEmpty } ?? Labels.pick("在等你回答", english: "Waiting for your answer")
            body = same(card.body, say) ? "" : card.body
        }
        detail = told || same(card.detail, say) ? "" : card.detail
        note = more > 0 ? Labels.pick("后面还有 \(more) 个", english: "\(more) more after this") : card.progress
        if let only { short = !only.multi && !only.options.isEmpty && only.options.allSatisfy(\.description.isEmpty) }
        let typed = only.map { !$0.multi && !half.said($0).isEmpty } ?? false
        gather = questions.count > 1 || typed
            || questions.contains { $0.multi || $0.secret || ($0.options.isEmpty && card.textWhere == "here") }
    }

    /// There is a box for words of one's own.
    public func box(_ question: DeskQuestion, _ card: DeskCard) -> Bool { question.secret || question.freeText && card.textWhere == "here" }
}

// MARK: Over the input

extension DeskWords {
    static func waits(_ assistant: String) -> String { Labels.english ? "\(assistant) is waiting for your answer" : "\(assistant) 在等你回答" }

    /// While something waits and its card is not on the screen; where it is, the question is said there and nowhere else.
    public static func bar(_ rec: DeskRecord, _ assistant: String) -> String {
        let count = rec.cards.count, words = rec.cards.first.map(asks) ?? waits(assistant)
        return count > 1 ? words + (Labels.english ? " (\(count) in all)" : "（共 \(count) 个）") : words
    }

    /// The bar above the input while a turn runs or waits: what it does now, and beside it which step that is and how long it
    /// has been at it. [unfolded]: every step stands below, so here is how many are done and which one it is at.
    public static func pill(_ rec: DeskRecord, _ assistant: String, unfolded: Bool, now: Int64) -> (words: String, side: String) {
        let english = Labels.english
        if rec.stopping { return (english ? "Stopping" : "正在停下", "") }
        let spent = rec.started > 0 ? span(now - rec.started) : "", asks = rec.state == "waiting", count = rec.plan?.count
        var words = rec.step.isEmpty ? (english ? "\(assistant) is working" : "\(assistant) 在做") : rec.step, side = count?.short ?? ""
        if asks { words = waits(assistant) }
        if let count, unfolded {
            words = count.words(working: !asks)
            side = count.all
        }
        return (words, [side, spent].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// What becomes of words it has not read yet.
    public static func why(_ words: DeskQueued) -> String {
        if !words.why.isEmpty { return words.why }
        switch words.moment {
        case "step": return Labels.pick("它下一步就会看到", english: "It reads this with its next step")
        case "held": return Labels.pick("停下了，这句它还没看到", english: "It stopped before it read this")
        default: return Labels.pick("这一轮做完再给它", english: "Goes in when this turn is over")
        }
    }
}

// MARK: The menus

/// The model button: what counts now, and 「∞」 when the next message was set to go on by itself.
public func deskModelWords(_ rec: DeskRecord, saved: JSONValue) -> String {
    guard saved["settings"]["effort"].string() == "persistent" else { return DeskWords.model(rec) }
    return [rec.pick("model")?.label ?? "", effortName("persistent")].filter { !$0.isEmpty }.joined(separator: " · ")
}

extension DeskChoices {
    /// Over the models and the permissions: from when a choice counts, when that is not at once.
    public func heading(_ what: String) -> String {
        let words = what == "model" ? Labels.pick("模型", english: "Model") : Labels.pick("哪些事要先问我", english: "What it asks me first")
        let moment = DeskWords.moment(whenIs[what])
        return moment.isEmpty ? words : words + (Labels.english ? " (\(moment))" : "（\(moment)）")
    }

    /// Under a permission: what it means, and from when it counts when that is not what the heading says.
    public func note(_ value: DeskValue, current: Bool) -> String {
        let usual = [whenIs["permission"] ?? "", "now"].first { !$0.isEmpty }
        var own = ""
        if !current, !value.moment.isEmpty, value.moment != usual {
            switch value.moment {
            case "now": own = Labels.pick("马上", english: "At once")
            case "step": own = Labels.pick("下一步起", english: "From the next step")
            default: own = Labels.pick("下一条起", english: "From the next message")
            }
        }
        return [value.hint, own].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
