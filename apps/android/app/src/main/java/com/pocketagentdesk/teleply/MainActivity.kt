package com.pocketagentdesk.teleply

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.viewModels
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.room.Room
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

fun useTwoPane(width:Float,height:Float,fontScale:Float)=width>=840f*fontScale.coerceIn(1f,1.6f) && height>=480f

class NativeApplication : android.app.Application() {
    override fun onCreate() { super.onCreate(); CrashRecord.install(this); Diagnostics.load(this); prewarmGlass() }
    val database by lazy { Room.databaseBuilder(this,ReadingDatabase::class.java,"reading.db").addMigrations(CHAT_MIGRATION,INTERACTION_MIGRATION).build() }
    val store by lazy { NativeReaderStore(SettingsStore(this),database.positions()) }
    val vault by lazy { SecureCookieVault(this) }
    val watch by lazy { WatchManager(this,store) { origin -> RelayApi(origin,vault) } }
    /** 遥应通知 (安卓 1.0.10, design-2 §3.3): the switch, the registration and the one connection. */
    val push by lazy { PushController(this,{ origin -> RelayApi(origin,vault) },BuildConfig.VERSION_NAME) }
    val updater by lazy { AppUpdater(this) }
}
/** A notification tapped: which computer, app and conversation to open once this phone's account is known (design-2 §3.4.1). */
data class PushOpen(val device:String,val app:String,val chat:String)
class MainActivity : ComponentActivity() {
    private val incoming by viewModels<IncomingMedia>()
    private var watchToken by mutableStateOf<String?>(null)
    private var pushOpen by mutableStateOf<PushOpen?>(null)
    override fun onStart() { super.onStart(); CrashRecord.note("回到前台") }
    override fun onStop() { CrashRecord.note("进入后台"); super.onStop() }
    private fun readPush(intent:android.content.Intent?) {
        val device=intent?.getStringExtra(PushExtraDevice).orEmpty()
        val app=intent?.getStringExtra(PushExtraApp).orEmpty()
        val chat=intent?.getStringExtra(PushExtraChat).orEmpty()
        pushOpen=if(device.isNotBlank() && chat.isNotBlank() && app.isNotBlank()) PushOpen(device,app,chat) else null
    }
    private fun acceptIntent(value: android.content.Intent, restored: Boolean) {
        if (value.isAttachmentIntent()) {
            // A share cannot double as a notification or identify any account, device or thread.
            watchToken = null
            pushOpen = null
            setIntent(android.content.Intent(this, MainActivity::class.java))
            if (!restored && value.flags and android.content.Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
                incoming.review(this, value)
            }
        } else {
            setIntent(value)
            watchToken = value.getStringExtra(WatchManager.EXTRA)
            readPush(value)
        }
    }
    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        acceptIntent(intent, false)
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val graph=application as NativeApplication
        val store=graph.store
        val vault=graph.vault
        acceptIntent(intent, savedInstanceState != null)
        // The switch is on: make sure the connection is running (the service is idempotent; a reboot starts it too).
        runCatching { graph.push.ensureRunning() }
        setContent {
            val vm:ReaderViewModel=viewModel(factory=object:ViewModelProvider.Factory {
                // 12-07: a fresh install first saves the site of the phone's first language (chooseFirstSite). 10-31: off the
                // old default service (its IP) once, before the saved one is read (moveService); a deleted account takes its
                // background check with it.
                @Suppress("UNCHECKED_CAST") override fun <T:ViewModel> create(modelClass:Class<T>):T = (ReaderViewModel(store,prepare={ withContext(Dispatchers.IO) { chooseFirstSite(store,android.os.LocaleList.getDefault()[0]?.language.orEmpty());moveService(store,vault) { from,to -> graph.watch.moved(from,to);graph.push.moved(from,to) }
                    clearOldSends(SettingsStore(graph),graph.database.positions())
                } },accountDeleted={ graph.watch.disable() }) { origin -> RelayApi(origin,vault) }).also { it.pushSignedOut={ graph.push.signedOut() };it.desk.past=graph.push::past;it.fixtureApi={ SampleApi() } } as T
            })
            val state by vm.state.collectAsStateWithLifecycle()
            // The app keeps answer thumbs and originals under its cache (§7); clearing on sign-out uses the same place.
            SideEffect { vm.mediaDir=cacheDir;vm.workspace.mediaDir=cacheDir }
            LaunchedEffect(watchToken,state.busy,state.account) {
                val token=watchToken
                if(token!=null && !state.busy && state.account!=null) {
                    watchToken=null;intent.removeExtra(WatchManager.EXTRA)
                    graph.watch.resolve(token)?.let { vm.openNotification(it) }
                }
            }
            LaunchedEffect(pushOpen,state.busy,state.account) {
                val target=pushOpen ?: return@LaunchedEffect
                if(state.busy || state.account==null) return@LaunchedEffect
                pushOpen=null;intent.removeExtra(PushExtraDevice);intent.removeExtra(PushExtraApp);intent.removeExtra(PushExtraChat)
                // Only a computer still on this account opens its conversation (design-2 §3.4.1).
                if(isValidAgentId(target.app) && state.account!!.devices.any { it.id==target.device })
                    vm.openNotification(WatchTarget(state.origin,ChatKey(state.scope,target.device,target.chat,target.app),"push"))
            }
            val dark=state.theme=="dark" || state.theme=="system" && isSystemInDarkTheme()
            SideEffect {
                androidx.core.view.WindowCompat.getInsetsController(window,window.decorView).apply {
                    isAppearanceLightStatusBars=!dark
                    isAppearanceLightNavigationBars=!dark
                }
            }
            TeleplyTheme(state.theme,state.dynamic) {
                Column(Modifier.fillMaxSize()) {
                    IncomingMediaBar(incoming, state, vm)
                    Box(Modifier.weight(1f)) { ReaderApp(state,vm, guidance = true) }
                }
                StartupCrashDialog()
            }
        }
    }
}

private fun copyCrash(context: android.content.Context, report: ExitReport) {
    context.getSystemService(android.content.ClipboardManager::class.java)
        .setPrimaryClip(android.content.ClipData.newPlainText("退出记录", report.body))
    android.widget.Toast.makeText(context, "已复制", android.widget.Toast.LENGTH_SHORT).show()
}

@Composable private fun StartupCrashDialog() {
    val context = LocalContext.current
    var pending by remember { mutableStateOf<ExitReport?>(null) }
    LaunchedEffect(Unit) {
        pending = withContext(Dispatchers.IO) { runCatching { CrashRecord.pending() }.getOrNull() }
    }
    pending?.let { report ->
        val dismiss = { CrashRecord.markSeen(report); pending = null }
        AlertDialog(onDismissRequest = dismiss, title = { Text("遥应上次意外退出了") },
            text = { Text("可以把退出记录复制下来发给开发者，帮我们找原因。记录里没有你的对话内容。") },
            confirmButton = { TextButton(onClick = { copyCrash(context, report); dismiss() }) { Text("复制记录") } },
            dismissButton = { TextButton(onClick = dismiss) { Text("不用了") } })
    }
}

/**
 * The whole app (spec 4): glass menus over everything, in-window sheets, the sidebar drawer, and one page per screen.
 * Wide windows (840dp and 480dp high) show the list and the conversation side by side (spec 6.7).
 */
@Composable fun ReaderApp(s:ReaderState,vm:ReaderViewModel, guidance: Boolean = false) {
    // A file an answer links to opens its page (Markdown fileLink, 10-27); a newer computer's entry opens its own page
    // directly, and a grey note's dialog shows its whole reason (§6.1, 6.4); any other link goes to the system.
    val system=LocalUriHandler.current
    val context=LocalContext.current
    val caches=remember(context) { context.cacheDir }
    val links=remember(system,vm) { object:UriHandler { override fun openUri(uri:String) {
        val note=whyLinkNote(uri)
        if(note!=null) { vm.showAnswerNote(note);return }
        val item=itemLinkFile(uri)
        if(item!=null) { vm.workspace.openAnswerFile(item);return }
        val path=fileLinkPath(uri)
        if(path!=null) vm.workspace.openLinkedFile(path) else system.openUri(uri)
    } } }
    // Pictures in an answer come from the workspace's reader into this phone's cache (§6.1, §7).
    val thumbs: suspend (FileRef,Int) -> android.graphics.Bitmap? = remember(vm,caches) { { file,width -> vm.workspace.answerThumb(caches,file,width) } }
    val note by vm.answerNote.collectAsStateWithLifecycle()
    HomeTextSize {
        CompositionLocalProvider(LocalGuidance provides guidance, LocalUriHandler provides links, LocalAnswerThumb provides thumbs, LocalAgentCatalog provides s.catalog) { ReaderScreens(s,vm) }
    }
    note?.let { n ->
        AlertDialog(
            onDismissRequest=vm::dismissAnswerNote,
            confirmButton={ TextButton(onClick=vm::dismissAnswerNote) { Text("知道了") } },
            title={ Text("这个文件为什么打不开") },
            text={ Text(n.full) },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable private fun ReaderScreens(s:ReaderState,vm:ReaderViewModel) {
    val p=LocalTeleply.current
    val graph=LocalContext.current.applicationContext as? NativeApplication
    val keyboard=LocalSoftwareKeyboardController.current
    val imeVisible=WindowInsets.isImeVisible
    val owner=LocalLifecycleOwner.current
    val fontScale=LocalDensity.current.fontScale
    DisposableEffect(s.scope,s.origin) { onDispose { clearMarkdownCache() } }
    LaunchedEffect(s.screen, s.app, s.chat?.id) {
        if (s.screen == Screen.Reading && s.chat != null && isValidAgentId(s.app))
            CrashRecord.note("打开对话 ${s.app}")
    }
    DisposableEffect(owner,s.screen,s.scope,s.app,s.device?.id,s.chat?.id,s.expired,s.fixture) {
        fun syncLifecycle() {
            val active=owner.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
            vm.live(active)
            val reading=if(active && s.screen==Screen.Reading && s.device!=null && s.chat!=null) ChatKey(s.scope,s.device.id,s.chat.id,s.app) else null
            graph?.watch?.foreground=reading
            if(reading!=null) graph?.push?.reading(reading)
        }
        val observer=LifecycleEventObserver { _,event ->
            if(event==Lifecycle.Event.ON_STOP) Diagnostics.background()
            // An update is looked for when the app comes to the front, once a day at most (old app: daily on entering).
            if(event==Lifecycle.Event.ON_START) graph?.updater?.check(manual=false)
            syncLifecycle()
        }
        owner.lifecycle.addObserver(observer)
        syncLifecycle()
        onDispose { owner.lifecycle.removeObserver(observer);vm.live(false);graph?.watch?.foreground=null }
    }
    val prefs = guidePrefs(LocalContext.current)
    val guidance = LocalGuidance.current
    var replay by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    var finished by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    var create by androidx.compose.runtime.saveable.rememberSaveable(s.origin) { mutableStateOf(false) }
    val selection = selectionPreference(s)
    LaunchedEffect(s.device?.id, selection, s.fixture, s.screen) {
        if (!s.fixture && s.screen in listOf(Screen.Chats, Screen.Reading) && s.device != null)
            prefs.edit().putBoolean(selection, true).apply()
    }
    LaunchedEffect(s.account, s.fixture) {
        if (s.account != null || s.fixture) create = false
        if (!s.fixture && s.account != null) prefs.edit().putBoolean("signedIn", true).apply()
    }
    val automatic = guidance && !finished && s.screen == Screen.Login && !s.busy && !s.fixture && !s.expired &&
        needsIntro(prefs.getBoolean("intro", false), prefs.getBoolean("signedIn", false) || s.scope.isNotBlank())
    fun finish() {
        prefs.edit().putBoolean("intro", true).apply()
        finished = true
        replay = false
    }
    if (automatic || replay) {
        fun account(register: Boolean) {
            finish()
            if (s.fixture || s.account != null) vm.showLogin()
            else if (s.screen == Screen.Settings) vm.back()
            create = register
        }
        GuideIntro(::finish, { account(true) }, { account(false) }, {
            finish()
            vm.fixture()
            vm.login("fixture", "fixture")
        })
        return
    }
    MenuHost(Modifier.fillMaxSize()) {
        SheetHost {
            // 登录 is the first page (0.9): back leaves the app there, except from the local demo, which goes back to it.
            val canBack=s.screen in listOf(Screen.Settings,Screen.Developer,Screen.Reading,Screen.Service) || s.screen==Screen.Login && s.fixture || s.screen==Screen.Devices && s.device!=null
            BackHandler(canBack && !imeVisible) { vm.back() }
            BackHandler(imeVisible) { keyboard?.hide() }
            val savedPages=rememberSaveableStateHolder()
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val drawerWidth=min(380.dp,(maxWidth - 64.dp).coerceAtLeast(1.dp))
                val twoPane=useTwoPane(maxWidth.value,maxHeight.value,fontScale)
                val listWidth=if(maxWidth>=1200.dp) 412.dp else 360.dp
                val home=rememberHomeState(s,vm)
                // An older computer keeps the list page and the sidebar it always had.
                val modern=home.modern
                val beside=modern && twoPane && (s.screen==Screen.Chats || s.screen==Screen.Reading)
                HomeNavigation(s,vm,drawerWidth,imeVisible,home=home.takeIf { modern },beside=beside) { openMenu ->
                    Column(Modifier.fillMaxSize().background(p.page)) {
                        val sample = s.fixture && s.screen == Screen.Chats
                        if (sample) {
                            Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text("这是示例，装好电脑端就能连你自己的电脑", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                                TextButton(vm::showLogin) { Text("去登录") }
                            }
                        }
                        // Below that line the page starts at once: the line already keeps clear of the status bar. Told in words, because
                        // a consumed inset is counted twice again after the activity is made anew (another theme, another language).
                        CompositionLocalProvider(LocalUnderSample provides sample) { Box(Modifier.fillMaxSize()) {
                            if(beside) {
                                // One row for both pages, so that the list keeps its place when a conversation opens.
                                Row(Modifier.fillMaxSize().testTag("two-pane")) {
                                    LeftList(s,vm,home,open=true,column=true,close={},Modifier.width(listWidth))
                                    Spacer(Modifier.width(24.dp))
                                    Box(Modifier.weight(1f).fillMaxHeight()) {
                                        if(s.screen==Screen.Reading) ChatScreen(s,vm,null,openMenu,home) else MainPage(s,vm,home,menu=null)
                                    }
                                }
                            } else when(s.screen) {
                                Screen.Launch -> LaunchPage()
                                Screen.Service -> ServiceScreen(s,vm)
                                Screen.Login -> LoginPage(s,vm,create)
                                Screen.Devices -> DevicesPage(s,vm)
                                Screen.Chats -> if(modern) MainPage(s,vm,home,openMenu)
                                    else savedPages.SaveableStateProvider("list/${s.scope}/${s.device?.id}") { ChatListScreen(s,vm,openMenu) }
                                Screen.Reading -> if(modern) ChatScreen(s,vm,vm::back,openMenu,home) else if(twoPane) {
                                    Row(Modifier.fillMaxSize().testTag("two-pane")) {
                                        Box(Modifier.width(listWidth).fillMaxHeight()) { savedPages.SaveableStateProvider("list/${s.scope}/${s.device?.id}") { ChatListScreen(s,vm,openMenu) } }
                                        Spacer(Modifier.width(24.dp))
                                        Box(Modifier.weight(1f).fillMaxHeight()) { ChatScreen(s,vm,null,openMenu) }
                                    }
                                } else ChatScreen(s,vm,vm::back,openMenu)
                                Screen.Settings -> SettingsScreen(s,vm) { replay = true }
                                Screen.Developer -> DeveloperScreen(s,vm)
                            }
                        } }
                    }
                }
                if(modern) {
                    HomeAim(s,vm,home)
                    HomeDialogs(s,vm,home)
                }
            }
            if (guidance && s.screen == Screen.Chats && !s.fixture && graph != null && s.device != null) {
                NoticeIntro(s, graph)
            }
            WorkspacePanes(vm)
            PendingNewSheet(s,vm)
        }
        // Under the title bar: at the bottom it would cover the question bar and the input card.
        Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars).padding(top=76.dp),contentAlignment=Alignment.TopCenter) { DiagnosticToast() }
    }
    graph?.updater?.let { UpdateDialogs(it) }
}

/**
 * A project's ＋, the title bar's ✎ or a source switch inside the sheet: opens the new-conversation sheet once the
 * workspace has bound "@new". A switch brings the first message along; it is added to a draft already there.
 */
@Composable private fun PendingNewSheet(s:ReaderState,vm:ReaderViewModel) {
    val ws by vm.workspace.state.collectAsStateWithLifecycle()
    LaunchedEffect(s.pendingNew,ws.key,ws.ready) {
        val target=s.pendingNew ?: return@LaunchedEffect
        val key=ws.key ?: return@LaunchedEffect
        if(key.app==target.app && key.chat=="@new" && ws.ready) {
            target.restore?.let { vm.workspace.restoreNew(it) }
            if(target.folder.isNotBlank()) vm.workspace.chooseFolder(target.folder,false)
            else if(target.projectless && s.catalog.can(target.app) { it.newProjectless }) vm.workspace.pickFolder("")
            target.wish?.let { vm.workspace.wishFolder(it) }
            if(target.text.isNotBlank()) {
                val draft=runCatching { org.json.JSONObject(vm.workspace.state.value.saved).string("first_message") }.getOrDefault("")
                vm.workspace.edit("first_message",if(draft.isBlank()) target.text else draft.trimEnd()+"\n"+target.text)
            }
            if(target.open) vm.workspace.panel("new") else vm.workspace.prepareNew()
            vm.consumeNew()
        }
    }
}

/**
 * A page with a glass title bar (spec 4.5): the content scrolls under the bar; the scroll edge keeps the title readable.
 */
/** [fill]: the content takes the whole page under the bar, edge to edge and not scrolled here (a file shown as WeChat shows one). */
@Composable fun PageFrame(title:String,subtitle:String?,onBack:(()->Unit)?,actions:@Composable RowScope.()->Unit={},notes:@Composable ColumnScope.()->Unit={},fill:Boolean=false,content:@Composable ColumnScope.()->Unit) {
    val p=LocalTeleply.current;val density=LocalDensity.current
    var bar by remember { mutableStateOf(0.dp) }
    GlassScreen(Modifier.fillMaxSize().background(p.page),topEdge=if(fill) bar else bar+12.dp,content={
        if(fill) Column(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal+WindowInsetsSides.Bottom)).padding(top=bar),
            content=content,
        ) else Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).imePadding()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal+WindowInsetsSides.Bottom))
                .padding(start=16.dp,end=16.dp,top=bar+8.dp,bottom=24.dp),
            verticalArrangement=Arrangement.spacedBy(12.dp),
            content=content,
        )
    },overlay={
        Column(Modifier.fillMaxWidth().onSizeChanged { bar=with(density) { it.height.toDp() } }) {
            DetailTopBar(title,subtitle,onBack,actions=actions)
            notes()
        }
    })
}

@Composable
fun FailureNote(s: ReaderState, vm: ReaderViewModel, retry: Boolean = true) {
    val error = s.error ?: return
    val summary = when {
        error.contains("离线") -> "电脑离线了，去电脑上打开遥应后重试。"
        else -> error
    }
    NoteBar(summary, NoteTone.Error, action = if (retry) "重试" else null, actionEnabled = !s.busy, onAction = vm::retry)
    val detail = s.errorDetail ?: error
    if (detail.isNotBlank() && detail != summary) {
        var expanded by remember(error, detail) { mutableStateOf(false) }
        TextButton(onClick = { expanded = !expanded }) { Text(if (expanded) "收起详情" else "详细信息") }
        if (expanded) Text(detail, style = MaterialTheme.typography.bodySmall)
    }
}

@Composable private fun ColumnScope.ScreenNotes(s:ReaderState,vm:ReaderViewModel) {
    ProgressLine(s.busy)
    if(s.fixture && s.screen!=Screen.Service) NoteBar("示例模式，未连接电脑",NoteTone.Info)
    FailureNote(s, vm, retry = s.screen in listOf(Screen.Devices, Screen.Chats, Screen.Reading))
}

/**
 * 服务地址 (0.9, under 设置 → 开发者选项): the default service needs nothing typed. Another HTTPS service, or back to
 * the default one.
 */
@Composable private fun ServiceScreen(s:ReaderState,vm:ReaderViewModel) {
    val p=LocalTeleply.current
    var address by remember(s.origin) { mutableStateOf(if(s.fixture) "" else s.origin) }
    PageFrame("服务地址",null,vm::back,notes={ ScreenNotes(s,vm) }) {
        Text("一般不用改：默认连接 Teleply 的服务。自己部署了账号服务时，在这里填它的 HTTPS 根地址。",style=MaterialTheme.typography.bodyLarge,color=p.muted)
        SiteChoice(if(s.fixture) null else siteOf(s.origin),if(s.fixture) null else customHost(s.origin),enabled=!s.busy,onSelect=vm::chooseSite)
        TeleplyTextField(address,{ address=it },"服务地址",placeholder=DefaultOrigin,keyboardType=KeyboardType.Uri)
        PillButton("连接这个服务",{ vm.connect(address) },style=PillStyle.Primary,enabled=!s.busy && address.isNotBlank(),modifier=Modifier.fillMaxWidth())
        if(s.origin.removeSuffix("/")!=DefaultOrigin) PillButton("恢复默认服务",{ vm.connect(DefaultOrigin) },enabled=!s.busy,modifier=Modifier.fillMaxWidth())
    }
}

/** 隐私政策 (设置 → 关于遥应): the page the web account page's footer links to. */
const val PrivacyPolicyUrl = "https://pocketagentdesk.com/privacy"

private enum class SettingsSubPage { Account, Display, Appearance, Notify, Voice, About }

private fun themeLabel(theme: String) = when (theme) {
    "light" -> "浅色"
    "dark" -> "深色"
    else -> "跟随系统"
}

/**
 * Settings page: grouped in standard app hierarchy (Account & Computers → Conversations & Usage →
 * Preferences → Help & About → Sign Out). Developer options stay hidden until unlocked via
 * tapping the version 5 times in 关于遥应 (or in debug / demo / custom-server builds).
 */
@Composable private fun SettingsScreen(s: ReaderState, vm: ReaderViewModel, replay: () -> Unit) {
    val context = LocalContext.current
    val graph = context.applicationContext as? NativeApplication
    val p = LocalTeleply.current
    var subPage by remember { mutableStateOf<SettingsSubPage?>(null) }
    var archived by remember { mutableStateOf(false) }
    var usage by remember { mutableStateOf(false) }
    var licences by remember { mutableStateOf(false) }
    val logout = rememberLogout(vm)
    var form by remember { mutableStateOf<String?>(null) }
    var sent by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var devUnlocked by remember { mutableStateOf(developerUnlocked(context)) }
    var versionTaps by remember { mutableIntStateOf(0) }
    var versionHint by remember { mutableStateOf<String?>(null) }
    val pushEnabled = if (!s.fixture && graph != null) {
        graph.push.channel.enabled.collectAsStateWithLifecycle().value
    } else null
    val pushStatus by PushRuntime.status.collectAsStateWithLifecycle()
    val pushSummary = pushEnabled?.let { pushSummary(it, pushStatus) }
    val showDeveloper = devUnlocked || BuildConfig.DEBUG || s.fixture || siteOf(s.origin) == null

    BackHandler(subPage != null) {
        subPage = null
        versionTaps = 0
        versionHint = null
    }

    when (subPage) {
        null -> PageFrame("设置", null, vm::back) {
            if (s.account != null) {
                CardSection {
                    CardRow("账号", { subPage = SettingsSubPage.Account }, detail = s.account.email.ifBlank { null }, chevron = true)
                    CardDivider()
                    CardRow("我的电脑", vm::computers, detail = s.device?.label, chevron = true)
                }
            }
            if (s.device != null) {
                CardSection {
                    CardRow("已归档对话", { archived = true }, chevron = true)
                    CardDivider()
                    CardRow(s.catalog.usageTitle(), { usage = true }, chevron = true)
                    CardDivider()
                    CardRow("对话显示", { subPage = SettingsSubPage.Display }, chevron = true)
                }
            }
            CardSection {
                CardRow("外观", { subPage = SettingsSubPage.Appearance }, value = themeLabel(s.theme), chevron = true)
                if (s.device != null) {
                    CardDivider()
                    CardRow(
                        "通知",
                        { subPage = SettingsSubPage.Notify },
                        value = pushSummary, danger = pushSummary == "异常",
                        chevron = true,
                    )
                    CardDivider()
                    CardRow("语音输入", { subPage = SettingsSubPage.Voice }, chevron = true)
                }
            }
            CardSection {
                CardRow("新手指引", {
                    val prefs = guidePrefs(context)
                    prefs.edit().apply { prefs.all.keys.filter { it.startsWith("tip.") }.forEach { remove(it) } }.apply()
                    replay()
                }, chevron = true)
                CardDivider()
                CardRow(
                    "关于遥应",
                    { versionTaps = 0; versionHint = null; subPage = SettingsSubPage.About },
                    value = BuildConfig.VERSION_NAME.substringBefore('-'),
                    chevron = true,
                )
            }
            if (showDeveloper) {
                CardSection {
                    CardRow("开发者选项", vm::developer, chevron = true)
                }
            }
            if (s.account != null && !s.fixture) {
                CardSection {
                    val interaction = remember { MutableInteractionSource() }
                    val pressed by interaction.collectIsPressedAsState()
                    Box(
                        Modifier.fillMaxWidth().heightIn(min = 52.dp)
                            .background(if (pressed) p.groupPressed else Color.Transparent)
                            .clickable(interaction, indication = null, role = Role.Button, onClick = logout)
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("退出登录", style = MaterialTheme.typography.bodyLarge, color = p.error, textAlign = TextAlign.Center)
                    }
                }
            }
        }
        SettingsSubPage.Account -> PageFrame("账号管理", null, { subPage = null }) {
            CardSection {
                val emailAction = if (s.account?.email.isNullOrBlank()) "关联邮箱" else "更换邮箱"
                CardRow("邮箱", if (s.fixture) null else ({ vm.clearAccountMessage(); sent = false; form = emailAction }),
                    detail = s.account?.email.orEmpty(), value = emailAction.takeUnless { s.fixture })
                if (!s.fixture) {
                    CardDivider()
                    CardRow("修改密码", { vm.clearAccountMessage(); form = "修改密码" }, chevron = true)
                }
            }
            if (sent) Text("验证邮件已发送，请查收邮件", style = MaterialTheme.typography.note, color = p.muted)
            form?.let { AccountEditForm(it, s, vm, { form = null }, { sent = true; form = null }) }
            if (!s.fixture) {
                CardSection {
                    CardRow("删除账号", { deleting = true }, danger = true)
                }
            }
        }
        SettingsSubPage.Display -> PageFrame("对话显示", null, { subPage = null }) {
            DisplaySettingsContent(vm, s)
        }
        SettingsSubPage.Appearance -> PageFrame("外观", null, { subPage = null }) {
            HomeSizeSteps()
            val choices = listOf("system" to "跟随系统", "light" to "浅色", "dark" to "深色")
            CardSection {
                choices.forEachIndexed { index, (value, label) ->
                    if (index > 0) CardDivider()
                    val selected = s.theme == value
                    val interaction = remember { MutableInteractionSource() }
                    val pressed by interaction.collectIsPressedAsState()
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 52.dp)
                            .background(if (pressed) p.groupPressed else Color.Transparent)
                            .clickable(interaction, indication = null, role = Role.RadioButton) { vm.appearance(value, false) }
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, color = p.text)
                        if (selected) Icon(TeleplyIcons.Check, contentDescription = "已选", tint = p.accent, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        SettingsSubPage.Notify -> PageFrame("通知", null, { subPage = null }) {
            PushSettings(s, vm, graph)
        }
        SettingsSubPage.Voice -> PageFrame("语音输入", null, { subPage = null }) {
            VoiceSettings(vm, s)
        }
        SettingsSubPage.About -> PageFrame("关于遥应", null, { subPage = null; versionTaps = 0; versionHint = null }) {
            val updater = rememberUpdater()
            val versionValue = BuildConfig.VERSION_NAME.substringBefore('-') + if (updater?.enabled == false) " 开发版" else ""
            CardSection {
                CardRow("版本", {
                    val next = versionTaps + 1
                    if (next >= 5) {
                        versionTaps = 0
                        val target = !devUnlocked
                        devUnlocked = target
                        setDeveloperUnlocked(context, target)
                        versionHint = if (target) "已开启开发者选项" else "已隐藏开发者选项"
                    } else {
                        versionTaps = next
                        versionHint = if (next >= 3) "再点 ${5 - next} 次${if (devUnlocked) "隐藏" else "开启"}开发者选项" else null
                    }
                }, value = versionValue)
            }
            versionHint?.let { Text(it, style = MaterialTheme.typography.note, color = p.muted) }
            CardSection {
                CardRow(
                    "检查更新",
                    { updater?.check(manual = true) },
                    detail = if (updater?.enabled == false) "开发版不检查更新" else null,
                    chevron = updater?.enabled == true,
                    enabled = updater?.enabled == true,
                )
                CardDivider()
                CardRow("使用帮助", { openInBrowser(context, "https://pocketagentdesk.com/support") }, chevron = true)
                CardDivider()
                var copied by remember { mutableStateOf(false) }
                CardRow("反馈问题", { copied = false; form = "反馈问题" }, chevron = true)
                if (form == "反馈问题") TeleplySheet("反馈问题", { form = null }) {
                    CardRow("复制诊断摘要", {
                        val version = s.serverVersion.takeIf { Regex("[0-9]{1,3}(?:\\.[0-9]{1,3}){1,2}(?:-dev\\.[0-9]{1,5})?").matches(it) } ?: "未知"
                        val summary = "App ${BuildConfig.VERSION_NAME}\nAndroid ${android.os.Build.VERSION.RELEASE}\n设备 ${android.os.Build.MODEL}\n中转 $version\n通知 ${pushSummary ?: "未知"}\n最近 HTTP 错误码 ${s.lastHttpStatus ?: "无"}"
                        val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
                        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("遥应诊断摘要", summary))
                        copied = true
                    })
                    if (copied) Text("已复制脱敏诊断摘要", style = MaterialTheme.typography.note, color = p.muted)
                    CardRow("使用帮助", { openInBrowser(context, "https://pocketagentdesk.com/support") })
                    CardRow("联系邮箱", { openInBrowser(context, "mailto:390116927@qq.com") }, detail = "390116927@qq.com")
                }
                CardDivider()
                CardRow("隐私政策", { openInBrowser(context, PrivacyPolicyUrl) }, chevron = true)
                CardDivider()
                CardRow("开源组件", { licences = true }, chevron = true)
            }
        }
    }

    if (archived) ArchivedSheet(vm) { archived = false }
    if (usage) UsageSheet(vm) { usage = false }
    if (deleting) DeleteAccountSheet(s, vm) { deleting = false }
    if (licences) TeleplySheet("开源组件", { licences = false }) {
        Text("液态玻璃移植自 Kyant0/AndroidLiquidGlass（Backdrop，Apache-2.0）；CommonMark Java 0.24.0（BSD-2-Clause）；AndroidX、Kotlin、OkHttp（Apache-2.0）；Word 和 Excel 文件用 docx-preview 0.4.1（Apache-2.0）、JSZip 3.10.2（MIT）、SheetJS 社区版 0.20.3（Apache-2.0）在手机上显示；Claude、DeepSeek 图形来自 Simple Icons（CC0），Codex 图形来自 SVG Logos（CC0）；这些标志归各自公司所有。", style = MaterialTheme.typography.bodyMedium, color = LocalTeleply.current.text)
    }
}

/**
 * 开发者选项: for building and looking into problems, hidden from regular users.
 */
@Composable private fun DeveloperScreen(s: ReaderState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    val lastExit by CrashRecord.latest.collectAsStateWithLifecycle()
    var showExit by remember { mutableStateOf(false) }
    val canHide = developerUnlocked(context) && !BuildConfig.DEBUG && !s.fixture && siteOf(s.origin) != null
    PageFrame("开发者选项", null, vm::back) {
        SectionLabel("服务")
        CardSection {
            CardRow("服务地址", vm::serviceSettings, detail = if (s.fixture) "本地示例" else s.origin.removePrefix("https://").removeSuffix("/"), chevron = true)
            if (s.serverVersion.isNotBlank()) { CardDivider(); CardRow("服务版本", null, value = s.serverVersion) }
        }
        SectionLabel("示例")
        CardSection {
            if (s.fixture) CardRow("本地示例", null, detail = "固定数据，不连接真实服务", value = "使用中")
            else CardRow("本地示例", vm::fixture, detail = "固定数据，不连接真实服务", chevron = true)
        }
        if (s.fixture) vm.fixtureWorld?.let { world ->
            var network by remember(world) { mutableStateOf(world.network) }
            Text("示例网络", style = MaterialTheme.typography.note, color = p.muted)
            SegmentedChoice(FixtureNetwork.entries.map { it to it.label }, network, { network = it; world.network = it })
        }
        SectionLabel("诊断")
        DiagnosticsSettings(vm, s)
        CardSection {
            CardRow(
                "上次意外退出的记录",
                { showExit = true },
                detail = lastExit?.summary ?: "没有记录",
                chevron = lastExit != null,
                enabled = lastExit != null,
            )
            if (BuildConfig.DEBUG) {
                CardDivider()
                CardRow("模拟一次闪退（测试用）", {
                    android.os.Handler(android.os.Looper.getMainLooper()).post { throw IllegalStateException("测试闪退") }
                })
            }
        }
        SectionLabel("构建信息")
        CardSection {
            CardRow("版本", null, value = BuildConfig.VERSION_NAME)
            CardDivider()
            CardRow("包名", null, value = BuildConfig.APPLICATION_ID)
        }
        Text("新版本从 GitHub 发布页下载，核对签名后交给系统安装。", style = MaterialTheme.typography.note, color = p.muted)
        if (canHide) {
            CardSection {
                CardRow("隐藏开发者选项", { setDeveloperUnlocked(context, false); vm.back() })
            }
        }
    }
    if (showExit) lastExit?.let { report ->
        AlertDialog(
            onDismissRequest = { showExit = false },
            title = { Text("上次意外退出的记录") },
            text = { Text(report.body, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = { TextButton(onClick = { copyCrash(context, report) }) { Text("复制记录") } },
            dismissButton = { TextButton(onClick = { showExit = false }) { Text("关闭") } },
        )
    }
}
