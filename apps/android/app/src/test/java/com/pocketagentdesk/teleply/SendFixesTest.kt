package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** 11-26 线三: a receipt that says 电脑没收到, 重发 with the original request, 恢复草稿 taking the copy away, 核对's line. */
private class SendStore : ReaderStore by TestStore() {
    val drafts = mutableMapOf<ChatKey, String>()
    val records = mutableMapOf<String, Submission>()
    override suspend fun draft(key: ChatKey) = drafts[key].orEmpty()
    override suspend fun draft(key: ChatKey, text: String) { drafts[key] = text }
    override suspend fun submissions(key: ChatKey) = records.values.filter { it.scope == key.scope && it.device == key.device && it.chat == key.chat && it.app == key.app }
    override suspend fun submission(value: Submission) { records[value.request] = value }
    override suspend fun begin(value: Submission) { submission(value); draft(ChatKey(value.scope, value.device, value.chat, value.app), "") }
}

private class SendApi : SendApiBase()
private open class SendApiBase : TestApi() {
    val receipts = mutableMapOf<String, JSONObject>()
    val sent = mutableListOf<JSONObject>()
    var fail: Exception? = null
    val receiptRequests = mutableListOf<String>()
    var frames = kotlinx.coroutines.flow.emptyFlow<LiveFrame>()
    var turns = emptyMap<String, String>()
    override fun events(device: String, chat: String) = frames
    var receiptFails = false
    var claudeDelivered = false
    var receiptGate: CompletableDeferred<Unit>? = null
    override suspend fun control(device: String, chat: String, fresh: Boolean) = Control(available = true, queueAvailable = true, turns = turns)
    override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
        sent += JSONObject(body.toString())
        fail?.let { throw it }
        return JSONObject().put("request_id", body.string("request_id")).put("delivery_state", "accepted")
    }
    override suspend fun receipt(device: String, chat: String, request: String): JSONObject {
        receiptRequests += request
        receiptGate?.await()
        if (receiptFails) throw java.io.IOException("timeout")
        return receipts[request] ?: JSONObject().put("state", "unknown")
    }
    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject =
        if (route == "chat/check") JSONObject().put("delivered", claudeDelivered).put("queued", false)
        else super.detail(device, route, query, body)
}

@OptIn(ExperimentalCoroutinesApi::class)
class SendFixesTest {
    @Test fun claudeQueueAdmissionAloneCannotProveDelivery() = runTest {
        val k = key.copy(app = "claude")
        val store = SendStore()
        val api = SendApi().apply { claudeDelivered = true }
        for ((id, result) in listOf("r1" to """{"pressed":false,"offset":0}""", "r2" to """{"pressed":true,"offset":-1}""")) {
            store.records[id] = record(id = id, key = k)
            api.receipts[id] = JSONObject().put("request_id", id).put("state", "queued").put("result", JSONObject(result))
        }
        store.records["r3"] = record(id = "r3", key = k)
        api.receipts["r3"] = missing().put("request_id", "another")
        val c = ChatController(backgroundScope, store)
        c.bind(k, api, true, false) {}
        runCurrent()
        assertEquals(3, api.receiptRequests.size)
        assertTrue(c.state.value.submissions.all { it.label == "送达状态待确认" && !JSONObject(it.body).has(ClaudeOffset) })
        assertTrue(api.sent.isEmpty())
    }

    @Test fun lostClaudeReplyUsesOnlyTheMatchingReceiptAndChecksTheRecord() = runTest {
        for (matches in listOf(false, true)) {
            val k = key.copy(app = "claude")
            val store = SendStore()
            store.records["r1"] = record(key = k)
            val api = SendApi().apply {
                claudeDelivered = true
                receipts["r1"] = JSONObject().put("request_id", if (matches) "r1" else "different")
                    .put("state", "accepted").put("result", JSONObject().put("pressed", true)
                        .put("offset", 89).put("check_text", "照片说明"))
            }
            val c = ChatController(backgroundScope, store)
            c.bind(k, api, true, false) {}
            runCurrent()
            val result = c.state.value.submissions.single()
            assertEquals(if (matches) "已送达" else "送达状态待确认", result.label)
            if (matches) {
                assertEquals(89L, JSONObject(result.body).getLong(ClaudeOffset))
                assertEquals("照片说明", JSONObject(result.body).getString(ClaudeCheckText))
            }
            assertTrue(api.sent.isEmpty())
        }
    }

    private val key = ChatKey("account", "a".repeat(32), "chat")

    private fun body(id: String = "r1", text: String = "原来的内容") = JSONObject()
        .put("id", key.chat).put("request_id", id).put("text", text).put("intent", "auto").put("attachments", JSONArray())

    private fun record(label: String = "送达状态待确认", id: String = "r1", text: String = "原来的内容", body: JSONObject = body(id, text), key: ChatKey = this.key) =
        Submission(id, key.scope, key.device, app = key.app, chat = key.chat, text = text, action = "send", turn = "",
            body = body.toString(), label = label)

    private fun missing() = JSONObject().put("state", "unknown").put("missing", true)

    /** Design 3.1 item 1: missing is its own label; plain unknown stays 待确认; a delivered answer is not affected. */
    @Test fun aReceiptThatSaysMissingIsItsOwnLabel() {
        assertEquals(MissingLabel, receiptLabel("unknown", JSONObject(), "send", missing = true))
        assertEquals("送达状态待确认", receiptLabel("unknown", JSONObject(), "send", missing = false))
        assertEquals("送达状态待确认", receiptLabel("unknown", JSONObject(), "send"))
        assertEquals("已接收", receiptLabel("accepted", JSONObject(), "send", missing = true))
        assertEquals("未接收", receiptLabel("rejected", JSONObject(), "send", missing = true))
        // A stop is not a message the computer can say it never got.
        assertEquals("送达状态待确认", receiptLabel("unknown", JSONObject(), "stop", missing = true))
        // 核对's line comes from the receipt's own state, not from the label a send happens to have.
        assertEquals("已核对：电脑没收到", checkResultText("unknown", true, "电脑没收到"))
        assertEquals("已核对：电脑查不到这条的记录", checkResultText("unknown", false, "送达状态待确认"))
        assertEquals("已核对：电脑收到了，还在处理", checkResultText("dispatching", false, "送达状态待确认"))
        assertEquals("已核对：已停止", checkResultText("accepted", false, "已停止"))
        assertEquals("已核对：已送达", checkResultText("accepted", false, "已送达"))
        assertEquals("已核对：已送达", claudeCheckResultText(true, false))
        assertEquals("已核对：已排队", claudeCheckResultText(false, true))
        assertEquals("已核对：Claude 的记录里还没看到这条", claudeCheckResultText(false, false))
    }

    /** The three answers on a stored send: missing, unknown only, and something else. */
    @Test fun reconcileMarksMissingAndKeepsUnknownWithoutMissingAsPending() = runTest {
        val store = SendStore()
        val missingApi = SendApi().apply { receipts["r1"] = missing() }
        store.records["r1"] = record(body = body().put(ReceiptUnknownKey, true))
        val again = ChatController(backgroundScope, store)
        again.bind(key, missingApi, true, false) {}
        runCurrent()
        assertEquals(MissingLabel, again.state.value.submissions.single().label)
        assertFalse(JSONObject(again.state.value.submissions.single().body).has(ReceiptUnknownKey))

        val store2 = SendStore()
        val unknownApi = SendApi()
        store2.records["r1"] = record()
        val unknown = ChatController(backgroundScope, store2)
        unknown.bind(key, unknownApi, true, false) {}
        runCurrent()
        assertEquals("送达状态待确认", unknown.state.value.submissions.single().label)
        assertTrue(JSONObject(unknown.state.value.submissions.single().body).optBoolean(ReceiptUnknownKey))

        val store3 = SendStore()
        val acceptedApi = SendApi().apply { receipts["r1"] = JSONObject().put("state", "accepted").put("request_id", "r1") }
        store3.records["r1"] = record()
        val accepted = ChatController(backgroundScope, store3)
        accepted.bind(key, acceptedApi, true, false) {}
        runCurrent()
        assertEquals("已接收", accepted.state.value.submissions.single().label)
    }

    @Test fun unknownPreservesLabelsAndQueuedFrameChecksResumeOnReentry() = runTest {
        val chat = key.copy(app = "antigravity")
        val store = SendStore()
        val labels = listOf("已接收", "已排队", MissingLabel)
        for (label in labels) {
            store.records[label] = record(label, label, body = body(label).put(ReceiptUnknownKey, true), key = chat)
        }
        store.records["stop"] = record(key = chat).copy(request = "stop", action = "stop", turn = "turn")
        store.records["delivered"] = record(key = chat).copy(request = "delivered")
        val api = SendApi().apply {
            turns = mapOf("turn" to "completed")
            receipts["delivered"] = JSONObject().put("request_id", "delivered").put("state", "accepted")
                .put("result", JSONObject().put("evidence", JSONObject().put("source", "conversation_record")))
            frames = kotlinx.coroutines.flow.flow {
                repeat(3) { emit(LiveFrame(it.toLong(), false, emptyList(), Control())) }
            }
        }
        val controller = ChatController(backgroundScope, store)
        controller.bind(chat, api, true, false) {}
        runCurrent()
        for (label in labels) {
            val saved = store.records.getValue(label)
            assertEquals(label, saved.label)
            assertFalse(JSONObject(saved.body).has(ReceiptUnknownKey))
        }
        assertEquals("该轮已完成", store.records.getValue("stop").label)
        assertFalse(JSONObject(store.records.getValue("stop").body).has(ReceiptUnknownKey))
        assertEquals("已送达", store.records.getValue("delivered").label)
        assertEquals(1, api.receiptRequests.count { it == "已排队" })
        controller.bind(null, null, false, false) {}
        controller.bind(chat, api, true, false) {}
        runCurrent()
        assertEquals(2, api.receiptRequests.count { it == "已排队" })
    }

    @Test fun waitingLineRequiresRunningChatAndSelectsNewestAcceptedSteer() {
        val older = record("已接收", body = body().put("intent", "steer")).copy(created = 1)
        val newer = older.copy(request = "new", created = 2)
        val records = listOf(older, newer, newer.copy(label = "已送达", created = 3))
        assertNull(waitingSteer(records, false))
        assertEquals(newer, waitingSteer(records, true))
    }

    /** Design 3.1 item 2: 重发 uses the original request id and content, the label is 提交中 until the answer comes. */
    @Test fun resendUsesTheOriginalRequestAndContentAndKeepsTheDraft() = runTest {
        val store = SendStore()
        val original = body().put(ReceiptUnknownKey, true)
        store.records["r1"] = record(label = MissingLabel, body = original)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        c.edit("这行是新草稿"); runCurrent()
        c.resend(c.state.value.submissions.single())
        runCurrent()
        assertEquals(1, api.sent.size)
        assertEquals("r1", api.sent.single().string("request_id"))
        assertEquals("原来的内容", api.sent.single().string("text"))
        // The local note never goes to the computer: the body is the one it first received.
        assertFalse(api.sent.single().has(ReceiptUnknownKey))
        assertEquals("这行是新草稿", c.state.value.draft)
        assertEquals("这行是新草稿", store.drafts[key])
        assertEquals("已接收", c.state.value.submissions.single().label)
    }

    /** The computer answering 这次请求已提交过…: its sentence is shown as it wrote it, and the label is back to 待确认. */
    @Test fun resendToldItWasAlreadySubmittedShowsTheSentenceAndGoesBackToPending() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = MissingLabel)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        api.fail = ServiceFailure(400, "already", "这次请求已提交过，结果尚未确认；请检查对话，不会重复发送")
        c.resend(c.state.value.submissions.single())
        runCurrent()
        assertEquals("送达状态待确认", c.state.value.submissions.single().label)
        assertEquals("这次请求已提交过，结果尚未确认；请检查对话，不会重复发送", c.state.value.error)
    }

    /** Design 3.1 item 2 and 3.4: 恢复草稿 puts the words back and the copy is gone. */
    @Test fun restoreDraftTakesTheCopyAway() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = MissingLabel)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        c.restoreAndRemove(c.state.value.submissions.single())
        runCurrent()
        assertEquals("原来的内容", c.state.value.draft)
        assertEquals(RemovedLabel, store.records.getValue("r1").label)
        assertTrue(c.state.value.submissions.none { it.label != RemovedLabel })
    }

    /** The same for one the computer turned away: the words are in hand again, so nothing says 没发出去 about them any more. */
    @Test fun restoringOneThatWasTurnedAwayTakesItsCopyToo() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = "未接收")
        val c = ChatController(backgroundScope, store)
        c.bind(key, SendApi(), true, false) {}
        runCurrent()
        c.restoreAndRemove(c.state.value.submissions.single())
        runCurrent()
        assertEquals("原来的内容", c.state.value.draft)
        assertEquals(RemovedLabel, store.records.getValue("r1").label)
    }

    /** When the computer took it, by its own clock, is kept with the message and never sent back to it. */
    @Test fun whenTheComputerTookItIsKept() = runTest {
        val store = SendStore()
        val api = object : SendApiBase() { override suspend fun command(device: String, route: String, body: JSONObject) = super.command(device, route, body).put("accepted_at", 1_800_000_000_000L) }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        c.edit("改一下"); runCurrent(); c.send(); runCurrent()
        assertEquals(1_800_000_000_000L, JSONObject(store.records.values.single().body).optLong(AcceptedAt))
        assertFalse(api.sent.single().has(AcceptedAt))
    }

    /** Design 3.1 item 7: 电脑没收到 does not trip the "same words are still pending" rule. */
    @Test fun theSameWordsCanBeSentAfterTheComputerSaidItNeverGotThem() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = MissingLabel)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        c.edit("原来的内容"); runCurrent()
        c.send(); runCurrent()
        assertEquals(1, api.sent.size)
    }

    /** Design 3.1 item 5: 核对 shows that it runs, then one result line that goes away by itself. */
    @Test fun checkShowsProgressThenOneResultThatFades() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = MissingLabel)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        api.receiptGate = CompletableDeferred()
        c.check(c.state.value.submissions.single())
        runCurrent()
        assertEquals("r1", c.state.value.checking)
        assertEquals("", c.state.value.checkNote)
        api.receiptGate!!.complete(Unit)
        runCurrent()
        assertEquals("", c.state.value.checking)
        assertEquals("已核对：电脑没收到", c.state.value.checkNote)
        advanceTimeBy(4_001); runCurrent()
        assertEquals("", c.state.value.checkNote)
    }

    /** A failed 核对 keeps the copy and says so (design 3.1 item 5). */
    @Test fun aFailedCheckKeepsTheCopyAndSaysSo() = runTest {
        val store = SendStore()
        store.records["r1"] = record(label = MissingLabel)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        api.receiptGate = CompletableDeferred()
        c.check(c.state.value.submissions.single())
        runCurrent()
        api.receiptGate!!.completeExceptionally(java.io.IOException("timeout"))
        runCurrent()
        assertEquals("核对失败，原提交仍保留；不会自动重发。", c.state.value.error)
        assertEquals(MissingLabel, c.state.value.submissions.single().label)
    }

    /** A receipt still being processed is said in its own words, not as "查不到这条" (design 3.1 item 5). */
    @Test fun checkTellsADispatchingReceiptApart() = runTest {
        val store = SendStore()
        store.records["r1"] = record()
        val api = SendApi().apply { receipts["r1"] = JSONObject().put("state", "dispatching").put("request_id", "r1") }
        val c = ChatController(backgroundScope, store)
        c.bind(key, api, true, false) {}
        runCurrent()
        c.check(c.state.value.submissions.single())
        runCurrent()
        assertEquals("已核对：电脑收到了，还在处理", c.state.value.checkNote)
        assertEquals("送达状态待确认", c.state.value.submissions.single().label)
    }

    /** 11-26: a Claude send asks the shared delivery record first, and can be 电脑没收到 and sent again. */
    @Test fun aClaudeSendCanBeMissingAndSentAgain() = runTest {
        val claudeKey = key.copy(app = "claude")
        val store = SendStore()
        store.records["r1"] = record(label = "送达状态待确认", key = claudeKey)
        val api = SendApi().apply { receipts["r1"] = missing() }
        val c = ChatController(backgroundScope, store)
        c.bind(claudeKey, api, true, false) {}
        runCurrent()
        assertEquals(MissingLabel, c.state.value.submissions.single().label)
        c.resend(c.state.value.submissions.single())
        runCurrent()
        assertEquals(1, api.sent.size)
        assertEquals("r1", api.sent.single().string("request_id"))
    }

    /** A Claude receipt that cannot be read is no reason to fail the check: its own record is asked as before. */
    @Test fun aClaudeReceiptFailureFallsBackToItsRecord() = runTest {
        val claudeKey = key.copy(app = "claude")
        val store = SendStore()
        val b = body().put(ClaudeOffset, 100L).put(ClaudeCheckText, "原来的内容")
        store.records["r1"] = record(key = claudeKey, body = b)
        val api = SendApi().apply { receiptFails = true; claudeDelivered = true }
        val c = ChatController(backgroundScope, store)
        c.bind(claudeKey, api, true, false) {}
        runCurrent()
        assertEquals("已送达", c.state.value.submissions.single().label)
        c.check(c.state.value.submissions.single())
        runCurrent()
        assertEquals("已核对：已送达", c.state.value.checkNote)
        assertEquals(null, c.state.value.error)
    }

    @Test fun refusedPicturesStoreCodeAndModels() = runTest {
        val dsKey = key.copy(app = "deepseek")
        val store = SendStore()
        val models = JSONArray().put(JSONObject().put("provider", "deepseek-account").put("model", "deepseek-flash").put("name", "DeepSeek-V4.1-Flash"))
        val api = SendApi().apply {
            fail = ServiceFailure(400, "image_unsupported", "DeepSeek-V4-Pro 看不了图片：换成 DeepSeek-V4.1-Flash 再发，或者去掉图片", notSubmitted = true, imageModels = models)
        }
        val c = ChatController(backgroundScope, store)
        c.bind(dsKey, api, true, false) {}
        runCurrent()
        c.edit("带图消息"); runCurrent()
        c.send(); runCurrent()
        val saved = c.state.value.submissions.single()
        assertEquals("未接收", saved.label)
        val savedBody = JSONObject(saved.body)
        assertEquals("image_unsupported", savedBody.optString(SendCodeKey))
        assertEquals(1, savedBody.optJSONArray(ImageModelsKey)?.length())
    }

    @Test fun resendWithModelSwitchesThenSendsTheSameRequest() = runTest {
        val dsKey = key.copy(app = "deepseek")
        val models = JSONArray().put(JSONObject().put("provider", "deepseek-account").put("model", "deepseek-flash").put("name", "DeepSeek-V4.1-Flash"))
        val refusedBody = body("r-img", "带图消息")
            .put(SendErrorKey, "DeepSeek-V4-Pro 看不了图片：换成 DeepSeek-V4.1-Flash 再发，或者去掉图片")
            .put(SendCodeKey, "image_unsupported")
            .put(ImageModelsKey, models)

        val calls = mutableListOf<String>()
        var modelBody: JSONObject? = null
        var sentBody: JSONObject? = null
        var switchFails = false
        val api = object : TestApi() {
            override suspend fun control(device: String, chat: String, fresh: Boolean) =
                Control(available = true, queueAvailable = true, raw = """{"available":true,"settings":{"model":"deepseek-v4-pro","reasoningEffort":"high"}}""")
            override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
                calls += route
                if (route == "deepseek/model") {
                    modelBody = body?.let { JSONObject(it.toString()) }
                    if (switchFails) throw ServiceFailure(500, detail = "换模型失败")
                    return JSONObject().put("ok", true)
                }
                return super.detail(device, route, query, body)
            }
            override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
                calls += route
                sentBody = JSONObject(body.toString())
                return JSONObject().put("request_id", body.string("request_id")).put("delivery_state", "accepted")
            }
        }

        val store = SendStore()
        store.records["r-img"] = record(label = "未接收", id = "r-img", text = "带图消息", body = refusedBody, key = dsKey)
        val c = ChatController(backgroundScope, store)
        c.bind(dsKey, api, true, false) {}
        runCurrent()

        // Switch fails: send must not be called and record stays 未接收.
        switchFails = true
        c.resendWithModel(c.state.value.submissions.single(), "deepseek-account", "deepseek-flash")
        runCurrent()
        assertEquals(listOf("deepseek/model"), calls)
        assertNull(sentBody)
        assertEquals("未接收", c.state.value.submissions.single().label)

        // Switch succeeds: deepseek/model first, then send with the same request_id and no local keys.
        calls.clear(); modelBody = null; switchFails = false
        c.resendWithModel(c.state.value.submissions.single(), "deepseek-account", "deepseek-flash")
        runCurrent()
        assertEquals(listOf("deepseek/model", "send"), calls)
        assertEquals("deepseek-flash", modelBody!!.getJSONObject("settings").getString("model"))
        assertEquals("deepseek-account", modelBody!!.getJSONObject("settings").getString("provider"))
        assertEquals("r-img", sentBody!!.getString("request_id"))
        assertFalse(sentBody!!.has(SendCodeKey))
        assertFalse(sentBody!!.has(ImageModelsKey))
        assertEquals("已接收", c.state.value.submissions.single().label)
    }
}
