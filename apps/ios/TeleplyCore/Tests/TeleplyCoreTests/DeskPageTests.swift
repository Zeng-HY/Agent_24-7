import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

/// What the pages draw from the computer's records (DeskPage.swift): lines, cards, the words over the input.
struct DeskPageTests {
    private func book(_ rows: String..., more: Bool = false, order: [String]) throws -> DeskBook {
        let order = order.map { #""\#($0)""# }.joined(separator: ",")
        return DeskBook().take(try DeskTests.frame("snapshot", #"{"run":"r","seq":1,"now":10,"live":[],"rows":[\#(rows.joined(separator: ","))],"order":[\#(order)],"more":\#(more)}"#), own: 0)
    }

    private func item(_ key: String, at: Int64 = 5) -> DeskItem { DeskItem(key: key, title: key, at: at, line: "老话") }

    private func ids(_ book: DeskBook, open: [String: [DeskItem]] = [:], hidden: Set<String> = [], old: [String: Chat] = [:],
                     groups: [LayoutGroup] = [], expanded: Set<String> = []) -> [String] {
        deskLines(book, open: open, hidden: hidden, old: old, groups: groups, expanded: expanded, moreKids: [:]).map(\.id)
    }

    // MARK: The list

    @Test func theListIsDrawnLineByLineInTheOrderOfTheComputer() throws {
        let book = try book(DeskTests.row("obj:支付", 0, "codex:a", "codex:b"), DeskTests.row("one:claude:c", 1, "claude:c"), DeskTests.row("one:codex:d", 2, "codex:d"),
                            order: ["obj:支付", "one:claude:c", "one:codex:d"])
        #expect(ids(book) == ["desk:obj:支付", "desk-line:1", "desk:claude:c", "desk-line:2", "desk:codex:d", "desk-new-group"])
        let open = ["obj:支付": [item("codex:b", at: 9), item("codex:a", at: 5), item("codex:old", at: 1)]]
        #expect(ids(book, open: open).prefix(4) == ["desk:obj:支付", "desk-in:obj:支付:codex:a", "desk-in:obj:支付:codex:b", "desk-in:obj:支付:codex:old"], "among equals the computer's order")
        #expect(ids(book, open: open, hidden: ["codex:a", "claude:c"]) == ["desk:codex:b", "desk-line:2", "desk:codex:d", "desk-new-group"], "one is left of the thing: a plain row again")
        guard case .row(let row, let isOpen)? = deskLines(book, open: open, hidden: [], old: [:], groups: [], expanded: [], moreKids: [:]).first?.kind else { return #expect(Bool(false)) }
        #expect(isOpen && row.name == "obj:支付")
    }

    @Test func childrenGroupsAndTheEndHaveLinesOfTheirOwn() throws {
        var parent = Chat(id: "a", title: "父")
        parent.app = "codex"
        parent.childCount = 1
        var child = Chat(id: "k", title: "子")
        child.app = "codex"
        child.kind = "subagent"
        parent.children = [child]
        let one = try book(DeskTests.row("one:codex:a", 2, "codex:a"), DeskTests.row("grp:g1", 2, "codex:b", "codex:c"), more: true, order: ["one:codex:a", "grp:g1"])
        let groups = [LayoutGroup(id: "g1", name: "有东西", items: ["codex:b"]), LayoutGroup(id: "g2", name: "空的", items: []), LayoutGroup(id: "g3", name: "以前的", items: ["codex:x"])]
        #expect(ids(one, old: ["codex:a": parent], groups: groups) == ["desk:codex:a", "fold:codex:a", "desk:grp:g1", "desk-more", "desk-empty:g2", "desk-new-group"])
        #expect(ids(one, old: ["codex:a": parent], expanded: ["codex:a"]).contains("child:codex:a/codex:k"))
        let bare = try book(order: [])
        #expect(ids(bare) == ["desk-none", "desk-new-group"])
    }

    @Test func aConversationOfTheListIsTheOneTheAppKnows() {
        var old = Chat(id: "a", title: "老名字")
        old.app = "codex"
        old.kind = "fork"
        old.parent = "p"
        old.folder = "老文件夹"
        var rec = DeskRecord(key: "codex:a", state: "waiting")
        rec.title = "新名字"
        let chat = item("codex:a", at: 9).asChat(rec, old: old)
        #expect(chat.id == "a" && chat.app == "codex" && chat.title == "新名字" && chat.status == "waiting" && chat.updated == 9)
        #expect(chat.kind == "fork" && chat.parent == "p" && chat.folder == "老文件夹")
        #expect(DeskItem(key: "codex:b").asChat(nil).title == "未命名对话" && item("codex:b").asChat(nil).status == "idle")
        rec.matter = "删表"
        rec.cards = []
        #expect(DeskWords.parts(rec, item("codex:a")).matter == "删表" && DeskWords.parts(nil, item("codex:a"), name: "名字").matter == "名字")
        #expect(DeskWords.parts(nil, item("codex:a")) == ("", "老话"))
    }

    // MARK: The conversation

    @Test func theOldStateKeepsOnlyWhatTheRecordDoesNotSay() throws {
        let raw = try JSONValue.parse(Data(#"{"images":[{"id":"i"}],"plan":{"id":"p","text":"计划"},"prompt":{"title":"问"},"actions":[1],"questions":[{"id":"1","status":"pending"},{"id":"2","status":"answered","editable":true},{"id":"3","status":"answered","kind":"approval"}]}"#.utf8))
        let kept = besideDesk(raw, app: "codex")
        #expect(kept["questions"].array.map { $0["id"].string() } == ["2"] && kept["images"].array.count == 1)
        #expect(!kept["plan"].isObject && !kept["prompt"].isObject && kept["actions"].array.isEmpty)
        #expect(besideDesk(raw, app: "claude")["questions"].array.isEmpty)
    }

    @Test func thePlanOfTheTurnAndAPlanAlreadySaid() {
        let messages = [Message(id: "u1", role: "user", text: "一"), Message(id: "p1", role: "plan", text: ""), Message(id: "u2", role: "user", text: "二")]
        #expect(planOfTurn(messages) == nil, "that one belongs to the turn before")
        #expect(planOfTurn(messages + [Message(id: "p2", role: "plan", text: ""), Message(id: "a", role: "assistant", text: "做着")]) == "p2")
        #expect(planOfTurn([]) == nil)
        let plan = "先把旧表的用处找全，再改掉三处报表，跑一遍全部测试，最后备份以后删表。"
        #expect(saidAlready(plan, [Message(id: "a", role: "assistant", text: "计划是这样：\n\n先把旧表的用处找全，再改掉三处报表，\n跑一遍全部测试，最后备份以后删表。")]) == false, "another line break is another text only where words join")
        #expect(saidAlready(plan, [Message(id: "a", role: "assistant", text: "计划：" + plan)]) && !saidAlready("短", [Message(id: "a", role: "assistant", text: "短")]))
    }

    @MainActor @Test func whatTheComputerKeepsIsNoFailureAndNotShownTwice() {
        let key = ChatKey(scope: "s", device: "d", app: "codex", chat: "a")
        var sent = Submission(request: "r1", key: key, text: "再查一遍", action: "send", turn: "", body: "{}", label: "未接收", created: 1_000)
        var rec = DeskRecord(key: "codex:a", state: "running")
        #expect(!keptThere(sent, nil, now: 1_000) && !keptThere(sent, rec, now: 1_000))
        rec.queue = [DeskQueued(id: "q", rid: "r1", text: "再查一遍", moment: "held")]
        #expect(keptThere(sent, rec, now: 99_000) && besideQueue([sent], rec).isEmpty && besideQueue([sent], nil).count == 1)
        rec.queue = []
        sent.body = #"{"_send_code":"stopped_unread"}"#
        #expect(sent.body.contains(SendNote.sendCode), "the name this test writes is the app's")
        #expect(keptThere(sent, rec, now: 5_000) && !keptThere(sent, rec, now: 12_000), "after ten seconds it is what it looks like")
    }

    // MARK: Cards

    private func two() -> DeskCard {
        var several = DeskQuestion(id: "b", text: "给谁看？", options: [DeskOption("1", "老板"), DeskOption("2", "财务", selected: true), DeskOption("3", "我自己")])
        several.multi = true
        var own = DeskQuestion(id: "a", text: "什么时候发？", options: [DeskOption("1", "今天"), DeskOption("2", "明天")])
        own.freeText = true
        var card = DeskCard(id: "p", qid: "q", questions: [own, several])
        card.textWhere = "here"
        card.body = "两件事要定"
        return card
    }

    @Test func aCardWithSeveralQuestionsIsAnsweredTogether() {
        let card = two(), first = card.questions[0], second = card.questions[1]
        var half = DeskHalf(card)
        #expect(half.has(second, second.options[1]) && !half.done(first), "what is chosen on the computer is chosen here")
        half.tap(first, first.options[0])
        half.write(first, "")
        #expect(half.has(first, first.options[0]), "a text box that says nothing new takes nothing away")
        half.write(first, "周五发")
        #expect(!half.has(first, first.options[0]) && half.done(first), "one answer or one's own words")
        half.tap(second, second.options[2])
        half.tap(second, second.options[1])
        half.tap(second, second.options[0])
        half.write(second, " 还有法务 ")
        #expect(half.say(card) == DeskSay(answers: ["a": DeskSay.Said(text: "周五发"), "b": DeskSay.Said(keys: ["1", "3"], text: "还有法务")]))
        half.tap(first, first.options[1])
        #expect(half.text(first).isEmpty && half.say(card).answers?["a"] == DeskSay.Said(keys: ["2"]))
        let face = DeskFace(card, more: 0, half: half)
        #expect(face.many && face.gather && !face.short && face.say == "两件事要定" && face.body.isEmpty && face.box(first, card) && !face.box(second, card))
    }

    @Test func oneShortQuestionIsAnsweredWithATap() {
        var card = DeskCard(id: "p", qid: "q", questions: [DeskQuestion(id: "q", text: "红的还是蓝的？", options: [DeskOption("1", "红的"), DeskOption("2", "蓝的")])])
        card.body = "红的还是蓝的？"
        card.progress = "2/3"
        var half = DeskHalf(card), face = DeskFace(card, more: 0, half: half)
        #expect(face.short && !face.gather && face.say == "红的还是蓝的？" && face.body.isEmpty && face.note == "2/3")
        #expect(DeskFace(card, more: 2, half: half).note == "后面还有 2 个")
        card.questions[0].options[0].description = "像现在这样"
        #expect(!DeskFace(card, more: 0, half: half).short, "answers with an explanation stand one under the other")
        half.write(card.questions[0], "绿的")
        face = DeskFace(card, more: 0, half: half)
        #expect(face.gather && half.say(card) == DeskSay(text: "绿的"), "own words need a button to send them")
        card.answerable = false
        #expect(DeskFace(card, more: 0, half: half).questions.isEmpty)
        card.answerable = true
        card.questions[0].options = []
        card.textWhere = "vendor_app"
        #expect(!DeskFace(card, more: 0, half: DeskHalf(card)).gather, "nothing can be written here: no dead button")
    }

    @Test func anApprovalAndAPlanSayWhatItIsAboutOnce() {
        var card = DeskCard(id: "p", qid: "q", kind: "approval", questions: [DeskQuestion(id: "q", options: [DeskOption("accept", "可以"), DeskOption("decline", "不行")])])
        card.title = "想运行一条命令"
        card.body = "想运行一条命令"
        card.detail = "git push"
        let half = DeskHalf(card)
        var face = DeskFace(card, more: 0, half: half)
        #expect(face.say == "想运行一条命令" && face.body.isEmpty && face.detail == "git push" && face.short)
        card.kind = "plan_choice"
        face = DeskFace(card, more: 0, half: half, told: true)
        #expect(face.detail.isEmpty)
        card.title = ""
        card.body = ""
        #expect(DeskFace(card, more: 0, half: half).say == "在等你回答")
    }

    // MARK: Over the input

    @Test func theBarSaysTheQuestionWhileItsCardIsOutOfSight() {
        var rec = DeskRecord(key: "codex:a", state: "waiting")
        #expect(DeskWords.bar(rec, "Codex") == "Codex 在等你回答")
        rec.cards = [two()]
        rec.cards[0].kind = "question"
        rec.cards[0].title = "两件事"
        #expect(DeskWords.bar(rec, "Codex") == "两件事要定")
        rec.cards.append(DeskCard(id: "p2", qid: "q2"))
        #expect(DeskWords.bar(rec, "Codex") == "两件事要定（共 2 个）")
        rec.ended = 5
        rec.cards[0].skip = "不用回答了"
        rec.cards.removeLast()
        #expect(DeskWords.bar(rec, "Codex") == "做完了，问你：两件事要定")
    }

    @Test func theRunningTurnInOneLine() {
        var rec = DeskRecord(key: "codex:a", state: "running")
        rec.started = 1_000
        #expect(DeskWords.pill(rec, "Codex", unfolded: false, now: 1_000 + 3 * 60_000) == ("Codex 在做", "3 分钟"))
        rec.step = "正在跑测试"
        rec.plan = DeskPlan(done: 1, total: 4)
        #expect(DeskWords.pill(rec, "Codex", unfolded: false, now: 1_000 + 3 * 60_000) == ("正在跑测试", "2/4 · 3 分钟"), "which step, and how long")
        #expect(DeskWords.pill(rec, "Codex", unfolded: false, now: 21_000) == ("正在跑测试", "2/4"), "the first minute")
        #expect(DeskWords.pill(rec, "Codex", unfolded: true, now: 1_000 + 3 * 60_000) == ("做完 1 步，正在做第 2 步", "共 4 步 · 3 分钟"))
        rec.state = "waiting"
        #expect(DeskWords.pill(rec, "Codex", unfolded: false, now: 1_000 + 3 * 60_000) == ("Codex 在等你回答", "2/4 · 3 分钟"), "its card is on the screen: the question is not said here too")
        #expect(DeskWords.pill(rec, "Codex", unfolded: true, now: 1_000 + 3 * 60_000) == ("做完 1 步", "共 4 步 · 3 分钟"))
        rec.stopping = true
        #expect(DeskWords.pill(rec, "Codex", unfolded: true, now: 200_000) == ("正在停下", ""))
        #expect(DeskWords.why(DeskQueued(id: "1", text: "", moment: "step")) == "它下一步就会看到" && DeskWords.why(DeskQueued(id: "1", text: "", moment: "held")) == "停下了，这句它还没看到")
        var own = DeskQueued(id: "1", text: "", moment: "after")
        #expect(DeskWords.why(own) == "这一轮做完再给它")
        own.why = "它在等你回答，答完就给它"
        #expect(DeskWords.why(own) == own.why)
    }

    // MARK: The menus

    @Test func theMenusSayFromWhenAChoiceCounts() throws {
        let have = DeskChoices(try JSONValue.parse(Data(#"{"model":{"options":[]},"permission":{"options":[{"value":"ask","label":"重要的先问我","hint":"改文件前问"},{"value":"all","label":"都可以做","danger":true,"when":"next"},{"value":"plan","label":"只出计划","when":"now"}]},"when":{"model":"step","permission":"now"}}"#.utf8)))
        #expect(have.heading("model") == "模型（从下一步开始用）" && have.heading("permission") == "哪些事要先问我")
        #expect(have.permissions.map { have.note($0, current: false) } == ["改文件前问", "下一条起", ""] && have.note(have.permissions[1], current: true).isEmpty)
        var rec = DeskRecord(key: "codex:a")
        rec.have = ["model": DeskPick("a", "Astra 6.2"), "effort": DeskPick("high", "高")]
        #expect(deskModelWords(rec, saved: [:]) == "Astra 6.2 · 高" && deskModelWords(rec, saved: ["settings": ["effort": "persistent"]]) == "Astra 6.2 · ∞")
    }
}
