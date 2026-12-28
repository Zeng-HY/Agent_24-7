package com.pocketagentdesk.teleply

import android.content.Context
import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.Calendar

/** Web list labels (remote.html STATUS). */
fun statusLabel(status: String) = when (status) {
    "running" -> "● 运行中"
    "waiting" -> "等待你处理"
    "idle" -> "空闲"
    "stopped" -> "已停止"
    "failed" -> "失败"
    else -> "状态不明"
}

/** Web ago(): 刚刚, N 分钟前, 今天 HH:MM, 昨天 HH:MM, M-D HH:MM. */
fun agoLabel(ms: Long, now: Long = System.currentTimeMillis()): String {
    if (ms <= 0) return ""
    val seconds = (now - ms) / 1000
    if (seconds < 60) return "刚刚"
    if (seconds < 3600) return "${seconds / 60} 分钟前"
    val t = Calendar.getInstance().apply { timeInMillis = ms }
    val today = Calendar.getInstance().apply { timeInMillis = now }
    val yesterday = Calendar.getInstance().apply { timeInMillis = now - 86_400_000L }
    fun same(a: Calendar, b: Calendar) = a.get(Calendar.YEAR) == b.get(Calendar.YEAR) && a.get(Calendar.DAY_OF_YEAR) == b.get(Calendar.DAY_OF_YEAR)
    val hhmm = "%02d:%02d".format(t.get(Calendar.HOUR_OF_DAY), t.get(Calendar.MINUTE))
    return when {
        same(t, today) -> "今天 $hhmm"
        same(t, yesterday) -> "昨天 $hhmm"
        else -> "${t.get(Calendar.MONTH) + 1}-${t.get(Calendar.DAY_OF_MONTH)} $hhmm"
    }
}

/** Source badge colours: each app's own brand colour from [catalog], neutral grey for unknown (plan §6.1). */
fun badgeColor(app: String, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): Color = catalog.badgeColor(app)

@Composable
fun SourceBadge(app: String, compact: Boolean = false) {
    val catalog = LocalAgentCatalog.current
    Box(Modifier.clip(RoundedCornerShape(6.dp)).background(badgeColor(app, catalog)).padding(horizontal = if(compact) 3.dp else 6.dp, vertical = if(compact) 1.dp else 2.dp)) {
        Text(sourceName(app, catalog), style = MaterialTheme.typography.labelSmall.copy(fontSize = if(compact) 9.sp else 11.sp, fontWeight = FontWeight.SemiBold), color = Color.White)
    }
}

/**
 * The conversation list (spec 4.1): a glass title bar with ☰, "对话" and the computer, ✎ on the right; the source
 * chips, the search box and the rows scroll under it (web header fixes only the title row).
 */
@OptIn(FlowPreview::class)
@Composable
fun ChatListScreen(s: ReaderState, vm: ReaderViewModel, onMenu: () -> Unit, modifier: Modifier = Modifier) {
    val p = LocalTeleply.current
    val density = LocalDensity.current
    var barHeight by remember { mutableStateOf(0.dp) }
    val list = rememberLazyListState()
    var query by rememberSaveable(s.scope, s.device?.id) { mutableStateOf(s.query) }
    LaunchedEffect(s.query) { if (s.query != query && s.query.isBlank()) query = "" }
    LaunchedEffect(s.scope, s.device?.id) {
        snapshotFlow { query }.drop(1).distinctUntilChanged().debounce(450).collect { if (it != vm.state.value.query) vm.searchChats(it) }
    }
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val context = LocalContext.current
    // Open folds of children are kept on this phone (web lbr_conv_folds).
    var folds by remember { mutableStateOf(context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE).getStringSet("conv_folds", emptySet()).orEmpty()) }
    val toggleFold: (String) -> Unit = { key ->
        folds = if (key in folds) folds - key else folds + key
        context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE).edit().putStringSet("conv_folds", folds).apply()
    }
    val device = s.device?.id
    val prefs = context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    val foldKey = "layout_folds_" + device
    var sections by remember(foldKey) { mutableStateOf(prefs.getStringSet(foldKey,emptySet()).orEmpty()) }
    val toggleSection: (String) -> Unit = {
        sections = if (it in sections) sections - it else sections + it
        prefs.edit().putStringSet(foldKey,sections).apply()
    }
    var moving by remember(device) { mutableStateOf<Chat?>(null) }
    var naming by remember(device) { mutableStateOf<NameRequest?>(null) }
    var deleting by remember(device) { mutableStateOf<LayoutGroup?>(null) }
    // 遥应二代: the computer's own list, when it has one (DeskListUi.kt). Rows unfolded in place, and when rows last moved.
    val desk by vm.desk.state.collectAsStateWithLifecycle()
    val unfolded = remember(s.scope, device, desk.book.run) { mutableStateMapOf<String, List<DeskItem>>() }
    var renaming by remember(device) { mutableStateOf<DeskRow?>(null) }
    val places = desk.book.order
    val moved = remember(places) { SystemClock.uptimeMillis() }
    val clock = deskClock(vm.desk, desk)
    val scope = rememberCoroutineScope()
    val requests = remember(s.scope, desk.book.run, device) { mutableMapOf<String, Any>() }
    val reload: (DeskRow) -> Unit = { row ->
        if (row.id !in requests) {
            val token = Any()
            requests[row.id] = token
            scope.launch {
                try {
                    val items = vm.desk.thing(row.id)
                    val current = vm.desk.state.value
                    if (items != null && requests[row.id] === token && current.device == device &&
                        current.book.run == desk.book.run && current.book.rows[row.id]?.count == row.count &&
                        row.id in unfolded) unfolded[row.id] = items
                } finally {
                    if (requests[row.id] === token) requests.remove(row.id)
                }
            }
        }
    }
    var threadPage by rememberSaveable(s.scope, device, desk.book.run) { mutableStateOf<String?>(null) }
    val toggleRow: (DeskRow) -> Unit = { row ->
        if (row.id.startsWith("thread:")) threadPage = row.id.takeUnless { it in unfolded }
        if (unfolded.remove(row.id) == null) {
            unfolded[row.id] = emptyList()
            if (row.count > row.items.size) reload(row)
        } else requests.remove(row.id)
    }
    LaunchedEffect(threadPage, desk.book.run) {
        val row = threadPage?.let { desk.book.rows[it] } ?: return@LaunchedEffect
        if (row.id !in unfolded) toggleRow(row)
    }
    renaming?.let { row ->
        var name by remember(row.id) { mutableStateOf(row.name) }
        AlertDialog(onDismissRequest={ renaming=null }, title={ Text("改名") },
            text={ TeleplyTextField(name,{ name=it.take(80) },label="名字") },
            confirmButton={ TextButton(enabled=name.isNotBlank(),onClick={ vm.onDesk { name(row.id,name.trim()) }; renaming=null }) { Text("好") } },
            dismissButton={ TextButton(onClick={ renaming=null }) { Text("取消") } })
    }
    moving?.let { chat ->
        TeleplySheet("移到分组", onDismiss={ moving=null }) {
            for (group in s.layout?.groups.orEmpty()) {
                val current = chatKey(chat) in group.items
                Row(Modifier.fillMaxWidth().clickable(enabled=!current && !s.layoutBusy) {
                    vm.moveToGroup(chat,group); moving=null
                }.padding(16.dp)) {
                    Text(group.name,Modifier.weight(1f))
                    Text(if (current) "当前" else "${group.items.size} 个对话")
                }
            }
            TextButton(enabled=!s.layoutBusy,onClick={ moving=null; naming=NameRequest(null,chat) }) { Text("＋ 新建分组…") }
        }
    }
    naming?.let { request ->
        var name by remember(request) { mutableStateOf(request.group?.name.orEmpty()) }
        AlertDialog(onDismissRequest={ naming=null }, title={ Text(if (request.group == null) "新建分组" else "分组改名") },
            text={ TeleplyTextField(name,{ name=it.take(60) },label="分组名称") },
            confirmButton={ TextButton(enabled=name.isNotBlank() && !s.layoutBusy,onClick={
                if (request.group == null) vm.createGroup(name,request.moving) else vm.renameGroup(request.group,name)
                naming=null
            }) { Text("好") } }, dismissButton={ TextButton(onClick={ naming=null }) { Text("取消") } })
    }
    deleting?.let { group ->
        AlertDialog(onDismissRequest={ deleting=null }, title={ Text("删除分组「${group.name}」？") },
            text={ Text("里面的对话不会被删除，会回到「其他对话」。") },
            confirmButton={ TextButton(enabled=!s.layoutBusy,onClick={ vm.deleteGroup(group); deleting=null }) { Text("删除",color=p.error) } },
            dismissButton={ TextButton(onClick={ deleting=null }) { Text("取消") } })
    }
    val swipe = remember(s.visit) { SwipeState() }
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) swipe.open = null }
    var all by rememberSaveable(s.scope, device) { mutableStateOf(false) }
    val asOnComputer = query.isBlank() && s.showsDesk()
    val hasDesk = desk.on && desk.device == device
    val homeEligible = hasDesk && s.listGroup == "mine" && s.listSort == "updated" &&
        s.listSource == "all" && s.listStatus == "all"
    val deskList = if (homeEligible && (!all || asOnComputer)) {
        val old = remember(s.currentLayoutRows, s.chats) { (s.currentLayoutRows.values + s.chats).associateBy(::chatKey) }
        val board = remember(desk.book.rows, desk.book.order, desk.book.live, desk.clicks, desk.open,
            desk.down, s.hidden, unfolded.toMap(), old) {
            homeBoard(desk, s.hidden, unfolded, old)
        }
        val groups = s.layout?.groups.orEmpty().takeIf { s.layoutDevice == device }.orEmpty()
        DeskList(board, old, groups, desk, clock, unfolded, moved, folds, toggleFold, swipe, reload, toggleRow,
            { renaming=it }, { moving=it }, { naming=NameRequest(it,null) }, { deleting=it })
    } else null
    if (deskList != null && !all) {
        HomeScreen(deskList, s, vm, modifier.fillMaxSize(), onMenu, query, { query = it }) { all = true }
        return
    }
    val backHome: (() -> Unit)? = if (deskList != null) ({ all = false }) else null
    BackHandler(enabled = s.screen == Screen.Chats && backHome != null) { backHome?.invoke() }
    GlassScreen(
        modifier.fillMaxSize().background(p.page),
        topEdge = barHeight + 12.dp,
        content = {
            LazyColumn(
                Modifier.fillMaxSize().testTag("chat-list"),
                state = list,
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = barHeight + 4.dp, bottom = bottom + 88.dp),
            ) {
                item(key = "jobs") { NewJobDock(s, vm) }
                item(key = "chips") { SourceChips(s, vm) }
                item(key = "search") { SearchLine(query, { query = it }) { vm.searchChats(query) } }
                if (deskList != null) deskRows(deskList, s, vm)
                // Whether this computer has the new list is known in a moment; until then nothing stands here that would jump.
                else if (!asOnComputer || desk.offered != null || desk.late || desk.device != s.device?.id)
                    chatRows(s, vm, query, { query = "" }, folds, toggleFold, swipe, sections, toggleSection, { moving=it }, { naming=NameRequest(it,null) }, { deleting=it })
            }
        },
        overlay = {
            Column(Modifier.fillMaxWidth().testTag("list-bar").onSizeChanged { barHeight = with(density) { it.height.toDp() } }) {
                ListTopBar(s, vm, onMenu, backHome)
                ProgressLine(s.busy)
                if (s.fixture) NoteBar("示例模式，未连接电脑", NoteTone.Info)
                if (desk.on && desk.down) NoteBar("和电脑断开了，正在重新连", NoteTone.Connection) else FailureNote(s, vm)
            }
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(bottom = bottom + 16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                NoticeToast(s.notice, { vm.notice(null) })
                UndoBar(s.undo, vm::undoArchive, vm::dropUndo)
            }
        },
    )
}

@Composable
private fun ListTopBar(s: ReaderState, vm: ReaderViewModel, onMenu: () -> Unit, backHome: (() -> Unit)?) {
    val p = LocalTeleply.current
    val menus = LocalMenuHost.current
    val machine = remember { MenuAnchor() }
    Row(
        Modifier.fillMaxWidth()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (backHome != null) TeleplyIconButton(TeleplyIcons.Back, "返回首页", backHome)
        else TeleplyIconButton(TeleplyIcons.Menu, "打开导航", onMenu)
        Column(Modifier.weight(1f)) {
            Text("对话", style = MaterialTheme.typography.titleLarge, color = p.text, modifier = Modifier.semantics { heading() })
            val devices = s.account?.devices.orEmpty()
            val canSwitch = devices.size > 1
            Text(
                (s.device?.label ?: "电脑上的工作，随时继续") + if (canSwitch) " ⌄" else "",
                style = MaterialTheme.typography.labelMedium,
                color = p.muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .menuAnchor(machine)
                    .then(
                        if (canSwitch && menus != null) Modifier.clickable(role = Role.Button) {
                            menus.show(MenuRequest(machine.bounds, MenuPlacement.BelowStart, "切换电脑") {
                                devices.forEach { device ->
                                    MenuRow(
                                        device.label,
                                        { vm.select(device) },
                                        icon = TeleplyIcons.Window,
                                        detail = if (device.connectable) null else "电脑离线",
                                        trailing = if (device.id == s.device?.id) MenuTrailing.Checked else MenuTrailing.None,
                                        enabled = device.connectable && !s.busy,
                                    )
                                }
                                MenuDivider()
                                MenuRow("账号与电脑", { vm.computers() }, icon = TeleplyIcons.Settings)
                            })
                        }.semantics { contentDescription = "切换电脑，当前是${s.device?.label ?: "未选择"}" } else Modifier,
                    )
                    .padding(vertical = 2.dp),
            )
        }
        if (s.screen == Screen.Chats) NewConversationButton(s, vm, Modifier.homeGlass(), "新建对话")
    }
}

/**
 * 全部 and a chip for each app this computer has, then the ⋯ "列表显示" menu (spec 4.1). Only the computer's own apps
 * (0.9.1, as the web hides the others): while they are not known yet, only 全部 (and a filter already chosen) with a
 * short note, never all three. The chips keep their full width and scroll sideways when they do not fit; the edge they
 * pass under fades a little while there is more that way. The ⋯ stays put outside the scrolling. Content layer: not glass.
 */
@Composable
private fun SourceChips(s: ReaderState, vm: ReaderViewModel) {
    val menus = LocalMenuHost.current
    val anchor = remember { MenuAnchor() }
    val known = s.knownApps()
    val selectedIds = listSourceIDs(s.listSource)
    val options = listOf("all" to "全部") + (known ?: selectedIds).map { it to sourceName(it, s.catalog) }
    val scroll = rememberScrollState()
    // Where each chip sits in the row: the chosen one is scrolled fully into view, clear of the faded edge, also when it
    // was only partly showing. Only this row scrolls; the list around it never moves for it.
    val spans = remember { mutableStateMapOf<String, IntRange>() }
    val margin = with(LocalDensity.current) { 24.dp.roundToPx() }
    val scrollKey = selectedIds.firstOrNull() ?: "all"
    LaunchedEffect(scrollKey, spans[scrollKey], scroll.viewportSize) {
        val span = spans[scrollKey] ?: return@LaunchedEffect
        val viewport = scroll.viewportSize
        if (viewport <= 0) return@LaunchedEffect
        val target = when {
            span.first < scroll.value -> span.first - margin
            span.last > scroll.value + viewport -> span.last + margin - viewport
            else -> return@LaunchedEffect
        }
        scroll.animateScrollTo(target.coerceIn(0, scroll.maxValue))
    }
    Row(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).edgeFade(scroll).horizontalScroll(scroll).selectableGroup().testTag("source-chips"),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            options.forEach { (value, label) ->
                val selected = if (value == "all") s.listSource == "all" else value in selectedIds
                SourceChip(label, selected, !s.listLocked, Modifier.onPlaced { spans[value] = it.positionInParent().x.toInt().let { x -> x..x + it.size.width } }) {
                    vm.listDisplay(source = toggledListSource(s.listSource, value, known ?: emptyList(), s.catalog.multiList))
                }
            }
            if (known == null && s.device != null) {
                if (s.sources.failed != null && !s.sources.loading) SourceNote("读不到这台电脑的应用 · 重试", vm::retrySources) else SourceNote("正在读取这台电脑的应用…", null)
            }
        }
        Spacer(Modifier.width(8.dp))
        TeleplyIconButton(
            TeleplyIcons.More,
            "列表显示选项",
            {
                menus?.show(MenuRequest(anchor.bounds, MenuPlacement.BelowEnd, "列表显示") { ListDisplayMenu(vm) })
            },
            modifier = Modifier.menuAnchor(anchor),
            style = IconButtonStyle.Solid,
        )
    }
}

/** A source chip at its full width (0.9.1: chips no longer share the row's width, which cut "DeepSeek" to "Deep"). */
@Composable
private fun SourceChip(label: String, selected: Boolean, enabled: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val p = LocalTeleply.current
    val interaction = remember { MutableInteractionSource() }
    Box(
        modifier
            .minimumInteractiveComponentSize()
            .heightIn(min = 40.dp)
            .pressScale(interaction)
            .clip(CircleShape)
            .background(if (selected) p.accent else p.control)
            .then(if (p.dark && !selected) Modifier.border(1.dp, p.edge, CircleShape) else Modifier)
            .selectable(selected, interactionSource = interaction, indication = null, enabled = enabled, role = Role.Tab, onClick = onClick)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, style = MaterialTheme.typography.labelLarge, color = if (selected) p.onAccent else p.text, maxLines = 1, softWrap = false)
    }
}

/** A line beside the chips while the computer's apps are not known: reading, or why not with 重试 ([onRetry]). */
@Composable
private fun SourceNote(text: String, onRetry: (() -> Unit)?) {
    val p = LocalTeleply.current
    Text(
        text,
        style = MaterialTheme.typography.note,
        color = if (onRetry != null) p.accent else p.muted,
        maxLines = 1,
        softWrap = false,
        modifier = Modifier.clip(CircleShape)
            .then(if (onRetry != null) Modifier.clickable(role = Role.Button, onClick = onRetry) else Modifier)
            .heightIn(min = 40.dp).wrapContentHeight().padding(horizontal = 8.dp),
    )
}

/**
 * Fades the content out towards an edge it runs past, only while it can still scroll that way (0.9.1): the chips seem
 * to go on past the edge instead of being cut. It is a mask on this box's own drawing, so it takes no touches and
 * covers nothing beside the box.
 */
fun Modifier.edgeFade(scroll: ScrollState, width: Dp = 24.dp): Modifier = composed {
    val start by animateFloatAsState(if (scroll.canScrollBackward) 1f else 0f, tween(150), label = "fade-start")
    val end by animateFloatAsState(if (scroll.canScrollForward) 1f else 0f, tween(150), label = "fade-end")
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
        .drawWithContent {
            drawContent()
            val w = width.toPx().coerceAtMost(size.width / 3f)
            val left = if (rtl) end else start
            val right = if (rtl) start else end
            if (left > 0f) drawRect(Brush.horizontalGradient(0f to Color.Black.copy(alpha = 1f - left), 1f to Color.Black, startX = 0f, endX = w), size = Size(w, size.height), blendMode = BlendMode.DstIn)
            if (right > 0f) drawRect(Brush.horizontalGradient(0f to Color.Black, 1f to Color.Black.copy(alpha = 1f - right), startX = size.width - w, endX = size.width), topLeft = Offset(size.width - w, 0f), size = Size(w, size.height), blendMode = BlendMode.DstIn)
        }
}

/** The states a list can show. The values are what the computer takes (chat_history.py, the same as the web's). */
internal val ListStates = listOf("all" to "全部", "running" to "运行中", "waiting" to "等待处理", "idle" to "已结束")

/** 分组 / 排序 / 状态 / 来源, each with its current value; a row opens its options in the same menu (web). */
@Composable
private fun MenuScope.ListDisplayMenu(vm: ReaderViewModel) {
    val s by vm.state.collectAsState()
    var page by remember { mutableStateOf<String?>(null) }
    val desk by vm.desk.state.collectAsState()
    val groups = if (desk.on) ListGroups.map { if (it.first == "mine") "mine" to "和电脑上一样" else it } else ListGroups
    val sorts = listOf("updated" to "最近活动", "created" to "创建时间")
    val selectedIds = listSourceIDs(s.listSource)
    val allowedStatuses = if (selectedIds.isEmpty()) null else selectedIds.flatMap { s.catalog.info(it).caps.statuses }.toSet()
    val states = if (allowedStatuses == null) ListStates else ListStates.filter { (v, _) -> v == "all" || v in allowedStatuses }
    // The same apps as the chips (0.9.1): this computer's, or while not known only a filter already chosen.
    val known = s.knownApps()
    val sources = listOf("all" to "全部应用") + (known ?: selectedIds).map { it to sourceName(it, s.catalog) }
    val sourceDetail = if (selectedIds.isEmpty()) "全部应用" else selectedIds.joinToString("、") { sourceName(it, s.catalog) }
    fun label(options: List<Pair<String, String>>, value: String) = options.firstOrNull { it.first == value }?.second ?: value
    when (page) {
        null -> {
            MenuRow("分组", { page = "group" }, detail = label(groups, s.listGroup), trailing = MenuTrailing.Chevron, dismissOnClick = false)
            MenuRow("排序", { page = "sort" }, detail = label(sorts, s.listSort), trailing = MenuTrailing.Chevron, dismissOnClick = false)
            MenuRow("状态", { page = "status" }, detail = label(states, s.listStatus), trailing = MenuTrailing.Chevron, dismissOnClick = false)
            MenuRow("来源", { page = "source" }, detail = sourceDetail, trailing = MenuTrailing.Chevron, dismissOnClick = false)
        }
        else -> {
            MenuRow("‹ 返回", { page = null }, dismissOnClick = false)
            MenuDivider()
            val (options, current) = when (page) {
                "group" -> groups to s.listGroup
                "sort" -> sorts to s.listSort
                "status" -> states to s.listStatus
                else -> sources to s.listSource
            }
            val multiSource = page == "source" && s.catalog.multiList
            options.forEach { (value, text) ->
                val checked = if (multiSource) {
                    if (value == "all") s.listSource == "all" else value in selectedIds
                } else {
                    value == current
                }
                MenuRow(text, {
                    when (page) {
                        "group" -> vm.listDisplay(group = value)
                        "sort" -> vm.listDisplay(sort = value)
                        "status" -> vm.listDisplay(status = value)
                        else -> vm.listDisplay(source = if (s.catalog.multiList) toggledListSource(s.listSource, value, known ?: emptyList(), true) else value)
                    }
                }, trailing = if (checked) MenuTrailing.Checked else MenuTrailing.None, dismissOnClick = !multiSource || value == "all")
            }
            if (page == "source" && known == null) MenuHint(if (s.sources.failed != null && !s.sources.loading) "读不到这台电脑上有哪些应用，可在列表上方重试" else "正在读取这台电脑上的应用…")
        }
    }
}

/** Search box under the chips (web placeholder). Searches as you stop typing, or on the keyboard's search key. */
@Composable
internal fun SearchLine(value: String, onValue: (String) -> Unit, modifier: Modifier = Modifier, hint: String = "搜索对话标题或文件夹", onSearch: () -> Unit) {
    val p = LocalTeleply.current
    Row(
        modifier.fillMaxWidth().padding(bottom = 8.dp).heightIn(min = 48.dp).clip(CircleShape).background(p.control)
            .then(if (p.dark) Modifier.border(1.dp, p.edge, CircleShape) else Modifier)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(TeleplyIcons.Search, contentDescription = null, tint = p.muted, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(10.dp))
        Box(Modifier.weight(1f).padding(vertical = 10.dp)) {
            if (value.isEmpty()) Text(hint, style = MaterialTheme.typography.bodyLarge, color = p.muted, maxLines = 1)
            BasicTextField(
                value,
                onValue,
                Modifier.fillMaxWidth().testTag("chat-search").semantics { contentDescription = hint },
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = p.text),
                singleLine = true,
                cursorBrush = SolidColor(p.accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onSearch() }),
            )
        }
        if (value.isNotEmpty()) TeleplyIconButton(TeleplyIcons.Close, "清除搜索", { onValue("") }, style = IconButtonStyle.Plain, tint = p.muted)
    }
}

internal data class TreeRow(val parent: Chat, val depth: Int, val child: Chat? = null, val remaining: Int = 0)

internal fun childRows(root: Chat, folds: Set<String>, extra: Map<String,List<Chat>>): List<TreeRow> = buildList {
    fun visit(node: Chat, depth: Int) {
        if (depth > 3 || node.childCount == 0) return
        val key = chatKey(node)
        if (depth > 1 || !node.group) add(TreeRow(node, depth))
        if (key !in folds) return
        val children = (node.children + extra[key].orEmpty()).distinctBy(::chatKey)
        for (child in children) {
            add(TreeRow(node, depth, child))
            visit(child, depth + 1)
        }
        if (node.childCount > children.size) add(TreeRow(node, depth, remaining = node.childCount - children.size))
    }
    visit(root, 1)
}

private fun LazyListScope.chatRows(s: ReaderState, vm: ReaderViewModel, query: String, clearQuery: () -> Unit, folds: Set<String>, toggleFold: (String) -> Unit, swipe: SwipeState,
    sections: Set<String>, toggleSection: (String)->Unit, onMenu: (Chat)->Unit, name: (LayoutGroup?)->Unit, delete: (LayoutGroup)->Unit) {
    if (s.listGroup == "mine" && query.isBlank() && s.query.isBlank() && s.layout != null && s.layoutDevice == s.device?.id) {
        mineRows(s,vm,folds,toggleFold,swipe,sections,toggleSection,onMenu,name,delete,clearQuery)
        return
    }
    if (s.listGroup == "mine" && s.layoutDevice != s.device?.id && s.layoutError != null)
        item(key="layout-note") { Text("读不到电脑上的分组：" + s.layoutError,color=LocalTeleply.current.muted) }
    if (s.chats.isEmpty()) {
        if (!s.busy) item(key = "empty") { EmptyList(s, vm, query.isNotBlank(), clearQuery) }
        return
    }
    val groupName: (Chat) -> String = when (s.listGroup) {
        "project" -> { c -> c.folder.ifBlank { "未分组" } }
        "app" -> { c -> sourceName(c.app, s.catalog) }
        else -> { _ -> "" }
    }
    val rows = if (s.listGroup == "project" || s.listGroup == "app") s.chats.sortedBy(groupName) else s.chats
    var previous: String? = null
    rows.forEachIndexed { index, chat ->
        val heading = groupName(chat)
        if (heading.isNotEmpty() && heading != previous) {
            val key = "group:$heading"
            item(key = key) { Text(heading, style = MaterialTheme.typography.note, color = LocalTeleply.current.muted, modifier = Modifier.padding(start = 8.dp, top = 16.dp, bottom = 4.dp).semantics { heading() }) }
        }
        previous = heading
        chatItem(chat,index == 0,s,vm,folds,toggleFold,swipe,onMenu)
    }
    moreItem(s,vm)
}

private data class NameRequest(val group: LayoutGroup?, val moving: Chat?)

private fun LazyListScope.mineRows(s: ReaderState, vm: ReaderViewModel, folds: Set<String>, toggleFold: (String)->Unit,
    swipe: SwipeState, sections: Set<String>, toggleSection: (String)->Unit, onMenu: (Chat)->Unit,
    name: (LayoutGroup?)->Unit, delete: (LayoutGroup)->Unit, clearQuery: ()->Unit) {
    val parts = mineSections(s.chats,requireNotNull(s.layout),s.currentLayoutRows,s.hidden,s.listSource,s.listStatus,s.listMore)
    fun newGroup() = item(key="new-group") { TextButton(enabled=!s.layoutBusy,onClick={ name(null) }) { Text("＋ 新建分组") } }
    for (part in parts) {
        val other = part.id == "__other__"
        if (other) newGroup()
        val group = part.group
        val folded = !other && part.id in sections
        item(key="section:${part.id}") {
            val anchor = remember { MenuAnchor() }
            val host = LocalMenuHost.current
            Box(Modifier.menuAnchor(anchor)) {
                SectionHeader(part.title,if (other) null else part.rows.size,if (other) null else folded,
                    if (other) null else ({ toggleSection(part.id) }), if (group == null) null else ({
                        host?.show(MenuRequest(anchor.bounds,MenuPlacement.BelowStart,"分组操作") {
                            MenuRow("改名…",{ name(group) },enabled=!vm.state.collectAsState().value.layoutBusy)
                            MenuRow("删除分组",{ delete(group) },enabled=!vm.state.collectAsState().value.layoutBusy)
                        })
                    }))
            }
        }
        if (!folded) {
            if (group?.items?.isEmpty() == true) item(key="empty:${group.id}") {
                Text("长按对话，选「移到分组」放进来",color=LocalTeleply.current.muted)
            }
            part.rows.forEachIndexed { i,c -> chatItem(c,i==0,s,vm,folds,toggleFold,swipe,onMenu) }
        }
    }
    if (parts.none { it.id == "__other__" }) newGroup()
    val filteredEmpty = (s.listSource != "all" || s.listStatus != "all") && parts.all { it.rows.isEmpty() } && !s.listMore
    if ((parts.isEmpty() || filteredEmpty) && !s.busy) item(key="empty") { EmptyList(s,vm,false,clearQuery) }
    moreItem(s,vm)
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun SectionHeader(title: String,count: Int?,folded: Boolean?,onClick: (()->Unit)?,onLongClick: (()->Unit)?) {
    val click = if (onClick == null) Modifier else Modifier.combinedClickable(onLongClick=onLongClick,onClick=onClick)
    Row(Modifier.fillMaxWidth().then(click).padding(start=8.dp,top=16.dp,end=8.dp,bottom=4.dp).semantics { heading() }) {
        Text((when(folded) { true -> "▸ "; false -> "▾ "; null -> "" }) + title,Modifier.weight(1f),style=MaterialTheme.typography.note,color=LocalTeleply.current.muted)
        if (count != null) Text(count.toString(),style=MaterialTheme.typography.note,color=LocalTeleply.current.muted)
    }
}

@Composable
private fun RenameChatDialog(current: String, onSave: (String) -> Unit, onDismiss: () -> Unit) {
    var name by remember { mutableStateOf(current) }
    val valid = chatRenameTitle(name) != null
    AlertDialog(onDismissRequest = onDismiss, title = { Text("改名") },
        text = { TeleplyTextField(name, { name = it }, label = if (!valid && name.isNotBlank()) "最多 80 个字" else "名字",
            onDone = { if (valid) onSave(name) }) },
        confirmButton = { TextButton(enabled = valid, onClick = { onSave(name) }) { Text("保存") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}

private fun LazyListScope.chatItem(chat: Chat,first: Boolean,s: ReaderState,vm: ReaderViewModel,folds: Set<String>,toggleFold: (String)->Unit,swipe: SwipeState,onMenu: ((Chat)->Unit)?) {
    val key = chatKey(chat)
    val open = key in folds
    item(key = "chat:$key") {
        when {
            // 未分组的会话: a row that only folds its sessions.
            chat.group -> ChatRow(chat, first = first, enabled = !s.listLocked, open = open, modifier = Modifier.animateItem()) { toggleFold(key) }
            // A search hit can be a child displayed at the top level.
            chat.kind.isNotBlank() -> ChatRow(chat, first = first, enabled = !s.listLocked, modifier = Modifier.animateItem()) { vm.openChild(chat, null) }
            else -> Box(Modifier.animateItem()) {
                SwipeArchive(key, swipe, chat.status == "running", !s.listLocked && s.catalog.can(chat.app) { it.archive }, { vm.archive(chat, s.visit) }, { vm.notice("这个对话正在运行，先停止这一轮再归档") }) {
                    val anchor = remember { MenuAnchor() }
                    val host = LocalMenuHost.current
                    val target = s.renameTarget(chat)
                    var renaming by remember(target) { mutableStateOf(false) }
                    if (renaming && target != null) RenameChatDialog(chat.title,
                        { vm.rename(target, it); renaming = false }, { renaming = false })
                    ChatRow(chat, first=first, enabled=!s.listLocked, modifier=Modifier.menuAnchor(anchor), onLongClick=if (onMenu == null) null else ({
                        host?.show(MenuRequest(anchor.bounds,MenuPlacement.BelowStart,"对话操作") {
                            val now by vm.state.collectAsState()
                            val layout = now.layout.takeIf { now.layoutDevice == now.device?.id }
                            val pinned = layout?.isPinned(key) == true
                            MenuRow(if (pinned) "取消置顶" else "置顶",{ if (pinned) vm.unpin(chat) else vm.pin(chat) },enabled=!now.layoutBusy)
                            if (target != null && target.currentIn(now)) MenuRow("改名…", { renaming = true })
                            MenuRow("移到分组…",{ vm.chooseLayoutGroup { onMenu(chat) } },enabled=!now.layoutBusy)
                            if (layout?.groupOf(key) != null) MenuRow("移出分组",{ vm.removeFromGroup(chat) },enabled=!now.layoutBusy)
                        })
                    })) { vm.open(chat) }
                }
            }
        }
    }
    childItems(chat, s, vm, folds, toggleFold)
}
/** The conversations that belong to [chat], folded under it. */
internal fun LazyListScope.childItems(chat: Chat, s: ReaderState, vm: ReaderViewModel, folds: Set<String>, toggleFold: (String) -> Unit, reverse: Boolean = false) {
    val rows = childRows(chat, folds, s.moreKids)
    for (row in if (reverse) rows.asReversed() else rows) {
        val parentKey = chatKey(row.parent)
        val child = row.child
        val indent = (12 * (row.depth - 1)).dp
        when {
            child != null -> item(key = "child:$parentKey:${chatKey(child)}") {
                ChildRow(child, row.parent, row.depth, !s.listLocked, Modifier.animateItem(), { vm.unlinkDelegated(child) }) { vm.openChild(child, row.parent) }
            }
            row.remaining > 0 -> item(key = "more:$parentKey") {
                Text("再显示 ${minOf(50,row.remaining)} 个（共 ${row.parent.childCount} 个）", style = MaterialTheme.typography.note,
                    color = LocalTeleply.current.accent, modifier = Modifier.animateItem().clickable(role = Role.Button) { vm.moreChildren(row.parent) }
                        .padding(start = 24.dp + indent, top = 6.dp, bottom = 14.dp))
            }
            else -> item(key = "fold:$parentKey") {
                FoldRow(parentKey in folds, row.parent.childCount, row.parent.childRunning, Modifier.animateItem().padding(start = indent)) { toggleFold(parentKey) }
            }
        }
    }
}
internal fun LazyListScope.moreItem(s: ReaderState,vm: ReaderViewModel) {
    if (s.listMore) item(key = "more") {
        Box(Modifier.fillMaxWidth().padding(top = 12.dp), contentAlignment = Alignment.Center) {
            PillButton("加载更多对话", vm::moreChats, enabled = !s.listLocked)
        }
    }
}

/**
 * Web .conv row: source badge, title, time; status and folder; one line of preview. A group row (未分组的会话) says
 * how many sessions it holds and folds them ([open]); a child found by search says whose it is.
 */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun ChatRow(chat: Chat, first: Boolean = false, enabled: Boolean = true, selected: Boolean = false, open: Boolean? = null, modifier: Modifier = Modifier, onLongClick: (() -> Unit)? = null, onClick: () -> Unit) {
    val p = LocalTeleply.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Column(modifier.fillMaxWidth().then(if (open != null) Modifier.semantics { stateDescription = if (open) "已展开" else "已收起" } else Modifier)) {
        if (!first) Box(Modifier.fillMaxWidth().height(1.dp).background(if (p.dark) p.line else p.panel))
        Column(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .background(if (pressed) p.pressed else if (selected) p.selected else Color.Transparent)
                .then(if (onLongClick == null) Modifier.clickable(interaction, indication=null, enabled=enabled,role=Role.Button,onClick=onClick)
                    else Modifier.combinedClickable(interactionSource=interaction,indication=null,enabled=enabled,role=Role.Button,onLongClickLabel="更多操作",onLongClick=onLongClick,onClick=onClick))
                .padding(horizontal = 4.dp, vertical = 14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (chat.app.isNotBlank()) HomeLogo(chat.app)
                Text(chat.title + when (open) { true -> " ▾"; false -> " ▸"; null -> "" }, style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                val ago = agoLabel(chat.updated)
                if (ago.isNotEmpty()) Text(ago, style = MaterialTheme.typography.bodySmall, color = p.muted, maxLines = 1)
            }
            if (first && chat.updated > 0) GuideTip("time", "右边的时间表示距离这条对话上次更新过了多久。")
            Row(Modifier.padding(top = 6.dp)) {
                val status = statusLabel(chat.status)
                Text(
                    status,
                    style = MaterialTheme.typography.note,
                    color = when (chat.status) { "running" -> p.success; "waiting" -> p.askGo; "failed" -> p.error; "unknown", "" -> p.amber; else -> p.muted },
                    fontWeight = if (chat.status == "running" || chat.status == "waiting") FontWeight.SemiBold else null,
                )
                val detail = when {
                    chat.group -> " · ${chat.childCount} 个" + if (chat.childRunning > 0) "，${chat.childRunning} 个运行中" else ""
                    branchLabel(chat.kind).isNotEmpty() -> " · ${branchLabel(chat.kind)}"
                    chat.kind == "subagent" -> " · 子智能体"
                    chat.kind == "delegated" -> " · 跨助手任务"
                    chat.folder.isNotBlank() -> " · ${chat.folder}"
                    else -> ""
                } + if (chat.delegatedFromTitle.isNotBlank()) " · 由「${chat.delegatedFromTitle}」指挥" else if (chat.kind.isNotBlank()) (if (chat.parentTitle.isNotBlank()) " · 属于「${chat.parentTitle}」" else " · 未分组") else ""
                if (detail.isNotBlank()) Text(detail, style = MaterialTheme.typography.note, color = p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (chat.preview.isNotBlank()) Text(chat.preview, style = MaterialTheme.typography.bodyMedium, color = p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 6.dp))
        }
    }
}

/** 子对话 N 个 · M 个运行中, or 收起子对话 (web .conv-fold): folds a row's children under it. */
@Composable
private fun FoldRow(open: Boolean, count: Int, running: Int, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val p = LocalTeleply.current
    Text(
        (if (open) "▾ 收起子对话" else "▸ 子对话 $count 个") + if (running > 0) " · $running 个运行中" else "",
        style = MaterialTheme.typography.note.copy(fontWeight = FontWeight.Medium),
        color = p.accent,
        modifier = modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button, onClick = onClick)
            .semantics { stateDescription = if (open) "已展开" else "已收起" }
            .padding(start = 16.dp, top = 2.dp, bottom = 12.dp),
    )
}

/** A child under its conversation (web .conv-child): a line on the left, its title, state and time. */
@Composable
private fun ChildRow(chat: Chat, parent: Chat, depth: Int, enabled: Boolean, modifier: Modifier, unlink: () -> Unit, onClick: () -> Unit) {
    val p = LocalTeleply.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Row(
        modifier.fillMaxWidth().height(IntrinsicSize.Min).clip(RoundedCornerShape(8.dp))
            .background(if (pressed) p.pressed else Color.Transparent)
            .clickable(interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick),
    ) {
        Box(Modifier.padding(start = (11 + 12 * (depth - 1)).dp, top = 8.dp, bottom = 8.dp).width(2.dp).fillMaxHeight().clip(RoundedCornerShape(1.dp)).background(p.line.copy(alpha = p.line.alpha / depth)))
        Column(Modifier.weight(1f).padding(start = 11.dp, end = 4.dp, top = 9.dp, bottom = 9.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                HomeLogo(chat.app.ifBlank { parent.app }, 16.dp)
                Spacer(Modifier.width(4.dp))
                Text(chat.title, style = MaterialTheme.typography.bodyLarge.copy(fontSize = 15.sp, fontWeight = FontWeight.Medium), color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                val ago = agoLabel(chat.updated)
                if (ago.isNotEmpty()) Text(ago, style = MaterialTheme.typography.bodySmall, color = p.muted, maxLines = 1, modifier = Modifier.padding(start = 8.dp))
                if (chat.kind == "delegated") {
                    Text("移出", style = MaterialTheme.typography.note, color = p.accent,
                        modifier = Modifier.clickable(enabled = enabled, role = Role.Button, onClick = unlink).padding(horizontal = 8.dp, vertical = 4.dp))
                }
            }
            Row(Modifier.padding(top = 2.dp)) {
                Text(statusLabel(chat.status), style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp), color = when (chat.status) { "running" -> p.success; "waiting" -> p.askGo; "failed" -> p.error; else -> p.muted })
                if (branchLabel(chat.kind).isNotEmpty()) Text(" · ${branchLabel(chat.kind)}", style = MaterialTheme.typography.bodySmall, color = p.muted)
                if (chat.kind in listOf("subagent","delegated")) Text(if(chat.kind == "subagent") " · 子智能体" else " · 跨助手任务", style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp), color = p.muted)
            }
        }
    }
}

/** No rows: say which filters apply, offer 清除筛选 and 新建对话 (spec 8.2). */
@Composable
internal fun EmptyList(s: ReaderState, vm: ReaderViewModel, searching: Boolean, clearQuery: () -> Unit) {
    val p = LocalTeleply.current
    val filtered = searching || s.listSource != "all" || s.listStatus != "all"
    // None of the desktop apps on this computer (web NO_APPS): say so, with 重试, instead of an empty list.
    if (s.knownApps()?.isEmpty() == true) {
        Column(Modifier.fillMaxWidth().padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("这台电脑上没有找到桌面应用", style = MaterialTheme.typography.titleMedium, color = p.text)
            Text("在电脑上安装 Codex、Claude 或 DeepSeek 桌面版，再点「重试」。", style = MaterialTheme.typography.note, color = p.muted)
            PillButton("重试", vm::retrySources)
        }
        return
    }
    Column(Modifier.fillMaxWidth().padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(if (s.error == null) "没有找到对话" else "暂时无法读取对话", style = MaterialTheme.typography.titleMedium, color = p.text)
        val conditions = buildList {
            if (s.listSource != "all") add("来源：" + listSourceIDs(s.listSource).joinToString("、") { sourceName(it, s.catalog) })
            if (s.listStatus != "all") add("状态：" + ListStates.toMap()[s.listStatus].orEmpty())
            if (searching) add("搜索：${s.query}")
        }
        if (conditions.isNotEmpty()) Text("当前条件：" + conditions.joinToString("，"), style = MaterialTheme.typography.note, color = p.muted)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (filtered) PillButton("清除筛选", { clearQuery(); vm.clearListFilters() })
            if (s.device != null) PillButton("新建对话", { vm.startNew(listSourceIDs(s.listSource).firstOrNull() ?: s.app) }, style = PillStyle.Primary)
        }
    }
}

// Sidebar (spec 4.2): in DrawerUi.kt since 0.9. Folds of the list and the sidebar are kept here.
internal const val FoldPrefs = "teleply_ui"
