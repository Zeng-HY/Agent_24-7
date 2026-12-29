package com.pocketagentdesk.teleply

import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.unit.Density
import kotlinx.coroutines.CompletableDeferred
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private class FolderApi(
    private val real: ReadApi = SampleApi(),
    private val options: suspend (String?, JSONObject) -> Unit,
) : ReadApi by real {
    // Built-in sample assistants normally fetch folders separately. Exercise the unified options route here.
    override suspend fun agentsWithFlags(device: String) =
        real.agentsWithFlags(device)?.let { answer -> answer.copy(agents = answer.agents.map { it.copy(legacy = false) }) }

    override fun forSource(app: String): ReadApi = FolderApi(real.forSource(app), options)
    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
        val reply = real.detail(device, route, query, body)
        if (route == "chat/new/options") options(query["app"], reply)
        return reply
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FolderCardTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private lateinit var stage: SampleStage
    private val workspace get() = stage.vm.workspace.state.value
    private val draft get() = JSONObject(workspace.saved)
    private val scale get() = compose.density.density
    private fun tag(name: String) = compose.onNodeWithTag(name)
    private fun text(name: String) = compose.onNodeWithText(name, useUnmergedTree = true)
    private fun bounds(name: String) = tag(name).fetchSemanticsNode().boundsInWindow
    private fun near(dp: Float, px: Float) = assertEquals(dp, px / scale, .6f)
    private fun open() {
        tag("new-project").performClick()
        compose.waitForIdle()
    }
    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun panel(theme: String = "light", font: Float = 1f, api: () -> ReadApi = { SampleApi() }) {
        val rule = object : ComposeContentTestRule by compose {
            override fun setContent(composable: @Composable () -> Unit) {
                compose.setContent {
                    CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, font)) { composable() }
                }
            }
        }
        stage = SampleStage(rule, theme, api)
        stage.open()
        tag("main-box").performClick()
        compose.waitUntil(10_000) { workspace.pane == "new" && workspace.ready }
        // No keyboard comes up here: after a second the box for the words takes its full height.
        compose.mainClock.advanceTimeBy(1_500)
        tag("new-project").assertIsDisplayed()
    }

    @Test fun rowAndCardShareTheNameColumn() {
        panel()
        val path = draft.string("folder")
        val first = path.substringAfterLast('/')
        assertTrue(path.isNotBlank())
        tag("new-project").assertTextEquals(first)
        near(38.5f, compose.onNodeWithContentDescription("项目文件夹", useUnmergedTree = true).fetchSemanticsNode().boundsInWindow.center.x)
        near(63f, text(first).fetchSemanticsNode().boundsInWindow.left)
        stage.shot("lane-folder-row")
        open()
        val card = bounds("folder-card")
        val panel = bounds("folder-veil")
        near(14f, card.left)
        near(398f, card.right)
        near(6f, panel.bottom - card.bottom)
        assertTrue(card.top >= panel.top + 96 * scale - 1)
        near((panel.height / scale - 266f).coerceIn(96f, 324f), bounds("folder-list").height)
        near(63f, compose.onNode(hasText(first) and hasAnyAncestor(hasTestTag("folder:$path")), true)
            .fetchSemanticsNode().boundsInWindow.left)
        near(0f, bounds("folder:$path").top - bounds("folder-list").top)
        tag("folder:$path").assertIsSelected().assertTextEquals(first)
        compose.onNode(hasTestTag("folder-check") and hasAnyAncestor(hasTestTag("folder:$path")), true).assertExists()
        tag("folder-default").assertTextEquals("默认文件夹")
        tag("new-folder").assertTextEquals("新建文件夹")
        stage.shot("lane-folder-open")
        tag("folder-list").performScrollToNode(hasText("会议录音整理和每周要点汇总"))
        text("2026-12-28-1").assertDoesNotExist()
        for (parent in listOf("个人", "工作")) {
            compose.onNode(hasText("网站") and hasText(parent)).assertTextEquals("网站", parent)
        }
        compose.onNodeWithText("会议录音整理和每周要点汇总").assertTextEquals("会议录音整理和每周要点汇总")
    }

    @Test fun longNameStaysOnOneLine() {
        val long = "项目".repeat(40)
        panel { FolderApi { _, reply ->
            reply.put("projects", JSONArray().put(JSONObject().put("name", long).put("folders", JSONArray().put("long"))))
        } }
        val layouts = mutableListOf<TextLayoutResult>()
        tag("new-project").assertTextEquals(long)
        text(long).performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertEquals(1, layouts.single().lineCount)
        assertTrue(layouts.single().isLineEllipsized(0))
        open()
        tag("folder-find").assertDoesNotExist()
    }

    @Test fun choosingAndReturningToDefaultUpdatesTheDraft() {
        panel()
        open()
        tag("folder-list").performScrollToNode(hasText("旅行照片"))
        compose.onNodeWithText("旅行照片").performClick()
        tag("folder-card").assertDoesNotExist()
        tag("new-project").assertTextEquals("旅行照片")
        val path = draft.string("folder")
        assertTrue(path.endsWith("/旅行照片"))
        open()
        tag("folder:$path").assertIsDisplayed().assertIsSelected()
        tag("folder-default").performClick()
        tag("new-project").assertTextEquals("默认文件夹")
        assertEquals("1", draft.string("projectless"))
        assertEquals("", draft.string("folder"))
        open()
        tag("folder-default").assertIsSelected()
    }

    @Test fun nameValidationEditingAndDone() {
        panel()
        open()
        tag("new-folder").performClick()
        near(64f, bounds("folder-card").height)
        val field = tag("new-folder-name")
        val done = tag("folder-name-done")
        field.assertIsFocused()
        done.assertIsNotEnabled()
        val reason = folderIssue("a/b")!!
        text(reason).assertDoesNotExist()
        field.performTextInput("a/b")
        text(reason).assertIsDisplayed()
        done.assertIsNotEnabled()
        field.performTextReplacement(" 新项目 ")
        done.assertIsEnabled()
        stage.shot("lane-folder-name")
        done.performClick()
        tag("new-project").assertTextEquals("新项目")
        assertEquals("新项目", draft.string("new_folder"))
        open()
        tag("new-folder").assertTextEquals("新项目").assertIsSelected()
        compose.onNodeWithTag("folder-check", true).assertIsDisplayed()
        tag("new-folder").performClick()
        field.assertTextEquals("新项目").assertIsFocused()
        assertEquals(TextRange(3), field.fetchSemanticsNode().config[SemanticsProperties.TextSelectionRange])
        field.performTextInput("二")
        field.performImeAction()
        tag("new-project").assertTextEquals("新项目二")
    }

    @Test fun liveSearchKeepsTheFootAndTheListHeight() {
        panel()
        open()
        val height = bounds("folder-list").height
        val find = tag("folder-find")
        find.performTextInput("网")
        compose.onAllNodesWithText("网站").assertCountEquals(2)
        tag("folder-list").onChildren().assertCountEquals(2)
        stage.shot("lane-folder-find")
        find.performTextReplacement("没有的")
        text("没有这个文件夹").assertIsDisplayed()
        assertEquals(height, bounds("folder-list").height, 0f)
        tag("folder-default").assertIsDisplayed()
        tag("new-folder").assertIsDisplayed()
        find.performImeAction()
        tag("folder-card").assertIsDisplayed()
        find.performTextReplacement("网")
        compose.onNode(hasText("网站") and hasText("个人")).performClick()
        tag("new-project").assertTextEquals("网站")
        assertTrue(draft.string("folder").endsWith("个人/网站"))
    }

    @Test fun backLeavesEditingThenTheCardThenThePanel() {
        panel()
        open()
        tag("folder-find").performTextInput("网")
        back()
        text("找文件夹").assertExists()
        tag("new-folder").performClick()
        tag("new-folder-name").assertIsDisplayed()
        back()
        tag("folder-list").assertIsDisplayed()
        back()
        tag("folder-card").assertDoesNotExist()
        tag("new-message").assertIsDisplayed()
        back()
        tag("new-message").assertDoesNotExist()
    }

    @Test fun oldComputerExplainsTheMissingActionForFourSeconds() {
        panel { FolderApi { _, reply -> reply.remove("teleply_new") } }
        open()
        val create = tag("new-folder")
        create.performClick()
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(3500)
        create.assertTextEquals("电脑端更新以后才能新建")
        tag("new-folder-name").assertDoesNotExist()
        compose.mainClock.advanceTimeBy(600)
        create.assertTextEquals("新建文件夹")
    }

    @Test fun deepSeekNeedsAnExistingWorkspace() {
        panel { FolderApi { app, reply -> if (app == "deepseek") reply.put("projects", JSONArray()) } }
        tag("new-source-deepseek").performClick()
        compose.waitUntil(10_000) { workspace.key?.app == "deepseek" && "models" in workspace.newCurrent }
        tag("new-project").assertTextEquals("选择工作区")
        open()
        tag("new-folder").assertDoesNotExist()
        tag("folder-default").assertDoesNotExist()
        text("电脑上的 DeepSeek 还没有工作区").assertIsDisplayed()
    }

    @Test fun retryAfterTheFirstReadFails() {
        val gate = CompletableDeferred<Unit>()
        var reads = 0
        panel { FolderApi { _, _ ->
            if (++reads == 1) {
                gate.await()
                error("offline")
            }
        } }
        open()
        text("正在读取…").assertIsDisplayed()
        gate.complete(Unit)
        compose.waitUntil(10_000) { workspace.newNote != null }
        compose.onNodeWithText("没读到，点一下重试").performClick()
        tag("folder-list").assertIsDisplayed()
        assertEquals(2, reads)
    }

    @Test fun noProjectsLeavesOnlyTheAvailableActions() {
        panel { FolderApi { _, reply -> reply.put("projects", JSONArray()) } }
        open()
        tag("folder-list").assertDoesNotExist()
        tag("folder-find").assertDoesNotExist()
        tag("folder-default").assertIsDisplayed()
        tag("new-folder").assertIsDisplayed()
        text("电脑上还没有项目文件夹").assertDoesNotExist()
    }

    @Test fun growthTracksTheRowWithoutScalingIt() {
        fun frame(shape: Float, move: Float) = folderGrowth(400f, 80f, 48f, 120f, shape, move, 2f)
        val start = frame(0f, 0f)
        assertEquals(80f, start.top, 0f)
        assertEquals(128f, start.bottom, 0f)
        assertEquals(120f, start.top + start.lift, 0f)
        assertEquals(48f, start.radius, 0f)
        val middle = frame(.5f, .25f)
        assertEquals(40f, middle.top, 0f)
        assertEquals(264f, middle.bottom, 0f)
        assertEquals(58f, middle.radius, 0f)
        assertEquals(30f, middle.lift, 0f)
        val end = frame(1f, 1f)
        assertEquals(0f, end.top, 0f)
        assertEquals(400f, end.bottom, 0f)
        assertEquals(68f, end.radius, 0f)
        assertEquals(0f, end.lift, 0f)
    }

    @Test fun openingFrames() {
        panel()
        compose.mainClock.autoAdvance = false
        open()
        // Let the host attach the overlay, measure the list and start the animation clock at zero.
        repeat(4) { compose.mainClock.advanceTimeByFrame() }
        val start = compose.mainClock.currentTime
        listOf(0L, 100L, 200L, 420L).forEachIndexed { index, time ->
            if (time > 0) compose.mainClock.advanceTimeBy(start + time - compose.mainClock.currentTime, ignoreFrameDuration = true)
            stage.shot("lane-folder-grow-$index")
        }
        compose.mainClock.autoAdvance = true
        tag("folder-card").assertIsDisplayed()
    }

    // The panel intentionally blocks the opener throughout the exit. Drive the same pick directly to interrupt it.
    @Test fun reopeningCancelsDismissal() {
        val pick = FolderPick()
        compose.setContent {
            val vm = remember { ReaderViewModel(TestStore()) { SampleApi() } }
            LaunchedEffect(Unit) { vm.workspace.bind(ChatKey("demo", "device", "@new", "codex"), SampleApi(), true) }
            TeleplyTheme("light") { Box(Modifier.fillMaxSize()) { if (pick.shown) FolderCard(vm, pick) } }
        }
        compose.runOnIdle { pick.open() }
        tag("folder-card").assertIsDisplayed()
        compose.mainClock.autoAdvance = false
        compose.runOnIdle {
            pick.shut()
            androidx.compose.runtime.snapshots.Snapshot.sendApplyNotifications()
        }
        compose.mainClock.advanceTimeBy(150)
        compose.runOnIdle {
            assertTrue(pick.shown)
            pick.open()
        }
        compose.mainClock.advanceTimeBy(500)
        compose.mainClock.autoAdvance = true
        tag("folder-card").assertIsDisplayed()
        assertEquals(FolderPage.List, pick.page)
        compose.runOnIdle { pick.shut() }
        tag("folder-card").assertDoesNotExist()
    }

    @Test fun reducedMotionIsImmediate() {
        val resolver = compose.activity.contentResolver
        val key = Settings.Global.ANIMATOR_DURATION_SCALE
        val before = Settings.Global.getString(resolver, key)
        try {
            Settings.Global.putFloat(resolver, key, 0f)
            panel()
            compose.mainClock.autoAdvance = false
            open()
            compose.mainClock.advanceTimeBy(80)
            near(6f, bounds("folder-veil").bottom - bounds("folder-card").bottom)
            tag("new-folder").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.OnClick)
            compose.waitForIdle()
            compose.mainClock.advanceTimeByFrame()
            compose.waitForIdle()
            tag("new-folder-name").assertExists()
            near(64f, bounds("folder-card").height)
            tag("folder-veil").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.OnClick)
            repeat(4) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() }
            tag("folder-card").assertDoesNotExist()
        } finally {
            compose.mainClock.autoAdvance = true
            Settings.Global.putString(resolver, key, before)
        }
    }

    @Test fun dark() {
        panel("dark")
        open()
        stage.shot("lane-folder-dark")
    }

    @Test fun large() {
        panel(font = 1.6f)
        open()
        tag("new-folder").assertIsDisplayed()
        stage.shot("lane-folder-large")
    }
}
