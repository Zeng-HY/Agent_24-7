package com.pocketagentdesk.teleply

import java.util.Calendar
import org.json.JSONArray
import org.json.JSONObject

/*
 * What is going on on the computer, the way its own pages have it since 遥应二代 (docs/desk-v2/contract.md): one record per
 * conversation, one row per thing, both pushed by the computer. Nothing in this file asks for anything or draws anything.
 * An older computer has none of it; the app then goes the way it always went.
 */

/** One of model, effort, speed, permission. [moment]: from when it counts — now, step (the next step) or next (the next message). */
data class DeskPick(val value: String, val label: String, val moment: String = "now")
data class DeskOption(val key: String, val label: String, val description: String = "", val danger: Boolean = false, val selected: Boolean = false)
data class DeskQuestion(
    val id: String, val header: String = "", val text: String = "", val options: List<DeskOption> = emptyList(),
    val multi: Boolean = false, val freeText: Boolean = false, val secret: Boolean = false,
)
data class DeskHand(val value: String, val label: String, val confirm: Boolean, val optionKey: String)
data class DeskPermission(val pick: DeskPick, val was: String)
data class DeskReceipt(val id: String, val key: String, val permission: DeskPermission)

/**
 * A question, an approval or a finished plan. [qid] is the question itself; [id] this very wording of it, sent back with an
 * answer so that nobody answers something he did not read. [skip]: the assistant went on without an answer and is done; with
 * these words the question is put away. [sending]: the option on its way from this phone.
 */
data class DeskCard(
    val id: String, val qid: String, val app: String = "", val kind: String = "question", val title: String = "", val body: String = "",
    val detail: String = "", val cwd: String = "", val questions: List<DeskQuestion> = emptyList(), val nav: List<DeskOption> = emptyList(),
    val progress: String = "", val textWhere: String = "none", val answerable: Boolean = true, val since: Long = 0, val again: Boolean = false,
    val skip: String = "", val sending: String = "", val hand: DeskHand? = null,
)
data class DeskStep(val text: String, val state: String, val reportedAt: Long = 0)
data class DeskPlan(val done: Int, val total: Int, val items: List<DeskStep> = emptyList()) {
    val count: StepCount get() = if (items.isEmpty()) StepCount(minOf(done, total), 0, 0, if (done < total) done + 1 else 0, total) else stepCount(items.map { it.state })
}
/** How far a plan is: steps finished, left out, gone wrong, and the one it is at, from 1 (0: none is left). [begun]: at least one was taken up. */
data class StepCount(val done: Int, val skipped: Int, val failed: Int, val at: Int, val total: Int, val begun: Boolean = true) {
    /** 「3/5」: at the third of five. */
    val short: String get() = "${if (at > 0) at else total}/$total"
    /** 「做完 2 步，跳过 1 步，正在做第 4 步」. [working]: the assistant is at it; once it is not, nothing is said to be going on. */
    fun words(working: Boolean): String = listOfNotNull(
        if (done == total) "$total 步都做完了" else if (done > 0) "做完 $done 步" else null, if (skipped > 0) "跳过 $skipped 步" else null, if (failed > 0) "没做成 $failed 步" else null,
        if (working && at > 0) "正在做第 $at 步" else null,
    ).joinToString("，").ifEmpty { if (begun) "一步都没做完" else "还没开始" }
}
/** [states] as the record has them (done, now, todo, skipped, failed), or as the conversation's own card does (completed, in_progress, pending …). */
fun stepCount(states: List<String>): StepCount {
    val all = states.map(::stepState); val now = all.indexOf("now")
    return StepCount(all.count { it == "done" }, all.count { it == "skipped" }, all.count { it == "failed" }, if (now >= 0) now + 1 else all.indexOf("todo") + 1, all.size, all.any { it != "todo" })
}
fun stepState(state: String): String = when (state) { "done", "completed" -> "done"; "now", "in_progress" -> "now"; "skipped", "failed" -> state; else -> "todo" }
/** What a step's mark means, for a screen reader and beside a step that was left out or went wrong. [working]: the turn is under way. */
fun stepWord(state: String, working: Boolean = true): String = when (stepState(state)) { "done" -> "做完了"; "now" -> if (working) "正在做" else "做到一半"; "skipped" -> "跳过了"; "failed" -> "没做成"; else -> "还没做" }
/** Words the assistant has not taken in yet. [moment]: step (it reads them in this turn), after (when the turn is over), held (left over from a stopped turn). */
data class DeskQueued(val id: String, val rid: String, val text: String, val moment: String, val why: String = "", val can: Set<String> = emptySet())
/** [n] is the position in the wire array, even when a malformed entry before it was dropped.
 * [open] is desktop permission. The phone needs an ID supplied with this answer or in its conversation's file list. */
data class DeskMade(
    val name: String, val path: String, val kind: String, val size: Long = 0, val open: Boolean = false,
    val count: Int = 0, val n: Int = 0,
) {
    val more: Boolean get() = kind == "more"
}

data class DeskRecord(
    val key: String, val app: String, val id: String, val v: Long = 0, val title: String = "", val thing: String = "", val matter: String = "",
    val cwd: String = "", val folder: String = "", val turn: String = "", val state: String = "idle", val started: Long = 0, val ended: Long = 0,
    val step: String = "", val plan: DeskPlan? = null, val latest: String = "", val cards: List<DeskCard> = emptyList(),
    val canStop: Boolean = true, val stopping: Boolean = false, val set: Map<String, DeskPick> = emptyMap(), val want: Map<String, DeskPick> = emptyMap(),
    val queue: List<DeskQueued> = emptyList(), val seen: Boolean = true, val made: List<DeskMade> = emptyList(),
    val unverified: Boolean = false, val stopUnconfirmed: Boolean = false, val verifiedAt: Long = 0,
    val supportsTurnStop: Boolean = false,
) {
    val active: Boolean get() = state == "waiting" || state == "running"
    /** It is over, and something about it waits for a word: a finished plan, a question it went on without. */
    val rests: Boolean get() = state == "waiting" && ended > 0
    /** Words sent now reach a turn that runs. */
    val works: Boolean get() = active && !rests
    /** What was chosen last, whether the assistant has it already or not. */
    fun pick(what: String): DeskPick? = want[what] ?: set[what]
}
data class DeskItem(val key: String, val app: String, val title: String = "", val matter: String = "", val at: Long = 0, val line: String = "",
    val created: Long = 0, val folder: String = "", val model: String = "", val effort: String = "",
    val oldNames: List<String> = emptyList(), val parent: String = "", val by: String = "", val kind: String = "",
) {
    val id: String get() = key.substringAfter(':')
}
/** [rank] keeps the three parts of the list apart: what waits, what is pinned, the rest. [items]: the first eight, the most urgent first. */
data class DeskRow(val id: String, val kind: String, val name: String, val pinned: Boolean, val rank: Int, val at: Long, val count: Int, val items: List<DeskItem>) {
    /** Its place on the screen: a new name gives a row another id, but the conversation in it is the same. */
    val place: String get() = if (count == 1 && items.size == 1) items[0].key else id
}
data class DeskFrame(val name: String, val data: JSONObject)
/** The computer's answer to one request, a refusal too: why it refused is part of the answer. */
data class DeskReply(val status: Int, val data: JSONObject = JSONObject()) {
    val ok: Boolean get() = status in 200..299
    val reason: String get() = data.string("reason_code")
    val words: String get() = data.string("error")
}
/** What an older computer says about an address it does not have (remote.py). */
const val MissingRoute = "没有这个地址"

// ---------------------------------------------------------------------------------------------------------- reading it

private fun JSONObject.objects(key: String): List<JSONObject> = rows(key) { it }
private fun JSONArray.strings(): List<String> = (0 until length()).mapNotNull { opt(it) as? String }
private fun JSONObject.picks(key: String): Map<String, DeskPick> = optJSONObject(key)?.let { all ->
    buildMap { for (what in all.keys()) all.optJSONObject(what)?.let { p -> if (p.string("value").isNotEmpty()) put(what, DeskPick(p.string("value"), p.string("label").ifBlank { p.string("value") }, p.string("when").ifBlank { "now" })) } }
}.orEmpty()

private fun parseDeskOption(j: JSONObject) = DeskOption(j.string("key"), j.string("label"), j.string("description"), j.optBoolean("danger") || j.optBoolean("remembers"), j.optBoolean("selected"))
private fun parseHand(j: JSONObject): DeskHand? {
    val hand = j.optJSONObject("hand") ?: return null
    if (j.string("kind") != "approval" || !j.optBoolean("answerable")) return null
    val question = j.objects("questions").singleOrNull() ?: return null
    if (question.optBoolean("multi") || question.optBoolean("secret")) return null
    val key = hand.opt("option_key") as? String ?: return null
    val once = question.objects("options").singleOrNull { it.opt("key") == key } ?: return null
    if (once.optBoolean("remembers") || once.optBoolean("danger")) return null
    return DeskHand(hand.opt("value") as? String ?: return null, hand.opt("label") as? String ?: return null,
        hand.opt("confirm") as? Boolean ?: return null, key)
        .takeIf { it.value.isNotBlank() && it.label.isNotBlank() && key.isNotBlank() }
}

internal fun DeskReply.permission(): DeskPermission? {
    val p = data.optJSONObject("permission") ?: return null
    val label = p.opt("label") as? String ?: return null
    val value = p.opt("value") as? String ?: return null
    if (label.isBlank() || value.isBlank()) return null
    return DeskPermission(DeskPick(value, label, p.string("when")), p.opt("was") as? String ?: "")
}

fun parseDeskCard(j: JSONObject): DeskCard = DeskCard(
    id = j.string("id"), qid = j.string("qid"), app = j.string("app"), kind = j.string("kind").ifBlank { "question" }, title = j.string("title"),
    body = j.string("body"), detail = j.string("detail"), cwd = j.string("cwd"),
    questions = j.objects("questions").map { q -> DeskQuestion(q.string("id"), q.string("header"), q.string("text"), q.objects("options").map(::parseDeskOption),
        q.optBoolean("multi"), q.optBoolean("allow_free_text"), q.optBoolean("secret")) },
    nav = j.objects("nav").map(::parseDeskOption), progress = j.string("progress"), textWhere = j.string("free_text_where").ifBlank { "none" },
    answerable = j.optBoolean("answerable", true), since = j.optLong("since"), again = j.optBoolean("again"),
    skip = j.string("skip"), hand = parseHand(j),
)
private fun JSONArray.madeFiles(): List<DeskMade> = buildList {
    for (n in 0 until length()) {
        val row = optJSONObject(n) ?: continue
        val name = row.opt("name") as? String ?: continue
        val path = row.opt("path") as? String ?: continue
        val kind = row.opt("kind") as? String ?: continue
        if (name.isBlank() || path.isBlank() || kind.isBlank()) continue
        if (kind == "more") {
            val count = row.optInt("count")
            if (count > 0) add(DeskMade(name, path, kind, count = count, n = n))
            break
        }
        if (size < 5) add(DeskMade(name, path, kind, row.optLong("size").coerceAtLeast(0), row.optBoolean("open"), n = n))
    }
}

fun parseDeskRecord(j: JSONObject): DeskRecord? {
    val key = j.string("key"); val app = j.string("app").ifBlank { key.substringBefore(':', "") }
    if (':' !in key || app.isBlank()) return null
    return DeskRecord(
        key = key, app = app, id = j.string("id").ifBlank { key.substringAfter(':') }, v = j.optLong("v"), title = j.string("title"), thing = j.string("object"), matter = j.string("matter"),
        cwd = j.string("cwd"), folder = j.string("folder"), turn = j.string("turn"), state = j.string("state").ifBlank { "idle" }, started = j.optLong("started"), ended = j.optLong("ended"),
        step = j.string("step"), latest = j.string("latest"),
        plan = j.optJSONObject("plan")?.let { p -> DeskPlan(p.optInt("done"), p.optInt("total"), p.objects("items").map { DeskStep(it.string("text"), it.string("state"), it.optLong("reported_at")) }) }?.takeIf { it.total > 0 },
        cards = j.objects("cards").map(::parseDeskCard).filter { it.qid.isNotBlank() },
        canStop = j.optBoolean("can_stop", true), stopping = j.optBoolean("stopping"), set = j.picks("set"), want = j.picks("want"),
        queue = j.objects("queue").map { q -> DeskQueued(q.string("id"), q.string("rid"), q.string("text"), q.string("when").ifBlank { "after" }, q.string("why"), q.optJSONArray("can")?.strings().orEmpty().toSet()) },
        unverified = j.optBoolean("unverified"), stopUnconfirmed = j.optBoolean("stop_unconfirmed"),
        verifiedAt = j.optLong("verified_at"), supportsTurnStop = j.has("stop_unconfirmed") || j.has("verified_at"),
        seen = j.optBoolean("seen", true), made = j.optJSONArray("made")?.madeFiles().orEmpty(),
    )
}
fun parseDeskItem(j: JSONObject): DeskItem? = j.string("key").takeIf { ':' in it }?.let { key ->
    DeskItem(key, j.string("app").ifBlank { key.substringBefore(':') }, j.string("title"), j.string("matter"), j.optLong("at"), j.string("line"),
        j.optLong("created"), j.string("folder"), j.string("model"), j.string("effort"), j.optJSONArray("old_names")?.strings().orEmpty(),
        j.string("parent"), j.string("by"), j.string("kind"))
}
fun parseDeskRow(j: JSONObject): DeskRow? {
    val items = j.objects("items").mapNotNull(::parseDeskItem)
    if (j.string("id").isBlank() || items.isEmpty()) return null
    return DeskRow(j.string("id"), j.string("kind"), j.string("name"), j.optBoolean("pinned"), j.optInt("rank", 2), j.optLong("at"), maxOf(j.optInt("count"), items.size), items)
}

/** Everything the computer pushed, as one value; [take] makes the next one. [offset]: the computer's clock minus this phone's. */
data class DeskBook(
    val run: String = "", val seq: Long = 0, val offset: Long = 0, val ready: Boolean = false, val live: Map<String, DeskRecord> = emptyMap(),
    val rows: Map<String, DeskRow> = emptyMap(), val order: List<String> = emptyList(), val more: Boolean = false,
) {
    /**
     * [own]: this phone's clock now. [open]: the conversation on the screen; after a restart of the service it keeps its
     * buttons until the service has read it again (which it does as soon as it is asked to look).
     */
    fun take(frame: DeskFrame, own: Long, open: String = ""): DeskBook {
        val f = frame.data
        val offset = if (f.has("now")) f.optLong("now") - own else offset
        return when (frame.name) {
            "snapshot" -> {
                val same = ready && f.string("run") == run
                val now = LinkedHashMap<String, DeskRecord>()
                for (rec in f.rows("live") { it }.mapNotNull(::parseDeskRecord)) now[rec.key] = live[rec.key]?.takeIf { same && it.v == rec.v } ?: rec
                live[open]?.takeIf { ready && !same && open !in now && !it.active }?.let { now[open] = it.copy(v = -1) }
                val listed = f.has("rows")
                val rows = if (listed) f.rows("rows") { it }.mapNotNull(::parseDeskRow).associateBy { it.id } else rows
                DeskBook(f.string("run"), f.optLong("seq"), offset, true, now, rows, if (listed) f.optJSONArray("order")?.strings().orEmpty() else order, if (listed) f.optBoolean("more") else more)
            }
            "change" -> {
                if (!ready || f.optLong("seq") < seq) return this
                val now = LinkedHashMap(live)
                for (rec in f.rows("put") { it }.mapNotNull(::parseDeskRecord)) if ((now[rec.key]?.v ?: Long.MIN_VALUE) < rec.v) now[rec.key] = rec
                f.optJSONArray("gone")?.strings()?.forEach(now::remove)
                val rows = if (!f.has("rows") && !f.has("rows_gone")) rows else LinkedHashMap(rows).apply {
                    for (row in f.rows("rows") { it }.mapNotNull(::parseDeskRow)) put(row.id, row)
                    f.optJSONArray("rows_gone")?.strings()?.forEach(::remove)
                }
                copy(seq = f.optLong("seq"), offset = offset, live = now, rows = rows, order = f.optJSONArray("order")?.strings() ?: order, more = if (f.has("more")) f.optBoolean("more") else more)
            }
            else -> copy(offset = offset)
        }
    }
    fun list(): List<DeskRow> = order.mapNotNull(rows::get)
    /** They go on, or are over and were looked at: whatever a notice said of them is old news. */
    fun past(): Set<String> = live.values.filter { it.state != "waiting" && it.seen }.mapTo(HashSet()) { it.key }
}

/**
 * What was tapped on this phone and is not in the records yet. It shows at once and goes when the record says it, or when it
 * failed. The numbers tell a newer tap from an older one, so that the end of an old one never takes away the new one.
 */
data class DeskClicks(
    val answered: Map<String, Int> = emptyMap(), val sending: Map<String, String> = emptyMap(),
    val picked: Map<String, Map<String, Picked>> = emptyMap(), val halted: Map<String, Int> = emptyMap(), val seen: Set<String> = emptySet(),
) {
    data class Picked(val value: String, val label: String, val number: Int)

    /** The computer's record came: what it says itself needs no help any more. */
    fun follow(rec: DeskRecord, previous: DeskRecord? = null): DeskClicks {
        val again = rec.cards.filter { card ->
            card.again || card.qid in answered && previous?.cards?.none { it.qid == card.qid && it.id == card.id } == true
        }.map { it.qid }.toSet()
        val left = picked[rec.key]?.filterNot { (what, p) -> rec.pick(what)?.value == p.value }
        return copy(
            answered = if (again.isEmpty()) answered else answered - again,
            halted = if (rec.stopping || rec.stopUnconfirmed || !rec.works || previous != null && previous.turn != rec.turn) halted - rec.key else halted,
            picked = if (left == null) picked else if (left.isEmpty()) picked - rec.key else picked + (rec.key to left),
            seen = if (rec.seen || rec.active) seen - rec.key else seen,
        )
    }

    /** The record as this phone shows it. The same object when nothing was tapped, so that a list need not draw it anew. */
    fun over(rec: DeskRecord, open: String = ""): DeskRecord {
        val mine = picked[rec.key].orEmpty(); val stop = rec.key in halted && rec.works && !rec.stopping
        val touched = rec.cards.any { it.qid in answered || it.qid in sending }
        val looked = !rec.seen && (rec.key == open || rec.key in seen)
        if (mine.isEmpty() && !stop && !touched && !looked) return rec
        val cards = if (!touched) rec.cards else rec.cards.filter { it.qid !in answered }.map { c -> sending[c.qid]?.let { c.copy(sending = it) } ?: c }
        val answeredAll = rec.state == "waiting" && cards.isEmpty() && rec.cards.isNotEmpty()
        return rec.copy(
            cards = cards, stopping = rec.stopping || stop, seen = rec.seen || looked,
            state = if (answeredAll) (if (rec.rests) "done" else "running") else rec.state, step = if (answeredAll) "" else rec.step,
            want = if (mine.isEmpty()) rec.want else rec.want + mine.mapValues { (what, p) -> DeskPick(p.value, p.label, rec.want[what]?.moment ?: "now") },
        )
    }
}

// ---------------------------------------------------------------------------------------------------- what can be chosen

data class DeskValue(val value: String, val label: String, val hint: String = "", val danger: Boolean = false, val moment: String = "")
data class DeskModel(val value: String, val label: String, val hint: String = "", val efforts: List<DeskValue> = emptyList(), val effort: String = "", val speeds: List<DeskValue> = emptyList())
/** GET /api/desk/choices. [whenIs]: from when a change of model, effort, speed or permission counts. [steer]: now, step or after — when it reads words sent while it works. */
data class DeskChoices(
    val app: String = "", val models: List<DeskModel> = emptyList(), val model: String = "", val effort: String = "", val speed: String = "",
    val permissions: List<DeskValue> = emptyList(), val permission: String = "", val whenIs: Map<String, String> = emptyMap(), val steer: String = "",
)
fun parseDeskChoices(j: JSONObject): DeskChoices {
    fun values(o: JSONObject, key: String) = o.objects(key).filter { it.string("value").isNotEmpty() }
        .map { DeskValue(it.string("value"), it.string("label").ifBlank { it.string("value") }, it.string("hint"), it.optBoolean("danger"), it.string("when")) }
    val model = j.optJSONObject("model") ?: JSONObject(); val permission = j.optJSONObject("permission") ?: JSONObject()
    return DeskChoices(
        app = j.string("app"), model = model.string("now"), effort = j.optJSONObject("effort")?.string("now").orEmpty(), speed = j.optJSONObject("speed")?.string("now").orEmpty(),
        models = model.objects("options").filter { it.string("value").isNotEmpty() }.map { m ->
            DeskModel(m.string("value"), m.string("label").ifBlank { m.string("value") }, m.string("hint"), lowFirst(values(m, "efforts")) { it.value }, m.string("effort"), values(m, "speeds")) },
        permissions = values(permission, "options"), permission = permission.string("now"),
        whenIs = j.optJSONObject("when")?.let { w -> buildMap { for (k in w.keys()) put(k, w.string(k)) } }.orEmpty(), steer = j.string("steer"),
    )
}
/** The vendor's ordinary speed: always this value, and never worth a word on a button. */
const val PlainSpeed = "standard"
/** Another model with what goes with it: the same effort if it has it, else its own; back to the ordinary speed if it has no other. */
fun DeskChoices.whole(model: DeskModel, effort: String?, speed: String?): Map<String, DeskPick> = buildMap {
    put("model", DeskPick(model.value, model.label))
    (model.efforts.firstOrNull { it.value == effort } ?: model.efforts.firstOrNull { it.value == model.effort } ?: model.efforts.firstOrNull())?.let { put("effort", DeskPick(it.value, it.label)) }
    if (!speed.isNullOrEmpty() && speed != PlainSpeed && model.speeds.none { it.value == speed }) put("speed", DeskPick(PlainSpeed, "标准"))
}

// ------------------------------------------------------------------------------------------------------- words and times

/** The words and times the computer's pages use (static/desk-ui.js), so that both screens say the same. */
object DeskWords {
    const val Waiting = "wait"; const val Running = "run"; const val New = "new"
    private val Over = setOf("done", "failed", "stopped")
    private val order = mapOf(Waiting to 0, Running to 2, New to 3, "" to 4)

    /** wait, run, new (over and nobody looked at it yet) or "". */
    fun kind(rec: DeskRecord?): String = when {
        rec == null -> ""
        rec.state == "waiting" -> Waiting
        rec.state == "running" -> Running
        rec.state in Over && !rec.seen -> New
        else -> ""
    }
    fun oneLine(text: String): String = text.replace(Regex("\\s+"), " ").trim()
    fun question(card: DeskCard): String {
        val title = oneLine(card.title)
        val prompt = if (card.app == "antigravity") card.questions.firstOrNull() else card.questions.singleOrNull()
        if (card.kind == "question" && prompt?.secret == true) return title.ifBlank { "有问题要问你" }
        val body = oneLine(prompt?.text?.ifBlank { null } ?: card.body)
        if (card.kind != "approval") return body.ifEmpty { title }
        val all = oneLine(card.detail); val what = if (all.length > 160) all.take(160) + "…" else all
        return title + if (what.isNotEmpty()) "：$what" else if (body.isNotEmpty() && body != title) "：$body" else ""
    }
    /** The question in one line; for one that is only left over, that the work is done all the same. */
    fun asks(card: DeskCard): String = (if (card.skip.isEmpty()) "" else "做完了，问你：") + question(card)
    /**
     * The bar above the input while a turn runs or waits: what it does now, and beside it which step that is and how long it has
     * been at it. [unfolded]: every step stands below, so here is how many are done and which one it is at.
     */
    fun pill(rec: DeskRecord, assistant: String, unfolded: Boolean, now: Long): Pair<String, String> {
        if (rec.stopping) return "正在停下" to ""
        val count = rec.plan?.count; val spent = if (rec.started > 0) span(now - rec.started) else ""
        val asks = rec.state == "waiting"
        val words = if (unfolded && count != null) count.words(!asks) else if (asks) "$assistant 在等你回答" else rec.step.ifBlank { "$assistant 在做" }
        return words to listOf(if (count == null) "" else if (unfolded) "共 ${count.total} 步" else count.short, spent).filter(String::isNotEmpty).joinToString(" · ")
    }
    fun line(rec: DeskRecord?, item: DeskItem? = null): String = when {
        kind(rec) == Waiting -> rec!!.cards.firstOrNull()?.let(::asks) ?: "在等你回答"
        kind(rec) == Running -> if (rec!!.stopping) "正在停下" else rec.step.ifBlank { "收到了，正在做" }
        rec?.state == "failed" -> "没做成" + if (rec.latest.isNotBlank()) "：${rec.latest}" else ""
        rec?.state == "stopped" -> rec.latest.ifBlank { "停下了" }
        else -> rec?.latest.orEmpty().ifBlank { item?.line.orEmpty() }
    }
    fun span(ms: Long): String {
        val minutes = ms / 60_000
        return when { minutes < 1 -> ""; minutes < 60 -> "$minutes 分钟"; minutes < 1440 -> "${minutes / 60} 小时"; else -> "${minutes / 1440} 天" }
    }
    fun clock(at: Long, now: Long): String {
        if (at <= 0) return ""
        if (now - at < 60_000) return "刚刚"
        val d = Calendar.getInstance().apply { timeInMillis = at }; val t = Calendar.getInstance().apply { timeInMillis = now }
        fun day(c: Calendar) = (c.clone() as Calendar).apply { set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0) }.timeInMillis
        val days = Math.round((day(t) - day(d)) / 86_400_000.0)
        return when {
            days <= 0 -> "%d:%02d".format(d.get(Calendar.HOUR_OF_DAY), d.get(Calendar.MINUTE))
            days == 1L -> "昨天"
            else -> (if (d.get(Calendar.YEAR) == t.get(Calendar.YEAR)) "" else "${d.get(Calendar.YEAR)}-") + "${d.get(Calendar.MONTH) + 1}-${d.get(Calendar.DAY_OF_MONTH)}"
        }
    }
    fun time(rec: DeskRecord?, item: DeskItem?, now: Long): String = when (kind(rec)) {
        Waiting -> span(now - minOf(rec!!.cards.minOfOrNull { it.since.takeIf { s -> s > 0 } ?: now } ?: now, now)).let { if (it.isEmpty()) "刚刚" else "等了 $it" }
        Running -> rec!!.plan?.count?.short ?: if (rec.started > 0) span(now - rec.started) else ""
        else -> clock((if (rec != null && rec.state in Over && rec.ended > 0) rec.ended else item?.at) ?: 0, now)
    }
    /** The answers one tap can give, or null: then the conversation has to be opened for it. */
    fun quick(card: DeskCard?): List<DeskOption>? {
        val q = card?.questions?.singleOrNull() ?: return null
        return q.options.takeIf { card.answerable && !q.multi && !q.secret && card.nav.isEmpty() && it.size in 1..6 }
    }
    /** What a row shows: the conversation it is about right now, and at most two more in which something is going on. */
    data class Look(val top: DeskItem, val record: DeskRecord?, val rest: List<Pair<DeskItem, DeskRecord?>>)
    fun look(row: DeskRow, record: (String) -> DeskRecord?): Look {
        val all = row.items.map { it to record(it.key) }.sortedBy { order[kind(it.second)] }      // a stable sort: the computer's order stays
        val top = all.first()
        return Look(top.first, top.second, if (kind(top.second).isEmpty()) emptyList() else all.drop(1).filter { kind(it.second).isNotEmpty() }.take(2))
    }
    /** 「Astra 6.2 · 高 · Fast」: the speed only when it is not the ordinary one. */
    fun model(rec: DeskRecord): String = listOfNotNull(rec.pick("model")?.label, rec.pick("effort")?.label, rec.pick("speed")?.takeIf { it.value != PlainSpeed }?.label).filter(String::isNotBlank).joinToString(" · ")
    fun moment(value: String?): String = when (value) { "step" -> "从下一步开始用"; "next" -> "从下一条消息开始用"; else -> "" }
}
