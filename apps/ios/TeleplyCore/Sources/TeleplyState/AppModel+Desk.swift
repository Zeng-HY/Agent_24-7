import Foundation
import TeleplyModel

/// 遥应二代 on the phone (Android ReaderViewModel): the computer's own list and its record of the open conversation
/// (DeskLink), tied to the rest of the app.
extension AppModel {
    /// The list page shows the computer's own list: with 我的分组 and nothing sorted, filtered or searched. Those only the
    /// old list can do.
    public var desksList: Bool {
        listGroup == "mine" && listSort == "updated" && listSource == "all" && listStatus == "all" && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// That list is there to be drawn.
    public var showsDesk: Bool { desksList && desk.on }

    /// Neither the computer's own list nor its refusal has come yet: for a moment the page waits rather than show one list
    /// and then another.
    public var awaitsDesk: Bool {
        desksList && !fixture && !expired && device != nil && desk.device == device?.id && desk.offered == nil && !desk.late
    }

    /// Does something on the computer; when it did not work, one line says why.
    public func onDesk(_ work: @escaping (DeskLink) async -> DeskOutcome) {
        Task {
            let outcome = await work(desk)
            if !outcome.ok, !outcome.text.isEmpty { notice = outcome.text }
        }
    }

    /// Words taken back stand in the box again, with their files when they came from this phone, or below what is written
    /// there; 不要了 throws them away. [done]: the computer has answered, one way or the other.
    public func takeBack(_ key: String, _ words: DeskQueued, done: @escaping () -> Void = {}) {
        onDesk { [weak self] desk in
            let outcome = await desk.queued(key, words.id, now: false)
            if outcome.ok { self?.takenBack(key, words) }
            done()
            return outcome
        }
    }

    func takenBack(_ key: String, _ words: DeskQueued) {
        let sent = conversation.submissions.first { !words.rid.isEmpty && $0.request == words.rid && $0.label != removedLabel }
        defer { if let sent { conversation.dismiss(sent) } }
        guard words.moment != "held", let open = conversation.key, open.app + ":" + open.chat == key else {
            notice = words.moment == "held" ? "不发了" : "撤回了"
            return
        }
        let there = conversation.draft.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        if !there.isEmpty { conversation.replaceDraft(there + "\n" + words.text) }
        else if let sent, conversation.draft.isEmpty { conversation.restore(sent) }
        else { conversation.replaceDraft(words.text) }
    }

    /// The conversations of the ordinary list by their keys: what they know of their children and branches.
    public var chatsByKey: [String: Chat] {
        layoutRows.merging(chats.map { (rowKey($0), $0) }) { $1 }
    }

    /// A conversation of the computer's own list as the rest of the app knows it.
    public func chat(of item: DeskItem) -> Chat {
        item.asChat(desk.record(item.key), old: chats.first { rowKey($0) == item.key } ?? layoutRows[item.key])
    }

    /// Opens a conversation of the computer's own list.
    public func open(_ item: DeskItem) { open(chat(of: item)) }
}

/// The computer has these words in its own list of what waits: they stand there, not as something that failed.
public func keptThere(_ last: Submission, _ rec: DeskRecord?, now: Int64) -> Bool {
    guard let rec, last.action == "send" else { return false }
    if rec.queue.contains(where: { $0.rid == last.request }) { return true }
    // Refused and kept at the same time: the record says so a moment later.
    let notes = (try? JSONValue.parse(Data(last.body.utf8))) ?? [:]
    return now - last.created < 10_000 && ["stopped_unread", "native_unconfirmed"].contains(notes[SendNote.sendCode].string())
}
