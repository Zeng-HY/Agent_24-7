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
    var tuning = false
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
