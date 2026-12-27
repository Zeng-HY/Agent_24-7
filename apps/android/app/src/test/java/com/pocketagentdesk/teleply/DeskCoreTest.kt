package com.pocketagentdesk.teleply

import java.io.File
import java.util.Calendar
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** A recorded stream of the service itself (tests/test_desk_phone_wire.py writes it), so these tests read what a phone really gets. */
internal object DeskSample {
    private val all by lazy { JSONObject(File("../../desk-sample.json").readText(Charsets.UTF_8)) }
    val frames get() = all.rows("frames") { DeskFrame(it.string("event"), it.getJSONObject("data")) }
    fun reply(name: String) = all.getJSONObject("replies").getJSONObject(name).let { DeskReply(it.getInt("status"), it.getJSONObject("data")) }
}

class DeskCoreTest {
    private fun frame(name: String, text: String) = DeskFrame(name, JSONObject(text))
    private fun rec(key: String, v: Int, more: String = "") = """{"key":"$key","app":"${key.substringBefore(':')}","id":"${key.substringAfter(':')}","v":$v,"turn":"t","state":"running","started":1000,"cards":[],"set":{},"want":{},"queue":[],"seen":true$more}"""
    private fun row(id: String, rank: Int, vararg keys: String) = """{"id":"$id","kind":"object","name":"$id","pinned":false,"rank":$rank,"at":5,"count":${keys.size},"items":[${keys.joinToString(",") { """{"key":"$it","app":"${it.substringBefore(':')}","title":"$it","matter":"","at":5,"line":"老话"}""" }}]}"""
    private val card = DeskCard("p1", "codex:a:q1", "codex", questions = listOf(DeskQuestion("q", text = "先改还是先留？", options = listOf(DeskOption("1", "先改"), DeskOption("2", "先留")))), since = 1000)

    @Test fun aWholeRecordedAfternoonIsRead() {
        var book = DeskBook(); val states = mutableListOf<String>(); var most = 0
        for (f in DeskSample.frames) {
            book = book.take(f, own = f.data.getLong("now") - 5000)
            assertEquals(5000, book.offset)
            val r = book.live["codex:c1"]
            if (r != null && states.lastOrNull() != r.state) states += r.state
            most = maxOf(most, r?.plan?.done ?: 0)
        }
        assertEquals(listOf("running", "done"), states)
        assertEquals("the plan was followed step by step", 1, most)
        val done = book.live.getValue("codex:c1")
        assertEquals("旧表删掉了，备份在桌面上。", done.latest); assertEquals("支付模块", done.thing); assertEquals("删旧订单表", done.matter)
        assertEquals("low", done.pick("effort")?.value); assertTrue(done.started in 1..done.ended)
        assertEquals("stopped", book.live.getValue("claude:c3").state)
        assertEquals(3, book.list().size); assertFalse(book.more)
        assertEquals(setOf("obj:支付模块", "obj:登录页", "one:deepseek:c4"), book.list().map { it.id }.toSet())
    }
    @Test fun aQuestionAndWordsThatWaitAreReadWithEverythingAnAnswerNeeds() {
        val records = DeskSample.frames.flatMap { f -> (f.data.rows("live") { it } + f.data.rows("put") { it }).mapNotNull(::parseDeskRecord) }
        val asked = records.first { it.key == "claude:c3" && it.cards.isNotEmpty() }.cards.single()
        assertEquals("claude:c3:q-1", asked.qid); assertTrue(asked.id.startsWith("p_")); assertTrue(asked.since > 0)
        assertEquals("here", asked.textWhere)
        assertEquals(listOf("先改脚本再删", "先留着"), asked.questions.single().options.map { it.label }); assertTrue(asked.questions.single().freeText)
        val waiting = records.first { it.queue.isNotEmpty() }.queue.single()
        assertEquals("顺便把旧表的备份也留一份", waiting.text); assertEquals("after", waiting.moment); assertEquals(setOf("now", "drop"), waiting.can)
    }
    @Test fun choicesAreRead() {
        val c = parseDeskChoices(DeskSample.reply("choices").data)
        assertEquals("codex", c.app); assertTrue(c.models.size >= 2); assertEquals(listOf("low", "medium", "high"), c.models[0].efforts.map { it.value })
        assertTrue(c.permissions.isNotEmpty()); assertTrue(c.whenIs.isNotEmpty())
    }
    @Test fun anotherModelKeepsWhatItAlsoHas() {
        val high = DeskValue("high", "高"); val low = DeskValue("low", "低"); val c = DeskChoices("codex")
        assertEquals("high", c.whole(DeskModel("m", "M", efforts = listOf(low, high), effort = "low"), "high", null).getValue("effort").value)
        assertEquals("its own when it lacks that one", "low", c.whole(DeskModel("m", "M", efforts = listOf(DeskValue("x", "极高"), low), effort = "low"), "high", null).getValue("effort").value)
        assertNull("no effort at all", c.whole(DeskModel("m", "M"), "high", null)["effort"])
        assertEquals("a speed it lacks goes back to the ordinary one", PlainSpeed, c.whole(DeskModel("m", "M"), null, "fast").getValue("speed").value)
        assertNull(c.whole(DeskModel("m", "M", speeds = listOf(DeskValue(PlainSpeed, "标准"), DeskValue("fast", "Fast"))), null, "fast")["speed"])
    }
    @Test fun onlyNewerRecordsAreTakenAndASnapshotReplacesAll() {
        var b = DeskBook().take(frame("snapshot", """{"run":"r1","seq":5,"now":100,"live":[${rec("codex:a", 4)},${rec("codex:b", 2)}],"rows":[${row("x", 2, "codex:a")}],"order":["x"],"more":true}"""), 0)
        assertEquals(setOf("codex:a", "codex:b"), b.live.keys); assertTrue(b.more)
        val before = b.live["codex:a"]
        b = b.take(frame("change", """{"seq":6,"now":101,"put":[${rec("codex:a", 3, ""","step":"旧的"""")}]}"""), 0)
        assertSame("an older one changes nothing", before, b.live["codex:a"])
        b = b.take(frame("change", """{"seq":7,"now":102,"put":[${rec("codex:a", 9, ""","step":"新的"""")}],"gone":["codex:b"],"rows":[${row("y", 0, "codex:c")}],"order":["y","x"],"more":false}"""), 0)
        assertEquals("新的", b.live["codex:a"]!!.step); assertNull(b.live["codex:b"]); assertEquals(listOf("y", "x"), b.list().map { it.id }); assertFalse(b.more)
        assertSame("a change that is behind the snapshot", b, b.take(frame("change", """{"seq":3,"now":1,"gone":["codex:a"]}"""), 0))
        b = b.take(frame("change", """{"seq":8,"now":103,"rows_gone":["y"],"order":["x"]}"""), 0)
        assertEquals(listOf("x"), b.list().map { it.id })
        b = b.take(frame("snapshot", """{"run":"r2","seq":1,"now":100,"live":[${rec("codex:d", 1)}],"rows":[],"order":[],"more":false}"""), 0)
        assertEquals("another run of the service starts anew", setOf("codex:d"), b.live.keys); assertTrue(b.list().isEmpty())
    }
    @Test fun afterARestartTheOpenConversationKeepsItsButtonsUntilItIsReadAgain() {
        val quiet = rec("codex:a", 8, ""","state":"done"""").replaceFirst("\"state\":\"running\",", "")
        val first = DeskBook().take(frame("snapshot", """{"run":"r1","seq":5,"now":1,"live":[$quiet,${rec("codex:b", 9)}]}"""), 0)
        val next = first.take(frame("snapshot", """{"run":"r2","seq":1,"now":1,"live":[]}"""), 0, open = "codex:a")
        assertEquals(setOf("codex:a"), next.live.keys)
        assertEquals("the first reading of the new run counts", "新", next.take(frame("change", """{"seq":2,"now":1,"put":[${rec("codex:a", 1, ""","step":"新"""")}]}"""), 0).live["codex:a"]!!.step)
        assertTrue("something that ran is not kept: nobody knows", first.take(frame("snapshot", """{"run":"r2","seq":1,"now":1,"live":[]}"""), 0, open = "codex:b").live.isEmpty())
    }
    @Test fun brokenPiecesAreLeftOut() {
        val b = DeskBook().take(frame("snapshot", """{"run":"r","seq":1,"now":1,"live":[null,{"key":"no-app"},${rec("codex:a", 1)}],"rows":[{"id":"empty","items":[]},null],"order":["empty","nowhere"],"more":false}"""), 0)
        assertEquals(setOf("codex:a"), b.live.keys); assertTrue(b.list().isEmpty())
    }
    @Test fun whatWasTappedShowsAtOnceAndGoesWhenTheRecordSaysIt() {
        val rec = DeskRecord("codex:a", "codex", "a", v = 3, state = "waiting", cards = listOf(card), set = mapOf("model" to DeskPick("m1", "甲")), started = 1)
        assertSame("nothing tapped: the very same object", rec, DeskClicks().over(rec))
        val sending = DeskClicks(sending = mapOf(card.qid to "2")).over(rec)
        assertEquals("2", sending.cards.single().sending); assertEquals("waiting", sending.state)
        val answered = DeskClicks(answered = mapOf(card.qid to 1)).over(rec)
        assertEquals("running", answered.state); assertTrue(answered.cards.isEmpty()); assertEquals("收到了，正在做", DeskWords.line(answered))
        assertTrue("asked again: it is there again", DeskClicks(answered = mapOf(card.qid to 1)).follow(rec.copy(cards = listOf(card.copy(again = true)))).answered.isEmpty())
        val picked = DeskClicks(picked = mapOf("codex:a" to mapOf("model" to DeskClicks.Picked("m2", "乙", 1))))
        assertEquals("乙", picked.over(rec).pick("model")?.label)
        assertTrue(picked.follow(rec.copy(want = mapOf("model" to DeskPick("m2", "乙", "step")))).picked.isEmpty())
        assertFalse(picked.follow(rec).picked.isEmpty())
        val halted = DeskClicks(halted = mapOf("codex:a" to 1))
        assertTrue(halted.over(rec).stopping); assertTrue(halted.follow(rec.copy(state = "stopped")).halted.isEmpty())
        val over = rec.copy(state = "done", cards = emptyList(), seen = false)
        assertEquals(DeskWords.New, DeskWords.kind(DeskClicks().over(over))); assertEquals("", DeskWords.kind(DeskClicks().over(over, open = "codex:a")))
        assertEquals("", DeskWords.kind(DeskClicks(seen = setOf("codex:a")).over(over)))
    }
    @Test fun aQuestionThatWasLeftOverSaysThatTheWorkIsDone() {
        val left = parseDeskCard(JSONObject("""{"id":"p","qid":"codex:a:q","kind":"question","body":"红的还是蓝的？","skip":"不用回答了","questions":[{"id":"q","text":"红的还是蓝的？","options":[{"key":"1","label":"红的"}]}]}"""))
        val rec = DeskRecord("codex:a", "codex", "a", state = "waiting", ended = 5, latest = "先按红的做好了", cards = listOf(left))
        assertEquals("不用回答了", left.skip); assertEquals("做完了，问你：红的还是蓝的？", DeskWords.line(rec))
        assertTrue(rec.active); assertTrue(rec.rests); assertFalse("nothing runs that could take words in", rec.works); assertTrue("asked in the middle of a turn", rec.copy(ended = 0).works)
        val answered = DeskClicks(answered = mapOf(left.qid to 1)).over(rec); assertEquals("nothing goes on by itself", "done", answered.state); assertEquals("先按红的做好了", DeskWords.line(answered))
    }
    @Test fun theWordsAreThoseOfTheComputer() {
        val at = Calendar.getInstance().apply { set(2026, Calendar.DECEMBER, 23, 16, 5, 0); set(Calendar.MILLISECOND, 0) }.timeInMillis
        val run = DeskRecord("codex:a", "codex", "a", state = "running", started = at - 6 * 60_000)
        assertEquals("收到了，正在做", DeskWords.line(run)); assertEquals("6 分钟", DeskWords.time(run, null, at))
        assertEquals("在改文件", DeskWords.line(run.copy(step = "在改文件"))); assertEquals("正在停下", DeskWords.line(run.copy(step = "在改文件", stopping = true)))
        assertEquals("2/3", DeskWords.time(run.copy(plan = DeskPlan(1, 3)), null, at)); assertEquals("3/3", DeskWords.time(run.copy(plan = DeskPlan(3, 3)), null, at))
        val wait = run.copy(state = "waiting", cards = listOf(card.copy(since = at - 8 * 60_000)))
        assertEquals("先改还是先留？", DeskWords.line(wait)); assertEquals("等了 8 分钟", DeskWords.time(wait, null, at)); assertEquals("刚刚", DeskWords.time(wait.copy(cards = listOf(card.copy(since = at))), null, at))
        assertEquals("在等你回答", DeskWords.line(run.copy(state = "waiting")))
        val done = run.copy(state = "done", latest = "做好了。", ended = at - 3_600_000)
        assertEquals("做好了。", DeskWords.line(done)); assertEquals("15:05", DeskWords.time(done, null, at))
        assertEquals("没做成：网断了", DeskWords.line(done.copy(state = "failed", latest = "网断了"))); assertEquals("没做成", DeskWords.line(done.copy(state = "failed", latest = "")))
        assertEquals("停下了", DeskWords.line(done.copy(state = "stopped", latest = "")))
        val item = DeskItem("codex:a", "codex", at = at - 86_400_000, line = "老话")
        assertEquals("老话", DeskWords.line(null, item)); assertEquals("昨天", DeskWords.time(null, item, at)); assertEquals("12-20", DeskWords.clock(at - 3 * 86_400_000L, at)); assertEquals("", DeskWords.clock(0, at))
        assertEquals("Codex 想运行命令：git push", DeskWords.question(DeskCard("p", "q", kind = "approval", title = "Codex 想运行命令", detail = "git\n push")))
        assertEquals("", DeskWords.span(59_000)); assertEquals("3 小时", DeskWords.span(200 * 60_000L)); assertEquals("2 天", DeskWords.span(50 * 3_600_000L))
        assertEquals("Astra · 高 · Fast", DeskWords.model(run.copy(set = mapOf("model" to DeskPick("a", "Astra"), "effort" to DeskPick("h", "高"), "speed" to DeskPick("fast", "Fast")))))
        assertEquals("Astra", DeskWords.model(run.copy(set = mapOf("model" to DeskPick("a", "Astra"), "speed" to DeskPick(PlainSpeed, "标准")))))
    }
    @Test fun oneTapAnswersOnlyWhatOneTapCanAnswer() {
        assertEquals(listOf("先改", "先留"), DeskWords.quick(card)!!.map { it.label })
        val q = card.questions.single()
        assertNull(DeskWords.quick(card.copy(answerable = false))); assertNull(DeskWords.quick(card.copy(questions = listOf(q, q.copy(id = "q2")))))
        assertNull(DeskWords.quick(card.copy(questions = listOf(q.copy(multi = true))))); assertNull(DeskWords.quick(card.copy(questions = listOf(q.copy(secret = true)))))
        assertNull(DeskWords.quick(card.copy(nav = listOf(DeskOption("nav:next", "下一题"))))); assertNull(DeskWords.quick(card.copy(questions = listOf(q.copy(options = emptyList())))))
    }
    @Test fun aRowSaysWhatIsMostUrgentAndNamesTwoMore() {
        val b = DeskBook().take(frame("snapshot", """{"run":"r","seq":1,"now":1,"live":[${rec("codex:b", 1)},${rec("codex:c", 1).replace("running", "waiting")},${rec("codex:d", 1)},${rec("codex:e", 1)}],"rows":[${row("x", 0, "codex:a", "codex:b", "codex:c", "codex:d", "codex:e")},${row("one:codex:z", 2, "codex:z")}],"order":["x","one:codex:z"],"more":false}"""), 0)
        val look = DeskWords.look(b.list()[0]) { b.live[it] }
        assertEquals("codex:c", look.top.key); assertEquals(listOf("codex:b", "codex:d"), look.rest.map { it.first.key })
        val quiet = DeskWords.look(b.list()[1]) { b.live[it] }
        assertEquals("codex:z", quiet.top.key); assertTrue(quiet.rest.isEmpty()); assertEquals("codex:z", b.list()[1].place); assertEquals("x", b.list()[0].place)
    }
    @Test fun stepsAreCountedAsTheyAre() {
        val c = stepCount(listOf("done", "skipped", "failed", "now", "todo"))
        assertEquals(StepCount(1, 1, 1, 4, 5), c); assertEquals("4/5", c.short); assertEquals("做完 1 步，跳过 1 步，没做成 1 步，正在做第 4 步", c.words(true))
        assertEquals("once it is over nothing is said to be going on", "做完 1 步，跳过 1 步，没做成 1 步", c.words(false))
        assertEquals("the conversation's own card has other words for the same", c, stepCount(listOf("completed", "skipped", "failed", "in_progress", "pending")))
        assertEquals("between two steps: the next one", "3/4", stepCount(listOf("done", "done", "todo", "todo")).short)
        val all = stepCount(listOf("done", "done")); assertEquals("2/2", all.short); assertEquals("2 步都做完了", all.words(true)); assertEquals("2 步都做完了", all.words(false))
        assertEquals("nothing left to do, though not all of it was done", "做完 1 步，没做成 1 步", stepCount(listOf("done", "failed")).words(true))
        assertEquals("还没开始", stepCount(listOf("todo", "todo")).words(false)); assertEquals("一步都没做完", stepCount(listOf("now", "todo")).words(false)); assertEquals("正在做第 1 步", stepCount(listOf("todo", "todo")).words(true))
        assertEquals("only numbers came", StepCount(1, 0, 0, 2, 3), DeskPlan(1, 3).count); assertEquals("3/3", DeskPlan(3, 3).count.short)
        assertEquals("a word nobody knows is a step to do", "todo", stepState("blocked")); assertEquals(listOf("做完了", "正在做", "跳过了", "没做成", "还没做"), listOf("completed", "now", "skipped", "failed", "pending").map(::stepWord))
    }
    @Test fun theBarSaysWhichStepAndHowLong() {
        val at = 100_000_000L; val steps = listOf("done", "now", "todo", "todo").map { DeskStep("一步", it) }
        val run = DeskRecord("codex:a", "codex", "a", state = "running", started = at - 15 * 60_000, step = "正在改 orders.py", plan = DeskPlan(1, 4, steps))
        assertEquals("正在改 orders.py" to "2/4 · 15 分钟", DeskWords.pill(run, "Codex", false, at)); assertEquals("做完 1 步，正在做第 2 步" to "共 4 步 · 15 分钟", DeskWords.pill(run, "Codex", true, at))
        assertEquals("the first minute", "正在改 orders.py" to "2/4", DeskWords.pill(run.copy(started = at - 20_000), "Codex", false, at))
        assertEquals("no plan", "Codex 在做" to "15 分钟", DeskWords.pill(run.copy(plan = null, step = ""), "Codex", false, at))
        val asks = run.copy(state = "waiting"); assertEquals("Codex 在等你回答" to "2/4 · 15 分钟", DeskWords.pill(asks, "Codex", false, at)); assertEquals("做完 1 步" to "共 4 步 · 15 分钟", DeskWords.pill(asks, "Codex", true, at))
        assertEquals("正在停下" to "", DeskWords.pill(run.copy(stopping = true), "Codex", true, at))
    }
}
