package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/** Pixel coordinates within the sheet. Lift moves the whole panel, words moves its contents inside the clip. */
internal class SheetGrowth(val left: Float, val top: Float, val right: Float, val radius: Float,
                           val lift: Float, val words: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density) =
        Outline.Rounded(RoundRect(Rect(left, top, right, size.height), CornerRadius(radius)))
}

internal fun sheetGrowth(own: Rect, box: Rect, part: Float, density: Float): SheetGrowth {
    val rest = 1f - part
    val top = (own.height - box.height) * rest
    return SheetGrowth((box.left - own.left) * rest, top, own.width - (own.right - box.right) * rest,
        (28f + 12f * part) * density, (box.bottom - own.bottom) * rest, top)
}

@Composable
internal fun Modifier.newSheetShadow() = softShadow(ComposeShape, LocalTeleply.current, TeleplyShadow.Menu)

private val ComposeShape = RoundedCornerShape(40.dp)

/** Not seen through: the page's rows showed as grey smears behind the words, and a blur has no place in the motion. */
@Composable
internal fun Modifier.newSheetSurface(): Modifier =
    clip(ComposeShape).background(if (LocalTeleply.current.dark) Color(0xFF22211F) else Color(0xFFFAFAF9))

@Composable
internal fun Modifier.newActionSurface(): Modifier {
    val p = LocalTeleply.current
    return softShadow(CircleShape, p, TeleplyShadow.Segment)
        .background(if (p.dark) Color.White.copy(alpha = .08f) else Color.White.copy(alpha = .88f), CircleShape)
}

@Composable
internal fun NewSheetHandle(modifier: Modifier, enabled: Boolean, close: () -> Unit) {
    val title = newLabel("关闭新建对话", "Close new conversation")
    Box(modifier.height(28.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(72.dp, 28.dp).clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = close)
            .semantics { contentDescription = title }, contentAlignment = Alignment.TopCenter) {
            Box(Modifier.padding(top = 9.dp).size(36.dp, 5.dp).background(LocalTeleply.current.muted.copy(alpha = .45f), CircleShape))
        }
    }
}
