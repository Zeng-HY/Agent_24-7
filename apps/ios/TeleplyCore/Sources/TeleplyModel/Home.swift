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
    var present = Set<String>()
    var children: [String: Int] = [:]
    for original in book.list {
        present.formUnion(original.items.map(\.key))
        guard !away.contains(original.id), let row = original.without(hidden) else { continue }
        let items = Dictionary(row.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var records: [String: DeskRecord] = [:]
        for item in row.items { records[item.key] = record(item.key) }
        var calm: [DeskItem] = []
        for item in row.items {
            guard let rec = records[item.key], rec.active else {
                calm.append(item)
                continue
            }
            let name = row.name.isEmpty ? item.title : row.name
            if rec.state == "waiting" {
                board.asks.append(HomeAsk(row: row, item: item, record: rec, name: name))
                continue
            }
            let root = ancestor(of: item, in: items) { records[$0.key]?.active == true }
            if root.key != item.key {
                if records[root.key]?.state == "running" { children[root.key, default: 0] += 1 }
                continue
            }
            board.going.append(HomeGoing(id: item.key, app: item.app, name: name, line: DeskWords.line(rec, item),
                                         done: rec.plan?.done ?? 0, total: rec.plan?.total ?? 0, started: rec.started, row: row, item: item))
        }
        let fresh = calm.filter { DeskWords.kind(records[$0.key]) == .new }.sorted {
            (records[$0.key]?.ended ?? 0) > (records[$1.key]?.ended ?? 0)
        }
        guard let top = fresh.first ?? calm.max(by: { $0.at < $1.at }) else { continue }
        let rec = records[top.key]
        let name = row.name.isEmpty ? top.title : row.name
        let detail = DeskWords.line(rec, top)
        let matter = row.count > 1 && top.matter != name ? top.matter : ""
        let line = matter.isEmpty || detail.isEmpty ? matter + detail : matter + DeskWords.colon + detail
        var made: [HomeMade] = []
        for item in fresh {
            for file in records[item.key]?.made ?? [] where !file.rest { made.append(HomeMade(item: item, file: file)) }
        }
        board.things.append(HomeThing(row: row, top: top, record: rec, name: name, line: line, fresh: !fresh.isEmpty,
                                      at: fresh.isEmpty ? row.at : (rec?.ended ?? 0), busy: row.items.count - calm.count, made: made))
    }
    func since(_ ask: HomeAsk) -> Int64 {
        let time = ask.record.cards.first?.since ?? 0
        return time == 0 ? ask.record.started : time
    }
    board.asks.sort { since($0) < since($1) }
    board.going.sort {
        if $0.started == $1.started { return $0.id < $1.id }
        return $0.started != 0 && ($1.started == 0 || $0.started < $1.started)
    }
    let names = Dictionary(grouping: board.going, by: \.name)
    for i in board.going.indices {
        let capsule = board.going[i]
        board.going[i].others = children[capsule.id] ?? 0
        if let item = capsule.item, (names[capsule.name]?.count ?? 0) > 1 {
            board.going[i].name = item.matter.isEmpty ? item.title : item.matter
        }
    }
    for job in jobs.sorted(by: { $0.created < $1.created }) {
        if !job.createdID.isEmpty {
            let app = job.pending["app"].string()
            let key = (app.isEmpty ? job.app : app) + ":" + job.createdID
            if present.contains(key) || book.live[key] != nil || record(key) != nil { continue }
        }
        let title = oneLine(job.text, limit: 20)
        let name = title.isEmpty ? Labels.pick("新的一件", english: "Something new") : title
        board.going.append(HomeGoing(id: job.preview, app: job.app, name: name, job: job))
    }
    // A stable sort preserves the computer's pin order and breaks ties in its favour.
    board.things.sort {
        if $0.fresh != $1.fresh { return $0.fresh }
        if !$0.fresh {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.pinned { return false }
        }
        return $0.at > $1.at
    }
    return board
}

private func ancestor(of item: DeskItem, in items: [String: DeskItem], matching: (DeskItem) -> Bool) -> DeskItem {
    var root = item, current = item
    var seen: Set<String> = [item.key]
    while let parent = items[current.parent] {
        guard seen.insert(parent.key).inserted else { return item }
        if matching(parent) { root = parent }
        current = parent
    }
    return root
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
    let ordered = unfolded(row, all, hidden)
    let items = Dictionary(uniqueKeysWithValues: ordered.map { ($0.key, $0) })
    var roots: [DeskItem] = []
    var children: [String: [ThingEntry]] = [:]
    for item in ordered {
        let root = ancestor(of: item, in: items) { _ in true }
        if root.key == item.key { roots.append(item) }
        else { children[root.key, default: []].append(ThingEntry(item: item, depth: 1)) }
    }
    return roots.flatMap { [ThingEntry(item: $0)] + (children[$0.key] ?? []) }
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
    let asks = board.asks.map(HomeTile.init(ask:))
    let going = board.going.map(HomeTile.init(going:))
    let things = board.things.map(HomeTile.init(thing:))
    let tiles = asks + going + things
    switch sort {
    case .state:
        return [
            HomeGroup(kind: .asks, title: Labels.pick("等你定", english: "Your call"), tiles: asks),
            HomeGroup(kind: .going, title: Labels.pick("在做", english: "Working"), tiles: going),
            HomeGroup(kind: .fresh, title: Labels.pick("刚做完", english: "Just done"), tiles: things.filter { $0.thing?.fresh == true }),
            HomeGroup(kind: .pinned, title: Labels.pick("置顶的", english: "Pinned"), tiles: things.filter { $0.thing?.fresh == false && $0.thing?.pinned == true }),
            HomeGroup(kind: .before, title: Labels.pick("以前的", english: "Earlier"), tiles: things.filter { $0.thing?.fresh == false && $0.thing?.pinned == false })
        ].filter { !$0.tiles.isEmpty }
    case .who:
        return Dictionary(grouping: tiles, by: \.app).map { HomeGroup(kind: .who, app: $0.key, tiles: $0.value) }
            .sorted { $0.tiles.count == $1.tiles.count ? $0.app < $1.app : $0.tiles.count > $1.tiles.count }
    case .project:
        var groups = Dictionary(grouping: tiles) { tile -> String in
            if let item = tile.item {
                if let name = projects[item.key], !name.isEmpty { return name }
                return tile.ask?.record.folder ?? tile.thing?.record?.folder ?? ""
            }
            return tile.going?.job?.label ?? ""
        }
        let loose = groups.removeValue(forKey: "")
        var newest: [String: Int64] = [:]
        for (name, group) in groups {
            newest[name] = group.map { tile -> Int64 in
                if let thing = tile.thing { return thing.at }
                return tile.item?.at ?? tile.going?.job?.created ?? 0
            }.max()
        }
        let names = groups.keys.sorted { a, b in
            let left = newest[a] ?? 0, right = newest[b] ?? 0
            return left == right ? a < b : left > right
        }
        var result = names.map { HomeGroup(kind: .project, title: $0, tiles: groups[$0] ?? []) }
        if let loose { result.append(HomeGroup(kind: .loose, tiles: loose)) }
        return result
    }
}

// MARK: The face of a paper

/// What is drawn on the sheet in front of a thing, so that it is known without reading.
public enum PaperFace: Sendable, Equatable, Codable {
    /// A drawing of that kind of file (DeskMade.kind).
    case file(kind: String)
    /// The picture it made, small: the conversation's key, the file's number, and when that turn was over (the computer's clock):
    /// the next turn counts its files from the start again.
    case picture(key: String, n: Int, at: Int64)
    /// A number out of the answer and what it counts: 3 处, 63 GB.
    case number(value: String, unit: String)
    /// The first character of its name.
    case letter(String)
}

/// The face of a thing: what its last answer made (the first file that can be opened; a picture shows itself), else the number
/// its answer begins with ([paperNumber]), else what this phone remembers of it ([kept]), else its first character. A record
/// that runs or waits says nothing new: then it is [kept] or the character.
public func paperFace(name: String, item: DeskItem, record: DeskRecord?, kept: PaperFace? = nil) -> PaperFace {
    if let record, !record.active {
        if let file = record.made.first(where: { $0.open && !$0.rest }) {
            return file.kind == "picture" ? .picture(key: item.key, n: file.n, at: record.ended) : .file(kind: file.kind)
        }
        if let number = paperNumber(record.latest) { return .number(value: number.value, unit: number.unit) }
    }
    return kept ?? .letter(paperLetter(name))
}

/// The first character of a name that says something: no quote, bracket, space or punctuation; a Latin letter large. "·" for a
/// name without any.
public func paperLetter(_ name: String) -> String {
    guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "·" }
    return String(first).uppercased()
}

/// The one number an answer is about, with its unit, out of its first sentence: "有 3 处要问房东" → 3 处, "一共 4,318 元" → 4,318 元,
/// "63 GB" → 63 GB. Nil when none is sure: dates, times, versions, ordinals (第 3 章), step counts (2/5), several equal numbers.
public func paperNumber(_ sentence: String) -> (value: String, unit: String)? {
    var first = ""
    for c in sentence.prefix(60) {
        if c.isNewline || "。！？!?".contains(c) || (c == " " && first.last == ".") { break }
        first.append(c)
    }
    guard let pattern = paperCount else { return nil }
    let text = first as NSString
    var found: [(value: String, unit: String)] = []
    var totals: [(value: String, unit: String)] = []
    for match in pattern.matches(in: first, range: NSMakeRange(0, text.length)) {
        let value = text.substring(with: match.range(at: 1))
        let unit = text.substring(with: match.range(at: 2))
        let before = text.substring(to: match.range.location)
        let after = text.substring(from: NSMaxRange(match.range))
        if value.count == 4 && unit == "年" { continue } // A calendar year stays a date even with Labels.english.
        if before.range(of: paperPrefix, options: .regularExpression) != nil { continue }
        if after.range(of: paperSuffix, options: .regularExpression) != nil { continue }
        found.append((value, unit))
        if before.range(of: paperTotal, options: .regularExpression) != nil { totals.append((value, unit)) }
    }
    let choices = found.count == 1 ? found : totals
    guard choices.count == 1, choices[0].value.count <= 5 else { return nil }
    return choices[0]
}

// The unit belongs to the answer, even when the phone uses another language.
private let englishRange = #"(?i:to)"#
private let englishTotal = #"(?i:\btotal)"#
private let paperPrefix = #"(?:[第./:#-]|\d\s*(?:[点时到至~–—]|"# + englishRange + #"))\s*$|[a-zA-Z]$|\d,?$"#
private let paperSuffix = #"^\s*(?:[-/:]|\.\d|(?:[到至~–—]|"# + englishRange + #")\s*\d)"#
private let paperTotal = #"(?:共|合计|总计|"# + englishTotal + #")\s*$"#

private let paperCount: NSRegularExpression? = {
    let english = #"files?|pages?|items?|errors?|tests?|lines?|words?|places?|photos?|rows?|people|person|days?|weeks?|hours?|minutes?"#
    let units = #"小时|分钟|公里|千米|厘米|公斤|千克|[处个条份页张句件项封篇段行章次人家台本部套组类种天周秒年元块万亿样道笔场分倍度米斤克%℃]|(?:GB|MB|KB|TB|km|cm|kg|m|g|"# + english + #")(?![a-zA-Z])"#
    return try? NSRegularExpression(pattern: #"([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?) ?("# + units + ")")
}()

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
