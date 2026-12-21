package com.pocketagentdesk.teleply

import org.json.JSONObject

data class ChatKey(val scope: String, val device: String, val chat: String, val app:String="codex")
data class Control(val available: Boolean = false, val running: Boolean = false, val turn: String = "", val queueAvailable: Boolean = false, val queued: List<Queued> = emptyList(), val turns: Map<String,String> = emptyMap(), val questions: Boolean = false, val raw:String="{}")
data class Queued(val id: String, val text: String, val status: String)
fun mergeControl(previous:Control,incoming:Control):Control {
    val terminal=setOf("completed","interrupted","failed")
    val turns=incoming.turns.mapValues { (id,status) -> previous.turns[id]?.takeIf { it in terminal } ?: status }
    val staleRunning=incoming.running && previous.turns[incoming.turn] in terminal
    return incoming.copy(running=incoming.running && !staleRunning,turn=if(staleRunning) "" else incoming.turn,turns=turns)
}
fun parseControl(j: JSONObject) = Control(j.optBoolean("available"), j.optBoolean("running"), j.string("active_turn_id").ifBlank { j.string("turn_id") }, j.optBoolean("queue_available"), j.rows("queued") { Queued(it.string("id"),it.string("text"),it.string("status")) }, j.rows("recent_turns") { it.getString("id") to it.string("status") }.toMap(), j.rows("questions") { it }.isNotEmpty() || j.optJSONObject("prompt")!=null || j.rows("interactions") { it }.isNotEmpty(),j.toString())
data class LiveFrame(val seq: Long, val snapshot: Boolean, val messages: List<Message>, val control: Control?)

/** The transcript can arrive before the native interaction. It can trigger a read, never a submission. */
internal fun antigravityQuestionSignal(app: String, message: Message?): Boolean {
    if (app != "antigravity" || message == null || message.status == "failed") return false
    return when (message.role) {
        "assistant" -> message.kind == "question"
        "tool" -> message.text.trim().lowercase() in setOf("ask_question", "ask question")
        else -> false
    }
}

internal fun retryQuestionRead(s: ReaderState, control: Control): Boolean =
    control.running && s.anchor == null && !s.newer &&
        antigravityQuestionSignal(s.app, s.messages.lastOrNull())

class StreamReducer(private val chat: String,private val app:String="codex",private val hasLiveControl:Boolean=false) {
    private var seq = 0L
    fun accept(j: JSONObject): LiveFrame? {
        require(j.optInt("protocol") == 1 && j.string("app") == app && j.string("id") == chat) { "实时协议或会话身份不匹配" }
        val n=j.getLong("seq")
        if(n<=seq) return null
        val snapshot=j.string("type")=="snapshot"
        require(if(seq==0L) snapshot && n==1L else !snapshot && j.string("type")=="update" && n==seq+1) { "实时序号不连续" }
        val page=if(snapshot) j.getJSONObject("chat") else j
        if(snapshot) require(page.string("id")==chat && page.string("app")==app)
        val control=when {
            j.optJSONObject("control")!=null -> parseControl(j.getJSONObject("control"))
            hasLiveControl && j.has("control") -> Control()
            else -> null
        }
        val frame=LiveFrame(n,snapshot,page.rows("messages",::parseMessage),control)
        seq=n
        return frame
    }
}
fun mergeLive(old: List<Message>, incoming: List<Message>): List<Message> {
    val aliases=incoming.flatMap { it.aliases }.toSet()
    val merged=mergeMessages(old.filter { it.id !in aliases },incoming,false)
    return if(merged.all { it.order!=null }) merged.sortedBy { it.order } else merged
}
/**
 * What a receipt says a send's state is (11-26): a computer that knows its delivery record has no such request says
 * so with `missing` (design §8.1), and that is the new 电脑没收到, not a state still to be settled.
 */
fun receiptLabel(state: String, result: JSONObject, action: String, missing: Boolean = false): String = when {
    state=="unknown" && missing && action=="send" -> "电脑没收到"
    state=="cancelled" -> "已取消排队"
    state=="rejected" -> "未接收"
    state=="queued" -> "已排队"
    state=="accepted" && action=="stop" -> "停止请求已接收，等待轮次确认"
    state=="accepted" && result.optJSONObject("evidence")?.string("source")=="conversation_record" -> "已送达"
    state=="accepted" -> "已接收"
    else -> "送达状态待确认"
}

/** The one line a finished 核对 leaves for a few seconds (design 3.1 item 5), from the receipt itself, not its label. */
fun checkResultText(state: String, missing: Boolean, label: String): String = when {
    state=="unknown" && missing -> "已核对：电脑没收到"
    state=="unknown" -> "已核对：电脑查不到这条的记录"
    state=="dispatching" -> "已核对：电脑收到了，还在处理"
    else -> "已核对：$label"
}

/** Claude has no delivery receipt: what its own record shows is the result (design 3.1 item 5). */
fun claudeCheckResultText(delivered: Boolean, queued: Boolean): String = when {
    delivered -> "已核对：已送达"
    queued -> "已核对：已排队"
    else -> "已核对：Claude 的记录里还没看到这条"
}

/** A send the computer's receipt says it never got, whose original request and content can be sent again. */
const val MissingLabel = "电脑没收到"
