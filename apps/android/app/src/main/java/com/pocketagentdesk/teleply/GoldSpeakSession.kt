package com.pocketagentdesk.teleply

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

internal data class GoldSpeakTarget(val key: ChatKey, val chat: Chat, val origin: String, val label: String) {
    fun matches(s: ReaderState) = !s.expired && s.scope == key.scope && s.origin == origin && s.device?.id == key.device
    fun canOpen(s: ReaderState) = matches(s) && chatKey(chat) !in s.hidden &&
        (s.screen == Screen.Chats || s.screen == Screen.Reading && !s.listLocked)
}

internal fun DeskItem.speakTarget(s: ReaderState, record: DeskRecord?): GoldSpeakTarget? {
    val device = s.device ?: return null
    if (s.scope.isBlank() || device.id.isBlank() || !isValidAgentId(app) || key != "$app:$id" ||
        id.isBlank() || id.startsWith("new:") || id.startsWith("@") || s.catalog.sendModes(app).isEmpty()) return null
    val rec = record?.takeIf { it.key == key && it.app == app && it.id == id }
    val chat = chat(rec)
    val part = rec?.matter.orEmpty().ifBlank { matter }
    val name = if (part.isNotBlank() && !chat.title.contains(part)) "${chat.title} · $part" else chat.title
    return GoldSpeakTarget(ChatKey(s.scope, device.id, id, app), chat, s.origin, "${s.catalog.name(app)} · $name")
        .takeIf { it.canOpen(s) }
}

/** Only the bound, foreground composer knows the live send permissions, attachments and queue.
 * Wait for its own draft to load; a failed open can be retried without losing or redirecting the words. */
internal class GoldSpeak(private val vm: ReaderViewModel, private val scope: CoroutineScope) {
    var session by mutableStateOf<GoldSpeakSession?>(null)
        private set

    fun start(context: Context, target: GoldSpeakTarget, anchor: GoldSpeakAnchor,
              offers: Boolean? = null, opened: () -> Unit = {}): GoldSpeakSession? {
        if (session != null || vm.recording != null || !target.canOpen(vm.state.value)) return null
        val child = CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]))
        val next = GoldSpeakSession(vm, child, target, context.applicationContext, anchor, offers, opened)
        session = next
        next.start()
        return next
    }

    fun close(which: GoldSpeakSession) {
        if (session !== which) return
        session = null
        which.dispose()
    }

    fun review(target: GoldSpeakTarget, words: String = "") {
        val now = vm.state.value
        val reading = now.screen == Screen.Reading && now.app == target.key.app && now.chat?.let(::chatKey) == chatKey(target.chat)
        if (!reading && target.canOpen(now)) vm.open(target.chat)
        if (words.isBlank()) return
        scope.launch {
            combine(vm.state, vm.composer.state) { s, c ->
                target.matches(s) && s.screen == Screen.Reading && s.app == target.key.app &&
                    s.chat?.let(::chatKey) == chatKey(target.chat) && c.ready && c.key == target.key
            }.first { it }
            val c = vm.composer.state.value
            val prefix = if (!reading && c.draft.isNotEmpty() && !c.draft.endsWith('\n')) "\n" else ""
            vm.composer.insertVoice(target.key, prefix + words, c.draft.length)
        }
    }
}

/** The row owns the finger only. After release recognition survives recycling and reordering. */
internal class GoldSpeakSession(
    private val vm: ReaderViewModel, private val scope: CoroutineScope,
    val target: GoldSpeakTarget, context: Context, anchor: GoldSpeakAnchor,
    val offers: Boolean?, private val opened: () -> Unit,
) {
    // A running pill and a list row can both show the same conversation.
    var host by mutableStateOf<GoldSpeakAnchor?>(anchor)
    private var words = ""
    private var interim = ""
    private var available by mutableStateOf<Boolean?>(null)
    val voice = PcVoice(vm, context, scope, VoiceDraftTarget({ words }, { words = it })) {
        target.matches(vm.state.value)
    }
    var released by mutableStateOf(false)
        private set
    var failed by mutableStateOf(false)
        private set
    val preparing get() = available == null
    val unavailable get() = available == false
    val fallback get() = interim

    /** Nothing was said: there is no speech here, or the finger only rested on the row. */
    val silent get() = available != true ||
        voice.heard.isBlank() && voice.partial.isBlank() && voice.levels.count { it > .3f } < 3

    fun start() {
        val initial = vm.state.value
        val screen = initial.screen
        val chat = initial.chat?.let(::chatKey)
        scope.launch {
            vm.state.first { !target.matches(it) || it.screen != screen || it.chat?.let(::chatKey) != chat }
            this@GoldSpeakSession.cancel()
        }
        scope.launch {
            available = try { !vm.state.value.fixture && vm.state.value.device?.connectable == true && vm.voiceAvailable() }
                catch (e: CancellationException) { throw e } catch (_: Exception) { false }
            if (available == true && !released && target.canOpen(vm.state.value)) {
                voice.begin(target.key, target.key.app, target.chat.title, target.chat.folder, 0, 0)
                voice.toHold()
            }
        }
    }

    fun cancel() = vm.goldSpeak.close(this)
    fun dispose() {
        if (voice.active) voice.cancel()
        scope.cancel()
    }

    fun release() {
        if (released || vm.goldSpeak.session !== this) return
        if (voice.cancelArmed) return cancel()
        released = true
        if (available != true) return review("")
        interim = voice.heard + voice.partial
        voice.finish()
        awaitWords()
    }

    private fun awaitWords() {
        scope.launch {
            snapshotFlow { voice.settling }.first { !it }
            if (words.isNotBlank()) review(words) else failed = true
        }
    }

    fun retry() {
        val again = voice.pill?.run ?: return
        if (!failed || !target.canOpen(vm.state.value)) return
        failed = false
        again()
        awaitWords()
    }

    fun review(text: String) {
        if (vm.goldSpeak.session !== this) return
        cancel()
        vm.goldSpeak.review(target, text)
        opened()
    }
}
