package com.pocketagentdesk.teleply

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.unit.DpOffset
import kotlin.math.abs
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

internal val FirstGold = Color(0xFFE7BF43)
private val RailNear = Shadow(radius = 2.dp, color = Color.Black.copy(alpha = .10f), offset = DpOffset(0.dp, 1.dp))
private val RailFar = Shadow(radius = 7.dp, color = Color.Black.copy(alpha = .16f), offset = DpOffset(0.dp, 2.dp))

@Composable
internal fun NewSwitch(kind:String, label:String, on:Boolean, enabled:Boolean, click:()->Unit) {
    val p=LocalTeleply.current
    val ink=if(on) Color.Black else p.text
    Box(Modifier.size(48.dp).testTag(when(kind) { "prepare" -> "new-plan"; "plan" -> "new-plan-mode"; else -> "new-"+kind }).clip(CircleShape)
        .clickable(enabled=enabled,role=if(kind=="prepare") Role.Button else Role.Switch,onClick=click)
        .semantics {
            contentDescription=label
            if(kind!="prepare") toggleableState=if(on) androidx.compose.ui.state.ToggleableState.On else androidx.compose.ui.state.ToggleableState.Off
        },contentAlignment=Alignment.Center) {
        Canvas(Modifier.size(42.dp).background(if(on) FirstGold else Color.Transparent,CircleShape).padding(10.dp)) {
            val u=size.width/24f
            val pen=1.9f*u
            fun line(a:Int,b:Int,c:Int,d:Int)=drawLine(ink,Offset(a*u,b*u),Offset(c*u,d*u),pen,StrokeCap.Round)
            when(kind) {
                "managed" -> {
                    drawRoundRect(ink,Offset(2*u,4*u),androidx.compose.ui.geometry.Size(20*u,13*u),
                        androidx.compose.ui.geometry.CornerRadius(2*u),style=Stroke(pen))
                    line(12,17,12,21); line(8,21,16,21)
                }
                "plan" -> {
                    line(2,6,4,8); line(4,8,8,3); line(12,6,22,6)
                    drawCircle(ink,2.5f*u,Offset(5*u,17*u),style=Stroke(pen)); line(12,17,22,17)
                }
                "goal" -> {
                    drawCircle(ink,5*u,Offset(7*u,12*u),style=Stroke(pen))
                    drawCircle(ink,5*u,Offset(17*u,12*u),style=Stroke(pen))
                }
                else -> for (y in listOf(5,12,19)) {
                    drawCircle(ink,1.5f*u,Offset(4*u,y*u)); line(9,y,21,y)
                }
            }
        }
    }
}

/** The room [NewRail] takes for [stops]: one place of the knob beside the next. */
internal fun newRailWidth(stops: Int): Dp = (stops * 26 + 6).dp

/** The plain rail of the permission, as wide as it is told to be: see [newRailWidth]. Touch input is horizontal only, leaving
 * sheet scrolling and system gestures intact. Commit on release, including for TalkBack's discrete progress actions. */
@Composable
internal fun NewRail(
    labels:List<String>, index:Int, name:String, enabled:Boolean, tag:String="new-permission",
    confirmation:(@Composable ()->Unit)?=null, choose:(Int)->Unit
) {
    if (labels.isEmpty()) return
    val p=LocalTeleply.current
    val last=labels.lastIndex
    val pick by rememberUpdatedState(choose)
    var dragging by remember(labels,index) { mutableStateOf<Int?>(null) }
    val at=(dragging ?: index).coerceIn(0,last)
    // The knob keeps 2 free all round.
    val diameter=26.dp
    val margin=2.dp
    val fraction=at.toFloat()/last.coerceAtLeast(1)
    val density=LocalDensity.current
    fun stop(x:Float,width:Int):Int {
        val end=with(density) { (margin+diameter/2).toPx() }
        return ((x-end)/(width-2*end).coerceAtLeast(1f)*last).roundToInt().coerceIn(0,last)
    }
    BoxWithConstraints(Modifier.fillMaxWidth().height(48.dp)
        .testTag(tag)
        .semantics {
            contentDescription=name
            stateDescription=labels[at]
            progressBarRangeInfo=ProgressBarRangeInfo(at.toFloat(),0f..last.toFloat(),(last-1).coerceAtLeast(0))
            if (!enabled) disabled() else setProgress { pick(it.roundToInt().coerceIn(0,last)); true }
        }.pointerInput(labels,enabled) {
            if (enabled) detectTapGestures { pos -> pick(stop(pos.x,size.width)) }
        }.pointerInput(labels,enabled) {
            if (enabled) detectHorizontalDragGestures(
                onDragCancel={ dragging=null },
                onDragEnd={ dragging?.let(pick); dragging=null }
            ) { change,_ ->
                dragging=stop(change.position.x,size.width)
            }
        },contentAlignment=Alignment.CenterStart) {
        val width=maxWidth
        val height=30.dp
        Canvas(Modifier.fillMaxWidth().height(height).background(p.ink.track,CircleShape)) {
            val end=(margin+diameter/2).toPx()
            val span=(size.width-2*end).coerceAtLeast(0f)
            val dot=if (p.dark) Color.White.copy(alpha=.22f) else Color(0xFF111113).copy(alpha=.18f)
            for (i in labels.indices) drawCircle(dot,2.dp.toPx(),Offset(end+span*i/last.coerceAtLeast(1),center.y))
        }
        if (index>=0 || dragging!=null) Box(Modifier.offset(x=margin+(width-diameter-margin*2)*fraction)
            .size(diameter).dropShadow(CircleShape,RailNear).dropShadow(CircleShape,RailFar)
            .background(Color.White,CircleShape),contentAlignment=Alignment.Center) {
            confirmation?.invoke()
        }
    }
}

/**
 * The gold bar. [peak]: the highest real level; [goal]: the last stop is 一直做, and the knob says ∞ there.
 * [pull]: where the knob stands, for what shines above the bar of the main page. [preview]: the stop under the finger, null
 * once it is let go; without it a bubble over the knob names the stop.
 */
@Composable
internal fun ChampagneRail(
    labels: List<String>, index: Int, name: String, enabled: Boolean,
    peak: Int, fast: Boolean, goal: Boolean, modifier: Modifier = Modifier,
    pull: GoldPull? = null, preview: ((Int?) -> Unit)? = null, choose: (Int) -> Unit
) {
    if (labels.isEmpty()) return
    val p = LocalTeleply.current
    val last = labels.lastIndex
    val pick by rememberUpdatedState(choose)
    val names by rememberUpdatedState(labels)
    val current by rememberUpdatedState(index)
    val report by rememberUpdatedState(preview)
    val own = pull ?: remember { GoldPull() }
    val heldInComposition by rememberUpdatedState(own.held)
    val selected = index.coerceIn(0, last)
    val stop = selected.toFloat() / last.coerceAtLeast(1)
    val reduced = rememberReducedMotion()
    DisposableEffect(own) {
        own.value = stop
        onDispose {
            own.held = false
            report?.invoke(null)
        }
    }
    LaunchedEffect(own, own.held, stop, reduced) {
        if (own.held) return@LaunchedEffect
        if (reduced) own.value = stop else {
            // Let the chosen stop arrive before starting back towards the old one.
            withFrameNanos {}
            if (own.value != stop) animate(own.value, stop, animationSpec = tween(280, easing = GoldEase)) { v, _ ->
                own.value = v
            }
        }
    }
    val nearest by remember(own, last) { derivedStateOf { (own.value * last).roundToInt() } }
    val at = if (own.held) nearest else selected
    val unknown = index !in labels.indices && !own.held
    val showing = at.takeIf { own.held }
    LaunchedEffect(own, showing) { report?.invoke(showing) }
    val zoom by animateFloatAsState(if (own.held && !reduced) 1.22f else 1f, tween(250, easing = GoldEase))
    BoxWithConstraints(modifier.fillMaxWidth().height(48.dp)
        .semantics {
            contentDescription = name
            stateDescription = if (unknown) newLabel("默认", "Default") else labels[at]
            progressBarRangeInfo = ProgressBarRangeInfo(at.toFloat(), 0f..last.toFloat(), (last - 1).coerceAtLeast(0))
            if (!enabled) disabled() else setProgress {
                val target = it.roundToInt().coerceIn(0, last)
                if (target != index) pick(target)
                target != index
            }
        }
        .onKeyEvent { event ->
            if (!enabled || event.type != KeyEventType.KeyDown) return@onKeyEvent false
            val target = when (event.key) {
                Key.DirectionLeft, Key.DirectionDown -> index - 1
                Key.DirectionRight, Key.DirectionUp -> index + 1
                Key.MoveHome -> 0
                Key.MoveEnd -> last
                else -> return@onKeyEvent false
            }
            if (target in labels.indices && target != index) pick(target)
            true
        }
        .focusable(enabled)
        .pointerInput(enabled) {
            if (!enabled) return@pointerInput
            val inset = 18.dp.toPx()
            val radius = 22.dp.toPx()
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = true)
                if (currentEvent.changes.size != 1) return@awaitEachGesture
                val span = (size.width - 2 * inset).coerceAtLeast(1f)
                val start = own.value
                val away = down.position.x - inset - start * span
                val grab = if (abs(away) <= radius) away else 0f
                val slop = viewConfiguration.touchSlop
                var horizontal = false
                own.held = true
                if (abs(away) > radius) own.value = ((down.position.x - inset) / span).coerceIn(0f, 1f)
                try {
                    while (true) {
                        val change = awaitPointerEvent().changes.singleOrNull() ?: break
                        if (change.id != down.id || change.isConsumed) break
                        val delta = change.position - down.position
                        if (!horizontal && delta.getDistance() >= slop) {
                            if (abs(delta.y) > abs(delta.x)) break
                            horizontal = true
                        }
                        if (change.pressed && !horizontal) continue
                        change.consume()
                        val x = change.position.x - if (horizontal) grab else 0f
                        val fraction = ((x - inset) / span).coerceIn(0f, 1f)
                        if (!change.pressed) {
                            val target = (fraction * names.lastIndex).roundToInt()
                            if (target != current) pick(target)
                            break
                        }
                        own.value = fraction
                    }
                } finally {
                    // A down and up between frames never started a settling effect.
                    if (!heldInComposition) own.value = start
                    own.held = false
                }
            }
        }, contentAlignment = Alignment.CenterStart
    ) {
        val span = maxWidth - 36.dp
        GoldFace({ own.value }, labels.size, peak, fast, own.held, known = !unknown)
        Box(Modifier.size(44.dp).graphicsLayer {
            translationX = span.toPx() * own.value - 4.dp.toPx()
            scaleX = zoom
            scaleY = zoom
        }.testTag("gold-knob")
            .dropShadow(CircleShape, Shadow(radius = 2.dp, color = Color.Black.copy(alpha = .10f), offset = DpOffset(0.dp, 1.dp)))
            .dropShadow(CircleShape, Shadow(radius = 14.dp, color = Color.Black.copy(alpha = .17f), offset = DpOffset(0.dp, 5.dp)))
            .background(Color.White, CircleShape), contentAlignment = Alignment.Center) {
            if (unknown) Text("−", color = Color.DarkGray, fontSize = 16.sp)
            else if (goal && at == last) GoldLoop(Color(0xFF111113), Modifier.size(20.dp))
            else if (fast) GoldBolt(Color(0xFFB98411), Modifier.size(17.dp))
        }
        if (own.held && preview == null) {
            val railWidth = maxWidth
            Text(labels[at], Modifier.align(Alignment.TopStart).graphicsLayer {
                val center = 18.dp.toPx() + span.toPx() * own.value
                translationX = (center - size.width / 2).coerceIn(0f, (railWidth.toPx() - size.width).coerceAtLeast(0f))
                translationY = (-28).dp.toPx()
            }.background(p.text, CircleShape).padding(horizontal = 12.dp, vertical = 3.dp)
                .clearAndSetSemantics {}, color = p.page, maxLines = 1, style = MaterialTheme.typography.labelMedium)
        }
    }
}
