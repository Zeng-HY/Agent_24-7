package com.pocketagentdesk.teleply

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalGraphicsContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp

/** True for a page that stands below the sample's line, which keeps clear of the status bar already. */
internal val LocalUnderSample = staticCompositionLocalOf { false }

/** Keeps clear of the status bar, unless a line above the page does so. */
@Composable
internal fun Modifier.homeTop(): Modifier = if (LocalUnderSample.current) this else statusBarsPadding()

/** The colours of the main page and of the list on the left, as in the design draft. */
@Immutable
internal class HomeInk private constructor(
    val paper: Color,
    /** Under the page: what the list on the left stands on, and the discs behind the marks. */
    val under: Color,
    val text: Color,
    val dim: Color,
    /** What is left of a bar or a ring. */
    val track: Color,
    /** The small dot of something not read yet. */
    val fresh: Color,
) {
    companion object {
        val Light = HomeInk(Color(0xFFFFFFFF), Color(0xFFF0EFEC), Color(0xFF111113), Color(0xFF74716A), Color(0xFFE9E7E1),
            Color(0xFF2C6BD3))
        val Dark = HomeInk(Color(0xFF000000), Color(0xFF141412), Color(0xFFF3F0E9), Color(0xFF98948B), Color(0xFF35332F),
            Color(0xFF82B2FF))
    }
}

internal val TeleplyPalette.ink: HomeInk get() = if (dark) HomeInk.Dark else HomeInk.Light

/** The one curve of these pages: the gold bar, what unfolds, the usage panel. */
internal val GoldEase = CubicBezierEasing(.22f, .8f, .24f, 1f)

/** What moves by itself may move. False while the page is covered, slides, or is not the one on the screen. */
internal val LocalHomeAnimating = compositionLocalOf { true }

/** From the screen's lower edge to the lowest box or button: 5 above the system's bar, 14 where there is none. */
@Composable
internal fun homeFoot(): Dp {
    val bar = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    return if (bar > 0.dp) bar + 5.dp else 14.dp
}

/** Rows go out over the first 62 of this, before they reach the buttons at the foot. */
internal fun Modifier.homeFade(paper: Color): Modifier = drawWithCache {
    val end = 62.dp.toPx()
    val fade = Brush.verticalGradient(0f to paper.copy(alpha = 0f), 22f / 62 to paper.copy(alpha = .4f),
        46f / 62 to paper.copy(alpha = .9f), 1f to paper, endY = end)
    onDrawBehind {
        drawRect(fade, size = Size(size.width, end))
        // The plain part begins a little early: some graphics chips draw the last row of a gradient white.
        drawRect(paper, Offset(0f, end - 2f), Size(size.width, size.height - end + 2f))
    }
}

/** The gold ring of something under way. [part] null: nothing to count, and a short arc goes round. */
@Composable
internal fun HomeRing(part: Float?, modifier: Modifier = Modifier, size: Dp = 18.dp, line: Dp = 2.7.dp, stopping: Boolean = false) {
    val track = LocalTeleply.current.ink.track
    val turning = (part == null || stopping) && LocalHomeAnimating.current && !rememberReducedMotion()
    val angle = if (turning) rememberInfiniteTransition(label = "ring").animateFloat(0f, 360f,
        infiniteRepeatable(tween(2000, easing = LinearEasing)), label = "ring") else null
    Canvas(modifier.size(size)) {
        val pen = line.toPx()
        val across = this.size.minDimension - pen
        drawCircle(track, across / 2, style = Stroke(pen))
        val sweep = 360f * if (stopping) .35f else (part ?: .24f).coerceIn(.03f, 1f)
        drawArc(HomeGold, (angle?.value ?: 0f) - 90f, sweep, false, Offset(pen / 2, pen / 2), Size(across, across),
            style = Stroke(pen, cap = StrokeCap.Round))
    }
}

private fun lift(black: Color, near: Float, far: Float) = listOf(
    Shadow(radius = 2.dp, color = black.copy(alpha = near), offset = DpOffset(0.dp, 1.dp)),
    Shadow(radius = 18.dp, color = black.copy(alpha = far), offset = DpOffset(0.dp, 6.dp)),
)
private val LightLift = lift(Color(0xFF181610), .06f, .10f)
private val DarkLift = lift(Color.Black, .3f, .45f)

/**
 * What the buttons and the box of these pages are made of: the draft's glass, without its blur. No line runs round it; a clean
 * fill and two soft shadows carry it. The shadows stay outside the shape, so that the light behind shows through the fill.
 * [fill]: another colour, for a button that is on.
 */
@Composable
internal fun Modifier.homeSurface(shape: Shape = CircleShape, fill: Color? = null): Modifier {
    val dark = LocalTeleply.current.dark
    val context = LocalGraphicsContext.current.shadowContext
    val shadows = remember(context, shape, dark) { (if (dark) DarkLift else LightLift).map { context.createDropShadowPainter(shape, it) } }
    val inside = fill ?: if (dark) Color(0x853A3834) else Color(0xB8FFFFFF)
    return drawWithCache {
        val path = Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@drawWithCache)) }
        onDrawBehind {
            clipPath(path, ClipOp.Difference) { shadows.forEach { with(it) { draw(this@onDrawBehind.size) } } }
            drawPath(path, inside)
        }
    }
}

/** A round button of these pages: 44 with an icon of 22, or [big] 50 with one of 24. [on]: gold. */
@Composable
internal fun HomeRound(icon: ImageVector, label: String, modifier: Modifier = Modifier, big: Boolean = false, on: Boolean = false,
                       click: () -> Unit) {
    val touch = remember { MutableInteractionSource() }
    Box(modifier.size(if (big) 50.dp else 44.dp).pressScale(touch, .93f).homeSurface(fill = HomeGold.takeIf { on })
        .clickable(touch, indication = null, role = Role.Button, onClick = click)
        .semantics { contentDescription = label; if (on) selected = true }, contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(if (big) 24.dp else 22.dp), if (on) Color(0xFF111113) else LocalTeleply.current.ink.text)
    }
}

/** How a conversation stands. One sign says it, the same on every page, and no words stand beside it. */
internal enum class StateMark {
    Waiting, Running, Stopping, Checking, Failed, Stopped, Unread, Done;

    /** Only for a screen reader. */
    val words get() = when (this) {
        Waiting -> homeText("等你回答", "Waiting for you")
        Running -> homeText("正在做", "Working")
        Stopping -> homeText("正在停下", "Stopping")
        Checking -> homeText("待核实", "Status unconfirmed")
        Failed -> homeText("没做成", "Failed")
        Stopped -> homeText("已停止", "Stopped")
        Unread -> homeText("做完了，还没看", "Done, not read yet")
        Done -> homeText("做完了", "Done")
    }
}

/**
 * The sign of [mark], 18 across. A solid golden dot waits for the person, a gold ring works, a small blue dot was not read yet.
 * [Done][StateMark.Done] stands only where a conversation lists what it gave away. [part]: how far the ring is.
 */
@Composable
internal fun StateSign(mark: StateMark, modifier: Modifier = Modifier, part: Float? = null, name: String = mark.words) {
    val p = LocalTeleply.current
    val ink = p.ink
    Box(modifier.size(18.dp).semantics { contentDescription = name }, contentAlignment = Alignment.Center) {
        when (mark) {
            StateMark.Waiting -> Box(Modifier.size(10.dp).background(HomeGold, CircleShape))
            StateMark.Unread -> Box(Modifier.size(8.dp).background(ink.fresh, CircleShape))
            StateMark.Running, StateMark.Stopping -> HomeRing(part, stopping = mark == StateMark.Stopping)
            StateMark.Checking -> Icon(TeleplyIcons.Refresh, null, Modifier.size(15.dp), ink.dim)
            StateMark.Failed -> Icon(TeleplyIcons.Warning, null, Modifier.size(17.dp), p.error)
            StateMark.Stopped -> Icon(TeleplyIcons.Stop, null, Modifier.size(18.dp), ink.dim)
            StateMark.Done -> Icon(TeleplyIcons.Check, null, Modifier.size(18.dp), ink.dim)
        }
    }
}

/** Null while nothing goes on in it, whether it was read or not. */
internal val HomeMember.mark: StateMark? get() = when (status) {
    HomeStatus.Waiting -> StateMark.Waiting
    HomeStatus.Checking -> StateMark.Checking
    HomeStatus.Running -> if (rec?.stopping == true) StateMark.Stopping else StateMark.Running
    HomeStatus.Quiet -> null
}

/** What goes on in a row; nothing when it is quiet. */
@Composable
internal fun HomeSign(member: HomeMember, modifier: Modifier = Modifier) {
    val mark = member.mark ?: return
    val count = member.rec?.plan?.count?.takeIf { it.total > 0 }?.short.orEmpty()
    StateSign(mark, modifier, member.part, when (mark) {
        StateMark.Running -> "${mark.words} $count".trim()
        StateMark.Checking -> member.line("")
        else -> mark.words
    })
}
