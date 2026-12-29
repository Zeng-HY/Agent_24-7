package com.pocketagentdesk.teleply

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SampleDeskTest {
    @get:Rule val compose = createComposeRule()

    private fun board(book: DeskBook) = homeBoard(DeskState("pc", offered = true, book = book), emptySet(), emptyMap())

    @Test fun framesAddUpToTheSamePicture() {
        var clock = 1_800_000_000_000L
        val desk = SampleDesk { clock }
        val first = desk.picture(40)
        var book = DeskBook().take(first.whole(), clock)
        val things = board(book).things
        assertEquals(17, things.size)
        assertEquals(listOf("claude:trip", "deepseek:rent"), things.take(2).map { it.top.item.key })
        assertEquals(10, things.single { it.top.item.id == "move" }.childCount)
        assertEquals(HomeStatus.Running, things.single { it.top.item.id == "move" }.status)

        assertTrue(desk.reply("answer", emptyMap(), JSONObject().put("key", "claude:trip").put("option_key", "o0")).ok)
        assertTrue(desk.reply("pin", emptyMap(), JSONObject().put("id", "thread:codex:disk").put("on", true)).ok)
        clock += 60_000
        val later = desk.picture(40)
        assertFalse(later.same(first))
        book = book.take(later.since(first), clock)
        val now = board(book)
        assertEquals("done", book.live.getValue("claude:trip").state)
        assertFalse(book.live.getValue("codex:cust").active)
        assertTrue(now.things.single { it.top.item.id == "disk" }.row.pinned)
        assertEquals(DeskBook().take(desk.picture(40).whole(), clock).rows, book.rows)
    }

    @Test fun theSampleComputerOpensOnTheNewMainPage() {
        val stage = SampleStage(compose)
        stage.open()
        compose.onNodeWithTag("home").assertIsDisplayed()
        compose.onNodeWithTag("main-box").performClick()
        compose.waitUntil(10_000) { stage.vm.workspace.state.value.pane == "new" }
        stage.shot("sample-panel")
    }
}
