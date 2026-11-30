package com.pocketagentdesk.teleply

import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class VoiceDictionaryTest {
    @Test fun versionAndEntriesAreBothRequiredEvenForAnEmptyDictionary() {
        val json = JSONObject().put("text", "# 示例\nTeleply").put("count", 1)
        assertFalse(VoiceDictionary.parse(json).structured)
        json.put("entries", JSONArray())
        assertFalse(VoiceDictionary.parse(json).structured)
        json.put("version", 2)
        assertTrue(VoiceDictionary.parse(json).structured)
        json.remove("entries")
        assertFalse(VoiceDictionary.parse(json).structured)
        assertEquals("# 示例\nTeleply", VoiceDictionary.parse(json).text)
    }

    @Test fun limitsApplyToCharactersAndRenamingExcludesOnlyTheOriginalWord() {
        val original = VoiceTerm("焦元")
        val entries = listOf(original, VoiceTerm("重庆"))
        fun valid(term: VoiceTerm, old: String? = null) = term.error(entries, old, voiceCategories) == null
        for (word in listOf("", "  ", "词=条", "#词", "词@条", "词\n", "\r词", "语".repeat(61))) {
            assertFalse(valid(VoiceTerm(word)))
        }
        assertTrue(valid(VoiceTerm("𠮷".repeat(60))))
        assertFalse(valid(original))
        assertTrue(valid(original, "焦元"))
        assertFalse(valid(VoiceTerm("重庆"), "焦元"))
        assertTrue(valid(VoiceTerm("柳楠"), "焦元"))
        val term = VoiceTerm("宇岩桥", "公司名", "注".repeat(40), List(10) { "𠮷".repeat(30) }, "a".repeat(60))
        assertTrue(valid(term))
        assertFalse(valid(term.copy(category = "未分类")))
        assertFalse(valid(term.copy(note = term.note + "字")))
        assertFalse(valid(term.copy(wrong = term.wrong + "园桥")))
        assertFalse(valid(term.copy(wrong = listOf("园".repeat(31)))))
        for (reading in listOf("a".repeat(61), "nǚ", "a1", "a\tb")) assertFalse(valid(term.copy(reading = reading)))
        assertTrue(valid(term.copy(reading = "chong qing")))
    }

    @Test fun fixtureRoundTripsRawEntriesSuggestionsAndCommentLines() = runTest {
        val api = FixtureApi()
        suspend fun call(route: String, body: JSONObject? = null) = api.detail("demo", "voice/terms" + route, body = body)
        val raw = "# 保留\r\n\r\n重庆 @chong qing # 地名\r\n宇岩桥 = 园桥 # 公司名，翻译公司\r\n"
        val data = VoiceDictionary.parse(call("", JSONObject().put("text", raw)))
        assertEquals(voiceCategories, data.categories)
        assertEquals("chong qing", data.entries.first().reading)
        assertEquals(VoiceTerm("宇岩桥", "公司名", "翻译公司", listOf("园桥")), data.entries.last())
        assertEquals(LearnedTerm("教员", "焦元", 2, 1L), data.learned.single())
        assertEquals(SuggestedTerm("焦元", 2), data.suggest.single())
        assertTrue(call("/learn", JSONObject().put("heard", "教员").put("typed", "焦元").put("dismiss", true)).getBoolean("ok"))
        assertTrue(VoiceDictionary.parse(call("")).suggest.isEmpty())
        val pair = JSONObject().put("heard", "牛楠").put("typed", "柳楠")
        assertFalse(call("/learn", pair).getBoolean("suggest"))
        assertTrue(call("/learn", pair).getBoolean("suggest"))
        val added = VoiceDictionary.parse(call("/entry", VoiceTerm("柳楠", "人名").json()))
        assertTrue(added.suggest.isEmpty())
        val renamed = VoiceDictionary.parse(call("/entry", VoiceTerm("易迈", "公司名").json().put("old", "柳楠")))
        assertEquals(raw + "易迈 # 公司名", renamed.text)
        assertEquals(raw, VoiceDictionary.parse(call("/remove", JSONObject().put("word", "易迈"))).text)
        assertEquals(raw, call("").getString("text"))
    }

    @Test fun voiceAnswersReadOptionalFixes() {
        val json = JSONObject().put("text", "学校下周有义卖")
        assertEquals(VoiceTranscript("学校下周有义卖", emptyList()), VoiceTranscript.parse(json))
        json.put("text", "跟焦元开会").put("fixes", JSONArray().put(JSONObject().put("from", "教员").put("to", "焦元")).put(JSONObject()))
        assertEquals(VoiceTranscript("跟焦元开会", listOf(VoiceFix("教员", "焦元"))), VoiceTranscript.parse(json))
    }
}
