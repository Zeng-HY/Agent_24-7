/// One of the three rows under the greeting of the main page. [active]: the conversation whose ring and line are shown, the row's
/// own or one under it; nil when nothing goes on in it.
public enum HomeSuggestion: Identifiable, Equatable, Sendable {
    case job(HomeGoing)
    case topic(HomeTopic, active: HomeTopic?)

    public var id: String {
        switch self {
        case .job(let job): job.id
        case .topic(let topic, _): topic.id
        }
    }
}

extension HomeDirectory {
    /// A main conversation the person began, not a program's and not one under another.
    private func own(_ topic: HomeTopic, _ known: [String: Chat]) -> Bool {
        let item = topic.item
        guard item.parent.isEmpty, item.kind.isEmpty, item.by == "person",
              !item.chat.isEmpty, !item.chat.hasPrefix("@"), !isNewPage(item.chat) else { return false }
        if let row = topic.row, row.id.hasPrefix("thread:"), row.id != "thread:" + item.key { return false }
        if let chat = known[item.key], chat.group || !chat.parent.isEmpty || !chat.kind.isEmpty || chat.readable == false { return false }
        if let record = topic.record, record.by != "person" || (!record.root.isEmpty && record.root != item.key) { return false }
        return true
    }

    private func newest(_ topics: [HomeTopic]) -> [HomeTopic] {
        topics.sorted { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }
    }

    /// 最近: the newest main conversations [allows] lets through, whatever goes on in them.
    public func recents(known: [String: Chat], limit: Int = 10, allows: (HomeTopic) -> Bool = { _ in true }) -> [HomeTopic] {
        Array(newest((active + quiet).filter { $0.at > 0 && own($0, known) && allows($0) }).prefix(limit))
    }

    /// The main page: a first message under way, then what waits for an answer (also one under another conversation: its row opens
    /// that very one), then what runs, then the newest. The filter of the list does not reach here.
    public func suggestions(known: [String: Chat], limit: Int = 3) -> [HomeSuggestion] {
        var found = jobs.map(HomeSuggestion.job)
        var used = Set<String>()
        for topic in newest(topics.values.filter { $0.status == .waiting }) {
            used.insert(roots[topic.id] ?? topic.id)
            found.append(.topic(topic, active: topic))
        }
        for topic in newest(active.filter { own($0, known) }) where used.insert(topic.id).inserted {
            found.append(.topic(topic, active: topic.status == .quiet ? childActivity[topic.id] : topic))
        }
        for topic in recents(known: known, limit: .max) where found.count < limit && used.insert(topic.id).inserted {
            found.append(.topic(topic, active: nil))
        }
        return Array(found.prefix(limit))
    }
}
