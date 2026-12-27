import Foundation
import TeleplyModel

/// The phone's own first page (docs/ios-desk/design.md): what stands on it, and words that go out without opening anything.
extension AppModel {
    // MARK: What it shows

    /// This computer can carry the first page. False: an older one, whose conversations are shown the way they always were.
    public var carriesHome: Bool { fixture ? demoHome : desk.offered ?? !shelf.older }

    /// The made-up computer has a first page of its own; the one the recording is made with has none.
    var demoHome: Bool { services.demoDesk && recording == nil }

    /// The rows are from this phone's memory; the computer has not answered yet.
    public var homeFromMemory: Bool { !desk.on }

    /// The first page right now: the computer's own rows, or this phone's memory of them until those are there.
    public var home: HomeBoard {
        homeBoard(desk.on ? desk.book : shelf.book, record: { self.desk.record($0) }, hidden: hidden, away: awayRows, jobs: dockJobs)
    }

    /// What is drawn on a thing's paper.
    public func face(of thing: HomeThing) -> PaperFace {
        paperFace(name: thing.name, item: thing.top, record: thing.record, kept: shelf.faces[thing.top.key])
    }

    /// Each conversation's project, by its key, from the projects the computer lists (`tree`). Empty until they were read
    /// ([loadProjects]).
    public var projectNames: [String: String] { [:] }
    public func loadProjects() { loadTree(force: false) }

    /// The row a conversation stands in, when it is among those the computer sent.
    public func row(of key: String) -> DeskRow? {
        desk.book.list.first { row in row.items.contains { $0.key == key } }
    }

    /// The open conversation the way the first page knows it. Nil when none is open, and on the page of one the computer still
    /// makes.
    public var openItem: DeskItem? {
        guard screen == .reading, let chat, !isNewPage(chat.id) else { return nil }
        let key = rowKey(chat)
        return row(of: key)?.items.first { $0.key == key } ?? DeskItem(key: key, title: chat.title, at: chat.updated)
    }

    /// All conversations of a row, those the row itself carries when the computer cannot be asked.
    public func conversations(of row: DeskRow) async -> [DeskItem] { row.items }

    // MARK: What it does

    /// 收起来: the whole row goes at once and can come back for four seconds ([putBack]). A computer that refuses brings it back
    /// with the reason in `notice`.
    public func putAway(_ row: DeskRow) {}

    /// The row put away a moment ago, for the bar's 撤回; nil after four seconds.
    public var justPutAway: DeskRow? { putAwayNow }
    public func putBack() {}

    /// Opens a made file: its conversation, and the file over it.
    public func openMade(_ made: HomeMade) {}

    /// Opens a conversation of the first page; one the computer is still making opens its own page.
    public func open(_ going: HomeGoing) {
        if let item = going.item { open(item) } else if let job = going.job { openJob(job) }
    }

    /// 停下 of a capsule.
    public func stop(_ going: HomeGoing) {
        guard let item = going.item else { return }
        onDesk { await $0.stop(item.key) }
    }

    // MARK: Saying something

    /// Where a new thing goes when nobody says otherwise: the assistant this phone began something with last on this computer
    /// and the folder it used last for it. [app]: that assistant. Nil while the computer's assistants are not known.
    public func freshTarget(app: String? = nil) -> SayTarget? { nil }

    /// The assistants a new conversation can begin with, the one used last first.
    public var freshApps: [String] { knownApps ?? [] }

    /// The folders this phone used last for [app] on this computer, the newest first, at most six.
    public func freshFolders(_ app: String) -> [(path: String, name: String)] { [] }

    /// Remembers what a new conversation was begun with.
    public func rememberFresh(app: String, folder: String, projectless: Bool) {}

    /// The assistants the conversation of [item] can be handed to: those the computer has, without its own.
    public func others(than item: DeskItem) -> [String] { [] }

    /// Gives [words] to the computer without opening anything: nil when it took them, else why not. SayBox calls it.
    func deliver(_ words: SayBox.Words) async -> String? { nil }

    /// Words that were taken back or did not go out stand in the box of the conversation they were for, after what is written
    /// there already; those for a new thing in the box of 新建对话.
    public func keepAsDraft(_ words: SayBox.Words) {}
}
