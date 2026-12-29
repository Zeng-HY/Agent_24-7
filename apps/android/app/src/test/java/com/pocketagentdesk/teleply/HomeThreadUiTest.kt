package com.pocketagentdesk.teleply

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.compose.viewModel
import java.io.File
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class HomeThreadUiTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: android.view.View
    private val root = DeskItem("codex:r", "codex", "First", at = 500, folder = "Studio", line = "Ready", oldNames = listOf("Before"))
    private val child = DeskItem("claude:c", "claude", "Child", at = 900, line = "Report")
    private val chat = Chat("r", root.title, app = root.app)
    private val reader = ReaderState(screen = Screen.Chats, device = Computer("pc", "Computer", true), fixture = true)
    private val apps = listOf("codex", "claude", "antigravity", "deepseek")
    private val rows = (0..24).map { i ->
        val app = apps[i % apps.size]
        val item = if (i == 0) root else root.copy(key = "$app:r$i", app = app, title = "Example $i", at = 500L - i, oldNames = emptyList())
        val items = if (i == 0) listOf(child, item) else listOf(item)
        DeskRow("thread:${item.key}", "one", item.title, false, 2, item.at, items.size, items)
    }
    private val desk = DeskState(device = "pc", offered = true, book = DeskBook(ready = true,
        order = rows.map { it.id }, rows = rows.associateBy { it.id },
        live = mapOf(root.key to DeskRecord(root.key, root.app, root.id, state = "running", plan = DeskPlan(2, 5)))))
    private val board = homeBoard(desk, emptySet(), emptyMap())

    private fun start(directory: Boolean = false, shortcuts: Boolean = false) {
        val reader = this.reader.copy(fixture = !shortcuts, sources = SourceInfo("pc", apps))
        compose.setContent {
            view = LocalView.current
            val vm = viewModel<ReaderViewModel>(factory = object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T =
                    ReaderViewModel(UiMemoryStore(), apiFactory = { FixtureApi() }) as T
            })
            TeleplyTheme("light") {
                var query by remember { mutableStateOf("") }
                val open = remember { mutableStateMapOf<String, List<DeskItem>>() }
                val list = DeskList(board, emptyMap(), emptyList(), desk, 1000L, open, 0L, emptySet(), {},
                    remember { SwipeState() }, {}, { row ->
                        if (open.remove(row.id) == null) open[row.id] = emptyList()
                    }, {}, {}, {}, {})
                if (directory) HomeDirectory(reader.copy(chat = chat), desk, vm, root.key, true, {}, {}, Modifier.fillMaxSize())
                else SheetHost {
                    HomeNavigation(reader, vm, 348.dp, false) { menu ->
                        HomeScreen(list, reader, vm, Modifier.fillMaxSize(), menu, query, { query = it }, {})
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun shot(name: String) = compose.runOnIdle {
        val rootView = view.rootView
        val picture = android.graphics.Bitmap.createBitmap(rootView.width, rootView.height, android.graphics.Bitmap.Config.ARGB_8888)
        rootView.draw(android.graphics.Canvas(picture))
        File("build/ui-evidence/home-$name.png").apply { parentFile?.mkdirs() }.outputStream().use {
            picture.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
        }
        picture.recycle()
    }

    @Test fun threadsShowOnlyTheParentUntilOpened() {
        start()
        compose.onNodeWithTag("home-paper").assertDoesNotExist()
        compose.onNodeWithText("Child", substring = true).assertDoesNotExist()
        compose.onNodeWithText("First").assertIsDisplayed()
        shot("threads")
        compose.onNodeWithText("↳ 1").performClick()
        compose.onNodeWithText("Child", substring = true).assertIsDisplayed()
        compose.onNodeWithTag("chat-search").performTextInput("missing")
        compose.onNodeWithText("Child").assertDoesNotExist()
        compose.onNodeWithContentDescription("清除搜索").performClick()
        compose.onNodeWithText("Child").assertIsDisplayed()
    }

    @Test fun recentStripScrollsAndMultiSelectCanReset() {
        start(shortcuts = true)
        val strip = compose.onNodeWithTag("home-recent")
        strip.assertIsDisplayed()
        shot("recent")
        strip.performTouchInput { swipeLeft() }
        strip.performTouchInput { swipeRight(startX = width * .15f, endX = width * .80f) }
        compose.onNodeWithTag("sidebar").assertDoesNotExist()
        compose.onNodeWithContentDescription(homeText("怎么排", "Display options")).performClick()
        val options = hasAnyAncestor(hasTestTag("home-sources"))
        fun toggle(app: String) = compose.onNode(options and hasContentDescription(sourceName(app, AgentCatalogSnapshot.Builtin)))
        apps.take(3).forEach { toggle(it).performClick() }
        toggle("codex").assertIsOn()
        toggle("claude").assertIsOn()
        toggle("antigravity").assertIsOn()
        toggle("deepseek").assertIsOff()
        shot("filter")
        compose.onNodeWithTag("home-assistant-order").performClick()
        compose.onNodeWithTag("home-up-claude").performClick()
        compose.onNodeWithTag("home-up-claude").assertIsNotEnabled()
        compose.onNodeWithTag("home-order-done").performClick()
        toggle("claude").assertIsOn()
        toggle("deepseek").assertIsOff()
        org.junit.Assert.assertTrue(toggle("claude").fetchSemanticsNode().boundsInRoot.left <
            toggle("codex").fetchSemanticsNode().boundsInRoot.left)
        compose.onNodeWithTag("home-assistant-order").performClick()
        compose.onNodeWithTag("home-order-reset").performClick()
        compose.onNodeWithTag("home-order-done").performClick()
        compose.onNode(options and hasText(homeText("全部", "All"))).performClick()
        apps.forEach { toggle(it).assertIsOff() }
    }

    @Test fun oldNameSearchUsesTheCurrentTitle() {
        start()
        compose.onNodeWithContentDescription(homeText("全部与搜索", "Search all")).performClick()
        compose.onNodeWithTag("chat-search").performTextInput("Before")
        compose.onNodeWithText("First").assertIsDisplayed()
        compose.onNodeWithText("Example 1").assertDoesNotExist()
        compose.onNodeWithContentDescription(homeText("返回首页", "Back to home")).performClick()
        compose.onNodeWithText("Example 1").assertIsDisplayed()
    }

    @Test fun gridSwipeReturnsToSameListPosition() {
        start()
        compose.onNodeWithTag("chat-list").performScrollToIndex(13)
        compose.onNodeWithText("Example 12").assertIsDisplayed()
        compose.onNodeWithContentDescription(homeText("怎么排", "Display options")).performClick()
        compose.onNodeWithText(homeText("网格", "Grid")).performClick()
        shot("grid")
        compose.onNodeWithTag("chat-list").performTouchInput { swipeRight(startX = width * .12f, endX = width * .87f) }
        compose.onNodeWithTag("home-new").assertIsDisplayed()
        compose.onNodeWithText("Example 12").assertIsDisplayed()
    }

    @Test fun rightSwipeOpensNavigationButAnEdgeGestureDoesNot() {
        start()
        compose.onNodeWithTag("chat-list").performTouchInput { swipeRight(startX = 2f, endX = width * .85f) }
        compose.onNodeWithTag("sidebar").assertDoesNotExist()
        compose.onNodeWithTag("chat-list").performTouchInput { swipeRight(startX = width * .14f, endX = width * .85f) }
        compose.onNodeWithTag("sidebar").assertIsDisplayed()
        compose.onNodeWithContentDescription(homeText("设置", "Settings")).performClick()
        compose.onNodeWithText(homeText("全部设置", "All settings")).assertExists()
        shot("quick")
    }

    @Test fun titleDetailsAndSingleTapNewKeepTheOldDraft() = checkNavigation(false)
    @Test fun threadTitleOpensDetailsAndKeepsMenuReachable() = checkNavigation(true)

    private fun checkNavigation(threads: Boolean) {
        lateinit var vm: ReaderViewModel
        compose.setContent {
            view = LocalView.current
            vm = viewModel(factory = object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T =
                    ReaderViewModel(UiMemoryStore(), apiFactory = { FixtureApi() }) as T
            })
            val s by vm.state.collectAsState()
            TeleplyTheme("light") { ReaderApp(s, vm) }
        }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        compose.runOnIdle {
            if (threads) vm.fixtureApi = {
                object : ReadApi by FixtureApi() {
                    override fun deskFeed(device: String, rows: Int, again: Boolean) = kotlinx.coroutines.flow.flow {
                        emit(DeskFrame("snapshot", org.json.JSONObject("""{
                            "run":"test","seq":1,"order":["thread:codex:demo"],
                            "rows":[{"id":"thread:codex:demo","kind":"one","name":"First","count":1,
                                "items":[{"key":"codex:demo","app":"codex","title":"First","at":100}]}],
                            "live":[{"key":"codex:demo","app":"codex","title":"First","v":1,"state":"idle"}]
                        }""")))
                        kotlinx.coroutines.awaitCancellation()
                    }
                }
            }
            vm.fixture()
            vm.login("demo", "test")
        }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        compose.onNodeWithText("测试电脑 A").performClick()
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        if (threads) compose.waitUntil(10000) { vm.desk.state.value.on }
        fun open() {
            compose.onNodeWithText(if (threads) "First" else "原生阅读示例").performClick()
            compose.waitUntil(10000) { vm.state.value.chat?.id == "demo" && vm.composer.state.value.ready && !vm.state.value.busy }
        }
        open()
        shot(if (threads) "thread-reader" else "reader")
        if (threads) {
            compose.onNodeWithContentDescription(homeText("打开导航", "Open directory")).performClick()
        } else {
            // On legacy computers the leading button goes back; navigation is a right swipe.
            compose.onNodeWithContentDescription("返回").assertHasClickAction()
            compose.onNodeWithTag("messages").performTouchInput {
                swipeRight(startX = width * .14f, endX = width * .85f)
            }
        }
        compose.onNodeWithTag(if (threads) "left-list" else "sidebar").assertIsDisplayed()
        compose.onNodeWithContentDescription("关闭导航").performClick()
        compose.onNodeWithTag("reading-details-open").performClick()
        compose.onNodeWithTag("reading-details").assertIsDisplayed()
        if (threads) {
            compose.onNodeWithContentDescription("对话菜单").assertHasClickAction()
            shot("thread-details")
        }
        compose.onNodeWithContentDescription("关闭详情").performClick()
        compose.onNodeWithTag("composer").performTextInput("draft-1")
        val app = vm.state.value.app
        if (!threads) compose.onNodeWithTag("home-new").performClick()
        else {
            // The pencil stands in the list on the left and leads to the main page, whose box opens the sheet.
            compose.onNodeWithTag("reading-window").assertHasClickAction()
            compose.onNodeWithContentDescription(homeText("打开导航", "Open directory")).performClick()
            compose.onNodeWithTag("left-new").performClick()
            compose.waitUntil(10000) { vm.state.value.screen == Screen.Chats && vm.workspace.state.value.key?.chat == "@new" && vm.workspace.state.value.ready }
            compose.onNodeWithTag("main-box").performClick()
        }
        compose.waitUntil(10000) { vm.workspace.state.value.pane == "new" }
        org.junit.Assert.assertEquals(app, vm.workspace.state.value.key?.app)
        org.junit.Assert.assertEquals("@new", vm.workspace.state.value.key?.chat)
        compose.runOnIdle { vm.workspace.close() }
        open()
        org.junit.Assert.assertEquals("draft-1", vm.composer.state.value.draft)
    }

    @Test fun currentThreadIsVisibleInsideItsProject() {
        start(directory = true)
        compose.onNodeWithText("First").assertIsDisplayed().assertIsSelected()
        shot("directory")
        compose.onNodeWithText("↳ 1").performClick()
        compose.onNodeWithText("Child").assertIsDisplayed()
        compose.onNodeWithText("↳ 1").performClick()
        compose.onNodeWithText("Child").assertDoesNotExist()
    }
}
