package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class ListRevisionTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }

    private class Api(val pushed: Boolean = false) : TestApi() {
        var revision: Any? = 10L
        var title = "old"
        var failNext = false
        var gate: CompletableDeferred<Unit>? = null
        val checks = mutableListOf<String>()
        val reads = mutableListOf<Pair<String, String?>>()

        override fun deskFeed(device: String, rows: Int, again: Boolean) = flow {
            if (!pushed) throw ServiceFailure(404)
            delay(500)
            emit(DeskFrame("snapshot", JSONObject("""{"run":"test","seq":1,"rows":[]}""")))
            awaitCancellation()
        }

        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            if (route != "status") return super.detail(device, route, query, body)
            assertEquals(mapOf("list" to "1"), query)
            checks += device
            return JSONObject().put("list_revision", revision)
        }

        override suspend fun chatList(device: String, app: String, query: String, cursor: String?, sort: String,
                                      status: String, groupDelegated: Boolean): Page<Chat> {
            reads += query to cursor
            val page = if (cursor == null) Page(listOf(Chat("head", title, updated = 10)), "first", true)
                else Page(listOf(Chat("tail", device, updated = 1)), "second", true)
            gate?.let { gate = null; withContext(NonCancellable) { it.await() } }
            if (failNext) { failNext = false; throw ServiceFailure(503) }
            return page
        }
    }

    private fun TestScope.ready(api: Api): ReaderViewModel {
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid"); advanceUntilIdle()
        vm.login("fixture", "test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        api.reads.clear()
        vm.live(true); runCurrent()
        return vm
    }

    private fun TestScope.tick(ms: Long) { advanceTimeBy(ms); runCurrent() }

    @Test fun changedRevisionRetriesFailedReadAndKeepsLaterPages() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        try {
            vm.moreChats(); runCurrent()
            api.title = "fresh"; api.revision = 11L; api.failNext = true
            tick(3000)
            assertEquals("old", vm.state.value.chats.first().title)
            assertNull(vm.state.value.error)
            tick(3000)
            assertEquals(listOf("fresh", api.a.id), vm.state.value.chats.map { it.title })
            assertEquals("second", vm.state.value.listCursor)
            assertTrue(vm.state.value.listMore)
            tick(3000)
            assertEquals(listOf("first", null, null), api.reads.map { it.second })
            assertEquals(4, api.checks.size)
        } finally { vm.live(false) }
    }

    @Test fun busyListRetriesAfterOneSecondWithoutLosingRevision() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val gate = CompletableDeferred<Unit>()
        try {
            api.gate = gate
            vm.moreChats(); runCurrent()
            api.revision = 11; api.title = "new"
            tick(3000)
            assertEquals(1, api.checks.size)
            gate.complete(Unit); tick(999)
            assertEquals("old", vm.state.value.chats.first().title)
            tick(1)
            assertEquals("new", vm.state.value.chats.first().title)
        } finally { gate.complete(Unit); vm.live(false) }
    }

    @Test fun noNumericRevisionFallsBackToTenSecondsAndStopsInBackground() = runTest(dispatcher) {
        val api = Api().apply { revision = null }
        val vm = ready(api)
        try {
            api.revision = "11"; tick(3000)
            api.revision = "12"; tick(6999)
            assertTrue(api.reads.isEmpty())
            tick(1)
            assertEquals(1, api.reads.size)
            vm.live(false)
            val count = api.checks.size
            tick(20000)
            assertEquals(count, api.checks.size)
            assertEquals(1, api.reads.size)
        } finally { vm.live(false) }
    }

    @Test fun identicalSearchBeatsLateTenSecondPoll() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val gate = CompletableDeferred<Unit>()
        try {
            vm.searchChats("same"); runCurrent()
            api.gate = gate
            tick(10000)
            api.title = "new"
            vm.searchChats("same"); runCurrent()
            assertEquals(List(3) { "same" to null }, api.reads)
            assertEquals("new", vm.state.value.chats.single().title)
            gate.complete(Unit); runCurrent()
            assertEquals("new", vm.state.value.chats.single().title)
        } finally { gate.complete(Unit); vm.live(false) }
    }

    @Test fun supersededRevisionReadDoesNotAdvanceBaseline() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val gate = CompletableDeferred<Unit>()
        try {
            tick(6000)
            api.gate = gate; api.revision = 11
            tick(3000) // The revision read stalls just before the ten-second fallback.
            assertEquals(1, api.reads.size)
            api.title = "fallback"
            tick(1000)
            gate.complete(Unit); runCurrent()
            assertEquals("fallback", vm.state.value.chats.single().title)
            api.title = "retried"
            tick(3000)
            assertEquals("retried", vm.state.value.chats.single().title)
            tick(3000)
            assertEquals(3, api.reads.size)
        } finally { gate.complete(Unit); vm.live(false) }
    }

    @Test fun lateRevisionPageCannotCrossDevicesOrConsumeNewBaseline() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val gate = CompletableDeferred<Unit>()
        try {
            api.gate = gate; api.revision = 11
            tick(3000)
            assertEquals(1, api.reads.size)
            api.title = "B"; api.revision = 50
            vm.select(api.b); runCurrent(); vm.live(true); runCurrent()
            gate.complete(Unit); runCurrent()
            assertEquals("B", vm.state.value.chats.single().title)
            assertEquals(2, api.reads.size)
            assertEquals(api.b.id, api.checks.last())
            api.title = "B2"; api.revision = 51
            tick(3000)
            assertEquals("B2", vm.state.value.chats.single().title)
        } finally { gate.complete(Unit); vm.live(false) }
    }

    @Test fun pushedDeskOnlyChecksRevisionsWhileFiltered() = runTest(dispatcher) {
        val api = Api(pushed = true)
        val vm = ready(api)
        try {
            tick(60000)
            assertTrue(vm.desk.state.value.on)
            assertTrue(api.checks.isEmpty())
            assertTrue(api.reads.isEmpty())
            tick(500)
            assertEquals(1, api.reads.size)
            vm.searchChats("term"); runCurrent()
            assertEquals(1, api.checks.size)
            api.revision = 11; api.title = "fresh"
            tick(3000)
            assertEquals("fresh", vm.state.value.chats.single().title)
            assertEquals("term", api.reads.last().first)
            vm.clearListFilters(); runCurrent()
            val reads = api.reads.size
            tick(12000)
            assertEquals(2, api.checks.size)
            assertEquals(reads, api.reads.size)
        } finally { vm.live(false) }
    }
}
