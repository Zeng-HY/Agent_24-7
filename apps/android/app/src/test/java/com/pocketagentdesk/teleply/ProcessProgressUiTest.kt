package com.pocketagentdesk.teleply

import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class ProcessProgressUiTest {
    @get:Rule val ui = createComposeRule()

    @Test fun oneParagraphMovesBetweenSummaryAndLogWithoutReplacingComposer() {
        val api = DeskComputer()
        val vm = ui.runOnIdle { ReaderViewModel(TestStore()) { api } }
        ui.runOnIdle { vm.fixtureApi = { api }; vm.fixture(); vm.login("demo", "test") }
        ui.waitUntil { vm.state.value.screen == Screen.Devices }
        ui.runOnIdle { vm.select(api.a) }
        ui.waitUntil { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        ui.runOnIdle { vm.open(Chat("a", "Sample", app = "codex")) }
        ui.waitUntil { vm.state.value.screen == Screen.Reading && !vm.state.value.busy }
        ui.runOnIdle { vm.live(true) }
        ui.waitUntil { api.connections > 0 && vm.workspace.state.value.ready }
        ui.runOnIdle {
            api.push("snapshot", DeskComputer.picture(DeskComputer.rec(more = ""","step":"First." """)))
        }
        ui.waitUntil { vm.desk.state.value.on }
        val first = Message("progress", "assistant", "First. Full second sentence.\nThird line.", phase = "commentary")
        val feed = mutableStateOf(listOf(Message("u", "user", "Check"), first, Message("cmd", "tool", "Run command")))
        ui.setContent { TeleplyTheme("light") { ChatScreen(vm.state.value.copy(messages = feed.value), vm, null) } }
        fun check(text: String) {
            ui.waitForIdle()
            ui.onAllNodesWithText(text).assertCountEquals(1)
            ui.onNodeWithText("First.").assertDoesNotExist()
            ui.onNodeWithTag("composer").assertExists()
            ui.onNodeWithContentDescription("停下").assertExists()
        }
        check(first.text)
        ui.onNodeWithTag("process-progress").assertIsDisplayed()
        ui.onNodeWithTag("process-summary").performClick()
        check(first.text)
        ui.onNodeWithTag("process-progress").assertDoesNotExist()
        ui.onNodeWithText("Run command").assertExists()
        ui.runOnIdle { feed.value += Message("wait", "tool", "Wait") }
        check(first.text)
        ui.onNodeWithTag("process-summary").performClick()
        check(first.text)
        val next = first.copy(id = "replacement", text = "Updated. Another line.")
        ui.runOnIdle { feed.value += listOf(next, Message("again", "tool", "Wait")) }
        check(next.text)
        ui.onNodeWithText(first.text).assertDoesNotExist()
        ui.runOnIdle { feed.value += Message("final", "assistant", "Finished") }
        ui.onNodeWithTag("process-progress").assertDoesNotExist()
        ui.onNodeWithText("Finished").assertExists()
        ui.runOnIdle { vm.live(false) }
    }
}
