package com.pocketagentdesk.teleply

import android.graphics.Bitmap
import android.graphics.Color
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import kotlin.math.roundToInt
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class MathRenderDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun render(tex: String, display: Boolean) = runBlocking {
        val metrics = context.resources.displayMetrics
        val key = MathRenderKey(tex, display, 160, (metrics.density * 10).roundToInt(), false)
        withTimeout(20_000) { MathRenderEngine.render(context, key) }
    }

    private fun checkBitmap(tex: String, display: Boolean, name: String) {
        val bitmap = requireNotNull(render(tex, display)) { "No bitmap for $tex" }.bitmap
        val directory = File(requireNotNull(context.getExternalFilesDir(null)), "math")
        directory.mkdirs()
        File(directory, "$name.png").outputStream().use {
            assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
        }
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        val opaque = pixels.count { Color.alpha(it) == 255 }
        Log.i("MathRenderTest", "$name width=${bitmap.width} height=${bitmap.height} opaque=$opaque")
        assertTrue(bitmap.width >= 8 && bitmap.height >= 8)
        assertTrue("opaque=$opaque", opaque >= 20)
    }

    @Test fun inlineEquation() = checkBitmap("E=mc^2", false, "inline")
    @Test fun fraction() = checkBitmap("\\frac{a}{b}+\\sqrt{x}", true, "fraction")
    @Test fun integral() = checkBitmap("\\int_0^1 x^2\\,dx", true, "integral")

    @Test fun malformedFallsBack() {
        assertNull(render("\\frac{", true))
        assertFalse("Render engine disabled", MathRenderEngine.disabled)
    }
}
