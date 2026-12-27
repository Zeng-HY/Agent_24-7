package com.pocketagentdesk.teleply

import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class SideChatTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }

    @Test fun canOpenSideChatRequiresRealChatAndLayoutRevision() {
        val parent = Chat("parent", "标题")
        val s = ReaderState(device = Computer("pc", "电脑", true), chat = parent, layoutDevice = "pc", layoutRevision = 1)
        assertTrue(canOpenSideChat(s))
        for (blocked in listOf(s.copy(device = null), s.copy(chat = null), s.copy(expired = true), s.copy(layoutRevision = null),
            s.copy(layoutDevice = "other"), s.copy(sources = SourceInfo("pc", emptyList())),
            s.copy(chat = parent.copy(readable = false)), s.copy(chat = parent.copy(id = "")), s.copy(chat = parent.copy(id = "new:abc")), s.copy(chat = parent.copy(group = true))))
            assertFalse(canOpenSideChat(blocked))
    }

    @Test fun truncateSideChatQuoteCapsAtFourThousandWithEllipsis() {
        val max = "文".repeat(4000)
        assertEquals(max, truncateSideChatQuote(max))
        assertEquals(max.dropLast(1) + "…", truncateSideChatQuote(max.dropLast(1) + "😀"))
        assertEquals(max + "…", truncateSideChatQuote(max + "字"))
    }

    @Test fun requestTrackerReusesIdUntilInputChangesOr400() {
        val (id, tracker) = SideChatRequestTracker().nextRequestId("a","b","c")
        assertTrue(Regex("[0-9a-f]{32}").matches(id))
        assertEquals(id, tracker.nextRequestId("a","b","c").first)
        for ((app, text, quote) in listOf(Triple("x","b","c"), Triple("a","x","c"), Triple("a","b","x")))
            assertNotEquals(id, tracker.nextRequestId(app,text,quote).first)
        assertNotEquals(id, tracker.copy(forceNewAfter400 = true).nextRequestId("a","b","c").first)
    }

    private fun TestScope.reader(response: suspend (JSONObject) -> JSONObject): ReaderViewModel {
        val api = object : TestApi() {
            override suspend fun detail(device: String, route: String, query: Map<String,String?>, body: JSONObject?) =
                when (route) {
                    "console/layout" -> JSONObject("""{"rows":{},"revision":1}""")
                    "chat/projects" -> JSONObject("""{"apps":[{"app":"codex"},{"app":"claude"}]}""")
                    else -> JSONObject()
                }
            override suspend fun createSideChat(device: String, body: JSONObject) = response(body)
        }
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid")
        advanceUntilIdle()
        vm.login("fixture", "test")
        advanceUntilIdle()
        vm.select(api.a)
        advanceUntilIdle()
        vm.open(Chat("parent", "标题"))
        advanceUntilIdle()
        vm.openSideChat("引用")
        vm.updateSideChatQuestion("问题".repeat(30))
        return vm
    }

    @Test fun sideChatSuccessOpensNewChatAndPromotesRow() = runTest(dispatcher) {
        for (repeated in listOf(false, true)) {
            val vm = reader { JSONObject().put("ok", true).put("id", "child").apply { if (repeated) put("repeated", true) } }
            vm.submitSideChat()
            advanceUntilIdle()
            assertFalse(vm.sideChat.value.open)
            assertEquals("child", vm.state.value.chat?.id)
            assertEquals("问题".repeat(25), vm.state.value.chat?.title)
            assertEquals("child", vm.state.value.chats.first().id)
        }
    }

    @Test fun sideChat504AndNetworkErrorLockInputsAndRetryWithSameRequestId() = runTest(dispatcher) {
        for ((failure, note) in listOf(ServiceFailure(504) to "电脑还在创建，稍后点「再试一次」查看结果（不会重复建）",
            IOException() to "没收到电脑的回复。点「再试一次」，不会重复建。")) {
            val bodies = mutableListOf<String>()
            val vm = reader { bodies += it.toString(); throw failure }
            vm.submitSideChat()
            advanceUntilIdle()
            assertTrue(vm.sideChat.value.locked)
            assertEquals(note, vm.sideChat.value.error)
            vm.updateSideChatApp("other")
            vm.updateSideChatQuote("")
            vm.updateSideChatQuestion("改动")
            vm.submitSideChat()
            advanceUntilIdle()
            assertEquals(2, bodies.size)
            assertEquals(bodies.first(), bodies.last())
        }
    }

    @Test fun sideChat400And404ShowExpectedErrors() = runTest(dispatcher) {
        for (detail in listOf("", "请求被拒绝", "缺少编号")) {
            val ids = mutableListOf<String>()
            val vm = reader {
                ids += it.getString("request_id")
                if (ids.size > 1) throw ServiceFailure(404)
                if (detail == "缺少编号") JSONObject().put("ok", true).put("error", detail) else throw ServiceFailure(400, detail = detail)
            }
            vm.submitSideChat()
            advanceUntilIdle()
            assertFalse(vm.sideChat.value.locked)
            assertEquals(detail.ifBlank { "没建成，请改一下再试" }, vm.sideChat.value.error)
            vm.submitSideChat()
            advanceUntilIdle()
            assertEquals(2, ids.toSet().size)
            assertEquals("这台电脑的遥应版本还不支持开侧边对话，请先更新电脑端", vm.sideChat.value.error)
        }
    }

    @Test fun fullQuoteGoesToChosenAgentOnlyOnceAndKeepsParentIdentity() = runTest(dispatcher) {
        val calls = mutableListOf<JSONObject>()
        val vm = reader {
            calls += it
            JSONObject("""{"ok":true,"id":"child","app":"claude"}""")
        }
        vm.closeSideChat()
        vm.whole(Message("m2", "assistant", "cut", truncated = true)) { vm.openSideChat(tidyAnswer(it.text)) }
        advanceUntilIdle()
        assertEquals("full", vm.sideChat.value.quote)
        vm.updateSideChatApp("claude")
        vm.updateSideChatQuestion(" 别的问题 ")
        vm.submitSideChat()
        vm.submitSideChat()
        advanceUntilIdle()
        val body = calls.single()
        assertEquals("claude", body.getString("app"))
        assertEquals("full", body.getString("quote"))
        assertEquals("别的问题", body.getString("text"))
        assertEquals("parent", body.getJSONObject("parent").getString("id"))
        assertEquals("codex", body.getJSONObject("parent").getString("app"))
        val child = requireNotNull(vm.state.value.chat)
        assertEquals("claude", vm.state.value.app)
        assertEquals("codex", child.parentApp)
        assertEquals("parent", child.parent)
        assertEquals("side_chat", child.kind)
    }

    @Test fun leavingParentIgnoresLateCreation() = runTest(dispatcher) {
        val answer = kotlinx.coroutines.CompletableDeferred<JSONObject>()
        val vm = reader { kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) { answer.await() } }
        vm.submitSideChat()
        runCurrent()
        vm.open(Chat("other", "另一条"))
        runCurrent()
        answer.complete(JSONObject("""{"ok":true,"id":"late"}"""))
        advanceUntilIdle()
        assertFalse(vm.sideChat.value.open)
        assertEquals("other", vm.state.value.chat?.id)
        assertFalse(vm.state.value.chats.any { it.id == "late" })
    }

    @Test fun expiredSessionClosesSheetAndRequiresLogin() = runTest(dispatcher) {
        val vm = reader { throw ServiceFailure(401) }
        vm.submitSideChat()
        advanceUntilIdle()
        assertTrue(vm.state.value.expired)
        assertEquals(Screen.Login, vm.state.value.screen)
        assertFalse(vm.sideChat.value.open)
    }

    @Test fun fixtureSideChatIdempotencyMatchesContract() {
        val world = FixtureWorld()
        val body = buildSideChatRequestBody("codex","parent","标题","cwd","folder","claude","问题","引用",newSideChatRequestId())
        val id = world.createSideChat(body).getString("id")
        val repeated = world.createSideChat(body)
        assertEquals(id, repeated.getString("id"))
        assertTrue(repeated.getBoolean("repeated"))
        assertEquals("问题", world.messages("claude",id).first().text)
        fun expect400(note: String) {
            val failure = runCatching { world.createSideChat(body) }.exceptionOrNull() as ServiceFailure
            assertEquals(400, failure.status)
            assertTrue(failure.notSubmitted)
            assertEquals(note, failure.detail)
        }
        body.put("quote","另一个引用")
        expect400("此请求已经提交，不能用同一编号发送不同内容")
        body.put("request_id","bad")
        expect400("请求编号格式不对，尚未创建侧边对话")
    }
}
