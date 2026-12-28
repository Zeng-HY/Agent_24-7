import Foundation
import Testing
@testable import TeleplyModel

/// A recorded stream of the service itself (tests/test_desk_phone_wire.py writes apps/desk-sample.json), so these tests read
/// what a phone really gets. The Android tests read the same file.
enum DeskSample {
    static let all: JSONValue = {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        guard let data = try? Data(contentsOf: root.appendingPathComponent("apps/desk-sample.json")) else { return [:] }
        return (try? JSONValue.parse(data)) ?? [:]
    }()

    static var frames: [DeskFrame] { all["frames"].array.map { DeskFrame(name: $0["event"].string(), data: $0["data"]) } }

    static func reply(_ name: String) -> DeskReply {
        DeskReply(status: all["replies"][name]["status"].int(), data: all["replies"][name]["data"])
    }
}

/// The computer's own list and records as they come over the line (Desk.swift; Android DeskCoreTest).
struct DeskTests {
    static func frame(_ name: String, _ text: String) throws -> DeskFrame { DeskFrame(name: name, data: try JSONValue.parse(Data(text.utf8))) }

    static func rec(_ key: String, _ v: Int, state: String = "running", _ more: String = "") -> String {
        #"{"key":"\#(key)","app":"\#(deskApp(key))","id":"\#(deskID(key))","v":\#(v),"turn":"t","state":"\#(state)","started":1000,"cards":[],"set":{},"want":{},"queue":[],"seen":true\#(more)}"#
    }

    static func row(_ id: String, _ rank: Int, _ keys: String...) -> String {
        let items = keys.map { #"{"key":"\#($0)","app":"\#(deskApp($0))","title":"\#($0)","matter":"","at":5,"line":"老话"}"# }.joined(separator: ",")
        return #"{"id":"\#(id)","kind":"object","name":"\#(id)","pinned":false,"rank":\#(rank),"at":5,"count":\#(keys.count),"items":[\#(items)]}"#
    }

    var card: DeskCard {
        var card = DeskCard(id: "p1", qid: "codex:a:q1", questions: [DeskQuestion(id: "q", text: "先改还是先留？", options: [DeskOption("1", "先改"), DeskOption("2", "先留")])])
        card.since = 1_000
        return card
    }

    @Test func aWholeRecordedAfternoonIsRead() throws {
        var book = DeskBook(), states: [String] = [], most = 0
        for frame in DeskSample.frames {
            book = book.take(frame, own: frame.data["now"].int64() - 5_000)
            #expect(book.offset == 5_000)
            if let rec = book.live["codex:c1"] {
                if states.last != rec.state { states.append(rec.state) }
                most = max(most, rec.plan?.done ?? 0)
            }
        }
        #expect(states == ["running", "done"])
        #expect(most == 1, "the plan was followed step by step")
        let done = try #require(book.live["codex:c1"])
        #expect(done.latest == "旧表删掉了，备份在桌面上。" && done.thing == "支付模块" && done.matter == "删旧订单表")
        #expect(done.pick("effort")?.value == "low" && done.started > 0 && done.started <= done.ended)
        #expect(book.live["claude:c3"]?.state == "stopped")
        #expect(Set(book.list.map(\.id)) == ["obj:支付模块", "obj:登录页", "one:deepseek:c4"] && !book.more)
    }

    @Test func aQuestionAndWordsThatWaitAreReadWithEverythingAnAnswerNeeds() throws {
        let records = DeskSample.frames.flatMap { $0.data["live"].array + $0.data["put"].array }.compactMap(DeskRecord.init(json:))
        let asked = try #require(records.first { $0.key == "claude:c3" && !$0.cards.isEmpty }?.cards.first)
        #expect(asked.qid == "claude:c3:q-1" && asked.id.hasPrefix("p_") && asked.since > 0 && asked.textWhere == "here")
        #expect(asked.questions.count == 1 && asked.questions[0].options.map(\.label) == ["先改脚本再删", "先留着"] && asked.questions[0].freeText)
        let waiting = try #require(records.first { !$0.queue.isEmpty }?.queue.first)
        #expect(waiting.text == "顺便把旧表的备份也留一份" && waiting.moment == "after" && waiting.can == ["now", "drop"])
        #expect(try #require(DeskCard(reply: DeskSample.reply("changed"))).qid == asked.qid)
        #expect(DeskCard(reply: DeskSample.reply("gone")) == nil)
    }

    @Test func choicesAreRead() {
        let have = DeskChoices(DeskSample.reply("choices").data)
        #expect(have.models.count == 3 && have.models[0].efforts.map(\.value) == ["low", "medium", "high"] && have.models[0].effort == "medium")
        #expect(have.permissions.map(\.danger) == [false, false, true] && have.whenIs["model"] == "step")
    }

    @Test func anotherModelKeepsWhatItAlsoHas() {
        let high = DeskValue("high", "高"), low = DeskValue("low", "低")
        #expect(DeskChoices.whole(DeskModel("m", "M", efforts: [low, high], effort: "low"), effort: "high", speed: nil)["effort"]?.value == "high")
        #expect(DeskChoices.whole(DeskModel("m", "M", efforts: [DeskValue("x", "极高"), low], effort: "low"), effort: "high", speed: nil)["effort"]?.value == "low", "its own when it lacks that one")
        #expect(DeskChoices.whole(DeskModel("m", "M"), effort: "high", speed: nil)["effort"] == nil)
        #expect(DeskChoices.whole(DeskModel("m", "M"), effort: nil, speed: "fast")["speed"]?.value == DeskChoices.plainSpeed, "a speed it lacks goes back to the ordinary one")
        let two = [DeskValue(DeskChoices.plainSpeed, "标准"), DeskValue("fast", "Fast")]
        #expect(DeskChoices.whole(DeskModel("m", "M", speeds: two), effort: nil, speed: "fast")["speed"] == nil)
    }

    @Test func onlyNewerRecordsAreTakenAndASnapshotReplacesAll() throws {
        var book = DeskBook().take(try Self.frame("snapshot", #"{"run":"r1","seq":5,"now":100,"live":[\#(Self.rec("codex:a", 4)),\#(Self.rec("codex:b", 2))],"rows":[\#(Self.row("x", 2, "codex:a"))],"order":["x"],"more":true}"#), own: 0)
        #expect(Set(book.live.keys) == ["codex:a", "codex:b"] && book.more)
        let before = book.live["codex:a"]
        book = book.take(try Self.frame("change", #"{"seq":6,"now":101,"put":[\#(Self.rec("codex:a", 3, #","step":"旧的""#))]}"#), own: 0)
        #expect(book.live["codex:a"] == before, "an older one changes nothing")
        book = book.take(try Self.frame("change", #"{"seq":7,"now":102,"put":[\#(Self.rec("codex:a", 9, #","step":"新的""#))],"gone":["codex:b"],"rows":[\#(Self.row("y", 0, "codex:c"))],"order":["y","x"],"more":false}"#), own: 0)
        #expect(book.live["codex:a"]?.step == "新的" && book.live["codex:b"] == nil && book.list.map(\.id) == ["y", "x"] && !book.more)
        #expect(book.take(try Self.frame("change", #"{"seq":3,"now":102,"gone":["codex:a"]}"#), own: 0) == book, "a change that is behind the snapshot")
        book = book.take(try Self.frame("change", #"{"seq":8,"now":103,"rows_gone":["y"],"order":["x"]}"#), own: 0)
        #expect(book.list.map(\.id) == ["x"])
        book = book.take(try Self.frame("snapshot", #"{"run":"r2","seq":1,"now":100,"live":[\#(Self.rec("codex:d", 1))],"rows":[],"order":[],"more":false}"#), own: 0)
        #expect(Set(book.live.keys) == ["codex:d"] && book.list.isEmpty, "another run of the service starts anew")
    }

    @Test func afterARestartTheOpenConversationKeepsItsButtonsUntilItIsReadAgain() throws {
        let first = DeskBook().take(try Self.frame("snapshot", #"{"run":"r1","seq":5,"now":1,"live":[\#(Self.rec("codex:a", 8, state: "done")),\#(Self.rec("codex:b", 9))]}"#), own: 0)
        let empty = try Self.frame("snapshot", #"{"run":"r2","seq":1,"now":1,"live":[]}"#)
        let next = first.take(empty, own: 0, open: "codex:a")
        #expect(Set(next.live.keys) == ["codex:a"])
        #expect(next.take(try Self.frame("change", #"{"seq":2,"now":1,"put":[\#(Self.rec("codex:a", 1, #","step":"新""#))]}"#), own: 0).live["codex:a"]?.step == "新", "the first reading of the new run counts")
        #expect(first.take(empty, own: 0, open: "codex:b").live.isEmpty, "something that ran is not kept: nobody knows")
    }

    @Test func brokenPiecesAreLeftOut() throws {
        let book = DeskBook().take(try Self.frame("snapshot", #"{"run":"r","seq":1,"now":1,"live":[null,{"key":"no-app"},\#(Self.rec("codex:a", 1))],"rows":[{"id":"empty","items":[]},null],"order":["empty","nowhere",7],"more":false}"#), own: 0)
        #expect(Set(book.live.keys) == ["codex:a"] && book.list.isEmpty)
    }

    @Test func whatWasTappedShowsAtOnceAndGoesWhenTheRecordSaysIt() {
        var rec = DeskRecord(key: "codex:a", state: "waiting")
        rec.cards = [card]
        rec.have = ["model": DeskPick("m1", "甲")]
        #expect(DeskClicks().over(rec) == rec)
        var clicks = DeskClicks()
        clicks.sending = [card.qid: "2"]
        #expect(clicks.over(rec).cards.map(\.sending) == ["2"] && clicks.over(rec).state == "waiting")
        clicks = DeskClicks()
        clicks.answered = [card.qid: 1]
        let answered = clicks.over(rec)
        #expect(answered.state == "running" && answered.cards.isEmpty && DeskWords.line(answered) == "收到了，正在做")
        var again = rec
        again.cards[0].again = true
        clicks.follow(again)
        #expect(clicks.answered.isEmpty, "asked again: it is there again")
        clicks.picked = ["codex:a": ["model": .init(value: "m2", label: "乙", number: 1)]]
        #expect(clicks.over(rec).pick("model")?.label == "乙")
        clicks.follow(rec)
        #expect(!clicks.picked.isEmpty)
        var wanted = rec
        wanted.want = ["model": DeskPick("m2", "乙", moment: "step")]
        #expect(clicks.over(wanted).pick("model")?.moment == "step", "from when it counts is the computer's word")
        clicks.follow(wanted)
        #expect(clicks.picked.isEmpty)
        clicks.halted = ["codex:a": 1]
        #expect(clicks.over(rec).stopping)
        clicks.follow(DeskRecord(key: "codex:a", state: "stopped"))
        #expect(clicks.halted.isEmpty)
        var over = DeskRecord(key: "codex:a", state: "done")
        over.seen = false
        #expect(DeskWords.kind(clicks.over(over)) == .new && DeskWords.kind(clicks.over(over, open: "codex:a")) == .none)
        clicks.seen = ["codex:a"]
        #expect(DeskWords.kind(clicks.over(over)) == .none)
    }

    @Test func aQuestionThatWasLeftOverSaysThatTheWorkIsDone() throws {
        let left = try #require(DeskCard(json: try JSONValue.parse(Data(#"{"id":"p","qid":"codex:a:q","kind":"question","body":"红的还是蓝的？","skip":"不用回答了","questions":[{"id":"q","text":"红的还是蓝的？","options":[{"key":"1","label":"红的"}]}]}"#.utf8))))
        var rec = DeskRecord(key: "codex:a", state: "waiting")
        rec.ended = 5
        rec.latest = "先按红的做好了"
        rec.cards = [left]
        #expect(left.skip == "不用回答了" && DeskWords.line(rec) == "做完了，问你：红的还是蓝的？")
        #expect(rec.active && rec.rests && !rec.works, "nothing runs that could take words in")
        var clicks = DeskClicks()
        clicks.answered = [left.qid: 1]
        #expect(clicks.over(rec).state == "done" && DeskWords.line(clicks.over(rec)) == "先按红的做好了", "nothing goes on by itself")
        rec.ended = 0
        #expect(rec.works, "asked in the middle of a turn")
    }

    @Test func theWordsAreThoseOfTheComputer() throws {
        let day = DateComponents(calendar: .current, year: 2026, month: 12, day: 23, hour: 16, minute: 5)
        let at = Int64(try #require(day.date).timeIntervalSince1970 * 1_000)
        func with(_ rec: DeskRecord, _ change: (inout DeskRecord) -> Void) -> DeskRecord {
            var rec = rec
            change(&rec)
            return rec
        }
        var run = DeskRecord(key: "codex:a", state: "running")
        run.started = at - 6 * 60_000
        #expect(DeskWords.line(run) == "收到了，正在做" && DeskWords.time(run, now: at) == "6 分钟")
        #expect(DeskWords.line(with(run) { $0.step = "在改文件" }) == "在改文件")
        #expect(DeskWords.line(with(run) { $0.step = "在改文件"; $0.stopping = true }) == "正在停下")
        #expect(DeskWords.time(with(run) { $0.plan = DeskPlan(done: 1, total: 3) }, now: at) == "2/3")
        #expect(DeskWords.time(with(run) { $0.plan = DeskPlan(done: 3, total: 3) }, now: at) == "3/3")
        #expect(DeskWords.time(with(run) { $0.plan = DeskPlan(done: 1, total: 3, items: ["failed", "done", "now"].map { DeskStep(text: "一步", state: $0) }) }, now: at) == "3/3",
                "at the third, though only one is done")
        func waiting(_ since: Int64) -> DeskRecord { with(run) { $0.state = "waiting"; $0.cards = [card]; $0.cards[0].since = since } }
        #expect(DeskWords.line(waiting(at)) == "先改还是先留？")
        #expect(DeskWords.time(waiting(at - 8 * 60_000), now: at) == "等了 8 分钟" && DeskWords.time(waiting(at), now: at) == "刚刚")
        #expect(DeskWords.line(with(run) { $0.state = "waiting" }) == "在等你回答")
        let done = with(run) { $0.state = "done"; $0.latest = "做好了。"; $0.ended = at - 3_600_000 }
        #expect(DeskWords.line(done) == "做好了。" && DeskWords.time(done, now: at) == "15:05")
        #expect(DeskWords.line(with(done) { $0.state = "failed"; $0.latest = "网断了" }) == "没做成：网断了")
        #expect(DeskWords.line(with(done) { $0.state = "failed"; $0.latest = "" }) == "没做成")
        #expect(DeskWords.line(with(done) { $0.state = "stopped"; $0.latest = "" }) == "停下了")
        let item = DeskItem(key: "codex:a", at: at - 86_400_000, line: "老话")
        #expect(DeskWords.line(nil, item) == "老话" && DeskWords.time(nil, item, now: at) == "昨天")
        #expect(DeskWords.clock(at - 3 * 86_400_000, now: at) == "12-20" && DeskWords.clock(at - 365 * 86_400_000, now: at) == "2025-12-23" && DeskWords.clock(0, now: at).isEmpty)
        var approval = DeskCard(id: "p", qid: "q", kind: "approval")
        approval.title = "Codex 想运行命令"
        approval.detail = "git\n push"
        #expect(DeskWords.question(approval) == "Codex 想运行命令：git push")
        #expect(DeskWords.span(59_000).isEmpty && DeskWords.span(200 * 60_000) == "3 小时" && DeskWords.span(50 * 3_600_000) == "2 天")
        run.have = ["model": DeskPick("a", "Astra"), "effort": DeskPick("h", "高"), "speed": DeskPick("fast", "Fast")]
        #expect(DeskWords.model(run) == "Astra · 高 · Fast")
        run.have = ["model": DeskPick("a", "Astra"), "speed": DeskPick(DeskChoices.plainSpeed, "标准")]
        #expect(DeskWords.model(run) == "Astra")
    }

    @Test func oneTapAnswersOnlyWhatOneTapCanAnswer() {
        #expect(DeskWords.quick(card)?.map(\.label) == ["先改", "先留"] && DeskWords.quick(nil) == nil)
        func refused(_ change: (inout DeskCard) -> Void) -> Bool {
            var other = card
            change(&other)
            return DeskWords.quick(other) == nil
        }
        #expect(refused { $0.answerable = false })
        #expect(refused { $0.questions += $0.questions })
        #expect(refused { $0.questions[0].multi = true })
        #expect(refused { $0.questions[0].secret = true })
        #expect(refused { $0.questions[0].options = [] })
        #expect(refused { $0.nav = [DeskOption("nav:next", "下一题")] })
    }

    @Test func aRowSaysWhatIsMostUrgentAndNamesTwoMore() throws {
        let live = [Self.rec("codex:b", 1), Self.rec("codex:c", 1, state: "waiting"), Self.rec("codex:d", 1), Self.rec("codex:e", 1)].joined(separator: ",")
        let rows = [Self.row("x", 0, "codex:a", "codex:b", "codex:c", "codex:d", "codex:e"), Self.row("one:codex:z", 2, "codex:z")].joined(separator: ",")
        let book = DeskBook().take(try Self.frame("snapshot", #"{"run":"r","seq":1,"now":1,"live":[\#(live)],"rows":[\#(rows)],"order":["x","one:codex:z"],"more":false}"#), own: 0)
        let look = DeskWords.look(book.list[0]) { book.live[$0] }
        #expect(look.top.key == "codex:c" && look.rest.map(\.item.key) == ["codex:b", "codex:d"])
        let quiet = DeskWords.look(book.list[1]) { book.live[$0] }
        #expect(quiet.top.key == "codex:z" && quiet.rest.isEmpty)
        #expect(book.list.map(\.place) == ["x", "codex:z"], "a row with one conversation keeps its place when it gets another name")
        #expect(book.list[1].without(["codex:z"]) == nil)
        let left = try #require(book.list[0].without(["codex:a", "codex:c"]))
        #expect(left.count == 3 && left.items.map(\.key) == ["codex:b", "codex:d", "codex:e"])
    }

    @Test func repliesOfEveryKind() {
        #expect(DeskSay(option: "2").into([:]) == ["option_key": "2"] && DeskSay(text: "都行").into([:]) == ["text": "都行"])
        #expect(DeskSay(options: ["1", "3"], text: "还有").into([:]) == ["option_keys": ["1", "3"], "text": "还有"])
        #expect(DeskSay(options: ["1"], text: " \n").into([:]) == ["option_keys": ["1"]])
        let each = DeskSay(answers: ["a": .init(keys: ["1"]), "b": .init(text: "自己写")])
        #expect(each.into(["key": "k"]) == ["key": "k", "answers": ["a": ["keys": ["1"], "text": ""], "b": ["keys": [], "text": "自己写"]]])
        #expect(DeskSay(options: ["1", "3"]).mark == "1,3" && DeskSay(text: "都行").mark == "text")
    }

    @Test func aRefusalIsAnAnswerAndAnOlderComputerSaysSo() async throws {
        let refused = RecordingTransport { _ in .json(#"{"error":"这个问题已经处理过了","reason_code":"pending_gone"}"#, status: 409) }
        let device = String(repeating: "a", count: 32)
        let reply = try await RelayClient(origin: .default, transport: refused).desk(device: device, route: "answer", body: ["key": "codex:a"])
        #expect(!reply.ok && reply.status == 409 && reply.reason == "pending_gone" && reply.words == "这个问题已经处理过了")
        let sent = try #require(await refused.log.items.first)
        #expect(sent.url.path == "/d/\(device)/api/desk/answer" && sent.method == .post)
        let choices = RecordingTransport { _ in .json("{}") }
        _ = try await RelayClient(origin: .default, transport: choices).desk(device: device, route: "choices", query: [("key", "codex:a")])
        let asked = try #require(await choices.log.items.first)
        #expect(asked.method == .get && queryValue(asked, "key") == "codex:a")
        let old = StreamingTransport(status: 404, chunks: [])
        await #expect(throws: ServiceFailure(status: 404)) {
            for try await _ in try RelayClient(origin: .default, transport: old).deskFeed(device: device, rows: 40, again: false) {}
        }
        let feed = try #require(await old.log.items.first)
        #expect(feed.url.path == "/d/\(device)/api/desk/feed" && queryValue(feed, "rows") == "40" && queryValue(feed, "client") == "phone" && queryValue(feed, "again") == nil)
        #expect(queryValue(feed, "layout") == "threads")
    }

    // MARK: Counting steps (12-23: 数清做完几步和正在做第几步，跳过的、失败的有记号)

    @Test func stepsAreCountedAsTheyAre() {
        let count = StepCount(["done", "skipped", "failed", "now", "todo"])
        #expect(count == StepCount(done: 1, skipped: 1, failed: 1, at: 4, total: 5) && count.short == "4/5" && count.all == "共 5 步")
        #expect(count.words(working: true) == "做完 1 步，跳过 1 步，没做成 1 步，正在做第 4 步")
        #expect(count.words(working: false) == "做完 1 步，跳过 1 步，没做成 1 步", "once it is over nothing is said to be going on")
        #expect(StepCount(["completed", "skipped", "failed", "in_progress", "pending"]) == count, "the conversation's own card has other words for the same")
        #expect(StepCount(["done", "done", "todo", "todo"]).short == "3/4", "between two steps: the next one")
        let all = StepCount(["done", "done"])
        #expect(all.short == "2/2" && all.words(working: true) == "2 步都做完了" && all.words(working: false) == "2 步都做完了")
        #expect(StepCount(["done", "failed"]).words(working: true) == "做完 1 步，没做成 1 步", "nothing left to do, though not all of it was done")
        #expect(StepCount(["todo", "todo"]).words(working: false) == "还没开始" && StepCount(["now", "todo"]).words(working: false) == "一步都没做完")
        #expect(StepCount(["todo", "todo"]).words(working: true) == "正在做第 1 步")
        #expect(DeskPlan(done: 1, total: 3).count == StepCount(done: 1, at: 2, total: 3) && DeskPlan(done: 3, total: 3).count.short == "3/3", "only numbers came")
        #expect(["completed", "now", "skipped", "failed", "pending", "blocked"].map { stepWord($0) } == ["做完了", "正在做", "跳过了", "没做成", "还没做", "还没做"])
        #expect(stepWord("in_progress", working: false) == "做到一半", "its turn is over")
    }
}
