import Foundation
import TeleplyModel

/*
 * What the app and its page in the system's share sheet leave for each other. The page runs in a process of its own, sees nothing of
 * the app's and lives for a minute; both reach one folder.
 */

/// Where the app stood when it was left: the page begins there, before the computer has said anything. The sign-in is not in it, nor a
/// word of any message.
nonisolated public struct ShareDesk: Codable, Sendable, Equatable {
    static let version = 1

    /// A new conversation with one assistant.
    public struct Side: Codable, Sendable, Equatable {
        /// What is chosen for it: folder, model, level, permission.
        public var draft: JSONValue
        /// The computer's lists as this phone had them last.
        public var lists: JSONValue
        /// Its folders, the likeliest first.
        public var turns: [String]
    }

    var version = ShareDesk.version
    public var origin: String
    public var scope: String
    public var device: String
    /// The assistant in use, and all that begin something with a file.
    public var app: String
    public var apps: [String]
    var agents: [AgentInfo]
    var fromServer: Bool
    public var sides: [String: Side]
    /// The sample: nobody is asked anything.
    public var demo: Bool

    public var catalog: AgentCatalogSnapshot { AgentCatalogSnapshot(agents: agents, fromServer: fromServer) }

    /// What a draft keeps for the next message. Its words and files, and what was chosen for one message only, stay behind.
    static func choices(_ draft: JSONValue) -> JSONValue {
        var kept: [String: JSONValue] = [:]
        var fields = ["folder", "projectless", "new_model", "new_model_label", "new_effort", "new_effort_pick"]
        // A dangerous approval belongs to the one message it was given for.
        if !draft["permission_confirmed"].bool() { fields += ["new_permission", "new_permission_name"] }
        for field in fields { kept[field] = draft.object[field] }
        return .object(kept)
    }
}

/// A first message that went out from the page. The app follows it from here on.
nonisolated public struct SharedJob: Codable, Sendable, Equatable {
    public var scope: String
    public var device: String
    public var job: NewJob
    /// The selection its files came from (MediaInbox). They are on the computer now and wait for nobody any more.
    public var batch: String?

    public init(scope: String, device: String, job: NewJob, batch: String? = nil) {
        self.scope = scope
        self.device = device
        self.job = job
        self.batch = batch
    }
}

/// The folder itself. Every file is written whole; one that cannot be read counts as none.
nonisolated public struct ShareFolder: Sendable {
    static let life: TimeInterval = 7 * 86_400
    private let root: URL

    private let container: URL

    public init(container: URL) {
        self.container = container
        root = container.appendingPathComponent("Share", isDirectory: true)
    }

    private var place: URL { root.appendingPathComponent("desk.json") }
    private var slips: URL { root.appendingPathComponent("jobs", isDirectory: true) }

    public func desk() -> ShareDesk? {
        guard let desk: ShareDesk = read(place), desk.version == ShareDesk.version else { return nil }
        return desk
    }

    public func keep(_ desk: ShareDesk) { write(desk, place) }

    /// Nothing of it stays.
    public func clear() { try? FileManager.default.removeItem(at: root) }

    /// Signed out: what was left for the app goes too.
    public func forget() {
        clear()
        MediaInbox.clear(container: container)
    }

    public func add(_ shared: SharedJob) {
        guard let slip = slip(shared.job.request) else { return }
        write(shared, slip)
    }

    /// Only while nobody took it over yet.
    public func update(_ shared: SharedJob) {
        guard let slip = slip(shared.job.request), FileManager.default.fileExists(atPath: slip.path) else { return }
        write(shared, slip)
    }

    public func remove(_ request: String) {
        if let slip = slip(request) { try? FileManager.default.removeItem(at: slip) }
    }

    /// Nobody has taken it over yet.
    public func has(_ request: String) -> Bool {
        slip(request).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// The app looks after it from now on: neither the slip is needed any more nor the files.
    func close(_ shared: SharedJob) {
        if let batch = shared.batch { (try? MediaInbox(container: container))?.discard(batch) }
        remove(shared.job.request)
    }

    /// The selections whose message has gone out.
    public var posted: Set<String> { Set(jobs().compactMap(\.batch)) }

    /// Those nobody has taken over yet, the oldest first.
    public func jobs(now: Date = Date()) -> [SharedJob] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: slips.path)) ?? []
        var found: [SharedJob] = []
        for name in names {
            let slip = slips.appendingPathComponent(name)
            if let shared: SharedJob = read(slip), now.timeIntervalSince1970 - Double(shared.job.created) / 1000 < Self.life {
                found.append(shared)
            } else {
                try? FileManager.default.removeItem(at: slip)
            }
        }
        return found.sorted { $0.job.created < $1.job.created }
    }

    private func slip(_ request: String) -> URL? {
        guard !request.isEmpty, request.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x7a).contains($0) || $0 == 0x2d }) else { return nil }
        return slips.appendingPathComponent(request + ".json")
    }

    private func read<Value: Decodable>(_ url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, _ url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        var root = root
        try? root.setResourceValues(flags)
        #endif
        try? data.write(to: url, options: .atomic)
    }
}

extension AppModel {
    /// Written as the app is left. Without a computer the one of the last time stays, as long as it is the same sign-in.
    public func leaveDesk() async {
        guard let share = services.share, !fixture || services.shareDemo, !expired else { return }
        guard hasComputer, let device else {
            let mine = scope
            if account != nil, let old = share.desk(), old.scope != mine { share.clear() }
            return
        }
        let apps = sideChatApps.filter { catalog.isLegacy($0) || catalog.caps($0).newAttachments }
        guard !apps.isEmpty else { return }
        let wanted = newApp(app), snapshot = catalog, place = scope, origin = origin, demo = fixture
        var sides: [String: ShareDesk.Side] = [:]
        for app in apps {
            let key = ChatKey(scope: place, device: device.id, app: app, chat: "@new")
            let draft = await workspace.newDraft(key)
            sides[app] = ShareDesk.Side(draft: ShareDesk.choices(draft), lists: await workspace.keptLists(key),
                                        turns: Array(folderTurns(app, kept: usedFolders(app)).prefix(60)))
        }
        guard scope == place, self.device?.id == device.id, !expired else { return }
        let desk = ShareDesk(origin: origin.header, scope: place, device: device.id, app: apps.contains(wanted) ? wanted : apps[0], apps: apps,
                             agents: snapshot.agents, fromServer: snapshot.fromServer, sides: sides, demo: demo)
        await Task.detached { share.keep(desk) }.value
    }

    /// What went out from the page is followed here from now on, like a first message of the panel.
    func adoptShared() {
        guard sharedWaiting, let share = services.share, foreground, hasComputer, !fixture || services.shareDemo, let device else { return }
        sharedWaiting = false
        let place = scope, before = adopting
        adopting = Task {
            await before?.value
            let found = await Task.detached { share.jobs() }.value.filter { $0.scope == place && $0.device == device.id }
            guard !found.isEmpty else { return }
            await jobs.loading?.value
            for shared in found {
                guard scope == place, self.device?.id == device.id, jobs.owner?.device == device.id else {
                    sharedWaiting = true
                    return
                }
                let job = shared.job
                jobs.adopt(job)
                rememberFresh(app: job.app, folder: job.folder, projectless: job.projectless)
                // Only what is written down here may go there.
                await jobs.writing?.value
                share.close(shared)
            }
        }
    }

    /// The page in the share sheet was still at work when the app came to the front, and may have sent something since.
    public func lookForShared() {
        sharedWaiting = true
        adoptShared()
    }
}
