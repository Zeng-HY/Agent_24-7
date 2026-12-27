import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

@MainActor
struct PaperShelfTests {
    let time = HandPacer()
    let store = LocalStore(folder: temporaryFolder())

    private func shelf() -> PaperShelf {
        let clock = time
        let shelf = PaperShelf(store: store, pacer: clock, now: { clock.now })
        shelf.bind(scope: "scope", device: "pc", store: true)
        return shelf
    }

    private func saved() async -> String {
        await store.detail(scope: "scope", device: "pc", app: "@desk", chat: "all", kind: "snapshot") ?? ""
    }

    private func picture() -> DeskBook {
        let rec = DeskComputer.rec("done", 1, #","latest":"Private answer","made":[{"name":"hidden","path":"secret","kind":"pdf"}]"#)
        var book = DeskBook().take(DeskFrame(name: "snapshot", data: jsonValue(DeskComputer.picture([rec]))), own: 0)
        book.rows["one:codex:a"]?.items[0].line = "Private preview"
        return book
    }

    @Test func onlyMetadataSurvives() async throws {
        let memory = shelf()
        let book = picture()
        memory.note(book, offered: true, record: { book.live[$0] })
        #expect(memory.faces["codex:a"] == .file(kind: "pdf"))
        #expect(memory.book.live.isEmpty && memory.book.list.first?.items.first?.line == "")
        await time.advance(1_000)
        let text = await saved()
        #expect(!text.isEmpty)
        for word in ["line", "latest", "Private", "secret", "hidden", "live"] { #expect(!text.contains(word)) }
        let data = try JSONValue.parse(Data(text.utf8))
        #expect(data["v"].int() == 1 && data["rows"].array.count == 1)
        let other = shelf()
        #expect(await soon { other.book.ready })
        #expect(other.book == memory.book && other.faces == memory.faces)
        other.bind(scope: "other", device: "pc", store: true)
        await calm()
        #expect(!other.book.ready && other.faces.isEmpty)
    }

    @Test func writesAreSpacedAndSwitchesFlush() async {
        let memory = shelf()
        var book = picture()
        memory.note(book, offered: true, record: { book.live[$0] })
        await time.advance(999)
        #expect(await saved() == "")
        await time.advance(1)
        let first = await saved()
        #expect(!first.isEmpty)
        memory.note(book, offered: true, record: { book.live[$0] })
        await calm()
        #expect(!time.wakes(in: 10_000))
        book.rows["one:codex:a"]?.name = "Second"
        memory.note(book, offered: true, record: { book.live[$0] })
        await time.advance(9_999)
        #expect(await saved() == first)
        await time.advance(1)
        #expect(await saved().contains("Second"))
        memory.note(book, offered: false, record: { _ in nil })
        memory.bind(scope: "scope", device: "other", store: false)
        await calm()
        let last = await saved()
        #expect(jsonValue(last)["older"].bool())
        #expect(!memory.older && !memory.book.ready)
    }

    @Test func demoRemembersOnlyItsFirstRowsAndFaces() async throws {
        let memory = PaperShelf(store: store, pacer: time, now: { [time] in time.now })
        memory.bind(scope: "scope", device: "pc", store: false)
        var book = DeskBook()
        book.ready = true
        for n in 0..<121 {
            let id = String(n)
            let items: [JSONValue] = (0..<4).map { ["key": .string("codex:\(id)-\($0)")] }
            book.order.append(id)
            book.rows[id] = try #require(DeskRow(json: ["id": .string(id), "items": .array(items)]))
        }
        memory.note(book, offered: true) { key in
            var record = DeskRecord(key: key, state: "done")
            record.made = [DeskMade(name: "x", path: "x", kind: "word")]
            return record
        }
        memory.bind(scope: "scope", device: "other", store: false)
        memory.bind(scope: "scope", device: "pc", store: false)
        #expect(memory.book.list.count == 120 && memory.faces.count == 400)
        #expect(memory.book.rows["120"] == nil)
        #expect(await saved() == "")
    }

    @Test func hundredProgressFrames() async {
        let memory = PaperShelf(store: nil, pacer: time, now: { [time] in time.now })
        memory.bind(scope: "scope", device: "pc", store: false)
        var page = DeskBook()
        page.ready = true
        page.run = "server"
        for n in 0..<1_000 {
            let id = String(n), key = "codex:" + id
            page.order.append(id)
            page.rows[id] = DeskRow(json: ["id": .string(id), "items": [["key": .string(key), "line": "Private"]]])
            // Include completed records outside the shelf, and an in-page row with no live record.
            if n < 119 || n == 999 {
                var rec = DeskRecord(key: key, state: n == 0 ? "running" : "done")
                rec.latest = "63 GB. Private"
                page.live[key] = rec
            }
        }
        memory.note(page, offered: true) { page.live[$0] }
        await time.advance(1_000)
        let before = memory.book, faces = memory.faces
        #expect(before.rows.count == 120 && faces.count == 118)
        var lookups = 0
        var elapsed = Duration.zero
        let clock = ContinuousClock()
        for step in 1...100 {
            page.seq += 1
            page.live["codex:0"]?.v += 1
            page.live["codex:0"]?.step = "Private progress \(step)"
            page.rows["0"]?.items[0].line = "Preview \(step)"
            let start = clock.now
            memory.note(page, offered: true) { key in
                lookups += 1
                return page.live[key]
            }
            elapsed += start.duration(to: clock.now)
        }
        print("PaperShelf 100 progress frames on MainActor: \(elapsed), record lookups: \(lookups)")
        #expect(lookups == 0) // No record lookup means no paperFace or number extraction either.
        #expect(memory.book == before && memory.faces == faces)
        await calm()
        #expect(!time.wakes(in: 1_000))
        page.live["codex:0"]?.state = "done"
        page.live["codex:0"]?.v += 1
        memory.note(page, offered: true) { key in
            lookups += 1
            return page.live[key]
        }
        #expect(lookups == 1)
        #expect(memory.faces["codex:0"] == .number(value: "63", unit: "GB"))

        page.rows["0"]?.items[0].title = "Renamed"
        page.order.swapAt(1, 121)
        page.rows["2"] = nil
        memory.note(page, offered: true) { page.live[$0] }
        #expect(memory.book.rows["0"]?.items[0].title == "Renamed")
        #expect(memory.book.rows["0"]?.items[0].line == "")
        #expect(memory.book.order[1] == "121" && memory.book.order.count == 120)
        #expect(memory.faces["codex:1"] == nil && memory.faces["codex:2"] == nil)
    }

    @Test func seenThenGoneAndFeedRestart() {
        let memory = shelf()
        var page = picture()
        page.live["codex:a"]?.seen = false
        memory.note(page, offered: true) { page.live[$0] }
        page.live["codex:a"]?.seen = true
        page.live["codex:a"]?.v = 2
        memory.note(page, offered: true) { page.live[$0] }
        let seen = page.live.removeValue(forKey: "codex:a")
        memory.note(page, offered: true) { page.live[$0] }
        #expect(memory.faces["codex:a"] == .file(kind: "pdf"))
        page.live["codex:a"] = seen
        memory.note(page, offered: true) { page.live[$0] }
        page.run = "new server"
        page.live["codex:a"]?.made = []
        page.live["codex:a"]?.latest = "12 GB. Private"
        memory.note(page, offered: true) { page.live[$0] }
        #expect(memory.faces["codex:a"] == .number(value: "12", unit: "GB"))
        #expect(memory.book.live.isEmpty && memory.book.rows["one:codex:a"]?.items[0].line == "")
    }

    @Test func locallyAnsweredPlanCanSupplyAFace() {
        let memory = shelf()
        var page = picture()
        page.live["codex:a"]?.state = "waiting"
        page.live["codex:a"]?.ended = 9
        memory.note(page, offered: true) { page.live[$0] }
        #expect(memory.faces.isEmpty)
        memory.note(page, offered: true) { key in
            var shown = page.live[key]
            shown?.state = "done"
            return shown
        }
        #expect(memory.faces["codex:a"] == .file(kind: "pdf"))
    }

    @Test func rapidSwitchThenColdStart() async {
        let folder = temporaryFolder()
        let disk = LocalStore(folder: folder)
        let memory = PaperShelf(store: disk, pacer: time, now: { [time] in time.now })
        var page = picture()
        memory.bind(scope: "scope", device: "pc", store: true)
        memory.note(page, offered: true) { page.live[$0] }
        memory.bind(scope: "other", device: "pc", store: true)
        #expect(!memory.book.ready && memory.faces.isEmpty)
        page.live["codex:a"]?.made[0].kind = "word"
        memory.note(page, offered: true) { page.live[$0] }
        #expect(memory.faces["codex:a"] == .file(kind: "word"))
        memory.bind(scope: "scope", device: "second", store: true)
        #expect(!memory.book.ready && memory.faces.isEmpty)
        page.live["codex:a"]?.made[0].kind = "excel"
        memory.note(page, offered: true) { page.live[$0] }
        memory.bind(scope: "", device: "", store: true)
        #expect(!memory.book.ready && memory.faces.isEmpty)
        memory.bind(scope: "scope", device: "pc", store: true)
        #expect(await soon { memory.book.ready })
        #expect(memory.faces["codex:a"] == .file(kind: "pdf"))

        let cold = LocalStore(folder: folder)
        let restarted = PaperShelf(store: cold, pacer: time, now: { [time] in time.now })
        for (scope, device, kind) in [("scope", "pc", "pdf"), ("other", "pc", "word"), ("scope", "second", "excel")] {
            restarted.bind(scope: scope, device: device, store: true)
            #expect(await soon { restarted.book.ready })
            #expect(restarted.faces["codex:a"] == .file(kind: kind))
            let text = await cold.detail(scope: scope, device: device, app: "@desk", chat: "all", kind: "snapshot") ?? ""
            #expect(!text.isEmpty && !text.contains("Private") && !text.contains("secret"))
        }
    }

    @Test func oldFeedAndRecovery() async {
        let memory = shelf()
        let computer = DeskComputer(), clock = time
        computer.trouble(404)
        let link = DeskLink(pacer: clock, now: { clock.now }, newID: { newSideChatRequestID() })
        var changes = 0
        link.drawn = { [weak link] in
            guard let link else { return }
            changes += 1
            memory.note(link.book, offered: link.offered, record: { link.record($0) })
        }
        let pc = String(repeating: "a", count: 32)
        link.bind(device: pc, client: RelayClient(origin: .default, transport: computer), foreground: true, place: pc)
        #expect(await soon { memory.older })
        await time.advance(1_000)
        let restored = shelf()
        #expect(await soon { restored.older })
        link.take(DeskFrame(name: "snapshot", data: jsonValue(DeskComputer.picture([]))), pc)
        link.take(DeskFrame(name: "beat", data: ["now": 9000]), pc)
        #expect(changes == 2 && !memory.older)
    }
}
