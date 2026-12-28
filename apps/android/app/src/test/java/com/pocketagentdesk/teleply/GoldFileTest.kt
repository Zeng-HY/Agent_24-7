package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class GoldFileTest {
    private val pc = "a".repeat(32)
    private val a = DeskItem("codex:same", "codex", "甲")
    private val b = DeskItem("claude:same", "claude", "乙")
    private val file = DeskMade("成品.txt", "D:/项目/成品.txt", "text", open = false)
    private val more = DeskMade("项目", "D:/项目", "more", count = 3, n = 1)
    private val first = DeskRecord(a.key, a.app, a.id, state = "done", turn = "one", ended = 20, made = listOf(file, more))
    private val second = DeskRecord(b.key, b.app, b.id, state = "done", turn = "two", ended = 10, made = listOf(file))
    private val owner = ChatKey("s", pc, "same", "codex")
    private val row = DeskRow("group", "object", "同名", false, 2, 20, 2, listOf(a,b))
    private val state = DeskState(pc, true, book = DeskBook(ready = true, live = mapOf(a.key to first, b.key to second), rows = mapOf(row.id to row)))

    @Test fun snapshotPreservesWireIndicesAndLargeSizesAndChangeClearsOldResults() {
        val json = """{"key":"codex:same","v":1,"state":"done","seen":false,"made":[null,{"kind":"text"},
            {"kind":"picture","name":"图.png","path":"C:/图.png","size":5000000000,"open":true},
            {"kind":"code","name":"run.py","path":"C:/run.py","open":false},
            {"kind":"more","name":"项目","path":"D:/项目","count":3}]}"""
        val snap = DeskBook().take(DeskFrame("snapshot", JSONObject(DeskComputer.picture(json))), 0)
        val record = snap.live.getValue(a.key)
        assertEquals(listOf(2,3,4), record.made.map { it.n })
        assertEquals(5000000000L, record.made.first().size)
        assertTrue(record.made.first().open)
        assertFalse(record.made[1].open)
        assertEquals(more.copy(n = 4), record.made.last())
        val seen = DeskClicks(seen = setOf(a.key)).over(record)
        assertTrue(seen.seen)
        assertEquals(record.made, seen.made)
        val next = snap.take(DeskFrame("change", JSONObject("""{"seq":2,"put":[{"key":"codex:same","v":2,"state":"running"}]}""")), 0)
        assertTrue(next.live.getValue(a.key).made.isEmpty())
    }

    @Test fun readFilesKeepTheirOwnersEvenWithIdenticalNamesPathsAndConversationIds() {
        val files = state.homeFiles(a, first, "s", emptySet())
        assertEquals(listOf("codex", "codex", "claude"), files.map { it.owner.app })
        assertEquals(4L, remainingFiles(files))
        assertEquals(owner.copy(app = "claude"), files.last().owner)
        assertEquals(1, state.homeFiles(b, second, "s", emptySet()).size)
        assertEquals(2, state.homeFiles(a, first, "s", setOf(b.key)).size)
        assertTrue(state.homeFiles(a, second, "s", emptySet()).isEmpty())
        assertTrue(first.copy(id = "other").targets(a, "s", pc).isEmpty())
        assertTrue(files.last().current(state))
        assertFalse(files.last().current(state.copy(device = "other")))
        assertFalse(files.last().current(state.copy(book = state.book.copy(live = mapOf(b.key to second.copy(turn = "new"))))))
    }

    @Test fun onlyMatchingPathsLeaveTheLastAnswersStrip() {
        val refs = listOf(FileRef("1", path = "d:\\项目\\成品.txt"), FileRef("2", path = "D:/别处/成品.txt"), FileRef("3"))
        assertSame(refs, refs.withoutMade(emptyList()))
        assertEquals(refs.drop(1), refs.withoutMade(first.made))
        val ambiguous = refs + refs.first().copy(id = "not-the-same-id")
        assertEquals(ambiguous, ambiguous.withoutMade(first.made))
        val names = listOf(FileRef("upper", path = "/docs/A.pdf"), FileRef("lower", path = "/docs/a.pdf"))
        assertEquals(names.drop(1), names.withoutMade(listOf(file.copy(path = "/docs/A.pdf"))))
        assertNull(listedMadeFile(refs.map { it.toJson() }, "D:/项目/.成品.txt"))
        assertNull(listedMadeFile(refs.map { it.toJson() }, "成品.txt"))
        assertNull(listedMadeFile(listOf(refs[0].toJson(), refs[0].toJson()), file.path))
    }

    private class FilesApi : TestApi() {
        val calls = mutableListOf<Pair<String, Map<String,String?>>>()
        var gate: CompletableDeferred<Unit>? = null
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            calls += route to query
            assertNull(body)
            return when (route) {
                "chat/files" -> {
                    gate?.await()
                    JSONObject("""{"items":[{"id":"wrong","path":"D:/别处/成品.txt"},{"id":"right","path":"d:/项目/成品.txt","name":"成品.txt"}]}""")
                }
                "file/meta" -> JSONObject("""{"kind":"text","size":3}""")
                "file/text" -> JSONObject("""{"text":"abc"}""")
                else -> error(route)
            }
        }
    }

    @Test fun onlyOneCurrentAnswerPathCanSupplyTheResultId() {
        val ref = FileRef("doc-id", path = "d:\\项目\\成品.txt")
        val other = ref.copy(id = "other", path = "D:/其他/成品.txt")
        val answer = Message("m", "assistant", "已导出", files = listOf(other, ref))
        assertEquals(ref, file.answerReference(answer))
        assertNull(file.answerReference(answer.copy(role = "user")))
        assertNull(file.answerReference(answer.copy(files = listOf(other))))
        assertNull(file.answerReference(answer.copy(files = listOf(ref, ref.copy(id = "conflict")))))
        assertNull(file.answerReference(answer.copy(files = listOf(ref.copy(id = "")))))
        assertNull(file.copy(path = "/report/A.pdf").answerReference(answer.copy(files = listOf(ref.copy(path = "/report/a.pdf")))))
        assertNull(file.copy(kind = "more").answerReference(answer))
    }

    @Test fun matchingResultUsesTheAnswerIdEvenWhenTheFullListIsBlocked() = runTest {
        val api = FilesApi().apply { gate = CompletableDeferred() }
        val ws = WorkspaceController(backgroundScope, TestStore())
        ws.bind(owner, api, false)
        runCurrent()
        val doc = file.copy(name = "报告.pdf", path = "D:/交付/报告.pdf", kind = "pdf")
        val ref = FileRef("pdf-id", name = doc.name, path = "d:\\交付\\报告.pdf", kind = "pdf", view = "pdf")
        val answer = Message("m", "assistant", "已导出", files = listOf(ref))
        ws.openMade(owner.copy(app = "claude"), doc, answer) { true }
        ws.openMade(owner, doc, answer) { false }
        runCurrent()
        assertTrue(api.calls.isEmpty())
        ws.openMade(owner, doc, answer) { true }
        runCurrent()
        assertEquals("file", ws.state.value.pane)
        assertNull(ws.state.value.resolvingFile)
        assertEquals(listOf("file/meta", "file/text"), api.calls.map { it.first })
        assertTrue(api.calls.all { it.second["file"] == ref.id && "path" !in it.second })
    }

    @Test fun repeatedTapDoesNotRestartTheLookupOrReplaceTheNewerPreview() = runTest {
        val api = FilesApi().apply { gate = CompletableDeferred() }
        val ws = WorkspaceController(backgroundScope, TestStore())
        ws.bind(owner, api, false)
        runCurrent()
        repeat(2) { ws.openMade(owner, file) { true }; runCurrent() }
        assertEquals(file.path, ws.state.value.resolvingFile)
        assertEquals(listOf("chat/files"), api.calls.map { it.first })
        ws.openAnswerFile(FileRef("other", name = "另一个文件.txt", path = "D:/other.txt"))
        runCurrent()
        api.gate!!.complete(Unit)
        runCurrent()
        assertNull(ws.state.value.resolvingFile)
        assertEquals(listOf("other"), api.calls.filter { it.first == "file/meta" }.map { it.second["file"] })
    }

    @Test fun desktopRestrictedFileUsesListedIdAndMoreOpensConversationFiles() = runTest {
        val api = FilesApi()
        val ws = WorkspaceController(backgroundScope, TestStore())
        ws.bind(owner, api, false)
        runCurrent()
        ws.openMade(owner.copy(app = "claude"), file) { true }
        assertTrue(api.calls.isEmpty())
        ws.openMade(owner, file) { true }
        runCurrent()
        assertEquals("file", ws.state.value.pane)
        assertEquals("abc", ws.state.value.result)
        assertEquals(listOf("chat/files","file/meta","file/text"), api.calls.map { it.first })
        assertTrue(api.calls.all { it.second["app"] == "codex" && it.second["id"] == "same" && "path" !in it.second })
        assertEquals("right", api.calls[1].second["file"])
        ws.close()
        ws.openMade(owner, more) { true }
        runCurrent()
        assertEquals("files", ws.state.value.pane)
        assertEquals("chat/files", api.calls.last().first)
    }

    @Test fun delayedListingCannotOpenAfterLeavingAndReturningOrAfterANewTurn() = runTest {
        val api = FilesApi()
        val ws = WorkspaceController(backgroundScope, TestStore())
        ws.bind(owner, api, false)
        runCurrent()
        for (changePage in listOf(true, false)) {
            var current = true
            val gate = CompletableDeferred<Unit>()
            api.gate = gate
            ws.openMade(owner, file) { current }
            runCurrent()
            if (changePage) {
                ws.bind(owner.copy(app = "claude"), api, false)
                ws.bind(owner, api, false)
            } else current = false
            gate.complete(Unit)
            runCurrent()
            assertNull(ws.state.value.pane)
            assertTrue(api.calls.all { it.first == "chat/files" })
        }
    }
}
