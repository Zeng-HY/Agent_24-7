package com.pocketagentdesk.teleply

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.TextButton
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import java.text.DateFormat
import java.util.Date
import androidx.compose.ui.unit.sp
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp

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

private fun RelatedTask.title(rec: DeskRecord?) =
    rec?.title.orEmpty().ifBlank { item?.title.orEmpty().ifBlank { chat.title.ifBlank { chat.id } } }

internal fun firstTasks(tasks: List<RelatedTask>, state: DeskState, limit: Int = 4): List<RelatedTask> {
    fun rank(task: RelatedTask): Int {
        val rec = state.record(task.key)
        return when (readingMark(rec?.state ?: task.chat.status, rec, state.down)) {
            StateMark.Waiting -> 0
            StateMark.Running, StateMark.Stopping, StateMark.Checking -> 1
            else -> 2
        }
    }
    return tasks.sortedWith(compareBy<RelatedTask> { rank(it) }.thenByDescending { it.time(state.record(it.key)) }).take(limit)
}

@Composable
internal fun WindowConversation(app: String, title: String, mark: StateMark?, part: Float?, click: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 40.dp).clickable(role = Role.Button, onClick = click),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(22.dp).clearAndSetSemantics {}, contentAlignment = Alignment.Center) { HomeLogo(app, 17.dp) }
        Text(title, Modifier.weight(1f), fontSize = 16.sp, color = LocalTeleply.current.ink.text,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (mark != null) StateSign(mark, part = part)
    }
}

@Composable
internal fun ReadingSubtasks(s: ReaderState, vm: ReaderViewModel, sheets: ChatSheets, chat: Chat, state: DeskState,
                             home: HomeState? = null) {
    val app = chat.app.ifEmpty { s.app }
    val root = app + ":" + chat.id
    val listed = s.chats.find { chatKey(it) == root } ?: s.layoutRows[root] ?: home?.chats?.get(root)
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
    if (list.total == 0) return
    val ink = p.ink
    var search by remember(s.visit, root) { mutableStateOf(false) }
    fun show(find: Boolean) {
        search = find
        open = true
    }
    fun visit(task: RelatedTask) {
        if (valid() && task.key !in vm.state.value.hidden) {
            open = false
            sheets.details = false
            // Rows synthesized from a modern desk item open directly like the same item in the directory.
            // Keep explicit readability (including false) and the parent link supplied by the chat list.
            val child = task.chat
            val listedChild = home?.chats?.get(task.key)
            val direct = home != null && task.item != null && child.kind == "subagent" && child.readable == null &&
                listedChild?.readable != false && state.record(task.key) != null &&
                (parent.children + parent.branches + more).none { it.id == child.id && (it.app.isEmpty() || it.app == child.app) }
            vm.openChild(if (direct) child.copy(readable = true) else child, parent)
        }
    }
    Column {
        Spacer(Modifier.height(20.dp))
        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).testTag("reading-subtasks")
            .clickable(role = Role.Button) { show(false) }, verticalAlignment = Alignment.CenterVertically) {
            Icon(TeleplyIcons.Branch, null, Modifier.size(22.dp), ink.text)
            Spacer(Modifier.width(12.dp))
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(homeText("子任务与相关对话", "Subtasks and related"), Modifier.weight(1f, fill = false),
                    fontSize = 17.sp, color = ink.text, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.width(8.dp))
                Text(list.total.toString(), color = ink.dim, fontSize = 17.sp,
                    style = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"))
            }
            if (list.total > 4) {
                Box(Modifier.offset(x = 11.5.dp).size(44.dp).clip(CircleShape).clickable(role = Role.Button) { show(true) }, contentAlignment = Alignment.Center) {
                    Icon(TeleplyIcons.Search, homeText("搜索子任务", "Search subtasks"), Modifier.size(21.dp), ink.text)
                }
            }
        }
        for (task in firstTasks(list.tasks, state)) {
            val rec = state.record(task.key)
            WindowConversation(task.chat.app, task.title(rec), readingMark(rec?.state ?: task.chat.status, rec, state.down),
                rec.readingPart()) { visit(task) }
        }
        if (list.total > 4) Row(Modifier.fillMaxWidth().heightIn(min = 40.dp).clickable(role = Role.Button) { show(false) }
            .padding(start = 34.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(homeText("查看全部", "Show all"), fontSize = 15.sp, color = ink.dim)
            Spacer(Modifier.width(6.dp))
            Icon(TeleplyIcons.ChevronRight, null, Modifier.size(12.dp), ink.dim)
        }
    }
    val title = if (thread == null && parent.children.isEmpty() && parent.childCount == 0)
        readingLabel("相关对话", "Related chats") else readingLabel("子任务", "Subtasks")
    if (open) DetailPage(title, { open = false }) {
        var query by remember { mutableStateOf("") }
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
                RelatedTaskRow(task, state.record(task.key), state.down) { visit(task) }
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
    val title = task.title(rec)
    val status = rec?.state ?: chat.status
    val mark = readingMark(status, rec, down)
    val line = when {
        mark == StateMark.Checking -> ""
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
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button, onClick = open)
        .padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Box(Modifier.padding(top = 3.dp)) { HomeLogo(chat.app, 18.dp) }
                Text(title, Modifier.weight(1f).padding(start = 6.dp), color = p.text,
                    style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
                StateSign(mark, Modifier.padding(start = 6.dp, top = 3.dp), part = rec.readingPart())
                if (!timeBelow && time.isNotEmpty()) Text(time, Modifier.padding(start = 8.dp), color = p.muted,
                    style = MaterialTheme.typography.bodySmall)
            }
            if (timeBelow && time.isNotEmpty()) Text(time, color = p.muted, style = MaterialTheme.typography.bodySmall)
            if (line.isNotBlank() && line != title) Text(line, color = p.muted, style = MaterialTheme.typography.bodyMedium,
                maxLines = if (large) 3 else 2, overflow = TextOverflow.Ellipsis)
        }
    }
}
