package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

@Composable
internal fun InlineUsage(s: ReaderState, vm: ReaderViewModel) {
    val apps = s.meterApps()
    val current by vm.directoryQuota.snapshot.collectAsState()
    val owner = s.meterOwner()
    val meters = current.takeIf { it.owner == owner }
    val p = LocalTeleply.current
    val account = s.account
    LaunchedEffect(owner) {
        while (true) {
            vm.refreshDevicePresence()
            delay(5000)
        }
    }
    LaunchedEffect(owner, apps, s.device?.connectable) {
        while (true) {
            vm.directoryQuota.refresh(vm.state.value)
            delay(30000)
        }
    }
    if (apps.isEmpty() && (account?.voiceCap ?: 0) <= 0) return
    Column(Modifier.fillMaxWidth().testTag("directory-usage").padding(horizontal = 20.dp, vertical = 5.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(homeText("剩余","Remaining"), color = p.muted, fontSize = 11.sp, lineHeight = 13.sp)
        val room = (androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp * .24f).coerceIn(44f, 190f).dp
        if (apps.isNotEmpty()) Column(Modifier.fillMaxWidth().heightIn(max = room).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (app in apps) {
                val value = meters?.values?.get(app)
                val windows = value?.windows.orEmpty()
                val name = s.catalog.name(app)
                val at = value?.asOf ?: 0
                val seconds = if (at > 100_000_000_000L) at / 1000 else at
                val failed = meters?.failed?.contains(app) == true ||
                    (seconds > 0 && System.currentTimeMillis() / 1000 - seconds > 300)
                Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {
                    contentDescription = name
                    if (failed) stateDescription = if (value != null) homeText("上次读取","Last reading") else homeText("暂时不可用","Unavailable")
                }, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    SourceMark(s.catalog.info(app), Modifier.padding(top = 2.dp), size = 17.dp)
                    if (windows.isEmpty()) {
                        Text(value?.text?.ifBlank { name } ?: name, Modifier.weight(1f), color = p.muted,
                            fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text("—", color = p.muted, fontSize = 12.sp)
                    } else {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                            for (pair in windows.chunked(2)) {
                                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    for (w in pair) Meter(w.name.ifBlank { name }, (100 - w.usedPercent).coerceIn(0, 100), Modifier.weight(1f))
                                }
                            }
                        }
                    }
                    if (failed && value != null) androidx.compose.material3.Icon(TeleplyIcons.Clock, null, Modifier.size(14.dp), tint = p.muted)
                }
            }
        }
        if (account != null && account.voiceCap > 0) {
            val left = (account.voiceCap - account.voiceUsed).coerceAtLeast(0)
            val minutes = if (left in 1..59) "<1" else (left / 60).toString()
            Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) { }, horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                androidx.compose.material3.Icon(TeleplyIcons.Mic, homeText("语音", "Voice"), Modifier.size(17.dp), tint = p.text)
                Meter("$minutes / ${(account.voiceCap / 60).coerceAtLeast(1)} " + homeText("分钟", "min"),
                    (left.toDouble() / account.voiceCap * 100).roundToInt(), Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun Meter(name: String, remaining: Int, modifier: Modifier) {
    val p = LocalTeleply.current
    val style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp, lineHeight = 15.sp, fontFeatureSettings = "tnum")
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(name, Modifier.weight(1f), style = style, maxLines = 1, overflow = TextOverflow.Ellipsis, color = p.muted)
            Text("$remaining%", style = style, color = p.text, maxLines = 1)
        }
        Box(Modifier.fillMaxWidth().height(4.dp).background(p.text.copy(alpha = .09f), CircleShape)) {
            Box(Modifier.fillMaxWidth(remaining / 100f).fillMaxHeight().background(Brush.horizontalGradient(
                listOf(Color(0xFFC28B24), Color(0xFFE7BF43), Color(0xFFE5AE31))), CircleShape))
        }
    }
}
