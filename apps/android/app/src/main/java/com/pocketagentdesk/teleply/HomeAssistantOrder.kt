package com.pocketagentdesk.teleply

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Store IDs, not indices. A disconnected assistant keeps its place, new ones join at the end. */
internal class HomeAssistantOrder(private val prefs: SharedPreferences, private val key: String) {
    private var saved by mutableStateOf(prefs.getString(key, "").orEmpty().split(',').filter(::isValidAgentId).distinct())
    val custom get() = saved.isNotEmpty()

    fun visible(available: Collection<String>, catalog: List<String>): List<String> {
        val ids = available.toSet()
        return (saved + catalog + available).filter { it in ids }.distinct()
    }

    fun move(visible: List<String>, app: String, step: Int) {
        val index = visible.indexOf(app)
        if (index < 0) return
        val other = visible.getOrNull(index + step) ?: return
        val order = (saved + visible).distinct().toMutableList()
        java.util.Collections.swap(order, order.indexOf(app), order.indexOf(other))
        saved = order
        prefs.edit().putString(key, order.joinToString(",")).apply()
    }

    fun reset() {
        saved = emptyList()
        prefs.edit().remove(key).apply()
    }
}

@Composable
internal fun rememberAssistantOrder(s: ReaderState): HomeAssistantOrder {
    val prefs = LocalContext.current.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    val owner = homeSourceKey(s)
    return remember(prefs, owner) { HomeAssistantOrder(prefs, "$owner.order") }
}

internal fun homeSections(rows: List<HomeThing>, group: HomeGroup, apps: List<String>): Map<String, List<HomeThing>> {
    val groups = rows.groupBy { it.group(group) }
    if (group != HomeGroup.Assistant) return groups
    return buildMap {
        for (id in apps) groups[id]?.let { put(id, it) }
        for ((id, topics) in groups) if (id !in this) put(id, topics)
    }
}

@Composable
internal fun HomeOrderButton(edit: () -> Unit) {
    val p = LocalTeleply.current
    Box(Modifier.size(48.dp).testTag("home-assistant-order").clickable(role = Role.Button, onClick = edit)
        .semantics { contentDescription = homeText("助手顺序", "Assistant order") }, contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(22.dp)) {
            val u = size.width / 24
            fun line(a: Offset, b: Offset) = drawLine(p.text, a * u, b * u, 1.8f * u, StrokeCap.Round)
            for ((x, y) in listOf(7f to 3f, 17f to 21f)) {
                val tip = Offset(x, y)
                val dy = if (y < 12) 4 else -4
                line(tip, Offset(x, 24 - y))
                line(tip, Offset(x - 4, y + dy))
                line(tip, Offset(x + 4, y + dy))
            }
        }
    }
}

@Composable
internal fun HomeOrderEditor(options: List<String>, order: HomeAssistantOrder, done: () -> Unit) {
    val p = LocalTeleply.current
    val catalog = LocalAgentCatalog.current
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(homeText("助手顺序", "Assistant order"), Modifier.weight(1f).semantics { heading() }, color = p.text)
            HomeButton(TeleplyIcons.Refresh, homeText("恢复默认顺序", "Reset order"),
                Modifier.testTag("home-order-reset"), order.custom, order::reset)
            HomeButton(TeleplyIcons.Check, homeText("完成", "Done"), Modifier.testTag("home-order-done"), click = done)
        }
        options.forEachIndexed { index, app ->
            key(app) {
                val name = sourceName(app, catalog)
                Row(Modifier.fillMaxWidth().testTag("home-order-$app"), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.clearAndSetSemantics {}) { HomeLogo(app, 20.dp) }
                    Text(name, Modifier.weight(1f).padding(horizontal = 10.dp), fontSize = 16.sp, color = p.text,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    HomeButton(TeleplyIcons.Send, homeText("上移 $name", "Move $name up"),
                        Modifier.testTag("home-up-$app"), index > 0) { order.move(options, app, -1) }
                    HomeButton(TeleplyIcons.Down, homeText("下移 $name", "Move $name down"),
                        Modifier.testTag("home-down-$app"), index < options.lastIndex) { order.move(options, app, 1) }
                }
            }
        }
    }
}
