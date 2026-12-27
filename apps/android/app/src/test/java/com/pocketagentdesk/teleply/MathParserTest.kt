package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class MathParserTest {
    @Test fun scaleMathBoxConvertsCssPixelsByDevicePixelRatio() {
        assertEquals(ScaledMathBox(82, 79, 207, 83, 58.15625f, 42f), scaleMathBox(31.5, 30.25, 78.4, 31.2, 22.0, 16f, 2.625f))
        assertEquals(ScaledMathBox(31, 30, 79, 32, 22.25f, 16f), scaleMathBox(31.5, 30.25, 78.4, 31.2, 22.0, 16f, 0f))
    }

    @Test fun parseFormulaMeasureDistinguishesSyntaxErrorFromEngineError() {
        val measured = """"{\"ok\":true,\"left\":31,\"top\":30,\"width\":60.5,\"height\":22,\"baseline\":16.25,\"dpr\":3}""""
        assertEquals(FormulaMeasureResult.Ok(31.0, 30.0, 60.5, 22.0, 16.25, 3f), parseFormulaMeasure(measured))
        val oldFormat = """"{\"ok\":true,\"width\":60.5,\"height\":22,\"baseline\":16.25,\"dpr\":3}""""
        assertEquals(FormulaMeasureResult.EngineError, parseFormulaMeasure(oldFormat))
        assertEquals(FormulaMeasureResult.SyntaxError, parseFormulaMeasure(""""{\"ok\":false}""""))
        assertEquals(FormulaMeasureResult.EngineError, parseFormulaMeasure("null"))
        assertEquals(FormulaMeasureResult.EngineError, parseFormulaMeasure("malformed"))
    }

    @Test fun symmetricMathPaddingCentersAxisAtQuarterEmAboveBaseline() {
        for (baseline in listOf(5f, 17.3f, 24f)) {
            val (top,bottom) = computeSymmetricMathPadding(30,baseline,16f)
            val axis = baseline - 4f
            assertTrue(kotlin.math.abs(top + axis - (30-axis+bottom)) <= 1f)
        }
    }

    @Test fun crashGuardDisablesCurrentVersionWhenInflightMarkerRemains() {
        val prefs = mutableMapOf<String,String?>()
        fun boot(version: String) = MathCrashGuard(prefs::get, prefs::set, version).also { it.initCheck() }
        boot("1").beginRender()
        assertTrue(boot("1").isDisabled())
        val updated = boot("2")
        assertFalse(updated.isDisabled())
        updated.markRuntimeFailed()
        assertTrue(updated.isDisabled())
        assertFalse(boot("2").isDisabled())
    }

    @Test fun webViewOnlyServesBundledMathAssetsAtTheExactOrigin() {
        val origin = "https://math.teleply.invalid/"
        for (path in listOf("katex/katex.min.js", "katex/katex.min.css", "katex/fonts/KaTeX_Main-Regular.woff2")) {
            assertEquals(path, mathAssetPath(origin + path))
        }
        for (url in listOf(
            "file:///android_asset/katex/katex.min.js", "content://provider/katex/katex.min.js",
            "https://math.teleply.invalid.example/katex/katex.min.css", "https://other.invalid/katex/katex.min.js",
            origin + "katex/fonts/../katex.min.js", origin + "katex/fonts/%2e%2e/other.woff2",
            origin + "katex/katex.min.js?q=1", origin + "katex/fonts/test.html", origin + "viewer/code.js"
        )) assertNull(url, mathAssetPath(url))
    }

    @Test fun completedAndCancelledRendersLeaveNoCrashMarker() {
        val prefs = mutableMapOf<String,String?>()
        fun boot() = MathCrashGuard(prefs::get, prefs::set, "1").also { it.initCheck() }
        boot().apply { beginRender(); endRender() }
        assertFalse(boot().isDisabled())
    }

    @Test fun veryLongFormulasAndCodeStayLiteral() {
        val large = "x+".repeat(2100)
        for (source in listOf("\\($large\\)", "$$${large}$$", "~~~sh\necho \$x$\n~~~", "foo\\(x\\)", "\\$5 and $10")) {
            assertEquals(ExtractedMath(source, emptyList()), extractMath(source))
        }
    }

    @Test fun matchesAllSharedMathCases() {
        fun check(source: String, vararg expected: MathSlot) {
            val parsed = extractMath(source)
            assertEquals(source, expected.toList(), parsed.slots)
            if (expected.isEmpty()) assertEquals(source, source, parsed.text)
        }
        fun inline(tex: String, raw: String = "$"+tex+"$", id: Int = 0) = MathSlot(id, tex, false, false, raw)
        fun block(tex: String, raw: String, standalone: Boolean = true) = MathSlot(0, tex, true, standalone, raw)
        check("质能方程 \$E=mc^2$ 很有名", inline("E=mc^2"))
        check("$$\\int_0^1 x\\,dx$$", block("\\int_0^1 x\\,dx", "$$\\int_0^1 x\\,dx$$"))
        check("\\[a^2+b^2=c^2\\]", block("a^2+b^2=c^2", "\\[a^2+b^2=c^2\\]"))
        check("其中 \\(x>0\\) 成立", inline("x>0", "\\(x>0\\)"))
        check("一共 $5 和 $10")
        check("价格 $1,000.50")
        check("行内代码 `\$x$` 不认")
        check("```\n$\$y$$\n```")
        check("只有一个 $ 符号")
        check("$$\na=b\n$$", block("a=b", "$$\na=b\n$$"))
        check("前 \$a$ 中 \$b$ 后", inline("a"), inline("b", id = 1))
        check("\\$5 转义")
        check("$$ $$")
        check("**粗体 \$x$**", inline("x"))
        check("**价格 $5**")
        check("> $\$x+1=2$$", block("x+1=2", "$\$x+1=2$$", false))
        check("\\[a+b 未闭合")
        check("\\(a+b 未闭合")
    }
}
