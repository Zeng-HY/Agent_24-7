package com.pocketagentdesk.teleply

/** Identity always comes from the feed. Display names may coincide, even across different assistants. */
internal data class HomeMember(val item: DeskItem, val rec: DeskRecord?) {
    val kind = DeskWords.kind(rec)
    val waitingSince = rec?.cards?.firstOrNull()?.since?.takeIf { it > 0 } ?: Long.MAX_VALUE
    val started = rec?.started?.takeIf { it > 0 } ?: Long.MAX_VALUE
    val part: Float? get() = rec?.plan?.count?.takeIf { it.total > 0 }?.let {
        (it.done.toFloat() / it.total).coerceIn(0f, 1f)
    }
    val matter get() = rec?.matter.orEmpty().ifBlank { item.matter }
    fun line(name: String): String {
        val body = DeskWords.line(rec, item).let {
            if (rec?.state == "stopped" && !it.startsWith("停下了")) "停下了：$it" else it
        }
        return listOf(matter.takeUnless { it == name }.orEmpty(), body)
            .filter(String::isNotBlank).distinct().joinToString("：")
    }
}

internal data class HomeThing(val row: DeskRow, val members: List<HomeMember>) {
    val top = members.filter { it.kind == DeskWords.Waiting }.minByOrNull { it.waitingSince }
        ?: members.filter { it.kind == DeskWords.Running }.minByOrNull { it.started }
        ?: members.firstOrNull { it.kind == DeskWords.New } ?: members.first()
    val name = row.name.ifBlank { top.item.title.ifBlank { "还没有名字" } }
    val count = maxOf(row.count, members.size)
    val others = members.filter { it != top && it.kind.isNotEmpty() }
}

internal class HomeBoard(val things: List<HomeThing>) {
    val waiting = things.filter { it.top.kind == DeskWords.Waiting }.sortedBy { it.top.waitingSince }
    val running = things.filter { it.top.kind == DeskWords.Running }.sortedBy { it.top.started }
    val results = things.filterNot { it.top.rec?.active == true }
}

internal fun homeBoard(state: DeskState, hidden: Set<String>, expanded: Map<String, List<DeskItem>>): HomeBoard {
    val rows = state.book.list().distinctBy { it.id }
    // A late /thing reply must never put a moved conversation back into its former group.
    val owners = rows.flatMap { it.items }.mapTo(hashSetOf()) { it.key }
    return HomeBoard(rows.mapNotNull { source ->
        val more = expanded[source.id].orEmpty().filter { it.key !in owners }
        val row = source.copy(items = (source.items + more).distinctBy { it.key }).without(hidden)
            ?: return@mapNotNull null
        HomeThing(row, row.items.map { HomeMember(it, state.record(it.key)) })
    })
}
