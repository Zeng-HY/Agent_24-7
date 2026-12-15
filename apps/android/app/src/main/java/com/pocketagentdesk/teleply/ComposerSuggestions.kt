package com.pocketagentdesk.teleply

import java.text.BreakIterator
import org.json.JSONObject

enum class TriggerKind { Command, Skill }
data class ComposerTrigger(val kind: TriggerKind, val query: String, val start: Int, val end: Int)

// Compose selections use UTF-16 offsets. Swift and the suggestion functions count grapheme clusters.
internal fun characterOffsets(text: String): List<Int> {
    val iterator = BreakIterator.getCharacterInstance().apply { setText(text) }
    return generateSequence(iterator.first()) { iterator.next().takeUnless { it == BreakIterator.DONE } }.toList()
}

fun composerTrigger(text: String, cursor: Int): ComposerTrigger? {
    val offsets = characterOffsets(text)
    if (cursor !in offsets.indices) return null
    fun space(index: Int) = text[offsets[index]].isWhitespace() || text[offsets[index]] == '\u0085'
    var start = cursor
    while (start > 0 && !space(start - 1)) start--
    if (start == cursor || cursor - start - 1 > 64) return null
    val query = text.substring(offsets[start + 1], offsets[cursor])
    if ('/' in query || '$' in query) return null
    val marker = text.substring(offsets[start], offsets[start + 1])
    val kind = when {
        marker == "/" && (0 until start).all(::space) -> TriggerKind.Command
        marker == "$" -> TriggerKind.Skill
        else -> return null
    }
    var end = cursor
    while (end < offsets.lastIndex && !space(end)) end++
    return ComposerTrigger(kind, query, start, end)
}

fun composerMatches(rows: List<JSONObject>, query: String, limit: Int = 30): List<JSONObject> {
    if (query.isEmpty()) return rows.take(limit)
    val wanted = query.lowercase()
    val (prefix, others) = rows.partition { it.string("name").lowercase().startsWith(wanted) }
    return (prefix + others.filter { row ->
        listOf("name", "title", "detail", "description").any { wanted in row.string(it).lowercase() }
    }).take(limit)
}

fun pickCommand(text: String, trigger: ComposerTrigger, command: JSONObject): Pair<String, Int> {
    val offsets = characterOffsets(text)
    val start = trigger.start.coerceIn(0, offsets.lastIndex)
    val end = trigger.end.coerceIn(start, offsets.lastIndex)
    val words = command.string("text").ifEmpty { "/" + command.string("name") }
    val tail = text.substring(offsets[end])
    val space = command.string("input").isNotEmpty()
    val insert = words + if (space && !tail.startsWith(" ")) " " else ""
    return (text.take(offsets[start]) + insert + tail) to (start + characterOffsets(words).lastIndex + if (space) 1 else 0)
}

fun dropTrigger(text: String, trigger: ComposerTrigger): Pair<String, Int> {
    val offsets = characterOffsets(text)
    val start = trigger.start.coerceIn(0, offsets.lastIndex)
    var end = trigger.end.coerceIn(start, offsets.lastIndex)
    if (end < offsets.lastIndex && text.substring(offsets[end], offsets[end + 1]) == " ") end++
    return text.removeRange(offsets[start], offsets[end]) to start
}
