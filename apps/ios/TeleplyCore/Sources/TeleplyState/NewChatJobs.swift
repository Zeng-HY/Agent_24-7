import Foundation
import Observation
import TeleplyModel

/// The first messages of one computer under way (Android NewChatJobs; web new-chat-ui.js jobs), kept on this phone
/// until they are opened or removed (a day for one that went through). Each is sent once; then the computer is
/// asked where it stands: every 0.5 s while its page is open, every 1.5 s otherwise, every 6 s while its result is
/// unknown (30 s after two minutes), until it is accepted or failed. Nothing is ever sent again by itself:
/// 继续发送 resends the same request, which the computer creates only once (B14).
@Observable
public final class NewChatJobs {
    public internal(set) var jobs: [NewJob] = []
    /// The job page on screen (its preview id): looked at at once and every half second; it becomes its
    /// conversation when ready.
    public var onScreen: String? {
        didSet {
            // One that failed has its answer: the computer knows nothing of a message it did not take, and would only say so.
            guard onScreen != oldValue, let job = jobs.first(where: { $0.preview == onScreen }), job.state != "failed" else { return }
            check(job)
        }
    }
    /// An accepted job whose page is on screen: open its conversation.
    @ObservationIgnored public var settle: (NewJob) -> Void = { _ in }
    /// A job the computer accepted (0.6.2): its conversation exists, so it gets an island like any other send, even
    /// when its page is not the one open. Called once per job.
    @ObservationIgnored public var accepted: (NewJob) -> Void = { _ in }
    /// 诊断测速 (开发者选项): a first message's time and what it came to.
    @ObservationIgnored public var timed: (_ label: String, _ elapsed: Duration, _ outcome: String) -> Void = { _, _, _ in }

    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let store: LocalStore?
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored var owner: ChatKey?
    @ObservationIgnored var client: RelayClient?
    /// The assistants of the computer in use, as AppModel last read them: this model's own copy (handoff 第三段).
    @ObservationIgnored var catalog: AgentCatalogSnapshot = .builtin
    @ObservationIgnored var synthetic = false
    @ObservationIgnored var foreground = false
    @ObservationIgnored var loading: Task<Void, Never>?
    @ObservationIgnored var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var checking: Set<String> = []
    @ObservationIgnored var sending: Set<String> = []
    /// Requests and checks under way (tests wait for them).
    @ObservationIgnored var working: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var writing: Task<Void, Never>?
    @ObservationIgnored var demo: [ChatKey: [NewJob]] = [:]

    init(pacer: any Pacer, store: LocalStore? = nil, now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.pacer = pacer
        self.store = store
        self.now = now
    }

    /// Waits for the jobs' requests, checks and writes under way (not the next look's wait).
    public func settle() async {
        await loading?.value
        while let next = working.values.first {
            await next.value
            if working.values.first == next { break }
        }
        await writing?.value
    }

    func bind(scope: String, device: String?, client: RelayClient, synthetic: Bool) {
        let next = device.flatMap { scope.isEmpty ? nil : ChatKey(scope: scope, device: $0, app: "@jobs", chat: "all") }
        self.client = client
        self.synthetic = synthetic
        guard next != owner else { return }
        for timer in timers.values { timer.cancel() }
        timers = [:]
        loading?.cancel()
        owner = next
        jobs = []
        guard let next else { return }
        loading = Task { [weak self] in
            guard let self else { return }
            let kept: [NewJob]
            if synthetic {
                kept = self.demo[next] ?? []
            } else {
                let text = await self.store?.detail(scope: next.scope, device: next.device, app: next.app, chat: next.chat, kind: "new_jobs")
                kept = text.flatMap { try? JSONDecoder().decode([NewJob].self, from: Data($0.utf8)) } ?? []
            }
            guard self.owner == next, !Task.isCancelled else { return }
            // A day on, a job that went through is in the list as its conversation (web).
            let now = self.now()
            self.jobs = kept.filter { !($0.accepted && now - $0.created > 86_400_000) } + self.jobs.filter { job in !kept.contains { $0.request == job.request } }
            if self.foreground {
                for job in self.jobs where !self.settled(job) { self.check(job) }
            }
        }
    }

    /// Looked at while the app is in front only (web: not while the page is hidden).
    func setForeground(_ on: Bool) {
        guard on != foreground else { return }
        foreground = on
        if on {
            for job in jobs where !settled(job) { check(job) }
        } else {
            for timer in timers.values { timer.cancel() }
            timers = [:]
        }
    }

    /// Taken, with settings nobody could confirm: the person looks for themselves.
    func settled(_ job: NewJob) -> Bool {
        job.state == "accepted" || job.state == "failed" || job.pending["needs_settings_check"].bool()
    }

    public func current(_ request: String) -> NewJob? {
        jobs.first { $0.request == request }
    }

    /// The first message's request: a new assistant at its own create address (handoff 3.4), the three at chat/new.
    func send(_ job: NewJob, owner: ChatKey, _ client: RelayClient) async throws -> JSONValue {
        guard !catalog.isLegacy(job.app) else {
            return try await client.detail(device: owner.device, route: "chat/new", body: job.body)
        }
        return try await client.agentCreate(device: owner.device, agent: job.app, body: job.body, catalog: catalog)
    }

    /// Sends a first message once and follows it (web send).
    func submit(_ job: NewJob) {
        guard !sending.contains(job.request) else { return }
        put(job)
        guard let client, let owner else { return }
        let rid = job.request
        sending.insert(rid)
        working[rid] = Task { [weak self] in
            let pending: JSONValue
            let started = ContinuousClock.now
            do {
                pending = try await self?.send(job, owner: owner, client) ?? [:]
                self?.timed("新对话提交", ContinuousClock.now - started, speedOutcome(pending))
            } catch {
                let refused = (error as? ServiceFailure)?.notSubmitted == true
                pending = ["state": .string(refused ? "failed" : "unconfirmed"), "message": .string(describe(error))]
                self?.timed("新对话提交", ContinuousClock.now - started, (error as? ServiceFailure).map { "HTTP \($0.status)" } ?? "网络失败")
            }
            guard let self else { return }
            self.sending.remove(rid)
            self.working[rid] = nil
            guard self.owner == owner, var now = self.current(rid) else { return }
            let was = now.state
            now.receive(pending, fromState: false)
            self.put(now)
            if was != "accepted", now.accepted { self.accepted(now) }
            if now.state != "failed" { self.check(now) }
        }
    }

    /// One that went out elsewhere, from the page in the share sheet: only looked after here.
    func adopt(_ job: NewJob) {
        guard owner != nil, current(job.request) == nil else { return }
        guard !job.accepted else {
            // It is in the list like any other. Its island comes only while it is news.
            if now() - job.created < 600_000 { accepted(job) }
            return
        }
        put(job)
        if foreground { check(job) }
    }

    /// Asks the computer where the job stands (web check), then again in a moment while it is under way.
    public func check(_ job: NewJob) {
        guard let client, let owner else { return }
        let rid = job.request
        guard !checking.contains(rid), !sending.contains(rid), current(rid) != nil else { return }
        timers[rid]?.cancel()
        timers[rid] = nil
        checking.insert(rid)
        let catalog = catalog
        working[rid] = Task { [weak self] in
            var again: Duration = .milliseconds(500)
            var done = false
            do {
                let reply = catalog.isLegacy(job.app)
                    ? try await client.detail(device: owner.device, route: "chat/new/state", query: [("request_id", rid)])
                    : try await client.agentCreateState(device: owner.device, agent: job.app, request: rid)
                // Given up for 再发一次 (retry): from there on everything about this message is its own.
                if Task.isCancelled { return }
                guard let self, self.owner == owner, var now = self.current(rid) else {
                    self?.checking.remove(rid)
                    self?.working[rid] = nil
                    return
                }
                let was = now.state
                now.receive(reply, fromState: true)
                if now.needsLiveSettings {
                    let live = try? await client.control(device: owner.device, app: now.app, chat: now.createdID, catalog: catalog)
                    if Task.isCancelled { return }
                    guard self.owner == owner, self.current(rid) != nil else {
                        self.checking.remove(rid)
                        self.working[rid] = nil
                        return
                    }
                    if let live { now.verifyLiveSettings(live) }
                }
                self.put(now)
                switch now.state {
                case "accepted":
                    done = true
                    // A first message is taken like any other send: its island starts (user 10-28; before 0.6.2 only
                    // a send inside an existing conversation did).
                    if was != "accepted" { self.accepted(now) }
                    if self.onScreen == now.preview { self.settle(now) }
                case "failed":
                    done = true
                case "unconfirmed":
                    // An accepted message with unverified settings can be checked by
                    // hand. Do not keep opening the desktop control window in a loop.
                    if now.pending["needs_settings_check"].bool() { done = true }
                    again = self.now() - now.created < 120_000 ? .seconds(6) : .seconds(30)
                default:
                    if self.onScreen != now.preview { again = .milliseconds(1_500) }
                }
            } catch is CancellationError {
                if Task.isCancelled { return }
                done = true
            } catch {
                if Task.isCancelled { return }
                if let self, var now = self.current(rid) {
                    now.note = Labels.pick("暂时没连上，内容还在手机上，连上后接着核对", english: "Out of reach for now. Your message is on this phone.")
                    self.put(now)
                }
                again = .seconds(5)
            }
            guard let self else { return }
            self.checking.remove(rid)
            self.working[rid] = nil
            guard !done, self.owner == owner, let still = self.current(rid), !self.settled(still), self.foreground else { return }
            let pacer = self.pacer
            self.timers[rid] = Task { [weak self] in
                do { try await pacer.wait(again) } catch { return }
                guard let self else { return }
                self.timers[rid] = nil
                if let job = self.current(rid) { self.check(job) }
            }
        }
    }

    /// The computer would not take it where it was to go: once more under the same number, which is still free, into a new
    /// folder of that [name], or the default one (empty).
    public func into(_ job: NewJob, _ name: String) {
        guard current(job.request) == job, job.refused else { return }
        submit(job.into(name))
    }

    /// 再发一次: the same message, whether the computer had taken it or not.
    public func again(_ job: NewJob) {
        guard current(job.request) == job else { return }
        if job.refused { submit(job.underWay()) } else { retry(job) }
    }

    /// 继续发送 (web retry): the same request again; the computer creates it once whatever happened before.
    public func retry(_ job: NewJob) {
        guard let client, let owner else { return }
        let rid = job.request
        let previous = job.pending
        guard job.retryable, !sending.contains(rid) else { return }
        // While nobody knows what became of it the phone looks again and again. The tap goes first.
        if checking.remove(rid) != nil { working[rid]?.cancel() }
        timers[rid]?.cancel()
        timers[rid] = nil
        sending.insert(rid)
        var going = job
        var fields = previous.object
        fields["settings"] = nil
        fields["state"] = "creating"
        fields["message"] = "正在继续原请求…"
        going.pending = .object(fields)
        going.note = ""
        put(going)
        let catalog = catalog
        working[rid] = Task { [weak self] in
            let pending: JSONValue
            let started = ContinuousClock.now
            let label = previous["can_submit"].bool() ? "新对话提交" : "新对话重试"
            do {
                // A new assistant's create is idempotent per request id (docs §四.3), so the same request is simply
                // posted again; the three keep their own retry.
                pending = !catalog.isLegacy(job.app) || previous["can_submit"].bool()
                    ? try await self?.send(job, owner: owner, client) ?? [:]
                    : try await client.detail(device: owner.device, route: "chat/new/retry", body: ["request_id": .string(rid)])
                self?.timed(label, ContinuousClock.now - started, speedOutcome(pending))
            } catch {
                self?.timed(label, ContinuousClock.now - started, (error as? ServiceFailure).map { "HTTP \($0.status)" } ?? "网络失败")
                var unknown = previous.object
                unknown["state"] = "unconfirmed"
                unknown["can_submit"] = false
                unknown["not_submitted"] = false
                unknown["message"] = .string(Labels.pick("不知道这次发出去没有", english: "It’s not known whether that went out"))
                pending = .object(unknown)
            }
            guard let self else { return }
            self.sending.remove(rid)
            self.working[rid] = nil
            guard self.owner == owner, var now = self.current(rid) else { return }
            let was = now.state
            now.receive(pending, fromState: false)
            self.put(now)
            if was != "accepted", now.accepted { self.accepted(now) }
            self.check(now)
        }
    }

    /// 移除 / opened: the phone stops following it; nothing on the computer changes.
    public func drop(_ job: NewJob) {
        timers[job.request]?.cancel()
        timers[job.request] = nil
        jobs.removeAll { $0.request == job.request }
        save()
    }

    func put(_ job: NewJob) {
        if let index = jobs.firstIndex(where: { $0.request == job.request }) {
            // A look that changes nothing writes nothing (as ChatModel.take).
            guard jobs[index] != job else { return }
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        save()
    }

    func save() {
        guard let owner else { return }
        let value = jobs
        if synthetic {
            demo[owner] = value
            return
        }
        let previous = writing
        let store = store
        writing = Task {
            await previous?.value
            guard let data = try? JSONEncoder().encode(value) else { return }
            await store?.setDetail(scope: owner.scope, device: owner.device, app: owner.app, chat: owner.chat, kind: "new_jobs",
                                   value: String(decoding: data, as: UTF8.self))
        }
    }
}
