package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.coroutines.Continuation
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Only tests serve the three synthetic pages. The app always goes through the listed file ID. */
internal class PagedLogApi(private val base: ReadApi = FixtureApi()) : ReadApi by base {
    override fun forSource(app: String): ReadApi = this

    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
        if (route == "chat/files") return JSONObject("""{"items":[{"id":"fp-biglog","name":"big.log","path":"D:/demo/big.log","view":"text"}]}""")
        if (query["file"] != "fp-biglog") return base.detail(device, route, query, body)
        if (route == "file/meta") return JSONObject("""{"kind":"text","name":"big.log","state":"current","size":5242880,"v":"biglog-v1"}""")
        if (route != "file/text") return base.detail(device, route, query, body)
        val offset = (query["offset"] ?: "0").toLongOrNull()
        val (text, next) = when (offset) {
            0L -> "log 1\nlog 2\n" to 2_097_152L
            2_097_152L -> "log 3\nlog 4\n" to 4_194_304L
            4_194_304L -> "log 5\nlog 6" to null
            else -> throw ServiceFailure(400, detail = "这个位置读不了，请从头重新打开文件")
        }
        return JSONObject().put("text", text).put("offset", offset).put("next_offset", next ?: JSONObject.NULL)
            .put("total_size", 5_242_880L).put("lines", 2).put("truncated", next != null)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class TextPagingTest {
    private val fixture = PagedLogApi()
    private val file = JSONObject("""{"id":"fp-biglog","name":"big.log","view":"code"}""")
    private fun TestScope.open(api: ReadApi = fixture): WorkspaceController {
        val controller = WorkspaceController(this, TestStore())
        controller.bind(ChatKey("scope", "a".repeat(32), "file-preview", "codex"), api, true)
        runCurrent()
        controller.file(file)
        runCurrent()
        return controller
    }

    private fun withTextReply(transform: suspend (String?, JSONObject) -> JSONObject): ReadApi =
        object : ReadApi by fixture {
            override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
                val result = fixture.detail(device, route, query, body)
                return if (route == "file/text") transform(query["offset"], result) else result
            }
        }

    @Test fun loadsThreeChunksToCompletionAndAccumulatesLineNumbers() = runTest {
        val c = open()
        for (count in 1..3) {
            val tp = c.state.value.textPaging
            assertEquals(count, tp.chunks.size)
            assertEquals(2 * count - 1, tp.chunks.last().startLine)
            if (count < 3) { c.loadNextTextChunk(); runCurrent() }
        }
        val tp = c.state.value.textPaging
        assertNull(tp.nextOffset)
        assertEquals("已加载全部内容", tp.barModel().text)
        assertNull(tp.barModel().button)
    }

    @Test fun legacyResponseWithoutNextOffsetKeepsPagingInactive() = runTest {
        for (missing in listOf(true, false)) {
            val c = open(withTextReply { _, reply -> reply.apply {
                if (missing) remove("next_offset") else put("next_offset", JSONObject.NULL)
            } })
            assertEquals("log 1\nlog 2\n", c.state.value.result)
            assertFalse(c.state.value.textPaging.active)
            assertEquals(TextPagingBarMode.Hidden, c.state.value.textPaging.barModel().mode)
        }
    }

    @Test fun offset400ShowsReopenMessageAndOtherErrorRetriesSameOffset() = runTest {
        val offsets = mutableListOf<String>()
        val c = open(withTextReply { offset, reply ->
            if (offset != null) {
                offsets.add(offset)
                when (offsets.size) {
                    1 -> throw ServiceFailure(400)
                    2 -> throw java.io.IOException("网络中断")
                }
            }
            reply
        })
        c.loadNextTextChunk(); runCurrent()
        assertEquals("这个位置读不了，请从头重新打开文件", c.state.value.textPaging.barModel().text)
        assertEquals("从头打开", c.state.value.textPaging.barModel().button)
        c.reloadCurrentFile(); runCurrent()
        c.loadNextTextChunk(); runCurrent()
        assertEquals("再试一次", c.state.value.textPaging.barModel().button)
        c.loadNextTextChunk(); runCurrent()
        assertEquals(List(3) { "2097152" }, offsets)
        assertEquals(2, c.state.value.textPaging.chunks.size)
    }

    @Test fun softLimitAtTenMegabytesStopsFurtherLoading() = runTest {
        var requests = 0
        val c = open(withTextReply { _, reply ->
            requests++
            reply.put("next_offset", 10485760L)
        })
        assertEquals("已加载 10 MB，后面的内容请保存文件后查看", c.state.value.textPaging.barModel().text)
        assertNull(c.state.value.textPaging.barModel().button)
        c.loadNextTextChunk(); runCurrent()
        assertEquals(1, requests)
    }

    @Test fun concurrentClickWhileLoadingDoesNotDuplicateAndLeavingDropsReply() = runTest {
        var requests = 0
        lateinit var release: Continuation<Unit>
        val c = open(withTextReply { offset, reply ->
            if (offset != null) {
                requests++
                suspendCoroutine<Unit> { release = it }
            }
            reply
        })
        c.loadNextTextChunk()
        c.loadNextTextChunk()
        runCurrent()
        assertEquals(1, requests)
        assertTrue(c.state.value.textPaging.loadingMore)
        c.close()
        release.resume(Unit)
        runCurrent()
        assertNull(c.state.value.pane)
        assertEquals(TextPagingState(), c.state.value.textPaging)
    }

    @Test fun madeFileUsesListedIdAndKeepsTheOwnerForEveryPage() = runTest {
        val seen = mutableListOf<String?>()
        val owner = ChatKey("scope", "a".repeat(32), "owned", "codex")
        val api = object : ReadApi by fixture {
            override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
                if (route == "file/text") {
                    assertEquals(owner.device, device)
                    assertEquals(owner.app, query["app"])
                    assertEquals(owner.chat, query["id"])
                    assertEquals("fp-biglog", query["file"])
                    seen.add(query["offset"])
                }
                return fixture.detail(device, route, query, body)
            }
        }
        val c = WorkspaceController(this, TestStore())
        c.bind(owner, api, true)
        runCurrent()
        val made = DeskMade("big.log", "D:/demo/big.log", "text", open = true)
        c.openMade(owner, made) { false }
        runCurrent()
        assertNull(c.state.value.pane)
        c.openMade(owner, made) { true }
        runCurrent()
        c.loadNextTextChunk()
        runCurrent()
        assertEquals(listOf(null, "2097152"), seen)
        assertTrue(JSONObject(c.state.value.data).getBoolean("linked"))
        assertEquals(2, c.state.value.textPaging.chunks.size)
    }

    @Test fun longLineContinuesWithoutAnExtraLineAndMissingLineCountFallsBackToText() = runTest {
        val c = open(withTextReply { offset, reply ->
            reply.remove("lines")
            reply.put("text", if (offset == null) "前半" else "后半\n第二行\n")
        })
        c.loadNextTextChunk(); runCurrent()
        val tp = c.state.value.textPaging
        assertEquals(1, tp.chunks.last().startLine)
        assertEquals(2, tp.totalLines)
        assertEquals("前半后半\n第二行\n", tp.chunks.joinToString("") { it.text })
    }

    @Test fun repeatedOffsetDoesNotAppendTheSamePage() = runTest {
        val c = open(withTextReply { offset, reply ->
            if (offset != null) reply.put("next_offset", offset.toLong())
            reply
        })
        c.loadNextTextChunk(); runCurrent()
        assertEquals(1, c.state.value.textPaging.chunks.size)
        assertEquals(TextPagingBarMode.Error400, c.state.value.textPaging.barModel().mode)
    }

    @Test fun fixtureBigLogRejectsInvalidOffsetWith400() = runTest {
        try {
            fixture.detail("device", "file/text", mapOf("file" to "fp-biglog", "offset" to "123"))
            fail("expected invalid offset failure")
        } catch (e: ServiceFailure) {
            assertEquals(400, e.status)
            assertEquals("这个位置读不了，请从头重新打开文件", e.detail)
        }
    }
}
