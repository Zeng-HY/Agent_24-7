package com.pocketagentdesk.teleply

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

internal fun homeText(zh: String, en: String) = if (Locale.getDefault().language == "en") en else zh

internal enum class HomeOrder { Newest, Oldest, Created }
internal enum class HomeGroup { None, Project, Assistant }
internal enum class HomeStatus { Waiting, Checking, Running, Quiet }

internal data class HomeMember(val item: DeskItem, val rec: DeskRecord?, val down: Boolean = false) {
    val status = when {
        rec?.stopUnconfirmed == true || rec?.unverified == true || down && rec?.active == true -> HomeStatus.Checking
        rec?.state == "waiting" -> HomeStatus.Waiting
        rec?.state == "running" -> HomeStatus.Running
        else -> HomeStatus.Quiet
    }
    val kind = if (status == HomeStatus.Checking) "" else DeskWords.kind(rec)
    val waitingSince = rec?.cards?.firstOrNull()?.since?.takeIf { it > 0 } ?: Long.MAX_VALUE
    val started = rec?.started?.takeIf { it > 0 } ?: Long.MAX_VALUE
    val part: Float? get() = rec?.plan?.count?.takeIf { it.total > 0 }?.let {
        (it.done.toFloat() / it.total).coerceIn(0f, 1f)
    }
    val matter get() = rec?.matter.orEmpty().ifBlank { item.matter }
    val title get() = item.title.ifBlank { rec?.title.orEmpty().ifBlank { matter.ifBlank { item.id } } }
    val models get() = (listOf(item.model, item.effort) + listOf("model", "effort").flatMap { field ->
        listOfNotNull(rec?.set?.get(field), rec?.want?.get(field)).map { it.label.ifBlank { it.value } }
    }).filter(String::isNotBlank).distinct().joinToString(" ")
    fun line(name: String): String {
        if (status == HomeStatus.Checking) {
            if (rec?.stopUnconfirmed == true) return homeText("停止待核实", "Stop unconfirmed")
            val time = rec?.verifiedAt?.takeIf { it > 0 }?.let { SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(it)) }
            return if (time == null) homeText("待核实", "Status unconfirmed")
                else homeText("$time 之后没有消息", "No news since $time")
        }
        val body = DeskWords.line(rec, item).let {
            if (rec?.state == "stopped" && !it.startsWith("停下了")) "停下了：$it" else it
        }
        return listOf(matter.takeUnless { it == name }.orEmpty(), body)
            .filter(String::isNotBlank).distinct().joinToString("：")
    }
}

internal data class HomeThing(val row: DeskRow, val members: List<HomeMember>, val chat: Chat? = null) {
    val thread = row.id.startsWith("thread:")
    // The urgency order inside a thread is not a parent relation.
    val top = if (thread) members.first { it.item.key == row.id.removePrefix("thread:") }
        else members.filter { it.kind == DeskWords.Waiting }.minByOrNull { it.waitingSince }
            ?: members.filter { it.kind == DeskWords.Running }.minByOrNull { it.started }
            ?: members.firstOrNull { it.kind == DeskWords.New } ?: members.first()
    val name = if (thread) top.item.title.ifBlank { row.name.ifBlank { top.title } }
        else row.name.ifBlank { top.title }
    val count = maxOf(row.count, members.size)
    val others = members.filter { it != top && it.kind.isNotEmpty() }
    val status = members.minOf { it.status }
    val childCount = maxOf(if (thread) count - 1 else 0, chat?.childCount ?: 0, chat?.children?.size ?: 0)
    val project = top.rec?.folder.orEmpty().ifBlank { top.item.folder }.ifBlank { chat?.folder.orEmpty() }.ifBlank { top.rec?.cwd.orEmpty() }
    val created = top.item.created.takeIf { it > 0 } ?: chat?.created ?: 0
    val at = maxOf(top.item.at, top.rec?.started ?: 0, top.rec?.ended ?: 0, if (thread) row.at else chat?.updated ?: 0)
    fun group(group: HomeGroup) = when (group) {
        HomeGroup.None -> ""
        HomeGroup.Project -> project
        HomeGroup.Assistant -> top.item.app
    }
    fun match(terms: List<String>): HomeMember? = members.firstOrNull { member ->
        val item = member.item
        val words = listOf(name, project, item.app, item.folder, member.title, member.rec?.title.orEmpty(),
            member.models, member.matter, member.line(name), item.line, chat?.preview.orEmpty()) + item.oldNames
        terms.all { term -> words.any { it.contains(term, ignoreCase = true) } }
    }
}

internal class HomeBoard(val things: List<HomeThing>) {
    val waiting = things.filter { it.status == HomeStatus.Waiting }.sortedBy { it.top.waitingSince }
    val running = things.filter { it.status == HomeStatus.Running }.sortedBy { it.top.started }
    val results = things.filter { it.status == HomeStatus.Quiet }

    fun sorted(order: HomeOrder) = things.sortedWith(Comparator { a, b ->
        val rank = a.status.compareTo(b.status)
        when {
            rank != 0 -> rank
            a.row.pinned != b.row.pinned -> b.row.pinned.compareTo(a.row.pinned)
            a.row.pinned -> 0 // stable server pin order
            order == HomeOrder.Created && a.created != b.created -> b.created.compareTo(a.created)
            order == HomeOrder.Oldest && minOf(a.at, b.at) > 0 -> a.at.compareTo(b.at)
            else -> b.at.compareTo(a.at)
        }
    })
}

internal fun homeBoard(state: DeskState, hidden: Set<String>, expanded: Map<String, List<DeskItem>>,
                       chats: Map<String, Chat> = emptyMap()): HomeBoard {
    val rows = state.book.list().distinctBy { it.id }
    val owners = rows.flatMap { it.items }.mapTo(hashSetOf()) { it.key }
    return HomeBoard(rows.mapNotNull { source ->
        val root = source.id.removePrefix("thread:")
        val thread = root != source.id
        if (thread && root in hidden) return@mapNotNull null
        // Late /thing replies cannot put a moved conversation back into its former group.
        val more = expanded[source.id].orEmpty().filter { it.key !in owners }
        val row = source.copy(items = (source.items + more).distinctBy { it.key }).without(hidden)
            ?: return@mapNotNull null
        if (thread && row.items.none { it.key == root }) return@mapNotNull null
        val members = row.items.map { HomeMember(it, state.record(it.key), state.down) }
        HomeThing(row, members, chats[if (thread) root else row.items.first().key])
    })
}

internal fun homeTime(at: Long, now: Long) = when (val stamp = DeskWords.clock(at, now)) {
    "刚刚" -> homeText(stamp, "Now")
    "昨天" -> homeText(stamp, "Yesterday")
    else -> stamp
}
