package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class ChatRenameTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() = Dispatchers.setMain(dispatcher)
    @After fun cleanup() = Dispatchers.resetMain()

    internal class Api : TestApi() {
        val requests = mutableListOf<Pair<String, JSONObject>>()
        var reply: suspend (JSONObject) -> JSONObject = { it }
        var trees = 0
        override suspend fun agents(device: String) = listOf(
            AgentInfo("codex", caps = AgentCapabilities(list = true, rename = true)),
            AgentInfo("claude", caps = AgentCapabilities(list = true)))
        override suspend fun chats(device: String, query: String, cursor: String?) =
            Page(listOf(Chat("same", if (device == a.id) "甲" else "乙", app = "codex"),
                Chat("same", "同编号", app = "claude")))
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            if (route == "chat/projects") trees++
            if (route != "chat/rename") return JSONObject()
            requests += device to requireNotNull(body)
            return reply(JSONObject(body.toString()).put("ok", true))
        }
    }

    private fun TestScope.ready(api: Api): ReaderViewModel {
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.select(api.a)
        advanceUntilIdle()
        return vm
    }

    private fun ReaderState.target() = requireNotNull(renameTarget(chats.first()))

    @Test fun oldMachinesAndRuntimeRestrictionsNeverGrantRename() {
        val manifest = JSONObject().put("id", "codex")
        val old = parseAgentInfo(manifest)!!.caps
        assertFalse(old.rename)
        assertFalse(AgentCatalogSnapshot.Builtin.can("codex") { it.rename })
        fun control(on: Boolean) = JSONObject().put("capabilities_now", JSONObject().put("rename", on))
        assertFalse(capsNow(old, control(true)).rename)
        val caps = parseAgentInfo(manifest.put("capabilities", JSONObject().put("rename", true)))!!.caps
        assertTrue(capsNow(caps, null).rename)
        assertFalse(capsNow(caps, control(false)).rename)
    }

    @Test fun filteredListRenamesOnlyTheSelectedSourceAndCountsCodePoints() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        vm.searchChats("甲")
        advanceUntilIdle()
        val s = vm.state.value
        val target = s.target()
        val trees = api.trees
        val name = "新 " + "🟡".repeat(78)
        for (bad in listOf(" \t　", name + "字")) {
            vm.rename(target, bad)
            advanceUntilIdle()
            assertEquals("名字要 1 到 80 个字", vm.state.value.notice)
        }
        assertTrue(api.requests.isEmpty())
        vm.rename(target, " 新　 \n" + "🟡".repeat(78) + " ")
        advanceUntilIdle()
        val (device, body) = api.requests.single()
        assertEquals(api.a.id, device)
        assertEquals(listOf("codex", "same", name), listOf("app", "id", "title").map(body::getString))
        assertEquals(listOf(name, "同编号"), vm.state.value.chats.map { it.title })
        assertEquals("已改名", vm.state.value.notice)
        assertEquals(trees + 1, api.trees)
    }

    @Test fun rejectUnsupportedRowsAndStaleOwnersBeforeSending() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val s = vm.state.value
        val row = s.chats.first()
        val target = s.target()
        for (bad in listOf(s.chats.last(), row.copy(group = true), row.copy(kind = "fork"), row.copy(app = ""),
            row.copy(id = ""), row.copy(id = "new:1"), row.copy(id = " same"))) assertNull(s.renameTarget(bad))
        for (bad in listOf(s.copy(expired = true), s.copy(account = null), s.copy(account = Account(listOf(api.b), "")),
            s.copy(hidden = setOf(chatKey(row))), s.copy(busy = true), s.copy(chats = emptyList()),
            s.copy(catalog = AgentCatalogSnapshot.Builtin))) assertFalse(target.currentIn(bad))
        vm.rename(target.copy(origin = "https://other.invalid"), "错服务")
        vm.rename(target.copy(key = target.key.copy(scope = "other")), "错账号")
        vm.rename(target.copy(key = target.key.copy(app = "claude")), "无能力")
        vm.rename(target.copy(key = target.key.copy(chat = "missing")), "错对话")
        vm.select(api.b)
        advanceUntilIdle()
        vm.rename(target, "错电脑")
        advanceUntilIdle()
        assertTrue(api.requests.isEmpty())
    }

    @Test fun pinnedRowsUseOnlyThisComputersLayout() = runTest(dispatcher) {
        val api = Api()
        val s = ready(api).state.value
        val row = s.chats.first()
        val key = chatKey(row)
        val pinned = s.copy(chats = emptyList(), layoutDevice = api.a.id,
            layout = ConsoleLayout(pinned = listOf(key)), layoutRows = mapOf(key to row))
        assertTrue(s.target().currentIn(pinned))
        assertEquals("改", s.target().applyTitle(pinned, "改").layoutRows[key]?.title)
        assertFalse(s.target().currentIn(pinned.copy(layoutDevice = api.b.id)))
    }

    @Test fun lateSuccessAndFailureCannotReachAnotherComputerOrLogin() = runTest(dispatcher) {
        for (login in listOf(false, true)) for (fail in listOf(false, true)) {
            val api = Api()
            val vm = ready(api)
            val target = vm.state.value.target()
            val gate = CompletableDeferred<Unit>()
            api.reply = { gate.await(); if (fail) throw ServiceFailure(404) else it }
            vm.rename(target, "迟到")
            runCurrent()
            assertEquals(api.a.id, api.requests.single().first)
            if (login) {
                vm.login("other", "test")
                advanceUntilIdle()
                assertNotEquals(target.key.scope, vm.state.value.scope)
            }
            vm.select(if (login) api.a else api.b)
            advanceUntilIdle()
            val before = vm.state.value
            val trees = api.trees
            gate.complete(Unit)
            advanceUntilIdle()
            assertEquals(before, vm.state.value)
            assertEquals(trees, api.trees)
        }
    }

    @Test fun mismatchedRepliesDoNotChangeTheTitle() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        for (field in listOf("ok", "app", "id", "title")) {
            api.reply = { it.put(field, if (field == "ok") false else "other") }
            vm.rename(vm.state.value.target(), "新")
            advanceUntilIdle()
            assertEquals("甲", vm.state.value.chats.first().title)
            assertTrue(vm.state.value.notice.orEmpty().startsWith("没改名"))
        }
    }

    @Test fun relayPostsToDeviceChatRoute() = runTest(dispatcher) {
        val device = "a".repeat(32)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            check(request.method == "POST" && request.url.encodedPath == "/d/$device/api/chat/rename")
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body("""{"ok":true}""".toResponseBody()).build()
        }.build()
        val api = RelayApi("https://example.invalid", MemoryCookieVault(), client)
        assertTrue(api.detail(device, "chat/rename", body = JSONObject()).getBoolean("ok"))
    }
}
