package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class VoiceEditsTest {
    @Test fun sheetDictationTidiesAndUndoesOnlyItsOwnWords() {
        var draft = "前缀旧字后缀"
        val target = VoiceDraftTarget({ draft }, { draft = it })
        val placed = target.insert("听写", 2, 4)
        assertEquals("前缀听写后缀", draft)
        draft += "手写"
        val tidied = requireNotNull(target.replace(placed, "整理稿"))
        assertEquals("前缀整理稿后缀手写", draft)
        target.replace(tidied, tidied.raw)
        assertEquals("前缀听写后缀手写", draft)
        draft = "前缀用户修改"
        assertNull(target.replace(placed, "过期的整理稿"))
        assertEquals("前缀用户修改", draft)
    }

    @Test fun oneWordAndTwoSeparatedWords() {
        assertEquals(listOf(VoiceCorrection("教员", "焦元")), voiceCorrections("明天跟教员开会", "明天跟焦元开会"))
        assertEquals(listOf(VoiceCorrection("义卖", "易迈"), VoiceCorrection("教员", "焦元")),
            voiceCorrections("明天跟义卖的教员开会", "明天跟易迈的焦元开会"))
    }

    @Test fun rewritesDeletionAndPunctuationTeachNothing() {
        for (typed in listOf("", "改天再看", "后天在操场吃饭", "明天，跟教员 开会。", "明天跟教员开会")) {
            assertTrue(voiceCorrections("明天跟教员开会", typed).isEmpty())
        }
        assertTrue(voiceCorrections("学校下周有义卖", "学校，下周有义卖！").isEmpty())
    }

    @Test fun lengthsAndPerMessageCountAreBounded() {
        val original = "开场" + "甲".repeat(13) + "结束".repeat(15)
        assertTrue(voiceCorrections(original, original.replace('甲', '乙')).isEmpty())
        val draft = "下周去焦元那里".repeat(4)
        val spans = (0..3).map { VoiceSpan(it * 7, it * 7 + 7, "下周去教" + "甲乙丙丁"[it] + "那里") }
        assertEquals(3, correctionsForSend(spans, draft).size)
        val han = "𠮷".repeat(12)
        val tail = "商量下周的安排"
        assertEquals(listOf(VoiceCorrection(han, "焦元")), voiceCorrections(han + tail, "焦元" + tail))
    }

    @Test fun outsideEditsStayOutsideAndRemovedPlacementIsForgotten() {
        val placed = placeDictation("前文后文", "明天跟教员开会", 2)
        var draft = placed.draft
        var spans = listOf(VoiceSpan(placed.at, placed.at + placed.text.length, placed.text))
        fun edit(text: String) { spans = updateVoiceSpans(spans, draft, text); draft = text }
        edit("新" + draft)
        edit(draft + "手打")
        edit(draft.replace("教员", "焦元"))
        assertEquals(listOf(VoiceCorrection("教员", "焦元")), correctionsForSend(spans, draft))
        edit(draft.replace("明天跟焦元开会", ""))
        edit(draft + "另一段手打")
        assertTrue(spans.isEmpty())
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun sendingLearnsOnlyUserCorrectionsOnceEvenWhenTheLearnRequestFails() = runTest {
        val posted = CompletableDeferred<JSONObject>()
        var attempts = 0
        val key = ChatKey("demo", "a".repeat(32), "example")
        val api = object : TestApi() {
            override suspend fun control(device: String, chat: String, fresh: Boolean) = Control(available = true)
            override suspend fun command(device: String, route: String, body: JSONObject) =
                JSONObject().put("request_id", body.getString("request_id")).put("delivery_state", "accepted")
            override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
                assertEquals(key.device, device)
                assertEquals("voice/terms/learn", route)
                attempts++
                posted.complete(requireNotNull(body))
                throw java.io.IOException("演示电脑离线")
            }
        }
        val controller = ChatController(backgroundScope, TestStore())
        controller.bind(key, api, true, true) {}
        runCurrent()
        controller.edit("前文后文")
        val placement = controller.insertVoice(key, "那个明天找教员开会", 2)!!
        controller.swapVoice(key, placement, "明天找教员开会")
        controller.edit(controller.state.value.draft.replace("前文", "手动输入"))
        controller.edit(controller.state.value.draft.replace("教员", "焦元"))
        controller.appendVoice(key, "手机识别示例")
        controller.send()
        val payload = posted.await()
        runCurrent()
        assertEquals(setOf("heard", "typed"), payload.keys().asSequence().toSet())
        assertEquals("教员", payload.getString("heard"))
        assertEquals("焦元", payload.getString("typed"))
        assertEquals(1, attempts)
        assertNull(controller.state.value.error)
        assertEquals("", controller.state.value.draft)
    }

    @Test fun backspaceAndTypeAtEndOfDictation() {
        val original = "明天要找教员"
        val span = VoiceSpan(0, original.length, original)
        val cut = original.dropLast(2)
        val afterCut = updateVoiceSpans(listOf(span), original, cut)
        val final = cut + "焦元"
        assertEquals(listOf(VoiceCorrection("教员", "焦元")),
            correctionsForSend(updateVoiceSpans(afterCut, cut, final), final))
    }
}
