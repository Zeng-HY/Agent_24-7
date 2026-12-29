package com.pocketagentdesk.teleply

internal enum class LeftPlace(val mark: String) { Recent("recent."), Pin("pin."), Chat("chat.") }

/** One line of the list. [key] stays with it, so that it slides to its new place when something unfolds above it. */
internal sealed interface LeftLine {
    val key: String
    data class Head(override val key: String, val place: LeftPlace, val folder: String, val open: Boolean,
                    val empty: Boolean, val gap: Boolean) : LeftLine
    data class Row(override val key: String, val thing: HomeThing, val open: Boolean, val bright: Boolean) : LeftLine
    data class Kid(override val key: String, val member: HomeMember, val bright: Boolean, val last: Boolean) : LeftLine
    data class More(override val key: String, val thing: HomeThing, val loading: Boolean) : LeftLine
    data class Loose(override val key: String, val chat: Chat) : LeftLine
}

/** The one place where the open conversation is lit: in 最近 if it is open and has it, else in its project. */
internal fun leftLit(recent: List<HomeThing>, recentOpen: Boolean, folders: List<Pair<String, List<HomeThing>>>,
                     owner: HomeThing?): LeftPlace? = when {
    owner == null -> null
    recentOpen && owner in recent -> LeftPlace.Recent
    folders.any { owner in it.second } -> LeftPlace.Chat
    else -> null
}

internal fun leftLines(recent: List<HomeThing>, recentOpen: Boolean, pins: List<HomeThing>, pinsOpen: Boolean,
                       folders: List<Pair<String, List<HomeThing>>>, openFolders: Set<String>, unfolded: Set<String>,
                       current: String?, owner: HomeThing?, loose: Chat?, loading: (HomeThing) -> Boolean): List<LeftLine> = buildList {
    val lit = leftLit(recent, recentOpen, folders, owner)
    fun rows(place: LeftPlace, things: List<HomeThing>) {
        for (thing in things) {
            val root = thing.top.item.key
            val key = place.mark + root
            val open = key in unfolded
            val here = place == lit && thing == owner
            add(LeftLine.Row(key, thing, open, here && current == root))
            if (!open && (!here || current == root)) continue
            val kids = thing.members.filter { it != thing.top && (open || it.item.key == current) }
                .sortedByDescending { it.item.at }
            kids.forEachIndexed { index, kid ->
                add(LeftLine.Kid("$key/${kid.item.key}", kid, here && current == kid.item.key, index == kids.lastIndex))
            }
            if (open && thing.members.size < thing.count) add(LeftLine.More("$key/more", thing, loading(thing)))
        }
    }
    add(LeftLine.Head("recent", LeftPlace.Recent, "", recentOpen, false, false))
    if (recentOpen) rows(LeftPlace.Recent, recent)
    add(LeftLine.Head("pins", LeftPlace.Pin, "", pinsOpen, pins.isEmpty(), recentOpen))
    if (pinsOpen) rows(LeftPlace.Pin, pins)
    for ((folder, things) in folders) {
        val open = folder in openFolders
        add(LeftLine.Head("folder.$folder", LeftPlace.Chat, folder, open, false, true))
        if (open) rows(LeftPlace.Chat, things)
    }
    if (current != null && owner == null && loose != null) add(LeftLine.Loose("loose.$current", loose))
}
