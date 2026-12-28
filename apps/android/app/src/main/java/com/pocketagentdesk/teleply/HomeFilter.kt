package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp

@Composable
internal fun homeSourceKey(s: ReaderState): String = remember(s.origin, s.scope, s.device?.id, s.fixture) {
    val owner = listOf(s.origin, s.scope, s.device?.id, s.fixture).joinToString("\u0000")
    "home.apps." + java.util.UUID.nameUUIDFromBytes(owner.toByteArray())
}

/** No selection means all sources, including newly connected ones. A thread always follows its root. */
internal fun Set<String>.includesHomeApp(app: String) = isEmpty() || app in this

internal fun Set<String>.toggleHomeApp(app: String, options: List<String>): Set<String> {
    val selection = if (app in this) this - app else this + app
    return if (options.all { it in selection }) emptySet() else selection
}

internal fun List<HomeThing>.homeSources(selected: Set<String>) =
    if (selected.isEmpty()) this else filter { selected.includesHomeApp(it.top.item.app) }

internal fun homeSearchExtras(board: HomeBoard, selected: Set<String>, shown: Set<String>,
                              hidden: Set<String>, chats: List<Chat>): List<Chat> {
    // A server search can return a child as a hit. Keep the parent as the only destination.
    val owners = buildMap {
        for (thing in board.things) if (thing.thread) for (member in thing.members) put(member.item.key, thing)
    }
    return chats.mapNotNull { chat ->
        val key = chatKey(chat)
        if (key in hidden) return@mapNotNull null
        val parent = if (chat.parent.isEmpty()) key else chat.parentApp.ifBlank { chat.app } + ":" + chat.parent
        val owner = owners[key] ?: owners[parent]
        val target = when {
            owner != null -> owner.top.item.chat(owner.top.rec, owner.chat)
            chat.parent.isNotBlank() -> Chat(chat.parent, chat.parentTitle.ifBlank { chat.parent },
                app = chat.parentApp.ifBlank { chat.app })
            else -> chat
        }
        target.takeIf { selected.includesHomeApp(it.app) && chatKey(it) !in hidden && chatKey(it) !in shown }
    }.distinctBy(::chatKey)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HomeSources(options: List<String>, selected: Set<String>, choose: (Set<String>) -> Unit, edit: () -> Unit) {
    val p = LocalTeleply.current
    FlowRow(Modifier.fillMaxWidth().testTag("home-sources"), horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        TextButton(onClick = { choose(emptySet()) }, modifier = Modifier.heightIn(min = 48.dp)) {
            Text(homeText("全部", "All"), color = p.text)
        }
        for (app in options) {
            val on = app in selected
            Box(Modifier.size(48.dp).clip(CircleShape)
                .background(if (on) HomeGold.copy(alpha = .22f) else p.control)
                .toggleable(on, role = Role.Checkbox) { choose(selected.toggleHomeApp(app, options)) },
                contentAlignment = Alignment.Center) {
                HomeLogo(app, 21.dp)
                if (on) Icon(TeleplyIcons.Check, null, Modifier.align(Alignment.BottomEnd)
                    .padding(end = 4.dp, bottom = 4.dp).size(13.dp).background(HomeGold, CircleShape),
                    androidx.compose.ui.graphics.Color.Black)
            }
        }
        if (options.size > 1) HomeOrderButton(edit)
    }
}

// The desktop limits /desk/feed to 400 rows. Grow the existing subscription one page at a time.
internal const val HomeRowLimit = 400
internal fun homeNextPage(book: DeskBook): Int? =
    if (book.more && book.order.size < HomeRowLimit)
        (book.order.size + DeskLink.MoreRows).coerceAtMost(HomeRowLimit) else null
