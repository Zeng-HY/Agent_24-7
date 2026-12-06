package com.pocketagentdesk.teleply

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

private class ListSourceStore(var prefs: Preferences = Preferences()) : ReaderStore {
    val details = mutableMapOf<Pair<ChatKey, String>, String>()
    override suspend fun detail(key: ChatKey, kind: String) = details[key to kind]
    override suspend fun detail(key: ChatKey, kind: String, value: String) { details[key to kind] = value }
    override suspend fun preferences() = prefs
    override suspend fun setOrigin(origin: String) { prefs = Preferences(origin = origin) }
    override suspend fun appearance(theme: String, dynamic: Boolean) = Unit
    override suspend fun selection(scope: String, device: String, chat: String, title: String) {
        prefs = prefs.copy(scope = scope, device = device, chat = chat, title = title)
    }
}

private class ListSourceApi : TestApi() {
    val apps = mutableMapOf(
        a.id to listOf("codex", "claude", "deepseek"),
        b.id to listOf("codex", "deepseek"),
    )
    override suspend fun agentsWithFlags(device: String): AgentsAnswer =
        AgentsAnswer(AgentCatalogSnapshot.BuiltinAgents, multiList = true)
    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
        if (route != "chat/projects") return JSONObject()
        return JSONObject().put(
            "apps",
            JSONArray(apps[device].orEmpty().map {
                JSONObject().put("app", it).put("name", sourceName(it)).put("projects", JSONArray())
            }),
        )
    }
    override suspend fun chatList(
        device: String,
        app: String,
        query: String,
        cursor: String?,
        sort: String,
        status: String,
        groupDelegated: Boolean,
    ): Page<Chat> {
        val allowed = listSourceIDs(app)
        val rows = apps[device].orEmpty()
            .filter { app == "all" || it in allowed }
            .map { Chat("$it-1", "$it 对话", app = it) }
        return Page(rows)
    }
}

private class PrefetchCatalogApi : ReadApi by FixtureApi() {
    var catalogCalls = 0
    val freshFlags = mutableListOf<Boolean>()
    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
        if (route == "claude/catalog") {
            catalogCalls++
            freshFlags += (body?.optBoolean("fresh") == true)
            return JSONObject()
                .put("model_id", "claude-opus-5-5")
                .put("model", JSONArray().put(JSONObject().put("name", "Opus").put("selected", true)))
        }
        return JSONObject()
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ListSourcesTest {
    private val known = listOf("codex", "claude", "deepseek", "antigravity")

    private suspend fun withMockRelay(block: suspend (MockWebServer, RelayApi, String) -> Unit) {
        val cert = HeldCertificate.Builder()
            .addSubjectAlternativeName("localhost")
            .addSubjectAlternativeName("127.0.0.1")
            .build()
        val tls = HandshakeCertificates.Builder().heldCertificate(cert).build()
        val trust = HandshakeCertificates.Builder().addTrustedCertificate(cert.certificate).build()
        val server = MockWebServer().apply { useHttps(tls.sslSocketFactory(), false); start() }
        val client = OkHttpClient.Builder().sslSocketFactory(trust.sslSocketFactory(), trust.trustManager).build()
        val api = RelayApi(server.url("/").toString(), MemoryCookieVault(), client)
        try {
            block(server, api, "a".repeat(32))
        } finally {
            api.close()
            server.shutdown()
        }
    }

    private fun MockWebServer.enqueueJson(json: String, status: Int = 200) {
        enqueue(MockResponse().setResponseCode(status).setHeader("Content-Type", "application/json").setBody(json))
    }

    @Test fun toggleFromAllPicksOne() {
        assertEquals("codex", toggledListSource("all", "codex", known, true))
    }

    @Test fun toggleAddsAndRemoves() {
        assertEquals("codex,claude", toggledListSource("codex", "claude", known, true))
        assertEquals("claude", toggledListSource("codex,claude", "codex", known, true))
        assertEquals("all", toggledListSource("claude", "claude", known, true))
    }

    @Test fun everyKnownAppIsAll() {
        assertEquals("all", toggledListSource("codex,claude,deepseek", "antigravity", known, true))
    }

    @Test fun orderFollowsTheComputer() {
        assertEquals("codex,claude", toggledListSource("claude", "codex", known, true))
    }

    @Test fun singleChoiceOnOldComputers() {
        assertEquals("claude", toggledListSource("codex", "claude", known, false))
    }

    @Test fun fitKeepsKnownAndTrimsForOldComputers() {
        assertEquals("claude", fittedListSource("codex,claude", listOf("claude", "deepseek"), true))
        assertEquals("codex", fittedListSource("codex,claude", listOf("codex", "claude"), false))
        assertEquals("all", fittedListSource("x", listOf("codex"), true))
        assertEquals("codex,claude", fittedListSource("codex,claude", null, true))
    }

    @Test fun validListSources() {
        assertTrue(isValidListSource("all"))
        assertTrue(isValidListSource("codex"))
        assertTrue(isValidListSource("codex,claude"))
        assertFalse(isValidListSource(""))
        assertFalse(isValidListSource("codex,"))
        assertFalse(isValidListSource("Codex"))
        assertFalse(isValidListSource((1..9).joinToString(",") { "app$it" }))
    }

    @Test fun chatListAcceptsEverySelectedApp() = runTest {
        withMockRelay { server, api, device ->
            server.enqueueJson("""{"items":[{"id":"a","app":"codex","title":"A"},{"id":"b","app":"claude","title":"B"}],"has_more":false}""")
            val page = api.chatList(device, "codex,claude", "", null)
            assertEquals(listOf("codex", "claude"), page.items.map { it.app })
            assertEquals("codex,claude", server.takeRequest().requestUrl!!.queryParameter("app"))

            server.enqueueJson("""{"items":[{"id":"c","app":"deepseek","title":"C"}],"has_more":false}""")
            val failure = runCatching { api.chatList(device, "codex,claude", "", null) }.exceptionOrNull()
            assertTrue(failure is IllegalArgumentException)
            assertEquals("来源应用不匹配", failure?.message)
            server.takeRequest()
        }
    }

    @Test fun agentsFlagReachesTheCatalog() = runTest {
        withMockRelay { server, api, device ->
            server.enqueueJson("""{"schema":1,"protocol":2,"list_apps":"multi","agents":[{"id":"codex","name":{"zh":"Codex","en":"Codex"},"order":10}]}""")
            val multiSnap = AgentCatalog().load(device, api)
            server.takeRequest()
            assertTrue(multiSnap.multiList)

            val plainDevice = "b".repeat(32)
            server.enqueueJson("""{"schema":1,"protocol":2,"agents":[{"id":"codex","name":{"zh":"Codex","en":"Codex"},"order":10}]}""")
            val singleSnap = AgentCatalog().load(plainDevice, api)
            server.takeRequest()
            assertFalse(singleSnap.multiList)

            val legacyDevice = "c".repeat(32)
            server.enqueueJson("""{"error":"没有这个地址"}""", 404)
            val legacySnap = AgentCatalog().load(legacyDevice, api)
            server.takeRequest()
            assertFalse(legacySnap.multiList)
        }
    }

    @Test fun listSourceIsRememberedPerComputer() {
        val dispatcher = StandardTestDispatcher()
        Dispatchers.setMain(dispatcher)
        try {
            runTest(dispatcher) {
                val api = ListSourceApi()
                val store = ListSourceStore()
                val vm = ReaderViewModel(store) { api }; advanceUntilIdle()
                vm.connect("https://example.invalid"); advanceUntilIdle()
                vm.login("fixture", "test"); advanceUntilIdle()

                vm.select(api.a); advanceUntilIdle()
                vm.listDisplay(source = "codex,claude"); advanceUntilIdle()
                assertEquals("codex,claude", vm.state.value.listSource)
                val keyA = ChatKey(vm.state.value.scope, api.a.id, "@sources", "codex")
                assertEquals("codex,claude", store.details[keyA to "listSource"])

                vm.select(api.b); advanceUntilIdle()
                assertEquals("all", vm.state.value.listSource)

                vm.select(api.a); advanceUntilIdle()
                assertEquals("codex,claude", vm.state.value.listSource)

                val restarted = ReaderViewModel(store) { api }; advanceUntilIdle()
                assertEquals(api.a.id, restarted.state.value.device?.id)
                assertEquals("codex,claude", restarted.state.value.listSource)
            }
        } finally {
            Dispatchers.resetMain()
        }
    }

    @Test fun claudeCatalogIsPrefetchedOnceWhenQuiet() = runTest {
        val k = ChatKey("scope", "a".repeat(32), "claude-chat-1", "claude")
        val api = PrefetchCatalogApi()
        val controller = WorkspaceController(backgroundScope, ListSourceStore())
        controller.bind(k, api, false)
        runCurrent()

        controller.prefetchClaudeCatalog(k, "claude-opus-5-5", false)
        runCurrent()
        assertEquals(0, api.catalogCalls)

        controller.prefetchClaudeCatalog(k, "claude-opus-5-5", true)
        controller.prefetchClaudeCatalog(k, "claude-opus-5-5", true)
        runCurrent()
        assertEquals(1, api.catalogCalls)
        assertEquals(listOf(false), api.freshFlags)
    }
}
