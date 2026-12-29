package com.pocketagentdesk.teleply

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

/** Watch the main pass. A child scroll, held microphone or leftward detail gesture wins before us. */
internal fun Modifier.homeSwipeRight(
    closing: Boolean = false, travel: Float = 0f, inset: Int = 0, owner: Any? = null,
    drag: (Float?) -> Unit = {}, finish: () -> Unit
) = pointerInput(closing, travel, inset, owner) {
    awaitEachGesture {
        val first = awaitFirstDown(requireUnconsumed = false)
        val margin = maxOf(inset.toFloat(), 24.dp.toPx())
        if (first.position.x < margin || first.position.x > size.width - margin) return@awaitEachGesture
        val tracker = VelocityTracker()
        tracker.addPosition(first.uptimeMillis, first.position)
        val direction = if (closing) -1 else 1
        val distance = travel.takeIf { it > 0f } ?: size.width.toFloat()
        var held = false
        try {
            while (true) {
                val event = awaitPointerEvent()
                val change = event.changes.singleOrNull() ?: break
                if (change.id != first.id || change.isConsumed) break
                val delta = change.position - first.position
                val dx = delta.x * direction
                tracker.addPosition(change.uptimeMillis, change.position)
                if (!held) {
                    if (!change.pressed) break
                    if (delta.getDistance() < viewConfiguration.touchSlop) continue
                    if (dx <= abs(delta.y) * 1.4f) break
                    held = true
                }
                change.consume()
                if (!change.pressed) {
                    val speed = tracker.calculateVelocity().x * direction
                    if (dx > distance * .4f && speed > -700.dp.toPx() || dx > viewConfiguration.touchSlop && speed > 700.dp.toPx()) finish()
                    break
                }
                drag((dx / distance).coerceIn(0f, 1f))
            }
        } finally {
            if (held) drag(null)
        }
    }
}

/** [home]: the new list is under the page; null keeps the sidebar of an older computer. [beside]: the list stands in the page itself. */
@Composable
internal fun HomeNavigation(s: ReaderState, vm: ReaderViewModel, width: Dp, ime: Boolean, home: HomeState? = null,
                            beside: Boolean = false, content: @Composable (() -> Unit) -> Unit) {
    val p = LocalTeleply.current
    val still = rememberReducedMotion()
    val dismiss = rememberDismissInput()
    val allowed = !beside && (s.screen == Screen.Chats || s.screen == Screen.Reading)
    var open by remember(s.scope, s.device?.id, s.screen) { mutableStateOf(false) }
    var drag by remember { mutableStateOf<Float?>(null) }
    val position = remember { Animatable(0f) }
    var released by remember { mutableStateOf<Float?>(null) }
    val px = with(LocalDensity.current) { width.toPx() }
    val density = LocalDensity.current
    val edge = maxOf(WindowInsets.systemGestures.getLeft(density, androidx.compose.ui.unit.LayoutDirection.Ltr),
        WindowInsets.systemGestures.getRight(density, androidx.compose.ui.unit.LayoutDirection.Ltr))
    LaunchedEffect(open, drag != null, released, still, allowed) {
        if (drag != null) return@LaunchedEffect
        released?.let { position.snapTo(it); released = null }
        val target = if (open) 1f else 0f
        if (still || !allowed) position.snapTo(target)
        else position.animateTo(target, spring(dampingRatio = .94f, stiffness = 330f))
    }
    LaunchedEffect(open) { if (open) vm.loadTree() else if (!beside) home?.rest() }
    val fraction = if (!allowed) 0f else if (still) (if (open) 1f else 0f) else (drag ?: released ?: position.value).coerceIn(0f, 1f)
    val gesture = if (!allowed || ime && s.screen != Screen.Reading) Modifier else Modifier.homeSwipeRight(open, px, edge, owner = Triple(s.screen, s.scope, s.device?.id), drag = { part ->
        if (part != null) drag = if (open) 1f - part else part
        else {
            // Continue from the released position, including a short drag which snaps back.
            released = drag
            drag = null
        }
    }) { if (!open) dismiss(); open = !open }
    Box(Modifier.fillMaxSize().then(gesture).background(if (home != null) p.ink.under else if (p.dark) Color(0xFF191917) else Color(0xFFF1F0EC))) {
        if (allowed && (open || fraction > 0f)) {
            if (home != null) LeftList(s, vm, home, open, column = false, { open = false }, Modifier.width(width))
            else WorkspaceDrawer(s, vm, { open = false }, width, opening = open)
        }
        val shape = RoundedCornerShape(topStart = 36.dp * fraction, bottomStart = 36.dp * fraction)
        Box(Modifier.fillMaxSize().offset { IntOffset((fraction * px).roundToInt(), 0) }.clip(shape)) {
            val accessibility = when {
                open -> Modifier.clearAndSetSemantics { }
                s.screen == Screen.Reading -> Modifier.semantics {
                    customActions = listOf(CustomAccessibilityAction(homeText("打开导航", "Open directory")) {
                        open = true
                        true
                    })
                }
                else -> Modifier
            }
            Box(Modifier.fillMaxSize().then(accessibility)) {
                CompositionLocalProvider(LocalHomeAnimating provides (!open && fraction == 0f)) {
                    content { dismiss(); open = true }
                }
            }
            if (open || fraction > 0f) Box(Modifier.matchParentSize().background(p.page.copy(alpha = .58f * fraction.coerceIn(0f, 1f)))
                // The new list has no button of its own to shut it, so what is left of the page says what a tap does.
                .then(if (home != null) Modifier.semantics { contentDescription = homeText("关闭导航", "Close directory") } else Modifier)
                .clickable(onClickLabel = homeText("关闭导航", "Close directory")) { open = false })
        }
        BackHandler(open) { open = false }
    }
}
