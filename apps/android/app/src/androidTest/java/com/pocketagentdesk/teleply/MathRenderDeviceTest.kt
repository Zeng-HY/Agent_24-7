package com.pocketagentdesk.teleply

import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import kotlin.math.roundToInt
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters

@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class MathRenderDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    private companion object {
        var first = true
    }

    private fun render(tex: String, display: Boolean, sizeTenths: Int) = runBlocking {
        val metrics = context.resources.displayMetrics
        val key = MathRenderKey(tex, display, sizeTenths, (metrics.density * 10).roundToInt(), false)
        withTimeout(20_000) { MathRenderEngine.render(context, key) }
    }

    private fun check(name: String, tex: String, display: Boolean, sizeTenths: Int) {
        val limit = if (first) 10_000L else 3_000L
        first = false
        val start = SystemClock.uptimeMillis()
        val result = render(tex, display, sizeTenths)
        val ms = SystemClock.uptimeMillis() - start
        val bitmap = requireNotNull(result) { "No bitmap for $name-$sizeTenths after $ms ms" }.bitmap
        val directory = File(requireNotNull(context.getExternalFilesDir(null)), "math")
        directory.mkdirs()
        File(directory, "$name-$sizeTenths.png").outputStream().use {
            assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
        }
        val width = bitmap.width
        val height = bitmap.height
        val row = IntArray(width)
        var opaque = 0
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        for (y in 0 until height) {
            bitmap.getPixels(row, 0, width, 0, y, width, 1)
            for (x in row.indices) {
                val alpha = row[x] ushr 24
                if (alpha == 255) opaque++
                if (alpha > 0) {
                    minX = minOf(minX, x)
                    maxX = maxOf(maxX, x)
                    minY = minOf(minY, y)
                    maxY = y
                }
            }
        }
        val edge = minX == 0 || minY == 0 || maxX == width - 1 || maxY == height - 1
        Log.i("MathRenderTest", "$name-$sizeTenths width=$width height=$height opaque=$opaque " +
            "ink=$minX,$minY,$maxX,$maxY edge=$edge ms=$ms frameWaitTimeouts=" + MathRenderEngine.frameWaitTimeouts)
        assertTrue(width >= 8 && height >= 8)
        assertTrue("opaque=$opaque", opaque >= 20)
        assertFalse("Ink at edge", edge)
        assertTrue("render took $ms ms", ms <= limit)
    }

    @Test fun a_cleanBitmapsInBothOrders() {
        val formulas = listOf(
            Triple("fraction", "\\frac{a}{b}+\\sqrt{x}", true),
            Triple("inline", "E=mc^2", false),
            Triple("integral", "\\int_0^1 x^2\\,dx", true),
            Triple("power", "f(x)=x^{2^{3}}", false)
        )
        for ((name, tex, display) in formulas) check(name, tex, display, 160)
        for ((name, tex, display) in formulas.reversed()) check(name, tex, display, 200)
    }

    @Test fun b_malformedFallsBack() {
        assertNull(render("\\frac{", true, 160))
        assertFalse(MathRenderEngine.disabled)
    }

    @Test fun c_wideFormulaRenders() = check("wide", (1..20).joinToString("+") { "a_{$it}" }, true, 160)

    @Test fun d_oversizeFallsBack() {
        assertNull(render((1..300).joinToString("+") { "a_{$it}" }, true, 200))
        assertFalse(MathRenderEngine.disabled)
    }
}
