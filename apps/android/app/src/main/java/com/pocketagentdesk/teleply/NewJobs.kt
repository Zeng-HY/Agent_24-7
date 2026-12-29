package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject

/**
 * A first message sent (0.8, web new-chat-ui.js jobs, 10-16). The sheet is free again at once; the job is followed
 * here: on its own page while that is open (the message, a line under it), as a row above the list otherwise.
 * [pending] is the computer's latest word on it (chat/new and chat/new/state); [note] why it could not be asked now.
 * [makes]: the computer can make a folder for it.
 */
data class NewJob(
    val request: String, val app: String, val folder: String, val projectless: Boolean, val label: String, val text: String,
    val references: String = "[]", val images: String = "[]", val body: String, val pending: String,
    val created: Long = System.currentTimeMillis(), val note: String = "", val makes: Boolean = false,
) {
    /** The page shown for it until the conversation exists (web preview_id). */
    val preview get() = "new:$request"
    val state: String get() = pendingJson().string("state")
    val problem get() = state in setOf("failed", "unconfirmed")
    val createdId: String get() = pendingJson().string("id")
    val accepted get() = state == "accepted" && createdId.isNotBlank()
    fun pendingJson(): JSONObject = runCatching { JSONObject(pending) }.getOrDefault(JSONObject())
    fun json(): JSONObject = JSONObject().put("request", request).put("app", app).put("folder", folder).put("projectless", projectless).put("label", label)
        .put("text", text).put("references", JSONArray(references)).put("images", JSONArray(images)).put("body", JSONObject(body)).put("pending", pendingJson()).put("created", created).put("makes", makes)
    companion object {
        fun from(j: JSONObject) = NewJob(j.string("request"), j.string("app"), j.string("folder"), j.optBoolean("projectless"), j.string("label"), j.string("text"),
            (j.optJSONArray("references") ?: JSONArray()).toString(), (j.optJSONArray("images") ?: JSONArray()).toString(),
            (j.optJSONObject("body") ?: JSONObject()).toString(), (j.optJSONObject("pending") ?: JSONObject()).toString(), j.optLong("created"), makes = j.optBoolean("makes"))
    }
}

/** Where a job stands, in the web's words (stateText). */
fun newJobState(job: NewJob) = when (job.state) {
    "accepted" -> newLabel("新对话已就绪","Conversation ready")
    "failed" -> newLabel("没发出去","Not sent")
    "unconfirmed" -> newLabel("尚未确认发送","Delivery unconfirmed")
    "dispatching" -> newLabel("发送中…","Sending…")
    else -> newLabel("对话创建中…","Creating conversation…")
}
/** The second line of its row, and the one under the first message on its page: where it stands, or what is wrong. */
fun newJobInline(job: NewJob) = job.trouble()?.title ?: job.note.ifBlank { if (job.state == "accepted") "" else newJobState(job) }
/** The job sheet's line (web progressText): the step the computer is at, or what went wrong. */
fun newJobProgress(job: NewJob): String {
    val p = job.pendingJson()
    if (job.note.isNotBlank()) return job.note
    if (job.problem) return p.string("message").ifBlank { newJobState(job) }
    if (job.state == "accepted") return newLabel("首条消息已送达","First message delivered")
    val stage = p.optJSONObject("timing")?.optJSONObject("active")?.string("name").orEmpty()
    return when {
        stage in setOf("claude_record", "receipt", "send_ack", "late_receipt") -> newLabel("正在确认首条消息","Checking the first message")
        stage.startsWith("send_") || stage in setOf("claude_fill", "claude_images", "claude_verify", "claude_invoke") -> newLabel("正在发送首条消息","Sending the first message")
        stage.startsWith("desktop_") -> newLabel("正在连接电脑端","Connecting to the computer")
        else -> newLabel("正在创建对话","Creating conversation")
    }
}
/** A row above the list for a job not on screen (web dockText). */
fun newJobDock(job: NewJob, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin) = sourceName(job.app, catalog) + " · " + newJobState(job) + " · " + job.text.replace(Regex("\\s+"), " ").trim().take(60).ifBlank { newLabel("新对话","New conversation") }

/**
 * The jobs of one computer, kept on this phone until they are opened or removed (a day for one that went through).
 * Each is sent once; then the computer is asked where it stands, often while its page is open, until it is accepted or
 * failed. Nothing is ever sent again by itself: 继续发送 resends the same request, which the computer creates only once.
 */
class NewChatJobs(private val scope: CoroutineScope, private val store: ReaderStore) {
    private val mutable = MutableStateFlow<List<NewJob>>(emptyList())
    val jobs = mutable.asStateFlow()
    private var owner: ChatKey? = null
    private var api: ReadApi? = null
    private var fixture = false
    private var foreground = false
    private var loading: Job? = null
    private val timers = mutableMapOf<String, Job>()
    private val checking = mutableSetOf<String>()
    private val sending = mutableSetOf<String>()
    private val writes = Mutex()
    private val demo = mutableMapOf<ChatKey, String>()
    /** The job page on screen (its preview id): looked at every half second, and it becomes its conversation when ready. */
    var onScreen: String? = null
        // One that failed has its answer: the computer knows nothing of a message it did not take, and would only say so.
        set(value) { val was = field; field = value; if (value != was) jobs.value.find { it.preview == value && it.state != "failed" }?.let { check(it) } }
    /** An accepted job whose page is on screen: open its conversation (the page decides whether it can now). */
    var settle: (NewJob) -> Unit = {}
    internal var onSubmit: (ChatKey) -> ((NewJob) -> Unit)? = { null }
    private val receipts = mutableMapOf<String, (NewJob) -> Unit>()
    /** The wait between two looks; tests on the JVM look again at once (their main clock does not run by itself). */
    var pause: suspend (Long) -> Unit = { delay(it) }

    fun bind(scopeId: String, device: String?, service: ReadApi?, synthetic: Boolean) {
        val next = if (device == null || scopeId.isBlank()) null else ChatKey(scopeId, device, "@jobs", "all")
        api = service; fixture = synthetic
        if (next == owner) return
        timers.values.forEach { it.cancel() }; timers.clear(); loading?.cancel()
        receipts.clear()
        owner = next; mutable.value = emptyList()
        if (next == null) return
        loading = scope.launch {
            val raw = try { writes.withLock { if (synthetic) demo[next] else store.detail(next, "new_jobs") } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            val kept = runCatching { JSONArray(raw ?: "[]").let { a -> (0 until a.length()).map { NewJob.from(a.getJSONObject(it)) } } }.getOrDefault(emptyList())
            // A day on, a job that went through is in the list as its conversation (web).
            val now = System.currentTimeMillis()
            if (owner != next) return@launch
            mutable.value = kept.filter { !(it.accepted && now - it.created > 86_400_000L) } + mutable.value.filter { j -> kept.none { it.request == j.request } }
            if (foreground) mutable.value.filter { !settled(it) }.forEach { check(it) }
        }
    }
    /** Looked at while the app is in front only (web: not while the page is hidden). */
    fun foreground(on: Boolean) {
        if (on == foreground) return
        foreground = on
        if (!on) { timers.values.forEach { it.cancel() }; timers.clear() }
        else jobs.value.filter { !settled(it) }.forEach { check(it) }
    }
    private fun settled(job: NewJob) = job.state in setOf("accepted", "failed") || job.pendingJson().optBoolean("needs_settings_check")

    /** Sends a first message once and follows it (web send). */
    fun submit(job: NewJob) { if (current(job.request) == null) send(job) }

    private fun send(job: NewJob) {
        if (job.request in sending) return
        put(job)
        val service = api ?: return
        val k = owner ?: return
        onSubmit(k)?.let { receipts[job.request] = it }
        sending += job.request
        scope.launch {
            val pending = try { service.detail(k.device, "chat/new", body = JSONObject(job.body)) }
                catch (e: CancellationException) { throw e }
                catch (e: Exception) { JSONObject().put("state", if (e is ServiceFailure && e.notSubmitted) "failed" else "unconfirmed").put("message", e.message ?: newLabel("提交结果未确认，请核对","Submission unconfirmed. Check the result.")) }
            sending -= job.request
            if (owner != k) return@launch
            val now = current(job.request) ?: return@launch
            val next = now.receive(pending,fromState=false)
            put(next)
            if (next.state != "failed") check(next)
        }
    }
    /** A job 0.7 left in the sheet: followed, not sent. */
    fun adopt(job: NewJob) { if (current(job.request) == null) { put(job); if (!settled(job)) check(job) } }

    /** Asks the computer where the job stands (web check), then again in a moment while it is under way. */
    fun check(job: NewJob) {
        val service = api ?: return
        val k = owner ?: return
        val rid = job.request
        if (rid in checking || rid in sending || current(rid) == null) return
        timers.remove(rid)?.cancel()
        checking += rid
        scope.launch {
            var again = 500L
            try {
                val r = service.detail(k.device, "chat/new/state", mapOf("request_id" to rid, "app" to job.app))
                if (owner != k) return@launch
                val now = current(rid) ?: return@launch
                var next = now.receive(r,fromState=true)
                if (next.needsLiveSettings) {
                    try {
                        next = next.verifyLiveSettings(service.forSource(next.app).control(k.device,next.createdId))
                    } catch (e: CancellationException) { throw e }
                    catch (_: Exception) { /* Keep the unconfirmed receipt for manual checking. */ }
                    if (owner!=k || current(rid)!=now) return@launch
                }
                put(next)
                when (next.state) {
                    "accepted" -> { if (onScreen == next.preview) settle(next); return@launch }
                    "failed" -> return@launch
                    "unconfirmed" -> if (next.pendingJson().optBoolean("needs_settings_check")) return@launch else again = if (System.currentTimeMillis() - next.created < 120_000) 6000 else 30_000
                    else -> if (onScreen != next.preview) again = 1500
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) {
                if (owner!=k) return@launch
                current(rid)?.let { put(it.copy(note = newLabel("暂时无法核对，内容还在手机上；恢复连接后继续核对","Saved on this phone. Checking will resume after reconnecting."))) }
                again = 5000
            } finally { checking -= rid }
            val still = current(rid)
            if (still != null && !settled(still) && foreground) timers[rid] = scope.launch { pause(again); timers.remove(rid); current(rid)?.let { check(it) } }
        }
    }
    /**
     * The computer would not take it where it was to go: once more under the same number, which is still free, into a new
     * folder of that [name], or the default one (empty).
     */
    fun into(job: NewJob, name: String) {
        if (current(job.request) != job || !job.refused) return
        val body = JSONObject(job.body).put("folder", "")
        body.remove("new_folder")
        body.remove("projectless")
        if (name.isEmpty()) body.put("projectless", true) else body.put("new_folder", name)
        send(job.copy(folder = "", projectless = name.isEmpty(), label = name, body = body.toString()).underWay())
    }

    /** 再发一次: the same message, whether the computer had taken it or not. */
    fun again(job: NewJob) { if (!job.refused) retry(job) else if (current(job.request) == job) send(job.underWay()) }

    private fun NewJob.underWay() = copy(note = "",
        pending = JSONObject().put("state", "creating").put("message", newLabel("正在创建对话…","Creating conversation…")).toString())

    /** 继续发送 (web retry): the same request again; the computer creates it once whatever happened before. */
    fun retry(job: NewJob) {
        val service = api ?: return
        val k = owner ?: return
        val previous = job.pendingJson()
        if (current(job.request)!=job || !job.retryable || job.request in sending || job.request in checking) return
        timers.remove(job.request)?.cancel()
        receipts.remove(job.request)
        onSubmit(k)?.let { receipts[job.request] = it }
        sending += job.request
        previous.remove("settings")
        put(job.copy(pending = JSONObject(previous.toString()).put("state", "creating").put("message", newLabel("正在继续原请求…","Continuing the original request…")).toString(), note = ""))
        scope.launch {
            val pending = try {
                if (previous.optBoolean("can_submit")) service.detail(k.device, "chat/new", body = JSONObject(job.body))
                else service.detail(k.device, "chat/new/retry", body = JSONObject().put("request_id", job.request))
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { JSONObject(previous.toString()).put("state", "unconfirmed").put("can_submit", false).put("not_submitted", false).put("message", newLabel("继续发送的结果尚未确认，请核对结果：","Retry unconfirmed. Check the result. ") + (e.message ?: "")) }
            sending -= job.request
            if (owner != k) return@launch
            current(job.request)?.receive(pending,fromState=false)?.let {
                put(it)
                if (it.state!="failed") check(it)
            }
        }
    }
    /** 移除 / opened: the phone stops following it; nothing on the computer changes. */
    fun drop(job: NewJob) {
        receipts.remove(job.request)
        timers.remove(job.request)?.cancel()
        mutable.update { list -> list.filter { it.request != job.request } }
        save()
    }
    fun current(request: String) = jobs.value.find { it.request == request }

    private fun put(job: NewJob) {
        mutable.update { list -> if (list.any { it.request == job.request }) list.map { if (it.request == job.request) job else it } else list + job }
        save()
        if (job.accepted) receipts.remove(job.request)?.invoke(job)
        else if (job.state == "failed") receipts.remove(job.request)
    }
    private fun save() {
        val k = owner ?: return
        val value = JSONArray(jobs.value.map { it.json() }).toString()
        val synthetic = fixture
        scope.launch { try { writes.withLock { if (synthetic) demo[k] = value else store.detail(k, "new_jobs", value) } } catch (e: CancellationException) { throw e } catch (_: Exception) { } }
    }
}
