package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class ArchiveIsolationTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() = Dispatchers.setMain(dispatcher)
    @After fun cleanup() = Dispatchers.resetMain()

    private class Api : TestApi() {
        val calls = mutableListOf<Pair<String, String>>()
        val replies = mutableMapOf<Pair<String, String>, CompletableDeferred<JSONObject>>()
        var emptyB = false
        var titleA = "A"
        var app = "codex"
        fun hold(pc: Computer, route: String) = CompletableDeferred<JSONObject>().also { replies[pc.id to route] = it }
        fun restores() = calls.filter { it.second == "chat/unarchive" }.map { it.first }

        override suspend fun chats(device: String, query: String, cursor: String?) =
            Page(if (device == b.id && emptyB) emptyList() else listOf(Chat("same", if (device == a.id) titleA else "B", app=app)))

        override suspend fun detail(device: String, route: String, query: Map<String,String?>, body: JSONObject?): JSONObject {
            calls += device to route
            return replies.remove(device to route)?.await() ?: JSONObject()
        }
    }

    private fun TestScope.ready(api: Api): ReaderViewModel {
        val vm = ReaderViewModel(TestStore(), defaultOrigin="https://example.invalid") { api }
        runCurrent()
        vm.login("fixture","test")
        runCurrent()
        vm.select(api.a)
        runCurrent()
        assertEquals("A", vm.state.value.chats.single().title)
        return vm
    }

    @Test fun lateArchiveNeverRestoresAnARowOrRefreshesB() = runTest(dispatcher) {
        for (empty in listOf(true,false)) for (fail in listOf(true,false)) {
            val api = Api().apply { emptyB = empty }
            val vm = ready(api)
            val pending = api.hold(api.a,"chat/archive")
            val a = vm.state.value
            vm.archive(a.chats.single())
            runCurrent()
            assertEquals(setOf("codex:same"), vm.state.value.hidden)
            vm.select(api.b)
            runCurrent()
            val calls = api.calls.toList()
            vm.undoArchive()
            vm.archive(a.chats.single(), a.visit)
            if (fail) pending.completeExceptionally(IllegalStateException("old A")) else pending.complete(JSONObject())
            runCurrent()
            val b = vm.state.value
            assertEquals(if (empty) emptyList() else listOf("B"), b.chats.map { it.title })
            assertTrue(b.hidden.isEmpty())
            assertNull(b.undo)
            assertNull(b.notice)
            assertEquals(calls, api.calls)
            assertTrue(api.restores().isEmpty())
        }
    }

    @Test fun oldCompletionAndOldTapCannotUnblockOrUndoSameKeyOnB() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val first = api.hold(api.a,"chat/archive")
        vm.archive(vm.state.value.chats.single())
        runCurrent()
        val serial = vm.state.value.undo!!.serial
        vm.select(api.b)
        runCurrent()
        val second = api.hold(api.b,"chat/archive")
        vm.archive(vm.state.value.chats.single())
        runCurrent()
        first.complete(JSONObject())
        runCurrent()
        vm.undoArchive(serial)
        vm.dropUndo(serial)
        assertEquals("B", vm.state.value.undo!!.chat.title)
        vm.undoArchive()
        runCurrent()
        assertTrue(api.restores().isEmpty())
        second.complete(JSONObject())
        runCurrent()
        assertEquals(listOf(api.b.id), api.restores())
        assertEquals("B", vm.state.value.chats.single().title)
        assertTrue(vm.state.value.hidden.isEmpty())
    }

    @Test fun undoWaitingForArchiveCannotSendAfterAQuickRoundTrip() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val pending = api.hold(api.a,"chat/archive")
        val old = vm.state.value
        vm.archive(old.chats.single())
        runCurrent()
        vm.undoArchive()
        runCurrent()
        vm.select(api.b)
        runCurrent()
        api.titleA = "A2"
        vm.select(api.a)
        runCurrent()
        vm.archive(old.chats.single(),old.visit)
        pending.complete(JSONObject())
        runCurrent()
        assertTrue(api.restores().isEmpty())
        assertEquals("A2", vm.state.value.chats.single().title)
        assertNull(vm.state.value.undo)
        assertNull(vm.state.value.notice)
    }

    @Test fun lateUnarchiveCannotHideOrNotifyOnB() = runTest(dispatcher) {
        for (fail in listOf(true,false)) {
            val api = Api()
            val vm = ready(api)
            vm.archive(vm.state.value.chats.single())
            runCurrent()
            val pending = api.hold(api.a,"chat/unarchive")
            vm.undoArchive()
            runCurrent()
            assertEquals(listOf(api.a.id), api.restores())
            vm.select(api.b)
            runCurrent()
            val before = vm.state.value
            if (fail) pending.completeExceptionally(IllegalStateException("old A")) else pending.complete(JSONObject())
            runCurrent()
            assertEquals(before, vm.state.value)
            assertTrue(before.hidden.isEmpty())
            assertEquals("B", before.chats.single().title)
        }
    }

    @Test fun newLoginWithSameDeviceAndKeyRejectsOldFailureAndSheetRestore() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val old = vm.state.value
        val pending = api.hold(api.a,"chat/archive")
        vm.archive(old.chats.single())
        runCurrent()
        vm.logout()
        runCurrent()
        vm.login("another","test")
        runCurrent()
        api.titleA = "other account"
        vm.select(api.a)
        runCurrent()
        assertNotEquals(old.scope, vm.state.value.scope)
        vm.archive(vm.state.value.chats.single())
        runCurrent()
        val before = vm.state.value
        vm.restored(old.visit!!,"codex","same")
        pending.completeExceptionally(IllegalStateException("old account"))
        runCurrent()
        assertEquals(before, vm.state.value)
        assertEquals("other account", before.undo!!.chat.title)
        assertEquals(setOf("codex:same"), before.hidden)
    }

    @Test fun oldArchiveSheetCannotRestoreOnAnotherServiceWithTheSameDeviceId() = runTest(dispatcher) {
        val api = Api()
        val vm = ready(api)
        val old = vm.state.value.visit!!
        val pending = api.hold(api.a,"chat/archived")
        val read = async { vm.archiveCall(old,"chat/archived") }
        runCurrent()
        vm.connect("https://other.invalid")
        runCurrent()
        vm.select(api.a)
        runCurrent()
        val current = vm.state.value.visit!!
        assertNotEquals(old.origin, current.origin)
        assertEquals(old.device, current.device)
        pending.complete(JSONObject())
        runCurrent()
        assertTrue(read.isCancelled)
        val body = JSONObject().put("app","codex").put("id","same")
        val error = runCatching { vm.archiveCall(old,"chat/unarchive",body) }.exceptionOrNull()
        assertTrue(error is CancellationException)
        assertTrue(api.restores().isEmpty())
    }

    @Test fun supplementalRowsAndDelayedLayoutAreBoundToTheVisit() = runTest(dispatcher) {
        val api = Api().apply { emptyB = true }
        val vm = ready(api)
        val rows = JSONObject("""{"rows":{"codex:same":{"id":"same","app":"codex","folder":"A","children":[{"id":"child","title":"A child"}]}}}""")
        api.hold(api.a,"console/layout").complete(rows)
        vm.refreshLayout(true)
        runCurrent()
        val a = vm.state.value
        assertEquals("A child", a.currentLayoutRows.getValue("codex:same").children.single().title)
        assertTrue(a.copy(device=api.b).currentLayoutRows.isEmpty())
        val pending = api.hold(api.a,"console/layout")
        vm.refreshLayout(true)
        runCurrent()
        vm.select(api.b)
        runCurrent()
        assertTrue(vm.state.value.layoutRows.isEmpty())
        assertNull(vm.state.value.layout)
        assertEquals("",vm.state.value.layoutDevice)
        vm.select(api.a)
        runCurrent()
        pending.complete(rows)
        runCurrent()
        assertTrue(vm.state.value.layoutRows.isEmpty())
        assertNull(vm.state.value.layout)
    }

    @Test fun currentClaudeWaitsAndCurrentFailureReturnsTheRow() = runTest(dispatcher) {
        val api = Api().apply { app = "claude" }
        val vm = ready(api)
        val pending = api.hold(api.a,"chat/archive")
        vm.archive(vm.state.value.chats.single())
        runCurrent()
        assertTrue(vm.state.value.undo!!.waiting)
        vm.undoArchive()
        assertTrue(vm.state.value.chats.isEmpty())
        pending.completeExceptionally(IllegalStateException("refused"))
        runCurrent()
        assertNull(vm.state.value.undo)
        assertTrue(vm.state.value.hidden.isEmpty())
        assertEquals("A",vm.state.value.chats.single().title)
        assertTrue(vm.state.value.notice.orEmpty().contains("refused"))
        assertTrue(api.restores().isEmpty())
    }
}
