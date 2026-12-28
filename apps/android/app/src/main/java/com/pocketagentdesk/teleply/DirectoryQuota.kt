package com.pocketagentdesk.teleply

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow

/** Apply a presence reply without navigating, rebinding a conversation or overwriting a newer login. */
internal fun ReaderState.applyPresence(before: ReaderState, fresh: Account): ReaderState {
    if (expired || fixture || origin != before.origin || scope != before.scope ||
        account == null || account != before.account || account.email != fresh.email) return this
    val current = device?.let { picked ->
        fresh.devices.firstOrNull { it.id == picked.id } ?: picked.copy(connectable = false)
    }
    return copy(account = fresh, device = current)
}

internal fun ReaderState.meterApps() = knownApps().orEmpty().distinct().filter { catalog.can(it) { c -> c.usage } }

internal data class QuotaSnapshot(val owner: List<String> = emptyList(),
                                  val values: Map<String, AgentUsage> = emptyMap(),
                                  val failed: Set<String> = emptySet())

internal fun ReaderState.meterOwner() = listOf(origin, scope, device?.id.orEmpty())

internal class DirectoryQuota(private val scope: CoroutineScope, private val now: () -> Long) {
    val snapshot = MutableStateFlow(QuotaSnapshot())
    private val jobs = mutableMapOf<String, Job>()
    private val times = mutableMapOf<String, Long>()
    private var warmed = false
    private var active: ReadApi? = null

    fun bind(s: ReaderState, api: ReadApi?, foreground: Boolean) {
        val key = if (s.expired || s.account == null || s.device == null) emptyList() else s.meterOwner()
        if (!foreground || key != snapshot.value.owner) {
            jobs.values.forEach { it.cancel() }
            jobs.clear()
            if (key != snapshot.value.owner) {
                times.clear()
                snapshot.value = QuotaSnapshot(key)
                warmed = false
            }
        }
        active = api.takeIf { foreground && key.isNotEmpty() }
        if (!warmed && active != null && !s.fixture && s.device?.connectable == true && s.meterApps().isNotEmpty()) {
            warmed = true
            refresh(s, true)
        }
    }

    fun refresh(s: ReaderState, warm: Boolean = false) {
        val api = active ?: return
        val device = s.device?.takeIf { it.connectable }?.id ?: return
        val key = s.meterOwner()
        if (snapshot.value.owner != key || s.expired) return
        for (app in s.meterApps()) {
            val keep = if (app in snapshot.value.failed) 15000L else 60000L
            if (app in jobs || times[app]?.let { now() - it in 0L until keep } == true) continue
            val job = scope.launch(start = CoroutineStart.LAZY) {
                if (warm) delay(750)
                val value = try {
                    parseAgentUsage(app, api.directoryUsage(device, app))
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { null }
                ensureActive()
                val old = snapshot.value
                if (key != old.owner) return@launch
                jobs.remove(app)
                times[app] = now()
                snapshot.value = if (value != null && value.available && (value.windows.isNotEmpty() || value.text.isNotBlank()))
                    old.copy(values = old.values + (app to value), failed = old.failed - app)
                else old.copy(failed = old.failed + app)
            }
            jobs[app] = job
            job.start()
        }
    }
}
