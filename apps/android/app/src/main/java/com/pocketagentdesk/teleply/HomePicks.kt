package com.pocketagentdesk.teleply

/*
 * What the main page and the list on the left show, as plain rules without drawing. The same as on the iPhone
 * (SourceFilter.swift, HomePicks.swift).
 */

/** 只看哪几家: which assistants the list shows. Nothing lit, or all of them, means everything. */
internal data class SourceFilter(
    /** What was tapped. An assistant that is missing for a while keeps its place in here. */
    val chosen: Set<String> = emptySet(),
    /** The assistants that can be tapped now, in the order they are shown. */
    val apps: List<String> = emptyList(),
) {
    /** The lit marks. Empty means that everything is shown: nobody was tapped, or everybody was. */
    val lit: Set<String> = apps.filterTo(linkedSetOf()) { it in chosen }.let { if (it.size == apps.size) emptySet() else it }

    /** Something is left out. */
    val on: Boolean get() = lit.isNotEmpty()

    /** The only one shown; a new conversation begins with it. */
    val single: String? get() = lit.singleOrNull()

    fun allows(app: String): Boolean = lit.isEmpty() || app in lit

    /** The first tap shows only this one, the next ones add to it, and a tap on a lit one takes it away. */
    fun tap(app: String): SourceFilter {
        if (app !in apps) return this
        val next = if (app in lit) lit - app else lit + app
        return copy(chosen = if (next.size == apps.size) emptySet() else next)
    }
}

/** One of the three rows under the greeting. */
internal sealed interface HomeSuggestion {
    val id: String

    /** A first message under way. */
    data class Job(val job: NewJob) : HomeSuggestion {
        override val id get() = job.preview
    }

    /** A tap opens [member]. [active]: whose ring and line are shown, its own or one under it; null when nothing goes on in it. */
    data class Topic(val thing: HomeThing, val member: HomeMember, val active: HomeMember?) : HomeSuggestion {
        override val id get() = member.item.key
        val title get() = if (member == thing.top) thing.name else member.title
    }
}

private fun DeskItem.canSuggest() = by != "program" && id.isNotBlank() && !id.startsWith("@") && !id.startsWith("new:")

/** A main conversation the person began, not a program's and not one under another. */
private fun HomeThing.own(): Boolean {
    val item = top.item
    return thread && at > 0 && name.isNotBlank() && item.parent.isBlank() && item.kind.isBlank() && item.canSuggest() &&
        chat?.group != true && chat?.parent.isNullOrBlank() && chat?.kind.isNullOrBlank() && chat?.readable != false &&
        chat?.status != "archived" && top.rec?.state != "archived"
}

internal const val HomeRecents = 10
internal const val HomeSuggestions = 3

/** 最近: the newest main conversations [allows] lets through, whatever goes on in them. */
internal fun homeRecents(things: List<HomeThing>, limit: Int = HomeRecents, allows: (String) -> Boolean = { true }): List<HomeThing> =
    things.filter { it.own() && allows(it.top.item.app) }.sortedByDescending { it.at }.take(limit)

/**
 * The main page: a first message under way, then what waits for an answer (also one under another conversation: its row opens
 * that very one), then what runs, then the newest. No conversation twice. The filter of the list does not reach here.
 */
internal fun homeSuggestions(things: List<HomeThing>, jobs: List<NewJob>, limit: Int = HomeSuggestions): List<HomeSuggestion> {
    val found = mutableListOf<HomeSuggestion>()
    jobs.filterNot { it.accepted }.sortedByDescending { it.created }.mapTo(found) { HomeSuggestion.Job(it) }
    val used = hashSetOf<String>()
    things.filter { it.top.item.canSuggest() }.flatMap { thing ->
        thing.members.filter { it.status == HomeStatus.Waiting && it.item.canSuggest() }.map { thing to it }
    }
        .sortedByDescending { (_, member) -> member.item.at }
        .forEach { (thing, member) ->
            used += thing.row.id
            found += HomeSuggestion.Topic(thing, member, member)
        }
    things.filter { it.status != HomeStatus.Quiet && it.own() }.sortedByDescending { it.at }.forEach { thing ->
        if (used.add(thing.row.id)) {
            val active = thing.top.takeIf { it.status != HomeStatus.Quiet } ?: thing.members.minBy { it.status }
            found += HomeSuggestion.Topic(thing, thing.top, active)
        }
    }
    for (thing in homeRecents(things, Int.MAX_VALUE)) {
        if (found.size >= limit) break
        if (used.add(thing.row.id)) found += HomeSuggestion.Topic(thing, thing.top, null)
    }
    return found.take(limit)
}

internal const val HomeOthers = 3

/**
 * 其他对话, in the window beside an open conversation: what waits for an answer, also one under another conversation, then the
 * main ones with something not read yet. [open] stays out, and with a main conversation the ones listed under it.
 */
internal fun homeOthers(things: List<HomeThing>, open: String?, limit: Int = HomeOthers): List<HomeSuggestion.Topic> {
    val rest = things.filter { it.top.item.key != open && it.top.item.canSuggest() }
    val waiting = rest.flatMap { thing ->
        thing.members.filter { it.status == HomeStatus.Waiting && it.item.key != open && it.item.canSuggest() }.map { thing to it }
    }.sortedByDescending { (_, member) -> member.item.at }.map { (thing, member) -> HomeSuggestion.Topic(thing, member, member) }
    val used = waiting.mapTo(hashSetOf()) { it.thing.row.id }
    val fresh = homeRecents(rest, Int.MAX_VALUE).filter { thing ->
        thing.top.kind == DeskWords.New && thing.row.id !in used && thing.members.none { it.item.key == open }
    }.map { HomeSuggestion.Topic(it, it.top, null) }
    return (waiting + fresh).take(limit)
}

/** The projects, each with its conversations: what waits or runs first, then the pinned ones, then the newest. */
internal fun homeProjects(things: List<HomeThing>, allows: (String) -> Boolean = { true }): List<Pair<String, List<HomeThing>>> =
    HomeBoard(things.filter { allows(it.top.item.app) }).sorted(HomeOrder.Newest).groupBy { it.project }.toList()

/**
 * Whether this computer can fill the main page and the list on the left: it sends its conversations as threads (or has none
 * yet). An older one keeps the page it always had. [before]: what it was the last time, while it has not answered.
 */
internal fun carriesHome(desk: DeskState, device: String?, before: Boolean): Boolean = when {
    device == null || desk.device != device -> before
    desk.on -> desk.book.order.isEmpty() || desk.book.order.any { it.startsWith("thread:") }
    else -> desk.offered != false && before
}
