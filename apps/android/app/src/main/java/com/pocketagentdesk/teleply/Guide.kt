package com.pocketagentdesk.teleply

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

const val DesktopSite = "pocketagentdesk.com"
val LocalGuidance = compositionLocalOf { false }
fun guidePrefs(context: Context) = context.getSharedPreferences("onboarding", Context.MODE_PRIVATE)
fun needsIntro(seen: Boolean, signedIn: Boolean) = !seen && !signedIn
fun needsNotice(seen: Boolean, granted: Boolean, fixture: Boolean) = !seen && !granted && !fixture
fun firstComputer(devices: List<Computer>, selected: Boolean) =
    devices.singleOrNull()?.takeIf { !selected && it.connectable }
fun computerAppeared(devices: List<Computer>) = devices.isNotEmpty()

@Composable
fun selectionPreference(s: ReaderState): String = remember(s.origin, s.account?.email, s.scope) {
    val identity = s.origin + "/" + s.account?.email.orEmpty().ifBlank { s.scope }
    "selected." + java.security.MessageDigest.getInstance("SHA-256").digest(identity.toByteArray()).joinToString("") { "%02x".format(it) }
}

@Composable
fun GuideIntro(close: () -> Unit, create: () -> Unit, login: () -> Unit, demo: () -> Unit) {
    var page by rememberSaveable { mutableIntStateOf(0) }
    BackHandler { if (page > 0) page-- else close() }
    val titles = listOf("电脑上的 AI 编程助手，装进口袋", "要和电脑一起用", "只连你自己的电脑")
    val captions = listOf("助手要你批准、做完的时候，锁屏上就能看到，点一下就回。", "登录后，到「我的电脑」绑定电脑。", "对话在你的手机和你的电脑之间转发，服务器不保存对话内容。")
    Column(Modifier.fillMaxSize().background(accountColors().page).windowInsetsPadding(WindowInsets.safeDrawing).verticalScroll(rememberScrollState()).padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        TextButton(close, Modifier.align(Alignment.End)) { Text("跳过") }
        Box(Modifier.fillMaxWidth().height(172.dp), contentAlignment = Alignment.Center) {
            when (page) {
                0 -> ApprovalIllustration()
                1 -> {
                    val ink = accountColors().ink
                    Canvas(Modifier.size(176.dp, 110.dp)) {
                        val w = size.width
                        val h = size.height
                        drawRect(ink, Offset(w*.02f,h*.12f), Size(w*.7f,h*.63f), style = Stroke(3.dp.toPx()))
                        drawLine(ink, Offset(w*.36f,h*.75f), Offset(w*.36f,h*.9f),3.dp.toPx())
                        drawLine(ink, Offset(w*.19f,h*.9f), Offset(w*.53f,h*.9f),3.dp.toPx())
                        drawRect(ink, Offset(w*.78f,h*.38f), Size(w*.2f,h*.52f), style = Stroke(3.dp.toPx()))
                    }
                }
                else -> TeleplyLogo(width = 64.dp)
            }
        }
        Text(titles[page], style = MaterialTheme.typography.headlineMedium)
        Text(captions[page], style = MaterialTheme.typography.bodyLarge)
        if (page < 2) AccountButton("下一页", { page++ })
        else {
            AccountButton("创建账号", create)
            TextButton(login) { Text("我有账号，登录") }
            TextButton(demo) { Text("先看看示例") }
        }
    }
}

@Composable
private fun ApprovalIllustration() {
    val still = rememberReducedMotion()
    var step by remember { mutableIntStateOf(if (still) 3 else 0) }
    LaunchedEffect(still) {
        if (!still) while (true) {
            step = 0
            delay(350)
            step = 1
            delay(1050)
            step = 2
            delay(180)
            step = 3
            delay(1700)
        }
    }
    val shift by animateDpAsState(if (step == 0) 80.dp else 0.dp, tween(350), label = "通知滑入")
    Surface(Modifier.offset(x = shift), shape = RoundedCornerShape(20.dp), tonalElevation = 5.dp) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("遥应 · 助手等你批准")
            Surface(Modifier.align(Alignment.End), shape = RoundedCornerShape(14.dp),
                color = if (step == 2) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary) {
                Text(if (step == 3) "已批准" else "批准", Modifier.padding(horizontal = 14.dp, vertical = 6.dp))
            }
        }
    }
}

@Composable
fun BindingSteps(busy: Boolean, onRefresh: () -> Unit) {
    val context = LocalContext.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("1. 在电脑上安装并打开遥应")
        Text(DesktopSite, style = MaterialTheme.typography.headlineSmall)
        Row {
            TextButton({ context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("遥应", "https://$DesktopSite")) }) { Text("复制") }
            TextButton({
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "https://$DesktopSite")
                context.startActivity(Intent.createChooser(send, null))
            }) { Text("分享") }
        }
        Text("2. 用同一个账号登录")
        Text("3. 点「绑定这台电脑」")
        PillButton("刷新", onRefresh, enabled = !busy)
    }
}

@Composable
fun GuideTip(key: String, message: String, modifier: Modifier = Modifier) {
    if (!LocalGuidance.current) return
    val prefs = guidePrefs(LocalContext.current)
    val show = remember(key) { !prefs.getBoolean("tip.$key", false) }
    if (show) {
        var visible by remember { mutableStateOf(true) }
        LaunchedEffect(key) {
            prefs.edit().putBoolean("tip.$key", true).apply()
            delay(8000)
            visible = false
        }
        if (visible) Text(message, modifier, style = MaterialTheme.typography.bodySmall)
    }
}
