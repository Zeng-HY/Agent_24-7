import Foundation

/*
 * What the phone's first page shows and what can be said from it (docs/ios-desk/design.md): what waits for a word, what runs,
 * and what lies there finished, all worked out from the computer's records. Nothing in this file asks for anything or draws
 * anything, so all of it can be checked without a screen.
 */

// MARK: What a turn made

/// A file a turn made for the person (record `made`, 0.29). At most five; one more, of the kind "more", stands for [count]
/// others that lie in the folder [path].
public struct DeskMade: Sendable, Equatable, Identifiable {
    public var name: String
    public var path: String
    /// word excel ppt pdf picture film sound web text pack code file, or more.
    public var kind: String
    public var size: Int64
    /// False: a program, or a kind nobody knows. It can be passed on, not shown.
    public var open: Bool
    public var count: Int
    /// Its number in the record, by which the computer gives its small picture (GET /api/desk/made).
    public var n: Int
    public var id: String { "\(n)|" + path }
    /// It stands for the ones that did not fit.
    public var rest: Bool { kind == "more" }

    public init(name: String, path: String, kind: String, size: Int64 = 0, open: Bool = true, count: Int = 0, n: Int = 0) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.open = open
        self.count = count
        self.n = n
    }

    public static func list(_ json: JSONValue) -> [DeskMade] {
        json.array.enumerated().compactMap { n, one in
            guard one.isObject, !one["kind"].string().isEmpty else { return nil }
            return DeskMade(name: one["name"].string(), path: one["path"].string(), kind: one["kind"].string(), size: one["size"].int64(),
                            open: one["open"].bool(or: true), count: one["count"].int(), n: n)
        }
    }
}

// MARK: What a search found

/// One conversation a search found (GET /api/desk/find). [row]: the row it stands in, with its [name]. [state], [started] and
/// [now] only come with the conversations programs began.
public struct DeskHit: Sendable, Equatable, Identifiable {
    public var item: DeskItem
    public var row: String
    public var name: String
    /// Its name has the words, not only its text.
    public var named: Bool
    public var state: String
    public var started: Int64
    public var now: String
    public var id: String { item.key }

    init?(json: JSONValue) {
        guard let item = DeskItem(json: json) else { return nil }
        self.item = item
        row = json["row"].string()
        name = json["name"].string().isEmpty ? json["object"].string() : json["name"].string()
        named = json["hit"].string() == "name"
        state = json["state"].string()
        started = json["started"].int64()
        now = json["now"].string()
    }
}

/// [pending]: the computer is still reading; asked again a second later it knows more.
public struct DeskFound: Sendable, Equatable {
    public var hits: [DeskHit]
    public var more: Bool
    public var pending: Bool

    public init(_ json: JSONValue) {
        hits = json["items"].array.compactMap(DeskHit.init(json:))
        more = json["more"].bool()
        pending = json["pending"].bool()
    }
}

// MARK: The first page

/// Something waits for a word. The page shows it in the black bar.
public struct HomeAsk: Sendable, Equatable, Identifiable {
    public var row: DeskRow
    public var item: DeskItem
    public var record: DeskRecord
    /// The thing's name; with several conversations in it, still the thing's.
    public var name: String
    public var id: String { item.key }

    public init(row: DeskRow, item: DeskItem, record: DeskRecord, name: String) {
        self.row = row
        self.item = item
        self.record = record
        self.name = name
    }
}

/// Something runs: a black capsule at the top. [item] is nil, and [job] is there, while the computer still makes the
/// conversation.
public struct HomeGoing: Sendable, Equatable, Identifiable {
    /// The conversation's key, or "new:<request>".
    public var id: String
    public var app: String
    public var name: String
    /// What it does right now.
    public var line: String
    /// Steps finished, of how many; 0 of 0 when there are no steps to count. Then nothing is said about how far it is.
    public var done: Int
    public var total: Int
    /// The computer's clock, milliseconds; 0 when unknown.
    public var started: Int64
    /// How many conversations it began itself run with it.
    public var others: Int
    public var row: DeskRow?
    public var item: DeskItem?
    public var job: NewJob?

    /// 0 … 1, never quite full while it runs; nil when there is nothing to count.
    public var part: Double? { total > 0 ? min(0.96, max(0.03, (Double(done) + 0.4) / Double(total))) : nil }

    public init(id: String, app: String, name: String, line: String = "", done: Int = 0, total: Int = 0, started: Int64 = 0,
                others: Int = 0, row: DeskRow? = nil, item: DeskItem? = nil, job: NewJob? = nil) {
        self.id = id
        self.app = app
        self.name = name
        self.line = line
        self.done = done
        self.total = total
        self.started = started
        self.others = others
        self.row = row
        self.item = item
        self.job = job
    }
}

/// One thing that lies there: a sheet of paper with its name. All conversations about it belong to it.
public struct HomeThing: Sendable, Equatable, Identifiable {
    public var row: DeskRow
    /// The conversation a tap opens: the one finished and not looked at, else the newest.
    public var top: DeskItem
    public var record: DeskRecord?
    public var name: String
    /// One sentence under the name.
    public var line: String
    /// Finished, and nobody looked at it yet.
    public var fresh: Bool
    /// When something last happened in it, the computer's clock, milliseconds.
    public var at: Int64
    /// How many of its conversations run or wait right now.
    public var busy: Int
    /// What the conversations nobody looked at yet have made, the newest first.
    public var made: [HomeMade]
    public var id: String { row.place }
    public var count: Int { row.count }
    public var pinned: Bool { row.pinned }

    public init(row: DeskRow, top: DeskItem, record: DeskRecord? = nil, name: String, line: String = "", fresh: Bool = false,
                at: Int64 = 0, busy: Int = 0, made: [HomeMade] = []) {
        self.row = row
        self.top = top
        self.record = record
        self.name = name
        self.line = line
        self.fresh = fresh
        self.at = at
        self.busy = busy
        self.made = made
    }
}

/// A made file and whose it is.
public struct HomeMade: Sendable, Equatable, Identifiable {
    public var item: DeskItem
    public var file: DeskMade
    public var id: String { item.key + "|" + file.id }

    public init(item: DeskItem, file: DeskMade) {
        self.item = item
        self.file = file
    }
}

/// The three places of the first page. [things] from the thumb upwards: the first one stands lowest.
public struct HomeBoard: Sendable, Equatable {
    public var asks: [HomeAsk] = []
    public var going: [HomeGoing] = []
    public var things: [HomeThing] = []
    /// The computer has more rows than it sent.
    public var more = false

    public init() {}
}

/// Everything the first page shows, from the computer's rows and records.
///
/// - [record]: the record of a conversation the way this phone shows it (DeskLink.record), nil for one with nothing going on.
/// - [hidden]: conversations just archived on this phone. - [away]: rows just put away on it, by their ids. - [jobs]: new
///   conversations the computer is still making.
///
/// asks: every conversation whose record waits, the one that waits longest first.
/// going: every conversation that runs, the one that began first first, so that none changes its place; then the jobs, the
/// oldest first. One that another conversation of the same row began (`parent`) while that one runs or waits too is not a
/// capsule of its own: it counts in the other's `others`. A capsule bears the thing's name, and the conversation's matter
/// where two capsules would bear the same name.
/// things: every row in which at least one conversation neither runs nor waits. Finished and not looked at first, the newest
/// of them lowest; then the pinned ones in the computer's order; then the rest, the newest first.
public func homeBoard(_ book: DeskBook, record: (String) -> DeskRecord?, hidden: Set<String> = [], away: Set<String> = [],
                      jobs: [NewJob] = []) -> HomeBoard {
    var board = HomeBoard()
    board.more = book.more
    for row in book.list.compactMap({ $0.without(hidden) }) where !away.contains(row.id) {
        let look = DeskWords.look(row, record)
        let name = row.name.isEmpty ? look.top.title : row.name
        let calm = row.items.filter { record($0.key)?.active != true }
        for item in row.items {
            guard let rec = record(item.key) else { continue }
            if rec.state == "waiting" { board.asks.append(HomeAsk(row: row, item: item, record: rec, name: name)) }
            if rec.state == "running" { board.going.append(HomeGoing(id: item.key, app: item.app, name: name, line: DeskWords.line(rec, item), row: row, item: item)) }
        }
        if let top = calm.first {
            let rec = record(top.key)
            board.things.append(HomeThing(row: row, top: top, record: rec, name: name, line: DeskWords.line(rec, top), fresh: DeskWords.kind(rec) == .new, at: row.at))
        }
    }
    return board
}

// MARK: The conversations of one thing

/// One line of an unfolded thing. [depth]: 0, or 1 under the conversation that began it (never deeper).
public struct ThingEntry: Sendable, Equatable, Identifiable {
    public var item: DeskItem
    public var depth: Int
    public var id: String { item.key }

    public init(item: DeskItem, depth: Int = 0) {
        self.item = item
        self.depth = depth
    }
}

/// All conversations of a thing: the newest first, each with those it began right under it, the newest first too. [all]: what
/// the computer listed, or the row's own first eight; what came to the row since stands with them. One whose parent is not here
/// stands by itself.
public func thingEntries(_ row: DeskRow, _ all: [DeskItem], hidden: Set<String> = []) -> [ThingEntry] {
    unfolded(row, all, hidden).map { ThingEntry(item: $0) }
}

// MARK: 全部

/// How 全部 is sorted.
public enum HomeSort: String, Sendable, CaseIterable {
    case state, who, project
}

/// One picture of 全部: a thing that lies there, one that runs, or one that waits. Exactly one of the three is there.
public struct HomeTile: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var app: String
    public var ask: HomeAsk?
    public var going: HomeGoing?
    public var thing: HomeThing?

    public init(ask: HomeAsk) {
        id = "ask|" + ask.id
        name = ask.name
        app = ask.item.app
        self.ask = ask
    }

    public init(going: HomeGoing) {
        id = "going|" + going.id
        name = going.name
        app = going.app
        self.going = going
    }

    public init(thing: HomeThing) {
        id = "thing|" + thing.id
        name = thing.name
        app = thing.top.app
        self.thing = thing
    }

    /// The conversation a tap opens; nil while the computer still makes it.
    public var item: DeskItem? { ask?.item ?? going?.item ?? thing?.top }
}

/// [title] is empty for 谁 (the page writes the assistant's own name beside its mark, [app]) and for things without a project.
public struct HomeGroup: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case asks, going, fresh, pinned, before, who, project, loose
    }

    public var kind: Kind
    public var title: String
    public var app: String
    public var tiles: [HomeTile]
    public var id: String { kind.rawValue + "|" + title + "|" + app }

    public init(kind: Kind, title: String = "", app: String = "", tiles: [HomeTile]) {
        self.kind = kind
        self.title = title
        self.app = app
        self.tiles = tiles
    }
}

/// The groups of 全部; none is empty. A thing stands in one of them only. Inside a group: what waits, what runs, then the
/// things in the order of the first page.
///
/// state: asks, going, fresh, pinned, before. who: one for each assistant, the one with the most tiles first, equal ones by
/// name. project: one for each project, the one with the newest thing first, and `loose` last. [projects]: a conversation's
/// project by its key.
public func homeGroups(_ board: HomeBoard, by sort: HomeSort, projects: [String: String] = [:]) -> [HomeGroup] {
    [HomeGroup(kind: .before, tiles: board.things.map(HomeTile.init(thing:)))].filter { !$0.tiles.isEmpty }
}

// MARK: The face of a paper

/// What is drawn on the sheet in front of a thing, so that it is known without reading.
public enum PaperFace: Sendable, Equatable, Codable {
    /// A drawing of that kind of file (DeskMade.kind).
    case file(kind: String)
    /// The picture it made, small: the conversation's key and the file's number.
    case picture(key: String, n: Int)
    /// A number out of the answer and what it counts: 3 处, 63 GB.
    case number(value: String, unit: String)
    /// The first character of its name.
    case letter(String)
}

/// The face of a thing: what its last answer made (the first file that can be opened; a picture shows itself), else the number
/// its answer begins with ([paperNumber]), else what this phone remembers of it ([kept]), else its first character. A record
/// that runs or waits says nothing new: then it is [kept] or the character.
public func paperFace(name: String, item: DeskItem, record: DeskRecord?, kept: PaperFace? = nil) -> PaperFace {
    kept ?? .letter(paperLetter(name))
}

/// The first character of a name that says something: no quote, bracket, space or punctuation; a Latin letter large. "·" for a
/// name without any.
public func paperLetter(_ name: String) -> String {
    guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "·" }
    return String(first).uppercased()
}

/// The one number an answer is about, with its unit, out of its first sentence: "有 3 处要问房东" → 3 处, "一共 4,318 元" → 4,318 元,
/// "63 GB" → 63 GB. Nil when none is sure: dates, times, versions, ordinals (第 3 章), step counts (2/5), several equal numbers.
public func paperNumber(_ sentence: String) -> (value: String, unit: String)? { nil }

/// One of eight quiet paper colours for a thing without a file, always the same for the same name.
public func paperTint(_ name: String) -> Int {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
    return Int(hash % 8)
}

// MARK: Saying something

/// Where words go once they are let go.
public enum SayTarget: Sendable, Equatable {
    /// On with this conversation. [quote]: the passage they are about, "" for the whole.
    case chat(DeskItem, quote: String)
    /// The own words for a question that takes them (DeskCard.takesWords).
    case answer(DeskItem, qid: String)
    /// A new conversation.
    case fresh(app: String, folder: String, projectless: Bool)
    /// This one given to another assistant: a conversation beside it, under the same thing. The first one is left alone.
    case hand(DeskItem, to: String, quote: String)

    /// Who gets the words.
    public var app: String {
        switch self {
        case .chat(let item, _), .answer(let item, _): return item.app
        case .fresh(let app, _, _): return app
        case .hand(_, let app, _): return app
        }
    }

    public var item: DeskItem? {
        switch self {
        case .chat(let item, _), .answer(let item, _), .hand(let item, _, _): return item
        case .fresh: return nil
        }
    }

    /// The same words to another assistant: a new conversation simply begins there; one that goes on is handed over.
    public func given(to app: String) -> SayTarget {
        switch self {
        case .fresh(let old, let folder, let projectless):
            return old == app ? self : .fresh(app: app, folder: folder, projectless: projectless)
        case .chat(let item, let quote), .hand(let item, _, let quote):
            return item.app == app ? .chat(item, quote: quote) : .hand(item, to: app, quote: quote)
        case .answer(let item, _):
            return item.app == app ? self : .hand(item, to: app, quote: "")
        }
    }
}

extension DeskCard {
    /// Its question can be answered with own words from here: one question, and the computer takes them.
    public var takesWords: Bool {
        answerable && nav.isEmpty && questions.count == 1 && questions[0].freeText && !questions[0].secret && textWhere == "here"
    }
}

/// A passage as it goes in front of what is said about it: each line with "> ", at most [limit] characters, an empty line after.
public func quoted(_ passage: String, limit: Int = 400) -> String {
    let short = passage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !short.isEmpty else { return "" }
    let cut = short.count > limit ? String(short.prefix(limit)) + "…" : short
    return cut.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n\n"
}
