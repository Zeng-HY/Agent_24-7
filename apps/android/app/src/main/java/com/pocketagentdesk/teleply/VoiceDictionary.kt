package com.pocketagentdesk.teleply

import org.json.JSONArray
import org.json.JSONObject

internal val voiceCategories = listOf("人名", "公司名", "产品名", "专业术语", "地名", "其他")
internal fun String.letterCount() = codePointCount(0, length)

internal data class VoiceTerm(
    val word: String = "",
    val category: String = "",
    val note: String = "",
    val wrong: List<String> = emptyList(),
    val reading: String = "",
) {
    fun json() = JSONObject().put("word", word.trim()).put("category", category)
        .put("note", note.trim()).put("wrong", JSONArray(wrong)).put("reading", reading.trim())

    fun error(entries: List<VoiceTerm>, old: String?, categories: List<String>): String? = when {
        word.isBlank() -> "请填写正确写法"
        word.any { it in "=#@\r\n" } -> "写法不能含有 =、#、@ 或换行"
        word.trim().letterCount() > 60 -> "写法最多 60 个字"
        entries.any { it.word == word.trim() && it.word != old } -> "这个词已经在词典里了"
        category.isNotEmpty() && category !in categories -> "请选择列表中的类别"
        note.letterCount() > 40 -> "补充说明最多 40 个字"
        wrong.size > 10 -> "常错写法最多 10 个"
        wrong.any { it.isBlank() || it.letterCount() > 30 } -> "每个常错写法需填 1 至 30 个字"
        reading.length > 60 || !reading.all { it in 'a'..'z' || it in 'A'..'Z' || it == ' ' } -> "读音只能填字母和空格，最多 60 字"
        else -> null
    }

    companion object {
        fun parse(json: JSONObject) = VoiceTerm(json.string("word"), json.string("category"),
            json.string("note"), json.strings("wrong"), json.string("reading"))
    }
}

internal data class LearnedTerm(val heard: String, val typed: String, val count: Int, val last: Long)
internal data class SuggestedTerm(val word: String, val count: Int)
internal data class VoiceDictionary(
    val text: String, val structured: Boolean, val categories: List<String>, val entries: List<VoiceTerm>,
    val learned: List<LearnedTerm>, val suggest: List<SuggestedTerm>,
) {
    companion object {
        fun parse(json: JSONObject): VoiceDictionary {
            val structured = json.optInt("version") == 2 && json.optJSONArray("entries") != null
            return VoiceDictionary(json.getString("text"), structured, json.strings("categories"),
                json.rows("entries").map(VoiceTerm::parse),
                json.rows("learned").map { LearnedTerm(it.string("heard"), it.string("typed"), it.optInt("count"), it.optLong("last")) },
                json.rows("suggest").map { SuggestedTerm(it.string("word"), it.optInt("count")) })
        }
    }
}

private fun JSONObject.rows(name: String): List<JSONObject> = optJSONArray(name)?.let { array ->
    (0 until array.length()).mapNotNull { array.optJSONObject(it) }
}.orEmpty()

internal data class VoiceFix(val from: String, val to: String)
internal data class VoiceTranscript(val text: String, val fixes: List<VoiceFix>) {
    companion object {
        fun parse(json: JSONObject) = VoiceTranscript(json.string("text").trim(), json.rows("fixes").mapNotNull {
            val from = it.string("from")
            val to = it.string("to")
            if (from.isBlank() || to.isBlank()) null else VoiceFix(from, to)
        })
    }
}
