package com.pocketagentdesk.teleply

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ProcessReadingTest {
    private val marker = """::browser-complete{title="Finished the local review"}"""
    private val meta = Message("receipt", "assistant", marker, phase = "commentary")

    @Test fun receiptMustBeStandaloneAndNotAuthoredByTheUser() {
        assertTrue(processReceipt(meta))
        assertFalse(processReceipt(meta.copy(role = "user")))
        assertFalse(processReceipt(meta.copy(role = "tool")))
        assertFalse(processReceipt(meta.copy(truncated = true)))
        for (text in listOf("    $marker", "~~~\n$marker\n~~~", "Example: $marker", "$marker\nMore", "::$marker")) {
            assertFalse(processReceipt(meta.copy(text = text)))
        }
        val rows = timelineRows(listOf(meta, Message("tool", "tool", "Test", status = "failed")))
        assertFalse(rows.first().first)
        assertTrue(rows.last().first && rows.last().failed)
        assertEquals(1, rows.last().steps)
    }

    @Test fun manualFoldsRemainStableAcrossUpdates() {
        val folds = StepFolds()
        val steps = List(74) { Message("id$it", "tool", "Wait", status = "completed") }
        val first = folds.rows(steps).first()
        assertTrue(first.lastGroup)
        assertEquals(74, first.steps)
        assertFalse(folds.open(first.groupKey, working = false))
        folds.turn(first.groupKey, true)
        assertTrue(folds.open(folds.rows(steps.drop(5)).first().groupKey, working = false))
    }

    @Test fun visibleProgressTracksTheFoldAndOnlyPublicCommentaryOfThisTurn() {
        val rec = DeskRecord("sample:x", "sample", "x", turn = "turn", state = "running", step = "First.")
        val first = Message("part", "assistant", "First. Second.\nThird.", phase = "commentary")
        val steps = mutableListOf(Message("user", "user", "Review"), first)
        val folds = StepFolds()
        fun text(): String? {
            val view = publicProgress(steps, rec, true)
            return view.visible(folds.rows(steps), folds)?.let { steps[it].text }
        }
        assertEquals(first.text, text())
        val group = folds.rows(steps).last().groupKey
        folds.turn(group, true)
        assertNull(text())
        assertTrue(publicProgress(steps, rec, true).replacesStep)
        steps += Message("tool", "tool", "Run")
        steps += Message("wait", "tool", "Wait")
        steps += meta
        steps += first.copy(id = "thinking", text = "hidden", details = """{"thinking":true}""")
        assertNull(text())
        folds.turn(group, false)
        assertEquals(first.text, text())
        val next = first.copy(id = "next", text = "New. Still going.")
        steps += next
        steps += Message("again", "tool", "Wait")
        assertEquals(next.text, text())
        assertNull(publicProgress(steps, rec.copy(state = "done"), true).index)
        steps += Message("answer", "assistant", "Finished")
        assertNull(text())
        steps += Message("another", "user", "Next")
        assertNull(text())
        steps += first.copy(id = "old", details = """{"activity_turn":"another"}""")
        assertNull(text())
    }

    @Test fun noTimeFromTurnEndAndNoStaleFile() {
        val rec = parseDeskRecord(JSONObject("""{"key":"sample:x","turn":"t","state":"running",
            "ended":1780000099000,"plan":{"total":2,"items":[{"text":"One","state":"done","reported_at":1780000000000},{"text":"Two","state":"done"}]}}"""))!!
        val items = rec.plan!!.items
        assertNotNull(processTime(items.first().reportedAt))
        assertNull(processTime(items.last().reportedAt))
        assertNull(processTime(1780000000))
        val tool = Message("tool", "tool", "Edit · View.swift", status = "running", details = """{"activity_turn":"t"}""")
        assertEquals("View.swift", currentToolFile(listOf(tool), rec))
        assertNull(currentToolFile(listOf(tool), rec.copy(turn = "next")))
        assertNull(currentToolFile(listOf(tool.copy(status = "completed")), rec))
        assertNull(currentToolFile(listOf(tool.copy(text = "run command View.swift")), rec))
    }
}
