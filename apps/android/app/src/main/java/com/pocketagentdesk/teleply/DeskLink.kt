package com.pocketagentdesk.teleply

import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/**
 * [offered]: whether this computer has the new way at all; null until it answered. [late]: it has not answered for a moment,
 * so the page shows what it can get the old way meanwhile. [down]: the connection has been broken for some seconds.
 */
data class DeskState(
    val device: String = "", val offered: Boolean? = null, val late: Boolean = false, val down: Boolean = false,
    val book: DeskBook = DeskBook(), val clicks: DeskClicks = DeskClicks(), val open: String = "", val menus: Map<String, DeskChoices> = emptyMap(),
    val receipts: Map<String, DeskReceipt> = emptyMap(), val uncertainStops: Map<String, String> = emptyMap(),
) {
    /** There is a picture of this computer to draw from. */
    val on: Boolean get() = offered == true && book.ready
    fun record(key: String): DeskRecord? {
        if (!on) return null
        var rec = clicks.over(book.live[key] ?: return null, open)
        if (uncertainStops[key] == rec.turn) rec = rec.copy(stopUnconfirmed = true)
        val changing = clicks.picked[key]?.containsKey("permission") == true
        receipts[key]?.takeUnless { changing }?.let { rec = rec.copy(want = rec.want + ("permission" to it.permission.pick)) }
        if (rec.cards.none { it.hand != null }) return rec
        return rec.copy(cards = rec.cards.map { card ->
            if (changing || down || rec.unverified || rec.stopUnconfirmed || card.hand?.value == rec.pick("permission")?.value)
                card.copy(hand = null) else card
        })
    }
    /** The same by the numbers the rest of the app goes by. */
    fun recordOf(key: ChatKey?): DeskRecord? = if (key == null || key.device != device) null else record("${key.app}:${key.chat}")
    fun choices(key: String): DeskChoices? = menus[key] ?: menus["app:" + key.substringBefore(':')]
}

/** What one says to a card: one answer, several, own words, or an answer to each question of a card that has several. */
data class DeskSay(val option: String = "", val options: List<String>? = null, val text: String = "", val answers: Map<String, Pair<List<String>, String>>? = null, val pendingId: String? = null,
    val hand: DeskHand? = null, val confirmed: Boolean = false) {
    fun into(body: JSONObject): JSONObject = body.apply {
        if (hand != null) {
            put("permission", hand.value).put("option_key", hand.optionKey)
            if (hand.confirm) put("confirmed", confirmed)
        } else if (answers != null) put("answers", JSONObject().apply { answers.forEach { (id, said) -> put(id, JSONObject().put("keys", JSONArray(said.first)).put("text", said.second)) } })
        else if (options != null) { put("option_keys", JSONArray(options)); if (text.isNotBlank()) put("text", text) }
        else if (option.isNotEmpty()) put("option_key", option)
        else put("text", text)
    }
    /** The option that shows it is on its way. */
    val mark: String get() = hand?.let { "hand:" + it.value } ?: option.ifEmpty { options?.joinToString(",").orEmpty() }.ifEmpty { "text" }
}

/** [text]: what to say to the person when it did not work. [moment]: from when a choice counts. [rid]: the number words were sent under. */
data class DeskOutcome(val ok: Boolean, val text: String = "", val reason: String = "", val moment: String = "", val rid: String = "", val permission: DeskPermission? = null)

/**
 * The one connection to what is going on on the computer (GET /api/desk/feed), held while the app is in front, and what is
 * said back. The list, the open conversation and its cards draw from [state]; none of them asks an assistant itself, so they
 * cannot disagree with each other or with the computer's own pages. The rules are those of static/desk-store.js.
 */
class DeskLink(private val scope: CoroutineScope, private val wall: () -> Long = System::currentTimeMillis, private val mono: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private val mutable = MutableStateFlow(DeskState())
    val state: StateFlow<DeskState> = mutable.asStateFlow()
    private var api: ReadApi? = null
    private var place = ""
    private var front = false
    private var rows = FirstRows
    private var loop: Job? = null
    private var restTimer: Job? = null
    private var lateTimer: Job? = null
    private var downTimer: Job? = null
    private var number = 0
    /** One reply keeps one number: a second tap after a lost answer is the same answer, not a second one. */
    private val requests = LinkedHashMap<String, String>()
    private data class Check(val key: String, val pending: String, val before: String?, val hand: DeskHand)
    private val checking = mutableMapOf<String, Check>()
    private var binding = 0
    private val queueActions = mutableSetOf<Pair<String, String>>()
    private val settling = HashMap<String, MutableSet<Job>>()
    private val asked = HashMap<String, Long>()
    private val warmed = HashMap<String, Long>()
    /** Looked at, and the computer does not know it yet. */
    private val unsaid = LinkedHashSet<String>()
    /** Told which conversations of which computer are old news ([DeskBook.past]): whenever that changes, and when the app is in front again. */
    var past: (String, Set<String>) -> Unit = { _, _ -> }
    private var pastNow = emptySet<String>()

    private val device get() = state.value.device
    fun now(): Long = wall() + state.value.book.offset

    /** The server numbers pictures anew each turn. Don't paint a late reply over another turn or account. */
    internal suspend fun madeThumb(target: GoldFileTarget): ByteArray? {
        val source = place
        if (target.file.kind != "picture" || !target.current(state.value)) return null
        return try {
            api?.madeThumb(target.owner.device, target.item.key, target.file.n)
                ?.takeIf { place == source && target.current(state.value) }
        } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    }

    // -------------------------------------------------------------------------------------------- the stream
    /**
     * Called with every change of the page; does something only when the computer or "in front" changed. [place]: the account
     * and the computer. Another [api] for the same place (another assistant was opened) keeps the stream that runs.
     */
    fun bind(device: String?, api: ReadApi?, foreground: Boolean, place: String = device.orEmpty()) {
        this.api = api
        if (place != this.place) {
            silence(); this.place = place; front = false; rows = FirstRows
            mutable.value = DeskState(device = device.orEmpty())
            binding++; requests.clear(); checking.clear(); queueActions.clear(); settling.clear(); asked.clear(); warmed.clear(); unsaid.clear()
        }
        val now = foreground && !device.isNullOrEmpty() && api != null
        if (now == front) return
        front = now
        if (!now) {
            // Every change of page takes it down and puts it up again: only a real rest ends the stream.
            restTimer?.cancel(); restTimer = scope.launch { delay(RestMs); if (!front) silence() }
            return
        }
        restTimer?.cancel(); restTimer = null
        if (loop == null) { connect(); follow() }          // an older computer's "no" (the loop is over) stands until a real rest
        watched()
    }
    private fun silence() { loop?.cancel(); loop = null; lateTimer?.cancel(); downTimer?.cancel(); downTimer = null }
    /** More rows than so far: the end of the list came near. */
    fun show(count: Int) { if (count > rows && state.value.on) { rows = count; connect() } }
    fun connect() {
        if (api == null) return
        val target = device
        silence()
        if (!state.value.on) lateTimer = scope.launch { delay(LateMs); mutable.update { if (it.device == target && !it.on) it.copy(late = true) else it } }
        loop = scope.launch {
            var tries = 0
            while (true) {
                try {
                    // Asked for each time: the one of a moment ago may have been closed with its account.
                    (api ?: return@launch).deskFeed(target, rows, state.value.book.ready).collect { frame ->
                        if (frame.name == "snapshot") { tries = 0; downTimer?.cancel(); downTimer = null }
                        take(target, frame)
                    }
                } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    // An older computer: said once, asked again when the app comes back to the front.
                    if (e is ServiceFailure && e.status in setOf(404, 501)) { mutable.update { if (it.device == target) DeskState(device = target, offered = false, open = it.open) else it }; lateTimer?.cancel(); return@launch }
                    if (e is ServiceFailure && e.status == 401) return@launch
                }
                if (downTimer == null) downTimer = scope.launch { delay(DownMs); mutable.update { if (it.device == target) it.copy(down = true) else it } }
                delay(Retry[minOf(tries++, Retry.lastIndex)])
            }
        }
    }
    private fun take(target: String, frame: DeskFrame) {
        val before = state.value
        if (before.device != target) return
        mutable.update { s ->
            val book = s.book.take(frame, wall(), s.open)
            var clicks = s.clicks
            if (frame.name == "snapshot") {
                val stops = if (book.run == s.book.run) clicks.halted.filterKeys { it in book.live } else emptyMap()
                clicks = clicks.copy(halted = stops)
            }
            for ((key, rec) in book.live) if (s.book.live[key] !== rec) clicks = clicks.follow(rec, s.book.live[key])
            val receipts = s.receipts.filter { (key, receipt) ->
                val value = book.live[key]?.pick("permission")?.value
                value != null && (value == receipt.permission.pick.value || value == s.book.live[key]?.pick("permission")?.value)
            }
            val uncertain = if (frame.name == "snapshot") emptyMap() else s.uncertainStops.filter { (key, turn) ->
                book.live[key]?.let { it.turn == turn && it.active && !it.stopping && !it.stopUnconfirmed } == true
            }
            s.copy(receipts = receipts, uncertainStops = uncertain, offered = true, late = false, down = if (frame.name == "snapshot") false else s.down, book = book, clicks = clicks)
        }
        lateTimer?.cancel()
        if (frame.name == "beat") return
        // Reconcile an ambiguous compound action from a fresh record. Never replay an approval automatically.
        val fresh = state.value.book
        for ((qid, check) in checking.toMap()) {
            val rec = fresh.live[check.key]
            if (frame.name != "snapshot" && rec === before.book.live[check.key]) continue
            if (rec?.unverified == true || rec?.stopUnconfirmed == true) continue
            val card = rec?.cards?.find { it.qid == qid && it.id == check.pending }
            if (card?.hand != check.hand || rec?.pick("permission")?.value != check.before) verify(check.key)
            checking.remove(qid)
            clearSending(qid)
        }
        watched()
        val old = state.value.book.past()
        if (frame.name == "snapshot" || old != pastNow) { pastNow = old; past(target, old) }
        if (frame.name == "snapshot") { tell(); if (before.book.run != state.value.book.run) follow() }
    }

    // -------------------------------------------------------------------------------------------- the open conversation
    /** The conversation on the screen, "" when none is. The computer reads it now and prepares what can be chosen in it. */
    fun look(key: String) {
        if (key == state.value.open) return
        mutable.update { it.copy(open = key) }
        watched(); follow()
    }
    private fun follow() {
        val key = state.value.open
        if (key.isEmpty() || !front || !state.value.on) return
        askChoices(key)
        tellQuietly("look", JSONObject().put("key", key))
    }
    fun verify(key: String) {
        if (!front || !state.value.on) return
        val rec = state.value.record(key)
        val body = JSONObject().put("key", key)
        if (rec?.stopUnconfirmed == true) body.put("verify_stop", true).put("turn", rec.turn)
        tellQuietly("look", body)
        if (state.value.down || key in state.value.uncertainStops) connect()
    }

    /** It ended while somebody was looking at it: that is seen, everywhere. */
    private fun watched() { state.value.open.takeIf { it.isNotEmpty() && front }?.let(::seen) }
    fun seen(key: String) {
        val rec = state.value.book.live[key] ?: return
        if (rec.seen || rec.active || key in state.value.clicks.seen) return
        mutable.update { it.copy(clicks = it.clicks.copy(seen = it.clicks.seen + key)) }
        unsaid += key; tell()
    }
    private fun tell() { for (key in unsaid.toList()) scope.launch { if (post("seen", JSONObject().put("key", key))?.ok == true) unsaid -= key } }
    private fun tellQuietly(route: String, body: JSONObject) { scope.launch { post(route, body) } }

    // -------------------------------------------------------------------------------------------- saying something back
    /** null: the computer could not be reached. A refusal is an answer. */
    private suspend fun post(route: String, body: JSONObject, target: String = device): DeskReply? = ask(route, emptyMap(), body, target)
    private suspend fun ask(route: String, query: Map<String, String?>, body: JSONObject? = null, target: String = device): DeskReply? {
        val service = api ?: return null
        return try { service.desk(target, route, query, body) } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    }

    /** The card is marked at the tap, gone when the computer took the answer, back with the reason when it did not. */
    suspend fun answer(key: String, qid: String, say: DeskSay): DeskOutcome {
        val s = state.value
        if (qid in s.clicks.sending || qid in s.clicks.answered) return DeskOutcome(false)
        val rec = s.record(key)
        val card = rec?.cards?.firstOrNull { it.qid == qid } ?: return DeskOutcome(false, "这个问题已经处理过了")
        if (rec.stopping || rec.stopUnconfirmed || rec.unverified || !front || s.down) return DeskOutcome(false, if (s.down) "和电脑断开了" else "")
        if (card.id.isBlank() || say.pendingId != null && say.pendingId != card.id)
            return DeskOutcome(false, "这张卡片已经变了，请看最新的再答", "pending_changed")
        if (!card.answerable && !(say.option == "skip" && card.skip.isNotBlank())) return DeskOutcome(false, "请在电脑上回答")
        val before = s.book.live[key]?.pick("permission")?.value
        val hand = say.hand
        if (hand != null && (hand != card.hand || card.kind != "approval" || say.pendingId != card.id ||
                hand.confirm && !say.confirmed || rec.unverified || rec.stopUnconfirmed || hand.value == before ||
                s.clicks.picked[key]?.containsKey("permission") == true)) return DeskOutcome(false)
        val owner = binding
        val body = say.into(JSONObject().put("key", key).put("qid", qid).put("pending_id", card.id))
        // Keep only a fingerprint for retries. A new version, even with the same numbered buttons, is a new decision.
        val fingerprint = java.security.MessageDigest.getInstance("SHA-256").digest(body.toString().toByteArray()).contentToString()
        val request = requests.getOrPut(fingerprint) { UUID.randomUUID().toString().replace("-", "") }
        if (requests.size > 128) requests.remove(requests.keys.first())
        mutable.update { it.copy(clicks = it.clicks.copy(sending = it.clicks.sending + (qid to say.mark))) }
        val reply = try { post("answer", body.put("request_id", request), s.device) }
        catch (e: CancellationException) { if (binding == owner) clearSending(qid); throw e }
        if (binding != owner) return DeskOutcome(false)
        val current = state.value.book.live[key]?.cards?.firstOrNull { it.qid == qid }
        val same = current?.id == card.id && state.value.book.run == s.book.run
        if (same && hand != null && (reply == null || reply.status in setOf(502, 503, 504))) {
            checking[qid] = Check(key, card.id, before, hand)
            if (front) connect()
            return DeskOutcome(false, reason = "offline")
        }
        clearSending(qid)
        val permission = reply?.permission()?.takeIf { it.pick.value == hand?.value && s.book.run == state.value.book.run }
        if (permission != null && state.value.clicks.picked[key]?.containsKey("permission") != true) {
            val live = state.value.book.live[key]?.pick("permission")?.value
            if (live == before || live == permission.pick.value) {
                val receipt = DeskReceipt(request, key, permission)
                mutable.update { it.copy(receipts = it.receipts + (key to receipt)) }
                scope.launch {
                    delay(5000)
                    mutable.update { if (it.receipts[key] == receipt) it.copy(receipts = it.receipts - key) else it }
                }
            }
        }
        if (reply?.reason == "busy") return DeskOutcome(false, reason = "busy")
        if (reply != null && hand != null) requests.remove(fingerprint)
        if (reply != null && (reply.ok || reply.reason == "pending_gone")) {
            requests.remove(fingerprint)
            if (same && !(reply.ok && say.option.startsWith("nav:"))) away(qid)
            return DeskOutcome(reply.ok, if (reply.ok) reply.data.string("text") else if (card.kind == "approval") "" else reply.words.ifBlank { "这个问题已经处理过了" }, reply.reason, permission = permission)
        }
        if (same && reply?.reason == "pending_changed") {
            val fresh = reply.data.optJSONObject("card")?.let(::parseDeskCard)
            if (fresh != null && fresh.qid.isNotBlank() && fresh.id.isNotBlank() && (fresh.qid == qid || state.value.book.live[key]?.cards?.none { it.qid == fresh.qid } == true)) mutable.update { now ->
                val live = now.book.live[key] ?: return@update now
                val cards = live.cards.map { if (it.qid == qid && it.id == card.id) fresh else it }
                now.copy(book = now.book.copy(live = now.book.live + (key to live.copy(cards = cards))))
            }
        }
        return DeskOutcome(false, reply?.words?.ifBlank { null } ?: "没收到回执，再点一次确认", reply?.reason ?: "offline", permission = permission)
    }
    private fun clearSending(qid: String) {
        mutable.update { it.copy(clicks = it.clicks.copy(sending = it.clicks.sending - qid)) }
    }
    suspend fun undo(receipt: DeskReceipt): DeskOutcome {
        val key = receipt.key
        val was = receipt.permission.was
        val s = state.value
        if (!front || s.down || was.isBlank() || s.receipts[key] != receipt ||
            s.record(key)?.pick("permission")?.value != receipt.permission.pick.value) return DeskOutcome(false)
        val label = s.choices(key)?.permissions?.find { it.value == was }?.label ?: was
        return set(key, mapOf("permission" to DeskPick(was, label))).await()
    }
    private fun away(qid: String) {
        val mine = ++number
        mutable.update { it.copy(clicks = it.clicks.copy(answered = it.clicks.answered + (qid to mine))) }
        scope.launch { delay(HoldAnswerMs); mutable.update { if (it.clicks.answered[qid] == mine) it.copy(clicks = it.clicks.copy(answered = it.clicks.answered - qid)) else it } }
    }

    /**
     * Model, effort, speed, permission. Shown at the tap, taken back with the reason when the assistant does not take it. Of
     * several quick taps the last one counts. It is carried out in this order; a message waits for it ([settled]).
     */
    fun set(key: String, choice: Map<String, DeskPick>, confirmed: Boolean = false): Deferred<DeskOutcome> {
        val mine = ++number; val target = device; val owner = binding
        if ("permission" in choice) mutable.update { it.copy(receipts = it.receipts - key) }
        mutable.update { s -> s.copy(clicks = s.clicks.copy(picked = s.clicks.picked + (key to s.clicks.picked[key].orEmpty() + choice.mapValues { DeskClicks.Picked(it.value.value, it.value.label, mine) }))) }
        fun drop() = mutable.update { s ->
            val left = s.clicks.picked[key].orEmpty().filterNot { (what, p) -> what in choice && p.number == mine }
            s.copy(clicks = s.clicks.copy(picked = if (left.isEmpty()) s.clicks.picked - key else s.clicks.picked + (key to left)))
        }
        val before = settling[key]?.toList().orEmpty()
        val job = scope.async {
            before.joinAll()          // one after the other: two of them on the way at once could arrive the wrong way round
            if (binding != owner) return@async DeskOutcome(false)
            val now = state.value.clicks.picked[key].orEmpty()
            if (before.isNotEmpty() && choice.keys.all { (now[it]?.number ?: 0) > mine }) return@async DeskOutcome(true)      // chosen again meanwhile
            val body = JSONObject().put("key", key); choice.forEach { (what, pick) -> body.put(what, pick.value) }
            if (confirmed) body.put("confirmed", true)
            val reply = post("set", body, target)
            if (binding != owner) return@async DeskOutcome(false)
            if (reply?.ok == true) {
                // Taken: the record says so with the next push; until it is here the tap stands.
                scope.launch { delay(HoldSetMs); drop() }
                return@async DeskOutcome(true, moment = reply.data.string("when"))
            }
            drop()
            if (reply?.reason == "choices_changed") askChoices(key, true)
            DeskOutcome(false, reply?.words?.ifBlank { null } ?: if (reply == null) "和电脑断开了，没换成" else "没换成，再点一次试试", reply?.reason ?: "offline")
        }
        settling.getOrPut(key) { mutableSetOf() }.add(job)
        job.invokeOnCompletion { settling[key]?.remove(job) }
        return job
    }
    /** Before a message goes out: every choice made in this conversation has arrived. */
    suspend fun settled(key: String) { settling[key]?.toList()?.joinAll() }

    suspend fun stop(key: String, expectedTurn: String? = null): DeskOutcome {
        val s = state.value
        val rec = s.record(key) ?: return DeskOutcome(false)
        if (!front || s.down) return DeskOutcome(false, "和电脑断开了")
        if (rec.unverified || rec.stopUnconfirmed || !rec.works || !rec.canStop || rec.stopping || expectedTurn != null && rec.turn != expectedTurn) return DeskOutcome(false)
        val owner = binding
        val mine = ++number
        fun back() = mutable.update { if (it.clicks.halted[key] == mine) it.copy(clicks = it.clicks.copy(halted = it.clicks.halted - key)) else it }
        mutable.update { it.copy(clicks = it.clicks.copy(halted = it.clicks.halted + (key to mine))) }
        val reply = try { post("stop", JSONObject().put("key", key).apply {
            if (rec.supportsTurnStop) put("turn", rec.turn)
        }, s.device) }
        catch (e: CancellationException) { back(); throw e }
        if (owner != binding) return DeskOutcome(false)
        if (reply?.ok == true) {
            scope.launch { delay(HoldStopMs); back() }
            return DeskOutcome(true, moment = reply.data.string("how"))
        }
        back()
        if ((reply == null || reply.status in setOf(502, 503, 504)) &&
            state.value.book.live[key]?.let { it.turn == rec.turn && it.active && !it.stopping } == true) {
            mutable.update { it.copy(uncertainStops = it.uncertainStops + (key to rec.turn)) }
            if (front) connect()
        }
        return DeskOutcome(false, if (reply == null) "和电脑断开了，停止结果待确认" else reply.words.ifBlank { "没停下来，再点一次试试" }, reply?.reason ?: "offline")
    }
    /** Words the assistant has not taken in: give them to it now, or take them back. Left-over ones are sent by the computer itself. */
    suspend fun queued(key: String, id: String, now: Boolean): DeskOutcome {
        val s = state.value
        if (!front || s.down) return DeskOutcome(false, "和电脑断开了")
        val item = key to id
        if (!queueActions.add(item)) return DeskOutcome(false)
        val owner = binding
        val reply = try { post("queue", JSONObject().put("key", key).put("id", id).put("do", if (now) "now" else "drop"), s.device) }
        finally { if (owner == binding) queueActions.remove(item) }
        if (owner != binding) return DeskOutcome(false)
        return if (reply?.ok == true) DeskOutcome(true, rid = reply.data.string("rid"))
        else DeskOutcome(false, if (reply == null) "和电脑断开了" else reply.words.ifBlank { "没办成，再点一次试试" }, reply?.reason ?: "offline")
    }
    /** A message is about to go out, or somebody begins to write: what takes long is made ready meanwhile. */
    fun warm(key: String) {
        if (key.isEmpty() || !state.value.on || mono() - (warmed[key] ?: -WarmEveryMs) < WarmEveryMs) return
        warmed[key] = mono(); tellQuietly("warm", JSONObject().put("key", key))
    }

    // -------------------------------------------------------------------------------------------- what can be chosen
    /** Asked for in the background; what is known shows meanwhile ([DeskState.choices]). */
    fun askChoices(key: String, fresh: Boolean = false) {
        if (key.isEmpty() || !state.value.on || !fresh && mono() - (asked[key] ?: -ChoicesEveryMs) < ChoicesEveryMs) return
        asked[key] = mono(); val target = device
        scope.launch {
            val reply = ask("choices", mapOf("key" to key), target = target)
            if (reply?.ok != true) { asked.remove(key); return@launch }
            val have = parseDeskChoices(reply.data); val app = "app:" + key.substringBefore(':')
            mutable.update { if (it.device == target) it.copy(menus = it.menus + (key to have) + if (app in it.menus) emptyMap() else mapOf(app to have)) else it }
        }
    }

    // -------------------------------------------------------------------------------------------- rows
    suspend fun pin(id: String, on: Boolean): DeskOutcome = simply("pin", JSONObject().put("id", id).put("on", on))
    suspend fun name(id: String, name: String): DeskOutcome = simply("name", JSONObject().put("id", id).put("name", name))
    private suspend fun simply(route: String, body: JSONObject): DeskOutcome {
        val reply = post(route, body)
        return if (reply?.ok == true) DeskOutcome(true) else DeskOutcome(false, if (reply == null) "和电脑断开了" else reply.words.ifBlank { "没办成，再点一次试试" }, reply?.reason ?: "offline")
    }
    /** All conversations of a row, the newest first (a row itself carries at most eight). null: not to be had. */
    suspend fun thing(id: String): List<DeskItem>? = ask("thing", mapOf("id" to id))?.takeIf { it.ok }?.data?.rows("items") { it }?.mapNotNull(::parseDeskItem)

    /** Search the full desktop index for older titles and models, even when their row is not loaded. */
    internal suspend fun searchIndex(query: String): List<Chat> {
        val term = query.trim().take(200)
        if (term.isEmpty()) return emptyList()
        val owner = binding
        val reply = ask("find", mapOf("q" to term, "limit" to "100")) ?: return emptyList()
        if (!reply.ok || owner != binding) return emptyList()
        return parseIndexMatches(reply.data, term)
    }

    companion object {
        const val FirstRows = 40; const val MoreRows = 40
        private val Retry = longArrayOf(300, 600, 1200, 2400, 5000)
        private const val LateMs = 1500L; private const val DownMs = 3000L; private const val RestMs = 1500L
        private const val HoldAnswerMs = 8000L; private const val HoldSetMs = 1500L; private const val HoldStopMs = 4000L
        private const val WarmEveryMs = 45_000L; private const val ChoicesEveryMs = 5000L
    }
}
