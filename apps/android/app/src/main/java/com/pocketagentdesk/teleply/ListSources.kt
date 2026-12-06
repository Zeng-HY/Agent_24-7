package com.pocketagentdesk.teleply

/**
 * Pure helpers for multi-select assistant list filters (`"all"` or comma-separated valid assistant ids).
 */

fun listSourceIDs(source: String): List<String> =
    if (source == "all" || source.isEmpty()) emptyList() else source.split(',')

fun isValidListSource(source: String): Boolean {
    if (source == "all") return true
    val parts = source.split(',')
    return parts.size in 1..8 && parts.all { it.isNotEmpty() && isValidAgentId(it) }
}

fun joinedListSource(ids: List<String>, known: List<String>): String {
    val unique = ids.distinct()
    if (unique.isEmpty()) return "all"
    val uniqueSet = unique.toSet()
    val knownOrdered = known.distinct()
    val knownSet = knownOrdered.toSet()
    val ordered = knownOrdered.filter { it in uniqueSet } + unique.filter { it !in knownSet }
    if (ordered.isEmpty()) return "all"
    if (knownSet.isNotEmpty() && ordered.toSet() == knownSet) return "all"
    return ordered.joinToString(",")
}

fun toggledListSource(current: String, tapped: String, known: List<String>, multi: Boolean): String {
    if (tapped == "all") return "all"
    if (!multi) return tapped
    if (current == "all") return tapped
    val ids = listSourceIDs(current)
    val next = if (tapped in ids) ids.filter { it != tapped } else ids + tapped
    return joinedListSource(next, known)
}

fun fittedListSource(source: String, known: List<String>?, multi: Boolean): String {
    val ids = listSourceIDs(source)
    if (ids.isEmpty()) return "all"
    if (known == null) return if (multi) source else ids.first()
    val kept = ids.filter { it in known }
    if (kept.isEmpty()) return "all"
    if (!multi) return kept.first()
    return joinedListSource(kept, known)
}
