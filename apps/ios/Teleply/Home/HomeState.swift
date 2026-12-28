import SwiftUI
import TeleplyModel
import TeleplyState

/// The directory, grid and search share one projection and a single set of display preferences.
@Observable
final class HomeState {
    /// 全部 stands instead of the first page ([turn]).
    private(set) var all = false
    var order = HomeOrder(rawValue: UserDefaults.standard.string(forKey: "teleply.home.order") ?? "") ?? .newest {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: "teleply.home.order") }
    }
    var preview = UserDefaults.standard.object(forKey: "teleply.home.preview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(preview, forKey: "teleply.home.preview") }
    }
    // Empty means all assistants, including ones installed later. Never persist demo choices.
    private(set) var included: Set<String> = []
    private(set) var owner: ChatKey?
    private var sourceKey: String?
    private(set) var assistantOrder = HomeAssistantOrder()
    private(set) var binding = -1
    var tuning = false

    func bindSources(_ model: AppModel) {
        guard let place = model.homePlace else { return }
        owner = place
        guard !model.fixture, !place.scope.isEmpty else { return }
        let key = "teleply.home.sources.\(place.scope).\(place.device)"
        sourceKey = key
        assistantOrder = HomeAssistantOrder(UserDefaults.standard.stringArray(forKey: key + ".order") ?? [])
        included = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    func sources(_ model: AppModel) -> [String] {
        var available = Set(model.knownApps ?? [])
        available.formUnion(directory.topics.values.map { $0.item.app })
        available.formUnion(directory.jobs.map(\.app))
        let catalog = model.catalog.agents.map(\.id)
        return assistantOrder.visible(available.isEmpty ? Set(catalog) : available, catalog: catalog)
    }

    func moveAssistant(_ app: String, by step: Int, model: AppModel) {
        guard owner == model.homePlace else { return }
        let visible = sources(model)
        assistantOrder.move(app, by: step, visible: visible)
        if let sourceKey { UserDefaults.standard.set(assistantOrder.ids, forKey: sourceKey + ".order") }
    }

    func resetAssistantOrder() {
        assistantOrder = HomeAssistantOrder()
        if let sourceKey { UserDefaults.standard.removeObject(forKey: sourceKey + ".order") }
    }

    // Leave the desktop's urgency/pin order and each section's time ordering intact.
    func sections(_ input: [HomeSection], model: AppModel) -> [HomeSection] {
        guard sort == .who else { return input }
        let rank = Dictionary(uniqueKeysWithValues: sources(model).enumerated().map { ($0.element, $0.offset) })
        return input.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
    }

    func select(_ app: String?, from apps: [String]) {
        var next = Set<String>()
        if let app {
            let all = Set(apps)
            next = included.isEmpty ? all : included.intersection(all)
            if !next.insert(app).inserted { next.remove(app) }
            if next == all { next = [] }
        }
        included = next
        asking = nil
        if let sourceKey { UserDefaults.standard.set(next.sorted(), forKey: sourceKey) }
    }

    func allows(_ app: String) -> Bool { included.isEmpty || included.contains(app) }

    /// Resolve ownership before filtering. A matching child may belong to another assistant.
    func root(of item: DeskItem, model: AppModel) -> String {
        var key = item.key
        var visited = Set<String>()
        while visited.insert(key).inserted {
            if let root = directory.roots[key], root != key { return root }
            let parent = directory.topics[key]?.item.parent ?? (key == item.key ? item.parent : "")
            if !parent.isEmpty { key = parent }
            else if let chat = known?[key], !chat.parent.isEmpty {
                key = (chat.parentApp.isEmpty ? chat.app : chat.parentApp) + ":" + chat.parent
            } else if let root = model.desk.record(key)?.root, !root.isEmpty, root != key { key = root }
            else { break }
        }
        return key
    }

    func shows(_ topic: HomeTopic) -> Bool {
        if included.isEmpty { return true }
        let root = directory.roots[topic.id] ?? topic.id
        if let parent = directory.topics[root], !parent.item.parent.isEmpty {
            return allows(String(parent.item.parent.prefix { $0 != ":" }))
        }
        return allows(directory.topics[root]?.item.app ?? topic.item.app)
    }

    func recent(_ model: AppModel) -> [HomeTopic] {
        guard let owner, owner == model.homePlace, owner.device == model.desk.device,
              binding == model.desk.bindingID, model.desk.on, !model.fixture, model.recording == nil,
              !model.expired, !model.desk.down else { return [] }
        let live = model.desk.book.rows
        let hidden = model.hidden, away = model.homeAway
        let candidates = (directory.active + directory.quiet).filter { topic in
            let item = topic.item
            guard allows(item.app), item.parent.isEmpty, item.kind.isEmpty, item.by == "person",
                  !item.chat.isEmpty, !item.chat.hasPrefix("@"), !isNewPage(item.chat),
                  !hidden.contains(item.key), topic.at > 0, let row = topic.row, !away.contains(row.id),
                  let current = live[row.id], current.items.contains(where: { $0.key == item.key }),
                  !row.id.hasPrefix("thread:") || row.id == "thread:" + item.key else { return false }
            if let chat = known?[item.key], chat.group || !chat.parent.isEmpty || !chat.kind.isEmpty || chat.readable == false { return false }
            if let rec = topic.record, rec.by != "person" || (!rec.root.isEmpty && rec.root != item.key) { return false }
            return true
        }
        let latest = candidates.sorted { lhs, rhs in
            lhs.at == rhs.at ? lhs.id < rhs.id : lhs.at > rhs.at
        }
        return Array(latest.prefix(6))
    }
    var searching = false
    var childrenOf: HomeTopic?
    var quick: HomePanel?
    var directory = HomeDirectory()
    var extra: [String: [DeskItem]] = [:]
    var scrolling = false
    var sliding = false
    @ObservationIgnored var previous: [String: [String]] = [:]
    @ObservationIgnored var known: [String: Chat]?
    @ObservationIgnored var needsUpdate = false

    func resetPages() {
        all = false
        scrolling = false
        tuning = false
        searching = false
        find = ""
        typing = false
        asking = nil
    }

    func refresh(_ model: AppModel, force: Bool = false) {
        guard force || (!scrolling && !sliding) else { needsUpdate = true; return }
        needsUpdate = false
        binding = model.desk.bindingID
        directory = model.homeDirectory(order: order, group: sort, extra: extra, previous: previous, known: known)
        // Session-local history only. Older names beyond this session are searched on the computer too.
        for (key, topic) in directory.topics where previous[key]?.first != topic.title {
            previous[key] = [topic.title] + Array((previous[key] ?? []).filter { $0 != topic.title }.prefix(12))
        }
    }

    func fetch(_ row: DeskRow, model: AppModel) async {
        let owner = model.homePlace
        let items = await model.conversations(of: row)
        guard !Task.isCancelled, owner == model.homePlace, items.count > row.items.count,
              model.desk.book.rows[row.id]?.count == row.count else { return }
        extra[row.id] = items
    }
    var sort: HomeSort = HomeSort(rawValue: UserDefaults.standard.string(forKey: "teleply.home.sort") ?? "") ?? .state {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "teleply.home.sort") }
    }

    // MARK: The bar

    /// The bar is a text box with the keyboard under it.
    var typing = false
    /// Who gets what is written; nil: a new thing for whom it usually goes to (AppModel.freshTarget).
    var aim: SayTarget?
    /// The question in the bar, by its conversation; nil: the one that waits longest.
    var asking: String?
    /// The question folds away while the list is scrolled up, and comes back at its lower end.
    var scrolledAway = false
    /// Pulled down by hand: this very question stays folded, by its card's qid.
    var foldedByHand = ""
    /// How much lower the bar gets when its question folds; 0 without a question. The bar writes it, the list reads it.
    @ObservationIgnored var questionHeight: CGFloat = 0
    /// Search never reads or writes a recipient’s draft.
    var find = ""

    /// Drafts belong to the scoped SayBox address, even when this view is recreated.
    func write(to target: SayTarget?) {
        aim = target
        typing = true
    }

    /// The keyboard goes; what is written stays.
    func rest() { typing = false }

    /// To 全部, or back to the first page. What was looked for does not come along.
    func turn(toAll: Bool) {
        typing = false
        find = ""
        tuning = false
        searching = false
        scrolling = false
        withAnimation(still ? nil : Gilt.motion) { all = toAll }
    }

    // MARK: The page

    /// A row unfolded in place: at first the conversations the row itself carries, then all of them ([whole]).
    struct Unfolded: Equatable {
        let request = UUID()
        var items: [DeskItem]
        var whole: Bool
    }
    private(set) var open: [String: Unfolded] = [:]
    /// A row is about to grow: the first page remembers where it stands, so that the list knows how far to go up for it.
    @ObservationIgnored var arrange: ((DeskRow) -> Void)?

    /// How many lines a row unfolds into, before the computer has sent them.
    static func lines(_ row: DeskRow) -> Int { row.count > 12 ? 13 : row.count }

    @ObservationIgnored var still = false
    var naming: DeskRow?
    var name = ""
    /// The row that is pulled aside.
    var pulled: String?
    /// When what stands on the page last changed its place; what only just came does not listen to a tap for 0.35 s.
    @ObservationIgnored var moved = Date.distantPast
    var settled: Bool { Date().timeIntervalSince(moved) > 0.35 }

    func toggle(_ row: DeskRow, _ model: AppModel) {
        let folding = open[row.id] != nil
        let whole = row.count <= row.items.count
        moved = Date()
        if !folding { arrange?(row) }
        withAnimation(still ? nil : Look.move) { open[row.id] = folding ? nil : Unfolded(items: row.items, whole: whole) }
        guard !folding, !whole else { return }
        let request = open[row.id]?.request
        let owner = model.homePlace
        Task {
            let all = await model.conversations(of: row)
            guard model.homePlace == owner, open[row.id]?.request == request else { return }
            moved = Date()
            withAnimation(still ? nil : .easeInOut(duration: 0.2)) { open[row.id] = Unfolded(items: all, whole: true) }
        }
    }

    /// Forget the selection. Its draft stays with the original account and computer.
    func clear() {
        resetPages()
        owner = nil
        sourceKey = nil
        assistantOrder = HomeAssistantOrder()
        binding = -1
        included = []
        extra = [:]
        previous = [:]
        known = nil
        directory = HomeDirectory()
        childrenOf = nil
        quick = nil
        scrolling = false
        sliding = false
        typing = false
        find = ""
        aim = nil
        asking = nil
        scrolledAway = false
        foldedByHand = ""
        naming = nil
        name = ""
        open = [:]
        pulled = nil
    }
}
