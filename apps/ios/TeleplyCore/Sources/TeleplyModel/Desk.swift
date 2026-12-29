import Foundation

/*
 * What is going on on the computer, the way its own pages have it since 遥应二代 (docs/desk-v2/contract.md; Android
 * DeskCore.kt): one record per conversation, one row per thing, both pushed by the computer. Nothing in this file asks for
 * anything or draws anything. An older computer has none of it; the app then goes the way it always went.
 */

/// One of model, effort, speed, permission. [moment]: from when it counts: now, step (the next step) or next (the next
/// message).
public struct DeskPick: Sendable, Equatable {
    public var value: String
    public var label: String
    public var moment: String

    public init(_ value: String, _ label: String, moment: String = "now") {
        self.value = value
        self.label = label
        self.moment = moment
    }
}

public struct DeskOption: Sendable, Equatable, Identifiable {
    public var key: String
    public var label: String
    public var description = ""
    public var danger = false
    public var selected = false
    public var id: String { key }

    public init(_ key: String, _ label: String, description: String = "", danger: Bool = false, selected: Bool = false) {
        self.key = key
        self.label = label
        self.description = description
        self.danger = danger
        self.selected = selected
    }

    init(json: JSONValue) {
        self.init(json["key"].string(), json["label"].string(), description: json["description"].string(),
                  danger: json["danger"].bool(), selected: json["selected"].bool())
    }
}

public struct DeskQuestion: Sendable, Equatable, Identifiable {
    public var id: String
    public var header = ""
    public var text = ""
    public var options: [DeskOption] = []
    public var multi = false
    public var freeText = false
    public var secret = false

    public init(id: String, text: String = "", options: [DeskOption] = []) {
        self.id = id
        self.text = text
        self.options = options
    }

    init(json: JSONValue) {
        id = json["id"].string()
        header = json["header"].string()
        text = json["text"].string()
        options = json["options"].array.filter(\.isObject).map(DeskOption.init(json:))
        multi = json["multi"].bool()
        freeText = json["allow_free_text"].bool()
        secret = json["secret"].bool()
    }
}

/// Only an explicit offer from the computer can authorize this compound action.
public struct DeskHand: Equatable, Sendable {
    public let value: String
    public let label: String
    public let confirm: Bool
    public let optionKey: String

    init?(_ data: JSONValue) {
        value = data["value"].string()
        label = data["label"].string()
        optionKey = data["option_key"].string()
        guard case .bool(let required) = data["confirm"],
              !value.isEmpty, !label.isEmpty, !optionKey.isEmpty else { return nil }
        confirm = required
    }
}

public struct DeskPermission: Equatable, Sendable {
    public let pick: DeskPick
    public let was: String

    public init?(_ data: JSONValue) {
        let value = data["value"].string(), label = data["label"].string()
        guard !value.isEmpty, !label.isEmpty else { return nil }
        pick = DeskPick(value, label, moment: data["when"].string())
        was = data["was"].string()
    }
}

/// A question, an approval or a finished plan. [qid] is the question itself; [id] this very wording of it, sent back with an
/// answer so that nobody answers something he did not read. [skip]: the assistant went on without an answer and is done; with
/// these words the question is put away. [sending]: the option on its way from this phone.
public struct DeskCard: Sendable, Equatable, Identifiable {
    public var id: String
    public var qid: String
    public var kind = "question"
    public var title = ""
    public var body = ""
    public var detail = ""
    public var cwd = ""
    public var questions: [DeskQuestion] = []
    public var nav: [DeskOption] = []
    public var progress = ""
    public var textWhere = "none"
    public var answerable = true
    public var hand: DeskHand?
    public var since: Int64 = 0
    public var again = false
    public var skip = ""
    public var sending = ""

    public init(id: String, qid: String, kind: String = "question", questions: [DeskQuestion] = []) {
        self.id = id
        self.qid = qid
        self.kind = kind
        self.questions = questions
    }

    /// The card a refused answer brought along: the question changed meanwhile.
    public init?(reply: DeskReply) {
        guard reply.data["card"].isObject else { return nil }
        self.init(json: reply.data["card"])
    }

    /// Nil for one without a number: it could not be answered.
    init?(json: JSONValue) {
        guard !json["qid"].string().isEmpty else { return nil }
        id = json["id"].string()
        qid = json["qid"].string()
        kind = json["kind"].string().isEmpty ? "question" : json["kind"].string()
        title = json["title"].string()
        body = json["body"].string()
        detail = json["detail"].string()
        cwd = json["cwd"].string()
        questions = json["questions"].array.filter(\.isObject).map(DeskQuestion.init(json:))
        nav = json["nav"].array.filter(\.isObject).map(DeskOption.init(json:))
        progress = json["progress"].string()
        textWhere = json["free_text_where"].string().isEmpty ? "none" : json["free_text_where"].string()
        answerable = json["answerable"].bool(or: true)
        if kind == "approval", answerable { hand = DeskHand(json["hand"]) }
        since = json["since"].int64()
        again = json["again"].bool()
        skip = json["skip"].string()
    }
}

public struct DeskStep: Sendable, Equatable {
    public var text: String
    public var state: String
    /// Unix ms of the live transition the computer observed. Absent on historical snapshots.
    public var reportedAt: Int64 = 0
}

public struct DeskPlan: Sendable, Equatable {
    public var done: Int
    public var total: Int
    public var items: [DeskStep] = []

    public var count: StepCount {
        items.isEmpty ? StepCount(done: min(done, total), at: done < total ? done + 1 : 0, total: total) : StepCount(items.map(\.state))
    }
}

/// How far a plan is (Android StepCount): steps finished, left out, gone wrong, and the one it is at, from 1 (0: none is left).
public struct StepCount: Sendable, Equatable {
    public var done = 0
    public var skipped = 0
    public var failed = 0
    public var at = 0
    public var total = 0
    /// At least one was taken up.
    public var begun = true

    public init(done: Int = 0, skipped: Int = 0, failed: Int = 0, at: Int = 0, total: Int, begun: Bool = true) {
        self.done = done
        self.skipped = skipped
        self.failed = failed
        self.at = at
        self.total = total
        self.begun = begun
    }

    /// [states] as the record has them (done, now, todo, skipped, failed), or as the conversation's own card does (completed,
    /// in_progress, pending …).
    public init(_ states: [String]) {
        let all = states.map(stepState)
        func many(_ state: String) -> Int { all.filter { $0 == state }.count }
        let here = all.firstIndex(of: "now") ?? all.firstIndex(of: "todo")
        self.init(done: many("done"), skipped: many("skipped"), failed: many("failed"), at: here.map { $0 + 1 } ?? 0, total: all.count,
                  begun: all.contains { $0 != "todo" })
    }

    /// 「共 5 步」
    public var all: String { Labels.english ? "\(total) steps" : "共 \(total) 步" }
    /// 「3/5」: at the third of five.
    public var short: String { "\(at > 0 ? at : total)/\(total)" }

    /// 「做完 2 步，跳过 1 步，正在做第 4 步」. [working]: the assistant is at it; once it is not, nothing is said to be going on.
    public func words(working: Bool) -> String {
        let english = Labels.english
        var parts: [String] = []
        if done == total {
            parts.append(english ? "all \(total) steps done" : "\(total) 步都做完了")
        } else if done > 0 {
            parts.append(english ? "\(done) done" : "做完 \(done) 步")
        }
        if skipped > 0 { parts.append(english ? "\(skipped) skipped" : "跳过 \(skipped) 步") }
        if failed > 0 { parts.append(english ? "\(failed) failed" : "没做成 \(failed) 步") }
        if working, at > 0 { parts.append(english ? "now on step \(at)" : "正在做第 \(at) 步") }
        if parts.isEmpty { parts.append(begun ? Labels.pick("一步都没做完", english: "no step finished yet") : Labels.pick("还没开始", english: "not started yet")) }
        return parts.joined(separator: english ? ", " : "，")
    }
}

public func stepState(_ state: String) -> String {
    switch state {
    case "done", "completed": return "done"
    case "now", "in_progress": return "now"
    case "skipped", "failed": return state
    default: return "todo"
    }
}

/// What a step's mark means, for a screen reader and beside a step that was left out or went wrong. [working]: the turn is under way.
public func stepWord(_ state: String, working: Bool = true) -> String {
    switch stepState(state) {
    case "done": return Labels.pick("做完了", english: "Done")
    case "now": return working ? Labels.pick("正在做", english: "Working") : Labels.pick("做到一半", english: "Half done")
    case "skipped": return Labels.pick("跳过了", english: "Skipped")
    case "failed": return Labels.pick("没做成", english: "Failed")
    default: return Labels.pick("还没做", english: "To Do")
    }
}

/// Words the assistant has not taken in yet. [moment]: step (it reads them in this turn), after (when the turn is over),
/// held (left over from a stopped turn).
public struct DeskQueued: Sendable, Equatable, Identifiable {
    public var id: String
    public var rid: String
    public var text: String
    public var moment: String
    public var why = ""
    public var can: Set<String> = []

    public init(id: String, rid: String = "", text: String, moment: String, can: Set<String> = []) {
        self.id = id
        self.rid = rid
        self.text = text
        self.moment = moment
        self.can = can
    }

    init(json: JSONValue) {
        id = json["id"].string()
        rid = json["rid"].string()
        text = json["text"].string()
        moment = json["when"].string().isEmpty ? "after" : json["when"].string()
        why = json["why"].string()
        can = Set(json["can"].strings)
    }
}

/// Where one conversation stands, as the computer says it. [have]: what the assistant works with (`set`); [want]: what was
/// chosen and has not arrived yet.
public struct DeskRecord: Sendable, Equatable, Identifiable {
    public var key: String
    public var app: String
    public var id: String
    public var v: Int64 = 0
    public var title = ""
    public var thing = ""
    public var matter = ""
    public var cwd = ""
    public var folder = ""
    public var turn = ""
    public var state = "idle"
    public var started: Int64 = 0
    public var ended: Int64 = 0
    public var step = ""
    public var plan: DeskPlan?
    public var latest = ""
    public var cards: [DeskCard] = []
    public var canStop = true
    public var stopping = false
    public var unverified: Bool = false
    public var stopUnconfirmed: Bool = false
    public var verifiedAt: Int64 = 0
    public var previousNames: [String] = []
    public var have: [String: DeskPick] = [:]
    public var want: [String: DeskPick] = [:]
    public var queue: [DeskQueued] = []
    public var seen = true
    /// Whose it is, for one that another conversation began (its own key otherwise), and who began it: person or program.
    public var root = ""
    public var by = "person"
    /// The files this turn made for the person, in the order its answer names them (0.29).
    public var made: [DeskMade] = []

    public var active: Bool { state == "waiting" || state == "running" }
    /// It is over, and something about it waits for a word: a finished plan, a question it went on without.
    public var rests: Bool { state == "waiting" && ended > 0 }
    /// Words sent now reach a turn that runs.
    public var works: Bool { active && !rests }

    /// What was chosen last, whether the assistant has it already or not.
    public func pick(_ what: String) -> DeskPick? { want[what] ?? have[what] }

    public init(key: String, state: String = "idle") {
        self.key = key
        self.state = state
        app = deskApp(key)
        id = deskID(key)
    }

    /// Nil for one that does not say whose it is.
    init?(json: JSONValue) {
        let key = json["key"].string()
        let app = json["app"].string().isEmpty ? deskApp(key) : json["app"].string()
        guard key.contains(":"), !app.isEmpty else { return nil }
        self.key = key
        self.app = app
        id = json["id"].string().isEmpty ? deskID(key) : json["id"].string()
        v = json["v"].int64()
        title = json["title"].string()
        thing = json["object"].string()
        matter = json["matter"].string()
        cwd = json["cwd"].string()
        folder = json["folder"].string()
        turn = json["turn"].string()
        state = json["state"].string().isEmpty ? "idle" : json["state"].string()
        started = json["started"].int64()
        ended = json["ended"].int64()
        step = json["step"].string()
        let items = json["plan"]["items"].array.map { row in
            let state = row["state"].string(), stamp = row["reported_at"].int64()
            let show = stepState(state) == "done" && (1_000_000_000_000...4_102_444_800_000).contains(stamp)
            return DeskStep(text: row["text"].string(), state: state, reportedAt: show ? stamp : 0)
        }
        let total = json["plan"]["total"].int()
        plan = total > 0 ? DeskPlan(done: json["plan"]["done"].int(), total: total, items: items) : nil
        latest = json["latest"].string()
        cards = json["cards"].array.compactMap(DeskCard.init(json:))
        canStop = json["can_stop"].bool(or: true)
        stopping = json["stopping"].bool()
        unverified = json["unverified"].bool()
        stopUnconfirmed = json["stop_unconfirmed"].bool()
        verifiedAt = json["verified_at"].int64()
        previousNames = json["old_names"].strings.filter { !$0.isEmpty }
        have = Self.picks(json["set"])
        want = Self.picks(json["want"])
        queue = json["queue"].array.filter(\.isObject).map(DeskQueued.init(json:))
        seen = json["seen"].bool(or: true)
        root = json["root"].string()
        by = json["by"].string().isEmpty ? "person" : json["by"].string()
        made = DeskMade.list(json["made"])
    }

    private static func picks(_ json: JSONValue) -> [String: DeskPick] {
        var found: [String: DeskPick] = [:]
        for (what, pick) in json.object where !pick["value"].string().isEmpty {
            let label = pick["label"].string(), moment = pick["when"].string()
            found[what] = DeskPick(pick["value"].string(), label.isEmpty ? pick["value"].string() : label, moment: moment.isEmpty ? "now" : moment)
        }
        return found
    }
}

/// "codex:abc" → "codex", "abc".
func deskApp(_ key: String) -> String { key.firstIndex(of: ":").map { String(key[..<$0]) } ?? "" }
func deskID(_ key: String) -> String { key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) } ?? key }

/// One conversation of a row, as the list knows it when nothing goes on in it.
public struct DeskItem: Sendable, Equatable, Identifiable {
    public var key: String
    public var app: String
    public var title = ""
    public var matter = ""
    public var created: Int64 = 0
    public var folder = ""
    public var model = ""
    public var effort = ""
    public var oldNames: [String] = []
    public var at: Int64 = 0
    public var line = ""
    /// The conversation of the same row it stands under, "" for none; who began it; side_chat, fork … or "".
    public var parent = ""
    public var by = "person"
    public var kind = ""
    public var id: String { key }
    /// Its own number at the assistant.
    public var chat: String { deskID(key) }

    public init(key: String, title: String = "", at: Int64 = 0, line: String = "") {
        self.key = key
        app = deskApp(key)
        self.title = title
        self.at = at
        self.line = line
    }

    init?(json: JSONValue) {
        let key = json["key"].string()
        guard key.contains(":") else { return nil }
        self.init(key: key, title: json["title"].string(), at: json["at"].int64(), line: json["line"].string())
        if !json["app"].string().isEmpty { app = json["app"].string() }
        matter = json["matter"].string()
        created = json["created"].int64()
        folder = json["folder"].string()
        model = json["model"].string()
        effort = json["effort"].string()
        oldNames = json["old_names"].strings
        parent = json["parent"].string()
        if !json["by"].string().isEmpty { by = json["by"].string() }
        kind = json["kind"].string()
    }

    public static func list(_ json: JSONValue) -> [DeskItem] { json.array.compactMap(DeskItem.init(json:)) }
}

/// One thing of the list. [rank] keeps its three parts apart: what waits, what is pinned, the rest. [items]: the first
/// eight conversations, the most urgent first; [count] all of them.
public struct DeskRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var name = ""
    public var pinned = false
    public var rank = 2
    public var at: Int64 = 0
    public var count = 0
    public var items: [DeskItem]
    /// group (made by the person), object (one thing), one (a conversation by itself); the assistants of all of it.
    public var kind = "one"
    public var apps: [String] = []

    /// Its place on the screen: a new name gives a row another id, but the conversation in it is the same.
    public var place: String { single?.key ?? id }
    public var single: DeskItem? { count == 1 && items.count == 1 ? items[0] : nil }

    init?(json: JSONValue) {
        let items = DeskItem.list(json["items"])
        guard !json["id"].string().isEmpty, !items.isEmpty else { return nil }
        id = json["id"].string()
        name = json["name"].string()
        pinned = json["pinned"].bool()
        rank = json["rank"].int(or: 2)
        at = json["at"].int64()
        count = max(json["count"].int(), items.count)
        self.items = items
        if !json["kind"].string().isEmpty { kind = json["kind"].string() }
        apps = json["apps"].strings
        if apps.isEmpty { for item in items where !apps.contains(item.app) { apps.append(item.app) } }
    }

    /// The row without the conversations just archived on this phone; nil when nothing is left of it.
    public func without(_ hidden: Set<String>) -> DeskRow? {
        let left = items.filter { !hidden.contains($0.key) }
        if left.count == items.count { return self }
        if left.isEmpty { return nil }
        var row = self
        row.count -= items.count - left.count
        row.items = left
        return row
    }
}

public struct DeskFrame: Sendable, Equatable {
    public var name: String
    public var data: JSONValue

    public init(name: String, data: JSONValue) {
        self.name = name
        self.data = data
    }
}

/// Everything the computer pushed, as one value; [take] makes the next one. [offset]: the computer's clock minus this
/// phone's, in milliseconds.
public struct DeskBook: Sendable, Equatable {
    public var run = ""
    public var seq: Int64 = 0
    public var offset: Int64 = 0
    public var ready = false
    public var live: [String: DeskRecord] = [:]
    public var rows: [String: DeskRow] = [:]
    public var order: [String] = []
    public var more = false

    public init() {}

    public var list: [DeskRow] { order.compactMap { rows[$0] } }

    /// [own]: this phone's clock now. [open]: the conversation on the screen; after a restart of the service it keeps its
    /// buttons until the service has read it again (which it does as soon as it is asked to look).
    public func take(_ frame: DeskFrame, own: Int64, open: String = "") -> DeskBook {
        let f = frame.data
        var next = self
        if f.has("now") { next.offset = f["now"].int64() - own }
        switch frame.name {
        case "snapshot":
            let same = ready && f["run"].string() == run
            next.run = f["run"].string()
            next.seq = f["seq"].int64()
            next.ready = true
            next.live = [:]
            for rec in f["live"].array.compactMap(DeskRecord.init(json:)) { next.live[rec.key] = rec }
            if ready, !same, next.live[open] == nil, var rec = live[open], !rec.active {
                rec.v = -1
                next.live[open] = rec
            }
            if f.has("rows") {
                next.rows = [:]
                for row in f["rows"].array.compactMap(DeskRow.init(json:)) { next.rows[row.id] = row }
                next.order = f["order"].strings
                next.more = f["more"].bool()
            }
        case "change":
            guard ready, f["seq"].int64() >= seq else { return self }
            next.seq = f["seq"].int64()
            for rec in f["put"].array.compactMap(DeskRecord.init(json:)) where (next.live[rec.key]?.v ?? .min) < rec.v { next.live[rec.key] = rec }
            for key in f["gone"].strings { next.live[key] = nil }
            for row in f["rows"].array.compactMap(DeskRow.init(json:)) { next.rows[row.id] = row }
            for id in f["rows_gone"].strings { next.rows[id] = nil }
            if f.has("order") { next.order = f["order"].strings }
            if f.has("more") { next.more = f["more"].bool() }
        default:
            break
        }
        return next
    }
}

/// What was tapped on this phone and is not in the records yet. It shows at once and goes when the record says it, or when
/// it failed. The numbers tell a newer tap from an older one, so that the end of an old one never takes away the new one.
public struct DeskClicks: Sendable, Equatable {
    public struct Picked: Sendable, Equatable {
        public var value: String
        public var label: String
        public var number: Int

        public init(value: String, label: String, number: Int) {
            self.value = value
            self.label = label
            self.number = number
        }
    }

    public var answered: [String: Int] = [:]
    public var sending: [String: String] = [:]
    public var picked: [String: [String: Picked]] = [:]
    public var halted: [String: Int] = [:]
    public var seen: Set<String> = []

    public init() {}

    /// The computer's record came: what it says itself needs no help any more.
    public mutating func follow(_ rec: DeskRecord) {
        for card in rec.cards where card.again {
            answered[card.qid] = nil
            sending[card.qid] = nil
        }
        if rec.stopping || !rec.active { halted[rec.key] = nil }
        if let mine = picked[rec.key] {
            let left = mine.filter { rec.pick($0.key)?.value != $0.value.value }
            picked[rec.key] = left.isEmpty ? nil : left
        }
        if rec.seen || rec.active { seen.remove(rec.key) }
    }

    /// The record as this phone shows it.
    public func over(_ rec: DeskRecord, open: String = "") -> DeskRecord {
        var shown = rec
        if halted[rec.key] != nil, rec.active { shown.stopping = true }
        if !rec.seen, rec.key == open || seen.contains(rec.key) { shown.seen = true }
        for (what, mine) in picked[rec.key] ?? [:] {
            shown.want[what] = DeskPick(mine.value, mine.label, moment: rec.want[what]?.moment ?? "now")
        }
        if rec.cards.contains(where: { answered[$0.qid] != nil || sending[$0.qid] != nil }) {
            shown.cards = rec.cards.filter { answered[$0.qid] == nil }
            for i in shown.cards.indices { shown.cards[i].sending = sending[shown.cards[i].qid] ?? "" }
            if rec.state == "waiting", shown.cards.isEmpty {
                shown.state = rec.rests ? "done" : "running"
                shown.step = ""
            }
        }
        return shown
    }
}

// MARK: What can be chosen

public struct DeskValue: Sendable, Equatable, Identifiable {
    public var value: String
    public var label: String
    public var hint = ""
    public var danger = false
    public var moment = ""
    public var id: String { value }

    public init(_ value: String, _ label: String) {
        self.value = value
        self.label = label
    }

    init(json: JSONValue) {
        value = json["value"].string()
        label = json["label"].string().isEmpty ? json["value"].string() : json["label"].string()
        hint = json["hint"].string()
        danger = json["danger"].bool()
        moment = json["when"].string()
    }

    static func list(_ json: JSONValue) -> [DeskValue] { json.array.filter { !$0["value"].string().isEmpty }.map(DeskValue.init(json:)) }
}

public struct DeskModel: Sendable, Equatable, Identifiable {
    public var value: String
    public var label: String
    public var hint = ""
    public var efforts: [DeskValue] = []
    public var effort = ""
    public var speeds: [DeskValue] = []
    public var id: String { value }

    public init(_ value: String, _ label: String, efforts: [DeskValue] = [], effort: String = "", speeds: [DeskValue] = []) {
        self.value = value
        self.label = label
        self.efforts = efforts
        self.effort = effort
        self.speeds = speeds
    }
}

/// GET /api/desk/choices. [whenIs]: from when a change of model, effort, speed or permission counts.
public struct DeskChoices: Sendable, Equatable {
    public var models: [DeskModel] = []
    public var permissions: [DeskValue] = []
    public var whenIs: [String: String] = [:]

    public init(_ json: JSONValue) {
        models = json["model"]["options"].array.filter { !$0["value"].string().isEmpty }.map { one in
            var model = DeskModel(one["value"].string(), one["label"].string().isEmpty ? one["value"].string() : one["label"].string(),
                                  efforts: lowFirst(DeskValue.list(one["efforts"])) { $0.value }, effort: one["effort"].string(),
                                  speeds: DeskValue.list(one["speeds"]))
            model.hint = one["hint"].string()
            return model
        }
        permissions = riskyLast(DeskValue.list(json["permission"]["options"])) { $0.danger }
        whenIs = json["when"].object.mapValues { $0.string() }
    }

    /// The vendor's ordinary speed: always this value, and never worth a word on a button.
    public static let plainSpeed = "standard"

    /// Another model with what goes with it: the same effort if it has it, else its own; back to the ordinary speed if it
    /// has no other.
    public static func whole(_ model: DeskModel, effort: String?, speed: String?) -> [String: DeskPick] {
        var picks = ["model": DeskPick(model.value, model.label)]
        if let fitting = model.efforts.first(where: { $0.value == effort }) ?? model.efforts.first(where: { $0.value == model.effort }) ?? model.efforts.first {
            picks["effort"] = DeskPick(fitting.value, fitting.label)
        }
        if let speed, !speed.isEmpty, speed != plainSpeed, !model.speeds.contains(where: { $0.value == speed }) {
            picks["speed"] = DeskPick(plainSpeed, Labels.english ? "Standard" : "标准")
        }
        return picks
    }
}

// MARK: Words and times

/// The words and times the computer's pages use (static/desk-ui.js), so that both screens say the same.
public enum DeskWords {
    /// [new]: over, and nobody looked at it yet.
    public enum Kind: Int, Sendable {
        case waiting, running, new, none
    }

    public static func kind(_ rec: DeskRecord?) -> Kind {
        guard let rec else { return .none }
        if rec.state == "waiting" { return .waiting }
        if rec.state == "running" { return .running }
        return over(rec) && !rec.seen ? .new : .none
    }

    static func over(_ rec: DeskRecord) -> Bool { ["done", "failed", "stopped"].contains(rec.state) }

    /// Between what it is about and what is said of it.
    public static var colon: String { Labels.pick("：", english: ": ") }

    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func question(_ card: DeskCard) -> String {
        let title = oneLine(card.title)
        let own = card.questions.count == 1 ? card.questions[0].text : ""
        let body = oneLine(own.isEmpty ? card.body : own)
        guard card.kind == "approval" else { return body.isEmpty ? title : body }
        let all = oneLine(card.detail)
        let what = all.isEmpty ? (body == title ? "" : body) : all.count > 160 ? String(all.prefix(160)) + "…" : all
        return what.isEmpty ? title : title + colon + what
    }

    /// The question in one line; for one that is only left over, that the work is done all the same.
    public static func asks(_ card: DeskCard) -> String {
        (card.skip.isEmpty ? "" : Labels.pick("做完了，问你：", english: "Done, with a question: ")) + question(card)
    }

    /// The latest about a conversation in one line: the question, what it does, what came out.
    public static func line(_ rec: DeskRecord?, _ item: DeskItem? = nil) -> String {
        let english = Labels.english
        guard let rec else { return item?.line ?? "" }
        switch rec.state {
        case "waiting": return rec.cards.first.map(asks) ?? (english ? "Waiting for your answer" : "在等你回答")
        case "running":
            if rec.stopping { return english ? "Stopping" : "正在停下" }
            return rec.step.isEmpty ? (english ? "Got it, working on it" : "收到了，正在做") : rec.step
        case "failed": return (english ? "Didn’t work" : "没做成") + (rec.latest.isEmpty ? "" : colon + rec.latest)
        case "stopped": return rec.latest.isEmpty ? (english ? "Stopped" : "停下了") : rec.latest
        default: return rec.latest.isEmpty ? item?.line ?? "" : rec.latest
        }
    }

    public static func span(_ milliseconds: Int64) -> String {
        let english = Labels.english, minutes = milliseconds / 60_000
        if minutes < 1 { return "" }
        if minutes < 60 { return english ? "\(minutes) min" : "\(minutes) 分钟" }
        if minutes < 1_440 { return english ? "\(minutes / 60) h" : "\(minutes / 60) 小时" }
        return english ? "\(minutes / 1_440) d" : "\(minutes / 1_440) 天"
    }

    public static func clock(_ at: Int64, now: Int64, calendar: Calendar = .current) -> String {
        let english = Labels.english
        guard at > 0 else { return "" }
        if now - at < 60_000 { return english ? "Just now" : "刚刚" }
        let day = Date(timeIntervalSince1970: Double(at) / 1_000), today = Date(timeIntervalSince1970: Double(now) / 1_000)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: today)).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: day)
        if days <= 0 { return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0) }
        if days == 1 { return english ? "Yesterday" : "昨天" }
        let year = parts.year == calendar.component(.year, from: today) ? "" : "\(parts.year ?? 0)-"
        return year + "\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// Beside a name: how long it has waited, how far or how long it has worked, or when something last happened.
    public static func time(_ rec: DeskRecord?, _ item: DeskItem? = nil, now: Int64) -> String {
        let english = Labels.english
        switch kind(rec) {
        case .waiting:
            let asked = rec?.cards.map(\.since).filter { $0 > 0 }.min() ?? now
            let waited = span(now - asked)
            if waited.isEmpty { return english ? "Just now" : "刚刚" }
            return english ? "waiting \(waited)" : "等了 \(waited)"
        case .running:
            if let plan = rec?.plan { return plan.count.short }
            guard let started = rec?.started, started > 0 else { return "" }
            return span(now - started)
        case .new, .none:
            if let rec, over(rec), rec.ended > 0 { return clock(rec.ended, now: now) }
            return clock(item?.at ?? 0, now: now)
        }
    }

    /// The answers one tap can give, or nil: then the conversation has to be opened for it.
    public static func quick(_ card: DeskCard?) -> [DeskOption]? {
        guard let card, card.answerable, card.nav.isEmpty, card.questions.count == 1 else { return nil }
        let question = card.questions[0]
        guard !question.multi, !question.secret, (1...6).contains(question.options.count) else { return nil }
        return question.options
    }

    /// What a row shows: the conversation it is about right now, and at most two more in which something is going on.
    public static func look(_ row: DeskRow, _ record: (String) -> DeskRecord?) -> (top: DeskItem, record: DeskRecord?, rest: [(item: DeskItem, record: DeskRecord?)]) {
        // The computer's order stays among equals.
        let all = row.items.enumerated().map { (place: $0.offset, item: $0.element, record: record($0.element.key)) }
            .sorted { a, b in
                let left = kind(a.record).rawValue, right = kind(b.record).rawValue
                return left == right ? a.place < b.place : left < right
            }
        guard kind(all[0].record) != .none else { return (all[0].item, all[0].record, []) }
        let rest = all.dropFirst().filter { kind($0.record) != .none }.prefix(2).map { (item: $0.item, record: $0.record) }
        return (all[0].item, all[0].record, rest)
    }

    /// 「Astra 6.2 · 高 · Fast」: the speed only when it is not the ordinary one.
    public static func model(_ rec: DeskRecord) -> String {
        let speed = rec.pick("speed").flatMap { $0.value == DeskChoices.plainSpeed ? nil : $0.label }
        // The computer says the effort in Chinese; another phone has its own word for the ones everybody knows.
        let effort = rec.pick("effort").map { Labels.english && effortName($0.value) != $0.value ? effortName($0.value) : $0.label }
        return [rec.pick("model")?.label, effort, speed].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public static func moment(_ value: String?) -> String {
        let english = Labels.english
        switch value {
        case "step": return english ? "from the next step" : "从下一步开始用"
        case "next": return english ? "from the next message" : "从下一条消息开始用"
        default: return ""
        }
    }
}

extension JSONValue {
    /// The texts of a list; anything else in it is left out.
    var strings: [String] {
        array.compactMap { if case .string(let text) = $0 { return text } else { return nil } }
    }
}

// MARK: Asking the computer

/// What one says to a card: one answer, several, own words, or an answer to each question of a card that has several.
public struct DeskSay: Sendable, Equatable {
    public struct Said: Sendable, Equatable {
        public var keys: [String]
        public var text: String

        public init(keys: [String] = [], text: String = "") {
            self.keys = keys
            self.text = text
        }
    }

    public var option = ""
    public var options: [String]?
    public var text = ""
    public var answers: [String: Said]?

    public private(set) var hand: DeskHand?
    public private(set) var confirmed = false

    public init(hand: DeskHand, confirmed: Bool) {
        self.hand = hand
        self.confirmed = confirmed
        option = hand.optionKey
    }
    public init(option: String) { self.option = option }
    public init(options: [String], text: String = "") {
        self.options = options
        self.text = text
    }
    public init(text: String) { self.text = text }
    public init(answers: [String: Said]) { self.answers = answers }

    public func into(_ body: [String: JSONValue]) -> [String: JSONValue] {
        var body = body
        if let hand {
            body["option_key"] = .string(hand.optionKey)
            body["permission"] = .string(hand.value)
            if hand.confirm { body["confirmed"] = .bool(confirmed) }
        } else if let answers {
            body["answers"] = .object(answers.mapValues { ["keys": .array($0.keys.map { .string($0) }), "text": .string($0.text)] })
        } else if let options {
            body["option_keys"] = .array(options.map { .string($0) })
            if !DeskWords.oneLine(text).isEmpty { body["text"] = .string(text) }
        } else if !option.isEmpty {
            body["option_key"] = .string(option)
        } else {
            body["text"] = .string(text)
        }
        return body
    }

    /// The option that shows it is on its way.
    public var mark: String {
        if let hand { return "hand:" + hand.value }
        if !option.isEmpty { return option }
        let several = (options ?? []).joined(separator: ",")
        return several.isEmpty ? "text" : several
    }
}

/// How it went. [text]: what to say to the person when it did not work. [moment]: from when a choice counts. [rid]: the
/// number words were sent under.
public struct DeskOutcome: Sendable, Equatable {
    public var ok: Bool
    public var text: String
    public var permission: DeskPermission?
    public var reason: String
    public var moment: String
    public var rid: String

    public init(_ ok: Bool, _ text: String = "", reason: String = "", moment: String = "", rid: String = "") {
        self.ok = ok
        self.text = text
        self.reason = reason
        self.moment = moment
        self.rid = rid
    }
}

/// The computer's answer to one request, a refusal too: why it refused is part of the answer.
public struct DeskReply: Sendable, Equatable {
    public var status: Int
    public var data: JSONValue

    public init(status: Int, data: JSONValue = [:]) {
        self.status = status
        self.data = data
    }

    public var ok: Bool { (200..<300).contains(status) }
    public var reason: String { data["reason_code"].string() }
    public var words: String { data["error"].string() }
}

extension RelayClient {
    /// Seconds the computer may take: an answer goes through Claude's own window, a switch waits until the assistant says it
    /// has it.
    static let deskRoutes: [String: TimeInterval] = [
        "answer": 65, "seen": 40, "look": 40, "warm": 40, "choices": 30, "set": 65, "stop": 45, "queue": 65, "thing": 40, "pin": 40, "name": 40,
        "hide": 40, "group": 40, "find": 40, "said": 40,
    ]

    /// One request to /api/desk/[route]. A refusal is an answer, with the computer's reason; only a lost connection throws.
    public func desk(device: String, route: String, query: [(String, String?)] = [], body: JSONValue? = nil) async throws -> DeskReply {
        guard let deadline = Self.deskRoutes[route] else { throw ReadFailure("当前服务不支持此功能") }
        let path = try Self.devicePath(device, "/api/desk/" + route)
        do {
            if let body { return DeskReply(status: 200, data: try await json(post(path, json: body, query: query, deadline: deadline))) }
            return DeskReply(status: 200, data: try await json(get(path, query: query, deadline: deadline)))
        } catch let failure as ServiceFailure {
            return DeskReply(status: failure.status, data: failure.answer.isObject ? failure.answer : ["error": .string(failure.detail)])
        }
    }

    /// The small picture of a picture a conversation made (GET /api/desk/made, a WebP 320 points wide). [n]: its number in the
    /// record's `made`.
    public func deskPicture(device: String, key: String, n: Int) async throws -> Data {
        var request = try get(Self.devicePath(device, "/api/desk/made"), query: [("key", key), ("n", String(n))], deadline: 40)
        request.headers["Accept"] = "*/*"
        let response = try await transport.send(request)
        if response.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status, body: response.body) }
        guard response.body.count <= Self.thumbLimit else { throw ReadFailure(Labels.english ? "Thumbnail too large" : "缩略图太大") }
        return response.body
    }

    /// What is going on on the computer (GET /api/desk/feed), pushed by it. The first frame is the whole picture; [again]
    /// says that an earlier one is still on the screen. An older computer answers 404. It ends with an error when the line
    /// closes, so the caller asks again.
    public func deskFeed(device: String, rows: Int, again: Bool) throws -> AsyncThrowingStream<DeskFrame, any Error> {
        guard let streaming = transport as? any RelayStreamingTransport else { throw ServiceFailure(status: 404) }
        var request = try get(Self.devicePath(device, "/api/desk/feed"), query: [
            ("rows", String(rows)), ("client", "phone"), ("layout", "threads"), ("again", again ? "1" : nil)
        ])
        request.headers["Accept"] = "text/event-stream"
        let opening = request, vault = vault, key = origin.key
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let response = try await streaming.stream(opening)
                    if response.status == 401 { try? vault?.write(key, nil) }
                    guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status) }
                    var parser = ServerSentEventParser()
                    for try await chunk in response.chunks {
                        for event in try parser.feed(chunk) {
                            continuation.yield(DeskFrame(name: event.event ?? "", data: try JSONValue.parse(Data(event.data.utf8))))
                        }
                    }
                    continuation.finish(throwing: ReadFailure("实时连接已关闭"))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Presentation-only metadata. The record, user text, Markdown and tool results stay intact.
public enum ProcessReading {
    public static func receipt(_ message: Message) -> Bool {
        guard message.role == "assistant", message.text.hasPrefix("::browser-complete{"),
              ["", "commentary"].contains(message.phase), ["", "message"].contains(message.kind),
              message.status.isEmpty, !message.truncated, message.files?.isEmpty != false,
              message.fileNotes.isEmpty, message.details["images"].array.isEmpty else { return false }
        return message.text.range(of: #"^::browser-complete\{title="[^"\r\n]+"\}\s*$"#, options: .regularExpression) != nil
    }

    public struct Progress: Equatable, Sendable {
        public var index: Int?
        public var replacesStep = false

        public func visibleIndex(open: Bool) -> Int? { open ? nil : index }
    }

    /// Only explicitly public commentary may be promoted out of the log. A later tool, note or
    /// private thinking record is not a new progress report. Never cross a user or turn boundary.
    public static func progress(_ messages: [Message], rec: DeskRecord?, running: Bool) -> Progress {
        guard running else { return Progress() }
        if let rec, rec.state != "running" || rec.stopping || rec.unverified || rec.stopUnconfirmed { return Progress() }
        var answered = false
        for i in messages.indices.reversed() {
            let m = messages[i]
            if m.role == "user" { break }
            guard m.role == "assistant", !receipt(m), m.phase != "thinking",
                  !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !m.kind.contains("question"), !m.kind.contains("approval"),
                  !m.details["thinking"].bool(), !m.details["source_id"].string().hasSuffix(":question") else { continue }
            guard m.phase == "commentary" else { answered = true; continue }
            if let rec, !belongs(m, to: rec) { break }
            return Progress(index: answered ? nil : i, replacesStep: true)
        }
        let marker = rec.map { receipt(Message(id: "", role: "assistant", text: $0.step)) } ?? false
        return Progress(replacesStep: marker)
    }

    private static func belongs(_ m: Message, to rec: DeskRecord) -> Bool {
        let turn = m.details["activity_turn"].string()
        let stamp = writtenAt(m)
        if let stamp, rec.started > 0, stamp * 1_000 + 1_000 < Double(rec.started) { return false }
        if !turn.isEmpty, !rec.turn.isEmpty, turn != rec.turn {
            return stamp != nil && rec.started > 0 && (turn.hasPrefix("user:") || rec.turn.hasPrefix("sent:"))
        }
        return true
    }

    public static func eventDate(_ message: Message) -> Date? {
        guard let seconds = writtenAt(message), (1_000_000_000...4_102_444_800).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Never infer a filename from arbitrary shell text or from a previous turn's completed change.
    public static func currentFile(_ messages: [Message], _ rec: DeskRecord) -> String? {
        guard rec.state == "running", !rec.stopping, !rec.unverified, !rec.stopUnconfirmed,
              let tool = messages.last(where: { !receipt($0) && !isNote($0) }),
              tool.role == "tool", tool.status == "running" else { return nil }
        let turn = tool.details["activity_turn"].string()
        guard belongs(tool, to: rec) else { return nil }
        if turn.isEmpty, writtenAt(tool) == nil, !messages.contains(where: { $0.role == "user" }) { return nil }
        let changes = tool.details["changes"].array
        let files = (tool.files ?? []).filter { $0.via.contains("tool") }
        let path: String
        if changes.count == 1 { path = changes[0]["path"].string() }
        else if files.count == 1 { path = files[0].name }
        else {
            let title = tool.details["title"].string()
            let label = title.isEmpty ? tool.text : title
            let pair = label.split(separator: "：", maxSplits: 1)
            if pair.count == 2, ["Read", "Edit", "Write", "看文件", "改文件", "写文件"].contains(String(pair[0])),
               !pair[1].hasSuffix("…") {
                path = String(pair[1])
            } else {
                let parts = label.components(separatedBy: " · ")
                guard parts.count > 1, let name = parts.last,
                      name.range(of: #"^[\p{L}\p{N}_.-]{1,100}\.[a-zA-Z0-9]{1,12}$"#, options: .regularExpression) != nil else { return nil }
                path = name
            }
        }
        guard let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last, !rec.step.contains(name) else { return nil }
        return String(name)
    }
}
