package com.pocketagentdesk.teleply

import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], qualifiers = "w360dp-h740dp", application = android.app.Application::class)
class NewChatPlanUiTest {
    @get:Rule val compose = createComposeRule()

    @Test fun editingAndReorderingDoNotStartAJob() {
        val draft = mutableStateOf(NewChatPlan.suggestions(true))
        var starts = 0
        compose.setContent {
            TeleplyTheme {
                NewPlanPage("整理本周工作", "codex", AgentCatalogSnapshot.Builtin, listOf("codex", "claude"),
                    draft.value, true, 1, false, null, true, { draft.value = it }, {}, { starts++ })
            }
        }
        compose.onNodeWithTag("plan-step-1").performClick()
        compose.onNodeWithTag("plan-step-text").performTextReplacement("检查交付内容")
        compose.onNodeWithText("建议分工").performClick()
        compose.onNodeWithText("Claude").performClick()
        compose.onNodeWithText("位置").performClick()
        compose.onNode(hasText("3") and hasAnyAncestor(isPopup())).performClick()
        compose.onNodeWithText("完成").performClick()
        compose.runOnIdle {
            assertEquals(PlanStep("检查交付内容", "claude"), draft.value.steps.last())
            assertEquals(0, starts)
        }
        compose.onNodeWithTag("plan-confirm").performClick()
        compose.runOnIdle { assertEquals(1, starts) }
    }
}
