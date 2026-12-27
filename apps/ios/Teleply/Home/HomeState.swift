import SwiftUI
import TeleplyModel
import TeleplyState

/// What the first page and its black bar share while they are on the screen (docs/ios-desk/design.md §3–§5). Nothing of it is kept
/// but how 全部 is sorted.
@Observable
final class HomeState {
    /// 全部 stands instead of the first page ([turn]).
    private(set) var all = false
    var sort: HomeSort = HomeSort(rawValue: UserDefaults.standard.string(forKey: "teleply.home.sort") ?? "") ?? .state {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "teleply.home.sort") }
    }

    // MARK: The bar

    /// The bar is a text box with the keyboard under it.
    var typing = false
    var words = ""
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
    /// What is looked for in 全部. It is never sent to anybody, and [words] stay with the first page.
    var find = ""

    /// Writes [text] into the bar and opens the keyboard. [aim]: who gets it.
    func write(_ text: String, to aim: SayTarget? = nil) {
        words = text
        self.aim = aim
        typing = true
    }

    /// The keyboard goes; what is written stays.
    func rest() { typing = false }

    /// To 全部, or back to the first page. What was looked for does not come along.
    func turn(toAll: Bool) {
        moved = Date()
        typing = false
        find = ""
        withAnimation(still ? .easeInOut(duration: 0.2) : Look.grow) { all = toAll }
    }

    // MARK: The page

    var naming: DeskRow?
    var name = ""
    /// The row that is pulled aside.
    var pulled: String?
    /// When what stands on the page last changed its place; what only just came does not listen to a tap for 0.35 s.
    @ObservationIgnored var moved = Date.distantPast
    var settled: Bool { Date().timeIntervalSince(moved) > 0.35 }

    /// Reduce Motion for all changes on this page, supplied by HomeView.
    @ObservationIgnored var still = false

    /// The row that stands aside goes back, however that came about.
    func close() { if pulled != nil { withAnimation(still ? nil : Look.move) { pulled = nil } } }

    /// [action], unless the tap was the end of something else, or meant for what stood here a moment ago. While a row stands aside, a tap
    /// only brings that one back.
    func tap(_ stage: HoldStage, _ action: @escaping () -> Void) -> () -> Void {
        stage.tap {
            guard self.settled else { return }
            if self.pulled != nil { return self.close() }
            action()
        }
    }

    /// A row unfolded in place: at first the conversations the row itself carries, then all of them ([whole]).
    struct Unfolded: Equatable {
        var items: [DeskItem]
        var whole: Bool
    }
    private(set) var open: [String: Unfolded] = [:]
    /// A row shall grow by so many lines, or fold (0). The first page makes room and then calls the last one, which draws it.
    @ObservationIgnored var arrange: ((DeskRow, Int, @escaping () -> Void) -> Void)?

    /// So many lines a row unfolds into: all of them, or twelve and 「还有 N 个」.
    static func lines(_ count: Int) -> Int { min(count, 13) }

    func toggle(_ row: DeskRow, _ model: AppModel) {
        moved = Date()
        guard open[row.id] == nil else {
            arrange?(row, 0) { self.open[row.id] = nil }
            return
        }
        let whole = row.count <= row.items.count
        let count = whole ? thingEntries(row, row.items, hidden: model.hidden).count : row.count
        arrange?(row, Self.lines(count)) {
            self.open[row.id] = Unfolded(items: row.items, whole: whole)
            if !whole { self.fetch(row, model) }
        }
    }

    private func fetch(_ row: DeskRow, _ model: AppModel) {
        Task {
            let all = await model.conversations(of: row)
            guard open[row.id] != nil else { return }
            moved = Date()
            withAnimation(.easeInOut(duration: 0.2)) { open[row.id] = Unfolded(items: all, whole: true) }
        }
    }

    /// Keep unfinished words visible for a new task. Their original conversation belongs to the other computer.
    func clear() {
        all = false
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
