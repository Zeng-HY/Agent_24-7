import Foundation
import Observation
import TeleplyModel

/// A question spoken with the system key on its way into a new conversation, without a page of its own: where it goes, the number it
/// goes out under, and what became of it. It goes where the panel of a new conversation would send it, and leaves that panel's draft
/// alone. Words are never lost: what does not go out stands in the draft.
@Observable
public final class KeyErrand {
    public enum Outcome: Equatable, Sendable {
        /// The computer has it.
        case sent
        /// It went out, and nobody can say whether it arrived. It is not sent again by itself.
        case unsure(String)
        /// The computer turned it down; the page of that conversation says why and what can be done.
        case refused(String)
        /// It did not go out. The words stand in the draft, or on this phone until somebody has signed in.
        case kept(String)
    }

    /// Whose draft it is. Nil until the app is signed in, has its computer and knows its assistants.
    public private(set) var key: ChatKey?
    /// The number of the first message once it went out: [NewChatJobs.current].
    public private(set) var request: String?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var planning: Task<Void, Never>?
    private var plan: Result<Plan, any Error>?
    /// Under this the words are written down on the phone while they are on their way.
    @ObservationIgnored private let slip = UUID().uuidString
    @ObservationIgnored private var holds = false

    private struct Plan {
        let request: String
        let folder: String
        let loose: Bool
        let label: String
        let options: NewChatOptions

        func job(_ text: String, app: String, now: Int64) throws -> NewJob {
            var body: [String: JSONValue] = ["request_id": .string(request), "app": .string(app), "folder": .string(folder),
                                             "text": .string(text), "attachments": [], "references": []]
            if loose { body["projectless"] = true }
            try options.apply(to: &body)
            let progress = Labels.pick("正在创建对话…", english: "Creating conversation…")
            return NewJob(request: request, app: app, folder: folder, projectless: loose, label: label, text: text, body: .object(body),
                          pending: ["state": "creating", "message": .string(progress)], created: now, makes: options.offers("create_folder"))
        }
    }

    /// Why a question cannot go out, in the phone's language. Where the words are kept is said after it.
    private struct Trouble: UserFacingError {
        let message: String
    }

    public init(_ model: AppModel) { self.model = model }

    /// Everything but the words, while they are still being said.
    public func prepare() { prepare(patience: 4) }

    /// [patience]: how often the service may say that the computer is not there. It may only have lost its line for a moment.
    private func prepare(patience: Int) {
        guard planning == nil else { return }
        planning = Task {
            do {
                let place = try await arrive()
                key = place
                plan = .success(try await settle(place, patience))
            } catch {
                plan = .failure(error)
            }
        }
    }

    public func cancel() { planning?.cancel() }

    /// The folder it goes into, for the card; nil while that is not known. Empty: the default one.
    public var folder: String? { (try? plan?.get())?.label }

    /// The page of its conversation is the one on screen, and says itself what became of it.
    public var onScreen: Bool { request.map { model?.jobs.onScreen == "new:" + $0 } ?? false }

    // MARK: The words on this phone

    /// The words are known. From now on they outlive the app.
    public func hold(_ words: String) {
        holds = true
        model?.holdUnsent(words, slip)
    }

    /// The computer or a draft has them, or nobody wants them any more.
    public func letGo() {
        guard holds else { return }
        holds = false
        model?.dropUnsent(slip)
    }

    /// Nobody can see to them now: they go into a draft as soon as the app is in front.
    public func wait(_ words: String) {
        guard !words.isEmpty else { return letGo() }
        holds = false
        model?.keepUnsent(words, slip)
    }

    // MARK: Where it goes

    private func arrive() async throws -> ChatKey {
        var asked = 0
        while true {
            guard let model else { throw CancellationError() }
            switch model.voiceWay {
            case .signedOut: throw Trouble(message: Self.signedOut)
            case .noComputer: throw Trouble(message: Labels.pick("还没选好电脑", english: "No computer yet"))
            case .away:
                guard model.account != nil else { throw URLError(.notConnectedToInternet) }
                throw Trouble(message: Self.away)
            case .open:
                guard model.hasComputer, let device = model.device else { break }
                // The list may still be read, and nothing is bound to the computer before that is over.
                if model.jobs.owner?.scope != model.scope || model.jobs.owner?.device != device.id { model.live() }
                let app = model.newApp(model.app)
                if model.catalog.can(app, { $0.new }) { return ChatKey(scope: model.scope, device: device.id, app: app, chat: "@new") }
                // One that came with a newer computer is known as soon as that has said what it has.
                if model.catalog.fromServer, let first = model.sideChatApps.first {
                    return ChatKey(scope: model.scope, device: device.id, app: first, chat: "@new")
                }
                asked += 1
                if asked > 200 { throw Trouble(message: Labels.pick("没读到电脑上的助手", english: "The computer’s assistants aren’t known yet")) }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The folder, model and level of the panel's draft; what was chosen there for one message only stays there.
    private func settle(_ key: ChatKey, _ patience: Int) async throws -> Plan {
        guard let model else { throw CancellationError() }
        let client = model.client, app = key.app
        async let number = Self.number(client, key.device, patience)
        let saved = await model.workspace.newDraft(key)
        let (data, current) = await model.workspace.newLists(key, client: client)
        let kept = saved.object
        var chosen: [String: JSONValue] = [:]
        for field in ["new_model", "new_model_label", "new_effort"] { chosen[field] = kept[field] }
        // A dangerous approval belongs to the one message it was given for.
        if !saved["permission_confirmed"].bool() { chosen["new_permission"] = kept["new_permission"] }
        let caps = model.catalog.caps(app)
        let options = NewChatOptions(app: app, data: data, saved: .object(chosen), caps: caps, current: current)
        if let issue = options.issue { throw Trouble(message: issue) }

        let rows = data["folders"]["items"].array
        var folder = saved["folder"].string()
        if folder.isEmpty, app != "deepseek", !saved["projectless"].bool() || !caps.newProjectless {
            let recent = model.folderTurns(app, kept: model.usedFolders(app))
            folder = newFolders(rows, recent: recent).first?.path ?? recent.first { $0.contains("/") || $0.contains("\\") } ?? ""
        }
        let known = rows.first { folderPlace($0["path"].string()) == folderPlace(folder) }
        let gone = ownFolders(app) && !folder.isEmpty && current && known == nil
        let loose = folder.isEmpty && caps.newProjectless
        guard !gone, !folder.isEmpty || loose else { throw Trouble(message: Labels.pick("还没选文件夹", english: "No folder chosen")) }
        let name = known?["name"].string() ?? ""
        return Plan(request: try await number, folder: folder, loose: loose, label: loose ? "" : name.isEmpty ? folderTail(folder) : name,
                    options: options)
    }

    /// The computer's number for a first message. A lost answer costs nothing: it is simply asked for once more.
    private static func number(_ client: RelayClient, _ device: String, _ patience: Int) async throws -> String {
        var tries = 0, gone = 0
        while true {
            do {
                let id = try await client.detail(device: device, route: "chat/new/draft", body: [:], deadline: 6)["request_id"].string()
                guard id.utf8.count == 32, id.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
                    throw Trouble(message: Labels.pick("电脑给的请求编号不对", english: "The computer’s request number is wrong"))
                }
                return id
            } catch let trouble as Trouble {
                throw trouble
            } catch {
                tries += 1
                let answer = error as? ServiceFailure
                if answer?.code == "device_offline" { gone += 1 }
                if Task.isCancelled || tries >= 20 || gone >= patience || answer?.status == 401 { throw error }
                try await Task.sleep(for: .seconds(min(tries, 5)))
            }
        }
    }

    /// Gives [words] to the computer. The answer comes within [time] whatever happens.
    public func send(_ words: String, within time: Duration = .seconds(12)) async -> Outcome {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = ContinuousClock.now + time
        guard !text.isEmpty, let model else { return .kept("") }
        // What was out of reach while somebody still spoke may be back by now.
        var again = planning != nil
        prepare()
        while true {
            while plan == nil, ContinuousClock.now < end, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard again, case .failure = plan, ContinuousClock.now < end, !Task.isCancelled else { break }
            again = false
            plan = nil
            planning = nil
            if model.voiceWay == .away { model.findComputer() }
            prepare(patience: 1)
        }
        // Whoever called it off has seen to the words.
        guard !Task.isCancelled else { return .kept("") }
        let ready: Plan
        switch plan {
        // An app that was put to sleep meanwhile does not send hours later.
        case .success(let plan) where ContinuousClock.now < end: ready = plan
        case .failure(let error): return await keep(text, because: reason(error))
        default:
            cancel()
            return await keep(text, because: reason(URLError(.timedOut)))
        }
        guard let key, model.hasComputer, model.scope == key.scope, model.device?.id == key.device else {
            return await keep(text, because: model.expired ? Self.signedOut : Labels.pick("电脑换了", english: "Another computer now"))
        }
        guard model.jobs.current(ready.request) == nil else { return .sent }
        let job: NewJob
        do {
            job = try ready.job(text, app: key.app, now: model.services.now())
        } catch {
            return await keep(text, because: reason(error))
        }
        model.jobs.submit(job)
        model.rememberFresh(app: key.app, folder: ready.folder, projectless: ready.loose)
        request = job.request
        // Written down among the first messages under way, it needs no slip of its own any more.
        await model.jobs.writing?.value
        letGo()
        while model.jobs.sending.contains(job.request) {
            guard ContinuousClock.now < end else { return .unsure(Self.unsure) }
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return .unsure(Self.unsure) }
        }
        return await follow(until: end, taken: true)
    }

    /// The conversation is made after the computer took the words: whether it stands in the end. While the app is not in front nobody
    /// else asks.
    public func follow(for time: Duration) async -> Outcome {
        await follow(until: .now + time, taken: false)
    }

    /// [taken]: the word of the computer that it has the message is enough.
    private func follow(until end: ContinuousClock.Instant, taken: Bool) async -> Outcome {
        guard let model, let request else { return .kept("") }
        var next = ContinuousClock.now
        var again = false
        while true {
            // Opened or put away meanwhile: somebody has seen it.
            guard let job = model.jobs.current(request) else { return .sent }
            let trouble = job.trouble(catalog: model.catalog)?.title ?? job.note
            switch job.state {
            case "accepted": return .sent
            case "failed": return .refused(trouble)
            case "unconfirmed":
                if job.pending["needs_settings_check"].bool() { return .unsure(trouble) }
                // The computer says itself that nothing came. Nobody looks at the page to send it on, and the number stays the same.
                if job.pending["can_submit"].bool(), !again, ContinuousClock.now < end {
                    again = true
                    model.jobs.retry(job)
                }
                guard ContinuousClock.now < end else { return .unsure(trouble) }
            default:
                guard !taken, ContinuousClock.now < end else { return .sent }
            }
            if ContinuousClock.now >= next {
                next = .now + .milliseconds(1_500)
                model.jobs.check(job)
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .unsure(trouble) }
        }
    }

    /// Not sent, but not lost either. [cause]: a few words, without a full stop, or none.
    public func keep(_ words: String, because cause: String) async -> Outcome {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let model else { return .kept(cause) }
        let before = cause.isEmpty ? "" : cause + Labels.pick("，", english: ". ")
        // In the draft of a computer that is not in use any more nobody would find them.
        if let key, key.scope != model.scope || key.device == model.device?.id {
            await model.keepNew(text, key: key)
            letGo()
            return .kept(before + Labels.pick("先放在新对话里", english: "Kept in a new conversation."))
        }
        wait(text)
        return .kept(before + Labels.pick("先记在手机上", english: "Kept on this phone."))
    }

    private static var unsure: String { Labels.pick("没等到电脑回话，打开看看", english: "No reply from the computer. Check the conversation.") }
    private static var signedOut: String { Labels.pick("还没登录", english: "Not signed in") }
    private static var away: String { Labels.pick("电脑没连上", english: "The computer can’t be reached") }

    private func reason(_ error: any Error) -> String {
        if let trouble = error as? Trouble { return trouble.message }
        if (error as? ServiceFailure)?.status == 401 { return Self.signedOut }
        return key == nil ? Labels.pick("没连上", english: "No connection") : Self.away
    }
}

/// Words said with the system key that no computer and no draft has yet, as they lie on this phone.
private struct UnsentWords {
    let words: String
    let at: Double
    let slip: String

    init(_ words: String, _ slip: String) {
        self.words = words
        self.slip = slip
        at = Date().timeIntervalSince1970
    }

    init?(_ row: [String: Any]) {
        guard let words = row["words"] as? String, let at = row["at"] as? Double else { return nil }
        self.words = words
        self.at = at
        slip = row["slip"] as? String ?? String(at)
    }

    var row: [String: Any] { ["words": words, "at": at, "slip": slip] }
}

extension AppModel {
    /// Projects a new conversation of [app] went to from this phone, whatever the computer was.
    func usedFolders(_ app: String) -> [String] {
        fixture ? [] : groupingDefaults.stringArray(forKey: "teleply.new.folders." + app) ?? []
    }

    /// Puts [words] into the draft of a new conversation, after what is written there already.
    func keepNew(_ words: String, key: ChatKey) async {
        let synthetic = key.scope == "fixture" || (fixture && key.scope == scope)
        var next = (await workspace.newDraft(key, synthetic: synthetic)).object
        let before = (next["first_message"]?.string() ?? "").replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        next["first_message"] = .string(before.isEmpty ? words : before + "\n\n" + words)
        workspace.modes[key] = synthetic
        await workspace.persist(key, .object(next))
    }

    private static let unsentKey = "teleply.voice.unsent"
    private static let unsentLife = 30 * 86_400.0

    private var unsentWords: [UnsentWords] {
        get { (groupingDefaults.array(forKey: Self.unsentKey) as? [[String: Any]] ?? []).compactMap(UnsentWords.init) }
        set {
            guard !newValue.isEmpty else { return groupingDefaults.removeObject(forKey: Self.unsentKey) }
            groupingDefaults.set(newValue.map(\.row), forKey: Self.unsentKey)
        }
    }

    private func write(_ words: String, _ slip: String) {
        unsentWords = unsentWords.filter { $0.slip != slip } + [UnsentWords(words, slip)]
    }

    /// Words on their way. Should the app not live to see them arrive, they wait here for the next time.
    func holdUnsent(_ words: String, _ slip: String) {
        guard !fixture else { return }
        holding.insert(slip)
        write(words, slip)
    }

    func dropUnsent(_ slip: String) {
        holding.remove(slip)
        if unsentWords.contains(where: { $0.slip == slip }) { unsentWords.removeAll { $0.slip == slip } }
    }

    /// Words that could not go out, and there is no draft for them yet. They wait on this phone.
    public func keepUnsent(_ words: String, _ slip: String = UUID().uuidString) {
        guard !fixture else { return }
        holding.remove(slip)
        write(words, slip)
        unsent = true
        placeUnsent()
    }

    /// They go into the draft of the assistant in use as soon as somebody is there to see it, and leave this phone once it holds them.
    func placeUnsent() {
        guard unsent, !placing, !fixture, foreground, hasComputer, let device else { return }
        unsent = false
        let now = Date().timeIntervalSince1970, all = unsentWords
        let kept = all.filter { (0..<Self.unsentLife).contains(now - $0.at) }
        if kept.count < all.count { unsentWords = kept }
        let waiting = kept.filter { !holding.contains($0.slip) }
        guard !waiting.isEmpty else { return }
        let key = ChatKey(scope: scope, device: device.id, app: newApp(app), chat: "@new")
        placing = true
        Task {
            await keepNew(waiting.map(\.words).joined(separator: "\n\n"), key: key)
            let done = Set(waiting.map(\.slip))
            unsentWords.removeAll { done.contains($0.slip) }
            placing = false
            unsentPlaced(key.app)
            placeUnsent()
        }
    }

    /// 退出登录 leaves nothing behind.
    func forgetUnsent() {
        unsent = false
        holding = []
        groupingDefaults.removeObject(forKey: Self.unsentKey)
    }
}

extension WorkspaceModel {
    /// The draft of a new conversation, also while the app stands somewhere else.
    func newDraft(_ key: ChatKey, synthetic: Bool? = nil) async -> JSONValue {
        let synthetic = synthetic ?? self.synthetic
        var stored = demo[key] ?? [:]
        if !synthetic, cache[key] == nil {
            let text = await store?.detail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "workspace")
            stored = text.map(jsonValue) ?? [:]
        }
        if self.key == key, !ready { await read?.value }
        return cache[key] ?? stored
    }

    /// The panel's lists as this phone kept them last.
    func keptLists(_ key: ChatKey) async -> JSONValue {
        if let known = lists[key], !known.object.isEmpty { return known }
        guard !synthetic else { return [:] }
        return (await store?.detail(scope: key.scope, device: key.device, app: key.app, chat: key.chat, kind: "new_lists")).map(jsonValue) ?? [:]
    }

    /// The panel's lists as the computer has them now, without the panel. False: only what this phone kept of the last time.
    func newLists(_ key: ChatKey, client: RelayClient) async -> (JSONValue, Bool) {
        let known = await keptLists(key)
        var next = known.object
        for attempt in 0..<2 {
            do {
                if catalog.isLegacy(key.app) {
                    next["models"] = try await client.detail(device: key.device, route: "chat/new/options", query: [("app", key.app)], deadline: 8)
                    if key.app == "deepseek" {
                        next["folders"] = try await client.detail(device: key.device, route: "chat/folders", query: [("app", key.app)], deadline: 8)
                        if catalog.caps(key.app).newPermission {
                            next["permissions"] = try await client.detail(device: key.device, route: "deepseek/permissions", deadline: 8)
                        }
                    }
                } else {
                    let options = try await client.agentOptions(device: key.device, agent: key.app)
                    next["folders"] = Self.projectFolders(options)
                    next["models"] = options
                }
                return (.object(next), true)
            } catch {
                if attempt == 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(800)) }
            }
        }
        return (known, false)
    }

    /// A newer assistant's own projects the way the three's folders come.
    static func projectFolders(_ options: JSONValue) -> JSONValue {
        var folders: [JSONValue] = []
        for project in options["projects"].array {
            let name = project["name"].string()
            for path in project["folders"].array {
                let value = path.string()
                guard !value.isEmpty else { continue }
                folders.append(["path": .string(value), "name": .string(name.isEmpty ? folderTail(value) : name)])
            }
        }
        return ["folders": .array(folders.map { $0["path"] }), "items": .array(folders)]
    }
}
