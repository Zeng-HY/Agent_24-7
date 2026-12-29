package com.pocketagentdesk.teleply

import org.json.JSONObject
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import java.util.UUID
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

/**
 * What the app keeps on this phone. Reading positions are no longer kept (10-27: every conversation opens at its latest
 * messages); the table that held them stays in the database as it was, so nothing stored before is lost or misread.
 */
interface ReaderStore {
    suspend fun remembered(origin: String): String = ""
    suspend fun rememberLogin(origin: String, name: String?) {}
    suspend fun source(app:String) {}
    suspend fun detail(key:ChatKey,kind:String):String? = null
    suspend fun detail(key:ChatKey,kind:String,value:String) {}
    suspend fun draft(key:ChatKey):String = ""
    suspend fun draft(key:ChatKey,text:String) {}
    suspend fun submissions(key:ChatKey):List<Submission> = emptyList()
    suspend fun submission(value:Submission) {}
    suspend fun begin(value:Submission) { submission(value); if(value.action=="send") draft(ChatKey(value.scope,value.device,value.chat,value.app),"") }
    suspend fun listGroup(value:String) {}
    suspend fun groupDelegated(enabled:Boolean) {}
    suspend fun preferences(): Preferences
    suspend fun setOrigin(origin: String)
    suspend fun appearance(theme: String, dynamic: Boolean)
    suspend fun selection(scope: String, device: String, chat: String, title: String)
    /**
     * 10-31 ([moveService]): whether this phone has left the old default service yet; and noting that it has, with
     * [origin] saved in place of the old address when that one had been saved. The place stays (unlike [setOrigin]):
     * it is the same service under another address.
     */
    suspend fun serviceMoved(): Boolean = true
    suspend fun serviceMoved(origin: String?) {}
    /** 12-07 ([chooseFirstSite]): true only while this phone has never kept a setting, a fresh install's first start. */
    suspend fun untouched(): Boolean = false
}
class NativeReaderStore(private val settings: SettingsStore, private val dao: ReadingDao) : ReaderStore {
    override suspend fun remembered(origin: String) = settings.remembered(origin)
    override suspend fun rememberLogin(origin: String, name: String?) = settings.rememberLogin(origin, name)
    override suspend fun source(app:String)=settings.source(app)
    override suspend fun detail(key:ChatKey,kind:String)=dao.detail(key.scope,key.device,key.app,key.chat,kind)
    override suspend fun detail(key:ChatKey,kind:String,value:String)=dao.detail(InteractionDraft(key.scope,key.device,key.app,key.chat,kind,value))
    override suspend fun draft(key:ChatKey)=dao.draft(key.scope,key.device,key.chat,key.app)?.text.orEmpty()
    override suspend fun draft(key:ChatKey,text:String)=dao.draft(ChatDraft(key.scope,key.device,app=key.app,chat=key.chat,text=text))
    override suspend fun submissions(key:ChatKey)=dao.submissions(key.scope,key.device,key.chat,key.app)
    override suspend fun submission(value:Submission)=dao.submission(value)
    override suspend fun begin(value:Submission)=dao.begin(value)
    override suspend fun listGroup(value:String) = settings.listGroup(value)
    override suspend fun groupDelegated(enabled:Boolean) = settings.groupDelegated(enabled)
    override suspend fun preferences() = settings.flow.first()
    override suspend fun setOrigin(origin: String) = settings.origin(origin)
    override suspend fun appearance(theme: String, dynamic: Boolean) = settings.appearance(theme, dynamic)
    override suspend fun selection(scope: String, device: String, chat: String, title: String) = settings.selection(scope,device,chat,title)
    override suspend fun serviceMoved() = settings.serviceMoved()
    override suspend fun serviceMoved(origin: String?) = settings.serviceMoved(origin)
    override suspend fun untouched() = settings.untouched()
}
/** [Launch]: the Teleply mark while the app finds out where it stands (0.9, web account page while booting). */
/** [Developer]: 开发者选项 under 设置 (0.9: the service address, the local demo and diagnostics, off the main pages). */
enum class Screen { Launch, Service, Login, Devices, Chats, Reading, Settings, Developer }
/**
 * 注册开没开, the three answers 登录 needs (11-29): [Unknown] until a read of `/account/config` answers — a read that
 * failed leaves it as it was, so a service out of reach at launch is not taken for one that turned sign-ups off.
 */
enum class EmailSignup { Unknown, Open, Closed }
/** How long an answer to [EmailSignup] stands: 登录 asks again once the last successful read is older than this (11-29). */
const val EmailSignupFreshMillis = 10 * 60 * 1000L
data class ReaderState(
    val screen: Screen = Screen.Launch, val settingsReturn: Screen = Screen.Service,
    /** Where 更改服务地址 goes back to; whether the server lets people register and reset passwords by email. */
    val serviceReturn: Screen = Screen.Login, val emailSignup: EmailSignup = EmailSignup.Unknown,
    /** A read of `/account/config` under way: 登录 says 正在确认是否开放注册… while nobody knows yet (11-29). */
    val lastHttpStatus: Int? = null,
    val rememberedLogin: String = "",
    val emailSignupReading: Boolean = false,
    val app:String="codex", val origin: String = "", val scope: String = "", val device: Computer? = null,
    val account: Account? = null, val chats: List<Chat> = emptyList(), val query: String = "",
    val listCursor: String? = null, val listMore: Boolean = false,
    val chat: Chat? = null, val messages: List<Message> = emptyList(), val cursor: String? = null,
    val older: Boolean = false, val newer: Boolean = false, val searchQuery: String = "",
    val hits: List<Message> = emptyList(), val hitCursor: String? = null, val hitMore: Boolean = false, val searched: Boolean = false,
    val busy: Boolean = false, val error: String? = null, val errorDetail: String? = null, val expired: Boolean = false,
    /** A line under 登录 that is not an error (web account page say): 账号已删除. */
    val accountNote: String? = null,
    val theme: String = "system", val dynamic: Boolean = false, val serverVersion: String = "",
    /**
     * [anchor]: the message the page shows first after the read numbered [scrollRevision], a search hit (jump); null
     * for every opening, which shows the latest messages at the bottom (user 10-27).
     */
    val anchor: ReadingPosition? = null, val scrollRevision: Int = 0, val fixture: Boolean = false,
    /** Web list display (spec 4.1): source "all" or one app; sort updated / created; status all / running / waiting / done; group none / project / app. */
    val listSource: String = "all", val listSort: String = "updated", val listStatus: String = "all", val listGroup: String = "mine",
    val layout: ConsoleLayout? = null, val layoutRevision: Long? = null, val layoutDevice: String = "", val layoutRows: Map<String,Chat> = emptyMap(),
    val layoutError: String? = null, val layoutBusy: Boolean = false,
    /** The list read again after 返回 (12-06): it shows the progress line but leaves rows and chips usable (see [listLocked]). */
    val listRefreshing: Boolean = false,
    /** Page meta of the open conversation (title, folder, status, runtime) for the context ring and 会话状态. */
    val runtime: String = "{}",
    /** Sidebar tree from /api/chat/projects (spec 4.2). */
    val tree: String = "{}", val treeError: String? = null,
    /** A new conversation waiting for its sheet: from a project's ＋ or the title bar (spec 4.2, 4.4). */
    val pendingNew: NewTarget? = null,
    /** Rows archived from here, kept off the list until 撤销 (a refresh would bring them back for a moment). */
    val hidden: Set<String> = emptySet(),
    /** The bar under the list after a swipe: 对话已归档 with 撤销; [ArchiveUndo.waiting] while Claude still reads it back. */
    val undo: ArchiveUndo? = null,
    /** One line shown at the bottom for a moment: why an archive or a restore did not happen. */
    val notice: String? = null,
    /** Children fetched past the first ones a row carries (再显示), by row key. */
    val groupDelegated:Boolean = false, val delegationInfer:Boolean? = null, val delegationInferBusy:Boolean = false,
    val moreKids: Map<String, List<Chat>> = emptyMap(),
    /** A new conversation just opened from its job: its first message shows until the record has it (web handoff). */
    val handoff: NewHandoff? = null,
    /** Which desktop apps the computer in use has (0.9.1): what the list chips, ⋯ 来源 and 新建对话 offer. */
    val sources: SourceInfo = SourceInfo(),
    /** Assistant manifests for the computer in use (plan §6.1); defaults to the three built-ins. */
    val catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin,
    // A → B → A must not revive work from the first visit to A.
    val selectionId: UUID = UUID.randomUUID(),
) {
    val visit = device?.let { DeviceVisit(origin, scope, it.id, selectionId) }
    val currentLayoutRows get() = if (layoutDevice == device?.id) layoutRows else emptyMap()
}

data class DeviceVisit(val origin: String, val scope: String, val device: String, val selectionId: UUID)

private fun ReaderState.leaveDevice() = copy(
    device=null, selectionId=UUID.randomUUID(), chats=emptyList(), moreKids=emptyMap(),
    hidden=emptySet(), undo=null, notice=null, layout=null, layoutDevice="", layoutRows=emptyMap(),
    layoutRevision=null, layoutError=null, layoutBusy=false,
)

/**
 * The desktop apps a computer has (0.9.1), as its service reports them: remote.py keeps only the groups of the apps it
 * found there (machines.installed_apps, or "apps" in remote_config.json) in the sidebar tree, each with or without
 * conversations, so an app with no conversations yet is still there and an app that is not installed is not.
 * [apps] null: not known yet for [device]. [cached]: this phone's copy from an earlier visit, shown while the computer
 * is asked again. [failed]: why it could not be asked this time (a copy, if there is one, keeps showing).
 */
data class SourceInfo(val device: String = "", val apps: List<String>? = null, val loading: Boolean = false, val failed: String? = null, val cached: Boolean = false)

/** The desktop apps, in the order the web and the sidebar show them (from the active catalog's defaults). */
val SourceOrder: List<String> get() = AgentCatalogSnapshot.Builtin.order

/** The list's rows and chips wait for an action under way, except the read again after 返回 (12-06). */
val ReaderState.listLocked: Boolean get() = busy && !listRefreshing

/** The list as the computer has it: no other grouping, order, filter or search is on. */
fun ReaderState.showsDesk(): Boolean = listGroup == "mine" && listSort == "updated" && listSource == "all" && listStatus == "all" && query.isBlank()

/** What the computer in use offers; null while not known (never another computer's list). */
fun ReaderState.knownApps(): List<String>? = sources.apps?.takeIf { device != null && sources.device == device.id }

/** Apps on this computer that support starting a new conversation (`capabilities.new`). */
fun ReaderState.newableApps(): List<String>? = knownApps()?.filter { catalog.can(it) { c -> c.new } }

/** Where a new conversation starts: [wanted] when this computer has it, otherwise the first app it has. */
fun ReaderState.newApp(wanted: String): String =
    newableApps()?.let { apps -> if (wanted in apps) wanted else apps.firstOrNull() }
        ?: knownApps()?.let { apps -> if (wanted in apps) wanted else apps.firstOrNull() ?: wanted }
        ?: wanted

/** The apps of a sidebar tree (/api/chat/projects), ordered by [catalog] with unknown valid ids kept at the end. */
fun treeApps(tree: org.json.JSONObject, catalog: AgentCatalogSnapshot = AgentCatalogSnapshot.Builtin): List<String> {
    val order = catalog.order
    val seen = linkedSetOf<String>()
    val ids = tree.rows("apps") { it.string("app").trim() }.filter { isValidAgentId(it) && seen.add(it) }
    val indexed = ids.withIndex()
    return indexed.sortedWith(compareBy({ val pos = order.indexOf(it.value); if (pos >= 0) pos else Int.MAX_VALUE }, { it.index })).map { it.value }
}
data class NewHandoff(val app: String, val id: String, val text: String)
/**
 * Where a conversation's page stood (B09): its first item on screen ([item]; [message] when that is a message) and how
 * far it was scrolled past ([offset]), in the read numbered [revision] ([ReaderState.scrollRevision]). [follow] is
 * whether the page was following new output then, so a redraw goes back to the same habit (11-16).
 */
data class ReadingPlace(val key: ChatKey, val revision: Int, val item: Int, val message: String?, val offset: Int, val follow: Boolean = false)
/** A new conversation's page before it exists (web preview id new:…). */
fun isNewPage(chat: Chat?) = chat?.id?.startsWith("new:") == true
data class ArchiveUndo(val chat: Chat, val index: Int, val waiting: Boolean, val serial: Long,
                       val visit: DeviceVisit, val archiving: Deferred<Boolean>)
internal fun childTarget(child:Chat,parent:Chat?):Chat = when {
    child.readable == true || child.kind != "subagent" -> child
    parent != null && (child.parent.isBlank() || (parent.app == child.app && parent.id == child.parent)) -> parent
    else -> Chat(child.parent,child.parentTitle.ifBlank { "对话" },app=child.app)
}

/** A row's key in the list: its source and id. */
fun chatKey(chat: Chat) = chat.app + ":" + chat.id
/**
 * [text] is the first message carried over when the source is switched inside the sheet ([switching]: keep it open).
 * [open] false: only the draft changes its assistant, the sheet stays away (the main page, [ReaderViewModel.aimNew]).
 */
data class NewTarget(val app:String,val folder:String,val projectless:Boolean,val text:String="",val switching:Boolean=false,val restore:NewJob?=null,val open:Boolean=true,val wish:FolderWish?=null)
/** 中国大陆 ([TeleplySite.China]): the service built in, its domain since 10-31 (deploy/relay); an empty saved address means it. */
/** The longest a message waits for a model or permission chosen just before it (遥应二代). */
private const val SettleMs = 20_000L
const val DefaultOrigin = "https://app.pocketagentdesk.com"
/** 海外 ([TeleplySite.Global], 12-07): the second Teleply service, in Tokyo, with accounts of its own. */
const val GlobalOrigin = "https://global.pocketagentdesk.com"
/** The default before 10-31, the service's IP. The service still answers there; [moveService] takes phones off it once. */
const val OldDefaultOrigin = "https://8.166.15.235"

/**
 * [defaultOrigin] is used until another service address is set under 设置 → 更改服务地址 (0.9: none to type at first).
 * [prepare] runs as the app starts, before the saved service is read: the move off the old default (10-31, [moveService]).
 * [accountDeleted] runs once 删除账号 is done, for what the phone keeps of the account outside the app's pages: the
 * background check of a conversation (10-31; 退出登录 leaves it on).
 */
class ReaderViewModel(private val store: ReaderStore, private val defaultOrigin: String = DefaultOrigin, private val prepare: suspend () -> Unit = {}, private val accountDeleted: () -> Unit = {}, private val now: () -> Long = { System.currentTimeMillis() }, private val apiFactory: (String) -> ReadApi) : ViewModel() {
    private val mutable = MutableStateFlow(ReaderState())
    val state: StateFlow<ReaderState> = mutable.asStateFlow()
    private var api: ReadApi? = null
    /** The local demo's computer, for tests: what it was asked. */
    internal val fixtureWorld get() = (api as? FixtureApi)?.world
    internal val agentCatalog = AgentCatalog()
    val composer=ChatController(viewModelScope,store)
    internal val goldSpeak = GoldSpeak(this, viewModelScope)
    /** Who listens at the moment. The phone has one microphone: a held row does not take it from a draft. */
    internal var recording: PcVoice? = null
    private var homeState: HomeState? = null
    /** What the main page and the list on the left share, of the computer in use only ([homeSourceKey]). */
    internal fun home(key: String, prefs: android.content.SharedPreferences): HomeState =
        homeState?.takeIf { it.key == key } ?: HomeState(this, prefs, key).also { homeState = it }
    val workspace=WorkspaceController(viewModelScope,store,now)
    val jobs=NewChatJobs(viewModelScope,store)
    /** 遥应二代: what is going on on the computer, pushed by it; an older computer has none of it ([DeskState.on]). */
    val desk=DeskLink(viewModelScope)
    internal val directoryQuota = DirectoryQuota(viewModelScope, now)
    private val bumps = ChatBumps(mutable, desk.state, viewModelScope, now)
    /** Does something there; when it did not work, one line says why. */
    fun onDesk(work:suspend DeskLink.() -> DeskOutcome) { viewModelScope.launch { desk.work().let { if(!it.ok && it.text.isNotEmpty()) notice(it.text) } } }
    /** Words taken back stand in the input again, with their files when they came from this phone, or below what is written there; 不要了 throws them away. */
    internal fun takenBack(key:String,q:DeskQueued,sent:Submission?) {
        val c=composer.state.value
        if(q.moment=="held" || c.key?.let { "${it.app}:${it.chat}" }!=key) notice(if(q.moment=="held") "不发了" else "撤回了")
        else if(c.draft.isNotBlank()) composer.replaceDraft(c.draft.trimEnd()+"\n"+q.text)
        else if(sent!=null) composer.restore(sent) else composer.replaceDraft(q.text)
        sent?.let(composer::dismiss)
    }
    /** Where this phone keeps answer thumbs and originals (§7): set by the app; null in tests, which clear nothing. */
    var mediaDir:java.io.File?=null
    /** The whole reason of a grey note tapped in an answer (§6.4), shown over the page until 知道了. */
    val answerNote = MutableStateFlow<FileNote?>(null)
    fun showAnswerNote(note: FileNote) { answerNote.value = note }
    fun dismissAnswerNote() { answerNote.value = null }
    init {
        composer.catalog={ state.value.catalog }
        workspace.catalog={ state.value.catalog }
        composer.extras={workspace.sendExtras()};composer.boundSettings={workspace.boundSettings()};composer.sentExtras={k,extra -> workspace.clearSent(k,extra)};composer.restoreExtras={k,extra -> workspace.restoreSent(k,extra)};workspace.changed={ composer.refreshControl() }
        // No state poll while a tap waits on the computer (web claude-ui.js `choosing`).
        composer.pollPaused={ workspace.state.value.busy || workspace.state.value.pressing || composer.state.value.submitting }
        workspace.stateRead={ k,raw -> composer.applyState(k,raw) }
        // Each read of Claude's state lets a press that can no longer land go quietly (10-27), and prefetches its catalog when quiet.
        composer.seen={ k ->
            workspace.claudeStateRead(k)
            val raw = runCatching { JSONObject(composer.state.value.control.raw) }.getOrNull()
            if (raw != null) workspace.prefetchClaudeCatalog(k, raw.optJSONObject("settings")?.optString("model").orEmpty(), raw.optBoolean("catalog_quiet"))
        }
        composer.onCompactionEnded={ k -> refreshRuntimeMeta(k) }
        composer.onSend = bumps::sending
        jobs.onSubmit = bumps::creating
        composer.deskRecord={ k -> desk.state.value.recordOf(k) }
        composer.settled={ k -> withTimeoutOrNull(SettleMs) { desk.settled("${k.app}:${k.chat}") } }
        // A turn began, waits or is over: what only the old state knows (a goal, the context) is read again too.
        viewModelScope.launch {
            desk.state.map { d -> d.record(d.open)?.let { listOf(it.key,it.turn,it.state) } }.distinctUntilChanged().drop(1).collect { if(it!=null) composer.refreshControl(fresh=false) }
        }
        workspace.created={ job -> jobCreated(job) }
        workspace.adopted={ job -> jobs.adopt(job) }
        workspace.restored={ job -> if (jobs.current(job.request)==job) jobs.drop(job) }
        jobs.settle={ job -> if(isNewPage(state.value.chat) && state.value.chat?.id==job.preview) finishJob(job) }
    }
    fun switchSource(app:String) = operation { g ->
        pendingNotification=null
        require(isValidAgentId(app)) { "来源应用无效" }
        api=api?.forSource(app)
        if(!state.value.fixture) store.source(app)
        commit(g) { it.copy(app=app,chat=null,messages=emptyList(),chats=emptyList(),anchor=null,screen=if(it.device!=null) Screen.Chats else it.screen,query="",listCursor=null,listMore=false) }
        persistSelection(state.value.scope,state.value.device?.id.orEmpty(),"","")
        loadChats(g)
    }
    private var pendingNotification:WatchTarget?=null
    fun openNotification(target:WatchTarget) { pendingNotification=target;operation { g ->
        val s=state.value;val key=target.key
        require(sameService(s.origin,target.origin) && s.scope==key.scope && s.account!=null) { "通知登录范围已变化，请重新选择会话" }
        api?.close();api=apiFactory(s.origin).forSource(key.app)
        val service=requireNotNull(api);val account=service.account()
        val device=account.devices.firstOrNull { it.id==key.device && it.connectable } ?: error("通知对应电脑不可用")
        currentCoroutineContext().ensureActive()
        store.source(key.app)
        val known=if(s.sources.device==device.id) s.sources.apps else cachedSources(s.scope,device.id)
        commit(g) { ReaderState(rememberedLogin=s.rememberedLogin,listGroup=s.listGroup, groupDelegated=s.groupDelegated, origin=s.origin,scope=s.scope,app=key.app,account=account,device=device,screen=Screen.Chats,theme=s.theme,dynamic=s.dynamic,serverVersion=s.serverVersion,busy=true,
            sources=SourceInfo(device.id,known,loading=true,cached=known!=null),catalog=agentCatalog.forDevice(device.id)) }
        service.select(device.id)
        loadCatalog(device.id)
        loadTree(true)
        readChat(g,Chat(key.chat,"通知对应会话"))
        pendingNotification=null
    } }
    fun live(foreground:Boolean) {
        val s=state.value
        val key=if(s.screen==Screen.Reading && !s.expired && s.device!=null && s.chat!=null) ChatKey(s.scope,s.device.id,s.chat.id,s.app) else null
        val newPage=isNewPage(s.chat)
        workspace.bind(if(s.device!=null && !s.expired) ChatKey(s.scope,s.device.id,s.chat?.id ?: "@new",s.app) else null,api,s.fixture)
        jobs.bind(s.scope,if(s.expired) null else s.device?.id,api,s.fixture)
        jobs.foreground(foreground)
        jobs.onScreen=if(newPage && s.screen==Screen.Reading) s.chat?.id else null
        val linked=s.device?.id.takeIf { !s.expired }
        desk.bind(linked,api,foreground,if(linked==null) "" else "${s.origin} ${s.scope} $linked")
        desk.look(if(key!=null && !newPage) chatKey(Chat(key.chat,"",app=key.app)) else "")
        pollList(foreground && s.screen==Screen.Chats && s.device!=null && !s.expired)
        pollDevices(foreground && s.account != null && !s.fixture && !s.expired)
        directoryQuota.bind(s, api, foreground && !s.expired)
        // The live connection stays while the page reads (older messages, a search): it used to drop on every progress
        // bar and come back with a fresh read of the computer. A new conversation's page has no state yet: drafts only.
        composer.bind(key,api,foreground && !newPage,s.fixture) { frame ->
            mutable.update { current ->
                if(current.screen==Screen.Reading && current.app==key?.app && current.scope==key.scope && current.device?.id==key.device && current.chat?.id==key.chat)
                    current.copy(messages=kept(current,mergeLive(current.messages,frame.messages))) else current
            }
        }
        // 11-29: 登录 showing (a page change) or back in front on it — ask again while nobody knows whether registrations
        // are open, or the last answer is over ten minutes old. The window is set up by the page, like the polls above.
        if (foreground && s.screen==Screen.Login) askSignupWhenStale()
    }
    /** The local demo's API ([fixture]); tests may hand in one that also streams live frames (11-16). */
    internal var fixtureApi:() -> ReadApi = { FixtureApi() }
    /** 退出登录/删除账号 before the cookie goes: 遥应通知 unregisters this phone (安卓 1.0.10); set by the app, empty in tests. */
    internal var pushSignedOut: suspend () -> Unit = {}
    private var work: Job? = null
    private var generation = 0
    private var pendingRestore: Preferences? = null
    // --- 注册开没开 (登录, 11-29): asked at launch, while 登录 shows with no fresh answer, after a sign-in that failed,
    // and when 重新检查是否开放注册 is tapped. One read at a time, quiet: a failed one changes nothing and says nothing.
    private var signupJob: Job? = null
    /** Bumped whenever an answer stops being wanted (a newer read, another service address): an old one then lands nowhere. */
    private var signupSerial = 0
    /** The address the read in [signupJob] is about. */
    private var signupOrigin = ""
    /** When a read last succeeded ([now]); 0 until one does. */
    private var signupAt = 0L
    /** Where the open conversation's page stood when it was last taken down ([keepPlace]); memory only. */
    private var place: ReadingPlace? = null
    /** Messages that 展开全文 made whole, by id, in the conversation [wholeIn]: a later read keeps them whole. */
    private var wholeMessages=emptyMap<String,Message>()
    private var wholeIn:ChatKey?=null
    internal fun openKey(s:ReaderState)=if(s.device!=null && s.chat!=null) ChatKey(s.scope,s.device.id,s.chat.id,s.app) else null
    /** What the computer sent for the open conversation, with what 展开全文 made whole kept whole (web reading-ui.js merge). */
    private fun kept(s:ReaderState,messages:List<Message>)=if(wholeIn!=null && openKey(s)==wholeIn) keepWhole(messages,wholeMessages) else messages
    private suspend fun persistSelection(scope:String,device:String,chat:String,title:String) {
        if(!state.value.fixture) store.selection(scope,device,chat,title)
    }
    private val sideChatState = MutableStateFlow(SideChatState())
    internal val sideChat = sideChatState.asStateFlow()
    private var sideChatJob: Job? = null

    init {
        launch()
        viewModelScope.launch {
            state.map { if (it.screen == Screen.Reading && !it.expired) openKey(it) else null }
                .distinctUntilChanged().collect { key ->
                    if (sideChat.value.owner != key && sideChat.value.open) resetSideChat()
                }
        }
    }

    private fun resetSideChat() {
        sideChatJob?.cancel()
        sideChatJob = null
        sideChatState.value = SideChatState()
    }

    fun openSideChat(quote: String = "") {
        val s = state.value
        if (s.screen != Screen.Reading || !canOpenSideChat(s) || sideChat.value.submitting) return
        sideChatJob?.cancel()
        sideChatState.value = SideChatState(owner = openKey(s), targetApp = defaultSideChatApp(s), quote = truncateSideChatQuote(quote))
    }

    fun closeSideChat() {
        if (!sideChatState.value.submitting) sideChatState.value = SideChatState()
    }

    private fun editSideChat(edit: (SideChatState) -> SideChatState) {
        val cur = sideChatState.value
        if (cur.open && !cur.submitting && !cur.locked) sideChatState.value = edit(cur).copy(error = null)
    }

    fun updateSideChatApp(app: String) = editSideChat { it.copy(targetApp = app) }
    fun updateSideChatQuestion(text: String) = editSideChat { it.copy(question = text) }
    fun updateSideChatQuote(quote: String) = editSideChat { it.copy(quote = quote) }

    fun submitSideChat(generateId: () -> String = ::newSideChatRequestId) {
        val s = state.value
        val cur = sideChatState.value
        val device = s.device ?: return
        val parent = s.chat ?: return
        val service = api ?: return
        val text = cur.question.trim()
        if (!cur.open || cur.submitting || !canOpenSideChat(s) || text.isEmpty()) return
        if (s.screen != Screen.Reading || cur.owner != openKey(s) || cur.targetApp !in sideChatApps(s)) return
        val (id, tracker) = cur.tracker.nextRequestId(cur.targetApp, text, cur.quote, generateId)
        val meta = runCatching { JSONObject(s.runtime) }.getOrDefault(JSONObject())
        val folder = parent.folder.ifBlank { meta.string("folder") }
        val body = buildSideChatRequestBody(s.app, parent.id, parent.title, meta.string("cwd"), folder, cur.targetApp, text, cur.quote, id)
        val submitted = cur.copy(submitting = true, error = null, tracker = tracker)
        sideChatState.value = submitted
        fun currentParent(): Boolean {
            val now = state.value
            return now.screen == Screen.Reading && !now.expired && cur.owner == openKey(now) && api === service
        }
        sideChatJob = viewModelScope.launch {
            try {
                val result = service.createSideChat(device.id, body)
                currentCoroutineContext().ensureActive()
                if (!currentParent()) return@launch
                val childId = result.string("id")
                if (!result.optBoolean("ok") || childId.isBlank()) throw ServiceFailure(400, detail = result.string("error"))
                val app = result.string("app").ifBlank { cur.targetApp }
                check(app == cur.targetApp && !(app == s.app && childId == parent.id))
                val title = result.string("title").ifBlank { text.replace(Regex("\\s+"), " ").trim().take(50) }
                val child = Chat(childId, title, folder = result.string("folder").ifBlank { folder }, status = "running",
                    app = app, parent = parent.id, parentTitle = parent.title, parentApp = s.app, kind = result.string("kind").ifBlank { "side_chat" })
                sideChatState.value = SideChatState()
                // The desk owns its feed. Only the unfiltered conversation list needs a local row.
                mutable.update { now ->
                    if (!now.showsDesk() || now.groupDelegated || chatKey(child) in now.hidden) now
                    else now.copy(chats = listOf(child) + now.chats.filterNot { chatKey(it) == chatKey(child) })
                }
                operation { g -> useSource(app); readChat(g, child) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (!currentParent()) return@launch
                val failed = submitted.copy(submitting = false)
                sideChatState.value = when ((e as? ServiceFailure)?.status) {
                    401 -> {
                        mutable.value = state.value.copy(screen = Screen.Login, expired = true, error = e.message)
                        SideChatState()
                    }
                    400 -> failed.copy(locked = false, error = e.detail.ifBlank { "没建成，请改一下再试" }, tracker = tracker.copy(forceNewAfter400 = true))
                    404 -> failed.copy(locked = false, error = "这台电脑的遥应版本还不支持开侧边对话，请先更新电脑端")
                    504 -> failed.copy(locked = true, error = "电脑还在创建，稍后点「再试一次」查看结果（不会重复建）")
                    else -> failed.copy(locked = true, error = "没收到电脑的回复。点「再试一次」，不会重复建。")
                }
            }
        }
    }

    /** Starts as the app opens: the saved service, or the default one, with the mark shown meanwhile (web booting). */
    private fun launch() = operation { g ->
        // A move that fails (the phone's storage) is tried again at the next start; the app starts all the same.
        try { prepare() } catch (e: CancellationException) { throw e } catch (_: Exception) { }
        begin(g)
    }
    /**
     * From nothing held (leaving the local demo, another service): only what this phone saved carries over. [stayOnLogin]
     * (12-07): 登录 stays on screen meanwhile, its button turning, instead of the mark, so a form open there stays open (a
     * site chosen on 登录, 创建账号 or 忘记密码, or 登录's try on the other site).
     */
    private suspend fun begin(g: Int, stayOnLogin: Boolean = false) {
        // 更改服务地址, or the app starting over: what another address answered about registrations is not this one's
        // answer, so the question goes back to 还不知道 and a read still in flight is dropped (11-29).
        signupJob?.cancel(); signupSerial++; signupAt = 0L
        val p = store.preferences(); pendingRestore = p
        val origin = p.origin.ifBlank { defaultOrigin }
        val remembered = if (origin.isNotBlank()) store.remembered(origin) else ""
        commit(g) { ReaderState(rememberedLogin=remembered,listGroup=validListGroup(p.listGroup), groupDelegated=p.groupDelegated, app=p.app, origin=origin, scope=p.scope, theme=p.theme, dynamic=p.dynamic, screen=if(origin.isBlank()) Screen.Service else if(stayOnLogin) Screen.Login else Screen.Launch, busy=true) }
        if (origin.isNotBlank()) { api?.close(); api = apiFactory(origin).forSource(p.app); restore(g) }
    }
    private fun commit(g: Int, update: (ReaderState) -> ReaderState) { if (g == generation) mutable.update(update) }
    private fun failureDetail(e: Exception): String? = when (e) {
        is ServiceFailure -> listOf("HTTP ${e.status}", e.code, e.detail.take(500)).filter(String::isNotBlank).joinToString(" · ")
        else -> e.localizedMessage?.take(500)
    }

    private fun operation(block: suspend (Int) -> Unit) {
        work?.cancel(); val g = ++generation
        mutable.update { it.copy(busy=true,listRefreshing=false,error=null,errorDetail=null) }
        work = viewModelScope.launch {
            try { block(g) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                val expired = e is ServiceFailure && e.status == 401
                val message = when (e) {
                    is ServiceFailure, is IllegalArgumentException -> e.message
                    else -> "连接失败，请检查网络和服务地址后重试。"
                }
                commit(g) { s -> s.copy(
                    lastHttpStatus = (e as? ServiceFailure)?.status ?: s.lastHttpStatus,
                    error = message, errorDetail = failureDetail(e),
                    screen = if (expired) Screen.Login else s.screen, expired = s.expired || expired,
                ) }
                // 11-29: a sign-in that failed (a wrong password as much as the network) is a good moment to ask again
                // whether this service takes registrations, quietly, while nobody has answered that yet.
                if (state.value.screen==Screen.Login) askSignupAfterFailure()
            }
            finally { commit(g) { it.copy(busy=false) } }
        }
    }
    /**
     * Where the app stands at launch (web account page): not signed in → 登录; signed in → the computer used last when
     * it is online, the only computer when there is one, otherwise 我的电脑. A server out of reach leaves 登录 with why.
     */
    private suspend fun restore(g: Int) {
        val service = requireNotNull(api)
        val config = try { service.accountConfig() } catch (e: CancellationException) { throw e } catch (e: Exception) {
            // Out of reach: the computer is still to be checked, and what registrations are is not known (not 没开: 11-29).
            commit(g) { it.copy(screen=Screen.Login,error="连不上服务器，请检查网络后重试。",errorDetail=failureDetail(e)) }; return
        }
        signupAt = now()
        val emailSignup = if (config.optBoolean("email_enabled")) EmailSignup.Open else EmailSignup.Closed
        commit(g) { it.copy(serverVersion=config.string("version"),emailSignup=emailSignup,screen=Screen.Login,
            device=pendingRestore?.device?.takeIf { d -> d.isNotBlank() }?.let { d -> Computer(d,"待核对电脑",false) },
            chat=pendingRestore?.chat?.takeIf { c -> c.isNotBlank() }?.let { c -> Chat(c,pendingRestore?.title.orEmpty()) }) }
        val account = try { service.account() } catch (e: ServiceFailure) {
            // Not signed in: 登录. Signed in before on this phone: the sign-in ran out, and the place is kept for after it.
            if (e.status == 401) { commit(g) { it.copy(screen=Screen.Login,expired=it.device!=null) }; return }
            throw e
        }
        currentCoroutineContext().ensureActive()
        val p = pendingRestore
        val device = account.devices.find { it.id == p?.device } ?: account.devices.singleOrNull()?.takeIf { p?.device.isNullOrBlank() }
        val scope = p?.scope?.ifBlank { null } ?: UUID.randomUUID().toString()
        commit(g) { it.copy(account=account,scope=scope,device=null,chat=null,screen=Screen.Devices,expired=false) }
        if (device != null && device.connectable) {
            service.select(device.id)
            val known = cachedSources(scope, device.id)
            val filter = fittedListSource(rememberedListSource(scope, device.id) ?: "all", known, agentCatalog.get(device.id)?.multiList ?: true)
            commit(g) { it.copy(device=device,screen=Screen.Chats,listSource=filter,sources=SourceInfo(device.id,known,loading=true,cached=known!=null),catalog=agentCatalog.forDevice(device.id)) }
            loadCatalog(device.id)
            loadTree(true)
            if (device.id == p?.device && !p.chat.isNullOrBlank()) readChat(g, Chat(p.chat,p.title.ifBlank { "对话" })) else loadChats(g)
            if (device.id != p?.device) persistSelection(scope,device.id,"","")
        }
        pendingRestore = null
    }
    /**
     * 连接这个服务 (开发者选项 → 服务地址) and 服务所在地 ([chooseSite], 12-07): only a service that answers replaces the one
     * in use, and the app then starts on it as at launch (signed in there: straight to the computers). One out of reach
     * keeps the page, saying [unreachable].
     */
    fun connect(value: String, unreachable: String = "连不上这个服务，请检查地址和网络后重试。") = operation { g ->
        pendingNotification=null
        val origin = serviceOrigin(value).toString()
        val next = apiFactory(origin)
        try { next.accountConfig() }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { throw IllegalArgumentException(unreachable) }
        finally { next.close() }
        currentCoroutineContext().ensureActive()
        switchService(g, origin)
    }
    /** 服务所在地 (登录, 创建账号, 忘记密码, 服务地址; 12-07): the site's address through [connect]. */
    fun chooseSite(site: TeleplySite) = connect(site.origin, "连不上${site.label}站，请检查网络后重试。")
    /**
     * The app on [origin] (as [serviceOrigin] writes it), started as at launch; from 登录 (its forms included) 登录 stays on
     * screen meanwhile ([begin]'s stayOnLogin). Another service starts with no place: the saved computer and conversation
     * belong to the old one. 12-07: 遥应通知 goes too, as at 退出登录 (a change of site is a sign-out), so the old account's
     * notices stop; it is turned on again after signing in there. The local demo saves nothing, so leaving it for the
     * saved service keeps the place there.
     */
    private suspend fun switchService(g: Int, origin: String) {
        pendingNotification=null
        val stayOnLogin = state.value.screen == Screen.Login
        val saved = store.preferences().origin.ifBlank { defaultOrigin }
        if (runCatching { serviceOrigin(saved).toString() }.getOrNull() != origin) {
            runCatching { pushSignedOut() }
            store.setOrigin(origin)
        }
        begin(g, stayOnLogin)
    }
    /** 退出登录 (web account menu): the service forgets the sign-in, this phone its cookie and where it was. */
    private suspend fun rememberIfMissing(s: ReaderState): ReaderState {
        if (s.fixture || s.rememberedLogin.isNotBlank()) return s
        val email = s.account?.email?.trim().orEmpty()
        if (email.isBlank()) return s
        store.rememberLogin(s.origin, email)
        return s.copy(rememberedLogin = email)
    }
    fun changePassword(old: String, password: String) = operation { g ->
        val s = rememberIfMissing(state.value)
        requireNotNull(api).changePassword(old, password)
        runCatching { pushSignedOut() }
        signedOut(g, s, "密码已更新，请用新密码登录")
    }
    fun linkEmail(email: String, old: String, sent: () -> Unit) = operation {
        requireNotNull(api).linkEmail(email.trim(), old)
        sent()
    }
    fun logout() = operation { g ->
        pendingNotification=null
        val s=rememberIfMissing(state.value)
        // 遥应通知 first, while the sign-in still lets the relay forget this phone (design-2 §1.1).
        runCatching { pushSignedOut() }
        try { api?.logout() } catch (e: CancellationException) { throw e } catch (_: Exception) { /* the cookie is gone here either way */ }
        signedOut(g,s)
    }
    /**
     * 删除账号 (设置 → 账号, web account menu): the service deletes the account once its password is given again, and this
     * phone then signs out as 退出登录 does, onto 登录 with 账号已删除; the background check stops too ([accountDeleted]).
     * A wrong password or too many tries come back to the dialog in the service's words ([refused]) and it stays open; a
     * sign-in that ran out goes to 登录 as anywhere else.
     */
    fun deleteAccount(password: String, refused: (String) -> Unit) = operation { g ->
        pendingNotification=null
        val s=state.value
        try {
            require(password.isNotEmpty()) { "请输入当前密码。" }
            requireNotNull(api).deleteAccount(password)
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            if (e is ServiceFailure && e.status == 401) throw e
            refused(if (e is ServiceFailure || e is IllegalArgumentException) e.message.orEmpty() else "连接失败，请检查网络和服务地址后重试。")
            return@operation
        }
        // Gone for good, whatever happens to this page next.
        if (!s.fixture) store.rememberLogin(s.origin, null)
        runCatching { accountDeleted() }
        // 遥应通知's registration goes with the account (the relay already dropped its phones).
        runCatching { pushSignedOut() }
        signedOut(g,s.copy(rememberedLogin=""),"账号已删除")
    }
    /** What 退出登录 leaves: 登录 on the same service, nothing of the account or of where it was; [note] under the form. */
    private suspend fun signedOut(g:Int,s:ReaderState,note:String?=null) {
        mediaDir?.let { AnswerCaches.clearAll(it) }
        persistSelection(s.scope,"","","")
        commit(g) { ReaderState(rememberedLogin=s.rememberedLogin, listGroup=s.listGroup, groupDelegated=s.groupDelegated, app=s.app,origin=s.origin,screen=Screen.Login,theme=s.theme,dynamic=s.dynamic,serverVersion=s.serverVersion,emailSignup=s.emailSignup,fixture=s.fixture,accountNote=note) }
    }
    /** 重命名 a computer (web device menu); the list is read again. */
    fun renameDevice(device: Computer, label: String) = operation { g ->
        require(label.isNotBlank()) { "请输入电脑名称。" }
        val service = requireNotNull(api)
        service.renameDevice(device.id, label.trim())
        val account = service.account()
        commit(g) { it.copy(account=account,device=it.device?.let { d -> account.devices.find { a -> a.id==d.id } ?: d }) }
    }
    /** 移除: the computer loses remote access (its files stay); the list is read again. */
    fun removeDevice(device: Computer) = operation { g ->
        val service = requireNotNull(api)
        service.revokeDevice(device.id)
        // This computer's cache goes with it (§7).
        mediaDir?.let { AnswerCaches.clearComputer(it, device.id) }
        val account = service.account()
        commit(g) { (if (it.device?.id == device.id) it.leaveDevice() else it).copy(account=account) }
    }
    // Account state also powers the switcher over a list or a live conversation.
    private var devicePoll: Job? = null
    private var observedOwner: List<String>? = null
    private val lastReachable = mutableMapOf<String, Long>()
    private fun recordReachable(account: Account) {
        val at = now()
        lastReachable.keys.retainAll(account.devices.map { it.id }.toSet())
        account.devices.filter { it.connectable }.forEach { lastReachable[it.id] = at }
    }
    internal fun lastOnline(device: Computer): Long? = if (device.connectable) null else lastReachable[device.id]
    private var presenceAt: Long? = null
    private var checkingPresence = false
    internal suspend fun refreshDevicePresence() {
        val before = state.value
        if (before.account == null) return
        val service = api ?: return
        if (devicePoll?.isActive != true || before.fixture || before.expired || checkingPresence ||
            presenceAt?.let { now() - it in 0L..2999L } == true) return
        checkingPresence = true
        try {
            val fresh = service.account()
            currentCoroutineContext().ensureActive()
            if (api !== service || devicePoll?.isActive != true) return
            mutable.update { it.applyPresence(before, fresh) }
            if (state.value.account == fresh) recordReachable(fresh)
            presenceAt = now()
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { /* A lost request is not proof that any computer disconnected. */ }
        finally { checkingPresence = false }
    }
    private fun pollDevices(on: Boolean) {
        val current = state.value
        val owner = current.account?.let { listOf(current.origin, current.scope, it.email) }
        if (owner != observedOwner) {
            observedOwner = owner
            lastReachable.clear()
            presenceAt = null
            current.account?.let(::recordReachable)
        }
        if (!on) { devicePoll?.cancel(); devicePoll = null; presenceAt = null; return }
        if (devicePoll?.isActive == true) return
        devicePoll = viewModelScope.launch {
            while (isActive) {
                delay(15_000)
                refreshDevicePresence()
            }
        }
    }
    /** The sign-in or connection check again, as at launch (登录's 重试). */
    fun relaunch() = launch()

    /** Open the saved service's login form without restoring the previous computer or signing anyone out. */
    fun showLogin() = operation { g ->
        val prefs = store.preferences()
        val origin = prefs.origin.ifBlank { defaultOrigin }
        signupJob?.cancel()
        signupSerial++
        api?.close()
        api = apiFactory(origin).forSource(prefs.app)
        val previous = state.value
        val remembered = if (origin.isBlank()) "" else store.remembered(origin)
        commit(g) { ReaderState(rememberedLogin = remembered, app = prefs.app, origin = origin, theme = prefs.theme, dynamic = prefs.dynamic,
            screen = Screen.Login, emailSignup = if (previous.origin == origin) previous.emailSignup else EmailSignup.Unknown) }
        checkSignup()
    }
    fun login(name: String, password: String, accepted: () -> Unit = {}) = operation { g ->
        require(name.isNotBlank() && password.isNotBlank()) { "请输入账号与密码。" }
        val service = requireNotNull(api)
        try { service.login(name.trim(),password) }
        catch (e: ServiceFailure) {
            // 12-07 (contract 7): 账号或密码错误 on 中国大陆 or 海外 may mean the account is on the other site: one try there.
            val other = if (!state.value.fixture && isBadLogin(e)) siteOf(state.value.origin)?.other else null
            if (other == null || !signInOn(g, other, name.trim(), password, accepted)) throw e
            return@operation
        }
        if (!state.value.fixture) {
            accepted()
            store.rememberLogin(state.value.origin, name.trim())
            commit(g) { it.copy(rememberedLogin=name.trim()) }
        }
        finishSignIn(g, service)
    }
    /**
     * 12-07 (contract 7): [name] and [password] once on [site], for at most [OtherSiteSignInMillis]. Accepted there, the
     * app moves to it the way 服务所在地 does ([switchService]), signed in, and says so where it lands: the list's toast,
     * or the line under 我的电脑. Anything else (refused there too, too slow, no network, too many tries) changes nothing
     * and returns false, so only this site's own error shows.
     */
    private suspend fun signInOn(g: Int, site: TeleplySite, name: String, password: String, accepted: () -> Unit): Boolean {
        val origin = serviceOrigin(site.origin).toString()
        val signedIn = try {
            val other = apiFactory(origin).forSource(state.value.app)
            try { withTimeoutOrNull(OtherSiteSignInMillis) { other.login(name, password) } != null } finally { other.close() }
        } catch (e: CancellationException) { throw e } catch (_: Exception) { false }
        if (!signedIn) return false
        currentCoroutineContext().ensureActive()
        accepted()
        store.rememberLogin(origin, name)
        try { switchService(g, origin) }
        finally { commit(g) { if (it.screen == Screen.Chats) it.copy(notice = site.switchedNote) else it.copy(accountNote = site.switchedNote) } }
        return true
    }

    fun submitEmail(action: EmailAction, email: String, password: String, pin: String, refused: (Int) -> Unit, sent: () -> Unit) = operation { g ->
        val service = requireNotNull(api)
        require(state.value.emailSignup == EmailSignup.Open) { "暂未开放注册" }
        try {
            service.emailForm(action, action.fields(email, password, pin))
        } catch (e: ServiceFailure) {
            if (g == generation) refused(e.retryAfter)
            throw IllegalArgumentException(e.detail.ifBlank { e.message.orEmpty() })
        }
        currentCoroutineContext().ensureActive()
        if (action == EmailAction.Verify || action == EmailAction.Reset) {
            finishSignIn(g, service)
            if (action == EmailAction.Reset) commit(g) { it.copy(accountNote = "密码已更新") }
        } else if (g == generation) sent()
    }

    private suspend fun finishSignIn(g: Int, service: ReadApi) {
        val account = service.account()
        currentCoroutineContext().ensureActive()
        val previous = state.value
        // A device ID is owned by exactly one account. Never trust an email/display name as an immutable identity.
        val sameOwner = previous.expired && previous.device != null && account.devices.any { it.id == previous.device.id }
        val scope = if(sameOwner) previous.scope else UUID.randomUUID().toString()
        if (sameOwner) {
            val verified = account.devices.first { it.id == previous.device!!.id }
            commit(g) { it.copy(account=account,device=verified,expired=false,screen=if(it.chat != null) Screen.Reading else Screen.Chats) }
            if(previous.messages.isEmpty() && verified.connectable) {
                service.select(verified.id)
                if(state.value.sources.device!=verified.id) {
                    val known=cachedSources(scope,verified.id)
                    val filter=fittedListSource(rememberedListSource(scope,verified.id) ?: "all",known,agentCatalog.get(verified.id)?.multiList ?: true)
                    commit(g) { it.copy(listSource=filter,sources=SourceInfo(verified.id,known,loading=true,cached=known!=null),catalog=agentCatalog.forDevice(verified.id)) }
                }
                loadCatalog(verified.id)
                if(state.value.knownApps()==null || state.value.sources.failed!=null) loadTree(true)
                if(previous.chat!=null) readChat(g,previous.chat) else loadChats(g)
            }
        } else {
            commit(g) { ReaderState(rememberedLogin=previous.rememberedLogin, listGroup=previous.listGroup, groupDelegated=previous.groupDelegated, app=previous.app,origin=previous.origin,scope=scope,account=account,screen=Screen.Devices,theme=previous.theme,dynamic=previous.dynamic,serverVersion=previous.serverVersion,emailSignup=previous.emailSignup,busy=true,fixture=previous.fixture) }
        }
        persistSelection(scope,if(sameOwner) previous.device!!.id else "",if(sameOwner) previous.chat?.id.orEmpty() else "",if(sameOwner) previous.chat?.title.orEmpty() else "")
        val destination=pendingNotification
        if(destination!=null && destination.key.scope==scope && account.devices.any { it.id==destination.key.device }) viewModelScope.launch { yield();openNotification(destination) } else pendingNotification=null
    }
    fun computers() = operation { g ->
        commit(g) { it.copy(screen=Screen.Devices) }
        val account = requireNotNull(api).account()
        commit(g) { s ->
            if(s.device!=null && account.devices.none { it.id==s.device.id }) s.leaveDevice().copy(account=account,chat=null,messages=emptyList(),anchor=null)
            else s.copy(account=account)
        }
    }
    fun select(device: Computer) = operation { g ->
        resetSideChat()
        layoutReadAt = 0L
        pendingNotification=null
        require(device.connectable) { "电脑已离线，请稍后刷新。" }
        val s=state.value
        // Invalidate the old visit before even the first suspended cache read.
        commit(g) { it.leaveDevice().copy(chat=null,messages=emptyList(),hits=emptyList(),anchor=null,query="",cursor=null,listCursor=null,older=false,listMore=false,tree="{}",treeError=null,runtime="{}",
            delegationInfer=null,delegationInferBusy=false) }
        settingsRequest++
        treeRevision++
        treeJob?.cancel();catalogJob?.cancel();treeMore.clear();treeAt=0L
        // Another computer starts from its own apps (this phone's copy, else unknown), never the last one's (0.9.1). A
        // list filter on an app it is not known to have falls back to 全部 rather than an empty list.
        val same=s.sources.device==device.id
        val known=if(same) s.sources.apps else cachedSources(s.scope,device.id)
        val remembered=rememberedListSource(s.scope,device.id)
        val multi=agentCatalog.get(device.id)?.multiList ?: true
        val filter=when {
            remembered!=null -> fittedListSource(remembered,known,multi)
            known==null -> "all"
            else -> fittedListSource(s.listSource,known,multi)
        }
        currentCoroutineContext().ensureActive()
        commit(g) { it.copy(listSource=filter,sources=SourceInfo(device.id,known,loading=true,cached=known!=null && !same),catalog=agentCatalog.forDevice(device.id)) }
        requireNotNull(api).select(device.id)
        currentCoroutineContext().ensureActive()
        commit(g) { it.copy(device=device,screen=Screen.Chats) }
        loadCatalog(device.id)
        loadTree(true)
        persistSelection(state.value.scope,device.id,"","")
        loadChats(g)
    }
    private suspend fun loadChats(g: Int, more: Boolean = false) {
        val s = state.value; val device = s.device ?: return
        // A new search (even for the same words) supersedes a pending poll. Pagination does not.
        if (!more) firstPageSerial++
        val page = requireNotNull(api).chatList(device.id,s.listSource,s.query,if(more) s.listCursor else null,s.listSort,s.listStatus,s.groupDelegated)
        // Rows of another filter (it changed while they came, e.g. the computer turned out not to have that app) stay out.
        commit(g) { now ->
            if(now.device?.id!=device.id || now.listSource!=s.listSource) now else {
                val rows = if (more) (bumps.plain(now) + page.items).distinctBy(::chatKey) else page.items
                now.copy(chats=bumps.present(now, rows.filter { chatKey(it) !in now.hidden }, page.items),
                    listCursor=page.cursor,listMore=page.hasMore,moreKids=if(more) now.moreKids else emptyMap())
            }
        }
    }
    // --- What the computer has (0.9.1): this phone's copy first, then the computer's answer (the sidebar tree, loadTree).
    private fun sourcesKey(scope:String,device:String)=ChatKey(scope,device,"@sources","codex")
    /** The apps [device] had when this phone last asked, under this sign-in; null when never asked (or the local demo). */
    private suspend fun cachedSources(scope:String,device:String):List<String>? {
        if(state.value.fixture || scope.isBlank()) return null
        val saved=try { store.detail(sourcesKey(scope,device),"sources") } catch(e:CancellationException) { throw e } catch(_:Exception) { null } ?: return null
        return saved.split(',').filter { isValidAgentId(it) }
    }
    /** The listSource filter saved for [device] under this sign-in; null when absent, invalid, or in local demo. */
    private suspend fun rememberedListSource(scope:String,device:String):String? {
        if(state.value.fixture || scope.isBlank()) return null
        val saved=try { store.detail(sourcesKey(scope,device),"listSource") } catch(e:CancellationException) { throw e } catch(_:Exception) { null } ?: return null
        return saved.takeIf(::isValidListSource)
    }
    /** Asks the computer again (the chips' and the sheet's 重试). */
    fun retrySources() {
        val deviceId=state.value.device?.id
        mutable.update { if(it.device!=null && it.sources.device==it.device.id) it.copy(sources=it.sources.copy(loading=true,failed=null)) else it }
        if(deviceId!=null) loadCatalog(deviceId,force=true)
        loadTree(true)
    }
    /**
     * The computer answered with its apps: a list filter on one it does not have goes back to 全部 (the list is read
     * again when it shows), instead of an empty list under a chip that is no longer there.
     */
    private fun fitSources(apps:List<String>) {
        var reread=false
        mutable.update { s ->
            val fitted=fittedListSource(s.listSource,apps,s.device?.let { d -> agentCatalog.get(d.id)?.multiList } ?: true)
            if(fitted==s.listSource) s
            else { reread=s.screen==Screen.Chats;s.copy(listSource=fitted,chats=emptyList(),listCursor=null,listMore=false) }
        }
        if(reread) operation { g -> loadChats(g) }
    }
    fun searchChats(query: String) = operation { g ->
        commit(g) { it.copy(query=query,chats=emptyList(),listCursor=null,listMore=false) }; loadChats(g)
    }
    fun moreChats() = operation { g -> loadChats(g,true) }
    fun fork(requestId: String, prompt: String) {
        val source = state.value
        val parent = source.chat ?: return
        val device = source.device ?: return
        val raw = JSONObject(composer.state.value.control.raw)
        if (source.busy || parent.kind == "subagent" || !source.catalog.capsAt(source.app, raw).fork) return
        operation { generation ->
            val body = JSONObject().put("id", parent.id).put("request_id", requestId)
                .put("prompt", prompt).put("environment", "same-directory")
            val result = requireNotNull(api).fork(device.id, source.app, body)
            require(result.optBoolean("ok") && result.string("id").isNotBlank()) { result.string("error").ifBlank { "分叉失败" } }
            val child = Chat(result.string("id"), result.string("title").ifBlank { "分叉" }, app = source.app,
                parent = parent.id, parentTitle = parent.title, kind = "fork")
            if (prompt.isNotBlank() && !result.optBoolean("prompt_sent")) {
                composer.seedForkDraft(ChatKey(source.scope, device.id, child.id, source.app), prompt, source.fixture)
                notice(result.string("prompt_error").ifBlank { "首条消息未发送，已保留到新对话草稿。" })
            }
            readChat(generation, child)
        }
    }

    private var openingMade: Job? = null
    internal fun openMade(target: GoldFileTarget) {
        val s = state.value
        val owner = target.owner
        if (s.expired || s.scope != owner.scope || s.device?.id != owner.device || !target.current(desk.state.value)) {
            notice("成果已变化，请重新选择")
            return
        }
        openingMade?.cancel()
        if (s.screen != Screen.Reading || openKey(s) != owner) open(target.item.chat(desk.state.value.record(target.item.key)))
        val page = generation
        openingMade = viewModelScope.launch {
            val ready = withTimeoutOrNull(5_000) { workspace.state.first { it.key == owner && it.ready } }
            val now = state.value
            if (generation != page || now.expired || now.screen != Screen.Reading || openKey(now) != owner) return@launch
            when {
                ready == null -> notice("文件还没准备好，请再点一次")
                !target.current(desk.state.value) -> notice("成果已变化，请重新选择")
                workspace.state.value.pane == null -> {
                    val answer = if (now.newer) null else now.messages.lastOrNull { it.role == "assistant" || it.role == "user" }
                    workspace.openMade(owner, target.file, answer) { target.current(desk.state.value) }
                }
            }
        }
    }

    fun open(chat: Chat) = operation { g ->
        pendingNotification=null
        // Opened from the list: a job that made it is done with (web route).
        jobs.jobs.value.find { it.accepted && it.createdId==chat.id && (it.pendingJson().string("app").ifBlank { it.app })==chat.app }?.let(jobs::drop)
        useSource(chat.app);readChat(g,chat)
    }
    /**
     * 打开新建对话 under a Codex reply that made a conversation (web remote.html renderAssistantText): it is read first,
     * five messages, and only then opened, since it may not be in the list yet. Not there: this page stays and says why.
     */
    fun openCreated(id:String) = operation { g ->
        pendingNotification=null
        val device=state.value.device ?: return@operation
        try { requireNotNull(api).forSource("codex").history(device.id,id,count=5) }
        catch(e:CancellationException) { throw e }
        catch(e:Exception) {
            if(e is ServiceFailure && e.status==401) throw e
            val why=if(e is ServiceFailure || e is IllegalArgumentException) e.message else null
            throw IllegalArgumentException("暂时无法打开这个对话："+(why ?: "连不上电脑，请稍后再试。"))
        }
        currentCoroutineContext().ensureActive()
        useSource("codex");readChat(g,Chat(id,"新建对话",app="codex"))
    }
    /** The "all" list and the sidebar mix sources: opening a row of another source switches source, not the list. */
    private suspend fun useSource(app:String) {
        if(!pointSource(app)) return
        if(!state.value.fixture) store.source(app)
    }
    /**
     * Points the service at [app]; true when it changed. The old instance is not closed (0.9.1): instances of one
     * service share their connections, so closing it cancelled every request under way, the sidebar's and the
     * new-conversation sheet's included. Their own owners cancel what they no longer need.
     */
    private fun pointSource(app:String):Boolean {
        if(app.isBlank() || app==state.value.app) return false
        require(isValidAgentId(app)) { "来源应用无效" }
        api=api?.forSource(app)
        mutable.update { it.copy(app=app,chat=null,messages=emptyList(),anchor=null,runtime="{}") }
        return true
    }
    fun listDisplay(source:String=state.value.listSource,sort:String=state.value.listSort,status:String=state.value.listStatus,group:String=state.value.listGroup,remember:Boolean=true) = operation { g ->
        require(isValidListSource(source)) { "来源应用无效" }
        val s=state.value
        val sourceChanged=source!=s.listSource
        val reload=sourceChanged || sort!=s.listSort || status!=s.listStatus
        commit(g) { it.copy(listSource=source,listSort=sort,listStatus=status,listGroup=group,chats=if(reload) emptyList() else it.chats,listCursor=if(reload) null else it.listCursor,listMore=if(reload) false else it.listMore) }
        if (group != s.listGroup) {
            if (!s.fixture) store.listGroup(group)
            if (group == "mine") refreshLayout(true)
        }
        if(sourceChanged && remember && !s.fixture && s.scope.isNotBlank() && s.device!=null) {
            try { store.detail(sourcesKey(s.scope,s.device.id),"listSource",source) } catch(e:CancellationException) { throw e } catch(_:Exception) { }
        }
        if(reload) loadChats(g)
    }
    /** 清除筛选: back to every source, newest first, every state, and no search words. */
    fun clearListFilters() = operation { g ->
        val s=state.value
        commit(g) { it.copy(listSource="all",listSort="updated",listStatus="all",query="",chats=emptyList(),listCursor=null,listMore=false) }
        if(!s.fixture && s.scope.isNotBlank() && s.device!=null) {
            try { store.detail(sourcesKey(s.scope,s.device.id),"listSource","all") } catch(e:CancellationException) { throw e } catch(_:Exception) { }
        }
        loadChats(g)
    }
    /**
     * Opens the new-conversation sheet for [app], with the project filled in when it came from a project's ＋. A computer
     * without [app] starts in an app it has (0.9.1). Nothing here waits or shows a progress line: the sheet opens at
     * once (0.9.1: this used to run as a page operation, which cancelled a list read under way and redrew the page twice).
     */
    fun startNew(app:String=state.value.app,folder:String="",projectless:Boolean=false,text:String="",switching:Boolean=false,restore:NewJob?=null,open:Boolean=true,wish:FolderWish?=null) {
        pendingNotification=null
        val target=state.value.newApp(app)
        val fromReading=state.value.screen==Screen.Reading
        // From a conversation: a read of it still under way must not bring its page back over the list.
        if(fromReading) { work?.cancel();generation++ }
        val switched=pointSource(target)
        val keepFolder=target==app
        // The list's ✎ with the sheet's draft already bound: open it in this frame, not after a round through pendingNew.
        val ws=workspace.state.value
        if(!fromReading && !switched && folder.isBlank() && !projectless && text.isBlank() && restore==null && wish==null && ws.ready && ws.key?.chat=="@new" && ws.key.app==target) {
            if(open) workspace.panel("new") else workspace.prepareNew()
            return
        }
        mutable.update { it.copy(screen=if(fromReading) Screen.Chats else it.screen,chat=if(fromReading) null else it.chat,busy=if(fromReading) false else it.busy,
            pendingNew=NewTarget(target,if(keepFolder) folder else "",keepFolder && projectless,text,switching,restore,open,wish)) }
        val s=state.value
        viewModelScope.launch {
            if(switched && !s.fixture) store.source(target)
            if(fromReading) persistSelection(s.scope,s.device?.id.orEmpty(),"","")
        }
        if(fromReading && s.chats.isEmpty()) operation { g -> loadChats(g) }
    }
    internal fun switchNewSource(app:String) {
        val s=workspace.state.value
        if (!s.ready || s.busy || s.pane!="new" || s.key?.chat!="@new" || s.key.app==app ||
            state.value.pendingNew!=null || state.value.newableApps()?.contains(app)!=true) return
        val draft=JSONObject(s.saved)
        if (draft.rows("uploads") { it.string("status") }.any { it=="uploading" || it=="checking" }) return
        val words=workspace.carryNewWords(app)
        // A folder chosen on purpose stays the one; the other assistant looks for it among its own.
        val aim=workspace.folderAim
        startNew(app,text=words,switching=true,projectless=aim?.name?.isEmpty()==true,
            wish=aim?.takeIf { it.name.isNotEmpty() }?.copy(ask=false,missing=false))
    }

    /** A project of the list on the left was held: a new conversation in its folder, with the assistant used there last. */
    internal fun startIn(wish:FolderWish,app:String) {
        val s=state.value
        if (s.expired || s.pendingNew!=null || workspace.state.value.pane!=null) return
        workspace.entry=NewEntry.Write
        startNew(app,projectless=wish.name.isEmpty(),wish=wish.takeIf { it.name.isNotEmpty() })
    }

    /**
     * The draft of the main page goes to [app], with the words typed so far. False when it cannot now: another page, a sheet
     * or an upload in the way; the caller asks again when that changed.
     */
    internal fun aimNew(app:String):Boolean {
        val s=state.value
        val ws=workspace.state.value
        val key=ws.key ?: return false
        if (s.screen!=Screen.Chats || s.expired || s.pendingNew!=null || s.newableApps()?.contains(app)!=true ||
            key.chat!="@new" || !ws.ready || ws.pane!=null || ws.busy) return false
        if (key.app==app) return true
        if (JSONObject(ws.saved).hasNewExtras() || key in workspace.readingFiles.value) return false
        startNew(app, text=workspace.carryNewWords(app), open=false)
        return true
    }

    fun consumeNew() { mutable.update { it.copy(pendingNew=null) } }

    // --- New conversations under way (0.8, web new-chat-ui.js jobs): the sheet closes at once, the first message shows
    // on the conversation's page with a line under it, and the page becomes the conversation when the computer made it.
    private fun jobCreated(job:NewJob) {
        workspace.close()
        jobs.submit(job)
        openPreview(job)
    }
    /** Its row: the conversation when ready, else its page, which also says what is wrong with it. */
    fun openJob(job:NewJob) { if(job.accepted) finishJob(job) else openPreview(job) }
    private fun openPreview(job:NewJob) = operation { g ->
        pendingNotification=null
        useSource(job.app)
        commit(g) { it.copy(screen=Screen.Reading,chat=Chat(job.preview,job.text.replace(Regex("\\s+")," ").trim().take(50).ifBlank { "新对话" },job.label,"","creating",job.app),
            messages=emptyList(),cursor=null,older=false,newer=false,anchor=null,hits=emptyList(),searched=false,runtime="{}",handoff=null) }
    }
    /** The computer made it: its page becomes the conversation, words written there go along (web finish). */
    fun finishJob(job:NewJob) = operation { g ->
        val r=job.pendingJson();val id=r.string("id");if(id.isBlank()) return@operation
        val app=r.string("app").ifBlank { job.app }
        val s=state.value;val device=s.device ?: return@operation
        composer.moveDraft(ChatKey(s.scope,device.id,job.preview,job.app),ChatKey(s.scope,device.id,id,app))
        jobs.drop(job)
        useSource(app)
        commit(g) { it.copy(handoff=NewHandoff(app,id,job.text)) }
        readChat(g,Chat(id,r.string("title").ifBlank { job.text.replace(Regex("\\s+")," ").trim().take(50).ifBlank { "新对话" } },r.string("folder").ifBlank { job.label },"","running",app))
    }
    fun checkJob(job:NewJob) { jobs.current(job.request)?.let { jobs.check(it.copy(note="")) } }
    /** 新建并发送, 用默认文件夹发送: out it goes, into a new folder of that [name] or the default one (empty). */
    fun sendJobInto(job:NewJob,name:String) = jobs.into(job,name)
    fun sendJobAgain(job:NewJob) = jobs.again(job)
    /** 打开对话: the conversation the computer reported, even before it was confirmed (web newOpen). */
    fun openJobChat(job:NewJob) {
        val r=job.pendingJson();if(r.string("id").isBlank()) return
        if(job.accepted) { finishJob(job);return }
        open(Chat(r.string("id"),r.string("title").ifBlank { job.text.take(50).ifBlank { "新对话" } },r.string("folder").ifBlank { job.label },"","idle",job.app))
    }
    /** 移除: the phone stops following it; a conversation the computer made still shows in the list. */
    fun removeJob(job:NewJob) {
        jobs.drop(job)
        if(state.value.chat?.id==job.preview) back()
    }
    /** 改一改, 换个文件夹: a first message that did not go out goes back into the panel (web restore), which opens at [entry]. */
    internal fun restoreJob(job:NewJob,entry:NewEntry=NewEntry.Write) {
        if(job.state!="failed" || jobs.current(job.request)!=job || state.value.newApp(job.app)!=job.app) return
        if(state.value.chat?.id==job.preview) back()
        workspace.entry=entry
        startNew(job.app,restore=job)
    }

    // --- The list is read again every 10 s while it is in front (web loadConvs): rows merge, nothing is reset.
    private var layoutReadAt = 0L
    private var layoutReadSerial = 0L
    private fun layoutReason(e: Exception) =
        if (e is ServiceFailure && (e.status == 404 || e.detail == "没有这个接口")) "电脑上的遥应版本太旧，更新电脑端后才能用分组"
        else e.message ?: "连不上电脑"

    private suspend fun readLayout(visit: DeviceVisit) {
        if (state.value.visit != visit) return
        val device = visit.device
        val revision = ++layoutReadSerial
        val withRows = state.value.listGroup == "mine"
        val result = requireNotNull(api).detail(device, "console/layout", if (withRows) mapOf("rows" to "1") else emptyMap(), null)
        if (state.value.visit != visit || revision != layoutReadSerial) return
        mutable.update { it.copy(layout=parseConsoleLayout(result), layoutDevice=device, layoutError=null,
            layoutRevision=(result.opt("revision") as? Number)?.toLong(),
            layoutRows=if (withRows) parseLayoutRows(result) else if (it.layoutDevice == device) it.layoutRows else emptyMap()) }
        layoutReadAt = System.nanoTime() / 1_000_000
    }
    fun refreshLayout(force: Boolean = false) {
        val s = state.value
        val visit = s.visit ?: return
        val device = visit.device
        if (s.expired || s.layoutBusy || (!force && s.layoutDevice == device && System.nanoTime() / 1_000_000-layoutReadAt < 30_000)) return
        viewModelScope.launch {
            try { readLayout(visit) } catch (e: CancellationException) { throw e } catch (e: Exception) {
                mutable.update { if (it.visit == visit && it.layoutDevice != device) it.copy(layoutError=layoutReason(e)) else it }
            }
        }
    }
    private suspend fun postLayout(visit: DeviceVisit, body: JSONObject): JSONObject {
        val device = visit.device
        val result = requireNotNull(api).detail(device, "console/layout", emptyMap(), body)
        if (state.value.visit != visit) throw CancellationException()
        layoutReadSerial++
        mutable.update { it.copy(layout=parseConsoleLayout(result), layoutDevice=device, layoutError=null,
            layoutRows=it.currentLayoutRows, layoutRevision=if (it.layoutDevice == device) it.layoutRevision else null) }
        return result
    }
    private fun layoutAction(body: JSONObject?, done: String, after: (suspend (JSONObject) -> Unit)? = null) {
        val s = state.value
        val visit = s.visit ?: return
        val device = visit.device
        if (s.layoutBusy || s.expired) return
        mutable.update { it.copy(layoutBusy=true) }
        viewModelScope.launch {
            try {
                if (s.layoutDevice != device) {
                    try { readLayout(visit) } catch (e: CancellationException) { throw e } catch (e: Exception) {
                        if (state.value.visit == visit) mutable.update { it.copy(layoutError=layoutReason(e)) }
                        throw IllegalStateException(layoutReason(e))
                    }
                }
                if (state.value.visit != visit) return@launch
                val result = if (body == null) JSONObject() else postLayout(visit,body)
                after?.invoke(result)
                if (body != null) notice(done)
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                if (state.value.visit == visit) notice("没改成：" + (e.message ?: "电脑没有回应"))
                return@launch
            } finally {
                if (state.value.visit == visit) mutable.update { it.copy(layoutBusy=false) }
            }
            if (body != null && state.value.listGroup == "mine") refreshLayout(true)
        }
    }
    fun chooseLayoutGroup(open: () -> Unit) = layoutAction(null,"") { open() }
    private fun moveBody(chat: Chat, target: String) = JSONObject().put("action","move_item").put("key",chatKey(chat)).put("target_kind",target)
    private fun Chat.movable() = !group && kind.isEmpty()
    fun pin(chat: Chat) { if (chat.movable()) layoutAction(moveBody(chat,"pinned").put("meta",layoutMeta(chat)), "已置顶") }
    fun unpin(chat: Chat) { if (chat.movable()) layoutAction(JSONObject().put("action","unpin_item").put("key",chatKey(chat)), "已取消置顶") }
    private fun groupBody(chat: Chat, id: String) = moveBody(chat,"group").put("target_id",id).put("meta",layoutMeta(chat))
    fun moveToGroup(chat: Chat, group: LayoutGroup) { if (chat.movable()) layoutAction(groupBody(chat,group.id), "已移到分组") }
    fun removeFromGroup(chat: Chat) { if (chat.movable()) layoutAction(moveBody(chat,"ungrouped"), "已移出分组") }
    fun createGroup(name: String, moving: Chat? = null) {
        val clean = name.trim().take(60)
        if (clean.isEmpty() || moving?.movable() == false) return
        val visit = state.value.visit ?: return
        layoutAction(JSONObject().put("action","create_group").put("name",clean), if (moving == null) "已新建分组" else "已移到分组") {
            if (moving != null) postLayout(visit,groupBody(moving,it.getString("created_group_id").also { id -> require(id.isNotBlank()) }))
        }
    }
    fun renameGroup(group: LayoutGroup, name: String) {
        val clean = name.trim().take(60)
        if (clean.isNotEmpty()) layoutAction(JSONObject().put("action","rename_group").put("group_id",group.id).put("name",clean),"已改名")
    }
    fun deleteGroup(group: LayoutGroup) = layoutAction(JSONObject().put("action","delete_group").put("group_id",group.id),"已删除分组")

    private var firstPageSerial = 0L
    private var listPoll:Job?=null
    private data class ListWatch(val origin: String, val scope: String, val device: String, val pushed: Boolean)
    private var listBaseline: Pair<ListWatch, Long>? = null

    private fun listWatch(s: ReaderState, d: DeskState): ListWatch? {
        val device = s.device?.id ?: return null
        if (s.screen != Screen.Chats || s.expired) return null
        // Match ListUi: wait for the first snapshot, a legacy response, or the desk timeout.
        if (s.showsDesk() && d.device == device && d.offered == null && !d.late) return null
        return ListWatch(s.origin, s.scope, device, s.showsDesk() && d.device == device && d.on)
    }

    private fun pollList(on:Boolean) {
        if(!on) { listPoll?.cancel();listPoll=null;return }
        if(listPoll?.isActive==true) return
        listPoll=viewModelScope.launch {
            refreshLayout(state.value.layoutDevice != state.value.device?.id)
            combine(state, desk.state, ::listWatch).distinctUntilChanged().collectLatest { watch ->
                if (watch == null) return@collectLatest
                coroutineScope {
                    if (!watch.pushed) launch {
                        while (isActive) delay(if (checkListRevision(watch)) 3_000 else 1_000)
                    }
                    // A pushed desk only needs the occasional read for what hangs under its rows.
                    while (isActive) {
                        delay(if (watch.pushed) 60_000 else 10_000)
                        refreshList()
                        refreshLayout()
                    }
                }
            }
        }
    }
    private suspend fun checkListRevision(watch: ListWatch): Boolean {
        if (state.value.busy) return false
        val result = try { api?.detail(watch.device, "status", mapOf("list" to "1")) }
            catch (e: CancellationException) { throw e } catch (_: Exception) { return true }
        currentCoroutineContext().ensureActive()
        if (watch != listWatch(state.value, desk.state.value)) return true
        if (state.value.busy) return false
        val revision = (result?.opt("list_revision") as? Number)?.toLong() ?: return true
        val previous = listBaseline?.takeIf { it.first == watch }?.second
        if (previous == null || (previous != revision && refreshList())) listBaseline = watch to revision
        return true
    }
    private suspend fun refreshList(): Boolean {
        val s=state.value
        if(s.busy || s.screen!=Screen.Chats || s.expired) return false
        return try { mergeFirstPage() } catch(e:CancellationException) { throw e } catch(_:Exception) { false }
    }
    /** The list's first page again, merged into what shows (web loadList): its rows first, the others kept below. */
    private suspend fun mergeFirstPage(g:Int?=null): Boolean {
        val s=state.value;val device=s.device ?: return false;val service=api ?: return false
        val revision=treeRevision
        val serial = ++firstPageSerial
        val page=service.chatList(device.id,s.listSource,s.query,null,s.listSort,s.listStatus,s.groupDelegated)
        currentCoroutineContext().ensureActive()
        var applied = false
        val merge:(ReaderState)->ReaderState={ now ->
            applied = serial == firstPageSerial && revision == treeRevision && !now.expired &&
                now.origin == s.origin && now.scope == s.scope && now.device?.id == device.id &&
                now.groupDelegated == s.groupDelegated && now.listSource == s.listSource &&
                now.query == s.query && now.listSort == s.listSort && now.listStatus == s.listStatus
            if (!applied) now
            else {
                // Pages read past the first stay as they were, with where the next one starts. 11-02: in a list of one state the
                // first page speaks for every row up to its last. One of those it leaves out has left that state (运行中: it
                // ended). Kept, nothing would read it again: it said 运行中, its timer ticking, hours after the turn ended.
                val fresh=page.items.map(::chatKey).toSet()
                val end=page.items.lastOrNull()?.takeIf { page.hasMore }
                val kept=bumps.plain(now).filter { chatKey(it) !in fresh && ((now.listStatus=="all" && !s.groupDelegated) || (end!=null && sortsAfter(it,end,now.listSort))) }
                val beyond=kept.isNotEmpty()
                now.copy(chats=bumps.present(now, (page.items+kept).filter { chatKey(it) !in now.hidden }, page.items),listCursor=if(beyond) now.listCursor else page.cursor,listMore=if(beyond) now.listMore else page.hasMore)
            }
        }
        if(g!=null) commit(g,merge) else mutable.update(merge)
        return applied
    }

    internal fun rename(target: ChatRenameTarget, title: String) {
        val service = api ?: return
        val revision = treeRevision
        fun current() = api === service && treeRevision == revision && target.currentIn(state.value)
        if (!current()) return
        val name = chatRenameTitle(title) ?: return notice("名字要 1 到 80 个字")
        val key = target.key
        viewModelScope.launch {
            if (!current()) return@launch
            try {
                val body = JSONObject().put("app", key.app).put("id", key.chat).put("title", name)
                val result = service.detail(key.device, "chat/rename", body = body)
                if (!current()) return@launch
                check(result.opt("ok") == true && result.opt("app") == key.app && result.opt("id") == key.chat &&
                    result.opt("title") == name) { "电脑未确认这个对话的新名字" }
                mutable.update { target.applyTitle(it, name) }
                loadTree(true)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (current()) notice("没改名：" + (e.message ?: "电脑没有回应"))
            }
        }
    }

    // --- 左滑归档 and 撤销 (web archive-ui.js): the archive is made on the computer; the row leaves the list at once.
    private var undoSerial = 0L

    internal suspend fun archiveCall(visit: DeviceVisit, route: String, body: JSONObject? = null): JSONObject {
        if (state.value.visit != visit || state.value.expired) throw CancellationException()
        val result = requireNotNull(api).detail(visit.device, route, body=body)
        if (state.value.visit != visit) throw CancellationException()
        return result
    }

    fun archive(chat: Chat, visit: DeviceVisit? = state.value.visit) {
        val s = state.value
        if (visit == null || s.visit != visit || s.expired || api == null) return
        if(chat.group || chat.kind.isNotBlank() || !s.catalog.can(chat.app) { it.archive }) return
        if(chat.status=="running") { notice("这个对话正在运行，先停止这一轮再归档");return }
        val key = chatKey(chat)
        if (key in s.hidden) return
        bumps.forget(key)
        val index = s.chats.indexOfFirst { chatKey(it) == key }.coerceAtLeast(0)
        val serial = ++undoSerial
        // The bar awaits its own request, even if another computer archives the same app:id.
        val job = viewModelScope.async(start = CoroutineStart.LAZY) {
            try {
                archiveCall(visit, "chat/archive", JSONObject().put("app",chat.app).put("id",chat.id))
                mutable.update { if(it.undo?.serial==serial) it.copy(undo=it.undo.copy(waiting=false)) else it }
                loadTree(true)
                true
            } catch(e: CancellationException) { throw e }
            catch(e: Exception) {
                mutable.update {
                    if (it.visit != visit) it else it.comeBack(chat,index).copy(
                        undo=it.undo?.takeUnless { u -> u.serial == serial }, notice="没归档："+(e.message ?: "电脑没有回应"))
                }
                false
            }
        }
        val undo = ArchiveUndo(chat,index,s.catalog.cardLayout(chat.app)=="claude.v1",serial,visit,job)
        mutable.update { it.copy(hidden=it.hidden+key,chats=it.chats.filter { c -> chatKey(c)!=key },undo=undo) }
        job.start()
    }

    private fun ReaderState.comeBack(chat: Chat, index: Int): ReaderState {
        val key = chatKey(chat)
        return copy(hidden=hidden-key, chats=if (chats.any { chatKey(it)==key }) chats
            else chats.toMutableList().apply { add(index.coerceIn(0,size),chat) })
    }

    /** 撤销: back on the list at once, then restored on the computer once its archive is done. */
    fun undoArchive(serial: Long? = null) {
        val s = state.value
        val u = s.undo ?: return
        if (u.waiting || s.expired || u.visit != s.visit || (serial != null && serial != u.serial)) return
        mutable.update { it.comeBack(u.chat,u.index).copy(undo=null) }
        val key = chatKey(u.chat)
        viewModelScope.launch {
            if (!u.archiving.await()) return@launch
            try {
                archiveCall(u.visit, "chat/unarchive", JSONObject().put("app",u.chat.app).put("id",u.chat.id))
                loadTree(true)
                notice("已恢复")
            } catch(e: CancellationException) { throw e }
            catch(e: Exception) {
                mutable.update { if (it.visit != u.visit) it else it.copy(hidden=it.hidden+key,
                    chats=it.chats.filter { c -> chatKey(c)!=key },notice="没恢复："+(e.message ?: "电脑没有回应")) }
            }
        }
    }
    fun dropUndo(serial:Long) { mutable.update { if(it.undo?.serial==serial && !it.undo.waiting) it.copy(undo=null) else it } }
    fun notice(text:String?) { mutable.update { it.copy(notice=text) } }
    /** A conversation restored from 已归档对话: back on the list. */
    fun restored(visit: DeviceVisit, app:String,id:String) {
        if (state.value.visit != visit) return
        mutable.update { it.copy(hidden=it.hidden-"$app:$id") }
        loadTree(true)
        if(state.value.screen==Screen.Chats) searchChats(state.value.query)
    }
    /** 再显示 N 个: the next children of a row, past the ones it carries. */
    fun moreChildren(chat:Chat) {
        val s=state.value;val device=s.device ?: return;val service=api ?: return
        val revision=treeRevision
        val key=chatKey(chat);val have=(chat.children + s.moreKids[key].orEmpty()).distinctBy(::chatKey).size
        viewModelScope.launch {
            try {
                val items=service.detail(device.id,"chats/children",mapOf("app" to chat.app,"id" to chat.id,"offset" to "$have","limit" to "50","group_delegated" to if(s.groupDelegated) "1" else null)).rows("items",::parseChat)
                mutable.update { if(revision!=treeRevision || it.device?.id!=device.id || it.listSource!=s.listSource) it else it.copy(moreKids=it.moreKids+(key to ((it.moreKids[key] ?: emptyList())+items).distinctBy(::chatKey))) }
            } catch(e:CancellationException) { throw e }
            catch(e:Exception) { notice(e.message ?: "读不到更多子对话") }
        }
    }
    fun openChild(child:Chat,parent:Chat?) = open(childTarget(child,parent))

    private var treeRevision = 0
    fun setGroupDelegated(enabled:Boolean) = operation { g ->
        store.groupDelegated(enabled)
        treeRevision++
        commit(g) { it.copy(groupDelegated=enabled, moreKids=emptyMap(), chats=emptyList(), listCursor=null, listMore=false) }
        loadChats(g)
    }

    fun unlinkDelegated(child:Chat) = operation { g ->
        val result=deviceCall("chats/unlink", body=JSONObject().put("app",child.app).put("id",child.id))
        check(result.optBoolean("ok")) { result.string("text").ifBlank { "移出失败" } }
        treeRevision++
        commit(g) { it.copy(notice="已移出到顶层列表", moreKids=emptyMap()) }
        loadChats(g)
    }

    private var settingsRequest=0
    fun loadDelegationSettings() = delegationSettings(null)
    fun setDelegationInfer(enabled:Boolean) = delegationSettings(enabled)
    private fun delegationSettings(enabled:Boolean?) {
        val before=state.value
        val device=before.device ?: return
        if (before.delegationInferBusy) return
        val request=++settingsRequest
        mutable.update { it.copy(delegationInfer=enabled ?: before.delegationInfer, delegationInferBusy=true) }
        viewModelScope.launch {
            try {
                val result=deviceCall("settings/delegation", body=enabled?.let { JSONObject().put("delegation_infer",it) })
                val value=result.getBoolean("delegation_infer")
                mutable.update { if(request==settingsRequest && it.device?.id==device.id) it.copy(delegationInfer=value,delegationInferBusy=false) else it }
            } catch(e:CancellationException) { throw e }
            catch(e:Exception) {
                mutable.update { if(request==settingsRequest && it.device?.id==device.id) it.copy(delegationInfer=before.delegationInfer,delegationInferBusy=false,notice=e.message ?: "读取或保存归类设置失败") else it }
            }
        }
    }

    /** A request to the selected computer from a settings page or a menu: notifications, voice, archived conversations. */
    suspend fun deviceCall(route:String,query:Map<String,String?> = emptyMap(),body:org.json.JSONObject?=null):org.json.JSONObject {
        val device=state.value.device ?: throw IllegalStateException("先选择一台电脑");val service=api ?: throw IllegalStateException("服务未连接")
        val result=service.detail(device.id,route,query,body)
        if(route=="status") {
            val ver=result.string("ui_version").ifBlank { result.string("version") }
            if(ver.isNotBlank() && agentCatalog.updateVersion(device.id,ver)) loadCatalog(device.id,statusVersion=ver,force=true)
        }
        return result
    }
    private var catalogJob: Job? = null
    /** Loads `/api/agents` for [deviceId] (cached per computer; re-fetched on version change or [force]). */
    fun loadCatalog(deviceId:String,statusVersion:String="",force:Boolean=false) {
        val s=state.value;val service=api ?: return
        val owner=Triple(s.origin,s.scope,deviceId)
        catalogJob?.cancel()
        catalogJob=viewModelScope.launch {
            try {
                val snap=agentCatalog.load(deviceId,service,statusVersion,force)
                var mine=false
                mutable.update {
                    if(Triple(it.origin,it.scope,it.device?.id)==owner) {
                        mine=true
                        val merged=if(it.tree!="{}") runCatching { snap.withTreeNames(org.json.JSONObject(it.tree)) }.getOrDefault(snap) else snap
                        it.copy(catalog=merged)
                    } else it
                }
                // A computer that answered without `list_apps: multi` (or with 404) lists one assistant at a time: a set
                // kept from before is cut to its first one, not saved (12-06 review: no store read racing a tap).
                if(mine && agentCatalog.get(deviceId)?.multiList == false) {
                    val cur=state.value
                    if(Triple(cur.origin,cur.scope,cur.device?.id)==owner && listSourceIDs(cur.listSource).size>1) {
                        val fitted=fittedListSource(cur.listSource,cur.knownApps(),false)
                        if(cur.screen==Screen.Chats) listDisplay(source=fitted,remember=false)
                        else mutable.update { if(Triple(it.origin,it.scope,it.device?.id)==owner) it.copy(listSource=fitted,chats=emptyList(),listCursor=null,listMore=false) else it }
                    }
                }
            } catch(e:CancellationException) { throw e }
            catch(_:Exception) { /* keep cached or built-in fallback */ }
        }
    }
    suspend fun voiceCall(route:String,query:Map<String,String?> = emptyMap(),bytes:ByteArray?=null,type:String="application/octet-stream"):org.json.JSONObject {
        val device=state.value.device ?: throw IllegalStateException("先选择一台电脑");val service=api ?: throw IllegalStateException("服务未连接")
        return service.voice(device.id,route,query,bytes,type)
    }
    fun cancelVoice(key: ChatKey, sid: String) {
        if (key.scope != state.value.scope) return
        val service = api ?: return
        viewModelScope.launch { runCatching { service.voice(key.device, "voice/stream/cancel", mapOf("sid" to sid)) } }
    }

    private val voiceOn=mutableMapOf<String,Boolean>()
    /** Whether this computer has its voice service on (web window.MACHINE.voice); asked once per computer. */
    suspend fun voiceAvailable():Boolean {
        val id=state.value.device?.id ?: return false
        voiceOn[id]?.let { return it }
        val on=try { deviceCall("voice/status");true } catch(e:ServiceFailure) { if(e.status==404) false else return true }
        voiceOn[id]=on
        return on
    }
    private var treeJob: Job? = null
    private val treeMore = mutableMapOf<Pair<String,String>,Int>()
    private var treeAt = 0L
    /**
     * Sidebar tree, read when the drawer opens and at most every 15 s (spec 4.2), and on entering a computer (0.9.1):
     * its groups are the apps that computer has ([SourceInfo]). Runs beside the page's own work; a read already under
     * way is not started again unless [force]d.
     */
    fun loadTree(force:Boolean=false) {
        val s=state.value;val device=s.device ?: return;val service=api ?: return
        if(!force && (treeJob?.isActive==true || System.currentTimeMillis()-treeAt<15_000 && s.tree!="{}")) return
        treeJob?.cancel()
        val owner=Triple(s.origin,s.scope,device.id)
        val synthetic=s.fixture
        treeJob=viewModelScope.launch {
            try {
                val more=org.json.JSONArray(treeMore.map { (k,n) -> org.json.JSONArray().put(k.first).put(k.second).put(n) }).toString()
                val tree=service.detail(device.id,"chat/projects",mapOf("more" to more))
                val baseCatalog=agentCatalog.forDevice(device.id).withTreeNames(tree)
                val apps=treeApps(tree,baseCatalog)
                treeAt=System.currentTimeMillis()
                var mine=false
                mutable.update { if(Triple(it.origin,it.scope,it.device?.id)==owner) { mine=true;it.copy(tree=tree.toString(),treeError=null,sources=SourceInfo(device.id,apps),catalog=it.catalog.withTreeNames(tree)) } else it }
                if(mine) {
                    fitSources(apps)
                    if(!synthetic) try { store.detail(sourcesKey(owner.second,device.id),"sources",apps.joinToString(",")) } catch(e:CancellationException) { throw e } catch(_:Exception) { }
                }
            } catch(e:CancellationException) { throw e }
            catch(e:Exception) {
                val why=if(e is ServiceFailure) e.message else "暂时读不到电脑上的分组，可稍后再打开侧栏。"
                mutable.update { if(Triple(it.origin,it.scope,it.device?.id)==owner) it.copy(treeError=why,sources=if(it.sources.device==device.id) it.sources.copy(loading=false,failed=why) else it.sources) else it }
            }
        }
    }
    /** "显示更多": 30 more rows of one project (spec 4.2). */
    fun moreTree(app:String,key:String) { treeMore[app to key]=(treeMore[app to key] ?: 10)+30;loadTree(true) }
    /**
     * Opens [chat] at its latest messages, however it is opened (list, sidebar, a new conversation, a notification, the
     * app starting again): the newest page, shown at the bottom (user 10-27, "保持每次点开对话都在最新的地方"). It used to
     * read the page around where the reader last stood and open there, at the top of that page.
     */
    private suspend fun readChat(g: Int, chat: Chat) {
        val s = state.value; val device = requireNotNull(s.device)
        // Restoring a conversation or opening a notification can skip the list's layout read.
        if (s.layoutDevice != device.id || s.layoutRevision == null) refreshLayout()
        commit(g) { it.copy(screen=Screen.Reading,chat=chat,messages=if(it.chat?.id==chat.id) it.messages else emptyList(),cursor=if(it.chat?.id==chat.id) it.cursor else null,older=it.chat?.id==chat.id && it.older,newer=it.chat?.id==chat.id && it.newer,hits=emptyList(),searched=false,searchQuery="",handoff=it.handoff?.takeIf { h -> h.id==chat.id && h.app==chat.app }) }
        val page = requireNotNull(api).history(device.id,chat.id)
        currentCoroutineContext().ensureActive()
        commit(g) { it.copy(messages=kept(it,page.items),cursor=page.cursor,older=page.hasMore,newer=page.hasNewer,anchor=null,scrollRevision=it.scrollRevision+1,runtime=page.meta,chat=it.chat?.let { c -> c.withPageMeta(JSONObject(page.meta)) }) }
        persistSelection(s.scope,device.id,chat.id,state.value.chat?.title ?: chat.title)
    }
    fun older() = operation { g ->
        val s = state.value; val cursor = s.cursor ?: return@operation
        val page = requireNotNull(api).history(requireNotNull(s.device).id,requireNotNull(s.chat).id,before=cursor)
        if(page.reset) { commit(g) { it.copy(error="历史位置已变化，请回到最新消息后重试。") }; return@operation }
        commit(g) { it.copy(messages=kept(it,mergeMessages(it.messages,page.items,true)),cursor=page.cursor,older=page.hasMore) }
    }
    fun latest() = operation { g -> state.value.chat?.let { readChat(g,it) } }
    /** Quietly refreshes page runtime metadata (e.g. context ring %) after compaction ends, without moving the list. */
    private fun refreshRuntimeMeta(k: ChatKey) {
        val service = api ?: return
        viewModelScope.launch {
            try {
                val page = service.forSource(k.app).history(k.device, k.chat, count = 5)
                mutable.update { cur ->
                    if (cur.screen == Screen.Reading && cur.scope == k.scope && cur.device?.id == k.device && cur.app == k.app && cur.chat?.id == k.chat) {
                        cur.copy(runtime = page.meta, chat = cur.chat?.withPageMeta(JSONObject(page.meta)))
                    } else cur
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { }
        }
    }
    /** 展开全文: the whole of a message the page cut short, kept whole when the page is read again. */
    fun expand(message: Message) = operation { g ->
        val s=state.value
        val full=requireNotNull(api).message(requireNotNull(s.device).id,requireNotNull(s.chat).id,message.id)
        if(g!=generation) return@operation
        val key=openKey(s);wholeMessages=(if(key==wholeIn) wholeMessages else emptyMap())+(full.id to full);wholeIn=key
        commit(g) { it.copy(messages=kept(it,it.messages)) }
    }
    /**
     * 复制 · 选择文字 · 分享 of a message: its whole words, read from the computer first when the page cut it short
     * (web reading-ui.js fullText); [use] runs only when nothing newer was asked meanwhile.
     */
    fun whole(message: Message, use: (Message) -> Unit) {
        if (!message.truncated) return use(message)
        operation { g ->
            val s=state.value
            val full=requireNotNull(api).message(requireNotNull(s.device).id,requireNotNull(s.chat).id,message.id)
            if(g==generation) use(full)
        }
    }
    fun searchHistory(query: String, more: Boolean = false) = operation { g ->
        val s=state.value; require(query.isNotBlank()) { "请输入要查找的内容。" }
        if(!more) commit(g) { it.copy(hits=emptyList(),hitCursor=null,hitMore=false,searched=false,searchQuery=query) }
        val page=requireNotNull(api).search(requireNotNull(s.device).id,requireNotNull(s.chat).id,query,if(more) s.hitCursor else null)
        commit(g) { it.copy(searchQuery=query,hits=if(more) (it.hits+page.items).distinctBy { m -> m.id } else page.items,hitCursor=page.cursor,hitMore=page.hasMore,searched=true) }
    }
    fun jump(message: Message) = operation { g ->
        val s=state.value
        val page=requireNotNull(api).history(requireNotNull(s.device).id,requireNotNull(s.chat).id,around=message.id)
        commit(g) { it.copy(messages=kept(it,page.items),cursor=page.cursor,older=page.hasMore,newer=page.hasNewer,anchor=ReadingPosition(s.scope,s.device.id,app=s.app,chat=s.chat.id,message=message.id,offset=0),scrollRevision=it.scrollRevision+1,hits=emptyList(),searched=false,runtime=page.meta) }
    }
    /**
     * Where the page stood as it was taken down (the phone turned, the window resized, 设置 opened): kept in memory
     * only, for the same read of the same conversation ([placeFor]). Nothing is written to the phone any more, and no
     * opening goes back to it (user 10-27).
     */
    fun keepPlace(value: ReadingPlace) { place = value }
    /** Which steps stand open, for the conversations looked at last; in memory only. */
    private val folds = object : LinkedHashMap<ChatKey, StepFolds>(16, 0.75f, true) { override fun removeEldestEntry(eldest: MutableMap.MutableEntry<ChatKey, StepFolds>) = size > 40 }
    fun foldsOf(key: ChatKey?): StepFolds = (if (key == null) StepFolds() else folds.getOrPut(key) { StepFolds() }).apply { arrive() }
    /** The place kept for [key] in the read numbered [revision]; null once the conversation was opened or read again. */
    fun placeFor(key: ChatKey, revision: Int): ReadingPlace? = place?.takeIf { it.key==key && it.revision==revision }

    fun settings() { work?.cancel(); generation++; mutable.update { it.copy(settingsReturn=if(it.screen in listOf(Screen.Settings,Screen.Developer,Screen.Service)) it.settingsReturn else it.screen,screen=Screen.Settings,busy=false,error=null) } }
    fun developer() { work?.cancel(); generation++; mutable.update { it.copy(screen=Screen.Developer,busy=false,error=null) } }
    fun appearance(theme: String, dynamic: Boolean) { mutable.update { it.copy(theme=theme,dynamic=dynamic) }; viewModelScope.launch { store.appearance(theme,dynamic) } }
    /** 更改服务地址, from 设置 or 登录's ⋯; back returns where it was opened from. */
    fun serviceSettings() { work?.cancel(); generation++; mutable.update { it.copy(serviceReturn=if(it.screen==Screen.Service) it.serviceReturn else it.screen,screen=Screen.Service,busy=false,error=null) } }
    fun back() {
        pendingNotification=null
        val s=state.value
        if(s.screen==Screen.Settings) { mutable.update { it.copy(screen=it.settingsReturn) }; return }
        if(s.screen==Screen.Developer) { mutable.update { it.copy(screen=Screen.Settings) }; return }
        if(s.screen==Screen.Service) { mutable.update { it.copy(screen=if(it.serviceReturn in listOf(Screen.Service,Screen.Launch)) Screen.Login else it.serviceReturn) }; return }
        // Leaving the local demo goes back to the real sign-in, as the app opens.
        if(s.screen==Screen.Login && s.fixture) { relaunch(); return }
        if(s.screen==Screen.Reading) {
            // Back in the list it is read again (web closeConv → loadConvs): a conversation made meanwhile shows.
            operation { g ->
                // The rows stay usable while this read runs (12-06): a tap starts another action, which cancels it.
                commit(g) { it.copy(screen=Screen.Chats,chat=null,hits=emptyList(),searched=false,listRefreshing=true) }
                try {
                    persistSelection(s.scope,s.device?.id.orEmpty(),"","")
                    if(state.value.chats.isEmpty()) loadChats(g) else try { mergeFirstPage(g) } catch(e:CancellationException) { throw e } catch(_:Exception) { }
                } finally { commit(g) { it.copy(listRefreshing=false) } }
            }
        } else if(s.screen==Screen.Chats) computers()
        else if(s.screen==Screen.Devices && s.device!=null) { work?.cancel(); generation++; mutable.update { it.copy(screen=Screen.Chats,busy=false,error=null) } }
    }
    fun retry() { when(state.value.screen) { Screen.Devices -> computers(); Screen.Chats -> searchChats(state.value.query); Screen.Reading -> state.value.chat?.let(::open); Screen.Login -> if(state.value.account==null && !state.value.fixture) relaunch(); else -> Unit } }

    // --- 注册开没开 (登录, 11-29): three states, read quietly and at most one at a time. A read that fails keeps the
    // last answer (and 还不知道 stays 还不知道); it sets neither busy nor error, so the sign-in button and the page's
    // own words are not touched, and nothing is reported about it.
    /** 重新检查是否开放注册 under the sign-in form: read again, however fresh the last answer is. */
    fun clearAccountMessage() { mutable.update { it.copy(error = null, accountNote = null) } }
    fun checkSignup() { readSignup() }
    /** 登录 shows, or comes back to the front: read while nobody knows, or the last answer is over ten minutes old. */
    private fun askSignupWhenStale() {
        val s=state.value
        if(s.emailSignup==EmailSignup.Unknown || now()-signupAt>=EmailSignupFreshMillis) readSignup()
    }
    /** A password or the network turned a sign-in down: ask while the question is still open (a known answer stands). */
    private fun askSignupAfterFailure() { if(state.value.emailSignup==EmailSignup.Unknown) readSignup() }
    private fun readSignup() {
        val s=state.value
        if(s.fixture) return
        val service=api ?: return
        val origin=s.origin
        if(signupJob?.isActive==true && signupOrigin==origin) return
        // A read about another address is of no use here: it is dropped, and its answer will not land either.
        signupJob?.cancel()
        signupOrigin=origin
        val serial=++signupSerial
        mutable.update { if(it.emailSignupReading) it else it.copy(emailSignupReading=true) }
        signupJob=viewModelScope.launch {
            try {
                val config=service.accountConfig()
                currentCoroutineContext().ensureActive()
                if(serial!=signupSerial || state.value.origin!=origin) return@launch
                signupAt=now()
                val answer=if(config.optBoolean("email_enabled")) EmailSignup.Open else EmailSignup.Closed
                mutable.update { s ->
                    // The relay answered, so the words 登录 kept from a launch that could not reach it («连不上服务器…»)
                    // are no longer true: they go, and 「创建账号」 takes their place (11-29 复审). A sign-in's own words
                    // (账号或密码错误) stay: they are about the account, not about reaching the server.
                    val reached=s.account==null && s.error?.startsWith("连不上服务器")==true
                    s.copy(emailSignup=answer,error=if(reached) null else s.error)
                }
            } catch(e:CancellationException) { throw e }
            catch(_:Exception) { /* 读失败：保持原状态，不弹任何错误 */ }
            finally { mutable.update { if(serial==signupSerial) it.copy(emailSignupReading=false) else it } }
        }
    }
    fun fixture() {
        api?.close(); work?.cancel(); catalogJob?.cancel(); signupJob?.cancel(); signupSerial++; agentCatalog.clear(); generation++
        // 11-16: a test may hand in a demo that also streams frames; the app's own is the fixed one.
        api=fixtureApi()
        mutable.value=ReaderState(listGroup=state.value.listGroup, groupDelegated=state.value.groupDelegated,screen=Screen.Login,origin="fixture://local",scope="fixture",theme=state.value.theme,dynamic=state.value.dynamic,fixture=true)
    }
    override fun onCleared() { api?.close() }
}
/** The server's own title for an opened conversation, when it gives one (notifications open with a placeholder). */
