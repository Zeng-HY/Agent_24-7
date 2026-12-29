import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

/// The signs of a conversation and what the window at its right lists.
@MainActor
struct ConversationWindowTests {
    // MARK: Signs

    @Test func oneSignSaysHowAConversationStands() {
        func mark(_ state: String, down: Bool = false, _ change: (inout DeskRecord) -> Void = { _ in }) -> StateMark {
            var record = DeskRecord(key: "codex:a", state: state)
            change(&record)
            return StateMark("running", record, down: down)
        }
        #expect(mark("waiting") == .waiting)
        #expect(mark("running") == .running)
        #expect(mark("running") { $0.stopping = true } == .stopping)
        #expect(mark("running") { $0.unverified = true } == .checking)
        #expect(mark("done") { $0.stopUnconfirmed = true } == .checking)
        // Without the computer nothing is known of what was going on; what was over stays over.
        #expect(mark("running", down: true) == .checking)
        #expect(mark("done", down: true) == .done)
        #expect(mark("failed") == .failed)
        #expect(mark("stopped") == .stopped)
        #expect(mark("idle") == .done)
        // The computer keeps no record of it: its own word counts.
        #expect(StateMark("running", nil, down: false) == .running)
        #expect(StateMark("", nil, down: false) == .done)
    }

    @Test func whatIsDoneAndWasNotReadHasItsDot() {
        let entry = RelatedEntry(id: "codex:a", child: nil, item: nil)
        var record = DeskRecord(key: "codex:a", state: "done")
        record.seen = false
        #expect(entry.mark(record, down: false) == .unread && entry.mark(record, down: true) == .unread)
        record.seen = true
        #expect(entry.mark(record, down: false) == .done)
        record.state = "failed"
        record.seen = false
        #expect(entry.mark(record, down: false) == .failed)
        #expect(entry.mark(nil, down: false) == .done)
    }

    @Test func theRingFollowsThePlan() {
        var record = DeskRecord(key: "codex:a", state: "running")
        #expect(record.part == nil)
        record.plan = DeskPlan(done: 2, total: 5, items: [])
        #expect(record.part == 0.4)
        record.plan = DeskPlan(done: 9, total: 5, items: [])
        #expect(record.part == 1)
    }

    @Test func aFileThatStandsForSeveralCountsAsThem() {
        var record = DeskRecord(key: "codex:a", state: "done")
        #expect(record.madeCount == 0)
        record.made = [DeskMade(name: "a.docx", path: "a", kind: "word"), DeskMade(name: "", path: "b", kind: "more", count: 7)]
        #expect(record.madeCount == 8)
    }

    // MARK: How long it went on

    @Test func theDayIsSaidOnceAndTodayNotAtAll() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let day = calendar
        func at(_ month: Int, _ number: Int, _ hour: Int, _ minute: Int) -> Int64 {
            let date = day.date(from: DateComponents(year: 2026, month: month, day: number, hour: hour, minute: minute))
            return Int64((date?.timeIntervalSince1970 ?? 0) * 1_000)
        }
        let now = at(12, 29, 20, 0)
        func said(_ from: Int64, _ to: Int64) -> String {
            DeskWords.stretch(from, to, now: now, calendar: day) { date in
                let parts = day.dateComponents([.hour, .minute], from: date)
                return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            }
        }
        let english = Labels.english
        #expect(said(at(12, 28, 14, 20), at(12, 28, 19, 41)) == (english ? "Dec 28 14:20–19:41" : "12月28日 14:20–19:41"))
        #expect(said(at(12, 29, 14, 20), at(12, 29, 19, 41)) == "14:20–19:41")
        #expect(said(at(12, 28, 23, 10), at(12, 29, 1, 20)) == (english ? "Dec 28 23:10–1:20" : "12月28日 23:10–1:20"))
        #expect(said(at(11, 3, 9, 0), at(11, 4, 9, 0)) == (english ? "Nov 3 9:00–Nov 4 9:00" : "11月3日 9:00–11月4日 9:00"))
        // Still going on, over at once, or nobody knows when it began.
        #expect(said(at(12, 29, 14, 20), 0) == "14:20")
        #expect(said(at(12, 29, 14, 20), at(12, 29, 14, 20)) == "14:20")
        #expect(said(at(12, 29, 14, 20), at(12, 28, 9, 0)) == "14:20")
        #expect(said(0, at(12, 29, 19, 41)) == "19:41")
        #expect(said(0, 0) == "")
    }

    // MARK: What stands under it

    private func chat(_ id: String, _ title: String = "", app: String = "", at: Int64 = 0, status: String = "") -> Chat {
        var chat = Chat(id: id, title: title)
        chat.app = app
        chat.updated = at
        chat.status = status
        return chat
    }

    private func row(_ id: String, count: Int, _ items: (String, Int)...) throws -> DeskRow {
        try #require(DeskRow(json: ["id": .string(id), "count": .number(Double(count)), "items": .array(items.map {
            ["key": .string($0.0), "at": .number(Double($0.1))]
        })]))
    }

    @Test func subtasksBranchesAndTheComputersRowAreOneList() throws {
        var parent = chat("p", "Parent", app: "codex")
        parent.children = [chat("one", "One"), chat("two", "Two", app: "claude")]
        parent.childCount = 5
        parent.branches = [chat("one", "One again"), chat("fork", "Fork")]
        let row = try row("thread:codex:p", count: 9, ("codex:p", 9), ("claude:two", 8), ("codex:nine", 7))
        let list = RelatedList(parent, row: row, more: [chat("three", "Three"), chat("p", "Itself")])
        #expect(list.entries.map(\.id) == ["codex:one", "claude:two", "codex:three", "codex:fork", "codex:nine"])
        #expect(list.total == 8)
        #expect(list.moreChildren && list.partial)
        #expect(list.entries[1].child?.title == "Two" && list.entries[1].item != nil)
        // Archived ones go, from the number too.
        let hidden = RelatedList(parent, row: row, more: [chat("three", "Three")], hidden: ["codex:one", "codex:nine"])
        #expect(hidden.entries.map(\.id) == ["claude:two", "codex:three", "codex:fork"])
        #expect(hidden.total == 6)
        // All of the row was asked for: nothing is left to load of it.
        let full = (1...8).map { DeskItem(key: "codex:c\($0)") } + [DeskItem(key: "codex:p")]
        let whole = RelatedList(chat("p", app: "codex"), row: try self.row("thread:codex:p", count: 9, ("codex:p", 1)), full: full)
        #expect(whole.total == 8 && whole.entries.count == 8 && !whole.partial && !whole.moreChildren)
        #expect(RelatedList(chat("p", app: "codex"), row: nil).total == 0)
    }

    @Test func whoWaitsComesFirstThenWhoWorksThenTheNewest() throws {
        var parent = chat("p", app: "codex")
        parent.children = [chat("old", "Old", at: 1), chat("new", "New", at: 90), chat("works", "Works", at: 5),
                           chat("asks", "Asks", at: 2), chat("mid", "Mid", at: 50), chat("low", "Low", at: 3)]
        let list = RelatedList(parent, row: nil)
        func record(_ key: String) -> DeskRecord? {
            key == "codex:asks" ? DeskRecord(key: key, state: "waiting") : key == "codex:works" ? DeskRecord(key: key, state: "running") : nil
        }
        #expect(list.first(record: record).map(\.id) == ["codex:asks", "codex:works", "codex:new", "codex:mid"])
        #expect(list.newest(record: record).map(\.id).prefix(3) == ["codex:new", "codex:mid", "codex:works"])
        #expect(list.newest("  mi ", record: record).map(\.id) == ["codex:mid"])
        #expect(list.newest("mi new", record: record).isEmpty)
        #expect(list.newest("codex", record: record).count == 6)
    }

    @Test func theListFillsInWhatThePageDoesNotKnow() throws {
        var page = chat("p", "Page")
        page.branches = [chat("b1"), chat("b2")]
        page.branchCount = 2
        var listed = chat("p", "Listed", app: "codex")
        listed.children = [chat("c1")]
        listed.childCount = 12
        listed.branches = [chat("b1")]
        let both = try #require(RelatedList.parent(current: page, listed: listed, app: "codex"))
        #expect(both.title == "Page" && both.app == "codex")
        #expect(both.children.map(\.id) == ["c1"] && both.childCount == 12)
        #expect(both.branches.count == 2 && both.branchCount == 2)
        // Another conversation of the same number belongs to somebody else.
        #expect(RelatedList.parent(current: page, listed: listed, app: "claude")?.childCount == 0)
        #expect(RelatedList.parent(current: nil, listed: listed, app: "claude")?.title == "Listed")
        #expect(RelatedList.parent(current: nil, listed: nil, app: "claude") == nil)
    }

    // MARK: Who waits elsewhere

    @Test func othersAreWhoWaitsAndWhatNobodyRead() throws {
        var book = DeskBook()
        for (id, items) in [("thread:a:1", ["a:1", "a:kid"]), ("thread:a:2", ["a:2"]), ("thread:a:3", ["a:3", "a:child"]),
                            ("thread:a:4", ["a:4"]), ("thread:a:5", ["a:5"])] {
            let rows: [JSONValue] = items.enumerated().map { n, key in
                ["key": .string(key), "at": .number(Double((Int(id.suffix(1)) ?? 0) * 10 - n)), "parent": .string(n == 0 ? "" : items[0])]
            }
            book.order.append(id)
            book.rows[id] = try #require(DeskRow(json: ["id": .string(id), "items": .array(rows)]))
        }
        let directory = HomeDirectory(book: book, record: { key in
            switch key {
            case "a:child", "a:kid", "a:2": return DeskRecord(key: key, state: "waiting")
            case "a:3", "a:4", "a:5", "a:1":
                var record = DeskRecord(key: key, state: "done")
                record.seen = key == "a:4"
                return record
            default: return nil
            }
        })
        func ids(_ open: String, _ limit: Int = 9) -> [String] { directory.others(than: open, known: [:], limit: limit).map(\.id) }
        // The child of 3 waits, so 3 itself is not said again; 4 was read. What stands under the open one is listed above.
        #expect(ids("a:1") == ["a:child", "a:2", "a:5"])
        #expect(ids("a:2") == ["a:child", "a:kid", "a:5"])
        // Beside an open child its sister still counts, its parent does not.
        #expect(ids("a:child") == ["a:2", "a:kid", "a:5"])
        #expect(ids("a:9", 2) == ["a:child", "a:2"])
    }

    // MARK: What it stands under

    private func reading(_ snapshot: String, _ open: Chat) -> AppModel {
        let model = makeApp()
        let pc = String(repeating: "a", count: 32)
        model.scope = "scope"
        model.device = Computer(id: pc, label: "Desk", connectable: true)
        model.screen = .chats
        model.foreground = false
        model.live()
        model.desk.take(DeskFrame(name: "snapshot", data: jsonValue(snapshot)), pc)
        model.app = open.app
        model.chat = open
        model.screen = .reading
        return model
    }

    private let rows = #"{"run":"r","seq":1,"now":0,"live":[],"order":["thread:codex:a"],"rows":[{"id":"thread:codex:a","kind":"thread","name":"甲","rank":2,"at":1,"count":3,"items":[{"key":"codex:a","app":"codex","title":"甲","at":1},{"key":"claude:b","app":"claude","title":"乙","at":1},{"key":"claude:c","app":"claude","title":"丙","at":1,"parent":"claude:b"}]}]}"#

    @Test func aConversationKnowsWhatItStandsUnder() {
        // The computer's row says it, by the row itself or by the item.
        #expect(reading(rows, chat("a", app: "codex")).openedUnder == nil)
        let under = reading(rows, chat("b", app: "claude")).openedUnder
        #expect(under?.id == "a" && under?.app == "codex" && under?.title == "甲")
        #expect(reading(rows, chat("c", app: "claude")).openedUnder?.title == "乙")
        // The page knows better.
        var page = chat("b", app: "claude")
        page.parent = "x"
        page.parentTitle = "别处"
        page.parentApp = "deepseek"
        let said = reading(rows, page).openedUnder
        #expect(said?.id == "x" && said?.app == "deepseek" && said?.title == "别处")
        // Nobody knows it.
        #expect(reading(rows, chat("z", app: "claude")).openedUnder == nil)
    }

    /// The window of a conversation that stands in another's row must not show, rename or pin the other one.
    @Test func aRowBelongsToItsFirstConversation() throws {
        let main = reading(rows, chat("a", app: "codex"))
        let family = try #require(main.family())
        #expect(family.row?.id == "thread:codex:a")
        #expect(family.list.entries.map(\.id) == ["claude:b", "claude:c"] && family.list.total == 2)
        #expect(main.shownTitle == "甲" && main.shownNameID == "thread:codex:a")

        let child = reading(rows, chat("b", app: "claude"))
        let under = try #require(child.family())
        #expect(under.row == nil && under.list.entries.map(\.id) == ["claude:c"] && under.list.total == 1)
        #expect(!under.list.partial)
        #expect(child.shownTitle == "乙" && child.shownNameID == "thread:claude:b")
        #expect(child.ownRow(of: "claude:b") == nil && child.ownRow(of: "codex:a")?.name == "甲")
        // Opened by a link: no title of its own, and not the name of the row it stands in either.
        let last = reading(rows.replacingOccurrences(of: "丙", with: ""), chat("c", app: "claude"))
        #expect(last.shownTitle == "")
        let empty = try #require(last.family())
        #expect(empty.list.total == 0)

        // An older computer's row stands for all its conversations together.
        let old = reading(rows.replacingOccurrences(of: "thread:codex:a", with: "one:7"), chat("b", app: "claude"))
        #expect(old.ownRow(of: "claude:b")?.id == "one:7" && old.shownNameID == "one:7")
        // One the computer does not list can still be named where the rows are threads.
        #expect(reading(rows, chat("z", app: "claude")).shownNameID == "thread:claude:z")
        // Where the rows are things, one that stands in none of them has no name to change.
        #expect(reading(rows.replacingOccurrences(of: "thread:codex:a", with: "one:7"), chat("z", app: "claude")).shownNameID == nil)
    }

    /// The page slides away with what it showed.
    @Test func theWindowKeepsItsConversationWhileThePageLeaves() {
        let model = reading(rows, chat("b", app: "claude"))
        #expect(model.openItem?.key == "claude:b")
        model.back()
        #expect(model.screen == .chats && model.openItem == nil)
        #expect(model.shownItem?.key == "claude:b" && model.openedUnder?.title == "甲")
    }

    // MARK: Folders in their turn

    @Test func foldersAreInTheTurnOfTheNewestConversations() throws {
        var book = DeskBook()
        for (id, at, folder) in [("one:a:1", 5, "site"), ("one:a:2", 9, "bridge"), ("one:a:3", 7, "")] {
            book.order.append(id)
            book.rows[id] = try #require(DeskRow(json: ["id": .string(id), "at": .number(Double(at)), "items": [
                ["key": .string(String(id.dropFirst(4))), "folder": .string(folder), "at": .number(Double(at))]]]))
        }
        var live = DeskRecord(key: "a:2", state: "running")
        live.cwd = #"D:\work\bridge"#
        book.live["a:2"] = live
        #expect(book.places == [#"D:\work\bridge"#, "site"])
    }
}
