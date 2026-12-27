package com.pocketagentdesk.teleply

import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateMapOf

/**
 * Which runs of steps stand open in one conversation. What the person did stays, until he does something else: a run is known
 * again by any of its steps, for its first one changes when earlier messages are read, or when a long turn pushes it off the
 * page (that lost his choice until 12-23, and the steps closed by themselves). And what he is reading does not close under his
 * eyes when the assistant is through with it; it does when he follows the end of the page.
 */
@Stable
class StepFolds {
    private val chosen = mutableStateMapOf<String, Boolean>()
    private val read = mutableStateMapOf<String, Unit>()
    /** step → its run; only [rows] reads and writes it. */
    private val runs = HashMap<String, String>()

    /** What each row takes from the rows around it, every run under the name it was first seen with. */
    fun rows(messages: List<Message>): List<TimelineRow> = timelineRows(messages, runs).also { rows ->
        rows.forEachIndexed { i, row -> if (row.groupKey.isNotEmpty()) runs[messages[i].id] = row.groupKey }
    }
    fun open(run: String, working: Boolean): Boolean = chosen[run] ?: (working || run in read)
    fun turn(run: String, open: Boolean) { chosen[run] = open }
    /** [run] is under way and stands open. [reading]: the person looks at something above the end of the page. */
    fun reading(run: String, reading: Boolean) { if (!reading) read.remove(run) else if (run !in read) read[run] = Unit }
    /** The conversation is opened: what was unfolded by hand still is, everything else that is over is one line again. */
    fun arrive() = read.clear()
}
