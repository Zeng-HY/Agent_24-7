package com.pocketagentdesk.teleply

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch

private const val KeepMs = 30_000L

/** Only the ordinary list has a local order. A receipt belongs to the list from which it was sent. */
private data class OrdinaryList(
    val origin: String, val scope: String, val device: String, val source: String, val query: String,
    val status: String, val group: String, val delegated: Boolean,
)

internal class ChatBumps(
    private val state: MutableStateFlow<ReaderState>, private val desk: StateFlow<DeskState>,
    private val scope: CoroutineScope, private val now: () -> Long,
) {
    private fun list(s: ReaderState, d: DeskState = desk.value): OrdinaryList? {
        val device = s.device?.id ?: return null
        if (s.expired || s.listSort != "updated" || (s.showsDesk() && d.device == device && d.on)) return null
        return OrdinaryList(s.origin, s.scope, device, s.listSource, s.query, s.listStatus, s.listGroup, s.groupDelegated)
    }

    private data class Bump(val before: Long?, val made: Chat?, val stamp: Long, val expires: Long)
    private val pending = linkedMapOf<String, Bump>()
    private var owner: OrdinaryList? = null
    private var original = emptyList<Chat>()

    init {
        scope.launch {
            combine(state, desk) { s, d -> list(s, d) }.distinctUntilChanged().collect { current ->
                if (owner != null && owner != current && current == list(state.value)) {
                    val s = state.value
                    val rows = plain(s)
                    clear()
                    state.value = s.copy(chats = rows)
                }
            }
        }
    }

    private fun clear() {
        pending.clear()
        original = emptyList()
        owner = null
    }

    fun forget(key: String) {
        pending.remove(key)
        if (pending.isEmpty()) clear()
    }

    fun sending(k: ChatKey): (() -> Unit)? {
        val s = state.value
        val from = list(s)?.takeIf { it.scope == k.scope && it.device == k.device } ?: return null
        val key = "${k.app}:${k.chat}"
        val before = plain(s).find { chatKey(it) == key }?.updated
        if (before == null && key !in pending) return null
        return { accept(from, key, before, null) }
    }

    fun creating(k: ChatKey): ((NewJob) -> Unit)? {
        val from = list(state.value)?.takeIf { it.scope == k.scope && it.device == k.device && it.query.isBlank() } ?: return null
        if (from.status != "all" && from.status != "running") return null
        return { job ->
            val r = job.pendingJson()
            val app = r.string("app").ifBlank { job.app }
            if (r.string("request_id").let { it.isBlank() || it == job.request } &&
                (from.source == "all" || app in listSourceIDs(from.source))) {
                val row = Chat(job.createdId, r.string("title").ifBlank { job.text }, r.string("folder").ifBlank { job.folder },
                    status = "running", app = app, created = job.created)
                accept(from, chatKey(row), null, row)
            }
        }
    }

    private fun accept(from: OrdinaryList, key: String, before: Long?, made: Chat?) {
        val s = state.value
        if (from != list(s) || key in s.hidden) return
        if (owner != from) clear()
        val rows = plain(s)
        val listed = rows.find { chatKey(it) == key }
        if (listed != null && (before == null || listed.updated > before)) return
        val fallback = pending[key]?.made ?: made
        if (listed == null && fallback == null) return
        val at = now()
        val bump = Bump(before, fallback, maxOf(at, (s.chats.maxOfOrNull { it.updated } ?: 0L) + 1), at + KeepMs)
        owner = from
        pending.remove(key)
        pending[key] = bump
        state.value = s.copy(chats = present(s, rows, emptyList()))
        scope.launch {
            delay(KeepMs)
            if (pending[key] === bump) {
                val current = state.value
                val base = plain(current)
                forget(key)
                state.value = current.copy(chats = present(current, base, emptyList()))
            }
        }
    }

    /** Undo only our changes before pagination. Never put an archived row or a previous device's rows back. */
    fun plain(s: ReaderState): List<Chat> {
        val from = owner ?: return s.chats
        if (s.chats.isEmpty() || s.origin != from.origin || s.scope != from.scope || s.device?.id != from.device) return s.chats
        val current = s.chats.associateBy(::chatKey)
        val known = original.mapTo(mutableSetOf(), ::chatKey)
        val added = s.chats.filter { chatKey(it) !in known && chatKey(it) !in pending }
        return added + original.mapNotNull { row ->
            val key = chatKey(row)
            current[key]?.let { if (key in pending) it.copy(updated = row.updated) else it }
        }
    }

    fun present(s: ReaderState, rows: List<Chat>, page: List<Chat>): List<Chat> {
        if (pending.isEmpty()) return rows
        if (owner != list(s)) { clear(); return rows }
        val at = now()
        pending.entries.removeAll { (key, p) ->
            at >= p.expires || key in s.hidden || page.any { chatKey(it) == key && (p.before == null || it.updated > p.before) }
        }
        if (pending.isEmpty()) { clear(); return rows }
        original = rows
        val front = pending.mapNotNull { (key, p) ->
            (rows.find { chatKey(it) == key } ?: p.made)?.copy(updated = p.stamp)
        }
        return front.asReversed() + rows.filterNot { chatKey(it) in pending }
    }
}
