import Foundation
import TeleplyModel

/// The conversation on the page with all that stands under it.
public struct OpenFamily: Equatable, Sendable {
    public let parent: Chat
    /// The computer's row of it: more of its conversations are asked for by this row. Nil when it only stands in another's.
    public let row: DeskRow?
    public let list: RelatedList
}

/// What the window at the right of a conversation says about it.
extension AppModel {
    /// 电脑上打开 from the page or its window, where what comes of it passes by as a notice.
    public func openOnComputer() {
        workspace.openOnComputer { [weak self] in self?.notice = $0 }
    }

    /// The conversation on the page the way the first page knows it, also while its page still slides away. Nil on the page of one
    /// the computer still makes.
    public var shownItem: DeskItem? {
        guard let chat, !isNewPage(chat.id) else { return nil }
        let key = rowKey(chat)
        return row(of: key)?.items.first { $0.key == key } ?? DeskItem(key: key, title: chat.title, at: chat.updated)
    }

    /// The row of [key] when it is that conversation's own. A thread belongs to its first conversation; an older computer's row is
    /// everybody's who stands in it.
    public func ownRow(of key: String) -> DeskRow? {
        row(of: key).flatMap { $0.id == "thread:" + key || !$0.id.hasPrefix("thread:") ? $0 : nil }
    }

    /// What it is called; empty when nobody knows.
    public var shownTitle: String {
        guard let item = shownItem else { return chat?.title ?? "" }
        let names = [desk.record(item.key)?.title, item.title, chat?.title, ownRow(of: item.key)?.name]
        return names.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    /// By this the computer takes a new name for the conversation on the page, whether the assistant's own list can take it or not.
    /// Nil where nothing keeps one.
    public var shownNameID: String? {
        guard let item = shownItem, chat?.kind.isEmpty != false, item.kind.isEmpty else { return nil }
        guard let row = row(of: item.key) else {
            return (desk.on ? desk.book : shelf.book).order.contains { $0.hasPrefix("thread:") } ? "thread:" + item.key : nil
        }
        return row.id.hasPrefix("thread:") ? "thread:" + item.key : row.id
    }

    /// [all]: everything in its row, once that was asked for.
    public func family(all: [DeskItem] = []) -> OpenFamily? {
        guard let item = shownItem,
              let parent = RelatedList.parent(current: chat, listed: chatsByKey[item.key], app: app) else { return nil }
        let own = ownRow(of: item.key)
        // Another one's row only says what stands under this conversation in it.
        let known = own == nil ? ((row(of: item.key)?.items ?? []) + all).filter { $0.parent == item.key } : all
        return OpenFamily(parent: parent, row: own, list: RelatedList(parent, row: own, full: known,
                                                                      more: moreKids[rowKey(parent)] ?? [], hidden: hidden))
    }

    /// Opens one that stands under the conversation on the page.
    public func open(_ entry: RelatedEntry, of family: OpenFamily) {
        guard shownItem?.key == rowKey(family.parent), !hidden.contains(entry.id) else { return }
        if let child = entry.child { openChild(child, parent: family.parent) } else if let item = entry.item { open(item) }
    }
}
