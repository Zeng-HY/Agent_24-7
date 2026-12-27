package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Sending while the computer keeps its own record of the conversation (遥应二代), and the small rules of the page around it. */
@OptIn(ExperimentalCoroutinesApi::class)
class DeskChatTest {
    private val key = ChatKey("account", "a".repeat(32), "c1", "codex")
    private class Api(private val raw: String = """{"available":false}""") : TestApi() {
        val sent = mutableListOf<Pair<String, JSONObject>>()
        override suspend fun control(device: String, chat: String, fresh: Boolean) = parseControl(JSONObject(raw))
        override fun events(device: String, chat: String) = emptyFlow<LiveFrame>()
        override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
            sent += route to JSONObject(body.toString())
            return JSONObject().put("ok", true).put("request_id", body.string("request_id")).put("delivery_state", "accepted")
        }
    }
    private fun TestScope.page(api: Api, rec: DeskRecord?): ChatController = ChatController(backgroundScope, TestStore()).also {
        it.deskRecord = { k -> rec.takeIf { k == key } }; it.bind(key, api, true, false) { }; settle()
    }
    private fun TestScope.settle() = repeat(12) { runCurrent() }
    /** A turn that a message of ours began goes by that message's number on the screen; the assistant has a number of its own. */
    private val busy = DeskRecord("codex:c1", "codex", "c1", turn = "sent:r0", state = "running")

    @Test fun deskTurnBlocksIdleCommandsEvenBeforeControlCatchesUp() = runTest {
        val api = Api("""{"available":true,"running":false}""")
        val c = page(api, busy)
        assertFalse(c.runCodexCommand("/compact", key))
        assertFalse(c.runCodexCommand("/goal pause", key))
        assertFalse(c.startCodexGoal("检查审批", key))
        settle()
        assertTrue(api.sent.isEmpty())
    }

    @Test fun antigravitySummaryTracksFirstPromptAndHidesSecretText() {
        val first = DeskQuestion("1", text = "要哪种格式？")
        val card = DeskCard("v1", "antigravity:c:q", app = "antigravity", title = "有问题要问你",
            questions = listOf(first, DeskQuestion("2", text = "文件名？")))
        assertEquals(first.text, DeskWords.question(card))
        assertEquals(card.title, DeskWords.question(card.copy(body = first.text, questions = listOf(first.copy(secret = true)))))
    }

    @Test fun aMessageGoesOutWhateverIsOpenOnTheComputer() = runTest {
        val api = Api(); val c = page(api, busy)
        assertFalse("the old state would have refused", c.state.value.control.available)
        c.edit("先看测试"); settle(); c.send(); settle()
        val (route, body) = api.sent.single()
        assertEquals("send", route); assertEquals("steer", body.string("intent")); assertFalse("the screen's name for the turn means nothing to the assistant", body.has("expected_turn"))
        assertFalse("model and permission were set before, not with the message", body.has("settings"))
        assertEquals("the box is empty at once", "", c.state.value.draft)
    }
    @Test fun aLongPressKeepsItUntilTheTurnIsOver() = runTest {
        val api = Api(); val c = page(api, busy)
        c.edit("做完再写说明"); settle(); c.send(queue = true); settle()
        assertEquals("after_turn", api.sent.single().second.string("intent"))
    }
    @Test fun atRestItIsAnOrdinaryMessage() = runTest {
        val api = Api("""{"available":true,"running":true,"active_turn_id":"old"}"""); val c = page(api, busy.copy(state = "done"))
        c.edit("接着做"); settle(); c.send(); settle()
        val body = api.sent.single().second
        assertEquals("the record knows better than the old state", "auto", body.string("intent")); assertFalse(body.has("expected_turn"))
    }
    @Test fun wordsToSomethingFinishedThatStillAsksBeginANewTurn() = runTest {
        val api = Api(); val c = page(api, busy.copy(state = "waiting", ended = 9))      // a finished plan, a question it went on without
        c.edit("换成蓝的"); settle(); c.send(); settle()
        val body = api.sent.single().second; assertEquals("auto", body.string("intent")); assertFalse(body.has("expected_turn"))
    }
    @Test fun aModelChosenJustBeforeArrivesFirst() = runTest {
        val api = Api(); val c = page(api, busy); val gate = CompletableDeferred<Unit>(); c.settled = { gate.await() }
        c.edit("用新模型做"); settle(); c.send(); settle()
        assertTrue(api.sent.isEmpty()); assertEquals("提交中", c.state.value.submissions.single().label)
        gate.complete(Unit); settle(); assertEquals(1, api.sent.size)
    }
    @Test fun aConversationOneMayOnlyReadStaysThatWay() = runTest {
        val api = Api("""{"available":false,"capabilities_now":{"send_modes":[]}}"""); val c = page(api, busy)
        c.edit("说点什么"); settle(); c.send(); settle()
        assertTrue(api.sent.isEmpty()); assertEquals("说点什么", c.state.value.draft)
    }
    @Test fun withoutARecordAllIsAsBefore() = runTest {
        val api = Api(); val c = page(api, null)
        c.edit("先看测试"); settle(); c.send(); settle()
        assertTrue("not open on the computer", api.sent.isEmpty())
        val on = Api("""{"available":true,"running":true,"active_turn_id":"t","queue_available":true}"""); val d = page(on, null)
        d.edit("排着"); settle(); d.send(queue = true); settle()
        assertEquals("the word older computers know", "queue", on.sent.single().second.string("intent")); assertEquals("t", on.sent.single().second.string("expected_turn"))
    }
    @Test fun theRunningCommandCanBeEndedForWordsWrittenAnywhere() = runTest {
        val api = Api("""{"available":true,"running":true,"active_turn_id":"t7","command":{"running":true,"can_kill":true},"capabilities_now":{"kill_command":true,"send_modes":["send"]}}""")
        val c = page(api, busy)
        c.killCommand(busy.copy(key = "codex:other")); settle(); assertTrue("another conversation's", api.sent.isEmpty())
        c.killCommand(busy); settle()
        assertEquals("kill-command", api.sent.single().first); assertEquals("t7", api.sent.single().second.string("turn_id"))
    }

    // ---------------------------------------------------------------------------------------------- the page's small rules
    private fun mine(label: String = "未接收", code: String = "", age: Long = 0) = Submission("r1", "account", "a".repeat(32), app = "codex", chat = "c1", text = "话", action = "send", turn = "",
        body = JSONObject().put(SendCodeKey, code).toString(), label = label, created = 100_000 - age)
    @Test fun wordsTheComputerKeepsAreNoFailure() {
        val held = busy.copy(state = "stopped", queue = listOf(DeskQueued("codex:q1", "r1", "话", "held")))
        assertTrue(keptThere(mine(), held, 100_000)); assertFalse("a real refusal", keptThere(mine(), busy, 100_000)); assertFalse("an older computer", keptThere(mine(code = "stopped_unread"), null, 100_000))
        assertTrue("it says so before the list does", keptThere(mine(code = "stopped_unread"), busy, 100_000))
        assertFalse("it never came into the list: said after all", keptThere(mine(code = "stopped_unread", age = 11_000), busy, 100_000))
    }
    @Test fun aTurnHasOneProgressCard() {
        val page = listOf(Message("1", "user", "做"), Message("p1", "plan", "计划"), Message("2", "assistant", "好了"), Message("3", "user", "再做"), Message("p2", "plan", "计划"), Message("4", "assistant", "在做"))
        assertEquals("p2", planOfTurn(page)); assertEquals("p1", planOfTurn(page.take(3))); assertNull("the one of an earlier turn stays", planOfTurn(page.take(4)))
    }
    @Test fun aPlanIsNotToldTwice() {
        val plan = "# 计划\n\n1. 先看代码，把旧订单表的用处找全\n2. 再改\n3. 跑测试"
        assertTrue(saidAlready(plan, listOf(Message("1", "user", "做"), Message("2", "assistant", "这是计划：\n\n$plan"))))
        assertFalse(saidAlready(plan, listOf(Message("1", "user", "做")))); assertFalse("too short to tell", saidAlready("好的", listOf(Message("2", "assistant", "好的"))))
    }
    @Test fun answeredQuestionsCanStillBeChanged() {
        val raw = JSONObject("""{"questions":[{"id":"1","status":"pending"},{"id":"2","status":"answered","editable":true},{"id":"3","status":"answered","kind":"approval"}],"prompt":{}}""")
        assertEquals(listOf("2"), answeredOnly(raw).rows("questions") { it.string("id") })
    }
    @Test fun theModelButtonSaysWhatCountsNext() {
        val rec = busy.copy(set = mapOf("model" to DeskPick("a", "Astra 6.2"), "effort" to DeskPick("high", "高"), "speed" to DeskPick(PlainSpeed, "标准")))
        assertEquals("Astra 6.2 · 高", deskModelWords(rec, JSONObject()))
        assertEquals("Astra 6.2 · ∞", deskModelWords(rec, JSONObject("""{"settings":{"effort":"persistent"}}""")))
        assertEquals("a plan for the next message changes nothing here", "Astra 6.2 · 高", deskModelWords(rec, JSONObject("""{"settings":{"effort":"high","mode":"plan"}}""")))
    }
    @Test fun approvalScopeAndDraftBelongToTheDisplayedVersion() {
        val card = parseDeskCard(JSONObject("""{"id":"p1","qid":"q","kind":"approval","questions":[{"id":"decision","options":[
            {"key":"1","label":"允许一次"},{"key":"2","label":"这个对话里都允许","remembers":true},{"key":"3","label":"拒绝"}]}]}"""))
        val q = card.questions.single()
        assertTrue(q.options[1].danger)
        assertEquals(listOf(true, true, false), q.options.map { it.confirmOn(card) })
        val half = DeskHalf(card)
        half.words[q.id] = "仅本次"
        assertTrue(half.forCard(card).done(q))
        assertFalse(half.forCard(card.copy(id = "p2")).done(q))
    }
    @Test fun staleCommandConfirmationDoesNotKillAnotherTurn() = runTest {
        val api = Api("""{"available":true,"running":true,"active_turn_id":"t7","command":{"running":true,"can_kill":true},"capabilities_now":{"kill_command":true,"send_modes":["send"]}}""")
        val c = page(api, busy)
        c.killCommand(busy, "t6"); c.killCommand(busy.copy(turn = "sent:old")); settle()
        assertTrue(api.sent.isEmpty())
    }
    @Test fun severalQuestionsAreAnsweredTogether() {
        val card = DeskCard("p", "q", questions = listOf(
            DeskQuestion("a", options = listOf(DeskOption("1", "甲"), DeskOption("2", "乙"))),
            DeskQuestion("b", options = listOf(DeskOption("1", "红", selected = true), DeskOption("2", "蓝")), multi = true),
            DeskQuestion("c", freeText = true)))
        val half = DeskHalf(card)
        assertTrue("ticked on the computer already", half.done(card.questions[1])); assertFalse(half.done(card.questions[0]))
        half.keys["a"] = setOf("2"); half.keys["b"] = setOf("1", "2"); half.words["c"] = " 随便 "
        assertTrue(card.questions.all(half::done))
        assertEquals("""{"answers":{"a":{"keys":["2"],"text":""},"b":{"keys":["1","2"],"text":""},"c":{"keys":[],"text":"随便"}}}""".let { JSONObject(it).toString() }, half.say(card).into(JSONObject()).toString())
        val one = DeskCard("p", "q", questions = listOf(card.questions[1])); val some = DeskHalf(one).apply { keys["b"] = setOf("2"); words["b"] = "再加一个" }
        assertEquals(DeskSay(options = listOf("2"), text = "再加一个"), some.say(one))
        val own = DeskCard("p", "q", questions = listOf(card.questions[2])); assertEquals(DeskSay(text = "自己写的"), DeskHalf(own).apply { words["c"] = "自己写的" }.say(own))
    }
}
