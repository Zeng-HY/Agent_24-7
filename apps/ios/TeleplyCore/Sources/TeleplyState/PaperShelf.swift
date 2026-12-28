import Foundation
import Observation
import TeleplyModel

/// What this phone remembers of each computer's first page (docs/ios-desk/design.md 搂3.6): the rows as they last stood, so that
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

    private nonisolated struct Snapshot: Codable, Sendable {
        var v = 1
        var older: Bool
        var rows: [JSONValue]
        var faces: [String: PaperFace]
    }

    // Versions belong to one feed run. Never keep the source book, previews or answers to diff the next frame.
    @ObservationIgnored private var run = ""
    @ObservationIgnored private var versions: [String: Int64] = [:]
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
        run = ""
        versions = [:]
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
            guard !Task.isCancelled, let text, let snapshot = await Self.decode(text),
                  !Task.isCancelled, let self, self.owner == next else { return }
            self.restore(snapshot)
        }
    }

    @concurrent private static func decode(_ text: String) async -> Snapshot? {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: Data(text.utf8)), snapshot.v == 1 else { return nil }
        return snapshot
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
    private nonisolated static func rowJSON(_ row: DeskRow) -> JSONValue {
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
        // Only the already redacted, bounded values may cross to the writer.
        let page = book, kept = faces, old = older
        guard saving, let store else {
            memory[owner] = Snapshot(older: old, rows: page.list.map(Self.rowJSON), faces: kept)
            return
        }
        lastWrite = now()
        writing = Task.detached(priority: .utility) { [writing] in
            await writing?.value
            let snapshot = Snapshot(older: old, rows: page.list.map(Self.rowJSON), faces: kept)
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            let text = String(decoding: data, as: UTF8.self)
            await store.setDetail(scope: owner.scope, device: owner.device, app: owner.app, chat: owner.chat, kind: "snapshot", value: text)
        }
    }

    // DeskBook exposes no row delta. Compare just the visible prefix, ignoring line without
    // copying the items array. Only materialize a new order when rows move, appear or disappear.
    private func updateRows(_ source: DeskBook) -> Bool {
        var page = book
        var changed = !page.ready
        page.ready = true
        var count = 0
        for id in source.order {
            guard let row = source.rows[id] else { continue }
            if count == page.order.count || page.order[count] != id {
                page.order.removeLast(page.order.count - count)
                page.order.append(id)
                changed = true
            }
            if !matches(row, page.rows[id]) {
                var clean = row
                for i in clean.items.indices where !clean.items[i].line.isEmpty {
                    clean.items[i].line = ""
                }
                page.rows[id] = clean
                changed = true
            }
            count += 1
            if count == 120 { break }
        }
        if count < page.order.count {
            page.order.removeLast(page.order.count - count)
            changed = true
        }
        guard changed else { return false }
        if page.rows.count > count {
            let ids = Set(page.order)
            page.rows = page.rows.filter { ids.contains($0.key) }
        }
        book = page
        return true
    }

    private func matches(_ row: DeskRow, _ saved: DeskRow?) -> Bool {
        guard let saved, row.id == saved.id, row.name == saved.name, row.kind == saved.kind,
              row.at == saved.at, row.pinned == saved.pinned, row.rank == saved.rank,
              row.count == saved.count, row.apps == saved.apps, row.items.count == saved.items.count else { return false }
        for i in row.items.indices {
            var item = row.items[i]
            item.line = ""
            if item != saved.items[i] { return false }
        }
        return true
    }

    private func updateFaces(_ source: DeskBook, rowsChanged: Bool, record: (String) -> DeskRecord?) -> Bool {
        if run != source.run {
            run = source.run
            versions = [:]
        }
        // Bound this pass too: the feed can include many completed conversations off the first page.
        // Copy-on-write keeps the dictionary shared for progress. Rebuild in page order only
        // when membership might have changed, or when a new face would displace the 400th.
        let page = book, previous = faces
        var kept: [String: PaperFace] = rowsChanged ? [:] : previous
        if rowsChanged {
            let keys = Set(page.rows.values.flatMap { $0.items.map(\.key) })
            versions = versions.filter { keys.contains($0.key) }
        }
        var remaining = 400
        rows: for id in page.order {
            guard let row = page.rows[id] else { continue }
            for item in row.items {
                guard remaining > 0 else { break rows }
                let key = item.key
                defer { if kept[key] != nil { remaining -= 1 } }
                let raw = source.live[key]
                if rowsChanged { kept[key] = previous[key] }
                // A waiting, finished plan can already be answered locally. DeskLink
                // supplies its effective state. Ordinary progress never changes a face.
                if let raw {
                    if raw.active && !raw.rests {
                        versions[key] = nil
                        continue
                    }
                    if versions[key] == raw.v { continue }
                } else {
                    versions[key] = nil
                    if !rowsChanged { continue }
                }
                guard let rec = record(key), !rec.active else { continue }
                versions[key] = raw?.v
                let face = paperFace(name: row.name, item: item, record: rec, kept: previous[key])
                if case .letter = face { continue }
                if face != previous[key] { kept[key] = face }
            }
        }
        if kept.count > 400 {
            var first: [String: PaperFace] = [:]
            for row in page.list {
                for item in row.items where first.count < 400 { first[item.key] = kept[item.key] }
            }
            kept = first
        }
        guard previous != kept else { return false }
        for key in previous.keys where kept[key] == nil { versions[key] = nil }
        faces = kept
        return true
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
            let rowsChanged = updateRows(book)
            let facesChanged = updateFaces(book, rowsChanged: rowsChanged, record: record)
            changed = changed || rowsChanged || facesChanged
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
