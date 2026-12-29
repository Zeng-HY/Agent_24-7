package com.pocketagentdesk.teleply

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowSystemClock
import java.time.Duration

/** The rules alone: which folder is meant, what is wrong with a message that was not sent, and the order of the levels. */
class FolderWishRulesTest {
    private fun rows(vararg folders: Pair<String, String>) = folders.map { (path, name) -> JSONObject().put("path", path).put("name", name) }

    @Test fun aProjectIsFoundByItsNameAndAmongTwinsByWhereItsConversationsWork() {
        val all = rows("D:\\work\\bridge" to "bridge", "D:\\old\\site" to "site", "D:\\new\\site" to "site", "E:\\x\\app" to "Shop")
        assertEquals("D:\\work\\bridge", folderWish("Bridge", emptyList()).among(all))
        assertEquals("D:\\new\\site", folderWish("site", listOf("d:/new/site/")).among(all))
        // A conversation in a folder below it, and one of the same beginning that is another folder.
        assertEquals("D:\\new\\site", folderWish("site", listOf("D:\\new\\site\\docs")).among(all))
        assertEquals("D:\\old\\site", folderWish("site", listOf("D:\\new\\site2")).among(all))
        // The computer calls the project otherwise than its folder.
        assertEquals("E:\\x\\app", folderWish("shop", emptyList()).among(all))
        assertEquals("E:\\x\\app", folderWish("app", emptyList()).among(all))
        // No name fits: only the very place counts.
        assertEquals("E:\\x\\app", folderWish("renamed", listOf("E:\\x\\app")).among(all))
        assertNull(folderWish("party", listOf("D:\\party")).among(all))
        assertNull(folderWish("party", emptyList()).among(emptyList()))
    }

    @Test fun aProjectWithoutANameGoesByItsPath() {
        val wish = folderWish("D:\\work\\bridge", listOf("D:/work/bridge", "D:/work/bridge/docs"))
        assertEquals("bridge", wish.name)
        assertEquals(listOf("D:\\work\\bridge", "D:/work/bridge/docs"), wish.places)
        assertEquals("D:\\work\\bridge", wish.likely())
        assertNull(folderWish("bridge", listOf("C:\\Users\\me\\.codex\\worktrees\\1a2b\\bridge")).likely())
        assertNull(folderWish("bridge", listOf("D:\\work\\bridge\\docs")).likely())
    }

    private fun job(message: String, folder: String = "D:\\work\\bridge", app: String = "codex", makes: Boolean = true, more: String = "", state: String = "failed",
                    label: String = "bridge") =
        NewJob("r", app, folder, folder.isEmpty(), label, "text", body = "{}", pending = """{"state":"$state","message":"$message"$more}""", makes = makes)

    @Test fun aRefusalSaysWhatIsMissingAndWhatCanBeDone() {
        val gone = "文件夹已移除或不存在，请重新选择项目文件夹"
        assertEquals(listOf(NewAnswer.Make, NewAnswer.Folder), job(gone).trouble()!!.answers)
        assertTrue("bridge" in job(gone).trouble()!!.title)
        assertFalse(job(gone).trouble()!!.failed)
        // The name of a project sent as if it was a place: the way the older app did it.
        assertTrue("bridge" in job(gone, folder = "bridge").trouble()!!.title)
        assertEquals(listOf(NewAnswer.Default, NewAnswer.Folder), job(gone, makes = false).trouble()!!.answers)
        assertEquals(listOf(NewAnswer.Folder), job(gone, app = "deepseek").trouble(default = false)!!.answers)
        assertTrue("DeepSeek" in job(gone, app = "deepseek").trouble()!!.title)
        // Taken in and failed later: its number cannot carry anything else.
        assertEquals(listOf(NewAnswer.Folder), job(gone, more = ""","request_id":"r"""").trouble()!!.answers)
        assertEquals(listOf(NewAnswer.Rename, NewAnswer.Folder),
            job("同名文件或文件夹已存在，请换一个名称", folder = "").copy(projectless = false).trouble()!!.answers)
    }

    @Test fun otherFailuresAreRedAndAnUnknownResultIsNot() {
        val plain = job("模型不在电脑上的模型列表里，尚未创建对话；请重新选择。").trouble()!!
        assertTrue(plain.failed)
        assertFalse(plain.title.endsWith("。"))
        assertEquals(listOf(NewAnswer.Edit, NewAnswer.Again), plain.answers)
        assertEquals(listOf(NewAnswer.Again, NewAnswer.Edit), job("no answer", more = ""","request_id":"r","not_submitted":true""").trouble()!!.answers)
        assertEquals(listOf(NewAnswer.Edit), job("no answer", more = ""","request_id":"r"""").trouble()!!.answers)
        val unsure = job("", state = "unconfirmed").trouble()!!
        assertFalse(unsure.failed)
        assertEquals(listOf(NewAnswer.Check), unsure.answers)
        assertEquals(listOf(NewAnswer.Open, NewAnswer.Check), job("", state = "unconfirmed", more = ""","id":"c"""").trouble()!!.answers)
        assertNull(job("", state = "creating").trouble())
        assertNull(job("", state = "accepted").trouble())
    }

    @Test fun levelsRunFromLittleToMuch() {
        fun sorted(vararg ids: String) = lowFirst(ids.toList()) { it }
        assertEquals(listOf("low", "medium", "high"), sorted("high", "medium", "low"))
        assertEquals(listOf("off", "low", "high", "max"), sorted("off", "low", "high", "max"))
        assertEquals(listOf("low", "High", "xhigh", "max", "ultra", "persistent"), sorted("persistent", "ultra", "max", "xhigh", "High", "low"))
        assertEquals(listOf("fast", "low", "high", "turbo"), sorted("turbo", "high", "low", "fast"))
        assertEquals(listOf("fast", "deep"), sorted("fast", "deep"))
        assertEquals(listOf("low", "turbo", "high"), sorted("low", "turbo", "high"))
        val row = JSONObject("""{"efforts":[{"id":"high"},{"id":"medium"},{"id":"low"}]}""")
        assertEquals(listOf("low", "medium", "high"), NewChatOptions.efforts(row).map { it.string("id") })
        val desk = parseDeskChoices(JSONObject("""{"model":{"options":[{"value":"m","efforts":[{"value":"high"},{"value":"low"}]}]}}"""))
        assertEquals(listOf("low", "high"), desk.models.single().efforts.map { it.value })
    }
}

/** The whole way on the sample computer: a folder held in the list, the question, and a message whose folder had gone. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FolderWishTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private lateinit var stage: SampleStage
    private val vm get() = stage.vm
    private val workspace get() = vm.workspace.state.value
    private val draft get() = JSONObject(workspace.saved)
    private val jobs get() = vm.jobs.jobs.value
    private fun tag(name: String) = compose.onNodeWithTag(name)
    private fun text(name: String) = compose.onNodeWithText(name)
    private fun until(what: () -> Boolean) = compose.waitUntil(10_000) { what() }
    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun start(theme: String = "light") {
        stage = SampleStage(compose, theme).also { it.open() }
        vm.jobs.pause = {}
    }

    /** Holds the heading of [project] in the list on the left. */
    private fun hold(project: String) {
        compose.onNodeWithContentDescription("打开导航").performClick()
        val heading = hasText(project) and SemanticsMatcher.keyIsDefined(SemanticsProperties.StateDescription)
        tag("left-rows").performScrollToNode(heading)
        compose.onNode(heading).performTouchInput { longClick() }
        until { workspace.pane == "new" && workspace.ready }
        compose.waitForIdle()
    }

    private fun write(words: String) = tag("new-message").performTextInput(words)
    private fun send() = tag("new-send").assertIsEnabled().performClick()
    private fun lone() = jobs.single()
    /** A question that has just come up, or changed, does not take a tap yet. */
    private fun listen() {
        compose.waitForIdle()
        ShadowSystemClock.advanceBy(Duration.ofMillis(DeskDeafMs))
    }

    @Test fun holdingAFolderOpensThePanelInIt() {
        start()
        hold("学校")
        tag("left-list").assertDoesNotExist()
        tag("new-project").assertTextEquals("学校")
        assertEquals("claude", workspace.key?.app)
        assertTrue(draft.string("folder").endsWith("/学校"))
        assertNull(workspace.wish)
        tag("folder-card").assertDoesNotExist()
        // The folder goes along to another assistant, which has one of its own from the last time or none.
        tag("new-source-codex").performClick()
        until { workspace.key?.app == "codex" && workspace.ready && draft.string("folder").endsWith("/学校") }
        tag("new-project").assertTextEquals("学校")
    }

    @Test fun withoutAProjectItIsTheDefaultFolder() {
        start()
        hold("没放进项目")
        assertTrue(vm.state.value.catalog.can(workspace.key!!.app) { it.newProjectless })
        tag("new-project").assertTextEquals("默认文件夹")
        assertEquals("1", draft.string("projectless"))
    }

    @Test fun aFolderThatIsNotThereIsAskedAboutAtOnce() {
        start()
        hold("年会")
        until { compose.onAllNodesWithTag("folder-ask").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        text("电脑上没有「年会」文件夹").assertIsDisplayed()
        text("默认文件夹").assertIsDisplayed()
        stage.shot("wish-ask")
        tag("folder-others").performClick()
        tag("folder-list").assertIsDisplayed()
        tag("folder-check").assertDoesNotExist()
        back()
        tag("folder-ask").assertIsDisplayed()
        text("新建「年会」").performClick()
        tag("folder-card").assertDoesNotExist()
        tag("new-project").assertTextEquals("年会")
        assertEquals("年会", draft.string("new_folder"))
        write("排一下名单")
        send()
        until { jobs.isNotEmpty() }
        assertEquals("年会", JSONObject(lone().body).string("new_folder"))
        assertNull(lone().trouble())
    }

    @Test fun anUnansweredQuestionStaysInTheRowAndStopsTheMessage() {
        start("dark")
        val before = draft.string("folder")
        hold("年会")
        until { compose.onAllNodesWithTag("folder-ask").fetchSemanticsNodes().isNotEmpty() }
        back()
        tag("folder-card").assertDoesNotExist()
        tag("new-project").assertTextEquals("年会").assert(hasAnyDescendant(hasContentDescription("等你回答")) or hasContentDescription("等你回答", substring = true))
        assertEquals(before, draft.string("folder").let { if (before.isEmpty()) "" else it })
        write("排一下名单")
        send()
        tag("folder-ask").assertIsDisplayed()
        assertTrue(jobs.isEmpty())
        assertEquals("排一下名单", draft.string("first_message"))
        tag("folder-default").performClick()
        tag("new-project").assertTextEquals("默认文件夹")
        send()
        until { jobs.isNotEmpty() }
        assertTrue(JSONObject(lone().body).optBoolean("projectless"))
    }

    @Test fun closingWithoutAnAnswerLeavesTheDraftAsItWas() {
        start()
        val before = draft.toString()
        hold("年会")
        until { compose.onAllNodesWithTag("folder-ask").fetchSemanticsNodes().isNotEmpty() }
        back()
        back()
        until { workspace.pane == null }
        assertNull(workspace.wish)
        assertEquals(JSONObject(before).string("folder"), draft.string("folder"))
        assertEquals("", draft.string("new_folder"))
    }

    /** A folder is chosen, and has gone when the message arrives. */
    private fun refused(words: String) {
        start()
        tag("main-box").performClick()
        until { workspace.pane == "new" && workspace.ready }
        tag("new-project").performClick()
        tag("folder-list").performScrollToNode(hasText(SampleDesk.Leaving))
        text(SampleDesk.Leaving).performClick()
        write(words)
        send()
        until { jobs.singleOrNull()?.trouble() != null }
        listen()
        text("电脑上没有「旅行照片」文件夹").assertIsDisplayed()
        // It says so once, and there is nothing to write into until it is settled.
        compose.onNodeWithText("没发出去", substring = true).assertDoesNotExist()
        compose.onNodeWithText("可以先写下一条", substring = true).assertDoesNotExist()
    }

    @Test fun aMessageWhoseFolderHasGoneIsSentIntoANewOne() {
        refused("把照片按年份分开")
        stage.shot("wish-unsent")
        text("新建并发送").performClick()
        // Its page becomes the conversation, which works in the folder made for it.
        until { vm.state.value.chat?.id?.startsWith("fixture-new") == true }
        assertEquals(SampleDesk.Leaving, vm.state.value.chat?.folder)
        assertTrue(jobs.isEmpty())
    }

    @Test fun anotherFolderBringsTheMessageBackIntoThePanel() {
        refused("把照片按年份分开")
        val number = lone().request
        text("换个文件夹").performClick()
        until { workspace.pane == "new" && workspace.ready }
        until { compose.onAllNodesWithTag("folder-list").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        assertEquals("把照片按年份分开", draft.string("first_message"))
        assertEquals(number, draft.string("new_id"))
        assertTrue(jobs.isEmpty())
        tag("folder-list").performScrollToNode(hasText("家里"))
        text("家里").performClick()
        tag("new-project").assertTextEquals("家里")
        send()
        until { jobs.isNotEmpty() }
        assertTrue(JSONObject(lone().body).string("folder").endsWith("/家里"))
    }

    @Test fun discardingAsksTwiceAndTheRowSaysWhy() {
        refused("把照片按年份分开")
        back()
        until { vm.state.value.screen == Screen.Chats }
        compose.waitForIdle()
        tag("main-suggestion-0").assert(hasText("电脑上没有「旅行照片」文件夹", substring = true)).performClick()
        until { vm.state.value.screen == Screen.Reading }
        listen()
        text("不发了").performClick()
        assertEquals(1, jobs.size)
        listen()
        text("再点一次，不发了").performClick()
        until { jobs.isEmpty() && vm.state.value.screen == Screen.Chats }
    }
}
