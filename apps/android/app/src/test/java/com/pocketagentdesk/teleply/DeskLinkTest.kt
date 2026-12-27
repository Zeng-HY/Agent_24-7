package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** A computer with a state centre: [push] sends a frame down the open stream, [cut] breaks it. */
internal class DeskComputer : TestApi() {
    private var line = Channel<DeskFrame>(Channel.UNLIMITED)
    var connections = 0; var again = false; var rows = 0; var closed = 0
    /** null: everything is well; else what the next connections run into. */
    var trouble: Exception? = null
    val said = mutableListOf<Pair<String, JSONObject>>()
    var reply: suspend (String, JSONObject) -> DeskReply = { _, _ -> yes() }
    override fun deskFeed(device: String, rows: Int, again: Boolean): Flow<DeskFrame> = flow {
        connections++; this@DeskComputer.again = again; this@DeskComputer.rows = rows
        trouble?.let { throw it }
        val mine = Channel<DeskFrame>(Channel.UNLIMITED).also { line = it }
        try { for (frame in mine) emit(frame) } finally { closed++ }
    }
    override suspend fun desk(device: String, route: String, query: Map<String, String?>, body: JSONObject?): DeskReply {
        said += route to (body ?: JSONObject(query)); return reply(route, body ?: JSONObject(query))
    }
    fun push(name: String, text: String) { line.trySend(DeskFrame(name, JSONObject(text))) }
    fun cut() { line.close(java.io.IOException("cut")) }
    fun bodies(route: String) = said.filter { it.first == route }.map { it.second }
    companion object {
        fun yes(more: String = "") = DeskReply(200, JSONObject("""{"ok":true$more}"""))
        fun no(status: Int, text: String, reason: String = "") = DeskReply(status, JSONObject().put("error", text).put("reason_code", reason))
        fun rec(state: String = "running", v: Int = 1, more: String = "", key: String = "codex:a") = """{"key":"$key","app":"codex","id":"a","v":$v,"turn":"t","state":"$state","started":1$more}"""
        const val Card = """{"id":"p1","qid":"codex:a:q","app":"codex","kind":"question","title":"","body":"先改吗？","questions":[{"id":"q","text":"先改吗？","options":[{"key":"1","label":"改"},{"key":"2","label":"不改"}]}],"nav":[],"answerable":true,"since":1}"""
        fun picture(vararg live: String, run: String = "r", seq: Int = 1) = """{"run":"$run","seq":$seq,"now":0,"live":[${live.joinToString(",")}],"rows":[{"id":"one:codex:a","kind":"one","name":"甲","rank":2,"at":1,"count":1,"items":[{"key":"codex:a","app":"codex","title":"甲","at":1}]}],"order":["one:codex:a"],"more":true}"""
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class DeskLinkTest {
    private val pc = "a".repeat(32)
    private fun TestScope.link() = DeskLink(backgroundScope, { testScheduler.currentTime }, { testScheduler.currentTime })
    private fun TestScope.linked(vararg live: String): Pair<DeskLink, DeskComputer> {
        val api = DeskComputer(); val link = link()
        link.bind(pc, api, true); runCurrent(); api.push("snapshot", DeskComputer.picture(*live)); runCurrent()
        assertTrue(link.state.value.on)
        return link to api
    }

    @Test fun anOlderComputerIsAskedOnceAndAgainWhenTheAppComesBack() = runTest {
        val api = DeskComputer().apply { trouble = ServiceFailure(404) }; val link = link()
        link.bind(pc, api, true); runCurrent()
        assertEquals(false, link.state.value.offered); assertFalse(link.state.value.on)
        advanceTimeBy(60_000); link.bind(pc, api, true); runCurrent(); assertEquals("no asking again and again", 1, api.connections)
        assertNull(link.state.value.record("codex:a")); link.look("codex:a"); link.askChoices("codex:a"); link.warm("codex:a"); runCurrent(); assertTrue("nothing is said to it either", api.said.isEmpty())
        link.bind(pc, api, false); advanceTimeBy(2000); api.trouble = null; link.bind(pc, api, true); runCurrent(); assertEquals("it may have been updated meanwhile", 2, api.connections)
        api.push("snapshot", DeskComputer.picture()); runCurrent(); assertTrue(link.state.value.on)
    }
    /** A notice goes when what it said is over, wherever that was; what waits, or ended and was not looked at, keeps its notice. */
    @Test fun whichNoticesAreOldNews() = runTest {
        val api = DeskComputer(); val link = link(); val past = mutableListOf<Pair<String, Set<String>>>(); link.past = { device, keys -> past += device to keys }
        fun over(v: Int, seen: Boolean, key: String) = DeskComputer.rec("done", v, ""","ended":2,"seen":$seen""", key)
        fun change(seq: Int, rec: String) { api.push("change", "{\"seq\":$seq,\"now\":0,\"put\":[$rec]}"); runCurrent() }
        link.bind(pc, api, true); runCurrent()
        api.push("snapshot", DeskComputer.picture(DeskComputer.rec("waiting", 1, ""","cards":[${DeskComputer.Card}]"""), DeskComputer.rec(key = "codex:b"), over(1, false, "codex:c"), over(1, true, "codex:d"))); runCurrent()
        assertEquals(listOf(pc to setOf("codex:b", "codex:d")), past)
        change(2, DeskComputer.rec("running", 2, ""","step":"改按钮"""", "codex:b")); assertEquals("a step is nothing new for a notice", 1, past.size)
        change(3, DeskComputer.rec("running", 2)); assertEquals("answered", setOf("codex:a", "codex:b", "codex:d"), past.last().second)
        change(4, over(2, true, "codex:c")); assertEquals("looked at on the computer", setOf("codex:a", "codex:b", "codex:c", "codex:d"), past.last().second)
        val times = past.size                  // in front again: notices may have come meanwhile, so it is said though nothing changed here
        repeat(2) { api.push("snapshot", DeskComputer.picture(DeskComputer.rec("running", 2), seq = 5)); runCurrent() }
        assertEquals(times + 2, past.size); assertEquals(setOf("codex:a"), past.last().second)
    }
    @Test fun aBrokenLineComesBackByItselfAndIsMentionedOnlyWhenItLasts() = runTest {
        val (link, api) = linked(DeskComputer.rec())
        assertFalse("nothing was on the screen the first time", api.again)
        api.trouble = java.io.IOException("no net"); api.cut(); runCurrent(); assertFalse(link.state.value.down)
        advanceTimeBy(301); assertEquals(2, api.connections); advanceTimeBy(600); assertEquals(3, api.connections); assertTrue(api.again)
        assertFalse(link.state.value.down); assertNotNull("what was known stays", link.state.value.record("codex:a"))
        advanceTimeBy(2200); assertTrue(link.state.value.down)
        api.trouble = null; advanceTimeBy(5000); api.push("snapshot", DeskComputer.picture(run = "r2")); runCurrent()
        assertFalse(link.state.value.down); assertNull(link.state.value.record("codex:a"))
        val n = api.connections; api.cut(); advanceTimeBy(301); assertEquals("after a success the pauses are short again", n + 1, api.connections)
    }
    @Test fun behindOtherAppsNothingIsAskedAndTheLastPictureStays() = runTest {
        val (link, api) = linked(DeskComputer.rec())
        link.bind(pc, api, false); link.bind(pc, api, true); advanceTimeBy(5000); assertEquals("another page of the app is no rest", 1, api.connections); assertEquals(0, api.closed)
        link.bind(pc, api, false); advanceTimeBy(1600); assertEquals(1, api.closed); assertTrue(link.state.value.on)
        advanceTimeBy(60_000); assertEquals(1, api.connections)
        link.bind(pc, api, true); runCurrent(); assertEquals(2, api.connections); assertTrue(api.again)
        link.bind(pc, api, true); runCurrent(); assertEquals("a redraw of the page is no reason", 2, api.connections)
        link.bind("b".repeat(32), api, true); assertFalse("another computer: another picture", link.state.value.on); assertNull(link.state.value.record("codex:a"))
    }
    @Test fun aSlowFirstAnswerLetsTheOldWayStepIn() = runTest {
        val api = DeskComputer(); val link = link()
        link.bind(pc, api, true); advanceTimeBy(1400); assertFalse(link.state.value.late)
        advanceTimeBy(200); assertTrue(link.state.value.late)
        api.push("snapshot", DeskComputer.picture()); runCurrent(); assertFalse(link.state.value.late); assertTrue(link.state.value.on)
    }
    @Test fun moreRowsAreAskedForOnce() = runTest {
        val (link, api) = linked()
        assertEquals(DeskLink.FirstRows, api.rows); link.show(10); runCurrent(); assertEquals(1, api.connections)
        link.show(80); link.show(80); runCurrent(); assertEquals(80, api.rows); assertEquals(2, api.connections)
    }
    @Test fun anAnswerIsGoneAtTheTapAndStaysAway() = runTest {
        val asking = DeskComputer.rec("waiting", more = ""","cards":[${DeskComputer.Card}]""")
        val (link, api) = linked(asking); val gate = CompletableDeferred<DeskReply>(); api.reply = { route, _ -> if (route == "answer") gate.await() else DeskComputer.yes() }
        val first = async { link.answer("codex:a", "codex:a:q", DeskSay("1")) }; runCurrent()
        assertEquals("1", link.state.value.record("codex:a")!!.cards.single().sending)
        assertFalse("a second tap meanwhile says nothing", link.answer("codex:a", "codex:a:q", DeskSay("2")).ok); assertEquals(1, api.bodies("answer").size)
        gate.complete(DeskComputer.yes(""","text":"已提交"""")); runCurrent(); assertEquals("已提交", first.await().text)
        val body = api.bodies("answer").single(); assertEquals("p1", body.string("pending_id")); assertEquals("codex:a:q", body.string("qid")); assertEquals("1", body.string("option_key")); assertEquals(32, body.string("request_id").length)
        assertEquals("running", link.state.value.record("codex:a")!!.state); assertTrue(link.state.value.record("codex:a")!!.cards.isEmpty())
        advanceTimeBy(7900); assertTrue("a late reading does not bring it back", link.state.value.record("codex:a")!!.cards.isEmpty())
        advanceTimeBy(200); assertEquals("still there after eight seconds: it was not taken", 1, link.state.value.record("codex:a")!!.cards.size)
    }
    @Test fun aLostAnswerKeepsItsNumberAndAChangedCardIsShown() = runTest {
        val (link, api) = linked(DeskComputer.rec("waiting", more = ""","cards":[${DeskComputer.Card}]"""))
        api.reply = { _, _ -> throw java.io.IOException("lost") }
        val lost = link.answer("codex:a", "codex:a:q", DeskSay("1")); assertFalse(lost.ok); assertEquals("没收到回执，再点一次确认", lost.text)
        assertEquals("", link.state.value.record("codex:a")!!.cards.single().sending)
        api.reply = { _, _ -> DeskReply(409, JSONObject("""{"error":"这张卡片已经变了，请看最新的再答","reason_code":"pending_changed","card":${DeskComputer.Card.replace("p1", "p2").replace("不改", "先不改")}}""")) }
        assertEquals("这张卡片已经变了，请看最新的再答", link.answer("codex:a", "codex:a:q", DeskSay("1")).text)
        assertEquals("the same answer said twice has one number", 1, api.bodies("answer").map { it.string("request_id") }.toSet().size)
        assertEquals("先不改", link.state.value.record("codex:a")!!.cards.single().questions.single().options[1].label)
        api.reply = { _, _ -> DeskComputer.no(409, "这个问题已经处理过了", "pending_gone") }
        assertEquals("这个问题已经处理过了", link.answer("codex:a", "codex:a:q", DeskSay("2")).text); assertEquals("p2", api.bodies("answer").last().string("pending_id"))
        assertTrue("answered elsewhere: gone here too", link.state.value.record("codex:a")!!.cards.isEmpty())
    }
    private fun question(v: Int) = DeskComputer.rec("waiting", v, ""","cards":[${DeskComputer.Card.replace("p1", "p$v")}]""")
    @Test fun lateAnswerCannotHideOrApproveTheNextVersion() = runTest {
        val (link, api) = linked(question(1))
        val gate = CompletableDeferred<DeskReply>()
        api.reply = { _, _ -> gate.await() }
        val old = DeskSay("1", pendingId = "p1")
        val answering = async { link.answer("codex:a", "codex:a:q", old) }
        runCurrent()
        api.push("change", """{"seq":2,"put":[${question(2)}]}"""); runCurrent()
        gate.complete(DeskComputer.yes()); answering.await()
        assertEquals("p2", link.state.value.record("codex:a")!!.cards.single().id)
        assertEquals("pending_changed", link.answer("codex:a", "codex:a:q", old).reason)
        assertEquals(1, api.bodies("answer").size)
        assertTrue(link.answer("codex:a", "codex:a:q", old.copy(pendingId = "p2")).ok)
        assertEquals(2, api.bodies("answer").map { it.string("request_id") }.distinct().size)
    }
    @Test fun aRetryAcrossReconnectKeepsTheOriginalRequest() = runTest {
        val (link, api) = linked(question(1))
        api.reply = { _, _ -> throw java.io.IOException() }
        val say = DeskSay("1")
        assertFalse(link.answer("codex:a", "codex:a:q", say).ok)
        api.cut(); runCurrent(); advanceTimeBy(3100)
        assertFalse(link.answer("codex:a", "codex:a:q", say).ok)
        assertEquals(1, api.bodies("answer").size)
        api.push("snapshot", DeskComputer.picture(question(1))); runCurrent()
        api.reply = { _, _ -> DeskComputer.yes() }
        assertTrue(link.answer("codex:a", "codex:a:q", say).ok)
        assertEquals(1, api.bodies("answer").map { it.toString() }.distinct().size)
    }
    @Test fun stoppingAndQueueTapsAreScopedToTheirOwnWork() = runTest {
        val (link, api) = linked(DeskComputer.rec())
        val gate = CompletableDeferred<DeskReply>()
        api.reply = { _, _ -> gate.await() }
        val stop = async { link.stop("codex:a", "t") }
        runCurrent(); advanceTimeBy(5000)
        assertFalse(link.stop("codex:a", "t").ok)
        val next = DeskComputer.rec(v = 2).replace("\"t\"", "\"next\"")
        api.push("change", """{"seq":2,"put":[$next]}"""); runCurrent()
        assertFalse(link.state.value.record("codex:a")!!.stopping)
        assertFalse(link.stop("codex:a", "t").ok)
        assertEquals("""{"key":"codex:a"}""", api.bodies("stop").single().toString())
        val action = async { link.queued("codex:a", "m", true) }; runCurrent()
        assertFalse(link.queued("codex:a", "m", false).ok)
        gate.complete(DeskComputer.yes()); assertTrue(action.await().ok); assertTrue(stop.await().ok)
        assertEquals(1, api.bodies("queue").size)
        assertFalse(link.state.value.record("codex:a")!!.stopping)
    }
    @Test fun repliesOfEveryKind() {
        fun body(say: DeskSay) = say.into(JSONObject()).toString()
        assertEquals("""{"option_key":"2"}""", body(DeskSay("2"))); assertEquals("""{"text":"都行"}""", body(DeskSay(text = "都行")))
        val several = JSONObject(body(DeskSay(options = listOf("1", "3"), text = "还有"))); assertEquals("""["1","3"]""", several.getJSONArray("option_keys").toString()); assertEquals("还有", several.string("text"))
        val each = JSONObject(body(DeskSay(answers = mapOf("a" to (listOf("1") to ""), "b" to (emptyList<String>() to "自己写"))))).getJSONObject("answers")
        assertEquals("""["1"]""", each.getJSONObject("a").getJSONArray("keys").toString()); assertEquals("自己写", each.getJSONObject("b").string("text"))
    }
    @Test fun aChoiceShowsAtTheTapAndIsTakenBackWithTheReason() = runTest {
        val now = DeskComputer.rec(more = ""","set":{"model":{"value":"m1","label":"甲"}}""")
        val (link, api) = linked(now); api.reply = { route, _ -> if (route == "set") DeskComputer.no(409, "这个模型现在用不了", "refused") else DeskComputer.yes() }
        val job = link.set("codex:a", mapOf("model" to DeskPick("m2", "乙"))); assertEquals("乙", link.state.value.record("codex:a")!!.pick("model")!!.label)
        runCurrent(); assertEquals("这个模型现在用不了", job.await().text); assertEquals("甲", link.state.value.record("codex:a")!!.pick("model")!!.label)
        api.reply = { _, _ -> DeskComputer.yes(""","when":"step"""") }
        val taken = link.set("codex:a", mapOf("model" to DeskPick("m2", "乙")), confirmed = true); runCurrent(); assertEquals("step", taken.await().moment); assertTrue(api.bodies("set").last().getBoolean("confirmed"))
        assertEquals("乙", link.state.value.record("codex:a")!!.pick("model")!!.label); advanceTimeBy(1600)
        assertEquals("the record never said so: the computer is right", "甲", link.state.value.record("codex:a")!!.pick("model")!!.label)
    }
    @Test fun ofQuickTapsTheLastCountsAndAMessageWaitsForThem() = runTest {
        val (link, api) = linked(DeskComputer.rec()); val gate = CompletableDeferred<Unit>()
        api.reply = { _, body -> if (body.string("effort") == "low") gate.await(); DeskComputer.yes() }
        for (v in listOf("low", "medium", "high")) link.set("codex:a", mapOf("effort" to DeskPick(v, v)))
        runCurrent(); assertEquals("high", link.state.value.record("codex:a")!!.pick("effort")!!.value)
        val message = async { link.settled("codex:a"); "sent" }; runCurrent(); assertFalse(message.isCompleted)
        gate.complete(Unit); runCurrent(); assertTrue(message.isCompleted)
        assertEquals("the one in the middle never goes out", listOf("low", "high"), api.bodies("set").map { it.string("effort") })
        assertEquals("high", link.state.value.record("codex:a")!!.pick("effort")!!.value)
    }
    @Test fun stoppingShowsAtTheTap() = runTest {
        val (link, api) = linked(DeskComputer.rec()); api.reply = { route, _ -> if (route == "stop") DeskComputer.no(409, "它没有停下来") else DeskComputer.yes() }
        val stop = async { link.stop("codex:a") }
        runCurrent(); assertEquals("它没有停下来", stop.await().text); assertFalse(link.state.value.record("codex:a")!!.stopping)
        api.reply = { _, _ -> DeskComputer.yes(""","how":"now"""") }
        assertTrue(link.stop("codex:a").ok); assertTrue(link.state.value.record("codex:a")!!.stopping)
        api.push("change", """{"seq":2,"now":0,"put":[${DeskComputer.rec("stopped", 2, ""","ended":2""")}]}"""); runCurrent()
        assertFalse(link.state.value.record("codex:a")!!.stopping); assertEquals("停下了", DeskWords.line(link.state.value.record("codex:a")))
    }
    @Test fun wordsThatWaitAreGivenOrTakenBack() = runTest {
        val (link, api) = linked(DeskComputer.rec()); api.reply = { _, _ -> DeskComputer.yes(""","rid":"r7"""") }
        assertEquals("r7", link.queued("codex:a", "m1", true).rid); link.queued("codex:a", "m1", false)
        assertEquals(listOf("now", "drop"), api.bodies("queue").map { it.string("do") })
        api.reply = { _, _ -> throw java.io.IOException() }; assertEquals("和电脑断开了", link.queued("codex:a", "m1", true).text)
    }
    @Test fun whatEndsBeforeOnesEyesIsSeenAndTheComputerLearnsIt() = runTest {
        val (link, api) = linked(DeskComputer.rec()); link.look("codex:a"); runCurrent()
        assertEquals("codex:a", api.bodies("look").single().string("key")); assertEquals("codex:a", api.bodies("choices").single().string("key"))
        api.reply = { route, _ -> if (route == "seen") throw java.io.IOException() else DeskComputer.yes() }
        api.push("change", """{"seq":2,"now":0,"put":[${DeskComputer.rec("done", 2, ""","ended":2,"seen":false""")}]}"""); runCurrent()
        assertEquals("", DeskWords.kind(link.state.value.record("codex:a"))); assertEquals(1, api.bodies("seen").size)
        link.look(""); runCurrent(); assertEquals("also after one has gone on", "", DeskWords.kind(link.state.value.record("codex:a")))
        api.reply = { _, _ -> DeskComputer.yes() }; api.cut(); advanceTimeBy(400)
        api.push("snapshot", DeskComputer.picture(DeskComputer.rec("done", 2, ""","ended":2,"seen":false"""), seq = 2)); runCurrent()
        assertEquals("said again until it is known", 2, api.bodies("seen").size)
        api.cut(); advanceTimeBy(400); api.push("snapshot", DeskComputer.picture(DeskComputer.rec("done", 3, ""","ended":2"""), seq = 3)); runCurrent(); assertEquals(2, api.bodies("seen").size)
    }
    @Test fun choicesComeFromMemoryAndAreAskedForAgain() = runTest {
        val (link, api) = linked(DeskComputer.rec(), DeskComputer.rec(key = "codex:b")); api.reply = { route, _ -> if (route == "choices") DeskSample.reply("choices") else DeskComputer.yes() }
        assertNull(link.state.value.choices("codex:a")); link.askChoices("codex:a"); link.askChoices("codex:a"); runCurrent(); assertEquals(1, api.bodies("choices").size)
        assertEquals("codex", link.state.value.choices("codex:a")!!.app); assertNotNull("another one of the same assistant", link.state.value.choices("codex:b"))
        advanceTimeBy(5001); link.askChoices("codex:a"); runCurrent(); assertEquals(2, api.bodies("choices").size)
        link.warm("codex:a"); link.warm("codex:a"); runCurrent(); assertEquals(1, api.bodies("warm").size)
    }
    @Test fun rowsArePinnedNamedAndUnfolded() = runTest {
        val (link, api) = linked()
        assertTrue(link.pin("one:codex:a", true).ok); assertEquals(true, api.bodies("pin").single().getBoolean("on"))
        api.reply = { _, _ -> DeskComputer.no(400, "名字不能空着") }; assertEquals("名字不能空着", link.name("one:codex:a", "").text)
        api.reply = { _, q -> DeskReply(200, JSONObject("""{"id":"${q.string("id")}","name":"甲","items":[{"key":"codex:a","app":"codex","title":"甲"},{"key":"claude:b","app":"claude","title":"乙"}],"count":2}""")) }
        assertEquals(listOf("codex:a", "claude:b"), link.thing("one:codex:a")!!.map { it.key }); assertEquals("b", link.thing("x")!![1].id)
        api.reply = { _, _ -> DeskReply(404) }; assertNull(link.thing("x"))
    }
}
