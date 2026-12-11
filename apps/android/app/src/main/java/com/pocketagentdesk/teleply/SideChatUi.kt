package com.pocketagentdesk.teleply

import org.json.JSONObject

internal fun canOpenSideChat(s: ReaderState): Boolean = s.device != null && s.chat != null && !isNewPage(s.chat) && s.chat.id.isNotBlank() && !s.chat.group && s.layoutRevision != null && !s.expired

internal fun truncateSideChatQuote(text: String, maxChars: Int = 4000): String = if (text.length > maxChars) text.take(maxChars) + "…" else text

internal fun newSideChatRequestId(): String = java.util.UUID.randomUUID().toString().replace("-", "").lowercase(java.util.Locale.ROOT)

internal data class SideChatSignature(val app: String, val text: String, val quote: String)

internal data class SideChatRequestTracker(val requestId: String? = null, val signature: SideChatSignature? = null, val forceNewAfter400: Boolean = false) {
    fun nextRequestId(app: String, text: String, quote: String, generate: () -> String = ::newSideChatRequestId): Pair<String, SideChatRequestTracker> {
        val inputs = SideChatSignature(app, text, quote)
        if (!forceNewAfter400 && requestId != null && signature == inputs) return requestId to this
        val fresh = generate()
        return fresh to SideChatRequestTracker(fresh, inputs)
    }
}

internal fun buildSideChatRequestBody(
    parentApp: String, parentId: String, parentTitle: String, parentCwd: String, parentFolder: String,
    targetApp: String, text: String, quote: String, requestId: String,
): JSONObject = JSONObject()
    .put("parent", JSONObject().put("app", parentApp).put("id", parentId).put("title", parentTitle).put("cwd", parentCwd).put("folder", parentFolder))
    .put("app", targetApp)
    .put("mode", "side_chat")
    .put("text", text)
    .put("quote", quote)
    .put("settings", JSONObject())
    .put("request_id", requestId)

internal data class SideChatState(val open: Boolean = false, val targetApp: String = "", val question: String = "", val quote: String = "", val submitting: Boolean = false, val locked: Boolean = false, val error: String? = null, val tracker: SideChatRequestTracker = SideChatRequestTracker())

internal fun sideChatApps(s: ReaderState): List<String> = s.newableApps()?.takeIf { it.isNotEmpty() } ?: listOf(s.app)

internal fun defaultSideChatApp(s: ReaderState): String {
    val apps = sideChatApps(s)
    return if (s.app in apps) s.app else apps.first()
}
