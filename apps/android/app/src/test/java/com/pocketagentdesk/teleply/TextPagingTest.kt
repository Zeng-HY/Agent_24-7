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

@OptIn(ExperimentalCoroutinesApi::class)
class TextPagingTest {
    private val fixture = FixtureApi()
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
