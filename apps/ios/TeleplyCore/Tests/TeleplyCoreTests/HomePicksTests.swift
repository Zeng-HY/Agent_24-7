import Testing
@testable import TeleplyModel

struct HomePicksTests {
    private let apps = ["codex", "claude", "deepseek", "antigravity"]

    @Test func tapsNarrowThenExpandAndAllOrNoneClearTheFilter() {
        var filter = SourceFilter(apps: apps)
        #expect(!filter.on && filter.single == nil)
        filter.tap("codex")
        #expect(filter.on && filter.single == "codex")
        #expect(apps.filter(filter.allows) == ["codex"])
        filter.tap("claude")
        #expect(filter.single == nil && filter.on)
        #expect(apps.filter(filter.allows) == ["codex", "claude"])
        filter.tap("deepseek")
        filter.tap("antigravity")
        #expect(!filter.on && filter.lit.isEmpty && filter.single == nil)
        #expect(apps.allSatisfy(filter.allows))
        filter.tap("claude")
        filter.tap("claude")
        #expect(!filter.on && filter.single == nil && apps.allSatisfy(filter.allows))
    }

    @Test func missingAssistantTemporarilyShowsEverything() {
        var filter = SourceFilter(apps: apps)
        filter.tap("codex")
        filter.offer(Array(apps.dropFirst()))
        #expect(!filter.on && filter.single == nil && filter.apps.allSatisfy(filter.allows))
        filter.offer(apps)
        #expect(filter.single == "codex" && apps.filter(filter.allows) == ["codex"])
    }

    private func directory(jobs: [NewJob] = []) throws -> HomeDirectory {
        var items: [JSONValue] = (1...12).map { ["key": .string("a:\($0)"), "at": .number(Double($0))] }
        items += [
            ["key": "b:last", "at": 13], ["key": "a:child", "parent": "a:1", "at": 20],
            ["key": "a:bot", "by": "program", "at": 30], ["key": "a:@new", "at": 40]
        ]
        let row = try #require(DeskRow(json: ["id": "obj:test", "items": .array(items)]))
        var book = DeskBook()
        book.order = [row.id]
        book.rows[row.id] = row
        return HomeDirectory(book: book, record: { key in
            switch key {
            case "a:child": DeskRecord(key: key, state: "waiting")
            case "a:2": DeskRecord(key: key, state: "running")
            default: nil
            }
        }, jobs: jobs)
    }

    @Test func recentMainConversationsFillTenAfterFiltering() throws {
        let homeList = try directory()
        let newest = (3...12).reversed().map { "a:\($0)" }
        #expect(homeList.recents(known: [:]).map(\.id) == ["b:last"] + Array(newest.prefix(9)))
        let filtered = homeList.recents(known: [:]) { $0.item.app == "a" }
        #expect(filtered.map(\.id) == newest)
    }

    @Test func creationThenWaitingChildThenRunningThenNewestWithoutRepeats() throws {
        let job = NewJob(request: "draft", app: "a", folder: "", projectless: true, label: "", text: "start",
                         body: [:], pending: ["state": "creating"], created: 1)
        let homeList = try directory(jobs: [job])
        #expect(homeList.suggestions(known: [:]).map(\.id) == [job.preview, "a:child", "a:2"])
        let ids = homeList.suggestions(known: [:], limit: 30).map(\.id)
        #expect(ids == [job.preview, "a:child", "a:2", "b:last"] + (3...12).reversed().map { "a:\($0)" })
        #expect(Set(ids).count == ids.count)
    }
}
