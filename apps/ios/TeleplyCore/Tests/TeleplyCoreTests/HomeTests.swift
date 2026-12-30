import Foundation
import Testing
@testable import TeleplyModel

struct HomeTests {
    private func row(_ id: String, _ keys: [String], at: Int64 = 0, pinned: Bool = false) throws -> DeskRow {
        let items: [JSONValue] = keys.map { ["key": .string($0), "title": .string("Title " + $0)] }
        return try #require(DeskRow(json: ["id": .string(id), "name": .string(id), "items": .array(items),
                                            "at": .number(Double(at)), "pinned": .bool(pinned)]))
    }

    private func board(_ rows: [DeskRow], _ records: [DeskRecord], jobs: [NewJob] = []) -> HomeBoard {
        var book = DeskBook()
        book.ready = true
        book.order = rows.map(\.id)
        for row in rows { book.rows[row.id] = row }
        for rec in records { book.live[rec.key] = rec }
        return homeBoard(book, record: { book.live[$0] }, jobs: jobs)
    }

    private func running(_ key: String, _ start: Int64) -> DeskRecord {
        var rec = DeskRecord(key: key, state: "running")
        rec.started = start
        rec.step = "Draft"
        rec.plan = DeskPlan(done: 1, total: 3)
        return rec
    }

    @Test func startOrderAndNames() throws {
        var pair = try row("pair", ["codex:b", "codex:a"])
        pair.items[0].matter = "Outline"
        pair.items[1].matter = "Details"
        let third = try row("other", ["claude:c"])
        let jobs = board([pair, third], [running("codex:b", 9), running("codex:a", 3), running("claude:c", 0)]).going
        #expect(jobs.map(\.id) == ["codex:a", "claude:c"])
        #expect(jobs.map(\.name) == ["pair", "other"])
        #expect(jobs.first?.others == 1)
        #expect(jobs.allSatisfy { $0.done == 1 && $0.total == 3 && $0.line == "Draft" })
        let tied = board([pair], [running("codex:b", 1), running("codex:a", 1)])
        #expect(tied.going.map(\.id) == ["codex:a"])
        #expect(tied.rows.first?.running.map(\.id) == ["codex:a", "codex:b"])
    }

    @Test func childrenAndWaits() throws {
        var pair = try row("pair", ["codex:b", "codex:a"])
        pair.items[0].parent = "codex:a"
        let child = running("codex:b", 2)
        var parent = running("codex:a", 1)
        let both = board([pair], [child, parent])
        #expect(both.going.map(\.id) == ["codex:a"])
        #expect(both.going.first?.others == 1)
        parent.state = "waiting"
        var card = DeskCard(id: "q", qid: "q1")
        card.since = 7
        parent.cards = [card]
        var earlier = running("claude:c", 4)
        earlier.state = "waiting"
        let waiting = board([pair, try row("other", ["claude:c"])], [child, parent, earlier])
        #expect(waiting.going.isEmpty)
        #expect(waiting.asks.map(\.id) == ["claude:c", "codex:a"])
        let all = [HomeSort.state, .who, .project].map { homeGroups(waiting, by: $0) }
        #expect(all.allSatisfy { $0.flatMap(\.tiles).count == 2 })
    }

    @Test func papersAndGroups() throws {
        var mixed = try row("mixed", ["codex:a", "claude:b", "codex:c"], at: 2, pinned: true)
        mixed.items[2].matter = "Part"
        mixed.items[1].at = 15
        var older = DeskRecord(key: "claude:b", state: "done")
        older.ended = 8
        older.seen = false
        older.made = [DeskMade(name: "b", path: "b", kind: "word")]
        var newer = DeskRecord(key: "codex:c", state: "done")
        newer.seen = false
        newer.ended = 9
        newer.latest = "Ready"
        newer.made = [DeskMade(name: "c", path: "c", kind: "picture", n: 3), DeskMade(name: "", path: "", kind: "more")]
        let rows = try [row("pin", ["codex:p"], at: 1, pinned: true), row("recent", ["codex:r"], at: 100),
                        row("pin2", ["codex:s"], at: 55, pinned: true), mixed]
        let page = board(rows, [older, newer])
        #expect(page.things.map(\.name) == ["mixed", "pin", "pin2", "recent"])
        let paper = try #require(page.things.first)
        #expect(paper.busy == 0 && paper.fresh && paper.at == 9 && paper.top.key == "codex:c")
        #expect(paper.line == "Part" + DeskWords.colon + "Ready")
        #expect(paper.made.map(\.file.name) == ["c", "b"])
        #expect(paperFace(name: "", item: paper.top, record: newer) == .picture(key: "codex:c", n: 3, at: 9))
        #expect(homeGroups(page, by: .state).map(\.kind) == [.fresh, .pinned, .before])
        let projects = homeGroups(page, by: .project, projects: ["codex:r": "R", "codex:c": "C"])
        #expect(projects.map(\.title) == ["R", "C", ""])
        #expect(projects.last?.kind == .loose)
        #expect(board([mixed], []).things.first?.top.key == "claude:b")
    }

    @Test func mixedRowKeepsEveryQuestionAndChangesPositionOnlyOnce() throws {
        var mixed = try row("paper", ["codex:p", "claude:c", "codex:w", "deepseek:d"])
        mixed.items[1].parent = "codex:p"
        var first = DeskRecord(key: "claude:c", state: "waiting")
        var early = DeskCard(id: "one", qid: "shared")
        early.since = 2
        var late = DeskCard(id: "two", qid: "other")
        late.since = 6
        late.answerable = false
        first.cards = [early, late]
        var second = DeskRecord(key: "codex:w", state: "waiting")
        early.since = 4
        second.cards = [early]
        let work = running("codex:p", 1)
        var done = DeskRecord(key: "deepseek:d", state: "done")
        done.seen = false
        done.made = [DeskMade(name: "draft", path: "draft", kind: "word")]

        let page = board([mixed], [first, second, work, done])
        #expect(page.asks.map(\.id) == ["claude:c"])
        #expect(page.going.isEmpty && page.things.isEmpty)
        #expect(page.questions.map(\.ask.id) == ["claude:c", "codex:w", "claude:c"])
        #expect(Set(page.questions.map(\.id)).count == 3)
        #expect(page.questions.last?.card.answerable == false)
        let tiles = homeGroups(page, by: .state).flatMap(\.tiles)
        #expect(tiles.count == 1 && tiles.first?.item?.key == "claude:c")
        let detail = try #require(tiles.first?.detail)
        #expect(detail.running.map(\.id) == ["codex:p"])
        #expect(detail.paper?.unreadMade.first?.item.key == "deepseek:d")
        #expect(detail.paper?.busy == 3)
        let entries = thingEntries(detail.row, [])
        #expect(entries.map(\.id) == mixed.items.map(\.key))
        #expect(entries.map(\.depth) == [0, 1, 0, 0])

        let working = board([mixed], [work, done])
        #expect(working.going.map(\.id) == ["codex:p"])
        #expect(working.things.isEmpty && working.asks.isEmpty)
        #expect(working.rows.first?.paper?.unreadMade == detail.paper?.unreadMade)
        #expect(board([mixed], [done]).things.first?.top.key == "deepseek:d")
    }

    @Test func groupsUseTheirOwnMembersAndChildTargets() throws {
        var mixed = try row("team", ["codex:p", "claude:c", "codex:s", "claude:d", "deepseek:e"])
        mixed.items[1].parent = "codex:p"
        mixed.items[3].at = 50
        var child = running("claude:c", 1)
        child.folder = "Charts"
        var ask = DeskRecord(key: "codex:s", state: "waiting")
        ask.folder = "Mail"
        var result = DeskRecord(key: "claude:d", state: "done")
        result.folder = "Draft"
        result.made = [DeskMade(name: "read", path: "d", kind: "pdf")]
        let page = board([mixed], [running("codex:p", 2), child, ask, result])
        let who = homeGroups(page, by: .who)
        #expect(who.map(\.app) == ["claude", "codex", "deepseek"])
        #expect(who.map(\.tiles.count) == [1, 1, 1])
        #expect(who.flatMap(\.tiles).compactMap(\.item?.key) == ["claude:c", "codex:s", "deepseek:e"])
        #expect(who.first?.tiles.first?.detail?.members.map(\.key) == ["claude:c", "claude:d"])
        #expect(who.first?.tiles.first?.detail?.paper?.made.first?.item.key == "claude:d")
        let groups = homeGroups(page, by: .project, projects: ["codex:p": "Charts", "codex:s": "Decide"])
        #expect(groups.map(\.title) == ["Draft", "Charts", "Decide", ""])
        #expect(groups.flatMap(\.tiles).compactMap(\.item?.key) == ["claude:d", "codex:p", "codex:s", "deepseek:e"])
        #expect(groups[1].tiles.first?.going?.others == 1)
        #expect(groups.last?.kind == .loose)
    }

    @Test func filesKeepTheirSourceAfterReading() throws {
        let pack = try row("pack", ["codex:a", "claude:b", "claude:c", "codex:d"])
        var read = DeskRecord(key: "codex:a", state: "done")
        read.ended = 25
        read.made = [DeskMade(name: "shared", path: "x", kind: "pdf")]
        var unread = DeskRecord(key: "claude:b", state: "done")
        unread.ended = 7
        unread.seen = false
        unread.made = read.made + [DeskMade(name: "two", path: "b", kind: "word", n: 1)]
        var old = DeskRecord(key: "claude:c", state: "done")
        old.ended = 10
        old.made = [DeskMade(name: "old", path: "old", kind: "text"), DeskMade(name: "", path: "", kind: "more")]
        var active = running("codex:d", 2)
        active.made = read.made
        let paper = try #require(board([pack], [read, unread, old, active]).rows.first?.paper)
        #expect(paper.made.map(\.item.key) == ["claude:b", "claude:b", "codex:a", "claude:c"])
        #expect(Set(paper.made.map(\.id)).count == 4)
        #expect(paper.unreadMade.map(\.file.name) == ["shared", "two"])
        unread.seen = true
        let seen = try #require(board([pack], [read, unread, old]).things.first)
        #expect(!seen.fresh && seen.unreadMade.isEmpty)
        #expect(seen.made.map(\.file.name) == ["shared", "old", "shared", "two"])
        let who = homeGroups(board([pack], [read, unread, old]), by: .who)
        #expect(who.map(\.app) == ["claude", "codex"])
        #expect(who.first?.tiles.first?.thing?.made.map(\.file.name) == ["old", "shared", "two"])
    }

    @Test func loadedChildrenBeyondSummaryRespectVisibility() throws {
        var short = try row("tree", ["codex:parent"])
        short.count = 3
        var child = DeskItem(key: "claude:child")
        child.parent = "codex:parent"
        var waiting = DeskRecord(key: child.key, state: "waiting")
        waiting.cards = [DeskCard(id: "q", qid: "qid")]
        var book = DeskBook()
        book.order = [short.id]
        book.rows[short.id] = short
        let all = [short.id: [child, child, DeskItem(key: "codex:hidden")]]
        let page = homeBoard(book, record: { $0 == child.key ? waiting : nil }, hidden: ["codex:hidden"], all: all)
        #expect(page.questions.map(\.ask.id) == [child.key])
        let row = try #require(page.asks.first?.row)
        #expect(row.count == 2)
        #expect(thingEntries(row, []).map(\.depth) == [0, 1])
        #expect(homeBoard(book, record: { _ in nil }, away: [short.id], all: all).rows.isEmpty)
    }

    @Test func unfoldingAndCreation() throws {
        var parent = try row("root", ["codex:a"])
        parent.items[0].at = 1
        var child = DeskItem(key: "codex:b", at: 2)
        child.parent = "codex:a"
        var leaf = DeskItem(key: "codex:c", at: 3)
        leaf.parent = child.key
        let entries = thingEntries(parent, [child, leaf, child])
        #expect(entries.map(\.id) == ["codex:a", "codex:c", "codex:b"])
        #expect(entries.map(\.depth) == [0, 1, 1])
        var job = NewJob(request: "one", app: "codex", folder: "", projectless: true, label: "", text: "Begin", body: [:], pending: [:], created: 1)
        #expect(board([parent], [], jobs: [job]).going.map(\.id) == ["new:one"])
        job.pending = ["id": "a", "state": "accepted"]
        #expect(board([parent], [], jobs: [job]).going.isEmpty)
        #expect(board([], [running("codex:a", 1)], jobs: [job]).going.isEmpty)
    }

    @Test func thingIsNamedOnce() {
        let own = DeskItem(key: "codex:a", title: "Lease · What to check")
        #expect(SayTarget.chat(own, quote: "").name(under: "Lease") == "Lease · What to check")
        #expect(SayTarget.chat(own, quote: "").name(under: "Flat") == "Flat · Lease · What to check")
        #expect(SayTarget.answer(own, qid: "q").name(under: "") == "Lease · What to check")
        #expect(SayTarget.chat(DeskItem(key: "codex:b"), quote: "").name(under: "Lease") == "Lease")
        #expect(SayTarget.fresh(app: "codex", folder: "", projectless: true).name(under: "") == "")
    }

    @Test func counts() {
        for (line, value, unit) in [
            ("有 3 处要问房东：押金、提前搬走、空调。", "3", "处"),
            ("23 张发票，一共 4,318 元。", "4,318", "元"),
            ("微信的文件占了 63 GB，最大。", "63", "GB"),
            ("排了 8 周，每周三次", "8", "周"),
            ("2 files, total 12 pages. Then 7 errors", "12", "pages"),
            ("等了 1.5 分钟！还有 3 天", "1.5", "分钟"),
            ("向前 6 米", "6", "米"), ("称了2斤", "2", "斤"), ("还差 8 克", "8", "克")
        ] {
            let result = paperNumber(line)
            #expect(result?.value == value && result?.unit == unit)
        }
        for line in ["第 5 页换成柱子了", "12 月 3 日出发", "改到 v2.3 了", "完成 2/5", "要 3-5 天", "按 20 分打 13 分",
                     "1,204,331 行", "3 到 5 天", "2026年", "12:30 分", "v2.3 GB", "A3页", "2/5 页", "3 miles", "3 to 5 days", "Done.\n5 pages"] {
            #expect(paperNumber(line) == nil)
        }
    }
}
