package com.pocketagentdesk.teleply

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/*
 * The gold dust, worked out apart from the drawing: the design draft's own dust.js, dot for dot, and the same numbers as on
 * the iPhone (GoldDust.swift). One step takes the time since the last one and says what stands where; GoldBar.kt draws it.
 * Lengths are dp. A frame's arrays are filled again on every step: nothing is allocated while the dust floats.
 */

internal class GoldDice(seed: Long) {
    private var state = seed

    fun next(): Double {
        state = (state * 1_664_525 + 1_013_904_223) and 0xFFFF_FFFFL
        return state / 4_294_967_296.0
    }
}

private fun clamp(x: Double, low: Double = 0.0, high: Double = 1.0) = if (x.isNaN()) low else max(low, min(high, x))

private fun smooth(from: Double, to: Double, x: Double): Double {
    val part = clamp((x - from) / (to - from))
    return part * part * (3 - 2 * part)
}

/** How a bar stands: 0 … 1 along it, and what else shows in the dust. [peak]: from this stop on the bar is at its top. */
internal data class GoldLook(val value: Double, val stops: Int, val peak: Int, val held: Boolean, val fast: Boolean)

/** [halo], the light around the nearest quarter, and [tail], behind each of Fast's, are lengths; 0: none. */
internal class GoldBarFrame {
    var dots = 0
    val dot = IntArray(GoldBarDust.Grains)
    val x = FloatArray(GoldBarDust.Grains)
    val y = FloatArray(GoldBarDust.Grains)
    val radius = FloatArray(GoldBarDust.Grains)
    val alpha = FloatArray(GoldBarDust.Grains)
    val halo = FloatArray(GoldBarDust.Grains)
    val haloAlpha = FloatArray(GoldBarDust.Grains)
    val tail = FloatArray(GoldBarDust.Grains)
    val tailAlpha = FloatArray(GoldBarDust.Grains)

    /** Round the knob; the light one on gold (and everywhere in the dark look), the dark one on the page. */
    var orbs = 0
    val orb = IntArray(GoldBarDust.Moons)
    val orbX = FloatArray(GoldBarDust.Moons)
    val orbY = FloatArray(GoldBarDust.Moons)
    val orbRadius = FloatArray(GoldBarDust.Moons)
    val orbAlpha = FloatArray(GoldBarDust.Moons)
    val orbOnGold = BooleanArray(GoldBarDust.Moons)

    /** The deeper gold of a bar at its top, from the track's left edge to the knob's middle: opaque ARGB at [metalAt]. */
    var metal = false
    val metalAt = FloatArray(GoldBarDust.MetalStops) { it / (GoldBarDust.MetalStops - 1f) }
    val metalColor = IntArray(GoldBarDust.MetalStops)
}

/**
 * Inside the bar and around its knob. The space is a canvas 20 wider than the track on either side and 80 high: the track
 * lies at (20, 22) and is 36 high, the knob's middle at 38 + value × (width − 36).
 */
internal class GoldBarDust {
    companion object {
        const val Grains = 140
        const val Moons = 20
        const val MetalStops = 49

        /** For 减弱动态效果 and pictures: one moment, always the same. */
        fun still(look: GoldLook, width: Double): GoldBarFrame {
            val dust = GoldBarDust()
            dust.time = 2.2
            return dust.step(.0001, look, width, settled = true)
        }
    }

    /** [depth]: the near ones are big, bright and quick. [turn]: which of them come out first. */
    private class Grain(var x: Double, var y: Double, val depth: Double, val phase: Double, val pace: Double, val turn: Double)
    private class Moon(var angle: Double, val outer: Boolean, val size: Double)

    var time = 0.0; private set
    /** 0 … 1, each following the look a little later: a finger on the bar, Fast, the top. */
    var heat = 0.0; private set
    var fast = 0.0; private set
    var top = 0.0; private set
    private val dice = GoldDice(11)
    private val grains = List(Grains) { i ->
        Grain(x = (i + .7 * dice.next()) / Grains, y = dice.next(), depth = dice.next(), phase = dice.next() * 6.28,
            pace = .5 + dice.next(), turn = dice.next())
    }
    private val moons = List(Moons) { i ->
        Moon(angle = (i / 2 + i % 2 * .5) / 10 * 6.283 + dice.next() * .42, outer = i % 2 == 1, size = .4 + dice.next() * .6)
    }
    private val frame = GoldBarFrame()

    /** [settled]: at once as it will be, without the short way there. The first step always is. The same frame every time. */
    fun step(dt: Double, look: GoldLook, width: Double, settled: Boolean = false): GoldBarFrame {
        val value = clamp(look.value)
        val follow = if (settled || time == 0.0) 1.0 else 1 - .001.pow(dt)
        heat += ((if (look.held) 1 else 0) - heat) * follow
        fast += ((if (look.fast) 1 else 0) - fast) * follow
        top += (clamp(value * (look.stops - 1) - look.peak + 1) - top) * follow
        time += dt
        frame.dots = 0
        frame.orbs = 0
        frame.metal = false
        if (width <= 36) return frame

        val left = 20.0
        val upper = 22.0
        val radius = 18.0
        val height = 36.0
        val t = time
        val knob = left + radius + value * (width - 2 * radius)
        val middle = upper + height / 2
        if (top > .02) metal(knob - left, width)

        val many = clamp(.14 + .62 * value * value + .30 * heat + .24 * top)
        val speed = .011 + .045 * heat + .085 * fast + .020 * top
        for (i in grains.indices) {
            val grain = grains[i]
            if (grain.turn > many) continue
            val near = .35 + grain.depth * .9
            grain.x += dt * speed * near * grain.pace
            if (grain.x > 1) {
                grain.x = (grain.x - 1) % 1
                grain.y = (grain.y * 7.13 + .37) % 1
            }
            val x = left + grain.x * width
            if (x > knob) continue
            val pull = clamp(1 - (knob - x) / 110)
            val strength = pull * pull * max(heat, top * .7)
            val rest = upper + 4.5 + grain.y * (height - 9) + sin(t * (.9 + grain.pace) + grain.phase) * 2.2 * near
            val y = rest + (middle - rest) * strength * .4
            val r = (.38 + .95 * grain.depth * grain.depth * grain.depth) * (1 + .35 * strength)
            val a = clamp((.38 + .6 * grain.depth) * (.70 + .30 * sin(t * 2.1 * grain.pace + grain.phase)) * (1 + .6 * strength))
            val tailed = fast > .05 && grain.depth > .35
            val bright = grain.depth > .88
            val lit = grain.depth > .74
            val n = frame.dots++
            frame.dot[n] = i
            frame.x[n] = x.toFloat()
            frame.y[n] = y.toFloat()
            frame.radius[n] = r.toFloat()
            frame.alpha[n] = a.toFloat()
            frame.halo[n] = if (lit) (r * if (bright) 5.2 else 4.0).toFloat() else 0f
            frame.haloAlpha[n] = if (lit) clamp(a * if (bright) .95 else .6).toFloat() else 0f
            frame.tail[n] = if (tailed) ((5 + 13 * near) * fast).toFloat() else 0f
            frame.tailAlpha[n] = if (tailed) (a * .5).toFloat() else 0f
        }

        val around = max(top, heat * .75)
        if (around <= .03) return frame
        val reach = 22 * (1 + .22 * heat)
        for (i in moons.indices) {
            val moon = moons[i]
            moon.angle += dt * (1.1 + 2.1 * fast + 1.1 * heat) * if (moon.outer) 1.0 else .8
            val tilt = if (moon.outer) .52 else -.42
            val dx = cos(moon.angle) * reach * 1.32
            val dy = sin(moon.angle) * reach * .44
            val x = knob + dx * cos(tilt) - dy * sin(tilt)
            val y = middle + dx * sin(tilt) + dy * cos(tilt)
            val far = hypot(x - knob, y - middle)
            // Behind the knob.
            if (far < reach + .6 && sin(moon.angle) < 0) continue
            val deep = .5 + .5 * sin(moon.angle)
            val a = around * (.35 + .6 * deep) * clamp((far - reach * .92) / 3)
            if (a < .04) continue
            val n = frame.orbs++
            frame.orb[n] = i
            frame.orbX[n] = x.toFloat()
            frame.orbY[n] = y.toFloat()
            frame.orbRadius[n] = ((.55 + .80 * moon.size) * (.65 + .5 * deep)).toFloat()
            frame.orbAlpha[n] = a.toFloat()
            frame.orbOnGold[n] = x < knob && y > upper && y < upper + height
        }
        return frame
    }

    /** Deeper toward the knob, and three lights that move on slowly. */
    private fun metal(length: Double, width: Double) {
        frame.metal = true
        for (i in 0 until MetalStops) {
            val at = i / (MetalStops - 1.0)
            val x = at * length
            val deep = .82 * at.pow(2.7) * top
            var light = 0.0
            for (k in 0..2) {
                val wave = (time * .10 + k / 3.0) % 1 * (width + 150) - 60
                val near = clamp(1 - abs(x - wave) / 84)
                light = max(light, near * near * (3 - 2 * near) * .40 * top * clamp((wave + 20) / 110))
            }
            fun mix(gold: Double, dark: Double, bright: Double): Int {
                val base = gold + (dark - gold) * deep
                return (base + (bright - base) * light).roundToInt()
            }
            frame.metalColor[i] = 0xFF shl 24 or (mix(231.0, 194.0, 255.0) shl 16) or (mix(191.0, 116.0, 231.0) shl 8) or
                mix(67.0, 2.0, 146.0)
        }
    }
}

internal data class GoldBox(val left: Double, val top: Double, val right: Double, val bottom: Double)

/** [words]: what the dust goes round, the model's name above all. [low]: where the rows above end; the dust is gone by then. */
internal class GoldPlace(val width: Double, val words: List<GoldBox>, val low: Double)

/** [tone]: 0 and 1 are the two golds, 2 the few near ones that are out of focus. */
internal class GoldHazeFrame {
    var dots = 0
    val dot = IntArray(GoldHazeDust.Motes)
    val x = FloatArray(GoldHazeDust.Motes)
    val y = FloatArray(GoldHazeDust.Motes)
    val radius = FloatArray(GoldHazeDust.Motes)
    val alpha = FloatArray(GoldHazeDust.Motes)
    val tone = IntArray(GoldHazeDust.Motes)
}

/**
 * What rises from the bar of the main page. The space is as wide as the page; the bar's top edge is 221 below its own.
 * It already floats when the page opens, as thick as [look] says: build it only once the bar's own value is known.
 */
internal class GoldHazeDust(look: GoldLook) {
    companion object {
        const val Motes = 130

        fun still(look: GoldLook, place: GoldPlace): GoldHazeFrame = GoldHazeDust(look).step(1.0 / 30, look, place, settled = true)
    }

    private class Mote(var rest: Double) {
        var on = false
        var way = 0.0
        var x = 0.0
        var height = 1.0
        var speed = 0.0
        var depth = 0.0
        var phase = 0.0
        var sway = 0.0
        var slow = 0.0
        var blink = 0.0
        var tone = 0
    }

    var time = 0.0; private set
    var heat = 0.0; private set
    private val dice = GoldDice(29)
    private val motes = List(Motes) { Mote(dice.next() * 5) }
    private val frame = GoldHazeFrame()

    init {
        val value = clamp(look.value)
        val count = wanted(value)
        for (i in motes.indices) if (i < count && dice.next() < .88) {
            begin(motes[i], value)
            motes[i].way = dice.next()
        }
    }

    private fun wanted(value: Double) = Motes * clamp(.05 + .80 * value * value + .15 * heat)

    private fun begin(mote: Mote, value: Double) {
        mote.on = true
        mote.way = 0.0
        mote.x = 18 + dice.next() * max(0.0, value * 368)
        mote.height = 26 + 190 * dice.next().pow(2.1)
        mote.speed = 8 + 12 * dice.next()
        mote.depth = dice.next()
        mote.tone = if (dice.next() > .45) 1 else 0
        mote.phase = dice.next() * 6.28
        mote.sway = 3 + 9 * dice.next()
        mote.slow = .35 + .55 * dice.next()
        mote.blink = 1.4 + 1.8 * dice.next()
    }

    /** The same frame every time. */
    fun step(dt: Double, look: GoldLook, place: GoldPlace, settled: Boolean = false): GoldHazeFrame {
        val value = clamp(look.value)
        time += dt
        heat += ((if (look.held) 1 else 0) - heat) * if (settled) 1.0 else 1 - .01.pow(dt)
        frame.dots = 0
        if (place.width <= 0) return frame
        val u = place.width / 440
        val line = 221 + 7 * u
        val count = wanted(value)
        // On a low screen it rises less.
        val room = clamp((line - place.low) / (216 * u), .2)
        for (i in motes.indices) {
            val mote = motes[i]
            if (!mote.on) {
                mote.rest -= dt
                if (mote.rest <= 0 && i < count) begin(mote, value)
                continue
            }
            mote.way += dt * mote.speed * (1 + .9 * heat) / mote.height
            if (mote.way >= 1) {
                mote.on = false
                mote.rest = dice.next() * 1.2
                continue
            }
            val up = 1 - (1 - mote.way).pow(1.5)
            val x = 18 + (mote.x + sin(time * mote.slow + mote.phase) * mote.sway * (.3 + mote.way) + mote.way * 6) * u
            val y = line - up * mote.height * u * room
            val seen = smooth(0.0, .10, mote.way) * (1 - smooth(.45, 1.0, mote.way)) * (.72 + .28 * sin(time * mote.blink + mote.phase)) *
                clear(x, y, place.words, u)
            if (seen < .01) continue
            val near = mote.depth > .93
            val n = frame.dots++
            frame.dot[n] = i
            frame.x[n] = x.toFloat()
            frame.y[n] = y.toFloat()
            frame.radius[n] = ((if (near) 4.5 + 50 * (mote.depth - .93) else 1.9 + 4.7 * (mote.depth / .93).pow(3)) * u).toFloat()
            frame.alpha[n] = (if (near) seen * .42 else seen * (.55 + .45 * mote.depth)).toFloat()
            frame.tone[n] = if (near) 2 else mote.tone
        }
        return frame
    }

    private fun clear(x: Double, y: Double, words: List<GoldBox>, u: Double): Double {
        var left = 1.0
        for (box in words) {
            val away = hypot(max(max(box.left - x, 0.0), x - box.right), max(max(box.top - y, 0.0), y - box.bottom))
            left = min(left, smooth(u, 12 * u, away))
        }
        return left
    }
}
