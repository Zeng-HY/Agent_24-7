package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class HomeThreadTest {
    private val root = DeskItem("a:1", "a", "Review", at = 200, created = 12, folder = "Team",
        model = "Example", effort = "Ultra", oldNames = listOf("Draft"))
    private val child = DeskItem("b:1", "b", "Proof", at = 900)
    private val running = DeskRecord(child.key, child.app, child.id, state = "running")
    private fun row(item: DeskItem, children: List<DeskItem> = emptyList()) =
        DeskRow("thread:${item.key}", "one", item.title, false, 2, item.at, children.size + 1, children + item)

    private fun board(vararg rows: DeskRow, rec: DeskRecord? = null, hidden: Set<String> = emptySet(),
                      extra: Map<String, List<DeskItem>> = emptyMap(), down: Boolean = false) =
        homeBoard(DeskState(offered = true, down = down, book = DeskBook(ready = true, order = rows.map { it.id },
            rows = rows.associateBy { it.id }, live = listOfNotNull(rec).associateBy { it.key })), hidden, extra)

    @Test fun childActivityNeverChangesWhoOpensOrSuppliesTheClock() {
        val source = row(root, listOf(child)).copy(count = 50)
        val thing = board(source, rec = running).running.single()
        assertEquals(root, thing.top.item)
        assertEquals(200L, thing.at)
        assertEquals(49, thing.childCount)
        assertEquals(child, thing.match(listOf("proof"))?.item)
        assertTrue(board(source, hidden = setOf(root.key)).things.isEmpty())
        assertTrue(board(source.copy(items = listOf(child))).things.isEmpty())
    }

    @Test fun equalNamesAreNotIdentityAndDelayedChildrenStayWithTheirNewOwner() {
        val other = root.copy(key = "a:2")
        val source = row(root)
        val moved = board(source, row(other, listOf(child)), extra = mapOf(source.id to listOf(child)))
        assertEquals(2, moved.things.size)
        assertEquals(0, moved.things.first().childCount)
        assertEquals(1, moved.things.last().childCount)
    }

    @Test fun statusOutranksPinThenStableTimeAndUnknownCreationIsLast() {
        val old = root.copy(key = "a:3", at = 100, created = 30)
        val missing = root.copy(key = "a:4", at = 0, created = 0)
        val rows = board(row(missing), row(old), row(root))
        fun keys(order: HomeOrder) = rows.sorted(order).map { it.top.item.key }
        assertEquals(listOf("a:1", "a:3", "a:4"), keys(HomeOrder.Newest))
        assertEquals(listOf("a:3", "a:1", "a:4"), keys(HomeOrder.Oldest))
        assertEquals(listOf("a:3", "a:1", "a:4"), keys(HomeOrder.Created))
        val pinned = board(row(old).copy(pinned = true), row(root), row(missing, listOf(child)), rec = running)
        assertEquals(listOf(missing, old, root), pinned.sorted(HomeOrder.Newest).map { it.top.item })
    }

    @Test fun oldNamesModelsAndProjectAreSearchableWithoutLiveData() {
        val thing = board(row(root)).things.single()
        assertEquals(root, thing.match(listOf("DRAFT", "ultra", "example", "team"))?.item)
        assertNull(thing.match(listOf("Draft", "missing")))
        assertEquals("Team", thing.group(HomeGroup.Project))
        assertEquals("a", thing.group(HomeGroup.Assistant))
    }

    @Test fun uncertainWorkNeverLooksCompletedOrAnswerable() {
        listOf(running.copy(unverified = true, verifiedAt = 1000),
            running.copy(state = "waiting", stopUnconfirmed = true)).forEach { record ->
            val member = board(row(child), rec = record).things.single().top
            assertEquals(HomeStatus.Checking, member.status)
            assertEquals("", member.kind)
            assertTrue(member.line("").isNotBlank())
        }
        assertEquals(HomeStatus.Checking, board(row(child), rec = running, down = true).things.single().status)
    }
}
