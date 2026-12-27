package com.pocketagentdesk.teleply

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.util.LruCache
import android.view.View
import android.webkit.*
import androidx.core.content.edit
import androidx.core.graphics.createBitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.floor
import kotlin.math.ceil
import kotlin.math.roundToInt

internal fun computeSymmetricMathPadding(contentHeightPx: Int, baselineFromTopPx: Float, fontSizePx: Float): Pair<Int, Int> {
    val axis = (baselineFromTopPx - 0.25f * fontSizePx).coerceAtLeast(0f)
    val below = (contentHeightPx - axis).coerceAtLeast(0f)
    val half = maxOf(axis, below)
    return ceil(half-axis).toInt() to ceil(half-below).toInt()
}

internal class MathCrashGuard(private val read: (String) -> String?, private val write: (String, String?) -> Unit, private val appVersion: String) {
    private var runtimeDisabled = false
    fun initCheck() {
        if (read("inflight_version") == appVersion) {
            write("disabled_version", appVersion)
            endRender()
        }
    }
    fun isDisabled() = runtimeDisabled || read("disabled_version") == appVersion
    fun markRuntimeFailed() { runtimeDisabled = true; endRender() }
    fun beginRender() = write("inflight_version", appVersion)
    fun endRender() = write("inflight_version", null)
}

internal data class ScaledMathBox(val leftPx: Int, val topPx: Int, val widthPx: Int, val heightPx: Int, val baselinePx: Float, val fontSizePx: Float)

internal fun scaleMathBox(cssLeft: Double, cssTop: Double, cssWidth: Double, cssHeight: Double, cssBaseline: Double, cssFontSize: Float, dpr: Float): ScaledMathBox {
    val scale = dpr.coerceAtLeast(1f).toDouble()
    val leftPx = floor(cssLeft * scale).toInt()
    val topPx = floor(cssTop * scale).toInt()
    return ScaledMathBox(
        leftPx, topPx,
        ceil((cssLeft + cssWidth) * scale).toInt() - leftPx,
        ceil((cssTop + cssHeight) * scale).toInt() - topPx,
        ((cssTop + cssBaseline) * scale - topPx).toFloat(), (cssFontSize * scale).toFloat()
    )
}

internal sealed class FormulaMeasureResult {
    data class Ok(val left: Double, val top: Double, val width: Double, val height: Double, val baseline: Double, val dpr: Float) : FormulaMeasureResult()
    data object SyntaxError : FormulaMeasureResult()
    data object EngineError : FormulaMeasureResult()
}

internal fun parseFormulaMeasure(evalResult: String): FormulaMeasureResult = runCatching {
    val obj = JSONObject(JSONArray("[$evalResult]").getString(0))
    if (!obj.optBoolean("ok")) FormulaMeasureResult.SyntaxError
    else FormulaMeasureResult.Ok(
        obj.getDouble("left"), obj.getDouble("top"),
        obj.getDouble("width"), obj.getDouble("height"), obj.getDouble("baseline"),
        obj.optDouble("dpr", 1.0).toFloat()
    )
}.getOrDefault(FormulaMeasureResult.EngineError)

internal data class MathRenderKey(val tex: String, val display: Boolean, val fontSizeCssTenths: Int, val densityTenths: Int, val dark: Boolean)
internal data class MathRenderedBitmap(val bitmap: Bitmap, val widthPx: Int, val heightPx: Int)

private const val origin = "https://math.teleply.invalid/"
private val asset = Regex("""katex/(?:katex\.min\.(?:js|css)|fonts/[A-Za-z0-9_-]+\.woff2)""")

internal fun mathAssetPath(url: String): String? =
    if (url.startsWith(origin)) url.removePrefix(origin).takeIf(asset::matches) else null

// This process-wide WebView is always constructed with the application context.
@SuppressLint("StaticFieldLeak")
internal object MathRenderEngine {
    // Retain at most 64 small images, fewer for large display equations.
    private val cache = object : LruCache<MathRenderKey, MathRenderedBitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: MathRenderKey, value: MathRenderedBitmap) =
            maxOf(256 * 1024, value.bitmap.allocationByteCount)
    }
    private val syntaxErrors = LruCache<MathRenderKey, Boolean>(64)
    private sealed interface CaptureResult {
        data class Rendered(val image: MathRenderedBitmap) : CaptureResult
        data object Blank : CaptureResult
        data object SyntaxError : CaptureResult
    }

    private const val VIEW_W = 4096
    private const val VIEW_H = 2048
    private const val FRAME_WAIT_MS = 1500L
    internal var frameWaitTimeouts = 0
        private set

    private fun exact(px: Int) = View.MeasureSpec.makeMeasureSpec(px, View.MeasureSpec.EXACTLY)

    private val mutex = Mutex()
    var disabled by mutableStateOf(false)
        private set
    private var guard: MathCrashGuard? = null
    private var web: WebView? = null
    private var loaded = CompletableDeferred<Unit>()
    private const val html = """<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; base-uri 'none'; form-action 'none'">
<link rel="stylesheet" href="katex/katex.min.css"><script src="katex/katex.min.js"></script>
<style>*{box-sizing:border-box}body{margin:0}#box{position:absolute;left:32px;top:32px;display:inline-block;white-space:nowrap}.katex-display{display:inline-block;margin:0}#base{display:inline-block;width:0;height:0}</style>
<span id="box"><span id="math"></span><span id="base"></span></span>
<script src="render.js"></script>"""
    private const val script = """
window.renderFormula=function(tex,display,fontSizeCss,colorHex){
 const box=document.getElementById('box'), math=document.getElementById('math');
 box.style.fontSize=fontSizeCss+'px'; box.style.color=colorHex;
 try {
   katex.render(tex,math,{displayMode:display,throwOnError:true,trust:false,maxSize:100,maxExpand:1000});
 } catch (e) {
   return JSON.stringify({ok:false});
 }
 const r0=box.getBoundingClientRect();
 let l=r0.left, t=r0.top, r=r0.right, b=r0.bottom;
 const walk=function(el,cl,ct,cr,cb){
   for (const c of el.children) {
     const q=c.getBoundingClientRect();
     const il=Math.max(q.left,cl), it=Math.max(q.top,ct), ir=Math.min(q.right,cr), ib=Math.min(q.bottom,cb);
     if (ir>il && ib>it) { l=Math.min(l,il); t=Math.min(t,it); r=Math.max(r,ir); b=Math.max(b,ib); }
     const s=getComputedStyle(c);
     if (s.overflowX!=='visible' || s.overflowY!=='visible') walk(c,Math.max(cl,q.left),Math.max(ct,q.top),Math.min(cr,q.right),Math.min(cb,q.bottom));
     else walk(c,cl,ct,cr,cb);
   }
 };
 walk(math,-1e9,-1e9,1e9,1e9);
 const m=Math.max(2,0.2*fontSizeCss);
 l=Math.floor(l-m); t=Math.floor(t-m); r=Math.ceil(r+m); b=Math.ceil(b+m);
 const base=document.getElementById('base').getBoundingClientRect().top;
 return JSON.stringify({ok:true,left:l,top:t,width:r-l,height:b-t,baseline:base-t,dpr:window.devicePixelRatio||1});
};
window.teleplyFrame=0;
window.waitFrame=function(){
 window.teleplyFrame=0;
 requestAnimationFrame(function(){ requestAnimationFrame(function(){ window.teleplyFrame=1; }); });
 return 1;
};
"""

    private fun disable(safety: MathCrashGuard) {
        disabled = true
        safety.markRuntimeFailed()
        cache.evictAll()
        web?.destroy()
        web = null
    }

    private fun prefsGuard(ctx: Context): MathCrashGuard {
        val prefs = ctx.getSharedPreferences("teleply_math_guard", Context.MODE_PRIVATE)
        return MathCrashGuard({ prefs.getString(it, null) }, { k,v -> prefs.edit(commit = true) { putString(k,v) } },
            BuildConfig.VERSION_CODE.toString()).also { it.initCheck() }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private suspend fun page(ctx: Context, safety: MathCrashGuard): WebView {
        web?.let { loaded.await(); return it }
        val ready = CompletableDeferred<Unit>().also { loaded = it }
        val view = WebView(ctx)
        web = view
        view.setLayerType(View.LAYER_TYPE_SOFTWARE, null)
        view.setBackgroundColor(android.graphics.Color.TRANSPARENT)
        view.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            javaScriptCanOpenWindowsAutomatically = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(false)
            setGeolocationEnabled(false)
            textZoom = 100
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

            override fun shouldInterceptRequest(v: WebView, request: WebResourceRequest): WebResourceResponse {
                val url = request.url.toString()
                if (url == origin+"math.html") return WebResourceResponse("text/html","utf-8",html.byteInputStream())
                if (url == origin+"render.js") return WebResourceResponse("application/javascript","utf-8",script.byteInputStream())
                val path = mathAssetPath(url)
                if (path != null) {
                    val mime = when (path.substringAfterLast('.')) { "js" -> "application/javascript"; "css" -> "text/css"; else -> "font/woff2" }
                    val stream = runCatching { ctx.assets.open(path) }.getOrNull()
                    if (stream != null) return WebResourceResponse(mime,null,stream)
                }
                return WebResourceResponse("text/plain","utf-8",404,"Not Found",emptyMap(),"".byteInputStream())
            }
            override fun onPageFinished(v: WebView, url: String) { if (url == origin+"math.html") ready.complete(Unit) }
            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                disable(safety)
                ready.completeExceptionally(IllegalStateException("WebView"))
                return true
            }
        }
        view.measure(exact(VIEW_W), exact(VIEW_H))
        view.layout(0, 0, VIEW_W, VIEW_H)
        view.loadUrl(origin+"math.html")
        ready.await()
        check(view.eval("typeof window.katex === 'object' && typeof window.renderFormula === 'function'") == "true")
        return view
    }

    private suspend fun WebView.eval(script: String): String {
        val result = CompletableDeferred<String>()
        evaluateJavascript(script) { result.complete(it ?: "null") }
        return result.await()
    }

    private suspend fun waitFrame(view: WebView): Boolean {
        val deadline = SystemClock.uptimeMillis() + FRAME_WAIT_MS
        view.eval("window.waitFrame()")
        while (SystemClock.uptimeMillis() < deadline) {
            delay(16)
            if (view.eval("window.teleplyFrame===1") == "true") return true
        }
        return false
    }

    private fun hasInk(bitmap: Bitmap): Boolean {
        val row = IntArray(bitmap.width)
        for (y in 0 until bitmap.height) {
            bitmap.getPixels(row, 0, bitmap.width, 0, y, bitmap.width, 1)
            if (row.any { (it ushr 24) != 0 }) return true
        }
        return false
    }

    private suspend fun capture(ctx: Context, safety: MathCrashGuard, key: MathRenderKey): CaptureResult {
        val view = page(ctx, safety)
        val cssFontSize = key.fontSizeCssTenths / 10f
        val args = JSONArray().put(key.tex).put(key.display).put(cssFontSize.toDouble()).put(if (key.dark) "#eeeeee" else "#222222")
        val render = "window.renderFormula.apply(null,$args)"
        suspend fun measure(): FormulaMeasureResult.Ok? = when (val result = parseFormulaMeasure(view.eval(render))) {
            is FormulaMeasureResult.Ok -> result
            FormulaMeasureResult.SyntaxError -> null
            FormulaMeasureResult.EngineError -> error("Invalid WebView measurement")
        }
        measure() ?: return CaptureResult.SyntaxError
        while (view.eval("document.fonts.status === 'loaded'") != "true") delay(16)
        val measured = measure() ?: return CaptureResult.SyntaxError
        val box = scaleMathBox(measured.left, measured.top, measured.width, measured.height, measured.baseline, cssFontSize, measured.dpr)
        val width = box.widthPx
        val height = box.heightPx
        if (box.leftPx < 0 || box.topPx < 0 || box.leftPx + width > VIEW_W || box.topPx + height > VIEW_H) {
            return CaptureResult.SyntaxError
        }
        val (top,bottom) = if (key.display) 0 to 0 else computeSymmetricMathPadding(height, box.baselinePx, box.fontSizePx)
        val totalHeight = height + top + bottom
        if (width !in 1..16384 || totalHeight !in 1..16384 || width.toLong() * totalHeight > 4_000_000) {
            return CaptureResult.SyntaxError
        }
        val bitmap = createBitmap(width, totalHeight, Bitmap.Config.ARGB_8888)
        repeat(2) {
            if (!waitFrame(view)) frameWaitTimeouts++
            bitmap.eraseColor(android.graphics.Color.TRANSPARENT)
            val canvas = Canvas(bitmap)
            canvas.translate(-box.leftPx.toFloat(), (top - box.topPx).toFloat())
            view.draw(canvas)
            if (hasInk(bitmap)) return CaptureResult.Rendered(MathRenderedBitmap(bitmap, width, totalHeight))
        }
        bitmap.recycle()
        return CaptureResult.Blank
    }

    suspend fun render(ctx: Context, key: MathRenderKey): MathRenderedBitmap? = withContext(Dispatchers.Main.immediate) {
        mutex.withLock {
            val safety = guard ?: prefsGuard(ctx).also { guard = it }
            if (safety.isDisabled()) {
                disabled = true
                return@withLock null
            }
            if (syntaxErrors.get(key) == true) return@withLock null
            cache.get(key)?.let { return@withLock it }
            safety.beginRender()
            try {
                val result = withTimeoutOrNull(10_000) {
                    capture(ctx.applicationContext, safety, key)
                }
                when (result) {
                    is CaptureResult.Rendered -> result.image.also { cache.put(key, it) }
                    CaptureResult.SyntaxError -> {
                        syntaxErrors.put(key, true)
                        null
                    }
                    CaptureResult.Blank -> null
                    null -> {
                        disable(safety)
                        null
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                disable(safety)
                null
            } finally {
                safety.endRender()
            }
        }
    }
}

@Composable
private fun formula(slot: MathSlot, style: TextStyle): MathRenderedBitmap? {
    if (MathRenderEngine.disabled) return null
    val context = LocalContext.current.applicationContext
    val density = LocalDensity.current
    val key = MathRenderKey(
        slot.tex, slot.display,
        fontSizeCssTenths = (style.fontSize.value * density.fontScale * 10f).roundToInt(),
        densityTenths = (density.density * 10f).roundToInt(),
        // Sent messages can have a light foreground even in the light theme.
        dark = LocalContentColor.current.luminance() > 0.5f
    )
    return key(key) { produceState<MathRenderedBitmap?>(null,key) { value = MathRenderEngine.render(context,key) }.value }
}

@Composable
internal fun MathBlockView(slot: MathSlot, style: TextStyle, modifier: Modifier = Modifier) {
    val result = formula(slot,style)
    if (result == null) Text(slot.raw, modifier, style = style.copy(fontFamily = FontFamily.Monospace))
    else Box(modifier.fillMaxWidth(),contentAlignment = Alignment.Center) {
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            with(LocalDensity.current) {
                Image(result.bitmap.asImageBitmap(),slot.raw,Modifier.size(result.widthPx.toDp(),result.heightPx.toDp()))
            }
        }
    }
}

@Composable
internal fun rememberInlineMathContent(inlineMath: Map<String, MathSlot>, style: TextStyle): Map<String, InlineTextContent> = buildMap {
    for ((id,slot) in inlineMath) {
        val result = key(id) { formula(slot,style) } ?: continue
        val placeholder = with(LocalDensity.current) {
            Placeholder(result.widthPx.toSp(),result.heightPx.toSp(),PlaceholderVerticalAlign.TextCenter)
        }
        put(id,InlineTextContent(placeholder) { Image(result.bitmap.asImageBitmap(),slot.raw,Modifier.fillMaxSize()) })
    }
}
