package com.pocketagentdesk.teleply

import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.updateTransition
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first

private val digits = TextStyle(fontFeatureSettings = "tnum")

@Composable
internal fun LeftList(s: ReaderState, vm: ReaderViewModel, home: HomeState, open: Boolean, column: Boolean, close: () -> Unit,
                      modifier: Modifier = Modifier) {
    val ink = LocalTeleply.current.ink
    val foot = homeFoot()
    val still = rememberReducedMotion()
    val list = remember(home) { LazyListState() }
    var quick by remember(home) { mutableStateOf(false) }
    var archive by remember(home) { mutableStateOf(false) }
    val settings = { home.usage = false; quick = true }
    if (open) key(home) {
        LaunchedEffect(Unit) {
            while (true) {
                vm.refreshDevicePresence()
                delay(5000)
            }
        }
        LaunchedEffect(Unit) { vm.directoryQuota.refresh(vm.state.value) }
        if (home.usage) LaunchedEffect(Unit) {
            while (true) {
                delay(30000)
                vm.directoryQuota.refresh(vm.state.value)
            }
        }
        if (home.here && home.desk.book.more) LaunchedEffect(Unit) { vm.desk.show(HomeRowLimit) }
    }
    val loose = s.chat?.copy(app = s.app)?.takeIf {
        home.current != null && home.thingOf(home.current) == null && home.filter.allows(s.app)
    }
    val lines = remember(home, loose) {
        derivedStateOf {
            leftLines(home.recent, home.recentOpen, home.pins, home.pinsOpen, home.folders, home.openFolders, home.unfolded,
                home.current, home.thingOf(home.current), loose, home::loading)
        }
    }
    LeftPosition(home, list, open, column, lines)
    // Register after the navigation host's own back callback, including when the drawer was dragged in.
    if (home.usage || home.searching) BackHandler(open) {
        if (home.usage) home.usage = false else home.closeSearch()
    }
    Box(modifier.fillMaxHeight().background(ink.under).testTag("left-list")) {
        BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Start))
            .homeTop()) {
            val now = deskClock(vm.desk, home.things)
            Column(Modifier.fillMaxSize()) {
                if (home.searching) {
                    LeftFind(home)
                    LeftResults(s, vm, home, now, close)
                } else {
                    LeftTop(s, home, list, still, settings)
                    LeftDirectory(s, vm, home, list, lines.value, column, now, foot, still, close)
                }
            }
            if (!home.searching) {
                Spacer(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(foot + 128.dp).homeFade(ink.under))
                if (home.usage) Box(Modifier.matchParentSize().pointerInput(home) {
                    detectTapGestures { home.usage = false }
                })
            }
            if (open || column) Box(Modifier.align(Alignment.BottomCenter).padding(horizontal = 18.dp).padding(bottom = foot + 63.dp)) {
                if (column && s.screen == Screen.Reading) UndoBar(s.undo, vm::undoArchive, vm::dropUndo)
                else HomeToasts(s, vm)
            }
            if (!home.searching) {
                Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 18.dp).padding(bottom = foot + 1.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (s.hasUsage()) HomeRound(TeleplyIcons.Gauge, homeText("用量", "Usage"), Modifier.testTag("left-usage"),
                        big = true, on = home.usage) { home.usage = !home.usage }
                    HomeRound(TeleplyIcons.Archive, homeText("归档", "Archive"), Modifier.testTag("left-archive"), big = true) {
                        home.usage = false
                        archive = true
                    }
                    Spacer(Modifier.weight(1f))
                    if (!column || s.screen != Screen.Chats) HomeRound(TeleplyIcons.New, homeText("新建对话", "New conversation"),
                        Modifier.testTag("left-new"), big = true) {
                        home.usage = false
                        close()
                        if (s.screen == Screen.Reading) vm.back()
                    }
                    HomeRound(TeleplyIcons.Settings, homeText("设置", "Settings"), Modifier.testTag("left-settings"), big = true,
                        click = settings)
                }
                Box(Modifier.align(Alignment.BottomCenter).padding(horizontal = 10.dp).padding(bottom = foot + 63.dp)) {
                    LeftUsage(s, vm, home.usage, still, maxOf(160.dp, this@BoxWithConstraints.maxHeight - foot - 125.dp))
                }
            }
        }
    }
    if (quick) HomeQuick(s, vm, { quick = false }, home) { close(); vm.settings() }
    if (archive) ArchivedSheet(vm) { archive = false }
}

@Composable
private fun LeftUsage(s: ReaderState, vm: ReaderViewModel, show: Boolean, still: Boolean, room: Dp) {
    val motion = updateTransition(show, label = "usage")
    val scale by motion.animateFloat({ tween(if (targetState) 370 else 340, easing = GoldEase) }, label = "scale") {
        if (it || still) 1f else .12f
    }
    val opacity by motion.animateFloat({ tween(if (targetState) 140 else 160) }, label = "opacity") { if (it) 1f else 0f }
    if (show || motion.currentState || motion.isRunning) {
        UsagePanel(s, vm, Modifier.heightIn(max = room).testTag("usage-panel").graphicsLayer {
            transformOrigin = TransformOrigin(33.dp.toPx() / size.width, 1f + 37.dp.toPx() / size.height)
            scaleX = scale
            scaleY = scale
            alpha = opacity
        }.pointerInput(Unit) { detectTapGestures { } })
    }
}

@Composable
private fun LeftTop(s: ReaderState, home: HomeState, list: LazyListState, still: Boolean, settings: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val multiple = home.sources.size >= 2
    Row(Modifier.fillMaxWidth().padding(start = 23.dp, end = 9.dp, bottom = 6.dp).heightIn(min = 44.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Row(Modifier.widthIn(max = 252.dp).heightIn(min = 44.dp).clip(RoundedCornerShape(12.dp)).clickable(role = Role.Button, onClick = settings),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(TeleplyIcons.Window, null, Modifier.size(25.dp), ink.text)
                Spacer(Modifier.width(11.dp))
                Text(s.device?.label.orEmpty().ifBlank { homeText("我的电脑", "Computers") }, Modifier.weight(1f, fill = false),
                    color = ink.text, fontSize = 21.sp, lineHeight = 26.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.width(10.dp))
                Icon(TeleplyIcons.ChevronDown, null, Modifier.size(19.dp), ink.dim)
            }
        }
        LeftTool(TeleplyIcons.Search, homeText("搜索", "Search"), "left-search", still) {
            home.usage = false
            home.searching = true
        }
        if (multiple) LeftTool(TeleplyIcons.Sliders, homeText("只看哪几家", "Filter by assistant"), "left-filter", still,
            home.filter.on) { home.sifting = !home.sifting }
    }
    AnimatedVisibility(multiple && home.sifting,
        enter = if (still) EnterTransition.None else expandVertically(tween(340, easing = GoldEase), Alignment.Top) +
            slideInVertically(tween(340, easing = GoldEase)) { -it * 12 / 57 } + fadeIn(tween(340, easing = GoldEase)),
        exit = if (still) ExitTransition.None else shrinkVertically(tween(340, easing = GoldEase), Alignment.Top) +
            slideOutVertically(tween(340, easing = GoldEase)) { -it * 12 / 57 } + fadeOut(tween(340, easing = GoldEase))) {
        Row(Modifier.fillMaxWidth().height(57.dp).horizontalScroll(rememberScrollState()).padding(top = 1.dp, end = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp, Alignment.End)) {
            for (app in home.sources) key(app) {
                val on = app in home.filter.lit
                val dark = LocalTeleply.current.dark
                val fill = if (on) {
                    if (dark) Color(0xFF372E10) else Color(0xFFF9F0D2)
                } else if (dark) Color(0xFF282724) else Color(0xFFFBFBFA)
                val scale by animateFloatAsState(if (on) 1f else 0f, tween(if (still) 0 else 340, easing = GoldEase))
                val label = sourceName(app, s.catalog)
                Box(Modifier.size(44.dp).background(fill, CircleShape).testTag("left-source-$app")
                    .semantics { contentDescription = label }
                    .toggleable(on, interactionSource = null, indication = null, role = Role.Checkbox) {
                        home.tapSource(app)
                        list.requestScrollToItem(0)
                    }, contentAlignment = Alignment.Center) {
                    Box(Modifier.clearAndSetSemantics {}.graphicsLayer { alpha = if (home.filter.on && !on) .34f else 1f }) {
                        HomeLogo(app, 22.dp)
                    }
                    Box(Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp).size(17.dp)
                        .graphicsLayer { scaleX = scale; scaleY = scale }.background(HomeGold, CircleShape),
                        contentAlignment = Alignment.Center) {
                        Icon(TeleplyIcons.Check, null, Modifier.size(10.5.dp), Color.Black)
                    }
                }
            }
        }
    }
}

@Composable
private fun LeftTool(icon: ImageVector, label: String, tag: String, still: Boolean, on: Boolean = false, click: () -> Unit) {
    val touch = remember { MutableInteractionSource() }
    val amount by animateFloatAsState(if (on) 1f else 0f, tween(if (still) 0 else 340, easing = GoldEase))
    Box(Modifier.size(44.dp).testTag(tag).pressScale(touch, .88f)
        .clickable(touch, indication = null, role = Role.Button, onClick = click).semantics { contentDescription = label },
        contentAlignment = Alignment.Center) {
        Spacer(Modifier.size(40.dp).graphicsLayer {
            alpha = amount
            scaleX = if (still) 1f else .6f + .4f * amount
            scaleY = scaleX
        }.background(HomeGold, CircleShape))
        Icon(icon, null, Modifier.size(22.dp), if (on) Color(0xFF111113) else LocalTeleply.current.ink.text)
    }
}

@Composable
private fun LeftDirectory(s: ReaderState, vm: ReaderViewModel, home: HomeState, list: LazyListState, lines: List<LeftLine>, column: Boolean,
                          now: Long, foot: Dp, still: Boolean, close: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val dock = column && s.screen == Screen.Reading
    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize().testTag("left-rows"), state = list, contentPadding = PaddingValues(bottom = foot + 128.dp)) {
            if (dock) item("jobs") { NewJobDock(s, vm, ink.paper) }
            items(lines, key = { it.key }, contentType = { it::class }) { line ->
                Box(Modifier.animateItem(fadeInSpec = if (still) null else tween(180, delayMillis = 90),
                    placementSpec = if (still) null else tween(340, easing = GoldEase), fadeOutSpec = if (still) null else tween(80))) {
                    when (line) {
                        is LeftLine.Head -> LeftHeading(line, s, vm, home, close)
                        is LeftLine.Row -> LeftTopic(line, s, vm, home, close)
                        is LeftLine.Kid -> LeftChild(line, s, vm, home, now, close)
                        is LeftLine.More -> if (line.loading) {
                            Box(Modifier.height(40.dp).padding(start = 64.dp), contentAlignment = Alignment.Center) { HomeRing(null) }
                        } else Box(Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable { home.fetch(line.thing) }
                            .padding(start = 64.dp), contentAlignment = Alignment.CenterStart) {
                            Text(homeText("显示更多", "Show more"), fontSize = 14.5.sp, color = ink.dim)
                        }
                        is LeftLine.Loose -> Row(Modifier.padding(start = 32.dp).fillMaxWidth().heightIn(min = 44.dp)
                            .directorySelection(true, ink.paper).clickable(onClick = close).semantics { selected = true }
                            .padding(start = 10.dp, end = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                            HomeLogo(line.chat.app, 16.dp)
                            Text(line.chat.title, Modifier.padding(start = 6.dp), fontWeight = FontWeight.SemiBold,
                                fontSize = 15.sp, color = ink.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
        Spacer(Modifier.fillMaxWidth().height(10.dp).background(Brush.verticalGradient(listOf(ink.under, ink.under.copy(alpha = 0f)))))
        if (!home.here) ProgressLine(true)
        else if (home.things.isEmpty() && lines.lastOrNull() !is LeftLine.Loose) Text(homeText("还没有对话", "No conversations yet"),
            Modifier.align(Alignment.Center), color = ink.dim, fontSize = 15.sp)
    }
}

@Composable
private fun LeftHeading(line: LeftLine.Head, s: ReaderState, vm: ReaderViewModel, home: HomeState, close: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val color = if (line.empty) ink.dim else ink.text
    val folder = line.folder
    val (icon, title) = when (line.place) {
        LeftPlace.Recent -> TeleplyIcons.Clock to homeText("最近", "Recent")
        LeftPlace.Pin -> TeleplyIcons.Pin to homeText("置顶", "Pinned")
        LeftPlace.Chat -> (if (line.open) TeleplyIcons.OpenedFolder else TeleplyIcons.ClosedFolder) to homeFolder(folder)
    }
    val held: (() -> Unit)? = if (line.place != LeftPlace.Chat) null else ({
        val things = home.things.filter { it.project == folder }.sortedByDescending { it.at }
        val known = s.newableApps()
        // Whoever worked there last, unless the list leaves it out or it cannot begin one like that.
        val app = things.map { it.top.item.app }.firstOrNull { app ->
            (known == null || app in known) && home.filter.allows(app) && (folder.isNotBlank() || s.catalog.can(app) { it.newProjectless })
        } ?: vm.state.value.app
        val places = (things.map { it.top } + things.flatMap { it.members }).mapNotNull { it.rec?.cwd?.ifBlank { null } }
        close()
        vm.startIn(folderWish(folder, places), app)
    })
    Row(Modifier.padding(top = if (line.gap) 8.dp else 0.dp).fillMaxWidth().heightIn(min = 44.dp)
        .semantics { stateDescription = expandedWords(line.open) }
        .combinedClickable(enabled = !line.empty, role = Role.Button, onLongClick = held,
            onLongClickLabel = homeText("在这里新建对话", "New conversation here")) {
            when (line.place) {
                LeftPlace.Recent -> home.recentOpen = !line.open
                LeftPlace.Pin -> home.pinsOpen = !line.open
                LeftPlace.Chat -> home.openFolders = if (line.open) home.openFolders - folder else home.openFolders + folder
            }
        }.padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(icon, null, Modifier.size(22.dp), color)
        Text(title, color = color, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            fontWeight = if (line.place == LeftPlace.Chat) FontWeight.SemiBold else null)
    }
}

private fun expandedWords(open: Boolean) = if (open) homeText("已展开", "Expanded") else homeText("已折叠", "Collapsed")

@Composable
private fun LeftTopic(line: LeftLine.Row, s: ReaderState, vm: ReaderViewModel, home: HomeState, close: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val thing = line.thing
    val top = thing.top
    val active = if (top.mark != null || line.open) top else thing.members.minBy { it.status }
    val count = thing.count - 1
    Row(Modifier.padding(start = 32.dp).fillMaxWidth().height(IntrinsicSize.Min).heightIn(min = 44.dp)
        .directorySelection(line.bright, ink.paper)) {
        Row(Modifier.weight(1f).fillMaxHeight().heightIn(min = 44.dp)
            .clip(RoundedCornerShape(topStart = 22.dp, bottomStart = 22.dp)).homeRow(thing, top, s, vm, home, close)
            .semantics { selected = line.bright }.padding(start = 10.dp, end = if (count > 0) 6.dp else 20.dp),
            verticalAlignment = Alignment.CenterVertically) {
            HomeLogo(top.item.app, 16.dp)
            Spacer(Modifier.width(6.dp))
            Text(thing.name, Modifier.weight(1f), color = ink.text, fontSize = 15.sp, lineHeight = 20.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis, fontWeight = if (line.bright) FontWeight.SemiBold else null)
            if (active.mark != null) HomeSign(active, Modifier.padding(start = 8.dp))
            else if (top.kind == DeskWords.New) StateSign(StateMark.Unread, Modifier.padding(start = 8.dp))
        }
        if (count > 0) Box(Modifier.fillMaxHeight().testTag("unfold-" + line.key)
            .clickable(interactionSource = null, indication = null, role = Role.Button) {
                home.unfolded = if (line.open) home.unfolded - line.key else home.unfolded + line.key
                if (!line.open) home.fetch(thing)
            }.semantics {
                contentDescription = homeText("$count 个子任务", "$count subtasks")
                stateDescription = expandedWords(line.open)
            }.padding(start = 6.dp, end = 20.dp), contentAlignment = Alignment.CenterEnd) {
            Text(count.toString(), Modifier.widthIn(min = 18.dp), textAlign = TextAlign.End, style = digits, fontSize = 14.sp,
                color = if (line.open) ink.text else ink.dim, fontWeight = if (line.open) FontWeight.SemiBold else FontWeight.Medium)
        }
    }
}

@Composable
private fun LeftChild(line: LeftLine.Kid, s: ReaderState, vm: ReaderViewModel, home: HomeState, now: Long, close: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val member = line.member
    Row(Modifier.padding(start = 32.dp, bottom = if (line.last) 6.dp else 0.dp).fillMaxWidth().heightIn(min = 40.dp)
        .directorySelection(line.bright, ink.paper).homeRow(null, member, s, vm, home, close).semantics { selected = line.bright }
        .padding(start = 32.dp, end = 20.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        HomeLogo(member.item.app, 15.dp)
        Text(member.title, Modifier.weight(1f), fontSize = 15.sp, color = ink.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (member.mark != null) HomeSign(member)
        else Text(homeTime(member.item.at, now), fontSize = 13.5.sp, color = ink.dim, style = digits)
    }
}

/** Only opening the drawer (or changing conversation in a permanent column) can take the list away from the finger. */
@Composable
private fun LeftPosition(home: HomeState, list: LazyListState, open: Boolean, column: Boolean, lines: State<List<LeftLine>>) {
    LaunchedEffect(home, open, if (column) home.current else null) {
        if (!open) return@LaunchedEffect
        if (!column) list.scrollToItem(0)
        val current = home.current ?: return@LaunchedEffect
        snapshotFlow { home.here || list.isScrollInProgress }.first { it }
        if (list.isScrollInProgress) return@LaunchedEffect
        val owner = home.thingOf(current) ?: return@LaunchedEffect
        val place = leftLit(home.recent, home.recentOpen, home.folders, owner) ?: return@LaunchedEffect
        if (!column && place == LeftPlace.Recent) return@LaunchedEffect
        if (place == LeftPlace.Chat) home.openFolders += owner.project
        val root = owner.top.item.key
        val key = place.mark + root + if (root == current) "" else "/$current"
        val index = lines.value.indexOfFirst { it.key == key }
        if (index < 0) return@LaunchedEffect
        val target = index + if (column) 1 else 0
        snapshotFlow { list.layoutInfo.totalItemsCount == lines.value.size + (if (column) 1 else 0) || list.isScrollInProgress }
            .first { it }
        val layout = list.layoutInfo
        if (list.isScrollInProgress || column && layout.visibleItemsInfo.any { it.key == key }) return@LaunchedEffect
        list.scrollToItem(target, -layout.viewportSize.height / 2)
    }
}

@Composable
private fun LeftFind(home: HomeState) {
    val ink = LocalTeleply.current.ink
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(Unit) {
        focus.requestFocus()
        keyboard?.show()
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        HomeRound(TeleplyIcons.Back, homeText("返回", "Back"), big = true) { home.closeSearch() }
        Row(Modifier.weight(1f).heightIn(min = 50.dp).homeSurface().padding(start = 16.dp, end = 3.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Icon(TeleplyIcons.Search, null, Modifier.size(18.dp), ink.dim)
            Spacer(Modifier.width(10.dp))
            BasicTextField(home.find, { home.find = it }, Modifier.weight(1f).testTag("left-find").focusRequester(focus),
                singleLine = true, cursorBrush = SolidColor(ink.text), textStyle = TextStyle(color = ink.text, fontSize = 17.sp)) {
                Box {
                    if (home.find.isEmpty()) Text(homeText("搜索", "Search"), color = ink.dim, fontSize = 17.sp)
                    it()
                }
            }
            if (home.find.isNotEmpty()) LeftTool(TeleplyIcons.Close, homeText("清空", "Clear"), "left-clear",
                rememberReducedMotion()) { home.find = "" }
        }
    }
}

@Composable
private fun LeftResults(s: ReaderState, vm: ReaderViewModel, home: HomeState, now: Long, close: () -> Unit) {
    val ink = LocalTeleply.current.ink
    val words = home.find.trim()
    val terms = remember(words) { words.split(Regex("\\s+")).filter(String::isNotEmpty) }
    val things = home.things
    val filter = home.filter
    val matches = remember(things, terms, filter) {
        things.filter { filter.allows(it.top.item.app) }.mapNotNull { thing -> thing.match(terms)?.let { thing to it } }
            .sortedByDescending { it.first.at }
    }
    val run = home.desk.book.run
    var indexed by remember(home, run, words) { mutableStateOf<List<Chat>?>(null) }
    LaunchedEffect(home, run, words) {
        if (words.isNotEmpty()) {
            delay(250)
            indexed = vm.desk.searchIndex(words)
        }
    }
    val extras = remember(indexed, matches, things, s.hidden, s.chats, filter) {
        val found = indexed ?: return@remember emptyList()
        val shown = matches.mapTo(hashSetOf()) { it.first.top.item.key }
        // The regular chat list is not a search result. Only include local rows that also match these words.
        val local = s.chats.filter { chat ->
            terms.all { term -> listOf(chat.title, chat.folder, chat.preview, chat.app).any { it.contains(term, true) } }
        }
        homeSearchExtras(HomeBoard(things), filter.lit, shown, s.hidden, local + found)
    }
    Box(Modifier.fillMaxSize().imePadding()) {
        LazyColumn(Modifier.fillMaxSize(), state = remember(words) { LazyListState() },
            contentPadding = PaddingValues(bottom = homeFoot())) {
            items(matches, key = { it.first.row.id }) { (thing, hit) ->
                val note = (listOf(hit.title, hit.models) + hit.item.oldNames).distinct().filter { word ->
                    word != thing.name && terms.any { word.contains(it, true) }
                }.joinToString(" · ")
                LeftResult(thing.top.item.app, thing.name, hit.line(thing.name), homeTime(thing.at, now),
                    Modifier.homeRow(thing, thing.top, s, vm, home, close), hit, note)
            }
            items(extras, key = { "extra." + chatKey(it) }) { chat ->
                LeftResult(chat.app, chat.title, homeFolder(chat.folder), homeTime(chat.updated, now),
                    Modifier.clickable(enabled = !s.listLocked) { close(); vm.open(chat) })
            }
        }
        if (words.isNotEmpty() && indexed != null && matches.isEmpty() && extras.isEmpty()) {
            Text(homeText("没有找到", "No results"), Modifier.align(Alignment.Center), color = ink.dim, fontSize = 15.sp)
        }
    }
}

@Composable
private fun LeftResult(app: String, name: String, line: String, time: String, modifier: Modifier, hit: HomeMember? = null,
                       note: String = "") {
    val ink = LocalTeleply.current.ink
    Column(modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 24.dp, vertical = 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HomeLogo(app, 17.dp)
            Text(name, Modifier.weight(1f), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = ink.text,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (hit?.mark != null) HomeSign(hit) else Text(time, fontSize = 14.sp, style = digits, color = ink.dim)
        }
        Text(line, color = if (hit?.kind == DeskWords.New) ink.text else ink.dim, fontSize = 14.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (note.isNotEmpty()) Text(note, color = ink.dim, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
