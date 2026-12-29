package com.pocketagentdesk.teleply

import androidx.activity.ComponentActivity
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LeftListTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private fun topic(id: Int): HomeThing {
        val top = DeskItem("codex:$id", "codex", "Topic $id", at = id.toLong(), folder = "One")
        val items = listOf(top, DeskItem("claude:a$id", "claude", at = 11), DeskItem("codex:b$id", "codex", at = 20))
        return HomeThing(DeskRow("thread:${top.key}", "one", "", false, 0, top.at, 4, items), items.map { HomeMember(it, null) })
    }

    @Test fun onlyOneCopyLightsAndChildrenBelongToTheirOwnCopy() {
        val all = (1..11).map(::topic)
        val recent = homeRecents(all)
        val folders = homeProjects(all)
        val owner = all.last()
        val child = "claude:a11"
        val root = owner.top.item.key
        val loose = Chat("other", "Other", app = "codex")
        fun lines(current: String?, open: Boolean = true, selected: HomeThing? = owner, filtered: Boolean = false,
                  unfolded: Set<String> = emptySet()): List<LeftLine> {
            val rows = leftLines(if (filtered) emptyList() else recent, open, listOf(owner), true,
                if (filtered) emptyList() else folders, setOf("One"), unfolded, current, selected, loose) { true }
            assertEquals(rows.size, rows.distinctBy { it.key }.size)
            return rows
        }
        fun bright(rows: List<LeftLine>) = rows.filter {
            it is LeftLine.Row && it.bright || it is LeftLine.Kid && it.bright || it is LeftLine.Loose
        }.map { it.key }
        assertEquals(LeftPlace.Recent, leftLit(recent, true, folders, owner))
        assertEquals(LeftPlace.Chat, leftLit(recent, false, folders, owner))
        assertEquals(LeftPlace.Chat, leftLit(recent, true, folders, all.first()))
        assertNull(leftLit(emptyList(), true, emptyList(), owner))
        assertNull(leftLit(recent, true, folders, null))
        assertEquals(listOf("recent.$root"), bright(lines(root)))
        assertEquals(listOf("chat.$root"), bright(lines(root, false)))
        assertEquals(listOf("chat.codex:1"), bright(lines("codex:1", selected = all.first())))
        assertEquals("recent.$root/$child", lines(child).filterIsInstance<LeftLine.Kid>().single().key)
        assertEquals(listOf("chat.$root/$child"), bright(lines(child, false)))
        val expanded = lines(child, unfolded = setOf("recent.$root", "chat.$root", "pin.$root"))
        assertEquals(listOf("recent.$root/$child"), bright(expanded))
        val kids = expanded.filterIsInstance<LeftLine.Kid>()
        assertEquals(6, kids.size)
        assertEquals(listOf("codex:b11", child), kids.take(2).map { it.member.item.key })
        assertTrue(kids[1].last)
        assertEquals(3, expanded.filterIsInstance<LeftLine.More>().count { it.loading })
        assertTrue(bright(lines(root, filtered = true)).isEmpty())
        assertTrue(bright(lines(null, selected = null)).isEmpty())
        assertEquals(loose, (lines(chatKey(loose), selected = null).last() as LeftLine.Loose).chat)
    }

    private fun tag(id: String) = compose.onNodeWithTag(id)
    private fun label(name: String) = compose.onNodeWithText(name)
    private fun menu() = compose.onNodeWithContentDescription("打开导航").performClick()
    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }
    private fun start(theme: String = "light") = SampleStage(compose, theme).also {
        it.open()
        menu()
        tag("left-list").assertIsDisplayed()
    }

    private val topics = SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected) and hasAnyAncestor(hasTestTag("left-rows"))

    @Test fun recentAndTenChildren() {
        val stage = start()
        stage.shot("lane-list-light")
        compose.onAllNodes(topics).assertCountEquals(10)
        label("最近").performClick()
        compose.onAllNodes(topics).assertCountEquals(0)
        label("最近").performClick()
        compose.onAllNodes(topics).assertCountEquals(10)
        label("最近").performClick()
        label("家里").performClick()
        val count = tag("unfold-chat.codex:move")
        count.assertTextEquals("10").performClick()
        compose.waitUntil(5000) { compose.onAllNodesWithText("搬一次家要花多少钱").fetchSemanticsNodes().isNotEmpty() }
        tag("left-rows").performScrollToKey("chat.codex:move")
        stage.shot("lane-list-unfold")
        for (name in listOf("比三家搬家公司", "退房交接", "宽带移机", "水电燃气过户", "旧沙发卖掉还是扔掉",
            "冰箱怎么搬", "书怎么装箱", "新家摆放", "改收货地址", "搬一次家要花多少钱")) label(name).assertIsDisplayed()
        count.performClick()
        label("比三家搬家公司").assertDoesNotExist()
        label("搬家清单").performClick()
        compose.waitUntil(5000) { stage.vm.state.value.chat?.id == "move" }
        tag("left-list").assertDoesNotExist()
    }

    private fun source(app: String) = tag("left-source-$app")

    @Test fun filtersCombineAndReset() {
        val stage = start()
        val top = tag("left-search").getUnclippedBoundsInRoot().top
        tag("left-search").assertHeightIsEqualTo(44.dp)
        assertEquals(top + 50.dp, tag("left-rows").getUnclippedBoundsInRoot().top)
        tag("left-filter").performClick()
        val apps = listOf("codex", "claude", "deepseek", "antigravity")
        for (app in apps) {
            source(app).assertIsOff().assertHeightIsEqualTo(44.dp)
            assertEquals(top + 51.dp, source(app).getUnclippedBoundsInRoot().top)
        }
        assertEquals(top + 107.dp, tag("left-rows").getUnclippedBoundsInRoot().top)
        fun only(vararg allowed: String) {
            val names = allowed.map { sourceName(it, stage.vm.state.value.catalog) }
            val rows = compose.onAllNodes(topics).fetchSemanticsNodes()
            assertEquals(names.toSet(), rows.map { it.config[SemanticsProperties.ContentDescription].first() }.toSet())
        }
        source("codex").performClick()
        only("codex")
        stage.shot("lane-list-filter")
        source("claude").performClick()
        only("codex", "claude")
        stage.shot("lane-list-two")
        source("codex").performClick()
        only("claude")
        for (app in apps - "claude") source(app).performClick()
        apps.forEach { source(it).assertIsOff() }
        only(*apps.toTypedArray())
    }

    @Test fun usageDismissesBeforeTheDrawer() {
        val stage = start()
        val panel = tag("usage-panel")
        val button = tag("left-usage")
        panel.assertDoesNotExist()
        button.performClick()
        panel.assertIsDisplayed()
        assertEquals(button.getUnclippedBoundsInRoot().bottom - 62.dp, panel.getUnclippedBoundsInRoot().bottom)
        stage.shot("lane-list-usage")
        panel.performTouchInput { click() }
        panel.assertIsDisplayed()
        button.performClick()
        panel.assertDoesNotExist()
        button.performClick()
        tag("left-rows").performTouchInput { click(topCenter) }
        panel.assertDoesNotExist()
        button.performClick()
        panel.assertIsDisplayed()
        back()
        panel.assertDoesNotExist()
        tag("left-list").assertIsDisplayed()
    }

    @Test fun searchIsPrivateToTheDrawer() {
        val stage = start()
        tag("left-search").performClick()
        tag("left-find").assertIsFocused().performTextInput("搬家")
        assertEquals("", stage.vm.state.value.query)
        compose.mainClock.advanceTimeBy(500)
        label("搬家清单").assertIsDisplayed()
        compose.onAllNodes(hasClickAction() and hasAnyAncestor(hasScrollToIndexAction())).assertCountEquals(1)
        stage.shot("lane-list-search")
        assertEquals("", stage.vm.state.value.query)
        back()
        tag("left-find").assertDoesNotExist()
        tag("left-rows").assertIsDisplayed()
        assertEquals("", stage.vm.state.value.query)
    }

    @Test fun openingAnOlderResultRevealsItsProjectOnce() {
        val stage = start()
        tag("left-search").performClick()
        tag("left-find").performTextInput("搬家")
        label("搬家清单").performClick()
        compose.waitUntil(5000) { stage.vm.state.value.chat?.id == "move" && !stage.vm.state.value.busy }
        menu()
        tag("unfold-chat.codex:move").assertIsDisplayed()
        label("搬家清单").assertIsSelected()
        label("家里").performClick()
        label("搬家清单").assertDoesNotExist()
        tag("left-rows").performScrollToIndex(0)
        label("最近").assertIsDisplayed()
        label("搬家清单").assertDoesNotExist()
    }

    @Test fun orderAndPencil() {
        val stage = start()
        val pencil = tag("left-new")
        val settings = tag("left-settings")
        val pen = pencil.getUnclippedBoundsInRoot()
        val gear = settings.getUnclippedBoundsInRoot()
        assertEquals(tag("left-list").getUnclippedBoundsInRoot().bottom - 15.dp, gear.bottom)
        assertEquals(gear.left - 60.dp, pen.left)
        assertEquals(gear.top, pen.top)
        pencil.assertWidthIsEqualTo(50.dp).assertHeightIsEqualTo(50.dp)
        settings.assertWidthIsEqualTo(50.dp).assertHeightIsEqualTo(50.dp)
        pencil.performClick()
        tag("left-list").assertDoesNotExist()
        tag("home").assertIsDisplayed()
        assertNull(stage.vm.workspace.state.value.pane)
        menu()
        tag("left-filter").performClick()
        val apps = listOf("codex", "claude", "antigravity", "deepseek")
        fun order() = apps.sortedBy { source(it).getUnclippedBoundsInRoot().left }
        val before = order()
        settings.performClick()
        label("助手顺序").performClick()
        tag("home-down-" + before.first()).performClick()
        tag("home-order-done").performClick()
        label("全部设置").assertExists()
        back()
        assertEquals(before.take(2).reversed() + before.drop(2), order())
        label("毕业论文参考文献").performClick()
        compose.waitUntil(5000) { stage.vm.state.value.screen == Screen.Reading && !stage.vm.state.value.busy }
        menu()
        pencil.performClick()
        tag("left-list").assertDoesNotExist()
        tag("home").assertIsDisplayed()
        assertEquals(Screen.Chats, stage.vm.state.value.screen)
        assertNull(stage.vm.workspace.state.value.pane)
    }

    /** A computer with one assistant more than this app knows by itself. */
    private class FifthApi(private val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = FifthApi(real.forSource(app))
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject =
            real.detail(device, route, query, body).also {
                if (route == "chat/projects") it.getJSONArray("apps").put(JSONObject().put("app", "testing").put("name", "测试助手"))
            }
    }

    @Test fun extraSourcesFromTheComputerAreKept() {
        SampleStage(compose) { FifthApi() }.open()
        menu()
        tag("left-filter").performClick()
        for (app in listOf("codex", "claude", "deepseek", "antigravity", "testing")) source(app).performClick()
        source("testing").assertIsOff()
        compose.onAllNodes(topics).assertCountEquals(10)
    }

    @Test fun dark() {
        val stage = start("dark")
        tag("left-filter").performClick()
        source("codex").performClick()
        source("claude").performClick()
        stage.shot("lane-list-dark")
    }

    @Test fun large() {
        RuntimeEnvironment.setFontScale(1.6f)
        try {
            start().shot("lane-list-large")
        } finally {
            RuntimeEnvironment.setFontScale(1f)
        }
    }

    @Test fun columnFollowsOnlyChangedConversationsOutsideTheViewport() {
        val vm = compose.runOnUiThread { ReaderViewModel(UiMemoryStore(), apiFactory = { FixtureApi() }) }
        val rows = (1..40).map { topic(it).row }
        val desk = mutableStateOf(DeskState(device = "pc", offered = true, book = DeskBook(ready = true,
            order = rows.map { it.id }, rows = rows.associateBy { it.id })))
        val prefs = compose.activity.getSharedPreferences(FoldPrefs, 0)
        var current by mutableStateOf<Chat?>(null)
        compose.setContent {
            val s = ReaderState(screen = if (current == null) Screen.Chats else Screen.Reading, app = "codex",
                device = Computer("pc", "Computer", true), chat = current)
            val home = remember { HomeState(vm, prefs, "column") }
            home.feed(s, desk, remember { mutableStateOf(emptyList()) })
            TeleplyTheme("light") { LeftList(s, vm, home, open = true, column = true, close = {}) }
        }
        tag("left-new").assertDoesNotExist()
        tag("left-settings").assertIsDisplayed()
        compose.runOnIdle { current = Chat("10", "Topic 10", app = "codex") }
        tag("left-new").assertIsDisplayed()
        label("Topic 10").assertIsSelected().assertIsDisplayed()
        val at = label("Topic 10").getUnclippedBoundsInRoot().top
        compose.runOnIdle { current = Chat("11", "Topic 11", app = "codex") }
        label("Topic 11").assertIsSelected()
        assertEquals(at, label("Topic 10").getUnclippedBoundsInRoot().top)
        tag("left-rows").performScrollToIndex(0)
        label("Topic 10").assertDoesNotExist()
        compose.runOnIdle { current = Chat("12", "Topic 12", app = "codex") }
        label("Topic 12").assertIsDisplayed().assertIsSelected()
    }

    private class Reads {
        var presence = 0
        var quota = 0
    }

    private class CountApi(val reads: Reads, val real: ReadApi = SampleApi()) : ReadApi by real {
        override fun forSource(app: String): ReadApi = CountApi(reads, real.forSource(app))
        override suspend fun account(): Account {
            reads.presence++
            return real.account()
        }
        override suspend fun directoryUsage(device: String, agent: String): JSONObject {
            reads.quota++
            return real.directoryUsage(device, agent)
        }
    }

    @Test fun readsFollowTheDrawer() {
        val reads = Reads()
        val api = CountApi(reads)
        // A fixture login disables presence. Use the ordinary login path against the same in-memory computer.
        var time = System.currentTimeMillis()
        val vm = compose.runOnUiThread { ReaderViewModel(UiMemoryStore(), now = { time }, apiFactory = { api }) }
        compose.setContent {
            val s by vm.state.collectAsState()
            TeleplyTheme("light") { ReaderApp(s, vm) }
        }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        compose.runOnIdle { vm.login("demo", "test") }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        label("测试电脑 A").performClick()
        compose.waitUntil(10000) { vm.desk.state.value.on && vm.workspace.state.value.ready }
        fun advance(ms: Long) {
            // Age the successful quota cache independently of the UI clock.
            time += 65000
            compose.mainClock.advanceTimeBy(ms)
            compose.waitForIdle()
        }
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(1))
        compose.waitForIdle()
        val initial = reads.presence
        val warm = reads.quota
        time += 65000
        menu()
        tag("left-usage").performClick()
        assertEquals(initial + 1, reads.presence)
        val first = reads.quota
        assertTrue(first > warm)
        advance(4000)
        assertEquals(initial + 1, reads.presence)
        advance(1200)
        assertEquals(initial + 2, reads.presence)
        assertEquals(first, reads.quota)
        advance(23000)
        assertEquals(first, reads.quota)
        advance(2800)
        assertTrue(reads.quota > first)
        tag("left-usage").performClick()
        val hidden = reads.quota
        advance(31000)
        assertEquals(hidden, reads.quota)
        tag("left-usage").performClick()
        tag("usage-panel").assertIsDisplayed()
        compose.onNodeWithContentDescription("关闭导航").performClick()
        tag("left-list").assertDoesNotExist()
        val lastPresence = reads.presence
        val lastQuota = reads.quota
        advance(32000)
        assertEquals(lastPresence, reads.presence)
        assertEquals(lastQuota, reads.quota)
        compose.runOnIdle { vm.live(false) }
    }
}
