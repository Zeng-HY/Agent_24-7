package com.pocketagentdesk.teleply

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/*
 * Where a new conversation will work. The panel has one row with the chosen folder's name; a tap unfolds the card with all of
 * them, and a new one gets its name in the card's last line.
 */

/** A folder the computer offers. [parent]: the folder it lies in, said only where another one of the list has the same name. */
@Immutable
internal data class NewFolder(val path: String, val name: String, val parent: String = "")

/** The same folder, however its path is written. */
internal fun String.folderPlace() = replace('\\', '/').trimEnd('/').lowercase()
internal fun String.folderTail() = replace('\\', '/').trimEnd('/').substringAfterLast('/')

/**
 * A folder somebody wants a new conversation in, while it is not known which of the computer's that is: the list on the left
 * knows its projects by their names, and another assistant may keep the same one elsewhere. [places]: where its conversations
 * work, the likeliest first. An empty [name] is the default folder.
 */
@Immutable
data class FolderWish(
    val name: String, val places: List<String> = emptyList(),
    /** Named by hand: it is to be made where it is not there yet. */
    val make: Boolean = false,
    /** The question may come up by itself. Not when only the assistant was changed, or the folder of the last time has gone. */
    val ask: Boolean = false,
    /** It is not among the computer's folders: the panel asks what to do. */
    val missing: Boolean = false,
)

/** What a heading of the list on the left stands for; a project without a name goes by its path there. */
internal fun folderWish(project: String, places: List<String>) = FolderWish(project.folderTail(),
    (listOf(project).filter { '/' in it || '\\' in it } + places).distinctBy { it.folderPlace() }, ask = true)

/** The one of the computer's folders that is meant: of several with its name the one its conversations work in, else by its place. */
internal fun FolderWish.among(rows: List<JSONObject>): String? {
    val offered = rows.map { it.string("path") to it.string("name") }.filter { it.first.isNotBlank() }
    val named = offered.filter { (path, label) -> label.equals(name, ignoreCase = true) || path.folderTail().equals(name, ignoreCase = true) }
    val here = places.map { it.folderPlace() }
    val known = here.firstNotNullOfOrNull { place -> named.find { (path, _) -> (place + "/").startsWith(path.folderPlace() + "/") } }
    return (known ?: named.firstOrNull() ?: here.firstNotNullOfOrNull { place -> offered.find { it.first.folderPlace() == place } })?.first
}

/** Its place as its own conversations tell it, good enough until the computer has listed its folders. */
internal fun FolderWish.likely(): String? =
    places.find { it.folderTail().equals(name, ignoreCase = true) && "/worktrees/" !in it.folderPlace() }

/** These two only work in folders of their own, whatever else there is on the computer. */
internal fun ownFolders(app: String) = app == "deepseek" || app == "antigravity"

internal fun WorkspaceState.folderRows(): List<JSONObject> = JSONObject(newData).optJSONObject("folders")?.rows("items") { it }.orEmpty()
/** The folders are what the computer has now, not what this phone kept of the last time. */
internal fun WorkspaceState.foldersCurrent(catalog: AgentCatalogSnapshot) =
    (if (catalog.info(key?.app.orEmpty()).legacy) "folders" else "models") in newCurrent

/**
 * The card's list: first the folders used from this phone ([recent]), then those the newest conversations work in ([newest],
 * a path or a name each), then the computer's order. A folder one conversation has for itself stays out unless it is [chosen].
 */
internal fun newFolders(
    rows: List<JSONObject>, recent: List<String> = emptyList(), newest: List<String> = emptyList(), chosen: String = "",
): List<NewFolder> {
    val here = chosen.folderPlace()
    val offered = rows.filter { it.string("path").isNotBlank() }.distinctBy { it.string("path").folderPlace() }
        .filter { !it.optBoolean("own") || it.string("path").folderPlace() == here }
        .map { NewFolder(it.string("path"), it.string("name").ifBlank { it.string("path").folderTail() }) }
    val all = if (here.isEmpty() || offered.any { it.path.folderPlace() == here }) offered else listOf(NewFolder(chosen, chosen.folderTail())) + offered
    val twice = all.groupingBy { it.name.lowercase() }.eachCount()
    val turn = (recent + newest).map { it.folderPlace() }.distinct().withIndex().associate { (i, place) -> place to i }
    return all.map { if (twice.getValue(it.name.lowercase()) > 1) it.copy(parent = it.path.folderPlace().substringBeforeLast('/', "").folderTail()) else it }
        .sortedBy { turn[it.path.folderPlace()] ?: turn[it.name.lowercase()] ?: Int.MAX_VALUE }
}

/** By the name; only when no name has [words], by the whole path. */
internal fun List<NewFolder>.find(words: String): List<NewFolder> {
    val said = words.trim()
    if (said.isEmpty()) return this
    return filter { it.name.contains(said, ignoreCase = true) }.ifEmpty { filter { said.folderPlace() in it.path.folderPlace() } }
}

private const val RecentKey = "new_folders_"

private fun recentFolders(context: Context, app: String): List<String> = runCatching {
    val array = JSONArray(context.getSharedPreferences("teleply_ui", Context.MODE_PRIVATE).getString(RecentKey + app, "[]"))
    (0 until array.length()).map { array.getString(it) }
}.getOrDefault(emptyList())

/** Remembers the project a new conversation went to, so the next one starts there (web lbr_new_folder). */
internal fun rememberFolder(context: Context, app: String, path: String) {
    if (path.isBlank()) return
    val list = (listOf(path) + recentFolders(context, app).filter { it != path }).take(8)
    context.getSharedPreferences("teleply_ui", Context.MODE_PRIVATE).edit().putString(RecentKey + app, JSONArray(list).toString()).apply()
}

/** Where the newest conversations work, one entry each: the path where the computer says it, else the project's name. */
private fun DeskBook.newest(): List<String> = list().sortedByDescending { it.at }.mapNotNull { row ->
    row.items.firstOrNull()?.let { live[it.key]?.cwd.orEmpty().ifBlank { it.folder } }?.ifBlank { null }
}

/** The list of the panel and its card. [data]: the computer's lists for a new conversation. */
@Composable
internal fun rememberNewFolders(vm: ReaderViewModel, app: String, data: JSONObject, chosen: String): List<NewFolder> {
    val context = LocalContext.current
    // Read once: a conversation that moves must not shuffle the list under the finger.
    val newest = remember(app) { vm.desk.state.value.book.newest() }
    return remember(app, data, chosen) {
        newFolders(data.optJSONObject("folders")?.rows("items") { it }.orEmpty(), recentFolders(context, app), newest, chosen)
    }
}

/** What the card shows: the question about a folder that is not there, the folders, the ones found, or the line that names a new one. */
internal enum class FolderPage { Ask, List, Find, Name }

/** The folder card of one panel. */
@Stable
internal class FolderPick {
    /** Null: shut, or on its way back into the row. */
    var page by mutableStateOf<FolderPage?>(null)
        private set
    /** The card is drawn: from the tap on the row until it is back in it. Nothing under it can be reached meanwhile. */
    var shown by mutableStateOf(false)
        private set
    /** Where the row stands in the window. */
    var row by mutableStateOf(Rect.Zero)
    /** The words of the first message; they get the keyboard back when they had it. */
    val message = FocusRequester()

    var hadKeyboard = false
    internal var last = FolderPage.List
        private set

    fun open(at: FolderPage = FolderPage.List) {
        last = at
        page = at
        shown = true
    }

    fun shut() { page = null }
    internal fun gone() { if (page == null) shown = false }
}

/** Unfolds the card and puts the keyboard away; the words get it back afterwards when they had it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun FolderPick.opener(): (FolderPage) -> Unit {
    val ime = WindowInsets.isImeVisible
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    return { at ->
        hadKeyboard = ime
        focus.clearFocus()
        keyboard?.hide()
        open(at)
    }
}

/** The panel's row: the chosen folder's name and nothing else; all of it opens the card. A golden dot: it has to be asked about. */
@Composable
internal fun FolderRow(o: NewChatOptions, folders: List<NewFolder>, known: Boolean, wish: FolderWish?, pick: FolderPick, enabled: Boolean) {
    val p = LocalTeleply.current
    val path = o.draft.string("folder")
    val name = when {
        wish != null -> wish.name
        o.folder.isNotEmpty() -> o.folder
        path.isNotBlank() -> folders.find { it.path.folderPlace() == path.folderPlace() }?.name ?: path.folderTail()
        !known && o.draft.string("projectless") != "1" -> ""
        o.offersDefault -> newLabel("默认文件夹", "Default folder")
        else -> newLabel("选择工作区", "Choose a workspace")
    }
    val open = pick.opener()
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).onGloballyPositioned { pick.row = it.boundsInWindow() }
        .testTag("new-project").clickable(enabled = enabled, role = Role.Button) {
            open(if (wish?.missing == true) FolderPage.Ask else FolderPage.List)
        }, verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(39.dp).padding(start = 2.5.dp)) {
            Icon(if (wish == null && o.folder.isNotEmpty()) TeleplyIcons.NewFolder else TeleplyIcons.ClosedFolder,
                newLabel("项目文件夹", "Project folder"), Modifier.size(24.dp), tint = p.muted)
        }
        val hint = wish == null && path.isBlank() && o.folder.isEmpty() && !o.offersDefault
        Text(name, Modifier.weight(1f), color = if (hint) p.muted else p.text, fontSize = 17.sp, maxLines = 1,
            overflow = TextOverflow.MiddleEllipsis)
        // Under the lightning of the row below.
        if (wish?.missing == true) Box(Modifier.width(35.dp), contentAlignment = Alignment.Center) { StateSign(StateMark.Waiting) }
    }
}

/** The card on its way out of the row: what of it shows, how round it is, and how far below its place it stands. */
internal class FolderGrowth(val top: Float, val bottom: Float, val radius: Float, val lift: Float)

internal fun folderGrowth(height: Float, line: Float, tall: Float, above: Float, shape: Float, move: Float, density: Float) =
    FolderGrowth(line * (1 - shape), height - (height - line - tall) * (1 - shape),
        (24 + 10 * shape) * density, (above - line) * (1 - move))

private class FolderOutline(val growth: FolderGrowth) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density) = with(growth) {
        Outline.Rounded(RoundRect(Rect(0f, top, size.width, bottom), CornerRadius(radius)))
    }
}

private class FolderMotion(still: Boolean) {
    val shape = Animatable(if (still) 1f else 0f)
    val move = Animatable(if (still) 1f else 0f)
    val opacity = Animatable(if (still) 1f else 0f)
    val veil = Animatable(if (still) 1f else 0f)
    var windowTop by mutableFloatStateOf(0f)
    var anchor by mutableStateOf<() -> Pair<Float, Float>?>({ null })

    suspend fun play(open: Boolean, fade: Boolean) = coroutineScope {
        val end = if (open) 1f else 0f
        if (open) withFrameNanos { }
        launch { veil.animateTo(end, tween(300, easing = LinearEasing)) }
        if (!fade) {
            launch { shape.animateTo(end, tween(if (open) 360 else 300, easing = GoldEase)) }
            launch { move.animateTo(end, tween(if (open) 420 else 300, easing = GoldEase)) }
        }
        val time = when {
            open -> 80
            fade -> 120
            else -> 100
        }
        opacity.animateTo(end, tween(time, if (open || fade) 0 else 200, LinearEasing))
    }

    fun frame(pick: FolderPick, naming: Boolean) = Modifier.onGloballyPositioned { windowTop = it.positionInWindow().y }
        .graphicsLayer {
            alpha = opacity.value
            clip = true
            if (this@FolderMotion.shape.value == 1f && move.value == 1f) {
                translationY = 0f
                shape = RoundedCornerShape(if (naming) 32.dp else 34.dp)
            } else {
                val (y, h) = anchor() ?: (8.dp.toPx() to 48.dp.toPx())
                val tall = minOf(h, size.height)
                val line = y.coerceIn(0f, size.height - tall)
                val above = pick.row.center.y - windowTop - tall / 2
                val growth = folderGrowth(size.height, line, tall, above, this@FolderMotion.shape.value, move.value, density)
                translationY = growth.lift
                shape = FolderOutline(growth)
            }
        }
}

/** The card itself, over the whole panel. */
@Composable
internal fun BoxScope.FolderCard(vm: ReaderViewModel, pick: FolderPick) {
    val p = LocalTeleply.current
    val c = vm.workspace
    val ws by c.state.collectAsStateWithLifecycle()
    val app = ws.key?.app ?: return
    val catalog = LocalAgentCatalog.current
    val legacy = catalog.info(app).legacy
    val data = remember(ws.newData) { JSONObject(ws.newData) }
    val o = remember(ws.newData, ws.saved, ws.newCurrent, catalog) { ws.firstOptions(catalog) }
    val wish = ws.wish
    val folders = rememberNewFolders(vm, app, data, if (wish == null) o.draft.string("folder") else "")
    LaunchedEffect(app) { if (legacy) c.loadNewFolders() }
    // The folder has turned up on the computer after all.
    LaunchedEffect(wish == null) { if (wish == null && pick.page == FolderPage.Ask) pick.shut() }

    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val still = rememberReducedMotion()
    val motion = remember(pick) { FolderMotion(still) }
    val open = pick.page != null
    val page = pick.page ?: pick.last
    val naming = page == FolderPage.Name
    val step = if (page == FolderPage.Find) FolderPage.List else page
    var words by remember { mutableStateOf(TextFieldValue()) }
    BackHandler {
        when (pick.page) {
            FolderPage.Find, FolderPage.Name -> {
                focus.clearFocus()
                keyboard?.hide()
                words = TextFieldValue()
                pick.open()
            }
            FolderPage.List -> if (wish?.missing == true) pick.open(FolderPage.Ask) else pick.shut()
            FolderPage.Ask -> pick.shut()
            null -> Unit
        }
    }
    LaunchedEffect(open) {
        if (!still) motion.play(open, !open && (naming || page == FolderPage.Find))
        if (!open && pick.page == null) {
            pick.gone()
            if (pick.hadKeyboard) {
                runCatching { pick.message.requestFocus() }
                keyboard?.show()
            } else keyboard?.hide()
        }
    }
    val fill = if (p.dark) Color(0xFF2E2D2A) else Color.White
    val close = newLabel("收起", "Close")
    Box(Modifier.matchParentSize().testTag("folder-veil").graphicsLayer { alpha = motion.veil.value }
        .background(p.scrim.copy(alpha = if (p.dark) .27f else .12f))
        .semantics { contentDescription = close }
        .clickable(interactionSource = null, indication = null, enabled = open, role = Role.Button, onClick = pick::shut))
    BoxWithConstraints(Modifier.matchParentSize()) {
        val room = maxHeight - 96.dp - 6.dp
        val resize = if (still) Modifier else Modifier.animateContentSize(tween(240, easing = GoldEase), Alignment.BottomCenter)
        var previous by remember { mutableStateOf(step) }
        val appear = remember(step) { Animatable(if (still || step == previous) 1f else 0f) }
        LaunchedEffect(step) {
            if (!still && step != previous) {
                previous = step
                appear.animateTo(1f, tween(120, easing = LinearEasing))
            }
        }
        Box(Modifier.align(Alignment.BottomCenter).padding(6.dp).fillMaxWidth().then(motion.frame(pick, naming))
            .testTag("folder-card").semantics { paneTitle = newLabel("选文件夹", "Choose a folder") }
            // Empty space inside the card must not hit the veil behind it.
            .background(fill).pointerInput(Unit) { awaitPointerEventScope { while (true) awaitPointerEvent() } }.then(resize)) {
            Column(Modifier.fillMaxWidth().graphicsLayer { alpha = appear.value }) {
                val reading = (if (legacy) "folders" else "models") in ws.newReading
                if (naming) {
                    FolderName(wish?.name ?: o.folder, open) {
                        if (pick.page == FolderPage.Name) {
                            c.chooseNewFolder(it)
                            pick.shut()
                        }
                    }
                } else if (step == FolderPage.Ask) {
                    // Kept for the way back into the row, when the answer is already given.
                    val asked = remember { wish?.name.orEmpty() }
                    if (ownFolders(app)) {
                        FolderAsk(newLabel("${catalog.name(app)} 里没有「$asked」", "“$asked” is not in ${catalog.name(app)}"))
                        FolderChoices(o, folders, data.has("folders"), reading, room - 48.dp, fill, pick, motion, c, false, words) { words = it }
                    } else FolderMissing(asked, o, pick, motion, c)
                } else {
                    FolderChoices(o, folders, data.has("folders"), reading, room, fill, pick, motion, c, wish == null, words) { words = it }
                }
            }
        }
        if (!open) Box(Modifier.matchParentSize().pointerInput(Unit) {
            awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
        })
    }
}

/** The head of the card when it asks: the golden dot of everything that waits for the person, and the question. */
@Composable
private fun FolderAsk(question: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(top = 8.dp).heightIn(min = 48.dp).testTag("folder-ask").padding(start = 14.dp, end = 18.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(21.dp), contentAlignment = Alignment.Center) { StateSign(StateMark.Waiting) }
        Text(question, Modifier.padding(start = 14.dp).semantics { heading() }, color = LocalTeleply.current.text, fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/** Nobody on this computer works in a folder [name]: make it, take the default one, or look for another. */
@Composable
private fun FolderMissing(name: String, o: NewChatOptions, pick: FolderPick, motion: FolderMotion, c: WorkspaceController) {
    val open = pick.page != null
    // On its way back the card shrinks to the line that was the answer.
    val lines = remember { mutableStateMapOf<String, Pair<Float, Float>>() }
    var answer by remember { mutableStateOf("") }
    fun at(line: String) = Modifier.onGloballyPositioned { lines[line] = it.positionInParent().y to it.size.height.toFloat() }
    SideEffect { motion.anchor = { lines[answer] ?: lines[""] } }
    FolderAsk(newLabel("电脑上没有「$name」文件夹", "No “$name” folder on this computer"), at(""))
    if (o.offers("create_folder") || o.app == "codex" || o.app == "claude") {
        NewFolderLine(newLabel("新建「$name」", "Create “$name”"), false, o, open, at("make")) {
            if (pick.page == null) return@NewFolderLine
            if (folderIssue(name) != null) return@NewFolderLine pick.open(FolderPage.Name)
            answer = "make"
            c.chooseNewFolder(name)
            pick.shut()
        }
    }
    if (o.offersDefault) FolderLine(newLabel("默认文件夹", "Default folder"), "folder-default", false, open, TeleplyIcons.House, at("default")) {
        if (pick.page == null) return@FolderLine
        answer = "default"
        c.pickFolder("")
        pick.shut()
    }
    FolderLine(newLabel("选别的文件夹", "Choose another folder"), "folder-others", false, open, TeleplyIcons.ClosedFolder) {
        if (pick.page != null) pick.open()
    }
    Spacer(Modifier.height(8.dp))
}

/** The line that makes a folder. The computer does not say that it can: the line stays, and a tap says why nothing happens. */
@Composable
private fun NewFolderLine(label: String, made: Boolean, o: NewChatOptions, open: Boolean, modifier: Modifier, click: () -> Unit) {
    val can = o.offers("create_folder")
    var notice by remember { mutableIntStateOf(0) }
    LaunchedEffect(notice) {
        if (notice != 0) {
            delay(4000)
            notice = 0
        }
    }
    val words = when {
        can || notice == 0 -> label
        o.current -> newLabel("电脑端更新以后才能新建", "Update Teleply on the computer first")
        else -> newLabel("还没连上电脑", "The computer has not answered yet")
    }
    FolderLine(words, "new-folder", made, open, TeleplyIcons.NewFolder, modifier, muted = !can) {
        if (can) click() else if (open) notice++
    }
}

/** [chosen]: the draft's folder is the one that counts; false while another one is asked for. */
@Composable
private fun FolderChoices(
    o: NewChatOptions, folders: List<NewFolder>, known: Boolean, reading: Boolean, room: Dp, fill: Color,
    pick: FolderPick, motion: FolderMotion, c: WorkspaceController, chosen: Boolean, words: TextFieldValue,
    change: (TextFieldValue) -> Unit,
) {
    val open = pick.page != null
    val search = folders.size > 6
    val create = o.offers("create_folder")
    val buttons = listOf(search, o.offersDefault, create || o.folderSilent).count { it }
    val available = (room - 16.dp - 4.dp - 48.dp * buttons).coerceAtLeast(96.dp)
    val height = minOf(48.dp * folders.size, 324.dp, available)
    val path = if (chosen) o.draft.string("folder").folderPlace() else ""
    val default = chosen && o.draft.string("projectless") == "1" && path.isEmpty() && o.folder.isEmpty()
    val made = chosen && create && o.folder.isNotEmpty()
    val results = remember(folders, words.text) { folders.find(words.text) }
    val index = results.indexOfFirst { it.path.folderPlace() == path }
    val initial = if (index < (height / 48.dp).toInt()) 0 else (index - 2).coerceAtLeast(0)
    val state = rememberLazyListState(initialFirstVisibleItemIndex = initial)
    var prior by remember { mutableStateOf(results) }
    LaunchedEffect(results) {
        if (prior != results) {
            prior = results
            state.scrollToItem(0)
        }
    }

    // Lazy items report offsets relative to the viewport. Keep the footer in the same (untranslated) column coordinates.
    var listTop by remember { mutableFloatStateOf(0f) }
    var footer by remember { mutableStateOf<Pair<Float, Float>?>(null) }
    val marked = Modifier.onGloballyPositioned { footer = it.positionInParent().y to it.size.height.toFloat() }
    SideEffect {
        motion.anchor = {
            val rows = state.layoutInfo.visibleItemsInfo
            val hit = rows.firstOrNull { it.index == index } ?: if (!open) rows.firstOrNull() else null
            when {
                default || made -> footer
                hit != null -> listTop + hit.offset to hit.size.toFloat()
                else -> null
            }
        }
    }
    fun choose(value: String) {
        if (pick.page == null) return
        c.pickFolder(value)
        pick.shut()
    }
    Spacer(Modifier.height(8.dp))
    if (search) {
        val keyboard = LocalSoftwareKeyboardController.current
        FolderInput(TeleplyIcons.Search, words, change, "folder-find", newLabel("找文件夹", "Find a folder"),
            Modifier.onFocusChanged { if (it.isFocused && pick.page == FolderPage.List) pick.open(FolderPage.Find) },
            open, done = { keyboard?.hide() })
    }

    if (folders.isNotEmpty()) {
        val overflow = 48.dp * results.size > height
        Box(Modifier.fillMaxWidth().height(height).onGloballyPositioned { listTop = it.positionInParent().y }) {
            LazyColumn(Modifier.fillMaxSize().testTag("folder-list"), state, userScrollEnabled = open,
                contentPadding = PaddingValues(bottom = if (overflow) 30.dp else 0.dp)) {
                items(results, key = { it.path }) { folder ->
                    FolderLine(folder.name, "folder:" + folder.path, folder.path.folderPlace() == path, open, parent = folder.parent) {
                        choose(folder.path)
                    }
                }
            }
            if (results.isEmpty()) FolderNotice(newLabel("没有这个文件夹", "No such folder"))
            if (overflow) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(34.dp)
                .background(Brush.verticalGradient(listOf(fill.copy(alpha = 0f), fill))))
        }
    } else if (!known) {
        if (reading) FolderNotice(newLabel("正在读取…", "Loading…"))
        else FolderNotice(newLabel("没读到，点一下重试", "Could not load. Tap to retry"),
            Modifier.clickable(enabled = open, role = Role.Button) { c.loadNewFolders() })
    } else if (!o.offersDefault) {
        FolderNotice(if (o.app == "deepseek")
            newLabel("电脑上的 DeepSeek 还没有工作区", "No workspace in DeepSeek on the computer yet")
        else newLabel("电脑上还没有项目文件夹", "No project folder on the computer yet"))
    }
    Spacer(Modifier.height(4.dp))
    if (o.offersDefault) {
        FolderLine(newLabel("默认文件夹", "Default folder"), "folder-default", default, open, TeleplyIcons.House,
            if (default) marked else Modifier) { choose("") }
    }
    if (create || o.folderSilent) {
        NewFolderLine(if (made) o.folder else newLabel("新建文件夹", "New folder"), made, o, open, if (made) marked else Modifier) {
            if (pick.page != null) pick.open(FolderPage.Name)
        }
    }
    Spacer(Modifier.height(8.dp))
}

@Composable
private fun FolderNotice(label: String, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 49.dp, end = 18.dp), contentAlignment = Alignment.CenterStart) {
        Text(label, fontSize = 17.sp, color = LocalTeleply.current.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun FolderLine(
    label: String, tag: String, checked: Boolean, enabled: Boolean, icon: ImageVector? = null, modifier: Modifier = Modifier,
    parent: String = "", muted: Boolean = false, click: () -> Unit,
) {
    val p = LocalTeleply.current
    Row(modifier.fillMaxWidth().heightIn(min = 48.dp).testTag(tag).semantics { if (checked) selected = true }
        .clickable(enabled = enabled, role = Role.Button, onClick = click).padding(start = 14.dp, end = 18.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (icon == null) Spacer(Modifier.width(21.dp)) else Icon(icon, null, Modifier.size(21.dp), tint = p.muted)
        Spacer(Modifier.width(14.dp))
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Text(label, Modifier.weight(1f, fill = false), color = if (muted) p.muted else p.text, fontSize = 17.sp,
                fontWeight = if (checked) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (parent.isNotEmpty()) Text(parent, Modifier.padding(start = 9.dp), color = p.muted, fontSize = 15.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (checked) Icon(TeleplyIcons.Check, null, Modifier.size(19.dp).testTag("folder-check"), tint = p.text)
    }
}

@Composable
private fun FolderInput(
    icon: ImageVector, value: TextFieldValue, change: (TextFieldValue) -> Unit, tag: String, hint: String,
    modifier: Modifier, enabled: Boolean, done: () -> Unit, trailing: (@Composable () -> Unit)? = null,
) {
    val p = LocalTeleply.current
    val style = TextStyle(color = p.text, fontSize = 17.sp)
    Row(Modifier.fillMaxWidth().padding(end = if (trailing == null) 18.dp else 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        BasicTextField(value, change, modifier.weight(1f).testTag(tag).semantics { contentDescription = hint },
            singleLine = true, enabled = enabled, textStyle = style, cursorBrush = SolidColor(FirstGold),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { done() }),
            decorationBox = { field ->
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(icon, null, Modifier.size(21.dp), tint = p.muted)
                    Spacer(Modifier.width(14.dp))
                    Box(Modifier.weight(1f)) {
                        if (value.text.isEmpty()) Text(hint, style = style, color = p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        field()
                    }
                }
            })
        trailing?.invoke()
    }
}

@Composable
private fun FolderName(name: String, open: Boolean, accept: (String) -> Unit) {
    val p = LocalTeleply.current
    var value by remember { mutableStateOf(TextFieldValue(name, TextRange(name.length))) }
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(open) {
        if (open) {
            focus.requestFocus()
            keyboard?.show()
        }
    }
    val trimmed = value.text.trim()
    val issue = folderIssue(trimmed)
    val valid = issue == null
    val done = { if (valid && open) accept(trimmed) }
    val disc = if (valid) Color.Black else if (p.dark) Color(0xFF484848) else Color(0xFFE5E5E5)
    val tick = if (valid) FirstGold else if (p.dark) Color(0xFFB8B8B8) else Color(0xFF777777)
    Spacer(Modifier.height(8.dp))
    FolderInput(TeleplyIcons.NewFolder, value, { value = it }, "new-folder-name", newLabel("文件夹名字", "Folder name"),
        Modifier.focusRequester(focus), open, done) {
        Box(Modifier.size(40.dp).clip(CircleShape).background(disc).testTag("folder-name-done")
            .clickable(enabled = valid && open, role = Role.Button, onClick = done), contentAlignment = Alignment.Center) {
            Icon(TeleplyIcons.Check, newLabel("就用这个名字", "Use this name"), Modifier.size(19.dp), tint = tick)
        }
    }
    if (issue != null && value.text.isNotEmpty()) {
        Text(issue, Modifier.padding(start = 49.dp, end = 18.dp, bottom = 12.dp), fontSize = 13.sp, color = p.error)
    } else Spacer(Modifier.height(8.dp))
}
