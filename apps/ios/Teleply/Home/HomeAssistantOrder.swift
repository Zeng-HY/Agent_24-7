/// Stored independently of filters and timestamps. Temporarily unavailable assistants
/// keep their positions; newly discovered IDs follow in catalog order.
struct HomeAssistantOrder {
    private(set) var ids: [String]

    init(_ saved: [String] = []) {
        var seen = Set<String>()
        ids = saved.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func visible(_ available: Set<String>, catalog: [String]) -> [String] {
        var remaining = available
        let known = (ids + catalog).filter { remaining.remove($0) != nil }
        return known + remaining.sorted()
    }

    mutating func move(_ app: String, by step: Int, visible: [String]) {
        guard let index = visible.firstIndex(of: app), visible.indices.contains(index + step) else { return }
        let other = visible[index + step]
        ids = Self(ids + visible).ids
        guard let from = ids.firstIndex(of: app), let to = ids.firstIndex(of: other) else { return }
        ids.swapAt(from, to)
    }
}
