package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class HomeNavigationTest {
    private val reader = ReaderState(screen = Screen.Chats, device = Computer("pc", "Desktop", true))
    private val root = DeskItem("codex:one", "codex", "One", at = 10)
    private val other = DeskItem("claude:two", "claude", "Two", at = 20)
    private val child = other.copy(key = "claude:child", parent = root.key, kind = "delegated")
    private fun row(item: DeskItem, vararg children: DeskItem) = DeskRow("thread:${item.key}", "one",
        item.title, false, 2, item.at, children.size + 1, children.toList() + item)
    private fun desk(vararg rows: DeskRow) = DeskState("pc", offered = true,
        book = DeskBook(ready = true, rows = rows.associateBy { it.id }, order = rows.map { it.id }))
    private val feed = desk(row(root, child), row(other))
    private val board = homeBoard(feed, emptySet(), emptyMap())

    @Test fun multiSelectUsesTheRootEvenForChildSearchHits() {
        val options = listOf("codex", "claude", "antigravity", "deepseek")
        val selected = options.take(3).fold(emptySet<String>()) { set, app -> set.toggleHomeApp(app, options) }
        assertFalse(selected.includesHomeApp("deepseek"))
        assertTrue(selected.toggleHomeApp("deepseek", options).isEmpty())
        val rows = board.sorted(HomeOrder.Newest).homeSources(setOf("codex"))
        assertEquals(child, rows.single().match(listOf("Two"))?.item)
        val hits = listOf(child.chat(null))
        fun search(app: String) = homeSearchExtras(board, setOf(app), emptySet(), emptySet(), hits)
        assertEquals(root.key, chatKey(search("codex").single()))
        assertTrue(search("claude").isEmpty())
        assertEquals(listOf(other, root), board.sorted(HomeOrder.Newest).homeSources(selected).map { it.top.item })
        assertTrue(board.things.homeSources(setOf("deepseek")).isEmpty())
        assertEquals(80, homeNextPage(feed.book.copy(order = List(40) { "row$it" }, more = true)))
        assertNull(homeNextPage(feed.book.copy(order = List(400) { "row$it" }, more = true)))
    }

    @Test fun recentIsScopedToLiveRootsAndOrderedByActivity() {
        val rows = board.things
        assertEquals(listOf(other, root), recentThreads(reader, feed, rows).map { it.top.item })
        assertEquals(root, recentThreads(reader.copy(hidden = setOf(other.key)), feed, rows).single().top.item)
        assertTrue(recentThreads(reader.copy(fixture = true), feed, rows).isEmpty())
        assertTrue(recentThreads(reader, feed.copy(device = "second"), rows).isEmpty())
        assertTrue(recentThreads(reader, feed.copy(offered = false), rows).isEmpty())
        val invalid = desk(row(child), row(root.copy(kind = "plan")), row(other.copy(by = "program")))
        assertTrue(recentThreads(reader, invalid, homeBoard(invalid, emptySet(), emptyMap()).things).isEmpty())
        assertTrue(recentThreads(reader, feed, rows.map { it.copy(chat = it.top.item.chat(null).copy(status = "archived")) }).isEmpty())
    }

    @Test fun fourAssistantMarksAreDistinctEvenWithoutAComputerManifest() {
        val icons = listOf("codex", "claude", "deepseek", "antigravity").map {
            homeLogoVector(it, AgentCatalogSnapshot.Builtin)
        }
        assertEquals(4, icons.distinct().size)
        assertFalse(TeleplyBrand.Generic in icons)
    }
}
