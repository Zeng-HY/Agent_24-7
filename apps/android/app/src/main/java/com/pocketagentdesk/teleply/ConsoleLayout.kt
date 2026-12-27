package com.pocketagentdesk.teleply

import org.json.JSONObject

data class LayoutGroup(val id: String, val name: String, val items: List<String>, val sort: String)
data class ConsoleLayout(val pinned: List<String> = emptyList(), val pinnedSort: String = "manual",
    val groups: List<LayoutGroup> = emptyList(), val chainLatest: Map<String,String> = emptyMap())

private fun JSONObject.values(field: String): List<Any> {
    val array = optJSONArray(field) ?: return emptyList()
    return List(array.length()) { array.get(it) }
}
private fun JSONObject.keysIn(field: String) = values(field).filterIsInstance<String>()
private fun JSONObject.sortMode(field: String) = if (opt(field) == "updated") "updated" else "manual"

fun parseConsoleLayout(json: JSONObject): ConsoleLayout {
    val groups = json.values("groups").filterIsInstance<JSONObject>().mapNotNull {
        val id = it.opt("id") as? String ?: return@mapNotNull null
        if (id.isBlank()) null else LayoutGroup(id, it.opt("name") as? String ?: "", it.keysIn("items"), it.sortMode("sort"))
    }
    val latest = buildMap {
        for (chain in json.values("chains").filterIsInstance<JSONObject>()) {
            val end = chain.opt("latest") as? String ?: continue
            for (key in chain.keysIn("keys")) if (!containsKey(key)) put(key, end)
        }
    }
    return ConsoleLayout(json.keysIn("pinned"), json.sortMode("pinned_sort"), groups, latest)
}

fun parseLayoutRows(json: JSONObject): Map<String,Chat> = buildMap {
    val rows = json.optJSONObject("rows") ?: return@buildMap
    for (key in rows.keys()) {
        val row = rows.optJSONObject(key) ?: continue
        try { put(key, parseChat(row)) } catch (_: org.json.JSONException) { }
    }
}
fun ConsoleLayout.groupOf(key: String) = groups.firstOrNull { key in it.items }
fun ConsoleLayout.isPinned(key: String) = key in pinned
fun ConsoleLayout.placed() = (pinned + groups.flatMap { it.items }).toSet()
fun layoutStatusMatches(filter: String, status: String) = filter == "all" || filter == status
data class MineSection(val id: String, val title: String, val rows: List<Chat>, val group: LayoutGroup?)
fun mineSections(chats: List<Chat>, layout: ConsoleLayout, rows: Map<String,Chat>, hidden: Set<String>, source: String, status: String, more: Boolean): List<MineSection> {
    val loaded = chats.associateBy(::chatKey)
    val sources = listSourceIDs(source)
    fun sectionRows(keys: List<String>, sort: String): List<Chat> {
        val visible = keys.filterNot(hidden::contains).mapNotNull { loaded[it] ?: rows[it] }.filter {
            (sources.isEmpty() || it.app in sources) && layoutStatusMatches(status, it.status)
        }
        return if (sort == "updated") visible.sortedByDescending { it.updated } else visible
    }
    val placed = layout.placed()
    return buildList {
        val pins = sectionRows(layout.pinned, layout.pinnedSort)
        if (pins.isNotEmpty()) add(MineSection("__pinned__", "置顶", pins, null))
        for (group in layout.groups) add(MineSection(group.id, group.name, sectionRows(group.items, group.sort), group))
        val other = chats.filter { val key = chatKey(it)
            key !in hidden && key !in placed && layout.chainLatest[key] !in placed }
        if (other.isNotEmpty() || more) add(MineSection("__other__", "其他对话", other, null))
    }
}
val ListGroups = listOf("mine" to "我的分组", "none" to "不分组", "project" to "按项目", "app" to "按来源应用")
fun validListGroup(value: String) = if (ListGroups.any { it.first == value }) value else "mine"
fun layoutMeta(chat: Chat) = JSONObject().put("app",chat.app).put("id",chat.id).put("title",chat.title).apply {
    if (chat.folder.isNotBlank()) put("folder",chat.folder)
}
