package com.pocketagentdesk.teleply

import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal val HomeGold = Color(0xFFE7BF43)

@Composable
internal fun HomePin(tint: Color) {
    Canvas(Modifier.size(13.dp).rotate(35f).semantics { contentDescription = homeText("已置顶", "Pinned") }) {
        val w = size.width
        drawRect(tint, Offset(.24f * w, .06f * w), Size(.52f * w, .12f * w))
        drawRect(tint, Offset(.32f * w, .18f * w), Size(.36f * w, .34f * w))
        drawRect(tint, Offset(.14f * w, .5f * w), Size(.72f * w, .14f * w))
        drawLine(tint, Offset(.5f * w, .64f * w), Offset(.5f * w, w), .1f * w)
    }
}

@Composable
internal fun HomeDot(modifier: Modifier = Modifier) {
    Box(modifier.size(6.dp).background(LocalTeleply.current.text, CircleShape)
        .semantics { contentDescription = homeText("未读", "Unread") })
}

/** [homeSurface] for a round button over a text that moves: what passes below does not show through. */
@Composable
internal fun Modifier.homeGlass(): Modifier {
    val p = LocalTeleply.current
    return homeSurface(fill = if (p.dark) p.control else p.page).clip(CircleShape)
}

@Composable
internal fun HomeButton(icon: ImageVector, label: String, modifier: Modifier = Modifier, enabled: Boolean = true, click: () -> Unit) {
    val p = LocalTeleply.current
    Box(modifier.size(48.dp).clip(CircleShape).clickable(enabled, role = Role.Button, onClick = click),
        contentAlignment = Alignment.Center) {
        Icon(icon, label, Modifier.size(22.dp), if (enabled) p.text else p.muted)
    }
}

@Composable
internal fun HomeDisc(member: HomeMember, now: Long, small: Boolean = false) {
    val p = LocalTeleply.current
    val waiting = member.status == HomeStatus.Waiting
    val checking = member.status == HomeStatus.Checking
    val stopping = member.rec?.stopping == true
    val count = member.rec?.plan?.count?.takeIf { it.total > 0 }
    val part = if (checking || stopping) null else member.part
    val text = when {
        waiting -> "?"
        checking -> "–"
        stopping -> ""
        count != null -> count.short
        member.started in 1..now -> {
            val minutes = (now - member.started) / 60000
            when {
                minutes < 1 -> ""
                minutes < 60 -> homeText("${minutes}分", "${minutes}m")
                else -> homeText("${minutes / 60}时", "${minutes / 60}h")
            }
        }
        else -> ""
    }
    val description = when {
        waiting -> homeText("等你回答", "Waiting for you")
        checking -> member.line("")
        stopping -> homeText("正在停下", "Stopping")
        else -> homeText("正在做", "Working") + " $text"
    }
    val angle = if (!waiting && !checking && part == null && !rememberReducedMotion()) {
        rememberInfiniteTransition(label = "work").animateFloat(0f, 360f,
            infiniteRepeatable(tween(1600, easing = LinearEasing)), label = "ring")
    } else null
    val size = if (small) 19.dp else 48.dp
    val surface = if (waiting) p.text else if (p.dark) p.control else p.page
    Box(Modifier.size(size).then(if (small) Modifier else Modifier.shadow(4.dp, CircleShape))
        .background(surface, CircleShape).semantics { contentDescription = description }, contentAlignment = Alignment.Center) {
        if (!waiting) Canvas(Modifier.matchParentSize()) {
            val stroke = Stroke((if (small) 2.dp else 2.7.dp).toPx(), cap = StrokeCap.Round)
            val radius = (this.size.minDimension - stroke.width) / 2
            drawCircle(p.text.copy(alpha = .12f), radius, style = stroke)
            drawArc(if (checking) p.muted else HomeGold, -90f + (angle?.value ?: 0f),
                360f * (part ?: .28f), false, Offset(stroke.width / 2, stroke.width / 2),
                Size(2 * radius, 2 * radius), style = stroke)
        }
        if (stopping && !checking && !waiting) Icon(TeleplyIcons.Stop, null, Modifier.size(18.dp), p.text)
        else if (!small || waiting) Text(text, fontWeight = FontWeight.SemiBold,
            fontSize = if (waiting && !small) 22.sp else if (text.length > 4) 10.sp else 13.sp,
            color = if (waiting) p.page else p.text, maxLines = 1, softWrap = false)
    }
}
