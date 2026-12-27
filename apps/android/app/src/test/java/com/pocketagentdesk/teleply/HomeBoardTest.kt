package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class HomeBoardTest {
    private val paper = DeskItem("claude:a", "claude")
    private val work = DeskItem("codex:b", "codex")
    private val ask = DeskItem("codex:c", "codex")
    private val row = DeskRow("grp:1", "group", "汇报", false, 0, 100, 3, listOf(paper, work, ask))
    private val state = DeskState(device = "pc", offered = true, book = DeskBook(ready = true,
        order = listOf(row.id, row.id), rows = mapOf(row.id to row), live = listOf(
            DeskRecord(paper.key, paper.app, paper.id, state = "done", seen = false),
            DeskRecord(work.key, work.app, work.id, state = "running", plan = DeskPlan(1, 4)),
            DeskRecord(ask.key, ask.app, ask.id, state = "waiting", cards = listOf(DeskCard("id", "qid", since = 5)))
        ).associateBy { it.key }))

    @Test fun oneMatterKeepsOtherProgressAndUnreadResults() {
        val board = homeBoard(state, emptySet(), emptyMap())
        assertTrue(board.running.isEmpty() && board.results.isEmpty())
        val thing = board.waiting.single()
        assertEquals(ask, thing.top.item)
        assertEquals(DeskWords.New, thing.others.first().kind)
        assertEquals(.25f, thing.others.last().part)
        assertNull(thing.top.part)
        val answered = state.copy(clicks = DeskClicks(answered = mapOf("qid" to 1)))
        assertEquals(work, homeBoard(answered, emptySet(), emptyMap()).running.single().top.item)
        val result = homeBoard(state, setOf(ask.key, work.key), emptyMap()).results.single()
        assertEquals(paper, result.top.item)
        assertEquals(1, result.count)
    }

    @Test fun equalNamesKeepDistinctIdentitiesAndLateMembersCannotReturnAfterMoving() {
        val second = row.copy(id = "grp:2", items = listOf(ask), count = 1)
        val first = row.copy(items = listOf(paper, work), count = 2)
        val moved = state.copy(book = state.book.copy(order = listOf(first.id, second.id),
            rows = listOf(first, second).associateBy { it.id }))
        val board = homeBoard(moved, emptySet(), mapOf(first.id to row.items))
        assertEquals(first.id, board.running.single().row.id)
        assertEquals(second.id, board.waiting.single().row.id)
        assertEquals(3, board.things.sumOf { it.members.size })
    }

    @Test fun unseenDoesNotMeanSuccessful() {
        val stopped = HomeMember(paper, DeskRecord(paper.key, paper.app, paper.id, state = "stopped", latest = "剩三页", seen = false))
        assertEquals(DeskWords.New, stopped.kind)
        assertEquals("停下了：剩三页", stopped.line("汇报"))
        assertEquals("没做成：剩三页", stopped.copy(rec = stopped.rec!!.copy(state = "failed")).line("汇报"))
    }
}
