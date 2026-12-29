package com.pocketagentdesk.teleply

import android.graphics.Bitmap
import android.graphics.Canvas as Surface
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader.TileMode.CLAMP
import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/** Where the bar of the main page stands, for the light and the dust above it. Read it while drawing, not while composing. */
@Stable
internal class GoldPull {
    /** 0 … 1, following the knob. Not a number until the bar has said where it stands: until then nothing shines. */
    var value by mutableFloatStateOf(Float.NaN)
    var held by mutableStateOf(false)
    val ready: Boolean get() = !value.isNaN()
}

/** For pictures, run this many 60 Hz steps before drawing, independently of the display clock. */
internal val LocalGoldSteps = staticCompositionLocalOf<Int?> { null }

private class GoldClock(var steps: Int) {
    var beat by mutableIntStateOf(0)
    private var last = 0L
    private var pending = 0.0

    fun rest() { last = 0L; pending = 0.0 }

    fun tick(now: Long) {
        if (last == 0L) last = now
        if (now - last < 10_000_000) return
        pending += (now - last) / 1e9
        last = now
        beat++
    }

    fun take(): Double = min(.05, pending).also { pending = 0.0 }

    inline fun <T> frame(step: (Double) -> T): T {
        beat
        while (steps > 0) {
            steps--
            step(1.0 / 60)
        }
        return step(take())
    }
}

@Composable
private fun rememberGoldClock(moving: Boolean): GoldClock {
    val steps = LocalGoldSteps.current
    val clock = remember(steps) { GoldClock(steps ?: 0) }
    LaunchedEffect(clock, moving) {
        clock.rest()
        if (moving && steps == null) {
            val tick = clock::tick
            while (true) withInfiniteAnimationFrameNanos(tick)
        }
    }
    return clock
}

private fun opacity(alpha: Float) = (255 * alpha).roundToInt().coerceIn(0, 255)

private object GoldSprites {
    private fun spot(rgb: Int, at: FloatArray, vararg alpha: Float): Bitmap {
        val colors = IntArray(at.size) { rgb or (opacity(alpha[it]) shl 24) }
        val paint = Paint().apply { shader = RadialGradient(48f, 48f, 48f, colors, at, CLAMP) }
        return Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888).also { Surface(it).drawPaint(paint) }
    }

    val halo by lazy { spot(0xFFF8D6, floatArrayOf(0f, .14f, .34f, .66f, 1f), .95f, .62f, .24f, .06f, 0f) }
    private fun first(rgb: Int) = spot(rgb, floatArrayOf(0f, .12f, .20f, .34f, .60f, 1f), 1f, .95f, .55f, .24f, .08f, 0f)
    private fun second(rgb: Int) = spot(rgb, floatArrayOf(0f, .14f, .24f, .40f, .66f, 1f), 1f, .95f, .55f, .24f, .08f, 0f)
    private val far = floatArrayOf(0f, .35f, .65f, .85f, 1f)
    val day by lazy { arrayOf(first(0xCC8C10), second(0xE8B42C), spot(0xECBE3E, far, .62f, .50f, .26f, .08f, 0f)) }
    val night by lazy { arrayOf(first(0xFFE28C), second(0xF0BE46), spot(0xE7BF43, far, .5f, .40f, .2f, .06f, 0f)) }
}

private val bolt by lazy {
    PathParser().parsePathString(
        "M13.9 2.5c.9-.5 1.9.3 1.7 1.3l-1 5h4.1c1 0 1.6 1.2 1 2l-8 10.6c-.8 1-2.3.2-2-1l1.2-5.6H6.2" +
            "c-1.1 0-1.7-1.2-1-2.1l8-9.7c.2-.2.4-.4.7-.5z"
    ).toPath()
}
private val loop by lazy {
    PathParser().parsePathString(
        "M12 12c-1.7-2.5-3.2-3.9-5.1-3.9a3.9 3.9 0 0 0 0 7.8c1.9 0 3.4-1.4 5.1-3.9s3.2-3.9 5.1-3.9" +
            "a3.9 3.9 0 0 1 0 7.8c-1.9 0-3.4-1.4-5.1-3.9z"
    ).toPath()
}
private val loopPen = Stroke(1.9f, cap = StrokeCap.Round, join = StrokeJoin.Round)

@Composable
internal fun GoldBolt(ink: Color, modifier: Modifier) {
    Canvas(modifier) { scale(size.minDimension / 24f, pivot = Offset.Zero) { drawPath(bolt, ink) } }
}

@Composable
internal fun GoldLoop(ink: Color, modifier: Modifier) {
    Canvas(modifier) { scale(size.minDimension / 24f, pivot = Offset.Zero) { drawPath(loop, ink, style = loopPen) } }
}

private open class GoldBrush {
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    val rect = RectF()
    private var previous = GoldLook(Double.NaN, 0, 0, false, false)

    fun look(value: Float, stops: Int, peak: Int, held: Boolean, fast: Boolean): GoldLook {
        val old = previous
        if (old.value != value.toDouble() || old.stops != stops || old.peak != peak || old.held != held || old.fast != fast) {
            previous = GoldLook(value.toDouble(), stops, peak, held, fast)
        }
        return previous
    }

    fun spot(canvas: Surface, bitmap: Bitmap, x: Float, y: Float, radius: Float, alpha: Float) {
        rect.set(x - radius, y - radius, x + radius, y + radius)
        paint.alpha = opacity(alpha)
        canvas.drawBitmap(bitmap, null, rect, paint)
    }
}

private const val Light = 0xFFFFFAE4.toInt()

private class BarBrush : GoldBrush() {
    val dust = GoldBarDust()
    private val halo = GoldSprites.halo
    private val mask = Path()
    private val triangle = Path()
    private val matrix = Matrix()
    private val fade = LinearGradient(0f, 0f, 1f, 0f, 0x00FFFAE4, Light, CLAMP)
    private var maskWidth = -1f

    fun draw(canvas: Surface, width: Float, look: GoldLook, dark: Boolean, track: Int, frame: GoldBarFrame?) {
        val v = look.value.toFloat()
        val span = width - 36f
        val knob = 38f + v * span
        paint.color = track
        canvas.drawRoundRect(20f, 22f, width + 20f, 58f, 18f, 18f, paint)
        paint.color = if (dark) 0x38FFFFFF else 0x2E111113
        for (i in 0 until look.stops) {
            val t = i.toFloat() / (look.stops - 1).coerceAtLeast(1)
            if (t > v + .02f) canvas.drawCircle(38f + t * span, 40f, 2f, paint)
        }
        if (frame == null || span <= 0f) return
        paint.color = HomeGold.toArgb()
        if (frame.metal) paint.shader = LinearGradient(20f, 0f, knob, 0f, frame.metalColor, frame.metalAt, CLAMP)
        canvas.drawRoundRect(20f, 22f, knob + 18f, 58f, 18f, 18f, paint)
        paint.shader = null
        if (maskWidth != width) {
            maskWidth = width
            mask.rewind()
            mask.addRoundRect(20f, 22f, width + 20f, 58f, 18f, 18f, Path.Direction.CW)
        }
        canvas.save()
        canvas.clipPath(mask)
        canvas.clipRect(20f, 22f, knob, 58f)
        for (i in 0 until frame.dots) {
            val x = frame.x[i]
            val y = frame.y[i]
            val r = frame.radius[i]
            val tail = frame.tail[i]
            if (tail > 0f) {
                matrix.setScale(tail, 1f)
                matrix.postTranslate(x - tail, 0f)
                fade.setLocalMatrix(matrix)
                triangle.rewind()
                triangle.moveTo(x - tail, y)
                triangle.lineTo(x, y - r * .85f)
                triangle.lineTo(x, y + r * .85f)
                triangle.close()
                paint.shader = fade
                paint.alpha = opacity(frame.tailAlpha[i])
                canvas.drawPath(triangle, paint)
                paint.shader = null
            }
            if (frame.halo[i] > 0f) spot(canvas, halo, x, y, frame.halo[i], frame.haloAlpha[i])
            paint.color = 0xFFFFFEF7.toInt()
            paint.alpha = opacity(frame.alpha[i])
            canvas.drawCircle(x, y, r, paint)
        }
        canvas.restore()
        for (i in 0 until frame.orbs) {
            paint.color = if (dark || frame.orbOnGold[i]) Light else 0xFFD09212.toInt()
            paint.alpha = opacity(frame.orbAlpha[i])
            canvas.drawCircle(frame.orbX[i], frame.orbY[i], frame.orbRadius[i], paint)
        }
    }
}

/** Keep the position primitive across the draw callback, including while the bar is at rest. */
internal fun interface GoldFacePainter {
    fun DrawScope.draw(value: Float)
}

/** Everything but the knob. Only read the position while drawing. */
@Composable
internal inline fun GoldFace(crossinline value: () -> Float, stops: Int, peak: Int, fast: Boolean, held: Boolean, known: Boolean,
                             modifier: Modifier = Modifier) {
    val face = goldFacePainter(stops, peak, fast, held, known)
    Canvas(modifier.fillMaxWidth().height(48.dp)) { with(face) { draw(value()) } }
}

@Composable
private fun goldFacePainter(stops: Int, peak: Int, fast: Boolean, held: Boolean, known: Boolean): GoldFacePainter {
    val palette = LocalTeleply.current
    val track = palette.ink.track.toArgb()
    val reduced = rememberReducedMotion()
    val clock = rememberGoldClock(known && LocalHomeAnimating.current && !reduced)
    val brush = remember { BarBrush() }
    return GoldFacePainter { value ->
        val width = size.width / density
        val look = brush.look(value, stops, peak, held, fast)
        val frame = when {
            !known -> null
            reduced -> GoldBarDust.still(look, width.toDouble())
            else -> clock.frame { brush.dust.step(it, look, width.toDouble()) }
        }
        drawIntoCanvas {
            val canvas = it.nativeCanvas
            canvas.save()
            canvas.scale(density, density)
            canvas.translate(-20f, -16f)
            brush.draw(canvas, width, look, palette.dark, track, frame)
            canvas.restore()
        }
    }
}

private class HazeBrush : GoldBrush() {
    var dust: GoldHazeDust? = null
}

@Composable
internal fun GoldHaze(pull: GoldPull, place: () -> GoldPlace?, modifier: Modifier = Modifier) {
    val sprites = if (LocalTeleply.current.dark) GoldSprites.night else GoldSprites.day
    val reduced = rememberReducedMotion()
    val clock = rememberGoldClock(LocalHomeAnimating.current && !reduced)
    val brush = remember { HazeBrush() }
    Canvas(modifier.fillMaxWidth().height(240.dp)) {
        if (!pull.ready) return@Canvas
        val area = place() ?: return@Canvas
        val look = brush.look(pull.value, 2, 1, pull.held, false)
        val frame = if (reduced) GoldHazeDust.still(look, area) else {
            val dust = brush.dust ?: GoldHazeDust(look).also { brush.dust = it }
            clock.frame { dust.step(it, look, area) }
        }
        drawIntoCanvas {
            val canvas = it.nativeCanvas
            canvas.save()
            canvas.scale(density, density)
            for (i in 0 until frame.dots) {
                brush.spot(canvas, sprites[frame.tone[i]], frame.x[i], frame.y[i], frame.radius[i], frame.alpha[i])
            }
            canvas.restore()
        }
    }
}

private fun warmLight(dark: Boolean): Bitmap {
    val rgb = if (dark) 0xE7B432 else 0xEEC44A
    val falloff = DoubleArray(1025) { 255 * (1 - it / 1024.0).pow(2.8) }
    val dice = GoldDice(5)
    val pixels = IntArray(540 * 256)
    for (y in 0 until 256) {
        val b = (y + .5) / 256 * 2 - 1
        for (x in 0 until 540) {
            val a = (x + .5) / 540 * 2 - 1
            val q = a * a + b * b
            if (q >= 1) continue
            val alpha = falloff[(q * 1024).roundToInt()] + (dice.next() + dice.next() - 1) * 6
            pixels[y * 540 + x] = rgb or (alpha.roundToInt().coerceIn(0, 255) shl 24)
        }
    }
    return Bitmap.createBitmap(pixels, 540, 256, Bitmap.Config.ARGB_8888)
}

@Composable
internal fun GoldGlow(pull: GoldPull, modifier: Modifier = Modifier) {
    val dark = LocalTeleply.current.dark
    val image = remember(dark) { warmLight(dark) }
    val rect = remember { RectF() }
    val paint = remember { Paint(Paint.FILTER_BITMAP_FLAG) }
    Canvas(modifier.fillMaxWidth().height(300.dp)) {
        if (!pull.ready) return@Canvas
        val u = size.width / 440f
        val v = pull.value
        val left = (2.4f * v - 34) * u
        val bottom = 300 * density + (58 * v - 21) * u
        rect.set(left, bottom - (140 + 116 * v) * u, left + (140 + 400 * v) * u, bottom)
        paint.alpha = opacity(.05f + .17f * v * v)
        drawIntoCanvas { it.nativeCanvas.drawBitmap(image, null, rect, paint) }
    }
}

@Composable
internal fun GoldFastButton(on: Boolean, enabled: Boolean, modifier: Modifier = Modifier, click: () -> Unit) {
    val ink = if (on) Color(0xFF38270D) else LocalTeleply.current.ink.dim
    Box(modifier.size(44.dp).toggleable(on, enabled = enabled, role = Role.Switch) { click() }
        .semantics { contentDescription = "Fast" }, contentAlignment = Alignment.Center) {
        Box(Modifier.size(36.dp).background(if (on) HomeGold else Color.Transparent, CircleShape), contentAlignment = Alignment.Center) {
            GoldBolt(if (enabled) ink else ink.copy(alpha = .38f), Modifier.size(17.dp))
        }
    }
}
