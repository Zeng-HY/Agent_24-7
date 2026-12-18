package com.pocketagentdesk.teleply
import org.junit.runner.RunWith
import org.junit.Test
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import androidx.compose.ui.test.*
import androidx.compose.ui.graphics.asAndroidBitmap
import java.io.File
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.unit.dp
@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],qualifiers="w412dp-h892dp-xxhdpi",application=android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ReaderRobolectricTest:ReaderUiScenarios() {
    @Test fun stopPillRendersIconWithAccessibleLabelAndDisabledReason() {
        val label = "停止这一轮"
        val reason = "暂时不能控制这个来源"
        val enabled = mutableStateOf(true)
        var clicked = 0
        compose.setContent {
            TeleplyTheme("light") {
                StopPill(label, enabled.value, reason) { clicked++ }
            }
        }

        val button = compose.onNodeWithContentDescription(label)
        button.assertIsDisplayed().assertIsEnabled().assertHasClickAction().performClick()
        compose.onNodeWithText(label).assertDoesNotExist()
        compose.runOnIdle {
            org.junit.Assert.assertEquals(1, clicked)
            enabled.value = false
        }
        button.assertIsNotEnabled().assert(hasStateDescription(reason))
        button.performTouchInput { click() }
        compose.runOnIdle { org.junit.Assert.assertEquals(1, clicked) }
    }

    @Test fun mathFallsBackToRawTextWithoutErrorInJvm() {
        val settings = mutableStateOf(false)
        val inline = "\$E=mc^2$"
        val block = "$$\\int_0^1 x\\,dx$$"
        vm = ReaderViewModel(UiMemoryStore(),apiFactory = { FixtureApi() })
        val settingsState = vm.state.value.copy(screen = Screen.Settings)
        val reader = mutableStateOf(false)
        compose.setContent {
            TeleplyTheme("light") {
                if (settings.value) ReaderApp(settingsState,vm)
                else if (reader.value) Markdown("\\(x>0\\)", reader = true)
                else Markdown("$inline\n\n$block")
            }
        }
        compose.onNodeWithText(inline).assertIsDisplayed()
        compose.onNodeWithText(block).assertIsDisplayed()
        compose.runOnIdle { reader.value = true }
        compose.onNodeWithText("(x>0)").assertIsDisplayed()
        compose.runOnIdle { settings.value = true }
        compose.onNodeWithText("关于遥应").performScrollTo().performClick()
        compose.onNodeWithText("开源组件").performScrollTo().performClick()
        compose.onNodeWithText("KaTeX（MIT）", substring = true).assertIsDisplayed()
    }

    @Test fun bigLogShowsNativePagingBarAndLoadsAllChunks() {
        launch()
        fixtureList()
        openChat("原生阅读示例", "demo")
        compose.runOnIdle {
            vm.workspace.file(org.json.JSONObject("""{"id":"fp-biglog","name":"big.log","view":"code"}"""))
        }
        compose.onNodeWithText("已加载 2.0 MB，共 5.0 MB").assertIsDisplayed()
        compose.onNodeWithText("加载下一段").performClick()
        compose.onNodeWithText("已加载 4.0 MB，共 5.0 MB").assertIsDisplayed()
        compose.onNodeWithText("加载下一段").performClick()
        compose.onNodeWithText("已加载全部内容").assertIsDisplayed()
        compose.onNodeWithText("加载下一段").assertDoesNotExist()
    }

    @Test fun topBarSideChatOpensNewConversationInFixture() {
        launch()
        fixtureList()
        openChat("原生阅读示例", "demo")
        compose.onNodeWithContentDescription("对话菜单").performClick()
        compose.onNodeWithText("开侧边对话").performClick()
        compose.onNodeWithText("开始提问").assertIsNotEnabled()
        compose.onNode(hasSetTextAction() and hasText("输入想另问的问题")).performTextInput("新的问题")
        compose.onNodeWithText("开始提问").performScrollTo().performClick()
        compose.waitUntil(10000) { vm.state.value.chat?.id == "fixture-side-1" && !vm.state.value.busy }
        compose.onNodeWithText("开始提问").assertDoesNotExist()
        org.junit.Assert.assertEquals("新的问题", vm.state.value.messages.first().text)
    }

    @Test fun longPressMessageSideChatPrefillsQuoteAndCanClear() {
        launch()
        fixtureList()
        openChat("原生阅读示例", "demo")
        compose.onNodeWithTag("messages").performScrollToIndex(0)
        val question = "请展示原生 Markdown 阅读。"
        compose.onNodeWithText(question).performTouchInput { longClick() }
        compose.onNodeWithText("侧边提问").performClick()
        compose.onNode(hasSetTextAction() and hasText("引用的内容") and hasText(question)).assertExists()
        compose.onNodeWithText("清除引用").performClick()
        compose.onNodeWithText("引用的内容").assertDoesNotExist()
        compose.runOnIdle {
            vm.closeSideChat()
            vm.fixtureWorld!!.layoutRevision = null
            vm.select(vm.state.value.device!!)
        }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Chats && !vm.state.value.busy && vm.state.value.layoutRevision == null }
        openChat("原生阅读示例", "demo")
        compose.onNodeWithContentDescription("对话菜单").performClick()
        compose.onNodeWithText("会话状态").assertExists()
        compose.onNodeWithText("开侧边对话").assertDoesNotExist()
    }

    @Test fun fixtureListShowsPinnedGroupMissingRowAndFoldsLocally() {
        launch(); fixtureList()
        compose.onNodeWithText("置顶").assertIsDisplayed()
        compose.onAllNodesWithText("只读问题记录").onFirst().assertIsDisplayed()
        compose.onNodeWithText("全部对话").assertIsDisplayed()
        compose.onNodeWithText("常用项目").performClick()
        compose.onAllNodesWithText("测试对话 B").onFirst().assertIsDisplayed()
        compose.onNodeWithText("已删的旧对话").assertIsDisplayed()
        compose.onNodeWithText("找不到了").performTouchInput { click() }
        org.junit.Assert.assertEquals(Screen.Chats, vm.state.value.screen)
        compose.onNodeWithText("常用项目").performClick()
        compose.onNodeWithText("找不到了").assertDoesNotExist()
        compose.onNodeWithTag("chat-search").performTextInput("demo")
        compose.onNodeWithText("置顶").assertDoesNotExist()
        compose.onNodeWithText("全部对话").assertDoesNotExist()
    }

    @Test fun longPressPinsAndUnpinsConversationInFixture() {
        launch(); fixtureList()
        val title = "原生阅读示例"
        compose.onNodeWithText(title).performTouchInput { longClick() }
        compose.onNode(hasText("置顶") and hasClickAction() and !hasText("1")).performClick()
        compose.waitUntil(10000) { vm.state.value.notice == "已置顶" && vm.state.value.layout?.rows?.values?.any { it.title == title } == true }
        compose.onAllNodesWithText(title).onFirst().performTouchInput { longClick() }
        compose.onNode(hasText("取消置顶") and hasClickAction()).performClick()
        compose.waitUntil(10000) { vm.state.value.notice == "已取消置顶" && vm.state.value.layout?.rows?.values?.none { it.title == title } == true }
    }

    @Test fun calloutRendersChineseTitleWithoutRawMarker() {
        val theme = mutableStateOf("light")
        compose.setContent { TeleplyTheme(theme.value) { Markdown("> [!WARNING]\n> 检查配置") } }
        for (mode in listOf("light", "dark")) {
            compose.runOnIdle { theme.value = mode }
            compose.onNodeWithText("注意").assertIsDisplayed()
            compose.onNodeWithText("检查配置").assertIsDisplayed()
            compose.onNodeWithText("[!WARNING]", substring = true).assertDoesNotExist()
        }
    }

    /** The page drawn anew for another window width goes back where it stood (in memory, for the same read). */
    @Test @Config(qualifiers="w1200dp-h800dp-xhdpi") fun resizingMovesReaderWithoutDiscardingDraftOrPlace() {
        val width=mutableStateOf(1200.dp);launch(windowWidth=width);fixtureList()
        compose.onNodeWithText("原生阅读示例").performClick();compose.waitUntil(10000) { !vm.state.value.busy && vm.composer.state.value.ready }
        compose.onNodeWithTag("composer").performTextInput("窗口切换草稿")
        compose.onNodeWithTag("messages").performScrollToIndex(1)
        compose.runOnIdle { width.value=700.dp }
        compose.onNodeWithTag("two-pane").assertDoesNotExist()
        compose.onNodeWithText("请展示原生 Markdown 阅读。").assertIsDisplayed()
        org.junit.Assert.assertEquals("窗口切换草稿",vm.composer.state.value.draft)
        compose.runOnIdle { width.value=1200.dp }
        compose.onNodeWithTag("two-pane").assertExists()
        compose.onNodeWithText("请展示原生 Markdown 阅读。").assertIsDisplayed()
        org.junit.Assert.assertEquals("窗口切换草稿",vm.composer.state.value.draft)
    }
    @Test @Config(qualifiers="w1200dp-h800dp-xhdpi") fun wideWindowUsesListAndDetail() {
        launch();fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Reading && !vm.state.value.busy }
        compose.onNodeWithTag("two-pane").assertExists();compose.onNodeWithTag("composer").assertExists()
        capture("phase4-wide-jvm")
    }
    @Test @Config(qualifiers="w1200dp-h800dp-xhdpi") fun largeTextFallsBackWithoutLosingDraft() {
        launch("dark",2f);fixtureList();compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.composer.state.value.ready }
        compose.onNodeWithTag("two-pane").assertDoesNotExist()
        compose.onNodeWithTag("composer").performTextInput("大字草稿")
        compose.onNodeWithContentDescription("发送").assertIsDisplayed()
    }
    /**
     * 11-16: a frame every 200 ms must not pull a reader who scrolled up; the pill goes back to the newest, and a send
     * after reading above follows the bottom again (iOS ConversationView has the same rules).
     */
    @Test fun readingAboveHoldsItsPlaceWhileFramesArrive() {
        var seq = 0L
        var made = 0
        var streams = 0
        // The frames are handed in from the test, as the live stream would, so nothing waits on a clock.
        val frames = kotlinx.coroutines.flow.MutableSharedFlow<LiveFrame>(extraBufferCapacity = 16)
        val streaming = object : ReadApi by FixtureApi() {
            override fun forSource(app: String): ReadApi = this
            override fun events(device: String, chat: String): kotlinx.coroutines.flow.Flow<LiveFrame> {
                streams += 1
                return frames
            }
        }
        launch(api = { streaming });fixtureList()
        compose.onNodeWithTag("chat-search").performTextInput("performance")
        compose.onNodeWithTag("chat-search").performImeAction()
        compose.waitUntil(10000) { !vm.state.value.busy && vm.state.value.chats.singleOrNull()?.id=="performance" }
        openChat("长会话性能示例","performance")
        compose.waitUntil(10000) { streams > 0 }
        compose.waitUntil(10000) { vm.state.value.messages.size >= 200 && !vm.state.value.busy }
        fun frame() {
            made += 1;seq += 1
            compose.runOnIdle { frames.tryEmit(LiveFrame(seq, false, listOf(Message("stream-$made", "assistant", "新输出第 $made 条")), null)) }
        }
        val before = vm.state.value.messages.size
        // Reading above: the frames that keep arriving leave the page where it is.
        compose.onNodeWithTag("messages").performTouchInput { swipeDown() }
        compose.waitForIdle()
        org.junit.Assert.assertFalse(atBottom())
        val held = scrollValue()
        repeat(3) { frame() }
        compose.waitUntil(10000) { vm.state.value.messages.size > before }
        compose.waitForIdle()
        org.junit.Assert.assertFalse(atBottom())
        org.junit.Assert.assertEquals(held, scrollValue(), 2f)
        // The pill says there is more below; it goes back to the newest.
        compose.onNodeWithContentDescription("有新消息，回到底部").assertExists().performClick()
        compose.waitUntil(10000) { atBottom() }
        // A send after reading above follows the bottom again.
        compose.onNodeWithTag("messages").performTouchInput { swipeDown() }
        compose.waitForIdle()
        org.junit.Assert.assertFalse(atBottom())
        compose.onNodeWithTag("composer").performTextInput("边看边发")
        compose.onNodeWithContentDescription("发送").performClick()
        compose.waitUntil(10000) { atBottom() }
    }
    private fun scrollValue():Float {
        val range=compose.onNodeWithTag("messages").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.VerticalScrollAxisRange]
        return range.value()
    }
    private fun capture(name:String) {
        compose.waitForIdle()
        compose.runOnIdle {
            val view=androidView.rootView
            val bitmap=android.graphics.Bitmap.createBitmap(view.width,view.height,android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val file=File("build/ui-evidence/$name.png");file.parentFile?.mkdirs()
            file.outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG,100,it) }
            bitmap.recycle()
        }
    }
    @Test fun lightFixtureEvidence() {
        launch();compose.waitUntil(10000) { vm.state.value.screen==Screen.Login && !vm.state.value.busy };capture("01-login-light-jvm")
        openDemo();capture("02-login-fixture-jvm")
        compose.onNodeWithText("进入示例").performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Devices && !vm.state.value.busy };capture("03-devices-jvm")
        compose.onNodeWithText("测试电脑 A").performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Chats && !vm.state.value.busy };capture("04-chats-jvm")
        compose.onNodeWithText("原生阅读示例").performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Reading && !vm.state.value.busy };compose.onNodeWithTag("messages").performScrollToIndex(0);capture("05-reading-light-jvm")
        compose.onNodeWithTag("messages").performTouchInput { swipeUp() };capture("06-code-table-jvm")
    }
    @Test fun darkLargeTextEvidence() {
        launch("dark",2f)
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Login && !vm.state.value.busy }
        compose.onNodeWithContentDescription("设置").performClick()
        capture("07-settings-dark-large-jvm")
        compose.onNodeWithText("开发者选项").performScrollTo().performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Developer }
        capture("09-developer-dark-large-jvm")
    }
    /** 设置 → 关于遥应 → 隐私政策 opens the policy in the phone's browser, as 登录's links open the web account page. */
    @Test fun privacyPolicyOpensInTheBrowser() {
        launch();compose.waitUntil(10000) { vm.state.value.screen==Screen.Login && !vm.state.value.busy }
        compose.onNodeWithContentDescription("设置").performClick()
        compose.onNodeWithText("关于遥应").performScrollTo().performClick()
        compose.onNodeWithText("隐私政策").performScrollTo().performClick()
        val opened=org.robolectric.Shadows.shadowOf(androidx.test.core.app.ApplicationProvider.getApplicationContext<android.app.Application>()).nextStartedActivity
        org.junit.Assert.assertEquals(android.content.Intent.ACTION_VIEW,opened.action)
        org.junit.Assert.assertEquals("https://pocketagentdesk.com/privacy",opened.dataString)
    }
    @Test fun nativeLoginFieldsEvidence() {
        launch()
        compose.runOnIdle { vm.connect("https://fixture.example.invalid") }
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Login && !vm.state.value.busy }
        // As the web account page: the account and the password, nothing about the service.
        compose.onNodeWithText("邮箱或账号",substring=false).assertIsDisplayed()
        compose.onNodeWithText("密码",substring=false).assertIsDisplayed()
        compose.onNode(hasText("登录") and hasClickAction()).assertIsNotEnabled()
        compose.onNodeWithText("服务地址").assertDoesNotExist()
        capture("08-native-login-jvm")
    }
    /** 第二批 A3：通用布局的助手在时间线里画批准卡和提问卡，点按钮后按统一地址答复，请求体正确。 */
    @Test fun genericCardsAnswerThroughTheUnifiedRoute() {
        launch();fixtureList();openChat("测试对话 B","test-waiting")
        compose.waitUntil(10000) { vm.composer.state.value.control.raw.contains("approval-7") }
        compose.onNodeWithTag("messages").performScrollToKey("interactions")
        // 横条用卡片的 title（A3），卡片里也有同一句。
        compose.onNodeWithContentDescription("测试助手想运行命令，去处理").assertExists()
        compose.onAllNodesWithText("测试助手想运行命令").onFirst().assertExists()
        compose.onNodeWithText("npm test",substring=true).assertExists()
        compose.onNodeWithText("允许一次").performScrollTo().performClick()
        compose.waitUntil(10000) { vm.fixtureWorld!!.testingAnswers.size==1 }
        val approval=vm.fixtureWorld!!.testingAnswers.first()
        org.junit.Assert.assertEquals("approval-7",approval.string("question_id"))
        org.junit.Assert.assertEquals("[\"允许一次\"]",approval.getJSONObject("answers").getJSONArray("decision").toString())
        org.junit.Assert.assertFalse(approval.has("answer_revision"))   // 空的原样不带
        compose.waitUntil(10000) { !vm.composer.state.value.control.raw.contains("approval-7") }
        // 提问卡：两题，第一题单选带手写、第二题多选；选完点「提交」。
        compose.onNodeWithTag("messages").performScrollToKey("interactions")
        compose.onNodeWithText("选方案").assertExists()
        compose.onNodeWithContentDescription("选择方案 A").performScrollTo().performClick()
        compose.onNodeWithContentDescription("选择a.py").performScrollTo().performClick()
        compose.onNodeWithText("提交").performScrollTo().performClick()
        compose.waitUntil(10000) { vm.fixtureWorld!!.testingAnswers.size==2 }
        val question=vm.fixtureWorld!!.testingAnswers[1]
        org.junit.Assert.assertEquals("question-8",question.string("question_id"))
        org.junit.Assert.assertEquals("rev-1",question.string("answer_revision"))
        org.junit.Assert.assertEquals("[\"方案 A\"]",question.getJSONObject("answers").getJSONArray("plan").toString())
        org.junit.Assert.assertEquals("[\"a.py\"]",question.getJSONObject("answers").getJSONArray("files").toString())
    }
    /** 第二批 A3：此刻不能批准时按钮灰掉，原因写在卡片里。 */
    @Test fun aGenericApprovalThatCannotHappenNowIsGreyedWithTheReason() {
        launch();fixtureList()
        vm.fixtureWorld!!.testingApproveBlocked="这台电脑的测试助手暂时不能批准"
        openChat("测试对话 B","test-waiting")
        compose.waitUntil(10000) { vm.composer.state.value.control.raw.contains("approval-7") }
        compose.onNodeWithTag("messages").performScrollToKey("interactions")
        compose.onNodeWithText("允许一次").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithText("这台电脑的测试助手暂时不能批准").assertExists()
    }
    /** 第二批 A2：控制态里有 capabilities_now 时，Codex 输入区的模式按钮只看此刻 settings。 */
    @Test fun codexModeChipFollowsCapabilitiesNow() {
        launch();fixtureList()
        vm.fixtureWorld!!.codexCapsNow=null
        openChat("原生阅读示例","demo")
        compose.waitUntil(10000) { vm.composer.state.value.control.available }
        compose.onNodeWithContentDescription("模式与操作").assertExists()
        compose.onNodeWithContentDescription("返回").performClick()
        compose.waitUntil(10000) { vm.state.value.screen==Screen.Chats && !vm.state.value.busy }
        vm.fixtureWorld!!.codexCapsNow=org.json.JSONObject("""{"settings":["model","effort"],"send_modes":["send","steer","queue"]}""")
        openChat("原生阅读示例","demo")
        compose.waitUntil(10000) { vm.composer.state.value.control.available }
        compose.onNodeWithContentDescription("模型：测试模型 · 中").assertExists()
        // Other commands may still need the gear, but the plan toggle must be absent.
        if (compose.onAllNodesWithContentDescription("模式与操作").fetchSemanticsNodes().isNotEmpty()) {
            compose.onNodeWithContentDescription("模式与操作").performClick()
            compose.onNodeWithText("计划模式").assertDoesNotExist()
            compose.onNodeWithText("先出计划，你确认后再执行").assertDoesNotExist()
        }
    }

    /**
     * 11-29 注册开关：登录下面那一行分开三种状态。读不到时是「重新检查是否开放注册」，不是「暂未开放注册」；点了再读，
     * 服务器说开着就出现「创建账号」「忘记密码？」；服务器明确说 false 才是「暂未开放注册」。
     */
    @Test fun emptyComputerListShowsBindingStepsAndRefresh() {
        var reads = 0
        val relay = object : ReadApi by FixtureApi() {
            override fun forSource(app: String): ReadApi = this
            override suspend fun account(): Account {
                reads++
                return Account(emptyList(), "test@example.invalid")
            }
        }
        launch(api = { relay })
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        compose.onNodeWithText("1. 在电脑上安装并打开遥应").assertExists()
        compose.onNodeWithText("2. 用同一个账号登录").assertExists()
        compose.onNodeWithText("3. 点「绑定这台电脑」").assertExists()
        val before = reads
        compose.onNodeWithText("刷新").performClick()
        compose.waitUntil(10000) { reads > before }
    }

    @Test fun signupLineTellsUnknownApartFromNotOpen() {
        val relay = object : ReadApi by FixtureApi() {
            /** What /account/config says about sign-ups; null is an address that does not answer. */
            var email: Boolean? = null
            override fun forSource(app: String): ReadApi = this
            override suspend fun accountConfig(): org.json.JSONObject {
                val said = email ?: throw java.io.IOException("network unreachable")
                return org.json.JSONObject().put("version", "test").put("email_enabled", said)
            }
            // Not signed in: the app stops on 登录.
            override suspend fun account(): Account = throw ServiceFailure(401)
        }
        launch(api = { relay })
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        // 读不成：还不知道，给一个可以再查一次的按钮，不说「暂未开放注册」；启动那句「连不上服务器」还挂着。
        compose.waitUntil(10000) { vm.state.value.emailSignup == EmailSignup.Unknown && !vm.state.value.emailSignupReading }
        compose.onNodeWithText("暂未开放注册").assertDoesNotExist()
        compose.onNodeWithText("重新检查是否开放注册").assertExists()
        compose.onNodeWithText("连不上服务器，请检查网络后重试。").assertExists()
        compose.onNodeWithText("network unreachable").assertDoesNotExist()
        compose.onNodeWithText("详细信息").performClick()
        compose.onNodeWithText("network unreachable").assertExists()
        // 点一下，这次读通了：服务器说开着，「创建账号」出来，那句自相矛盾的「连不上服务器」跟着走（11-29 复审）。
        relay.email = true
        compose.onNodeWithText("重新检查是否开放注册").performClick()
        compose.waitUntil(10000) { vm.state.value.emailSignup == EmailSignup.Open }
        compose.onNodeWithText("创建账号").assertExists()
        compose.onNodeWithText("忘记密码？").assertExists()
        compose.onNodeWithText("连不上服务器，请检查网络后重试。").assertDoesNotExist()
        // 服务器明确说 false：才写「暂未开放注册」。
        relay.email = false
        compose.runOnIdle { vm.checkSignup() }
        compose.waitUntil(10000) { vm.state.value.emailSignup == EmailSignup.Closed }
        compose.onNodeWithText("暂未开放注册").assertExists()
        compose.onNodeWithText("重新检查是否开放注册").assertDoesNotExist()
    }

}
