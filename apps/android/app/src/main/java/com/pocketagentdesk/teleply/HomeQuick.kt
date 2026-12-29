package com.pocketagentdesk.teleply

import android.content.Context
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

/** A phone preference, relative to Android's scaling. Never write the system font setting. */
private val LocalHomeSize = compositionLocalOf { mutableIntStateOf(1) }

@Composable
internal fun HomeTextSize(content: @Composable () -> Unit) {
    val prefs = LocalContext.current.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    val choice = remember { mutableIntStateOf(prefs.getInt("home.size", 1).coerceIn(0, 3)) }
    val system = LocalDensity.current
    val factor = listOf(.92f, 1f, 1.12f, 1.25f)[choice.intValue]
    val density = remember(system, factor) { if (factor == 1f) system else Density(system.density, system.fontScale * factor) }
    CompositionLocalProvider(LocalDensity provides density, LocalHomeSize provides choice, content = content)
}

@Composable
internal fun HomeChoice(names: List<String>, selected: Int, choose: (Int) -> Unit) {
    val p = LocalTeleply.current
    val large = LocalDensity.current.fontScale > 1.25f
    val option = @Composable { index: Int, modifier: Modifier ->
        val on = index == selected
        Box(modifier.heightIn(min = 48.dp).clip(CircleShape)
            .background(if (on) HomeGold.copy(alpha = if (p.dark) .30f else .24f) else p.control)
            .selectable(on, role = Role.RadioButton) { choose(index) }.padding(8.dp), contentAlignment = Alignment.Center) {
            Text(names[index], color = p.text, fontSize = 14.sp,
                fontWeight = if (on) androidx.compose.ui.text.font.FontWeight.SemiBold else null)
        }
    }
    if (large) Column(Modifier.selectableGroup()) {
        names.indices.forEach { option(it, Modifier.fillMaxWidth()) }
    } else Row(Modifier.fillMaxWidth().selectableGroup(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        names.indices.forEach { option(it, Modifier.weight(1f)) }
    }
}

@Composable
private fun QuickSteps(label: String, options: List<String>, index: Int, choose: (Int) -> Unit) {
    val p = LocalTeleply.current
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(options[index], Modifier.weight(1f), color = p.text)
        Slider(index.toFloat(), { value -> value.roundToInt().takeIf { it != index }?.let(choose) },
            Modifier.fillMaxWidth(.44f).semantics {
                contentDescription = label
                stateDescription = options[index]
            }, steps = options.size - 2, valueRange = 0f..options.lastIndex.toFloat(),
            colors = SliderDefaults.colors(thumbColor = p.text, activeTrackColor = p.line, inactiveTrackColor = p.line,
                activeTickColor = p.muted, inactiveTickColor = p.muted))
    }
}

@Composable
internal fun HomeSizeSteps() {
    val prefs = LocalContext.current.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
    val choice = LocalHomeSize.current
    QuickSteps(homeText("字号", "Text size"),
        listOf(homeText("小号", "Small"), homeText("标准", "Standard"), homeText("大号", "Large"), homeText("特大", "Extra large")),
        choice.intValue) {
        choice.intValue = it
        prefs.edit().putInt("home.size", it).apply()
    }
}

@Composable
internal fun HomeQuick(s: ReaderState, vm: ReaderViewModel, close: () -> Unit, home: HomeState? = null, settings: () -> Unit) {
    val graph = LocalContext.current.applicationContext as? NativeApplication
    var notifications by remember { mutableStateOf(false) }
    var editing by remember(home) { mutableStateOf(false) }
    if (editing && home != null) {
        TeleplySheet(homeText("快捷设置", "Quick settings"), { editing = false }) {
            HomeOrderEditor(home.sources, home.order) { editing = false }
        }
        return
    }
    TeleplySheet(homeText("快捷设置", "Quick settings"), close) {
        val themes = listOf("light", "system", "dark")
        QuickSteps(homeText("外观", "Appearance"),
            listOf(homeText("浅色", "Light"), homeText("跟随系统", "System"), homeText("深色", "Dark")),
            themes.indexOf(s.theme).takeIf { it >= 0 } ?: 1) { vm.appearance(themes[it], s.dynamic) }
        HomeSizeSteps()
        if (s.device != null) CardRow(homeText("通知", "Notifications"), { notifications = true }, chevron = true)
        s.account?.devices.orEmpty().forEach { device ->
            val current = device.id == s.device?.id
            CardRow(device.label, { close(); vm.select(device) }, enabled = !current && device.connectable && !s.busy,
                value = when {
                    !device.connectable -> vm.lastOnline(device)?.let {
                        homeText("离线", "Offline") + " · " + java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT).format(java.util.Date(it))
                    } ?: homeText("离线", "Offline")
                    current -> "✓"
                    else -> null
                })
        }
        if (home != null && home.sources.size >= 2) {
            CardRow(homeText("助手顺序", "Assistant order"), { editing = true }, chevron = true)
        }
        CardRow(homeText("全部设置", "All settings"), { close(); settings() }, value = BuildConfig.VERSION_NAME, chevron = true)
    }
    if (notifications) TeleplySheet(homeText("通知", "Notifications"), { notifications = false }) {
        PushSettings(s, vm, graph)
    }
}
