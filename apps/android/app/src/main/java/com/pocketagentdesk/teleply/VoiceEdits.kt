package com.pocketagentdesk.teleply

/** Character offsets use the same UTF-16 indices as the composer selection. */
internal data class VoiceSpan(val start: Int, val end: Int, val heard: String,
    val missingLeft: Int = 0, val missingRight: Int = 0) {
    /** A change crossing a voice boundary has ambiguous ownership. Drop the span in that case. */
    fun edited(from: Int, until: Int, inserted: Int): VoiceSpan? {
        val delta = inserted - (until - from)
        return when {
            from == until && from == end && inserted in 1..missingRight ->
                copy(end = end + inserted, missingRight = missingRight - inserted)
            from == until && from == start && inserted in 1..missingLeft ->
                copy(end = end + inserted, missingLeft = missingLeft - inserted)
            until <= start -> copy(start = start + delta, end = end + delta, missingLeft = 0, missingRight = 0)
            from >= end -> copy(missingLeft = 0, missingRight = 0)
            from < start || until > end || end + delta <= start -> null
            else -> copy(end = end + delta,
                missingLeft = if (from == start && inserted == 0) missingLeft - delta else 0,
                missingRight = if (until == end && inserted == 0) missingRight - delta else 0)
        }
    }
}

/** Compose supplies the old and new draft. Nothing outside an overlapping span goes into a correction. */
internal fun updateVoiceSpans(spans: List<VoiceSpan>, before: String, after: String): List<VoiceSpan> {
    if (spans.isEmpty() || before == after) return spans
    val start = before.commonPrefixWith(after).length
    var end = before.length
    var nextEnd = after.length
    while (end > start && nextEnd > start && before[end - 1] == after[nextEnd - 1]) { end--; nextEnd-- }
    return spans.mapNotNull { it.edited(start, end, nextEnd - start) }
}

internal data class VoiceCorrection(val heard: String, val typed: String)

private fun meaningful(point: Int): Boolean = !Character.isWhitespace(point) && !Character.isSpaceChar(point) &&
    Character.getType(point) !in punctuationTypes

private val punctuationTypes = setOf(Character.CONNECTOR_PUNCTUATION, Character.DASH_PUNCTUATION,
    Character.START_PUNCTUATION, Character.END_PUNCTUATION, Character.INITIAL_QUOTE_PUNCTUATION,
    Character.FINAL_QUOTE_PUNCTUATION, Character.OTHER_PUNCTUATION).map { it.toInt() }.toSet()

private class VoiceLetters(val text: String) {
    val offsets = text.indices.filter { !Character.isLowSurrogate(text[it]) && meaningful(text.codePointAt(it)) }
    val size = offsets.size
    operator fun get(index: Int) = text.codePointAt(offsets[index])
    fun slice(start: Int, end: Int): String {
        val last = offsets[end - 1]
        return text.substring(offsets[start], last + Character.charCount(text.codePointAt(last)))
    }
}

/** Compare a single dictation with its edited span. Unrelated rewrites and unpaired insertions/deletions teach nothing. */
internal fun voiceCorrections(heard: String, typed: String): List<VoiceCorrection> {
    if (heard == typed || heard.isBlank() || typed.isBlank()) return emptyList()
    val a = VoiceLetters(heard)
    val b = VoiceLetters(typed)
    var prefix = 0
    while (prefix < minOf(a.size, b.size) && a[prefix] == b[prefix]) prefix++
    var ae = a.size
    var be = b.size
    while (ae > prefix && be > prefix && a[ae - 1] == b[be - 1]) { ae--; be-- }
    val n = ae - prefix
    val m = be - prefix
    // Bound work on pasted replacements. Only the middle between the unchanged prefix and suffix needs alignment.
    if (n == 0 || m == 0 || n.toLong() * m > 250_000 || maxOf(n, m) > 4096) return emptyList()
    val lcs = Array(n + 1) { IntArray(m + 1) }
    for (i in n - 1 downTo 0) for (j in m - 1 downTo 0) {
        lcs[i][j] = if (a[prefix + i] == b[prefix + j]) 1 + lcs[i + 1][j + 1]
            else maxOf(lcs[i + 1][j], lcs[i][j + 1])
    }
    val unchanged = prefix + lcs[0][0] + a.size - ae
    if (unchanged == 0 || unchanged * 3 < maxOf(a.size, b.size)) return emptyList()

    val changes = mutableListOf<VoiceCorrection>()
    var i = 0
    var j = 0
    while (i < n || j < m) {
        if (i < n && j < m && a[prefix + i] == b[prefix + j]) { i++; j++; continue }
        val startA = i
        val startB = j
        while ((i < n || j < m) && !(i < n && j < m && a[prefix + i] == b[prefix + j])) {
            if (j == m || i < n && lcs[i + 1][j] >= lcs[i][j + 1]) i++ else j++
        }
        if (i > startA && j > startB) {
            val from = a.slice(prefix + startA, prefix + i)
            val to = b.slice(prefix + startB, prefix + j)
            if (maxOf(from.letterCount(), to.letterCount()) <= 12) changes.add(VoiceCorrection(from, to))
        }
        if (changes.size == 3) break
    }
    return changes
}

internal fun correctionsForSend(spans: List<VoiceSpan>, draft: String): List<VoiceCorrection> =
    spans.asSequence().sortedBy { it.start }.filter { it.start >= 0 && it.end <= draft.length }
        .flatMap { voiceCorrections(it.heard, draft.substring(it.start, it.end)) }.distinct().take(3).toList()
