package com.pocketagentdesk.teleply

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Path
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
internal fun HomeDirectory(s: ReaderState, desk: DeskState, vm: ReaderViewModel, current: String?,
                           opening: Boolean, close: () -> Unit, sources: () -> Unit, modifier: Modifier) {
    val p = LocalTeleply.current
    val list = rememberLazyListState()
    val chats = remember(s.currentLayoutRows, s.chats) { (s.currentLayoutRows.values + s.chats).associateBy(::chatKey) }
    var children by remember(desk.device, desk.book.run) { mutableStateOf<String?>(null) }
    val extra = remember(desk.device, desk.book.run) { mutableStateMapOf<String, List<DeskItem>>() }
    val prefs = androidx.compose.ui.platform.LocalContext.current.getSharedPreferences(FoldPrefs, android.content.Context.MODE_PRIVATE)
    val order = remember(opening) { HomeOrder.entries.firstOrNull { it.name == prefs.getString("home.order", "") } ?: HomeOrder.Newest }
    val group = remember(opening) {
        if (prefs.getString("home.group", "") == HomeGroup.Assistant.name) HomeGroup.Assistant else HomeGroup.Project
    }
    val rows = remember(order, desk.book, desk.clicks, desk.down, desk.open, s.hidden, chats, extra.toMap()) {
        homeBoard(desk, s.hidden, extra, chats).sorted(order)
    }
    val parent = s.chat?.takeIf { it.parent.isNotBlank() }?.let { "${it.parentApp.ifBlank { s.app }}:${it.parent}" }
    val selected = rows.firstOrNull { it.members.any { m -> m.item.key == current } }
        ?: rows.firstOrNull { it.top.item.key == parent }
    val filter = homeSourceKey(s)
    val selectedApps = remember(filter, opening) { prefs.getStringSet(filter, emptySet()).orEmpty() }
    val assistants = rememberAssistantOrder(s)
    val apps = assistants.visible(rows.map { it.top.item.app }, s.catalog.order)
    val sections = remember(rows, group, apps, selectedApps) {
        buildMap {
            put("recent", rows.homeSources(selectedApps).sortedByDescending { it.at }.take(12))
            put("pinned", rows.filter { it.row.pinned })
            homeSections(rows, group, apps).forEach { (name, entries) -> put("group:$name", entries) }
        }
    }
    val active = selected?.let { "group:" + it.group(group) }
    var expanded by remember(opening, current, active) { mutableStateOf(setOfNotNull(active)) }
    LaunchedEffect(opening, current, active, group) {
        if (opening && selected != null) {
            if (current != selected.top.item.key) children = selected.row.id
            val index = sections.keys.indexOf(active) + 1 + sections[active].orEmpty().indexOf(selected)
            list.scrollToItem((index - 3).coerceAtLeast(0))
        }
    }
    var retry by remember { mutableIntStateOf(0) }
    val owner = rows.firstOrNull { it.row.id == children }
    LaunchedEffect(children, owner?.count, retry) {
        if (owner != null && owner.members.size < owner.count) {
            vm.desk.thing(owner.row.id)?.let { extra[owner.row.id] = it }
        }
    }
    fun open(member: HomeMember) {
        val now = vm.state.value
        if (now.listLocked || now.visit != s.visit || now.device?.id != desk.device || member.item.key in now.hidden) return
        close()
        if (current != member.item.key) vm.open(member.item.chat(member.rec, chats[member.item.key]))
    }
    LazyColumn(modifier.fillMaxWidth().testTag("sidebar-tree"), state = list, contentPadding = PaddingValues(bottom = 12.dp)) {
        if (current != null && selected == null && s.chat != null) item(key = "current") {
            DirectoryName(s.chat.title, s.app, true, null, 0, false, {}, close)
        }
        for ((key, items) in sections) {
            val visible = key in expanded
            item(key = key) {
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) {
                    expanded = if (visible) expanded - key else expanded + key
                }.semantics { stateDescription = if (visible) homeText("已展开", "Expanded") else homeText("已收起", "Collapsed") }
                    .padding(horizontal = 22.dp), horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    when (key) {
                        "recent" -> Icon(TeleplyIcons.Clock, null, Modifier.size(18.dp), p.text)
                        "pinned" -> Box(Modifier.size(18.dp), contentAlignment = Alignment.Center) { HomePin(p.text) }
                        else -> if (group == HomeGroup.Assistant) HomeLogo(key.removePrefix("group:"))
                            else Icon(TeleplyIcons.Project, null, Modifier.size(18.dp), if (visible) p.text else p.muted)
                    }
                    val label = when (key) {
                        "recent" -> homeText("最近", "Recent")
                        "pinned" -> homeText("置顶", "Pinned")
                        else -> if (group == HomeGroup.Assistant) sourceName(key.removePrefix("group:"), s.catalog)
                            else homeFolder(key.removePrefix("group:"))
                    }
                    Text(label, Modifier.weight(1f), color = p.text, fontSize = 16.sp, fontWeight = FontWeight.Medium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (visible && items.isEmpty()) item { Text(homeText("暂无对话", "No conversations"), Modifier.padding(start = 54.dp), color = p.muted) }
            if (visible) for (thing in items) {
                val id = thing.row.id
                val top = thing.top
                item(key = "entry:${key.length}:$key:$id") {
                    DirectoryName(thing.name, top.item.app, current == top.item.key, thing.members.minBy { it.status }, thing.childCount, children == id,
                        { children = if (children == id) null else id }) { open(top) }
                }
                if (children == id) {
                    for (child in thing.members.filterNot { it == top }.sortedByDescending { it.item.at }) {
                        item(key = "child:${key.length}:$key:${child.item.key}") {
                            Box(Modifier.padding(start = 20.dp)) {
                                DirectoryName(child.title, child.item.app, current == child.item.key, child, 0, false, {}) { open(child) }
                            }
                        }
                    }
                    if (thing.members.size < thing.count) item {
                        TextButton({ retry++ }) { Text(homeText("加载更多子任务", "Load more subtasks")) }
                    }
                }
            }
        }
        if (desk.book.more) item {
            TextButton({ vm.desk.show(desk.book.order.size + DeskLink.MoreRows) }, Modifier.fillMaxWidth()) {
                Text(homeText("展开更多对话", "More conversations"), color = p.text)
            }
        }
        item { TextButton(sources, Modifier.fillMaxWidth()) { Text(homeText("按助手浏览", "Browse by assistant"), color = p.text) } }
    }
}

@Composable
private fun DirectoryName(title: String, app: String, current: Boolean, activity: HomeMember?, count: Int,
                          expanded: Boolean, toggle: () -> Unit, open: () -> Unit) {
    val p = LocalTeleply.current
    Row(Modifier.fillMaxWidth().padding(start = 22.dp)
        .directorySelection(current, p.page)
        .padding(end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).heightIn(min = 48.dp).clickable(role = Role.Button, onClick = open)
            .semantics { selected = current }.padding(start = 10.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            HomeLogo(app, 17.dp)
            Text(title, Modifier.weight(1f), color = p.text, fontSize = 15.sp,
                fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (activity != null && activity.status != HomeStatus.Quiet) HomeDisc(activity, 0, small = true)
        }
        if (count > 0) Box(Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(role = Role.Button, onClick = toggle).semantics {
                contentDescription = homeText("$count 个子任务", "$count subtasks")
                stateDescription = if (expanded) homeText("已展开", "Expanded") else homeText("已收起", "Collapsed")
            }, contentAlignment = Alignment.Center) {
            Text("↳ $count", color = if (expanded) p.text else p.muted, fontSize = 13.sp, maxLines = 1)
        }
    }
}

// Paint outside the row only at the two 14 dp joins. The scroll viewport clips the
// shoulders at its ends, and neither the row nor its neighbours gain any hit area.
internal fun Modifier.directorySelection(selected: Boolean, paper: Color): Modifier =
    if (!selected) this else drawWithCache {
        val w = size.width
        val h = size.height
        val r = minOf(h / 2, w / 2)
        val join = minOf(14.dp.toPx(), w / 2)
        val k = .55228475f
        val tab = Path().apply {
            moveTo(w, -join)
            cubicTo(w, -join + join * k, w - join + join * k, 0f, w - join, 0f)
            lineTo(r, 0f)
            cubicTo(r - r * k, 0f, 0f, r - r * k, 0f, r)
            lineTo(0f, h - r)
            cubicTo(0f, h - r + r * k, r - r * k, h, r, h)
            lineTo(w - join, h)
            cubicTo(w - join + join * k, h, w, h + join - join * k, w, h + join)
            close()
        }
        onDrawBehind { drawPath(tab, paper) }
    }
