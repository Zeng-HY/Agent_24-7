package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.pocketagentdesk.teleply.glass.blur
import com.pocketagentdesk.teleply.glass.drawPlainBackdrop

private val ComposeShape = RoundedCornerShape(40.dp)

@Composable
internal fun Modifier.newSheetSurface(): Modifier {
    val p = LocalTeleply.current
    val backdrop = LocalGlassBackdrop.current
    val fill = if (p.dark) Color(0xFF22211F) else Color(0xFFFAFAF9)
    val surface = softShadow(ComposeShape, p, TeleplyShadow.Menu).clip(ComposeShape)
    // One native blur on supported devices. Skip refraction, animated highlights and nested blurs.
    if (backdrop == null || LocalGlassMode.current == GlassMode.Solid || !TeleplyMotion.enabled()) {
        return surface.background(fill)
    }
    val tint: DrawScope.() -> Unit = remember(fill) { { drawRect(fill.copy(alpha = .91f)) } }
    return surface.drawPlainBackdrop(backdrop, { ComposeShape }, { blur(12.dp.toPx()) }, tint)
}

@Composable
internal fun Modifier.newActionSurface(): Modifier {
    val p = LocalTeleply.current
    return softShadow(CircleShape, p, TeleplyShadow.Segment)
        .background(if (p.dark) Color.White.copy(alpha = .08f) else Color.White.copy(alpha = .88f), CircleShape)
}

@Composable
internal fun NewSheetHandle(modifier: Modifier, enabled: Boolean, close: () -> Unit) {
    val title = newLabel("关闭新建对话", "Close new conversation")
    Box(modifier.height(48.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(72.dp, 48.dp).clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = close)
            .semantics { contentDescription = title }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(36.dp, 5.dp).background(LocalTeleply.current.muted.copy(alpha = .45f), CircleShape))
        }
    }
}
