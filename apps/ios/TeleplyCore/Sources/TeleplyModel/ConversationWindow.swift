import Foundation

/*
 * What the window at the right of an open conversation shows (Android ReadingDetails.kt, HomeReadingInfo.kt): how long it went
 * on, how many files it made, and the conversations under it.
 */

extension DeskWords {
    /// 12月28日 14:20–19:41: the day once, today's not at all, and only the beginning while it goes on ([to] 0).
    public static func stretch(_ from: Int64, _ to: Int64, now: Int64, calendar: Calendar = .current,
                               clock: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> String {
        func date(_ at: Int64) -> Date { Date(timeIntervalSince1970: Double(at) / 1_000) }
        func stamp(_ at: Int64) -> String {
            let day = date(at)
            guard !calendar.isDate(day, inSameDayAs: date(now)) else { return clock(day) }
            let parts = calendar.dateComponents([.month, .day], from: day)
            let month = parts.month ?? 1, number = parts.day ?? 1
            let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            let name = Labels.english ? "\(names[min(12, max(1, month)) - 1]) \(number)" : "\(month)月\(number)日"
            return name + " " + clock(day)
        }
        if from <= 0 { return to <= 0 ? "" : stamp(to) }
        if to <= from { return stamp(from) }
        return stamp(from) + "–" + (calendar.isDate(date(from), inSameDayAs: date(to)) ? clock(date(to)) : stamp(to))
    }
}

extension DeskRecord {
    /// How many files the turn made; one entry may stand for several that did not fit.
    public var madeCount: Int { made.reduce(0) { $0 + ($1.rest ? $1.count : 1) } }
}

/// One conversation under the open one: a subtask, a branch or another of its thread. [child]: as the list of chats has it,
/// [item]: as the computer's own list has it.
public struct RelatedEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let child: Chat?
    public let item: DeskItem?

    public init(id: String, child: Chat?, item: DeskItem?) {
        self.id = id
        self.child = child
        self.item = item
    }

    public var app: String { child?.app ?? item?.app ?? "" }

    public func time(_ record: DeskRecord?) -> Int64 {
        let activity = max(child?.updated ?? 0, item?.at ?? 0, record?.started ?? 0, record?.ended ?? 0)
        return activity > 0 ? activity : max(child?.created ?? 0, item?.created ?? 0)
    }

    public func name(_ record: DeskRecord?) -> String {
        [record?.title, item?.title, child?.title, item?.matter].compactMap { $0 }.first { !$0.isEmpty }
            ?? child?.id ?? item?.chat ?? ""
    }

    public func line(_ record: DeskRecord?) -> String {
        let line = DeskWords.line(record, item)
        if !line.isEmpty { return line }
        if let child, !child.step.isEmpty, child.status == "running" { return child.step }
        return child?.preview ?? ""
    }

    public func mark(_ record: DeskRecord?, down: Bool) -> StateMark {
        let mark = StateMark(child?.status ?? "", record, down: down)
        // Done, and nobody has looked at it yet.
        return mark == .done && DeskWords.kind(record) == .new ? .unread : mark
    }

    public func matches(_ words: String, _ record: DeskRecord?) -> Bool {
        let fields = [name(record), line(record), app] + (item?.oldNames ?? [])
        return words.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
        }
    }
}

/// All that stands under the open conversation, from the list of chats and from the computer's own row of it, each once. Either
/// may carry only the first few: [total] counts the others too.
public struct RelatedList: Equatable, Sendable {
    public let total: Int
    public let entries: [RelatedEntry]
    /// The list of chats has more subtasks than it sent.
    public let moreChildren: Bool
    /// The computer's row stands for more conversations than it carries.
    public let partial: Bool

    /// [row]: the computer's row of [parent] itself, not one it only stands in. [full]: all of that row, once it was asked for.
    public init(_ parent: Chat, row: DeskRow?, full: [DeskItem] = [], more: [Chat] = [], hidden: Set<String> = []) {
        let root = rowKey(parent)
        var known: [String: Chat] = [:]
        var keys: [String] = []
        func add(_ raw: Chat) {
            var chat = raw
            if chat.app.isEmpty { chat.app = parent.app }
            let key = rowKey(chat)
            guard !chat.id.isEmpty, key != root, known[key] == nil else { return }
            known[key] = chat
            keys.append(key)
        }
        (parent.children + more).forEach(add)
        moreChildren = known.count < max(parent.childCount, parent.branchCount)
        parent.branches.forEach(add)
        var items: [String: DeskItem] = [:]
        for item in (row?.items ?? []) + full where items[item.key] == nil {
            items[item.key] = item
            if item.key != root && known[item.key] == nil { keys.append(item.key) }
        }
        partial = items.count < (row?.count ?? 0)
        let visible = keys.filter { !hidden.contains($0) }
        let reported = max(parent.childCount, parent.branchCount, (row?.count ?? 1) - 1)
        total = max(keys.count, reported) - (keys.count - visible.count)
        entries = visible.map { RelatedEntry(id: $0, child: known[$0], item: items[$0]) }
    }

    /// The open page may know its branches better than the list does; the list may have the first subtasks, which the page has not.
    public static func parent(current: Chat?, listed: Chat?, app: String) -> Chat? {
        guard var parent = current ?? listed else { return nil }
        if parent.app.isEmpty { parent.app = app }
        if let listed, listed.id == parent.id, listed.app == parent.app {
            if !listed.children.isEmpty { parent.children = listed.children }
            if parent.branches.isEmpty { parent.branches = listed.branches }
            parent.childCount = max(parent.childCount, listed.childCount)
            parent.branchCount = max(parent.branchCount, listed.branchCount)
        }
        return parent
    }

    /// The newest first, only those with [words].
    public func newest(_ words: String = "", record: (String) -> DeskRecord?) -> [RelatedEntry] {
        ranked(entries, record: record) { _, _ in 0 }.filter { $0.matches(words, record($0.id)) }
    }

    /// What the window shows of them: whoever waits for the person, whoever works, then the newest.
    public func first(_ limit: Int = 4, down: Bool = false, record: (String) -> DeskRecord?) -> [RelatedEntry] {
        Array(ranked(entries, record: record) { entry, found in
            switch entry.mark(found, down: down) {
            case .waiting: 0
            case .running, .stopping, .checking: 1
            default: 2
            }
        }.prefix(limit))
    }

    private func ranked(_ entries: [RelatedEntry], record: (String) -> DeskRecord?,
                        rank: (RelatedEntry, DeskRecord?) -> Int) -> [RelatedEntry] {
        entries.enumerated().map { place, entry in
            let found = record(entry.id)
            return (entry: entry, rank: rank(entry, found), at: entry.time(found), place: place)
        }.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.at == $1.at ? $0.place < $1.place : $0.at > $1.at
        }.map(\.entry)
    }
}
