package com.pocketagentdesk.teleply

import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class VoiceTermsUiTest {
    @get:Rule val compose = createComposeRule()

    private fun launch(call: suspend (String, JSONObject?) -> JSONObject) {
        compose.setContent { TeleplyTheme { SheetHost { VoiceTermsSheet(true, call) {} } } }
        compose.waitForIdle()
    }

    @Test fun oldComputerOnlyOffersRawEditorAndRereadsAfterSave() {
        var text = "宇岩桥 = 园桥"
        launch { route, body ->
            assertEquals("voice/terms", route)
            if (body == null) JSONObject().put("text", text).put("count", 1)
            else { text = body.getString("text"); JSONObject().put("ok", true).put("count", 1) }
        }
        compose.onNodeWithText("电脑端更新后可以用表单添加").assertExists()
        compose.onNodeWithText("添加词").assertDoesNotExist()
        compose.onNodeWithText("编辑原文").performClick()
        compose.onNode(hasSetTextAction()).performTextReplacement("重庆 @chong qing")
        compose.onNodeWithText("保存").performScrollTo().performClick()
        compose.onNodeWithText("已保存").assertExists()
        compose.onNodeWithText("编辑原文").performClick()
        compose.onNodeWithText("重庆 @chong qing").assertExists()
    }

    @Test fun suggestedWordCanBeSavedAndDeletedWithConfirmation() {
        val api = FixtureApi()
        launch { route, body -> api.detail("demo", route, body = body) }
        compose.onNodeWithText("添加").performClick()
        compose.onNodeWithText("焦元").assertExists()
        compose.onNodeWithText("类别").performClick()
        compose.onNodeWithText("人名").performClick()
        compose.onNodeWithText("保存").performScrollTo().performClick()
        compose.onNodeWithText("已保存").assertExists()
        compose.onNodeWithText("建议添加").assertDoesNotExist()
        compose.onNodeWithText("焦元").performScrollTo().performTouchInput { longClick() }
        compose.onNodeWithText("取消").performClick()
        compose.onNodeWithText("焦元").performClick()
        compose.onNodeWithText("删除").performScrollTo().performClick()
        compose.onNode(hasText("删除") and hasAnyAncestor(isDialog())).performClick()
        compose.onNodeWithText("已删除").assertExists()
    }
}
