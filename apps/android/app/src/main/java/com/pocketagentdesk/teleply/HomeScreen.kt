package com.pocketagentdesk.teleply

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HomeScreen(d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier, menu: () -> Unit,
                        query: String, onQuery: (String) -> Unit, all: () -> Unit) {
    val p = LocalTeleply.current
    val prefs = LocalContext.current.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    var order by remember { mutableStateOf(HomeOrder.entries.firstOrNull { it.name == prefs.getString("home.order", "") } ?: HomeOrder.Newest) }
    var group by remember { mutableStateOf(HomeGroup.entries.firstOrNull { it.name == prefs.getString("home.group", "") } ?: HomeGroup.None) }
    var preview by remember { mutableStateOf(prefs.getBoolean("home.preview", true)) }
    var grid by rememberSaveable { mutableStateOf(false) }
    var search by rememberSaveable { mutableStateOf(query.isNotEmpty()) }
    var tuning by remember { mutableStateOf(false) }
    val list = rememberLazyListState()
    val overview = rememberLazyListState()
    val results = rememberLazyListState()
    val state = if (search) results else if (grid) overview else list
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    fun closeSearch() {
        keyboard?.hide()
        search = false
        onQuery("")
        if (s.query.isNotEmpty()) vm.searchChats("")
    }
    val ime = WindowInsets.isImeVisible
    BackHandler(s.screen == Screen.Chats && !ime && (grid || search)) {
        if (search) closeSearch() else grid = false
    }
    val childPage = d.board.things.firstOrNull { it.thread && it.row.id in d.open }
    LaunchedEffect(search, childPage?.row?.id) { if (search && childPage == null) focus.requestFocus() }
    LaunchedEffect(query) { if (search) results.scrollToItem(0) }
    LaunchedEffect(state.isScrollInProgress) { if (state.isScrollInProgress) d.swipe.open = null }
    LaunchedEffect(order, group) {
        prefs.edit().putString("home.order", order.name).putString("home.group", group.name).apply()
    }
    val legacy = d.board.things.none { it.thread }
    val sourceKey = homeSourceKey(s)
    var selected by remember(sourceKey) { mutableStateOf(prefs.getStringSet(sourceKey, emptySet()).orEmpty().toSet()) }
    val assistants = rememberAssistantOrder(s)
    val available = remember(d.board, selected, s.sources, s.catalog) {
        ((s.knownApps() ?: s.catalog.order.takeIf { s.catalog.fromServer }.orEmpty()) + d.board.things.map { it.top.item.app } + selected)
            .filter(::isValidAgentId).distinct()
    }
    val options = assistants.visible(available, s.catalog.order)
    val rows = remember(d.board, order, selected) { d.board.sorted(order).homeSources(selected) }
    val changeApps: (Set<String>) -> Unit = {
        selected = it
        prefs.edit().putStringSet(sourceKey, it).apply()
        list.requestScrollToItem(0)
        overview.requestScrollToItem(0)
        results.requestScrollToItem(0)
    }
    val sections = remember(rows, group, grid, options) {
        val grouping = if (grid && group == HomeGroup.None) HomeGroup.Project else group
        homeSections(rows.filter { it.status == HomeStatus.Quiet }, grouping, options)
    }
    val terms = remember(query) { query.trim().split(Regex("\\s+")).filter(String::isNotEmpty) }
    val matches = remember(rows, terms, search) {
        if (search) rows.mapNotNull { thing -> thing.match(terms)?.let { thing to it } } else emptyList()
    }
    // vm.searchChats already debounces typing. Search past the feed's row limit without
    // letting a delayed result from a different computer or a previous query leak through.
    val lookup = query.takeIf { search && terms.isNotEmpty() && s.query == query }.orEmpty()
    var indexed by remember(s.scope, s.device?.id, d.state.book.run, lookup) { mutableStateOf(emptyList<Chat>()) }
    LaunchedEffect(s.scope, s.device?.id, d.state.book.run, lookup) {
        if (lookup.isNotEmpty()) indexed = vm.desk.searchIndex(lookup)
    }
    val remote = remember(matches, query, s.chats, s.query, search, s.hidden, selected, d.board, indexed) {
        if (!search || terms.isEmpty() || s.query != query) emptyList() else {
            val shown = matches.flatMap { it.first.members }.mapTo(hashSetOf()) { it.item.key }
            homeSearchExtras(d.board, selected, shown, s.hidden, s.chats + indexed)
        }
    }
    if (childPage != null) {
        HomeChildren(childPage, d, s, vm, modifier)
        return
    }
    val nextPage = homeNextPage(d.state.book)
    val noHits = if (search) matches.isEmpty() && remote.isEmpty() else rows.isEmpty()
    val listGesture = if (grid && !search) Modifier.homeSwipeRight { grid = false } else Modifier
    BoxWithConstraints(modifier.background(p.page).windowInsetsPadding(WindowInsets.safeDrawing),
        contentAlignment = Alignment.TopCenter) {
        val cols = (maxWidth.value / (112 * LocalDensity.current.fontScale.coerceAtLeast(1f))).toInt().coerceIn(1, 4)
        Column(Modifier.widthIn(max = 660.dp).fillMaxSize()) {
            if (!search) Row(Modifier.fillMaxWidth().testTag("list-bar").padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                HomeButton(TeleplyIcons.Menu, homeText("打开导航", "Open directory"), Modifier.homeGlass(), click = menu)
                if (s.screen == Screen.Chats) NewConversationButton(s, vm, Modifier.homeGlass())
            }
            ProgressLine(s.busy)
            if (d.state.down) NoteBar(homeText("和电脑断开了，正在重新连", "Reconnecting to computer"), NoteTone.Connection)
            else FailureNote(s, vm)
            LazyColumn(Modifier.fillMaxWidth().weight(1f).then(listGesture).testTag("chat-list"), state = state,
                contentPadding = PaddingValues(bottom = 88.dp, top = if (search) 12.dp else 0.dp)) {
                if (search) {
                    for ((thing, hit) in matches) homeRow(thing, d, s, vm, preview, hit.takeIf { terms.isNotEmpty() })
                    items(remote, key = { "remote:${chatKey(it)}" }) { chat ->
                        ChatRow(chat, enabled = !s.listLocked, modifier = Modifier.padding(horizontal = 20.dp)) { vm.open(chat) }
                    }
                    if (s.query == query && terms.isNotEmpty()) {
                        moreItem(s, vm)
                        if (!s.busy && noHits && nextPage == null && selected.isEmpty()) item {
                            EmptyList(s, vm, true) { onQuery("") }
                        }
                    }
                } else {
                    item(key = "jobs") { NewJobDock(s, vm) }
                    for (thing in rows) if (thing.status != HomeStatus.Quiet) homeRow(thing, d, s, vm, preview)
                    for ((name, things) in sections) {
                        if (grid || group != HomeGroup.None) item(key = "section:$name") {
                            HomeHeading(name, group, s)
                        }
                        if (!grid) for (thing in things) homeRow(thing, d, s, vm, preview)
                        else for (cells in things.chunked(cols)) item(key = "cells:${cells.first().row.id}") {
                            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp)) {
                                for (thing in cells) key(thing.row.id) {
                                    HomeCell(thing, d, s, vm, Modifier.weight(1f))
                                }
                                if (cells.size < cols) Spacer(Modifier.weight((cols - cells.size).toFloat()))
                            }
                        }
                    }
                    if (noHits && !d.state.book.more && selected.isEmpty()) item { EmptyList(s, vm, false) {} }
                }
                if (nextPage != null && (!search || terms.isEmpty() || selected.isNotEmpty())) {
                    item(key = "more:$nextPage") {
                        val auto = selected.isEmpty() || noHits
                        LaunchedEffect(nextPage, auto, d.state.down) {
                            if (auto && !d.state.down && vm.state.value.visit == s.visit) vm.desk.show(nextPage)
                        }
                        TextButton(onClick = {
                            if (vm.state.value.visit == s.visit) {
                                if (d.state.down) vm.desk.connect() else vm.desk.show(nextPage)
                            }
                        }) { Text(homeText("加载更多对话", "Load more conversations")) }
                    }
                } else if (d.state.book.more && !search) item {
                    TextButton(onClick = all) { Text(homeText("更早的对话", "Older conversations")) }
                }
                if (noHits && selected.isNotEmpty() && !s.busy) item {
                    TextButton(onClick = { changeApps(emptySet()) }) {
                        Text(homeText("显示全部助手", "Show all assistants"), color = p.text)
                    }
                }
            }
        }
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(92.dp)
            .background(androidx.compose.ui.graphics.Brush.verticalGradient(listOf(
                p.page.copy(alpha = 0f), p.page.copy(alpha = .92f), p.page
            ))))
        Column(Modifier.widthIn(max = 660.dp).align(Alignment.BottomCenter).padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            NoticeToast(s.notice, { vm.notice(null) })
            UndoBar(s.undo, vm::undoArchive, vm::dropUndo)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (search) {
                    HomeButton(TeleplyIcons.Back, homeText("返回首页", "Back to home"), Modifier.homeGlass()) { closeSearch() }
                    SearchLine(query, onQuery, Modifier.focusRequester(focus), homeText("搜名称、项目、模型", "Name, project, model")) { vm.searchChats(query) }
                } else {
                    Row(Modifier.homeGlass()) {
                        HomeButton(TeleplyIcons.Search, if (legacy) "全部与搜索" else homeText("全部与搜索", "Search all")) {
                            if (legacy) all() else search = true
                        }
                        HomeButton(TeleplyIcons.Settings, homeText("怎么排", "Display options"),
                            if (selected.isEmpty()) Modifier else Modifier.background(HomeGold.copy(alpha = .25f), androidx.compose.foundation.shape.CircleShape)) { tuning = true }
                    }
                    RecentThreads(s, d, rows, vm, Modifier.weight(1f))
                }
            }
        }
    }
    if (tuning) TeleplySheet(homeText("怎么排", "Display options"), { tuning = false }) {
        var editing by remember(sourceKey) { mutableStateOf(false) }
        if (editing) {
            HomeOrderEditor(options, assistants) { editing = false }
            return@TeleplySheet
        }
        HomeSources(options, selected, changeApps) { editing = true }
        HomeChoice(listOf(homeText("列表", "List"), homeText("网格", "Grid")), if (grid) 1 else 0) {
            grid = it == 1
            tuning = false
        }
        val orders = listOf(homeText("最新在上", "Latest first"), homeText("最早在上", "Oldest first"),
            homeText("按创建时间", "Recently created"))
        HomeChoice(orders, order.ordinal) {
            order = HomeOrder.entries[it]
            list.requestScrollToItem(0)
            overview.requestScrollToItem(0)
        }
        HomeChoice(listOf(homeText("不分组", "Ungrouped"), homeText("按项目", "Project"), homeText("按助手", "Assistant")),
            group.ordinal) {
            group = HomeGroup.entries[it]
            list.requestScrollToItem(0)
            overview.requestScrollToItem(0)
        }
        SwitchRow(homeText("显示最后一句", "Show last message"), preview) {
            preview = it
            prefs.edit().putBoolean("home.preview", it).apply()
        }
        CardRow(homeText("全部对话与筛选", "All chats and filters"), { tuning = false; all() }, chevron = true)
    }
}

@Composable
private fun HomeHeading(name: String, group: HomeGroup, s: ReaderState) {
    val p = LocalTeleply.current
    val who = group == HomeGroup.Assistant
    Row(Modifier.fillMaxWidth().padding(start = 22.dp, end = 16.dp, top = 18.dp, bottom = 6.dp).semantics { heading() },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (who) HomeLogo(name, 17.dp) else Icon(TeleplyIcons.Project, null, Modifier.size(17.dp), p.muted)
        Text(if (who) sourceName(name, s.catalog) else homeFolder(name), color = p.muted, fontSize = 14.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

internal fun homeFolder(name: String) = name.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')
    .ifBlank { homeText("没放进项目", "No project") }

@Composable
private fun HomeCell(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier) {
    val p = LocalTeleply.current
    val member = thing.top
    Box(modifier.homeOpen(member, d, s, vm).heightIn(min = 70.dp)) {
        if (member.kind == DeskWords.New) HomeDot(Modifier.padding(top = 14.dp))
        Column(Modifier.padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                HomeLogo(member.item.app, 16.dp)
                Text(thing.name, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, color = p.text,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Text(homeTime(thing.at, d.now), Modifier.padding(start = 20.dp), fontSize = 12.sp, color = p.muted, maxLines = 1)
        }
    }
}
