package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class ChatBumpsTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() = Dispatchers.setMain(dispatcher)
    @After fun cleanup() = Dispatchers.resetMain()

    private class Pc : TestApi() {
        var rows = listOf(Chat("a", "A", app = "codex", updated = 2000), Chat("b", "B", app = "codex", updated = 1000))
        var cursor: String? = null
        var delivery = "accepted"
        var sends = 0
        var waitSend: CompletableDeferred<Unit>? = null
        val created = CompletableDeferred<JSONObject>()
        var modern = false
        override fun deskFeed(device: String, rows: Int, again: Boolean): Flow<DeskFrame> = flow {
            if (!modern) throw ServiceFailure(404)
            emit(DeskFrame("snapshot", JSONObject(DeskComputer.picture())))
            awaitCancellation()
        }
        override suspend fun chatList(device: String, app: String, query: String, cursor: String?, sort: String, status: String, groupDelegated: Boolean) =
            Page(rows, this.cursor, this.cursor != null)
        override suspend fun control(device: String, chat: String, fresh: Boolean) = Control(available = true)
        override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
            sends++
            waitSend?.await()
            return JSONObject().put("request_id", body.string("request_id")).put("delivery_state", delivery)
        }
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?) = when (route) {
            "chat/new" -> JSONObject().put("state", "dispatching")
            "chat/new/state" -> created.await()
            else -> JSONObject()
        }
    }

    private fun TestScope.reader(pc: Pc): ReaderViewModel {
        val vm = ReaderViewModel(TestStore(), now = { testScheduler.currentTime }) { pc }
        runCurrent()
        vm.connect("https://example.invalid"); runCurrent()
        vm.login("fixture", "test"); runCurrent()
        vm.select(pc.a); runCurrent()
        vm.live(true); runCurrent()
        return vm
    }

    private fun TestScope.send(vm: ReaderViewModel, pc: Pc) {
        vm.open(pc.rows.last()); runCurrent(); vm.live(true); runCurrent()
        vm.composer.edit("消息"); runCurrent(); vm.composer.send(); runCurrent()
        assertEquals(1, pc.sends)
        vm.back(); runCurrent(); vm.live(true); runCurrent()
    }

    private val job = NewJob("r", "codex", "", true, "", "第一句", body = "{}", pending = "{}")
    private fun made() = JSONObject().put("state", "accepted").put("id", "n").put("title", "新对话")
    private fun ids(vm: ReaderViewModel) = vm.state.value.chats.joinToString("") { it.id }

    @Test fun staleReturnsAndPollsYieldToNewerComputerTime() = runTest(dispatcher) {
        val pc = Pc()
        val vm = reader(pc)
        send(vm, pc)
        assertEquals("ba", ids(vm))
        advanceTimeBy(10_000); runCurrent()
        assertEquals("ba", ids(vm))
        pc.rows = listOf(pc.rows.first(), pc.rows.last().copy(updated = 1500, title = "电脑标题"))
        advanceTimeBy(10_000); runCurrent()
        assertEquals(pc.rows, vm.state.value.chats)
        vm.live(false)
    }

    @Test fun expiresWithoutAnotherRead() = runTest(dispatcher) {
        val pc = Pc().apply { delivery = "queued" }
        val vm = reader(pc)
        send(vm, pc); vm.live(false)
        advanceTimeBy(29_999); runCurrent()
        assertEquals("ba", ids(vm))
        advanceTimeBy(1); runCurrent()
        assertEquals(pc.rows, vm.state.value.chats)
    }

    @Test fun failedUnknownAndCreatedOrderStayUntouched() = runTest(dispatcher) {
        for (result in listOf("rejected", "unknown", "accepted")) {
            val pc = Pc().apply { delivery = result }
            val vm = reader(pc)
            if (result == "accepted") { vm.listDisplay(sort = "created"); runCurrent() }
            send(vm, pc)
            assertEquals(pc.rows, vm.state.value.chats)
            vm.live(false)
        }
    }

    @Test fun newChatOffPreviewSurvivesOldPageWithoutFakingAnotherPage() = runTest(dispatcher) {
        val pc = Pc()
        val vm = reader(pc)
        vm.jobs.submit(job); vm.openJob(job); runCurrent(); vm.live(true); runCurrent()
        assertEquals(job.preview, vm.state.value.chat?.id)
        vm.back(); runCurrent(); vm.live(true); runCurrent()
        pc.created.complete(made()); runCurrent()
        assertEquals(Screen.Chats, vm.state.value.screen)
        assertEquals("nab", ids(vm))
        pc.cursor = "next"
        advanceTimeBy(10_000); runCurrent()
        assertEquals("nab", ids(vm))
        assertEquals("next", vm.state.value.listCursor)
        pc.rows = pc.rows + Chat("n", "电脑标题", app = "codex", updated = 900)
        advanceTimeBy(10_000); runCurrent()
        assertEquals(pc.rows, vm.state.value.chats)
        vm.live(false)
    }

    @Test fun deskOwnsDefaultOrderButItsFilteredListCanMove() = runTest(dispatcher) {
        for (filtered in listOf(false, true)) {
            val pc = Pc().apply { modern = true }
            val vm = reader(pc)
            assertTrue(vm.desk.state.value.on)
            if (filtered) { vm.listDisplay(source = "codex"); runCurrent() }
            send(vm, pc)
            assertEquals(if (filtered) "ba" else "ab", ids(vm))
            assertEquals(listOf("one:codex:a"), vm.desk.state.value.book.order)
            vm.jobs.submit(job); pc.created.complete(made()); runCurrent()
            assertEquals(if (filtered) "nba" else "ab", ids(vm))
            vm.clearListFilters(); runCurrent()
            assertEquals(pc.rows, vm.state.value.chats)
            vm.live(false)
        }
    }

    @Test fun lateReceiptsCannotCrossDeviceOrQueryEvenWithIdenticalRows() = runTest(dispatcher) {
        for (switchPc in listOf(false, true)) {
            val pc = Pc().apply { waitSend = CompletableDeferred() }
            val vm = reader(pc)
            send(vm, pc)
            vm.jobs.submit(job); runCurrent()
            if (switchPc) vm.select(pc.b) else vm.searchChats("B")
            runCurrent()
            pc.waitSend!!.complete(Unit); pc.created.complete(made()); runCurrent()
            assertEquals(pc.rows, vm.state.value.chats)
            vm.live(false)
        }
    }

    @Test fun archiveDropsTheBumpAndNewChatNeverLeaksIntoSearch() = runTest(dispatcher) {
        val pc = Pc()
        val vm = reader(pc)
        send(vm, pc)
        vm.archive(vm.state.value.chats.first()); runCurrent()
        advanceTimeBy(10_000); runCurrent()
        assertEquals("a", ids(vm))
        vm.searchChats("A"); runCurrent()
        vm.jobs.submit(job); pc.created.complete(made()); runCurrent()
        assertEquals("a", ids(vm))
        vm.live(false)
    }

    @Test fun onlyMatchingNewRowsCanEnterAndTemporaryRowsReallyExpire() = runTest {
        val pc = Pc()
        val state = MutableStateFlow(ReaderState(scope = "mine", device = pc.a, chats = pc.rows,
            listSource = "claude,codex", listStatus = "running"))
        val bumps = ChatBumps(state, MutableStateFlow(DeskState()), backgroundScope) { testScheduler.currentTime }
        val owner = ChatKey("mine", pc.a.id, "@jobs", "all")
        val accepted = requireNotNull(bumps.creating(owner))
        accepted(job.copy(pending = made().put("app", "deepseek").toString()))
        assertEquals(pc.rows, state.value.chats)
        accepted(job.copy(pending = made().toString()))
        assertEquals("n", state.value.chats.first().id)
        advanceTimeBy(30_000); runCurrent()
        assertEquals(pc.rows, state.value.chats)
        state.value = state.value.copy(listStatus = "idle")
        assertNull(bumps.creating(owner))
    }

    @Test fun sameIdInAnotherAppOrLoginNeverTakesTheBump() = runTest {
        val pc = Pc()
        val rows = listOf(pc.rows.last().copy(app = "claude")) + pc.rows
        val state = MutableStateFlow(ReaderState(origin = "https://example.invalid", scope = "mine", device = pc.a, chats = rows))
        val bumps = ChatBumps(state, MutableStateFlow(DeskState()), backgroundScope) { testScheduler.currentTime }
        val key = ChatKey("mine", pc.a.id, "b", "codex")
        val late = requireNotNull(bumps.sending(key))
        state.value = state.value.copy(scope = "other")
        late()
        assertEquals(rows, state.value.chats)
        assertNull(bumps.sending(key))
        requireNotNull(bumps.sending(key.copy(scope = "other"))).invoke()
        assertEquals(listOf("codex:b", "claude:b", "codex:a"), state.value.chats.map(::chatKey))
    }

    @Test fun lateDeskSnapshotRestoresTheBaseWithoutWaitingForAPoll() = runTest {
        val pc = Pc()
        val state = MutableStateFlow(ReaderState(scope = "mine", device = pc.a, chats = pc.rows))
        val desk = MutableStateFlow(DeskState(device = pc.a.id))
        val bumps = ChatBumps(state, desk, backgroundScope) { testScheduler.currentTime }
        val key = ChatKey("mine", pc.a.id, "b")
        requireNotNull(bumps.sending(key)).invoke()
        runCurrent()
        assertEquals("b", state.value.chats.first().id)
        desk.value = desk.value.copy(offered = true, book = DeskBook(ready = true))
        runCurrent()
        assertEquals(pc.rows, state.value.chats)
        assertNull(bumps.sending(key))
    }
}
