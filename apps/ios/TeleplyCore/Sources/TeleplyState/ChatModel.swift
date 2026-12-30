import Foundation
import Observation
import TeleplyModel

/// 11-17 scroll probe: with the launch argument -TeleplyDemoLive the local demo's open conversation gets a frame every
/// half second (its last answer growing, as a running turn's does), and the conversation page shows a probe line.
/// For the simulator check of "reading above is pulled back to the bottom" (user, iPhone 0.7.4); off otherwise.
public enum DemoLive {
    public static let on = ProcessInfo.processInfo.arguments.contains("-TeleplyDemoLive")
}

/// Notes a send's local copy keeps in its body and never sends (Android ChatController): where Claude's record
/// stood when the computer pressed Enter and the words to look for there (web chat/check), and, for a send the
/// computer turned away, what was in Claude's box and why.
public enum SendNote {
    public static let claudeOffset = claudeOffsetNote
    public static let claudeCheckText = "_claude_check_text"
    public static let desktopDraft = "_desktop_draft"
    public static let sendError = sendErrorNote
    public static let sendCode = "_send_code"
    public static let imageModels = "_image_models"
    /// 11-01: when the computer took this send on its own clock (ms); Outbox.swift compares the record's time to it.
    public static let acceptedAt = acceptedAtNote
    /// 0.6.6: the command the source ran itself (Outbox.swift).
    public static let command = commandNote
    /// dev.102: reply intent saved beside a command note (Outbox.swift).
    public static let commandIntent = commandIntentNote
    /// 11-26: 核对 found the computer's records know nothing and it did not say whether the request is missing (an
    /// older computer, or one that cannot read its delivery records). The copy keeps it so the bar can say so.
    public static let receiptUnknown = receiptUnknownNote
    static let all = [claudeOffset, claudeCheckText, desktopDraft, sendError, sendCode, imageModels, command, commandIntent, acceptedAt, receiptUnknown]
}

/// 11-26: the note in a send's body for a 核对 that found no evidence either way (see SendNote.receiptUnknown).
let receiptUnknownNote = "_receipt_unknown"

/// Labels of sends still to be settled, and of a send taken off the list by the user. 电脑没收到 is one of them: it is
/// looked at again when the conversation opens, in case the first copy arrived after all. (That one is kept in Chinese on
/// every phone: its English words are also those of a send that was turned away, and that is settled.)
func unsettled(_ record: Submission) -> Bool {
    record.label == missingLabel || labelled(record, "提交中", unknownReceiptLabel, "已接收", "已排队")
}
public let removedLabel = "已移除"

/// What a timed request came to, by the web's rules: not done on the computer, delivery unconfirmed, or done.
public func speedOutcome(_ reply: JSONValue) -> String {
    let refused = !reply["error"].string().isEmpty || reply.has("ok") && !reply["ok"].bool(or: true)
        || reply.has("accepted") && !reply["accepted"].bool(or: true) || reply["state"].string() == "failed"
    if refused { return "服务端未成功" }
    if reply["state"].string() == "unconfirmed" { return "送达未确认" }
    return "请求完成"
}

func jsonText(_ value: JSONValue) -> String {
    String(decoding: (try? value.encoded()) ?? Data("{}".utf8), as: UTF8.self)
}

func jsonValue(_ text: String) -> JSONValue {
    (try? JSONValue.parse(Data(text.utf8))) ?? [:]
}

/// The open conversation's live side and its composer (Android ChatController). Bound to one conversation: a
/// fresh state read on entering, receipts of unsettled sends checked (never sent again), then the live stream;
/// Claude and DeepSeek also poll their state (every 5 s and 2.5 s, without fresh, never while a tap waits on the
/// computer). A dropped connection is tried again after 1 s, doubling up to 15 s; a 401, 403 or 404 stops it. In
/// the background nothing runs.
///
/// Sending (spec B03–B06): every send gets a request id; its local copy is kept and the draft cleared before the
/// request goes out; after that only receipts change its label. A source that is running takes a send as queued
/// (发送并排队); 立即补充 hands a queued one to the running turn.
@Observable
public final class ChatModel {
    public internal(set) var key: ChatKey?
    public internal(set) var control = Control()
    public internal(set) var connection = "实时连接未启动"
    /// Goes up when a frame brings messages, so the page can follow new output.
    public internal(set) var revision = 0

    // The composer
    public internal(set) var draft = ""
    /// The draft and the sends of this conversation are read; until then nothing can be typed or sent.
    public internal(set) var ready = false
    public internal(set) var submitting = false
    /// This conversation's sends, newest first.
    public internal(set) var submissions: [Submission] = []
    public var error: String?
    /// Goes up when the draft changed from outside the text field (恢复草稿, 常用提示语), so the field takes it.
    public internal(set) var draftReset = 0
    /// Goes up when the input should take the keyboard; [hint] then shows in the empty box.
    public internal(set) var focus = 0
    public internal(set) var hint = ""
    /// Goes up when a send is first taken by the computer (已接收, 已送达 or 已排队): a light tap (spec 3).
    public internal(set) var acknowledged = 0
    /// 11-16: one more send from this page, so the page follows the bottom again (Android ComposerState.sent).
    public internal(set) var sent = 0
    /// 11-26: the sends whose receipt 核对 is reading now, so the bar and the sheet can show 正在核对….
    public internal(set) var checking: Set<String> = []
    /// 11-26: 核对's result for each send (已核对：…), gone again a few seconds later (handoff 11-26 §3.1 point 5).
    public internal(set) var checkNotes: [String: String] = [:]
    /// 11-27 (design §4.3): 结束这条命令，马上插话 is waiting on the computer now, so its button cannot be pressed twice.
    public internal(set) var killing = false
    /// 11-27 (design §4.3 point 3): what that tap came to — 已结束命令，正在插话… or the computer's own reason — kept a few
    /// seconds under the waiting line.
    public internal(set) var killNote: String?
    /// dev.102: one-line notice from a standalone command reply (`intent == "command"`) or server `native_notice`.
    public internal(set) var commandNotice: String?
    /// dev.102: true when `commandNotice` came from `native_failed` or an unconfirmed command.
    public internal(set) var commandNoticeFailed = false
    /// dev.102: live context compaction status driven by computer state (`compacting`, `native_notice*`).
    public internal(set) var compactStatus: CompactStatus = .idle

    /// True while a tap waits on the computer (web claude-ui.js `choosing`): no state poll then.
    @ObservationIgnored public var pollPaused: () -> Bool = { false }
    /// The source's state was read for a conversation (entering, a poll, after an action): a Claude desktop option
    /// left unconfirmed may be settled by it (WorkspaceModel.settleStaleChoice).
    @ObservationIgnored public var controlRead: (ChatKey) -> Void = { _ in }
    /// Attachments, references and settings bound to the next message; throws why a send cannot go yet.
    @ObservationIgnored public var extras: () throws -> JSONValue = { [:] }
    /// The settings bound to the next message (Codex), what a plan is carried out with.
    @ObservationIgnored public var boundSettings: () -> JSONValue = { [:] }
    @ObservationIgnored public var sentExtras: (ChatKey, JSONValue) -> Void = { _, _ in }
    @ObservationIgnored public var restoreExtras: (ChatKey, JSONValue) throws -> Void = { _, _ in }
    /// A conversation was left with these words in its box (the list's 草稿 follows; not on every key).
    @ObservationIgnored public var draftLeft: (ChatKey, String) -> Void = { _, _ in }
    /// A send was first taken by the computer (已接收 / 已送达 / 已排队): the island for it starts (AppModel+Island).
    @ObservationIgnored public var acknowledgedSend: (Submission) -> Void = { _ in }
    /// Asks the phone for a little time in the background while a send is under way (spec 6.10); [expired] runs
    /// when that time is up. Returns the call that gives the time back.
    /// 诊断测速 (开发者选项): a send's time and what it came to, as the web words it.
    @ObservationIgnored public var timed: (_ label: String, _ elapsed: Duration, _ outcome: String) -> Void = { _, _, _ in }
    @ObservationIgnored public var backgroundTime: (_ expired: @escaping @MainActor @Sendable () -> Void) -> (@MainActor () -> Void) = { _ in {} }
    /// 遥应二代: the computer's own record of a conversation (DeskLink); nil when it has none, or is an older one.
    @ObservationIgnored public var deskRecord: (ChatKey) -> DeskRecord? = { _ in nil }
    /// Waits until a model or permission just chosen has arrived, so that it counts for the message going out now.
    @ObservationIgnored public var settled: (ChatKey) async -> Void = { _ in }

    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let store: LocalStore?
    @ObservationIgnored let newID: @Sendable () -> String
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored var client: RelayClient?
    @ObservationIgnored var clientGeneration = -1
    /// The assistants of the computer in use, as AppModel last read them (`/api/agents`): this model's own copy, so a
    /// send never depends on whichever model synced the process-wide snapshot last (handoff 第二段 / 第三段).
    @ObservationIgnored var catalog: AgentCatalogSnapshot = .builtin
    @ObservationIgnored var foreground = false
    @ObservationIgnored var synthetic = false
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var token = 0
    @ObservationIgnored var retryDelay: Duration = .seconds(1)
    @ObservationIgnored var onFrame: (LiveFrame, ChatKey) -> Void = { _, _ in }
    /// Drafts by conversation, as typed (Android memory); the store gets them about 0.3 s later.
    @ObservationIgnored var memory: [ChatKey: String] = [:]
    /// Conversations that were a new one's page a moment ago (moveDraft): what stands in their box is known.
    @ObservationIgnored var made: Set<ChatKey> = []
    /// What the phone keeps of this conversation was read: its draft and its sends.
    @ObservationIgnored var restored = false
    @ObservationIgnored var voiceSpans: [ChatKey: [VoiceDraftSpan]] = [:]
    @ObservationIgnored var canLearnVoice: (ChatKey) -> Bool = { _ in false }
    @ObservationIgnored var draftVersions: [ChatKey: Int] = [:]
    @ObservationIgnored var pendingDraft: (key: ChatKey, text: String)?
    @ObservationIgnored var draftSave: Task<Void, Never>?
    /// Draft writes under way, one after another.
    @ObservationIgnored var flushing: Task<Void, Never>?
    /// The local demo keeps its sends here, never in the store.
    @ObservationIgnored var demo: [String: Submission] = [:]
    /// 11-27 (S3; handoff 11-27 §6.2): the last send's, 立即补充's or 结束命令's own numbers, which the next send carries on
    /// as `client_prev` for the computer's log only.
    @ObservationIgnored var lastTiming: PhoneTiming?
    /// 11-27 (design §4.2): when the computer took each interjection, in the phone's own milliseconds, for the seconds a
    /// waiting one shows; gone once it is delivered or off the list.
    @ObservationIgnored var steerSince: [String: Int64] = [:]
    @ObservationIgnored var inFlight: Set<ChatKey> = []
    @ObservationIgnored var confirming: Set<String> = []
    @ObservationIgnored var sends: [String: Task<Void, Never>] = [:]
    /// 11-27 (S5; design §4.2): the few-second watch of the waiting interjection's receipt, so the line goes as soon as the
    /// computer's records have the words — Codex never says so again on its own (see watchSteerWait).
    @ObservationIgnored var steerPoll: Task<Void, Never>?
    /// Tells one watch's ending from the next one's: leaving the conversation (or the phone going back) cancels a watch,
    /// and a new one may start before the cancelled task has woken up.
    @ObservationIgnored var steerPollGeneration = 0
    /// A state read after an action (refreshControl), so tests can wait for it.
    @ObservationIgnored var refreshing: Task<Void, Never>?
    /// dev.102: last `native_notice_id` seen per conversation so notices are shown once and never cross conversations.
    @ObservationIgnored var seenNativeNoticeID: [ChatKey: String] = [:]
    @ObservationIgnored var wasCompacting = false

    init(pacer: any Pacer, store: LocalStore? = nil, newID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
         now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.pacer = pacer
        self.store = store
        self.newID = newID
        self.now = now
    }

    /// Waits for the current round, the sends under way and a state read after an action to stop (tests; a round
    /// waiting to reconnect never does).
    public func settle() async {
        await task?.value
        await settleSends()
        await refreshing?.value
    }

    /// Waits for the sends under way only (the live round may stay open).
    public func settleSends() async {
        while let send = sends.values.first {
            await send.value
            if sends.values.first == send { break }
        }
    }

    // MARK: Binding and the live side

    /// See AppModel.live().
    func tellAgain() {
        withMutation(keyPath: \.key) {}
        withMutation(keyPath: \.ready) {}
        withMutation(keyPath: \.draft) {}
        withMutation(keyPath: \.control) {}
    }

    func bind(_ next: ChatKey?, client: RelayClient, clientGeneration: Int, active: Bool, synthetic: Bool,
              onFrame: @escaping (LiveFrame, ChatKey) -> Void) {
        if next == key && clientGeneration == self.clientGeneration && active == foreground && synthetic == self.synthetic { return }
        task?.cancel()
        token += 1
        let t = token
        let changed = next != key || clientGeneration != self.clientGeneration
        // Leaving the conversation or going to the background writes the draft now.
        if changed || !active { flushDraftSoon() }
        // The list's 草稿 follows the box just left; one whose draft was not read yet stays as the list has it.
        if next != key, let left = key, let words = memory[left] { draftLeft(left, words) }
        key = next
        self.client = client
        if self.clientGeneration != clientGeneration { voiceSpans.removeAll() }
        self.clientGeneration = clientGeneration
        foreground = active
        self.synthetic = synthetic
        self.onFrame = onFrame
        // -TeleplyDemoSend: the demo's 发送恢复示例 conversation starts with a send the computer says it never got.
        if synthetic, let next { seedSendDemo(next) }
        // -TeleplyDemoSteer: 插话等待示例 starts with an interjection the computer took and has not delivered.
        if synthetic, let next { seedSteerDemo(next) }
        if changed {
            control = Control()
            connection = "实时连接未启动"
            revision = 0
            draft = next.flatMap { memory[$0] } ?? ""
            // Somebody may be writing on a page that has just become its conversation: the box goes on under their hands.
            ready = next.map { made.remove($0) != nil } ?? false
            restored = false
            submitting = next.map { inFlight.contains($0) } ?? false
            submissions = []
            error = nil
            hint = ""
            steerSince = [:]
            killNote = nil
            commandNotice = nil
            commandNoticeFailed = false
            compactStatus = .idle
            wasCompacting = false
        }
        // 11-27 (S5): the receipt watch belongs to one conversation in front — leaving it, or going back, stops it.
        if changed || !active {
            steerPollGeneration += 1
            steerPoll?.cancel()
            steerPoll = nil
        }
        guard let next else { return }
        let restore = changed || !restored
        task = Task { [weak self] in await self?.run(next, client, t, restore: restore, active: active) }
    }

    func run(_ key: ChatKey, _ client: RelayClient, _ t: Int, restore: Bool, active: Bool) async {
        if restore {
            let draft = synthetic ? memory[key] ?? "" : await store?.draft(key) ?? ""
            let records = synthetic ? demo.values.filter { $0.key == key }.sorted { $0.created > $1.created }
                : await store?.submissions(key) ?? []
            guard t == token else { return }
            // A send that was under way when the app stopped is unknown now (B04).
            let shown = records.map { record -> Submission in
                var record = record
                if record.label == "提交中" && !inFlight.contains(key) { record.label = "送达状态待确认" }
                return record
            }
            if memory[key] == nil || memory[key] == "" { memory[key] = draft }
            let words = memory[key] ?? draft
            if !ready || self.draft != words {
                self.draft = words
                draftReset += 1
            }
            ready = true
            restored = true
            submissions = shown
        }
        guard active else {
            connection = "已暂停实时连接"
            control.available = false
            return
        }
        retryDelay = .seconds(1)
        while !Task.isCancelled && t == token {
            do {
                connection = "正在核对实时状态"
                control.available = false
                // A new assistant reads its state at its own address (handoff 3.4); the three keep theirs.
                let state = try await client.control(device: key.device, app: key.app, chat: key.chat, catalog: catalog)
                guard t == token else { return }
                take(state, key)
                // Recovery reads receipts only; nothing is sent again.
                for record in submissions where unsettled(record) || record.action == "stop" {
                    try? await reconcile(record, client)
                }
                guard t == token else { return }
                // 11-27 (S5): an interjection the computer took but has not delivered is watched from here on, so its line
                // goes as soon as the computer's records have the words.
                watchSteerWait()
                // The local demo has no live stream (Android: an empty flow).
                if synthetic {
                    connection = "本地固定场景"
                    if DemoLive.on { await demoFrames(key, t) }
                    return
                }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    if key.app != "codex" {
                        // The three keep their own constants (Claude 5 s, DeepSeek 2.5 s); a new assistant uses the
                        // interval its manifest asks for (`params.refresh_ms`, handoff 3.4).
                        let every = catalog.isLegacy(key.app)
                            ? (key.app == "claude" ? Duration.seconds(5) : Duration.milliseconds(2_500))
                            : Duration.milliseconds(Int64(catalog.info(key.app).params.refreshMs))
                        group.addTask { [weak self] in try await self?.poll(key, client, t, every) }
                    }
                    group.addTask { [weak self] in try await self?.listenAlways(key, client, t) }
                    // The stream ending (or failing) ends the round; polling stops with it.
                    _ = try await group.next()
                    group.cancelAll()
                }
                guard t == token else { return }
                connection = "实时连接已结束"
                return
            } catch is CancellationError {
                return
            } catch {
                guard t == token else { return }
                let status = (error as? ServiceFailure)?.status
                connection = status == 401 ? "登录失效，请返回账号页重新登录" : "连接中断，正在重连"
                control.available = false
                if let status, [401, 403, 404].contains(status) { return }
                do { try await pacer.wait(retryDelay) } catch { return }
                retryDelay = min(retryDelay * 2, .seconds(15))
            }
        }
    }

    /// Keeps the live stream reconnecting on its own: the stream drops every 10–110 s, and ending the whole run()
    /// round would cancel any state poll in flight and grey out Send while it reconnects.
    func listenAlways(_ key: ChatKey, _ client: RelayClient, _ t: Int) async throws {
        var delay = Duration.seconds(1)
        while !Task.isCancelled && t == token {
            let opened = ContinuousClock.now
            do {
                try await listen(key, client, t)
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as ServiceFailure where [401, 403, 404].contains(failure.status) {
                throw failure
            } catch {
            }
            guard !Task.isCancelled, t == token else { return }
            if ContinuousClock.now - opened > .seconds(30) { delay = .seconds(1) }
            connection = "实时连接重连中"
            try await pacer.wait(delay)
            delay = min(delay * 2, .seconds(15))
            for record in submissions where unsettled(record) {
                try? await reconcile(record, client)
            }
        }
    }

    func listen(_ key: ChatKey, _ client: RelayClient, _ t: Int) async throws {
        for try await frame in try client.events(device: key.device, app: key.app, chat: key.chat) {
            guard t == token else { return }
            onFrame(frame, key)
            if !control.questions, !frame.snapshot || control.running,
               antigravityQuestionSignal(app: key.app, message: frame.messages.last) {
                refreshControl()
            }
            if connection != "实时连接正常" { connection = "实时连接正常" }
            if var incoming = frame.control {
                // Stream frames can omit the capability table or mobile_actions supplied by the last state read.
                var fields = incoming.raw.object
                var patched = false
                if !incoming.raw.has("capabilities_now"), control.raw.has("capabilities_now") {
                    fields["capabilities_now"] = control.capabilitiesNow
                    if !incoming.raw.has("capability_notes") { fields["capability_notes"] = control.capabilityNotes }
                    patched = true
                }
                if !incoming.raw.has("mobile_actions"), control.raw.has("mobile_actions") {
                    fields["mobile_actions"] = control.raw["mobile_actions"]
                    patched = true
                }
                if patched { incoming.raw = .object(fields) }
                take(incoming, key)
                // A stop waiting on its turn, or a queued send that left the queue: its receipt says what happened.
                for record in submissions
                    where record.action == "stop" && (record.label.contains("等待") || labelled(record, "停止请求已接收，等待轮次确认"))
                    || labelled(record, "已排队") && !incoming.queued.contains(where: { $0.id == record.request }) {
                    try? await reconcile(record, client)
                }
            }
            if !frame.messages.isEmpty { revision += 1 }
            retryDelay = .seconds(1)
        }
    }

    /// -TeleplyDemoLive (DemoLive): a frame every half second, one answer at the end growing by a sentence each time,
    /// handed on as listen() hands a computer's frames on.
    func demoFrames(_ key: ChatKey, _ t: Int) async {
        var seq: Int64 = 0
        while !Task.isCancelled && t == token {
            do { try await pacer.wait(.milliseconds(500)) } catch { return }
            guard t == token else { return }
            seq += 1
            let english = Labels.language.hasPrefix("en")
            let sentence = english ? "A sentence being written." : "正在输出的一句话。"
            let text = (english ? "## Live Demo " : "## 实时示例 ") + "\(seq)\n" + String(repeating: sentence, count: Int(seq))
            onFrame(LiveFrame(seq: seq, snapshot: false, messages: [Message(id: "demo-live", role: "assistant", text: text)],
                              control: nil), key)
            revision += 1
        }
    }

    func poll(_ key: ChatKey, _ client: RelayClient, _ t: Int, _ every: Duration) async throws {
        while !Task.isCancelled {
            // With the computer's record at hand the old state only adds what that does not know (a goal, the context).
            try await pacer.wait(deskRecord(key) == nil ? every : max(every, Self.deskPollEvery))
            if pollPaused() { continue }
            let state = try await client.control(device: key.device, app: key.app, chat: key.chat, fresh: false, catalog: catalog)
            if t == token { take(state, key) }
            // Claude keeps no receipts: its queued and unconfirmed sends are looked for in its record (web pollReceipts).
            if key.app == "claude" {
                for record in claudePending(key) { try? await reconcile(record, client) }
            }
        }
    }

    static let deskPollEvery = Duration.seconds(10)

    /// Claude sends of the last half hour still queued or unconfirmed, newest eight.
    func claudePending(_ key: ChatKey) -> [Submission] {
        Array(submissions.filter { record in
            record.app == "claude" && record.chat == key.chat && record.action == "send" && ["已排队", "送达状态待确认"].contains(record.label)
                && !confirming.contains(record.request) && now() - record.created < 30 * 60_000 && jsonValue(record.body).has(SendNote.claudeOffset)
        }.prefix(8))
    }

    /// Reads the source's state once, e.g. after a question was answered or a setting changed. Not [fresh]: what the
    /// computer has at hand will do, and only for a conversation in front.
    public func refreshControl(fresh: Bool = true) {
        guard let key, let client, fresh || foreground else { return }
        let t = token
        if synthetic && !fresh {
            // DeskLink.turned reports completion, but the sample has no /api/events. Read the actual
            // messages (not the desk summary) and merge them through the open page's normal path.
            guard !DemoLive.on, let done = deskRecord(key), done.state == "done" else { return }
            refreshing = Task { [weak self] in
                guard let page = try? await client.history(device: key.device, app: key.app, chat: key.chat),
                      let self, self.token == t, self.key == key, let current = self.deskRecord(key),
                      current.turn == done.turn, current.state == "done", page.items.last?.role == "assistant" else { return }
                self.onFrame(LiveFrame(seq: done.v, snapshot: true, messages: page.items, control: nil,
                                       hasMore: page.hasMore, nextCursor: page.cursor), key)
                self.revision += 1
            }
            return
        }
        let catalog = catalog
        refreshing = Task { [weak self] in
            guard let state = try? await client.control(device: key.device, app: key.app, chat: key.chat, fresh: fresh, catalog: catalog), let self, t == self.token else { return }
            self.take(state, key)
        }
    }

    /// A state the computer sent back with an action (Claude settings): shown as read, no second request.
    public func applyState(_ key: ChatKey, _ raw: JSONValue) {
        guard self.key == key else { return }
        take(parseControl(raw), key)
    }

    /// A state read for the conversation on screen ([key]) is kept and handed on. A read that brings nothing new (most
    /// of the polls, DeepSeek's every 2.5 s) writes nothing, so the page is not told of it: a long page is costly to
    /// redraw. (@Observable as Swift 6.4 expands it already skips an equal value; this keeps it so whatever compiles it.)
    func take(_ incoming: Control, _ key: ChatKey) {
        let merged = mergeControl(previous: control, incoming: incoming)
        let notice = merged.raw["native_notice"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        let noticeID = merged.raw["native_notice_id"].string()
        let failed = merged.raw["native_failed"].bool()
        let newNotice = !notice.isEmpty && !noticeID.isEmpty && seenNativeNoticeID[key] != noticeID
        if newNotice {
            seenNativeNoticeID[key] = noticeID
            commandNotice = notice
            commandNoticeFailed = failed
        }
        if merged.compacting {
            compactStatus = .compacting(started: merged.compactStarted)
        } else if newNotice, wasCompacting || compactStatus.isActive || notice.contains("压缩") || notice.lowercased().contains("compact") { // english: matches computer notice
            compactStatus = failed ? .unconfirmed(notice) : .succeeded(notice)
        } else if wasCompacting {
            compactStatus = .idle
        }
        wasCompacting = merged.compacting
        if merged != control { control = merged }
        controlRead(key)
    }

    // MARK: The draft (spec B10)

    public func edit(_ text: String) {
        guard let key, ready else { return }
        if let spans = voiceSpans[key] {
            let updated = VoiceDraftSpan.updating(spans, from: draft, to: text)
            voiceSpans[key] = updated.isEmpty ? nil : updated
        }
        memory[key] = text
        draftVersions[key, default: 0] += 1
        draft = text
        if !text.isEmpty { hint = "" }
        guard !synthetic else { return }
        pendingDraft = (key, text)
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            guard let pacer = self?.pacer else { return }
            do { try await pacer.wait(.milliseconds(300)) } catch { return }
            self?.flushDraftSoon()
        }
    }

    /// Writes a draft typed in the last 0.3 s now and waits for the writes under way (going to the background).
    public func flushDraft() async {
        flushDraftSoon()
        await flushing?.value
    }

    /// Starts writing the draft typed in the last 0.3 s, after the writes already under way.
    func flushDraftSoon() {
        draftSave?.cancel()
        draftSave = nil
        guard let pending = pendingDraft else { return }
        pendingDraft = nil
        let store = store
        let previous = flushing
        flushing = Task {
            await previous?.value
            await store?.setDraft(pending.key, pending.text)
        }
    }

    func keepForkDraft(_ text: String, for target: ChatKey) async {
        memory[target] = text
        if !synthetic { await store?.setDraft(target, text) }
    }

    /// Replaces the draft and pushes it into the text field (常用提示语).
    public func replaceDraft(_ text: String) {
        guard ready else { return }
        edit(text)
        draftReset += 1
    }

    /// A new conversation's page became the conversation: what was written there goes to the conversation's draft, after
    /// anything already there. Somebody may be in the middle of a word: everything that takes time is read first, then the
    /// words change hands at once, exactly as they stand, and are written down behind.
    public func moveDraft(from: ChatKey, to: ChatKey) async {
        await flushDraft()
        let synthetic = synthetic
        let stored = synthetic ? "" : await store?.draft(from) ?? ""
        let storedThere = synthetic ? "" : await store?.draft(to) ?? ""
        let original = memory[from] ?? stored
        let there = memory[to] ?? storedThere
        let bare = original.trimmingCharacters(in: .whitespacesAndNewlines)
        made.insert(to)
        memory[from] = nil
        let spans = voiceSpans.removeValue(forKey: from) ?? []
        if pendingDraft?.key == from {
            draftSave?.cancel()
            draftSave = nil
            pendingDraft = nil
        }
        guard !bare.isEmpty else {
            memory[to] = there
            return
        }
        let kept = there.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let words = kept.isEmpty ? original : bare
        let next = kept.isEmpty ? words : kept + "\n" + words
        let prior = VoiceDraftSpan.updating(voiceSpans[to] ?? [], from: there, to: kept)
        let moved = VoiceDraftSpan.updating(spans, from: original, to: words).map { $0.shifted(by: next.count - words.count) }
        voiceSpans[to] = prior.isEmpty && moved.isEmpty ? nil : prior + moved
        memory[to] = next
        guard !synthetic else { return }
        let store = store, previous = flushing
        flushing = Task {
            await previous?.value
            await store?.setDraft(to, next)
            await store?.setDraft(from, "")
        }
    }

    /// Voice's words where the cursor was (web voice-ui.js insert), into the conversation they were said for only.
    public func insertVoice(_ expected: ChatKey, _ text: String, start: Int, end: Int? = nil) -> VoicePlacement? {
        guard key == expected, ready, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let placed = placeDictation(draft, text, start: start, end: end)
        edit(placed.draft)
        rememberVoice(placed, in: expected)
        draftReset += 1
        return placed
    }

    /// Swaps voice's words for others (整理, or its 撤销), only while they are still there as they were.
    public func swapVoice(_ expected: ChatKey, _ placed: VoicePlacement, with text: String) -> VoicePlacement? {
        guard key == expected, ready, let next = swapDictation(draft, placed, with: text) else { return nil }
        edit(next.draft)
        rememberVoice(next, in: expected)
        draftReset += 1
        return next
    }

    private func rememberVoice(_ placement: VoicePlacement, in key: ChatKey) {
        let span = VoiceDraftSpan(placement)
        voiceSpans[key, default: []].removeAll { $0.overlaps(span) }
        voiceSpans[key, default: []].append(span)
    }

    /// Puts the cursor in the box with [hint] showing (继续修改 a Codex plan).
    public func focusInput(hint: String) {
        focus += 1
        self.hint = hint
    }

    /// 恢复草稿 / 恢复提交快照: a send's words (and what went with it) back in an empty box.
    public func restore(_ record: Submission) {
        _ = restore(record, removing: false)
    }

    /// 恢复草稿 for a send whose result is unknown (送达状态待确认 or 电脑没收到, handoff 11-26 §3.1): the words and files
    /// go back in an empty box, and the copy leaves the list, so sending them again is a new request. Nothing is sent
    /// here; if the old copy actually arrived, the computer's record still shows it.
    public func restoreAndRemove(_ record: Submission) {
        _ = restore(record, removing: true)
    }

    @discardableResult
    func restore(_ record: Submission, removing: Bool) -> Bool {
        guard let key, key == record.key, draft.isEmpty else { return false }
        do {
            try restoreExtras(key, jsonValue(record.body))
            edit(record.text)
            draftReset += 1
        } catch {
            self.error = describe(error)
            return false
        }
        if removing { dismiss(record) }
        return true
    }

    // MARK: Sending, stopping and the queue (spec B03–B06)

    public func send(queue: Bool = false) { submit("send", queue: queue) }

    /// 执行计划: Codex carries out the plan it made, in normal mode (web codex-ui.js send(planId)); the draft stays.
    public func executePlan(_ plan: String) { submit("send", plan: plan) }

    /// dev.102: clears the one-line notice from a standalone command or native_notice.
    public func dismissCommandNotice() {
        commandNotice = nil
        commandNoticeFailed = false
    }

    /// dev.102: sends a standalone Codex idle command (`/compact` or `/goal status|pause|resume|clear`) over the
    /// normal send channel with a client-generated `request_id`, `id`, `text`, and `intent: "auto"` — carrying no
    /// attachments, references, or draft settings, never clearing the draft, and never creating a chat bubble.
    public func runCommand(_ commandText: String, for expectedKey: ChatKey? = nil) {
        let target = expectedKey ?? key
        guard let key, key == target, let client else { return }
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard foreground, ready, control.available, !control.running, !control.compacting,
              !control.sendDisabled, !inFlight.contains(key) else { return }
        if submissions.contains(where: { $0.action == "command" && $0.text == trimmed && ["提交中", unknownReceiptLabel].contains($0.label) }) {
            error = CodexActionCopy.commandUnconfirmed()
            return
        }
        let rid = newID()
        let body: JSONValue = [
            "id": .string(key.chat),
            "request_id": .string(rid),
            "text": .string(trimmed),
            "intent": "auto",
        ]
        let record = Submission(request: rid, key: key, text: trimmed, action: "command", turn: control.turn,
                                body: jsonText(body), created: now())
        inFlight.insert(key)
        submitting = true
        error = nil
        commandNotice = nil
        commandNoticeFailed = false
        if trimmed == "/compact" { compactStatus = .requesting }
        let binding = token
        let version = draftVersions[key] ?? 0
        let synthetic = synthetic
        let give = backgroundTime { [weak self] in self?.sends[rid]?.cancel() }
        sends[rid] = Task { [weak self] in
            await self?.dispatch(key, client, "command", body, record, synthetic: synthetic, binding: binding,
                                 version: version, clearDraft: false, extra: nil)
            self?.sends[rid] = nil
            give()
        }
    }

    /// dev.102: starts a Codex long-task Goal (`/goal <objective>`) as a real turn (`intent == "start"`) without
    /// clearing the user's unrelated composer draft, attachments, or references.
    public func sendGoal(_ objective: String, for expectedKey: ChatKey? = nil) {
        let target = expectedKey ?? key
        guard let key, key == target, key.app == "codex", let client else { return }
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 19_900,
              !["status", "pause", "resume", "clear"].contains(trimmed.lowercased()) else { return }
        guard foreground, ready, control.available, !control.running, !control.compacting,
              !control.sendDisabled, !inFlight.contains(key) else { return }
        let commandWords = "/goal " + trimmed
        if submissions.contains(where: { $0.action == "send" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == commandWords && ["提交中", unknownReceiptLabel].contains($0.label) }) {
            error = "相同内容的原提交尚待确认，请先核对状态，不能重复发送。"
            return
        }
        let rid = newID()
        let bound = boundSettings()
        let current = control.raw["settings"].isObject ? control.raw["settings"] : [:]
        var settings = (bound["settings"].isObject ? bound["settings"] : current).object
        settings["mode"] = .string("default")
        settings.removeValue(forKey: "managed")
        var body: [String: JSONValue] = [
            "id": .string(key.chat),
            "request_id": .string(rid),
            "text": .string(commandWords),
            "intent": "auto",
            "attachments": [],
            "settings": .object(settings),
            "expected_settings": bound["expected_settings"].isObject ? bound["expected_settings"] : current,
            "client_sent_ms": .number(Double(now())),
        ]
        if let previous = clientPrev(lastTiming) { body["client_prev"] = previous }
        let record = Submission(request: rid, key: key, text: commandWords, action: "send", turn: control.turn,
                                body: jsonText(.object(body)), created: now())
        inFlight.insert(key)
        self.sent += 1
        submitting = true
        error = nil
        commandNotice = nil
        commandNoticeFailed = false
        if !control.compacting && !compactStatus.isActive { compactStatus = .idle }
        let binding = token
        let version = draftVersions[key] ?? 0
        let synthetic = synthetic
        let give = backgroundTime { [weak self] in self?.sends[rid]?.cancel() }
        sends[rid] = Task { [weak self] in
            await self?.dispatch(key, client, "send", .object(body), record, synthetic: synthetic, binding: binding,
                                 version: version, clearDraft: false, extra: nil)
            self?.sends[rid] = nil
            give()
        }
    }

    public func stop() { submit("stop") }

    /// 撤回 a queued send.
    public func cancel(_ message: String) { submit("queue-action", message: message) }

    /// 立即补充: hands a queued send to the running turn (B05). Claude does this with a desktop token instead.
    public func promote(_ message: String) { submit("queue-action", message: message, promote: true) }

    /// 11-27 (design §4.1, S1): what the send key does now. While the source runs, a tap sends an interjection when the
    /// assistant's send modes say `steer`; a hold may queue when the state takes a queue — a new assistant's `queue`
    /// among its send modes, the three's own capability table, which is where Claude says it takes none (§4.1 point 5).
    /// Off a running turn both are false, and the key is what it always was.
    public var sendKey: SendKeyModes {
        // 遥应二代: the computer takes words at any time, for now or for after this turn, and keeps them itself if it must.
        if let key, let rec = deskRecord(key) { return SendKeyModes(steers: rec.works, queues: rec.works) }
        guard let key, control.running else { return SendKeyModes() }
        let modes = Self.sendModes(of: control, app: key.app, catalog: catalog)
        let takesQueue = catalog.isLegacy(key.app) ? catalog.caps(key.app).queue : modes.contains("queue")
        return SendKeyModes(steers: modes.contains("steer"), queues: control.queueAvailable && takesQueue)
    }

    /// 11-27 (design §4.2, S5): the newest interjection the computer took that still waits for the step the source is on,
    /// so the grey line can say what it waits for. Its receipt is read every few seconds until it is delivered
    /// (`watchSteerWait`); a turn that is over has nothing left to wait for, and the line goes with it.
    public var steerWait: Submission? {
        guard key.flatMap(deskRecord)?.works ?? control.running else { return nil }
        return submissions.first { steerWaiting($0) }
    }

    /// 11-27 (design §4.2 point 1): how long that interjection has waited, in whole seconds on the phone's own clock,
    /// from the computer's answer. A copy already waiting when the app opened (no answer seen yet) counts from when it
    /// was sent, which is never later than the answer.
    public func steerWaitSeconds(_ record: Submission) -> Int {
        let since = steerSince[record.request] ?? record.created
        return max(0, Int((now() - since) / 1_000))
    }

    /// 11-27 (S5; design §4.2): while an interjection the computer took still waits, its receipt is read every few seconds
    /// by the usual rules (`reconcile`), so the line goes the moment the computer's delivery records have the words.
    /// Codex says 已接收 once and never again on its own, so without this the line kept counting the whole rest of the
    /// turn (the 11-27 morning's fifth and sixth messages were in at 7:54:47 and the turn ran past 8:01). One
    /// interjection at a time — the newest waiting one; only while this conversation and the phone are in front; nothing
    /// after the turn, after a quarter of an hour, or once it is delivered. A failure is no news and is tried again.
    func watchSteerWait() {
        guard steerPoll == nil, foreground, !synthetic, let key, let client, steerWait != nil else { return }
        steerPollGeneration += 1
        let generation = steerPollGeneration
        let pacer = self.pacer
        steerPoll = Task { [weak self] in
            defer {
                if let self, self.steerPollGeneration == generation { self.steerPoll = nil }
            }
            while !Task.isCancelled {
                // The send's own answer has just been read, so the first look comes a few seconds later.
                do { try await pacer.wait(Self.steerPollEvery) } catch { return }
                guard !Task.isCancelled, let self, self.foreground, self.key == key, let next = self.steerWait else { return }
                guard self.steerWaitSeconds(next) < Self.steerPollLimit else { return }
                // The same rules as 核对; a receipt that cannot be read changes nothing, and the next look comes soon.
                _ = try? await self.reconcile(next, client)
            }
        }
    }

    /// 11-27 (S5): how often the waiting interjection's receipt is read, and how long at most (design §4.2).
    static let steerPollEvery: Duration = .seconds(3)
    static let steerPollLimit = 15 * 60

    /// 结束这条命令，马上插话 (design §4.3; handoff 11-27 §6.4): ends the one command the source runs now, and its turn goes
    /// on, so the interjection waiting for that command goes in as soon as it stops. Only a tap does this; the computer
    /// may refuse (409) with its own words, and then nothing is ended.
    public func killCommand() {
        guard let key, let client, !killing, control.canKillCommand else { return }
        killing = true
        killNote = nil
        let turn = control.turn
        // 11-27 (design §4.4.2): 结束命令 is measured like a send, and its numbers are what the next send carries on. It
        // has no request id of its own, so the waiting interjection's stands for it in the computer's log.
        let waiting = steerWait?.request ?? "kill-command"
        let started = ContinuousClock.now
        Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await client.killCommand(device: key.device, app: key.app, chat: key.chat, turn: turn)
                self.lastTiming = phoneTiming(request: waiting, elapsed: ContinuousClock.now - started, reply: reply)
                let said = reply["text"].string()
                if reply["ok"].bool(or: true) {
                    self.noteKill(killCommandStartedText)
                } else {
                    self.noteKill(said.isEmpty ? "电脑没有结束这条命令" : said)
                }
            } catch {
                self.noteKill(describe(error))
            }
            self.killing = false
            // The command as the state has it now: gone once it stopped, so the button goes with it while the turn and
            // the line stay.
            if let fresh = try? await client.control(device: key.device, app: key.app, chat: key.chat, catalog: self.catalog),
               self.key == key {
                self.take(fresh, key)
            }
        }
    }

    /// 11-27 (design §4.3 point 3): the one line that tap leaves for a few seconds, then gone.
    func noteKill(_ text: String) {
        killNote = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.killNote == text else { return }
            self.killNote = nil
        }
    }

    func submit(_ action: String, queue: Bool = false, message: String = "", promote: Bool = false, plan: String? = nil) {
        guard let key, let client else { return }
        if action == "send", control.sendDisabled {
            let note = control.note("send")
            error = note.isEmpty ? "这个对话现在不能从手机发消息，请在电脑上处理" : note
            return
        }
        let planned = plan != nil
        // A new assistant's send modes come from this conversation's own state (`capabilities_now` is the whole set,
        // docs §八); only a computer that does not send it falls back to the manifest. Reading the process-wide
        // catalog here made a send depend on whichever model last synced one (handoff 3.4).
        let generic = !catalog.isLegacy(key.app)
        let modes: [String] = generic ? Self.sendModes(of: control, app: key.app, catalog: catalog) : []
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // 11-26: 电脑没收到 is deliberately not in this list: those words may go again (重发, or as a new request), and
        // the computer de-duplicates the old request id itself (handoff 11-26 §3.1 point 7).
        if action == "send", !planned, submissions.contains(where: { $0.action == "send" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == words && ["提交中", unknownReceiptLabel].contains($0.label) }) {
            error = "相同内容的原提交尚待确认，请先核对状态，不能重复发送。"
            return
        }
        let extra: JSONValue
        do {
            extra = action == "send" && !planned ? try extras() : [:]
        } catch {
            self.error = describe(error)
            return
        }
        let hasExtras = !extra["attachments"].array.isEmpty || !extra["references"].array.isEmpty
        // 遥应二代: the computer's own record says whether it works, and it takes words whatever window is open there.
        let rec = action == "send" && !planned ? deskRecord(key) : nil
        let running = rec?.works ?? control.running, turn = control.turn
        // Claude's message goes while the computer shows another conversation: the computer opens it (web sendConv).
        let reachable = control.available || rec != nil || action == "send" && !planned && !promote && sendsWhileAway(key.app)
        guard foreground, ready, reachable, !inFlight.contains(key) else { return }
        if generic && action == "send" && !planned && modes.isEmpty {
            let note = control.note("send")
            error = note.isEmpty ? "这个对话现在不能从手机发消息，请在电脑上处理" : note
            return
        }
        if action == "stop", key.app == "codex" {
            if control.capabilitiesNow.isObject, control.capabilitiesNow.has("stop"), !control.capabilitiesNow["stop"].bool() {
                let note = control.note("stop")
                if !note.isEmpty { error = note }
                return
            }
            if control.turn.isEmpty { return }
        }
        if action == "send" && !planned && (words.isEmpty && !hasExtras || words.count > 20_000 || queue && rec == nil && !(generic ? modes.contains("queue") : control.queueAvailable))
            || action == "stop" && !control.running || promote && !control.running || planned && (key.app != "codex" || control.running) {
            return
        }
        inFlight.insert(key)
        if action == "send" { self.sent += 1 }  // 11-16: the page follows the bottom again
        let rid = newID()
        var body: [String: JSONValue] = ["id": .string(key.chat)]
        switch action {
        case "send":
            if let plan {
                // The settings bound to the next message, or the conversation's own, in normal mode; Codex checks
                // the plan is still its latest.
                let bound = boundSettings()
                let current = control.raw["settings"].isObject ? control.raw["settings"] : [:]
                var settings = (bound["settings"].isObject ? bound["settings"] : current).object
                settings["mode"] = .string("default")
                settings.removeValue(forKey: "managed")
                body["request_id"] = .string(rid)
                body["text"] = "请执行这份计划。"
                body["intent"] = "auto"
                body["plan_id"] = .string(plan)
                body["attachments"] = []
                body["settings"] = .object(settings)
                body["expected_settings"] = bound["expected_settings"].isObject ? bound["expected_settings"] : current
            } else {
                body["request_id"] = .string(rid)
                body["text"] = .string(words)
                let later = rec == nil ? "queue" : "after_turn"
                if generic {
                    // `intent` follows the send modes this conversation may use now (Antigravity offers "send" only):
                    // a running turn takes a message queued, and a send while it runs is still just "send".
                    let intent = queue && (rec != nil || modes.contains("queue")) ? later
                        : running && modes.contains("steer") ? "steer" : "send"
                    body["intent"] = .string(intent)
                    if running && intent == "steer" && rec == nil { body["expected_turn"] = .string(turn) }
                } else {
                    body["intent"] = .string(queue ? later : running ? "steer" : "auto")
                    // The record's name for a turn is the screen's, not the assistant's: the computer knows which one runs.
                    if running && rec == nil { body["expected_turn"] = .string(turn) }
                }
                for (name, value) in extra.object { body[name] = value }
            }
        case "stop":
            body["operation_id"] = .string(rid)
            body["turn_id"] = .string(control.turn)
        default:
            body["request_id"] = .string(rid)
            body["message_id"] = .string(message)
            body["action"] = .string(promote ? "promote" : "cancel")
            if promote { body["expected_turn"] = .string(control.turn) }
        }
        // 11-27 (S3; design §4.4.2, handoff 11-27 §6.2): the phone's own time of sending, and the numbers of the request
        // before it, which the computer only writes into its log. They stay in the copy's body exactly as they went out,
        // so 重发 sends the very same request: the computer de-duplicates by the body's fingerprint, and new numbers
        // there would make it a different one.
        if action == "send" {
            body["client_sent_ms"] = .number(Double(now()))
            if let previous = clientPrev(lastTiming) { body["client_prev"] = previous }
        }
        let text = planned ? "执行计划" : action == "send" ? draft : action == "stop" ? "停止当前轮次" : promote ? "立即补充" : "取消排队"
        let record = Submission(request: rid, key: key, text: text, action: action, turn: turn, body: jsonText(.object(body)), created: now())
        // The draft version and the binding are taken now: edits made while the request starts are newer than it.
        let binding = token
        let version = draftVersions[key] ?? 0
        let clearDraft = action == "send" && !planned
        let corrections: [VoiceCorrection]
        if clearDraft, let spans = voiceSpans.removeValue(forKey: key), canLearnVoice(key) {
            corrections = VoiceDraftSpan.corrections(spans, sent: draft)
        } else {
            corrections = []
        }
        if clearDraft, pendingDraft?.key == key {
            // The copy's write clears the draft; an older draft must not land after it.
            draftSave?.cancel()
            pendingDraft = nil
        }
        submitting = true
        error = nil
        if action == "send" {
            commandNotice = nil
            commandNoticeFailed = false
            if !control.compacting && !compactStatus.isActive { compactStatus = .idle }
        }
        if planned { hint = "" }
        // Spelled out: in `c ? v : nil` the nil is JSONValue.null, a value.
        let sent: JSONValue?
        if clearDraft {
            sent = extra
        } else if planned {
            sent = ["settings": [:]]
        } else {
            sent = nil
        }
        let synthetic = synthetic
        let give = backgroundTime { [weak self] in self?.sends[rid]?.cancel() }
        sends[rid] = Task { [weak self] in
            await self?.dispatch(key, client, action, .object(body), record, synthetic: synthetic, binding: binding, version: version,
                                 clearDraft: clearDraft, extra: sent, corrections: corrections)
            self?.sends[rid] = nil
            give()
        }
    }

    /// The send modes a new assistant's conversation may use now: its state's `capabilities_now` (the whole set,
    /// docs §八), or its manifest's for a computer that does not send one.
    static func sendModes(of control: Control, app: String, catalog: AgentCatalogSnapshot) -> [String] {
        let now = control.capabilitiesNow
        guard now.isObject, now.has("send_modes") else { return catalog.caps(app).sendModes }
        return now["send_modes"].array.map { $0.string() }
    }

    /// A lost reply can already have a receipt. A failed check leaves the original request intact.
    func receivedSay(_ record: Submission, client: RelayClient, synthetic: Bool) async -> Submission? {
        if labelled(record, "已接收", "已排队", "已送达", "已取消排队") { return record }
        guard let receipt = try? await client.receipt(device: record.device, app: record.app, chat: record.chat,
                                                       request: record.request, catalog: catalog),
              receipt["request_id"].string() == record.request else { return nil }
        let state = receipt["state"].string()
        let detail = receipt["result"].isObject ? receipt["result"] : receipt
        var checked = claudeCheckRecord(record, record.app == "claude" ? receipt : nil)
        checked.label = catalog.isLegacy(record.app)
            ? receiptLabel(state: state, result: detail, action: "send")
            : agentReceiptLabel(state: state, result: detail, action: "send")
        guard labelled(checked, "已接收", "已排队", "已送达", "已取消排队") else { return nil }
        await save(checked, synthetic)
        return checked
    }

    /// The bar has its own text and request number. The open page's draft and attachments never travel with it.
    func say(_ key: ChatKey, text: String, request: String, record: DeskRecord?, uncertain: () -> Void = {}) async -> String? {
        let changed = Labels.pick("电脑换了，没有发出去", english: "The computer changed; not sent")
        let generation = clientGeneration
        let deadline = now() + 20_000
        while inFlight.contains(key) {
            let left = deadline - now()
            guard left > 0 else { return Labels.pick("上一句还没发完，稍后再试", english: "Still sending the last message. Try again shortly.") }
            do { try await pacer.wait(.milliseconds(min(left, 100))) } catch { return changed }
        }
        guard !Task.isCancelled, generation == clientGeneration, let client else { return changed }
        inFlight.insert(key)
        if self.key == key { submitting = true }
        let legacy = catalog.isLegacy(key.app)
        let steer = record?.works == true && (legacy || catalog.caps(key.app).sendModes.contains("steer"))
        let intent = steer ? "steer" : (legacy ? "auto" : "send")
        let binding = token, version = draftVersions[key] ?? 0
        let synthetic = synthetic
        let give = backgroundTime { [weak self] in self?.sends[request]?.cancel() }
        let result: Submission = await withCheckedContinuation { reply in
            sends[request] = Task { [self] in
                let previous: Submission?
                if synthetic {
                    previous = demo[request]
                } else {
                    let saved = await store?.submissions(key) ?? []
                    previous = saved.first { $0.request == request } ?? submissions.first { $0.request == request }
                }
                // A retry keeps even the original intent and timestamp. Receipt notes belong only on this phone.
                if let previous, previous.key == key, previous.action == "send", previous.text == text,
                   let checked = await receivedSay(previous, client: client, synthetic: synthetic) {
                    inFlight.remove(key)
                    if self.key == key { submitting = false }
                    sends[request] = nil
                    give()
                    reply.resume(returning: checked)
                    return
                }
                let body: JSONValue
                var copy: Submission
                if let previous, previous.key == key, previous.action == "send", previous.text == text {
                    var fields = jsonValue(previous.body).object
                    for note in SendNote.all { fields[note] = nil }
                    body = .object(fields)
                    copy = previous
                    copy.body = jsonText(body)
                    copy.label = "提交中"
                } else {
                    let stamp = now()
                    body = ["id": .string(key.chat), "request_id": .string(request), "text": .string(text),
                            "intent": .string(intent), "attachments": [], "references": [], "client_sent_ms": .number(Double(stamp))]
                    copy = Submission(request: request, key: key, text: text, action: "send", turn: record?.turn ?? "",
                                      body: jsonText(body), created: stamp)
                }
                let outcome = await dispatch(key, client, "send", body, copy, synthetic: synthetic, binding: binding,
                                             version: version, clearDraft: false, extra: nil)
                sends[request] = nil
                give()
                reply.resume(returning: outcome)
            }
        }
        if labelled(result, "未接收") {
            let reason = jsonValue(result.body)[SendNote.sendError].string()
            return reason.isEmpty ? Labels.pick("没发出去", english: "Not Sent") : reason
        }
        if labelled(result, unknownReceiptLabel) {
            uncertain()
            return Labels.pick("不知道电脑收到没有，再试一次不会重复", english: "Not sure the computer got it; trying again won’t send it twice")
        }
        return nil
    }

    /// Keeps the copy first, then posts once; never posts again by itself (B03, B04). Cut off (no background time
    /// left), the send becomes 送达状态待确认.
    @discardableResult
    func dispatch(_ key: ChatKey, _ client: RelayClient, _ action: String, _ body: JSONValue, _ record: Submission, synthetic: Bool,
                  binding: Int, version: Int, clearDraft: Bool, extra: JSONValue?, corrections: [VoiceCorrection] = []) async -> Submission {
        var outcome = record
        var began = false
        defer {
            inFlight.remove(key)
            if self.key == key { submitting = false }
        }
        do {
            if synthetic {
                demo[record.request] = record
            } else {
                // A draft write already under way lands first, so the copy's cleared draft is the last word.
                await flushing?.value
                if clearDraft {
                    await store?.begin(record)
                } else {
                    await store?.saveSubmission(record)
                }
            }
            began = true
            if let extra { sentExtras(key, extra) }
            // Only the exact draft that was sent is cleared; newer edits stay.
            let clear = clearDraft && (draftVersions[key] ?? 0) == version
            if clear { memory[key] = "" }
            if self.key == key {
                if clear {
                    draft = ""
                    draftReset += 1
                }
                submissions = [record] + submissions.filter { $0.request != record.request }
            }
            if action == "send" { await settled(key) }
            try Task.checkCancellation()
            let started = ContinuousClock.now
            let result: JSONValue
            let route = action == "command" ? "send" : action
            do {
                result = try await client.command(device: key.device, app: key.app, route: route, body: body, catalog: catalog)
            } catch {
                if action == "send" { timed("消息提交", ContinuousClock.now - started, (error as? ServiceFailure).map { "HTTP \($0.status)" } ?? "网络失败") }
                throw error
            }
            // 11-27 (S3; design §4.4.1): the round trip this answer took, and — when the computer said how long it took
            // itself (handoff 11-27 §6.1) — the network between them. 立即补充 is measured the same way; the numbers are
            // what the next send carries on (`client_prev`).
            let elapsed = ContinuousClock.now - started
            let timing = phoneTiming(request: record.request, elapsed: elapsed, reply: result)
            if action == "send" || action == "queue-action" && body["action"].string() == "promote" { lastTiming = timing }
            if action == "send" {
                // 11-27 (design §4.4.3): the toast says the extra numbers too, and shows no more often than it did.
                let extra = timingWords(timing)
                timed("消息提交", elapsed, extra.isEmpty ? speedOutcome(result) : speedOutcome(result) + " · " + extra)
            }
            outcome = try await applyReply(result, record, action: action, key: key, client: client, synthetic: synthetic)
            if !corrections.isEmpty, result["ok"].bool(or: true) {
                Task {
                    for pair in corrections {
                        guard canLearnVoice(key) else { return }
                        _ = try? await client.detail(device: key.device, route: "voice/terms/learn", body: pair.body)
                    }
                }
            }
            if let fresh = try? await client.control(device: key.device, app: key.app, chat: key.chat, catalog: catalog), binding == token, foreground, self.key == key {
                take(fresh, key)
            }
            if action == "command", body["text"].string() == "/compact", self.key == key,
               self.compactStatus == .requesting, !self.control.compacting {
                self.compactStatus = .idle
            }
        } catch {
            if began {
                let failure = error as? ServiceFailure
                var kept = record
                if let failure, failure.notSubmitted {
                    var notes = jsonValue(record.body).object
                    notes[SendNote.sendError] = .string(failure.message)
                    if !failure.draft.isEmpty { notes[SendNote.desktopDraft] = .string(failure.draft) }
                    if !failure.code.isEmpty { notes[SendNote.sendCode] = .string(failure.code) }
                    if !failure.imageModels.array.isEmpty { notes[SendNote.imageModels] = failure.imageModels }
                    kept.body = jsonText(.object(notes))
                    kept.label = "未接收"
                    if action == "command", self.key == key {
                        self.error = failure.message
                        if body["text"].string() == "/compact", self.compactStatus == .requesting {
                            self.compactStatus = .idle
                        }
                    }
                } else {
                    kept.label = unknownReceiptLabel
                    if action == "command", self.key == key {
                        let isCompact = body["text"].string() == "/compact"
                        let note = isCompact ? CodexActionCopy.compactUnconfirmed() : CodexActionCopy.commandUnconfirmed()
                        self.commandNotice = note
                        self.commandNoticeFailed = true
                        if isCompact { self.compactStatus = .unconfirmed(note) }
                    }
                }
                await save(kept, synthetic)
                outcome = kept
            } else if self.key == key {
                self.error = "无法保存提交快照，尚未发送。"
                if action == "command", body["text"].string() == "/compact", self.compactStatus == .requesting {
                    self.compactStatus = .idle
                }
            }
        }
        return outcome
    }

    /// What the computer's answer to a send, stop or queue move means for the copy it was sent from: its label and the
    /// notes the page and Outbox read (11-01, 11-26). Shared by a first send and 重发 so both follow one set of rules.
    @discardableResult
    func applyReply(_ result: JSONValue, _ record: Submission, action: String, key: ChatKey, client: RelayClient,
                    synthetic: Bool) async throws -> Submission {
        if action != "stop", key.app == "codex", result["request_id"].string() != record.request {
            throw ReadFailure("回执身份不匹配")
        }
        if action == "send", key.app == "claude", result["pressed"].bool() {
            // The computer pressed Enter in Claude's box; whether Claude read it is looked for in its record.
            var notes = jsonValue(record.body).object
            notes[SendNote.claudeOffset] = .number(Double(result["offset"].int64()))
            let check = result["check_text"].string()
            notes[SendNote.claudeCheckText] = .string(check.isEmpty ? record.text : check)
            let accepted = result["accepted_at"].int64()  // 11-01: the computer's own clock, for Outbox.swift
            if accepted > 0 { notes[SendNote.acceptedAt] = .number(Double(accepted)) }
            var pressed = record
            pressed.label = "已接收"
            pressed.body = jsonText(.object(notes))
            await save(pressed, synthetic)
            Task { [weak self] in await self?.confirmClaude(pressed, client, synthetic) }
            return pressed
        }
        var done = record
        var notes = jsonValue(record.body).object
        var changed = false
        if action == "stop" && result["ended"].bool() {
            done.label = "该轮已结束"
        } else {
            let state = result["delivery_state"].string()
            // A new assistant's action replies say `ok` (and `accepted` when it took it); the three keep
            // their own reading of `accepted` (handoff 3.4).
            let generic = !catalog.isLegacy(key.app)
            let took = result["accepted"].bool() || (generic && result["ok"].bool(or: true))
            done.label = receiptLabel(state: state.isEmpty ? (took ? "accepted" : "unknown") : state, result: result, action: action)
            if action == "send" || action == "command" {
                let replyIntent = result["intent"].string()
                if action == "command" || isCommandOnlyReply(result) {
                    let cmd = result["command"].string()
                    notes[SendNote.command] = .string(cmd.isEmpty ? "command" : cmd)
                    if !replyIntent.isEmpty { notes[SendNote.commandIntent] = .string(replyIntent) }
                    changed = true
                    let replyText = result["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                    if !replyText.isEmpty && self.key == key {
                        commandNotice = replyText
                        commandNoticeFailed = false
                    }
                } else if !replyIntent.isEmpty {
                    notes[SendNote.commandIntent] = .string(replyIntent)
                    changed = true
                }
            }
        }
        let accepted = result["accepted_at"].int64()  // 11-01: the computer's own clock, for Outbox.swift
        if action == "send", accepted > 0 {
            notes[SendNote.acceptedAt] = .number(Double(accepted))
            changed = true
        }
        if changed { done.body = jsonText(.object(notes)) }
        await save(done, synthetic)
        return done
    }

    /// Looks for a Claude send in its record for about 25 s, as the web does after Enter: read, queued, or still
    /// unconfirmed. A real computer is asked every 1.5 s; the demo answers at once.
    func confirmClaude(_ record: Submission, _ client: RelayClient, _ synthetic: Bool) async {
        guard confirming.insert(record.request).inserted else { return }
        defer { confirming.remove(record.request) }
        var queued = false
        for _ in 0..<17 {
            if !synthetic {
                do { try await pacer.wait(.milliseconds(1_500)) } catch { return }
            }
            guard let found = try? await claudeCheck(record, client) else { continue }
            if found["delivered"].bool() {
                var delivered = record
                delivered.label = "已送达"
                await save(delivered, synthetic)
                return
            }
            if found["queued"].bool() && !queued {
                queued = true
                var waiting = record
                waiting.label = "已排队"
                await save(waiting, synthetic)
            }
        }
        var last = record
        last.label = queued ? "已排队" : "送达状态待确认"
        await save(last, synthetic)
    }

    /// A lost response can leave a send without the boundary used by chat/check.
    /// Recover only from its own receipt. This is not proof of delivery.
    func claudeCheckRecord(_ record: Submission, _ receipt: JSONValue?) -> Submission {
        let body = jsonValue(record.body)
        guard !body.has(SendNote.claudeOffset), let receipt, !record.request.isEmpty,
              receipt["request_id"].string() == record.request,
              ["accepted", "queued"].contains(receipt["state"].string()) else { return record }
        let result = receipt["result"]
        let offset = result["offset"].int64(or: -1)
        guard result["pressed"].bool(), offset >= 0 else { return record }
        let words = [result["check_text"].string(), body["text"].string(), record.text]
        guard let text = words.first(where: { !$0.isEmpty }) else { return record }
        var notes = body.object
        notes[SendNote.claudeOffset] = .number(Double(offset))
        notes[SendNote.claudeCheckText] = .string(text)
        if result["accepted_at"].int64() > 0 { notes[SendNote.acceptedAt] = result["accepted_at"] }
        var copy = record
        copy.body = jsonText(.object(notes))
        return copy
    }

    func claudeCheck(_ record: Submission, _ client: RelayClient) async throws -> JSONValue? {
        let body = jsonValue(record.body)
        guard body.has(SendNote.claudeOffset) else { return nil }
        return try await client.detail(device: record.device, route: "chat/check",
                                       body: ["app": "claude", "id": .string(record.chat), "offset": .number(Double(body[SendNote.claudeOffset].int64())),
                                              "text": .string(body[SendNote.claudeCheckText].string())])
    }

    func save(_ record: Submission, _ synthetic: Bool) async {
        // 11-26: a copy the user took off the list stays off, even when a receipt already on its way arrives after the
        // tap (核对, or the check a conversation does when it opens). Sending the words again makes a new request id.
        if key == record.key, record.label != removedLabel,
           submissions.contains(where: { $0.request == record.request && $0.label == removedLabel }) { return }
        // The list takes the new words before the write: a save that comes in while this one waits for the store then
        // sees them (the removed copy stays removed).
        if key == record.key {
            let before = submissions.first { $0.request == record.request }?.label
            // 11-27 (design §4.2): an interjection the computer has just taken starts the seconds its line shows. One
            // that was already 已接收 (after a restart, or a 核对 that changed nothing but its notes) keeps counting from
            // when it was taken — or, if the phone never saw that moment, from when it was sent.
            if steerWaiting(record) {
                if before != Hints.text("已接收") { steerSince[record.request] = now() }
            } else {
                steerSince[record.request] = nil
            }
            submissions = ([record] + submissions.filter { $0.request != record.request }).sorted { $0.created > $1.created }
            // 11-27 (S5): the computer has just taken this interjection; from now on its receipt is read every few
            // seconds, so the line goes the moment the words are in its records.
            if steerWaiting(record) { watchSteerWait() }
            if before == "提交中" || before == nil, ["已接收", "已送达", "已排队"].contains(record.label), record.action == "send" {
                acknowledged += 1
                acknowledgedSend(record)
            }
        }
        if synthetic { demo[record.request] = record } else { await store?.saveSubmission(record) }
    }

    /// 核对: reads the receipt of [record] again; never sends it again. While it runs the bar and the sheet show
    /// 正在核对…; the result (已核对：…) stays a few seconds (handoff 11-26 §3.1 point 5).
    public func check(_ record: Submission) {
        guard let client, key == record.key, !checking.contains(record.request) else { return }
        checking.insert(record.request)
        error = nil
        Task { [weak self] in
            guard let self else { return }
            var note: String?
            do {
                note = try await self.reconcile(record, client)
            } catch {
                if self.key == record.key { self.error = "核对失败，原提交仍保留；不会自动重发。" }
            }
            self.checking.remove(record.request)
            if let note { self.noteCheck(record.request, note) }
        }
    }

    /// Keeps 核对's result under its send for a few seconds (handoff 11-26 §3.1 point 5).
    func noteCheck(_ request: String, _ text: String) {
        checkNotes[request] = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.checkNotes[request] == text else { return }
            self.checkNotes[request] = nil
        }
    }

    /// Whether 核对 found no record and the computer did not say whether the request is missing: the copy shows
    /// 电脑查不到这条的记录，可能没收到 and offers 恢复草稿 / 移除 (handoff 11-26 §3.1 point 3).
    public func mayBeMissing(_ record: Submission) -> Bool {
        jsonValue(record.body)[SendNote.receiptUnknown].bool()
    }

    /// What 核对 came to, as the one line it shows (handoff 11-26 §3.1 point 5).
    @discardableResult
    func reconcile(_ record: Submission, _ client: RelayClient) async throws -> String {
        let synthetic = synthetic
        if record.app == "claude" && record.action == "send" {
            // 11-26: Claude's sends share the computer's delivery record with Codex. Ask the receipt first: `missing`
            // means the computer never got it, and it can be sent again under the same request id. A receipt that
            // cannot be read (an older computer without that address) is no reason to fail the check; its own record
            // is asked as before.
            let receipt = try? await client.receipt(device: record.device, app: record.app, chat: record.chat,
                                                    request: record.request, catalog: catalog)
            if let receipt, receipt["state"].string() == "unknown", receipt["missing"].bool() {
                var next = record
                var notes = jsonValue(record.body).object
                if notes[SendNote.receiptUnknown] != nil {
                    notes[SendNote.receiptUnknown] = nil
                    next.body = jsonText(.object(notes))
                }
                next.label = missingLabel
                await save(next, synthetic)
                return checkResultText(state: "unknown", missing: true, label: missingLabel)
            }
            var next = claudeCheckRecord(record, receipt)
            guard let found = try await claudeCheck(next, client) else {
                return claudeCheckResultText(delivered: false, queued: false)
            }
            let label = found["delivered"].bool() ? "已送达" : found["queued"].bool() ? "已排队" : record.label
            if label != record.label || next.body != record.body {
                next.label = label
                await save(next, synthetic)
            }
            return claudeCheckResultText(delivered: found["delivered"].bool(), queued: found["queued"].bool())
        }
        let response = try await client.receipt(device: record.device, app: record.app, chat: record.chat, request: record.request,
                                                catalog: catalog)
        let echoed = response["request_id"].string()
        guard echoed == record.request || echoed.isEmpty && response["state"].string() == "unknown" else { throw ReadFailure("回执身份不匹配") }
        // Codex and DeepSeek keep what they found under `result`; a new assistant's own receipt puts `delivered`,
        // `queued` and `stage` at the top (handoff 3.4).
        let detail = response["result"].isObject ? response["result"] : response
        let state = response["state"].string()
        // 11-26: `missing` next to `state: unknown` says the delivery records have no such request id at all (§8.1).
        let missing = response["missing"].bool() || detail["missing"].bool()
        var label = catalog.isLegacy(record.app)
            ? receiptLabel(state: state, result: response["result"], action: record.action, missing: missing)
            : agentReceiptLabel(state: state, result: detail, action: record.action, missing: missing)
        // 11-26 (§3.1 point 3): unknown without `missing` is no evidence either way, so a copy that already had words
        // keeps them; before, an old computer pulled 已接收 and 电脑没收到 back to 待确认 here.
        let noEvidence = state == "unknown" && !missing && label == Hints.text(unknownReceiptLabel)
        if noEvidence { label = record.label }
        if record.action == "stop" {
            let fresh = try await client.control(device: record.device, app: record.app, chat: record.chat, catalog: catalog)
            switch fresh.turns[record.turn] {
            case "interrupted": label = "已停止"
            case "completed": label = "该轮已完成"
            case "failed": label = "该轮失败"
            default: break
            }
        }
        var next = record
        var notes = jsonValue(record.body).object
        var bodyChanged = false
        // Only a send still waiting on its result says so: 已接收 keeps its own words without the "may not have
        // arrived" line, and 电脑没收到 already says the same thing more strongly.
        let unsure = noEvidence && record.action == "send" && label == unknownReceiptLabel
        if unsure {
            if notes[SendNote.receiptUnknown] == nil { notes[SendNote.receiptUnknown] = .bool(true); bodyChanged = true }
        } else if notes[SendNote.receiptUnknown] != nil {
            notes[SendNote.receiptUnknown] = nil
            bodyChanged = true
        }
        if label != record.label { next.label = label }
        if bodyChanged { next.body = jsonText(.object(notes)) }
        if label != record.label || bodyChanged { await save(next, synthetic) }
        return checkResultText(state: state, missing: missing, label: label)
    }

    /// 移除: takes a send that went nowhere off the list; the computer is not asked anything.
    public func dismiss(_ record: Submission) {
        guard record.label != "提交中" else { return }
        var removed = record
        removed.label = removedLabel
        checkNotes[record.request] = nil
        let synthetic = synthetic
        Task { [weak self] in await self?.save(removed, synthetic) }
    }

    /// 重发 for a send the computer says it never got (handoff 11-26 §3.1 point 2): the same request id and the same
    /// request body go out again. The computer de-duplicates by the id and the whole request (codex_control._begin),
    /// so a first copy that arrives late cannot make a second message. The copy goes back to 提交中, and the usual
    /// receipt then words it. Only a tap sends; nothing is resent by itself.
    public func resend(_ record: Submission) {
        guard let key, let client, key == record.key, record.action == "send",
              record.label == missingLabel else { return }
        guard !control.sendDisabled, foreground, ready, !inFlight.contains(key), control.available || sendsWhileAway(key.app) else { return }
        sendAgain(record, key: key, client: client)
    }

    /// DeepSeek turned the send away because its model cannot read pictures: switch to one that does, then send the
    /// same copy again under its original request id.
    public func resendWithModel(_ record: Submission, provider: String, model: String) {
        guard let key, let client, key == record.key, record.action == "send", labelled(record, "未接收") else { return }
        guard jsonValue(record.body)[SendNote.sendCode].string() == "image_unsupported" else { return }
        guard !control.sendDisabled, foreground, ready, !inFlight.contains(key), control.available else { return }
        var settings: [String: JSONValue] = ["provider": .string(provider), "model": .string(model)]
        let effort = control.raw["settings"]["reasoningEffort"].string()
        if !effort.isEmpty { settings["reasoningEffort"] = .string(effort) }
        let body: JSONValue = [
            "id": .string(key.chat),
            "request_id": .string(UUID().uuidString.lowercased()),
            "settings": .object(settings),
        ]
        inFlight.insert(key)
        submitting = true
        error = nil
        let slot = "switch:" + record.request
        sends[slot] = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await client.detail(device: key.device, route: "deepseek/model", body: body)
            } catch {
                self.inFlight.remove(key)
                if self.key == key {
                    self.submitting = false
                    self.error = describe(error)
                }
                self.sends[slot] = nil
                return
            }
            self.inFlight.remove(key)
            if self.key == key { self.submitting = false }
            self.sends[slot] = nil
            self.sendAgain(record, key: key, client: client)
        }
    }

    private func sendAgain(_ record: Submission, key: ChatKey, client: RelayClient) {
        let stored = jsonValue(record.body)
        // The copy's own request id must be the body's: that id is what the computer de-duplicates by.
        guard stored["request_id"].string() == record.request else { return }
        var fields = stored.object
        for note in SendNote.all { fields[note] = nil }
        fields["request_id"] = .string(record.request)
        let body = JSONValue.object(fields)
        var copy = record
        copy.label = "提交中"
        copy.body = jsonText(body)
        let attempt = copy
        inFlight.insert(key)
        submitting = true
        error = nil
        checkNotes[record.request] = nil
        let synthetic = synthetic
        let binding = token
        let slot = "resend:" + record.request
        let give = backgroundTime { [weak self] in self?.sends[slot]?.cancel() }
        sends[slot] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.inFlight.remove(key)
                if self.key == key { self.submitting = false }
                self.sends[slot] = nil
                give()
            }
            await self.save(attempt, synthetic)
            do {
                let result = try await client.command(device: key.device, app: key.app, route: "send", body: body,
                                                      catalog: self.catalog)
                try await self.applyReply(result, attempt, action: "send", key: key, client: client, synthetic: synthetic)
                if let fresh = try? await client.control(device: key.device, app: key.app, chat: key.chat, catalog: self.catalog),
                   binding == self.token, self.foreground, self.key == key {
                    self.take(fresh, key)
                }
            } catch {
                var kept = attempt
                if let failure = error as? ServiceFailure {
                    if failure.notSubmitted {
                        var notes = body.object
                        notes[SendNote.sendError] = .string(failure.message)
                        if !failure.draft.isEmpty { notes[SendNote.desktopDraft] = .string(failure.draft) }
                        if !failure.code.isEmpty { notes[SendNote.sendCode] = .string(failure.code) }
                        if !failure.imageModels.array.isEmpty { notes[SendNote.imageModels] = failure.imageModels }
                        kept.body = jsonText(.object(notes))
                        kept.label = "未接收"
                    } else {
                        // 已提交过，结果尚未确认 (codex_control._begin): the computer's own sentence, and it waits again.
                        kept.label = unknownReceiptLabel
                        self.error = failure.message
                    }
                } else {
                    kept.label = unknownReceiptLabel
                }
                await self.save(kept, synthetic)
            }
        }
    }

    /// 换掉电脑上的「…」再发 (web resendReplacing): Claude turned the message away because its box on the computer
    /// held other text. The same message goes again, naming exactly that text to replace; nothing else is touched.
    public func resendReplacing(_ record: Submission) {
        guard let key, let client else { return }
        let old = jsonValue(record.body)
        let box = old[SendNote.desktopDraft].string()
        guard key.app == "claude", key == record.key, !box.isEmpty, labelled(record, "未接收") else { return }
        guard !control.sendDisabled, foreground, ready, control.available, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        let rid = newID()
        var body = old.object
        for note in SendNote.all { body[note] = nil }
        body["request_id"] = .string(rid)
        body["replace_draft"] = .string(String(box.prefix(2_000)))
        // 11-27 (S3; handoff 11-27 §6.2): this is a new request, so it carries its own numbers, not the turned-away
        // send's. 重发, which keeps the old request id, keeps the old ones instead.
        body["client_sent_ms"] = .number(Double(now()))
        body["client_prev"] = clientPrev(lastTiming)
        let next = Submission(request: rid, key: key, text: record.text, action: "send", turn: control.turn, body: jsonText(.object(body)), created: now())
        submitting = true
        error = nil
        let synthetic = synthetic
        let binding = token
        let version = draftVersions[key] ?? 0
        var removed = record
        removed.label = removedLabel
        let give = backgroundTime { [weak self] in self?.sends[rid]?.cancel() }
        sends[rid] = Task { [weak self] in
            await self?.save(removed, synthetic)
            await self?.dispatch(key, client, "send", .object(body), next, synthetic: synthetic, binding: binding, version: version,
                                 clearDraft: false, extra: nil)
            self?.sends[rid] = nil
            give()
        }
    }
}
