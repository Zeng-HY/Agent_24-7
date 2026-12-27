package com.pocketagentdesk.teleply

import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import org.json.JSONObject

internal fun canOpenSideChat(s: ReaderState): Boolean =
    s.device != null && s.layoutDevice == s.device.id && s.layoutRevision != null && !s.expired &&
        s.chat != null && !isNewPage(s.chat) && s.chat.id.isNotBlank() && !s.chat.group &&
        s.chat.readable != false && sideChatApps(s).isNotEmpty()

internal fun truncateSideChatQuote(text: String, maxChars: Int = 4000): String = if (text.length <= maxChars) text
    else text.take(if (maxChars > 0 && text[maxChars - 1].isHighSurrogate()) maxChars - 1 else maxChars) + "…"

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

internal data class SideChatState(
    val owner: ChatKey? = null, val targetApp: String = "", val question: String = "", val quote: String = "",
    val submitting: Boolean = false, val locked: Boolean = false, val error: String? = null,
    val tracker: SideChatRequestTracker = SideChatRequestTracker(),
) {
    val open get() = owner != null
}

internal fun sideChatApps(s: ReaderState): List<String> =
    s.newableApps() ?: listOf(s.app).filter { s.catalog.can(it) { caps -> caps.new } }

internal fun defaultSideChatApp(s: ReaderState): String {
    val apps = sideChatApps(s)
    return if (s.app in apps) s.app else apps.first()
}

@Composable
internal fun SideChatSheet(s: ReaderState, vm: ReaderViewModel, state: SideChatState) {
    val p = LocalTeleply.current
    val editable = !state.submitting && !state.locked
    TeleplySheet("开侧边对话", { if (!state.submitting) vm.closeSideChat() }) {
        val apps = sideChatApps(s)
        if (apps.isEmpty()) {
            Text("这台电脑没有可新建对话的助手", color = p.muted)
        } else if (apps.size > 1 || state.targetApp !in apps) {
            SegmentedChoice(apps.map { it to sourceName(it, s.catalog) }, state.targetApp,
                { if (editable) vm.updateSideChatApp(it) }, Modifier.graphicsLayer { alpha = if (editable) 1f else 0.5f })
        } else {
            Text(sourceName(state.targetApp, s.catalog))
        }
        if (state.quote.isNotEmpty()) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("引用的内容", Modifier.weight(1f), style = MaterialTheme.typography.note, color = p.muted)
                PillButton("清除引用", { vm.updateSideChatQuote("") }, enabled = editable, style = PillStyle.Text)
            }
            TeleplyTextField(state.quote, vm::updateSideChatQuote, "引用的内容", singleLine = false, minLines = 2, maxLines = 5, enabled = editable)
        }
        val destination = VoiceDestination(ChatKey(s.scope, s.device?.id.orEmpty(), state.tracker.requestId ?: "sidechat", state.targetApp),
            s.chat?.title.orEmpty(), s.chat?.folder.orEmpty())
        DraftVoiceField(vm, destination, editable, { state.question }, vm::updateSideChatQuestion, field = {
            TeleplyTextField(state.question, vm::updateSideChatQuestion, "输入想另问的问题", placeholder = "输入想另问的问题",
                singleLine = false, minLines = 2, maxLines = 5, enabled = editable)
        }) { recording ->
            if (!recording) {
                Spacer(Modifier.weight(1f))
                val label = when {
                    state.submitting -> "正在创建侧边对话…"
                    state.locked -> "再试一次"
                    else -> "开始提问"
                }
                PillButton(label, { vm.submitSideChat() }, enabled = !state.submitting && state.question.isNotBlank() &&
                    state.targetApp in apps && canOpenSideChat(s), style = PillStyle.Primary)
            }
        }
        state.error?.let { Text(it, style = MaterialTheme.typography.note, color = p.error) }
    }
}
