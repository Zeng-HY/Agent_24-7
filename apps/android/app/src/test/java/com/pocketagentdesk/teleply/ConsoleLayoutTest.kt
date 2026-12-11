package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class ConsoleLayoutTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }

    private fun sample() = JSONObject("""{
        "revision":1,"rows":{"codex:a":{"id":"a","updated":1},"testing:b":{"id":"b","updated":2}},
        "pinned":["codex:a","","testing:b","codex:a","codex:c","codex:d"],
        "meta_cache":{"codex:c":{"title":"旧记录"}},"groups":[{"id":"g","items":["testing:b"]}]
    }""")

    @Test fun parseConsoleLayoutReturnsNullWithoutRowsOrRevision() {
        for (key in listOf("rows", "revision")) assertNull(parseConsoleLayout(sample().apply { remove(key) }))
        val layout = parseConsoleLayout(sample())!!
        assertEquals("未命名分组", layout.groups.single().name)
        assertEquals("codex", layout.rows.getValue("codex:a").app)
        assertEquals(4, layout.pinned.size)
    }

    @Test fun parseLayoutRevisionHandlesNumberNullAndMissing() {
        val status = JSONObject()
        assertNull(parseLayoutRevision(status))
        for (value in listOf(JSONObject.NULL, "3")) assertNull(parseLayoutRevision(status.put("layout_revision", value)))
        assertEquals(3L, parseLayoutRevision(status.put("layout_revision", 3)))
    }

    @Test fun buildLayoutSectionsRespectsManualAndUpdatedSort() {
        val layout = parseConsoleLayout(sample())!!
        fun rows(sort: String) = buildLayoutSections(layout.copy(pinnedSort = sort), "", "all", "all").first().items
        assertEquals("a", (rows("manual").first() as LayoutRow.Live).chat.id)
        val updated = rows("updated")
        assertEquals(listOf("b", "a"), updated.filterIsInstance<LayoutRow.Live>().map { it.chat.id })
        assertEquals(listOf("旧记录", "d"), updated.takeLast(2).map { (it as LayoutRow.Missing).title })
    }

    @Test fun buildLayoutSectionsHidesOnSearchOrStatusAndFiltersByApp() {
        val layout = parseConsoleLayout(sample())
        assertTrue(buildLayoutSections(layout, "a", "all", "all").isEmpty())
        assertTrue(buildLayoutSections(layout, "", "running", "all").isEmpty())
        val section = buildLayoutSections(layout, "", "all", "codex", setOf("codex:a")).single()
        assertTrue(section.isPinned)
        assertEquals(listOf("codex:c", "codex:d"), section.items.map { (it as LayoutRow.Missing).key })
    }

    @Test fun foldOverrideBeatsServerDefaultPerDevice() {
        val section = LayoutSection("g", "G", null, false, true, emptyList())
        val local = mapOf(layoutFoldKey("a", "g") to false)
        assertTrue(isLayoutSectionCollapsed(emptyMap(), "a", section))
        assertFalse(isLayoutSectionCollapsed(local, "a", section))
        assertTrue(isLayoutSectionCollapsed(local, "b", section))
    }

    @Test fun pinAndUnpinRequestBodiesMatchContract() {
        val chat = Chat("a", "", app = "codex", folder = "demo")
        val body = pinRequestBody(chat)
        assertEquals("move_item", body.getString("action"))
        assertEquals("codex:a", body.getString("key"))
        assertEquals("pinned", body.getString("target_kind"))
        assertEquals(0, body.getInt("index"))
        val meta = body.getJSONObject("meta")
        assertEquals(listOf("codex","a","新对话","demo"), listOf("app","id","title","folder").map(meta::getString))
        assertFalse(pinRequestBody(chat.copy(folder = "")).getJSONObject("meta").has("folder"))
        val unpin = unpinRequestBody(chat)
        assertEquals("unpin_item", unpin.getString("action"))
        assertEquals("codex:a", unpin.getString("key"))
        assertEquals(2, unpin.length())
    }

    private inner class LayoutApi : TestApi() {
        var reads = 0
        var post = sample().put("revision", 2)
        var failure: Exception? = null
        var readFailure = false
        var hold: CompletableDeferred<Unit>? = null
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            if (route != "console/layout") return JSONObject()
            failure?.let { throw it }
            if (body != null) return post
            if (readFailure) throw ServiceFailure(503)
            val revision = ++reads
            hold?.await()
            return sample().put("revision", revision)
        }
    }

    private fun TestScope.connected(api: LayoutApi): ReaderViewModel {
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid"); advanceUntilIdle()
        vm.login("fixture", "test"); advanceUntilIdle()
        vm.select(api.a); runCurrent()
        return vm
    }

    @Test fun pinUsesResponseRowsOrReloadsAndShowsErrorOnFailure() = runTest(dispatcher) {
        val api = LayoutApi()
        val vm = connected(api)
        val chat = Chat("a", "A", app = "codex")
        vm.setPinned(chat, true); runCurrent()
        assertEquals(1, api.reads)
        assertEquals(2L, vm.state.value.layout?.revision)
        assertEquals("已置顶", vm.state.value.notice)
        api.post = JSONObject()
        vm.setPinned(chat, false); runCurrent()
        assertEquals(2, api.reads)
        assertEquals("已取消置顶", vm.state.value.notice)
        for ((pin, detail, expected) in listOf(Triple(true, "电脑拒绝", "电脑拒绝"),
            Triple(true, "", "没置顶成功，请再试一次"), Triple(false, "", "没取消置顶成功，请再试一次"))) {
            api.failure = ServiceFailure(400, detail = detail)
            vm.setPinned(chat, pin); runCurrent()
            assertEquals(expected, vm.state.value.notice)
        }
    }

    @Test fun olderLayoutResponseArrivingLateIsDroppedAndResetClearsState() = runTest(dispatcher) {
        val api = LayoutApi()
        val gate = CompletableDeferred<Unit>()
        api.hold = gate
        val vm = connected(api)
        val chat = Chat("a", "A", app = "codex")
        api.post = JSONObject()
        api.hold = null
        vm.setPinned(chat, false); runCurrent()
        gate.complete(Unit); runCurrent()
        assertEquals(2L, vm.state.value.layout?.revision)
        api.readFailure = true
        vm.setPinned(chat, false); runCurrent()
        assertEquals(2L, vm.state.value.layout?.revision)
        assertEquals("已取消置顶", vm.state.value.notice)
        vm.notice(null)
        vm.select(api.b); advanceUntilIdle()
        fun cleared() {
            assertNull(vm.state.value.layout)
            assertNull(vm.state.value.layoutRevision)
        }
        cleared()
        assertNull(vm.state.value.notice)
        api.readFailure = false
        vm.select(api.a); advanceUntilIdle()
        assertNotNull(vm.state.value.layout)
        vm.logout(); advanceUntilIdle()
        cleared()
        vm.login("fixture", "test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        assertNotNull(vm.state.value.layout)
        vm.fixture(); cleared()
    }
}
