package com.pocketagentdesk.teleply

import android.content.Context
import android.content.Intent
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

/** Reading widths (web #cvMsgs): text never wider than 820dp on wide windows. */
private val ReadingWidth = 820.dp

/**
 * Messages scroll under the title bar and composer. Simple live cards dock at the bottom.
 * Long forms and older computers keep their timeline interactions.
 */
/** [home]: what the window beside the conversation shows of the others; null on an older computer, which keeps the pencil up here. */
@Composable
internal fun ChatScreen(s: ReaderState, vm: ReaderViewModel, onBack: (() -> Unit)?, directory: () -> Unit = {}, home: HomeState? = null) {
    HomeColours { ReadingPage(s, vm, onBack, directory, home) }
}

@Composable
private fun ReadingPage(s: ReaderState, vm: ReaderViewModel, onBack: (() -> Unit)?, directory: () -> Unit, home: HomeState?) {
    val p = LocalTeleply.current
    val density = LocalDensity.current
    val chatState = vm.composer.state.collectAsStateWithLifecycle()
    val chat by chatState
    val workspaceState = vm.workspace.state.collectAsStateWithLifecycle()
    val workspace by workspaceState
    val key = Triple(s.app, s.device?.id, s.chat?.id)
    var reading by remember(key) { mutableStateOf(ReadingFollow()) }
    // 11-16: the reader touched the page, so its stopping point decides whether following starts again.
    var touched by remember(key) { mutableStateOf(false) }
    var restored by remember(key) { mutableStateOf(false) }
    // 加载更早消息 pressed: the message then at the top, to keep in place once the older ones are in.
    var hold by remember(key) { mutableStateOf<OlderHold?>(null) }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var barHeight by remember { mutableStateOf(0.dp) }
    var inputHeight by remember { mutableStateOf(0.dp) }
    val canSideChat by rememberUpdatedState(canOpenSideChat(s))
    val sheets = remember(s.scope, key) {
        val owner = vm.openKey(s)
        ChatSheets(canSideChat = { canSideChat }, onSideChat = { quote ->
            if (owner == vm.openKey(vm.state.value)) vm.openSideChat(quote)
        }).apply { whole = vm::whole }
    }
    val currentMessages by rememberUpdatedState(s.messages)
    val raw = remember(chat.control.raw) { runCatching { JSONObject(chat.control.raw) }.getOrDefault(JSONObject()) }
    val saved = remember(workspace.saved) { runCatching { JSONObject(workspace.saved) }.getOrDefault(JSONObject()) }
    // 遥应二代: the computer's own record of this conversation; null on an older computer, and all goes the way it did.
    val openKey = if (s.device != null && s.chat != null && !isNewPage(s.chat)) ChatKey(s.scope, s.device.id, s.chat.id, s.app) else null
    val rec = deskRecordOf(vm, openKey)
    val results = remember(openKey, rec, s.newer) {
        if (s.newer || openKey == null || rec == null) emptyList()
        else rec.targets(DeskItem(rec.key, rec.app, rec.title, rec.matter), openKey.scope, openKey.device)
    }
    val resultAnswer = remember(s.messages, results) {
        if (results.isEmpty()) -1 else s.messages.indexOfLast { it.role == "assistant" || it.role == "user" }
    }
    LaunchedEffect(results) {
        if (restored && results.isNotEmpty() && reading.following && !list.isScrollInProgress) scrollToEnd(list)
    }
    val folds = remember(openKey) { vm.foldsOf(openKey) }
    val cards = remember(raw, s.app, s.catalog, rec?.cards) { rec?.cards?.map { PendingCard(it.kind, DeskWords.question(it), it.progress, rec.cards.size) } ?: pendingCards(s.app, raw, s.catalog) }
    // What was sent and the record does not show yet; it stays here until the record has it (Outbox.kt).
    var beat by remember(key) { mutableIntStateOf(0) }
    val outbox = remember(chat.submissions, s.messages, s.busy, s.older, rec?.queue, chat.control.queued, beat) {
        val sends = if (s.busy && s.messages.isEmpty()) chat.submissions.filter { it.label == "提交中" } else chat.submissions
        besideQueue(outboxSends(sends, s.messages, System.currentTimeMillis(), s.older), rec, chat.control.queued)
    }
    LaunchedEffect(key, outbox.isEmpty()) { if (outbox.isNotEmpty()) while (true) { delay(20_000); beat++ } }
    val currentOutbox by rememberUpdatedState(outbox)
    // Pictures sent with messages, as the computer kept them (state `images`; web message-projection.js decorate).
    val pictures = remember(s.messages, raw) { sentPictures(s.messages, raw.rows("images") { it }) }
    // A new conversation's page before it exists, and its first message after, until the record shows it (0.8).
    val newPage = isNewPage(s.chat)
    val jobs by vm.jobs.jobs.collectAsStateWithLifecycle()
    val job = if (newPage) jobs.find { it.preview == s.chat?.id } else null
    val handoff = s.handoff?.takeIf { h -> h.id == s.chat?.id && h.app == s.app && s.messages.none { it.role == "user" } }
    // The rows above the messages: the history tools, and on a new conversation's page its first message.
    val lead = 1 + (if (newPage) 1 else 0) + (if (handoff != null) 1 else 0)
    val currentKey by rememberUpdatedState(openKey)
    val currentLead by rememberUpdatedState(lead)
    val currentRevision by rememberUpdatedState(s.scrollRevision)

    // Reading position (B09, 11-16): following changes only with the reader's own actions, never with content height.
    // The drag says so at once; waiting for a re-composition missed the first frames of a quick flick. With [key]: beside the
    // list of a wide window the page stays when another conversation is opened, and [reading] is that one's from then on.
    LaunchedEffect(list, key) {
        list.interactionSource.interactions.collect { interaction ->
            if (interaction is DragInteraction.Start) { touched = true; reading = reading.dragged() }
        }
    }
    // The finger lifted (or the fling stopped): at the bottom it follows again and finishes the scroll there.
    LaunchedEffect(list, key) {
        snapshotFlow { list.isScrollInProgress }.collect { scrolling ->
            if (!scrolling && touched) {
                touched = false
                val next = reading.stoppedAt(distanceFromEnd(list), with(density) { 48.dp.roundToPx() })
                reading = next
                if (next.following) scrollToEnd(list)
            }
        }
    }
    // 11-16: things that grow below with no new message still leave a following reader at the bottom: the bubble
    // of a send being written, and a waiting card appearing. (Content height itself changes nothing; a page moved
    // by a search, 加载更早消息 or the list's own scroll is not followed.)
    var atEnd by remember(key) { mutableStateOf(true) }
    LaunchedEffect(list, key) { snapshotFlow { !list.canScrollForward }.collect { atEnd = it } }
    // The same, but unmoved when only the room for the page changes: a larger input area or the keyboard covers the end, and
    // the reader has gone nowhere. A mouse wheel or a screen reader does move him, and that is no drag.
    var stands by remember(key) { mutableStateOf(true) }
    LaunchedEffect(list, key) {
        var room = 0 to 0
        snapshotFlow { list.layoutInfo.let { it.viewportEndOffset to it.afterContentPadding } to !list.canScrollForward }.collect { (now, end) ->
            if (end || now == room) stands = end
            room = now
        }
    }
    LaunchedEffect(outbox.size) {
        if (restored && reading.following && outbox.isNotEmpty() && !list.isScrollInProgress) scrollToEnd(list)
    }
    LaunchedEffect(cards.size, cards.firstOrNull()?.summary) {
        if (restored && reading.following && cards.isNotEmpty() && !list.isScrollInProgress) scrollToEnd(list)
    }
    LaunchedEffect(chat.revision) {
        if (restored && chat.revision > 0 && s.messages.isNotEmpty()) {
            // Never while a finger or a fling is on the page; the pill says there is more below.
            reading = reading.arrived(newer = s.newer, scrolling = list.isScrollInProgress)
            if (reading.following && !s.newer && !list.isScrollInProgress) scrollToEnd(list)
        }
    }
    // 11-16: a send follows the bottom again, once the bubble of that send is on the page.
    LaunchedEffect(chat.sent) {
        if (chat.sent == 0) return@LaunchedEffect
        reading = reading.sent()
        var waited = 0
        while (waited < 1500 && currentOutbox.isEmpty()) { delay(50); waited += 50 }
        scrollToEnd(list)
    }
    // Where the page opens (user 10-27): every opening at the latest messages, at the bottom; a search hit where it is.
    // The same read drawn anew (the phone turned, the window resized, back from 设置) goes back where it stood.
    LaunchedEffect(s.app, s.device?.id, s.chat?.id, s.scrollRevision) {
        hold = null
        if (s.messages.isNotEmpty()) {
            val kept = openKey?.let { vm.placeFor(it, s.scrollRevision) }
            val target = if (kept != null) kept.message else s.anchor?.message
            val index = target?.let { id -> s.messages.indexOfFirst { it.id == id }.takeIf { it >= 0 } }?.plus(lead) ?: kept?.item
            // A real redraw (turned, resized, back from 设置) goes back where it stood, following or not (11-16);
            // a search hit, or opening a conversation already past its newest, does not follow.
            reading = reading.opened(if (kept != null) kept.follow else index == null && !s.newer)
            if (reading.following) scrollToEnd(list) else if (index != null) list.scrollToItem(index, kept?.offset ?: 0)
            touched = false
            restored = true
        }
    }
    // 加载更早消息 keeps the reader's place (web scroll-anchor.js): the message at the top stays where it was and the
    // older ones come in above it. The list alone keeps its first row in place, the button's, and the page jumped back.
    LaunchedEffect(s.messages.firstOrNull()?.id) {
        val held = hold ?: return@LaunchedEffect
        if (held.first == s.messages.firstOrNull()?.id) return@LaunchedEffect
        hold = null
        val index = s.messages.indexOfFirst { it.id == held.message }
        // Not when the page was moved meanwhile, nor when the list kept a message in place by itself.
        if (index < 0 || list.firstVisibleItemIndex != held.item || list.firstVisibleItemScrollOffset != held.scroll) return@LaunchedEffect
        list.scrollToItem(index + lead, 0)
        list.scrollBy(-held.offset.toFloat())
    }
    // The input area grows (queue, prompt bar, multi-line draft) or the keyboard opens: stay at the bottom if there. The bar
    // of a question comes because its card has left the screen: it must not pull the page back to where the reader left.
    LaunchedEffect(inputHeight) { if (restored && reading.following && stands && !s.newer) scrollToEnd(list) }
    // Taken down with the conversation still open: where the page stood, in memory for this read only (not on the phone).
    DisposableEffect(openKey) {
        val opened = openKey
        onDispose {
            val messages = currentMessages
            if (opened != null && currentKey == opened && restored && messages.isNotEmpty()) {
                val item = list.firstVisibleItemIndex
                val shown = messages.getOrNull(item - currentLead)?.id
                // Following only when it really is at the bottom now (the list says so, or the last message is the
                // first one on screen); a page moved elsewhere keeps its place (11-16).
                vm.keepPlace(ReadingPlace(opened, currentRevision, item, shown, list.firstVisibleItemScrollOffset,
                    reading.following && (atEnd || shown == messages.lastOrNull()?.id)))
            }
        }
    }
    val loadOlder: () -> Unit = {
        // 11-16: loading earlier messages is reading above, so it stops following.
        reading = reading.dragged()
        touched = false
        val top = list.layoutInfo.visibleItemsInfo.firstOrNull { item -> (item.key as? String)?.startsWith("msg:") == true && item.offset + item.size > 0 }
        hold = top?.let { OlderHold(s.messages.firstOrNull()?.id, (it.key as String).removePrefix("msg:"), it.offset, list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset) }
        vm.older()
    }
    // What each timeline row needs, worked out once per change here, so that a row is drawn again only when what it
    // shows changed: a state poll or a streamed message no longer redraws every row on screen (10-27, a long DeepSeek
    // conversation on the iPhone). The few rows that act on the state (next step, task, Codex plan) read it themselves.
    val rows = remember(folds, s.messages) { folds.rows(s.messages) }
    // Its finished plan is one of the computer's own cards since 遥应二代.
    val plan = remember(raw, s.app, s.catalog, rec == null) { if (rec == null && s.catalog.cardLayout(s.app) == "codex.v1") codexPlan(raw) else null }
    // One progress card per turn: while it runs, that is the one above the input.
    val shownAbove = remember(s.messages, rec?.works, rec?.plan == null) { if (rec?.works == true && rec.plan != null) planOfTurn(s.messages) else null }
    // An older computer's running turn has its card in the conversation; only there a step is said to be under way.
    val planNow = remember(s.messages, rec == null && chat.control.running) { if (rec == null && chat.control.running) planOfTurn(s.messages) else null }
    val planRow = remember(plan, s.messages) { plan?.let { found -> s.messages.firstOrNull { codexPlanIs(found, it) }?.id } }
    val rawState = rememberUpdatedState(raw)
    val live = remember(chatState, workspaceState, rawState) { TimelineLive(chatState, workspaceState, rawState) }
    var dropping by remember { mutableStateOf(false) }
    val drop = attachDropModifier(vm, openKey) { dropping = it }
    val running = rec?.works ?: chat.control.running
    val asking = cards.isNotEmpty()
    val progress = remember(s.messages, s.newer, running, asking, rec, rows) {
        publicProgress(s.messages, rec, running && !asking && !s.newer)
    }
    // Activity is opt-in. Scrolling through older answers must not open the running log.
    val halves = remember(key) { HashMap<String, DeskHalf>() }
    var standing by remember(key) { mutableStateOf("") }
    fun answerCard(record: DeskRecord, card: DeskCard, say: DeskSay) {
        vm.onDesk {
            val now = vm.state.value
            if (openKey == null || vm.openKey(now) != openKey || s.visit != now.visit || now.expired ||
                state.value.recordOf(openKey)?.key != record.key) DeskOutcome(false)
            else answer(record.key, card.qid, say)
        }
    }
    val voice = rememberPcVoice(vm)
    val pinned = rec?.takeIf { !voice.active && (it.supportsTurnStop || it.cards.any { c -> c.hand != null }) && !it.stopping && !it.unverified && !it.stopUnconfirmed }
        ?.cards?.let { all -> all.find { it.qid == standing } ?: all.firstOrNull() }
        ?.takeIf { it.kind in setOf("approval", "question") && it.answerable && it.questions.singleOrNull()?.let { q ->
            !q.multi && !q.freeText && !q.secret && q.options.isNotEmpty()
        } == true }
    val editable = s.catalog.capsAt(s.app, raw).sendModes.isNotEmpty()
    val deskFeed = vm.desk.state.collectAsStateWithLifecycle()
    val threadLayout by remember(deskFeed) {
        derivedStateOf { deskFeed.value.book.order.firstOrNull()?.startsWith("thread:") == true }
    }
    ReadingFrame(s, vm, rec, sheets, editable, home = home, actions = {
        ChatHeaderActions(s, vm, chat, raw, sheets, showMenu = threadLayout || rec != null, showContext = true, window = true)
    }) {
    GlassScreen(
        Modifier.fillMaxSize().background(p.page).then(drop),
        topEdge = barHeight + 12.dp,
        bottomEdge = inputHeight + 12.dp,
        content = {
            LazyColumn(
                Modifier.fillMaxSize().testTag("messages"),
                state = list,
                contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = barHeight + 4.dp, bottom = inputHeight + 16.dp),
            ) {
                item(key = "history-tools") {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (s.older) PillButton("加载更早消息", loadOlder, enabled = !s.busy, style = PillStyle.Text)
                        if (s.newer) InfoNote("下方还有更新的消息。", Modifier.padding(vertical = 8.dp))
                        if (!s.busy && s.messages.isEmpty() && !newPage && handoff == null) Text("暂无消息", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(24.dp))
                    }
                }
                // A new conversation (0.8, web): its first message with where it stands, until the record has it.
                if (newPage) item(key = "new-first") {
                    Reading {
                        if (job == null) InfoNote("请回到对话列表查看结果。", Modifier.padding(vertical = 16.dp))
                        else Column {
                            NewFirstMessage(job.text, if (job.problem) "" else newJobInline(job))
                            NewTroubleCard(job, s, vm)
                        }
                    }
                }
                if (handoff != null) item(key = "handoff") { Reading { NewFirstMessage(handoff.text, "") } }
                itemsIndexed(s.messages, key = { _, m -> "msg:${m.id}" }, contentType = { _, m -> m.role + m.kind + m.phase }) { index, message ->
                    // Taken out here, so the row below is the same as before when none of these changed.
                    val row = rows.getOrElse(index) { TimelineRow() }
                    val busy = s.busy
                    val working = running && (row.lastGroup || message.id == planNow)
                    val waiting = asking && row.lastGroup
                    // 11-16: what waits is Codex's approval, not a question.
                    val approving = waiting && cards.firstOrNull()?.kind == "approval"
                    val itsPlan = plan?.takeIf { message.id == planRow }
                    val sent = pictures[message.id].orEmpty()
                    val made = if (index == resultAnswer) rec?.made.orEmpty() else emptyList()
                    if (message.id != shownAbove) Reading { TimelineItem(message, row, busy, working, waiting, approving, itsPlan, sent, vm, folds, sheets, live, made) }
                }
                itemsIndexed(results, key = { _, target -> "made:${target.item.key}:${target.file.n}" }) { _, target ->
                    Reading { GoldFileCard(target, vm, workspace.resolvingFile == target.file.path) }
                }
                item(key = "interactions") {
                    Reading {
                        Column(Modifier.fillMaxWidth().padding(top = if (cards.isEmpty()) 0.dp else 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            progress.visible(rows, folds)?.let { index ->
                                val note = s.messages[index]
                                Text(note.text, style = MaterialTheme.typography.bodyLarge, color = p.text,
                                    modifier = Modifier.fillMaxWidth().padding(top = 10.dp).testTag("process-progress"))
                                if (note.truncated) PillButton(expandLabel(note), { vm.expand(note) }, enabled = !s.busy,
                                    style = PillStyle.Text, minHeight = 48.dp)
                            }
                            if (rec == null) InlineCards(s.app, s.catalog, raw, saved, vm, workspace)
                            else {
                                if (s.catalog.cardLayout(s.app) == "codex.v1") CodexCards(remember(raw) { answeredOnly(raw) }, saved, vm, workspace)
                                // The one on the screen stays while it stands, whatever else is asked meanwhile.
                                val card = rec.cards.firstOrNull { it.qid == standing } ?: rec.cards.firstOrNull()
                                SideEffect { standing = card?.qid.orEmpty() }
                                if (card != null && pinned == null) key(card.qid) {
                                    val told = remember(card.id, s.messages) { card.kind == "plan_choice" && saidAlready(card.detail, s.messages) }
                                    DeskCardView(if (told) card.copy(detail = "") else card, rec.cards.size - 1, s.catalog.name(s.app), halves.getOrPut(card.qid) { DeskHalf(card) },
                                        { say -> answerCard(rec, card, say) }, vm.workspace::openOnComputer)
                                }
                            }
                        }
                    }
                }
                if (s.newer) item(key = "latest") {
                    Box(Modifier.fillMaxWidth().padding(top = 16.dp), contentAlignment = Alignment.Center) { PillButton("回到最新", { reading = reading.opened(true); vm.latest() }, enabled = !s.busy) }
                }
                if (outbox.isNotEmpty()) item(key = "outbox") {
                    Reading { Column(Modifier.fillMaxWidth().padding(top = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) { outbox.forEach { key(it.request) { SentBubble(it, chat, vm, s.catalog.info(it.app).displayName()) } } } }
                }
            }
        },
        overlay = {
            Column(Modifier.fillMaxWidth().onSizeChanged { barHeight = with(density) { it.height.toDp() } }) {
                ChatTopBar(s, vm, chat, raw, onBack, directory, home, sheets, rec, threadLayout)
                s.chat?.takeIf { it.parent.isNotBlank() && branchLabel(it.kind).isNotEmpty() }?.let { branch ->
                    CardRow("${branchLabel(branch.kind)} · 来自「${branch.parentTitle.ifBlank { branch.parent }}」›", {
                        vm.open(Chat(branch.parent, branch.parentTitle, app = branch.parentApp.ifBlank { s.app }))
                    })
                }
                NoticeToast(s.notice, { vm.notice(null) })
                ProgressLine(s.busy)
                if (s.fixture) NoteBar("示例模式，未连接电脑", NoteTone.Info)
                FailureNote(s, vm)
                if (rec != null && deskDown(vm)) NoteBar("和电脑断开了，正在重新连", NoteTone.Connection)
                else if (chat.connection.contains("中断") || chat.connection.contains("失效")) NoteBar(chat.connection, NoteTone.Connection)
            }
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .onSizeChanged { inputHeight = with(density) { it.height.toDp() } },
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (reading.unseen && !reading.following) {
                    GlassPill("有新消息", { reading = reading.opened(true); if (s.newer) vm.latest() else scope.launch { scrollToEnd(list) } }, Modifier.padding(bottom = 8.dp), leading = TeleplyIcons.Down, description = "有新消息，回到底部")
                }
                // More than half of the card is above the input, or a tall one fills the page.
                val askSeen by remember(list) { derivedStateOf {
                    val info = list.layoutInfo; val end = info.viewportEndOffset - info.afterContentPadding
                    info.visibleItemsInfo.any { it.key == "interactions" && it.offset + it.size / 2 < end && it.offset + it.size > info.viewportStartOffset }
                } }
                if (rec != null && pinned != null) {
                    val limit = (androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp * 0.54f).dp
                    Column(Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.navigationBars).imePadding()
                        .padding(horizontal = 8.dp, vertical = 8.dp).heightIn(max = limit).verticalScroll(rememberScrollState())) {
                        DeskAbove(rec, s, vm, chat, raw, seen = true, onAsk = {})
                        DeskCardView(pinned, rec.cards.size - 1, s.catalog.name(s.app), halves.getOrPut(pinned.qid) { DeskHalf(pinned) },
                            { say -> answerCard(rec, pinned, say) }, vm.workspace::openOnComputer)
                    }
                } else if (job?.state != "failed") InputArea(s, vm, chat, workspace, raw, cards, rec, askSeen, voice, hideStep = progress.replacesStep) {
                    scope.launch { list.animateScrollToItem(s.messages.size + lead + results.size) }
                }
            }
            if (dropping) AttachDropHint()
        },
    )
    }
    ChatSheetsHost(s, vm, chat, raw, sheets)
}

/**
 * 加载更早消息 pressed: the first message on screen then ([message], [offset] px below the top of the reading area), the
 * page's first message ([first], to see the older ones came in) and where the list itself stood ([item], [scroll]).
 */
private class OlderHold(val first: String?, val message: String, val offset: Int, val item: Int, val scroll: Int)

/**
 * 11-16: whether the page follows new output ([following]) and whether it has more below ([unseen]). It changes only
 * with what the reader does — a drag, stopping near the bottom, opening, sending, 回到最新 — never with the content
 * growing or shrinking (iOS ConversationView; the same rules both phones).
 */
data class ReadingFollow(val following: Boolean = true, val unseen: Boolean = false) {
    /** A finger is on the page: reading above, wherever it stops. */
    fun dragged(): ReadingFollow = copy(following = false)
    /** The finger (or fling) stopped: within [threshold] px of the bottom follows again. */
    fun stoppedAt(distanceFromEnd: Int, threshold: Int): ReadingFollow =
        if (distanceFromEnd <= threshold) copy(following = true, unseen = false) else this
    /** Opening the conversation, 回到最新 or the pill: [following] says whether it opens at the newest. */
    fun opened(following: Boolean): ReadingFollow = copy(following = following, unseen = false)
    /** A send of yours: the page follows the bottom again. */
    fun sent(): ReadingFollow = copy(following = true, unseen = false)
    /** A new frame arrived: followed while following and nothing is moving, else marked unseen. */
    fun arrived(newer: Boolean, scrolling: Boolean): ReadingFollow =
        if (following && !newer && !scrolling) this else copy(unseen = true)
}

private suspend fun scrollToEnd(list: androidx.compose.foundation.lazy.LazyListState) {
    val count = list.layoutInfo.totalItemsCount
    if (count == 0) return
    list.scrollToItem(count - 1)
    list.layoutInfo.visibleItemsInfo.lastOrNull()?.let { last -> list.scrollBy((last.offset + last.size - list.layoutInfo.viewportEndOffset + list.layoutInfo.afterContentPadding).coerceAtLeast(0).toFloat()) }
}

/** How far the last row's bottom is below the reading area (px), as scrollToEnd measures it (11-16). */
private fun distanceFromEnd(list: androidx.compose.foundation.lazy.LazyListState): Int {
    val last = list.layoutInfo.visibleItemsInfo.lastOrNull() ?: return Int.MAX_VALUE
    return (last.offset + last.size - list.layoutInfo.viewportEndOffset + list.layoutInfo.afterContentPadding).coerceAtLeast(0)
}

/** Centres reading content at 820dp at most (web). */
@Composable
private fun Reading(content: @Composable () -> Unit) {
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) { Box(Modifier.widthIn(max = ReadingWidth).fillMaxWidth()) { content() } }
}

/** Sheets and pages the conversation page can open. */
@Stable
class ChatSheets(val canSideChat: () -> Boolean = { false }, val onSideChat: (String) -> Unit = {}) {
    var details by mutableStateOf(false)
    var fork by mutableStateOf(false)
    var branches by mutableStateOf(false)
    var search by mutableStateOf(false)
    var pending by mutableStateOf(false)
    var prompts by mutableStateOf(false)
    var usage by mutableStateOf(false)
    var confirmCompact by mutableStateOf(false)
    var select by mutableStateOf<Message?>(null)
    /** Hands a message on whole: read from the computer first when the page cut it short (复制 · 选择文字 · 分享). */
    var whole: (Message, (Message) -> Unit) -> Unit = { message, use -> use(message) }
}

// ---------------------------------------------------------------------------------------------
// Title bar

@Composable
private fun ChatTopBar(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, raw: JSONObject, onBack: (() -> Unit)?, directory: () -> Unit, home: HomeState?, sheets: ChatSheets, rec: DeskRecord?, threadLayout: Boolean) {
    val p = LocalTeleply.current
    val dismiss = rememberDismissInput()
    val provisional = isNewPage(s.chat)
    val title = rec?.title?.ifBlank { null } ?: s.chat?.title ?: readingLabel("对话", "Conversation")
    val details = readingLabel("对话详情", "Conversation details")
    val compacting = isCompacting(raw)
    Row(
        Modifier.fillMaxWidth()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .then(if (home == null) Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                else Modifier.padding(start = 18.dp, end = 18.dp, bottom = 8.dp)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (home != null) HomeRound(TeleplyIcons.Menu, homeText("打开导航", "Open directory")) { directory() }
        else if (onBack != null) {
            // A legacy filtered list still needs a direct Back action. Keep the directory
            // available on older machines without a live desk feed as well as modern threads.
            if (threadLayout || rec == null) HomeButton(TeleplyIcons.Menu, homeText("打开导航", "Open directory"), Modifier.homeGlass(), click = directory)
            if (!threadLayout) TeleplyIconButton(TeleplyIcons.Back, "返回", onBack, style = IconButtonStyle.Plain)
        }
        val action = if (provisional) Modifier else Modifier.testTag("reading-details-open")
            .clickable(role = Role.Button, onClickLabel = details) { dismiss(); sheets.details = true }
        Row(Modifier.weight(1f).then(action).heightIn(min = if (home == null) 48.dp else 44.dp).padding(horizontal = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically) {
            HomeLogo(s.app, 20.dp)
            androidx.compose.foundation.text.BasicText(title,
                Modifier.weight(1f, fill = false).semantics { heading() },
                style = MaterialTheme.typography.chatTitle.copy(color = p.text, lineHeight = 20.sp),
                maxLines = 2, overflow = TextOverflow.Ellipsis,
                autoSize = androidx.compose.foundation.text.TextAutoSize.StepBased(
                    minFontSize = 14.sp, maxFontSize = 17.sp, stepSize = .5.sp))
            if (home == null && !provisional) Icon(TeleplyIcons.ChevronDown, null, Modifier.size(15.dp), p.muted)
        }
        if (home == null && !provisional && !threadLayout && rec == null) {
            ChatHeaderActions(s, vm, chat, raw, sheets, showMenu = true, showContext = false)
        }
        if (home == null) NewConversationButton(s, vm, Modifier.homeGlass())
        else if (provisional) Spacer(Modifier.size(44.dp))
        else HomeRound(TeleplyIcons.Windows, homeText("对话窗口", "Conversation panel"), Modifier.testTag("reading-window")) {
            dismiss()
            sheets.details = true
        }
    }
    // Keep the legacy stop target away from navigation, including at large font scales.
    if (!provisional && rec == null) {
        val stopToken = raw.string("stop_token")
        val layout = s.catalog.cardLayout(s.app)
        val usesDesktopStop = layout == "claude.v1"
        // 此刻能力（第二批设计 A1）：钩子没信任、助手没运行时不显示停止；Codex 停止只按本轮 turn_id 发，压缩中不可停。
        val canStop = s.catalog.capsAt(s.app, raw).stop && chat.control.running &&
            (!usesDesktopStop || stopToken.isNotBlank()) &&
            (layout != "codex.v1" || (chat.control.turn.isNotBlank() && !compacting))
        if (canStop) {          // with the computer's own record, 停下 is on the card of the running turn
            val activeTurn = chat.control.turn
            StopPill("停止这一轮", enabled = chat.control.available && !chat.submitting, disabledReason = "暂时不能控制这个来源") {
                if (usesDesktopStop) vm.workspace.action("claude/choose", JSONObject().put("token", stopToken), local = claudePress("stop"))
                else vm.composer.stop(activeTurn)
            }
        }
    }
}

@Composable
private fun ChatHeaderActions(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, raw: JSONObject,
                              sheets: ChatSheets, showMenu: Boolean, showContext: Boolean, window: Boolean = false) {
    val menus = LocalMenuHost.current
    val more = remember { MenuAnchor() }
    val runtime = runtimeOf(s, raw)
    val percent = runtime?.takeIf { it.string("context_state") == "available" && it.has("percent") }?.optDouble("percent")?.let { Math.round(it).toInt() }
    val compacting = isCompacting(raw)
    val runtimePanel = { MenuRequest(more.bounds, MenuPlacement.BelowEnd, "会话状态", width = 300.dp) { RuntimePanel(vm, sheets) } }
    Row(Modifier.menuAnchor(more), verticalAlignment = Alignment.CenterVertically) {
        if (showContext && (percent != null || compacting)) {
            ContextRing(percent, { menus?.show(runtimePanel()) }, compacting = compacting, narrow = window)
        }
        if (showMenu) {
            val show = {
                menus?.show(MenuRequest(more.bounds, MenuPlacement.BelowEnd, "对话菜单") {
                    ChatMenu(s, vm, chat, sheets) { menus.showAfter(runtimePanel()) }
                })
            }
            if (window) Box(Modifier.size(34.dp, 44.dp).clickable(role = Role.Button) { show() },
                contentAlignment = Alignment.Center) {
                Icon(TeleplyIcons.More, "对话菜单", Modifier.size(22.dp), LocalTeleply.current.ink.text)
            } else TeleplyIconButton(TeleplyIcons.More, "对话菜单", { show() }, style = IconButtonStyle.Plain)
        }
    }
}

@Composable
private fun MenuScope.ChatMenu(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, sheets: ChatSheets, onRuntime: () -> Unit) {
    if (!sheets.details && vm.desk.state.value.recordOf(vm.openKey(s)) != null)
        MenuRow(readingLabel("对话详情", "Conversation details"), { sheets.details = true }, icon = TeleplyIcons.Text)
    val unconfirmed = chat.submissions.count { it.label in listOf("提交中", "送达状态待确认") }
    if (s.catalog.can(s.app) { it.open }) MenuRow("电脑上打开", { vm.workspace.openOnComputer() }, icon = TeleplyIcons.Open)
    if (s.catalog.capsAt(s.app, JSONObject(chat.control.raw)).fork && s.chat?.kind != "subagent")
        MenuRow("从这里另开对话", { sheets.fork = true }, icon = TeleplyIcons.Open)
    if (sheets.canSideChat()) MenuRow("开侧边对话", { sheets.onSideChat("") }, icon = TeleplyIcons.Chat)
    if (!sheets.details) s.chat?.let { chat ->
        val count = chat.branches.size + (if (chat.parent.isNotBlank()) 1 else 0)
        if (count > 0) MenuRow("查看相关对话（$count）", { sheets.branches = true }, icon = TeleplyIcons.Info)
    }
    MenuRow("会话状态", onRuntime, icon = TeleplyIcons.Info)
    if (s.catalog.can(s.app) { it.usage }) MenuRow("用量", { sheets.usage = true }, icon = TeleplyIcons.Clock)
    if (s.catalog.can(s.app) { it.search }) MenuRow("查找消息", { sheets.search = true }, icon = TeleplyIcons.Search)
    if (!sheets.details) MenuRow("对话文件", { vm.workspace.panel("files") }, icon = TeleplyIcons.File)
    MenuRow("常用提示语", { sheets.prompts = true }, icon = TeleplyIcons.Text)
    if (unconfirmed > 0) MenuRow("待核对发送记录", { sheets.pending = true }, icon = TeleplyIcons.Clock, count = unconfirmed)
    if (!s.fixture) {
        MenuDivider()
        WatchRow(s)
    }
    val folder = JSONObject(s.runtime.ifBlank { "{}" }).let { it.string("cwd").ifBlank { it.string("folder") } }.ifBlank { s.chat?.folder.orEmpty() }
    if (folder.isNotBlank()) {
        MenuDivider()
        MenuHint(folder)
    }
}

/** 关注此会话状态: the Android-only system notification (spec 4.3); asks for the notification permission first. */
@Composable
private fun MenuScope.WatchRow(s: ReaderState) {
    val context = LocalContext.current
    val graph = context.applicationContext as? NativeApplication ?: return
    val target by graph.watch.state.collectAsStateWithLifecycle()
    val key = if (s.device != null && s.chat != null) ChatKey(s.scope, s.device.id, s.chat.id, s.app) else null
    val watching = target?.key == key && key != null
    val scope = rememberCoroutineScope()
    val allowed = graph.watch.allowed()
    MenuRow(
        if (watching) "已关注此会话状态" else "关注此会话状态",
        {
            if (key == null) return@MenuRow
            when {
                watching -> graph.watch.disable()
                !allowed -> runCatching { context.startActivity(Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                else -> scope.launch { runCatching { graph.watch.enable(s.origin, key) } }
            }
        },
        icon = TeleplyIcons.Bell,
        detail = when { watching -> "再点一次关闭"; !allowed -> "先在系统设置里允许通知"; else -> "运行结束或需要回答时通知你" },
        trailing = if (watching) MenuTrailing.Checked else MenuTrailing.None,
        enabled = key != null,
    )
}

fun runtimeOf(s: ReaderState, raw: JSONObject): JSONObject? {
    // Claude's model and context come from the desktop (raw.runtime); the others from the session record (page meta).
    val fromControl = raw.optJSONObject("runtime")
    if (s.catalog.cardLayout(s.app) == "claude.v1" && fromControl != null) return fromControl
    return runCatching { JSONObject(s.runtime.ifBlank { "{}" }).optJSONObject("runtime") }.getOrNull() ?: fromControl
}

// ---------------------------------------------------------------------------------------------
// Timeline

/** What a program put into the conversation, not the person: a background command is through, a helper has reported (chats.py machine_note). */
internal fun isNote(m: Message) = m.role == "event" && "\"note\"" in m.details && runCatching { JSONObject(m.details).optBoolean("note") }.getOrDefault(false)
/** What stands in the one line about how it got there, until that is unfolded. */
private fun isProcess(m: Message) = processReceipt(m) || m.role == "tool" || isNote(m) || m.role == "assistant" && m.phase in setOf("commentary", "thinking") && !m.kind.contains("question") && !m.kind.contains("approval")

/**
 * What a timeline row takes from the rows around it, worked out once per page ([timelineRows]) instead of by each row
 * on every redraw: the role before it, and for a process step its run of steps ([groupKey] the run's fold, [first]
 * carries the header, [steps] in all, without the lines of [isNote]) and whether the run is the last thing after the latest message of yours.
 */
data class TimelineRow(val previousRole: String = "", val groupKey: String = "", val first: Boolean = false, val steps: Int = 0, val lastGroup: Boolean = false, val failed: Boolean = false)

/** [runs]: step → the name its run was first seen with (StepFolds). */
fun timelineRows(messages: List<Message>, runs: Map<String, String> = emptyMap()): List<TimelineRow> {
    val lastUser = messages.indexOfLast { it.role == "user" }
    // Whether only process steps and events come after each row.
    val quietAfter = BooleanArray(messages.size)
    var quiet = true
    for (i in messages.indices.reversed()) { quietAfter[i] = quiet; quiet = quiet && (isProcess(messages[i]) || messages[i].role == "event") }
    val rows = ArrayList<TimelineRow>(messages.size)
    var start = 0
    while (start < messages.size) {
        if (!isProcess(messages[start])) { rows += TimelineRow(messages.getOrNull(start - 1)?.role.orEmpty()); start++; continue }
        var end = start
        while (end < messages.lastIndex && isProcess(messages[end + 1])) end++
        val last = start > lastUser && quietAfter[end]
        val run = (start..end).firstNotNullOfOrNull { i -> runs[messages[i].id] ?: messages[i].aliases.firstNotNullOfOrNull(runs::get) } ?: messages[start].id
        val visible = (start..end).filterNot { processReceipt(messages[it]) }
        val steps = visible.count { !isNote(messages[it]) }
        val failed = visible.any { messages[it].status == "failed" }
        for (i in start..end) rows += TimelineRow(messages.getOrNull(i - 1)?.role.orEmpty(), run, i == visible.firstOrNull(), steps, last, failed)
        start = end + 1
    }
    return rows
}

/** The conversation's live state, for the few rows that act on it (next step, task, Codex plan): read there only. */
@Stable
private class TimelineLive(val chat: State<ComposerState>, val workspace: State<WorkspaceState>, val raw: State<JSONObject>)

/**
 * One row of the timeline, given only what it shows, so that it is drawn again only when that changed: [working] and
 * [waiting] for the last run of steps, [plan] when it is Codex's plan, [pictures] sent
 * with a message of yours, as the computer kept them.
 */
@Composable
private fun TimelineItem(message: Message, row: TimelineRow, busy: Boolean, working: Boolean, waiting: Boolean, approving: Boolean, plan: JSONObject?, pictures: List<SentPicture>,
                         vm: ReaderViewModel, folds: StepFolds, sheets: ChatSheets, live: TimelineLive, made: List<DeskMade>) {
    val p = LocalTeleply.current
    when {
        message.role == "user" -> {
            val context = LocalContext.current
            val caches = remember(context) { context.cacheDir }
            Column(Modifier.fillMaxWidth().padding(top = 20.dp), horizontalAlignment = Alignment.End) {
                OriginLabel(message, Modifier.padding(end = 4.dp))
                // The record has it, so it has arrived: nothing needs to be said below it.
                UserBubble(message.text, menus = LocalMenuHost.current, sheets = sheets, pictures = pictures, message = message,
                    expand = { vm.expand(message) }, busy = busy) { picture, whole -> vm.workspace.sentPicture(caches, picture, whole) }
            }
        }
        message.role == "plan" -> ChecklistCard(message, working)
        message.role == "next" -> NextStepCard(message, vm, live.workspace.value)
        message.role == "task" -> TaskCard(message, live.raw.value, vm, live.workspace.value)
        message.role == "subagent" -> SubagentCard(message)
        plan != null -> CodexPlanCard(plan, live.chat.value, vm, live.workspace.value)
        processReceipt(message) -> Unit
        isProcess(message) -> {
            // A run of process steps shares one fold; the first step carries the header.
            val groupKey = row.groupKey
            val open = folds.open(groupKey, working = false)
            Column(Modifier.fillMaxWidth().padding(top = if (row.first) 16.dp else 0.dp)) {
                if (row.first) {
                    Row(
                        Modifier.testTag("process-summary").clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button) { folds.turn(groupKey, !open) }
                            .semantics { stateDescription = if (open) "已展开" else "已收起" }
                            .heightIn(min = 48.dp).padding(end = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(TeleplyIcons.Clock, contentDescription = null, tint = p.muted, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text((if (approving) "需要你批准" else if (waiting) "需要你回答" else if (working) "正在处理" else "处理过程") + if (row.steps > 0) " · ${row.steps} 步" else "", style = MaterialTheme.typography.process, color = if (waiting) p.askGo else p.muted, modifier = Modifier.weight(1f, fill = false))
                        if (row.failed) Icon(TeleplyIcons.Warning, readingLabel("失败", "Failed"), tint = p.error, modifier = Modifier.padding(start = 6.dp).size(16.dp))
                        Icon(if (open) TeleplyIcons.ChevronDown else TeleplyIcons.ChevronRight, null, tint = p.muted, modifier = Modifier.padding(start = 4.dp).size(16.dp))
                    }
                }
                if (open) {
                    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
                        Box(Modifier.padding(start = 7.dp).width(1.dp).fillMaxHeight().background(p.line))
                        Column(Modifier.weight(1f).padding(start = 12.dp, top = 4.dp, bottom = 4.dp)) { ProcessStep(message, vm, busy) }
                    }
                }
            }
        }
        message.kind.contains("question") || message.kind.contains("approval") -> {
            Column(Modifier.fillMaxWidth().padding(top = 16.dp)) {
                Text(if (message.kind.contains("approval")) "批准请求" else "问题", style = MaterialTheme.typography.labelMedium, color = p.askGo)
                Markdown(message.text, Modifier.fillMaxWidth().padding(top = 4.dp))
            }
        }
        message.role == "event" -> {
            Text(message.text, style = MaterialTheme.typography.bodySmall, color = p.muted, modifier = Modifier.fillMaxWidth().padding(top = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        }
        else -> {
            val menus = LocalMenuHost.current
            AnswerBlock(message, busy, vm, menus, sheets, top = if (row.previousRole == "user") 20.dp else 16.dp, made = made)
        }
    }
}

@Composable
private fun ProcessStep(message: Message, vm: ReaderViewModel, busy: Boolean) {
    val p = LocalTeleply.current
    val details = remember(message.details) { runCatching { JSONObject(message.details) }.getOrDefault(JSONObject()) }
    val time = remember(message.details) { writtenAt(message)?.let { processTime((it * 1000).toLong()) } }
    val tool = message.role == "tool"
    val title = if (tool) details.string("title").ifBlank { message.text } else message.text
    val failed = message.status == "failed"
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
        if (tool) Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
            when (message.status) {
                "running" -> CurrentStepMark()
                "completed" -> Icon(TeleplyIcons.Check, readingLabel("做完了", "Done"), Modifier.size(15.dp), tint = p.muted)
                "failed" -> Icon(TeleplyIcons.Close, null, Modifier.size(16.dp), tint = p.error)
                "no_matches" -> Text("∅", color = p.muted)
                else -> Box(Modifier.size(6.dp).background(p.muted, CircleShape))
            }
        }
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.process, color = if (failed) p.error else if (tool) p.text else p.muted)
            if (tool && message.text.isNotBlank() && message.text != title) {
                Text(message.text, style = MaterialTheme.typography.process, color = p.muted)
            }
        }
        if (failed) Text(readingLabel("失败", "Failed"), style = MaterialTheme.typography.note, color = p.error)
        else if (time != null) Text(time, style = MaterialTheme.typography.note, color = p.muted)
    }
    details.rows("changes") { it }.forEach { change ->
        val ref = change.string("ref")
        Text(
            readingLabel("本轮差异：", "Changes: ") + change.string("path"),
            style = MaterialTheme.typography.process,
            color = if (ref.isNotBlank()) p.accent else p.muted,
            modifier = Modifier.clip(RoundedCornerShape(6.dp)).then(if (ref.isNotBlank()) Modifier.clickable(role = Role.Button) {
                vm.workspace.diff(ref)
            }.heightIn(min = 48.dp) else Modifier).padding(vertical = 8.dp),
        )
    }
    if (!message.files.isNullOrEmpty()) PillButton(readingLabel("查看成果文件", "View files"), {
        vm.workspace.panel("files"); vm.workspace.refresh("files", message.id)
    }, style = PillStyle.Text, minHeight = 48.dp)
    if (message.truncated) PillButton(expandLabel(message), { vm.expand(message) }, enabled = !busy, style = PillStyle.Text, minHeight = 48.dp)
}

/** Long-press position in root coordinates, for menus that open at the finger. */
private class Anchor { var coordinates: LayoutCoordinates? = null }

/**
 * User message bubble (web .bub.user): accent in light mode, #1E1E1E with a #333 edge in dark; long press for the menu,
 * which copies the message whole as written. [pictures] sent with it show under its words, without their [图片] mark
 * (web codex-ui.js renderImages); [load] fetches one from the computer, small or whole, to a file on this phone. The
 * timeline's [message], when the page cut it short, gets 展开全文 ([expand]) inside the bubble.
 */
@Composable
fun UserBubble(text: String, receipt: String? = null, sending: Boolean = false, menus: MenuHostState? = null, sheets: ChatSheets? = null,
               pictures: List<SentPicture> = emptyList(), message: Message? = null, expand: (() -> Unit)? = null, busy: Boolean = false,
               sendingSince: Long? = null, agentName: String = "",
               load: suspend (SentPicture, Boolean) -> String? = { _, _ -> null }) {
    val p = LocalTeleply.current
    val haptic = LocalHapticFeedback.current
    val holder = remember { Anchor() }
    val shown = remember(text, message) { message ?: Message("bubble", "user", text) }
    val words = if (pictures.isEmpty()) text else picturedWords(text) ?: text
    val openMenu: (Offset?) -> Unit = { at ->
        val coords = holder.coordinates
        if (coords != null && menus != null && sheets != null) {
            val point = at?.let { coords.localToRoot(it) } ?: coords.boundsInRoot().center
            menus.show(MenuRequest(Rect(point, point), MenuPlacement.AtPoint, "消息菜单", width = 220.dp) { MessageMenu(sheets, shown) })
        }
    }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
        BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
            Box(
                Modifier.widthIn(max = maxWidth * 0.88f)
                    .onGloballyPositioned { holder.coordinates = it }
                    .clip(TeleplyShape.Bubble)
                    .background(p.bubble)
                    .then(if (p.dark) Modifier.border(1.dp, p.bubbleEdge, TeleplyShape.Bubble) else Modifier)
                    .then(if (menus != null) Modifier.pointerInput(text) { detectTapGestures(onLongPress = { haptic.performHapticFeedback(HapticFeedbackType.LongPress); openMenu(it) }) } else Modifier)
                    .semantics { if (menus != null) customActions = listOf(CustomAccessibilityAction("更多操作") { openMenu(null); true }) }
                    .padding(horizontal = 16.dp, vertical = 10.dp),
            ) {
                CompositionLocalProvider(LocalContentColor provides p.onBubble) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (words.isNotBlank()) Markdown(words, linkColor = p.onBubble, codeBackground = p.onBubble.copy(alpha = 0.08f))
                        if (pictures.isNotEmpty()) SentPictureGrid(pictures, load, if (menus != null) ({ openMenu(null) }) else null)
                        // A long message the page cut short: 展开全文 inside the bubble (web .bub.user .message-actions).
                        if (message != null && message.truncated && expand != null) BubbleButton(expandLabel(message), expand, enabled = !busy)
                    }
                }
            }
        }
        val receiptText = if (sending && receipt != null) {
            val since = sendingSince ?: 0; val counts = receipt == "提交中" && since > 0
            val now by produceState(initialValue = System.currentTimeMillis(), since, counts) {
                while (counts) { value = System.currentTimeMillis(); delay(1000) }
            }
            sendWords(receipt, agentName, if (counts) sendingSeconds(since, now) else 0)
        } else receipt
        if (receiptText != null) Text(receiptText, style = MaterialTheme.typography.bodySmall, color = if (receipt == "送达状态待确认" || receipt == MissingLabel) p.amber else p.muted, modifier = Modifier.padding(top = 4.dp, end = 4.dp).semantics { liveRegion = LiveRegionMode.Polite })
    }
}

/**
 * What was sent from here and the record does not show yet, and below it where it stands: the one place that says so. When
 * nobody knows whether the computer got it, what can be done about that is there too; nothing is sent again by itself.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun SentBubble(record: Submission, chat: ComposerState, vm: ReaderViewModel, assistant: String) {
    val p = LocalTeleply.current; val doubt = record.label == "送达状态待确认"; val free = chat.draft.isBlank()
    // The computer answered that it does not know: an older computer, or one that cannot read its own list.
    val unknown = remember(record.body) { runCatching { JSONObject(record.body).optBoolean(ReceiptUnknownKey) }.getOrDefault(false) }
    var confirming by remember(record.request) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().testTag("sent:${record.request}"), horizontalAlignment = Alignment.End) {
        UserBubble(record.text, receipt = record.label, sending = true, sendingSince = record.created, agentName = assistant)
        if (!doubt) return@Column
        val note = if (chat.checked == record.request && chat.checkNote.isNotBlank()) chat.checkNote else if (unknown) "电脑查不到这条的记录，可能没收到。" else ""
        if (note.isNotEmpty()) Text(note, style = MaterialTheme.typography.bodySmall, color = p.muted, modifier = Modifier.padding(top = 2.dp, end = 4.dp).semantics { liveRegion = LiveRegionMode.Polite })
        androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(2.dp, Alignment.End)) {
            val checking = chat.checking == record.request
            PillButton(if (checking) "核对中…" else "核对", { vm.composer.check(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = !chat.submitting && !checking, description = "核对电脑收到这条没有")
            if (unknown) PillButton("恢复草稿", { vm.composer.restoreAndRemove(record) }, style = PillStyle.Text, minHeight = 36.dp, enabled = free && !chat.submitting)
            PillButton("移除", { confirming = true }, style = PillStyle.Text, minHeight = 36.dp, description = "移除这条待确认的记录")
        }
        if (unknown && !free) Text("输入框里有字，先清空才能恢复", style = MaterialTheme.typography.bodySmall, color = p.muted, modifier = Modifier.padding(end = 4.dp))
    }
    if (confirming) RemovePendingDialog(onConfirm = { confirming = false; vm.composer.dismiss(record) }, onDismiss = { confirming = false })
}

/** A button inside the user's bubble (web .bub.user .message-actions button): 12sp words on a light capsule, 44dp tall. */
@Composable
private fun BubbleButton(label: String, onClick: () -> Unit, enabled: Boolean) {
    val p = LocalTeleply.current
    Box(
        Modifier.heightIn(min = 44.dp)
            .graphicsLayer { alpha = if (enabled) 1f else 0.35f }
            .clip(CircleShape)
            .background(p.onBubble.copy(alpha = 0.18f))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) { Text(label, style = MaterialTheme.typography.bodySmall, color = p.onBubble) }
}

/**
 * Pictures sent with a message, from the computer's copies (web .sent-images): 110 × 100 with 14dp corners, two to a
 * row. A tap fetches the whole picture and shows it over the window; a long press opens the message's menu (the
 * press itself ticks, as combinedClickable does).
 */
@Composable
private fun SentPictureGrid(pictures: List<SentPicture>, load: suspend (SentPicture, Boolean) -> String?, onLongPress: (() -> Unit)?) {
    var looking by remember { mutableStateOf<String?>(null) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        pictures.chunked(2).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { row.forEach { picture -> SentPictureTile(picture, load, onLongPress) { looking = it } } }
        }
    }
    looking?.let { PhotoViewer(it) { looking = null } }
}

@Composable
private fun SentPictureTile(picture: SentPicture, load: suspend (SentPicture, Boolean) -> String?, onLongPress: (() -> Unit)?, open: (String) -> Unit) {
    val p = LocalTeleply.current
    val scope = rememberCoroutineScope()
    var opening by remember(picture.id) { mutableStateOf(false) }
    // Drawn from the computer's small copy, read off the main thread.
    val small by produceState<ImageBitmap?>(null, picture.id) { value = load(picture, false)?.let { withContext(Dispatchers.IO) { photoThumbnail(it, 200)?.asImageBitmap() } } }
    Box(
        Modifier.size(110.dp, 100.dp).clip(TeleplyShape.SentPicture).background(p.onBubble.copy(alpha = 0.18f))
            .combinedClickable(enabled = !opening, role = Role.Button, onLongClick = onLongPress) {
                opening = true
                scope.launch { try { load(picture, true)?.let(open) } finally { opening = false } }
            }
            .semantics { contentDescription = "查看 ${picture.name}" },
        contentAlignment = Alignment.Center,
    ) {
        val bitmap = small
        if (bitmap != null) Image(bitmap, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        else Icon(TeleplyIcons.Image, contentDescription = null, tint = p.onBubble.copy(alpha = 0.7f), modifier = Modifier.size(20.dp))
        if (opening) CircularProgressIndicator(Modifier.size(24.dp), color = p.onBubble, strokeWidth = 2.dp, trackColor = Color.Transparent)
    }
}

/**
 * An answer: open text, no card (web .bub.assistant); long press opens the message menu. It takes [busy] rather than the
 * whole page state, so it is not drawn again each time another message streams in (10-27).
 */
@Composable
private fun AnswerBlock(message: Message, busy: Boolean, vm: ReaderViewModel, menus: MenuHostState?, sheets: ChatSheets, top: androidx.compose.ui.unit.Dp, made: List<DeskMade>) {
    val p = LocalTeleply.current
    val haptic = LocalHapticFeedback.current
    val holder = remember { Anchor() }
    val openMenu: (Offset?) -> Unit = { at ->
        val coords = holder.coordinates
        if (coords != null && menus != null) {
            val point = at?.let { coords.localToRoot(it) } ?: coords.boundsInRoot().topCenter
            menus.show(MenuRequest(Rect(point, point), MenuPlacement.AtPoint, "消息菜单", width = 220.dp) { MessageMenu(sheets, message) })
        }
    }
    // The press handler lives as long as the message's id: it opens the menu on the message as it is now, not as it was
    // when it started streaming (复制 used to take the words of that moment).
    val currentOpen by rememberUpdatedState(openMenu)
    Column(
        Modifier.fillMaxWidth().padding(top = top)
            .onGloballyPositioned { holder.coordinates = it }
            .pointerInput(message.id) { detectTapGestures(onLongPress = { haptic.performHapticFeedback(HapticFeedbackType.LongPress); currentOpen(it) }) }
            .semantics { customActions = listOf(CustomAccessibilityAction("更多操作") { openMenu(null); true }) },
    ) {
        OriginLabel(message)
        // The answer's pictures, in its order, for the viewer a tap opens (§6.2).
        val pictures = remember(message) { messagePictures(message) }
        CompositionLocalProvider(LocalAnswerPicture provides { picture -> vm.workspace.openPictures(pictures, pictures.indexOfFirst { it.id == picture.id }) }) {
            Markdown(message.text, Modifier.fillMaxWidth(), files = message.files, notes = message.fileNotes)
            // The files this answer names that are not drawn where it put them (§6.1): a card each, at most 8.
            AnswerFileStrip(message, made)
        }
        // A conversation the reply made (web remote.html renderAssistantText): a button each under the text.
        remember(message.text) { createdThreads(message.text) }.forEach { thread ->
            if (thread.ready) ThreadLink(enabled = !busy) { vm.openCreated(thread.id) }
            else Text("新对话正在准备中", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(top = 8.dp))
        }
        if(message.kind=="deliverables") PillButton("查看成果文件",{ vm.workspace.panel("files");vm.workspace.refresh("files",message.id) },style=PillStyle.Text,leading=TeleplyIcons.File)
        if (message.truncated) PillButton(expandLabel(message), { vm.expand(message) }, enabled = !busy, style = PillStyle.Text)
    }
}

/**
 * The files an answer names, under its words (§6.1): those it did not draw in place, from link, citation, presented or
 * tool, by `id` deduplicated. Image and SVG cards show a small thumb; the rest a type mark, the name and the size,
 * with 已更新 / 已删除 when the computer says so. At most [FileStripMax]; 还有 N 个 shows the rest.
 */
@Composable
private fun AnswerFileStrip(message: Message, made: List<DeskMade>) {
    val p = LocalTeleply.current
    val drawn = remember(message.text, message.files) { drawnPictureIds(message) }
    val all = remember(message, drawn, made) { stripFiles(message, drawn).withoutMade(made) }
    if (all.isEmpty()) return
    var expanded by remember(message.id) { mutableStateOf(false) }
    val shown = if (expanded) all else all.take(FileStripMax)
    val extra = stripExtra(all)
    Column(Modifier.fillMaxWidth().padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        shown.forEach { FileStripRow(it) }
        if (extra > 0 && !expanded) {
            Text("还有 $extra 个", style = MaterialTheme.typography.note, color = p.accent,
                modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable(role = Role.Button) { expanded = true }.padding(vertical = 4.dp, horizontal = 2.dp))
        }
    }
}

@Composable
private fun FileStripRow(file: FileRef) {
    val uri = LocalUriHandler.current
    val opener = LocalAnswerPicture.current
    val mark = when (file.state) { "updated" -> " · 已更新"; "missing" -> " · 已删除"; else -> "" }
    val detail = if (file.size > 0) fileSize(file.size) + mark else mark.removePrefix(" · ")
    AnswerFileRow(file.name, detail, open = {
        if (file.picture && opener != null) opener(file) else uri.openUri(itemLink(file))
    }) {
        if (file.picture) FileStripThumb(file) else FileTypeIcon(file.name, 30.dp)
    }
}

/** Attachments and the result of the newest turn have one touch target and the same size. */
@Composable
internal fun AnswerFileRow(name: String, detail: String, modifier: Modifier = Modifier,
                           loading: Boolean = false, open: () -> Unit, icon: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val title = name.ifBlank { "文件" }
    Row(
        modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(10.dp)).background(p.panel)
            .clickable(enabled = !loading, role = Role.Button, onClick = open)
            .semantics { contentDescription = "打开 $title" }.padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(Modifier.size(40.dp).clip(RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) {
            if (loading) androidx.compose.material3.CircularProgressIndicator(Modifier.size(22.dp), color = p.muted, strokeWidth = 2.dp)
            else icon()
        }
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyMedium, color = p.text)
            if (detail.isNotBlank()) Text(detail, style = MaterialTheme.typography.labelSmall, color = p.muted)
        }
    }
}

/** The strip's small thumb (§6.3: 320), grey with the type mark until it comes; no retry here, the page has one. */
@Composable
private fun FileStripThumb(file: FileRef) {
    val loader = LocalAnswerThumb.current
    val image by produceState<android.graphics.Bitmap?>(null, file.id, file.version) { value = loader?.invoke(file, 320) }
    val bitmap = image
    if (bitmap != null) Image(bitmap.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
    else FileTypeIcon(file.name, 34.dp)
}

/** 打开新建对话 under a Codex reply (web .thread-link): as wide as the reply, the selected fill and ink, the chat mark first. */
@Composable
private fun ThreadLink(enabled: Boolean, onClick: () -> Unit) {
    val p = LocalTeleply.current
    Row(
        Modifier.padding(top = 12.dp).fillMaxWidth().heightIn(min = 44.dp)
            .graphicsLayer { alpha = if (enabled) 1f else 0.35f }
            .clip(TeleplyShape.ThreadLink)
            .background(p.selected)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(TeleplyIcons.Chat, contentDescription = null, tint = p.onSelected, modifier = Modifier.size(18.dp))
        Text("打开新建对话", style = MaterialTheme.typography.labelLarge, color = p.onSelected)
    }
}

/** 复制 · 选择文字 · 分享 (web message menu, static/reading-ui.js): a message the page cut short is read whole first. */
@Composable
private fun MenuScope.MessageMenu(sheets: ChatSheets, message: Message) {
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    // Copied and shared as shown: without Codex's own notes (tidyAnswer, 10-27).
    MenuRow("复制", { sheets.whole(message) { clipboard.setText(AnnotatedString(tidyAnswer(it.text))) } }, icon = TeleplyIcons.Copy)
    MenuRow("选择文字", { sheets.whole(message) { sheets.select = it.copy(text = tidyAnswer(it.text)) } }, icon = TeleplyIcons.Text)
    MenuRow("分享", { sheets.whole(message) { shareText(context, tidyAnswer(it.text)) } }, icon = TeleplyIcons.Share)
    if (sheets.canSideChat()) MenuRow("侧边提问", { sheets.whole(message) { sheets.onSideChat(tidyAnswer(it.text)) } }, icon = TeleplyIcons.Chat)
}

private fun shareText(context: Context, text: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
    runCatching { context.startActivity(Intent.createChooser(send, "分享消息").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}

// ---------------------------------------------------------------------------------------------
// Inline question and approval cards (spec 4.3: all three sources answer in the timeline)

/** What is waiting for an answer, as short prompts for the ask bar; empty when nothing is pending. */
data class PendingCard(val kind: String, val summary: String, val progress: String = "", val count: Int = 1)

/**
 * Whether Claude's desktop shows a question laid out for the phone (web claude-ui.js askParts): a prompt with choices
 * or navigation. Its buttons are also the plan options, so those show only without one (user 10-27: before Windows
 * dev.23 the computer sent both, and a second card of raw button names showed under the question).
 */
fun claudeAsks(raw: JSONObject): Boolean = raw.optJSONObject("prompt")?.let { it.rows("choices") { c -> c }.isNotEmpty() || it.rows("nav") { n -> n }.isNotEmpty() } == true

/**
 * An option's words on Claude's question card. Since Windows dev.24 a ticked option of a question that takes several
 * says "✓ " in its label, for the apps that did not show `pressed` (claude_hooks.py; iPhone claudeChoiceLabel); shown
 * chosen here, it goes without.
 */
fun claudeChoiceLabel(choice: JSONObject): String {
    val label = choice.string("label")
    return if (choice.optBoolean("pressed") && label.startsWith("✓ ")) label.removePrefix("✓ ") else label
}

/**
 * Whether Claude's question also takes an answer of one's own, written on the computer (web `p.other`): the PC sends
 * its Other button as a part of its own, or null; never true, which was all the app took, so the hint never showed.
 */
fun claudeTakesOther(prompt: JSONObject): Boolean = prompt.optJSONObject("other") != null || prompt.optBoolean("other")

/** The computer's 下一题 and 提交, by the names it gives them (claude_hooks.py NAV), drawn strong as on the web. */
private val ClaudeGoOn = setOf("Next", "Submit")

fun pendingCards(app: String, raw: JSONObject, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): List<PendingCard> = when (catalog.cardLayout(app)) {
    "claude.v1" -> {
        val prompt = raw.optJSONObject("prompt")
        when {
            prompt != null && claudeAsks(raw) -> listOf(PendingCard("choice", prompt.string("title"), prompt.string("progress")))
            raw.rows("actions") { it }.isNotEmpty() -> listOf(PendingCard("actions", "计划与执行选项"))
            else -> emptyList()
        }
    }
    "deepseek.v1" -> {
        val approvals = raw.rows("interactions") { it }.filter { it.string("event") == "approval/request" }
        val questions = raw.rows("questions") { it } + raw.rows("interactions") { it }.filter { it.string("event") == "user-questions/request" }.mapNotNull { it.optJSONObject("request") }
        val total = approvals.size + questions.distinctBy { it.string("callId") }.size
        when {
            total == 0 -> emptyList()
            approvals.isNotEmpty() -> listOf(PendingCard("approval", "批准这一步吗？" + approvals.first().optJSONObject("request")?.string("toolName").orEmpty().let { if (it.isBlank()) "" else " · $it" }, count = total))
            else -> listOf(PendingCard("question", questions.first().rows("questions") { it }.firstOrNull()?.string("question").orEmpty().ifBlank { "有问题要回答" }, count = total))
        }
    }
    "codex.v1" -> raw.rows("questions") { it }.filter { it.string("status") == "pending" }.map { card ->
        // 11-16: Codex's approval requests come as their own card, with 允许一次 and 拒绝.
        if (card.string("kind") == "approval") {
            PendingCard("approval", if (!card.optBoolean("answerable")) "Codex 在电脑上等你处理" else if (card.string("approval_type") == "file") "Codex 想改文件" else "Codex 想运行命令")
        } else {
            PendingCard("question", card.rows("questions") { it }.firstOrNull()?.string("question").orEmpty().ifBlank { "Codex 有问题要问你" })
        }
    }
    else -> if (!catalog.can(app) { it.approve || it.answer }) emptyList() else raw.rows("questions") { it }.filter { it.string("status") == "pending" }.map { card ->
        // A3：有 title 时横条用 title；按钮能不能点交给卡片按此刻能力判断。
        val title = card.string("title").ifBlank { "" }
        if (card.string("kind") == "approval") PendingCard("approval", title.ifBlank { "${catalog.name(app)} 等你批准" })
        else {
            val first = card.rows("questions") { it }.firstOrNull()
            val words = first?.takeUnless { it.optBoolean("isSecret") }?.string("question").orEmpty().trim()
            val summary = if (app == "antigravity") words.ifBlank { title } else title.ifBlank { words }
            PendingCard("question", summary.ifBlank { "${catalog.name(app)} 有问题要问你" })
        }
    }
}

@Composable
private fun InlineCards(app: String, catalog: AgentCatalogSnapshot, raw: JSONObject, saved: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    when (catalog.cardLayout(app)) {
        "claude.v1" -> ClaudeCards(raw, vm, ws)
        "deepseek.v1" -> DeepSeekCards(raw, saved, vm, ws)
        "codex.v1" -> CodexCards(raw, saved, vm, ws)
        // 通用布局：按设计第三节的批准 / 提问卡片（第二批 A3）。
        else -> GenericCards(app, catalog, raw, vm, ws)
    }
}

/** Web .codex-card: 20dp corners, thin edge, light shadow, 15sp text. */
@Composable
fun QuestionCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalTeleply.current
    Column(
        modifier.fillMaxWidth()
            .softShadow(TeleplyShape.QuestionCard, p, TeleplyShadow.Card)
            .clip(TeleplyShape.QuestionCard)
            .background(p.card)
            .border(1.dp, if (p.dark) p.edge else p.line, TeleplyShape.QuestionCard)
            .animateContentSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        content = content,
    )
}

@Composable
private fun CardTitle(text: String, tag: String? = null) {
    val p = LocalTeleply.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = MaterialTheme.typography.titleMedium, color = p.text, modifier = Modifier.weight(1f, fill = false).semantics { heading() })
        if (tag != null) {
            Spacer(Modifier.width(8.dp))
            Box(Modifier.clip(RoundedCornerShape(6.dp)).background(p.control).padding(horizontal = 8.dp, vertical = 2.dp)) {
                Text(tag, style = MaterialTheme.typography.labelMedium, color = p.muted, fontFamily = FontFamily.Monospace)
            }
        }
    }
}

@Composable
private fun CardStatus(text: String) {
    Text(text, style = MaterialTheme.typography.note, color = LocalTeleply.current.accent, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
}

private fun pendingRoute(saved: JSONObject, route: String) = saved.optJSONObject("pending_action")?.takeIf { it.string("route") == route }

/** A completed answer belongs only to the question and revision that were displayed. */
internal fun answerSent(saved: JSONObject, route: String, card: JSONObject): Boolean {
    val pending = pendingRoute(saved, route) ?: return false
    val body = pending.optJSONObject("body") ?: return false
    return pending.string("status") == "done" && card.string("id").isNotBlank() &&
        body.string("question_id") == card.string("id") && body.string("answer_revision") == card.string("answer_revision")
}

@Composable
private fun CodexCards(raw: JSONObject, saved: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val c = vm.workspace
    raw.rows("questions") { it }.forEach { card ->
        // 11-16: Codex's approval requests are cards of their own, not questions with a free-text box.
        if (card.string("kind") == "approval") {
            CodexApprovalCard(card, saved, vm, ws)
            return@forEach
        }
        val pending = card.string("status") == "pending"
        val editable = card.optBoolean("editable")
        if (!pending && !editable) return@forEach
        var editing by rememberSaveable(card.string("id"), card.string("answer_revision")) { mutableStateOf(false) }
        val questions = card.rows("questions") { it }
        if (!pending && !editing) {
            // Answered: one folded line in place; editable sources offer 修改答案.
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(p.panel).padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("已答 · " + questions.firstOrNull()?.string("question").orEmpty(), style = MaterialTheme.typography.process, color = p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (editable) PillButton("修改答案", { editing = true }, style = PillStyle.Text, minHeight = 36.dp)
            }
            return@forEach
        }
        val identity = "answers:${card.string("id")}:${card.string("answer_revision")}"
        val answers = runCatching { JSONObject(saved.string(identity)) }.getOrDefault(JSONObject())
        val sent = answerSent(saved, "codex/answer", card)
        QuestionCard {
            CardTitle("Codex 想问你")
            if (card.string("kind") == "async" && card.string("detail").isNotBlank()) {
                Text(card.string("detail"), style = MaterialTheme.typography.note, color = p.muted)
            }
            questions.forEach { q ->
                // Not getString: a question without an id would end the app while the card is drawn.
                val id = q.string("id")
                val options = q.rows("options") { it }
                val selected = answers.strings(id)
                Text(q.string("question"), style = MaterialTheme.typography.card, color = p.text, fontWeight = FontWeight.Medium)
                options.forEach { option ->
                    val label = option.string("label")
                    OptionCard(label, option.string("description"), label in selected, enabled = !ws.busy, multiple = q.optBoolean("isMultiple"), description = "选择$label") { checked ->
                        val next = if (q.optBoolean("isMultiple")) (if (checked) selected + label else selected - label) else listOf(label)
                        c.edit(identity, JSONObject(answers.toString()).put(id, JSONArray(next)).toString())
                    }
                }
                TeleplyTextField(
                    selected.filter { answer -> options.none { it.string("label") == answer } }.joinToString("\n"),
                    { text ->
                        val chosen = if (q.optBoolean("isMultiple")) selected.filter { answer -> options.any { it.string("label") == answer } } else emptyList()
                        c.edit(identity, JSONObject(answers.toString()).put(id, JSONArray(chosen + listOf(text).filter { it.isNotBlank() })).toString())
                    },
                    "自由回答",
                    singleLine = false,
                    maxLines = 4,
                    enabled = !ws.busy,
                )
            }
            if (sent) CardStatus("答案已提交，等 Codex 接着做")
            ws.error?.let { Text(it, style = MaterialTheme.typography.note, color = p.error) }
            PillButton(
                "提交回答",
                {
                    c.action("codex/answer", JSONObject().put("question_id", card.string("id")).put("answer_revision", card.string("answer_revision")).put("answers", answers), card)
                    editing = false
                },
                style = PillStyle.Primary,
                enabled = !ws.busy && questions.isNotEmpty() && questions.all { answers.strings(it.string("id")).isNotEmpty() },
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/**
 * 11-16: Codex's approval request (web codex-ui.js): 允许一次 or 拒绝, with the command or the files it would touch.
 * The same two choices the computer's own card gives; 允许类似命令 and 允许全部修改 stay on the computer this round.
 */
@Composable
private fun CodexApprovalCard(card: JSONObject, saved: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val c = vm.workspace
    val file = card.string("approval_type") == "file"
    val answerable = card.optBoolean("answerable")
    val cardID = card.string("id")
    val sent = answerSent(saved, "codex/answer", card)
    val send: (String) -> Unit = { decision ->
        c.action("codex/answer", JSONObject().put("question_id", cardID).put("answer_revision", card.string("answer_revision"))
            .put("answers", JSONObject().put("decision", JSONArray(listOf(decision)))), card)
    }
    QuestionCard {
        CardTitle(if (file) "Codex 想改文件" else "Codex 想运行命令", if (file) "文件" else "终端")
        if (!answerable) {
            Text(card.string("question"), style = MaterialTheme.typography.card, color = p.text)
            Text("请在电脑上处理这次请求。", style = MaterialTheme.typography.note, color = p.muted)
        } else {
            val reason = card.string("reason")
            val command = card.string("command")
            val files = card.strings("files")
            val cwd = card.string("cwd")
            if (reason.isNotBlank() && reason != command) Text(reason, style = MaterialTheme.typography.card, color = p.text)
            if (command.isNotBlank()) CodePanel("要运行的命令", command, "复制命令")
            if (files.isNotEmpty()) CodePanel("要改的文件", files.joinToString("\n"), "复制文件路径")
            if (cwd.isNotBlank()) Text("工作文件夹：$cwd", style = MaterialTheme.typography.note, color = p.muted)
            if (sent) CardStatus("已交给 Codex")
            ws.error?.let { Text(it, style = MaterialTheme.typography.note, color = p.error) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("拒绝", { send("decline") }, enabled = !ws.busy, modifier = Modifier.weight(1f))
                PillButton("允许一次", { send("accept") }, style = PillStyle.Primary, enabled = !ws.busy, modifier = Modifier.weight(1f))
            }
            Text("仅允许本次操作，下次仍需批准。", style = MaterialTheme.typography.bodySmall, color = p.muted)
        }
    }
}

/**
 * 通用布局助手的批准 / 提问卡片（第二批设计第三节与 A3）：控制态里每一张 pending 的卡片画一张。
 * 批准卡每个选项一个按钮，点一下就提交；单题、单选、不能自己写的提问卡点选项直接提交；其余把题目都列出来，
 * 填完点「提交」。答复走统一地址 POST /api/agents/<id>/answer（RelayApi 的 answer 分支）。
 */
@Composable
private fun GenericCards(app: String, catalog: AgentCatalogSnapshot, raw: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    raw.rows("questions") { it }
        .filter { it.string("status") == "pending" && it.rows("questions") { q -> q }.isNotEmpty() }
        .forEach { card ->
            key(card.string("id"), card.string("answer_revision")) {
                GenericCard(app, catalog, raw, card, vm, ws)
            }
        }
}

@Composable
private fun GenericCard(app: String, catalog: AgentCatalogSnapshot, raw: JSONObject, card: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val c = vm.workspace
    val approval = card.string("kind") == "approval"
    // 能不能答按此刻能力（A1/A3）：批准看 approve、提问看 answer；过时的卡片也灰掉。
    val live = catalog.capsAt(app, raw)
    val expires = card.optLong("expires_at")
    val why = when {
        !(if (approval) live.approve else live.answer) ->
            catalog.noteAt(app, raw, if (approval) "approve" else "answer").ifBlank { "请在电脑上处理" }
        expires > 0 && System.currentTimeMillis() > expires -> "已过时，请在电脑上处理"
        else -> ""
    }
    val questions = card.rows("questions") { it }
    val cardID = card.string("id")
    var answers by remember(cardID, card.string("answer_revision")) { mutableStateOf(JSONObject()) }
    var expanded by remember(cardID) { mutableStateOf(false) }
    fun picked(id: String): List<String> = answers.optJSONArray(id)
        ?.let { a -> (0 until a.length()).mapNotNull { a.optString(it, "").takeIf(String::isNotBlank) } }
        .orEmpty()
    fun put(id: String, labels: List<String>) { answers = JSONObject(answers.toString()).put(id, JSONArray(labels)) }
    fun answered(q: JSONObject) = picked(q.string("id")).isNotEmpty()
    val sent = answerSent(JSONObject(ws.saved), "generic/answer", card)
    val send: () -> Unit = {
        val body = JSONObject().put("question_id", cardID).put("answers", JSONObject(answers.toString()))
        if (card.string("answer_revision").isNotBlank()) body.put("answer_revision", card.string("answer_revision"))
        c.action("generic/answer", body, card)
    }
    val title = card.string("title").ifBlank {
        questions.firstOrNull()?.string("header").orEmpty()
            .ifBlank { catalog.name(app) + if (approval) " 等你批准" else " 有问题要问你" }
    }
    val onlyQuestion = questions.firstOrNull()
    val direct = !approval && questions.size == 1 && onlyQuestion != null &&
        !onlyQuestion.optBoolean("isMultiple") && !onlyQuestion.optBoolean("isOther") && !onlyQuestion.optBoolean("isSecret")
    QuestionCard {
        CardTitle(title)
        val detail = card.string("detail")
        if (detail.isNotBlank()) {
            val lines = detail.lines().size
            Text(
                detail, style = MaterialTheme.typography.process, color = p.text, fontFamily = FontFamily.Monospace,
                maxLines = if (expanded) Int.MAX_VALUE else 12, overflow = TextOverflow.Ellipsis,
            )
            if (lines > 12 && !expanded) PillButton("展开全部 $lines 行", { expanded = true }, style = PillStyle.Text, minHeight = 36.dp)
        }
        questions.forEach { q ->
            val id = q.string("id")
            val options = q.rows("options") { it }
            if (q.string("header").isNotBlank() && q.string("header") != q.string("question") && q.string("header") != title) {
                Text(q.string("header"), style = MaterialTheme.typography.note, color = p.muted)
            }
            if (q.string("question").isNotBlank()) Text(q.string("question"), style = MaterialTheme.typography.card, color = p.text, fontWeight = FontWeight.Medium)
            val selected = picked(id)
            if (approval) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    options.filter { it.string("label").isNotBlank() }.forEachIndexed { index, option ->
                        val label = option.string("label")
                        PillButton(
                            label,
                            { put(id, listOf(label)); send() },
                            style = if (index == 0) PillStyle.Primary else PillStyle.Secondary,
                            enabled = !ws.busy && why.isBlank(),
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            } else {
                options.filter { it.string("label").isNotBlank() }.forEach { option ->
                    val label = option.string("label")
                    OptionCard(
                        label, option.string("description"), label in selected,
                        enabled = !ws.busy && why.isBlank(),
                        multiple = q.optBoolean("isMultiple"),
                        description = "选择$label",
                    ) { checked ->
                        if (direct) {
                            // 只有一题、单选、不能自己写时，点选项直接提交。
                            put(id, listOf(label))
                            send()
                        } else {
                            val now = picked(id)
                            put(id, if (q.optBoolean("isMultiple")) (if (checked) now + label else now - label) else listOf(label))
                        }
                    }
                }
                if (q.optBoolean("isOther") || q.optBoolean("isSecret")) {
                    val secret = q.optBoolean("isSecret")
                    // 自己的字：写了就顶掉已点的选项（和网页一样）；密码题不存盘，只留在这一次的界面里。
                    val own = selected.filter { value -> options.none { it.string("label") == value } }.joinToString("\n")
                    TeleplyTextField(
                        own,
                        { text -> put(id, listOfNotNull(text.takeIf(String::isNotBlank))) },
                        "自行填写",
                        singleLine = false,
                        minLines = 1,
                        maxLines = 4,
                        enabled = !ws.busy && why.isBlank(),
                        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
                    )
                }
            }
        }
        if (!approval && !direct) {
            val ready = questions.isNotEmpty() && questions.all { answered(it) }
            PillButton(
                if (ws.busy) "提交中…" else "提交",
                { send() },
                style = PillStyle.Primary,
                enabled = !ws.busy && why.isBlank() && ready,
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (sent && ws.result.isNotBlank()) CardStatus(ws.result)
        if (why.isNotBlank()) Text(why, style = MaterialTheme.typography.note, color = p.muted)
        ws.error?.let { Text(it, style = MaterialTheme.typography.note, color = p.error) }
    }
}

/**
 * Claude's question as its desktop shows it, or else its plan options (web askParts): never both, since the options
 * are the question's own buttons. An option Claude shows as chosen shows chosen here (its `pressed`, null when the
 * computer could not read it; web claude-ui.js): a question of one choice starts with its first, and since Windows
 * dev.23 a tap there goes on by itself; a question of several shows each tap's pick until 提交 (user 10-27). Since
 * dev.24 the PC may hold the question for Claude Code (its hook) and lay it out the same way, a command's or file
 * change's permission too; 下一题 and 提交 have no token until something is ticked.
 */
@Composable
private fun ClaudeCards(raw: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val c = vm.workspace
    val busy = ws.busy && pendingRoute(JSONObject(ws.saved), "claude/choose") != null
    raw.optJSONObject("prompt")?.takeIf { claudeAsks(raw) }?.let { prompt ->
        QuestionCard {
            val progress = prompt.string("progress")
            CardTitle(prompt.string("title").ifBlank { "Claude 想问你" } + if (progress.isNotBlank()) "（$progress）" else "")
            prompt.rows("choices") { it }.forEach { choice ->
                val token = choice.string("token")
                val label = claudeChoiceLabel(choice)
                // A tap clicks the same choice on the computer straight away (web: 正在电脑上点选…).
                OptionCard(label, choice.string("description"), choice.optBoolean("pressed"), enabled = !ws.busy && token.isNotBlank(), description = "选择$label") {
                    c.action("claude/choose", JSONObject().put("token", token), local = claudePress("choice"))
                }
            }
            if (busy) CardStatus("正在电脑上点选…")
            val nav = prompt.rows("nav") { it }
            if (nav.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                nav.forEach { item -> PillButton(item.string("label").ifBlank { item.string("name") }, { c.action("claude/choose", JSONObject().put("token", item.string("token")), local = claudePress("choice")) }, enabled = !ws.busy && item.string("token").isNotBlank(), style = if (item.string("name") in ClaudeGoOn) PillStyle.Primary else PillStyle.Secondary) }
            }
            if (claudeTakesOther(prompt)) Text("要自己写答案的话，请在电脑上点「Other」填写。", style = MaterialTheme.typography.note, color = p.muted)
        }
        return
    }
    val actions = raw.rows("actions") { it }
    if (actions.isNotEmpty()) QuestionCard {
        CardTitle("计划与执行选项")
        actions.forEach { action ->
            PillButton(action.string("label").ifBlank { action.string("name") }, { c.action("claude/choose", JSONObject().put("token", action.string("token")), local = claudePress("choice")) }, enabled = !ws.busy && action.string("token").isNotBlank(), modifier = Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun DeepSeekCards(raw: JSONObject, saved: JSONObject, vm: ReaderViewModel, ws: WorkspaceState) {
    val p = LocalTeleply.current
    val c = vm.workspace
    raw.rows("interactions") { it }.filter { it.string("event") == "approval/request" }.forEach { event ->
        val request = event.optJSONObject("request") ?: JSONObject()
        val waiting = pendingRoute(saved, "deepseek/approval")?.let { it.optJSONObject("body")?.string("event_id") == event.string("eventId") && it.string("status") == "unknown" } == true
        QuestionCard {
            CardTitle("批准这一步吗？", request.string("toolName").ifBlank { null })
            val action = request.string("reason").ifBlank { request.string("displayReason") }
            if (request.string("displayReason").isNotBlank() && request.string("displayReason") != action) Text(request.string("displayReason"), style = MaterialTheme.typography.card, color = p.text)
            if (action.isNotBlank()) CodePanel("要做的操作", action, "复制要做的操作")
            if (waiting) CardStatus("处理结果待核对")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("拒绝", { c.action("deepseek/approval", JSONObject().put("event_id", event.string("eventId")).put("choice", "rejected")) }, enabled = !ws.busy, modifier = Modifier.weight(1f))
                PillButton("仅允许本次", { c.action("deepseek/approval", JSONObject().put("event_id", event.string("eventId")).put("choice", "allowed-once")) }, style = PillStyle.Primary, enabled = !ws.busy, modifier = Modifier.weight(1f))
            }
            Text("仅允许本次操作，下次仍需批准。", style = MaterialTheme.typography.bodySmall, color = p.muted)
        }
    }
    val events = raw.rows("interactions") { it }.filter { it.string("event") == "user-questions/request" }
    val cards = (raw.rows("questions") { it } + events.mapNotNull { it.optJSONObject("request") }).distinctBy { it.string("callId") }
    cards.forEach { card ->
        val id = "deepseek-answers:${card.string("callId")}"
        val answers = runCatching { JSONObject(saved.string(id)) }.getOrDefault(JSONObject())
        val questions = card.rows("questions") { it }
        val waiting = pendingRoute(saved, "deepseek/answer")?.let { it.optJSONObject("body")?.string("call_id") == card.string("callId") && it.string("status") == "unknown" } == true
        QuestionCard {
            CardTitle("DeepSeek 想问你")
            questions.forEach { q ->
                val qid = q.string("id")
                val chosen = answers.strings(qid)
                Text(q.string("question"), style = MaterialTheme.typography.card, color = p.text, fontWeight = FontWeight.Medium)
                q.rows("options") { it }.forEach { option ->
                    val label = option.string("label")
                    OptionCard(label, option.string("description"), label in chosen, enabled = !ws.busy, multiple = q.optBoolean("multiSelect"), description = "选择$label") { on ->
                        c.edit(id, JSONObject(answers.toString()).put(qid, JSONArray(if (q.optBoolean("multiSelect")) (if (on) chosen + label else chosen - label) else listOf(label))).toString())
                    }
                }
                TeleplyTextField(answers.string("custom:$qid"), { c.edit(id, JSONObject(answers.toString()).put("custom:$qid", it).toString()) }, "补充回答（可不填）", singleLine = false, maxLines = 4, enabled = !ws.busy)
            }
            if (waiting) CardStatus("答案结果待核对")
            PillButton(
                "提交答案",
                {
                    val event = events.find { it.optJSONObject("request")?.string("callId") == card.string("callId") }
                    c.action("deepseek/answer", JSONObject().put("call_id", card.string("callId")).put("event_id", event?.string("eventId")).put("answers", JSONArray(questions.map { q -> JSONObject().put("id", q.string("id")).put("selected", JSONArray(answers.strings(q.string("id")))).put("custom", answers.string("custom:${q.string("id")}")) })))
                },
                style = PillStyle.Primary,
                enabled = !ws.busy && questions.isNotEmpty() && questions.all { answers.strings(it.string("id")).isNotEmpty() || answers.string("custom:${it.string("id")}").isNotBlank() },
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Sheets of the conversation page

@Composable
private fun ChatSheetsHost(s: ReaderState, vm: ReaderViewModel, chat: ComposerState, raw: JSONObject, sheets: ChatSheets) {
    val sideChat by vm.sideChat.collectAsStateWithLifecycle()
    if (sideChat.open && sideChat.owner == vm.openKey(s)) SideChatSheet(s, vm, sideChat)
    if (sheets.branches) TeleplySheet("相关对话", { sheets.branches = false }) {
        s.chat?.takeIf { it.parent.isNotBlank() }?.let { child ->
            CardRow("回到主对话", { sheets.branches = false; vm.open(Chat(child.parent, child.parentTitle, app = child.parentApp.ifBlank { s.app })) }, detail = child.parentTitle)
        }
        s.chat?.branches?.forEach { branch ->
            CardRow(branch.title, { sheets.branches = false; vm.open(branch.copy(app = branch.app.ifBlank { s.app }, parentTitle = s.chat.title)) },
                detail = listOf(branchLabel(branch.kind), statusLabel(branch.status), branch.step).filter(String::isNotBlank).joinToString(" · "))
        }
    }
    if (sheets.fork) {
        val requestId = rememberSaveable { java.util.UUID.randomUUID().toString() }
        var prompt by rememberSaveable { mutableStateOf("") }
        TeleplySheet("从这里另开对话", { if (!s.busy) sheets.fork = false }) {
            Text("带着当前进度另开一条对话，不打断主对话。")
            val destination = VoiceDestination(ChatKey(s.scope, s.device?.id.orEmpty(), requestId, s.app),
                s.chat?.title.orEmpty(), s.chat?.folder.orEmpty())
            DraftVoiceField(vm, destination, !s.busy, { prompt }, { prompt = it },
                field = { TeleplyTextField(prompt, { prompt = it }, "问题（可选）", enabled = !s.busy) }) { recording ->
                if (!recording) {
                    Spacer(Modifier.weight(1f))
                    PillButton(if (prompt.isBlank()) "另开对话" else "另开并发送", { vm.fork(requestId, prompt.trim()) },
                        enabled = !s.busy && s.catalog.capsAt(s.app, raw).fork, style = PillStyle.Primary)
                }
            }
            s.error?.let { Text(it) }
        }
    }
    if (sheets.search) SearchSheet(s, vm) { sheets.search = false }
    if (sheets.pending) PendingSheet(chat, vm) { sheets.pending = false }
    if (sheets.prompts) PromptLibrarySheet(vm) { sheets.prompts = false }
    if (sheets.usage) UsageSheet(vm) { sheets.usage = false }
    if (sheets.confirmCompact) {
        val targetKey = chat.key
        val runtime = runtimeOf(s, raw)
        val percent = runtimeContextPercent(runtime)
        CompactConfirmDialog(
            percent = percent,
            onConfirm = {
                sheets.confirmCompact = false
                vm.composer.runCodexCommand("/compact", expectedKey = targetKey, clearMatchingDraft = false)
            },
            onDismiss = { sheets.confirmCompact = false },
        )
    }
    sheets.select?.let { message -> SelectTextSheet(message) { sheets.select = null } }
}

/** 16.9万 for 169,421: from ten thousand on, in 万 with one decimal (spec 0.4 §4.3). */
fun wan(n: Long): String = if (n < 10_000) "$n" else "%.1f".format(Locale.ROOT, n / 10_000.0).removeSuffix(".0") + "万"

/**
 * 会话状态 (spec 0.4 §4.3): a glass panel from the ring. Context first, as one big number with a bar and the token
 * counts; then model and effort as two tiles; then one line saying where the numbers come from and how fresh they
 * are. The same facts as the web sheet, read live while the panel is open.
 */
@Composable
private fun MenuScope.RuntimePanel(vm: ReaderViewModel, sheets: ChatSheets) {
    val p = LocalTeleply.current
    val s by vm.state.collectAsStateWithLifecycle()
    val chat by vm.composer.state.collectAsStateWithLifecycle()
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val raw = remember(chat.control.raw) { runCatching { JSONObject(chat.control.raw) }.getOrDefault(JSONObject()) }
    val saved = remember(ws.saved) { runCatching { JSONObject(ws.saved) }.getOrDefault(JSONObject()) }
    val runtime = runtimeOf(s, raw) ?: JSONObject()
    val layout = s.catalog.cardLayout(s.app)
    val codexCaps = remember(layout, raw, saved, ws.commands, s.catalog, s.app) {
        if (layout == "codex.v1") resolveCodexMobileCaps(raw, saved, ws.commands, s.catalog.capsAt(s.app, raw), hasCapsNow(raw)) else null
    }
    val unconfirmedCompact = chat.submissions.any { it.action == "command" && it.text.trim() == "/compact" && it.label in listOf("提交中", "送达状态待确认") }
    val feedback = remember(raw, runtime, unconfirmedCompact) { compactFeedback(raw, runtime, unconfirmedCompact) }
    if (runtime.length() == 0 && codexCaps?.canCompact != true && feedback.status == CompactStatus.Idle) {
        MenuHint("这个会话还没有可显示的状态。")
        return
    }
    val state = runtime.string("context_state")
    val percent = feedback.percent
    val ink = if ((percent ?: 0) >= 80) p.amber else p.text
    val used = runtime.optLong("used_tokens")
    val window = runtime.optLong("context_window")
    val counts = if (used > 0 && window > 0) "已用${wan(used)} · 窗口${wan(window)}" else null
    Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, top = 12.dp, bottom = 10.dp)) {
        Column(Modifier.semantics(mergeDescendants = true) {
            contentDescription = (if (percent != null) "上下文已用约 $percent%" else "上下文${contextText(state)}") + (counts?.let { "，" + it.replace(" · ", "，") } ?: "")
        }) {
            Row(verticalAlignment = Alignment.Bottom) {
                if (percent != null) {
                    Text("$percent", style = TextStyle(fontSize = 32.sp, lineHeight = 34.sp, fontWeight = FontWeight.SemiBold), color = ink)
                    Text("%", style = TextStyle(fontSize = 18.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold), color = ink, modifier = Modifier.padding(start = 1.dp, bottom = 3.dp))
                } else {
                    Text(contextText(state), style = TextStyle(fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold), color = p.muted)
                }
                Text("上下文", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(start = 8.dp, bottom = 5.dp))
                if (feedback.status == CompactStatus.Compacting) {
                    Spacer(Modifier.width(8.dp))
                    CircularProgressIndicator(Modifier.padding(bottom = 4.dp).size(14.dp), color = p.accent, strokeWidth = 2.dp, trackColor = Color.Transparent)
                }
            }
            if (percent != null) {
                Box(Modifier.padding(top = 10.dp).fillMaxWidth().height(6.dp).clip(CircleShape).background(p.glassTrack)) {
                    Box(Modifier.fillMaxWidth(percent / 100f).fillMaxHeight().clip(CircleShape).background(if (percent >= 80) p.amber else p.accent))
                }
            }
            if (counts != null) Text(counts, style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(top = 8.dp))
            if (feedback.status != CompactStatus.Idle) {
                val noteColor = when (feedback.status) {
                    CompactStatus.Compacting, CompactStatus.Succeeded -> p.accent
                    CompactStatus.Unconfirmed -> p.amber
                    CompactStatus.Failed -> p.error
                    CompactStatus.Idle -> p.muted
                }
                Text(feedback.detail, style = MaterialTheme.typography.note, color = noteColor, modifier = Modifier.padding(top = 6.dp))
            }
        }
        if (runtime.length() > 0) {
            Row(Modifier.fillMaxWidth().padding(top = 14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val effort = runtime.string("effort")
                val effortText = when {
                    effort.isBlank() -> "暂无"
                    effort == "persistent" -> "∞ 持续"
                    else -> effortName(effort)
                }
                RuntimeTile("模型", modelLabel(s.app, raw, runtime.string("model"), s.catalog), null, Modifier.weight(1f))
                RuntimeTile("推理强度", effortText, effort.takeIf { it.isNotBlank() && effortText != it }, Modifier.weight(1f))
            }
            val seconds = maxOf(runtime.optLong("model_time"), runtime.optLong("usage_time"))
            val ago = if (seconds > 0) agoLabel(if (seconds > 10_000_000_000L) seconds else seconds * 1000) else ""
            val fresh = when {
                ago.isBlank() -> null
                ago == "刚刚" -> "刚刚更新"
                ago.endsWith("前") -> "${ago}更新"
                else -> "$ago 更新"
            }
            val footer = listOfNotNull(if (layout == "claude.v1") "来自电脑上的 Claude" else "来自会话记录", fresh, if (percent != null) "比例是估算值" else null).joinToString(" · ")
            Text(footer, style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp), color = p.muted, modifier = Modifier.padding(top = 12.dp))
        }
    }
    if (codexCaps != null && codexCaps.canCompact) {
        MenuDivider()
        val canTrigger = chat.control.available && !chat.control.running && !codexCaps.compacting && !chat.submitting && !unconfirmedCompact
        MenuRow(
            text = if (codexCaps.compacting) "正在压缩上下文…" else "压缩上下文",
            onClick = { sheets.confirmCompact = true },
            icon = TeleplyIcons.Refresh,
            detail = when {
                codexCaps.compacting -> "等待电脑完成压缩"
                unconfirmedCompact -> "上次压缩未确认，请先核对"
                chat.control.running -> "等当前轮次结束后可压缩"
                else -> "整理较早对话，保留草稿和附件"
            },
            enabled = canTrigger,
        )
    }
}

private fun contextText(state: String) = when (state) {
    "waiting" -> "等待更新"
    "partial" -> "数据不全"
    else -> "暂无数据"
}

/** The model's display name: Claude's desktop label, Codex's catalog name, otherwise the id. */
private fun modelLabel(app: String, raw: JSONObject, id: String, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): String {
    if (catalog.cardLayout(app) == "claude.v1") raw.string("model_label").takeIf { it.isNotBlank() }?.let { return it }
    val named = raw.optJSONObject("catalog")?.rows("models") { it }?.firstOrNull { it.string("id") == id }?.string("name")
    return named?.ifBlank { null } ?: id.ifBlank { "暂无" }
}

@Composable
private fun RuntimeTile(label: String, value: String, original: String?, modifier: Modifier) {
    val p = LocalTeleply.current
    Column(modifier.clip(RoundedCornerShape(14.dp)).background(p.glassFill).padding(horizontal = 12.dp, vertical = 10.dp).semantics(mergeDescendants = true) { }) {
        Text(label, style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp), color = p.muted)
        Row(Modifier.padding(top = 2.dp), verticalAlignment = Alignment.Bottom) {
            Text(value, style = MaterialTheme.typography.titleSmall.copy(fontSize = 15.sp, fontWeight = FontWeight.SemiBold), color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            if (original != null) Text(original, style = MaterialTheme.typography.labelSmall, color = p.muted, maxLines = 1, modifier = Modifier.padding(start = 4.dp, bottom = 1.dp))
        }
    }
}

@Composable
private fun SearchSheet(s: ReaderState, vm: ReaderViewModel, onDismiss: () -> Unit) {
    val p = LocalTeleply.current
    var query by rememberSaveable { mutableStateOf(s.searchQuery) }
    TeleplySheet("查找消息", onDismiss) {
        TeleplyTextField(query, { query = it }, "消息关键词")
        PillButton("查找", { vm.searchHistory(query) }, style = PillStyle.Primary, enabled = !s.busy && query.isNotBlank(), modifier = Modifier.fillMaxWidth())
        if (s.searched) {
            if (s.hits.isEmpty()) Text("没有找到匹配的消息", style = MaterialTheme.typography.note, color = p.muted)
            else CardSection {
                s.hits.forEachIndexed { index, hit ->
                    if (index > 0) CardDivider()
                    CardRow(hit.text, { onDismiss(); vm.jump(hit) }, detail = if (hit.role == "user") "你" else sourceName(s.app, s.catalog))
                }
            }
            if (s.hitMore) PillButton("更多结果", { vm.searchHistory(s.searchQuery, true) }, enabled = !s.busy, style = PillStyle.Text)
        }
    }
}

@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun PendingSheet(chat: ComposerState, vm: ReaderViewModel, onDismiss: () -> Unit) {
    val p = LocalTeleply.current
    val rows = chat.submissions.filter { it.label in listOf("提交中", "送达状态待确认", "已接收", "已排队", MissingLabel) }
    TeleplySheet("待核对发送记录", onDismiss, trailing = "${rows.size} 条") {
        InfoNote("核对电脑是否收到消息，不会重发。")
        if (chat.checkNote.isNotBlank()) Text(chat.checkNote, style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        if (rows.isEmpty()) Text("没有待核对的记录", style = MaterialTheme.typography.note, color = p.muted)
        rows.forEach { record ->
            val missing = record.label == MissingLabel
            val checking = chat.checking == record.request
            val unknown = !missing && record.label == "送达状态待确认" &&
                runCatching { JSONObject(record.body).optBoolean(ReceiptUnknownKey) }.getOrDefault(false)
            var confirming by remember(record.request) { mutableStateOf(false) }
            QuestionCard {
                Text(record.label, style = MaterialTheme.typography.labelLarge, color = if (record.label == "送达状态待确认" || missing) p.amber else p.text)
                Text(record.text, style = MaterialTheme.typography.card, color = p.text, maxLines = 4, overflow = TextOverflow.Ellipsis)
                if (unknown) Text("电脑查不到这条的记录，可能没收到。", style = MaterialTheme.typography.note, color = p.muted)
                androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(if (checking) "核对中…" else "核对状态", { vm.composer.check(record) }, enabled = !chat.submitting && !checking)
                    if (missing) PillButton("重发", { vm.composer.resend(record) }, enabled = !chat.submitting && chat.control.available, style = PillStyle.Text)
                    if (missing || unknown) PillButton("恢复草稿", { vm.composer.restoreAndRemove(record) }, enabled = chat.draft.isBlank() && !chat.submitting, style = PillStyle.Text)
                    if (!missing && !unknown && record.action == "send") {
                        PillButton("恢复提交快照", { vm.composer.restore(record) }, enabled = chat.draft.isBlank() && !chat.submitting, style = PillStyle.Text)
                    }
                    if (missing) PillButton("移除", { vm.composer.dismiss(record) }, enabled = !chat.submitting, style = PillStyle.Text)
                    if (!missing && record.label == "送达状态待确认") PillButton("移除", { confirming = true }, enabled = !chat.submitting, style = PillStyle.Text)
                }
                if (!chat.draft.isBlank() && (missing || unknown)) {
                    Text("输入框里有字，先清空才能恢复", style = MaterialTheme.typography.note, color = p.muted)
                }
            }
            if (confirming) RemovePendingDialog(onConfirm = { confirming = false; vm.composer.dismiss(record) }, onDismiss = { confirming = false })
        }
    }
}

/** 选择文字 (web #readerSheet): 17sp reading text the system selection handles can pick from, plus 复制全部. */
@Composable
private fun SelectTextSheet(message: Message, onDismiss: () -> Unit) {
    val clipboard = LocalClipboardManager.current
    TeleplySheet("选择文字", onDismiss) {
        Markdown(message.text, Modifier.fillMaxWidth(), selectable = true, reader = true, files = message.files, notes = message.fileNotes)
        PillButton("复制全部", { clipboard.setText(AnnotatedString(message.text)); onDismiss() }, style = PillStyle.Primary, modifier = Modifier.fillMaxWidth())
    }
}

private const val PromptKey = "lbr_prompt_library"

private fun loadPrompts(context: Context): List<Pair<String, String>> = runCatching {
    val array = JSONArray(context.getSharedPreferences("teleply_ui", Context.MODE_PRIVATE).getString(PromptKey, "[]"))
    (0 until array.length()).map { array.getJSONObject(it).let { j -> j.string("name") to j.string("text") } }
}.getOrDefault(emptyList())

private fun savePrompts(context: Context, items: List<Pair<String, String>>) {
    val array = JSONArray(items.map { (name, text) -> JSONObject().put("name", name).put("text", text) })
    context.getSharedPreferences("teleply_ui", Context.MODE_PRIVATE).edit().putString(PromptKey, array.toString()).apply()
}

/** 常用提示语 (web prompt library): insert into the draft; add, edit and delete. Kept on this phone only. */
@Composable
private fun PromptLibrarySheet(vm: ReaderViewModel, onDismiss: () -> Unit) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    var items by remember { mutableStateOf(loadPrompts(context)) }
    var editing by remember { mutableStateOf<Int?>(null) }
    var name by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var removing by remember { mutableStateOf<Int?>(null) }
    TeleplySheet("常用提示语", onDismiss) {
        if (items.isEmpty() && editing == null) Text("添加后，写消息时可直接插入提示语。", style = MaterialTheme.typography.note, color = p.muted)
        if (editing == null) {
            items.forEachIndexed { index, (title, body) ->
                QuestionCard {
                    Text(title, style = MaterialTheme.typography.titleSmall, color = p.text)
                    Text(body, style = MaterialTheme.typography.bodyMedium, color = p.muted, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PillButton("插入", {
                            val current = vm.composer.state.value.draft
                            vm.composer.replaceDraft(if (current.isBlank()) body else current.trimEnd() + "\n" + body)
                            onDismiss()
                        }, style = PillStyle.Primary)
                        PillButton("编辑", { editing = index; name = title; text = body })
                        PillButton("删除", { removing = index }, style = PillStyle.Text)
                    }
                }
            }
            PillButton("添加提示语", { editing = -1; name = ""; text = "" }, leading = TeleplyIcons.Plus, modifier = Modifier.fillMaxWidth())
        } else {
            TeleplyTextField(name, { name = it }, "名称")
            TeleplyTextField(text, { text = it }, "内容", singleLine = false, minLines = 3, maxLines = 8)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("保存", {
                    val index = editing ?: -1
                    items = if (index >= 0) items.toMutableList().also { it[index] = name.trim() to text } else items + (name.trim() to text)
                    savePrompts(context, items)
                    editing = null
                }, style = PillStyle.Primary, enabled = name.isNotBlank() && text.isNotBlank())
                PillButton("取消", { editing = null })
            }
        }
    }
    removing?.let { index ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("删除这条提示语？") },
            text = { Text("「${items.getOrNull(index)?.first.orEmpty()}」会从这台手机上删除。") },
            confirmButton = { TextButton(onClick = { items = items.filterIndexed { i, _ -> i != index }; savePrompts(context, items); removing = null }) { Text("删除", color = p.error) } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("取消") } },
        )
    }
}
