import Foundation
import Observation
import TeleplyModel

/// The one connection to what is going on on the computer (GET /api/desk/feed; Android DeskLink.kt), held while the app is
/// in front, and what is said back. The list, the open conversation and its cards draw from it; none of them asks an
/// assistant itself, so they cannot disagree with each other or with the computer's own pages. The rules are those of
/// static/desk-store.js. An older computer has none of it: [offered] is false then, and the app goes the way it always went.
@Observable
public final class DeskLink {
    public private(set) var device = ""
    /// Whether this computer has the new way at all; nil until it answered.
    public private(set) var offered: Bool?
    /// It has not answered for a moment: the page shows what it can get the old way meanwhile.
    public private(set) var late = false
    /// The connection has been broken for some seconds.
    public private(set) var down = false
    public private(set) var book = DeskBook()
    public private(set) var clicks = DeskClicks()
    /// The conversation on the screen, "" when none is.
    public private(set) var open = ""
    public private(set) var menus: [String: DeskChoices] = [:]

    /// Something of what the first page draws changed.
    @ObservationIgnored var drawn: () -> Void = {}
    /// The open conversation's turn began, waits or is over.
    @ObservationIgnored var turned: () -> Void = {}
    /// These conversations go on, or are over and were looked at: whatever a notice said of them is old news.
    @ObservationIgnored var past: (Set<String>) -> Void = { _ in }
    @ObservationIgnored private var pastNow: Set<String> = []

    @ObservationIgnored let pacer: any Pacer
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored let newID: @Sendable () -> String
    @ObservationIgnored private var client: RelayClient?
    @ObservationIgnored private var place = ""
    @ObservationIgnored private var front = false
    @ObservationIgnored private var rows = DeskLink.firstRows
    @ObservationIgnored private(set) var loop: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var lateTimer: Task<Void, Never>?
    @ObservationIgnored private var downTimer: Task<Void, Never>?
    /// Counts what the computer said: a line that says nothing for a while is dead.
    @ObservationIgnored private(set) var heard = 0
    /// Failed attempts since the last whole picture.
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var number = 0
    /// One reply keeps one number: a second tap after a lost answer is the same answer, not a second one.
    @ObservationIgnored private var requests: [String: [Data: String]] = [:]
    /// A delayed action or response must not cross a change of account or computer, even on a round trip.
    public private(set) var bindingID = 0
    /// Lost approval replies are resolved against a new snapshot before another tap may go out.
    private struct Check {
        let key: String
        let pending: String
        let before: String?
        let hand: DeskHand
    }
    @ObservationIgnored private var checking: [String: Check] = [:]
    private var uncertainStops: [String: String] = [:]
    private var previousNames: [String: [String]] = [:]
    public struct Receipt: Equatable, Sendable {
        public let id: String
        public let key: String
        public let permission: DeskPermission
    }
    public private(set) var receipts: [String: Receipt] = [:]
    @ObservationIgnored private var accepted: [String: String] = [:]
    @ObservationIgnored private var stopping: [String: Int] = [:]
    @ObservationIgnored private var queueing: Set<[String]> = []
    @ObservationIgnored private var settling: [String: [Int: Task<DeskOutcome, Never>]] = [:]
    @ObservationIgnored private var asked: [String: Int64] = [:]
    @ObservationIgnored private var warmed: [String: Int64] = [:]
    /// Looked at, and the computer does not know it yet.
    @ObservationIgnored private var unsaid: [String] = []

    public static let firstRows = 40
    public static let moreRows = 40
    static let retry: [Duration] = [.milliseconds(300), .milliseconds(600), .milliseconds(1_200), .milliseconds(2_400), .seconds(5)]
    /// The computer says something at least every five seconds.
    static let silent = Duration.seconds(8)

    init(pacer: any Pacer, now: @escaping @Sendable () -> Int64, newID: @escaping @Sendable () -> String) {
        self.pacer = pacer
        self.now = now
        self.newID = newID
    }

    /// There is a picture of this computer to draw from.
    public var on: Bool { offered == true && book.ready }

    public func record(_ key: String) -> DeskRecord? {
        guard on, let rec = book.live[key] else { return nil }
        var shown = clicks.over(rec, open: open)
        if uncertainStops[key] == rec.turn { shown.stopUnconfirmed = true }
        if let names = previousNames[key] {
            shown.previousNames += names.filter { !rec.previousNames.contains($0) }
        }
        if let receipt = receipts[key], clicks.picked[key]?["permission"] == nil {
            shown.want["permission"] = receipt.permission.pick
        }
        // A stale card may still carry its offer while the permission update is already visible.
        for i in shown.cards.indices {
            if let hand = shown.cards[i].hand, shown.pick("permission")?.value == hand.value { shown.cards[i].hand = nil }
        }
        return shown
    }

    /// The same by the numbers the rest of the app goes by.
    public func record(of key: ChatKey?) -> DeskRecord? {
        guard let key, key.device == device else { return nil }
        return record(key.app + ":" + key.chat)
    }

    public func choices(_ key: String) -> DeskChoices? { menus[key] ?? menus["app:" + key.prefix { $0 != ":" }] }

    /// The computer's own clock.
    public var clock: Int64 { now() + book.offset }

    private func later(_ time: Duration, _ work: @escaping (DeskLink) -> Void) -> Task<Void, Never> {
        let pacer = pacer
        return Task { [weak self] in
            do { try await pacer.wait(time) } catch { return }
            guard !Task.isCancelled, let self else { return }
            work(self)
        }
    }

    // MARK: The stream

    /// Called with every change of the page; does something only when the computer or "in front" changed. [place]: the
    /// account and the computer. Another [client] for the same place keeps the stream that runs.
    func bind(device: String?, client: RelayClient, foreground: Bool, place: String) {
        self.client = client
        if place != self.place {
            silence()
            self.place = place
            front = false
            rows = Self.firstRows
            forget(device ?? "")
        }
        let front = foreground && !(device ?? "").isEmpty
        guard front != self.front else { return }
        self.front = front
        rest?.cancel()
        rest = nil
        guard front else {
            // Every change of page may take it down and put it up again: only a real rest ends the stream.
            rest = later(.milliseconds(1_500)) { if !$0.front { $0.silence() } }
            return
        }
        // An older computer's "no" (the loop is over) stands until a real rest.
        if loop == nil {
            connect()
            follow()
        }
        watched()
    }

    private func forget(_ device: String) {
        self.device = device
        offered = nil
        late = false
        down = false
        book = DeskBook()
        clicks = DeskClicks()
        open = ""
        menus = [:]
        bindingID += 1
        requests = [:]
        checking = [:]
        uncertainStops = [:]
        previousNames = [:]
        receipts = [:]
        accepted = [:]
        stopping = [:]
        queueing = []
        settling = [:]
        asked = [:]
        warmed = [:]
        unsaid = []
    }

    private func silence() {
        loop?.cancel()
        loop = nil
        lateTimer?.cancel()
        downTimer?.cancel()
        downTimer = nil
    }

    /// More rows than so far: the end of the list came near.
    public func show(_ count: Int) {
        guard count > rows, on else { return }
        rows = count
        connect()
    }

    /// The rows asked for so far.
    public var asking: Int { rows }

    func connect() {
        guard client != nil else { return }
        let target = device
        silence()
        if !on { lateTimer = later(.milliseconds(1_500)) { if $0.device == target, !$0.on { $0.late = true } } }
        loop = Task { [weak self] in await self?.keep(target) }
    }

    /// Reads the stream, and reads it again when it broke, until an older computer said that it has none.
    private func keep(_ target: String) async {
        tries = 0
        while !Task.isCancelled, target == device, let client {
            do {
                // Asked for each time: the client of a moment ago may have been closed with its account.
                let frames = try client.deskFeed(device: target, rows: rows, again: book.ready)
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { [weak self] in
                        for try await frame in frames {
                            guard let self, !Task.isCancelled else { return }
                            await self.take(frame, target)
                        }
                    }
                    group.addTask { [weak self] in try await self?.listening() }
                    defer { group.cancelAll() }
                    _ = try await group.next()
                }
            } catch is CancellationError {
                return
            } catch let failure as ServiceFailure where failure.status == 404 || failure.status == 501 {
                // Said once, and asked again when the app comes back after a rest.
                guard target == device, !Task.isCancelled else { return }
                let looking = open
                forget(target)
                open = looking
                offered = false
                drawn()
                lateTimer?.cancel()
                downTimer?.cancel()
                downTimer = nil
                return
            } catch let failure as ServiceFailure where failure.status == 401 {
                return
            } catch {
            }
            guard !Task.isCancelled, target == device else { return }
            if downTimer == nil { downTimer = later(.seconds(3)) { if $0.device == target { $0.down = true } } }
            do { try await pacer.wait(Self.retry[min(tries, Self.retry.count - 1)]) } catch { return }
            tries += 1
        }
    }

    /// The phone may have changed its network without anybody telling the open line.
    private func listening() async throws {
        while true {
            let before = heard
            try await pacer.wait(Self.silent)
            if heard == before { throw URLError(.timedOut) }
        }
    }

    func take(_ frame: DeskFrame, _ target: String) {
        guard device == target else { return }
        heard += 1
        let whole = frame.name == "snapshot"
        let run = book.run, before = turnNow
        let next = book.take(frame, own: now(), open: open)
        if frame.name == "beat" {
            // The page is not told of a clock that goes on as it should.
            if abs(next.offset - book.offset) >= 1_000 { book = next }
            return
        }
        var after = clicks
        for (key, rec) in next.live where whole || book.live[key] != rec {
            after.follow(rec)
            let previous = book.live[key]
            if whole || !rec.active || previous?.turn != rec.turn || rec.stopping || rec.stopUnconfirmed {
                uncertainStops[key] = nil
            }
            if let receipt = receipts[key], let value = rec.pick("permission")?.value,
               value != previous?.pick("permission")?.value, value != receipt.permission.pick.value {
                receipts[key] = nil
            }
            if previous?.turn != rec.turn || !rec.active {
                after.halted[key] = nil
                stopping[key] = nil
            }
            for card in rec.cards {
                // The eight-second mask survives a gap in the feed, never a replacement card.
                if let id = accepted[card.qid], card.again || card.id != id {
                    after.answered[card.qid] = nil
                    accepted[card.qid] = nil
                }
                // "again" may arrive in a reconnect snapshot while the retry is still in flight.
                if card.again { after.sending[card.qid] = clicks.sending[card.qid] }
            }
        }
        for (key, old) in book.live where !old.cards.isEmpty && old != next.live[key] {
            for card in old.cards where next.live[key]?.cards.contains(where: { $0.qid == card.qid && $0.id == card.id }) != true {
                after.sending[card.qid] = nil
                checking[card.qid] = nil
                requests[card.qid] = nil
            }
        }
        if whole || frame.name == "change" {
            for (qid, check) in checking {
                guard whole || book.live[check.key] != next.live[check.key] else { continue }
                guard let rec = next.live[check.key], !rec.unverified, !rec.stopUnconfirmed else { continue }
                let card = rec.cards.first { $0.qid == qid && $0.id == check.pending }
                // Never replay automatically. If the permission moved, refresh the offer before
                // doing anything else. An identical manual retry retains the original request id.
                if card?.hand != check.hand || rec.pick("permission")?.value != check.before {
                    quietly("look", ["key": .string(check.key)])
                }
                after.sending[qid] = nil
                checking[qid] = nil
            }
        }
        if offered != true { offered = true }
        if late { late = false }
        let back = whole && down
        if whole {
            tries = 0
            downTimer?.cancel()
            downTimer = nil
            if down { down = false }
        }
        let changed = next != book
        book = next
        if after != clicks { clicks = after }
        lateTimer?.cancel()
        watched()
        let old = Set(next.live.values.filter { $0.state != "waiting" && $0.seen }.map(\.key))
        if whole || old != pastNow {
            pastNow = old
            past(old)
        }
        if whole {
            tell()
            if run != book.run || back { follow() }
        }
        if let after = turnNow, let before, after.key == before.key, after != before { turned() }
        if changed { drawn() }
    }

    private struct Turn: Equatable { var key: String, turn: String, state: String }
    private var turnNow: Turn? { record(open).map { Turn(key: $0.key, turn: $0.turn, state: $0.state) } }

    // MARK: The open conversation

    /// The conversation on the screen. The computer reads it now and prepares what can be chosen in it.
    func look(_ key: String) {
        guard key != open else { return }
        open = key
        watched()
        follow()
    }

    private func follow() {
        guard !open.isEmpty, front, on else { return }
        askChoices(open)
        quietly("look", ["key": .string(open)])
    }

    /// Ask the computer to verify state, never replay a stop or answer as a refresh.
    public func recheck(_ key: String) {
        guard on, front else { return }
        if let item = record(key), item.stopUnconfirmed {
            quietly("look", ["key": .string(key), "turn": .string(item.turn), "verify_stop": true])
        } else {
            quietly("look", ["key": .string(key)])
        }
        if down || uncertainStops[key] != nil { connect() }
    }

    /// It ended while somebody was looking at it: that is seen, everywhere.
    private func watched() { if !open.isEmpty, front { seen(open) } }

    public func seen(_ key: String) {
        guard let rec = book.live[key], !rec.seen, !rec.active, !clicks.seen.contains(key) else { return }
        clicks.seen.insert(key)
        if !unsaid.contains(key) { unsaid.append(key) }
        tell()
    }

    private func tell() {
        for key in unsaid {
            Task { if await post("seen", ["key": .string(key)])?.ok == true { unsaid.removeAll { $0 == key } } }
        }
    }

    private func quietly(_ route: String, _ body: JSONValue) { Task { _ = await post(route, body) } }

    // MARK: Saying something back

    /// Nil: the computer could not be reached. A refusal is an answer.
    private func post(_ route: String, _ body: JSONValue, to target: String? = nil) async -> DeskReply? {
        guard let client else { return nil }
        return try? await client.desk(device: target ?? device, route: route, body: body)
    }

    private func ask(_ route: String, _ query: [(String, String?)], of target: String) async -> DeskReply? {
        guard let client else { return nil }
        return try? await client.desk(device: target, route: route, query: query)
    }

    /// The computer's own words for a refusal, else ours.
    private func refused(_ reply: DeskReply?, _ other: String, offline: String) -> DeskOutcome {
        guard let reply else { return DeskOutcome(false, offline, reason: "offline") }
        return DeskOutcome(false, reply.words.isEmpty ? other : reply.words, reason: reply.reason)
    }

    /// The card is marked at the tap, gone when the computer took the answer, back with the reason when it did not.
    public func answer(_ key: String, _ qid: String, _ say: DeskSay, pendingID: String? = nil) async -> DeskOutcome {
        guard clicks.sending[qid] == nil, clicks.answered[qid] == nil else { return DeskOutcome(false) }
        let gone = Labels.pick("这个问题已经处理过了", english: "This question has already been dealt with")
        guard let card = book.live[key]?.cards.first(where: { $0.qid == qid }), !card.id.isEmpty,
              pendingID == nil || pendingID == card.id,
              card.answerable || (say.option == "skip" && !card.skip.isEmpty) else { return DeskOutcome(false, gone) }
        let before = book.live[key]?.pick("permission")?.value
        if let hand = say.hand {
            guard !down, card.kind == "approval", hand == card.hand, !hand.confirm || say.confirmed,
                  pendingID == card.id, before != hand.value, clicks.picked[key]?["permission"] == nil,
                  record(key)?.cards.first(where: { $0.qid == qid })?.hand == hand,
                  book.live[key]?.unverified == false, book.live[key]?.stopUnconfirmed == false else {
                return DeskOutcome(false)
            }
        }
        let owner = bindingID
        // Dictionary insertion order must not give a retried multi-question answer a new request id.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let mark = try? encoder.encode(say.into(["key": .string(key), "pending_id": .string(card.id)])) else {
            return DeskOutcome(false, plainly.other)
        }
        let request = requests[qid]?[mark] ?? newID().replacingOccurrences(of: "-", with: "")
        requests[qid, default: [:]][mark] = request
        clicks.sending[qid] = say.mark
        let reply = await post("answer", .object(say.into(["key": .string(key), "qid": .string(qid), "pending_id": .string(card.id),
                                                           "request_id": .string(request)])))
        guard owner == bindingID else { return DeskOutcome(false) }
        let current = requests[qid]?[mark] == request && book.live[key]?.cards.contains { $0.qid == qid && $0.id == card.id } == true
        if current, let hand = say.hand, reply == nil || [502, 503, 504].contains(reply?.status ?? 0) {
            checking[qid] = Check(key: key, pending: card.id, before: before, hand: hand)
            if front { connect() }
            return DeskOutcome(false, reason: "offline")
        }
        if current { clicks.sending[qid] = nil }
        if !current, reply == nil { return DeskOutcome(false, reason: "offline") }
        let permission = reply.flatMap { DeskPermission($0.data["permission"]) }
        if let permission, permission.pick.value == say.hand?.value,
           clicks.picked[key]?["permission"] == nil {
            let live = book.live[key]?.pick("permission")?.value
            if live == before || live == permission.pick.value {
                let receipt = Receipt(id: request, key: key, permission: permission)
                receipts[key] = receipt
                _ = later(.seconds(5)) { link in
                    if link.receipts[key] == receipt { link.receipts[key] = nil }
                }
            }
        }
        if reply?.reason == "busy" { return DeskOutcome(false, reason: "busy") }
        if let reply, reply.ok || reply.reason == "pending_gone" {
            // A button that only turns the pages of a card leaves the question open: its next card has another id.
            if current {
                requests[qid] = nil
                if !(reply.ok && say.option.hasPrefix("nav:")) { away(card) }
            }
            let words = reply.ok ? reply.data["text"].string() : reply.words
            var result = DeskOutcome(reply.ok, !reply.ok && words.isEmpty ? gone : words, reason: reply.reason)
            if card.kind == "approval", reply.reason == "pending_gone" { result.text = "" }
            result.permission = permission
            return result
        }
        // It changed meanwhile: the card as it stands now, to be read again.
        if current, reply?.reason == "pending_changed", let fresh = reply.flatMap({ DeskCard(reply: $0) }),
           !fresh.id.isEmpty, var rec = book.live[key],
           fresh.qid == qid || !rec.cards.contains(where: { $0.qid == fresh.qid }) {
            requests[qid] = nil
            rec.cards = rec.cards.map { $0.qid == qid ? fresh : $0 }
            book.live[key] = rec
        }
        let lost = Labels.pick("没送到，再点一次", english: "That didn’t get through. Tap once more.")
        if current, reply != nil, say.hand != nil { requests[qid] = nil }
        var result = refused(reply, lost, offline: lost)
        result.permission = permission
        return result
    }

    /// A reversal applies to this receipt only. The step already authorized cannot be reversed.
    public func undo(_ receipt: Receipt) async -> DeskOutcome {
        let key = receipt.key, was = receipt.permission.was
        guard !down, !was.isEmpty, receipts[key] == receipt,
              record(key)?.pick("permission")?.value == receipt.permission.pick.value else { return DeskOutcome(false) }
        let label = choices(key)?.permissions.first { $0.value == was }?.label ?? was
        return await set(key, ["permission": DeskPick(was, label)]).value
    }

    private func away(_ card: DeskCard) {
        number += 1
        let mine = number, qid = card.qid
        accepted[qid] = card.id
        clicks.answered[qid] = mine
        _ = later(.seconds(8)) {
            if $0.clicks.answered[qid] == mine {
                $0.clicks.answered[qid] = nil
                $0.accepted[qid] = nil
            }
        }
    }

    /// Model, effort, speed, permission. Shown at the tap, taken back with the reason when the assistant does not take it. Of
    /// several quick taps the last one counts. A message waits for it ([settled]).
    @discardableResult
    public func set(_ key: String, _ choice: [String: DeskPick], confirmed: Bool = false) -> Task<DeskOutcome, Never> {
        number += 1
        let mine = number, target = device, owner = bindingID, before = Array((settling[key] ?? [:]).values)
        if choice["permission"] != nil { receipts[key] = nil }
        for (what, pick) in choice {
            clicks.picked[key, default: [:]][what] = DeskClicks.Picked(value: pick.value, label: pick.label, number: mine)
        }
        let job = Task { [weak self] in
            // One after the other: two of them on the way at once could arrive the wrong way round.
            for one in before { _ = await one.value }
            guard let self, self.bindingID == owner else { return DeskOutcome(false) }
            defer { self.settling[key]?[mine] = nil }
            let now = self.clicks.picked[key] ?? [:]
            // Chosen again meanwhile: that one goes out instead.
            if !before.isEmpty, choice.keys.allSatisfy({ (now[$0]?.number ?? 0) > mine }) { return DeskOutcome(true) }
            var body: [String: JSONValue] = ["key": .string(key)]
            for (what, pick) in choice { body[what] = .string(pick.value) }
            if confirmed { body["confirmed"] = true }
            let reply = await self.post("set", .object(body), to: target)
            guard self.bindingID == owner else { return DeskOutcome(false) }
            if let reply, reply.ok {
                // Taken: the record says so with the next push; until it is here the tap stands.
                _ = self.later(.milliseconds(1_500)) { $0.drop(key, choice, mine) }
                return DeskOutcome(true, moment: reply.data["when"].string())
            }
            self.drop(key, choice, mine)
            if reply?.reason == "choices_changed" { self.askChoices(key, fresh: true) }
            return self.refused(reply, Labels.pick("没换成，再点一次试试", english: "Not changed. Try once more."),
                                offline: Labels.pick("和电脑断开了，没换成", english: "Not changed: the computer can’t be reached"))
        }
        settling[key, default: [:]][mine] = job
        return job
    }

    private func drop(_ key: String, _ choice: [String: DeskPick], _ mine: Int) {
        let left = (clicks.picked[key] ?? [:]).filter { !(choice[$0.key] != nil && $0.value.number == mine) }
        clicks.picked[key] = left.isEmpty ? nil : left
    }

    /// Before a message goes out: every choice made in this conversation has arrived. One that hangs does not hold the
    /// message for ever.
    func settled(_ key: String) async {
        let waiting = Array((settling[key] ?? [:]).values)
        guard !waiting.isEmpty else { return }
        let (done, say) = AsyncStream<Void>.makeStream()
        let all = Task {
            for one in waiting { _ = await one.value }
            say.finish()
        }
        let limit = later(.seconds(20)) { _ in say.finish() }
        for await _ in done {}
        all.cancel()
        limit.cancel()
    }

    public func stop(_ key: String, turn: String? = nil) async -> DeskOutcome {
        guard !down, let rec = record(key), !rec.unverified, !rec.stopUnconfirmed,
              rec.active, rec.canStop, !rec.stopping, stopping[key] == nil,
              turn == nil || turn == rec.turn else { return DeskOutcome(false) }
        number += 1
        let mine = number, owner = bindingID
        stopping[key] = mine
        func back(_ link: DeskLink) { if link.clicks.halted[key] == mine { link.clicks.halted[key] = nil } }
        clicks.halted[key] = mine
        let reply = await post("stop", ["key": .string(key), "turn": .string(rec.turn)])
        guard owner == bindingID else { return DeskOutcome(false) }
        if stopping[key] == mine { stopping[key] = nil }
        if let reply, reply.ok {
            _ = later(.seconds(4)) { back($0) }
            return DeskOutcome(true, moment: reply.data["how"].string())
        }
        back(self)
        if reply == nil, let live = book.live[key], live.turn == rec.turn, live.active, !live.stopping {
            uncertainStops[key] = rec.turn
            if front { connect() }
        }
        return refused(reply, Labels.pick("没停下来，再点一次试试", english: "It didn’t stop. Try once more."),
                       offline: Labels.pick("和电脑断开了，停止结果待核实", english: "Disconnected. Stop not confirmed."))
    }

    private var plainly: (other: String, offline: String) {
        (Labels.pick("没办成，再点一次试试", english: "That didn’t work. Try once more."), Labels.pick("和电脑断开了", english: "The computer can’t be reached"))
    }

    /// Words the assistant has not taken in: give them to it now, or take them back. Left-over ones are sent by the computer
    /// itself.
    public func queued(_ key: String, _ id: String, now: Bool) async -> DeskOutcome {
        let action = now ? "now" : "drop", owner = bindingID
        guard !id.isEmpty, let item = record(key)?.queue.first(where: { $0.id == id }),
              item.can.contains(action), !(now && item.moment == "step"),
              queueing.insert([key, id]).inserted else { return DeskOutcome(false) }
        let reply = await post("queue", ["key": .string(key), "id": .string(id), "do": .string(action)])
        guard owner == bindingID else { return DeskOutcome(false) }
        queueing.remove([key, id])
        if let reply, reply.ok {
            // A successful click consumes this entry. A push may already have moved it to the next step.
            book.live[key]?.queue.removeAll { $0 == item }
            return DeskOutcome(true, rid: reply.data["rid"].string())
        }
        return refused(reply, plainly.other, offline: plainly.offline)
    }

    /// A message is about to go out, or somebody begins to write: what takes long is made ready meanwhile.
    public func warm(_ key: String) {
        guard !key.isEmpty, on, !recently(warmed[key], 45_000) else { return }
        warmed[key] = now()
        quietly("warm", ["key": .string(key)])
    }

    private func recently(_ at: Int64?, _ time: Int64) -> Bool {
        guard let at else { return false }
        return (0..<time).contains(now() - at)
    }

    // MARK: What can be chosen

    /// Asked for in the background; what is known shows meanwhile ([choices]).
    public func askChoices(_ key: String, fresh: Bool = false) {
        guard !key.isEmpty, on, fresh || !recently(asked[key], 5_000) else { return }
        asked[key] = now()
        let target = device, owner = bindingID
        Task {
            guard owner == bindingID else { return }
            let response = await ask("choices", [("key", key)], of: target)
            guard owner == bindingID else { return }
            guard let reply = response, reply.ok else {
                asked[key] = nil
                return
            }
            guard device == target else { return }
            let have = DeskChoices(reply.data), app = "app:" + key.prefix { $0 != ":" }
            menus[key] = have
            if menus[app] == nil { menus[app] = have }
        }
    }

    // MARK: Rows

    public func pin(_ id: String, _ on: Bool) async -> DeskOutcome { await simply("pin", ["id": .string(id), "on": .bool(on)]) }
    public func name(_ id: String, _ name: String) async -> DeskOutcome {
        let owner = bindingID, row = book.rows[id]
        let result = await simply("name", ["id": .string(id), "name": .string(name)])
        // Older feeds do not include the history. Retain only successful, observed renames, in memory.
        if owner == bindingID, result.ok, let row, !row.name.isEmpty, row.name != name {
            for item in row.items {
                let old = (previousNames[item.key] ?? []).filter { $0 != row.name && $0 != name }
                previousNames[item.key] = [row.name] + Array(old.prefix(9))
            }
        }
        return result
    }

    private func simply(_ route: String, _ body: JSONValue) async -> DeskOutcome {
        let reply = await post(route, body)
        if let reply, reply.ok { return DeskOutcome(true) }
        return refused(reply, plainly.other, offline: plainly.offline)
    }

    /// Puts a whole row away, or back. The computer brings it back by itself when something happens in it.
    public func hide(_ id: String, _ on: Bool) async -> DeskOutcome { await simply("hide", ["id": .string(id), "on": .bool(on)]) }

    /// Conversations by words, those whose name has them first. [hidden]: only those put away, [words] may be empty. [program]:
    /// the last day's conversations that programs of the computer began. Nil: not to be had.
    public func find(_ words: String, limit: Int = 8, hidden: Bool = false, program: Bool = false) async -> DeskFound? {
        let query: [(String, String?)] = [("q", words), ("limit", String(limit)), ("hidden", hidden ? "1" : nil), ("by", program ? "program" : nil)]
        guard let reply = await ask("find", query, of: device), reply.ok else { return nil }
        return DeskFound(reply.data)
    }

    /// The whole last answer of a conversation, the way one would paste it. Nil: not to be had.
    public func said(_ key: String) async -> String? {
        guard let reply = await ask("said", [("key", key)], of: device), reply.ok else { return nil }
        return reply.data["text"].string()
    }

    /// The small picture of a picture a conversation made.
    public func picture(_ key: String, _ n: Int) async -> Data? {
        guard let client, !device.isEmpty else { return nil }
        return try? await client.deskPicture(device: device, key: key, n: n)
    }

    /// All conversations of a row, the newest first (a row itself carries at most eight). Nil: not to be had.
    public func thing(_ id: String) async -> [DeskItem]? {
        guard let reply = await ask("thing", [("id", id)], of: device), reply.ok else { return nil }
        return DeskItem.list(reply.data["items"])
    }
}
