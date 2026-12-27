package com.pocketagentdesk.teleply

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w320dp-h640dp", application = android.app.Application::class)
class GoldFileUiTest {
    @get:Rule val compose = createComposeRule()

    @Test fun countOpensAChooserAndTheSecondResultGoesToItsOwnChat() {
        val files = listOf("codex", "claude").mapIndexed { i, app ->
            val item = DeskItem("$app:same", app, "版本$i")
            val file = DeskMade("结果$i.pdf", "C:/结果$i.pdf", "pdf")
            GoldFileTarget(ChatKey("s", "pc", "same", app), item, "turn", 1L, file)
        }
        val opened = mutableListOf<GoldFileTarget>()
        compose.setContent {
            TeleplyTheme("dark") {
                SheetHost { GoldFileChips(files, { opened.add(it) }, { it }) }
            }
        }
        compose.onNodeWithText("结果0.pdf").performClick()
        compose.onNodeWithText("+1").performClick()
        compose.onNodeWithText("claude · 版本1").assertIsDisplayed()
        compose.onNodeWithText("结果1.pdf").performClick()
        compose.runOnIdle { assertEquals(files, opened) }
    }
}
