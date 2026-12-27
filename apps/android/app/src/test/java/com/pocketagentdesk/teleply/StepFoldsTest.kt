package com.pocketagentdesk.teleply

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** What was unfolded stays unfolded (the old complaint: 「展开的步骤自己又收起来了」), on whatever way the page changes around it. */
class StepFoldsTest {
    private fun step(n: Int, vararg aliases: String) = Message("s$n", "tool", "第 $n 步", aliases = aliases.toList())
    private val asked = Message("u1", "user", "改一下")
    private val answer = Message("a1", "assistant", "改好了")

    @Test fun whatWasUnfoldedStaysWhenTheFirstStepLeavesThePage() {
        val folds = StepFolds(); val run = folds.rows(listOf(asked, step(1), step(2), step(3), answer))[1].groupKey
        assertFalse("over: one line", folds.open(run, false)); folds.turn(run, true)
        // A long turn: the page holds the newest rows only, and the first two steps are no longer among them.
        val later = folds.rows(listOf(step(3), step(4), answer))
        assertTrue(folds.open(later[0].groupKey, false)); assertEquals(1, later.map { it.groupKey }.filter(String::isNotEmpty).toSet().size)
    }
    @Test fun whatWasFoldedOrUnfoldedStaysWhenEarlierMessagesCome() {
        val folds = StepFolds(); val run = folds.rows(listOf(step(3), step(4), answer))[0].groupKey; folds.turn(run, true)
        val all = folds.rows(listOf(asked, step(1), step(2), step(3), step(4), answer))
        assertTrue("the run begins earlier now and is the same run", all.slice(1..4).all { folds.open(it.groupKey, false) }); assertTrue(all[1].first); assertEquals(4, all[1].steps)
        folds.turn(all[1].groupKey, false); assertFalse(folds.open(folds.rows(listOf(step(4), step(5), answer))[0].groupKey, true))
    }
    @Test fun aStepIsKnownByItsOtherNameToo() {
        val folds = StepFolds(); folds.turn(folds.rows(listOf(asked, step(1), answer))[1].groupKey, true)
        val renamed = folds.rows(listOf(asked, Message("live-7", "tool", "第 1 步", aliases = listOf("s1")), step(2), answer))
        assertTrue(folds.open(renamed[1].groupKey, false))
    }
    @Test fun aRunUnderWayIsOpenAndFoldsWhenItIsOver() {
        val folds = StepFolds(); val run = folds.rows(listOf(asked, step(1), step(2)))[1].groupKey
        assertTrue(folds.open(run, true)); folds.reading(run, false); assertFalse("he follows the end of the page: one line again", folds.open(run, false))
    }
    @Test fun whatIsBeingReadDoesNotCloseWhenTheTurnIsOver() {
        val folds = StepFolds(); val run = folds.rows(listOf(asked, step(1), step(2)))[1].groupKey
        folds.reading(run, true); assertTrue("it is over and he is still reading it", folds.open(run, false))
        folds.reading(run, false); assertFalse(folds.open(run, false)); folds.reading(run, true)
        folds.turn(run, false); assertFalse("his own choice counts more", folds.open(run, true))
        folds.turn(run, true); folds.arrive(); assertTrue("back in the conversation: his choice is kept", folds.open(run, false))
    }
    @Test fun openedAgainOnlyWhatWasUnfoldedByHandStands() {
        val folds = StepFolds(); val run = folds.rows(listOf(asked, step(1)))[1].groupKey
        folds.reading(run, true); folds.arrive(); assertFalse(folds.open(run, false))
    }
    /** 12-23: a background command's end is no words of the person, and one grey line each made a long page of them. */
    @Test fun whatAProgramPutInBelongsToTheSteps() {
        val note = parseMessage(JSONObject("""{"id":"n1","role":"event","note":true,"text":"后台的命令跑完了：npm test"}"""))
        val plain = parseMessage(JSONObject("""{"id":"e1","role":"event","text":"停下了"}"""))
        assertTrue(isNote(note)); assertFalse(isNote(plain)); assertFalse(isNote(Message("u", "user", "x", details = """{"note":true}""")))
        val folds = StepFolds(); val rows = folds.rows(listOf(asked, step(1), note, step(2), answer, plain, note.copy(id = "n2"), answer.copy(id = "a2")))
        assertEquals("one run, and the line is no step", listOf(2, 2, 2), rows.slice(1..3).map { it.steps }); assertEquals(1, rows.slice(1..3).map { it.groupKey }.toSet().size)
        assertEquals("", rows[5].groupKey); assertEquals("alone it is folded too", 0, rows[6].steps); assertTrue(rows[6].first); assertFalse(folds.open(rows[6].groupKey, false))
    }
    @Test fun twoRunsAreTwo() {
        val folds = StepFolds(); val rows = folds.rows(listOf(asked, step(1), answer, step(2), step(3)))
        folds.turn(rows[1].groupKey, true); assertNotEquals(rows[1].groupKey, rows[3].groupKey); assertFalse(folds.open(rows[3].groupKey, false))
    }
}
