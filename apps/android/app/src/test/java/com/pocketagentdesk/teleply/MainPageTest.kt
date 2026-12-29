package com.pocketagentdesk.teleply

import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import kotlinx.coroutines.flow.onEach
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MainPageTest {
    private val compose = createComposeRule()

    // Android reads the font scale when the activity is created.
    private val scale = object : TestWatcher() {
        override fun starting(description: Description) {
            if (description.methodName.startsWith("largeWords")) RuntimeEnvironment.setFontScale(1.6f)
        }

        override fun finished(description: Description) {
            if (description.methodName.startsWith("largeWords")) RuntimeEnvironment.setFontScale(1f)
        }
    }
    @get:Rule val rules: RuleChain = RuleChain.outerRule(scale).around(compose)

    private fun stage(theme: String = "light", api: () -> ReadApi = { SampleApi() }): SampleStage {
        val stage = SampleStage(compose, theme, api)
        stage.open()
        compose.waitUntil(10_000) { pick(stage).bar && compose.onAllNodesWithTag("main-mic").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        return stage
    }

    private fun pick(stage: SampleStage) = stage.vm.workspace.state.value.newPick(stage.vm.state.value.catalog)
    private fun node(tag: String) = compose.onNodeWithTag("main-$tag")
    private fun bounds(tag: String) = node(tag).fetchSemanticsNode().boundsInRoot
    private fun words(text: String) = compose.onNodeWithText(text, useUnmergedTree = true)
    private fun near(dp: Int, pixels: Float) = assertEquals(dp.toFloat(), pixels / 3f, .6f)
    private fun panel(stage: SampleStage, tag: String) {
        node(tag).performClick()
        compose.waitUntil(10_000) { stage.vm.workspace.state.value.pane == "new" }
    }

    @Test fun dimensions() {
        val stage = stage()
        stage.shot("lane-main-light")
        with(bounds("ask")) { near(18, left); near(394, right); near(822, top); near(878, bottom) }
        with(bounds("effort")) { near(764, top); near(812, bottom) }
        with(bounds("model")) { near(720, top); near(764, bottom) }
        near(47, bounds("add").center.x)
        near(365, bounds("mic").center.x)
        near(70, words("想做什么？").fetchSemanticsNode().boundsInRoot.left)
        near(55, words(pick(stage).title).fetchSemanticsNode().boundsInRoot.left)
        near(83, words("日本行程第三天改奈良").fetchSemanticsNode().boundsInRoot.left)
        near(66, bounds("suggestion-0").height)
        near(18, compose.onNodeWithContentDescription("打开导航").fetchSemanticsNode().boundsInRoot.left)
    }

    @Test fun suggestions() {
        checkSuggestions(stage(), "2/4", "4/5")
    }

    // SampleDesk has already finished one and three steps. Exercise the preceding steps as well.
    @Test fun earlierSteps() {
        checkSuggestions(stage { EarlierApi() }, "1/4", "3/5")
    }

    private class EarlierApi(private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = EarlierApi(real.forSource(app))
        override fun deskFeed(device: String, rows: Int, again: Boolean) = real.deskFeed(device, rows, again).onEach { frame ->
            frame.data.rows("live") { record ->
                if (record.string("key") in setOf("codex:cust", "antigravity:ppt")) {
                    val plan = record.getJSONObject("plan")
                    val done = plan.getInt("done") - 1
                    val items = plan.getJSONArray("items")
                    plan.put("done", done)
                    items.getJSONObject(done).put("state", "now")
                    items.getJSONObject(done + 1).put("state", "todo")
                    record.put("step", items.getJSONObject(done).string("text"))
                }
            }
        }
    }

    private fun checkSuggestions(stage: SampleStage, second: String, third: String) {
        val vm = stage.vm
        node("suggestion-0").assert(hasText("日本行程第三天改奈良") and hasContentDescription("等你回答"))
        words("等你回答").assertDoesNotExist()
        node("suggestion-1").assert(hasText("客户表去重、按城市分") and hasText(second))
        node("suggestion-2").assert(hasText("季度汇报第 5 页的图") and hasText(third))
        node("suggestion-0").performClick()
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Reading }
        assertEquals("claude", vm.state.value.app)
        assertEquals("trip", vm.state.value.chat?.id)
    }

    @Test fun add() = panel(stage(), "add")
    @Test fun write() = panel(stage(), "box")
    @Test fun speak() = panel(stage(), "mic")
    @Test fun choose() = panel(stage(), "model")

    @Test fun entryIsSetBeforeOpeningAndProtectedWhileCovered() {
        val vm = stage().vm
        compose.runOnIdle {
            val s = vm.state.value
            assertTrue(beginNew(NewEntry.Speak, s, vm))
            assertEquals(NewEntry.Speak, vm.workspace.entry)
            assertEquals("new", vm.workspace.state.value.pane)
            assertFalse(beginNew(NewEntry.Add, s, vm))
            assertEquals(NewEntry.Speak, vm.workspace.entry)
        }
    }

    @Test fun pendingEntryIsProtected() {
        val vm = stage().vm
        compose.runOnIdle {
            vm.startNew(text = "草稿")
            assertNotNull(vm.state.value.pendingNew)
            val before = vm.workspace.entry
            assertFalse(beginNew(NewEntry.Add, vm.state.value, vm))
            assertEquals(before, vm.workspace.entry)
        }
    }

    @Test fun readingCannotChangeEntry() {
        val vm = stage().vm
        compose.runOnIdle { vm.open(Chat("cust", "客户表去重、按城市分", app = "codex")) }
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Reading && !vm.state.value.busy }
        compose.runOnIdle {
            val before = vm.workspace.entry
            assertFalse(beginNew(NewEntry.Add, vm.state.value, vm))
            assertEquals(before, vm.workspace.entry)
        }
    }

    @Test fun fastSwitch() {
        val stage = stage()
        val before = pick(stage).fast
        node("fast").performClick()
        compose.waitUntil(10_000) { pick(stage).fast != before }
        node("fast").performClick()
        compose.waitUntil(10_000) { pick(stage).fast == before }
    }

    private class OldApi(private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = OldApi(real.forSource(app))
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject =
            real.detail(device, route, query, body).also { if (route == "chat/new/options") it.remove("teleply_new") }
    }

    @Test fun oldComputerKeepsFast() {
        val stage = stage { OldApi() }
        fun speed() = JSONObject(stage.vm.workspace.state.value.saved).opt("new_speed")
        val before = speed()
        assertTrue(pick(stage).fastSilent)
        node("fast").performClick()
        words("电脑端更新以后，新对话才有 Fast").assertIsDisplayed()
        assertEquals(before, speed())
    }

    @Test fun draftSurvivesReading() {
        val stage = stage()
        val vm = stage.vm
        compose.runOnIdle { vm.workspace.edit("first_message", "第一行\n第二行") }
        words("第一行 第二行").assertIsDisplayed()
        stage.shot("lane-main-words")
        compose.runOnIdle { vm.open(Chat("cust", "客户表去重、按城市分", app = "codex")) }
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Reading && !vm.state.value.busy }
        compose.runOnIdle { vm.back() }
        compose.waitUntil(10_000) { vm.workspace.state.value.run { key?.chat == "@new" && ready } }
        words("第一行 第二行").assertIsDisplayed()
    }

    /** Antigravity as it is on a computer that does not name its models. */
    private class BareApi(private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = BareApi(real.forSource(app))
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject =
            real.detail(device, route, query, body).also {
                if (route == "chat/new/options" && query["app"] == "antigravity") it.put("models", JSONArray()).put("default_model_id", "")
            }
    }

    @Test fun assistantWithoutLevels() {
        val stage = stage { BareApi() }
        compose.waitUntil(10_000) { stage.vm.state.value.newableApps()?.contains("antigravity") == true }
        compose.runOnIdle { stage.vm.startNew("antigravity", open = false) }
        compose.waitUntil(10_000) { stage.vm.workspace.state.value.run { key?.app == "antigravity" && ready && !newOptionsPending } }
        node("effort").assertDoesNotExist()
        words("Antigravity").assertIsDisplayed()
        stage.shot("lane-main-nobar")
        panel(stage, "model")
    }

    @Test fun greetings() {
        assertEquals(listOf("夜深了", "早上好", "早上好", "中午好", "中午好", "下午好", "下午好", "晚上好", "晚上好"),
            listOf(4, 5, 10, 11, 12, 13, 17, 18, 23).map(::homeGreeting))
    }

    @Test fun haze() {
        val box = Rect(54f, 2466f, 1182f, 2634f)
        val words = listOf(null, Rect(165f, 2190f, 450f, 2262f))
        val place = requireNotNull(mainPlace(1236f, box, 1800f, words, 3f))
        assertEquals(412.0, place.width, .001)
        assertEquals(57.0, place.low, .001)
        assertEquals(GoldBox(55.0, 187.0, 150.0, 211.0), place.words.single())
        val wide = requireNotNull(mainPlace(2100f, box, 1800f, words, 3f))
        assertEquals(560.0, wide.width, .001)
        assertEquals(GoldBox(-15.0, 187.0, 80.0, 211.0), wide.words.single())
        assertNull(mainPlace(1236f, null, 1800f, words, 3f))
    }

    @Test fun elapsed() {
        assertEquals("", mainElapsed(1L, 30_001L))
        assertEquals("7分", mainElapsed(1L, 420_001L))
        assertEquals("2时", mainElapsed(1L, 7_800_001L))
    }

    @Test fun dark() = stage("dark").shot("lane-main-dark")

    @Test
    @Config(qualifiers = "zh-rCN-w412dp-h540dp-xxhdpi")
    fun largeWordsScrollOnShortScreens() {
        stage()
        val bottom = bounds("ask")
        node("suggestion-2").performScrollTo().assertIsDisplayed()
        val scroll = compose.onNode(hasScrollAction()).fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange]
        assertTrue(scroll.value() > 0f)
        assertEquals(bottom, bounds("ask"))
    }

    @Test fun largeWords() {
        val stage = stage()
        stage.shot("lane-main-large")
        assertTrue(bounds("suggestion-0").height > 66 * 3)
        compose.onNode(hasScrollAction()).assertIsDisplayed()
        for (tag in listOf("model", "effort", "ask")) node(tag).assertIsDisplayed()
        assertTrue(bounds("suggestion-2").bottom <= bounds("model").top)
    }
}
