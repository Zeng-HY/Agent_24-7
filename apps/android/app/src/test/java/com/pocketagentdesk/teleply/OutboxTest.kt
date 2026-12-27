package com.pocketagentdesk.teleply

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/**
 * What was sent stays on the page until the conversation's record has it, and is never there twice (the old complaint: 「发出去的话
 * 不见了」). The same cases as on the iPhone (OutboxTests.swift), with the same numbers.
 */
class OutboxTest {
    private val now = 1_800_000_000_000L  // 2027-01-15T08:00:00Z

    private fun send(text: String = "新指令", label: String = "已接收", created: Long = now - 30_000, request: String = "req-1", app: String = "codex", notes: JSONObject = JSONObject()) =
        Submission(request, "s", "d", app = app, chat = "c", text = text, action = "send", turn = "t", body = notes.toString(), label = label, created = created)
    private fun message(role: String, text: String, at: String, request: String = "", id: String = "m1", order: Double? = null) =
        Message(id, role, text, order = order, details = JSONObject().put("time", at).toString(), request = request)
    private fun user(text: String, at: String, request: String = "", id: String = "m1", order: Double? = null) = message("user", text, at, request, id, order)
    private fun note(key: String, value: Any) = JSONObject().put(key, value)
    private fun left(sends: List<Submission>, vararg messages: Message, older: Boolean = false) = outboxSends(sends, messages.toList(), now, older).map { it.request }

    @Test fun whatTheComputerTookStaysUntilTheRecordHasIt() {
        for (label in listOf("提交中", "已接收", "已排队", "已送达", "送达状态待确认")) {
            assertEquals(label, listOf("req-1"), left(listOf(send(label = label))))
            assertEquals(label, listOf("req-1"), left(listOf(send(label = label)), user("别的", "2027-01-15T08:00:00Z")))
        }
        assertTrue("never both", left(listOf(send()), user("新指令", "2027-01-15T07:59:50Z", "req-1")).isEmpty())
    }
    @Test fun whatNeverGotThereHasNoBubble() {
        for (label in listOf("未接收", MissingLabel, "已取消排队", RemovedLabel)) assertTrue(label, left(listOf(send(label = label))).isEmpty())
        assertTrue("only what was said", outboxSends(listOf(send().copy(action = "command"), send().copy(action = "stop")), emptyList(), now).isEmpty())
    }
    @Test fun withoutANumberTheWordsAndTheTimeDecide() {
        val record = send("整理发布说明", created = now)
        assertTrue(left(listOf(record), user("整理发布说明", "2027-01-15T08:00:00Z")).isEmpty())
        assertEquals(listOf("req-1"), left(listOf(record), user("整理发布说明", "2027-01-15T07:50:00Z")))
        assertTrue("DeepSeek writes six digits after the second", left(listOf(send("Hello", created = 1_793_325_106_000)), user("Hello", "2026-10-30T01:51:46.667000+00:00")).isEmpty())
    }
    @Test fun marksOfPicturesDoNotMakeASecondCopy() {
        val record = send("看一下这个", created = now)
        for (words in listOf("[图片] 看一下这个", "看一下这个\n[1 张图片]", "看一下这个\n[2 张图片]")) assertTrue(words, left(listOf(record), user(words, "2027-01-15T08:00:00Z")).isEmpty())
    }
    @Test fun theComputersClockCountsNotThePhones() {
        // The phone's clock was 13 s fast; the picture came into the record 3 s after Enter.
        val fast = send("看一下这个", created = now + 13_000, app = "claude", notes = note(AcceptedAt, now))
        assertTrue(left(listOf(fast), user("[图片] 看一下这个", "2027-01-15T08:00:03Z")).isEmpty())
        val old = send("旧的", created = now - 660_000 + 13_000, app = "claude", notes = note(AcceptedAt, now - 660_000))
        assertTrue("given up by the same clock", left(listOf(old), user("下一件事", "2027-01-15T07:49:02Z")).isEmpty())
        val older = send("旧电脑", created = now)
        assertTrue("an older computer says neither: two minutes", left(listOf(older), user("旧电脑", "2027-01-15T07:58:30Z")).isEmpty())
        assertEquals(listOf("req-1"), left(listOf(older), user("旧电脑", "2027-01-15T07:57:00Z")))
    }
    @Test fun claudeGoesByThePlaceInItsRecord() {
        val record = send("整理", created = now, app = "claude", notes = note(ClaudeOffset, 1000))
        assertTrue("written after Enter, whatever its time says", left(listOf(record), user("整理", "2027-01-15T07:00:00Z", order = 2000.0)).isEmpty())
        assertEquals("the same words, said before", listOf("req-1"), left(listOf(record), user("整理", "2027-01-15T08:00:00Z", order = 500.0)))
        val quoted = send("看一下", app = "claude", notes = note(ClaudeCheckText, "看一下\n\n> 引用的一段"))
        assertTrue("the words the computer wrote there", left(listOf(quoted), user("看一下\n\n> 引用的一段", "2027-01-15T07:59:50Z")).isEmpty())
    }
    @Test fun theSameWordsSentTwiceEachTakeTheirOwnRow() {
        val first = send("好", created = now - 60_000, request = "req-1", app = "claude", notes = note(ClaudeOffset, 1000))
        val second = send("好", created = now - 30_000, request = "req-2", app = "claude", notes = note(ClaudeOffset, 2000))
        val one = user("好", "2027-01-15T07:59:30Z", id = "m1", order = 1500.0); val two = user("好", "2027-01-15T07:59:50Z", id = "m2", order = 2500.0)
        assertTrue(left(listOf(second, first), one, two).isEmpty())
        assertEquals(listOf("req-2"), left(listOf(second, first), one))
        // Codex names them: the row of the first is not taken for the second.
        val a = send("继续", created = now - 60_000, request = "a"); val b = send("继续", created = now - 1_000, request = "b")
        assertEquals(listOf("b"), left(listOf(b, a), user("继续", "2027-01-15T07:59:59Z", "a")))
    }
    @Test fun wordsTheComputerSentAgainItselfAreFoundByWhatTheySay() {
        // They waited for the end of the turn; the computer then says them under a number of its own.
        assertTrue(left(listOf(send("顺便把备份留着")), user("顺便把备份留着", "2027-01-15T07:59:50Z", "the computer's own number")).isEmpty())
    }
    @Test fun givenUpOnlyWhenSomethingLaterIsInTheRecord() {
        val old = send(created = now - 660_000)
        assertTrue(left(listOf(old), user("下一件事", "2027-01-15T08:05:00Z")).isEmpty())
        assertEquals(listOf("req-1"), left(listOf(old)))
        assertTrue("delivered, and the record had a minute to show it", left(listOf(send(label = "已送达", created = now - 61_000))).isEmpty())
        assertEquals("only taken: the record may not have it yet", listOf("req-1"), left(listOf(send(created = now - 61_000))))
    }
    @Test fun aPageThatBeginsAfterItHasLeftItBehind() {
        val record = send("跑完了吗", app = "claude", notes = note(ClaudeOffset, 1000), created = now - 86_400_000)
        val newest = message("assistant", "还在做", "2027-01-15T08:00:00Z", id = "a1", order = 5000.0)
        assertTrue(left(listOf(record), newest, older = true).isEmpty())
        assertEquals("the page begins before it: its row is still to come", listOf("req-1"), left(listOf(record), newest.copy(order = 500.0), older = true))
        assertEquals("one that waits is not in the record at all", listOf("req-1"), left(listOf(record.copy(label = "已排队")), newest, older = true))
        val other = send("整理", created = now - 3_600_000 + 13_000, notes = note(AcceptedAt, now - 3_600_000))
        assertTrue(left(listOf(other), message("assistant", "还在做", "2027-01-15T07:00:30Z", id = "a1"), older = true).isEmpty())
        assertEquals(listOf("req-1"), left(listOf(other), message("assistant", "还在做", "2027-01-15T06:59:30Z", id = "a1"), older = true))
    }
    @Test fun wordsThatWaitAboveTheInputAreNotABubbleToo() {
        val waits = send("都做完以后写一段说明", request = "r9", label = "已排队")
        val rec = DeskRecord("codex:c", "codex", "c", queue = listOf(DeskQueued("k", "r9", "都做完以后写一段说明", "after")))
        assertTrue(besideQueue(listOf(waits), rec, emptyList()).isEmpty())
        assertEquals("read by now: a bubble until the record shows it", listOf(waits), besideQueue(listOf(waits), rec.copy(queue = emptyList()), emptyList()))
        assertTrue("an older computer: by its words", besideQueue(listOf(waits), null, listOf(Queued("k", "都做完以后写一段说明", "queued"))).isEmpty())
        assertEquals(listOf(waits), besideQueue(listOf(waits), null, emptyList()))
    }
    @Test fun aFailedOneIsNamedByItsFirstWordsAndGoesWhenItIsSaidAgain() {
        val lost = send("帮我把周报的第三段改短一点，再加一句下周的安排", label = "未接收", request = "x", created = now - 60_000, notes = note(SendErrorKey, "电脑上的 Claude 没打开"))
        assertEquals("上一条「帮我把周报的第三段改短一…」没发出去：电脑上的 Claude 没打开", unsentWords(lost))
        assertEquals("上一条「好的」没发出去：电脑没收到", unsentWords(send("好的", label = MissingLabel)))
        assertEquals("pictures without words", "上一条没发出去", unsentWords(send("", label = "未接收")))
        assertEquals("a face is one sign, not two halves", "上一条「一二三四五六七八九十一😀…」没发出去", unsentWords(send("一二三四五六七八九十一😀后面还有", label = "未接收")))
        val another = send("别的事", request = "y", created = now - 1_000)
        assertEquals("still there after something else was said", listOf("x"), unsent(listOf(another, lost), now).map { it.request })
        assertTrue("said again since", unsent(listOf(another.copy(text = " " + lost.text + "\n"), lost), now).isEmpty())
        assertEquals("the newest first", listOf("z", "x"), unsent(listOf(send("第三条", label = MissingLabel, request = "z", created = now), another, lost), now).map { it.request })
        assertTrue(unsent(listOf(send(label = "送达状态待确认"), send(label = "已接收"), lost.copy(action = "command")), now).isEmpty())
        // Weeks of it are kept on the phone: only the last thing said is still worth a word after an hour.
        val old = lost.copy(created = now - 90 * 60_000)
        assertEquals("the last thing said, and it is lost", listOf("x"), unsent(listOf(old), now).map { it.request })
        assertTrue("since then he went on with something else", unsent(listOf(another, old), now).isEmpty())
        assertTrue("even if that was taken back", unsent(listOf(another.copy(label = RemovedLabel), old), now).isEmpty())
    }
    @Test fun whereAMessageStandsInPlainWords() {
        assertEquals("正在交给 Codex…", sendWords("提交中", "Codex", 1)); assertEquals("正在交给 Codex… 7 秒", sendWords("提交中", "Codex", 7))
        assertEquals("电脑收到了", sendWords("已接收", "Codex", 0)); assertEquals("这一轮做完再给它", sendWords("已排队", "Codex", 0))
        assertEquals("还不知道电脑收到没有", sendWords("送达状态待确认", "Codex", 0)); assertEquals("已送达", sendWords("已送达", "Codex", 0))
    }
}
