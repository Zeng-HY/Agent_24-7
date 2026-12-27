package com.pocketagentdesk.teleply

import org.json.JSONObject

/** A sheet may outlive its row. Keep the original owner and turn with each button. */
internal data class GoldFileTarget(
    val owner: ChatKey, val item: DeskItem, val turn: String, val ended: Long, val file: DeskMade,
) {
    fun current(desk: DeskState): Boolean {
        val rec = desk.recordOf(owner) ?: return false
        return rec.key == item.key && rec.app == owner.app && rec.id == owner.chat &&
            rec.turn == turn && rec.ended == ended && file in rec.made
    }
}

internal fun DeskRecord.targets(item: DeskItem, scope: String, device: String): List<GoldFileTarget> {
    if (item.key != key || item.app != app || key != "$app:$id" || id.isBlank() || id == "@new" ||
        id.startsWith("new:") || !isValidAgentId(app) || device.isBlank()) return emptyList()
    val owner = ChatKey(scope, device, id, app)
    return made.map { GoldFileTarget(owner, item, turn, ended, it) }
}

internal fun listedMadeFile(items: List<JSONObject>, path: String): JSONObject? {
    if (path.isBlank()) return null
    val exact = items.filter { it.string("path") == path }
    if (exact.isNotEmpty()) return exact.singleOrNull()
    // Windows drive paths can come back with different casing and separators. Keep POSIX case-sensitive.
    if (path.getOrNull(1) != ':') return null
    val wanted = path.replace('\\', '/')
    return items.singleOrNull { it.string("path").replace('\\', '/').equals(wanted, ignoreCase = true) }
}

/** Only the representative of a collapsed row collects sibling results. A child always owns its own tap. */
internal fun DeskState.homeFiles(item: DeskItem, rec: DeskRecord?, scope: String, hidden: Set<String>): List<GoldFileTarget> {
    if (item.key in hidden || rec != null && rec.key != item.key) return emptyList()
    val row = book.rows.values.firstOrNull { it.items.size > 1 && item in it.items }?.without(hidden)
    val items = if (row != null && DeskWords.look(row, ::record).top.key == item.key) row.items else listOf(item)
    return items.distinctBy { it.key }.mapNotNull { member ->
        val found = if (member.key == item.key) rec else record(member.key)
        found?.let { member to it }
    }.sortedWith(compareBy({ it.second.seen }, { -it.second.ended }))
        .flatMap { (member, found) -> found.targets(member, scope, device) }
}

internal fun remainingFiles(files: List<GoldFileTarget>): Long =
    files.drop(1).sumOf { if (it.file.more) it.file.count.toLong() else 1L }

internal fun List<FileRef>.withoutMade(made: List<DeskMade>): List<FileRef> {
    if (made.isEmpty()) return this
    val paths = made.filterNot { it.more }.mapTo(HashSet()) { normalizePath(it.path) }
    return filterNot { it.path.isNotBlank() && normalizePath(it.path) in paths }
}
