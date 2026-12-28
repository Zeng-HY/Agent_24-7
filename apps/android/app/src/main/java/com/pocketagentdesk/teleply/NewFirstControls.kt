package com.pocketagentdesk.teleply

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.unit.IntOffset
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
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

internal val FirstGold = Color(0xFFE7BF43)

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
        if (kind == "fast") {
            val disc = Modifier.size(36.dp).clip(CircleShape)
            Box(if (on) disc.background(champagne(p.dark)) else disc.background(p.card),
                contentAlignment = Alignment.Center) {
                RailBolt(if (on) Color(0xFF38270D) else p.muted, Modifier.size(18.dp))
            }
        } else Canvas(Modifier.size(42.dp).background(if(on) FirstGold else Color.Transparent,CircleShape).padding(10.dp)) {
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

/** Touch input is horizontal only, leaving sheet scrolling and system gestures intact.
 * Commit on release, including for TalkBack's discrete progress actions. */
@Composable
internal fun NewRail(
    labels:List<String>, index:Int, name:String, enabled:Boolean,
    gold:Boolean=false, ultra:Boolean=false, fast:Boolean=false, goal:Boolean=false,
    confirmation:(@Composable ()->Unit)?=null, choose:(Int)->Unit
) {
    if (labels.isEmpty()) return
    if (gold) {
        ChampagneRail(labels, index, name, enabled, ultra, fast, goal, Modifier.testTag("new-effort"), choose)
        return
    }
    val p=LocalTeleply.current
    val last=labels.lastIndex
    val pick by rememberUpdatedState(choose)
    var dragging by remember(labels,index) { mutableStateOf<Int?>(null) }
    val at=(dragging ?: index).coerceIn(0,last)
    val diameter=28.dp
    val fraction=at.toFloat()/last.coerceAtLeast(1)
    BoxWithConstraints(Modifier.fillMaxWidth().height(48.dp)
        .testTag("new-permission")
        .semantics {
            contentDescription=name
            stateDescription=labels[at]
            progressBarRangeInfo=ProgressBarRangeInfo(at.toFloat(),0f..last.toFloat(),(last-1).coerceAtLeast(0))
            if (!enabled) disabled() else setProgress { pick(it.roundToInt().coerceIn(0,last)); true }
        }.pointerInput(labels,enabled) {
            if (enabled) detectTapGestures { pos ->
                pick(((pos.x-diameter.toPx()/2)/(size.width-diameter.toPx()).coerceAtLeast(1f)*last).roundToInt().coerceIn(0,last))
            }
        }.pointerInput(labels,enabled) {
            if (enabled) detectHorizontalDragGestures(
                onDragCancel={ dragging=null },
                onDragEnd={ dragging?.let(pick); dragging=null }
            ) { change,_ ->
                dragging=((change.position.x-diameter.toPx()/2)/(size.width-diameter.toPx()).coerceAtLeast(1f)*last).roundToInt().coerceIn(0,last)
            }
        },contentAlignment=Alignment.CenterStart) {
        val width=maxWidth
        val height=30.dp
        Box(Modifier.fillMaxWidth().height(height).clip(CircleShape).background(p.text.copy(alpha=.085f))) {
            Canvas(Modifier.fillMaxSize()) {
                val r=diameter.toPx()/2
                val span=(size.width-2*r).coerceAtLeast(0f)
                for (i in labels.indices) drawCircle(p.text.copy(alpha=.20f),2.dp.toPx(),
                    Offset(r+span*i/last.coerceAtLeast(1),center.y))
            }
        }
        if (index>=0 || dragging!=null) Box(Modifier.offset(x=(width-diameter)*fraction)
            .size(diameter).shadow(4.dp,CircleShape).background(Color.White,CircleShape)
            .border(.7.dp,Color.Black.copy(alpha=.12f),CircleShape),contentAlignment=Alignment.Center) {
            confirmation?.invoke()
        }
    }
}

private fun champagne(dark: Boolean) = Brush.verticalGradient(
    0f to if (dark) Color(0xFFAC813E) else Color(0xFFC19650),
    .09f to if (dark) Color(0xFFE3C583) else Color(0xFFF0D79E),
    .40f to if (dark) Color(0xFFC99D50) else Color(0xFFDCB464),
    .78f to if (dark) Color(0xFFBC903F) else Color(0xFFD3A857),
    1f to if (dark) Color(0xFF8D6329) else Color(0xFFAF8038)
)

@Composable
private fun RailBolt(ink: Color, modifier: Modifier) {
    Canvas(modifier) {
        val u = size.minDimension / 24f
        drawPath(Path().apply {
            moveTo(14.5f*u, 1.5f*u)
            lineTo(4.5f*u, 13.5f*u)
            lineTo(11f*u, 13.5f*u)
            lineTo(9.5f*u, 22.5f*u)
            lineTo(19.5f*u, 10.5f*u)
            lineTo(13f*u, 10.5f*u)
            close()
        }, ink)
    }
}

// The fill and the thumb use the same centre. Clip the metal at that centre,
// so a partially filled rail never shows a second rounded end beside the thumb.
private fun Modifier.metalTrack(dark: Boolean, ultra: Boolean, fraction: () -> Float) = drawWithCache {
    val h = size.height
    val radius = CornerRadius(h / 2)
    val outline = Path().apply { addRoundRect(RoundRect(0f, 0f, size.width, h, radius)) }
    val bed = Brush.verticalGradient(if (dark) listOf(Color(0xFF30302E), Color(0xFF42413E))
        else listOf(Color(0xFFDDDBD6), Color(0xFFECEBE8)))
    val gold = champagne(dark)
    val glint = Brush.linearGradient(
        0f to Color.Transparent, .23f to Color.White.copy(alpha = .13f),
        .49f to Color.Transparent, .73f to Color.White.copy(alpha = if (ultra) .32f else .11f),
        1f to Color.Transparent, start = Offset.Zero, end = Offset(size.width, h * 1.6f)
    )
    val rim = Brush.verticalGradient(0f to Color.White.copy(alpha = .67f),
        .38f to Color.Transparent, 1f to Color.Black.copy(alpha = .16f))
    val inset = 1.dp.toPx()
    val inside = Size((size.width - 2*inset).coerceAtLeast(0f), h - 2*inset)
    onDrawBehind {
        drawRoundRect(bed, cornerRadius = radius)
        val end = h / 2 + (size.width - h) * fraction()
        clipPath(outline) {
            clipRect(right = end) {
                drawRect(gold)
                drawRect(glint)
                drawRoundRect(rim, Offset(inset, inset), inside, CornerRadius(inside.height / 2),
                    style = Stroke(.9.dp.toPx()))
            }
        }
    }
}

@Composable
internal fun ChampagneRail(
    labels: List<String>, index: Int, name: String, enabled: Boolean,
    ultra: Boolean, fast: Boolean, goal: Boolean, modifier: Modifier, choose: (Int) -> Unit
) {
    if (labels.isEmpty()) return
    val p = LocalTeleply.current
    val last = labels.lastIndex
    val pick by rememberUpdatedState(choose)
    var drag by remember(labels, index, enabled) { mutableStateOf<Float?>(null) }
    val selected = index.coerceIn(0, last)
    val stop = selected.toFloat() / last.coerceAtLeast(1)
    val at = drag?.let { (it * last).roundToInt() } ?: selected
    val thumb = 42.dp
    val unknown = index !in labels.indices && drag == null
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
        .pointerInput(labels, index, enabled) {
            if (!enabled) return@pointerInput
            val r = thumb.toPx() / 2
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = true)
                val span = (size.width - 2*r).coerceAtLeast(1f)
                val grab = (down.position.x - r - span*stop).takeIf { index >= 0 && abs(it) <= r } ?: 0f
                val slop = viewConfiguration.touchSlop
                var horizontal = false
                try {
                    while (true) {
                        val event = awaitPointerEvent()
                        val change = event.changes.singleOrNull() ?: break
                        if (change.id != down.id || change.isConsumed) break
                        val delta = change.position - down.position
                        if (!horizontal) {
                            if (abs(delta.y) >= slop && abs(delta.y) > abs(delta.x)) break
                            horizontal = abs(delta.x) >= slop
                        }
                        if (change.pressed && !horizontal) continue
                        change.consume()
                        val x = change.position.x - if (horizontal) grab else 0f
                        val fraction = ((x - r) / span).coerceIn(0f, 1f)
                        if (!change.pressed) {
                            val target = (fraction * last).roundToInt()
                            if (target != index) pick(target)
                            break
                        }
                        drag = fraction
                    }
                } finally { drag = null }
            }
        }, contentAlignment = Alignment.CenterStart
    ) {
        val width = maxWidth
        val polished = if (drag == null) ultra || goal else labels[at].equals("ultra", true)
        Box(Modifier.fillMaxWidth().padding(horizontal = 3.dp).height(36.dp)
            .metalTrack(p.dark, polished) { drag ?: stop })
        Box(Modifier.offset { IntOffset(((width - thumb).toPx() * (drag ?: stop)).roundToInt(), 0) }
            .size(thumb).shadow(4.dp, CircleShape)
            .background(Brush.verticalGradient(listOf(Color.White, Color(0xFFF4F2ED))), CircleShape)
            .border(.65.dp, Color.Black.copy(alpha = .11f), CircleShape), contentAlignment = Alignment.Center) {
            if (unknown) Text("−", color = Color.DarkGray, fontSize = 16.sp)
            else if (goal && at == last) Text("∞", color = Color.Black, fontSize = 23.sp)
            else if (fast) RailBolt(Color(0xFF90651F), Modifier.size(16.dp))
        }
        if (drag != null) {
            Text(labels[at], Modifier.align(Alignment.TopCenter).offset(y = (-28).dp)
                .background(p.text, CircleShape).padding(horizontal = 12.dp, vertical = 3.dp)
                .clearAndSetSemantics {}, color = p.page, maxLines = 1, style = MaterialTheme.typography.labelMedium)
        }
    }
}
