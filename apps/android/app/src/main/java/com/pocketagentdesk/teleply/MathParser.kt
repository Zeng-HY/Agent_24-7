package com.pocketagentdesk.teleply

internal data class MathSlot(val id: Int, val tex: String, val display: Boolean, val block: Boolean, val raw: String)
internal data class ExtractedMath(val text: String, val slots: List<MathSlot>)
internal sealed class MathSegment {
    data class Plain(val text: String) : MathSegment()
    data class Formula(val slot: MathSlot) : MathSegment()
}

// A literal marker in a message or link must never pick up another formula's raw text.
// Keep the prefix stable for the lifetime of the in-memory Markdown cache.
internal val MATH_TOKEN_PREFIX = "TPMATHSLOT" + java.util.UUID.randomUUID().toString().replace("-", "") + "X"
private val MATH_TOKEN_RE = Regex("""$MATH_TOKEN_PREFIX(\d+)END""")
private val LINE_PREFIX = Regex("""^[ \t]*(?:>[ \t]?)*[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?""")
private val QUOTE_PREFIX = Regex("""^[ \t]*(?:>[ \t]?)+""")
private val openFence = Regex("""(`{3,}|~{3,})(.*)""")
private val closeFence = Regex("""[ \t>]*(`{3,}|~{3,})[ \t]*""")
private fun fence(line: String): String? {
    val match = openFence.matchEntire(line.replaceFirst(LINE_PREFIX, "")) ?: return null
    return match.groupValues[1].takeUnless { it.startsWith('`') && '`' in match.groupValues[2] }
}

internal fun mathLike(tex: String): Boolean {
    val t = tex.trim()
    if (t.isEmpty() || '`' in t) return false
    if (Regex("""\\[A-Za-z]|[\^_=+\-<>|0-9]""").containsMatchIn(t) ||
        Regex("""[A-Za-zα-ωΑ-Ω][0-9']*""").matches(t)) return true
    return t.length <= 40 && Regex("""[A-Za-z(][A-Za-z0-9()\[\],.!/*' ]*""").matches(t) &&
        t.any { it in "()!/" } && !t.endsWith('/') && !Regex("""[A-Za-z]{4,}|[A-Za-z] +[A-Za-z]""").containsMatchIn(t) &&
        t.count { it == '(' } == t.count { it == ')' }
}

internal fun extractMath(src: String): ExtractedMath {
    val slots = mutableListOf<MathSlot>()
    if ('$' !in src && "\\(" !in src && "\\[" !in src) return ExtractedMath(src, slots)
    val out = StringBuilder()
    var i = 0
    fun lineEnd(at: Int) = src.indexOf('\n', at).let { if (it < 0) src.length else it }
    fun put(end: Int, tex: String, display: Boolean, block: Boolean) {
        val slot = MathSlot(slots.size, tex, display, block, src.substring(i, end))
        slots.add(slot)
        if (block) out.append("\n\n")
        out.append(MATH_TOKEN_PREFIX).append(slot.id).append("END")
        if (block) out.append("\n\n")
        i = end
    }
    fun displayTex(end: Int, prefix: String, maxLines: Int): String? {
        val lines = src.substring(i + 2, end).split('\n')
        if (lines.size > maxLines || lines.any { '`' in it }) return null
        if ((1 until lines.lastIndex).any { k -> lines[k].all { it in " \t>" } || fence(lines[k]) != null }) return null
        return lines.mapIndexed { k, line -> if (k > 0 && '>' in prefix) line.replaceFirst(QUOTE_PREFIX, "") else line }
            .joinToString("\n").trim().takeIf { it.length <= 4000 && mathLike(it) }
    }
    fun copyTo(end: Int) { out.append(src, i, end); i = end }
    fun asciiWord(c: Char?) = c != null && (c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9')
    while (i < src.length) {
        if (i == 0 || src[i-1] == '\n') {
            val e = lineEnd(i)
            val mark = fence(src.substring(i, e))
            if (mark != null) {
                var j = (e + 1).coerceAtMost(src.length)
                while (j < src.length) {
                    val end = lineEnd(j)
                    val close = closeFence.matchEntire(src.substring(j, end))?.groupValues?.get(1)
                    j = (end + 1).coerceAtMost(src.length)
                    if (close != null && close.startsWith(mark)) break
                }
                copyTo(j)
                continue
            }
        }
        val prev = src.getOrNull(i-1)
        if (src[i] == '`') {
            var end = i+1
            while (src.getOrNull(end) == '`') end++
            val close = src.indexOf(src.substring(i,end), end)
            copyTo(if (close >= 0) close + end-i else end)
            continue
        }
        if (src.startsWith("\\$", i)) { copyTo(i+2); continue }
        if (src.startsWith("\\[", i) || src.startsWith("$$", i)) {
            val bracket = src[i] == '\\'
            val close = src.indexOf(if (bracket) "\\]" else "$$", i+2)
            if (close >= i+2) {
                val start = src.lastIndexOf('\n', i-1)+1
                val prefix = LINE_PREFIX.find(src.substring(start, lineEnd(i)))!!.value
                if (!bracket || (start+prefix.length == i && src.substring(close+2,lineEnd(close)).all { it in " \t" })) {
                    val tex = displayTex(close, prefix, if (bracket) 60 else Int.MAX_VALUE)
                    if (tex != null) {
                        put(close+2, tex, true, prefix.isEmpty() && src[start] != '|')
                        continue
                    }
                }
            }
            if (!bracket) { copyTo(i+2); continue }
        }
        if (src.startsWith("\\(", i) && !asciiWord(prev) && prev != '_' && prev != '\\') {
            val close = src.indexOf("\\)", i+2)
            if (close in i+2 until lineEnd(i) && close - i - 2 <= 4000) {
                val tex = src.substring(i+2, close).trim()
                if (mathLike(tex)) { put(close+2, tex, false, false); continue }
            }
        }
        if (src[i] == '$' && !asciiWord(prev) && prev != '$' && prev != '\\' && src.getOrNull(i+1)?.isWhitespace() == false) {
            var j = i+1
            while (j < src.length && src[j] !in "\n`$") j += if (src[j] == '\\') 2 else 1
            if (src.getOrNull(j) == '$' && j-i-1 in 1..300 && !src[j-1].isWhitespace() && src[j-1] != '\\') {
                val after = src.getOrNull(j+1)
                val tex = src.substring(i+1,j)
                if (!asciiWord(after) && (after == null || after !in "$({") && mathLike(tex)) {
                    put(j+1, tex, false, false)
                    continue
                }
            }
        }
        out.append(src[i++])
    }
    return ExtractedMath(out.toString(), slots)
}

private fun MatchResult.slot(slots: List<MathSlot>) = groupValues[1].toIntOrNull()?.let(slots::getOrNull)

internal fun restoreMathSlots(text: String, slots: List<MathSlot>): String =
    if (slots.isEmpty() || MATH_TOKEN_PREFIX !in text) text else MATH_TOKEN_RE.replace(text) { it.slot(slots)?.raw ?: it.value }

internal fun splitMathTokens(text: String, slots: List<MathSlot>): List<MathSegment> = buildList {
    var end = 0
    for (match in MATH_TOKEN_RE.findAll(text)) {
        val slot = match.slot(slots) ?: continue
        if (match.range.first > end) add(MathSegment.Plain(text.substring(end, match.range.first)))
        add(MathSegment.Formula(slot))
        end = match.range.last + 1
    }
    if (end < text.length) add(MathSegment.Plain(text.substring(end)))
}
