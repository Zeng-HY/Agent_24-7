package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

// Monochrome contour of the Antigravity app mark, without its launcher background.
internal val gravityMark by lazy {
    ImageVector.Builder("Antigravity", 24.dp, 24.dp, 360f, 360f).apply {
        addPath(pathData = addPathNodes(
            "M180 38 C100 38 104 220 35 295 C10 321 40 331 61 314 " +
            "C124 269 114 190 180 190 C246 190 236 269 299 314 " +
            "C320 331 350 321 325 295 C256 220 260 38 180 38 Z"
        ), fill = SolidColor(Color.Black))
    }.build()
}

internal fun homeLogoVector(app: String, catalog: AgentCatalogSnapshot): ImageVector {
    val agent = catalog.info(app)
    return if (agent.icon.key == "antigravity" || app == "antigravity") gravityMark
        else sourceMarkVector(agent).takeUnless { it === TeleplyBrand.Generic }
            ?: sourceMarkVector(AgentCatalogSnapshot.Builtin.info(app))
}

@Composable
internal fun HomeLogo(app: String, size: Dp = 18.dp) {
    val catalog = LocalAgentCatalog.current
    val p = LocalTeleply.current
    val vector = homeLogoVector(app, catalog)
    val tint = when (vector) {
        TeleplyBrand.Codex -> p.text
        gravityMark -> if (p.dark) Color(0xFF8AB4FF) else Color(0xFF3577DC)
        else -> catalog.color(app, p.dark)
    }
    Icon(vector, sourceName(app, catalog), Modifier.size(size), tint)
}

@Composable
internal fun rememberDismissInput(): () -> Unit {
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    return remember(focus, keyboard) { { focus.clearFocus(); keyboard?.hide(); Unit } }
}

/** The pencil of an older computer's pages; the new ones have theirs at the foot of the list on the left. */
@Composable
internal fun NewConversationButton(s: ReaderState, vm: ReaderViewModel, modifier: Modifier = Modifier,
                                   label: String = homeText("新建对话", "New conversation")) {
    val dismiss = rememberDismissInput()
    val ready = s.device != null && !s.expired && s.pendingNew == null && s.newableApps()?.isEmpty() != true
    HomeButton(TeleplyIcons.New, label, modifier.testTag("home-new"), ready) {
        val now = vm.state.value
        if (now.visit == s.visit && now.screen == s.screen && now.chat?.id == s.chat?.id &&
            now.pendingNew == null && !now.expired && now.newableApps()?.isEmpty() != true) {
            dismiss()
            // startNew owns the source fallback and binds @new. The old ChatKey keeps its own draft.
            vm.startNew(now.app)
        }
    }
}

/** Only roots explicitly identified by this computer. Never infer roots from old merged rows. */
internal fun recentThreads(s: ReaderState, desk: DeskState, rows: List<HomeThing>): List<HomeThing> {
    if (s.fixture || s.expired || !desk.on || desk.device != s.device?.id) return emptyList()
    return rows.filter { thing ->
        val item = thing.top.item
        val chat = thing.chat
        thing.thread && item.key !in s.hidden && item.parent.isBlank() && item.kind.isBlank() &&
            item.by != "program" && item.id.isNotBlank() && !item.id.startsWith("@") && !item.id.startsWith("new:") &&
            item.key == "${item.app}:${item.id}" && chat?.group != true && chat?.parent.isNullOrBlank() &&
            chat?.kind.isNullOrBlank() && chat?.status != "archived" && thing.top.rec?.state != "archived" &&
            thing.top.rec?.pick("permission")?.value != "plan" &&
            thing.top.rec?.cards.orEmpty().none { it.kind == "plan" } &&
            thing.at > 0 && thing.name.isNotBlank() && desk.book.rows[thing.row.id]?.items?.any { it.key == item.key } == true
    }.distinctBy { it.top.item.key }.sortedByDescending { it.at }.take(6)
}

@Composable
internal fun RecentThreads(s: ReaderState, d: DeskList, rows: List<HomeThing>, vm: ReaderViewModel, modifier: Modifier) {
    val p = LocalTeleply.current
    val recent = remember(rows, s.visit, s.fixture, s.expired, s.hidden, d.state.device, d.state.on) {
        recentThreads(s, d.state, rows)
    }
    if (recent.isEmpty()) return
    key(s.visit) {
        LazyRow(modifier.testTag("home-recent"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(recent, key = { it.top.item.key }) { thing ->
                val item = thing.top.item
                Box(Modifier.heightIn(min = 48.dp).clip(CircleShape)
                    .clickable(enabled = !s.listLocked, role = Role.Button) {
                        val now = vm.state.value
                        val desk = vm.desk.state.value
                        if (now.visit == s.visit && !now.listLocked && recentThreads(now, desk, listOf(thing)).isNotEmpty()) {
                            vm.open(item.chat(desk.record(item.key), d.old[item.key]))
                        }
                    }, contentAlignment = Alignment.Center) {
                    Row(Modifier.background(if (thing.status != HomeStatus.Quiet) HomeGold.copy(alpha = .18f) else p.control, CircleShape)
                        .padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                        HomeLogo(item.app, 16.dp)
                        Text(thing.name, Modifier.widthIn(max = 110.dp), maxLines = 1, overflow = TextOverflow.Ellipsis,
                            fontSize = 14.sp, color = p.text)
                    }
                }
            }
        }
    }
}
