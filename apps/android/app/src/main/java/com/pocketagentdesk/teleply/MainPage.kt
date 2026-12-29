package com.pocketagentdesk.teleply

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.compose.currentStateAsState
import java.util.Calendar
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import org.json.JSONObject

/** Opens the panel at [entry]. False when the page cannot begin one now: covered, signed out, or already opening one. */
internal fun beginNew(entry: NewEntry, s: ReaderState, vm: ReaderViewModel): Boolean {
    val now = vm.state.value
    if (now.visit != s.visit || now.screen != Screen.Chats || now.expired || now.pendingNew != null ||
        vm.workspace.state.value.pane != null) return false
    vm.workspace.entry = entry
    vm.startNew(now.app)
    return true
}

internal fun homeGreeting(hour: Int): String = when {
    hour < 5 -> homeText("夜深了", "It’s late")
    hour < 11 -> homeText("早上好", "Good morning")
    hour < 13 -> homeText("中午好", "Good day")
    hour < 18 -> homeText("下午好", "Good afternoon")
    else -> homeText("晚上好", "Good evening")
}

internal fun mainElapsed(started: Long, now: Long): String {
    if (started !in 1..now) return ""
    val minutes = (now - started) / 60_000
    return when {
        minutes < 1 -> ""
        minutes < 60 -> homeText("${minutes}分", "${minutes}m")
        else -> homeText("${minutes / 60}时", "${minutes / 60}h")
    }
}

/** Page pixels to haze dp. Its top is 335 above the lower edge of the input. */
internal fun mainPlace(page: Float, box: Rect?, rows: Float, words: List<Rect?>, density: Float): GoldPlace? {
    if (box == null) return null
    val width = page / density.toDouble()
    val across = width.coerceAtMost(560.0)
    val left = (width - across) / 2
    val lift = box.bottom / density.toDouble() - 335
    val blocks = words.filterNotNull().map {
        GoldBox(it.left / density - left, it.top / density - lift, it.right / density - left, it.bottom / density - lift)
    }
    return GoldPlace(across, blocks, rows / density - lift)
}

private class MainMarks {
    var page by mutableStateOf<LayoutCoordinates?>(null)
    var width by mutableFloatStateOf(0f)
    var box by mutableStateOf<Rect?>(null)
    var rows by mutableFloatStateOf(0f)
    val logo = mutableStateOf<Rect?>(null)
    val model = mutableStateOf<Rect?>(null)
    val level = mutableStateOf<Rect?>(null)
    val fast = mutableStateOf<Rect?>(null)

    @Composable
    fun word(slot: MutableState<Rect?>): Modifier {
        DisposableEffect(slot) { onDispose { slot.value = null } }
        return Modifier.onGloballyPositioned { slot.value = page?.localBoundingBoxOf(it, clipBounds = false) }
    }
}

/** [menu] is absent when the list stands beside the page. */
@Composable
internal fun MainPage(s: ReaderState, vm: ReaderViewModel, home: HomeState, menu: (() -> Unit)?, modifier: Modifier = Modifier) {
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    val down by remember(home) { derivedStateOf { home.desk.on && home.desk.down } }
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val resumed = lifecycle.isAtLeast(Lifecycle.State.RESUMED)
    val online = s.device?.connectable != false && !down
    val key = ws.key
    val ready = key?.chat == "@new" && key.app == s.app && ws.ready
    val available = ready && ws.pane == null
    LaunchedEffect(key, available, online, resumed) {
        if (available && online && resumed) vm.workspace.prepareNew()
    }
    LaunchedEffect(s.scope, s.device?.id) {
        home.voice = try {
            vm.voiceAvailable()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            true
        }
    }
    val live = if (ready) remember(ws.saved, ws.newData, ws.newCurrent, s.catalog) {
        MainDraft(ws.newPick(s.catalog), JSONObject(ws.saved).string("first_message"))
    } else null
    if (live != null) SideEffect { home.drafts[s.app] = live }
    val draft = live ?: home.drafts[s.app] ?: MainDraft()
    val marks = remember { MainMarks() }
    val animating = LocalHomeAnimating.current
    val sides = if (menu == null) WindowInsetsSides.Right else WindowInsetsSides.Horizontal
    CompositionLocalProvider(LocalHomeAnimating provides (animating && ws.pane == null && s.pendingNew == null)) {
        Box(modifier.fillMaxSize().background(LocalTeleply.current.ink.paper).testTag("home")) {
            Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(sides)).onGloballyPositioned {
                marks.page = it
                marks.width = it.size.width.toFloat()
            }) {
                if (draft.pick.bar) {
                    val density = LocalDensity.current.density
                    val place by remember(marks, density) {
                        derivedStateOf {
                            val words = listOf(marks.logo.value, marks.model.value, marks.level.value, marks.fast.value)
                            mainPlace(marks.width, marks.box, marks.rows, words, density)
                        }
                    }
                    val base = Modifier.align(Alignment.BottomCenter)
                    GoldGlow(home.pull, base.padding(bottom = homeFoot()).widthIn(max = 560.dp))
                    GoldHaze(home.pull, { place }, base.padding(bottom = homeFoot() + 95.dp).widthIn(max = 560.dp))
                }
                Column(Modifier.fillMaxSize().homeTop(), horizontalAlignment = Alignment.CenterHorizontally) {
                    Box(Modifier.fillMaxWidth().height(44.dp)) {
                        if (menu != null) HomeRound(TeleplyIcons.Menu, homeText("打开导航", "Open directory"),
                            Modifier.padding(start = 18.dp), click = menu)
                        Box(Modifier.align(Alignment.BottomCenter)) { ProgressLine(s.busy) }
                    }
                    if (down) NoteBar(homeText("和电脑断开了，正在重新连", "Reconnecting to computer"), NoteTone.Connection)
                    else FailureNote(s, vm)
                    Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        MainSuggestions(s, vm, home, marks)
                        if (menu != null && animating) HomeToasts(s, vm, Modifier.align(Alignment.BottomCenter).padding(horizontal = 18.dp))
                    }
                    MainBottom(s, vm, home, draft, live != null, marks)
                }
            }
        }
    }
}

@Composable
private fun MainGreeting() {
    fun hour() = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
    val current by produceState(hour()) { while (true) { delay(30_000); value = hour() } }
    Text(homeGreeting(current), Modifier.fillMaxWidth().semantics { heading() }, color = LocalTeleply.current.ink.text,
        fontSize = 30.sp, lineHeight = 42.sp, fontWeight = FontWeight.SemiBold, letterSpacing = .3.sp, textAlign = TextAlign.Center)
}

@Composable
private fun MainSuggestions(s: ReaderState, vm: ReaderViewModel, home: HomeState, marks: MainMarks) {
    val suggestions = home.suggested
    val clock = deskClock(vm.desk, suggestions)
    Column(Modifier.widthIn(max = 560.dp).fillMaxWidth().verticalScroll(rememberScrollState()).onGloballyPositioned {
        marks.rows = marks.page?.localBoundingBoxOf(it, clipBounds = true)?.bottom ?: 0f
    }) {
        MainGreeting()
        if (suggestions.isNotEmpty()) Spacer(Modifier.height(24.dp))
        suggestions.forEachIndexed { index, row ->
            key(row.id) {
                val tag = Modifier.testTag("main-suggestion-$index")
                when (row) {
                    is HomeSuggestion.Topic -> {
                        val now = row.active ?: row.member
                        val unread = now.kind == DeskWords.New
                        Suggestion(tag.homeRow(row.thing, row.member, s, vm, home), row.member.item.app, row.title,
                            now.line(row.title), unread, now.status == HomeStatus.Running, now, unread) { MainTime(now, row.thing.at, clock) }
                    }
                    is HomeSuggestion.Job -> {
                        val job = row.job
                        val title = job.text.lineSequence().firstOrNull { it.isNotBlank() }?.trim()?.take(80)
                            ?: newLabel("新对话", "New conversation")
                        val trouble = job.trouble()
                        Suggestion(tag.clickable(role = Role.Button) { vm.openJob(job) }, job.app, title,
                            newJobInline(job), trouble != null, trouble == null) {
                            if (trouble != null) MainSign { StateSign(if (trouble.failed) StateMark.Failed else StateMark.Waiting) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Suggestion(modifier: Modifier, app: String, title: String, line: String, strong: Boolean, ring: Boolean,
                       now: HomeMember? = null, unread: Boolean = false, trailing: @Composable RowScope.() -> Unit = {}) {
    val ink = LocalTeleply.current.ink
    Row(modifier.heightIn(min = 66.dp).padding(horizontal = 24.dp, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(13.dp)) {
        Box(Modifier.size(46.dp).background(ink.under, CircleShape), contentAlignment = Alignment.Center) {
            HomeLogo(app, 21.dp)
            if (ring) HomeRing(now?.part, Modifier.requiredSize(49.dp), size = 49.dp, line = 3.dp, stopping = now?.rec?.stopping == true)
        }
        // Fallback fonts can add leading to both lines. Keep it in the padding at normal size and grow with larger type.
        val lines = if (LocalDensity.current.fontScale <= 1f) Modifier.height(46.dp).wrapContentHeight(unbounded = true)
            else Modifier.heightIn(min = 46.dp)
        Column(Modifier.weight(1f).alignByBaseline().then(lines), verticalArrangement = Arrangement.Center) {
            val name = if (unread) Modifier.clearAndSetSemantics {
                contentDescription = homeText("$title，做完了，还没看", "$title, done, not read yet")
            } else Modifier
            Text(title, name, color = ink.text, fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (line.isNotBlank()) Text(line, Modifier.padding(top = 1.dp), color = if (strong) ink.text else ink.dim,
                fontSize = 14.5.sp, lineHeight = 20.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        trailing()
    }
}

/** A sign at the end of a row, as high as the name's line, however large the letters are. */
@Composable
private fun MainSign(sign: @Composable () -> Unit) =
    Box(Modifier.height(with(LocalDensity.current) { 24.sp.toDp() }), contentAlignment = Alignment.Center) { sign() }

@Composable
private fun RowScope.MainTime(now: HomeMember, at: Long, clock: Long) {
    if (now.status == HomeStatus.Waiting || now.status == HomeStatus.Checking) return MainSign { HomeSign(now) }
    val text = if (now.status == HomeStatus.Running) {
        now.rec?.plan?.count?.takeIf { it.total > 0 }?.short ?: mainElapsed(now.started, clock)
    } else homeTime(at, clock)
    if (text.isNotEmpty()) Text(text, Modifier.alignByBaseline(), color = LocalTeleply.current.ink.dim,
        style = TextStyle(fontFeatureSettings = "tnum"), fontSize = 14.sp, lineHeight = 24.sp, maxLines = 1)
}

@Composable
private fun MainBottom(s: ReaderState, vm: ReaderViewModel, home: HomeState, draft: MainDraft, enabled: Boolean, marks: MainMarks) {
    val pick = draft.pick
    var at by remember(pick.rail) { mutableStateOf<Int?>(null) }
    Column(Modifier.widthIn(max = 560.dp).padding(start = 18.dp, end = 18.dp, top = 18.dp, bottom = homeFoot())) {
        val ink = LocalTeleply.current.ink
        val title = pick.title.ifBlank { sourceName(s.app, s.catalog) }
        val level = pick.level(at)
        val label = homeText("模型与推理强度：", "Model and reasoning effort: ") + title + " " + level
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).heightIn(min = 44.dp).testTag("main-model").mainPress(label) {
                beginNew(if (pick.choosable) NewEntry.Choose else NewEntry.Write, s, vm)
            }.padding(start = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(marks.word(marks.logo)) { HomeLogo(s.app, 20.dp) }
                Spacer(Modifier.width(11.dp))
                Text(title, Modifier.weight(1f, fill = false).then(marks.word(marks.model)), color = ink.text,
                    fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (level.isNotEmpty()) {
                    Spacer(Modifier.width(9.dp))
                    Text(level, marks.word(marks.level), color = ink.text, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
            if (pick.offersFast || pick.fastSilent) {
                GoldFastButton(pick.fast, enabled, Modifier.offset(x = 4.dp).testTag("main-fast").then(marks.word(marks.fast))) {
                    if (pick.offersFast) vm.workspace.toggleNewFast()
                    else vm.notice(homeText("电脑端更新以后，新对话才有 Fast", "Update Teleply on the computer to use Fast here"))
                }
            }
        }
        if (pick.bar) NewEffortBar(pick, enabled, Modifier.testTag("main-effort"), pull = home.pull,
            preview = { at = it }) { vm.workspace.pickNewLevel(it) }
        Spacer(Modifier.height(10.dp))
        MainAsk(s, vm, draft.words, home.voice, marks)
    }
}

@Composable
private fun Modifier.mainPress(label: String, click: () -> Unit): Modifier {
    val touch = remember { MutableInteractionSource() }
    val pressed by touch.collectIsPressedAsState()
    val opacity by animateFloatAsState(if (pressed) .6f else 1f, tween(120), label = "press")
    return clickable(touch, indication = null, role = Role.Button, onClick = click)
        .clearAndSetSemantics { contentDescription = label }.graphicsLayer { alpha = opacity }
}

@Composable
private fun MainAsk(s: ReaderState, vm: ReaderViewModel, words: String, voice: Boolean, marks: MainMarks) {
    val sheets = LocalSheetHost.current
    DisposableEffect(sheets) { onDispose { sheets?.box = null } }
    val ink = LocalTeleply.current.ink
    val add = s.catalog.allowsNewAttachments(s.app)
    val line = remember(words) { words.take(120).replace("\r\n", " ").replace('\n', ' ').replace('\r', ' ') }
    val label = homeText("新建对话", "New conversation") + if (line.isBlank()) "" else homeText("：", ": ") + line
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).homeSurface().testTag("main-ask").onGloballyPositioned {
        sheets?.box = it.boundsInWindow()
        marks.box = marks.page?.localBoundingBoxOf(it, clipBounds = false)
    }.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        if (add) MainIcon("main-add", TeleplyIcons.Plus, homeText("添加附件或引用", "Add attachment or reference")) {
            beginNew(NewEntry.Add, s, vm)
        }
        Box(Modifier.weight(1f).heightIn(min = 56.dp).testTag("main-box").mainPress(label) {
            beginNew(NewEntry.Write, s, vm)
        }.padding(start = if (add) 0.dp else 12.dp, end = if (voice) 0.dp else 12.dp), contentAlignment = Alignment.CenterStart) {
            Text(line.ifBlank { homeText("想做什么？", "What would you like to do?") }, color = if (line.isBlank()) ink.dim else ink.text,
                fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (voice) MainIcon("main-mic", TeleplyIcons.Mic, homeText("语音输入", "Voice input")) {
            beginNew(NewEntry.Speak, s, vm)
        }
    }
}

@Composable
private fun MainIcon(tag: String, icon: ImageVector, label: String, click: () -> Unit) {
    val touch = remember { MutableInteractionSource() }
    Box(Modifier.size(46.dp).testTag(tag).pressScale(touch, .86f)
        .clickable(touch, indication = null, role = Role.Button, onClick = click)
        .semantics { contentDescription = label }, contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(22.dp), LocalTeleply.current.ink.text)
    }
}
