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

fun composerTrigger(text: String, cursor: Int, offsets: List<Int> = characterOffsets(text)): ComposerTrigger? {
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

// Use the workspace command cache, including its per-conversation capability filtering.
internal fun composerMatches(rows: List<ComposerCommand>, query: String): List<ComposerCommand> {
    if (query.isEmpty()) return rows
    val (prefix, others) = rows.partition { it.name.startsWith(query, ignoreCase = true) }
    return prefix + others.filter { row ->
        listOf(row.name, row.title, row.detail).any { it.contains(query, ignoreCase = true) }
    }
}

fun pickCommand(text: String, trigger: ComposerTrigger, command: ComposerCommand): Pair<String, Int> {
    val offsets = characterOffsets(text)
    val start = trigger.start.coerceIn(0, offsets.lastIndex)
    val end = trigger.end.coerceIn(start, offsets.lastIndex)
    val words = command.text.ifEmpty { "/" + command.name }
    val tail = text.substring(offsets[end])
    val space = command.input.isNotEmpty()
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

internal fun ReaderState.ownsComposer(owner: ChatKey): Boolean =
    !expired && scope == owner.scope && device?.id == owner.device &&
        app == owner.app && chat?.id == owner.chat && owner.chat != "@new"

internal suspend fun skillSuggestions(
    owner: ChatKey, query: String, folder: String,
    read: suspend (String, Map<String, String>) -> JSONObject,
): List<JSONObject> {
    val reply = read("composer/references", mapOf(
        "app" to owner.app, "id" to owner.chat, "kind" to "skill", "query" to query,
        "offset" to "0", "fresh" to "0", "scan_id" to "",
        "projectless" to if (folder.isBlank()) "1" else "0", "folder" to folder,
    ))
    // The computer also matches translated names and descriptions. Keep its ranking and reference identity.
    return reply.rows("items") { it }.filter {
        it.string("kind") == "skill" && it.string("app") == owner.app && it.string("id").isNotBlank()
    }
}
