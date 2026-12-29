package com.pocketagentdesk.teleply

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp

/** Of the shade under a finger and of the lit place while the row is held: with one shape neither looks out behind the other. */
internal val RowCorner = 20.dp

/**
 * What a row of the main page or of the list on the left answers to. A tap opens [member] ([done] then: the list shuts), a
 * held finger speaks to it, and one that lifts without a word gets the small menu of what can be done with it.
 * [thing]: the row it is the main conversation of; null for one under another.
 */
@Composable
internal fun Modifier.homeRow(thing: HomeThing?, member: HomeMember, s: ReaderState, vm: ReaderViewModel, home: HomeState,
                              done: () -> Unit = {}): Modifier =
    clip(RoundedCornerShape(RowCorner)).clickable(role = Role.Button) { if (home.open(member)) done() }
        .goldSpeak(member.item, vm, { at -> homeRowMenu(at, thing, member, vm, home, done) }, done)

internal sealed interface RowAct {
    data class File(val target: GoldFileTarget) : RowAct
    data class Pin(val on: Boolean) : RowAct
    data object Rename : RowAct
    data class Move(val enabled: Boolean) : RowAct
    data class Leave(val enabled: Boolean) : RowAct
    data class Stop(val turn: String) : RowAct
    data object Archive : RowAct
}

internal fun rowActs(thing: HomeThing?, member: HomeMember, chat: Chat, desk: DeskState, s: ReaderState): List<RowAct> = buildList {
    val quiet = member.status == HomeStatus.Quiet
    val main = thing != null && member.item.key == thing.top.item.key
    val movable = main && chat.kind.isEmpty() && !chat.group
    if (quiet) desk.homeFiles(member.item, member.rec, s.scope, s.hidden).take(5).forEach { add(RowAct.File(it)) }
    if (main) {
        add(RowAct.Pin(!thing.row.pinned))
        add(RowAct.Rename)
    }
    if (movable) {
        add(RowAct.Move(!s.layoutBusy))
        if (s.layoutDevice == s.device?.id && s.layout?.groupOf(chatKey(chat)) != null) add(RowAct.Leave(!s.layoutBusy))
    }
    val rec = member.rec
    if (rec != null && rec.works && rec.canStop && !rec.stopping && !rec.stopUnconfirmed && !rec.unverified && !desk.down) {
        add(RowAct.Stop(rec.turn))
    }
    if (movable && quiet && s.catalog.can(chat.app) { it.archive }) add(RowAct.Archive)
}

private fun homeRowMenu(at: Rect, thing: HomeThing?, member: HomeMember, vm: ReaderViewModel, home: HomeState,
                        done: () -> Unit): MenuRequest? {
    val key = member.item.key
    fun HomeMember.chat() = item.chat(rec, home.chats[key])
    val visit = vm.state.value.visit
    if (rowActs(thing, member, member.chat(), home.desk, vm.state.value).isEmpty()) return null
    return MenuRequest(at, MenuPlacement.BelowStart, homeText("对话操作", "Conversation actions")) {
        val s by vm.state.collectAsState()
        val latest = home.thingOf(key)
        val current = latest?.members?.firstOrNull { it.item.key == key } ?: member
        val owner = if (thing == null) null else latest ?: thing
        val chat = current.chat()
        val actions = rowActs(owner, current, chat, home.desk, s)
        if (s.visit != visit || actions.isEmpty()) {
            LaunchedEffect(Unit) { dismiss() }
            return@MenuRequest
        }
        for (action in actions) when (action) {
            is RowAct.File -> {
                val file = action.target.file
                val label = if (file.more) homeText("另外 ${file.count} 个在 ${file.name}", "${file.count} more in ${file.name}") else file.name
                MenuRow(label, { vm.openMade(action.target); done() }, if (file.more) TeleplyIcons.Folder else TeleplyIcons.File)
            }
            is RowAct.Pin -> MenuRow(if (action.on) homeText("置顶", "Pin") else homeText("取消置顶", "Unpin"),
                { vm.onDesk { pin(requireNotNull(owner).row.id, action.on) } }, TeleplyIcons.Pin)
            RowAct.Rename -> MenuRow(homeText("改名…", "Rename…"), { home.renaming = owner?.row }, TeleplyIcons.Pencil)
            is RowAct.Move -> MenuRow(homeText("移到分组…", "Move to group…"),
                { vm.chooseLayoutGroup { home.moving = chat } }, TeleplyIcons.Folder, enabled = action.enabled)
            is RowAct.Leave -> MenuRow(homeText("移出分组", "Remove from group"),
                { vm.removeFromGroup(chat) }, TeleplyIcons.Folder, enabled = action.enabled)
            is RowAct.Stop -> MenuRow(homeText("停下", "Stop"), { vm.onDesk { stop(key, action.turn) } }, TeleplyIcons.Stop)
            RowAct.Archive -> MenuRow(homeText("归档", "Archive"), { vm.archive(chat, s.visit) }, TeleplyIcons.Archive)
        }
    }
}

/** 改名, 移到分组 and 新建分组, asked for by a row's menu. Stands once, over both pages. */
@Composable
internal fun HomeDialogs(s: ReaderState, vm: ReaderViewModel, home: HomeState) {
    DisposableEffect(home, s.visit) {
        onDispose {
            home.renaming = null
            home.moving = null
            home.naming = null
        }
    }
    home.renaming?.let { row ->
        val initial = remember(row.id) { home.things.firstOrNull { it.row.id == row.id }?.name ?: row.name }
        RowNameDialog(homeText("改名", "Rename"), homeText("名字", "Name"), initial, 80, true, { home.renaming = null }) { text ->
            vm.onDesk { name(row.id, text.trim()) }
        }
    }
    home.moving?.let { chat ->
        TeleplySheet(homeText("移到分组", "Move to group"), onDismiss = { home.moving = null }) {
            for (group in s.layout?.groups.orEmpty()) {
                val current = chatKey(chat) in group.items
                Row(Modifier.fillMaxWidth().clickable(enabled = !current && !s.layoutBusy) {
                    vm.moveToGroup(chat, group)
                    home.moving = null
                }.padding(16.dp)) {
                    Text(group.name, Modifier.weight(1f))
                    val count = group.items.size
                    Text(if (current) homeText("当前", "Current")
                        else homeText("$count 个对话", if (count == 1) "1 conversation" else "$count conversations"))
                }
            }
            TextButton(enabled = !s.layoutBusy, onClick = {
                home.moving = null
                home.naming = NameRequest(null, chat)
            }) { Text(homeText("＋ 新建分组…", "＋ New group…")) }
        }
    }
    home.naming?.let { request ->
        val group = request.group
        val title = if (group == null) homeText("新建分组", "New group") else homeText("分组改名", "Rename group")
        RowNameDialog(title, homeText("分组名称", "Group name"), group?.name.orEmpty(), 60, !s.layoutBusy,
            { home.naming = null }) { text ->
            if (group == null) vm.createGroup(text, request.moving) else vm.renameGroup(group, text)
        }
    }
}

@Composable
private fun RowNameDialog(title: String, label: String, initial: String, limit: Int, enabled: Boolean,
                          dismiss: () -> Unit, save: (String) -> Unit) {
    var name by remember(initial) { mutableStateOf(initial.take(limit)) }
    AlertDialog(onDismissRequest = dismiss, title = { Text(title) },
        text = { TeleplyTextField(name, { name = it.take(limit) }, label = label) },
        confirmButton = {
            TextButton(enabled = enabled && name.isNotBlank(), onClick = { save(name); dismiss() }) { Text(homeText("好", "OK")) }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text(homeText("取消", "Cancel")) } })
}

/** Why something did not happen, and 撤销 after an archive. Above the lowest buttons of the page in front. */
@Composable
internal fun HomeToasts(s: ReaderState, vm: ReaderViewModel, modifier: Modifier = Modifier) {
    Column(modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        NoticeToast(s.notice, { vm.notice(null) })
        UndoBar(s.undo, vm::undoArchive, vm::dropUndo)
    }
}
