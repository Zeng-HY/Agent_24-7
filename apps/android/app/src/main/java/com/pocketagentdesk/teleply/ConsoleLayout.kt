package com.pocketagentdesk.teleply

import androidx.compose.ui.graphics.Color
import org.json.JSONObject

data class LayoutGroup(val id: String, val name: String, val color: String = "blue", val items: List<String> = emptyList(), val sort: String = "manual", val collapsed: Boolean = false)
data class LayoutMeta(val app: String, val id: String, val title: String)
data class ConsoleLayout(val revision: Long, val pinned: List<String>, val pinnedSort: String, val pinnedCollapsed: Boolean, val groups: List<LayoutGroup>, val metaCache: Map<String, LayoutMeta>, val rows: Map<String, Chat>)
sealed class LayoutRow {
    data class Live(val key: String, val chat: Chat) : LayoutRow()
    data class Missing(val key: String, val app: String, val title: String) : LayoutRow()
}
data class LayoutSection(val id: String, val title: String, val color: String?, val isPinned: Boolean, val defaultCollapsed: Boolean, val items: List<LayoutRow>)

private fun JSONObject.itemKeys(field: String): List<String> {
    val array = optJSONArray(field) ?: return emptyList()
    return (0 until array.length()).mapNotNull { array.opt(it) as? String }.filter(String::isNotBlank).distinct()
}

private fun <T> JSONObject.objects(parse: (String, JSONObject) -> T?): Map<String, T> = buildMap {
    for (key in keys()) {
        val obj = optJSONObject(key) ?: continue
        parse(key, obj)?.let { put(key, it) }
    }
}

internal fun parseConsoleLayout(json: JSONObject): ConsoleLayout? {
    val rows = json.optJSONObject("rows") ?: return null
    val revision = (json.opt("revision") as? Number)?.toLong() ?: return null
    val groups = json.rows("groups") { g ->
        LayoutGroup(g.string("id"), g.string("name").trim().ifBlank { "未命名分组" }, g.string("color").ifBlank { "blue" },
            g.itemKeys("items"), g.string("sort").ifBlank { "manual" }, g.optBoolean("collapsed"))
    }.filter { it.id.isNotBlank() }
    val meta = json.optJSONObject("meta_cache")?.objects { _, o -> LayoutMeta(o.string("app"), o.string("id"), o.string("title").trim()) }.orEmpty()
    return ConsoleLayout(revision, json.itemKeys("pinned"), json.string("pinned_sort").ifBlank { "manual" },
        json.optBoolean("pinned_collapsed"), groups, meta, rows.objects { key, obj ->
            runCatching { parseChat(obj) }.getOrNull()?.let { if (it.app.isBlank() && ':' in key) it.copy(app = key.substringBefore(':')) else it }
        })
}

internal fun buildLayoutSections(layout: ConsoleLayout?, query: String, listStatus: String, listSource: String, hidden: Set<String> = emptySet()): List<LayoutSection> {
    if (layout == null || query.isNotBlank() || listStatus != "all") return emptyList()
    val allowed = if (listSource == "all") null else listSourceIDs(listSource).toSet()
    fun resolve(key: String): LayoutRow? {
        layout.rows[key]?.let { chat ->
            return if (key in hidden || (allowed != null && chat.app !in allowed)) null else LayoutRow.Live(key, chat)
        }
        val meta = layout.metaCache[key]
        val app = meta?.app.orEmpty().ifBlank { key.substringBefore(':', "") }
        if (allowed != null && app !in allowed) return null
        return LayoutRow.Missing(key, app, meta?.title.orEmpty().trim().ifBlank { key.substringAfter(':') })
    }
    fun items(keys: List<String>, sort: String): List<LayoutRow> {
        val resolved = keys.mapNotNull(::resolve)
        return if (sort == "updated") resolved.sortedByDescending { (it as? LayoutRow.Live)?.chat?.updated ?: 0L } else resolved
    }
    return buildList {
        add(LayoutSection("__pinned__", "置顶", null, true, layout.pinnedCollapsed, items(layout.pinned, layout.pinnedSort)))
        for (g in layout.groups) add(LayoutSection(g.id, g.name.trim().ifBlank { "未命名分组" }, g.color, false, g.collapsed, items(g.items, g.sort)))
    }.filter { it.items.isNotEmpty() }
}

internal fun layoutFoldKey(deviceId: String, sectionId: String) = "layout_fold:$deviceId:$sectionId"
internal fun isLayoutSectionCollapsed(overrides: Map<String, Boolean>, deviceId: String, section: LayoutSection) =
    overrides[layoutFoldKey(deviceId, section.id)] ?: section.defaultCollapsed

internal fun pinRequestBody(chat: Chat): JSONObject {
    val meta = JSONObject().put("app", chat.app).put("id", chat.id).put("title", chat.title.ifBlank { "新对话" })
        .apply { if (chat.folder.isNotBlank()) put("folder", chat.folder) }
    return JSONObject().put("action", "move_item").put("key", chatKey(chat))
        .put("target_kind", "pinned").put("index", 0).put("meta", meta)
}
internal fun unpinRequestBody(chat: Chat): JSONObject =
    JSONObject().put("action", "unpin_item").put("key", chatKey(chat))

internal fun layoutGroupColor(name: String?) = Color(when (name) {
    "slate" -> 0xFF64748B
    "green" -> 0xFF10B981
    "amber" -> 0xFFF59E0B
    "coral" -> 0xFFEF4444
    "purple" -> 0xFF8B5CF6
    else -> 0xFF3B82F6
})
