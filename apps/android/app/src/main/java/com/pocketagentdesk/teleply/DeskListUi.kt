package com.pocketagentdesk.teleply

import android.os.SystemClock
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Icon
import androidx.compose.runtime.key
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

/** A dot before a name, the same three as on the computer: orange waits for you, a turning ring works, blue is over and not looked at yet. */
@Composable
fun DeskDot(kind: String, modifier: Modifier = Modifier, size: Dp = 9.dp) {
    val p = LocalTeleply.current
    when (kind) {
        DeskWords.Running -> CircularProgressIndicator(modifier.size(size + 4.dp).semantics { contentDescription = "正在做" }, color = p.accent, strokeWidth = 2.dp, trackColor = p.line)
        DeskWords.Waiting -> Box(modifier.size(size).background(p.askDot, CircleShape).semantics { contentDescription = "等你回答" })
        DeskWords.New -> Box(modifier.size(size).background(p.accent, CircleShape).semantics { contentDescription = "做完了，还没看" })
    }
}

/** The computer's clock, twice a minute, so that 「等了 8 分钟」 goes on counting. */
@Composable
fun deskClock(desk: DeskLink, state: Any?): Long {
    val tick by produceState(0) { while (true) { delay(30_000); value++ } }
    return remember(tick, state) { desk.now() }
}

/** A button that has only just come, or changed its place, does not listen for a moment: the tap was meant for what stood there before. */
const val DeskDeafMs = 350L

/**
 * The answers of a card one tap can give. A dangerous one asks for a second tap. The one on its way turns; the others wait.
 * [quiet]: with the words that put the question away, where it need not be answered. [born]: when these buttons came to where they are now ([SystemClock.uptimeMillis]).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DeskAnswers(card: DeskCard, options: List<DeskOption>, born: Long, modifier: Modifier = Modifier, quiet: Boolean = false, onAnswer: (DeskOption) -> Unit) {
    androidx.compose.runtime.key(card.qid, card.id) {
        Column(modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Color(0xFF101012)).padding(8.dp)) {
            DeskAnswerButtons(card, options, born, onAnswer)
            if (quiet) DeskSkip(card, born) { onAnswer(DeskOption("skip", card.skip)) }
        }
    }
}
/** 「不用回答了」: nobody has to answer it, and then nobody is asked any more. */
@Composable
internal fun DeskSkip(card: DeskCard, born: Long, onSkip: () -> Unit) {
    if (card.skip.isBlank()) return
    androidx.compose.runtime.key(card.qid, card.id) {
        Text(card.skip, style = MaterialTheme.typography.labelLarge, color = LocalTeleply.current.muted,
            modifier = Modifier.heightIn(min = 44.dp).combinedClickable(enabled = card.sending.isEmpty(), role = Role.Button) {
                if (SystemClock.uptimeMillis() - born >= DeskDeafMs) onSkip()
            }.padding(horizontal = 12.dp, vertical = 12.dp))
    }
}

/** What the rows need from the page around them. [open]: the rows unfolded in place, with all their conversations. */
internal class DeskList(
    val board: HomeBoard, val old: Map<String, Chat>, val groups: List<LayoutGroup>,
    val state: DeskState, val now: Long, val open: Map<String, List<DeskItem>>, val moved: Long,
    val folds: Set<String>, val toggleFold: (String) -> Unit, val swipe: SwipeState,
    val toggle: (DeskRow) -> Unit, val rename: (DeskRow) -> Unit, val move: (Chat) -> Unit, val group: (LayoutGroup?) -> Unit, val delete: (LayoutGroup) -> Unit,
)

/** The conversation as the rest of the app knows it. [old]: the same one in the ordinary list, which knows its children. */
internal fun DeskItem.chat(rec: DeskRecord?, old: Chat? = null): Chat = (old ?: Chat(id, "", app = app)).copy(
    title = rec?.title?.ifBlank { null } ?: title.ifBlank { old?.title ?: "未命名对话" }, app = app, folder = rec?.folder?.ifBlank { null } ?: old?.folder.orEmpty(), updated = at,
    status = when (DeskWords.kind(rec)) { DeskWords.Waiting -> "waiting"; DeskWords.Running -> "running"; else -> "idle" })
/** The row without the conversations just archived on this phone; null when nothing is left of it. */
internal fun DeskRow.without(hidden: Set<String>): DeskRow? {
    if (hidden.isEmpty() || items.none { it.key in hidden }) return this
    val left = items.filter { it.key !in hidden }
    return if (left.isEmpty()) null else copy(items = left, count = count - (items.size - left.size))
}
/** All conversations of an unfolded row, the newest first: what the computer listed, and what came to the row since. */
internal fun unfolded(row: DeskRow, all: List<DeskItem>, hidden: Set<String>): List<DeskItem> =
    (row.items + all).distinctBy { it.key }.filter { it.key !in hidden }.sortedByDescending { it.at }

/** The full list retains the computer's ordering and all group operations. */
internal fun LazyListScope.deskRows(d: DeskList, s: ReaderState, vm: ReaderViewModel) {
    val rows = d.board.things
    for (thing in rows) homeRow(thing, d, s, vm)
    if (d.state.book.more) item(key = "desk-more") {
        LaunchedEffect(d.state.book.order.size) { vm.desk.show(d.state.book.order.size + DeskLink.MoreRows) }
        Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(18.dp), color = LocalTeleply.current.muted, strokeWidth = 2.dp)
        }
    }
    if (rows.isEmpty() && !d.state.book.more) item(key = "empty") { EmptyList(s, vm, false) {} }
    for (group in d.groups.filter { g -> d.state.book.rows["grp:${g.id}"] == null && g.items.isEmpty() })
        item(key = "desk-empty:${group.id}") { EmptyGroup(group, d, vm) }
    item(key = "new-group") { TextButton(enabled = !s.layoutBusy, onClick = { d.group(null) }) { Text("＋ 新建分组") } }
}

/** Reverse layout anchors new results at the thumb. Reverse each subtree too, keeping children below parents. */
internal fun LazyListScope.homeRow(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel, reverse: Boolean = false) {
    val row = thing.row
    fun children(one: DeskItem) {
        d.old[one.key]?.takeIf { it.childCount > 0 }?.let { childItems(it, s, vm, d.folds, d.toggleFold, reverse) }
    }
    fun details() {
        if (thing.count == 1) children(thing.top.item)
        else if (row.id in d.open) {
            val all = thing.members.sortedByDescending { it.item.at }
            for (member in if (reverse) all.asReversed() else all) {
                if (reverse) children(member.item)
                item(key = "desk-in:${row.place}:${member.item.key}", contentType = "desk-in") {
                    HomeInner(member, d, s, vm, Modifier.animateItem())
                }
                if (!reverse) children(member.item)
            }
        }
    }
    if (reverse) details()
    item(key = "desk:${row.place}", contentType = "desk") {
        HomeRowView(thing, d, s, vm, Modifier.animateItem())
    }
    if (!reverse) details()
}

/** Long press belongs to speech. Keep management reachable separately without racing the microphone. */
@Composable
private fun HomeMenu(thing: HomeThing?, member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, tint: Color) {
    val host = LocalMenuHost.current
    val anchor = remember { MenuAnchor() }
    val row = thing?.row
    val chat = member.item.chat(member.rec, d.old[member.item.key]).takeIf { thing == null || thing.count == 1 }
    val group = d.groups.firstOrNull { "grp:${it.id}" == row?.id }
    if (row == null && chat?.kind?.isNotEmpty() == true) return
    Box(Modifier.size(44.dp).menuAnchor(anchor).clickable(enabled = !s.listLocked, role = Role.Button) {
        host?.show(rowMenu(anchor.bounds, row, d, vm, group, chat))
    }, contentAlignment = Alignment.Center) {
        Icon(TeleplyIcons.More, "更多操作", Modifier.size(18.dp), tint)
    }
}

@Composable
private fun Modifier.homeOpen(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel): Modifier {
    val item = member.item
    return if (s.listLocked) this else goldSpeak(item, vm).clickable(role = Role.Button) {
        if (vm.state.value.device?.id == d.state.device && !vm.state.value.listLocked)
            vm.open(item.chat(member.rec, d.old[item.key]))
    }
}

@Composable
private fun HomeSwipe(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, body: @Composable () -> Unit) {
    val one = member.item
    SwipeArchive(one.key, d.swipe, member.kind == DeskWords.Running,
        !s.listLocked && s.catalog.can(one.app) { it.archive },
        { vm.archive(one.chat(member.rec, d.old[one.key]), s.visit) }, { vm.notice("它正在做，先停下再归档") }, body)
}

@Composable
private fun HomeFold(thing: HomeThing, d: DeskList, tint: Color) {
    if (thing.count < 2) return
    val open = thing.row.id in d.open
    Box(Modifier.heightIn(min = 44.dp).widthIn(min = 44.dp).clickable(role = Role.Button) { d.toggle(thing.row) }
        .semantics { stateDescription = if (open) "已展开" else "已收起"
            contentDescription = if (open) "收起对话" else "展开 ${thing.count} 个对话" },
        contentAlignment = Alignment.Center) {
        Text("${thing.count} " + if (open) "⌃" else "⌄", style = MaterialTheme.typography.labelLarge, color = tint)
    }
}

@Composable
internal fun HomeRowView(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier, compact: Boolean = false) {
    val p = LocalTeleply.current
    val top = thing.top
    val running = top.kind == DeskWords.Running
    val waiting = top.kind == DeskWords.Waiting
    val ink = if (running || waiting) Color.White else p.text
    val dim = if (running || waiting) Color(0xFFCBCBD2) else p.muted
    val time = DeskWords.time(top.rec, top.item, d.now)
    val line = top.line(thing.name)
    val header = @Composable {
        val surface = when {
            running -> Modifier.testTag("home-progress").homeProgress(top)
            waiting -> Modifier.background(HomeInk)
            else -> Modifier
        }
        Row(Modifier.fillMaxWidth().then(surface).heightIn(min = 48.dp).padding(start = 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).homeOpen(top, d, s, vm).heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (running || waiting) 7.dp else 16.dp)) {
                if (running || waiting) HomeDisc(top) else HomePaper(top, thing.count > 1)
                Column(Modifier.weight(1f)) {
                    Text(thing.name, color = ink, fontSize = if (compact) 14.sp else 16.sp,
                        fontWeight = if (top.kind.isEmpty()) FontWeight.Medium else FontWeight.SemiBold,
                        maxLines = if (running) 1 else 2, overflow = TextOverflow.Ellipsis)
                    if (!compact && !waiting && line.isNotEmpty())
                        Text(line, color = dim, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (thing.row.pinned && !compact) HomePin(dim)
                if (!compact && time.isNotBlank()) Text(time, style = MaterialTheme.typography.bodySmall, color = dim, maxLines = 1)
            }
            HomeFold(thing, d, dim)
            HomeMenu(thing, top, d, s, vm, dim)
        }
    }
    Column(modifier.fillMaxWidth().testTag("desk-row").then(if (waiting) Modifier.clip(RoundedCornerShape(24.dp)).background(HomeInk) else Modifier).padding(vertical = if (running) 4.dp else 7.dp)) {
        key(top.item.key) {
            if (thing.count == 1) HomeSwipe(top, d, s, vm, header) else header()
        }
        if (waiting) key(top.item.key) { HomeAnswers(top, line, d, s, vm) }
        if (!waiting && !running && thing.row.id !in d.open) key(top.item.key) {
            GoldFileRow(top.item, top.rec, vm)
        }
        // An active matter keeps its other updates and unopened files attached to the same entry.
        if (thing.row.id !in d.open) for (member in thing.others) key(member.item.key) {
            HomeInner(member, d, s, vm, Modifier)
        }
    }
}

@Composable
private fun HomeAnswers(member: HomeMember, line: String, d: DeskList, s: ReaderState, vm: ReaderViewModel) {
    val rec = member.rec ?: return
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(line, Modifier.fillMaxWidth().homeOpen(member, d, s, vm).padding(vertical = 6.dp),
            color = Color.White, style = MaterialTheme.typography.bodyLarge, maxLines = 4, overflow = TextOverflow.Ellipsis)
        val card = rec.cards.firstOrNull() ?: return@Column
        val born = maxOf(remember(rec.key, card.qid, card.id) { SystemClock.uptimeMillis() }, d.moved)
        val options = DeskWords.quick(card)
        val answer = { option: String ->
            vm.onDesk {
                val current = state.value
                val shown = current.record(rec.key)?.cards?.firstOrNull()
                if (current.device != d.state.device || shown?.id != card.id || shown.qid != card.qid)
                    DeskOutcome(false, "问题已更新，请再看一下")
                else answer(rec.key, card.qid, DeskSay(option))
            }
        }
        if (options != null) DeskAnswers(card, options, born, quiet = true) { answer(it.key) }
        else Row(verticalAlignment = Alignment.CenterVertically) {
            PillButton(if (card.answerable) "打开回答" else "打开看看", {
                vm.open(member.item.chat(rec, d.old[rec.key]))
            }, enabled = !s.listLocked)
            DeskSkip(card, born) { answer("skip") }
        }
    }
}

@Composable
private fun HomeInner(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier) {
    val p = LocalTeleply.current
    val item = member.item
    val title = member.matter.ifBlank { item.title.ifBlank { "未命名对话" } }
    val line = member.line("")
    val waiting = member.kind == DeskWords.Waiting
    val fresh = member.kind == DeskWords.New
    Column(modifier.padding(start = 29.dp).drawBehind {
        drawLine(p.line, Offset.Zero, Offset(0f, size.height), 1.5.dp.toPx())
    }.padding(start = 10.dp)) {
        HomeSwipe(member, d, s, vm) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).heightIn(min = 46.dp).homeOpen(member, d, s, vm),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    if (member.kind == DeskWords.Running) CircularProgressIndicator(Modifier.size(18.dp), color = p.text, strokeWidth = 2.dp)
                    else SourceMark(item.app, size = 18.dp)
                    if (fresh) HomeDot()
                    Text(if (member.matter.isEmpty() && line.isNotBlank() && line != title) "$title：$line" else line.ifBlank { title },
                        Modifier.weight(1f), color = p.text, fontWeight = if (fresh) FontWeight.SemiBold else FontWeight.Normal,
                        maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                    Text(if (waiting) "等你定" else DeskWords.time(member.rec, item, d.now),
                        style = MaterialTheme.typography.bodySmall, color = if (waiting) p.askGo else p.muted)
                }
                HomeMenu(null, member, d, s, vm, p.muted)
            }
        }
        if (member.rec?.active != true) GoldFileRow(item, member.rec, vm)
    }
}

/** Row menu. [row]: pin and name it; [chat]: the one conversation it is about, to put into a group or take out. */
private fun rowMenu(at: Rect, row: DeskRow?, d: DeskList, vm: ReaderViewModel, group: LayoutGroup?, chat: Chat?) = MenuRequest(at, MenuPlacement.BelowStart, "对话操作") {
    val now by vm.state.collectAsState()
    if (row != null) {
        MenuRow(if (row.pinned) "取消置顶" else "置顶", { vm.onDesk { pin(row.id, !row.pinned) } })
        MenuRow("改名…", { d.rename(row) })
    }
    if (chat != null && chat.kind.isEmpty()) {
        val layout = now.layout.takeIf { now.layoutDevice == now.device?.id }
        MenuRow("移到分组…", { vm.chooseLayoutGroup { d.move(chat) } }, enabled = !now.layoutBusy)
        if (layout?.groupOf(chatKey(chat)) != null) MenuRow("移出分组", { vm.removeFromGroup(chat) }, enabled = !now.layoutBusy)
    }
    if (group != null) MenuRow("删除分组", { d.delete(group) }, enabled = !now.layoutBusy)
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EmptyGroup(group: LayoutGroup, d: DeskList, vm: ReaderViewModel) {
    val p = LocalTeleply.current; val host = LocalMenuHost.current; val anchor = remember { MenuAnchor() }
    val menu = { host?.show(MenuRequest(anchor.bounds, MenuPlacement.BelowStart, "分组操作") {
        MenuRow("改名…", { d.group(group) }); MenuRow("删除分组", { d.delete(group) })
    }) }
    Column(Modifier.fillMaxWidth().menuAnchor(anchor).combinedClickable(role = Role.Button, onLongClick = { menu() }) { menu() }.padding(start = 28.dp, end = 8.dp, top = 12.dp, bottom = 12.dp)) {
        Text(group.name, style = MaterialTheme.typography.bodyLarge, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text("还是空的。长按一个对话，选「移到分组」放进来", style = MaterialTheme.typography.bodyMedium, color = p.muted)
    }
}
