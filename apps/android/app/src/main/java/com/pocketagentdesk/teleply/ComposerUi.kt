package com.pocketagentdesk.teleply

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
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
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

private val EffortNames = mapOf("none" to "无", "minimal" to "最低", "low" to "低", "medium" to "中", "high" to "高", "xhigh" to "极高", "max" to "最高", "ultra" to "Ultra", "persistent" to "∞")

fun effortName(value: String) = EffortNames[value] ?: value

private fun json(value: String) = runCatching { JSONObject(value) }.getOrDefault(JSONObject())

private fun check(on: Boolean) = if (on) MenuTrailing.Checked else MenuTrailing.None

/**
 * The input area (spec 4.3, top to bottom): question bar, queue tray, what was not sent, the input card.
 * Since 0.4 it has no background of its own: messages pass behind the card, and the page's bottom scroll edge
 * keeps it calm. Solid mode keeps the web's opaque .cv-bottom with its soft fade.
 */
@Composable
fun InputArea(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, ws: WorkspaceState, raw: JSONObject, cards: List<PendingCard>, rec: DeskRecord? = null, askSeen: Boolean = false, voice: PcVoice = rememberPcVoice(vm), hideStep: Boolean = false, onAsk: () -> Unit) {
    val p = LocalTeleply.current
    val solid = LocalGlassMode.current == GlassMode.Solid
    Column(Modifier.fillMaxWidth()) {
        if (solid) BottomFade()
        Column(
            Modifier.fillMaxWidth().then(if (solid) Modifier.background(p.page) else Modifier)
                .imePadding()
                .windowInsetsPadding(WindowInsets.navigationBars)
                .padding(start = 12.dp, end = 12.dp, bottom = 8.dp),
        ) {
            val saved = remember(ws.saved) { json(ws.saved) }
            // Only the bars above the card animate their height: the animation clips, and would cut the card's shadow.
            Column(Modifier.fillMaxWidth().animateContentSize()) {
                if (rec != null) DeskAbove(rec, s, vm, chat, raw, askSeen, onAsk, hideStep)
                else {
                    // Its card is on the screen: said there, and not a second time here.
                    if (!askSeen || cards.isEmpty()) AskBar(s, cards, raw, saved, chat, vm, onAsk)
                    QueueTray(s.app, s.catalog, chat, raw, vm, ws)
                    // 11-27 S5/S2: a steer waiting for the current step, with 结束这条命令 when it can be ended.
                    SteerWaitBar(s, chat, raw, vm)
                }
                // What never reached the computer; where any other message stands is said under its own bubble (ChatUi.kt).
                // 遥应二代: what the computer keeps itself stands above with its two buttons, not as a failure here.
                unsent(chat.submissions, System.currentTimeMillis()).filter { !keptThere(it, rec) }.take(2).forEach { androidx.compose.runtime.key(it.request) { UnsentBar(it, chat, vm) } }
                CommandBar(chat.submissions.firstOrNull { it.label != RemovedLabel }, chat, vm)
            }
            ComposerCard(s, vm, chat, ws, raw, saved, rec, voice)
        }
    }
}

/**
 * A message that never reached the assistant (web: the outbox card's 没发出去 ›): which one, by its first words, why, and what
 * can be done. Turned away by the computer (未接收): Claude's box there holding other text offers to send again replacing exactly
 * that text. Never got there (电脑没收到): 重发 with the same request. 恢复草稿 puts it back in the box; 移除 takes the record
 * away. Nothing is sent again by itself.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun UnsentBar(record: Submission, chat: ComposerState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    val body = remember(record.body) { json(record.body) }
    val missing = record.label == MissingLabel; val free = chat.draft.isBlank(); val able = !chat.submitting && chat.control.available
    val draft = if (missing) "" else body.string(DesktopDraftKey)
    val imageModel = if (!missing && body.optString(SendCodeKey) == "image_unsupported") body.optJSONArray(ImageModelsKey)?.optJSONObject(0) else null
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).testTag("unsent").clip(TeleplyShape.Tray).background(p.stopBg).padding(start = 14.dp, end = 6.dp, top = 8.dp, bottom = 4.dp)) {
        Text(unsentWords(record), style = MaterialTheme.typography.note, color = p.stopText, maxLines = 4, overflow = TextOverflow.Ellipsis, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        androidx.compose.foundation.layout.FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            if (imageModel != null) {
                val modelName = imageModel.optString("name")
                PillButton("换成 $modelName 再发", { vm.composer.resendWithModel(record, imageModel.optString("provider"), imageModel.optString("model")) }, style = PillStyle.Text, minHeight = 36.dp, enabled = able)
            }
            if (draft.isNotBlank()) {
                val shown = if (draft.length > 8) draft.take(8) + "…" else draft
                PillButton("换掉电脑上的「$shown」再发", { vm.composer.resendReplacing(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = able, description = "换掉电脑上 Claude 输入框里的「$draft」，再发这条消息")
            }
            if (missing) PillButton("重发", { vm.composer.resend(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = able, description = "用原来的请求编号和原来的内容再发一次")
            PillButton("恢复草稿", { vm.composer.restoreAndRemove(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = free && !chat.submitting)
            PillButton("移除", { vm.composer.dismiss(record) }, style = PillStyle.Text, minHeight = 36.dp, description = "移除这条没发出去的记录")
        }
        // The button stays visible when the box has words; this says why it cannot be used (11-26).
        if (!free) Text("输入框里有字，先清空才能恢复", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(start = 2.dp, bottom = 4.dp))
    }
}

/** A command (压缩, 目标 …) whose result nobody knows yet: it has no bubble, so this is its place, with 核对 and 移除. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun CommandBar(record: Submission?, chat: ComposerState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    if (record == null || record.action != "command" || record.label !in listOf("送达状态待确认", MissingLabel)) return
    val checking = chat.checking == record.request
    var confirming by remember(record.request) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).clip(TeleplyShape.Tray).background(p.noteBg).padding(start = 14.dp, end = 6.dp, top = 8.dp, bottom = 4.dp)) {
        Text(
            "上一条命令结果待确认：${record.text}",
            style = MaterialTheme.typography.note, color = p.noteText, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        )
        androidx.compose.foundation.layout.FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            PillButton(if (checking) "核对中…" else "核对命令状态", { vm.composer.check(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = !chat.submitting && !checking)
            PillButton("移除", { confirming = true }, style = PillStyle.Text, minHeight = 36.dp, description = "移除这条待确认的记录")
        }
    }
    if (confirming) RemovePendingDialog(onConfirm = { confirming = false; vm.composer.dismiss(record) }, onDismiss = { confirming = false })
}

/** 移除 on a 待确认 copy asks first: only the phone forgets it, the computer may still have the message (design 3.1 item 4). */
@Composable
internal fun RemovePendingDialog(onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val p = LocalTeleply.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("移除这条记录？") },
        text = { Text("只从手机上去掉这条。如果电脑其实收到了，它仍会出现在对话里。") },
        confirmButton = { TextButton(onClick = onConfirm) { Text("移除", color = p.error) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/**
 * Question bar: orange dot, one line of summary, the web's wording on the right ("去选择 ›" / "去处理 ›").
 * A tap scrolls to the first open card in the timeline. After Codex got an answer: "答案已提交，等 Codex 接着做".
 */
@Composable
private fun AskBar(s: ReaderState, cards: List<PendingCard>, raw: JSONObject, saved: JSONObject, chat: ComposerState, vm: ReaderViewModel, onAsk: () -> Unit) {
    val p = LocalTeleply.current
    val first = cards.firstOrNull() ?: if (retryQuestionRead(s, chat.control)) PendingCard("refresh", "Antigravity · 问题") else return
    if (first.kind == "approval") GuideTip("approval", "看清助手要做的事，再点批准。")
    val layout = s.catalog.cardLayout(s.app)
    val codexSent = layout == "codex.v1" && raw.rows("questions") { it }.firstOrNull { it.string("status") == "pending" }
        ?.let { answerSent(saved, "codex/answer", it) } == true
    val (summary, go, action) = when {
        first.kind == "refresh" -> Triple(first.summary, "刷新 ›", { vm.composer.refreshControl() })
        codexSent -> Triple("答案已提交，等 Codex 接着做", "刷新 ›", { vm.composer.refreshControl() })
        layout == "deepseek.v1" -> Triple(first.summary + if (first.count > 1) "（共 ${first.count} 项）" else "", "去处理 ›", onAsk)
        layout == "claude.v1" -> Triple(first.summary + if (first.progress.isNotBlank()) "（${first.progress}）" else "", "去选择 ›", onAsk)
        first.kind == "approval" -> Triple(first.summary, "去处理 ›", onAsk)
        else -> Triple(first.summary, "去选择 ›", onAsk)
    }
    Row(
        Modifier.fillMaxWidth().padding(bottom = 8.dp).heightIn(min = 44.dp).clip(TeleplyShape.AskPill)
            .background(p.noteBg)
            .clickable(role = Role.Button, onClick = action)
            .semantics(mergeDescendants = true) { contentDescription = "$summary，$go".removeSuffix(" ›") }
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(16.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.size(14.dp).clip(CircleShape).background(p.askDot.copy(alpha = 0.22f)))
            Box(Modifier.size(8.dp).clip(CircleShape).background(p.askDot))
        }
        Spacer(Modifier.width(10.dp))
        Text(summary, style = MaterialTheme.typography.note, color = p.noteText, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text(go, style = MaterialTheme.typography.note.copy(fontWeight = FontWeight.SemiBold), color = p.askGo, modifier = Modifier.padding(start = 8.dp))
    }
}

/** Queued messages right above the input card; each can be handed to the running turn now (立即补充) or withdrawn. */
@Composable
private fun QueueTray(app: String, catalog: AgentCatalogSnapshot, chat: ComposerState, raw: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val menus = LocalMenuHost.current
    val info = catalog.info(app)
    // 此刻能力（第二批设计 A1）：排队消息的「立即补充」「撤回」跟着控制态走。
    val caps = catalog.capsAt(app, raw)
    val layout = info.ui.cardLayout
    data class Row3(val id: String, val text: String, val token: String)
    val rows = if (layout == "claude.v1") raw.rows("queued") { Row3(it.string("id"), it.string("text"), it.string("token")) }
    else chat.control.queued.map { Row3(it.id, it.text, "") }
    if (rows.isEmpty()) return
    val canPromote = caps.steer || "steer" in caps.sendModes
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).clip(TeleplyShape.Tray).background(p.tray).padding(vertical = 4.dp)) {
        rows.forEach { row ->
            val anchor = remember(row.id) { MenuAnchor() }
            Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(TeleplyIcons.Clock, contentDescription = null, tint = p.muted, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(8.dp))
                Text(row.text, style = MaterialTheme.typography.bodyMedium, color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(vertical = 8.dp))
                val running = chat.control.running
                if (canPromote && (layout != "claude.v1" || row.token.isNotBlank())) {
                    PillButton(
                        "立即补充",
                        { if (layout == "claude.v1") vm.workspace.action("claude/choose", JSONObject().put("token", row.token), local = claudePress("steer", row.id)) else vm.composer.promote(row.id) },
                        style = PillStyle.Text,
                        minHeight = 36.dp,
                        enabled = running && !chat.submitting && !ws.busy,
                        description = "立即补充：${row.text}",
                    )
                }
                if (layout != "claude.v1" && caps.queue) TeleplyIconButton(TeleplyIcons.More, "这条排队消息的更多操作", {
                    menus?.show(MenuRequest(anchor.bounds, MenuPlacement.BelowEnd, "排队消息", width = 220.dp) {
                        MenuRow("撤回这条", { vm.composer.cancel(row.id) }, enabled = chat.control.queueAvailable && !chat.submitting, danger = true)
                    })
                }, modifier = Modifier.menuAnchor(anchor), style = IconButtonStyle.Plain, tint = p.muted)
            }
        }
    }
}

/**
 * What the input card's status line says, in order: an error, a model switch result, a voice note, how an unknown
 * action ended, the computer's reason, then the last receipt (spec 0.4 §4.3). 11-17: while the computer says this
 * conversation cannot take a message, an older result of 电脑上打开 no longer hides that reason (the phone kept it until
 * the composer was left and opened again). Pure, so the JVM tests can read it without a screen.
 */
internal fun sendingSeconds(createdMs: Long, nowMs: Long): Long = ((nowMs - createdMs) / 1000).coerceAtLeast(0)

internal fun statusLineText(chatError: String?, wsError: String?, paneOpen: Boolean, local: String, result: String,
                            unknown: Boolean, away: String?, receipt: String?, capsNote: String? = null,
                            checkNote: String? = null, commandNotice: String? = null): String? = when {
    chatError != null -> chatError
    wsError != null && !paneOpen -> wsError
    // 11-26: a 核对 just finished; the line stays a few seconds (design 3.1 item 5).
    checkNote != null -> checkNote
    local.isNotBlank() -> local
    commandNotice != null -> commandNotice
    result.isNotBlank() && !paneOpen && away == null -> result
    unknown -> "上次操作的结果还没确认"
    // The computer's words on why the next message cannot go, in place of an old receipt (10-27).
    // 此刻能力说不能发（第二批 A1）：控制态 capability_notes 里的原因。
    capsNote != null -> capsNote
    away != null -> away
    receipt != null && receipt !in listOf("送达状态待确认", MissingLabel) -> receipt
    else -> null
}

/**
 * The status line at the top of the input card (spec 0.4 §4.3): an error, a model switch result, a voice note, why the
 * computer cannot take the next message ([away], with 电脑上打开) or how another press went (停止, 取消排队). Where a message
 * stands is said under its bubble, not here. Takes no room when there is nothing to say. A source action whose result is
 * unknown offers 核对.
 */
@Composable
private fun StatusLine(chat: ComposerState, ws: WorkspaceState, saved: JSONObject, local: String, vm: ReaderViewModel, away: String?, pill: VoicePill? = null, canOpen: Boolean = true, capsNote: String? = null, catalog: AgentCatalogSnapshot = LocalAgentCatalog.current) {
    val p = LocalTeleply.current
    if (pill != null) {
        VoicePillRow(pill)
        return
    }
    val latest = chat.submissions.firstOrNull { it.label != RemovedLabel }
    val receipt = latest?.takeIf { it.action != "send" }?.label?.takeIf { it != "未接收" }
    val checkNote = chat.checkNote.takeIf { note -> note.isNotBlank() && chat.submissions.none { it.request == chat.checked && it.action == "send" } }
    val unknown = saved.optJSONObject("pending_action")?.string("status") == "unknown"
    val commandNotice = chat.commandNotice.ifBlank { null }
    val rawText = statusLineText(chat.error, ws.error, ws.pane != null, local, ws.result, unknown, away, receipt, capsNote, checkNote, commandNotice)
    val text = if (rawText == "提交中" && latest != null) {
        val now by produceState(initialValue = System.currentTimeMillis(), latest.created) {
            while (true) { value = System.currentTimeMillis(); delay(1000) }
        }
        sendWords(rawText, catalog.info(latest.app).displayName(), sendingSeconds(latest.created, now))
    } else rawText
    val isCommandError = commandNotice != null && rawText == commandNotice && chat.commandNoticeFailed
    val color = if (chat.error != null || ws.error != null && ws.pane == null || isCommandError) p.error else p.muted
    if (text == null) return
    val opens = !unknown && away != null && text == away
    Row(Modifier.fillMaxWidth().padding(start = 10.dp, end = 2.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(
            text.orEmpty(),
            style = MaterialTheme.typography.note,
            color = color,
            // The computer's reason whole: it says what to do.
            maxLines = if (opens) 3 else 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
        )
        if (unknown) PillButton("核对上次操作", vm.workspace::checkAction, style = PillStyle.Text, minHeight = 32.dp, enabled = !ws.busy && !ws.checking)
        else if (opens && canOpen) PillButton("电脑上打开", vm.workspace::openOnComputer, style = PillStyle.Text, minHeight = 32.dp, enabled = !ws.busy)
    }
}

/**
 * 11-27 S1: what the send button does while the assistant works. Tap steers when the assistant can take a steer; the
 * long press offers a queue only when both are offered, so an assistant with just one keeps that one. Not running is
 * the old 发送.
 */
internal enum class SendRun { Send, Steer, Queue }
internal data class ComposerSendPlan(val run:SendRun,val label:String,val longPressQueues:Boolean)
internal fun composerSendPlan(running:Boolean,sendModes:List<String>,queueAvailable:Boolean):ComposerSendPlan {
    val steer="steer" in sendModes
    val plain="send" in sendModes
    val queue="queue" in sendModes && queueAvailable
    return when {
        !running -> ComposerSendPlan(SendRun.Send,"发送",false)
        steer && queue -> ComposerSendPlan(SendRun.Steer,"发送（插话）",true)
        steer -> ComposerSendPlan(SendRun.Steer,"发送（插话）",false)
        queue -> ComposerSendPlan(SendRun.Queue,"发送并排队",false)
        plain -> ComposerSendPlan(SendRun.Send,"发送",false)
        else -> ComposerSendPlan(SendRun.Send,"发送",false)
    }
}
/** 11-27 S5: the grey line under a waiting steer, in the current assistant's own name. */
internal fun steerWaitingText(assistant:String,seconds:Long) = "等 $assistant 做完这一步再插进去 · 已等 $seconds 秒"
/** 11-27 S2: the confirmation's words, §4.3 of the design. */
internal fun killCommandConfirmText(assistant:String) = "$assistant 正在跑的这条命令会被结束，它的结果作废；你的话会马上交给 $assistant。"

/**
 * 11-27 S5/S2: while a steer waits for Codex's current step, say so with the phone's own seconds, and offer to end
 * only the running command when the computer says that is possible. Its one result line stays under it.
 */
@Composable
private fun SteerWaitBar(s:ReaderState,chat:ComposerState,raw:JSONObject,vm:ReaderViewModel) {
    val p=LocalTeleply.current
    val record=waitingSteer(chat.submissions,chat.control.running) ?: return
    val assistant=s.catalog.name(s.app)
    val since=chat.steerSince[record.request] ?: record.created
    var now by remember(record.request) { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(record.request) { while(true) { now=System.currentTimeMillis();delay(1_000) } }
    val seconds=((now-since)/1000).coerceAtLeast(0)
    var confirm by remember(record.request) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(bottom=8.dp).clip(TeleplyShape.Tray).background(p.noteBg).padding(start=14.dp,end=6.dp,top=8.dp,bottom=4.dp)) {
        Row(verticalAlignment=Alignment.CenterVertically) {
            Text(
                steerWaitingText(assistant,seconds),
                style=MaterialTheme.typography.note,color=p.muted,
                modifier=Modifier.weight(1f).padding(vertical=4.dp).semantics { liveRegion=LiveRegionMode.Polite },
            )
            if(canKillCommand(raw)) PillButton("结束这条命令，马上插话",{confirm=true},style=PillStyle.Text,minHeight=36.dp,enabled=!chat.killBusy,description="结束这条命令，马上插话")
        }
        if(chat.killNote.isNotBlank()) Text(chat.killNote,style=MaterialTheme.typography.note,color=if(chat.killFailed) p.error else p.muted,modifier=Modifier.padding(start=2.dp,bottom=4.dp).semantics { liveRegion=LiveRegionMode.Polite })
    }
    if(confirm) AlertDialog(
        onDismissRequest={confirm=false},
        title={Text("结束这条命令？")},
        text={Text(killCommandConfirmText(assistant))},
        confirmButton={TextButton(onClick={confirm=false;vm.composer.killCommand(record)}) { Text("结束命令",color=p.error) }},
        dismissButton={TextButton(onClick={confirm=false}) { Text("取消") }},
    )
}

/**
 * The input card is never seen through: until 12-23 it was glass, and the conversation's words showed behind the ones being
 * written. White, dark #1E1E1E, and no outline; its shadow deepens on focus ([lift]). What stands around it may still be glass.
 */
@Composable
internal fun Modifier.composerSurface(lift: Float): Modifier {
    val p = LocalTeleply.current; val shape = TeleplyShape.Composer
    return softShadow(shape, p, TeleplyShadow.ComposerNear, TeleplyShadow.composerFar(lift)).clip(shape).background(p.card)
}

/** The input card (spec 0.4 §4.3), 26dp corners: status line on top, attachments, the text, then ＋, the model and mode chips, voice and send. */
@Composable
private fun ComposerCard(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, ws: WorkspaceState, raw: JSONObject, saved: JSONObject, rec: DeskRecord?, voice: PcVoice) {
    val p = LocalTeleply.current
    val controller = vm.composer
    val menus = LocalMenuHost.current
    val plus = remember { MenuAnchor() }
    val modelAnchor = remember { MenuAnchor() }
    val modeAnchor = remember { MenuAnchor() }
    val permitAnchor = remember { MenuAnchor() }
    val sendAnchor = remember { MenuAnchor() }
    var note by remember(chat.key) { mutableStateOf("") }
    var confirm by remember(ws.key) { mutableStateOf<JSONObject?>(null) }
    val pickers = rememberAttachPickers(vm) { note = it }
    val readingFiles by vm.workspace.readingFiles.collectAsStateWithLifecycle()
    val uploads = saved.rows("uploads") { it }
    val filesReady = ws.key !in readingFiles && uploads.all { it.string("status") == "ready" }
    val hasExtras = uploads.isNotEmpty() || saved.rows("references") { it }.isNotEmpty()
    val newPage = isNewPage(s.chat)
    // TextFieldValue keeps IME composition and selection across state emissions.
    var input by remember(chat.key) { mutableStateOf(TextFieldValue(chat.draft)) }
    LaunchedEffect(chat.key, chat.draftReset) {
        // An IME key may arrive after composition schedules this effect: read the controller's current value.
        val current = controller.state.value
        if (current.key == chat.key && input.text != current.draft) input = TextFieldValue(current.draft, TextRange(current.draft.length))
    }
    val focus = remember { MutableInteractionSource() }
    val focused by focus.collectIsFocusedAsState()
    // 继续修改 on a Codex plan puts the cursor here, with the hint in the empty box.
    val requester = remember { androidx.compose.ui.focus.FocusRequester() }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    LaunchedEffect(chat.focus) { if (chat.focus > 0) runCatching { requester.requestFocus(); keyboard?.show() } }
    val lift by animateFloatAsState(if (focused) 1f else 0f, label = "composer-focus")
    val info = s.catalog.info(s.app)
    val caps = info.caps
    // 此刻能力（第二批设计 A1）：发送方式、排队、插话、模型与模式按钮、「引用技能」都按最近一次控制态判断。
    val live = s.catalog.capsAt(s.app, raw)
    val layout = info.ui.cardLayout
    val codexCaps = remember(layout, raw, saved, ws.commands, live, s.app) {
        if (layout == "codex.v1") resolveCodexMobileCaps(raw, saved, ws.commands, live, hasCapsNow(raw)) else null
    }
    LaunchedEffect(ws.key, ws.ready, newPage, chat.control.available) {
        if (!newPage && ws.ready && ws.key == chat.key && ws.key?.chat != "@new") {
            vm.workspace.loadCommands(force = false)
        }
    }
    var confirmCompactClearDraft by remember(chat.key) { mutableStateOf<Boolean?>(null) }
    var showGoalDialog by remember(chat.key) { mutableStateOf(false) }
    var showSlashMenu by remember(chat.key) { mutableStateOf(false) }
    val owner = chat.key?.takeIf { chat.ready && ws.ready && ws.key == it && s.ownsComposer(it) }
    var dismissed by remember(chat.key) { mutableStateOf<String?>(null) }
    val canSuggest = owner != null && !newPage && !voice.active && live.sendModes.isNotEmpty()
    val typing = canSuggest && focused && input.text != dismissed && input.selection.collapsed
    val slashAvailable = canSuggest && (live.slashCommands || codexCaps?.effectiveCommands?.isNotEmpty() == true)
    val slashQuery = if (typing && input.selection.start == input.text.length) slashTriggerQuery(input.text) else null
    val allSlashItems = remember(ws.commands, codexCaps, slashAvailable) {
        if (!slashAvailable) emptyList() else filterSlashCommands(ws.commands, "", codexCaps)
    }
    // Keep Codex's native actions for a bare command. Completion inside a draft must preserve its arguments.
    val trigger = remember(typing, showSlashMenu, input.text, input.selection, slashQuery, codexCaps != null) {
        if (!typing || showSlashMenu || (codexCaps != null && slashQuery != null) ||
            ('/' !in input.text && '$' !in input.text)) null
        else {
            val offsets = characterOffsets(input.text)
            composerTrigger(input.text, offsets.binarySearch(input.selection.start), offsets)
        }
    }
    val command = trigger?.takeIf { it.kind == TriggerKind.Command && slashAvailable }
    val skill = trigger?.takeIf { it.kind == TriggerKind.Skill && skillsAvailable(live, layout) }
    val slashItems = when {
        !slashAvailable -> emptyList()
        command != null -> composerMatches(allSlashItems, command.query)
        showSlashMenu || slashQuery != null -> filterSlashCommands(ws.commands, slashQuery.orEmpty(), codexCaps)
        else -> emptyList()
    }
    fun stillEditing() = owner != null && vm.state.value.ownsComposer(owner) &&
        vm.workspace.state.value.key == owner && vm.composer.state.value.key == owner &&
        vm.composer.state.value.draft == input.text
    fun applySuggestion(change: Pair<String, Int>) {
        val (text, cursor) = change
        input = TextFieldValue(text, TextRange(characterOffsets(text).getOrNull(cursor) ?: text.length))
        controller.edit(text)
        dismissed = text
    }
    // 11-27 S1: while the assistant works, a tap steers and a long press offers 排队 (when it offers both).
    // 遥应二代: the computer keeps words until the turn is over for every assistant.
    val plan = if (rec != null) composerSendPlan(rec.works, if (live.sendModes.isEmpty()) emptyList() else DeskSendModes, true)
    else composerSendPlan(chat.control.running, live.sendModes, live.queue && chat.control.queueAvailable)
    val sendAllowed = if (rec != null) live.sendModes.isNotEmpty() else when (plan.run) {
        SendRun.Queue -> true
        SendRun.Steer -> "steer" in live.sendModes || "send" in live.sendModes
        SendRun.Send -> "send" in live.sendModes
    }
    // 此刻不能发时，输入卡片的状态行写 capability_notes 里的原因（没有就不写，保持现在的样子）。
    val checkingBranch = s.chat?.kind == "side_chat" && (chat.key?.chat != s.chat.id || raw.length() == 0)
    val readOnly = raw.optJSONObject("capabilities_now")?.optJSONArray("send_modes")?.length() == 0
    val sendNote = when {
        checkingBranch -> "正在核对侧边对话的发送权限…"
        readOnly -> s.catalog.noteAt(s.app, raw, "send").ifBlank { "此对话只读" }
        live.sendModes.isEmpty() -> s.catalog.noteAt(s.app, raw, "send").ifBlank { null }
        else -> null
    }
    // Claude's message goes while the computer shows another conversation: the computer opens it (web sendConv).
    val reachable = chat.control.available || rec != null || sendsWhileAway(s.app, s.catalog)
    val canSend = filesReady && ws.key == chat.key && ws.ready && chat.ready && !checkingBranch && sendAllowed && reachable && !chat.submitting && input.composition == null && (chat.draft.isNotBlank() || hasExtras) && chat.draft.trim().length <= info.params.maxText
    val applyCodexPlan: (Boolean) -> Unit = { clearInput ->
        val current = raw.optJSONObject("settings") ?: JSONObject()
        val chosen = saved.optJSONObject("settings") ?: current
        val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
        vm.workspace.selectSettings(codexSelectPlan(chosen, current, models), current, note = "已选计划模式，输入要规划的任务")
        if (clearInput) controller.replaceDraft("")
        controller.focusInput("写下要规划的任务…")
    }
    val applyCodexPersistent: (Boolean) -> Unit = { clearInput ->
        val current = raw.optJSONObject("settings") ?: JSONObject()
        val chosen = saved.optJSONObject("settings") ?: current
        vm.workspace.selectSettings(codexSelectPersistent(chosen, current), current, note = "已选持续模式（∞），输入要持续推进的任务")
        if (clearInput) controller.replaceDraft("")
        controller.focusInput("写下要持续推进的任务…")
    }
    val openCodexModePanel: () -> Unit = {
        menus?.show(MenuRequest(modeAnchor.bounds, MenuPlacement.BelowStart, "模式与操作", width = 300.dp, maxHeight = 460.dp) {
            CodexModePanel(vm, s, onConfirmCompact = { confirmCompactClearDraft = false }, onOpenGoal = { showGoalDialog = true })
        })
    }
    val send = {
        if (canSend && chat.key == controller.state.value.key && chat.key == vm.workspace.state.value.key) {
            showSlashMenu = false
            if (codexCaps != null) {
                when (val action = classifyCodexSlash(chat.draft.trim(), codexCaps, chat.control.running)) {
                    CodexSlashAction.NormalSend -> controller.send(plan.run == SendRun.Queue)
                    CodexSlashAction.ConfirmCompact -> { confirmCompactClearDraft = true }
                    is CodexSlashAction.StandaloneCommand -> {
                        controller.runCodexCommand(action.text, expectedKey = chat.key, clearMatchingDraft = true)
                    }
                    CodexSlashAction.SelectPlanMode -> applyCodexPlan(true)
                    CodexSlashAction.SelectPersistentMode -> applyCodexPersistent(true)
                    is CodexSlashAction.Refused -> controller.showCommandNotice(action.reason, failed = true)
                }
            } else {
                controller.send(plan.run == SendRun.Queue)
            }
        }
    }
    val pickSlash: (ComposerCommand) -> Unit = { cmd ->
        val fromTyped = slashQuery != null
        showSlashMenu = false
        if (codexCaps != null) {
            when (cmd.name.lowercase()) {
                "compact" -> {
                    if (chat.control.running || codexCaps.compacting) {
                        controller.showCommandNotice("请等当前轮次结束后再压缩上下文。", failed = true)
                    } else {
                        confirmCompactClearDraft = fromTyped
                    }
                }
                "plan" -> {
                    if (chat.control.running || codexCaps.compacting) {
                        controller.showCommandNotice("请等本轮结束后再切换模式。", failed = true)
                    } else {
                        applyCodexPlan(fromTyped)
                    }
                }
                "persistent" -> {
                    if (chat.control.running || codexCaps.compacting) {
                        controller.showCommandNotice("请等本轮结束后再切换模式。", failed = true)
                    } else if (codexCaps.persistentSupported) {
                        applyCodexPersistent(fromTyped)
                    } else {
                        controller.showCommandNotice("当前模型不支持 Persistent，请先选择支持的模型。", failed = true)
                    }
                }
                "goal" -> {
                    if (codexCaps.persistentSupported) {
                        if (chat.control.running || codexCaps.compacting) {
                            controller.showCommandNotice("请等本轮结束后再切换模式。", failed = true)
                        } else {
                            applyCodexPersistent(fromTyped)
                        }
                    } else if (fromTyped) {
                        val next = "/goal "
                        input = TextFieldValue(next, TextRange(next.length))
                        controller.edit(next)
                    } else {
                        showGoalDialog = true
                    }
                }
                else -> {
                    val inserted = if (cmd.input.isNotBlank()) "${cmd.text} " else cmd.text
                    input = TextFieldValue(inserted, TextRange(inserted.length))
                    controller.edit(inserted)
                }
            }
        } else {
            val inserted = if (cmd.input.isNotBlank()) "${cmd.text} " else cmd.text
            val next = if (fromTyped || input.text.isBlank()) inserted else "$inserted\n${input.text}"
            val cursor = inserted.length
            input = TextFieldValue(next, TextRange(cursor))
            controller.edit(next)
        }
    }
    val narrow = LocalConfiguration.current.screenWidthDp < 370
    val maxField = (LocalConfiguration.current.screenHeightDp * 0.3f).dp
    val codexChosen = if (codexCaps != null) (saved.optJSONObject("settings") ?: raw.optJSONObject("settings") ?: JSONObject()) else null
    val placeholder = when {
        newPage -> "可以先写下一条，创建完成后发送"
        chat.hint.isNotBlank() -> chat.hint
        codexChosen?.string("mode") == "plan" -> "说明需要规划或调整的内容…"
        codexChosen?.string("effort") == "persistent" -> "输入要持续推进的任务…"
        else -> "输入消息…"
    }
    Column(Modifier.fillMaxWidth()) {
        if (slashItems.isNotEmpty()) {
            SlashCommandTray(slashItems, onPick = { cmd ->
                if (command == null) pickSlash(cmd)
                else if (stillEditing()) {
                    applySuggestion(pickCommand(input.text, command, cmd))
                }
            }, onDismiss = { dismissed = input.text; showSlashMenu = false })
        } else if (command != null && ws.commandsLoaded) {
            SuggestionNote(if (allSlashItems.isEmpty()) "这个对话没有可用的命令" else "没有找到匹配的命令")
        } else if (skill != null && owner != null) {
            val folder = saved.string("folder")
            androidx.compose.runtime.key(owner, skill.query, folder) {
                SkillTray(vm, owner, skill.query, folder, onDismiss = { dismissed = input.text }) { row ->
                    if (stillEditing()) {
                        vm.workspace.addReference(row)
                        applySuggestion(dropTrigger(input.text, skill))
                    }
                }
            }
        }
        Column(Modifier.fillMaxWidth().testTag("composer-card").composerSurface(lift).padding(start = 6.dp, end = 6.dp, top = 6.dp, bottom = 4.dp)) {
            GuideTip("voice", "按住麦克风说话，松手后文字会放进输入框。", Modifier.padding(start = 10.dp, end = 10.dp, top = 6.dp))
            StatusLine(chat, ws, saved, note, vm, if (rec != null) null else awayReason(s.app, raw, s.catalog), voice.pill, canOpen = caps.open, capsNote = sendNote, catalog = s.catalog)
            if (!voice.active) Attachments(saved, vm, app = s.app, raw = raw, ws = ws)
            if (!voice.active && !newPage && codexCaps != null) {
                CodexActiveStrip(chat, raw, saved, codexCaps, vm, onOpenModePanel = openCodexModePanel)
            }
            // While recording, the card shows what is heard in place of the text box (web: the box becomes the recorder).
            if (voice.active) VoiceLive(voice, Modifier.padding(horizontal = 10.dp, vertical = 8.dp))
            else Box(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp)) {
                if (input.text.isEmpty()) Text(placeholder, style = MaterialTheme.typography.bodyLarge, color = p.muted)
                BasicTextField(
                    input,
                    {
                        if (it.text != dismissed) dismissed = null
                        input = it
                        controller.edit(it.text)
                        if (rec != null && it.text.isNotBlank()) vm.desk.warm(rec.key)
                        if (showSlashMenu && !it.text.startsWith("/")) showSlashMenu = false
                    },
                    Modifier.fillMaxWidth().heightIn(min = 24.dp, max = maxField).testTag("composer").focusRequester(requester)
                        .semantics { contentDescription = "输入消息" }
                        .onPreviewKeyEvent { event ->
                            if (event.type == KeyEventType.KeyDown && event.key == Key.Enter && event.isCtrlPressed) { send(); true } else false
                        },
                    enabled = chat.ready && !(s.chat?.kind == "side_chat" && readOnly) && !checkingBranch,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(color = p.text),
                    cursorBrush = SolidColor(p.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
                    interactionSource = focus,
                )
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                if (voice.active) VoiceBar(voice, Modifier.weight(1f))
                // A new conversation's page (0.8, web): words only, sent once the conversation exists; no files or chips yet.
                else if (newPage) Spacer(Modifier.weight(1f))
                else {
                    if (caps.attachments || caps.slashCommands) {
                        TeleplyIconButton(TeleplyIcons.Plus, "添加附件或引用", {
                            menus?.show(MenuRequest(plus.bounds, MenuPlacement.BelowStart, "添加附件或引用", width = 240.dp) {
                                AttachMenu(
                                    s.app, ws.ready, pickers, vm, s.catalog,
                                    onShowCommands = if (allSlashItems.isNotEmpty()) ({ showSlashMenu = true }) else null,
                                )
                            })
                        }, modifier = Modifier.menuAnchor(plus), style = IconButtonStyle.Plain, tint = p.muted, enabled = ws.ready)
                    }
                    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (rec != null && rec.pick("model") != null) {
                            // 遥应二代: what counts now, the same words as on the computer; a tap there or here counts at once.
                            val model = deskModelWords(rec, saved)
                            ComposerChip(model, {
                                vm.desk.askChoices(rec.key)
                                menus?.show(MenuRequest(modelAnchor.bounds, MenuPlacement.BelowStart, "模型", width = 300.dp, maxHeight = 480.dp) { DeskModelMenu(vm, rec.key) })
                            }, narrow, description = "模型：$model", modifier = Modifier.menuAnchor(modelAnchor), enabled = !readOnly)
                            rec.pick("permission")?.let { mode ->
                                ComposerChip(mode.label, {
                                    vm.desk.askChoices(rec.key)
                                    menus?.show(MenuRequest(permitAnchor.bounds, MenuPlacement.BelowStart, "哪些事要先问我", width = 300.dp) { DeskPermissionMenu(vm, rec.key) })
                                }, narrow, selected = mode.value == "plan", description = "哪些事要先问我：${mode.label}", modifier = Modifier.menuAnchor(permitAnchor), enabled = !readOnly)
                            }
                            if (codexCaps?.hasModePanel == true) CodexGearButton(codexChosen ?: JSONObject(), codexCaps, narrow, openCodexModePanel, Modifier.menuAnchor(modeAnchor), !ws.busy)
                        } else if (!info.legacy) {
                            val kinds = live.settings.filter { it == "model" || it == "permission" }
                            LaunchedEffect(ws.key, ws.ready, kinds) {
                                if (ws.ready && ws.key == chat.key && kinds.isNotEmpty()) vm.workspace.loadAgentChoices()
                            }
                            val choices = remember(ws.choices) { json(ws.choices) }
                            kinds.forEach { kind ->
                                val choice = choices.optJSONObject(kind) ?: return@forEach
                                val title = if (kind == "model") "模型" else "权限"
                                val label = choice.string("current_label").ifBlank { title }
                                val anchor = if (kind == "model") modelAnchor else modeAnchor
                                ComposerChip(label, {
                                    menus?.show(MenuRequest(anchor.bounds, MenuPlacement.BelowStart, title, width = 300.dp) {
                                        AgentChoiceMenu(kind, choice, vm.workspace) { confirm = it }
                                    })
                                }, narrow, description = "$title：$label", modifier = Modifier.menuAnchor(anchor), enabled = !readOnly && !ws.busy)
                            }
                        } else if (chipAway(s.app, raw, s.catalog)) {
                            // Not open on the computer: the chip opens it there, as its menus would act on another conversation
                            // (web codex-ui.js, claude-ui.js "away"); the mode chip waits until then.
                            if (caps.open) ComposerChip("电脑上打开", vm.workspace::openOnComputer, narrow, description = "电脑上打开这个对话", away = true, enabled = !ws.busy)
                        } else if (codexCaps != null) {
                            val (model, _, _) = chipLabels(s.app, raw, saved, s.catalog)
                            val showModel = "model" in live.settings
                            if (showModel) {
                                ComposerChip(model, {
                                    menus?.show(MenuRequest(modelAnchor.bounds, MenuPlacement.BelowStart, "模型", width = 300.dp, scrolls = false, maxHeight = 480.dp) { ModelMenu(vm) })
                                }, narrow, description = "模型：$model", modifier = Modifier.menuAnchor(modelAnchor))
                            }
                            if (codexCaps.hasModePanel) {
                                CodexGearButton(
                                    chosen = codexChosen ?: JSONObject(),
                                    caps = codexCaps,
                                    narrow = narrow,
                                    onClick = openCodexModePanel,
                                    modifier = Modifier.menuAnchor(modeAnchor),
                                    enabled = !ws.busy,
                                )
                            }
                        } else {
                            val (model, mode, planMode) = chipLabels(s.app, raw, saved, s.catalog)
                            val showModel = "model" in live.settings
                            // A2：控制态里有 capabilities_now 时只看此刻 settings；没有时连同 Codex 布局的旧规则。
                            val showMode = modeAvailable(live, layout, hasCapsNow(raw))
                            val modeName = if ("permission" in live.settings && "mode" !in live.settings) "权限" else "模式"
                            if (showModel) {
                                ComposerChip(model, {
                                    menus?.show(MenuRequest(modelAnchor.bounds, MenuPlacement.BelowStart, "模型", width = 300.dp, scrolls = false, maxHeight = 480.dp) { ModelMenu(vm) })
                                }, narrow, description = "模型：$model", modifier = Modifier.menuAnchor(modelAnchor))
                            }
                            if (showMode) {
                                ComposerChip(mode, {
                                    menus?.show(MenuRequest(modeAnchor.bounds, MenuPlacement.BelowStart, modeName, width = 280.dp) { ModeMenu(vm) { confirm = it } })
                                }, narrow, selected = planMode, description = "$modeName：$mode", modifier = Modifier.menuAnchor(modeAnchor))
                            }
                        }
                    }
                }
                MicButton(vm, voice, s, { input.selection.min to input.selection.max }) { note = it }
                if (!voice.active) SendButton(
                    plan.label, canSend, chat.submitting, send,
                    onLongPress = if (plan.longPressQueues) ({ menus?.show(MenuRequest(sendAnchor.bounds, MenuPlacement.BelowEnd, "发送方式", width = 260.dp) { MenuRow("排队到这一轮结束后再发", { if (chat.key == controller.state.value.key && chat.key == vm.workspace.state.value.key) controller.send(true) }) }) }) else null,
                    modifier = Modifier.menuAnchor(sendAnchor),
                )
            }
        }
    }
    confirmCompactClearDraft?.let { clearDraft ->
        val expectedKey = chat.key
        val percent = runtimeContextPercent(runtimeOf(s, raw))
        CompactConfirmDialog(
            percent = percent,
            onConfirm = {
                confirmCompactClearDraft = null
                controller.runCodexCommand("/compact", expectedKey = expectedKey, clearMatchingDraft = clearDraft)
            },
            onDismiss = { confirmCompactClearDraft = null },
        )
    }
    if (showGoalDialog) {
        val expectedKey = chat.key
        CodexGoalDialog(
            initial = codexCaps?.mobileActions?.goal?.objective.orEmpty(),
            onConfirm = { objective ->
                showGoalDialog = false
                controller.startCodexGoal(objective, expectedKey = expectedKey)
            },
            onDismiss = { showGoalDialog = false },
        )
    }
    confirm?.let { option ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text("确认改成「${option.string("name")}」？") },
            text = { Text(option.string("description")) },
            confirmButton = {
                TextButton(onClick = {
                    confirm = null
                    if (!info.legacy) vm.workspace.chooseAgentSetting("permission", option.string("value"), confirmed = true)
                    else vm.workspace.action("deepseek/permission", JSONObject().put("preset", option.string("value")).put("confirmed", true))
                }) { Text("确认选择此权限") }
            },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("取消") } },
        )
    }
}

@Composable
private fun MenuScope.AgentChoiceMenu(kind: String, choice: JSONObject, controller: WorkspaceController, confirm: (JSONObject) -> Unit) {
    val current = choice.string("current")
    // A conversation with its own model or permission can go back to the computer's setting (value "", as iOS and web).
    if (current.isNotBlank()) MenuRow("跟电脑设置", { controller.chooseAgentSetting(kind, "") })
    for (option in choice.rows("options") { it }) {
        if (kind == "permission") {
            val value = option.string("value")
            MenuRow(option.string("name"), {
                if (option.optBoolean("confirm")) confirm(option) else controller.chooseAgentSetting(kind, value)
            }, detail = option.string("description"), trailing = if (current == value) MenuTrailing.Checked else MenuTrailing.None)
        } else {
            val id = option.string("id")
            val label = option.string("label").ifBlank { id }
            val efforts = lowFirst(option.rows("efforts") { it }) { it.string("id") }
            if (efforts.isEmpty()) MenuRow(label, { controller.chooseAgentSetting(kind, id) },
                trailing = if (current == id) MenuTrailing.Checked else MenuTrailing.None)
            for (effort in efforts) {
                val level = effort.string("id")
                MenuRow("$label · ${effort.string("label")}", { controller.chooseAgentSetting(kind, id, level) },
                    trailing = if (current == id && choice.string("effort") == level) MenuTrailing.Checked else MenuTrailing.None)
            }
        }
    }
}

/**
 * Model and mode chips (web .composer-chip): transparent capsule, 12sp/500 (11sp under 370dp), a small arrow. An [away]
 * chip (电脑上打开, web .is-away) takes the accent colour and no arrow: it opens no menu.
 */
@Composable
private fun ComposerChip(text: String, onClick: () -> Unit, narrow: Boolean, selected: Boolean = false, description: String, modifier: Modifier = Modifier, away: Boolean = false, enabled: Boolean = true) {
    val p = LocalTeleply.current
    val tint = (if (selected) p.onSelected else if (away) p.accent else p.muted).copy(alpha = if (enabled) 1f else 0.45f)
    Row(
        modifier.minimumInteractiveComponentSize().heightIn(min = 32.dp).widthIn(max = 150.dp).clip(CircleShape)
            .background(if (selected) p.selected else Color.Transparent)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = description; if (selected) stateDescription = "计划模式" }
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = MaterialTheme.typography.labelMedium.copy(fontSize = if (narrow) 11.sp else 12.sp), color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        if (!away) Icon(TeleplyIcons.ChevronDown, contentDescription = null, tint = tint, modifier = Modifier.padding(start = 2.dp).size(12.dp))
    }
}

/** Claude's recorded modes by the names its desktop gives them (web claude-ui.js modeShown). */
private val ClaudeModes = mapOf("auto" to "Auto", "default" to "Manual", "acceptEdits" to "Accept edits")

/**
 * What the chips say, per source (spec 4.3): Codex model·effort and 普通执行/计划; DeepSeek model and permission.
 * Claude as the web paints it (claude-ui.js paint): the desktop's model label, else the name kept for the recorded
 * model, else its id; the recorded effort, else the desktop's; the desktop's mode, else the recorded one. So a
 * conversation the computer is not showing reads "Opus 5.5 · 高" and "Auto", not its bare id and 默认 (10-27).
 */
fun chipLabels(app: String, raw: JSONObject, saved: JSONObject, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): Triple<String, String, Boolean> {
    val settings = raw.optJSONObject("settings") ?: JSONObject()
    return when (catalog.cardLayout(app)) {
        "claude.v1" -> {
            val name = listOf(raw.string("model_label"), raw.string("recorded_label"), settings.string("model")).firstOrNull { it.isNotBlank() }
            val recorded = settings.string("effort")
            val effort = if (recorded.isNotBlank()) effortName(recorded) else raw.string("effort_label")
            val shown = raw.string("mode_label")
            val plan = if (shown.isNotBlank()) shown.startsWith("plan", ignoreCase = true) else settings.string("mode") == "plan"
            val mode = if (plan) "计划模式" else shown.ifBlank { ClaudeModes[settings.string("mode")] ?: "普通执行" }
            Triple(if (name == null) "模型" else "$name · ${effort.ifBlank { "默认" }}", mode, plan)
        }
        "deepseek.v1" -> {
            val model = settings.string("model").ifBlank { "模型" }
            val effort = effortName(settings.string("reasoningEffort"))
            Triple(if (effort.isNotBlank()) "$model · $effort" else model, raw.string("permission_name").ifBlank { "权限" }, false)
        }
        "codex.v1" -> {
            val chosen = saved.optJSONObject("settings") ?: settings
            val id = chosen.string("model")
            val name = raw.optJSONObject("catalog")?.rows("models") { it }?.firstOrNull { it.string("id") == id }?.string("name")?.ifBlank { null } ?: id.ifBlank { "模型" }
            val effort = effortName(chosen.string("effort"))
            val plan = chosen.string("mode") == "plan"
            val modeLabel = when {
                plan -> "计划"
                chosen.optBoolean("managed", false) -> "后台执行"
                else -> "普通执行"
            }
            Triple(if (effort.isNotBlank()) "$name · $effort" else name, modeLabel, plan)
        }
        else -> {
            val model = listOf(raw.string("model_label"), settings.string("model")).firstOrNull { it.isNotBlank() } ?: "模型"
            val mode = listOf(raw.string("mode_label"), raw.string("permission_name"), settings.string("mode")).firstOrNull { it.isNotBlank() } ?: "模式"
            Triple(model, mode, false)
        }
    }
}

/** The computer read the conversation and it is not the one open there (its state says `available` false). */
private fun notOnComputer(raw: JSONObject) = raw.has("available") && !raw.optBoolean("available")

/**
 * The model chip says 电脑上打开 and opens the conversation there instead of its menu (web codex-ui.js and
 * claude-ui.js "away"): Codex not open on the computer; Claude not shown there with nothing recorded, since a pick in a
 * recorded Claude conversation switches the computer to it by itself.
 */
fun chipAway(app: String, raw: JSONObject, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): Boolean {
    if (!notOnComputer(raw)) return false
    return when (catalog.cardLayout(app)) {
        "codex.v1" -> true
        "claude.v1" -> (raw.optJSONObject("settings") ?: JSONObject()).string("model").isBlank()
        else -> false
    }
}

/**
 * Why the next message cannot go now, in the computer's own words, for the status line: otherwise the send button
 * stays grey with no word on why (10-27). Claude's messages go all the same (the computer opens the conversation
 * itself, as on the web), so only its away chip says why there.
 */
fun awayReason(app: String, raw: JSONObject, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): String? {
    val layout = catalog.cardLayout(app)
    if (!notOnComputer(raw) || layout == "claude.v1" && !chipAway(app, raw, catalog)) return null
    return raw.string("reason").ifBlank { if (layout == "deepseek.v1" || !catalog.can(app) { it.open }) null else "电脑上没有打开这个对话；点「电脑上打开」后再发" }
}

/**
 * Whether a message can go while the computer shows another conversation: Claude's can (web sendConv; the computer
 * opens it, Windows 0.27.0-dev.19 and later), the others' cannot.
 */
fun sendsWhileAway(app: String, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin) = catalog.cardLayout(app) == "claude.v1"

/**
 * Claude's effort choices in the model menu. The desktop shows them as named levels (Low, Medium, High…) or as one
 * slider: its steps are listed, at most 20, by the names the computer learnt for them, else the current one's label or
 * 第 N 档 (web renderCatalog); names in the chip's words ([claudeEffortLabel]). A slider without a step above 0 lists none: on the iPhone a list of named levels taken for
 * a slider with a step of 0 made the app quit (0.5.0, 10-27). [steps] are (value, label); [slider] is the effort a
 * picked step is set on, null for named levels.
 */
internal class ClaudeEfforts(val steps: List<Pair<String, String>>, val selected: String?, val slider: JSONObject?)

/** Claude's effort levels by the first word of the desktop's names (claude_control EFFORT_LABELS), as Claude records them. */
private val ClaudeLevels = mapOf("low" to "low", "medium" to "medium", "high" to "high", "extra" to "xhigh", "max" to "max")

/**
 * A Claude effort level's name in the menu. The desktop's own are long ("Medium Recommended", "Max 3.5× or more
 * usage"), and six of them were cut to "Med", "Hig" in the menu's row (user 10-27): a level goes by the word the model
 * chip uses for it (effortName: 中, 极高, 最高), as on the web's chip; one not known keeps its first word (Ultracode).
 */
fun claudeEffortLabel(name: String): String {
    val word = name.trim().substringBefore(' ')
    return ClaudeLevels[word.lowercase()]?.let(::effortName) ?: word
}

internal fun claudeEfforts(efforts: List<JSONObject>): ClaudeEfforts {
    val slider = efforts.singleOrNull()?.takeIf { it.optJSONObject("range") != null }
        ?: return ClaudeEfforts(lowFirst(efforts.map { it.string("name") }.filter { it.isNotBlank() }) { it.trim().substringBefore(' ') }.map { it to claudeEffortLabel(it) }, efforts.find { it.optBoolean("selected") }?.string("name"), null)
    val range = slider.getJSONObject("range")
    val min = range.optDouble("min", 0.0)
    val max = range.optDouble("max", Double.NaN)
    val step = range.optDouble("step", 0.0)
    // A borrowed list has no current step (value null).
    val value = (range.opt("value") as? Number)?.toDouble()
    val values = if (step > 0 && step.isFinite() && min.isFinite()) (0 until 20).map { min + it * step }.filter { it <= max } else emptyList()
    val steps = values.mapIndexed { i, v ->
        val learnt = range.optJSONObject("labels")?.string(v.toInt().toString()).orEmpty().ifBlank { range.string("label").takeIf { v == value }.orEmpty() }
        v.toString() to if (learnt.isNotBlank()) claudeEffortLabel(learnt) else "第 ${i + 1} 档"
    }
    return ClaudeEfforts(steps, value?.toString(), slider)
}

// ---------------------------------------------------------------------------------------------
// The chips' menus (spec 0.4 §4.3): opened from the chip, a tap applies and closes.

/** A DeepSeek model with the provider group it belongs to. */
private class Pick(val provider: String, val group: String, val model: JSONObject)

/**
 * The model list scrolls inside the menu; the effort row under it always stays in view, so a long list never pushes
 * it out of reach.
 */
@Composable
internal fun MenuScope.ChoiceList(efforts: List<Pair<String, String>>, effort: String?, enabled: Boolean, onEffort: (String) -> Unit, footer: @Composable () -> Unit = {}, rows: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) { rows() }
        if (efforts.isNotEmpty()) {
            MenuDivider()
            MenuCaption("推理强度")
            MenuSegments(efforts, effort, enabled, onEffort)
        }
        footer()
    }
}

/**
 * The model chip's menu: models with a check on the current one, then the current model's effort steps.
 * Codex binds the choice to the next message; Claude and DeepSeek switch on the computer, and the status line shows
 * the result. Claude's and DeepSeek's lists show at once as last read and are checked behind (0.8, web): the computer
 * answers from the list it keeps, and only 刷新 has it open Claude's menus again.
 */
@Composable
private fun MenuScope.ModelMenu(vm: ReaderViewModel) {
    val chat by vm.composer.state.collectAsStateWithLifecycle()
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val reader by vm.state.collectAsStateWithLifecycle()
    val app = ws.key?.app ?: return
    val layout = reader.catalog.cardLayout(app)
    val c = vm.workspace
    val raw = remember(chat.control.raw) { json(chat.control.raw) }
    val saved = remember(ws.saved) { json(ws.saved) }
    val choices = remember(ws.choices) { json(ws.choices) }
    val current = raw.optJSONObject("settings") ?: JSONObject()
    LaunchedEffect(app, ws.key) { c.loadChoices(model = current.string("model")) }
    // A menu the computer opened for a pick is closed again with the phone's (web closeMenu).
    DisposableEffect(app, ws.key, layout) { onDispose { if (layout == "claude.v1") c.closeClaudeMenu() } }
    val idle = !ws.busy
    when (layout) {
        "codex.v1" -> {
            val chosen = saved.optJSONObject("settings") ?: current
            val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
            val liveCaps = reader.catalog.capsAt(app, raw)
            val codexCaps = resolveCodexMobileCaps(raw, saved, ws.commands, liveCaps, hasCapsNow(raw))
            val efforts = codexCaps.visibleEfforts.map { it to effortName(it) }
            val footer: @Composable () -> Unit = {
                if (codexCaps.persistentSupported) {
                    MenuHint("∞ 为持续模式（Persistent），适合长任务，与其他强度互斥。")
                }
            }
            ChoiceList(efforts, chosen.string("effort"), idle, { e ->
                val note = if (e == "persistent") "已选持续模式（∞），下条消息生效" else "设置已绑定下一条消息，尚未发送"
                c.selectSettings(codexSelectEffort(chosen, current, e), current, note = note)
            }, footer) {
                if (models.isEmpty()) MenuHint("暂无可选模型")
                models.forEach { m ->
                    val id = m.string("id")
                    val on = id == chosen.string("model")
                    MenuRow(m.string("name").ifBlank { id }, {
                        if (!on) c.selectSettings(codexSelectModel(chosen, m), current)
                    }, trailing = check(on), enabled = idle)
                }
            }
        }
        "claude.v1" -> {
            val catalog = choices.optJSONObject("source_catalog")
            if (catalog == null) {
                // Only a conversation never read before waits here: the computer opens Claude's menus once.
                ws.choicesError?.let { MenuHint(it) } ?: MenuLoading("首次读取电脑上的模型列表…")
                return
            }
            val expected = catalog.string("model_id")
            fun set(kind: String, name: String, value: Any) = c.claudeSetting(kind, name, value, expected)
            val refreshing = choices.optBoolean("refreshing") && ws.choicesBusy
            val footer: @Composable () -> Unit = {
                MenuDivider()
                val time = catalog.optLong("updated_at").takeIf { it > 0 }?.let { java.text.SimpleDateFormat("M月d日 HH:mm", java.util.Locale.CHINA).format(java.util.Date(it)) }
                when {
                    refreshing -> MenuLoading("正在电脑上重新读取…")
                    ws.choicesError != null -> MenuHint(ws.choicesError.orEmpty())
                    catalog.optBoolean("borrowed") -> MenuHint("先用同一模型的列表；这个对话现在的选项点「刷新」核对。")
                    time != null -> MenuHint("列表读于 $time；选了以后应用到这个对话。")
                }
                MenuRow("刷新电脑上的列表", { c.loadChoices(fresh = true, model = current.string("model")) }, detail = "会在电脑上打开 Claude 的模型菜单读一遍", enabled = idle && !refreshing, dismissOnClick = false)
            }
            // Named levels or one slider's steps (claudeEfforts: a slider without a usable step lists none).
            val efforts = claudeEfforts(catalog.rows("effort") { it })
            val slider = efforts.slider
            ChoiceList(efforts.steps, efforts.selected, idle, { v -> if (slider != null) set("effort", slider.string("name"), v.toDouble()) else set("effort", v, true) }, footer) {
                catalog.rows("model") { it }.forEach { m ->
                    val on = m.optBoolean("selected")
                    MenuRow(m.string("name"), { if (!on) set("model", m.string("name"), true) }, trailing = check(on), enabled = idle)
                }
                catalog.rows("fast") { it }.forEach { f ->
                    val on = f.optBoolean("selected")
                    MenuRow(f.string("name"), { set("fast", f.string("name"), !on) }, trailing = check(on), enabled = idle)
                }
            }
        }
        "deepseek.v1" -> {
            val catalog = choices.optJSONObject("source_catalog")
            if (catalog == null) {
                ws.choicesError?.let { MenuHint(it) } ?: MenuLoading("正在读取电脑上的模型…")
                return
            }
            val groups = catalog.rows("groups") { it }
            val picks = groups.flatMap { g -> g.rows("models") { Pick(g.string("id"), g.string("name"), it) } }
            val selected = picks.find { it.model.string("id") == current.string("model") }
            fun efforts(m: JSONObject) = lowFirst(m.optJSONObject("reasoning")?.rows("efforts") { it }.orEmpty()) { it.string("id") }
            fun choose(pick: Pick, effort: String?) = c.action("deepseek/model", JSONObject().put("settings", JSONObject().put("provider", pick.provider).put("model", pick.model.string("id")).apply { if (!effort.isNullOrBlank()) put("reasoningEffort", effort) }))
            val steps = selected?.let { pick -> efforts(pick.model).map { it.string("id") to it.string("name").ifBlank { it.string("id") } } }.orEmpty()
            val refreshing = choices.optBoolean("refreshing") && ws.choicesBusy
            val footer: @Composable () -> Unit = {
                MenuDivider()
                if (refreshing) MenuLoading("正在电脑上重新读取…")
                else if (ws.choicesError != null) MenuHint(ws.choicesError.orEmpty())
                MenuRow("刷新列表", { c.loadChoices(fresh = true) }, enabled = idle && !refreshing, dismissOnClick = false)
            }
            ChoiceList(steps, current.string("reasoningEffort"), idle, { e -> selected?.let { choose(it, e) } }, footer) {
                var group = ""
                picks.forEach { pick ->
                    if (groups.size > 1 && pick.group != group) { group = pick.group; MenuCaption(group) }
                    val on = pick === selected
                    MenuRow(pick.model.string("name").ifBlank { pick.model.string("id") }, {
                        // Keeps the current effort when the new model has it; otherwise the computer picks its default.
                        if (!on) choose(pick, current.string("reasoningEffort").takeIf { e -> efforts(pick.model).any { it.string("id") == e } })
                    }, trailing = check(on), enabled = idle)
                }
            }
        }
        else -> MenuHint("暂无可选模型")
    }
}

/** The mode chip's menu: Codex 普通执行／计划, Claude the desktop's modes, DeepSeek the permissions (some confirm first). */
@Composable
private fun MenuScope.ModeMenu(vm: ReaderViewModel, onConfirm: (JSONObject) -> Unit) {
    val chat by vm.composer.state.collectAsStateWithLifecycle()
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val reader by vm.state.collectAsStateWithLifecycle()
    val app = ws.key?.app ?: return
    val layout = reader.catalog.cardLayout(app)
    val c = vm.workspace
    val raw = remember(chat.control.raw) { json(chat.control.raw) }
    val saved = remember(ws.saved) { json(ws.saved) }
    val idle = !ws.busy
    val current = raw.optJSONObject("settings") ?: JSONObject()
    when (layout) {
        "codex.v1" -> {
            val chosen = saved.optJSONObject("settings") ?: current
            val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
            val mode = chosen.string("mode").ifBlank { "default" }
            listOf(Triple("default", "普通执行", null), Triple("plan", "计划", "先出计划，你确认后再执行")).forEach { (value, label, detail) ->
                MenuRow(label, {
                    if (mode != value) {
                        val next = if (value == "plan") codexSelectPlan(chosen, current, models) else codexSelectDefaultMode(chosen, current, models)
                        c.selectSettings(next, current)
                    }
                }, detail = detail, trailing = check(mode == value), enabled = idle)
            }
        }
        "claude.v1" -> {
            val options = raw.rows("mode_options") { it }
            if (options.isEmpty()) MenuHint("暂无可选模式")
            options.forEach { option ->
                val on = current.string("mode") == option.string("name")
                MenuRow(option.string("label").ifBlank { option.string("name") }, {
                    if (!on) c.claudeSetting("mode", option.string("name"))
                }, trailing = check(on), enabled = idle)
            }
        }
        "deepseek.v1" -> {
            LaunchedEffect(ws.key) { c.loadChoices() }
            val choices = remember(ws.choices) { json(ws.choices) }
            val permissions = choices.optJSONObject("permissions")
            if (permissions == null) {
                ws.choicesError?.let { MenuHint(it) } ?: MenuLoading("正在读取电脑上的权限…")
                return
            }
            permissions.rows("options") { it }.forEach { option ->
                val on = raw.string("permission") == option.string("value")
                MenuRow(option.string("name"), {
                    if (!on) {
                        if (option.optBoolean("confirm")) onConfirm(option)
                        else c.action("deepseek/permission", JSONObject().put("preset", option.string("value")).put("confirmed", false))
                    }
                }, detail = option.string("description").ifBlank { null }, trailing = check(on), enabled = idle)
            }
            val refreshing = choices.optBoolean("refreshing") && ws.choicesBusy
            MenuDivider()
            if (refreshing) MenuLoading("正在电脑上重新读取…")
            else if (ws.choicesError != null) MenuHint(ws.choicesError.orEmpty())
            MenuRow("刷新列表", { c.loadChoices(fresh = true) }, enabled = idle && !refreshing, dismissOnClick = false)
        }
        else -> MenuHint("暂无可选设置")
    }
}

// ---------------------------------------------------------------------------------------------
// Attachments: the ＋ menu of both composers, and the tiles inside the card.

// An authority is a provider name, optionally qualified by Android's numeric user ID.
// Reject escaped or ambiguous authorities before Android decodes them (including %2e and %40).
private val externalProvider = Regex("(?:[0-9]+@)?([A-Za-z0-9_][A-Za-z0-9_.-]*)")

internal fun droppedUris(uris: List<String>, ownPackage: String): List<String> = uris.filter { raw ->
    if (!raw.startsWith("content://", ignoreCase = true)) return@filter false
    val authority = raw.substringAfter("://").substringBefore('/').substringBefore('?').substringBefore('#')
    val provider = externalProvider.matchEntire(authority)?.groupValues?.get(1) ?: return@filter false
    !provider.equals(ownPackage, ignoreCase = true) && !provider.startsWith("$ownPackage.", ignoreCase = true)
}

// Both pickers and drops are external input. Require an explicit read grant before even asking for the MIME type.
internal fun <T> grantedAttachments(items: List<T>, hasGrant: (T) -> Boolean): List<T> =
    items.filter { runCatching { hasGrant(it) }.getOrDefault(false) }

internal fun Context.readableAttachments(external: List<String>): List<Uri> =
    grantedAttachments(external.map { Uri.parse(it).normalizeScheme() }) { uri ->
        checkUriPermission(uri, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_READ_URI_PERMISSION) ==
            PackageManager.PERMISSION_GRANTED
    }

internal fun canAttachPhoneFiles(owner: ChatKey?, ws: WorkspaceState, chat: ComposerState,
                                catalog: AgentCatalogSnapshot, sideChat: Boolean): Boolean {
    if (owner == null || owner != ws.key || !ws.ready) return false
    if (owner.chat == "@new") return ws.pane == "new" && !ws.busy &&
        catalog.allowsNewAttachments(owner.app) && catalog.info(owner.app).caps.attachments
    if (owner != chat.key || owner.chat.startsWith("new:")) return false
    val control = json(chat.control.raw)
    if (sideChat && control.length() == 0) return false
    val live = catalog.capsAt(owner.app, control)
    return live.attachments && live.sendModes.isNotEmpty()
}

internal fun ReaderViewModel.canAttach(owner: ChatKey?): Boolean =
    canAttachPhoneFiles(owner, workspace.state.value, composer.state.value, state.value.catalog, state.value.chat?.kind == "side_chat")

/** Bind the drag to the draft that accepted it, even if the conversation changes before release. */
@Composable
fun attachDropModifier(vm: ReaderViewModel, owner: ChatKey?, onHover: (Boolean) -> Unit): Modifier {
    val context = LocalContext.current
    val activity = LocalActivity.current
    val hover by rememberUpdatedState(onHover)
    val target = remember(vm, activity, context) {
        object : DragAndDropTarget {
            var destination: ChatKey? = null
            override fun onEntered(event: DragAndDropEvent) { hover(true) }
            override fun onExited(event: DragAndDropEvent) { hover(false) }
            override fun onEnded(event: DragAndDropEvent) { destination = null; hover(false) }
            override fun onDrop(event: DragAndDropEvent): Boolean {
                hover(false)
                val owner = destination ?: return false
                if (!vm.canAttach(owner)) return false
                val drag = event.toAndroidDragEvent()
                val clip = drag.clipData ?: return false
                val items = droppedUris((0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri?.toString() }, context.packageName)
                if (items.isEmpty()) return false
                val grant = runCatching { activity?.requestDragAndDropPermissions(drag) }.getOrNull() ?: return false
                val picks = context.readableAttachments(items)
                if (picks.size != clip.itemCount) vm.workspace.attachmentNote(owner,
                    newLabel("部分文件没有读取权限，请重新选择", "Some files have no read permission. Select them again."))
                if (picks.isEmpty()) { grant.release(); return false }
                vm.readingPicks.resolve(vm, context, owner, picks, photos = true).invokeOnCompletion { grant.release() }
                return true
            }
        }
    }
    return Modifier.dragAndDropTarget(shouldStartDragAndDrop = {
        target.destination = owner
        activity != null && vm.canAttach(owner)
    }, target = target)
}

/** Over the conversation while files are dragged over it (12-15). */
@Composable
fun BoxScope.AttachDropHint() {
    val p = LocalTeleply.current
    Box(
        Modifier.matchParentSize().padding(8.dp)
            .background(p.page.copy(alpha = 0.85f), RoundedCornerShape(16.dp))
            .border(2.dp, p.accent, RoundedCornerShape(16.dp))
            .testTag("attach-drop-hint"),
        contentAlignment = Alignment.Center,
    ) { Text("松手把文件加到这条消息", style = MaterialTheme.typography.titleSmall, color = p.accent) }
}

/** The phone's pickers for ＋, remembered by the composer so a result still arrives after the menu closed. */
@Stable
class AttachPickers internal constructor(private val photoPicker: () -> Unit, private val filePicker: () -> Unit, private val cameraApp: () -> Unit) {
    fun photo() = photoPicker()
    fun file() = filePicker()
    fun camera() = cameraApp()
}

/** Fixed registry names let an outstanding result reach a re-created composer. Its destination is
 * captured before launch. A refresh, rotation or another chat being on screen cannot retarget it. */
@Composable
fun rememberAttachPickers(vm: ReaderViewModel, onNote: (String) -> Unit): AttachPickers {
    val context = LocalContext.current
    val registry = checkNotNull(LocalActivityResultRegistryOwner.current).activityResultRegistry
    val inbox = remember(vm) { vm.readingPicks }
    val note by rememberUpdatedState(onNote)
    var savedOwner by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    var shot by rememberSaveable { mutableStateOf<Uri?>(null) }
    val activeOwner = vm.workspace.state.value.key
    val launchers = remember(registry, vm) {
        object {
            lateinit var photo: ActivityResultLauncher<PickVisualMediaRequest>
            lateinit var file: ActivityResultLauncher<Array<String>>
            lateinit var camera: ActivityResultLauncher<Uri>
        }
    }
    fun finish(): ChatKey? {
        val restored = savedOwner
        savedOwner = null
        return inbox.finish() ?: restored?.let { ChatKey(it[0], it[1], it[2], it[3]) }
    }
    fun picked(uris: List<Uri>, photos: Boolean) {
        val destination = finish() ?: return
        val items = droppedUris(uris.map { it.toString() }, context.packageName)
        val allowed = context.readableAttachments(items)
        if (allowed.size != uris.size) note(newLabel("部分文件没有读取权限，请重新选择", "Some files have no read permission. Select them again."))
        if (allowed.isNotEmpty()) inbox.resolve(vm, context, destination, allowed, photos)
    }
    DisposableEffect(registry, vm) {
        launchers.photo = registry.register("teleply.attach.photos", ActivityResultContracts.PickMultipleVisualMedia(PICK_MOST)) { picked(it, true) }
        launchers.file = registry.register("teleply.attach.documents", ActivityResultContracts.OpenMultipleDocuments()) { picked(it, false) }
        launchers.camera = registry.register("teleply.attach.camera", ActivityResultContracts.TakePicture()) { ok ->
            val uri = shot
            shot = null
            val destination = finish()
            if (ok && uri != null && destination != null) inbox.receive(vm, context, destination, listOf(uri to true))
        }
        onDispose {
            launchers.photo.unregister()
            launchers.file.unregister()
            launchers.camera.unregister()
        }
    }
    fun start(launch: () -> Unit) {
        val owner = activeOwner ?: return
        if (!vm.canAttach(owner) || !inbox.start(owner)) return
        savedOwner = arrayListOf(owner.scope, owner.device, owner.chat, owner.app)
        try { launch() } catch (_: Exception) {
            finish()
            note(if (shot != null) "这台手机没有可用的相机" else "无法打开选择器")
            shot = null
        }
    }
    return AttachPickers(
        { start { launchers.photo.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) } },
        { start { launchers.file.launch(arrayOf("*/*")) } },
        { start { PlatformFiles.captureUri(context).also { shot = it; launchers.camera.launch(it) } } },
    )
}

/** ＋ (web newAddMenu, spec 4.3 and 4.4): the camera, the phone's photos and files, the computer's files, references. */
@Composable
fun MenuScope.AttachMenu(app: String, ready: Boolean, pickers: AttachPickers, vm: ReaderViewModel, catalog: AgentCatalogSnapshot = LocalAgentCatalog.current, onShowCommands: (() -> Unit)? = null) {
    val caps = catalog.info(app).caps
    val layout = catalog.cardLayout(app)
    // A2：「引用技能」不再按助手名字藏：说明书有 skills 就按此刻能力，老电脑沿用旧规则。
    val raw = runCatching { JSONObject(vm.composer.state.value.control.raw) }.getOrDefault(JSONObject())
    val live = catalog.capsAt(app, raw)
    if (caps.attachments) {
        val phoneReady = ready && vm.canAttach(vm.workspace.state.value.key)
        val zh = LocalConfiguration.current.locales[0].language == "zh"
        GuideTip("image", if (zh) "可多选照片和视频，录音从手机文件添加。" else "Choose photos and videos together. Add recordings from Files.",
            Modifier.padding(start = 20.dp, end = 20.dp, top = 14.dp, bottom = 2.dp))
        MenuRow(if (zh) "拍照" else "Camera", pickers::camera, icon = TeleplyIcons.Camera, enabled = phoneReady)
        MenuRow(if (zh) "照片和视频" else "Photos and videos", pickers::photo, icon = TeleplyIcons.Image, enabled = phoneReady)
        MenuRow(if (zh) "手机文件" else "Files", pickers::file, icon = TeleplyIcons.File,
            detail = if (zh) "录音、视频等 · 每个最多 64 MiB" else "Audio, video and more · 64 MiB each", enabled = phoneReady)
        MenuRow("从电脑选择文件", { vm.workspace.panel("remote") }, icon = TeleplyIcons.Window, enabled = ready)
        MenuRow("引用对话", { vm.workspace.panel("chat") }, icon = TeleplyIcons.Chat, enabled = ready)
    }
    if (skillsAvailable(live, layout)) MenuRow("引用技能", { vm.workspace.panel("skill") }, icon = TeleplyIcons.Skill, enabled = ready)
    if (onShowCommands != null) {
        MenuDivider()
        MenuRow("命令（/）", onShowCommands, icon = TeleplyIcons.Settings, detail = "查看当前对话可用命令", enabled = ready)
    }
}

/**
 * Attachment and reference tiles inside the card; each removable, failures say why (spec 8.2). A picture shows itself
 * and opens large when tapped (user 10-27, as on the iPhone).
 */
@Composable
fun Attachments(saved: JSONObject, vm: ReaderViewModel, app: String = "", raw: JSONObject = JSONObject(), ws: WorkspaceState? = null) {
    val uploads = saved.rows("uploads") { it }
    val refs = saved.rows("references") { it }
    if (uploads.isEmpty() && refs.isEmpty()) return
    var looking by remember { mutableStateOf<String?>(null) }
    val showImageWarn = app == "deepseek" && uploads.any { it.optBoolean("image") } &&
        raw.has("images") && !raw.isNull("images") && !raw.optBoolean("images", true)
    if (showImageWarn) {
        val p = LocalTeleply.current
        val currentSettings = raw.optJSONObject("settings") ?: JSONObject()
        val currentModelId = currentSettings.string("model")
        val dsCatalog = vm.workspace.cachedDeepSeekModels()
        val picks = dsCatalog?.rows("groups") { it }.orEmpty().flatMap { g -> g.rows("models") { Pick(g.string("id"), g.string("name"), it) } }
        val currentModelName = picks.find { it.model.string("id") == currentModelId }?.model?.string("name")?.ifBlank { null } ?: currentModelId.ifBlank { "当前模型" }
        val imagePick = picks.firstOrNull { it.model.optBoolean("images", false) }
        Row(Modifier.fillMaxWidth().padding(start = 10.dp, end = 6.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("$currentModelName 看不了图片", style = MaterialTheme.typography.note, color = p.amber, modifier = Modifier.weight(1f, fill = false))
            if (imagePick != null) {
                val targetName = imagePick.model.string("name").ifBlank { imagePick.model.string("id") }
                val effort = currentSettings.string("reasoningEffort")
                PillButton("换成 $targetName", {
                    vm.workspace.action("deepseek/model", JSONObject().put("settings", JSONObject().put("provider", imagePick.provider).put("model", imagePick.model.string("id")).apply { if (effort.isNotBlank()) put("reasoningEffort", effort) }))
                }, style = PillStyle.Text, minHeight = 32.dp, enabled = ws?.busy != true)
            }
        }
    }
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(start = 6.dp, end = 6.dp, top = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        uploads.forEach { row ->
            val image = row.optBoolean("image")
            val name = row.string("name")
            val media = PhoneKind.entries.firstOrNull { it.name == row.string("media") } ?: phoneKind("", name, image)
            val failed = row.string("status") !in setOf("ready", "uploading", "checking")
            val status = when (row.string("status")) {
                "ready" -> null
                "uploading", "checking" -> newLabel("上传中", "Uploading")
                else -> row.string("error").ifBlank { newLabel("上传失败", "Upload failed") }
            }
            val caption = listOfNotNull(media.takeIf { !image }?.label(), status).joinToString(" · ").ifEmpty { null }
            Tile(if (image) TeleplyIcons.Image else TeleplyIcons.File, name, caption, failed,
                newLabel("移除附件 $name", "Remove $name"), row.string("preview").takeIf { image && it.isNotBlank() },
                { looking = it }, fileMark = if (image) null else name) {
                if (ws == null || ws.key == vm.workspace.state.value.key) {
                    vm.readingPicks.forget(row.string("local"))
                    vm.workspace.removeUpload(row.string("local"))
                }
            }
        }
        refs.forEach { ref ->
            val name = ref.string("name").ifBlank { ref.string("title") }
            val media = phoneKind("", name, false).takeIf { ref.string("kind") == "file" && it != PhoneKind.File }
            Tile(if (ref.string("kind") == "skill") TeleplyIcons.Skill else if (ref.string("kind") == "chat") TeleplyIcons.Chat else TeleplyIcons.Folder, name, media?.label(), false, newLabel("移除引用 $name", "Remove $name"), fileMark = media?.let { name }) { vm.workspace.removeReference(ref.string("id")) }
        }
    }
    looking?.let { PhotoViewer(it) { looking = null } }
}

/** [preview]: a picture's preview, drawn small in place of the icon and name, opened large ([onLook]) when tapped. */
@Composable
private fun Tile(icon: androidx.compose.ui.graphics.vector.ImageVector, name: String, status: String?, failed: Boolean, removeLabel: String, preview: String? = null, onLook: (String) -> Unit = {}, fileMark: String? = null, onRemove: () -> Unit) {
    val p = LocalTeleply.current
    val thumbnail by produceState<ImageBitmap?>(null, preview) { value = preview?.let { withContext(Dispatchers.IO) { photoThumbnail(it, 160)?.asImageBitmap() } } }
    val picture = thumbnail
    Row(Modifier.widthIn(max = 280.dp).clip(TeleplyShape.Thumb).background(if (failed) p.stopBg else p.panel).padding(start = if (picture != null) 4.dp else 10.dp), verticalAlignment = Alignment.CenterVertically) {
        if (picture != null && preview != null) {
            Image(picture, contentDescription = "放大看 $name", contentScale = ContentScale.Crop,
                modifier = Modifier.padding(vertical = 4.dp).size(40.dp).clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button) { onLook(preview) })
        } else if (fileMark != null) FileTypeIcon(fileMark, 18.dp)
        else Icon(icon, contentDescription = null, tint = if (failed) p.error else p.muted, modifier = Modifier.size(16.dp))
        if (picture == null || status != null) Column(Modifier.weight(1f, fill = false).padding(start = 6.dp, top = 6.dp, bottom = 6.dp)) {
            // The whole name: two files of a job often differ only in their last words.
            if (picture == null) Text(name, style = MaterialTheme.typography.bodySmall, color = p.text)
            if (status != null) Text(status, style = MaterialTheme.typography.labelSmall, color = if (failed) p.error else p.muted)
        }
        TeleplyIconButton(TeleplyIcons.Close, removeLabel, onRemove, style = IconButtonStyle.Plain, tint = p.muted)
    }
}

/**
 * A picture large (the iPhone opens Quick Look): a picked one's preview, or the whole of one sent with a message, over
 * the whole window; a tap or 返回 closes it.
 */
@Composable
fun PhotoViewer(path: String, onClose: () -> Unit) {
    val picture by produceState<ImageBitmap?>(null, path) { value = withContext(Dispatchers.IO) { photoLarge(path)?.asImageBitmap() } }
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black).clickable(onClickLabel = "关闭", role = Role.Button, onClick = onClose), contentAlignment = Alignment.Center) {
            picture?.let { Image(it, contentDescription = "图片", contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize()) }
            // On a dark round backing, so it shows on a light picture too.
            TeleplyIconButton(TeleplyIcons.Close, "关闭", onClose, modifier = Modifier.align(Alignment.TopEnd).windowInsetsPadding(WindowInsets.safeDrawing).padding(8.dp).background(Color.Black.copy(alpha = 0.5f), CircleShape), style = IconButtonStyle.Plain, tint = Color.White)
        }
    }
}

/**
 * 40dp accent circle, 48dp target, bottom right; shrinks to 0.88 when pressed. [label] is what TalkBack reads:
 * "发送（插话）" while the assistant works (11-27 S1), "发送并排队" when that is the only way, "创建并发送" in a new
 * conversation. [onLongPress], when the assistant takes both, opens 排队 to this turn's end.
 */
@Composable
fun SendButton(label: String, enabled: Boolean, submitting: Boolean, onClick: () -> Unit, onLongPress: (() -> Unit)? = null, modifier: Modifier = Modifier) {
    val p = LocalTeleply.current
    val interaction = remember { MutableInteractionSource() }
    Box(
        modifier.minimumInteractiveComponentSize().size(40.dp)
            .pressScale(interaction, 0.88f)
            .clip(CircleShape)
            .background(if (enabled && !submitting) Color.Black else p.control)
            .then(
                if (onLongPress != null) Modifier.combinedClickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onLongClickLabel = "按住可排队", onLongClick = onLongPress, onClick = onClick)
                else Modifier.clickable(interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick),
            )
            .semantics { contentDescription = label; if (submitting) stateDescription = "提交中" },
        contentAlignment = Alignment.Center,
    ) {
        Icon(TeleplyIcons.Send, contentDescription = null, tint = if (enabled && !submitting) Color(0xFFE7BF43) else p.muted, modifier = Modifier.size(20.dp).graphicsLayer { alpha = if (submitting) 0.5f else 1f })
    }
}


// ---------------------------------------------------------------------------------------------
// Wave102: Codex mobile gear/mode button, active-state strip, slash command tray, mode panel & dialogs.

/**
 * Compact Codex Remote-style gear/mode entry on the composer bottom bar.
 * Stays minimal (gear icon alone) in normal mode so Mic, Attach and Send never get crowded;
 * highlights cleanly when Plan or Managed mode is bound to the next message.
 */
@Composable
private fun CodexGearButton(
    chosen: JSONObject,
    caps: CodexMobileCaps,
    narrow: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val p = LocalTeleply.current
    val modeKey = codexModeKey(chosen)
    val highlighted = modeKey == "plan" || modeKey == "managed"
    val label = when {
        modeKey == "plan" -> "计划"
        modeKey == "managed" && caps.canManaged -> "后台"
        else -> ""
    }
    val hasGoalDot = caps.canGoalManager && caps.mobileActions.goal?.status in setOf("active", "paused")
    val tint = (if (highlighted) p.onSelected else p.muted).copy(alpha = if (enabled) 1f else 0.45f)
    val desc = when {
        caps.compacting -> "模式与操作：正在压缩上下文"
        modeKey == "plan" -> "模式与操作：计划模式"
        modeKey == "persistent" -> "模式与操作：持续模式"
        modeKey == "managed" && caps.canManaged -> "模式与操作：下条后台执行"
        else -> "模式与操作"
    }
    Row(
        modifier
            .minimumInteractiveComponentSize()
            .heightIn(min = 32.dp)
            .clip(CircleShape)
            .background(if (highlighted) p.selected else Color.Transparent)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = desc
                if (highlighted) stateDescription = label
            }
            .padding(horizontal = if (label.isNotEmpty()) 10.dp else 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (caps.compacting) {
            CircularProgressIndicator(Modifier.size(15.dp), color = p.accent, trackColor = p.line, strokeWidth = 2.dp)
        } else {
            Icon(TeleplyIcons.Settings, contentDescription = null, tint = tint, modifier = Modifier.size(16.dp))
        }
        if (label.isNotEmpty()) {
            Text(
                label,
                style = MaterialTheme.typography.labelMedium.copy(fontSize = if (narrow) 11.sp else 12.sp),
                color = tint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        } else if (hasGoalDot) {
            Box(Modifier.size(6.dp).clip(CircleShape).background(p.accent))
        }
    }
}

/**
 * Slim strip inside the composer card shown only when a non-default Codex state is active:
 * compacting progress, cancelable next-message Plan / Managed tags, read-only managed turn badge,
 * or non-persistent Goal summary pill. Takes zero height when idle in normal mode.
 */
@Composable
private fun CodexActiveStrip(
    chat: ComposerState,
    raw: JSONObject,
    saved: JSONObject,
    caps: CodexMobileCaps,
    vm: ReaderViewModel,
    onOpenModePanel: () -> Unit,
) {
    val p = LocalTeleply.current
    val current = raw.optJSONObject("settings") ?: JSONObject()
    val chosen = saved.optJSONObject("settings") ?: current
    val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
    val planSelected = chosen.string("mode") == "plan"
    val managedSelected = chosen.optBoolean("managed", false) && caps.canManaged && !planSelected
    val turnManaged = chat.control.running && caps.turnManaged && !caps.compacting
    val goal = if (caps.canGoalManager) caps.mobileActions.goal else null
    if (!caps.compacting && !planSelected && !managedSelected && !turnManaged && goal == null) return
    Row(
        Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(start = 8.dp, end = 8.dp, top = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (caps.compacting) {
            val now by produceState(initialValue = System.currentTimeMillis(), caps.compactStarted) {
                while (true) { value = System.currentTimeMillis(); delay(1_000) }
            }
            val elapsed = if (caps.compactStarted > 0L) sendingSeconds(caps.compactStarted * 1000L, now) else 0L
            val text = if (elapsed >= 2L) "正在压缩上下文… ${elapsed} 秒" else "正在压缩上下文…"
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(p.selected)
                    .padding(horizontal = 10.dp, vertical = 5.dp)
                    .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                CircularProgressIndicator(Modifier.size(12.dp), color = p.onSelected, trackColor = Color.Transparent, strokeWidth = 1.8.dp)
                Text(text, style = MaterialTheme.typography.labelMedium, color = p.onSelected, maxLines = 1)
            }
        }
        if (planSelected) {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(p.selected)
                    .clickable(role = Role.Button) {
                        vm.workspace.selectSettings(codexCancelPlan(chosen, current), current, note = "已取消计划模式")
                    }
                    .semantics(mergeDescendants = true) { contentDescription = "下条消息：计划模式，点此取消" }
                    .padding(start = 10.dp, end = 8.dp, top = 5.dp, bottom = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text("计划模式", style = MaterialTheme.typography.labelMedium, color = p.onSelected, maxLines = 1)
                Icon(TeleplyIcons.Close, contentDescription = null, tint = p.onSelected, modifier = Modifier.size(13.dp))
            }
        }
        if (managedSelected) {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(p.selected)
                    .clickable(role = Role.Button) {
                        vm.workspace.selectSettings(codexSelectManaged(chosen, current, models, false), current, note = "已取消下条后台执行")
                    }
                    .semantics(mergeDescendants = true) { contentDescription = "下条消息：后台执行，点此取消" }
                    .padding(start = 10.dp, end = 8.dp, top = 5.dp, bottom = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text("下条后台执行", style = MaterialTheme.typography.labelMedium, color = p.onSelected, maxLines = 1)
                Icon(TeleplyIcons.Close, contentDescription = null, tint = p.onSelected, modifier = Modifier.size(13.dp))
            }
        }
        if (turnManaged) {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(p.panel)
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("本轮后台执行中", style = MaterialTheme.typography.labelMedium, color = p.muted, maxLines = 1)
            }
        }
        if (goal != null) {
            val statusText = goalStatusLabel(goal.status)
            val summary = if (goal.objective.isNotBlank()) "目标·$statusText：${goal.objective}" else "目标·$statusText"
            Row(
                Modifier
                    .widthIn(max = 240.dp)
                    .clip(CircleShape)
                    .background(p.panel)
                    .clickable(role = Role.Button, onClick = onOpenModePanel)
                    .semantics(mergeDescendants = true) { contentDescription = "$summary，打开管理面板" }
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(summary, style = MaterialTheme.typography.labelMedium, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun SuggestionNote(text: String) {
    Text(text, Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
        style = MaterialTheme.typography.bodySmall, color = LocalTeleply.current.muted)
}

@Composable
private fun SkillTray(
    vm: ReaderViewModel, owner: ChatKey, query: String, folder: String,
    onDismiss: () -> Unit, onPick: (JSONObject) -> Unit,
) {
    val p = LocalTeleply.current
    var rows by remember { mutableStateOf<List<JSONObject>?>(null) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(owner, query, folder) {
        if (!vm.state.value.ownsComposer(owner)) return@LaunchedEffect
        try {
            rows = skillSuggestions(owner, query, folder) { route, params -> vm.deviceCall(route, params) }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    SuggestionTray("技能", onDismiss) {
        when {
            failed -> SuggestionNote("读不到技能列表，请稍后再试")
            rows == null -> SuggestionNote("正在读取…")
            rows.isNullOrEmpty() -> SuggestionNote("没有找到匹配的技能")
        }
        rows.orEmpty().forEach { row ->
            Column(Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable(role = Role.Button) { onPick(row) }
                .padding(horizontal = 14.dp, vertical = 8.dp)) {
                Text("$" + row.string("name"), style = MaterialTheme.typography.labelLarge, color = p.text,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                val detail = row.string("description").ifBlank { row.string("title") }
                if (detail.isNotBlank() && detail != row.string("name")) {
                    Text(detail, style = MaterialTheme.typography.bodySmall, color = p.muted,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
private fun SuggestionTray(title: String, onDismiss: () -> Unit, content: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val shape = TeleplyShape.Tray
    Column(
        Modifier
            .fillMaxWidth()
            .padding(bottom = 8.dp)
            .softShadow(shape, p, TeleplyShadow.ComposerNear, TeleplyShadow.composerFar(0f))
            .clip(shape)
            .background(p.card)
            .heightIn(max = 220.dp)
            .verticalScroll(rememberScrollState())
            .padding(vertical = 4.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(start = 14.dp, end = 6.dp, top = 2.dp, bottom = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(title, style = MaterialTheme.typography.labelMedium, color = p.muted, modifier = Modifier.weight(1f))
            TeleplyIconButton(TeleplyIcons.Close, "关闭${title}菜单", onDismiss, style = IconButtonStyle.Plain, tint = p.muted)
        }
        content()
    }
}

/**
 * Compact command suggestion tray shown above the composer card when typing `/` or opened from `＋`.
 */
@Composable
private fun SlashCommandTray(
    items: List<ComposerCommand>,
    onPick: (ComposerCommand) -> Unit,
    onDismiss: () -> Unit,
) {
    val p = LocalTeleply.current
    SuggestionTray("命令", onDismiss) {
        items.forEach { cmd ->
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .clickable(role = Role.Button) { onPick(cmd) }
                    .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    cmd.text,
                    style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace),
                    color = p.accent,
                    maxLines = 1,
                )
                Column(Modifier.weight(1f)) {
                    Text(cmd.title, style = MaterialTheme.typography.labelLarge, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (cmd.detail.isNotBlank()) {
                        Text(cmd.detail, style = MaterialTheme.typography.bodySmall, color = p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

/**
 * Native popup panel opened from Codex's composer gear/mode button:
 * - Execution modes for the next message (普通执行 / 计划模式 / 持续模式 ∞ / 可选后台执行)
 * - Goal management (only on models without Persistent, gated strictly on computer-reported state)
 * - Context compaction (reuses the context ring visual and requires confirmation)
 */
@Composable
private fun MenuScope.CodexModePanel(
    vm: ReaderViewModel,
    reader: ReaderState,
    onConfirmCompact: () -> Unit,
    onOpenGoal: () -> Unit,
) {
    val p = LocalTeleply.current
    val chat by vm.composer.state.collectAsStateWithLifecycle()
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val raw = remember(chat.control.raw) { json(chat.control.raw) }
    val saved = remember(ws.saved) { json(ws.saved) }
    val live = reader.catalog.capsAt(reader.app, raw)
    val caps = resolveCodexMobileCaps(raw, saved, ws.commands, live, hasCapsNow(raw))
    val current = raw.optJSONObject("settings") ?: JSONObject()
    val chosen = saved.optJSONObject("settings") ?: current
    val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
    val modeKey = codexModeKey(chosen)
    val settingsEnabled = !ws.busy
    val targetKey = chat.key
    val idleForCommand = chat.control.available && !chat.control.running && !caps.compacting && !chat.submitting
    val unconfirmedCompact = chat.submissions.any { it.action == "command" && it.text.trim() == "/compact" && it.label in listOf("提交中", "送达状态待确认") }

    if (caps.canPlan || caps.persistentSupported || caps.canManaged) {
        MenuCaption("下一条消息模式")
        MenuRow(
            "普通执行",
            { vm.workspace.selectSettings(codexSelectDefaultMode(chosen, current, models), current, note = "下条消息将使用普通执行") },
            detail = "按当前模型与推理强度执行",
            trailing = check(modeKey == "default"),
            enabled = settingsEnabled,
        )
        if (caps.canPlan) {
            MenuRow(
                "计划模式",
                {
                    if (modeKey == "plan") vm.workspace.selectSettings(codexCancelPlan(chosen, current), current, note = "已取消计划模式")
                    else vm.workspace.selectSettings(codexSelectPlan(chosen, current, models), current, note = "已选计划模式，下条消息先出计划")
                },
                detail = if (modeKey == "plan") "已选中，再点一次取消" else "先出计划，你确认后再执行",
                trailing = check(modeKey == "plan"),
                enabled = settingsEnabled,
            )
        }
        if (caps.persistentSupported) {
            MenuRow(
                "持续模式 ∞",
                {
                    if (modeKey == "persistent") vm.workspace.selectSettings(codexSelectDefaultMode(chosen, current, models), current, note = "已退出持续模式")
                    else vm.workspace.selectSettings(codexSelectPersistent(chosen, current), current, note = "已选持续模式（∞），适合长任务")
                },
                detail = "Persistent · 与其他推理强度互斥，可能增加用量",
                trailing = check(modeKey == "persistent"),
                enabled = settingsEnabled,
            )
        }
        if (caps.canManaged) {
            MenuRow(
                "后台执行",
                {
                    val enable = modeKey != "managed"
                    vm.workspace.selectSettings(
                        codexSelectManaged(chosen, current, models, enable),
                        current,
                        note = if (enable) "下条消息将由遥应在后台执行" else "已取消下条后台执行",
                    )
                },
                detail = "可选：由遥应在后台运行下条消息，默认不强制",
                trailing = check(modeKey == "managed"),
                enabled = settingsEnabled,
            )
        }
        if (chat.control.running && caps.turnManaged) {
            MenuHint("当前这一轮正在后台托管运行。")
        }
    }

    if (caps.canGoalManager) {
        if (caps.canPlan || caps.persistentSupported || caps.canManaged) MenuDivider()
        MenuCaption("长任务目标")
        val goal = caps.mobileActions.goal
        val goalSummary = when {
            caps.mobileActions.goalKnown && goal != null ->
                if (goal.objective.isNotBlank()) "${goalStatusLabel(goal.status)}：${goal.objective}" else "当前目标：${goalStatusLabel(goal.status)}"
            caps.mobileActions.goalKnown -> "当前没有目标"
            else -> "目标状态未知，可点下方查看"
        }
        MenuHint(goalSummary)
        MenuRow(
            "设定目标",
            onOpenGoal,
            detail = "发送 /goal 设定并启动长任务目标",
            enabled = idleForCommand,
        )
        MenuRow(
            "查看目标",
            { vm.composer.runCodexCommand("/goal status", expectedKey = targetKey, clearMatchingDraft = false) },
            detail = "向电脑查询当前目标状态",
            enabled = idleForCommand && caps.canGoalStatus,
        )
        if (caps.mobileActions.goalKnown && goal != null) {
            if (caps.canGoalPause) {
                MenuRow(
                    "暂停目标",
                    { vm.composer.runCodexCommand("/goal pause", expectedKey = targetKey, clearMatchingDraft = false) },
                    enabled = idleForCommand,
                )
            }
            if (caps.canGoalResume) {
                MenuRow(
                    "恢复目标",
                    { vm.composer.runCodexCommand("/goal resume", expectedKey = targetKey, clearMatchingDraft = false) },
                    enabled = idleForCommand,
                )
            }
            if (caps.canGoalClear) {
                MenuRow(
                    "清除目标",
                    { vm.composer.runCodexCommand("/goal clear", expectedKey = targetKey, clearMatchingDraft = false) },
                    danger = true,
                    enabled = idleForCommand,
                )
            }
        }
        if (chat.control.running || caps.compacting) {
            MenuHint("等当前轮次结束后可管理目标。")
        }
    }

    if (caps.canCompact) {
        if (caps.canPlan || caps.persistentSupported || caps.canManaged || caps.canGoalManager) MenuDivider()
        MenuCaption("上下文")
        val runtime = runtimeOf(reader, raw)
        val feedback = compactFeedback(raw, runtime, unconfirmedCompact)
        val compactEnabled = idleForCommand && !unconfirmedCompact
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 52.dp)
                .clickable(enabled = compactEnabled, role = Role.Button) {
                    dismiss()
                    onConfirmCompact()
                }
                .padding(horizontal = 18.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            CompactContextRing(feedback.percent, feedback.status == CompactStatus.Compacting)
            Column(Modifier.weight(1f)) {
                Text(
                    if (feedback.status == CompactStatus.Compacting) "正在压缩上下文…" else "压缩上下文",
                    style = MaterialTheme.typography.labelLarge,
                    color = p.text.copy(alpha = if (compactEnabled) 1f else 0.45f),
                )
                val detailColor = when (feedback.status) {
                    CompactStatus.Compacting, CompactStatus.Succeeded -> p.accent
                    CompactStatus.Unconfirmed -> p.amber
                    CompactStatus.Failed -> p.error
                    CompactStatus.Idle -> p.muted
                }
                Text(
                    when {
                        chat.control.running && !caps.compacting -> "等当前轮次结束后可压缩"
                        else -> feedback.detail
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = detailColor,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/** Confirmation dialog before triggering `/compact`; bound to the active conversation to avoid cross-chat triggers. */
@Composable
internal fun CompactConfirmDialog(percent: Int?, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val usage = if (percent != null) "（当前上下文已用约 $percent%）" else ""
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("压缩当前对话上下文？") },
        text = { Text("把较早的对话整理成摘要，腾出上下文空间$usage。输入框里的草稿、图片和引用都会保留。") },
        confirmButton = { TextButton(onClick = onConfirm) { Text("开始压缩") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/** Compact native dialog to set and start a Codex `/goal <objective>` on models without Persistent. */
@Composable
private fun CodexGoalDialog(initial: String, onConfirm: (String) -> Unit, onDismiss: () -> Unit) {
    var text by remember { mutableStateOf(initial) }
    val valid = text.isNotBlank() && text.trim().lowercase() !in setOf("clear","status","pause","resume")
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("设定长任务目标") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("会通过 /goal 启动目标任务，不影响输入框里现有的草稿和附件。", style = MaterialTheme.typography.bodySmall, color = LocalTeleply.current.muted)
                TeleplyTextField(
                    value = text,
                    onValueChange = { text = it },
                    label = "目标内容",
                    placeholder = "例如：补齐测试并确认全部通过",
                    singleLine = false,
                    minLines = 2,
                    maxLines = 5,
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { if (valid) onConfirm(text.trim()) }, enabled = valid) {
                Text(if (initial.isEmpty()) "启动目标" else "更新目标")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}
