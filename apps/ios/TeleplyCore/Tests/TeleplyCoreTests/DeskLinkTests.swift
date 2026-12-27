import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

/// Time stands still until the test moves it on.
final class HandPacer: Pacer, @unchecked Sendable {
    private struct Sleeper {
        var due: Int64
        var id: Int
        var wake: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Int64 = 0
        var next = 0
        var sleeping: [Sleeper] = []
    }

    private nonisolated let state = Mutexed(State())

    nonisolated var now: Int64 { state.withLock { $0.now } }

    func wait(_ duration: Duration) async throws {
        let id = state.withLock { state -> Int in
            state.next += 1
            return state.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let gone = state.withLock { state -> Bool in
                    if Task.isCancelled { return true }
                    let parts = duration.components
                    state.sleeping.append(Sleeper(due: state.now + parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000, id: id, wake: wake))
                    return false
                }
                if gone { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let one = state.withLock { state in state.sleeping.firstIndex { $0.id == id }.map { state.sleeping.remove(at: $0) } }
            one?.wake.resume(throwing: CancellationError())
        }
    }

    /// Somebody is woken in exactly so many milliseconds.
    func wakes(in milliseconds: Int64) -> Bool { state.withLock { state in state.sleeping.contains { $0.due == state.now + milliseconds } } }

    /// Time goes on; what wakes meanwhile may go to sleep again within it.
    @MainActor func advance(_ milliseconds: Int64) async {
        await calm()
        let end = now + milliseconds
        while let one = state.withLock({ state -> Sleeper? in
            guard let first = state.sleeping.indices.min(by: { (state.sleeping[$0].due, state.sleeping[$0].id) < (state.sleeping[$1].due, state.sleeping[$1].id) }),
                  state.sleeping[first].due <= end else {
                state.now = end
                return nil
            }
            let one = state.sleeping.remove(at: first)
            state.now = max(state.now, one.due)
            return one
        }) {
            one.wake.resume()
            await calm()
        }
        await calm()
    }
}

/// Waits until [done] holds, for some seconds at most.
@MainActor func soon(_ done: () -> Bool) async -> Bool {
    for round in 1...4_000 {
        if done() { return true }
        if round % 10 == 0 { try? await Task.sleep(for: .milliseconds(2)) } else { await Task.yield() }
    }
    return done()
}

/// Lets what can run now run: for what must *not* happen, and before time goes on.
@MainActor func calm() async {
    for _ in 0..<3 {
        for _ in 0..<10 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// A computer with a state centre: [push] sends a frame down the open line, [cut] breaks it.
final class DeskComputer: RelayStreamingTransport, @unchecked Sendable {
    struct Cut: Error {}

    struct State {
        var line: AsyncThrowingStream<[UInt8], any Error>.Continuation?
        var feeds: [RelayRequest] = []
        var closed = 0
        /// Everything is well (0), or what the next connections run into: a refusal, or no connection at all (-1).
        var trouble = 0
        var said: [(route: String, body: JSONValue)] = []
    }

    private let state = Mutexed(State())
    let reply = Mutexed<@Sendable (String, JSONValue) async throws -> RelayResponse>({ _, _ in DeskComputer.yes() })

    var connections: Int { state.withLock { $0.feeds.count } }
    var closed: Int { state.withLock { $0.closed } }
    var feed: RelayRequest? { state.withLock { $0.feeds.last } }

    func trouble(_ status: Int) { state.withLock { $0.trouble = status } }
    func answers(_ reply: @escaping @Sendable (String, JSONValue) async throws -> RelayResponse) { self.reply.withLock { $0 = reply } }
    var said: [(route: String, body: JSONValue)] { state.withLock { $0.said } }
    func bodies(_ route: String) -> [JSONValue] { said.filter { $0.route == route }.map(\.body) }

    private var line: AsyncThrowingStream<[UInt8], any Error>.Continuation? { state.withLock { $0.line } }

    func push(_ name: String, _ text: String) { line?.yield(Array("event: \(name)\ndata: \(text)\n\n".utf8)) }
    func cut() { line?.finish(throwing: Cut()) }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        guard let route = request.url.path.components(separatedBy: "/api/desk/").dropFirst().first else { return RelayResponse(status: 404) }
        var body = (try? JSONValue.parse(request.body ?? Data())) ?? [:]
        if request.method == .get {
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            body = .object(Dictionary(items.map { ($0.name, .string($0.value ?? "")) }) { $1 })
        }
        let said = body
        state.withLock { $0.said.append((route, said)) }
        return try await reply.withLock { $0 }(route, said)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        let (chunks, line) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        line.onTermination = { [weak self] _ in self?.state.withLock { $0.closed += 1 } }
        let trouble = state.withLock { state -> Int in
            state.feeds.append(request)
            if state.trouble == 0 { state.line = line }
            return state.trouble
        }
        if trouble < 0 { throw Cut() }
        return RelayStream(status: trouble == 0 ? 200 : trouble, chunks: chunks)
    }

    static func yes(_ more: String = "") -> RelayResponse { .json(#"{"ok":true\#(more)}"#) }
    static func no(_ status: Int, _ text: String, _ reason: String = "") -> RelayResponse { .json(#"{"error":"\#(text)","reason_code":"\#(reason)"}"#, status: status) }

    static func rec(_ state: String = "running", _ v: Int = 1, _ more: String = "", key: String = "codex:a") -> String {
        #"{"key":"\#(key)","app":"codex","id":"\#(deskID(key))","v":\#(v),"turn":"t","state":"\#(state)","started":1\#(more)}"#
    }

    static let card = #"{"id":"p1","qid":"codex:a:q","app":"codex","kind":"question","title":"","body":"先改吗？","questions":[{"id":"q","text":"先改吗？","options":[{"key":"1","label":"改"},{"key":"2","label":"不改"}]}],"nav":[],"answerable":true,"since":1}"#
    static let asking = rec("waiting", 1, #","cards":[\#(card)]"#)

    static func picture(_ live: [String], run: String = "r", seq: Int = 1) -> String {
        #"{"run":"\#(run)","seq":\#(seq),"now":0,"live":[\#(live.joined(separator: ","))],"rows":[{"id":"one:codex:a","kind":"one","name":"甲","rank":2,"at":1,"count":1,"items":[{"key":"codex:a","app":"codex","title":"甲","at":1}]}],"order":["one:codex:a"],"more":true}"#
    }
}

/// The one connection to the computer and what is said back over it (DeskLink.swift; Android DeskLinkTest).
@MainActor
struct DeskLinkTests {
    let pc = String(repeating: "a", count: 32), other = String(repeating: "b", count: 32)
    let time = HandPacer(), computer = DeskComputer()

    func link() -> DeskLink {
        let time = time
        return DeskLink(pacer: time, now: { time.now }, newID: { UUID().uuidString })
    }

    func bind(_ link: DeskLink, _ front: Bool, device: String? = nil) {
        let device = device ?? pc
        link.bind(device: device, client: RelayClient(origin: .default, transport: computer), foreground: front, place: "me " + device)
    }

    /// The computer says something over the open line; back when it has been read.
    func bring(_ link: DeskLink, _ name: String, _ text: String) async {
        let before = link.heard
        computer.push(name, text)
        #expect(await soon { link.heard > before })
    }

    func linked(_ live: String...) async -> DeskLink {
        let link = link()
        bind(link, true)
        #expect(await soon { computer.connections == 1 })
        await bring(link, "snapshot", DeskComputer.picture(live))
        #expect(link.on)
        return link
    }

    /// A notice goes when what it said is over: answered, or looked at, wherever that was. What waits, or ended and was not
    /// looked at, keeps its notice.
    @Test func whichNoticesAreOldNews() async {
        let link = link()
        var past: [Set<String>] = []
        link.past = { past.append($0) }
        bind(link, true)
        #expect(await soon { computer.connections == 1 })
        func over(_ v: Int, _ seen: Bool, _ key: String) -> String { DeskComputer.rec("done", v, #","ended":2,"seen":\#(seen)"#, key: key) }
        let live = [DeskComputer.asking, DeskComputer.rec(key: "codex:b"), over(1, false, "codex:c"), over(1, true, "codex:d")]
        await bring(link, "snapshot", DeskComputer.picture(live))
        #expect(past == [["codex:b", "codex:d"]])
        await bring(link, "change", #"{"seq":2,"now":0,"put":[\#(DeskComputer.rec("running", 2, #","step":"改按钮""#, key: "codex:b"))]}"#)
        #expect(past.count == 1)  // a step is nothing new for a notice
        await bring(link, "change", #"{"seq":3,"now":0,"put":[\#(DeskComputer.rec("running", 2))]}"#)
        #expect(past.last == ["codex:a", "codex:b", "codex:d"])  // answered
        await bring(link, "change", #"{"seq":4,"now":0,"put":[\#(over(2, true, "codex:c"))]}"#)
        #expect(past.last == ["codex:a", "codex:b", "codex:c", "codex:d"])  // looked at on the computer
        // Back in front: notices may have come meanwhile, so it is said again though nothing changed here.
        let times = past.count
        await bring(link, "snapshot", DeskComputer.picture([DeskComputer.rec("running", 2)], seq: 5))
        await bring(link, "snapshot", DeskComputer.picture([DeskComputer.rec("running", 2)], seq: 5))
        #expect(past.count == times + 2 && past.last == ["codex:a"])
    }

    @Test func anOlderComputerIsAskedOnceAndAgainWhenTheAppComesBack() async {
        computer.trouble(404)
        let link = link()
        bind(link, true)
        #expect(await soon { link.offered == false } && !link.on)
        await time.advance(60_000)
        bind(link, true)
        link.look("codex:a")
        link.askChoices("codex:a")
        link.warm("codex:a")
        await calm()
        #expect(computer.connections == 1, "no asking again and again")
        #expect(link.record("codex:a") == nil && computer.said.isEmpty, "nothing is said to it either")
        bind(link, false)
        await time.advance(2_000)
        computer.trouble(0)
        bind(link, true)
        #expect(await soon { computer.connections == 2 }, "it may have been updated meanwhile")
        await bring(link, "snapshot", DeskComputer.picture([]))
        #expect(link.on)
    }

    @Test func aBrokenLineComesBackByItselfAndIsMentionedOnlyWhenItLasts() async throws {
        let link = await linked(DeskComputer.rec())
        #expect(queryValue(try #require(computer.feed), "again") == nil, "nothing was on the screen the first time")
        computer.trouble(-1)
        computer.cut()
        #expect(await soon { time.wakes(in: 300) } && !link.down)
        await time.advance(300)
        #expect(await soon { time.wakes(in: 600) } && computer.connections == 2)
        await time.advance(600)
        #expect(await soon { time.wakes(in: 1_200) } && computer.connections == 3)
        #expect(queryValue(try #require(computer.feed), "again") == "1")
        #expect(!link.down && link.record("codex:a") != nil, "what was known stays")
        await time.advance(1_200)
        #expect(await soon { time.wakes(in: 2_400) } && !link.down)
        await time.advance(900)
        #expect(await soon { link.down }, "three seconds")
        computer.trouble(0)
        await time.advance(1_500)
        #expect(await soon { computer.connections == 5 })
        await bring(link, "snapshot", DeskComputer.picture([], run: "r2"))
        #expect(!link.down && link.record("codex:a") == nil)
        computer.cut()
        #expect(await soon { time.wakes(in: 300) }, "after a success the pauses are short again")
    }

    @Test func aLineThatFellSilentIsGivenUp() async {
        let link = await linked(DeskComputer.rec())
        for _ in 0..<4 {
            await time.advance(5_000)
            await bring(link, "beat", #"{"now":\#(time.now)}"#)
        }
        #expect(computer.connections == 1, "the computer's beat keeps it")
        #expect(await soon { time.wakes(in: 4_000) })
        await time.advance(4_000)
        #expect(await soon { time.wakes(in: 8_000) } && computer.connections == 1)
        await time.advance(8_000)
        #expect(await soon { time.wakes(in: 300) }, "the phone changed its network and nobody told the line")
        await time.advance(300)
        #expect(await soon { computer.connections == 2 } && link.record("codex:a") != nil)
    }

    @Test func behindOtherAppsNothingIsAskedAndTheLastPictureStays() async throws {
        let link = await linked(DeskComputer.rec())
        bind(link, false)
        bind(link, true)
        await time.advance(5_000)
        #expect(computer.connections == 1 && computer.closed == 0, "another page of the app is no rest")
        bind(link, false)
        #expect(await soon { time.wakes(in: 1_500) })
        await time.advance(1_500)
        #expect(await soon { computer.closed == 1 } && link.on)
        await time.advance(60_000)
        #expect(computer.connections == 1)
        bind(link, true)
        #expect(await soon { computer.connections == 2 })
        #expect(queryValue(try #require(computer.feed), "again") == "1")
        bind(link, true)
        await calm()
        #expect(computer.connections == 2, "a redraw of the page is no reason")
        bind(link, true, device: other)
        #expect(!link.on && link.record("codex:a") == nil, "another computer: another picture")
    }

    @Test func aSlowFirstAnswerLetsTheOldWayStepIn() async {
        let link = link()
        bind(link, true)
        #expect(await soon { time.wakes(in: 1_500) && computer.connections == 1 })
        await time.advance(1_400)
        #expect(!link.late)
        await time.advance(100)
        #expect(await soon { link.late })
        await bring(link, "snapshot", DeskComputer.picture([]))
        #expect(!link.late && link.on)
    }

    @Test func moreRowsAreAskedForOnce() async throws {
        let link = await linked()
        #expect(queryValue(try #require(computer.feed), "rows") == "40")
        link.show(10)
        link.show(80)
        link.show(80)
        #expect(await soon { computer.feed.flatMap { queryValue($0, "rows") } == "80" })
        await calm()
        #expect(computer.connections == 2)
    }

    @Test func anAnswerIsGoneAtTheTapAndStaysAway() async throws {
        let link = await linked(DeskComputer.asking), gate = Gate()
        computer.answers { route, _ in
            if route == "answer" { await gate.wait() }
            return DeskComputer.yes(#","text":"已提交""#)
        }
        let first = Task { await link.answer("codex:a", "codex:a:q", DeskSay(option: "1")) }
        #expect(await soon { link.record("codex:a")?.cards.map(\.sending) == ["1"] })
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "2")) == DeskOutcome(false), "a second tap meanwhile says nothing")
        await gate.open()
        #expect(await first.value == DeskOutcome(true, "已提交"))
        #expect(computer.bodies("answer").count == 1)
        let body = computer.bodies("answer")[0]
        #expect(body["pending_id"] == "p1" && body["qid"] == "codex:a:q" && body["key"] == "codex:a" && body["option_key"] == "1" && body["request_id"].string().count == 32)
        #expect(link.record("codex:a")?.state == "running" && link.record("codex:a")?.cards.isEmpty == true)
        #expect(await soon { time.wakes(in: 8_000) })
        await time.advance(7_900)
        #expect(link.record("codex:a")?.cards.isEmpty == true, "a late reading does not bring it back")
        await time.advance(100)
        #expect(await soon { link.record("codex:a")?.cards.count == 1 }, "still there after eight seconds: it was not taken")
    }

    @Test func onlyTheAnsweredVersionStaysHiddenAfterReconnecting() async {
        let link = await linked(DeskComputer.asking)
        computer.answers { _, _ in DeskComputer.yes() }
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "1"), pendingID: "p1").ok)
        await bring(link, "snapshot", DeskComputer.picture([], seq: 2))
        await bring(link, "snapshot", DeskComputer.picture([DeskComputer.asking], seq: 3))
        #expect(link.record("codex:a")?.cards.isEmpty == true)
        let next = DeskComputer.asking.replacingOccurrences(of: "p1", with: "p2")
        await bring(link, "snapshot", DeskComputer.picture([next], seq: 4))
        #expect(link.record("codex:a")?.cards.first?.id == "p2")
    }

    @Test func aLostAnswerKeepsItsNumberAndAChangedCardIsShown() async {
        let link = await linked(DeskComputer.asking)
        computer.answers { _, _ in throw DeskComputer.Cut() }
        let lost = await link.answer("codex:a", "codex:a:q", DeskSay(option: "1"))
        #expect(!lost.ok && lost.text == "没送到，再点一次" && link.record("codex:a")?.cards.map(\.sending) == [""])
        let changed = DeskComputer.card.replacingOccurrences(of: "p1", with: "p2").replacingOccurrences(of: "不改", with: "先不改")
        computer.answers { _, _ in .json(#"{"error":"这张卡片已经变了，请看最新的再答","reason_code":"pending_changed","card":\#(changed)}"#, status: 409) }
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "1")).text == "这张卡片已经变了，请看最新的再答")
        #expect(Set(computer.bodies("answer").map { $0["request_id"].string() }).count == 1, "the same answer said twice has one number")
        #expect(link.record("codex:a")?.cards.first?.questions[0].options[1].label == "先不改")
        computer.answers { _, _ in DeskComputer.no(409, "这个问题已经处理过了", "pending_gone") }
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "2")).text == "这个问题已经处理过了")
        #expect(computer.bodies("answer").last?["pending_id"] == "p2")
        #expect(link.record("codex:a")?.cards.isEmpty == true, "answered elsewhere: gone here too")
    }

    @Test func aChoiceShowsAtTheTapAndIsTakenBackWithTheReason() async {
        let link = await linked(DeskComputer.rec("running", 1, #","set":{"model":{"value":"m1","label":"甲"}}"#))
        computer.answers { route, _ in route == "set" ? DeskComputer.no(409, "这个模型现在用不了", "refused") : DeskComputer.yes() }
        let job = link.set("codex:a", ["model": DeskPick("m2", "乙")])
        #expect(link.record("codex:a")?.pick("model")?.label == "乙")
        #expect(await job.value.text == "这个模型现在用不了")
        #expect(link.record("codex:a")?.pick("model")?.label == "甲")
        computer.answers { _, _ in DeskComputer.yes(#","when":"step""#) }
        #expect(await link.set("codex:a", ["model": DeskPick("m2", "乙")], confirmed: true).value.moment == "step")
        #expect(computer.bodies("set").last?["confirmed"] == true && link.record("codex:a")?.pick("model")?.label == "乙")
        #expect(await soon { time.wakes(in: 1_500) })
        await time.advance(1_500)
        #expect(await soon { link.record("codex:a")?.pick("model")?.label == "甲" }, "the record never said so: the computer is right")
    }

    @Test func ofQuickTapsTheLastCountsAndAMessageWaitsForThem() async {
        let link = await linked(DeskComputer.rec()), gate = Gate()
        computer.answers { _, body in
            if body["effort"] == "low" { await gate.wait() }
            return DeskComputer.yes()
        }
        for effort in ["low", "medium", "high"] { link.set("codex:a", ["effort": DeskPick(effort, effort)]) }
        #expect(await soon { computer.bodies("set").count == 1 })
        #expect(link.record("codex:a")?.pick("effort")?.value == "high")
        let sent = Seen()
        let message = Task {
            await link.settled("codex:a")
            sent.mark()
        }
        await calm()
        #expect(!sent.marked)
        await gate.open()
        await message.value
        #expect(computer.bodies("set").map { $0["effort"].string() } == ["low", "high"], "the one in the middle never goes out")
        #expect(link.record("codex:a")?.pick("effort")?.value == "high")
    }

    @Test func aChoiceThatHangsDoesNotHoldAMessageForEver() async {
        let link = await linked(DeskComputer.rec()), never = Gate()
        computer.answers { route, _ in
            if route == "set" { await never.wait() }
            return DeskComputer.yes()
        }
        link.set("codex:a", ["effort": DeskPick("low", "低")])
        let sent = Seen()
        let message = Task {
            await link.settled("codex:a")
            sent.mark()
        }
        #expect(await soon { time.wakes(in: 20_000) })
        await time.advance(19_000)
        #expect(!sent.marked)
        await time.advance(1_000)
        await message.value
        #expect(sent.marked)
        await never.open()
    }

    @Test func stoppingShowsAtTheTap() async {
        let link = await linked(DeskComputer.rec())
        computer.answers { route, _ in route == "stop" ? DeskComputer.no(409, "它没有停下来") : DeskComputer.yes() }
        #expect(await link.stop("codex:a").text == "它没有停下来")
        #expect(link.record("codex:a")?.stopping == false)
        computer.answers { _, _ in DeskComputer.yes(#","how":"now""#) }
        #expect(await link.stop("codex:a").ok)
        #expect(link.record("codex:a")?.stopping == true)
        await bring(link, "change", #"{"seq":2,"now":0,"put":[\#(DeskComputer.rec("stopped", 2, #","ended":2"#))]}"#)
        #expect(link.record("codex:a")?.stopping == false && DeskWords.line(link.record("codex:a")) == "停下了")
    }

    @Test func wordsThatWaitAreGivenOrTakenBack() async {
        let rows = #","queue":[{"id":"m1","when":"held","can":["now","drop"]},{"id":"m2","when":"after","can":["drop"]},{"id":"m3","when":"step","can":[]}]"#
        let link = await linked(DeskComputer.rec("running", 1, rows)), gate = Gate()
        computer.answers { _, _ in throw DeskComputer.Cut() }
        #expect(await link.queued("codex:a", "m1", now: true).text == "和电脑断开了")
        computer.answers { _, _ in
            await gate.wait()
            return DeskComputer.yes(#","rid":"r7""#)
        }
        let give = Task { await link.queued("codex:a", "m1", now: true) }
        #expect(await soon { computer.bodies("queue").count == 2 })
        #expect(await link.queued("codex:a", "m1", now: false).ok == false)
        await gate.open()
        #expect(await give.value.rid == "r7")
        #expect(await link.queued("codex:a", "m1", now: true).ok == false)
        #expect(await link.queued("codex:a", "m2", now: true).ok == false)
        #expect(await link.queued("codex:a", "m3", now: false).ok == false)
        #expect(await link.queued("codex:a", "m2", now: false).ok)
        #expect(computer.bodies("queue").map { $0["do"].string() } == ["now", "now", "drop"])
    }

    @Test func stopIsForOneTurnAndOnlyOnce() async {
        let link = await linked(DeskComputer.rec()), gate = Gate()
        computer.answers { _, _ in
            await gate.wait()
            return DeskComputer.yes(#","how":"step""#)
        }
        #expect(await link.stop("codex:a", turn: "older").ok == false)
        let first = Task { await link.stop("codex:a", turn: "t") }
        #expect(await soon { computer.bodies("stop").count == 1 })
        await time.advance(4_500)
        #expect(await link.stop("codex:a", turn: "t").ok == false)
        let next = DeskComputer.rec("running", 2).replacingOccurrences(of: #""turn":"t""#, with: #""turn":"next""#)
        await bring(link, "change", #"{"seq":2,"put":[\#(next)]}"#)
        await gate.open()
        #expect(await first.value.moment == "step")
        #expect(link.record("codex:a")?.stopping == false)
        #expect(await link.stop("codex:a", turn: "t").ok == false)
        #expect(computer.bodies("stop").count == 1)
    }

    @Test func anOldApprovalCannotConfirmOrHideItsReplacement() async {
        let approval = #"{"qid":"codex:a:q","id":"p1","kind":"approval","questions":[{"id":"q","options":[{"key":"allow","danger":true},{"key":"deny"}]}]}"#
        let link = await linked(DeskComputer.rec("waiting", 1, #","cards":[\#(approval)]"#)), gate = Gate()
        computer.answers { _, _ in
            await gate.wait()
            return DeskComputer.yes()
        }
        let first = Task { await link.answer("codex:a", "codex:a:q", DeskSay(option: "allow"), pendingID: "p1") }
        #expect(await soon { computer.bodies("answer").count == 1 })
        let newCard = approval.replacingOccurrences(of: "p1", with: "p2")
        let next = DeskComputer.rec("waiting", 2, #","cards":[\#(newCard)]"#)
        await bring(link, "change", #"{"seq":2,"put":[\#(next)]}"#)
        await gate.open()
        #expect(await first.value.ok)
        #expect(link.record("codex:a")?.cards.first?.id == "p2")
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "allow"), pendingID: "p1").ok == false)
        #expect(await link.answer("codex:a", "codex:a:q", DeskSay(option: "deny"), pendingID: "p2").ok)
        #expect(computer.bodies("answer").map { $0["option_key"].string() } == ["allow", "deny"])
        #expect(computer.bodies("answer").map { $0["pending_id"].string() } == ["p1", "p2"])
    }

    @Test func aRetryKeepsItsNumberOnlyForTheSameVersionAndAnswers() async {
        let link = await linked(DeskComputer.asking)
        computer.answers { _, _ in throw DeskComputer.Cut() }
        let a = DeskSay.Said(keys: ["1", "2"]), b = DeskSay.Said(text: "备注")
        for answer in [DeskSay(answers: ["a": a, "b": b]), DeskSay(answers: ["b": b, "a": a])] {
            _ = await link.answer("codex:a", "codex:a:q", answer, pendingID: "p1")
        }
        let next = DeskComputer.asking.replacingOccurrences(of: "p1", with: "p2")
        await bring(link, "snapshot", DeskComputer.picture([next], seq: 2))
        _ = await link.answer("codex:a", "codex:a:q", DeskSay(answers: ["a": a, "b": b]), pendingID: "p2")
        let ids = computer.bodies("answer").map { $0["request_id"].string() }
        #expect(ids.count == 3 && ids[0] == ids[1] && ids[0] != ids[2])
    }

    @Test func whatEndsBeforeOnesEyesIsSeenAndTheComputerLearnsIt() async {
        let link = await linked(DeskComputer.rec())
        var turns = 0
        link.turned = { turns += 1 }
        link.look("codex:a")
        #expect(await soon { computer.said.count == 2 })
        #expect(turns == 0, "opening a conversation is no turn")
        #expect(computer.bodies("look").map { $0["key"].string() } == ["codex:a"] && computer.bodies("choices").map { $0["key"].string() } == ["codex:a"])
        computer.answers { route, _ in
            if route == "seen" { throw DeskComputer.Cut() }
            return DeskComputer.yes()
        }
        let unseen = DeskComputer.rec("done", 2, #","ended":2,"seen":false"#)
        await bring(link, "change", #"{"seq":2,"now":0,"put":[\#(unseen)]}"#)
        #expect(turns == 1 && DeskWords.kind(link.record("codex:a")) == .none)
        #expect(await soon { computer.bodies("seen").count == 1 })
        link.look("")
        #expect(DeskWords.kind(link.record("codex:a")) == .none, "also after one has gone on")
        await calm()
        computer.answers { _, _ in DeskComputer.yes() }
        func again(_ picture: String, _ count: Int) async {
            computer.cut()
            #expect(await soon { time.wakes(in: 300) })
            await time.advance(300)
            #expect(await soon { computer.connections == count })
            await bring(link, "snapshot", picture)
        }
        await again(DeskComputer.picture([unseen], seq: 2), 2)
        #expect(await soon { computer.bodies("seen").count == 2 }, "said again until it is known")
        await calm()
        await again(DeskComputer.picture([DeskComputer.rec("done", 3, #","ended":2"#)], seq: 3), 3)
        await calm()
        #expect(computer.bodies("seen").count == 2)
    }

    @Test func choicesComeFromMemoryAndAreAskedForAgain() async {
        let link = await linked(DeskComputer.rec(), DeskComputer.rec(key: "codex:b"))
        let sample = DeskSample.reply("choices").data
        computer.answers { route, _ in route == "choices" ? RelayResponse(status: 200, body: try sample.encoded()) : DeskComputer.yes() }
        #expect(link.choices("codex:a") == nil)
        link.askChoices("codex:a")
        link.askChoices("codex:a")
        #expect(await soon { link.choices("codex:a")?.models.count == 3 })
        #expect(computer.bodies("choices").count == 1)
        #expect(link.choices("codex:b") != nil, "another one of the same assistant")
        #expect(link.choices("claude:b") == nil)
        await time.advance(5_000)
        link.askChoices("codex:a")
        #expect(await soon { computer.bodies("choices").count == 2 })
        link.warm("codex:a")
        link.warm("codex:a")
        #expect(await soon { !computer.bodies("warm").isEmpty })
        await calm()
        #expect(computer.bodies("warm").count == 1)
    }

    @Test func rowsArePinnedNamedAndUnfolded() async {
        let link = await linked()
        #expect(await link.pin("one:codex:a", true).ok)
        #expect(computer.bodies("pin") == [["id": "one:codex:a", "on": true]])
        computer.answers { _, _ in DeskComputer.no(400, "名字不能空着") }
        #expect(await link.name("one:codex:a", "").text == "名字不能空着")
        computer.answers { _, _ in .json(#"{"id":"x","name":"甲","items":[{"key":"codex:a","app":"codex","title":"甲"},{"key":"claude:b","app":"claude","title":"乙"}],"count":2}"#) }
        #expect(await link.thing("x")?.map(\.chat) == ["a", "b"])
        computer.answers { _, _ in RelayResponse(status: 404) }
        #expect(await link.thing("x") == nil)
    }
}
