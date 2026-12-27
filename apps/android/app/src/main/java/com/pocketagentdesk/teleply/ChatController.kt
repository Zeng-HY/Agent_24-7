package com.pocketagentdesk.teleply

import java.util.UUID
import kotlin.time.TimeSource
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

/** 11-27 S3: the last request's numbers, kept so the next send can carry them in `client_prev` (design §6.2). */
data class SendTiming(val requestId:String, val roundtripMs:Long, val serverMs:Long?)
/** A send whose body asks for a steer (4.2: the waiting line is for these only). */
internal fun isSteerSend(record:Submission):Boolean = record.action=="send" &&
    runCatching { JSONObject(record.body).string("intent") }.getOrDefault("")=="steer"
/** The newest steer the computer has taken and not yet delivered; its waiting line shows above the input card. */
internal fun waitingSteer(submissions:List<Submission>, running:Boolean):Submission? =
    if (!running) null else submissions.filter { it.label=="已接收" && isSteerSend(it) }.maxByOrNull { it.created }
/** 11-27 S2: the kill button needs a running command it may end, and a computer whose table says kill_command. */
internal fun canKillCommand(raw:JSONObject):Boolean {
    val command=raw.optJSONObject("command") ?: return false
    if(!command.optBoolean("running") || !command.optBoolean("can_kill")) return false
    return raw.optJSONObject("capabilities_now")?.optBoolean("kill_command")==true
}

/** [focus] counts requests for the input to take the keyboard (继续修改 a Codex plan); [hint] then shows in the empty box.
 * [sent] counts sends from this page, so the page follows the bottom again (11-16). */
data class ComposerState(val key:ChatKey?=null,val draft:String="",val ready:Boolean=false,val submitting:Boolean=false,val control:Control=Control(),val connection:String="实时连接未启动",val submissions:List<Submission> = emptyList(),val error:String?=null,val revision:Int=0,val draftReset:Int=0,val focus:Int=0,val hint:String="",val sent:Int=0,
    /** 核对 in progress for this request; then its one-line result [checkNote] for a few seconds ([checked]). */
    val checking:String="",val checked:String="",val checkNote:String="",
    /** 11-27 S5/S2: when each steer was accepted (S5's seconds start here), and the kill-command's one line. */
    val steerSince:Map<String,Long> = emptyMap(),val killNote:String="",val killFailed:Boolean=false,val killBusy:Boolean=false,
    /** Wave102: feedback line for standalone commands (/compact, /goal ...) and Codex native_notice. */
    val commandNotice:String="",val commandNoticeFailed:Boolean=false,val commandNoticeId:String="")

/**
 * Kept in a send's local copy (its body), never sent: where Claude's record stood when the computer pressed Enter and
 * the words to look for there (web chat/check), and, for a send the computer turned away, what was in Claude's box and why.
 */
internal const val ClaudeOffset="_claude_offset"
internal const val ClaudeCheckText="_claude_check_text"
internal const val DesktopDraftKey="_desktop_draft"
internal const val SendErrorKey="_send_error"
/** 11-26: the computer answered `unknown` without `missing`; kept so the bar can add its one line of explanation. */
internal const val ReceiptUnknownKey="_receipt_unknown"
internal const val SendCodeKey="_send_code"
internal const val ImageModelsKey="_image_models"
private val LocalKeys=listOf(AcceptedAt,ClaudeOffset,ClaudeCheckText,DesktopDraftKey,SendErrorKey,ReceiptUnknownKey,SendCodeKey,ImageModelsKey)
/** Labels of sends still to be settled, and of a send taken off the list by the user. */
private val Unsettled=listOf("提交中","送达状态待确认","已接收","已排队",MissingLabel)
const val RemovedLabel="已移除"
/** How often the old state is read while the computer pushes its own record of the conversation (遥应二代). */
private const val DeskPollMs=10_000L
/** The computer keeps these words itself and shows them where they wait: nothing to give back to the input (遥应二代). */
internal val KeptThere=setOf("stopped_unread","native_unconfirmed")

class ChatController(private val scope:CoroutineScope,private val persistent:ReaderStore) {
    /** Active computer's assistant catalog (plan §6.1), wired from ReaderViewModel. */
    var catalog:()->AgentCatalogSnapshot = { AgentCatalogSnapshot.Builtin }
    var extras:()->JSONObject = { JSONObject() }
    /** The settings bound to the next message (Codex), without attachments: what a plan is carried out with. */
    var boundSettings:()->JSONObject = { JSONObject() }
    var sentExtras:(ChatKey,JSONObject)->Unit = { _,_ -> }
    var restoreExtras:(ChatKey,JSONObject)->Unit = { _,_ -> }
    /** True while a tap waits on the computer: no state poll then (web claude-ui.js: a read holds Claude ~1.4 s). */
    var pollPaused:()->Boolean = { false }
    /** The conversation's state was read from the computer (entering, a poll, after a send, an action's reply). */
    var seen:(ChatKey)->Unit = {}
    /** Capture the list before waiting for the receipt. Leaving the chat alone does not invalidate it. */
    internal var onSend: (ChatKey) -> (() -> Unit)? = { null }
    /** 遥应二代: the computer's own record of this conversation; null when it has none, or is an older one. */
    var deskRecord:(ChatKey)->DeskRecord? = { null }
    /** Waits until a model or permission just chosen has arrived, so that it counts for the message going out now. */
    var settled:suspend (ChatKey)->Unit = {}
    /** Called when Codex finishes compacting (compacting true -> false), so page runtime metadata can refresh. */
    var onCompactionEnded:(ChatKey)->Unit = {}
    private fun isClaudeLayout(app:String)=catalog().cardLayout(app)=="claude.v1"
    private fun isCodexLayout(app:String)=catalog().cardLayout(app)=="codex.v1"
    private val mutable=MutableStateFlow(ComposerState())
    val state=mutable.asStateFlow()
    private var key:ChatKey?=null
    private var api:ReadApi?=null
    private var foreground=false
    private var job:Job?=null
    private var queuedWithoutEvidence=mutableSetOf<String>()
    private var token=0
    private val writes=Mutex()
    private val memory=mutableMapOf<ChatKey,String>()
    private val voiceSpans = mutableMapOf<ChatKey, List<VoiceSpan>>()
    private val demo=mutableMapOf<String,Submission>()
    private var fixture=false
    private val inFlight=mutableSetOf<ChatKey>()
    private val draftVersions=mutableMapOf<ChatKey,Long>()
    private val confirming=mutableSetOf<String>()
    /** 11-27 S3: the last timed request per conversation. */
    private val timings=mutableMapOf<ChatKey,SendTiming>()
    /** Wave102: deduplicate native_notice_id and track compaction transitions per conversation. */
    private val seenNativeNotices=mutableMapOf<ChatKey,String>()
    private val wasCompacting=mutableMapOf<ChatKey,Boolean>()
    private fun update(k:ChatKey,f:(ComposerState)->ComposerState) { if(key==k) mutable.update(f) }
    private fun applyControl(k:ChatKey,incoming:Control,connection:String?=null,revisionDelta:Int=0) {
        if(key!=k) return
        val merged=mergeControl(state.value.control,incoming)
        val raw=runCatching { JSONObject(merged.raw) }.getOrDefault(JSONObject())
        val nowCompacting=isCompacting(raw)
        val previouslyCompacting=wasCompacting[k]==true
        wasCompacting[k]=nowCompacting
        val notice=raw.string("native_notice").trim()
        val noticeId=raw.string("native_notice_id").trim().ifBlank { notice }
        val failed=raw.optBoolean("native_failed",false)
        val freshNotice=notice.isNotBlank() && seenNativeNotices[k]!=noticeId
        if(freshNotice) seenNativeNotices[k]=noticeId
        update(k) { cur ->
            val nextControl=mergeControl(cur.control,incoming)
            cur.copy(
                control=nextControl,
                connection=connection ?: cur.connection,
                revision=cur.revision+revisionDelta,
                commandNotice=if(freshNotice) notice else cur.commandNotice,
                commandNoticeFailed=if(freshNotice) failed else cur.commandNoticeFailed,
                commandNoticeId=if(freshNotice) noticeId else cur.commandNoticeId,
            )
        }
        if(previouslyCompacting && !nowCompacting) onCompactionEnded(k)
    }
    fun showCommandNotice(text:String,failed:Boolean=false) {
        val k=key ?: return
        update(k) { it.copy(error=null,commandNotice=text,commandNoticeFailed=failed,commandNoticeId=UUID.randomUUID().toString()) }
    }
    fun clearCommandNotice() {
        val k=key ?: return
        update(k) { it.copy(commandNotice="",commandNoticeFailed=false) }
    }
    fun bind(next:ChatKey?,service:ReadApi?,active:Boolean,synthetic:Boolean,onFrame:(LiveFrame)->Unit) {
        if(key==next && api===service && foreground==active && fixture==synthetic) return
        job?.cancel(); val t=++token
        val changed=key!=next || api!==service
        if(changed) queuedWithoutEvidence=mutableSetOf()
        key=next;api=service;foreground=active;fixture=synthetic
        if(changed) mutable.value=ComposerState(key=next,draft=memory[next].orEmpty(),submitting=next in inFlight)
        if(next==null || service==null) return
        job=scope.launch {
            try {
                if(changed || !state.value.ready) {
                    val draft=if(synthetic) memory[next].orEmpty() else writes.withLock { persistent.draft(next) }
                    // The demo's 11-26 story: a send the computer never got, seeded once per demo conversation.
                    if(synthetic) FixtureSendStory.seed(demo,next)
                    // 11-27: the steer that waits for Codex's running command, so the waiting line and kill button show.
                    if(synthetic) FixtureSteerStory.seed(demo,next)
                    val records=if(synthetic) demo.values.filter { it.scope==next.scope && it.device==next.device && it.chat==next.chat && it.app==next.app } else persistent.submissions(next)
                    if(t!=token) return@launch
                    if (memory[next] != draft) voiceSpans.remove(next)
                    memory[next]=draft
                    update(next) { it.copy(draft=draft,draftReset=it.draftReset+1,ready=true,submissions=records.map { r -> if(r.label=="提交中") r.copy(label="送达状态待确认") else r }) }
                }
                if(!active) { update(next) { it.copy(connection="已暂停实时连接",control=it.control.copy(available=false)) };return@launch }
                var retry=1000L
                while(isActive && t==token) {
                    try {
                        update(next) { it.copy(connection="正在核对实时状态",control=it.control.copy(available=false)) }
                        val control=service.control(next.device,next.chat)
                        if(t!=token) return@launch
                        applyControl(next,control)
                        seen(next)
                        // Recovery reads receipts only. No mutation is replayed.
                        state.value.submissions.filter { it.label in Unsettled || it.action=="stop" }.forEach { reconcile(it,service,synthetic) }
                        coroutineScope {
                            // As the web: poll interval comes from the manifest (Claude 5 s, DeepSeek 2.5 s), from the
                            // computer's last read when under 4 s old; none while a tap waits there.
                            val every=catalog().params(next.app).refreshMs
                            val polling=if(!isCodexLayout(next.app) && !synthetic) launch {
                                while(isActive) {
                                    // The computer pushes what counts itself (遥应二代); this read then only fills in the rest.
                                    delay(if(deskRecord(next)!=null) maxOf(every,DeskPollMs) else every)
                                    if(pollPaused()) continue
                                    val fresh=service.control(next.device,next.chat,fresh=false)
                                    // The same state as before changes nothing on the page (StateFlow keeps an equal value).
                                    if(t==token) { applyControl(next,fresh);seen(next) }
                                    // Confirm queued and unconfirmed Claude sends against its transcript.
                                    if(isClaudeLayout(next.app)) claudePending(next).forEach { runCatching { reconcile(it,service,synthetic) } }
                                }
                            } else null
                            // 11-27 S5: while a steer waits, its receipt is asked every 3 s, so a computer that
                            // records the delivery at once turns 已接收 into 已送达 and the waiting line goes.
                            val steerWatch=if(!synthetic) launch {
                                while(isActive) {
                                    delay(3_000)
                                    if(foreground) pollWaitingSteer(next,service,synthetic)
                                }
                            } else null
                            // Wave102: while Codex is compacting, poll control quietly so completion/native_notice arrives promptly.
                            val compactWatch=if(isCodexLayout(next.app) && !synthetic) launch {
                                while(isActive) {
                                    delay(2_500)
                                    if(foreground && !pollPaused() && isCompacting(state.value.control.raw)) {
                                        val fresh=runCatching { service.control(next.device,next.chat,fresh=false) }.getOrNull()
                                        if(fresh!=null && t==token) { applyControl(next,fresh);seen(next) }
                                    }
                                }
                            } else null
                            if(synthetic) {
                                try { service.events(next.device,next.chat).collect { frame ->
                                if(t==token) {
                                    onFrame(frame)
                                    val delta=if(frame.messages.isNotEmpty()) 1 else 0
                                    if(frame.control!=null) applyControl(next,frame.control,connection="实时连接正常",revisionDelta=delta)
                                    else update(next) { it.copy(connection="实时连接正常",revision=it.revision+delta) }
                                    if(frame.control!=null) state.value.submissions.filter { r ->
                                        r.action=="stop" && r.label.contains("等待") || r.label=="已排队" && r.request !in queuedWithoutEvidence && frame.control.queued.none { it.id==r.request }
                                    }.forEach { reconcile(it,service,synthetic) }
                                    retry=1000L
                                }
                                } } finally { polling?.cancel();steerWatch?.cancel();compactWatch?.cancel() }
                            } else {
                                var streamRetry=1000L
                                try {
                                    while(isActive && t==token) {
                                        val opened=System.currentTimeMillis()
                                        var ended=false
                                        try {
                                            service.events(next.device,next.chat).collect { frame ->
                                                if(t==token) {
                                                    onFrame(frame)
                                                    val current = frame.control ?: state.value.control
                                                    if (!current.questions && (!frame.snapshot || current.running) &&
                                                        antigravityQuestionSignal(next.app, frame.messages.lastOrNull())) {
                                                        refreshControl()
                                                    }
                                                    val delta=if(frame.messages.isNotEmpty()) 1 else 0
                                                    if(frame.control!=null) applyControl(next,frame.control,connection="实时连接正常",revisionDelta=delta)
                                                    else update(next) { it.copy(connection="实时连接正常",revision=it.revision+delta) }
                                                    if(frame.control!=null) state.value.submissions.filter { r ->
                                                        r.action=="stop" && r.label.contains("等待") || r.label=="已排队" && r.request !in queuedWithoutEvidence && frame.control.queued.none { it.id==r.request }
                                                    }.forEach { reconcile(it,service,synthetic) }
                                                    retry=1000L
                                                }
                                            }
                                            ended=true
                                        } catch(e:CancellationException) { throw e }
                                        catch(e:ServiceFailure) { if(e.status in listOf(401,403,404)) throw e }
                                        catch(_:Exception) { }
                                        if(ended || !isActive || t!=token) break
                                        if(System.currentTimeMillis()-opened>30_000) streamRetry=1000L
                                        update(next) { it.copy(connection="实时连接重连中") }
                                        delay(streamRetry)
                                        streamRetry=(streamRetry*2).coerceAtMost(15_000)
                                        state.value.submissions.filter { it.label in Unsettled }.forEach {
                                            try { reconcile(it,service,synthetic) }
                                            catch(e:CancellationException) { throw e }
                                            catch(_:Exception) { }
                                        }
                                    }
                                } finally { polling?.cancel();steerWatch?.cancel();compactWatch?.cancel() }
                            }
                        }
                        // Fixtures with no stream do not spin forever in tests.
                        update(next) { it.copy(connection=if(synthetic) "本地固定场景" else "实时连接已结束") }
                        return@launch
                    } catch(e:CancellationException) { throw e }
                    catch(e:Exception) {
                        if(t!=token) return@launch
                        update(next) { it.copy(connection=if(e is ServiceFailure && e.status==401) "登录失效，请返回账号页重新登录" else "连接中断，正在重连",control=it.control.copy(available=false)) }
                        if(e is ServiceFailure && e.status in listOf(401,403,404)) return@launch
                        delay(retry);retry=(retry*2).coerceAtMost(15000)
                    }
                }
            } catch(e:CancellationException) { throw e }
            catch(_:Exception) { update(next) { it.copy(ready=false,error="无法恢复草稿或提交记录，请重新进入会话。") } }
        }
    }
    /**
     * 11-27 S5: asks the newest waiting steer's receipt, three seconds apart, while this conversation and the app are
     * in front. The turn ending or fifteen minutes of waiting stops it; a failed read is simply tried again next time.
     * Claude is left to [confirmClaude], which reads its own record.
     */
    private suspend fun pollWaitingSteer(k:ChatKey,service:ReadApi,synthetic:Boolean) {
        if(!foreground || key!=k) return
        val record=waitingSteer(state.value.submissions,deskRecord(k)?.works ?: state.value.control.running) ?: return
        if(isClaudeLayout(record.app)) return
        val since=state.value.steerSince[record.request] ?: record.created
        if(System.currentTimeMillis()-since>=15*60_000) return
        val receipt=try { service.receipt(k.device,k.chat,record.request) }
            catch(e:CancellationException) { throw e }
            catch(_:Exception) { return }
        // An older computer answers unknown: keep the waiting line as it is rather than turning it into 待确认.
        if(receipt.string("state")=="unknown" && !receipt.optBoolean("missing")) return
        try { reconcile(record,service,synthetic,receipt=receipt) }
        catch(e:CancellationException) { throw e }
        catch(_:Exception) { }
    }
    /** Claude sends of the last half hour still queued or unconfirmed, newest eight. */
    private fun claudePending(k:ChatKey)=state.value.submissions.filter { r ->
        isClaudeLayout(r.app) && r.chat==k.chat && r.action=="send" && r.label in listOf("已排队","送达状态待确认") && r.request !in confirming &&
            System.currentTimeMillis()-r.created<30*60_000 && runCatching { JSONObject(r.body).has(ClaudeOffset) }.getOrDefault(false)
    }.take(8)
    fun edit(text:String) {
        val k=key ?: return
        if(!state.value.ready) return
        voiceSpans[k]?.let { spans -> keepSpans(k, updateVoiceSpans(spans, state.value.draft, text)) }
        saveDraft(k, text)
    }

    private fun keepSpans(k: ChatKey, spans: List<VoiceSpan>) {
        if (spans.isEmpty()) voiceSpans.remove(k) else voiceSpans[k] = spans
    }

    private fun saveDraft(k: ChatKey, text: String) {
        memory[k]=text
        draftVersions[k]=(draftVersions[k] ?: 0)+1
        update(k) { it.copy(draft=text,hint=if(text.isBlank()) it.hint else "") }
        val synthetic=fixture
        scope.launch { try { writes.withLock { if(!synthetic) persistent.draft(k,text) } } catch(_:Exception) { update(k) { it.copy(error="草稿保存失败，请保留输入内容。",ready=false) } } }
    }
    /** Replaces the draft and pushes it into the text field (prompt library). */
    suspend fun seedForkDraft(child: ChatKey, text: String, synthetic: Boolean) {
        memory[child] = text
        if (!synthetic) writes.withLock { persistent.draft(child, text) }
    }

    fun replaceDraft(text:String) { if(state.value.ready) { voiceSpans.remove(key);edit(text);mutable.update { it.copy(draftReset=it.draftReset+1) } } }
    fun appendVoice(expected:ChatKey,text:String) { if(key==expected && foreground && state.value.ready && text.isNotBlank()) { saveDraft(expected,appendDictation(state.value.draft,text));mutable.update { it.copy(draftReset=it.draftReset+1) } } }
    /** Voice text put in where the cursor was (web voice-ui.js insert); null when the conversation changed meanwhile. */
    fun insertVoice(expected:ChatKey,text:String,start:Int,end:Int=start):VoicePlacement? {
        if(key!=expected || !state.value.ready || text.isBlank()) return null
        val placed=placeDictation(state.value.draft,text,start,end)
        val from = start.coerceIn(0, state.value.draft.length)
        putVoice(expected, placed, from, end.coerceIn(from, state.value.draft.length))
        return placed
    }
    /** Swaps the words voice put in for others (整理, or its 撤销), only while they are still there as they were. */
    fun swapVoice(expected:ChatKey,placed:VoicePlacement,text:String):VoicePlacement? {
        val draft=state.value.draft
        if(key!=expected || !state.value.ready || draft.length<placed.at+placed.text.length || draft.substring(placed.at,placed.at+placed.text.length)!=placed.text) return null
        val next=draft.substring(0,placed.at)+text+draft.substring(placed.at+placed.text.length)
        val swapped = placed.copy(text=text,draft=next)
        putVoice(expected, swapped, placed.at, placed.at + placed.text.length)
        return swapped
    }

    private fun putVoice(k: ChatKey, placed: VoicePlacement, from: Int, until: Int) {
        val delta = placed.draft.length - state.value.draft.length
        // Inserting, tidying and undoing start a fresh baseline. None of these are user corrections.
        val others = voiceSpans[k].orEmpty().mapNotNull { span ->
            when {
                span.end <= from -> span.copy(missingRight = 0)
                span.start >= until -> span.copy(start = span.start + delta, end = span.end + delta, missingLeft = 0)
                else -> null
            }
        }
        keepSpans(k, others + VoiceSpan(placed.at, placed.at + placed.text.length, placed.text))
        saveDraft(k, placed.draft)
        mutable.update { it.copy(draftReset = it.draftReset + 1) }
    }
    fun focusInput(hint:String) { mutable.update { it.copy(focus=it.focus+1,hint=hint) } }
    fun restore(record:Submission) {
        val k=key ?: return
        if(k!=ChatKey(record.scope,record.device,record.chat,record.app)) return
        if(state.value.draft.isBlank()) {
            try { restoreExtras(k,JSONObject(record.body));edit(record.text);mutable.update { it.copy(draftReset=it.draftReset+1) } }
            catch(e:Exception) { update(k) { it.copy(error=e.message ?: "提交快照未恢复") } }
        }
    }
    /**
     * 恢复草稿 for a send the computer never got (design 3.1 item 2) or turned away: the words and attachments go back into the
     * box and the copy goes away, so sending them again is a new request and nothing says 没发出去 about words he has in hand.
     */
    fun restoreAndRemove(record:Submission) {
        val k=key ?: return
        if(record.action!="send" || k!=ChatKey(record.scope,record.device,record.chat,record.app) || state.value.draft.isNotBlank()) return
        if(record.label !in listOf(MissingLabel,"送达状态待确认","未接收")) return
        restore(record)
        if(state.value.draft.isNotBlank()) dismiss(record)
    }
    /**
     * 重发 (design 3.1 item 2): the same request id and the same content go once more. The computer answers a request it
     * already has from its record (`codex_control._begin`), so a late original cannot arrive twice; the label is 提交中
     * until that answer comes.
     */
    private fun sendDisabled(app: String) = catalog().capsAt(app, JSONObject(state.value.control.raw)).sendModes.isEmpty()

    fun resend(record:Submission) {
        val k=key ?: return;val service=api ?: return
        if(sendDisabled(k.app) || record.action!="send" || record.label!=MissingLabel) return
        if(k!=ChatKey(record.scope,record.device,record.chat,record.app) || !foreground || !state.value.ready || !state.value.control.available || !inFlight.add(k)) return
        sendAgain(k,service,record)
    }
    private fun sendAgain(k:ChatKey,service:ReadApi,record:Submission) {
        val body=runCatching { JSONObject(record.body) }.getOrNull()
        if(body==null || body.string("request_id")!=record.request) { inFlight.remove(k);update(k) { it.copy(submitting=false) };return }
        LocalKeys.forEach { body.remove(it) }
        val next=record.copy(label="提交中",body=body.toString())
        update(k) { it.copy(submitting=true,error=null) }
        val synthetic=fixture
        val binding=token
        scope.launch { dispatch(k,service,"send",body,next,synthetic,binding,draftVersions[k] ?: 0,clearDraft=false,resend=true) }
    }
    fun resendWithModel(record:Submission,provider:String,model:String) {
        val k=key ?: return;val service=api ?: return
        val old=runCatching { JSONObject(record.body) }.getOrNull() ?: return
        if(k!=ChatKey(record.scope,record.device,record.chat,record.app) || record.action!="send" || record.label!="未接收" || old.optString(SendCodeKey)!="image_unsupported") return
        if(sendDisabled(k.app) || !foreground || !state.value.ready || !state.value.control.available || !inFlight.add(k)) return
        update(k) { it.copy(submitting=true,error=null) }
        scope.launch {
            try {
                val effort=runCatching { JSONObject(state.value.control.raw) }.getOrDefault(JSONObject()).optJSONObject("settings")?.optString("reasoningEffort").orEmpty()
                val settings=JSONObject().put("provider",provider).put("model",model).apply { if(effort.isNotBlank()) put("reasoningEffort",effort) }
                service.detail(k.device,"deepseek/model",body=JSONObject().put("id",k.chat).put("request_id",UUID.randomUUID().toString()).put("settings",settings))
            } catch(e:CancellationException) {
                inFlight.remove(k);update(k) { it.copy(submitting=false) };throw e
            } catch(e:Exception) {
                inFlight.remove(k);update(k) { it.copy(submitting=false,error=e.message ?: "没换成模型") };return@launch
            }
            inFlight.remove(k)
            if(key!=k || api!==service || sendDisabled(k.app) || !foreground || !state.value.ready || !state.value.control.available || !inFlight.add(k)) {
                update(k) { it.copy(submitting=false) };return@launch
            }
            sendAgain(k,service,record)
        }
    }
    fun send(queue:Boolean=false) = submit("send",queue=queue)
    /** 执行计划: Codex carries out the plan it made, in normal mode (web codex-ui.js send(planId)); the draft is left alone. */
    fun executePlan(plan:String) = submit("send",plan=plan)
    fun stop(expectedTurn:String="") = submit("stop",expectedTurn=expectedTurn)
    fun cancel(message:String) = submit("queue-action",message=message)
    /** 立即补充: hand a queued message to the running turn (B05). Claude does this with a desktop token instead. */
    fun promote(message:String) = submit("queue-action",message=message,promote=true)
    /** A state the computer sent back with an action (Claude settings): shown as read, no second request. */
    fun applyState(k:ChatKey,raw:JSONObject) { if(key==k) { applyControl(k,parseControl(raw));seen(k) } }
    /**
     * Wave102: runs a standalone Codex command (`/compact` or `/goal status|pause|resume|clear`) on the legal `send`
     * channel with a client-generated unique `request_id`, `id`, `text`, and `intent="auto"` — never carrying draft
     * attachments, references, or settings, only while idle, never leaking into chat bubbles, and never clearing the
     * draft unless [clearMatchingDraft] is true and the draft equals the command text.
     */
    fun runCodexCommand(commandText:String,expectedKey:ChatKey?=key,clearMatchingDraft:Boolean=false):Boolean {
        val k=key ?: return false
        if(expectedKey!=null && expectedKey!=k) return false
        val service=api ?: return false
        val s=state.value
        val clean=commandText.trim()
        if(clean.isBlank() || !isCodexLayout(k.app)) return false
        val controlRaw=runCatching { JSONObject(s.control.raw) }.getOrDefault(JSONObject())
        val caps=catalog().capsAt(k.app,controlRaw)
        if("send" !in caps.sendModes) return false
        if(!foreground || !s.ready || !s.control.available) return false
        if(s.control.running || deskRecord(k)?.works == true || isCompacting(controlRaw)) {
            update(k) { it.copy(commandNotice="请等当前轮次结束后再执行命令。",commandNoticeFailed=true) }
            return false
        }
        if(s.submissions.any { it.action=="command" && it.text.trim()==clean && it.label in listOf("提交中","送达状态待确认") }) {
            update(k) { it.copy(commandNotice="相同命令的结果尚待确认，请先核对，不会自动重发。",commandNoticeFailed=true) }
            return false
        }
        if(!inFlight.add(k)) return false
        val rid=UUID.randomUUID().toString()
        val body=JSONObject().put("id",k.chat).put("request_id",rid).put("text",clean).put("intent","auto")
        val record=Submission(rid,k.scope,k.device,app=k.app,chat=k.chat,text=clean,action="command",turn="",body=body.toString())
        val synthetic=fixture
        val binding=token
        val version=draftVersions[k] ?: 0
        val matchesDraft=s.draft.trim()==clean || (slashTriggerQuery(s.draft)?.let { q -> clean.removePrefix("/").startsWith(q,ignoreCase=true) }==true)
        val shouldClear=clearMatchingDraft && matchesDraft
        update(k) { it.copy(submitting=true,error=null,commandNotice="",commandNoticeFailed=false) }
        scope.launch {
            dispatch(k,service,"command",body,record,synthetic,binding,version,clearDraft=shouldClear,extra=null)
        }
        return true
    }
    /**
     * Wave102: starts a Codex native Goal (`/goal <objective>`) on non-persistent models from the Goal dialog.
     * Backend returns `intent="start"` (normal conversation turn) while preserving the composer's existing draft/extras.
     */
    fun startCodexGoal(objective:String,expectedKey:ChatKey?=key):Boolean {
        val k=key ?: return false
        if(expectedKey!=null && expectedKey!=k) return false
        val service=api ?: return false
        val s=state.value
        val clean=objective.trim()
        if(clean.isBlank() || !isCodexLayout(k.app)) return false
        if(clean.lowercase() in setOf("status","pause","resume","clear")) {
            update(k) { it.copy(commandNotice="请写下具体的目标，管理命令可在目标菜单中选择。",commandNoticeFailed=true) }
            return false
        }
        val controlRaw=runCatching { JSONObject(s.control.raw) }.getOrDefault(JSONObject())
        val info=catalog().info(k.app)
        val caps=catalog().capsAt(k.app,controlRaw)
        val fullText="/goal $clean"
        if("send" !in caps.sendModes || fullText.length>info.params.maxText) return false
        if(!foreground || !s.ready || !s.control.available) return false
        if(s.control.running || deskRecord(k)?.works == true || isCompacting(controlRaw)) {
            update(k) { it.copy(commandNotice="请等当前轮次结束后再设定目标。",commandNoticeFailed=true) }
            return false
        }
        if(s.submissions.any { it.action=="send" && it.text.trim()==fullText && it.label in listOf("提交中","送达状态待确认") }) {
            update(k) { it.copy(error="相同内容的原提交尚待确认，请先核对状态，不能重复发送。") }
            return false
        }
        if(!inFlight.add(k)) return false
        update(k) { it.copy(sent=it.sent+1,killNote="",killFailed=false,commandNotice="",commandNoticeFailed=false) }
        val rid=UUID.randomUUID().toString()
        val body=JSONObject().put("id",k.chat).put("request_id",rid).put("text",fullText).put("intent","auto")
            .put("client_sent_ms",System.currentTimeMillis())
        timings[k]?.let { t ->
            body.put("client_prev",JSONObject().put("request_id",t.requestId).put("roundtrip_ms",t.roundtripMs).apply { t.serverMs?.let { put("server_ms",it) } })
        }
        val bound=boundSettings()
        val current=controlRaw.optJSONObject("settings") ?: JSONObject()
        val selected=JSONObject((bound.optJSONObject("settings") ?: current).toString())
        selected.put("mode","default")
        selected.remove("managed")
        body.put("settings",selected).put("expected_settings",bound.optJSONObject("expected_settings") ?: current)
        val record=Submission(rid,k.scope,k.device,app=k.app,chat=k.chat,text=fullText,action="send",turn="",body=body.toString())
        val synthetic=fixture
        val binding=token
        val version=draftVersions[k] ?: 0
        update(k) { it.copy(submitting=true,error=null) }
        scope.launch {
            dispatch(k,service,"send",body,record,synthetic,binding,version,clearDraft=false,extra=null)
        }
        return true
    }
    /**
     * Words written on a new conversation's page before it existed go on to the conversation (web writeDraft): added
     * under a draft already there, never over it.
     */
    suspend fun moveDraft(from:ChatKey,to:ChatKey) {
        val synthetic=fixture
        val original = memory[from] ?: if(synthetic) "" else writes.withLock { persistent.draft(from) }
        val text = original.trim()
        if(text.isBlank()) return
        val there=memory[to] ?: if(synthetic) "" else writes.withLock { persistent.draft(to) }
        val next=if(there.isBlank()) text else there.trimEnd()+"\n"+text
        val shift = next.length - text.length - original.indexOf(text)
        val moved = voiceSpans.remove(from).orEmpty().mapNotNull { span ->
            val start = span.start + shift
            val end = span.end + shift
            if (start >= next.length - text.length && end <= next.length) span.copy(start = start, end = end) else null
        }
        keepSpans(to, voiceSpans[to].orEmpty().filter { it.end <= there.trimEnd().length } + moved)
        memory[to]=next;memory.remove(from)
        if(!synthetic) writes.withLock { persistent.draft(to,next);persistent.draft(from,"") }
    }
    /** Re-reads the source state once, e.g. after a question card was answered or Codex's "刷新 ›". */
    fun refreshControl(fresh:Boolean=true) {
        val k=key ?: return;val service=api ?: return;val t=token
        if(!foreground) return
        scope.launch {
            try { val now=service.control(k.device,k.chat,fresh=fresh);if(t==token) { applyControl(k,now);seen(k) } }
            catch(e:CancellationException) { throw e } catch(_:Exception) { }
        }
    }
    /** 移除: takes a send that went nowhere off the list (web: the outbox card's 移除); the computer is not asked anything. */
    fun dismiss(record:Submission) {
        if(record.label in listOf("提交中")) return
        scope.launch { save(record.copy(label=RemovedLabel),fixture) }
    }
    /**
     * 换掉电脑上的「…」再发 (web resendReplacing): Claude turned the message away because its box on the computer held
     * other text. The same message goes again, naming exactly that text to replace; nothing else in the box is touched.
     */
    fun resendReplacing(record:Submission) {
        val k=key ?: return;val service=api ?: return
        val old=runCatching { JSONObject(record.body) }.getOrNull() ?: return
        val draft=old.string(DesktopDraftKey)
        if(sendDisabled(k.app) || !isClaudeLayout(k.app) || k!=ChatKey(record.scope,record.device,record.chat,record.app) || draft.isBlank() || record.label!="未接收") return
        if(!foreground || !state.value.ready || !state.value.control.available || !inFlight.add(k)) return
        val rid=UUID.randomUUID().toString()
        val body=JSONObject(old.toString()).apply { LocalKeys.forEach { remove(it) } }.put("request_id",rid).put("replace_draft",draft.take(2000))
        val next=Submission(rid,k.scope,k.device,app=k.app,chat=k.chat,text=record.text,action="send",turn=state.value.control.turn,body=body.toString())
        update(k) { it.copy(submitting=true,error=null) }
        val synthetic=fixture
        val binding=token;val version=draftVersions[k] ?: 0
        scope.launch {
            save(record.copy(label=RemovedLabel),synthetic)
            dispatch(k,service,"send",body,next,synthetic,binding,version,clearDraft=false)
        }
    }
    private fun submit(action:String,queue:Boolean=false,message:String="",promote:Boolean=false,plan:String?=null,expectedTurn:String="") {
        val k=key ?: return;val service=api ?: return;val s=state.value
        val planned=plan!=null
        if(action=="send" && !planned && s.submissions.any { it.action=="send" && it.text.trim()==s.draft.trim() && it.label in listOf("提交中","送达状态待确认") }) {
            update(k) { it.copy(error="相同内容的原提交尚待确认，请先核对状态，不能重复发送。") };return
        }
        val extra=try { if(action=="send" && !planned) extras() else JSONObject() } catch(e:Exception) { update(k) { it.copy(error=e.message) };return }
        val hasExtras=extra.optJSONArray("attachments")?.length()?.let { it>0 }==true || extra.optJSONArray("references")?.length()?.let { it>0 }==true
        val snap=catalog();val info=snap.info(k.app)
        // 此刻能力（第二批设计 A1）：发送方式、排队、插话、停止、计划模式都按最近一次控制态判断。
        val controlRaw=runCatching { JSONObject(s.control.raw) }.getOrDefault(JSONObject())
        val caps=snap.capsAt(k.app,controlRaw)
        if (action == "send" && caps.sendModes.isEmpty()) return
        // 遥应二代: the computer's own record says whether it works, and it takes words whatever window is open there.
        val rec=if(action=="send" && !planned) deskRecord(k) else null
        val running=rec?.works ?: s.control.running
        val turn=s.control.turn
        // A2：控制态里有 capabilities_now 时计划模式看此刻 settings 里有没有 mode，老电脑保持 Codex 布局的旧规则。
        val canPlan=if(hasCapsNow(controlRaw)) "mode" in caps.settings else isCodexLayout(k.app)
        // Claude's message goes while the computer shows another conversation: the computer opens it (web sendConv).
        val reachable=s.control.available || rec!=null || action=="send" && !planned && !promote && sendsWhileAway(k.app,snap)
        if(!foreground || !s.ready || !reachable || !inFlight.add(k)) return
        val canSendNow=if(rec!=null) true else if(queue) ("queue" in caps.sendModes && caps.queue && s.control.queueAvailable) else if(s.control.running) ("steer" in caps.sendModes || "send" in caps.sendModes) else ("send" in caps.sendModes)
        val invalidStop=action=="stop" && (!caps.stop || !s.control.running || (isCodexLayout(k.app) && (s.control.turn.isBlank() || isCompacting(controlRaw))) || (expectedTurn.isNotBlank() && expectedTurn!=s.control.turn))
        if(action=="send" && !planned && (!canSendNow || (s.draft.isBlank() && !hasExtras) || s.draft.trim().length>info.params.maxText) || invalidStop || promote && (!s.control.running || (!caps.steer && "steer" !in caps.sendModes)) || planned && (!canPlan || s.control.running)) { inFlight.remove(k);return }
        // 11-16: the page follows the bottom again as soon as you send (the bubble comes once its copy is written).
        if(action=="send") update(k) { it.copy(sent=it.sent+1,killNote="",killFailed=false,commandNotice="",commandNoticeFailed=false) }
        val rid=UUID.randomUUID().toString()
        val body=JSONObject().put("id",k.chat)
        when(action) {
            "send" -> if(planned) {
                // The settings bound to the next message, or the conversation's own, in normal mode; Codex checks the plan is still its latest.
                val raw=runCatching { JSONObject(s.control.raw) }.getOrDefault(JSONObject())
                val bound=boundSettings()
                val current=raw.optJSONObject("settings") ?: JSONObject()
                val models=raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
                val settings=codexSelectDefaultMode(bound.optJSONObject("settings") ?: current,current,models)
                body.put("request_id",rid).put("text","请执行这份计划。").put("intent","auto").put("plan_id",plan).put("attachments",org.json.JSONArray())
                    .put("settings",settings).put("expected_settings",bound.optJSONObject("expected_settings") ?: current)
            } else { body.put("request_id",rid).put("text",s.draft.trim()).put("intent",if(queue) (if(rec!=null) "after_turn" else "queue") else if(running) "steer" else "auto");if(running && rec==null) body.put("expected_turn",turn) }  // the record's name for a turn is the screen's, not the assistant's
            "stop" -> body.put("operation_id",rid).put("turn_id",s.control.turn)
            "queue-action" -> { body.put("request_id",rid).put("message_id",message).put("action",if(promote) "promote" else "cancel");if(promote) body.put("expected_turn",s.control.turn) }
        }
        if(action=="send" && !planned) extra.keys().forEach { body.put(it,extra.get(it)) }
        // 11-27 S3 (design §6.2): the phone's own time, and last request's numbers for the computer's log. A resend
        // reuses its stored body instead, so these stay the first send's values.
        if(action=="send") {
            body.put("client_sent_ms",System.currentTimeMillis())
            timings[k]?.let { t ->
                body.put("client_prev",JSONObject().put("request_id",t.requestId).put("roundtrip_ms",t.roundtripMs).apply { t.serverMs?.let { put("server_ms",it) } })
            }
        }
        val text=when { planned -> "执行计划";action=="send" -> s.draft;action=="stop" -> "停止当前轮次";promote -> "立即补充";else -> "取消排队" }
        val record=Submission(rid,k.scope,k.device,app=k.app,chat=k.chat,text=text,action=action,turn=turn,body=body.toString())
        val synthetic=fixture
        // The draft version and the binding are taken now: edits made while the request starts are newer than it.
        val binding=token;val version=draftVersions[k] ?: 0
        update(k) { it.copy(submitting=true,error=null) }
        // A plan carried out uses up the settings bound to the next message, as a send does (web: d.settings goes).
        if(planned) mutable.update { it.copy(hint="") }
        val spans = voiceSpans[k].orEmpty()
        scope.launch {
            if(action=="send" && !planned) dispatch(k,service,action,body,record,synthetic,binding,version,clearDraft=true,extra=extra,spans=spans)
            else dispatch(k,service,action,body,record,synthetic,binding,version,clearDraft=false,extra=if(planned) JSONObject().put("settings",JSONObject()) else null)
        }
    }
    /** Keeps the copy first, then posts once; never posts again by itself (B03, B04). */
    private suspend fun dispatch(k:ChatKey,service:ReadApi,action:String,body:JSONObject,record:Submission,synthetic:Boolean,binding:Int,version:Long,clearDraft:Boolean,extra:JSONObject?=null,resend:Boolean=false,spans:List<VoiceSpan> = emptyList()) {
        val onAccepted = if (action == "send") onSend(k) else null
        var began=false
        try {
            // Only a real draft-clearing send calls begin() (which clears Room chat_draft).
            // Standalone commands, executePlan, startCodexGoal and resends preserve the stored draft.
            writes.withLock {
                if(synthetic) demo[record.request]=record
                else if(resend || !clearDraft || action=="command") persistent.submission(record)
                else persistent.begin(record)
            }
            began=true
            if(extra!=null) sentExtras(k,extra)
            // Only clear the exact submitted draft; newer edits survive even a slow database.
            if(clearDraft && (draftVersions[k] ?: 0)==version) {
                memory[k]=""; voiceSpans.remove(k)
                if(!synthetic && (resend || action=="command")) writes.withLock { persistent.draft(k,"") }
            }
            update(k) {
                val clear=clearDraft && (draftVersions[k] ?: 0)==version
                it.copy(draft=if(clear) "" else it.draft,draftReset=it.draftReset+if(clear) 1 else 0,submissions=listOf(record)+it.submissions)
            }
            val apiRoute=if(action=="command") "send" else action
            if(action=="send") settled(k)
            val clock=TimeSource.Monotonic.markNow()
            val result=service.command(k.device,apiRoute,body)
            val roundtrip=clock.elapsedNow().inWholeMilliseconds
            if(apiRoute!="stop" && isCodexLayout(k.app)) { require(result.string("request_id")==record.request) { "回执身份不匹配" } }
            if (spans.isNotEmpty()) scope.launch {
                val pairs = withContext(Dispatchers.Default) { correctionsForSend(spans, record.text) }
                for (pair in pairs) {
                    try {
                        service.detail(k.device, "voice/terms/learn", body = JSONObject().put("heard", pair.heard).put("typed", pair.typed))
                    } catch (e: CancellationException) { throw e } catch (_: Exception) { /* Best effort, once. */ }
                }
            }
            // 11-27 S3: a send or 立即补充 is timed here, where the network really is. 重发 counts too, for the next one.
            if(action=="send" || action=="queue-action" && body.string("action")=="promote") rememberTiming(k,record.request,roundtrip,result)
            val commandReply=action=="command" || result.string("intent")=="command"
            // The computer's own clock: by it the message is found again in the conversation's record (Outbox.kt).
            val taken=JSONObject(record.body).apply { if(result.optLong("accepted_at")>0) put(AcceptedAt,result.optLong("accepted_at")) }
            if(commandReply) {
                val accepted=result.optBoolean("accepted",result.optBoolean("ok",true))
                val note=result.string("text").ifBlank { if(accepted) "命令已执行" else "命令未执行" }
                save(record.copy(label=if(accepted) RemovedLabel else "未接收"),synthetic)
                if(binding==token) update(k) { it.copy(commandNotice=note,commandNoticeFailed=!accepted,commandNoticeId=record.request) }
            } else if(action=="send" && isClaudeLayout(k.app) && result.optBoolean("pressed")) {
                // The computer pressed Enter in Claude's box. Whether Claude read it is then looked for in its record (web chat/check).
                val pressed=record.copy(label="已接收",body=taken.put(ClaudeOffset,result.optLong("offset")).put(ClaudeCheckText,result.string("check_text").ifBlank { body.string("text") }).toString())
                save(pressed,synthetic)
                onAccepted?.invoke()
                markSteerAccepted(k,pressed)
                scope.launch { confirmClaude(pressed,service,synthetic) }
            } else {
                val label=if(action=="stop" && result.optBoolean("ended")) "该轮已结束" else receiptLabel(result.string("delivery_state").ifBlank { if(result.optBoolean("accepted")) "accepted" else "unknown" },result,action)
                val saved=record.copy(label=label,body=if(action=="send") taken.toString() else record.body)
                save(saved,synthetic)
                if (label in setOf("已接收", "已排队", "已送达")) onAccepted?.invoke()
                // 11-27 S5: the waiting line's seconds start when the computer's answer says it took the steer.
                markSteerAccepted(k,saved)
            }
            val control=runCatching { service.control(k.device,k.chat) }.getOrNull()
            if(control!=null && binding==token && foreground) { applyControl(k,control);seen(k) }
        } catch(e:Exception) {
            if(began) {
                val failure=e as? ServiceFailure
                if(action=="command") {
                    if(failure?.notSubmitted==true) {
                        save(record.copy(label=RemovedLabel),synthetic)
                        val reason=failure.detail.ifBlank { failure.message.orEmpty() }.ifBlank { "命令未执行" }
                        if(binding==token) update(k) { it.copy(commandNotice=reason,commandNoticeFailed=true,commandNoticeId=record.request) }
                    } else {
                        save(record.copy(label="送达状态待确认"),synthetic)
                        val reason=if(e is IllegalArgumentException && !e.message.isNullOrBlank()) e.message!! else "命令结果未确认，请先核对，不会自动重发。"
                        if(binding==token) update(k) { it.copy(commandNotice=reason,commandNoticeFailed=true,commandNoticeId=record.request) }
                    }
                } else {
                    val kept=if(failure?.notSubmitted==true) JSONObject(record.body).put(SendErrorKey,failure.message.orEmpty()).apply {
                        if(failure.draft.isNotBlank()) put(DesktopDraftKey,failure.draft)
                        if(failure.code.isNotBlank()) put(SendCodeKey,failure.code)
                        failure.imageModels?.takeIf { it.length()>0 }?.let { put(ImageModelsKey,it) }
                    }.toString() else record.body
                    save(record.copy(label=if(failure?.notSubmitted==true) "未接收" else "送达状态待确认",body=kept),synthetic)
                    // 重发: the computer's own words, e.g. 这次请求已提交过，结果尚未确认; the label is back to 待确认.
                    if(resend) failure?.detail?.takeIf { it.isNotBlank() }?.let { message -> update(k) { it.copy(error=message) } }
                }
            }
            else update(k) { it.copy(error="无法保存提交快照，尚未发送。") }
        } finally { inFlight.remove(k);update(k) { it.copy(submitting=false) } }
    }
    /** 11-27 S3: keeps the request's numbers for `client_prev`. */
    private fun rememberTiming(k:ChatKey,request:String,roundtripMs:Long,result:JSONObject) {
        val server=if(result.has("server_ms")) result.optLong("server_ms",-1).takeIf { it>=0 } else null
        timings[k]=SendTiming(request,roundtripMs,server)
    }
    /** 11-27 S5: an accepted steer starts its waiting seconds now; a new send clears an older kill-command line. */
    private fun markSteerAccepted(k:ChatKey,record:Submission) {
        if(record.label=="已接收" && isSteerSend(record)) update(k) { it.copy(steerSince=it.steerSince+(record.request to System.currentTimeMillis()),killNote="",killFailed=false) }
    }
    /**
     * 11-27 S2 (design §6.4): ends only the command Codex is running, not its turn. The steer waiting behind it then goes
     * in. A refusal shows the computer's own words; nothing is sent again.
     */
    fun killCommand(record:Submission) {
        val k=key ?: return;val service=api ?: return
        if(k!=ChatKey(record.scope,record.device,record.chat,record.app) || record.label!="已接收" || !isSteerSend(record)) return
        val raw=runCatching { JSONObject(state.value.control.raw) }.getOrDefault(JSONObject())
        if(!canKillCommand(raw) || state.value.killBusy) return
        endCommand(k,service,record.turn,record.request)
    }
    /** The same for words the computer keeps itself (遥应二代), wherever they were written. */
    fun killCommand(rec:DeskRecord, expectedTurn:String = state.value.control.turn) {
        val k=key ?: return;val service=api ?: return
        val current = deskRecord(k) ?: return
        if (!foreground || current.turn != rec.turn || !current.works || current.stopping || expectedTurn != state.value.control.turn) return
        if(rec.key!="${k.app}:${k.chat}" || state.value.killBusy || !canKillCommand(runCatching { JSONObject(state.value.control.raw) }.getOrDefault(JSONObject()))) return
        endCommand(k,service,state.value.control.turn,"")
    }
    private fun endCommand(k:ChatKey,service:ReadApi,turn:String,request:String) {
        val body=JSONObject().put("id",k.chat)
        if(turn.isNotBlank()) body.put("turn_id",turn)
        val binding=token
        update(k) { it.copy(killBusy=true,killNote="",killFailed=false) }
        scope.launch {
            try {
                val clock=TimeSource.Monotonic.markNow()
                val result=service.command(k.device,"kill-command",body)
                val roundtrip=clock.elapsedNow().inWholeMilliseconds
                if(!result.optBoolean("ok",true)) throw ServiceFailure(409,detail=result.string("text").ifBlank { "电脑没能结束这条命令" })
                if(request.isNotEmpty()) rememberTiming(k,request,roundtrip,result)
                if(binding==token) update(k) { it.copy(killNote="已结束命令，正在插话…",killFailed=false) }
                // The command is gone now: read the state again so the button goes with it.
                val control=runCatching { service.control(k.device,k.chat) }.getOrNull()
                if(control!=null && binding==token && foreground) { applyControl(k,control);seen(k) }
            } catch(e:CancellationException) { throw e }
            catch(e:Exception) {
                val reason=if(e is ServiceFailure) e.detail.ifBlank { e.message.orEmpty() } else e.message.orEmpty()
                if(binding==token) update(k) { it.copy(killNote=reason.ifBlank { "没能结束这条命令" },killFailed=true) }
            } finally { if(binding==token) update(k) { it.copy(killBusy=false) } }
        }
    }
    /** Looks for a Claude send in its record for up to 25 s, as the web does after Enter: read, queued, or still unconfirmed. */
    private suspend fun confirmClaude(record:Submission,service:ReadApi,synthetic:Boolean) {
        if(!confirming.add(record.request)) return
        try {
            val until=System.currentTimeMillis()+25_000
            var queued=false
            while(System.currentTimeMillis()<until) {
                // The fixture answers at once; a real computer is asked every 1.5 s, as the web does.
                if(!synthetic) delay(1500)
                val r=runCatching { claudeCheck(record,service) }.getOrNull() ?: continue
                if(r.optBoolean("delivered")) { save(record.copy(label="已送达"),synthetic);return }
                if(r.optBoolean("queued") && !queued) { queued=true;save(record.copy(label="已排队"),synthetic) }
            }
            save(record.copy(label=if(queued) "已排队" else "送达状态待确认"),synthetic)
        } finally { confirming.remove(record.request) }
    }
    private suspend fun claudeCheck(record:Submission,service:ReadApi):JSONObject? {
        val body=JSONObject(record.body)
        if(!body.has(ClaudeOffset)) return null
        return service.detail(record.device,"chat/check",body=JSONObject().put("app",record.app).put("id",record.chat).put("offset",body.optLong(ClaudeOffset)).put("text",body.string(ClaudeCheckText)))
    }
    private suspend fun save(record:Submission,synthetic:Boolean) {
        try {
            writes.withLock { if(synthetic) demo[record.request]=record else persistent.submission(record) }
            update(ChatKey(record.scope,record.device,record.chat,record.app)) { s -> s.copy(submissions=(listOf(record)+s.submissions.filter { it.request!=record.request }).sortedByDescending { it.created },steerSince=if(record.label=="已接收") s.steerSince else s.steerSince-record.request) }
        } catch(_:Exception) { update(ChatKey(record.scope,record.device,record.chat,record.app)) { it.copy(error="回执保存失败，请保留原请求并核对。") } }
    }
    /** 核对 (design 3.1 item 5): shows that it is running, then its one result for a few seconds. */
    fun check(record:Submission) {
        val k=key ?: return;val service=api ?: return;val synthetic=fixture
        if(k!=ChatKey(record.scope,record.device,record.chat,record.app) || state.value.checking.isNotBlank()) return
        val binding=token
        update(k) { it.copy(checking=record.request,checked=record.request,checkNote="",error=null) }
        scope.launch {
            try {
                val note=reconcile(record,service,synthetic,report=true)
                if(binding==token) update(k) { it.copy(checking="",checked=record.request,checkNote=note ?: "已核对：${record.label}") }
                delay(4_000)
                if(binding==token) update(k) { if(it.checked==record.request) it.copy(checkNote="") else it }
            } catch(e:CancellationException) { throw e }
            catch(_:Exception) {
                if(binding==token) update(k) { it.copy(checking="",checkNote="",error="核对失败，原提交仍保留；不会自动重发。") }
            }
        }
    }
    private suspend fun reconcile(record:Submission,service:ReadApi,synthetic:Boolean,report:Boolean=false,receipt:JSONObject?=null):String? {
        if(isClaudeLayout(record.app) && record.action=="send") {
            // 11-26: Claude's sends share the computer's delivery record with Codex. Ask the receipt first: missing means
            // the computer never got it (and it can be sent again with the same request id); a broken receipt read is no
            // reason to fail the check, so the record is asked as before.
            val receipt=try { service.receipt(record.device,record.chat,record.request) }
                catch(e:CancellationException) { throw e }
                catch(_:Exception) { null }
            if(receipt!=null && receipt.string("state")=="unknown" && receipt.optBoolean("missing") &&
                receipt.string("request_id").let { it.isBlank() || it==record.request }) {
                val body=JSONObject(record.body).apply { remove(ReceiptUnknownKey) }
                save(record.copy(label=MissingLabel,body=body.toString()),synthetic)
                return if(report) checkResultText("unknown",true,MissingLabel) else null
            }
            // If the send reply was lost, recover the transcript boundary from
            // the matching receipt. Queue admission alone cannot prove delivery.
            val notes=JSONObject(record.body)
            val result=receipt?.optJSONObject("result")
            val checked=if(!notes.has(ClaudeOffset) && receipt!=null && receipt.string("request_id")==record.request &&
                receipt.string("state") in setOf("accepted","queued") && result!=null &&
                result.optBoolean("pressed") && result.optLong("offset",-1)>=0) {
                val text=result.string("check_text").ifBlank { notes.string("text").ifBlank { record.text } }
                if(text.isBlank()) record else record.copy(body=notes.put(ClaudeOffset,result.getLong("offset"))
                    .put(ClaudeCheckText,text).toString())
            } else record
            val r=claudeCheck(checked,service) ?: return if(report) claudeCheckResultText(false,false) else null
            val label=when { r.optBoolean("delivered") -> "已送达";r.optBoolean("queued") -> "已排队";else -> record.label }
            if(label!=record.label || checked!=record) save(checked.copy(label=label),synthetic)
            return if(report) claudeCheckResultText(r.optBoolean("delivered"),r.optBoolean("queued")) else null
        }
        val visit=queuedWithoutEvidence
        val response=receipt ?: service.receipt(record.device,record.chat,record.request)
        require(response.string("request_id").let { it==record.request || it.isBlank() && response.string("state")=="unknown" })
        val state=response.string("state")
        if(record.action=="command") {
            val owner=ChatKey(record.scope,record.device,record.chat,record.app)
            val replyText=response.optJSONObject("result")?.string("text").orEmpty()
            return when {
                state=="accepted" -> {
                    save(record.copy(label=RemovedLabel),synthetic)
                    val note=replyText.ifBlank { "命令已接收" }
                    update(owner) { it.copy(commandNotice=note,commandNoticeFailed=false,commandNoticeId=record.request) }
                    runCatching { service.control(record.device,record.chat) }.getOrNull()?.let { applyControl(owner,it);seen(owner) }
                    if(report) "已核对：$note" else null
                }
                state=="rejected" -> {
                    save(record.copy(label=RemovedLabel),synthetic)
                    val note=replyText.ifBlank { "命令未接收" }
                    update(owner) { it.copy(commandNotice=note,commandNoticeFailed=true,commandNoticeId=record.request) }
                    if(report) "已核对：$note" else null
                }
                state=="unknown" && response.optBoolean("missing") -> {
                    save(record.copy(label=RemovedLabel),synthetic)
                    update(owner) { it.copy(commandNotice="电脑没收到这条命令，可重新发起。",commandNoticeFailed=true,commandNoticeId=record.request) }
                    if(report) "已核对：电脑没收到" else null
                }
                else -> if(report) checkResultText(state,false,record.label) else null
            }
        }
        var label=receiptLabel(state,response.optJSONObject("result") ?: JSONObject(),record.action,response.optBoolean("missing"))
        val noEvidence=state=="unknown" && !response.optBoolean("missing")
        if(noEvidence) label=record.label
        if(noEvidence && label=="已排队") visit.add(record.request) else visit.remove(record.request)
        if(record.action=="stop") {
            val control=service.control(record.device,record.chat)
            label=when(control.turns[record.turn]) { "interrupted" -> "已停止"; "completed" -> "该轮已完成"; "failed" -> "该轮失败"; else -> label }
        }
        val body=JSONObject(record.body)
        val unsure=noEvidence && record.action=="send" && label=="送达状态待确认"
        val bodyChanged=if(unsure) body.opt(ReceiptUnknownKey)!=true else body.has(ReceiptUnknownKey)
        if(bodyChanged) {
            if(unsure) body.put(ReceiptUnknownKey,true) else body.remove(ReceiptUnknownKey)
        }
        if(label!=record.label || bodyChanged) {
            save(record.copy(label=label,body=if(bodyChanged) body.toString() else record.body),synthetic)
        }
        return if(report) checkResultText(state,response.optBoolean("missing"),label) else null
    }
}
