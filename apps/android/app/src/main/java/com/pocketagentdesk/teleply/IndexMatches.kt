package com.pocketagentdesk.teleply

import org.json.JSONObject

internal fun parseIndexMatches(data: JSONObject, query: String): List<Chat> {
    if (data.string("q") != query) return emptyList()
    return data.rows("items") { it }.mapNotNull { json ->
        if (json.optBoolean("hidden")) return@mapNotNull null
        val item = parseDeskItem(json) ?: return@mapNotNull null
        if (item.id.isBlank() || !isValidAgentId(item.app) || item.key.substringBefore(':') != item.app)
            return@mapNotNull null
        val parent = item.parent.ifBlank { json.string("row").takeIf { it.startsWith("thread:") }?.removePrefix("thread:").orEmpty() }
        val parentKey = parent.takeIf { it.isNotBlank() && it != item.key && it != item.id }.orEmpty()
        val parentApp = parentKey.substringBefore(':', item.app)
        if (!isValidAgentId(parentApp)) return@mapNotNull null
        Chat(item.id, item.title.ifBlank { json.string("name").ifBlank { item.id } },
             folder = item.folder, preview = item.line, app = item.app, updated = item.at, kind = item.kind,
             parent = parentKey.substringAfter(':'), parentApp = parentApp, parentTitle = json.string("name"))
    }.distinctBy(::chatKey)
}
