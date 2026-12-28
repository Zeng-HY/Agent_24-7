package com.pocketagentdesk.teleply

import androidx.compose.runtime.collectAsState
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowLooper
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class ChatRenameUiTest {
    @get:Rule val compose = createComposeRule()

    private fun openMenu(title: String): ChatRenameTest.Api {
        val api = ChatRenameTest.Api()
        val store = TestStore(Preferences(device = api.a.id, listGroup = "none"))
        val vm = ReaderViewModel(store) { api }
        compose.setContent {
            val state = vm.state.collectAsState().value
            TeleplyTheme("light") {
                if (state.screen == Screen.Chats) MenuHost { ChatListScreen(state, vm, {}) }
            }
        }
        compose.onNodeWithText(title).performTouchInput { longClick() }
        compose.onNodeWithText("置顶").assertIsDisplayed()
        compose.onNodeWithText("移到分组…").assertIsDisplayed()
        return api
    }

    @Test fun supportedRowOpensDialogWithoutSubmitting() {
        val api = openMenu("甲")
        compose.onNodeWithText("改名…").performClick()
        compose.mainClock.advanceTimeBy(300)
        ShadowLooper.idleMainLooper(300, TimeUnit.MILLISECONDS)
        assertTrue(ShadowDialog.getLatestDialog().isShowing)
        assertTrue(api.requests.isEmpty())
    }

    @Test fun unsupportedSourceKeepsPinAndGroupWithoutRename() {
        openMenu("同编号")
        compose.onNodeWithText("改名…").assertDoesNotExist()
    }
}
