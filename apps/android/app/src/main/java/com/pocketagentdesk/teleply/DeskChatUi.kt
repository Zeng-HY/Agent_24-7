package com.pocketagentdesk.teleply

import android.os.SystemClock
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.geometry.Rect
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import org.json.JSONArray
import org.json.JSONObject

/** The computer's own record of a conversation, null when it has none (an older computer). Drawn anew only when it changed. */
@Composable
internal fun deskRecordOf(vm: ReaderViewModel, key: ChatKey?): DeskRecord? {
    return androidx.compose.runtime.key(vm, key) {
        val records = remember { vm.desk.state.map { it.recordOf(key) }.distinctUntilChanged() }
        records.collectAsState(remember { vm.desk.state.value.recordOf(key) }).value
    }
}
/** The connection has been broken for some seconds; what stands on the page may be old. */
@Composable
internal fun deskDown(vm: ReaderViewModel): Boolean {
    val down by remember { vm.desk.state.map { it.on && it.down }.distinctUntilChanged() }.collectAsState(false)
    return down
}
/** The progress card of the turn that runs, in the conversation: the last one after the last message of yours. */
internal fun planOfTurn(messages: List<Message>): String? {
    val since = messages.indexOfLast { it.role == "user" }
    return messages.withIndex().lastOrNull { (i, m) -> i > since && m.role == "plan" }?.value?.id
}
/** The finished plan stands in the conversation as a message already: its card need not say it all again. */
internal fun saidAlready(detail: String, messages: List<Message>): Boolean {
    val start = DeskWords.oneLine(detail).take(80)
    return start.length >= 20 && messages.takeLast(6).any { it.role == "assistant" && start in DeskWords.oneLine(it.text) }
}
/** Codex's old question cards without those that wait: these are the computer's own cards now, answered ones can still be changed. */
internal fun answeredOnly(raw: JSONObject): JSONObject = JSONObject().put("questions", JSONArray(raw.rows("questions") { it }.filter { it.string("status") != "pending" && it.string("kind") != "approval" }))
/** The computer has these words in its own list of what waits: they stand there, not as something that failed. */
internal fun keptThere(last: Submission, rec: DeskRecord?, now: Long = System.currentTimeMillis()): Boolean = rec != null && last.action == "send" &&
    (rec.queue.any { it.rid == last.request } || now - last.created < 10_000 && runCatching { JSONObject(last.body).string(SendCodeKey) }.getOrDefault("") in KeptThere)
/** While it works every assistant takes words at once or, with a long press, when the turn is over. */
internal val DeskSendModes = listOf("send", "steer", "queue")
/** The model button: what counts now, and 「∞」 when the next message was set to go on by itself. */
internal fun deskModelWords(rec: DeskRecord, saved: JSONObject): String =
    if (saved.optJSONObject("settings")?.string("effort") != "persistent") DeskWords.model(rec) else rec.pick("model")?.label.orEmpty() + " · " + effortName("persistent")

/** All that stands above the input: the question that waits or the turn that runs, and the words it has not read yet. */
@Composable
internal fun DeskAbove(rec: DeskRecord, s: ReaderState, vm: ReaderViewModel, chat: ComposerState, raw: JSONObject, seen: Boolean, onAsk: () -> Unit, hideStep: Boolean = false) {
    val name = s.catalog.name(rec.app); val now = deskClock(vm.desk, rec)
    var going by remember(rec.key) { mutableStateOf("") }
    var ending by remember(chat.key, rec.turn, chat.control.turn) { mutableStateOf(false) }
    val born = remember(rec.key, rec.turn, rec.stopUnconfirmed, rec.unverified) { SystemClock.uptimeMillis() }
    val halt: () -> Unit = {
        if (SystemClock.uptimeMillis() - born >= DeskDeafMs && vm.openKey(s) == vm.openKey(vm.state.value))
            vm.onDesk { stop(rec.key, rec.turn) }
    }
    // Its card is on the screen: the question is said there and nowhere else, and here stands how far the turn is.
    val down = deskDown(vm)
    val receipts by remember(vm, rec.key) { vm.desk.state.map { it.receipts[rec.key] }.distinctUntilChanged() }.collectAsState(null)
    receipts?.let { receipt ->
        val pick = receipt.permission.pick
        val suffix = when (pick.moment) {
            "next" -> readingLabel("，下一条起", " · next message")
            "step" -> readingLabel("，下一步起", " · next step")
            else -> ""
        }
        val undoLabel = readingLabel("撤销权限更改", "Undo permission change")
        Row(Modifier.padding(bottom = 6.dp).clip(CircleShape).background(LocalTeleply.current.panel)
            .testTag("desk-undo").semantics { liveRegion = LiveRegionMode.Polite }
            .clickable(role = Role.Button, enabled = !down && receipt.permission.was.isNotBlank(), onClickLabel = undoLabel) {
                vm.onDesk { undo(receipt) }
            }.heightIn(min = 48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(pick.label + suffix + if (receipt.permission.was.isNotBlank()) "  ↶" else "", color = LocalTeleply.current.text)
        }
    }
    if (down && (rec.active || rec.stopping) || rec.unverified || rec.stopUnconfirmed) {
        val at = if (rec.verifiedAt > 0) java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(rec.verifiedAt)) else ""
        val words = when {
            rec.stopUnconfirmed -> readingLabel("尚未确认是否停下", "Stop not confirmed")
            at.isNotEmpty() -> readingLabel("$at 之后没有消息", "No update since $at")
            else -> readingLabel("暂时没有消息", "No recent update")
        }
        Row(Modifier.fillMaxWidth().testTag("desk-verify").heightIn(min = 52.dp)
            .clickable(role = Role.Button, onClickLabel = readingLabel("再问一次", "Check again")) { vm.desk.verify(rec.key) }
            .padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(words, color = LocalTeleply.current.muted, modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite })
            Icon(TeleplyIcons.Refresh, null, Modifier.size(40.dp).border(2.dp, LocalTeleply.current.line, CircleShape).padding(9.dp), tint = LocalTeleply.current.muted)
        }
    } else if (rec.state == "stopped") {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            val at = rec.plan?.items.orEmpty().indexOfFirst { stepState(it.state) == "now" } + 1
            Text(if (at > 0) readingLabel("停在第 $at 步", "Stopped at step $at") else readingLabel("停下了", "Stopped"),
                color = LocalTeleply.current.muted, modifier = Modifier.weight(1f))
            val resume = readingLabel("接着做", "Continue")
            if (!down && chat.ready && chat.draft.isBlank() && s.catalog.capsAt(s.app, raw).sendModes.isNotEmpty()) {
                PillButton(resume, {
                    val current = vm.desk.state.value.recordOf(chat.key)
                    if (current?.key == rec.key && current.turn == rec.turn && current.state == "stopped" &&
                        !current.unverified && !current.stopUnconfirmed && !vm.desk.state.value.down &&
                        chat.key == vm.composer.state.value.key && vm.composer.state.value.draft.isBlank()) {
                        vm.composer.replaceDraft(resume)
                        vm.composer.focusInput(resume)
                    }
                }, style = PillStyle.Text)
            }
        }
    } else if (rec.state == "waiting" && !rec.stopping && !(seen && rec.cards.isNotEmpty())) DeskAsk(rec, name, onAsk, vm.workspace::openOnComputer, halt)
    else if (rec.works) {
        val file = remember(s.messages, rec.turn, rec.step, rec.state, rec.stopping) { currentToolFile(s.messages, rec) }
        DeskPill(rec, now, name, halt, file, hideStep)
    }
    val sent = { q: DeskQueued -> chat.submissions.firstOrNull { it.request == q.rid } }
    val canEnd = !down && !rec.unverified && !rec.stopUnconfirmed && rec.works && !rec.stopping && canKillCommand(raw) && !chat.killBusy && rec.queue.any { it.moment == "step" }
    DeskWaiting(rec, going, if (canEnd) ({ ending = true }) else null, chat.killNote, chat.killFailed,
        onNow = { q ->
            going = q.id
            vm.onDesk { queued(rec.key, q.id, true).also { out -> going = ""; if (out.ok && q.moment == "held") sent(q)?.let(vm.composer::dismiss) } }
        },
        onDrop = { q ->
            going = q.id
            vm.onDesk { queued(rec.key, q.id, false).also { out -> going = ""; if (out.ok) vm.takenBack(rec.key, q, sent(q)) } }
        })
    if (ending && canEnd) KillCommandDialog(name, { ending = false; vm.composer.killCommand(rec, chat.control.turn) }) { ending = false }
    LaunchedEffect(canEnd) { if (!canEnd) ending = false }
}

/**
 * Something waits for an answer, and its card is not on the screen: a tap goes there. The square ends the turn instead.
 */
@Composable
private fun DeskAsk(rec: DeskRecord, assistant: String, onAsk: () -> Unit, onOpen: () -> Unit, onStop: () -> Unit) {
    val card = rec.cards.firstOrNull()
    // The question itself comes a moment after the word that one waits: nothing is drawn for that moment.
    var late by remember(rec.key, rec.turn) { mutableStateOf(false) }
    LaunchedEffect(rec.key, card == null) { late = false; if (card == null) { delay(1500); late = true } }
    if (card == null && !late && !rec.canStop) return
    if (card?.kind == "approval") GuideTip("approval", "看清助手要做的事，再点批准。")
    val count = rec.cards.size
    val words = (card?.let(DeskWords::asks) ?: "$assistant 在等你回答") + if (count > 1) "（共 $count 个）" else ""
    val go = if (card == null) "电脑上打开 ›" else "去回答 ›"
    Row(
        Modifier.fillMaxWidth().padding(bottom = 8.dp).heightIn(min = 44.dp).clip(TeleplyShape.AskPill).background(DeskInk)
            .clickable(role = Role.Button, onClick = if (card == null) onOpen else onAsk).padding(start = 14.dp, end = if (rec.canStop) 2.dp else 14.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        DeskDot(DeskWords.Waiting)
        Text(words, style = MaterialTheme.typography.note, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text(go, style = MaterialTheme.typography.note.copy(fontWeight = FontWeight.SemiBold), color = DeskOrange)
        if (rec.works && rec.canStop && !rec.stopping) StopSquare(Color.White, onStop)
    }
}
@Composable
private fun StopSquare(ink: Color, onStop: () -> Unit) = Box(
    Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onStop).semantics { contentDescription = "停下" }, contentAlignment = Alignment.Center,
) { Box(Modifier.size(28.dp).background(ink.copy(alpha = 0.18f), CircleShape), contentAlignment = Alignment.Center) { Box(Modifier.size(10.dp).background(ink, RoundedCornerShape(2.dp))) } }

// ---------------------------------------------------------------------------------------- the pill of a running turn

/**
 * The one card of a running turn, always in the same place above the input: what it does now, which step that is, how long it
 * has been at it, and the square that stops it. A tap unfolds the plan's steps in place. It never comes twice.
 */
@Composable
internal fun DeskPill(rec: DeskRecord, now: Long, assistant: String, onStop: () -> Unit, file: String? = null, hideStep: Boolean = false) {
    val plan = rec.plan
    var open by rememberSaveable(rec.key, rec.turn) { mutableStateOf(false) }
    val unfolded = open && plan != null
    val (words, side) = DeskWords.pill(rec, assistant, unfolded, now); val asks = rec.state == "waiting"
    val p = LocalTeleply.current; val light = p.text
    Column(
        Modifier.fillMaxWidth().padding(bottom = 8.dp).testTag("desk-pill").clip(RoundedCornerShape(24.dp)).background(p.page)
            .then(if (plan != null) Modifier.clickable(role = Role.Button) { open = !open }.semantics { stateDescription = if (unfolded) "已展开" else "已收起" } else Modifier)
            .animateContentSize().padding(start = 14.dp, end = 6.dp),
    ) {
        Row(Modifier.heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (asks && !rec.stopping) DeskDot(DeskWords.Waiting)
            if (!unfolded && !asks && !rec.stopping && (!hideStep || file != null)) CurrentStepMark()
            if (hideStep && plan != null) Icon(if (unfolded) TeleplyIcons.ChevronDown else TeleplyIcons.ChevronRight,
                readingLabel("步骤", "Steps"), modifier = Modifier.size(16.dp), tint = p.muted)
            Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                if (!hideStep || unfolded) Text(words, style = MaterialTheme.typography.bodyMedium, color = light, maxLines = if (unfolded) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis)
                if (file != null && !unfolded) Text(file, color = p.muted, style = MaterialTheme.typography.note, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
            if (side.isNotEmpty()) Text(side, style = MaterialTheme.typography.bodySmall, color = light.copy(alpha = 0.65f), maxLines = 1)
            Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                val track = p.line
                if (plan != null && !rec.stopping || !android.animation.ValueAnimator.areAnimatorsEnabled()) {
                    CircularProgressIndicator(progress = { if (plan == null || rec.stopping) 0.25f else (plan.done.toFloat() / plan.total).coerceIn(0f, 1f) },
                        modifier = Modifier.size(44.dp), color = ReadingGold, strokeWidth = 2.dp, trackColor = track)
                } else CircularProgressIndicator(Modifier.size(44.dp), color = ReadingGold, strokeWidth = 2.dp, trackColor = track)
                if (!rec.stopping && rec.canStop) StopSquare(light, onStop)
                else Icon(if (rec.stopping) TeleplyIcons.Stop else TeleplyIcons.Clock, null, tint = light, modifier = Modifier.size(18.dp))
            }
        }
        if (unfolded) Column(Modifier.heightIn(max = 260.dp).verticalScroll(rememberScrollState()).padding(end = 8.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (step in plan!!.items) Row(Modifier.fillMaxWidth().heightIn(min = 40.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                val state = stepState(step.state); val here = state == "now"; val odd = state == "skipped" || state == "failed"
                val ink = if (state == "failed") p.error else light.copy(alpha = if (here) 1f else 0.7f)
                Box(Modifier.size(24.dp).semantics { contentDescription = stepWord(state) }, contentAlignment = Alignment.Center) {
                    when (state) {
                        "now" -> CurrentStepMark()
                        "done" -> Icon(TeleplyIcons.Check, contentDescription = null, tint = light.copy(alpha = 0.65f), modifier = Modifier.size(15.dp))
                        "failed" -> Icon(TeleplyIcons.Close, contentDescription = null, tint = ink, modifier = Modifier.size(14.dp))
                        "skipped" -> Box(Modifier.size(width = 10.dp, height = 2.dp).background(ink, CircleShape))
                        else -> Box(Modifier.size(6.dp).background(p.muted.copy(alpha = 0.55f), CircleShape))
                    }
                }
                Text(step.text, style = MaterialTheme.typography.bodyMedium, color = if (state == "failed") light else ink, fontWeight = if (here) FontWeight.Medium else null, modifier = Modifier.weight(1f))
                if (odd) Text(stepWord(state), style = MaterialTheme.typography.bodySmall, color = ink)
                if (state == "done") processTime(step.reportedAt)?.let { Text(it, style = MaterialTheme.typography.note, color = p.muted) }
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------ words not read yet

/**
 * What was said to it and it has not read yet, right above the input. One it reads with its next step only says so; one that
 * waits for the end of the turn can be given at once; one left over from a stopped turn is sent, or thrown away.
 * [kill]: a command runs that may be ended so that the words get in at once.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DeskWaiting(rec: DeskRecord, busy: String, kill: (() -> Unit)?, killNote: String, killFailed: Boolean, onNow: (DeskQueued) -> Unit, onDrop: (DeskQueued) -> Unit) {
    val p = LocalTeleply.current
    if (rec.queue.isEmpty()) return
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).testTag("desk-waiting").clip(TeleplyShape.Tray).background(p.tray).padding(horizontal = 14.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (q in rec.queue) key(q.id) {
            val held = q.moment == "held"; val idle = busy.isEmpty() && !rec.stopping && !rec.unverified && !rec.stopUnconfirmed
            Column(Modifier.fillMaxWidth()) {
                Text(q.text, style = MaterialTheme.typography.bodyMedium, color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis)
                // What becomes of it, and its buttons beside that; below it where the words or the letters are too large.
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(
                        q.why.ifBlank { when (q.moment) { "step" -> "它下一步就会看到"; "held" -> "停下了，这句它还没看到"; else -> "这一轮做完再给它" } },
                        style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.align(Alignment.CenterVertically),
                    )
                    Row {
                        if (q.moment != "step" && (held || "now" in q.can)) PillButton(if (held) "现在发" else "现在就给", { onNow(q) }, style = PillStyle.Text, minHeight = 36.dp, enabled = idle, description = (if (held) "现在发：" else "现在就给：") + q.text)
                        if (held || "drop" in q.can) PillButton(if (held) "不要了" else "撤回", { onDrop(q) }, style = PillStyle.Text, minHeight = 36.dp, enabled = idle, description = (if (held) "不要了：" else "撤回：") + q.text)
                        if (q == rec.queue.firstOrNull { it.moment == "step" } && kill != null) PillButton("结束这条命令，马上插话", kill, style = PillStyle.Text, minHeight = 36.dp, enabled = idle)
                    }
                }
            }
        }
        if (killNote.isNotBlank()) Text(killNote, style = MaterialTheme.typography.note, color = if (killFailed) p.error else p.muted, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    }
}

// ------------------------------------------------------------------------------------------------ questions, approvals

/** What is already chosen of a card with several questions, or typed into it. It outlives a look at another page. */
internal class DeskHalf(card: DeskCard) {
    private var version = card.id
    fun forCard(card: DeskCard): DeskHalf {
        if (version != card.id) {
            version = card.id
            keys.clear()
            words.clear()
            for (q in card.questions) if (q.multi) keys[q.id] = q.options.filter { it.selected }.map { it.key }.toSet()
        }
        return this
    }
    val keys = mutableStateMapOf<String, Set<String>>().apply { for (q in card.questions) if (q.multi) put(q.id, q.options.filter { it.selected }.map { it.key }.toSet()) }
    val words = mutableStateMapOf<String, String>()
    fun done(q: DeskQuestion) = !keys[q.id].isNullOrEmpty() || !words[q.id].isNullOrBlank()
    /** The whole answer; several questions are answered together. */
    fun say(card: DeskCard): DeskSay = if (card.questions.size > 1) DeskSay(answers = card.questions.associate { q -> q.id to (keys[q.id].orEmpty().toList() to words[q.id].orEmpty().trim()) })
    else card.questions.single().let { q -> if (keys[q.id].isNullOrEmpty()) DeskSay(text = words[q.id].orEmpty().trim()) else DeskSay(options = keys[q.id].orEmpty().toList(), text = words[q.id].orEmpty().trim()) }
}

/**
 * The question, approval or finished plan that waits, in the conversation. One card for all assistants; the first one stands,
 * the others are counted. [half] keeps what was chosen so far under the question's own number.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DeskCardView(card: DeskCard, more: Int, assistant: String, half: DeskHalf, onSay: (DeskSay) -> Unit, onOpen: () -> Unit, failed: Boolean = false) {
    key(card.qid, card.id) {
        CompositionLocalProvider(LocalTeleply provides if (LocalTeleply.current.dark) DeskLightAnswers else DeskAnswerPalette) {
            DeskCardContent(card, more, assistant, half.forCard(card), { onSay(it.copy(pendingId = card.id)) }, onOpen, failed)
        }
    }
}

private val DeskInk = Color(0xFF101012)
internal val ReadingGold = Color(0xFFE7BF43)
private val DeskOrange = ReadingGold
private val DeskLightAnswers = TeleplyLightPalette.copy(
    noteBg = Color(0xFFF3F0EB), card = Color(0xFFE3DFD9), accent = DeskInk, onAccent = Color.White,
    selected = Color(0xFFDEDAD6), onSelected = DeskInk, askDot = DeskOrange, text = DeskInk, muted = Color(0xFF706C66),
)
private val DeskAnswerPalette = TeleplyDarkPalette.copy(
    noteBg = DeskInk, card = Color(0xFF1D1D22), accent = Color.White, onAccent = DeskInk,
    selected = Color(0xFF353539), onSelected = Color.White, askDot = DeskOrange,
)

/** An answer in one's own words: a soft field without an outline, the hint in it until something is written. */
@Composable
private fun DeskOwnWords(words: String, hint: String, secret: Boolean, enabled: Boolean, change: (String) -> Unit) {
    val p = LocalTeleply.current
    val style = MaterialTheme.typography.bodyLarge
    BasicTextField(words, change, Modifier.fillMaxWidth().clip(TeleplyShape.Option).background(p.card).padding(14.dp).semantics { contentDescription = hint },
        enabled = enabled, singleLine = secret, maxLines = if (secret) 1 else 4, textStyle = style.copy(color = p.text), cursorBrush = SolidColor(p.text),
        keyboardOptions = KeyboardOptions(keyboardType = if (secret) KeyboardType.Password else KeyboardType.Text),
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None) { field ->
        Box {
            if (words.isEmpty()) Text(hint, style = style, color = p.muted)
            field()
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeskCardContent(card: DeskCard, more: Int, assistant: String, half: DeskHalf, onSay: (DeskSay) -> Unit, onOpen: () -> Unit, failed: Boolean) {
    val p = LocalTeleply.current
    val born = remember(card.qid, card.id) { SystemClock.uptimeMillis() }
    val young = { SystemClock.uptimeMillis() - born < DeskDeafMs }
    val questions = if (card.answerable) card.questions else emptyList(); val many = questions.size > 1
    val idle = card.sending.isEmpty()
    // One question whose answers are short words: they stand side by side, and 「不用回答了」 with them.
    val short = questions.singleOrNull()?.let { q -> !q.multi && q.options.isNotEmpty() && q.options.none { it.description.isNotBlank() } } == true
    val asked = DeskWords.oneLine(card.body).let { body -> questions.any { DeskWords.oneLine(it.text) == body } }
    val say = when { many -> if (asked) "" else card.body; card.kind == "question" -> questions.firstOrNull()?.text.orEmpty().ifBlank { card.body.ifBlank { card.title } }; else -> card.title }
    val note = if (more > 0) "后面还有 $more 个" else card.progress
    Column(
        Modifier.fillMaxWidth().testTag("desk-card").clip(TeleplyShape.QuestionCard).background(p.noteBg).animateContentSize().padding(16.dp).semantics { liveRegion = LiveRegionMode.Polite },
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (say.isNotBlank() || note.isNotBlank()) Row(verticalAlignment = Alignment.CenterVertically) {
            if (failed) StateSign(StateMark.Failed, Modifier.padding(end = 8.dp)) else DeskDot(DeskWords.Waiting, Modifier.padding(end = 8.dp))
            Text(say.ifBlank { if (many) "" else "在等你回答" }, style = MaterialTheme.typography.card, fontWeight = FontWeight.Medium, color = p.text, modifier = Modifier.weight(1f).semantics { heading() })
            if (note.isNotBlank()) Text(note, style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(start = 8.dp))
        }
        if (!many && card.body.isNotBlank() && DeskWords.oneLine(card.body) != DeskWords.oneLine(say)) Text(card.body, style = MaterialTheme.typography.process, color = p.muted)
        if (card.detail.isNotBlank() && DeskWords.oneLine(card.detail) != DeskWords.oneLine(say)) {
            // A plan is prose; a command or the paths of files stand as they are.
            if (card.kind == "plan_choice") Box(Modifier.fillMaxWidth().heightIn(max = 360.dp).verticalScroll(rememberScrollState())) { Markdown(card.detail) }
            else Text(card.detail, style = MaterialTheme.typography.process, fontFamily = FontFamily.Monospace, color = p.text,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(p.card).heightIn(max = 180.dp).verticalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp))
        }
        if (card.cwd.isNotBlank() && card.kind == "approval") Text(card.cwd, style = MaterialTheme.typography.note, color = p.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
        for (q in questions) key(q.id) {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (many) Text(q.text.ifBlank { q.header }, style = MaterialTheme.typography.card, fontWeight = FontWeight.Medium, color = p.text)
                val chosen = half.keys[q.id].orEmpty()
                if (!many && !q.multi) {
                    // One question with one answer: the tap is the answer.
                    if (q.options.isNotEmpty()) {
                        DeskAnswerButtons(card, q.options, born, { onSay(DeskSay(it.key)) }, onSay, lightPanel = !p.dark)
                        if (short) DeskSkip(card, born) { onSay(DeskSay("skip")) }
                    }
                } else for (o in q.options) OptionCard(o.label, o.description, o.key in chosen, enabled = idle, multiple = q.multi, description = "选择${o.label}", edge = false) { on ->
                    if (young()) return@OptionCard
                    half.keys[q.id] = if (q.multi) (if (on) chosen + o.key else chosen - o.key) else setOf(o.key)
                    if (!q.multi) half.words.remove(q.id)
                }
                if (q.freeText && card.textWhere == "here") {
                    val words = half.words[q.id].orEmpty()
                    DeskOwnWords(words, if (q.secret) "写在这里，不会显示出来" else if (q.options.isEmpty()) "写你的回答" else "也可以自己写", q.secret, idle) {
                        half.words[q.id] = it
                        if (!q.multi) half.keys.remove(q.id)
                    }
                }
            }
        }
        val typed = questions.singleOrNull()?.let { !it.multi && !half.words[it.id].isNullOrBlank() } == true
        val gather = many || questions.any { it.multi || it.secret || it.options.isEmpty() } || typed
        if (gather && questions.isNotEmpty() || card.nav.isNotEmpty() || !card.answerable || card.textWhere == "vendor_app" || !short && card.skip.isNotBlank()) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (gather && questions.isNotEmpty()) PillButton(if (idle) "就这样" else "正在送…", { if (!young()) onSay(half.say(card)) }, style = PillStyle.Primary, enabled = idle && questions.all(half::done))
            if (card.answerable) for (n in card.nav) PillButton(n.label, { if (!young()) onSay(DeskSay(n.key)) }, enabled = idle)
            if (!card.answerable) PillButton("电脑上打开", onOpen)
            else if (card.textWhere == "vendor_app") PillButton("想自己写？电脑上打开", onOpen, style = PillStyle.Text)
            if (!short) DeskSkip(card, born) { onSay(DeskSay("skip")) }
        }

    }
}

/** An approval may carry only numbered choices. Never infer a grant from its position. */
internal fun DeskOption.confirmOn(card: DeskCard): Boolean = danger ||
    card.kind == "approval" && label.trim() !in setOf("拒绝", "不允许", "不行", "Deny", "Reject")

private const val ConfirmMs = 4000L

/** The list and the conversation share one guard and fixed button positions, including while sending. */
@Composable
internal fun DeskAnswerButtons(card: DeskCard, options: List<DeskOption>, born: Long, onAnswer: (DeskOption) -> Unit,
    onHand: ((DeskSay) -> Unit)? = null, lightPanel: Boolean = false) {
    val hand = card.hand?.takeIf { onHand != null }
    val gold = hand?.let { DeskOption("hand:" + it.value, it.label, danger = it.confirm) }
    val choices = if (gold == null) options else options.sortedBy { it.confirmOn(card) } + gold
    fun needs(o: DeskOption) = if (o === gold) o.danger else o.confirmOn(card)
    val outside = LocalReadingTouch.current
    val bounds = remember { mutableMapOf<String, Rect>() }
    val idle = card.sending.isEmpty()
    var armed by remember(card.qid, card.id, born, idle, hand) { mutableStateOf<Pair<String, Long>?>(null) }
    CancelOnOutsideTouch(outside, armed?.first, bounds) { armed = null }
    LaunchedEffect(armed) { if (armed != null) { delay(ConfirmMs); armed = null } }
    val style = MaterialTheme.typography.labelLarge
    val measure = rememberTextMeasurer()
    val density = LocalDensity.current
    val first = options.find { it.key == hand?.optionKey } ?: options.firstOrNull { !it.confirmOn(card) && card.kind != "approval" } ?: options.firstOrNull { !it.danger }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val availableWidth = maxWidth
        val tapAgain = readingLabel("再点一次", "Tap again")
        val room = with(density) { ((maxWidth - 8.dp) / 2 - 22.dp).roundToPx() }
        val pair = options.all { o ->
            val longest = if (needs(o) && gold == null) "再点一次，${o.label}" else o.label
            o.description.isBlank() && measure.measure(longest, style, softWrap = false).size.width <= room
        }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val three = gold != null && choices.size == 3 && pair && choices.all {
                measure.measure(if (needs(it) && it.label.length < tapAgain.length) tapAgain else it.label, style, softWrap = false).size.width <=
                    with(density) { ((availableWidth - 16.dp) / 3 - 16.dp).roundToPx() }
            }
            for (line in choices.chunked(if (three) 3 else if (pair) 2 else 1)) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (o in line) key(o.key) {
                    val confirm = armed?.first == o.key
                    val going = card.sending == o.key
                    val white = o == first && !o.danger
                    val ink = when {
                        o === gold -> DeskInk
                        o.danger -> if (lightPanel) Color(0xFFAA1818) else Color(0xFFFF9992)
                        white == lightPanel -> Color.White
                        else -> DeskInk
                    }
                    val label = if (!confirm) o.label else if (gold != null) tapAgain else "再点一次，${o.label}"
                    Row(
                        Modifier.weight(1f).heightIn(min = 48.dp).clip(RoundedCornerShape(24.dp))
                            .onGloballyPositioned { bounds[o.key] = it.boundsInWindow() }
                            .then(if (o === gold) Modifier.testTag("desk-hand") else Modifier)
                            .background(when {
                                o === gold -> ReadingGold
                                white -> if (lightPanel) DeskInk else Color.White
                                lightPanel -> Color(0xFFE0DDD9)
                                else -> Color(0xFF303034)
                            })
                            .clickable(enabled = idle, role = Role.Button) {
                                val now = SystemClock.uptimeMillis()
                                if (now - born < DeskDeafMs) return@clickable
                                val last = armed
                                if (needs(o) && (last?.first != o.key || now - last.second >= ConfirmMs)) {
                                    armed = o.key to now
                                } else {
                                    if (last != null && now - last.second < DeskDeafMs) return@clickable
                                    armed = null
                                    if (o === gold) onHand?.invoke(DeskSay(hand = hand, confirmed = hand.confirm))
                                    else onAnswer(o)
                                }
                            }.padding(horizontal = if (three) 6.dp else 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center,
                    ) {
                        if (going) CircularProgressIndicator(Modifier.size(16.dp), color = ink, strokeWidth = 2.dp, trackColor = Color.Transparent)
                        else Column(horizontalAlignment = if (o.description.isEmpty()) Alignment.CenterHorizontally else Alignment.Start) {
                            Text(label, style = style, color = ink.copy(alpha = if (idle) 1f else 0.55f))
                            if (o.description.isNotBlank()) Text(o.description, style = MaterialTheme.typography.note, color = ink.copy(alpha = 0.8f))
                        }
                    }
                }
            }
        }
    }
}

// ------------------------------------------------------------------------------------------- model, effort, permission

/** 模型, and under it 推理 and 速度 of the model in use. A tap counts at once and says from when when it is not now. */
@Composable
internal fun MenuScope.DeskModelMenu(vm: ReaderViewModel, key: String) {
    val state by vm.desk.state.collectAsState(); val rec = state.record(key); val c = state.choices(key)
    if (rec == null || c == null || c.models.isEmpty()) return MenuLoading("正在读这台电脑上的选项…")
    val model = rec.pick("model"); val here = c.models.firstOrNull { it.value == model?.value }
    val choose: (Map<String, DeskPick>) -> Unit = { picks -> vm.onDesk { set(key, picks).await() } }
    MenuCaption(DeskWords.moment(c.whenIs["model"]).let { if (it.isEmpty()) "模型" else "模型（$it）" })
    if (model != null && here == null) MenuRow(model.label, {}, trailing = MenuTrailing.Checked)
    for (m in c.models) MenuRow(m.label, { if (m.value != model?.value) choose(c.whole(m, rec.pick("effort")?.value, rec.pick("speed")?.value)) }, detail = m.hint.ifBlank { null }, trailing = if (m.value == model?.value) MenuTrailing.Checked else MenuTrailing.None)
    fun one(what: String, values: List<DeskValue>) = values.map { it.value to it.label } to { value: String -> values.firstOrNull { it.value == value }?.let { choose(mapOf(what to DeskPick(it.value, it.label))) } }
    if (here != null && here.efforts.isNotEmpty()) {
        MenuDivider(); MenuCaption("推理")
        val (options, on) = one("effort", here.efforts); MenuSegments(options, rec.pick("effort")?.value) { on(it) }
    }
    if (here != null && here.speeds.size > 1) {
        MenuDivider(); MenuCaption("速度")
        val (options, on) = one("speed", here.speeds); MenuSegments(options, rec.pick("speed")?.value ?: PlainSpeed) { on(it) }
    }
}

/** 哪些事要先问我. The one that lets it do everything asks for a second tap. */
@Composable
internal fun MenuScope.DeskPermissionMenu(vm: ReaderViewModel, key: String) {
    val state by vm.desk.state.collectAsState(); val rec = state.record(key); val c = state.choices(key)
    if (rec == null || c == null || c.permissions.isEmpty()) return MenuLoading("正在读这台电脑上的选项…")
    val now = rec.pick("permission"); val general = c.whenIs["permission"].orEmpty().ifBlank { "now" }
    var sure by remember(key, now, c) { mutableStateOf("") }
    var armedAt by remember { mutableStateOf(0L) }
    LaunchedEffect(sure, armedAt) { if (sure.isNotBlank()) { delay(ConfirmMs); sure = "" } }
    MenuCaption(DeskWords.moment(general).let { if (it.isEmpty()) "哪些事要先问我" else "哪些事要先问我（$it）" })
    for (o in c.permissions) {
        val same = o.value == now?.value
        val own = if (!same && o.moment.isNotBlank() && o.moment != general) when (o.moment) { "now" -> "马上"; "step" -> "下一步起"; else -> "下一条起" } else ""
        MenuRow(
            if (sure == o.value) "再点一次，换成「${o.label}」" else o.label,
            { if (!same) { if (o.danger && (sure != o.value || SystemClock.uptimeMillis() - armedAt >= ConfirmMs)) { sure = o.value; armedAt = SystemClock.uptimeMillis() } else { dismiss(); vm.onDesk { set(key, mapOf("permission" to DeskPick(o.value, o.label)), confirmed = o.danger).await() } } } else dismiss() },
            detail = listOf(o.hint, own).filter(String::isNotBlank).joinToString(" · ").ifBlank { null }, trailing = if (same) MenuTrailing.Checked else MenuTrailing.None, danger = o.danger && !same, dismissOnClick = false,
        )
    }
}

/** Ending the command that runs, so that one's words get in at once: its result is lost, so it asks first. */
@Composable
internal fun KillCommandDialog(assistant: String, onConfirm: () -> Unit, onDismiss: () -> Unit) = AlertDialog(
    onDismissRequest = onDismiss, title = { Text("结束这条命令？") }, text = { Text(killCommandConfirmText(assistant)) },
    confirmButton = { TextButton(onClick = onConfirm) { Text("结束命令", color = LocalTeleply.current.error) } }, dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
)
