package com.pocketagentdesk.teleply

/** The names the assistants give their levels of thinking, from little to much. */
private val levelOrder = listOf(
    listOf("", "auto", "automatic", "default"), listOf("off", "none"), listOf("minimal"), listOf("low"), listOf("medium"),
    listOf("high"), listOf("xhigh", "extra", "extra_high", "extra-high"), listOf("max"), listOf("ultra"), listOf("persistent"),
)

/**
 * Levels from little to much, the way every bar and menu shows them, whatever order the computer names them in (Antigravity
 * says high, medium, low). A list with names not known here keeps its own order, and is only turned round as a whole when
 * the known ones among them run downwards.
 */
internal fun <T> lowFirst(levels: List<T>, id: (T) -> String): List<T> {
    val ranks = levels.map { level -> id(level).trim().lowercase().let { name -> levelOrder.indexOfFirst { name in it } } }
    if (ranks.none { it < 0 }) return levels.indices.sortedBy { ranks[it] }.map { levels[it] }
    val known = ranks.filter { it >= 0 }.distinct()
    return if (known.size > 1 && known == known.sortedDescending()) levels.reversed() else levels
}
