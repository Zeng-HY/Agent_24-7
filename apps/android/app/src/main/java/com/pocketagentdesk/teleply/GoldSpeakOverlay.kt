package com.pocketagentdesk.teleply

import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.widget.PopupWindow
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.findViewTreeLifecycleOwner
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.findViewTreeSavedStateRegistryOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner

/** A modifier cannot add a sibling layout to a lazy row. This non-focusable window keeps the
 * original pointer stream in the row, including ACTION_CANCEL, and blocks new taps behind it. */
@Composable
internal fun GoldSpeakOverlay(session: GoldSpeakSession, bounds: Rect) {
    val host = LocalView.current
    val parent = rememberCompositionContext()
    DisposableEffect(session, host) {
        val content = ComposeView(host.context).apply {
            setParentCompositionContext(parent)
            setViewTreeLifecycleOwner(host.findViewTreeLifecycleOwner())
            setViewTreeSavedStateRegistryOwner(host.findViewTreeSavedStateRegistryOwner())
            setContent { GoldSpeakCard(session, bounds, host) }
        }
        val popup = PopupWindow(content, MATCH_PARENT, MATCH_PARENT, false)
        // Over the whole screen, the clock included.
        popup.isClippingEnabled = false
        popup.showAtLocation(host, Gravity.NO_GRAVITY, 0, 0)
        onDispose { popup.dismiss(); content.disposeComposition() }
    }
}

/** [bounds]: the held row in the window of [host], which need not begin where this one does. */
@Composable
private fun GoldSpeakCard(session: GoldSpeakSession, bounds: Rect, host: View) {
    val voice = session.voice
    val view = LocalView.current
    var shift by remember { mutableStateOf(Offset.Zero) }
    fun View.onScreen() = IntArray(2).also(::getLocationOnScreen).let { Offset(it[0].toFloat(), it[1].toFloat()) }
    BoxWithConstraints(Modifier.fillMaxSize().onGloballyPositioned { shift = host.rootView.onScreen() - view.onScreen() }.drawWithCache {
        val shade = Path().apply {
            fillType = PathFillType.EvenOdd
            addRect(Rect(0f, 0f, size.width, size.height))
            if (!session.released) addRoundRect(RoundRect(bounds.translate(shift), CornerRadius(RowCorner.toPx())))
        }
        onDrawBehind { drawPath(shade, Color.Black.copy(alpha = .34f)) }
    }) {
        val above = bounds.center.y > constraints.maxHeight / 2
        Column(Modifier.align(if (above) Alignment.TopCenter else Alignment.BottomCenter)
            .safeDrawingPadding().padding(horizontal = 14.dp, vertical = 24.dp)
            .widthIn(max = 520.dp).fillMaxWidth()
            .background(Color(0xFF0B0B0D), RoundedCornerShape(28.dp))
            .verticalScroll(rememberScrollState()).padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(session.target.label, color = Color(0xFFE7BF43), fontSize = 15.sp,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            CompositionLocalProvider(LocalTeleply provides TeleplyDarkPalette) {
                when {
                    session.failed -> {
                        Text(voice.pill?.text ?: "没听清", color = Color.White)
                        if (session.fallback.isNotBlank()) Text(session.fallback, color = Color.White)
                        Row {
                            TextButton(session::cancel) { Text("取消", color = Color.White) }
                            voice.pill?.action?.let { label ->
                                TextButton(session::retry) { Text(label, color = Color.White) }
                            }
                            TextButton({ session.review(session.fallback) }) {
                                Text(if (session.fallback.isBlank()) "打字" else "保留听到的", color = Color(0xFFE7BF43))
                            }
                        }
                    }
                    session.released -> {
                        Text(voice.pill?.text ?: "正在出字…", color = Color.White)
                        TextButton(session::cancel) { Text("取消", color = Color.White) }
                    }
                    voice.active -> {
                        VoiceLive(voice)
                        VoiceBar(voice, Modifier.fillMaxWidth())
                    }
                    else -> Text(when {
                        voice.cancelArmed -> "松开取消"
                        session.preparing -> "正在连接语音…"
                        session.offers != null && session.unavailable -> if (session.offers)
                            homeText("这台电脑没有语音，松手看菜单", "Voice unavailable on this computer. Release for menu")
                            else homeText("这台电脑没有语音", "Voice unavailable on this computer")
                        session.offers == true -> homeText("松手看菜单", "Release for menu")
                        session.offers == false -> homeText("正在连接语音…", "Connecting to voice…")
                        session.unavailable -> "语音还没准备好，松手打字"
                        else -> voice.pill?.text ?: "松手打字"
                    }, color = Color.White)
                }
            }
        }
    }
}
