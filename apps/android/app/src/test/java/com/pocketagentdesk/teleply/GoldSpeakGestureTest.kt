package com.pocketagentdesk.teleply

import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.mutableStateOf
import androidx.compose.foundation.layout.size
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class GoldSpeakGestureTest {
    @get:Rule val ui = createComposeRule()
    private val events = mutableListOf<String>()

    private fun row(): SemanticsNodeInteraction {
        ui.setContent {
            Box(Modifier.size(210.dp).testTag("row")
                .pointerInput(Unit) {
                    detectDragGestures(onDragStart = { events += "drag" }) { change, _ -> change.consume() }
                }.clickable { events += "tap" }
                .goldSpeakGesture("a", { events += "start"; true }, {}, { events += if (it) "keep" else "drop" })) {
                Box(Modifier.size(44.dp).clickable { events += "child" })
            }
        }
        return ui.onNodeWithTag("row")
    }

    @Test fun tapChildAndDragNeverStart() {
        val row = row()
        row.performTouchInput { click() }
        row.performTouchInput { longClick(Offset(12f,12f)) }
        row.performTouchInput { swipeLeft() }
        row.performTouchInput { swipeUp() }
        assertEquals(listOf("tap", "child", "drag", "drag"), events)
    }

    @Test fun realModifierShowsOneTargetAndCancelsWithoutOpeningIt() {
        val api = TestApi()
        val vm = ui.runOnIdle { ReaderViewModel(TestStore()) { api } }
        ui.runOnIdle { vm.fixtureApi = { api }; vm.fixture(); vm.login("demo", "test") }
        ui.waitUntil { vm.state.value.screen == Screen.Devices }
        ui.runOnIdle { vm.select(api.a) }
        ui.waitUntil { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        val item = DeskItem("codex:choice", "codex", "项目 · 对账")
        val visible = mutableStateOf(true)
        ui.setContent {
            Column {
                if (visible.value) Box(Modifier.size(210.dp).testTag("target").clickable { events += "tap" }.goldSpeak(item, vm))
                Box(Modifier.size(60.dp).testTag("duplicate").clickable { events += "other" }.goldSpeak(item, vm))
            }
        }
        val row = ui.onNodeWithTag("target")
        row.performTouchInput { down(center); advanceEventTime(450); move() }
        ui.runOnIdle { assertEquals("choice", vm.goldSpeak.session?.target?.key?.chat) }
        ui.onAllNodesWithText("语音还没准备好，松手打字").assertCountEquals(1)
        row.performTouchInput { moveTo(topCenter); up() }
        ui.runOnIdle {
            assertNull(vm.goldSpeak.session)
            assertEquals(Screen.Chats, vm.state.value.screen)
            assertTrue(events.isEmpty())
        }
        row.performTouchInput { down(center); advanceEventTime(450); move() }
        ui.runOnIdle { visible.value = false }
        ui.runOnIdle { assertNull(vm.goldSpeak.session) }
        ui.onNodeWithTag("duplicate").performTouchInput { up() }
        ui.onNodeWithTag("duplicate").performTouchInput { longClick() }
        ui.runOnIdle { assertEquals("choice", vm.state.value.chat?.id) }
    }

    @Test fun releaseKeepsOnceAndUpwardSlideOrInterruptionDiscards() {
        val row = row()
        row.performTouchInput { longClick() }
        row.performTouchInput { down(center); advanceEventTime(500); moveTo(topCenter); up() }
        row.performTouchInput { down(center); advanceEventTime(500); move(); cancel() }
        assertEquals(listOf("start", "keep", "start", "drop", "start", "drop"), events)
    }
}
