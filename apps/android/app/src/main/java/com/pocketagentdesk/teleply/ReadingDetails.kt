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
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Date
import java.util.Locale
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

/** The app's colours in the tones of the main page: ink, warm greys and gold where the older pages have slate, blue and orange. */
internal fun readingPalette(p: TeleplyPalette): TeleplyPalette {
    val paper = if (p.dark) Color.Black else Color.White
    val ink = if (p.dark) Color(0xFFF3F0EB) else Color(0xFF121214)
    val panel = if (p.dark) Color(0xFF242321) else Color(0xFFF1F0ED)
    return p.copy(page = paper, text = ink, accent = ink, onAccent = paper, panel = panel, control = panel,
        muted = if (p.dark) Color(0xFFABA69F) else Color(0xFF706C66), tray = panel,
        bubble = panel, bubbleEdge = Color.Transparent, onBubble = ink, selected = panel, onSelected = ink,
        line = p.ink.track, askDot = HomeGold, pressed = if (p.dark) Color(0xFF33312E) else Color(0xFFE9E7E1),
        scrim = if (p.dark) p.scrim else Color(0x38000000))
}

/** The same tones for what stands beside those pages: the reading page, the panel for a new conversation, the menus. */
@Composable
internal fun HomeColours(content: @Composable () -> Unit) {
    val app = LocalTeleply.current
    val warm = remember(app) { readingPalette(app) }
    CompositionLocalProvider(LocalTeleply provides warm, LocalContentColor provides warm.text, content = content)
}

/** The same list stays mounted, including its scroll anchor, while the right pane moves under it. */
@Composable
internal fun ReadingFrame(s: ReaderState, vm: ReaderViewModel, rec: DeskRecord?, sheets: ChatSheets,
                          editable: Boolean, home: HomeState? = null,
                          actions: @Composable () -> Unit = {}, content: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val touch = remember { mutableStateOf<Pair<Long, Offset>?>(null) }
    var origin by remember { mutableStateOf(Offset.Zero) }
    val focus = LocalFocusManager.current
    CompositionLocalProvider(LocalReadingTouch provides touch) {
        BoxWithConstraints(Modifier.fillMaxSize().background(p.ink.under).onGloballyPositioned { origin = it.positionInWindow() }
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
            val still = rememberReducedMotion()
            val part by remember(sheets, distance) { derivedStateOf { (offset / distance).coerceIn(0f, 1f) } }
            val visible by remember(sheets, distance) { derivedStateOf { part > 0f } }
            LaunchedEffect(open, drag, distance, available, still) {
                if (!available) sheets.details = false
                if (drag) return@LaunchedEffect
                if (open) focus.clearFocus()
                val end = if (open && available) distance else 0f
                if (still || !android.animation.ValueAnimator.areAnimatorsEnabled()) offset = end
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
                if (available && (open || visible)) {
                    Box(Modifier.align(Alignment.CenterEnd).width(width).fillMaxHeight()
                        .graphicsLayer { translationX = (1f - part) * 40.dp.toPx() }
                        .then(if (open) Modifier else Modifier.clearAndSetSemantics {})) {
                        ReadingWindow(s, vm, rec, sheets, editable, home, actions)
                    }
                }
                Box(Modifier.fillMaxSize().absoluteOffset { IntOffset(-offset.roundToInt(), 0) }.graphicsLayer {
                    val radius = 46.dp * part
                    shape = RoundedCornerShape(topEnd = radius, bottomEnd = radius)
                    clip = part > 0f
                }) {
                    Box(Modifier.fillMaxSize().then(if (open) Modifier.clearAndSetSemantics {} else Modifier)) { content() }
                    if (visible) Box(Modifier.matchParentSize().drawBehind { drawRect(p.ink.paper, alpha = .55f * part) })
                    if (open) Box(Modifier.matchParentSize().semantics { contentDescription = homeText("关闭详情", "Close details") }
                        .clickable(remember { MutableInteractionSource() }, indication = null) { sheets.details = false })
                }
            }
            BackHandler(enabled = open) { sheets.details = false }
        }
    }
}

/** The one sign a conversation gets in the window; one that is quiet is done. */
internal fun readingMark(state: String, rec: DeskRecord?, down: Boolean): StateMark = when {
    rec?.unverified == true || rec?.stopUnconfirmed == true || down && (state == "running" || state == "waiting") -> StateMark.Checking
    rec?.stopping == true -> StateMark.Stopping
    state == "waiting" -> StateMark.Waiting
    state == "running" -> StateMark.Running
    state == "failed" -> StateMark.Failed
    state == "stopped" -> StateMark.Stopped
    else -> StateMark.Done
}

internal fun DeskRecord?.readingPart() = this?.plan?.count?.takeIf { it.total > 0 }?.let {
    (it.done.toFloat() / it.total).coerceIn(0f, 1f)
}

/** 12月28日 14:20–19:41: a day once, today's not at all; only the beginning while it goes on. */
internal fun readingSpan(from: Long, to: Long, now: Long, zone: ZoneId, chinese: Boolean, clock: (Long) -> String): String {
    fun day(time: Long) = Instant.ofEpochMilli(time).atZone(zone).toLocalDate()
    val format = DateTimeFormatter.ofPattern(if (chinese) "M月d日" else "MMM d", Locale.ENGLISH)
    fun stamp(time: Long) = if (day(time) == day(now)) clock(time) else format.format(day(time)) + " " + clock(time)
    return when {
        from <= 0 -> if (to <= 0) "" else stamp(to)
        to <= 0 || to == from -> stamp(from)
        else -> stamp(from) + "–" + if (day(from) == day(to)) clock(to) else stamp(to)
    }
}

@Composable
private fun ReadingWindow(s: ReaderState, vm: ReaderViewModel, rec: DeskRecord?, sheets: ChatSheets, editable: Boolean,
                          home: HomeState?, actions: @Composable () -> Unit) {
    val p = LocalTeleply.current
    val ink = p.ink
    val state by vm.desk.state.collectAsState()
    val row = rec?.let { record ->
        state.book.rows["thread:" + record.key] ?: state.book.rows.values.find { r -> r.items.any { it.key == record.key } }
    }
    val item = row?.items?.find { it.key == rec?.key }
    val title = rec?.title.orEmpty().ifBlank { item?.title.orEmpty().ifBlank { s.chat?.title.orEmpty() } }
    val chat = s.chat ?: rec?.let { Chat(it.id, title, app = it.app) } ?: return
    val allowed = editable && !state.down && rec != null && !rec.unverified && !rec.stopUnconfirmed
    val label = readingLabel("对话详情", "Conversation details")
    val foot = homeFoot()
    var rename by remember { mutableStateOf(false) }
    LaunchedEffect(rec?.key) { if (rec != null) vm.desk.askChoices(rec.key) }
    Box(Modifier.fillMaxSize().testTag("reading-details").semantics { paneTitle = label }.statusBarsPadding()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = foot + 77.dp)) {
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) { HomeLogo(rec?.app ?: s.app, 20.dp) }
                Spacer(Modifier.width(12.dp))
                Text(title, Modifier.weight(1f).semantics { heading() }, color = ink.text, fontSize = 18.sp, lineHeight = 24.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.width(2.dp))
                Box(Modifier.offset(x = 6.dp)) { actions() }
            }
            WindowStatus(s, vm, sheets, chat, rec, item, state.down)
            val folder = if (rec == null) chat.folder.ifBlank {
                runCatching { org.json.JSONObject(s.runtime).string("folder") }.getOrDefault("")
            } else rec.folder.ifBlank { item?.folder.orEmpty().ifBlank { chat.folder.ifBlank { rec.cwd } } }
            if (folder.isNotBlank()) WindowLine(TeleplyIcons.ClosedFolder) {
                Text(folder, color = ink.text, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
            if (rec != null) key(rec.key) {
                val menu = state.menus[rec.key]
                WindowModel(vm, rec, item, menu, allowed)
                WindowPermission(vm, rec, menu, allowed)
            }
            WindowLine(TeleplyIcons.File, Modifier.clickable(role = Role.Button) {
                if (rec != null || vm.openKey(vm.state.value) == vm.openKey(s)) {
                    sheets.details = false
                    vm.workspace.panel("files")
                }
            }) {
                Text(homeText("对话文件", "Files"), Modifier.weight(1f), color = ink.text, fontSize = 17.sp)
                val files = rec?.made.orEmpty().sumOf { if (it.more) it.count else 1 }
                if (files > 0) Text(files.toString(), color = ink.text, fontSize = 17.sp)
                Spacer(Modifier.width(10.dp))
                Icon(TeleplyIcons.ChevronRight, null, Modifier.size(13.dp), ink.dim)
            }
            if (!item?.oldNames.isNullOrEmpty()) WindowLine(TeleplyIcons.Text) {
                Text(readingLabel("旧名字", "Previous names") + "  " + item!!.oldNames.joinToString(" · "),
                    color = ink.dim, fontSize = 15.sp)
            }
            ReadingSubtasks(s, vm, sheets, chat, state, home)
            if (home != null && home.others.isNotEmpty()) {
                Spacer(Modifier.height(20.dp))
                Box(Modifier.heightIn(min = 44.dp), contentAlignment = Alignment.CenterStart) {
                    Text(homeText("其他对话", "Other conversations"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = ink.text)
                }
                for (topic in home.others) {
                    val now = topic.active ?: topic.member
                    val mark = now.mark ?: StateMark.Unread.takeIf { now.kind == DeskWords.New }
                    WindowConversation(topic.member.item.app, topic.title, mark, now.part) {
                        sheets.details = false
                        home.open(topic.member)
                    }
                }
            }
        }
        Spacer(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(foot + 128.dp).homeFade(ink.under))
        if (rec != null) Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 11.dp)
            .padding(bottom = foot + 2.dp)) {
            if (row != null && row.id == "thread:" + rec.key) {
                WindowButton(TeleplyIcons.Pin, if (row.pinned) readingLabel("取消置顶", "Unpin") else readingLabel("置顶", "Pin"),
                    !state.down, if (!row.pinned) ink.text else if (p.dark) HomeGold else Color(0xFFB98411)) {
                    vm.onDesk { pin(row.id, !row.pinned) }
                }
                Spacer(Modifier.width(12.dp))
            }
            if (s.chat != null && chat.kind.isBlank() && s.catalog.can(s.app) { it.rename }) {
                WindowButton(TeleplyIcons.Pencil, readingLabel("改名", "Rename"), !state.down, ink.text) { rename = true }
            }
            Spacer(Modifier.weight(1f))
            if (s.chat != null && chat.kind.isBlank() && s.catalog.can(s.app) { it.archive }) {
                WindowButton(TeleplyIcons.Archive, readingLabel("归档", "Archive"), !rec.active && allowed, ink.text) {
                    if (vm.openKey(vm.state.value) == vm.openKey(s)) {
                        vm.archive(chat, s.visit)
                        if (rec.key in vm.state.value.hidden) vm.back()
                    }
                }
            }
        }
    }
    if (rename && rec != null) {
        var draft by remember { mutableStateOf(title) }
        AlertDialog(onDismissRequest = { rename = false }, text = {
            TeleplyTextField(draft, { draft = it }, readingLabel("对话名称", "Chat name"), singleLine = true)
        }, confirmButton = {
            TextButton(enabled = chatRenameTitle(draft) != null, onClick = {
                rename = false
                chatRenameTitle(draft)?.let {
                    vm.onDesk { name(if (row?.id?.startsWith("thread:") == true) "thread:" + rec.key else rec.key, it) }
                }
            }) { Text(readingLabel("保存", "Save")) }
        }, dismissButton = { TextButton(onClick = { rename = false }) { Text(readingLabel("取消", "Cancel")) } })
    }
}

@Composable
private fun WindowButton(icon: ImageVector, label: String, enabled: Boolean, tint: Color, click: () -> Unit) {
    val touch = remember { MutableInteractionSource() }
    Box(Modifier.size(46.dp).pressScale(touch, .86f).clickable(touch, indication = null,
        role = Role.Button, enabled = enabled, onClick = click), contentAlignment = Alignment.Center) {
        Icon(icon, label, Modifier.size(22.dp), if (enabled) tint else tint.copy(alpha = .35f))
    }
}

@Composable
private fun WindowLine(icon: ImageVector, modifier: Modifier = Modifier, content: @Composable RowScope.() -> Unit) {
    Row(modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(22.dp), LocalTeleply.current.ink.text)
        Spacer(Modifier.width(12.dp))
        content()
    }
}

@Composable
private fun WindowStatus(s: ReaderState, vm: ReaderViewModel, sheets: ChatSheets, chat: Chat,
                         rec: DeskRecord?, item: DeskItem?, down: Boolean) {
    val ink = LocalTeleply.current.ink
    val from = rec?.started?.takeIf { it > 0 } ?: item?.created ?: 0L
    val to = if (rec == null) chat.updated else if (rec.active) 0L else rec.ended.takeIf { it > 0 } ?: item?.at ?: 0L
    val context = LocalContext.current
    val chinese = LocalConfiguration.current.locales[0].language == "zh"
    val clock = android.text.format.DateFormat.getTimeFormat(context)
    val span = readingSpan(from, to, System.currentTimeMillis(), ZoneId.systemDefault(), chinese) { clock.format(Date(it)) }
    val child = chat.parent.isNotBlank()
    val label = if (child) chat.parentTitle.ifBlank { readingLabel("回到主对话", "Parent conversation") }
        else homeText("主对话", "Main conversation")
    val style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp, lineHeight = 20.sp, color = ink.dim)
    val measurer = rememberTextMeasurer()
    @Composable fun time() {
        Icon(TeleplyIcons.Clock, null, Modifier.size(16.dp), ink.dim)
        Spacer(Modifier.width(6.dp))
        Text(span, style = style)
    }
    BoxWithConstraints(Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
        val below = span.isNotEmpty() && (LocalDensity.current.fontScale >= 1.3f || with(LocalDensity.current) {
            val minimum = if (child) 18.dp + 28.sp.toDp() else measurer.measure(label, style).size.width.toDp()
            72.dp + minimum + measurer.measure(span, style).size.width.toDp() > maxWidth
        })
        Column {
            Row(Modifier.fillMaxWidth().heightIn(min = 28.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) {
                    StateSign(readingMark(rec?.state ?: chat.status, rec, down), part = rec.readingPart())
                }
                Spacer(Modifier.width(12.dp))
                Row(Modifier.weight(1f, fill = false).then(if (!child) Modifier else Modifier.clickable(role = Role.Button) {
                    if (s.visit == vm.state.value.visit && vm.openKey(vm.state.value) == vm.openKey(s)) {
                        sheets.details = false
                        vm.open(Chat(chat.parent, chat.parentTitle, app = chat.parentApp.ifBlank { chat.app.ifBlank { s.app } }))
                    }
                }), verticalAlignment = Alignment.CenterVertically) {
                    if (child) {
                        Icon(TeleplyIcons.Back, null, Modifier.size(13.dp), ink.dim)
                        Spacer(Modifier.width(5.dp))
                    }
                    Text(label, style = style, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (span.isNotEmpty() && !below) {
                    Spacer(Modifier.width(16.dp))
                    time()
                }
            }
            if (below) Row(Modifier.padding(start = 34.dp).heightIn(min = 28.dp), verticalAlignment = Alignment.CenterVertically) {
                time()
            }
        }
    }
}

@Composable
private fun WindowModel(vm: ReaderViewModel, rec: DeskRecord, item: DeskItem?, menu: DeskChoices?, allowed: Boolean) {
    val ink = LocalTeleply.current.ink
    val model = menu?.models?.find { it.value == rec.pick("model")?.value }
    val name = rec.pick("model")?.label ?: item?.model.orEmpty()
    val levels = model?.efforts.orEmpty()
    var preview by remember(model) { mutableStateOf<Int?>(null) }
    val effort = preview?.let { levels.getOrNull(it)?.label } ?: rec.pick("effort")?.label ?: item?.effort.orEmpty()
    val speeds = model?.speeds.orEmpty()
    val speed = rec.pick("speed")?.value ?: PlainSpeed
    val fast = speed == "fast" || speed == "priority"
    val pair = speeds.size == 2 && speeds.any { it.value == PlainSpeed } && speeds.any { it.value == "fast" || it.value == "priority" }
    val changeSpeed = allowed && speeds.size > 1
    val current = speeds.indexOfFirst { it.value == speed }
    fun cycle() {
        val next = speeds[(current + 1) % speeds.size]
        vm.onDesk { set(rec.key, mapOf("speed" to DeskPick(next.value, next.label))).await() }
    }
    var expanded by remember(allowed) { mutableStateOf(false) }
    val choose = allowed && !menu?.models.isNullOrEmpty()
    if (name.isNotBlank() || effort.isNotBlank() || choose || fast) Row(verticalAlignment = Alignment.CenterVertically) {
        WindowLine(TeleplyIcons.Stars, Modifier.weight(1f).then(if (!choose) Modifier else Modifier.clickable(role = Role.Button) {
            expanded = !expanded
        })) {
            if (name.isNotBlank()) Text(name, Modifier.weight(1f, fill = false), color = ink.text, fontSize = 17.sp)
            if (name.isNotBlank() && effort.isNotBlank()) Spacer(Modifier.width(8.dp))
            if (effort.isNotBlank()) Text(effort, color = ink.text, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
        }
        if (changeSpeed && pair || !changeSpeed && fast) {
            GoldFastButton(fast, changeSpeed, Modifier.offset(x = 4.dp).testTag("reading-fast")) { cycle() }
        }
    }
    if (expanded && menu != null && choose) for (m in menu.models) {
        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable(role = Role.Button) {
            expanded = false
            if (m != model) vm.onDesk { set(rec.key, menu.whole(m, rec.pick("effort")?.value, speed)).await() }
        }.padding(start = 34.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(m.label, Modifier.weight(1f), color = ink.text, fontSize = 17.sp,
                fontWeight = if (m == model) FontWeight.SemiBold else FontWeight.Normal)
            if (m == model) Icon(TeleplyIcons.Check, null, Modifier.size(19.dp), ink.text)
        }
    }
    if (allowed && levels.size > 1) key(model) {
        WindowEffort(vm, rec, levels, fast) { preview = it }
    }
    if (changeSpeed && !pair) WindowLine(TeleplyIcons.Spark, Modifier.clickable(role = Role.Button) { cycle() }) {
        Text(readingLabel("速度", "Speed") + "  " + (speeds.getOrNull(current)?.label ?: speed), fontSize = 17.sp,
            color = if (speed != PlainSpeed) ReadingGold else ink.text)
    }
}

@Composable
private fun WindowEffort(vm: ReaderViewModel, rec: DeskRecord, values: List<DeskValue>, fast: Boolean, preview: (Int?) -> Unit) {
    val current = values.indexOfFirst { it.value == rec.pick("effort")?.value }
    if (current < 0) return
    var pending by remember(current) { mutableStateOf<Int?>(null) }
    var armed by remember(current) { mutableLongStateOf(0L) }
    val bounds = remember { mutableMapOf<String, Rect>() }
    fun commit(target: Int) {
        pending = null
        val choice = values[target]
        if (target != current) vm.onDesk {
            set(rec.key, mapOf("effort" to DeskPick(choice.value, choice.label)), confirmed = choice.danger).await()
        }
    }
    LaunchedEffect(armed) { if (pending != null) { delay(4000); pending = null } }
    CancelOnOutsideTouch(LocalReadingTouch.current, pending?.let { "effort" }, bounds) { pending = null }
    Column(Modifier.fillMaxWidth().padding(top = 2.dp, bottom = 4.dp)) {
        ChampagneRail(values.map { it.label }, pending ?: current, readingLabel("强度", "Effort"), enabled = true,
            peak = values.indexOfLast { it.value != "persistent" }, fast = fast, goal = values.last().value == "persistent",
            modifier = Modifier.fillMaxWidth().testTag("reading-effort"), preview = preview) { target ->
            if (target != current && values[target].danger) {
                pending = target
                armed = SystemClock.uptimeMillis()
            } else commit(target)
        }
        pending?.let { target ->
            val p = LocalTeleply.current
            Row(Modifier.align(Alignment.End), verticalAlignment = Alignment.CenterVertically) {
                Text(values[target].label, color = p.error)
                TeleplyIconButton(TeleplyIcons.Check, readingLabel("确认", "Confirm") + " " + values[target].label, {
                    if (SystemClock.uptimeMillis() - armed < 4000) commit(target) else pending = null
                }, Modifier.onGloballyPositioned { bounds["effort"] = it.boundsInWindow() }, tint = p.page, container = p.text)
            }
        }
    }
}

@Composable
private fun WindowPermission(vm: ReaderViewModel, rec: DeskRecord, menu: DeskChoices?, allowed: Boolean) {
    val p = LocalTeleply.current
    val values = menu?.permissions.orEmpty()
    val pick = rec.pick("permission")
    val current = values.indexOfFirst { it.value == (pick?.value ?: menu?.permission) }
    val label = pick?.label ?: values.getOrNull(current)?.label.orEmpty()
    if (label.isBlank()) return
    var pending by remember(current, values, allowed) { mutableStateOf<Int?>(null) }
    var armed by remember { mutableLongStateOf(0L) }
    val confirm = homeText("确认选择此权限", "Confirm this permission")
    fun commit(target: Int) {
        pending = null
        val choice = values[target]
        if (target != current) vm.onDesk {
            set(rec.key, mapOf("permission" to DeskPick(choice.value, choice.label)), confirmed = choice.danger).await()
        }
    }
    LaunchedEffect(armed) { if (pending != null) { delay(4000); pending = null } }
    WindowLine(TeleplyIcons.Shield) {
        Column(Modifier.weight(1f)) {
            val choice = pending?.let { values[it] }
            Text(choice?.label ?: label, fontSize = 17.sp, color = if (choice != null) p.error else p.ink.text)
            if (choice != null) Text(choice.hint.ifBlank { confirm }, color = p.error, style = MaterialTheme.typography.note)
        }
        if (allowed && values.size > 1) Box(Modifier.width(newRailWidth(values.size))) {
            NewRail(values.map { it.label }, pending ?: current, readingLabel("权限", "Permission"), true,
                tag = "reading-permission", confirmation = {
                    pending?.let { target ->
                        Popup(alignment = Alignment.Center, onDismissRequest = { pending = null },
                            properties = PopupProperties(focusable = true)) {
                            IconButton({
                                if (SystemClock.uptimeMillis() - armed < 4000) commit(target) else pending = null
                            }, Modifier.size(48.dp).testTag("reading-permission-confirm")) {
                                Icon(TeleplyIcons.Check, confirm, Modifier.size(30.dp).background(Color.Black, CircleShape)
                                    .padding(5.dp), Color.White)
                            }
                        }
                    }
                }) { target ->
                if (target != current && values[target].danger) {
                    pending = target
                    armed = SystemClock.uptimeMillis()
                } else commit(target)
            }
        }
    }
}
