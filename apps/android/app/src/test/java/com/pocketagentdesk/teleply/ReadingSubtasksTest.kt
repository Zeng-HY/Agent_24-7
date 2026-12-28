package com.pocketagentdesk.teleply

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class ReadingSubtasksTest {
    @get:Rule val compose = createComposeRule()
    private val child = Chat("child", "Task", app = "codex")
    private val parent = Chat("root", "Parent", app = "codex", children = listOf(child),
        branches = listOf(child.copy(app = "")), childCount = 4, branchCount = 1)
    private val thread = DeskRow("thread:codex:root", "thread", "", false, 0, 0, 6, listOf(
        DeskItem("codex:child", "codex", at = 300), DeskItem("codex:root", "codex")
    ))

    @Test fun totalExcludesRootAndDeduplicatesAcrossPagesByAssistant() {
        val list = relatedList(parent, thread, listOf(DeskItem("claude:child", "claude")),
            listOf(child, child.copy(id = "hidden")), setOf("codex:hidden"))
        assertEquals(4, list.total)
        assertEquals(listOf("codex:child", "claude:child"), list.tasks.map { it.key })
        assertTrue(list.moreChildren)
        assertEquals(300L, list.tasks.first().time(null))
        assertEquals(0L, list.tasks.last().time(null))
        val record = DeskRecord("claude:child", "claude", "child", started = 400, ended = 700)
        assertEquals(700L, list.tasks.last().time(record))
        assertEquals(4, relatedList(parent, null, emptyList(), emptyList(), emptySet()).total)
    }

    @Test fun detailOpensShowsServerTotalAndKeepsLongTitlesAtLargeType() {
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { TestApi() } }
        val title = "Long title ".repeat(5) + "end"
        val chat = parent.copy(children = listOf(child.copy(title = title, status = "running")))
        val sheets = ChatSheets()
        compose.setContent {
            TeleplyTheme("dark") {
                CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, 1.4f)) {
                    SheetHost { ReadingSubtasks(ReaderState(chat = chat), vm, sheets, chat, DeskState()) }
                }
            }
        }
        compose.onNodeWithTag("reading-subtasks").performClick()
        compose.onNodeWithTag("reading-subtask-list").assertExists()
        compose.onNodeWithText(title).assertHasClickAction()
        compose.onNodeWithText("4", substring = true).assertExists()
        compose.onNodeWithText("1970", substring = true).assertDoesNotExist()
    }
}
