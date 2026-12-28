package com.pocketagentdesk.teleply

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import org.json.JSONObject

/** One inbox for the lifetime of the reader. Never retain the activity or put selected URIs in the conversation. */
internal class ReadingPicks : AutoCloseable {
    data class Pending(val owner: ChatKey, val uri: Uri, val image: Boolean, val order: Long, val previous: String = "", val file: PhoneFile? = null)
    private var sequence = 0L
    private val waiting = mutableListOf<Pending>()
    private val active = mutableMapOf<String, Pending>()
    private var watcher: Job? = null
    private val main by lazy { Handler(Looper.getMainLooper()) }
    var owner: ChatKey? = null
        private set

    fun start(key: ChatKey?): Boolean {
        if (key == null || owner != null) return false
        owner = key
        return true
    }

    fun finish(): ChatKey? = owner.also { owner = null }

    fun forget(local: String) {
        active.remove(local)
        waiting.removeAll { it.previous == local }
    }

    override fun close() {
        watcher?.cancel()
        waiting.clear()
        active.clear()
        owner = null
    }

    fun receive(vm: ReaderViewModel, context: Context, key: ChatKey, items: List<Pair<Uri, Boolean>>) {
        if (items.isEmpty()) return
        enqueue(vm, context, key, items.map { Pending(key, it.first, it.second, ++sequence) })
    }

    /** Provider I/O is off the UI thread. Keep the picker's captured owner across the suspension. */
    fun resolve(vm: ReaderViewModel, context: Context, key: ChatKey, uris: List<Uri>, photos: Boolean): Job {
        val app = context.applicationContext
        val tickets = uris.map { ++sequence }
        vm.workspace.resolvingFiles(key, 1)
        return vm.viewModelScope.launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) {
            val jobs = try {
                val batch = withContext(Dispatchers.IO) {
                    uris.mapIndexed { index, uri ->
                        val file = app.describePhoneFile(uri, photos)
                        Pending(key, uri, file.image, tickets[index], file = file)
                    }
                }
                enqueue(vm, app, key, batch)
            } finally {
                vm.workspace.resolvingFiles(key, -1)
            }
            jobs.joinAll()
        }
    }

    fun attach(vm: ReaderViewModel, context: Context, key: ChatKey, files: List<PhoneFile>) {
        enqueue(vm, context, key, files.map { Pending(key, it.uri, it.image, ++sequence, file = it) })
    }

    private fun enqueue(vm: ReaderViewModel, context: Context, key: ChatKey, items: List<Pending>): List<Job> {
        waiting += items
        val app = context.applicationContext
        if (watcher == null) watcher = vm.viewModelScope.launch {
            combine(vm.workspace.state, vm.composer.state, vm.state) { ws, chat, s ->
                val k = ws.key
                k?.takeIf { !s.expired && s.scope == k.scope && s.device?.id == k.device &&
                    (if (k.chat == "@new") s.app == k.app && s.chat == null else vm.openKey(s) == k) &&
                    canAttachPhoneFiles(k, ws, chat, s.catalog, s.chat?.kind == "side_chat") }
            }.collect { ready ->
                // Do not mutate the workspace while processing its readiness event.
                if (ready != null && waiting.any { it.owner == ready }) main.post { drain(vm, app, ready) }
            }
        }
        return drain(vm, app, key)
    }

    private fun drain(vm: ReaderViewModel, app: Context, key: ChatKey): List<Job> {
        if (waiting.none { it.owner == key }) return emptyList()
        val s = vm.state.value
        if (s.expired || s.scope != key.scope || s.device?.id != key.device || s.app != key.app ||
            (s.chat?.id ?: "@new") != key.chat || !vm.canAttach(key)) return emptyList()
        val batch = waiting.filter { it.owner == key }.sortedBy { it.order }
        waiting.removeAll(batch.toSet())
        fun rows() = JSONObject(vm.workspace.state.value.saved).rows("uploads") { it }
        val retry = batch.filter { pick ->
            if (pick.previous.isEmpty()) return@filter true
            val old = rows().find { it.string("local") == pick.previous }
            when {
                old == null -> true
                old.string("status") == "ready" -> false
                else -> { vm.workspace.removeUpload(pick.previous); true }
            }
        }
        val existing = rows()
        val plan = pickPlan(retry.map { it to it.image }, existing.count { it.optBoolean("image") },
            existing.count { !it.optBoolean("image") } + JSONObject(vm.workspace.state.value.saved).fileReferences(),
            s.catalog.params(key.app).maxImages)
        plan.note?.let { vm.workspace.attachmentNote(key, it) }
        val jobs = mutableListOf<Job>()
        for ((pick, image) in plan.take) {
            // Workspace reserves its local id on Main.immediate before the first provider read.
            val before = rows().map { it.string("local") }.toSet()
            val job = vm.workspace.importPhoneFile(app, pick.uri, image, pick.file)
            if (job == null) {
                waiting += pick
                continue
            }
            jobs += job
            val local = rows().firstOrNull { it.string("local") !in before }?.string("local") ?: continue
            active[local] = pick
            job.invokeOnCompletion { cause ->
                main.post {
                    val selected = active.remove(local) ?: return@post
                    if (cause is kotlinx.coroutines.CancellationException) {
                        // A workspace switch cancels imports. Explicit removal already forgot the id.
                        waiting += selected.copy(previous = local)
                        main.post { drain(vm, app, key) }
                    }
                }
            }
        }
        return jobs
    }
}

internal val ReaderViewModel.readingPicks: ReadingPicks
    get() = getCloseable<ReadingPicks>("reading.picks") ?: ReadingPicks().also { addCloseable("reading.picks", it) }
