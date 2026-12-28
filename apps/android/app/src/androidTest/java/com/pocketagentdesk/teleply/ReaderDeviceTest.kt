package com.pocketagentdesk.teleply
import org.junit.runner.RunWith
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.compose.ui.test.*
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
@RunWith(AndroidJUnit4::class)
class ReaderDeviceTest:ReaderUiScenarios() {
    @Test fun savesThroughSystemDocumentPickerWithoutSendingMessage() {
        launch();fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.workspace.state.value.ready && !vm.state.value.busy }
        compose.onNodeWithTag("composer").performTextInput("保留下载前草稿")
        compose.onNodeWithContentDescription("添加附件或引用").performClick()
        compose.onNodeWithText("从电脑选择文件").performClick()
        compose.waitUntil(10000) { !vm.workspace.state.value.busy }
        compose.onNodeWithText("固定目录").performClick()
        compose.waitUntil(10000) { !vm.workspace.state.value.busy }
        compose.onNodeWithText("遥应下载测试-",substring=true).performClick()
        compose.waitUntil(10000) { vm.workspace.state.value.pane=="file" && !vm.workspace.state.value.busy }
        compose.waitUntil(10000) { !vm.workspace.state.value.busy }
        compose.onNodeWithContentDescription("文件菜单").performClick()
        compose.onNodeWithText("添加到消息").assertExists()
        compose.onNodeWithText("保存到手机").performClick()
        val automation=InstrumentationRegistry.getInstrumentation().uiAutomation
        var button:android.view.accessibility.AccessibilityNodeInfo?=null
        val until=System.currentTimeMillis()+10000
        while(button==null && System.currentTimeMillis()<until) {
            val root=automation.rootInActiveWindow
            if(root?.packageName?.toString()?.contains("documentsui")==true) {
                button=(root.findAccessibilityNodeInfosByText("Save")+root.findAccessibilityNodeInfosByText("保存")).firstOrNull { it.isClickable && it.isEnabled && it.className.toString().contains("Button") }
            }
            if(button==null) Thread.sleep(100)
        }
        org.junit.Assert.assertNotNull("System save button not found",button)
        org.junit.Assert.assertTrue(button!!.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK))
        compose.waitUntil(15000) { vm.workspace.state.value.savedUri!=null || vm.workspace.state.value.transfer.startsWith("保存失败") }
        val uri=android.net.Uri.parse(requireNotNull(vm.workspace.state.value.savedUri) { vm.workspace.state.value.transfer })
        val context=InstrumentationRegistry.getInstrumentation().targetContext
        try { org.junit.Assert.assertEquals("固定测试内容",context.contentResolver.openInputStream(uri)!!.bufferedReader().use { it.readText() }) }
        finally { android.provider.DocumentsContract.deleteDocument(context.contentResolver,uri) }
        org.junit.Assert.assertEquals(0,vm.workspace.sendExtras().getJSONArray("references").length())
        compose.onNodeWithText("已保存到所选位置",substring=true).assertExists()
    }
    @Test fun shareChooserCancellationDoesNotClaimDelivery() {
        launch();fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.workspace.state.value.ready && !vm.state.value.busy }
        compose.onNodeWithContentDescription("对话菜单").performClick()
        compose.onNodeWithText("对话文件").performClick();compose.waitUntil(10000) { !vm.workspace.state.value.busy }
        compose.onNodeWithText("安全预览.html").performClick();compose.waitUntil(10000) { vm.workspace.state.value.pane=="file" && !vm.workspace.state.value.busy }
        compose.onNodeWithContentDescription("文件菜单").performClick()
        compose.onNodeWithText("系统分享").performClick()
        compose.waitUntil(10000) { !vm.workspace.state.value.busy }
        val automation=InstrumentationRegistry.getInstrumentation().uiAutomation
        automation.waitForIdle(500,5000)
        android.os.ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand("input keyevent 4")).use { it.readBytes() }
        compose.waitForIdle();compose.onNodeWithContentDescription("文件菜单").assertExists()
        org.junit.Assert.assertTrue(vm.workspace.state.value.result.contains("选择器"))
        org.junit.Assert.assertFalse(vm.workspace.state.value.result.contains("分享完成"))
    }
    @Test fun fixtureSettingsNeverEnablesRealBackgroundWatch() {
        launch();fixtureList();compose.onNodeWithContentDescription("打开导航").performClick()
        compose.onNode(hasContentDescription("设置") or hasContentDescription("Settings")).performClick()
        compose.onNode(hasText("通知") or hasText("Notifications")).performScrollTo().performClick()
        compose.onNodeWithText("推送通知").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithText("本地示例不连接真实服务。").performScrollTo().assertExists()
        compose.onNodeWithText("后台会话检查").assertDoesNotExist()
        org.junit.Assert.assertTrue(vm.state.value.fixture)
    }
    @Test fun documentPickerCancelPreservesOrdinaryDraft() {
        launch();fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.workspace.state.value.ready && !vm.state.value.busy }
        compose.onNodeWithTag("composer").performTextInput("保留原草稿")
        compose.onNodeWithContentDescription("添加附件或引用").performClick()
        compose.onNodeWithText("手机文件").performClick()
        val automation=InstrumentationRegistry.getInstrumentation().uiAutomation
        automation.waitForIdle(500,5000)
        android.os.ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand("input keyevent 4")).use { it.readBytes() }
        compose.waitForIdle();compose.onNodeWithTag("composer").assertExists()
        org.junit.Assert.assertEquals("保留原草稿",vm.composer.state.value.draft)
        org.junit.Assert.assertTrue(org.json.JSONObject(vm.workspace.state.value.saved).rows("uploads") { it }.isEmpty())
    }
    @Test fun phase3QuestionEvidence() {
        launch();fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.workspace.state.value.ready && !vm.state.value.busy && vm.composer.state.value.control.questions }
        compose.onNodeWithTag("messages").performScrollToKey("interactions")
        compose.onNodeWithContentDescription("选择方案A").performScrollTo().performClick()
        compose.onNodeWithText("提交回答").performScrollTo().assertIsEnabled()
        val context=InstrumentationRegistry.getInstrumentation().targetContext
        java.io.File(context.getExternalFilesDir(null),"phase3-question-fixture.png").outputStream().use { compose.onRoot().captureToImage().asAndroidBitmap().compress(android.graphics.Bitmap.CompressFormat.PNG,100,it) }
    }
    @Test fun rapidKeyboardInputAndBackPreserveDraft() {
        launch();fixtureList()
        compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.composer.state.value.ready && vm.composer.state.value.control.available }
        compose.onNodeWithTag("composer").performClick()
        compose.onNodeWithTag("composer").assertIsFocused()
        compose.waitUntil(10000) { androidx.core.view.ViewCompat.getRootWindowInsets(androidView)?.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime())==true }
        val automation=InstrumentationRegistry.getInstrumentation().uiAutomation
        fun shell(command:String) { android.os.ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use { it.readBytes() } }
        // Insets can become visible before the IME finishes establishing its input connection.
        automation.waitForIdle(500,5000)
        shell("input text Teleply%srapid%skeyboard%sinput%skeeps%sthe%scursor.")
        compose.waitForIdle()
        org.junit.Assert.assertEquals("native keyboard input", "Teleply rapid keyboard input keeps the cursor.",vm.composer.state.value.draft)
        shell("input keyevent 4")
        compose.waitUntil(10000) { androidx.core.view.ViewCompat.getRootWindowInsets(androidView)?.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime())==false }
        org.junit.Assert.assertEquals(Screen.Reading,vm.state.value.screen)
        org.junit.Assert.assertEquals("Teleply rapid keyboard input keeps the cursor.",vm.composer.state.value.draft)
    }
    @Test fun phase2FixtureScreenshotAndLargeText() {
        launch("dark",1.5f);fixtureList()
        compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.composer.state.value.ready && vm.composer.state.value.control.available }
        compose.onNodeWithTag("composer").performTextInput("固定示例：中文草稿与提交回执")
        compose.onNodeWithContentDescription("发送").assertIsDisplayed()
        val context=InstrumentationRegistry.getInstrumentation().targetContext
        val file=java.io.File(context.getExternalFilesDir(null),"phase2-fixture-dark-large.png")
        file.outputStream().use { compose.onRoot().captureToImage().asAndroidBitmap().compress(android.graphics.Bitmap.CompressFormat.PNG,100,it) }
        compose.onNodeWithContentDescription("发送").performClick()
        compose.waitUntil(10000) { vm.composer.state.value.submissions.firstOrNull()?.label=="已接收" }
        compose.onNodeWithText("停止这一轮").assertHasClickAction()
    }
}
