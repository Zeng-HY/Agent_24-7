package com.pocketagentdesk.teleply

import android.os.SystemClock
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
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
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

/** Compact activity mark shared with the conversation list. */
@Composable
fun DeskDot(kind: String, modifier: Modifier = Modifier, size: Dp = 9.dp) {
    val p = LocalTeleply.current
    when (kind) {
        DeskWords.Running -> CircularProgressIndicator(modifier.size(size + 4.dp).semantics { contentDescription = "正在做" }, color = HomeGold, strokeWidth = 2.dp, trackColor = p.line)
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
    val reload: (DeskRow) -> Unit, val toggle: (DeskRow) -> Unit, val rename: (DeskRow) -> Unit, val move: (Chat) -> Unit, val group: (LayoutGroup?) -> Unit, val delete: (LayoutGroup) -> Unit,
)

/** The conversation as the rest of the app knows it. [old]: the same one in the ordinary list, which knows its children. */
internal fun DeskItem.chat(rec: DeskRecord?, old: Chat? = null): Chat = (old ?: Chat(id, "", app = app)).copy(
    title = rec?.title?.ifBlank { null } ?: title.ifBlank { old?.title ?: "未命名对话" }, app = app, folder = rec?.folder?.ifBlank { null } ?: folder.ifBlank { old?.folder.orEmpty() }, updated = at,
    created = created.takeIf { it > 0 } ?: old?.created ?: 0,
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

internal fun LazyListScope.homeRow(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel,
                                   preview: Boolean = true, match: HomeMember? = null) {
    val row = thing.row
    item(key = "desk:${row.id}", contentType = "desk") {
        HomeRowView(thing, d, s, vm, preview, match)
    }
    if (thing.count == 1 && !thing.thread) {
        thing.chat?.takeIf { it.childCount > 0 }?.let { childItems(it, s, vm, d.folds, d.toggleFold) }
    }
    if (row.id !in d.open) return
    for (member in thing.members.sortedByDescending { it.item.at }) {
        if (!thing.thread || member != thing.top) {
            item(key = "desk-in:${row.id}:${member.item.key}", contentType = "desk-in") {
                HomeInner(member, d, s, vm, Modifier, thing.thread)
            }
        }
        if (!thing.thread) d.old[member.item.key]?.takeIf { it.childCount > 0 }?.let {
            childItems(it, s, vm, d.folds, d.toggleFold)
        }
    }
    if (thing.thread && thing.members.size < thing.count) item(key = "retry:${row.id}") {
        TextButton(onClick = { d.reload(row) }) { Text(homeText("加载更多子任务", "Load more subtasks")) }
    }
}

/** Long press belongs to speech. Keep management reachable separately without racing the microphone. */
@Composable
private fun HomeMenu(thing: HomeThing?, member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, tint: Color) {
    val host = LocalMenuHost.current
    val anchor = remember { MenuAnchor() }
    val row = thing?.row
    val chat = member.item.chat(member.rec, d.old[member.item.key]).takeIf { thing == null || thing.thread || thing.count == 1 }
    val group = d.groups.firstOrNull { "grp:${it.id}" == row?.id }
    if (row == null && chat?.kind?.isNotEmpty() == true) return
    val stamp = if (thing?.thread == true && member.status == HomeStatus.Quiet) homeTime(thing.at, d.now) else ""
    Box(Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp).menuAnchor(anchor).clickable(enabled = !s.listLocked, role = Role.Button) {
        host?.show(rowMenu(anchor.bounds, row, d, vm, group, chat))
    }, contentAlignment = Alignment.Center) {
        if (stamp.isEmpty()) Icon(TeleplyIcons.More, "更多操作", Modifier.size(18.dp), tint)
        else Text(stamp, Modifier.padding(end = 16.dp).semantics { contentDescription = homeText("更多操作", "More actions") }, color = tint, fontSize = 13.sp, maxLines = 1)
    }
}

@Composable
internal fun Modifier.homeOpen(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel): Modifier {
    val item = member.item
    // The click stands first: the one further in takes the finger, and with the hold in there speech never began.
    return if (s.listLocked) this else clickable(role = Role.Button) {
        if (vm.state.value.visit == s.visit && vm.state.value.device?.id == d.state.device &&
            item.key !in vm.state.value.hidden && !vm.state.value.listLocked)
            vm.open(item.chat(member.rec, d.old[item.key]))
    }.goldSpeak(item, vm)
}

@Composable
private fun HomeSwipe(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, body: @Composable () -> Unit) {
    val one = member.item
    SwipeArchive(one.key, d.swipe, member.rec?.active == true || member.status == HomeStatus.Checking,
        !s.listLocked && s.catalog.can(one.app) { it.archive },
        { vm.archive(one.chat(member.rec, d.old[one.key]), s.visit) }, { vm.notice("它正在做，先停下再归档") }, body)
}

@Composable
private fun HomeFold(thing: HomeThing, d: DeskList, tint: Color) {
    if (thing.count < 2) return
    val open = thing.row.id in d.open
    Box(Modifier.heightIn(min = 44.dp).widthIn(min = 44.dp).clickable(role = Role.Button) { d.toggle(thing.row) }
        .semantics { stateDescription = if (open) homeText("已展开", "Expanded") else homeText("已收起", "Collapsed")
            contentDescription = when {
                thing.thread -> homeText("${thing.childCount} 个子任务", "${thing.childCount} subtasks")
                open -> "收起对话"
                else -> "展开 ${thing.count} 个对话"
            } },
        contentAlignment = Alignment.Center) {
        Text((if (thing.thread) "↳ ${thing.childCount}" else "${thing.count} ") + if (open) "⌃" else if (!thing.thread) "⌄" else "", style = MaterialTheme.typography.labelLarge, color = tint)
    }
}

@Composable
internal fun HomeRowView(thing: HomeThing, d: DeskList, s: ReaderState, vm: ReaderViewModel,
                         preview: Boolean = true, match: HomeMember? = null) {
    val p = LocalTeleply.current
    val top = thing.top
    val waiting = top.kind == DeskWords.Waiting
    val running = top.kind == DeskWords.Running
    val active = top.status != HomeStatus.Quiet
    val line = top.line(if (thing.thread) top.matter else thing.name).ifBlank { thing.chat?.preview.orEmpty() }
    val time = DeskWords.time(top.rec, top.item, d.now)
    val header = @Composable {
        Row(Modifier.fillMaxWidth().heightIn(min = 60.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).homeOpen(top, d, s, vm).heightIn(min = 52.dp), contentAlignment = Alignment.CenterStart) {
                if (top.kind == DeskWords.New) HomeDot(Modifier.padding(start = 7.dp))
                Column(Modifier.padding(start = 22.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                        HomeLogo(top.item.app)
                        Text(thing.name, Modifier.weight(1f), color = p.text, fontSize = 17.sp, lineHeight = 22.sp,
                            fontWeight = if (top.kind.isEmpty()) FontWeight.Medium else FontWeight.SemiBold,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                        if (thing.row.pinned) HomePin(p.muted)
                        if (!thing.thread && (!active || waiting) && time.isNotBlank())
                            Text(time, color = p.muted, fontSize = 12.sp, maxLines = 1)
                    }
                    if ((preview || active) && (line.isNotBlank() || match != null)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Spacer(Modifier.width(17.dp))
                            Text(line, color = if (top.kind == DeskWords.New || waiting) p.text else p.muted,
                                fontSize = 14.sp, lineHeight = 19.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (match != null) {
                        val context = (listOf(match.title, match.models) + match.item.oldNames)
                            .filter { it.isNotBlank() && it != thing.name }.distinct().joinToString(" · ")
                        if (context.isNotEmpty()) Text(context, color = p.muted, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            if (active) Box(Modifier.then(when {
                waiting -> Modifier.testTag("home-question")
                running -> Modifier.testTag("home-progress")
                else -> Modifier
            }).homeOpen(top, d, s, vm)) { HomeDisc(top, d.now) }
            if (thing.thread && thing.status < top.status) {
                val child = thing.members.first { it.status == thing.status }
                Box(Modifier.size(48.dp).clickable(role = Role.Button) { d.toggle(thing.row) }, contentAlignment = Alignment.Center) {
                    HomeDisc(child, d.now, small = true)
                }
            }
            HomeFold(thing, d, p.muted)
            HomeMenu(thing, top, d, s, vm, p.muted)
        }
    }
    Column(Modifier.fillMaxWidth().testTag("desk-row").padding(vertical = 4.dp)) {
        key(top.item.key) {
            if (thing.thread || thing.count == 1) HomeSwipe(top, d, s, vm, header) else header()
            // Older desks offered inline answers. Thread questions open their own conversation.
            if (waiting && !thing.thread) HomeAnswers(top, d, s, vm)
            if (!active) Box(Modifier.padding(start = 22.dp)) { GoldFileRow(top.item, top.rec, vm) }
        }
        if (!thing.thread && thing.row.id !in d.open) for (member in thing.others) key(member.item.key) {
            HomeInner(member, d, s, vm, Modifier)
        }
    }
}

@Composable
private fun HomeAnswers(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel) {
    val rec = member.rec ?: return
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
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
internal fun HomeInner(member: HomeMember, d: DeskList, s: ReaderState, vm: ReaderViewModel, modifier: Modifier, thread: Boolean = false) {
    val p = LocalTeleply.current
    val item = member.item
    val title = if (thread) member.title else member.matter.ifBlank { item.title.ifBlank { "未命名对话" } }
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
                    if (member.status != HomeStatus.Quiet) HomeDisc(member, d.now, small = true)
                    HomeLogo(item.app)
                    if (fresh) HomeDot()
                    if (thread) Column(Modifier.weight(1f).padding(vertical = 10.dp)) {
                        Text(title, color = p.text, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        val preview = member.line(member.matter)
                        if (preview.isNotBlank()) Text(preview, color = p.muted, fontSize = 14.sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else Text(if (member.matter.isEmpty() && line.isNotBlank() && line != title) "$title：$line" else line.ifBlank { title },
                        Modifier.weight(1f), color = p.text, fontWeight = if (fresh) FontWeight.SemiBold else FontWeight.Normal,
                        maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                    Text(if (member.status == HomeStatus.Checking) "" else if (waiting) homeText("等你定", "Waiting") else if (thread && member.status == HomeStatus.Quiet) homeTime(item.at, d.now) else DeskWords.time(member.rec, item, d.now),
                        style = MaterialTheme.typography.bodySmall, color = if (waiting) p.askGo else p.muted)
                }
                if (!thread) HomeMenu(null, member, d, s, vm, p.muted)
            }
        }
        if (member.status == HomeStatus.Quiet) GoldFileRow(item, member.rec, vm)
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
