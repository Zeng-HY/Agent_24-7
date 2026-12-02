package com.pocketagentdesk.teleply

import org.json.JSONArray
import org.json.JSONObject

/** In-memory computer for the dictionary settings and the demo recording. */
internal class FixtureVoiceDictionary {
    private var text = "遥应\nTeleply\nCodex\n宇岩桥 = 园桥 # 公司名，翻译公司\n重庆 @chong qing # 地名"
    private val learned = linkedMapOf(("教员" to "焦元") to LearnedTerm("教员", "焦元", 2, 1L))
    private val dismissed = mutableSetOf<String>()
    private val lines = Regex("[^\r\n]+")
    private fun entry(line: String): VoiceTerm? {
        val content = line.trim()
        if (content.isEmpty() || content.startsWith('#')) return null
        val fields = content.substringBefore(" #").trim()
        val annotation = content.substringAfter(" #", "").trim()
        val category = annotation.substringBefore('，').takeIf { it in voiceCategories }.orEmpty()
        val note = if (category.isEmpty()) annotation else annotation.substringAfter('，', "").trim()
        val spelling = fields.substringBefore('@')
        val wrong = spelling.substringAfter('=', "").split(',').map(String::trim).filter(String::isNotEmpty)
        return VoiceTerm(spelling.substringBefore('=').trim(), category, note, wrong, fields.substringAfter('@', "").trim())
    }

    private fun line(term: VoiceTerm) = buildString {
        append(term.word)
        if (term.wrong.isNotEmpty()) append(" = " + term.wrong.joinToString(", "))
        if (term.reading.isNotBlank()) append(" @" + term.reading)
        val annotation = listOf(term.category, term.note).filter(String::isNotBlank).joinToString("，")
        if (annotation.isNotEmpty()) append(" # " + annotation)
    }

    private fun entries() = lines.findAll(text).mapNotNull { entry(it.value) }.toList()
    private fun suggestions(entries: List<VoiceTerm>) = learned.values.groupBy { it.typed }
        .mapValues { (_, pairs) -> pairs.sumOf { it.count } }
        .filter { (word, count) -> count >= 2 && word !in dismissed && entries.none { it.word == word } }

    private fun snapshot(): JSONObject {
        val entries = entries()
        return JSONObject().put("version", 2).put("text", text).put("count", entries.size)
            .put("categories", JSONArray(voiceCategories)).put("entries", JSONArray(entries.map { it.json() }))
            .put("learned", JSONArray(learned.values.toList().asReversed().map {
                JSONObject().put("heard", it.heard).put("typed", it.typed).put("count", it.count).put("last", it.last)
            })).put("suggest", JSONArray(suggestions(entries).map { (word, count) -> JSONObject().put("word", word).put("count", count) }))
    }

    fun reply(route: String, body: JSONObject?): JSONObject {
        if (route == "voice/terms") {
            if (body != null) text = body.getString("text")
            return snapshot()
        }
        requireNotNull(body)
        if (route == "voice/terms/learn") {
            val heard = body.string("heard")
            val typed = body.string("typed")
            if (body.optBoolean("dismiss")) dismissed.add(typed)
            else if (heard.isNotBlank() && typed.isNotBlank() && heard != typed && maxOf(heard.letterCount(), typed.letterCount()) <= 12) {
                val pair = heard to typed
                val count = (learned.remove(pair)?.count ?: 0) + 1
                learned[pair] = LearnedTerm(heard, typed, count, System.currentTimeMillis() / 1000)
                if (learned.size > 200) learned.remove(learned.keys.first())
            }
            return JSONObject().put("ok", true).put("suggest", typed in suggestions(entries()))
        }
        val remove = route == "voice/terms/remove"
        val old = body.string(if (remove) "word" else "old")
        val match = lines.findAll(text).firstOrNull { entry(it.value)?.word == old }
        if (old.isNotEmpty() && match == null) throw ServiceFailure(400, detail = "原词条已不存在")
        if (remove) {
            if (match != null) {
                var end = match.range.last + 1
                if (text.getOrNull(end) == '\r') end++
                if (text.getOrNull(end) == '\n') end++
                text = text.removeRange(match.range.first, end)
            }
        } else {
            val term = VoiceTerm.parse(body)
            term.error(entries(), old, voiceCategories)?.let { throw ServiceFailure(400, detail = it) }
            val row = line(term)
            text = if (match != null) text.replaceRange(match.range, row)
                else text + (if (text.isEmpty() || text.endsWith('\n')) "" else if ("\r\n" in text) "\r\n" else "\n") + row
        }
        return snapshot()
    }
}
