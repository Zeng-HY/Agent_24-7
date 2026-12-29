package com.pocketagentdesk.teleply

import android.Manifest
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.view.inspector.WindowInspector
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.core.view.allViews
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import java.io.File
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowLooper

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RowActionsTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val rent = "租房合同有没有坑"
    private val paper = "毕业论文参考文献"
    private val item = DeskItem("codex:one", "codex", "对话")
    private val member = HomeMember(item, null)
    private val thing = HomeThing(DeskRow("thread:${item.key}", "one", item.title, false, 2, 0, 1, listOf(item)), listOf(member))

    @Test fun actionsFollowMemberTurnGroupAndCapabilities() {
        val s = ReaderState(device = Computer("pc", "电脑", true))
        val desk = DeskState("pc")
        fun acts(owner: HomeThing? = thing, rec: DeskRecord? = null, state: ReaderState = s, down: Boolean = false) =
            rowActs(owner, HomeMember(item, rec, down), item.chat(rec), desk.copy(down = down), state)
        val basic = listOf(RowAct.Pin(true), RowAct.Rename, RowAct.Move(true))
        assertEquals(basic + RowAct.Archive, acts())
        assertEquals(RowAct.Pin(false), acts(thing.copy(row = thing.row.copy(pinned = true))).first())
        val running = DeskRecord(item.key, item.app, item.id, turn = "run", state = "running")
        val files = running.copy(state = "done", made = List(6) { DeskMade("file$it", "path$it", "word") })
        assertEquals(files.targets(item, s.scope, desk.device).take(5).map { RowAct.File(it) } + basic + RowAct.Archive,
            acts(rec = files))
        assertEquals(basic + RowAct.Stop("run"), acts(rec = running))
        for (rec in listOf(running.copy(stopping = true), running.copy(canStop = false),
            running.copy(unverified = true), running.copy(stopUnconfirmed = true))) assertEquals(basic, acts(rec = rec))
        assertEquals(basic, acts(rec = running, down = true))
        assertTrue(acts(null).isEmpty())
        assertEquals(listOf(RowAct.Stop("run")), acts(null, running))
        assertEquals(basic, acts(state = s.copy(catalog = AgentCatalogSnapshot.fromServer(listOf(AgentInfo(item.app,
            caps = AgentCapabilities(read = true)))))))
        val group = LayoutGroup("g", "组", listOf(item.key), "manual")
        val grouped = s.copy(layoutDevice = desk.device, layout = ConsoleLayout(groups = listOf(group)))
        assertEquals(basic + RowAct.Leave(true) + RowAct.Archive, acts(state = grouped))
        assertEquals(basic + RowAct.Archive, acts(state = grouped.copy(layoutDevice = "other")))
        assertEquals(basic.take(2) + RowAct.Move(false) + RowAct.Leave(false) + RowAct.Archive,
            acts(state = grouped.copy(layoutBusy = true)))
    }

    private fun list(theme: String = "light"): SampleStage {
        val stage = SampleStage(compose, theme)
        stage.open()
        compose.onNodeWithContentDescription("打开导航").performClick()
        compose.onNodeWithTag("left-list").assertIsDisplayed()
        return stage
    }

    private fun row(title: String) = compose.onNode(hasText(title) and hasAnyAncestor(hasTestTag("left-list")))
    private fun hold(title: String) = row(title).performTouchInput { down(center); advanceEventTime(450); move(); up() }

    @Test fun silentHoldUnpinsWithoutOpening() {
        val stage = list()
        val vm = stage.vm
        fun pinned() = vm.desk.state.value.book.rows.getValue("thread:deepseek:rent").pinned
        assertTrue(pinned())
        hold(rent)
        compose.onNodeWithText("取消置顶").assertIsDisplayed()
        stage.shot("lane-row-menu-light")
        compose.onNodeWithText("取消置顶").performClick()
        ShadowLooper.idleMainLooper(1, TimeUnit.SECONDS)
        compose.waitUntil(10_000) { !pinned() }
        assertEquals(Screen.Chats, vm.state.value.screen)
        compose.onNodeWithTag("left-list").assertIsDisplayed()
    }

    @Test fun slideAndInterruptionCancelThenTapOpensOnce() {
        val api = SampleApi()
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { api } }
        compose.runOnIdle { vm.fixtureApi = { api }; vm.fixture(); vm.login("demo", "test") }
        compose.waitUntil { vm.state.value.screen == Screen.Devices }
        compose.runOnIdle { vm.select(vm.state.value.account!!.devices.first()) }
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        compose.runOnIdle { vm.live(true) }
        compose.waitUntil(10_000) { vm.desk.state.value.on }
        var done = 0
        compose.setContent {
            val s = vm.state.collectAsState().value
            val home = rememberHomeState(s, vm)
            val owner = requireNotNull(home.thingOf("deepseek:rent"))
            TeleplyTheme("light") {
                MenuHost { Text(owner.name, Modifier.size(200.dp).homeRow(owner, owner.top, s, vm, home) { done++ }) }
            }
        }
        val target = compose.onNodeWithText(rent)
        target.performTouchInput { down(center); advanceEventTime(450); moveBy(Offset(0f, -80.dp.toPx())); up() }
        compose.onNodeWithText("取消置顶").assertDoesNotExist()
        target.performTouchInput { down(center); advanceEventTime(450); move(); cancel() }
        compose.onNodeWithText("取消置顶").assertDoesNotExist()
        assertEquals(Screen.Chats, vm.state.value.screen)
        assertEquals(0, done)
        target.performTouchInput { click() }
        compose.waitUntil { vm.state.value.chat?.id == "rent" }
        assertEquals(1, done)
        compose.runOnIdle { vm.live(false) }
    }

    @Test fun fileComesFirstAndOpensItsConversation() {
        val stage = list("dark")
        hold(paper)
        val file = compose.onNodeWithText("第三章 参考文献.docx").assertIsDisplayed()
        assertTrue(file.fetchSemanticsNode().boundsInRoot.top < compose.onNodeWithText("置顶").fetchSemanticsNode().boundsInRoot.top)
        stage.shot("lane-row-menu-dark")
        file.performClick()
        compose.waitUntil(10_000) { stage.vm.state.value.chat?.id == "paper" }
    }

    @OptIn(ExperimentalComposeUiApi::class)
    @Test fun renameStartsWithDisplayedNameAndUpdatesComputer() {
        val stage = list()
        hold(rent)
        compose.onNodeWithText("改名…").assertIsDisplayed()
        compose.mainClock.autoAdvance = false
        compose.onNodeWithText("改名…").performClick()
        compose.mainClock.advanceTimeBy(300)
        ShadowLooper.idleMainLooper(300, TimeUnit.MILLISECONDS)
        // Espresso never settles with this dialog open on Robolectric. Use the dialog's own semantics tree.
        fun nodes(node: SemanticsNode): List<SemanticsNode> = listOf(node) + node.children.flatMap(::nodes)
        fun dialog() = nodes(ShadowDialog.getLatestDialog().window!!.decorView.allViews
            .filterIsInstance<ViewRootForTest>().single().semanticsOwner.rootSemanticsNode)
        compose.runOnUiThread {
            val field = dialog().single { SemanticsActions.SetText in it.config }
            assertEquals(rent, field.config[SemanticsProperties.EditableText].text)
            assertTrue(field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString("  合同复核  ")))
        }
        compose.mainClock.advanceTimeBy(100)
        compose.runOnUiThread {
            val ok = dialog().single { it.config.getOrNull(SemanticsProperties.Text)?.any { text -> text.text == "好" } == true }
            assertTrue(ok.config[SemanticsActions.OnClick].action!!.invoke())
        }
        compose.mainClock.advanceTimeBy(300)
        compose.mainClock.autoAdvance = true
        ShadowLooper.idleMainLooper(1, TimeUnit.SECONDS)
        compose.waitUntil(10_000) { stage.vm.desk.state.value.book.rows["thread:deepseek:rent"]?.name == "合同复核" }
        row("合同复核").assertIsDisplayed()
    }

    @Test fun accessibilityOffersSpeechAndMenu() {
        list()
        val actions = row(rent).fetchSemanticsNode().config[SemanticsActions.CustomActions]
        assertTrue(actions.map { it.label }.containsAll(listOf("说一句", "更多操作")))
        compose.runOnIdle { assertTrue(actions.single { it.label == "更多操作" }.action()) }
        compose.onNodeWithText("取消置顶").assertIsDisplayed()
    }

    @Test fun backWhileReadingOnlyDismissesMenu() {
        val stage = list()
        row(paper).performClick()
        compose.waitUntil(10_000) { stage.vm.state.value.screen == Screen.Reading && !stage.vm.state.value.busy }
        compose.onNodeWithContentDescription("打开导航").performClick()
        hold(rent)
        compose.onNodeWithText("取消置顶").assertIsDisplayed()
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithText("取消置顶").assertDoesNotExist()
        row(rent).assertIsDisplayed()
        assertEquals("paper", stage.vm.state.value.chat?.id)
    }

    @Test fun asksOnlyOnFirstHoldWithoutPermission() {
        val api = TestApi().apply { expired = true }
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { api } }
        compose.runOnIdle { vm.connect("https://test.invalid") }
        compose.waitUntil { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        compose.runOnIdle { vm.login("sample", "test") }
        compose.waitUntil { vm.state.value.screen == Screen.Devices }
        compose.runOnIdle { vm.select(api.a) }
        compose.waitUntil { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        val activity = compose.activity
        val prefs = activity.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
        assertFalse(prefs.getBoolean("gold.mic.asked", false))
        compose.setContent {
            val s = vm.state.collectAsState().value
            val home = rememberHomeState(s, vm)
            TeleplyTheme("light") { MenuHost { Text(item.title, Modifier.size(200.dp).homeRow(thing, member, s, vm, home)) } }
        }
        val target = compose.onNodeWithText(item.title)
        target.performTouchInput { down(center); advanceEventTime(450); move(); up() }
        compose.onNodeWithText("置顶").assertDoesNotExist()
        assertTrue(prefs.getBoolean("gold.mic.asked", false))
        val first = shadowOf(activity).lastRequestedPermission
        assertArrayEquals(arrayOf(Manifest.permission.RECORD_AUDIO), first.requestedPermissions)
        target.performTouchInput { down(center); advanceEventTime(450); move(); up() }
        compose.onNodeWithText("置顶").assertIsDisplayed()
        assertSame(first, shadowOf(activity).lastRequestedPermission)
    }

    @Test fun noVoiceCard() {
        val stage = list()
        val target = row(rent)
        target.performTouchInput { down(center); advanceEventTime(450); move() }
        compose.onNodeWithText("这台电脑没有语音，松手看菜单").assertIsDisplayed()
        stage.shot("lane-row-card")
        // SampleStage draws the activity. The non-focusable card has a window of its own.
        compose.runOnIdle {
            val popup = WindowInspector.getGlobalWindowViews().last()
            assertNotSame(compose.activity.window.decorView, popup)
            val file = File("build/ui-evidence/lane-row-card.png")
            val image = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inMutable = true })
            popup.draw(Canvas(image))
            file.outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
            image.recycle()
        }
        target.performTouchInput { up() }
        compose.onNodeWithText("取消置顶").assertIsDisplayed()
    }
}
