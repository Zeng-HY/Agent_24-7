package com.pocketagentdesk.teleply

import org.json.JSONObject

/** Kept with a send, never sent: when the computer took it, by the computer's own clock (ms). The phone's may be off by seconds. */
internal const val AcceptedAt = "_accepted_at"
/** What never reached the computer stands above the input, by its first words ([unsent]); what was taken back stands nowhere. */
private val NoBubble = setOf("未接收", MissingLabel, "已取消排队", RemovedLabel)
private val PictureCount = Regex("""\s*\[\d+ 张图片]\s*$""")

private fun notesOf(send: Submission): JSONObject = runCatching { JSONObject(send.body) }.getOrDefault(JSONObject())
private fun wordsOf(text: String): String = squeezed((picturedWords(text) ?: text).replace(PictureCount, ""))

/**
 * What was sent from this phone and the conversation's record does not show yet. It stays under the last message, with where it
 * stands below it, until the record has it; then the record's row takes its place, and there are never two (iPhone Outbox.swift,
 * the same rule). Until 12-23 a message left the page as soon as the computer had taken it, and came back a moment later, or
 * minutes later when the assistant was busy.
 *
 * Codex keeps the phone's number of the request with the message. The others keep none, and words that waited are sent again
 * under a number of the computer's own: there the words decide, and then where the record stood when the computer pressed Enter
 * (Claude), or when the computer took it. [olderUnread]: the page does not
 * begin at the beginning, so a message from before it is back there, not missing.
 */
internal fun outboxSends(sends: List<Submission>, messages: List<Message>, now: Long, olderUnread: Boolean = false): List<Submission> {
    val users = messages.filter { it.role == "user" }; val used = HashSet<String>(); val mine = sends.map { it.request }.toSet()
    return sends.filter { it.action == "send" && it.request.isNotBlank() && it.label !in NoBubble }.sortedBy { it.created }.filter { send ->
        val notes = notesOf(send); val taken = notes.optLong(AcceptedAt).takeIf { it > 0 } ?: send.created
        // 已送达 is the computer's word that the record has it: a minute later the record is the truth, on this page or before it.
        if (send.label == "已送达" && now - taken >= 60_000) return@filter false
        val found = users.firstOrNull { it.id !in used && it.request == send.request } ?: users.firstOrNull { it.id !in used && it.request !in mine && isSend(it, send, notes) }
        if (found != null) { used += found.id; return@filter false }
        if (olderUnread && send.label != "已排队" && beginsAfter(messages, send, notes, taken)) return@filter false
        // Ten minutes, and something said later is in the record: given up here; 待核对发送记录 still has it.
        now - taken < 600_000 || users.none { (writtenAt(it) ?: 0.0) > taken / 1000.0 + 1 }
    }
}
/** The same words, and written after they were sent: by the record's own order (Claude), else by the computer's clock, else within two minutes of the phone's. */
private fun isSend(message: Message, send: Submission, notes: JSONObject): Boolean {
    val words = wordsOf(message.text)
    if (words.isEmpty() || words != wordsOf(notes.string(ClaudeCheckText).ifBlank { send.text })) return false
    val offset = notes.optLong(ClaudeOffset)
    if (send.app == "claude" && offset > 0 && message.order != null) return message.order > offset
    val written = writtenAt(message) ?: return false; val taken = notes.optLong(AcceptedAt)
    return written >= if (taken > 0) taken / 1000.0 - 5 else send.created / 1000.0 - 120
}
private fun beginsAfter(messages: List<Message>, send: Submission, notes: JSONObject, taken: Long): Boolean {
    val offset = notes.optLong(ClaudeOffset); val order = messages.firstOrNull()?.order
    if (send.app == "claude" && offset > 0 && order != null) return order > offset
    val first = messages.firstNotNullOfOrNull(::writtenAt) ?: return false
    return first > taken / 1000.0 + if (notes.optLong(AcceptedAt) > 0) 1 else 120
}

/** Words the computer keeps for later stand above the input already: not a second time as a bubble. */
internal fun besideQueue(sends: List<Submission>, rec: DeskRecord?, old: List<Queued>): List<Submission> {
    if (rec != null) { val kept = rec.queue.map { it.rid }.toSet(); return sends.filter { it.request !in kept } }
    val kept = old.map { squeezed(it.text) }.toSet()
    return sends.filter { it.label != "已排队" || squeezed(it.text) !in kept }
}

/**
 * What did not reach the computer and was not said again since; the newest first. One from more than an hour ago is named only
 * while nothing was said after it: who went on with something else has done without it.
 */
internal fun unsent(sends: List<Submission>, now: Long): List<Submission> = sends.filter { lost ->
    if (lost.action != "send" || lost.label != "未接收" && lost.label != MissingLabel) return@filter false
    val since = sends.filter { it.action == "send" && it.created > lost.created }
    since.isEmpty() || now - lost.created < 3_600_000 && since.none { it.text.trim() == lost.text.trim() }
}.sortedByDescending { it.created }

/** 「上一条「帮我把周报的第三段…」没发出去：…」: which one it was, by its first words. */
internal fun unsentWords(send: Submission): String {
    val words = DeskWords.oneLine(send.text); val start = words.codePoints().limit(12).toArray().let { String(it, 0, it.size) }
    val why = if (send.label == MissingLabel) MissingLabel else notesOf(send).string(SendErrorKey)
    return "上一条" + (if (words.isEmpty()) "" else "「$start${if (start.length < words.length) "…" else ""}」") + "没发出去" + if (why.isBlank()) "" else "：$why"
}

/** Where a message stands, said under its bubble and nowhere else. */
internal fun sendWords(label: String, assistant: String, seconds: Long): String = when (label) {
    "提交中" -> if (seconds < 2) "正在交给 $assistant…" else "正在交给 $assistant… $seconds 秒"
    "已接收" -> "电脑收到了"
    "已排队" -> "这一轮做完再给它"
    "送达状态待确认" -> "还不知道电脑收到没有"
    else -> label
}
