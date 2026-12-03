package com.pocketagentdesk.teleply

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * 设置 → 通知: native Teleply push switch, background keep-alive guide, system notification settings,
 * and Codex 定时任务 choices.
 */
@Composable
fun PushSettings(s: ReaderState, vm: ReaderViewModel, graph: NativeApplication?) {
    if (s.fixture) FixturePushSettings(s, vm) else if (graph != null) RealPushSettings(s, vm, graph)
}

@Composable
private fun FixturePushSettings(s: ReaderState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    var on by remember { mutableStateOf(false) }
    var background by remember { mutableStateOf(false) }
    CardSection {
        SwitchRow("推送通知", on, detail = if (on) "本地示例 · 不连接中转" else null) { on = it }
        CardDivider()
        CardRow("后台运行设置", { background = true }, chevron = true)
        CardDivider()
        CardRow("系统通知设置", { openNotificationSettings(context) }, chevron = true)
    }
    if (on) Text("本地示例不连接真实服务。", style = MaterialTheme.typography.note, color = p.muted)
    CodexAutomationSettings(s, vm)
    if (background) PushBackgroundSheet { background = false }
}

@Composable
private fun RealPushSettings(s: ReaderState, vm: ReaderViewModel, graph: NativeApplication) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val enabled by graph.push.channel.enabled.collectAsStateWithLifecycle()
    val status by PushRuntime.status.collectAsStateWithLifecycle()
    var busy by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var background by remember { mutableStateOf(false) }
    val detail = when {
        !enabled -> null
        status.enabled -> pushStatusText(status)
        else -> "正在连接…"
    }
    var testSent by remember { mutableStateOf(false) }
    val enablePush = rememberEnablePush(s.origin, graph, { busy = it }, { failure = it })
    CardSection {
        SwitchRow("推送通知", enabled, enabled = !busy, detail = detail) { want ->
            if (busy) return@SwitchRow
            if (!want) {
                busy = true
                scope.launch { try { graph.push.disable() } catch (e: Exception) { failure = pushFailureText(e) } finally { busy = false } }
                return@SwitchRow
            }
            enablePush()
        }
        CardDivider()
        CardRow("后台运行设置", { background = true }, chevron = true)
        CardDivider()
        CardRow("系统通知设置", { openNotificationSettings(context) }, chevron = true)
    }
    if (failure != null || pushSummary(enabled, status) == "异常") {
        Text(failure ?: "通知登记或连接失败，请重新登记。", color = p.error)
        CardRow("重新登记", { testSent = false; enablePush() }, enabled = !busy)
    }
    if (enabled) CardRow("发一条测试通知", {
        busy = true
        testSent = false
        failure = null
        scope.launch {
            try { graph.push.channel.test(); testSent = true }
            catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (e: Exception) { failure = pushFailureText(e) }
            finally { busy = false }
        }
    }, enabled = !busy)
    if (testSent) Text("测试通知已发出")
    Text("「后台连接」通知可长按关闭，不影响接收提醒。", style = MaterialTheme.typography.note, color = p.muted)

    CodexAutomationSettings(s, vm)
    if (background) PushBackgroundSheet { background = false }
}

private fun openNotificationSettings(context: Context) {
    runCatching {
        context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
    }.onFailure { openAppDetails(context) }
}

@Composable
private fun rememberEnablePush(origin: String, graph: NativeApplication, setBusy: (Boolean) -> Unit, failed: (String?) -> Unit): () -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var background by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    fun start() {
        val wasEnabled = graph.push.channel.enabled.value
        setBusy(true)
        failed(null)
        scope.launch {
            try {
                graph.push.enable(origin)
                background = context.getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(context.packageName) == false
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                failed(pushFailureText(e))
                if (!wasEnabled) runCatching { graph.push.channel.disable() }
                else PushRuntime.set(PushStatus(true, PushPhase.Error, reason = pushFailureText(e)))
            } finally { setBusy(false) }
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) start() else failed("通知权限未开启，可以稍后在设置里打开。")
    }
    val notificationSettings = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (PushChannels.allowed(context)) start() else failed("通知权限未开启，可以稍后在设置里打开。")
    }
    if (background) androidx.compose.material3.AlertDialog(
        onDismissRequest = { background = false },
        text = { Text("电池优化可能让锁屏提醒晚到，可以允许遥应在后台运行。") },
        confirmButton = { androidx.compose.material3.TextButton({ background = false; requestIgnoreBattery(context) }) { Text("去设置") } },
        dismissButton = { androidx.compose.material3.TextButton({ background = false }) { Text("以后再说") } },
    )
    return {
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        else if (!PushChannels.allowed(context)) notificationSettings.launch(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        )
        else start()
    }
}

@Composable
fun NoticeIntro(s: ReaderState, graph: NativeApplication) {
    val context = LocalContext.current
    val prefs = guidePrefs(context)
    var show by androidx.compose.runtime.saveable.rememberSaveable {
        mutableStateOf(needsNotice(prefs.getBoolean("notice", false), PushChannels.allowed(context), s.fixture))
    }
    var failure by remember { mutableStateOf<String?>(null) }
    val enable = rememberEnablePush(s.origin, graph, {}, { failure = it })
    if (show) {
        LaunchedEffect(Unit) { prefs.edit().putBoolean("notice", true).apply() }
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { show = false },
            title = { Text("要在锁屏上看到助手的提醒吗？") },
            text = { Text("助手等你批准、做完的时候，用通知叫你。") },
            confirmButton = { androidx.compose.material3.TextButton({ show = false; enable() }) { Text("打开通知") } },
            dismissButton = { androidx.compose.material3.TextButton({ show = false }) { Text("以后再说") } },
        )
    }
    failure?.let {
        androidx.compose.material3.AlertDialog(onDismissRequest = { failure = null }, text = { Text(it) },
            confirmButton = { androidx.compose.material3.TextButton({ failure = null }) { Text("知道了") } })
    }
}

/** 「Codex 定时任务」 (design-2 §3.5): the computer's own setting, shown only when this version of it has `automations`. */
@Composable
private fun CodexAutomationSettings(s: ReaderState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    val scope = rememberCoroutineScope()
    val device = s.device ?: return
    var state by remember(device.id) { mutableStateOf<JSONObject?>(null) }
    var mode by remember(device.id) { mutableStateOf("") }
    var failure by remember(device.id) { mutableStateOf<String?>(null) }
    LaunchedEffect(device.id) {
        state = runCatching { vm.deviceCall("notify") }.getOrElse { failure = it.message; null }
        mode = pushAutomationMode(state).orEmpty()
    }
    // The computer's first version sends a plain string; an object with mode is accepted too. No key at all: older
    // computer, the group is not shown.
    val current = pushAutomationMode(state) ?: return
    SectionLabel("Codex 定时任务")
    SegmentedChoice(PushAutomationChoices, mode.ifBlank { current }, { chosen ->
        mode = chosen
        failure = null
        scope.launch {
            try { vm.deviceCall("notify/automations", body = JSONObject().put("mode", chosen)) } catch (e: Exception) { failure = e.message ?: "电脑没有回应" }
        }
    })
    Text(pushAutomationExplanation(), style = MaterialTheme.typography.note, color = p.muted)
    failure?.let { Text(it, style = MaterialTheme.typography.note, color = p.error) }
}

/** 后台运行设置 (design-2 §3.5): one sentence for this phone's maker, and the app's system page every phone has. */
@Composable
private fun PushBackgroundSheet(onDismiss: () -> Unit) {
    val p = LocalTeleply.current
    val context = LocalContext.current
    TeleplySheet("后台运行设置", onDismiss) {
        Text(backgroundHint(Build.MANUFACTURER.orEmpty()), style = MaterialTheme.typography.bodyLarge, color = p.text)
        Text("系统省电会限制后台：按上面设好，遥应才能在屏幕关掉时也收到通知。", style = MaterialTheme.typography.note, color = p.muted)
        PillButton("打开遥应的系统设置", { openAppDetails(context) }, style = PillStyle.Primary, modifier = Modifier.fillMaxWidth())
    }
}

/** 忽略电池优化 (design-2 §3.5): asked once when the switch goes on, and only if it is not already allowed. */
fun requestIgnoreBattery(context: Context) {
    val power = context.getSystemService(PowerManager::class.java)
    if (power?.isIgnoringBatteryOptimizations(context.packageName) == true) return
    runCatching {
        context.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${context.packageName}")))
    }.onFailure { openAppDetails(context) }
}

fun openAppDetails(context: Context) {
    runCatching {
        context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
    }
}
