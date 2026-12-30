import Foundation
import TeleplyModel

extension AppModel {
    // The sign-in scope is also the namespace used for drafts. Keep only the row key.
    private var quickReadingKey: String? {
        guard !expired, !scope.isEmpty, let device else { return nil }
        return "teleply.lastMain.\(scope.utf8.count).\(scope).\(device.id)"
    }

    var lastMainRow: String? {
        if fixture { return sampleLast }
        guard let key = quickReadingKey else { return nil }
        return groupingDefaults.string(forKey: key)
    }

    func rememberMainReading(_ row: Chat) {
        guard let key = quickReadingKey, quickMain(row) else { return }
        // The sample saves nothing.
        if fixture { sampleLast = rowKey(row) } else { groupingDefaults.set(rowKey(row), forKey: key) }
    }

    /// 继续对话: true when the conversation read last is on the page or opens now, false when it has to be looked for. A row this
    /// phone knows is enough; the computer is not asked first.
    public func resumeLast() -> Bool {
        guard let key = lastMainRow, !hidden.contains(key) else { return false }
        if screen == .reading, let chat, app + ":" + chat.id == key { return true }
        let known = homeChats[key] ?? row(of: key)?.items.first { $0.key == key }.map(chat(of:))
        guard let known, quickMain(known) else { return false }
        open(known)
        return true
    }

    public func quickReadable(_ row: Chat) -> Bool {
        !expired && !row.group && row.readable != false && isValidAgentId(row.app)
            && !row.id.isEmpty && !row.id.hasPrefix("@") && !isNewPage(row.id)
            && !hidden.contains(rowKey(row))
    }

    // A desk item can know the parent even when history omitted it (HomeDirectory.own).
    private func quickMain(_ chat: Chat) -> Bool {
        guard quickReadable(chat), chat.kind.isEmpty, chat.parent.isEmpty else { return false }
        let key = rowKey(chat)
        if let row = row(of: key) {
            if row.id.hasPrefix("thread:"), row.id != "thread:" + key { return false }
            if let item = row.items.first(where: { $0.key == key }),
               !item.parent.isEmpty || !item.kind.isEmpty || item.by != "person" { return false }
        }
        if let record = desk.record(key), record.by != "person" || (!record.root.isEmpty && record.root != key) {
            return false
        }
        return true
    }

    /// An independent query leaves the list's source, search, cursor and status intact.
    public func quickTasks(action: String, cursor: String? = nil) async throws -> Page<Chat> {
        let status: String
        switch action {
        case "pending": status = "waiting"
        case "running": status = "running"
        case "resume": status = "all"
        default: throw CancellationError()
        }
        guard let owner = homePlace, !expired else { throw CancellationError() }
        let session = clientGeneration
        var page = try await client.chatList(device: owner.device, app: "all", cursor: cursor, status: status)
        try Task.checkCancellation()
        guard owner == homePlace, session == clientGeneration, !expired else { throw CancellationError() }
        var seen = Set<String>()
        page.items = page.items.filter { row in
            layoutStatusMatches(status, row.status)
                && (action == "resume" ? quickMain(row) : quickReadable(row))
                && seen.insert(rowKey(row)).inserted
        }
        return page
    }

    public func quickDestination(action: String, first: Page<Chat>) async -> Chat? {
        if action == "pending", !first.hasMore, first.items.count == 1,
           let row = first.items.first, row.status == "waiting", quickReadable(row) { return row }
        guard action == "resume", let key = lastMainRow, !hidden.contains(key),
              let owner = homePlace else { return nil }
        if let row = first.items.first(where: { rowKey($0) == key }) {
            return quickMain(row) ? row : nil
        }
        // Existing chat search includes IDs. Check the full key as search also
        // matches titles and previews, and never open a stale cached row.
        let session = clientGeneration
        guard first.hasMore, let split = key.firstIndex(of: ":"),
              let matches = try? await client.chatList(device: owner.device, app: String(key[..<split]),
                                                       query: String(key[key.index(after: split)...])),
              !Task.isCancelled, session == clientGeneration, owner == homePlace, key == lastMainRow,
              let row = matches.items.first(where: { rowKey($0) == key }),
              quickMain(row) else { return nil }
        return row
    }
}
