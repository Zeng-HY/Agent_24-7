import Foundation
import Observation
import TeleplyModel

/// What this phone remembers of each computer's first page (docs/ios-desk/design.md §3.6): the rows as they last stood, so that
/// the page is there the moment the app opens, and the face of each paper, because a record leaves the computer's memory a day
/// after it was looked at. Names, times, numbers and kinds only: no sentence of an answer is ever kept (spec B01).
@Observable
public final class PaperShelf {
    /// The rows as they last stood: `live` is empty and so is every `line`. Not `ready` when nothing is kept.
    public private(set) var book = DeskBook()
    /// By a conversation's key.
    public private(set) var faces: [String: PaperFace] = [:]
    /// The computer had no such page when it was last asked: an older one.
    public private(set) var older = false

    @ObservationIgnored let store: LocalStore?
    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let now: @Sendable () -> Int64

    private nonisolated struct Snapshot: Codable {
        var v = 1
        var older: Bool
        var rows: [JSONValue]
        var faces: [String: PaperFace]
    }

    @ObservationIgnored private var owner: ChatKey?
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastWrite: Int64?
    @ObservationIgnored private var offeredKnown = false
    @ObservationIgnored private var memory: [ChatKey: Snapshot] = [:]

    init(store: LocalStore?, pacer: any Pacer, now: @escaping @Sendable () -> Int64) {
        self.store = store
        self.pacer = pacer
        self.now = now
    }

    /// Called with every change of the page; does something only when the account or the computer changed. "" forgets what is
    /// shown. [store] false: the demo, whose memory lives as long as the app.
    func bind(scope: String, device: String, store: Bool) {
        let next = scope.isEmpty || device.isEmpty ? nil : ChatKey(scope: scope, device: device, app: "@desk", chat: "all")
        guard next != owner else { return }
        loading?.cancel()
        flush()
        owner = next
        book = DeskBook()
        faces = [:]
        older = false
        offeredKnown = false
        lastWrite = nil
        saving = store && self.store != nil
        guard let next else { return }
        guard saving, let disk = self.store else {
            if let snapshot = memory[next] { restore(snapshot) }
            return
        }
        loading = Task { [weak self, writing] in
            await writing?.value
            let text = await disk.detail(scope: scope, device: device, app: next.app, chat: next.chat, kind: "snapshot")
            guard !Task.isCancelled, let self, self.owner == next, let text,
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: Data(text.utf8)), snapshot.v == 1 else { return }
            self.restore(snapshot)
        }
    }

    private func restore(_ snapshot: Snapshot) {
        if !offeredKnown { older = snapshot.older }
        // A feed may beat the disk read. Keep its rows and fill only the faces it cannot supply.
        if !book.ready {
            let rows = snapshot.rows.prefix(120)
            let order = rows.map { $0["id"] }
            let frame = DeskFrame(name: "snapshot", data: ["rows": .array(Array(rows)), "order": .array(order)])
            book = DeskBook().take(frame, own: now())
        }
        let keys = Set(book.list.flatMap { $0.items.map(\.key) })
        for (key, face) in snapshot.faces where keys.contains(key) && faces[key] == nil && faces.count < 400 {
            if case .letter = face { continue }
            faces[key] = face
        }
    }

    // Explicit allowlist: a future field of DeskItem may contain an answer too.
    private func rowJSON(_ row: DeskRow) -> JSONValue {
        let items: [JSONValue] = row.items.map { item in
            ["key": .string(item.key), "app": .string(item.app), "title": .string(item.title), "matter": .string(item.matter),
             "at": .number(Double(item.at)), "parent": .string(item.parent), "by": .string(item.by), "kind": .string(item.kind)]
        }
        return ["id": .string(row.id), "kind": .string(row.kind), "name": .string(row.name), "pinned": .bool(row.pinned),
                "rank": .number(Double(row.rank)), "at": .number(Double(row.at)), "count": .number(Double(row.count)),
                "apps": .array(row.apps.map(JSONValue.string)), "items": .array(items)]
    }

    private func flush() {
        guard timer != nil, let owner else { return }
        timer?.cancel()
        timer = nil
        let snapshot = Snapshot(older: older, rows: book.list.map { rowJSON($0) }, faces: faces)
        guard saving, let store else {
            memory[owner] = snapshot
            return
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let text = String(decoding: data, as: UTF8.self)
        lastWrite = now()
        writing = Task { [writing] in
            await writing?.value
            await store.setDetail(scope: owner.scope, device: owner.device, app: owner.app, chat: owner.chat, kind: "snapshot", value: text)
        }
    }

    /// The computer's picture changed: remembered a moment later, at most every ten seconds.
    func note(_ book: DeskBook, offered: Bool?, record: (String) -> DeskRecord?) {
        guard owner != nil else { return }
        var changed = false
        if let offered {
            offeredKnown = true
            let next = !offered
            if older != next {
                older = next
                changed = true
            }
        }
        if book.ready {
            var copy = DeskBook()
            copy.ready = true
            var kept: [String: PaperFace] = [:]
            for var row in book.list.prefix(120) {
                for i in row.items.indices {
                    row.items[i].line = ""
                    let item = row.items[i]
                    guard kept.count < 400 else { continue }
                    if let rec = record(item.key) {
                        let face = paperFace(name: row.name, item: item, record: rec, kept: faces[item.key])
                        if case .letter = face { continue }
                        kept[item.key] = face
                    } else {
                        kept[item.key] = faces[item.key]
                    }
                }
                copy.rows[row.id] = row
                copy.order.append(row.id)
            }
            if self.book != copy { self.book = copy; changed = true }
            if faces != kept { faces = kept; changed = true }
        }
        guard changed, timer == nil else { return }
        let deadline = max(now() + 1_000, (lastWrite ?? .min) + 10_000)
        timer = Task { [weak self, pacer, now] in
            let left = deadline - now()
            if left > 0 {
                do { try await pacer.wait(.milliseconds(left)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
