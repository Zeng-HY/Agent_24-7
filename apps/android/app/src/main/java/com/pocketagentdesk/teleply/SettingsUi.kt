package com.pocketagentdesk.teleply

import android.content.Context
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun DisplaySettingsContent(vm: ReaderViewModel, s: ReaderState) {
    val p = LocalTeleply.current
    LaunchedEffect(s.device?.id) { vm.loadDelegationSettings() }
    CardSection {
        SwitchRow("将跨助手子对话折叠到主对话下", s.groupDelegated, !s.busy, onChange = vm::setGroupDelegated)
        CardDivider()
        SwitchRow(
            "自动识别外部工具发起的子对话",
            s.delegationInfer == true,
            s.device != null && !s.delegationInferBusy && s.delegationInfer != null,
            onChange = vm::setDelegationInfer,
        )
    }
    Text("把同一次任务里其他助手或外部脚本发起的对话归到主对话下，可随时移回顶层。", style = MaterialTheme.typography.note, color = p.muted)
}

/** A settings row with a switch; the whole row toggles it. */
@Composable
fun SwitchRow(title: String, checked: Boolean, enabled: Boolean = true, detail: String? = null, onChange: (Boolean) -> Unit) {
    val p = LocalTeleply.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp)
            .toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = p.text.copy(alpha = if (enabled) 1f else 0.45f))
            if (!detail.isNullOrBlank()) Text(detail, style = MaterialTheme.typography.bodySmall, color = p.muted)
        }
        Switch(checked, null, enabled = enabled, colors = SwitchDefaults.colors(checkedTrackColor = HomeGold, checkedThumbColor = Color.Black))
    }
}

private const val UiPrefs = "teleply_ui"
private const val TidyKey = "voice_tidy"
private const val DevUnlockedKey = "developer_unlocked"

/** 录音后自动整理 (web voice-ui.js): on unless turned off here. */
fun voiceTidy(context: Context) = context.getSharedPreferences(UiPrefs, Context.MODE_PRIVATE).getBoolean(TidyKey, true)

fun developerUnlocked(context: Context) = context.getSharedPreferences(UiPrefs, Context.MODE_PRIVATE).getBoolean(DevUnlockedKey, false)

fun setDeveloperUnlocked(context: Context, unlocked: Boolean) {
    context.getSharedPreferences(UiPrefs, Context.MODE_PRIVATE).edit().putBoolean(DevUnlockedKey, unlocked).apply()
}

/**
 * 语音输入 subpage: 录音后自动整理 and 语音词典, both of the computer's voice service.
 */
@Composable
fun VoiceSettings(vm: ReaderViewModel, s: ReaderState) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    var tidy by remember { mutableStateOf(voiceTidy(context)) }
    var terms by remember(s.scope, s.device?.id) { mutableStateOf(false) }
    var available by remember(s.device?.id) { mutableStateOf<Boolean?>(null) }
    LaunchedEffect(s.device?.id) { available = if (s.device == null) null else runCatching { vm.voiceAvailable() }.getOrDefault(true) }
    CardSection {
        SwitchRow("录音后自动整理", tidy, enabled = available != false, detail = "口语自动整理为书面语，可撤销") {
            tidy = it
            context.getSharedPreferences(UiPrefs, Context.MODE_PRIVATE).edit().putBoolean(TidyKey, it).apply()
        }
        CardDivider()
        CardRow("语音词典", { terms = true }, chevron = true, enabled = s.device != null && available != false)
    }
    val line = when {
        s.device == null -> "选好电脑后可用。录音交由电脑识别，不保存在手机上。"
        available == false -> "当前电脑未开启语音服务，将使用手机系统识别。"
        else -> "录音交由电脑识别，不保存在手机上，结果仅填入输入框。"
    }
    Text(line, style = MaterialTheme.typography.note, color = p.muted)
    if (terms) VoiceTermsSheet(s.device?.connectable == true, { route, body -> vm.deviceCall(route, body = body) }) { terms = false }
}

/**
 * 诊断测速 (web): 显示操作耗时 times what carries a message or a file and shows each one for a moment; 测一下连接
 * times three status requests to the computer; the last ten records, until 清空记录.
 */
@Composable
fun DiagnosticsSettings(vm: ReaderViewModel, s: ReaderState) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val enabled by Diagnostics.enabled.collectAsStateWithLifecycle()
    val records by Diagnostics.records.collectAsStateWithLifecycle()
    var probing by remember { mutableStateOf(false) }
    CardSection {
        SwitchRow("显示操作耗时", enabled) { Diagnostics.set(context, it) }
        CardDivider()
        CardRow("测一下连接", {
            if (!probing) {
                probing = true
                scope.launch {
                    try {
                        for (i in 1..3) {
                            if (!Diagnostics.enabled.value) break
                            val timer = Diagnostics.start("连接请求 $i/3")
                            val result = try { vm.deviceCall("status"); "成功" } catch (e: ServiceFailure) { "HTTP ${e.status}" } catch (e: java.io.InterruptedIOException) { "超过10秒" } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { "网络失败" }
                            Diagnostics.finish(timer, 0, result, notify = false)
                        }
                    } finally { probing = false }
                }
            }
        }, enabled = enabled && !probing && s.device != null)
        CardDivider()
        CardRow("清空记录", { Diagnostics.clear() }, enabled = records.isNotEmpty())
    }
    val text = if (records.isNotEmpty()) records.joinToString("\n\n") { it.time + " " + speedText(it) } else if (enabled) "暂无记录" else ""
    if (text.isNotBlank()) Text(text, style = MaterialTheme.typography.note, color = p.muted, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
}

/** Each timed operation shown for a moment where the user is (web: a toast), while 显示操作耗时 is on. */
@Composable
fun DiagnosticToast(modifier: Modifier = Modifier) {
    val records by Diagnostics.records.collectAsStateWithLifecycle()
    var shown by remember { mutableLongStateOf(Diagnostics.records.value.firstOrNull()?.serial ?: 0L) }
    var current by remember { mutableStateOf<SpeedRecord?>(null) }
    val latest = records.firstOrNull()
    LaunchedEffect(latest?.serial) {
        if (latest != null && latest.serial > shown && latest.notify) { shown = latest.serial; current = latest; delay(2800); if (current?.serial == latest.serial) current = null }
    }
    AnimatedVisibility(current != null, modifier, enter = fadeIn(), exit = fadeOut()) {
        val r = current ?: return@AnimatedVisibility
        val ok = r.result in listOf("成功", "请求完成")
        Box(Modifier.padding(horizontal = 24.dp).clip(RoundedCornerShape(14.dp)).background(if (ok) Color(0xE6111111) else Color(0xE6B91C1C)).padding(horizontal = 16.dp, vertical = 10.dp).semantics { liveRegion = LiveRegionMode.Polite }) {
            Text(speedText(r), style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.sp), color = Color.White)
        }
    }
}
