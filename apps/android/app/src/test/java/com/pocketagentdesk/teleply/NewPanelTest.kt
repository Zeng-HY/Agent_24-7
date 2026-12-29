package com.pocketagentdesk.teleply

import android.Manifest.permission.RECORD_AUDIO
import android.graphics.Bitmap
import android.graphics.Canvas
import android.provider.Settings
import android.graphics.Insets
import android.view.View
import android.view.WindowInsets
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.unit.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NewPanelTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val clock get() = compose.mainClock
    private val app get() = RuntimeEnvironment.getApplication()
    private fun tag(name: String) = compose.onNodeWithTag(name, useUnmergedTree = true)
    private fun bounds(name: String) = tag(name).getUnclippedBoundsInRoot()
    private val DpRect.centerX get() = (left.value + right.value) / 2
    private val DpRect.centerY get() = (top.value + bottom.value) / 2
    private fun mic() = compose.onNode(hasContentDescription("语音输入") and !hasTestTag("main-mic"), useUnmergedTree = true)
    private fun x(expected: Float, actual: Float) = assertEquals(expected, actual - 8f, .6f)

    private class ComputerApi(val silent: Boolean? = null, private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = ComputerApi(silent, real.forSource(app))
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            if (silent == false && route == "voice/status") throw ServiceFailure(404)
            return real.detail(device, route, query, body).also {
                if (silent == true && route == "chat/new/options") it.remove("teleply_new")
            }
        }
    }

    private fun panel(entry: NewEntry? = NewEntry.Write, stage: SampleStage = SampleStage(compose)): SampleStage {
        stage.open()
        if (entry == NewEntry.Write) tag("main-box").performClick()
        else compose.runOnIdle {
            stage.vm.workspace.entry = entry
            stage.vm.startNew()
        }
        compose.waitUntil(10000) { stage.vm.workspace.state.value.pane == "new" && !stage.vm.workspace.state.value.newOptionsPending }
        compose.waitForIdle()
        assertNull(stage.vm.workspace.entry)
        return stage
    }

    @Test fun boxInWindowEvenWhenTheKeyboardHasMovedThePanel() {
        val box = Rect(18f, 780f, 394f, 836f)
        val own = Rect(8f, 284f, 404f, 884f)
        fun inWindow(frame: Rect, part: Float): Rect {
            val g = sheetGrowth(frame, box, part, 1f)
            return Rect(frame.left + g.left, frame.top + g.top + g.lift, frame.left + g.right, frame.bottom + g.lift)
        }
        assertEquals(box, inWindow(own, 0f))
        assertEquals(box, inWindow(own.translate(0f, -300f), 0f))
        assertEquals(own, inWindow(own, 1f))
        assertEquals(40f, sheetGrowth(own, box, 1f, 1f).radius, 0f)
        val half = sheetGrowth(own, box, .5f, 2f)
        assertEquals(listOf(5f, 272f, 391f, 68f, -24f, 272f),
            listOf(half.left, half.top, half.right, half.radius, half.lift, half.words))
    }

    @Test fun riseAndReturn() {
        val stage = SampleStage(compose)
        stage.open()
        clock.autoAdvance = false
        tag("main-box").performClick()
        stage.shot("lane-panel-grow-0")
        clock.advanceTimeBy(90, ignoreFrameDuration = true)
        stage.shot("lane-panel-grow-1")
        // Registration and premeasurement can fill the first 90 ms. Keep the first visible edges as well.
        clock.advanceTimeBy(32)
        stage.shot("lane-panel-grow-1a")
        clock.advanceTimeBy(32)
        stage.shot("lane-panel-grow-1b")
        clock.advanceTimeBy(26, ignoreFrameDuration = true)
        stage.shot("lane-panel-grow-2")
        val middle = bounds("new-message")
        clock.advanceTimeBy(180, ignoreFrameDuration = true)
        stage.shot("lane-panel-grow-3")
        clock.advanceTimeBy(100)
        assertTrue(middle.top > bounds("new-message").top)
        assertEquals(middle.width, bounds("new-message").width)
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        clock.advanceTimeBy(200)
        tag("new-message").assertExists()
        clock.advanceTimeBy(100)
        repeat(3) { clock.advanceTimeByFrame() }
        tag("new-message").assertDoesNotExist()
    }

    @Test fun sendLeavesWithoutReturningToTheBox() {
        val stage = panel()
        tag("new-message").performTextInput("写一份清单")
        tag("new-send").assertIsEnabled()
        clock.autoAdvance = false
        tag("new-send").performClick()
        compose.waitUntil(10000) { stage.vm.workspace.state.value.pane != "new" }
        clock.advanceTimeBy(210)
        tag("new-message").assertDoesNotExist()
    }

    @Test fun reducedMotionStandsStill() {
        val resolver = app.contentResolver
        val key = Settings.Global.ANIMATOR_DURATION_SCALE
        val before = Settings.Global.getString(resolver, key)
        try {
            Settings.Global.putFloat(resolver, key, 0f)
            val stage = SampleStage(compose)
            stage.open()
            clock.autoAdvance = false
            tag("main-box").performClick()
            repeat(6) { clock.advanceTimeByFrame() }
            val start = bounds("new-send")
            tag("new-send").assertIsDisplayed()
            clock.advanceTimeBy(400)
            assertEquals(start, bounds("new-send"))
        } finally {
            Settings.Global.putString(resolver, key, before)
        }
    }

    @Test fun alignedControlsAndWrite() {
        val stage = panel()
        tag("new-message").assertIsFocused()
        tag("new-fast").assertIsDisplayed().performClick()
        val voice = mic().getUnclippedBoundsInRoot()
        x(30.5f, voice.centerX)
        x(30.5f, bounds("new-model-icon").centerX)
        x(30.5f, bounds("new-permission-icon").centerX)
        x(55f, bounds("new-add-icon").left.value + 21f * 3.1f / 24f)
        // The main page under the panel names the model as well.
        for (name in listOf(hasText("Standard") and hasAnyAncestor(hasTestTag("new-model")), hasText("跟电脑一样"))) {
            x(55f, compose.onNode(name, useUnmergedTree = true).getUnclippedBoundsInRoot().left.value)
        }
        assertEquals(voice.centerY, bounds("new-add").centerY)
        val rows = listOf("new-add", "new-project", "new-model", "new-effort", "new-permission", "new-plan")
        rows.map { bounds(it) }.zipWithNext { a, b -> assertTrue(a.bottom <= b.top) }
        tag("new-message").performTextInput("整理待办事项")
        tag("new-send").assertIsEnabled()
        stage.shot("lane-panel-light")
    }

    @Test fun chooseFromMain() {
        panel(NewEntry.Choose)
        compose.onNodeWithText("Mini").assertIsDisplayed()
    }

    @Test fun addFromMain() {
        panel(NewEntry.Add)
        compose.onNodeWithText("手机文件").assertIsDisplayed()
    }

    @Test fun plainOpenHasNoAutomaticAction() {
        val stage = panel(null, SampleStage(compose, theme = "dark"))
        tag("new-message").assertIsNotFocused()
        compose.onNodeWithText("手机文件").assertDoesNotExist()
        compose.onNodeWithText("Mini").assertDoesNotExist()
        assertNull(stage.vm.recording)
        stage.shot("lane-panel-dark")
    }

    @Test fun speakStartsOnce() {
        shadowOf(app).grantPermissions(RECORD_AUDIO)
        val stage = panel(NewEntry.Speak)
        compose.runOnIdle {
            assertNotNull(stage.vm.recording)
            assertNull(stage.vm.workspace.entry)
            stage.vm.recording?.cancel()
        }
        clock.advanceTimeBy(3200)
        assertNull(stage.vm.recording)
        tag("new-message").assertIsNotFocused()
    }

    @Test fun recordingKeepsSettingsInPlace() {
        shadowOf(app).grantPermissions(RECORD_AUDIO)
        val stage = panel()
        tag("new-message").performTextInput("草稿")
        tag("new-send").assertIsEnabled()
        fun positions() = listOf("new-project", "new-model", "new-permission").map { bounds(it).top.value }
        val before = positions()
        mic().performClick()
        tag("new-add").assertDoesNotExist()
        tag("new-plan").assertIsNotEnabled()
        tag("new-send").assertIsNotEnabled()
        before.zip(positions()) { a, b -> assertEquals(a, b, 1f) }
        stage.shot("lane-panel-recording")
        compose.runOnIdle { stage.vm.recording?.cancel() }
        before.zip(positions()) { a, b -> assertEquals(a, b, 1f) }
    }

    @Test fun missingVoiceLeavesThePlusInItsPlace() {
        panel(NewEntry.Speak, SampleStage(compose) { ComputerApi(false) })
        clock.advanceTimeBy(3200)
        mic().assertDoesNotExist()
        tag("new-message").assertIsFocused()
        x(30.5f, bounds("new-add-icon").centerX)
    }

    @Test fun longDraftScrollsAboveKeyboard() {
        panel()
        compose.runOnIdle {
            val window = WindowInsets.Builder()
                .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 900))
                .setVisible(WindowInsets.Type.ime(), true)
                .setInsets(WindowInsets.Type.statusBars(), Insets.of(0, 120, 0, 0))
                .setVisible(WindowInsets.Type.statusBars(), true).build()
            compose.activity.findViewById<View>(android.R.id.content).dispatchApplyWindowInsets(window)
        }
        for (lines in listOf(3, 30)) {
            tag("new-message").performTextReplacement(List(lines) { "写在这里" }.joinToString("\n"))
            clock.advanceTimeBy(300)
            tag("new-send").assertIsDisplayed()
            assertTrue(bounds("new-send").bottom.value <= 592f)
            assertTrue(bounds("new-message").height.value <= 128.5f)
        }
    }

    @Test fun otherAssistants() {
        val stage = panel(stage = SampleStage(compose) { ComputerApi() })
        for (id in listOf("claude", "deepseek", "antigravity")) {
            tag("new-source-$id").performClick()
            compose.waitUntil(10000) {
                val s = stage.vm.workspace.state.value
                s.key?.app == id && s.ready && !s.newOptionsPending
            }
            tag("new-message").assertIsDisplayed()
            tag("new-model").assertIsDisplayed()
            if (id == "claude") {
                tag("new-message").performTextInput("把左边的用量收成一个按钮，列表多露几条")
                stage.shot("lane-panel-claude")
            }
        }
    }

    @Test fun oldComputerExplainsFastWithoutEditing() {
        val stage = panel(stage = SampleStage(compose) { ComputerApi(true) })
        fun speed() = JSONObject(stage.vm.workspace.state.value.saved).string("new_speed")
        val before = speed()
        tag("new-fast").performClick()
        val hint = compose.onNodeWithText("电脑端更新以后，新对话才有 Fast")
        hint.assertIsDisplayed()
        assertEquals(before, speed())
        clock.advanceTimeBy(4100)
        hint.assertDoesNotExist()
        compose.onNodeWithText("Standard").assertIsDisplayed()
    }

    @Test fun writeGoalOnThePlanAndReturn() {
        panel()
        tag("new-plan").assertIsEnabled().performClick()
        tag("plan-goal").assertIsFocused()
        tag("plan-confirm").assertIsNotEnabled()
        // The plan owns a separate window, outside the activity drawn by SampleStage.
        compose.runOnIdle {
            val root = ShadowDialog.getLatestDialog().window!!.decorView
            val picture = Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888)
            root.draw(Canvas(picture))
            File("build/ui-evidence/lane-plan-empty.png").apply { parentFile?.mkdirs() }.outputStream().use {
                picture.compress(Bitmap.CompressFormat.PNG, 100, it)
            }
            picture.recycle()
        }
        val goal = "列一份清单"
        tag("plan-goal").performTextInput(goal)
        tag("plan-confirm").assertIsEnabled()
        compose.onNodeWithText("返回").performClick()
        tag("new-message").assertTextEquals(goal)
    }
}
