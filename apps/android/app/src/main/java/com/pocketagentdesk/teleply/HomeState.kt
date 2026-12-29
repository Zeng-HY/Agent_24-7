package com.pocketagentdesk.teleply

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.referentialEqualityPolicy
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.launch

/** What the main page shows of an assistant's draft. It keeps the last one while the workspace belongs to an open conversation. */
@Immutable
internal data class MainDraft(val pick: NewPick = NewPick(), val words: String = "")

/** What the panel opens with: where the main page was tapped, or what is left to say about a message that was not sent. */
internal enum class NewEntry { Write, Choose, Add, Speak, Folders, Rename }

/** A new or renamed group, and the conversation that goes into it. */
internal data class NameRequest(val group: LayoutGroup?, val moving: Chat?)

/**
 * What the main page, the list on the left and a held row share: one picture of the computer's rows, which assistants the
 * list shows, and what is unfolded, looked for or typed. One per account and computer; the view model keeps it, so that
 * neither leaving a page nor turning the phone loses anything.
 *
 * Everything drawn from the rows is worked out when somebody shows it, and again only when it changed.
 */
@Stable
internal class HomeState(private val vm: ReaderViewModel, private val prefs: SharedPreferences, val key: String) {
    // ------------------------------------------------------------------------------------------------ what it is made of

    private var reader by mutableStateOf(vm.state.value, referentialEqualityPolicy())
    private var deskSource by mutableStateOf<State<DeskState>>(mutableStateOf(vm.desk.state.value), referentialEqualityPolicy())
    private var jobSource by mutableStateOf<State<List<NewJob>>>(mutableStateOf(vm.jobs.jobs.value), referentialEqualityPolicy())

    /** The states themselves, not their values: whoever calls this is not drawn again with every step on the computer. */
    fun feed(s: ReaderState, desk: State<DeskState>, jobs: State<List<NewJob>>) {
        reader = s
        deskSource = desk
        jobSource = jobs
    }

    val desk: DeskState get() = deskSource.value

    /** This computer has sent its list. */
    val here: Boolean by derivedStateOf { desk.on && desk.device == reader.device?.id }

    private var before by mutableStateOf(prefs.getBoolean("$key.threads", !vm.state.value.fixture))

    /** The new main page and list; an older computer keeps the pages it always had ([carriesHome]). */
    val modern: Boolean by derivedStateOf { carriesHome(desk, reader.device?.id, before) }

    /** What the computer said about it, null while it has not answered. */
    internal val answer: Boolean? by derivedStateOf {
        if (desk.device != reader.device?.id || !desk.on && desk.offered != false) null else modern
    }

    internal fun remember(modern: Boolean) {
        if (before == modern) return
        before = modern
        prefs.edit().putBoolean("$key.threads", modern).apply()
    }

    private val layout by derivedStateOf(referentialEqualityPolicy()) { reader.currentLayoutRows }
    private val listed by derivedStateOf(referentialEqualityPolicy()) { reader.chats }
    private val hidden by derivedStateOf(referentialEqualityPolicy()) { reader.hidden }

    /** The conversations as the ordinary list knows them, by key. */
    val chats: Map<String, Chat> by derivedStateOf { (layout.values + listed).associateBy(::chatKey) }

    // ------------------------------------------------------------------------------------------------ what there is

    private class Fetched(val run: String, val count: Int, val items: List<DeskItem>)
    private val fetched = mutableStateMapOf<String, Fetched>()
    private val extra by derivedStateOf {
        val book = desk.book
        fetched.filter { (id, f) -> f.run == book.run && book.rows[id]?.count == f.count }.mapValues { it.value.items }
    }

    /** Rows whose other conversations are on their way ([fetch]). */
    private val fetching = mutableStateMapOf<String, Boolean>()
    fun loading(thing: HomeThing) = thing.row.id in fetching

    /** The computer sends the first eight conversations of a row; the rest are asked for when it unfolds. */
    fun fetch(thing: HomeThing) {
        val row = thing.row
        if (thing.members.size >= thing.count || fetching.put(row.id, true) != null) return
        val run = desk.book.run
        vm.viewModelScope.launch {
            try {
                val items = vm.desk.thing(row.id) ?: return@launch
                val now = vm.desk.state.value.book
                // A late answer to an older question changes nothing.
                if (now.run == run && now.rows[row.id]?.count == row.count) fetched[row.id] = Fetched(run, row.count, items)
            } finally { fetching.remove(row.id) }
        }
    }

    private val board by derivedStateOf(referentialEqualityPolicy()) {
        if (here) homeBoard(desk, hidden, extra, chats) else HomeBoard(emptyList())
    }

    /** Every main conversation with the ones under it, in the computer's order. Not filtered. */
    val things: List<HomeThing> get() = board.things

    /** The three rows of the main page. The filter does not reach them. */
    val suggested: List<HomeSuggestion> by derivedStateOf { homeSuggestions(board.things, jobSource.value) }

    /** The list after the filter: the newest ten, the pinned ones, and the projects that still have something. */
    val recent: List<HomeThing> by derivedStateOf { homeRecents(board.things) { filter.allows(it) } }
    val pins: List<HomeThing> by derivedStateOf { board.things.filter { it.row.pinned && filter.allows(it.top.item.app) } }
    val folders: List<Pair<String, List<HomeThing>>> by derivedStateOf { homeProjects(board.things) { filter.allows(it) } }

    /** The row [chat] (see [chatKey]) stands in, itself or as one under it. */
    fun thingOf(chat: String?): HomeThing? = if (chat == null) null else board.things.firstOrNull { it.top.item.key == chat }
        ?: board.things.firstOrNull { thing -> thing.members.any { it.item.key == chat } }

    /** The open conversation's key; null on the main page. */
    val current: String? by derivedStateOf {
        reader.chat?.takeIf { reader.screen == Screen.Reading }?.let { chatKey(it.copy(app = reader.app)) }
    }

    /** 其他对话 beside the open one. */
    val others: List<HomeSuggestion.Topic> by derivedStateOf { homeOthers(board.things, current) }

    // ------------------------------------------------------------------------------------------------ which assistants

    val order = HomeAssistantOrder(prefs, "$key.order")
    private var chosen by mutableStateOf(prefs.getStringSet(key, emptySet()).orEmpty().toSet())

    /** The assistants of this computer in the person's own order. */
    val sources: List<String> by derivedStateOf {
        val catalog = reader.catalog
        val known = reader.knownApps() ?: catalog.order.takeIf { catalog.fromServer }.orEmpty()
        val all = known + board.things.map { it.top.item.app } + jobSource.value.map { it.app }
        order.visible(all.filter(::isValidAgentId).distinct(), catalog.order)
    }

    val filter: SourceFilter by derivedStateOf { SourceFilter(chosen, sources) }

    /** A mark in the filter row was tapped. */
    fun tapSource(app: String) {
        chosen = filter.tap(app).chosen
        prefs.edit().putStringSet(key, chosen).apply()
    }

    /** The only assistant shown that the draft already went to. A conversation opened and left afterwards keeps its own. */
    var aimed: String? = null

    // ------------------------------------------------------------------------------------------------ the list

    /** The filter row is open. */
    var sifting by mutableStateOf(false)
    private var recentShown by mutableStateOf(prefs.getBoolean("home.recent", true))

    /** 最近 is unfolded; the phone remembers it. */
    var recentOpen: Boolean
        get() = recentShown
        set(value) { recentShown = value; prefs.edit().putBoolean("home.recent", value).apply() }
    var pinsOpen by mutableStateOf(false)

    /** The unfolded projects, by the names [folders] gives them. */
    var openFolders by mutableStateOf(emptySet<String>())

    /** The rows whose children show: "recent.", "pin." or "chat." and the main conversation's key. */
    var unfolded by mutableStateOf(emptySet<String>())

    /** 剩余 above its button. */
    var usage by mutableStateOf(false)
    var searching by mutableStateOf(false)
    /** The words looked for. They never touch a draft. */
    var find by mutableStateOf("")

    fun closeSearch() {
        searching = false
        find = ""
    }

    /** The list is shut: what is open for a moment goes, the filter and everything unfolded stays. */
    fun rest() {
        sifting = false
        usage = false
        if (searching) closeSearch()
    }

    // ------------------------------------------------------------------------------------------------ the main page

    /** By assistant. */
    val drafts = mutableStateMapOf<String, MainDraft>()

    /** Where the bar of the main page stands; the dust above it follows. */
    val pull = GoldPull()

    /** This computer can turn speech into words. Kept here, so that the microphone does not come and go with the page. */
    var voice by mutableStateOf(false)

    // ------------------------------------------------------------------------------------------------ asked for by a held row

    var renaming by mutableStateOf<DeskRow?>(null)
    var moving by mutableStateOf<Chat?>(null)
    var naming by mutableStateOf<NameRequest?>(null)

    /** Opens what a row shows. False when the page moved on under the finger: another computer, a list that waits, an archived row. */
    fun open(member: HomeMember): Boolean {
        val now = vm.state.value
        val item = member.item
        // On the main page only the ordinary list is being read, and that waits for nobody. An open conversation may be in the
        // middle of something that another page would break off.
        val held = now.screen == Screen.Reading && now.listLocked
        if (now.visit != reader.visit || held || desk.device != now.device?.id || item.key in now.hidden) return false
        if (current != item.key) vm.open(item.chat(member.rec, chats[item.key]))
        return true
    }
}

/** The state of the computer in use, fed with what the page is drawn from. */
@Composable
internal fun rememberHomeState(s: ReaderState, vm: ReaderViewModel): HomeState {
    val prefs = LocalContext.current.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    val home = vm.home(homeSourceKey(s), prefs)
    val desk = vm.desk.state.collectAsStateWithLifecycle()
    val jobs = vm.jobs.jobs.collectAsStateWithLifecycle()
    home.feed(s, desk, jobs)
    LaunchedEffect(home) { snapshotFlow { home.answer }.collect { if (it != null) home.remember(it) } }
    return home
}

/**
 * 只看一家 also decides where a new conversation begins, once per choice. An assistant that cannot begin one gives way to the
 * first that can.
 */
@Composable
internal fun HomeAim(s: ReaderState, vm: ReaderViewModel, home: HomeState) {
    val workspace = vm.workspace.state.collectAsStateWithLifecycle()
    val now by androidx.compose.runtime.rememberUpdatedState(s)
    LaunchedEffect(home) {
        snapshotFlow {
            val ws = workspace.value
            val ready = now.screen == Screen.Chats && now.pendingNew == null && ws.key?.chat == "@new" && ws.ready && ws.pane == null
            Triple(home.filter.single, now.newableApps().orEmpty().takeIf { ready }, now.app)
        }.collect { (single, apps, app) ->
            if (single == null) home.aimed = null
            if (apps.isNullOrEmpty()) return@collect
            if (single != null && single != home.aimed && single in apps) {
                if (vm.aimNew(single)) home.aimed = single
            } else if (app !in apps) vm.aimNew(apps.first())
        }
    }
}
