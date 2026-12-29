import SwiftUI
import TeleplyModel
import TeleplyState

/// What the main page, the list on the left and the search share: one projection of the computer's rows, which assistants the list
/// shows, and what is unfolded, looked for or typed. HomeFeed makes one per workspace and keeps it fresh.
@Observable
final class HomeState {
    // MARK: Which assistants the list shows

    private(set) var filter = SourceFilter()
    /// The row of marks under the head of the list is open.
    var sifting = false
    private(set) var owner: ChatKey?
    private(set) var assistantOrder = HomeAssistantOrder()
    private(set) var binding = -1
    /// Never set in the demo: its choices are not kept.
    private var sourceKey: String?

    func bindSources(_ model: AppModel) {
        guard let place = model.homePlace else { return }
        owner = place
        guard !model.fixture, !place.scope.isEmpty else { return }
        let key = "teleply.home.sources.\(place.scope).\(place.device)"
        sourceKey = key
        assistantOrder = HomeAssistantOrder(UserDefaults.standard.stringArray(forKey: key + ".order") ?? [])
        filter = SourceFilter(chosen: Set(UserDefaults.standard.stringArray(forKey: key) ?? []))
    }

    func sources(_ model: AppModel) -> [String] {
        var available = Set(model.knownApps ?? [])
        available.formUnion(directory.topics.values.map { $0.item.app })
        available.formUnion(directory.jobs.map(\.app))
        let catalog = model.catalog.agents.map(\.id)
        return assistantOrder.visible(available.isEmpty ? Set(catalog) : available, catalog: catalog)
    }

    /// A mark under the head of the list was tapped.
    func tapSource(_ app: String) {
        filter.tap(app)
        if let sourceKey { UserDefaults.standard.set(filter.chosen.sorted(), forKey: sourceKey) }
        sift()
    }

    func moveAssistant(_ app: String, by step: Int, model: AppModel) {
        guard owner == model.homePlace else { return }
        assistantOrder.move(app, by: step, visible: sources(model))
        if let sourceKey { UserDefaults.standard.set(assistantOrder.ids, forKey: sourceKey + ".order") }
        filter.offer(sources(model))
    }

    func resetAssistantOrder(_ model: AppModel) {
        assistantOrder = HomeAssistantOrder()
        if let sourceKey { UserDefaults.standard.removeObject(forKey: sourceKey + ".order") }
        filter.offer(sources(model))
    }

    func allows(_ app: String) -> Bool { filter.allows(app) }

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

    /// A child goes with the conversation it stands under.
    func shows(_ topic: HomeTopic) -> Bool {
        guard filter.on else { return true }
        let root = directory.roots[topic.id] ?? topic.id
        if let parent = directory.topics[root], !parent.item.parent.isEmpty {
            return allows(String(parent.item.parent.prefix { $0 != ":" }))
        }
        return allows(directory.topics[root]?.item.app ?? topic.item.app)
    }

    // MARK: What there is

    private(set) var directory = HomeDirectory()
    /// The three rows of the main page. The filter does not reach them.
    private(set) var suggested: [HomeSuggestion] = []
    /// The list, after the filter: the newest ten, the pinned ones, and the projects that still have something.
    private(set) var recent: [HomeTopic] = []
    private(set) var pins: [HomeTopic] = []
    private(set) var folders: [HomeSection] = []

    /// All of a row's conversations, once they were asked for ([fetch]).
    var extra: [String: [DeskItem]] = [:]
    /// The list moves under a finger, or the pages do: what is drawn waits until they stand.
    var scrolling = false
    var sliding = false
    @ObservationIgnored var previous: [String: [String]] = [:]
    @ObservationIgnored var known: [String: Chat]?
    /// Something came meanwhile. HomeFeed looks at it as soon as everything stands.
    var needsUpdate = false

    func refresh(_ model: AppModel, force: Bool = false) {
        guard force || (!scrolling && !sliding) else {
            if !needsUpdate { needsUpdate = true }
            return
        }
        if needsUpdate { needsUpdate = false }
        binding = model.desk.bindingID
        directory = model.homeDirectory(order: .newest, group: .project, extra: extra, previous: previous, known: known)
        // Session-local history only. Older names beyond this session are searched on the computer too.
        for (key, topic) in directory.topics where previous[key]?.first != topic.title {
            previous[key] = [topic.title] + Array((previous[key] ?? []).filter { $0 != topic.title }.prefix(12))
        }
        filter.offer(sources(model))
        suggested = directory.suggestions(known: known ?? [:])
        sift()
    }

    private func sift() {
        recent = directory.recents(known: known ?? [:], allows: shows)
        pins = directory.pins.filter(shows)
        folders = directory.folders.compactMap { section in
            let topics = section.topics.filter(shows)
            return topics.isEmpty ? nil : HomeSection(id: section.id, topics: topics)
        }
    }

    func fetch(_ row: DeskRow, model: AppModel) async {
        let owner = model.homePlace
        let items = await model.conversations(of: row)
        guard !Task.isCancelled, owner == model.homePlace, items.count > row.items.count,
              model.desk.book.rows[row.id]?.count == row.count else { return }
        extra[row.id] = items
    }

    // MARK: The list

    /// 最近 is unfolded; kept by the phone, open at first.
    var recentOpen = UserDefaults.standard.object(forKey: "teleply.home.recent") as? Bool ?? true {
        didSet { UserDefaults.standard.set(recentOpen, forKey: "teleply.home.recent") }
    }
    /// 剩余 above the usage button, or the quick settings.
    var quick: HomePanel?
    /// 显示更多: the sheet with all conversations under this one.
    var childrenOf: HomeTopic?
    var searching = false
    /// Search never reads or writes a recipient’s draft.
    var find = ""

    /// Everything that is open for a moment goes; the filter and 最近 stay as they are.
    func resetList() {
        sifting = false
        quick = nil
        searching = false
        find = ""
    }

    // MARK: Words typed for a conversation that is not open

    /// The bar that is a text box right now, with the keyboard under it: SpokenBar on the main page or in the list.
    private(set) var typing: BarPlace?
    /// Who gets what is written.
    var aim: SayTarget?

    /// Drafts belong to the scoped SayBox address, even when this view is recreated.
    func write(to target: SayTarget, at place: BarPlace) {
        aim = target
        typing = place
    }

    /// The keyboard goes; what is written stays.
    func rest() { typing = nil }

    // MARK: Asked for by a held row, answered by HomeFeed

    var naming: DeskRow?
    var name = ""
    var moving: Chat?
    @ObservationIgnored var still = false

    /// Forget the selection. Its draft stays with the original account and computer.
    func clear() {
        resetList()
        rest()
        aim = nil
        owner = nil
        sourceKey = nil
        assistantOrder = HomeAssistantOrder()
        filter = SourceFilter()
        binding = -1
        extra = [:]
        previous = [:]
        known = nil
        directory = HomeDirectory()
        suggested = []
        recent = []
        pins = []
        folders = []
        childrenOf = nil
        scrolling = false
        sliding = false
        naming = nil
        name = ""
        moving = nil
    }
}
