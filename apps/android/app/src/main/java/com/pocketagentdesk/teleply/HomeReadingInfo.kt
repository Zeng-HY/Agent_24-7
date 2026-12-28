package com.pocketagentdesk.teleply

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.TextButton
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import java.text.DateFormat
import java.util.Date
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp

/** No live record yet, or an older computer. Use only the chat's known metadata and available actions. */
@Composable
internal fun HomeReadingInfo(s: ReaderState, vm: ReaderViewModel, sheets: ChatSheets, actions: @Composable () -> Unit) {
    val chat = s.chat ?: return
    val p = LocalTeleply.current
    val label = readingLabel("对话详情", "Conversation details")
    Column(Modifier.fillMaxSize().testTag("reading-details").semantics { paneTitle = label }
        .windowInsetsPadding(WindowInsets.safeDrawing).padding(horizontal = 18.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            HomeLogo(s.app, 20.dp)
            Spacer(Modifier.width(6.dp))
            Text(chat.title, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.chatTitle, color = p.text)
            actions()
            TeleplyIconButton(TeleplyIcons.Close, readingLabel("关闭详情", "Close details"), { sheets.details = false })
        }
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val folder = chat.folder.ifBlank { runCatching { org.json.JSONObject(s.runtime).string("folder") }.getOrDefault("") }
            if (folder.isNotBlank()) Text(folder, color = p.muted)
            if (chat.updated > 0) Text(java.text.DateFormat.getDateTimeInstance().format(java.util.Date(chat.updated)), color = p.muted)
            val state by vm.desk.state.collectAsState()
            ReadingSubtasks(s, vm, sheets, chat, state)
            CardRow(readingLabel("对话文件", "Files"), {
                if (vm.openKey(vm.state.value) == vm.openKey(s)) {
                    sheets.details = false
                    vm.workspace.panel("files")
                }
            }, chevron = true)
        }
    }
}

internal data class RelatedTask(val chat: Chat, val item: DeskItem?) {
    val key = chatKey(chat)
    fun time(record: DeskRecord?): Long = maxOf(item?.at ?: 0, chat.updated,
        record?.started ?: 0, record?.ended ?: 0).takeIf { it > 0 }
        ?: maxOf(0, chat.created, item?.created ?: 0)
}

internal data class RelatedList(val total: Int, val tasks: List<RelatedTask>, val moreChildren: Boolean)

// Children and branches overlap. Each desktop thread includes its root and may carry only the first eight rows.
internal fun relatedList(parent: Chat, thread: DeskRow?, full: List<DeskItem>, more: List<Chat>, hidden: Set<String>): RelatedList {
    val root = chatKey(parent)
    val entries = (thread?.items.orEmpty() + full).distinctBy { it.key }.associateBy { it.key }
    val known = linkedMapOf<String, Chat>()
    fun add(row: Chat) {
        if (row.id.isBlank()) return
        val child = if (row.app.isEmpty()) row.copy(app = parent.app) else row
        val key = chatKey(child)
        if (key != root && key !in known) known[key] = child
    }
    (parent.children + more).forEach(::add)
    val loaded = known.size
    parent.branches.forEach(::add)
    for (item in entries.values) {
        if (item.key == root || item.key in known) continue
        val owner = item.parent.takeIf { ':' in it } ?: root
        add(Chat(item.id, item.title, folder = item.folder, app = item.app, updated = item.at,
            created = item.created, kind = item.kind, parent = owner.substringAfter(':'), parentApp = owner.substringBefore(':'),
            parentTitle = if (owner == root) parent.title else ""))
    }
    val total = maxOf(known.size, parent.childCount, parent.branchCount, (thread?.count ?: 1) - 1)
    val tasks = known.filterKeys { it !in hidden }.map { (key, chat) -> RelatedTask(chat, entries[key]) }
    return RelatedList(total - (known.size - tasks.size), tasks, loaded < maxOf(parent.childCount, parent.branchCount))
}

@Composable
internal fun ReadingSubtasks(s: ReaderState, vm: ReaderViewModel, sheets: ChatSheets, chat: Chat, state: DeskState) {
    val app = chat.app.ifEmpty { s.app }
    val root = app + ":" + chat.id
    val listed = s.chats.find { chatKey(it) == root } ?: s.layoutRows[root]
    val parent = remember(chat, listed, app) {
        chat.copy(app = app, childCount = maxOf(chat.childCount, listed?.childCount ?: 0),
            children = listed?.children?.ifEmpty { chat.children } ?: chat.children,
            branches = chat.branches.ifEmpty { listed?.branches.orEmpty() },
            branchCount = maxOf(chat.branchCount, listed?.branchCount ?: 0))
    }
    val thread = state.book.rows["thread:" + root]
    var open by remember(s.visit, root) { mutableStateOf(false) }
    var retry by remember(root) { mutableIntStateOf(0) }
    var full by remember(s.visit, root, thread) { mutableStateOf<List<DeskItem>?>(null) }
    val more = s.moreKids[root].orEmpty()
    val list = remember(parent, thread, full, more, s.hidden) { relatedList(parent, thread, full.orEmpty(), more, s.hidden) }
    val partial = thread != null && thread.count > thread.items.size
    LaunchedEffect(open, thread, retry, s.visit) {
        if (open && thread != null && partial) {
            full = null
            full = vm.desk.thing(thread.id).orEmpty()
        }
    }
    fun valid() = s.visit == vm.state.value.visit && vm.openKey(vm.state.value) == vm.openKey(s)
    val p = LocalTeleply.current
    if (parent.parent.isNotBlank()) {
        TextButton(onClick = {
            if (valid()) {
                sheets.details = false
                vm.open(Chat(parent.parent, parent.parentTitle, app = parent.parentApp.ifBlank { app }))
            }
        }, modifier = Modifier.heightIn(min = 48.dp)) {
            Icon(TeleplyIcons.Back, null, Modifier.size(18.dp), tint = p.muted)
            Spacer(Modifier.width(8.dp))
            Text(parent.parentTitle.ifBlank { readingLabel("回到主对话", "Parent conversation") }, color = p.text)
        }
    }
    if (list.total == 0) return
    val title = if (thread == null && parent.children.isEmpty() && parent.childCount == 0)
        readingLabel("相关对话", "Related chats") else readingLabel("子任务", "Subtasks")
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("reading-subtasks")
        .clickable(role = Role.Button) { open = true }, verticalAlignment = Alignment.CenterVertically) {
        Icon(TeleplyIcons.Chat, null, Modifier.size(19.dp), tint = p.muted)
        Text(title, Modifier.weight(1f).padding(horizontal = 12.dp), color = p.text)
        Text(list.total.toString(), color = p.text, fontWeight = FontWeight.SemiBold)
        Icon(TeleplyIcons.ChevronRight, null, Modifier.padding(start = 6.dp).size(16.dp), tint = p.muted)
    }
    if (open) DetailPage(title, { open = false }) {
        var query by remember { mutableStateOf("") }
        var search by remember { mutableStateOf(false) }
        val ordered = remember(list, state.book.live, state.on) { list.tasks.sortedByDescending { it.time(state.record(it.key)) } }
        val visible = ordered.filter { task ->
            val rec = state.record(task.key)
            query.isBlank() || listOfNotNull(rec?.title, task.chat.title, task.item?.title, task.chat.preview,
                task.item?.line, rec?.step, rec?.latest).any { it.contains(query.trim(), true) }
        }
        DetailTopBar("$title  ${list.total}", null, { open = false }, readingLabel("返回", "Back")) {
            TeleplyIconButton(if (search) TeleplyIcons.Close else TeleplyIcons.Search,
                if (search) readingLabel("关闭搜索", "Close search") else readingLabel("搜索子任务", "Search subtasks"),
                { search = !search; query = "" }, style = IconButtonStyle.Plain)
        }
        if (search) SearchLine(query, { query = it }, hint = readingLabel("搜索子任务", "Search subtasks")) {}
        LazyColumn(Modifier.fillMaxWidth().weight(1f).windowInsetsPadding(WindowInsets.navigationBars)
            .testTag("reading-subtask-list"), contentPadding = PaddingValues(horizontal = 18.dp, vertical = 6.dp)) {
            items(visible, key = { it.key }) { task ->
                RelatedTaskRow(task, state.record(task.key), state.down) {
                    if (valid() && task.key !in vm.state.value.hidden) {
                        open = false
                        sheets.details = false
                        vm.openChild(task.chat, parent)
                    }
                }
            }
            if (partial && full == null) item { LinearProgressIndicator(Modifier.fillMaxWidth(), color = ReadingGold) }
            else if (visible.isEmpty() && query.isNotBlank()) item {
                Text(readingLabel("没有匹配的子任务", "No matching subtasks"), color = p.muted)
            }
            if (list.tasks.size < list.total && (!partial || full != null)) item {
                TextButton({
                    if (list.moreChildren) vm.moreChildren(parent)
                    if (partial) retry++
                }, Modifier.heightIn(min = 48.dp)) { Text(readingLabel("加载更多子任务", "Load more subtasks")) }
            }
        }
    }
}

@Composable
internal fun RelatedTaskRow(task: RelatedTask, rec: DeskRecord?, down: Boolean, open: () -> Unit) {
    val p = LocalTeleply.current
    val chat = task.chat
    val title = rec?.title.orEmpty().ifBlank { task.item?.title.orEmpty().ifBlank { chat.title.ifBlank { chat.id } } }
    val status = rec?.state ?: chat.status
    val uncertain = rec?.unverified == true || rec?.stopUnconfirmed == true ||
        (down && status in listOf("running", "waiting"))
    val line = when {
        uncertain -> readingLabel("待核实", "Unconfirmed")
        status == "waiting" -> rec?.cards?.firstOrNull()?.let(DeskWords::question).orEmpty()
        status == "running" -> rec?.step.orEmpty().ifBlank { chat.step }
        else -> rec?.latest.orEmpty()
    }.ifBlank { task.item?.line.orEmpty() }.ifBlank { chat.preview }
    val stamp = task.time(rec)
    val time = remember(stamp, androidx.compose.ui.platform.LocalConfiguration.current) {
        if (stamp <= 0) "" else {
            val format = if (android.text.format.DateUtils.isToday(stamp)) DateFormat.getTimeInstance(DateFormat.SHORT)
                else DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT)
            format.format(Date(stamp))
        }
    }
    val large = LocalDensity.current.fontScale >= 1.3f
    val timeBelow = large || time.length > 9
    val mark = when {
        uncertain -> TeleplyIcons.Clock to readingLabel("待核实", "Unconfirmed")
        rec?.stopping == true -> TeleplyIcons.Stop to readingLabel("正在停下", "Stopping")
        status == "running" -> Icons.Filled.PlayArrow to readingLabel("正在做", "Running")
        status == "waiting" -> TeleplyIcons.Help to readingLabel("等你回答", "Waiting")
        status == "failed" -> TeleplyIcons.Warning to readingLabel("没做成", "Failed")
        status == "stopped" -> TeleplyIcons.Stop to readingLabel("已停止", "Stopped")
        else -> null
    }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button, onClick = open)
        .padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Box(Modifier.padding(top = 3.dp)) { HomeLogo(chat.app, 18.dp) }
                Text(title, Modifier.weight(1f).padding(start = 6.dp), color = p.text,
                    style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
                if (mark != null) Icon(mark.first, mark.second, Modifier.padding(start = 6.dp, top = 3.dp).size(18.dp),
                    tint = if (status == "running" && !uncertain) ReadingGold else p.muted)
                if (!timeBelow && time.isNotEmpty()) Text(time, Modifier.padding(start = 8.dp), color = p.muted,
                    style = MaterialTheme.typography.bodySmall)
            }
            if (timeBelow && time.isNotEmpty()) Text(time, color = p.muted, style = MaterialTheme.typography.bodySmall)
            if (line.isNotBlank() && line != title) Text(line, color = p.muted, style = MaterialTheme.typography.bodyMedium,
                maxLines = if (large) 3 else 2, overflow = TextOverflow.Ellipsis)
        }
        Icon(TeleplyIcons.ChevronRight, null, Modifier.padding(start = 8.dp).size(15.dp), tint = p.muted)
    }
}
