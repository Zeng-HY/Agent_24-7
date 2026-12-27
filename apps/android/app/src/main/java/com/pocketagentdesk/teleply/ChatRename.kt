package com.pocketagentdesk.teleply

/** Bind the ordinary list's menu to one conversation, even if another computer has the same app/id. */
internal data class ChatRenameTarget(val origin: String, val key: ChatKey) {
    private val rowKey get() = "${key.app}:${key.chat}"

    private fun matches(row: Chat) = row.app == key.app && row.id == key.chat && !row.group && row.kind.isBlank()

    fun currentIn(s: ReaderState): Boolean {
        val row = s.chats.firstOrNull { it.app == key.app && it.id == key.chat }
            ?: s.layoutRows[rowKey]?.takeIf { s.layoutDevice == key.device && rowKey in s.layout?.placed().orEmpty() }
            ?: return false
        return s.renameTarget(row) == this
    }

    fun applyTitle(s: ReaderState, title: String): ReaderState {
        val cached = s.layoutRows[rowKey]?.takeIf { s.layoutDevice == key.device && matches(it) }
        return s.copy(
            chats = s.chats.map { if (matches(it)) it.copy(title = title) else it },
            layoutRows = if (cached == null) s.layoutRows else s.layoutRows + (rowKey to cached.copy(title = title)),
            notice = "已改名",
        )
    }
}

internal fun ReaderState.renameTarget(chat: Chat): ChatRenameTarget? {
    val computer = device ?: return null
    if (screen != Screen.Chats || listLocked || expired || scope.isBlank() || origin.isBlank() ||
        computer.id.isBlank() || !computer.connectable || account?.devices?.any { it.id == computer.id && it.connectable } != true ||
        chat.group || chat.kind.isNotBlank() || !isValidAgentId(chat.app) || chat.id.isBlank() || chat.id != chat.id.trim() ||
        isNewPage(chat) || chat.id.startsWith("@") || chatKey(chat) in hidden || !catalog.can(chat.app) { it.rename }) return null
    return ChatRenameTarget(origin, ChatKey(scope, computer.id, chat.id, chat.app))
}

private val titleSpaces = Regex("[\\s\\p{Z}\\u0085]+")

internal fun chatRenameTitle(input: String): String? =
    input.replace(titleSpaces, " ").trim().takeIf { it.codePointCount(0, it.length) in 1..80 }
