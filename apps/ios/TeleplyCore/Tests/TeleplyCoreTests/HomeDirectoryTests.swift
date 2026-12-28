import Foundation
import Testing
@testable import TeleplyModel

struct HomeDirectoryTests {
    private func row(_ id: String, _ items: [JSONValue], count: Int = 0, pinned: Bool = false) throws -> DeskRow {
        try #require(DeskRow(json: ["id": .string(id), "items": .array(items), "name": "对象",
                                    "count": .number(Double(count)), "pinned": .bool(pinned)]))
    }

    private func book(_ rows: [DeskRow]) -> DeskBook {
        var book = DeskBook()
        book.order = rows.map(\.id)
        for row in rows { book.rows[row.id] = row }
        return book
    }

    @Test func mergedObjectsKeepTheirRootsAndChildren() throws {
        let merged = try row("obj:test", [
            ["key": "a:1", "title": "First", "at": 100],
            ["key": "b:2", "title": "Second", "at": 200],
            ["key": "c:3", "title": "Nested", "parent": "d:4", "at": 500],
            ["key": "d:4", "parent": "a:1", "at": 300]
        ])
        let result = HomeDirectory(book: book([merged]), record: { _ in nil })
        #expect(result.quiet.map(\.title) == ["Second", "First"])
        #expect(result.children["a:1"]?.map(\.id) == ["c:3", "d:4"])
        #expect(result.children["b:2"] == nil)
        #expect(result.roots["c:3"] == "a:1")
        #expect(result.search(["nested"]).map(\.id) == ["a:1"])
        #expect(result.quiet.first?.childCount == 0)
    }

    @Test func threadCountAndExpansionBeyondPreview() throws {
        let root: JSONValue = ["key": "a:p", "title": "Root"]
        let row = try row("thread:a:p", [["key": "b:1", "parent": "a:p"], root], count: 50)
        let partial = HomeDirectory(book: book([row]), record: { _ in nil })
        #expect(partial.quiet.first?.childCount == 49)
        #expect(partial.partial.count == 1)
        var payload = [root]
        for n in 1...49 {
            payload.append(["key": .string("b:\(n)"), "child": true, "at": .number(Double(n))])
        }
        let extra = HomeDirectory.expanded(.array(payload), row: row)
        let full = HomeDirectory(book: book([row]), record: { _ in nil }, extra: [row.id: extra])
        #expect(full.quiet.map(\.id) == ["a:p"])
        #expect(full.children["a:p"]?.count == 49)
        #expect(full.children["a:p"]?.first?.id == "b:49")
        #expect(full.partial.isEmpty)
        let legacy = try self.row("obj:shared", [root, ["key": "z:p"]])
        let ambiguous = HomeDirectory.expanded([root, ["key": "z:p"], ["key": "b:1", "child": true]], row: legacy)
        #expect(ambiguous.last?.parent == "")
    }

    @Test func offlineThreadMetadataIsSearchableWithoutACurrentTurn() throws {
        let row = try self.row("thread:a:release", [["key": "a:release", "title": "Release",
            "created": 100, "at": 200, "folder": "App", "effort": "ultra",
            "model": "Sample", "old_names": ["Design review"]]])
        let directory = HomeDirectory(book: book([row]), record: { _ in nil })
        let item = try #require(directory.quiet.first)
        #expect(item.created == 100 && item.project == "App")
        #expect(item.matches(["Ultra", "review", "sample"]))
    }

    @Test func sortsAndGroupsKeepPinsAndWaitingAhead() throws {
        let rows = try [
            row("one:a:old", [["key": "a:old", "at": 10]]),
            row("one:b:new", [["key": "b:new", "at": 20]]),
            row("one:a:pin", [["key": "a:pin", "at": 5]], pinned: true),
            row("one:b:ask", [["key": "b:ask"]]),
            row("one:c:run", [["key": "c:run"]])
        ]
        let source = book(rows)
        var old = Chat(id: "old", title: "Old")
        old.created = 7
        old.folder = "Work"
        var new = Chat(id: "new", title: "New")
        new.created = 4
        new.folder = "Work"
        func directory(_ order: HomeOrder, _ group: HomeSort) -> HomeDirectory {
            HomeDirectory(book: source, record: { key in
                switch key {
                case "b:ask": DeskRecord(key: key, state: "waiting")
                case "c:run": DeskRecord(key: key, state: "running")
                default: nil
                }
            }, chats: ["a:old": old, "b:new": new], order: order, group: group)
        }
        let latest = directory(.newest, .state)
        #expect(latest.active.map(\.id) == ["b:ask", "c:run"])
        #expect(latest.quiet.map(\.id) == ["a:pin", "b:new", "a:old"])
        #expect(directory(.oldest, .who).quiet.map(\.id) == ["a:pin", "a:old", "b:new"])
        #expect(directory(.created, .project).quiet.map(\.id) == ["a:pin", "a:old", "b:new"])
        #expect(directory(.created, .project).list.last?.topics.count == 2)
        #expect(directory(.newest, .who).list.map(\.id) == ["a", "b"])
    }

    @Test func searchIncludesPreviousTitleAndEffortWithoutDuplicates() throws {
        let row = try row("obj:test", [["key": "a:1", "title": "发布"], ["key": "a:2", "line": "Ultra"]])
        var record = DeskRecord(key: "a:1", state: "done")
        record.have["model"] = DeskPick("model-id", "Model X")
        record.have["effort"] = DeskPick("ultra", "Ultra")
        let data = HomeDirectory(book: book([row]), record: { $0 == record.key ? record : nil },
                                 previous: [record.key: ["样稿", "样稿"]])
        #expect(data.search(["样稿", "ULTRA"]).map(\.id) == ["a:1"])
        #expect(data.search(["ultra"]).map(\.id) == ["a:1", "a:2"])
        #expect(data.search(["model-id"]).first?.aliases == ["样稿"])
        let hidden = HomeDirectory(book: book([row]), record: { _ in nil }, hidden: ["a:1"])
        #expect(hidden.topics["a:1"] == nil)
        let away = HomeDirectory(book: book([row]), record: { _ in nil }, away: [row.id])
        #expect(away.topics.isEmpty)
    }

    @Test func unverifiedOverridesProgressAndStop() {
        let item = DeskItem(key: "a:1")
        var rec = DeskRecord(key: item.key, state: "running")
        #expect(HomeTopic(item, record: rec).status == .running)
        #expect(HomeTopic(item, record: rec, down: true).status == .checking)
        rec.unverified = true
        rec.verifiedAt = 1_700_000_000_000
        #expect(HomeTopic(item, record: rec).status == .checking)
        rec.state = "stopped"
        rec.unverified = false
        rec.stopUnconfirmed = true
        #expect(HomeTopic(item, record: rec).status == .checking)
        rec.stopUnconfirmed = false
        #expect(HomeTopic(item, record: rec, down: true).status == .quiet)
    }
}
