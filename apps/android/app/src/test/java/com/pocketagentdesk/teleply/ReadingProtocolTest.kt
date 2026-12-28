package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ReadingProtocolTest {
    private val key = "codex:a"
    private val card = """{"kind":"approval","id":"p1","qid":"q","answerable":true,
        "questions":[{"options":[{"key":"keep","remembers":true},{"key":"once"},{"key":"deny"}]}],
        "hand":{"option_key":"once","value":"auto","label":"Auto","confirm":true}}"""
    private val approval = DeskSay(pendingId = "p1", hand = DeskHand("auto", "Auto", true, "once"), confirmed = true)
    private val receipt = """{"value":"auto","label":"Auto","when":"next","was":"read"}"""
    private fun record(v: Int = 1, permission: String = "read", more: String = "") =
        DeskComputer.rec("waiting", v, ""","cards":[$card],"set":{"permission":{"value":"$permission"}},"verified_at":123$more""")

    private fun TestScope.setup(): Pair<DeskLink, DeskComputer> {
        val api = DeskComputer()
        val link = DeskLink(backgroundScope)
        link.bind("pc", api, true)
        runCurrent()
        api.push("snapshot", DeskComputer.picture(record()))
        runCurrent()
        return link to api
    }

    @Test fun compatibleRecordsAndExplicitOfferOnly() {
        val legacy = parseDeskRecord(JSONObject(DeskComputer.rec()))!!
        assertFalse(legacy.unverified || legacy.stopUnconfirmed || legacy.supportsTurnStop)
        assertEquals(0L, legacy.verifiedAt)
        val item = parseDeskItem(JSONObject("""{"key":"a:b","created":987,"folder":"Project","model":"m","effort":"high","old_names":["x","y"]}"""))!!
        assertEquals(987L, item.created)
        assertEquals(listOf("Project", "m", "high", "x", "y"), listOf(item.folder, item.model, item.effort) + item.oldNames)
        assertTrue(parseDeskItem(JSONObject("""{"key":"a:b"}"""))!!.oldNames.isEmpty())
        assertEquals(approval.hand, parseDeskCard(JSONObject(card)).hand)
        for (bad in listOf(card.replace("true}", "\"true\"}"), card.replace("approval", "question"),
            card.replace("\"option_key\":\"once\"", "\"option_key\":\"keep\""), card.replace("once", ""))) {
            assertNull(parseDeskCard(JSONObject(bad)).hand)
        }
        assertFalse(approval.copy(hand = approval.hand!!.copy(confirm = false)).into(JSONObject()).has("confirmed"))
    }

    @Test fun requiresExactCardAndConfirmationThenOneRequestAndScopedUndo() = runTest {
        val (link, api) = setup()
        for (bad in listOf(approval.copy(confirmed = false), approval.copy(pendingId = null),
            approval.copy(hand = approval.hand!!.copy(optionKey = "keep")))) assertFalse(link.answer(key, "q", bad).ok)
        api.reply = { _, _ -> DeskComputer.yes(""","permission":$receipt""") }
        val result = link.answer(key, "q", approval)
        assertEquals("next", result.permission!!.pick.moment)
        val body = api.bodies("answer").single()
        assertEquals("once", body.getString("option_key"))
        assertEquals("auto", body.getString("permission"))
        assertTrue(body.getBoolean("confirmed"))
        assertTrue(api.bodies("set").isEmpty())
        assertEquals("auto", link.state.value.record(key)!!.pick("permission")!!.value)
        val undo = link.state.value.receipts.getValue(key)
        assertTrue(link.undo(undo).ok)
        assertFalse(link.undo(undo).ok)
        assertEquals("read", api.bodies("set").single().getString("permission"))
    }

    @Test fun lostResponseNeedsFreshRecordAndManualRetryWithSameId() = runTest {
        val (link, api) = setup()
        api.reply = { _, _ -> DeskReply(504) }
        assertEquals("offline", link.answer(key, "q", approval).reason)
        runCurrent()
        assertFalse(link.answer(key, "q", approval).ok)
        api.push("snapshot", DeskComputer.picture(record(2, more = ""","unverified":true""")))
        runCurrent()
        assertFalse(link.answer(key, "q", approval).ok)
        api.push("change", """{"seq":3,"put":[${record(3)}]}""")
        runCurrent()
        assertEquals(1, api.bodies("answer").size)
        api.reply = { _, _ -> DeskComputer.yes() }
        assertTrue(link.answer(key, "q", approval).ok)
        assertEquals(2, api.bodies("answer").size)
        assertEquals(1, api.bodies("answer").map { it.string("request_id") }.distinct().size)
    }

    @Test fun partialSuccessKeepsReplacementAndExpiresReceipt() = runTest {
        val (link, api) = setup()
        api.reply = { _, _ -> DeskReply(409, JSONObject("""{"reason_code":"pending_changed","error":"Review",
            "permission":$receipt,"card":${card.replace("p1", "p2")}}""")) }
        assertEquals("Review", link.answer(key, "q", approval).text)
        val next = link.state.value.record(key)!!.cards.single()
        assertEquals("p2", next.id)
        assertNull(next.hand)
        val undo = link.state.value.receipts.getValue(key)
        advanceTimeBy(5001)
        assertFalse(link.undo(undo).ok)
    }

    @Test fun verifyStopIsTurnScopedAndDoesNotStopTwice() = runTest {
        val (link, api) = setup()
        api.reply = { route, _ -> if (route == "stop") throw java.io.IOException() else DeskComputer.yes() }
        assertFalse(link.stop(key).ok)
        assertTrue(link.state.value.record(key)!!.stopUnconfirmed)
        assertFalse(link.stop(key).ok)
        assertEquals("t", api.bodies("stop").single().getString("turn"))
        link.verify(key)
        runCurrent()
        val look = api.bodies("look").single()
        assertTrue(look.getBoolean("verify_stop"))
        assertEquals("t", look.getString("turn"))
    }

    @Test fun pickerDestinationConsumedOnlyOnce() {
        val box = ReadingPicks()
        val original = ChatKey("one", "pc", "thread", "a")
        assertTrue(box.start(original))
        assertFalse(box.start(original.copy(app = "b")))
        assertEquals(original, box.finish())
        assertNull(box.finish())
        assertTrue(box.start(original.copy(scope = "other")))
        box.close()
        assertNull(box.finish())
    }
}
