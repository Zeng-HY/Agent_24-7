package com.pocketagentdesk.teleply

import android.content.Context
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.json.JSONObject

/*
 * The sidebar (spec 4.2, 0.9 as the web's static/sidebar-ui.js): each source behind its own mark, its projects behind
 * the rounded folder (其他对话 behind a speech bubble) with ＋ and a chevron that turns, the conversations indented with a
 * breathing dot while they run. Opening the drawer brings the sources in one after another; folding grows and fades.
 */

/** The one spring of the drawer and the chat (web E = cubic-bezier(.32,.72,0,1)). */
private val DrawerEase = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)

@Composable
fun WorkspaceDrawer(s: ReaderState, vm: ReaderViewModel, onClose: () -> Unit, width: Dp, opening: Boolean = false) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    var folds by remember { mutableStateOf(context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE).getStringSet("folds", emptySet()).orEmpty()) }
    fun toggle(key: String) {
        folds = if (key in folds) folds - key else folds + key
        context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE).edit().putStringSet("folds", folds).apply()
    }
    val desk by vm.desk.state.collectAsState()
    val modern = desk.on && desk.device == s.device?.id && desk.book.order.any { it.startsWith("thread:") }
    var sources by remember(s.device?.id) { mutableStateOf(false) }
    var panel by remember(s.scope, s.device?.id) { mutableStateOf("") }
    val current = s.chat?.let { "${s.app}:${it.id}" }
    // Each opening plays the sources' arrival again (web lbrRowIn).
    var serial by remember { mutableIntStateOf(0) }
    LaunchedEffect(opening) { if (opening) serial++ }
    val tree = remember(s.tree) { runCatching { JSONObject(s.tree) }.getOrDefault(JSONObject()) }
    val assistants = rememberAssistantOrder(s)
    val treeApps = remember(tree) { tree.rows("apps") { it } }
    val order = assistants.visible(treeApps.map { it.string("app") }, s.catalog.order)
    val apps = remember(treeApps, order) { treeApps.sortedBy { order.indexOf(it.string("app")) } }
    Column(Modifier.width(width).fillMaxSize().testTag("sidebar").windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Vertical + WindowInsetsSides.Start))) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 8.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).heightIn(min = 48.dp).clickable(role = Role.Button) { panel = "settings" },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(TeleplyIcons.Window, null, Modifier.size(20.dp), p.text)
                Text(s.device?.label ?: homeText("我的电脑", "Computers"), Modifier.weight(1f, false).semantics { heading() },
                    color = p.text, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Icon(TeleplyIcons.ChevronDown, homeText("切换电脑", "Switch computer"), Modifier.size(16.dp), p.muted)
            }
            TeleplyIconButton(TeleplyIcons.Close, "关闭导航", onClose)
        }
        if (modern && !sources) {
            HomeDirectory(s, desk, vm, current, opening, onClose, { sources = true }, Modifier.weight(1f))
        } else LazyColumn(Modifier.weight(1f).fillMaxWidth().testTag("sidebar-tree"), contentPadding = PaddingValues(start = 8.dp, bottom = 12.dp)) {
            if (modern) item { PillButton(homeText("返回目录", "Directory"), { sources = false }, style = PillStyle.Text) }
            s.treeError?.let { error -> item(key = "error") { NoteBar(error, NoteTone.Error, Modifier.clip(TeleplyShape.Card), action = "重试", onAction = vm::retrySources) } }
            if (apps.isEmpty() && s.treeError == null) item(key = "loading") { Text(if (s.device == null) "先选择一台电脑" else "读取中…", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.padding(12.dp)) }
            apps.forEachIndexed { n, group ->
                val app = group.string("app")
                val appKey = "app:$app"
                val appOpen = appKey !in folds || opening && app == s.app && current != null
                item(key = appKey) {
                    Arrive(n + 1, serial, Modifier.drawerItem(this)) { TreeApp(app, group.string("name").ifBlank { sourceName(app, s.catalog) }, appOpen) { toggle(appKey) } }
                }
                if (appOpen) {
                    val projects = group.rows("projects") { it }
                    if (projects.isEmpty()) item(key = "$appKey:none") { Text("没有对话", style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.drawerItem(this).padding(start = 12.dp, top = 8.dp, bottom = 8.dp)) }
                    projects.forEach { project ->
                        // Sources start open, projects folded (web sidebar): a project is kept open once opened.
                        val key = "project:$app:${project.string("key")}"
                        val selectedProject = opening && app == s.app && current != null && project.rows("items") { it }.any { row ->
                            row.string("id") == s.chat?.id || row.rows("branches") { it.string("id") }.contains(s.chat?.id)
                        }
                        val open = "open:$key" in folds || selectedProject
                        val name = project.string("name")
                        val projectless = project.optBoolean("projectless")
                        item(key = key) {
                            TreeProject(name, projectless, open, Modifier.drawerItem(this), onAdd = if (s.catalog.can(app) { it.new } && (project.string("folder").isNotBlank() || projectless)) ({
                                onClose()
                                vm.startNew(app, if (projectless) "" else project.string("folder"), projectless)
                            }) else null, addLabel = if (projectless) "新建不在项目里的${sourceName(app, s.catalog)}对话" else "在「$name」新建对话") { toggle("open:$key") }
                        }
                        if (open) {
                            val items = project.rows("items") { it }
                            items.forEach { row ->
                                val chat = parseChat(row).copy(app = row.string("app").ifBlank { app })
                                item(key = "$key:${chat.id}") {
                                    val count = maxOf(chat.branchCount, chat.branches.size)
                                    val auto = chat.branches.any { (it.id == s.chat?.id && s.app == app) || it.status in setOf("running", "waiting") }
                                    var expanded by remember(auto) { mutableStateOf(auto) }
                                    Column(Modifier.drawerItem(this)) {
                                        val selected = chat.id == s.chat?.id && chat.app == s.app
                                        Row(Modifier.fillMaxWidth().directorySelection(selected, p.page).padding(end = 8.dp),
                                            verticalAlignment = Alignment.CenterVertically) {
                                            TreeChat(chat, row.string("place"), selected, Modifier.weight(1f)) { onClose(); vm.open(chat) }
                                            if (count > 0) PillButton(if (expanded) "▾ $count" else "▸ $count", { expanded = !expanded }, style = PillStyle.Text)
                                        }
                                        if (expanded) chat.branches.forEach { branch ->
                                            TreeChat(branch.copy(app = branch.app.ifBlank { app }), branch.step, branch.id == s.chat?.id && app == s.app, Modifier.padding(start = 16.dp).directorySelection(branch.id == s.chat?.id && app == s.app, p.page), tag = branchLabel(branch.kind)) {
                                                onClose(); vm.open(branch.copy(app = branch.app.ifBlank { app }, parentTitle = chat.title))
                                            }
                                        }
                                    }
                                }
                            }
                            val left = project.optInt("count") - items.size
                            if (left > 0) item(key = "$key:more") {
                                Text(
                                    "显示更多（还有 $left 个）",
                                    style = MaterialTheme.typography.note,
                                    color = p.accent,
                                    modifier = Modifier.drawerItem(this).fillMaxWidth().heightIn(min = 40.dp).clip(RoundedCornerShape(12.dp))
                                        .clickable(role = Role.Button) { vm.moreTree(app, project.string("key")) }.padding(start = 43.dp, top = 10.dp, bottom = 10.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
        InlineUsage(s, vm)
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            HomeButton(TeleplyIcons.Archive, homeText("已归档对话", "Archived chats"), Modifier.homeGlass(), enabled = s.device != null) { panel = "archive" }
            if (s.screen == Screen.Reading) {
                HomeButton(TeleplyIcons.Text, homeText("返回首页", "Back to home")) { onClose(); vm.back() }
            }
            Spacer(Modifier.weight(1f))
            HomeButton(TeleplyIcons.Settings, homeText("设置", "Settings"), Modifier.homeGlass()) { panel = "settings" }
        }
    }
    when (panel) {
        "archive" -> ArchivedSheet(vm) { panel = "" }
        "settings" -> HomeQuick(s, vm, { panel = "" }) { onClose(); vm.settings() }
    }
}

/** Rows that come and go as groups fold fade in or out while the rows below slide along (web .tree-kids). */
private fun Modifier.drawerItem(scope: LazyItemScope): Modifier = with(scope) {
    animateItem(fadeInSpec = tween(200), placementSpec = spring<IntOffset>(dampingRatio = 0.9f, stiffness = 500f), fadeOutSpec = tween(120))
}

/** A source arriving as the drawer opens (web lbrRowIn): 10dp from the left, 300 ms, 24 ms after the one above. */
@Composable
private fun Arrive(index: Int, serial: Int, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val still = rememberReducedMotion()
    val progress = remember { Animatable(1f) }
    LaunchedEffect(serial) {
        if (serial > 0 && !still) { progress.snapTo(0f); delay(20L + index * 24L); progress.animateTo(1f, tween(300, easing = DrawerEase)) }
    }
    Box(modifier.graphicsLayer { alpha = progress.value; translationX = (1f - progress.value) * -10.dp.toPx() }) { content() }
}

/** The chevron of a group: points right when shut, turns down as it opens (web .tree-chev, 340 ms). */
@Composable
private fun Chevron(open: Boolean) {
    val p = LocalTeleply.current
    val turn by animateFloatAsState(if (open) 90f else 0f, tween(340, easing = DrawerEase), label = "chevron")
    Icon(TeleplyIcons.ChevronRight, contentDescription = null, tint = p.muted, modifier = Modifier.size(16.dp).graphicsLayer { rotationZ = turn })
}

/** A source (web .tree-app): its mark, its name, the chevron; a tap folds it. */
@Composable
private fun TreeApp(app: String, name: String, open: Boolean, onToggle: () -> Unit) {
    val p = LocalTeleply.current
    Row(
        Modifier.fillMaxWidth().padding(top = 12.dp).heightIn(min = 42.dp).clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics { stateDescription = if (open) "已展开" else "已收起" }
            .padding(start = 12.dp, end = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        HomeLogo(app, 22.dp)
        Text(name, style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp, fontWeight = FontWeight.SemiBold), color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Chevron(open)
    }
}

/** A project (web .tree-proj): the rounded folder (or the bubble of 其他对话), its name, ＋ for a new conversation there, the chevron. */
@Composable
private fun TreeProject(name: String, projectless: Boolean, open: Boolean, modifier: Modifier, onAdd: (() -> Unit)?, addLabel: String, onToggle: () -> Unit) {
    val p = LocalTeleply.current
    Row(
        modifier.fillMaxWidth().heightIn(min = 44.dp).clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics { stateDescription = if (open) "已展开" else "已收起" }
            .padding(start = 12.dp, end = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Icon(if (projectless) TeleplyIcons.Loose else TeleplyIcons.Project, contentDescription = null, tint = if (p.dark) p.muted else Color(0xFF606975), modifier = Modifier.size(24.dp))
        Text(name, style = MaterialTheme.typography.bodyLarge.copy(fontSize = 15.sp, fontWeight = FontWeight.Medium), color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (onAdd != null) {
            val interaction = remember { MutableInteractionSource() }
            Box(
                Modifier.size(36.dp).pressScale(interaction, 0.82f).clip(RoundedCornerShape(10.dp))
                    .clickable(interaction, indication = null, role = Role.Button, onClick = onAdd)
                    .semantics { contentDescription = addLabel },
                contentAlignment = Alignment.Center,
            ) { Icon(TeleplyIcons.Plus, contentDescription = null, tint = p.muted, modifier = Modifier.size(18.dp)) }
        }
        Chevron(open)
    }
}

/** A conversation (web .tree-item): indented, a breathing green dot while it runs (amber while it waits), its time. */
@Composable
private fun TreeChat(chat: Chat, place: String, current: Boolean, modifier: Modifier, tag: String = "", onClick: () -> Unit) {
    val p = LocalTeleply.current
    Box(
        modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
            .semantics { this.selected = current }
            .clickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.CenterStart,
    ) {
        if (chat.status == "running" || chat.status == "waiting") StatusDot(chat.status == "running", Modifier.padding(start = 22.5.dp))
        Row(Modifier.fillMaxWidth().padding(start = 43.dp, end = 12.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (tag.isNotBlank()) {
                Text(tag, style = MaterialTheme.typography.labelSmall, color = p.muted,
                    modifier = Modifier.background(p.selected, RoundedCornerShape(6.dp)).padding(horizontal = 5.dp, vertical = 2.dp))
                Spacer(Modifier.width(6.dp))
            }
            HomeLogo(chat.app, 17.dp)
            Spacer(Modifier.width(6.dp))
            Text(chat.title, Modifier.weight(1f).semantics {
                if (place.isNotBlank()) stateDescription = place
            }, color = p.text, fontSize = 15.sp, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** 7dp; while running a ring breathes out of it every 1.8 s (web .tree-dot::after lbrPing). */
@Composable
private fun StatusDot(running: Boolean, modifier: Modifier = Modifier) {
    val p = LocalTeleply.current
    val color = if (running) HomeGold else p.text
    val still = rememberReducedMotion()
    Box(modifier.size(7.dp).semantics { contentDescription = if (running) "运行中" else "等待你处理" }, contentAlignment = Alignment.Center) {
        if (running && !still) {
            val ping = rememberInfiniteTransition(label = "ping")
            val t by ping.animateFloat(0f, 1f, infiniteRepeatable(tween(1800, easing = DrawerEase), RepeatMode.Restart), label = "ping-t")
            Box(Modifier.size(7.dp).graphicsLayer { scaleX = 1f + 1.8f * t; scaleY = 1f + 1.8f * t; alpha = 0.55f * (1f - t) }.clip(CircleShape).background(color).clearAndSetSemantics { })
        }
        Box(Modifier.size(7.dp).clip(CircleShape).background(color))
    }
}
