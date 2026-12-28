package com.pocketagentdesk.teleply

import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

@Composable
internal fun readingLabel(zh: String, en: String): String =
    if (LocalConfiguration.current.locales[0].language == "zh") zh else en

internal val LocalReadingTouch = staticCompositionLocalOf { mutableStateOf<Pair<Long, Offset>?>(null) }

@Composable
internal fun CancelOnOutsideTouch(touch: State<Pair<Long, Offset>?>, armed: String?, bounds: Map<String, Rect>, cancel: () -> Unit) {
    if (armed != null) {
        val first = remember(armed) { touch.value }
        val latest = touch.value
        if (latest != null && latest != first && bounds[armed]?.contains(latest.second) != true) SideEffect(cancel)
    }
}

internal fun readingPalette(p: TeleplyPalette): TeleplyPalette {
    val paper = if (p.dark) Color.Black else Color.White
    val ink = if (p.dark) Color(0xFFF3F0EB) else Color(0xFF121214)
    val panel = if (p.dark) Color(0xFF242321) else Color(0xFFF1F0ED)
    return p.copy(page = paper, text = ink, accent = ink, onAccent = paper, panel = panel, control = panel,
        muted = if (p.dark) Color(0xFFABA69F) else Color(0xFF706C66), tray = panel,
        bubble = panel, bubbleEdge = Color.Transparent, onBubble = ink, selected = panel, onSelected = ink)
}

/** The same list stays mounted, including its scroll anchor, while the right pane moves under it. */
@Composable
internal fun ReadingFrame(s: ReaderState, vm: ReaderViewModel, rec: DeskRecord?, sheets: ChatSheets,
                          editable: Boolean, actions: @Composable () -> Unit = {}, content: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val touch = remember { mutableStateOf<Pair<Long, Offset>?>(null) }
    var origin by remember { mutableStateOf(Offset.Zero) }
    val focus = LocalFocusManager.current
    CompositionLocalProvider(LocalReadingTouch provides touch) {
        BoxWithConstraints(Modifier.fillMaxSize().background(p.panel).onGloballyPositioned { origin = it.positionInWindow() }
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(false, PointerEventPass.Initial)
                    touch.value = down.uptimeMillis to (origin + down.position)
                }
            }) {
            val width = (maxWidth - 64.dp).coerceIn(1.dp, 440.dp)
            val density = LocalDensity.current
            val distance = with(density) { width.toPx() }
            val insets = WindowInsets.systemGestures
            val left = insets.getLeft(density, androidx.compose.ui.unit.LayoutDirection.Ltr)
            val right = insets.getRight(density, androidx.compose.ui.unit.LayoutDirection.Ltr)
            var drag by remember(sheets, distance) { mutableStateOf(false) }
            var offset by remember(sheets, distance) { mutableFloatStateOf(0f) }
            val open = sheets.details
            val available = rec != null || s.chat != null && !isNewPage(s.chat)
            LaunchedEffect(open, drag, distance, available) {
                if (!available) sheets.details = false
                if (drag) return@LaunchedEffect
                if (open) focus.clearFocus()
                val end = if (open && available) distance else 0f
                if (!android.animation.ValueAnimator.areAnimatorsEnabled()) offset = end
                else if (offset != end) animate(offset, end, animationSpec = spring(0.94f, 340f)) { value, _ -> offset = value }
            }
            val gestures = if (!available) Modifier else Modifier.pointerInput(sheets, distance, left, right) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (down.position.x < left || down.position.x > size.width - right) return@awaitEachGesture
                    val wasOpen = sheets.details
                    val velocity = VelocityTracker()
                    velocity.addPosition(down.uptimeMillis, down.position)
                    var over = 0f
                    val start = awaitHorizontalTouchSlopOrCancellation(down.id) { change, delta ->
                        if ((delta < 0) != wasOpen) {
                            change.consume()
                            over = delta
                        }
                    } ?: return@awaitEachGesture
                    drag = true
                    try {
                        offset = (offset - over).coerceIn(0f, distance)
                        val ended = horizontalDrag(start.id) { change ->
                            velocity.addPosition(change.uptimeMillis, change.position)
                            offset = (offset - change.positionChange().x).coerceIn(0f, distance)
                            change.consume()
                        }
                        val speed = velocity.calculateVelocity().x
                        if (ended) sheets.details = when {
                            speed < -700.dp.toPx() -> true
                            speed > 700.dp.toPx() -> false
                            else -> offset > distance * (if (wasOpen) 0.6f else 0.4f)
                        }
                    } finally { drag = false }
                }
            }
            Box(Modifier.fillMaxSize().then(gestures)) {
                if (available && (open || offset > 0f)) {
                    Box(Modifier.align(Alignment.CenterEnd).width(width).fillMaxHeight()
                        .then(if (open) Modifier else Modifier.clearAndSetSemantics {})) {
                        if (rec != null) ReadingDetails(s, vm, rec, sheets, editable, actions)
                        else HomeReadingInfo(s, vm, sheets, actions)
                    }
                }
                Box(Modifier.fillMaxSize().absoluteOffset { IntOffset(-offset.roundToInt(), 0) }
                    .then(if (offset > 0f) Modifier.clip(RoundedCornerShape(topEnd = 40.dp, bottomEnd = 40.dp)) else Modifier)) {
                    Box(Modifier.fillMaxSize().then(if (open) Modifier.clearAndSetSemantics {} else Modifier)) { content() }
                    if (open) Box(Modifier.fillMaxSize().background(p.page.copy(alpha = .56f))
                        .clickable(onClickLabel = readingLabel("关闭详情", "Close details")) { sheets.details = false })
                }
            }
            BackHandler(enabled = open) { sheets.details = false }
        }
    }
}

@Composable
private fun ReadingDetails(s: ReaderState, vm: ReaderViewModel, rec: DeskRecord, sheets: ChatSheets, editable: Boolean, actions: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val state by vm.desk.state.collectAsState()
    val row = state.book.rows["thread:" + rec.key] ?: state.book.rows.values.find { r -> r.items.any { it.key == rec.key } }
    val item = row?.items?.find { it.key == rec.key }
    val title = rec.title.ifBlank { item?.title.orEmpty().ifBlank { s.chat?.title.orEmpty() } }
    val menu = state.menus[rec.key]
    val model = menu?.models?.find { it.value == rec.pick("model")?.value }
    val allowed = editable && !state.down && !rec.unverified && !rec.stopUnconfirmed
    val label = readingLabel("对话详情", "Conversation details")
    val chat = s.chat
    var rename by remember { mutableStateOf(false) }
    var models by remember { mutableStateOf(false) }
    LaunchedEffect(rec.key) { vm.desk.askChoices(rec.key) }
    Column(Modifier.fillMaxSize().testTag("reading-details").semantics { paneTitle = label }
        .windowInsetsPadding(WindowInsets.safeDrawing).padding(horizontal = 18.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            HomeLogo(rec.app, 20.dp)
            Spacer(Modifier.width(6.dp))
            Text(title, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.chatTitle, color = p.text)
            actions()
            TeleplyIconButton(TeleplyIcons.Close, readingLabel("关闭详情", "Close details"), { sheets.details = false })
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(top = 18.dp)) {
            DetailLine(TeleplyIcons.Folder, rec.folder.ifBlank { item?.folder.orEmpty().ifBlank { chat?.folder.orEmpty().ifBlank { rec.cwd } } })
            val name = rec.pick("model")?.label ?: item?.model.orEmpty()
            val effort = rec.pick("effort")?.label ?: item?.effort.orEmpty()
            DetailLine(TeleplyIcons.Skill, listOf(name, effort).filter { it.isNotEmpty() }.joinToString("  "),
                click = if (allowed && !menu?.models.isNullOrEmpty()) ({ models = !models }) else null)
            if (models && menu != null && allowed) for (m in menu.models) {
                DetailLine(if (m == model) TeleplyIcons.Check else TeleplyIcons.Skill, m.label) {
                    models = false
                    if (m != model) vm.onDesk { set(rec.key, menu.whole(m, rec.pick("effort")?.value, rec.pick("speed")?.value)).await() }
                }
            }
            if (model != null && allowed) {
                DetailSlider(vm, rec, "effort", model.efforts)
                if (model.speeds.size > 1) {
                    val speed = rec.pick("speed")?.value ?: PlainSpeed
                    val current = model.speeds.indexOfFirst { it.value == speed }
                    val next = model.speeds[(current + 1) % model.speeds.size]
                    val text = readingLabel("速度", "Speed") + "  " + (model.speeds.getOrNull(current)?.label ?: speed)
                    DetailLine(TeleplyIcons.Spark, text, click = { vm.onDesk { set(rec.key, mapOf("speed" to DeskPick(next.value, next.label))).await() } },
                        active = speed != PlainSpeed)
                }
            }
            DetailLine(TeleplyIcons.Settings, rec.pick("permission")?.label.orEmpty())
            if (allowed) DetailSlider(vm, rec, "permission", menu?.permissions.orEmpty())
            val from = rec.started.takeIf { it > 0 } ?: item?.created ?: 0L
            val to = if (rec.active) 0L else rec.ended.takeIf { it > 0 } ?: item?.at ?: 0L
            val format = java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.SHORT, java.text.DateFormat.SHORT)
            DetailLine(TeleplyIcons.Clock, listOf(from, to).filter { it > 0 }.distinct().map { format.format(java.util.Date(it)) }.joinToString(" – "))
            ReadingSubtasks(s, vm, sheets, chat ?: Chat(rec.id, title, app = rec.app), state)
            val files = rec.made.sumOf { if (it.more) it.count else 1 }
            DetailLine(TeleplyIcons.File, readingLabel("对话文件", "Files") + if (files > 0) "  $files" else "") {
                sheets.details = false
                vm.workspace.panel("files")
            }
            if (!item?.oldNames.isNullOrEmpty()) DetailLine(TeleplyIcons.Text, readingLabel("旧名字", "Previous names") + "  " + item!!.oldNames.joinToString(" · "))
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (row != null && row.id == "thread:" + rec.key) {
                TeleplyIconButton(TeleplyIcons.Project, if (row.pinned) readingLabel("取消置顶", "Unpin") else readingLabel("置顶", "Pin"),
                    { vm.onDesk { pin(row.id, !row.pinned) } }, enabled = !state.down, tint = if (row.pinned) ReadingGold else p.text)
            }
            if (chat != null && chat.kind.isBlank() && s.catalog.can(s.app) { it.rename }) {
                TeleplyIconButton(TeleplyIcons.Pencil, readingLabel("改名", "Rename"), { rename = true }, enabled = !state.down)
            }
            Spacer(Modifier.weight(1f))
            if (chat != null && chat.kind.isBlank() && s.catalog.can(s.app) { it.archive }) {
                TeleplyIconButton(TeleplyIcons.Archive, readingLabel("归档", "Archive"), {
                    if (vm.openKey(vm.state.value) == vm.openKey(s)) {
                        vm.archive(chat, s.visit)
                        if (rec.key in vm.state.value.hidden) vm.back()
                    }
                }, enabled = !rec.active && allowed)
            }
        }
    }
    if (rename) {
        var draft by remember { mutableStateOf(title) }
        AlertDialog(onDismissRequest = { rename = false }, text = {
            TeleplyTextField(draft, { draft = it }, readingLabel("对话名称", "Chat name"), singleLine = true)
        }, confirmButton = {
            TextButton(enabled = chatRenameTitle(draft) != null, onClick = {
                rename = false
                chatRenameTitle(draft)?.let { vm.onDesk { name(if (row?.id?.startsWith("thread:") == true) "thread:" + rec.key else rec.key, it) } }
            }) { Text(readingLabel("保存", "Save")) }
        }, dismissButton = { TextButton(onClick = { rename = false }) { Text(readingLabel("取消", "Cancel")) } })
    }
}

@Composable
private fun DetailLine(icon: ImageVector, text: String, active: Boolean = false, click: (() -> Unit)? = null) {
    if (text.isBlank()) return
    val p = LocalTeleply.current
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
        .then(if (click != null) Modifier.clickable(role = Role.Button, onClick = click) else Modifier),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(icon, null, Modifier.size(19.dp), tint = if (active) ReadingGold else p.muted)
        Text(text, color = p.text, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        if (click != null) Icon(TeleplyIcons.ChevronRight, null, Modifier.size(16.dp), tint = p.muted)
    }
}

@Composable
private fun DetailSlider(vm: ReaderViewModel, rec: DeskRecord, what: String, values: List<DeskValue>) {
    if (values.size < 2) return
    val current = values.indexOfFirst { it.value == rec.pick(what)?.value }
    if (current < 0) return
    val p = LocalTeleply.current
    val effort = what == "effort"
    val title = if (effort) readingLabel("强度", "Effort") else readingLabel("权限", "Permission")
    var index by remember(what, current, values) { mutableIntStateOf(current) }
    var armed by remember(what, current, values) { mutableLongStateOf(0L) }
    val bounds = remember { mutableMapOf<String, Rect>() }
    fun selected() = values[index]
    val pick = selected()
    fun commit() {
        val choice = selected()
        if (index != current) vm.onDesk { set(rec.key, mapOf(what to DeskPick(choice.value, choice.label)), confirmed = choice.danger).await() }
        index = current
        armed = 0L
    }
    fun reset() { armed = 0L; index = current }
    LaunchedEffect(armed) { if (armed != 0L) { delay(4000); reset() } }
    CancelOnOutsideTouch(LocalReadingTouch.current, what.takeIf { armed != 0L }, bounds, ::reset)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        if (effort) {
            val speed = rec.pick("speed")?.value ?: PlainSpeed
            key(rec.key, rec.pick("model")?.value, values) {
                ChampagneRail(
                    values.map { it.label }, index, title, enabled = true,
                    ultra = pick.value.equals("ultra", true) || pick.label.equals("ultra", true),
                    fast = speed == "fast" || speed == "priority",
                    goal = pick.value == "persistent", modifier = Modifier.weight(1f).testTag("reading-" + what)
                ) { target ->
                    index = target
                    if (selected().danger && index != current) armed = SystemClock.uptimeMillis() else commit()
                }
            }
        } else Slider(index.toFloat(), { index = it.roundToInt(); armed = 0L },
            modifier = Modifier.weight(1f).testTag("reading-" + what).semantics {
                contentDescription = title
                stateDescription = pick.label
            }, valueRange = 0f..values.lastIndex.toFloat(), steps = values.size - 2,
            colors = SliderDefaults.colors(activeTrackColor = p.muted,
                inactiveTrackColor = p.line, thumbColor = p.text),
            onValueChangeFinished = {
                if (selected().danger && index != current) armed = SystemClock.uptimeMillis() else commit()
            })
        if (index != current) Text(pick.label, color = if (pick.danger) p.error else p.text, modifier = Modifier.widthIn(max = 110.dp))
        if (armed != 0L) TeleplyIconButton(TeleplyIcons.Check, readingLabel("确认", "Confirm") + " " + pick.label, {
            if (SystemClock.uptimeMillis() - armed < 4000) commit() else reset()
        }, Modifier.onGloballyPositioned { bounds[what] = it.boundsInWindow() }, tint = p.page, container = p.text)
    }
}
