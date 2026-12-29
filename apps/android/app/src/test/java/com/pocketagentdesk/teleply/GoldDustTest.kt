package com.pocketagentdesk.teleply

import kotlin.math.abs
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The dust of the gold bar is the draft's, dot for dot: same dice, same paths, same light (gold-dust.json, written by dust.js). */
class GoldDustTest {
    private val file = JSONObject(javaClass.getResource("/gold-dust.json")!!.readText())
    private val dt = file.getDouble("DT")

    private fun JSONArray.all() = (0 until length()).map { getJSONObject(it) }
    private fun JSONArray.numbers() = (0 until length()).map { getDouble(it) }
    private fun JSONArray.lines() = (0 until length()).map { getJSONArray(it).numbers() }

    /** Every assistant's highest level is the top; Codex has 一直做 behind it. */
    private fun look(out: JSONObject) = out.getJSONObject("look").let {
        val stops = it.getInt("of")
        GoldLook(it.getDouble("v"), stops, if (stops >= 7) 5 else stops - 1, it.getBoolean("held"), it.getBoolean("fast"))
    }

    private fun dots(f: GoldBarFrame) = List(f.dots) { i -> listOf(f.dot[i], f.x[i], f.y[i], f.radius[i], f.alpha[i], f.halo[i],
        f.haloAlpha[i], f.tail[i], f.tailAlpha[i]).map(Number::toDouble) }
    private fun orbs(f: GoldBarFrame) = List(f.orbs) { i -> listOf(f.orb[i], f.orbX[i], f.orbY[i], f.orbRadius[i], f.orbAlpha[i],
        if (f.orbOnGold[i]) 1 else 0).map(Number::toDouble) }
    private fun metal(f: GoldBarFrame) = if (!f.metal) emptyList() else List(f.metalAt.size) { i ->
        val c = f.metalColor[i]
        assertEquals("opaque", 0xFF, c ushr 24)
        listOf(f.metalAt[i], c shr 16 and 0xFF, c shr 8 and 0xFF, c and 0xFF).map(Number::toDouble)
    }

    /** The same rows in the same order, every number within a ten-thousandth. */
    private fun same(mine: List<List<Double>>, draft: JSONArray, what: String) {
        val rows = draft.lines()
        assertEquals(what, rows.size, mine.size)
        for ((a, b) in mine.zip(rows))
            assertTrue("$what: $a instead of $b", a.size == b.size && a.indices.all { abs(a[it] - b[it]) <= 1e-4 })
    }

    @Test fun theBarDrawsWhatTheDraftDraws() {
        for (bar in file.getJSONArray("bars").all()) {
            val dust = GoldBarDust()
            bar.getJSONArray("out").all().forEachIndexed { at, out ->
                val what = "${bar.getString("name")} $at"
                var frame = GoldBarFrame()
                if (out.getBoolean("still")) frame = GoldBarDust.still(look(out), file.getDouble("W"))
                else {
                    repeat(out.getInt("steps")) { frame = dust.step(dt, look(out), file.getDouble("W")) }
                    assertEquals(what, out.getDouble("t"), dust.time, 1e-4)
                    assertEquals(what, out.getDouble("heat"), dust.heat, 1e-4)
                    assertEquals(what, out.getDouble("fast"), dust.fast, 1e-4)
                    assertEquals(what, out.getDouble("top"), dust.top, 1e-4)
                }
                same(dots(frame), out.getJSONArray("dots"), "$what dots")
                same(orbs(frame), out.getJSONArray("orbs"), "$what orbs")
                same(metal(frame), out.getJSONArray("metal"), "$what metal")
            }
        }
    }

    @Test fun theHazeDrawsWhatTheDraftDraws() {
        for (haze in file.getJSONArray("hazes").all()) {
            val place = GoldPlace(440.0, haze.getJSONArray("words").lines().map { GoldBox(it[0], it[1], it[2], it[3]) }, haze.getDouble("low"))
            val steps = haze.getJSONArray("out").all()
            val dust = GoldHazeDust(look(steps.first()))
            steps.forEachIndexed { at, out ->
                val what = "${haze.getString("name")} $at"
                var frame = GoldHazeFrame()
                if (out.getBoolean("still")) frame = GoldHazeDust.still(look(out), place)
                else {
                    repeat(out.getInt("steps")) { frame = dust.step(dt, look(out), place) }
                    assertEquals(what, out.getDouble("t"), dust.time, 1e-4)
                    assertEquals(what, out.getDouble("heat"), dust.heat, 1e-4)
                }
                same(List(frame.dots) { i -> listOf(frame.dot[i], frame.x[i], frame.y[i], frame.radius[i], frame.alpha[i], frame.tone[i])
                    .map(Number::toDouble) }, out.getJSONArray("dots"), what)
            }
        }
    }

    /** Nothing may come out broken when a frame is late, the page is small or the bar has not said yet where it stands. */
    @Test fun oddFramesStayInBounds() {
        val dust = GoldBarDust()
        for ((time, value) in listOf(0.0 to 0.0, 5.0 to 1.0, .016 to -1.0, .016 to 2.0, .016 to Double.NaN)) {
            val f = dust.step(time, GoldLook(value, 3, 2, held = true, fast = true), 300.0)
            for (i in 0 until f.dots) assertTrue(f.x[i] in 20f..320f && f.alpha[i] in 0f..1f && f.y[i] > 0 && f.y[i] < 80)
        }
        val empty = dust.step(.016, GoldLook(1.0, 1, 0, held = false, fast = false), 0.0)
        assertTrue(empty.dots == 0 && empty.orbs == 0 && !empty.metal)
        val look = GoldLook(1.0, 3, 2, held = false, fast = false)
        assertEquals(0, GoldHazeDust(look).step(.016, look, GoldPlace(0.0, emptyList(), 0.0)).dots)
    }
}
