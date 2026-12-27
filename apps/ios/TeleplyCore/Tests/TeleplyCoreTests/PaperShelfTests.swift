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
