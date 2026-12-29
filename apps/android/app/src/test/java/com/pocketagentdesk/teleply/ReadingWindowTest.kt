package com.pocketagentdesk.teleply

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.Text
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.flow.onEach
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ReadingWindowTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val sent = CopyOnWriteArrayList<JSONObject>()
    private val move = "搬家清单"
    private val paper = "毕业论文参考文献"
    private val trip = "日本行程第三天改奈良"
    private val window get() = compose.onNodeWithTag("reading-details")
    private val rail get() = compose.onNodeWithTag("reading-permission")
    private val confirm get() = compose.onNodeWithTag("reading-permission-confirm")
    private val search get() = compose.onNodeWithContentDescription("搜索子任务")

    private inner class Sample(private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = Sample(real.forSource(app))

        // The temporary directory only lists ten recent threads. Bring the large family into that list.
        override fun deskFeed(device: String, rows: Int, again: Boolean) = real.deskFeed(device, rows, again).onEach { frame ->
            frame.data.rows("rows") { it }.find { it.string("id") == "thread:codex:move" }?.put("at", System.currentTimeMillis())
        }

        override suspend fun desk(device: String, route: String, query: Map<String, String?>, body: JSONObject?): DeskReply {
            if (route == "set") sent += JSONObject(requireNotNull(body).toString())
            val reply = real.desk(device, route, query, body)
            if (route == "choices" && query["key"] == "codex:move") {
                reply.data.getJSONObject("model").getJSONArray("options").getJSONObject(0).put("speeds",
                    JSONArray().put(JSONObject().put("value", PlainSpeed)).put(JSONObject().put("value", "fast")))
                reply.data.getJSONObject("permission").getJSONArray("options").put(
                    JSONObject().put("value", "full").put("label", "完全访问").put("danger", true).put("hint", "可修改所有文件"))
            }
            return reply
        }
    }

    private fun ready(stage: SampleStage, id: String) {
        compose.waitUntil(10000) {
            val s = stage.vm.state.value
            s.chat?.id == id && !s.busy && stage.vm.composer.state.value.ready
        }
        compose.waitForIdle()
    }

    private fun panel() {
        compose.onNodeWithTag("reading-window").performClick()
        window.assertIsDisplayed()
    }

    private fun open(theme: String = "light", title: String = move): SampleStage {
        val stage = SampleStage(compose, theme) { Sample() }
        stage.open()
        compose.onNodeWithContentDescription("打开导航").performClick()
        compose.onNode(hasScrollToIndexAction() and hasAnyAncestor(hasTestTag("left-list"))).performScrollToNode(hasText(title))
        compose.onNode(hasText(title) and hasAnyAncestor(hasTestTag("left-list"))).performClick()
        ready(stage, if (title == move) "move" else "paper")
        panel()
        compose.waitUntil(10000) { stage.vm.desk.state.value.menus.containsKey(if (title == move) "codex:move" else "claude:paper") }
        compose.waitForIdle()
        return stage
    }

    @Test fun statusPrecedence() {
        val record = DeskRecord("a:one", "a", "one", stopping = true)
        assertEquals(StateMark.Checking, readingMark("idle", record.copy(unverified = true), false))
        assertEquals(StateMark.Checking, readingMark("done", record.copy(stopUnconfirmed = true), false))
        for (state in listOf("running", "waiting")) assertEquals(StateMark.Checking, readingMark(state, record, true))
        assertEquals(StateMark.Stopping, readingMark("waiting", record, false))
        assertEquals(StateMark.Waiting, readingMark("waiting", null, false))
        assertEquals(StateMark.Running, readingMark("running", null, false))
        assertEquals(StateMark.Failed, readingMark("failed", null, true))
        assertEquals(StateMark.Stopped, readingMark("stopped", null, false))
        assertEquals(StateMark.Done, readingMark("idle", null, true))
    }

    @Test fun localDays() {
        val zone = ZoneId.of("Asia/Taipei")
        val today = Instant.parse("2026-12-29T06:20:00Z").toEpochMilli()
        val day = 86400000L
        val later = today + 321 * 60000L
        val clock = DateTimeFormatter.ofPattern("HH:mm").withZone(zone)
        fun span(a: Long, b: Long, zh: Boolean = true) = readingSpan(a, b, today, zone, zh) { clock.format(Instant.ofEpochMilli(it)) }
        assertEquals("14:20–19:41", span(today, later))
        assertEquals("12月28日 14:20–19:41", span(today - day, later - day))
        assertEquals("12月27日 14:20–12月28日 19:41", span(today - 2 * day, later - day))
        assertEquals("12月28日 14:20–19:41", span(today - day, later))
        assertEquals("14:20", span(today, 0))
        assertEquals("19:41", span(0, later))
        assertEquals("", span(0, 0))
        assertEquals("Dec 28 14:20–19:41", span(today - day, later - day, false))
    }

    @Test fun prioritiesThenRecency() {
        val tasks = listOf("waiting", "running", "idle", "failed", "done").mapIndexed { i, state ->
            RelatedTask(Chat("$i", state, status = state, updated = i + 1L), null)
        }
        assertEquals(listOf("0", "1", "4", "3"), firstTasks(tasks.reversed(), DeskState()).map { it.chat.id })
        assertEquals("0", firstTasks(tasks, DeskState(), 1).single().chat.id)
        val record = DeskRecord(tasks[2].key, "", "2", stopping = true)
        val live = mapOf(record.key to record, tasks[3].key to record.copy(key = tasks[3].key, unverified = true))
        val desk = DeskState(offered = true, book = DeskBook(ready = true, live = live))
        assertEquals(listOf("0", "3", "2", "1"), firstTasks(tasks, desk).map { it.chat.id })
    }

    @Test fun previewFullListAndParent() {
        val stage = open()
        stage.shot("lane-window-light")
        for (title in listOf("比三家搬家公司", "退房交接", "宽带移机", "水电燃气过户")) {
            compose.onNodeWithText(title).assertIsDisplayed().assertHasClickAction()
        }
        compose.onNodeWithText("旧沙发卖掉还是扔掉").assertDoesNotExist()
        compose.onNodeWithTag("reading-subtasks").assert(hasText("10"))
        search.assertIsDisplayed()
        compose.onNodeWithText("查看全部").performClick()
        compose.onNodeWithTag("reading-subtask-list").assertIsDisplayed()
        compose.onNodeWithText("退房交接").performClick()
        ready(stage, "move1")
        window.assertDoesNotExist()
        panel()
        stage.shot("lane-window-child")
        compose.onNodeWithText(move).performClick()
        ready(stage, "move")
        window.assertDoesNotExist()
        panel()
        search.performClick()
        compose.onNodeWithContentDescription("关闭搜索").assertExists()
        compose.onNode(hasSetTextAction()).performTextInput("搬一次家")
        compose.waitUntil(10000) { compose.onAllNodesWithText("搬一次家要花多少钱").fetchSemanticsNodes().isNotEmpty() }
    }

    @Test fun previewOpensChildDirectly() {
        val stage = open()
        compose.onNodeWithText("比三家搬家公司").performClick()
        ready(stage, "move0")
        window.assertDoesNotExist()
        panel()
        compose.onNodeWithText(move).assertHasClickAction()
        compose.onNodeWithTag("reading-subtasks").assertDoesNotExist()
    }

    @Test fun shortListAndOtherConversation() {
        val stage = open(title = paper)
        compose.onNodeWithTag("reading-subtasks").assert(hasText("2"))
        compose.onNodeWithText("查看全部").assertDoesNotExist()
        search.assertDoesNotExist()
        compose.onNodeWithText("第三章延期的邮件").assertHasClickAction()
        compose.onNodeWithText("第二章图表编号").assertHasClickAction()
        compose.onNodeWithText("其他对话").assertExists()
        compose.onNodeWithText(trip).assert(hasContentDescription(StateMark.Waiting.words)).performClick()
        ready(stage, "trip")
        window.assertDoesNotExist()
        panel()
        compose.onAllNodesWithText(trip).assertCountEquals(1)
        compose.onNodeWithText(trip).assertHasNoClickAction()
    }

    @Test fun geometryAndDark() {
        val stage = open("dark")
        stage.shot("lane-window-dark")
        val left = window.fetchSemanticsNode().boundsInRoot.left
        val density = compose.density.density
        assertEquals(64f, left / density, .6f)
        for (name in listOf(move, "家里", "Standard", "先问我", "对话文件")) {
            val rect = compose.onNode(hasText(name) and hasAnyAncestor(hasTestTag("reading-details")),
                useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            assertEquals(name, 54f, (rect.left - left) / density, .6f)
        }
        val logo = compose.onNode(hasContentDescription(sourceName("codex")) and hasAnyAncestor(hasTestTag("reading-details")))
            .fetchSemanticsNode().boundsInRoot
        assertEquals(31f, (logo.center.x - left) / density, .6f)
    }

    @Test fun large() {
        RuntimeEnvironment.setFontScale(1.6f)
        val stage = open()
        stage.shot("lane-window-large")
        assertEquals(1.6f, compose.activity.resources.configuration.fontScale, .01f)
        compose.onNodeWithText("查看全部").performScrollTo().assertIsDisplayed()
    }

    @Test fun modelSpeedEffortAndPermissions() {
        val stage = open()
        fun checkSet(n: Int, field: String, value: String, dangerous: Boolean = false) {
            compose.waitUntil(10000) { sent.size >= n }
            val message = sent[n - 1]
            assertEquals("codex:move", message.string("key"))
            assertEquals(value, message.string(field))
            assertEquals(dangerous, message.optBoolean("confirmed"))
        }
        compose.onNodeWithTag("reading-fast").performClick()
        checkSet(1, "speed", "fast")
        compose.onNodeWithTag("reading-effort").performTouchInput { swipeRight(startX = width * .2f, endX = width * .99f) }
        checkSet(2, "effort", "ultra")
        compose.onNodeWithText("Standard").performClick()
        stage.shot("lane-window-models")
        window.performTouchInput { swipeUp() }
        compose.onNodeWithText(paper).assertIsDisplayed()
        compose.onNodeWithText("Mini").performScrollTo().performClick()
        checkSet(3, "model", "mini")
        assertEquals("medium", sent[2].string("effort"))
        assertEquals(PlainSpeed, sent[2].string("speed"))
        compose.onNodeWithText("Standard").assertDoesNotExist()
        rail.performTouchInput { swipeRight(startX = width * .15f, endX = width * .5f) }
        window.assertIsDisplayed()
        checkSet(4, "permission", "workspace")
        fun danger() {
            rail.performSemanticsAction(SemanticsActions.SetProgress) { it(2f) }
            confirm.assertExists()
            compose.onNodeWithText("可修改所有文件").assertExists()
            assertEquals(4, sent.size)
        }
        danger()
        compose.mainClock.advanceTimeBy(4100)
        confirm.assertDoesNotExist()
        danger()
        confirm.performClick()
        checkSet(5, "permission", "full", true)
    }

    @Test fun closeOnlyFromExposedPageBackOrSwipe() {
        open()
        val close = compose.onNodeWithContentDescription("关闭详情")
        assertTrue(close.fetchSemanticsNode().boundsInRoot.right <= window.fetchSemanticsNode().boundsInRoot.left + 1f)
        close.performTouchInput { click() }
        window.assertDoesNotExist()
        panel()
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        window.assertDoesNotExist()
        panel()
        window.performTouchInput { swipeRight(startX = width * .12f, endX = width * .9f) }
        window.assertDoesNotExist()
    }

    @Test fun mountedListSurvives() {
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { TestApi() } }
        val sheets = ChatSheets()
        var mounts = 0
        var disposals = 0
        compose.setContent {
            TeleplyTheme("light") {
                ReadingFrame(ReaderState(), vm, DeskRecord("codex:t", "codex", "t"), sheets, false) {
                    LazyColumn(Modifier.fillMaxSize()) {
                        item {
                            DisposableEffect(Unit) { mounts++; onDispose { disposals++ } }
                            Text("message")
                        }
                    }
                }
            }
        }
        compose.runOnIdle { sheets.details = true }
        window.assertIsDisplayed()
        compose.onNodeWithContentDescription("关闭详情").performClick()
        window.assertDoesNotExist()
        assertEquals(1, mounts)
        assertEquals(0, disposals)
    }
}
