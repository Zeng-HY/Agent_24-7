import Foundation

public enum HomeOrder: String, CaseIterable, Sendable {
    case newest, oldest, created
}

/// A conversation keeps its own key. The enclosing server row is only an address for row operations.
public struct HomeTopic: Identifiable, Equatable, Sendable {
    public enum Status: Int, Sendable { case waiting, checking, running, quiet }

    public let item: DeskItem
    public let row: DeskRow?
    public let record: DeskRecord?
    public let title: String
    public let project: String
    public let childCount: Int
    public let created: Int64
    public let at: Int64
    public let status: Status
    public let line: String
    public let models: String
    public let aliases: [String]
    public let fields: String
    public var id: String { item.key }
    public var pinned: Bool { row?.pinned == true }
    public var unread: Bool { DeskWords.kind(record) == .new }

    public init(_ item: DeskItem, row: DeskRow? = nil, record: DeskRecord? = nil, chat: Chat? = nil,
                down: Bool = false, previous: [String] = []) {
        self.item = item
        self.row = row
        self.record = record
        let names = [item.title, record?.title ?? "", chat?.title ?? "", row?.name ?? "", item.matter]
        let title = names.first { !$0.isEmpty } ?? item.chat
        self.title = title
        project = [record?.folder, chat?.folder, record?.cwd].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        childCount = max(chat?.childCount ?? 0, chat?.children.count ?? 0)
        created = chat?.created ?? 0
        at = max(item.at, record?.ended ?? 0, chat?.updated ?? 0, record?.started ?? 0)
        let pending = record?.stopUnconfirmed == true
        if pending || record?.unverified == true || (down && record?.active == true) {
            status = .checking
            if pending {
                line = Labels.pick("停止待核实", english: "Stop unconfirmed")
            } else if let when = record?.verifiedAt, when > 0 {
                let date = Date(timeIntervalSince1970: Double(when) / 1000)
                let time = date.formatted(date: .omitted, time: .shortened)
                line = Labels.english ? "No news since \(time)" : "\(time) 之后没有消息"
            } else {
                line = Labels.pick("待核实", english: "Status unconfirmed")
            }
        } else {
            status = record?.state == "waiting" ? .waiting : record?.state == "running" ? .running : .quiet
            let answer = DeskWords.line(record, item)
            line = answer.isEmpty ? chat?.preview ?? "" : answer
        }
        let picks = ["model", "effort"].flatMap { key in [record?.have[key], record?.want[key]].compactMap { $0 } }
        var seen = Set<String>()
        models = picks.map { $0.label.isEmpty ? $0.value : $0.label }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " ")
        seen = [title]
        aliases = (previous + Array(names.prefix(3))).filter { !$0.isEmpty && seen.insert($0).inserted }
        let words = names + aliases + [line, item.line, item.app, project, models] + picks.map(\.value)
        fields = words.joined(separator: " ")
    }

    public func matches(_ terms: [String]) -> Bool {
        terms.allSatisfy { fields.localizedCaseInsensitiveContains($0) }
    }
}

public struct HomeSection: Sendable, Identifiable {
    public let id: String
    public let topics: [HomeTopic]
}

/// Shared by list, overview, directory and search. Build only when the source or preferences change.
public struct HomeDirectory: Sendable {
    public private(set) var topics: [String: HomeTopic] = [:]
    public private(set) var children: [String: [HomeTopic]] = [:]
    public private(set) var roots: [String: String] = [:]
    public private(set) var active: [HomeTopic] = []
    public private(set) var quiet: [HomeTopic] = []
    public private(set) var list: [HomeSection] = []
    public private(set) var grid: [HomeSection] = []
    public private(set) var folders: [HomeSection] = []
    public private(set) var pins: [HomeTopic] = []
    public private(set) var asks: [HomeAsk] = []
    public private(set) var jobs: [HomeGoing] = []
    public private(set) var partial: [DeskRow] = []

    public init() {}

    public init(book: DeskBook, record: (String) -> DeskRecord?, chats: [String: Chat] = [:],
                hidden: Set<String> = [], away: Set<String> = [], down: Bool = false,
                extra: [String: [DeskItem]] = [:], previous: [String: [String]] = [:],
                order: HomeOrder = .newest, group: HomeSort = .state, jobs: [NewJob] = []) {
        var keys: [String] = []
        var parents: [String: String] = [:]
        for row in book.list where !away.contains(row.id) {
            var seen = Set<String>()
            for var item in row.items + (extra[row.id] ?? []) where seen.insert(item.key).inserted {
                guard !hidden.contains(item.key), topics[item.key] == nil else { continue }
                let chat = chats[item.key]
                if item.parent.isEmpty, let chat, !chat.parent.isEmpty {
                    item.parent = (chat.parentApp.isEmpty ? item.app : chat.parentApp) + ":" + chat.parent
                }
                let rec = record(item.key)
                let topic = HomeTopic(item, row: row, record: rec, chat: chat, down: down, previous: previous[item.key] ?? [])
                keys.append(item.key)
                topics[item.key] = topic
                if !item.parent.isEmpty { parents[item.key] = item.parent }
                if topic.status == .waiting, let rec {
                    asks.append(HomeAsk(row: row, item: item, record: rec, name: topic.title))
                }
            }
            if seen.count < row.count { partial.append(row) }
        }
        // Resolve across rows too, including a child sent ahead of its parent. Keep orphans reachable.
        var main: [HomeTopic] = []
        for key in keys {
            guard let topic = topics[key] else { continue }
            var root = key, seen: Set<String> = [key]
            while let parent = parents[root], topics[parent] != nil {
                guard seen.insert(parent).inserted else { root = key; break }
                root = parent
            }
            roots[key] = root
            if root == key { main.append(topic) }
            else { children[root, default: []].append(topic) }
        }
        for key in Array(children.keys) { children[key]?.sort { $0.at > $1.at } }
        // Keep the computer's pin order. Missing creation dates stay behind known dates.
        main.sort { a, b in
            if a.status != b.status { return a.status.rawValue < b.status.rawValue }
            if a.pinned != b.pinned { return a.pinned }
            if a.pinned { return false }
            if order == .created, a.created != b.created { return a.created > b.created }
            if order == .oldest, a.at > 0, b.at > 0 { return a.at < b.at }
            return a.at > b.at
        }
        active = main.filter { $0.status != .quiet }
        quiet = main.filter { $0.status == .quiet }
        pins = main.filter(\.pinned)
        list = Self.sections(quiet, group)
        grid = group == .state ? Self.sections(quiet, .project) : list
        folders = Self.sections(main, group == .who ? .who : .project)
        if !jobs.isEmpty {
            self.jobs = homeBoard(book, record: record, hidden: hidden, away: away, jobs: jobs, all: extra)
                .going.filter { $0.job != nil }
        }
    }

    private static func sections(_ items: [HomeTopic], _ group: HomeSort) -> [HomeSection] {
        var order: [String] = [], buckets: [String: [HomeTopic]] = [:]
        for item in items {
            let key = group == .who ? item.item.app : group == .project ? item.project : ""
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        return order.map { HomeSection(id: $0, topics: buckets[$0] ?? []) }
    }

    public func search(_ terms: [String]) -> [HomeTopic] {
        var primary: [HomeTopic] = [], other: [HomeTopic] = []
        for topic in active + quiet {
            let direct = topic.matches(terms)
            guard direct || children[topic.id]?.contains(where: { $0.matches(terms) }) == true else { continue }
            if direct && terms.allSatisfy({ (topic.title + " " + topic.models + " " + topic.aliases.joined(separator: " ")).localizedCaseInsensitiveContains($0) }) {
                primary.append(topic)
            } else { other.append(topic) }
        }
        return primary + other
    }
}
