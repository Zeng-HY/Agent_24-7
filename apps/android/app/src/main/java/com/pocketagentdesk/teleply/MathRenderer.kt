package com.pocketagentdesk.teleply

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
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
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.ceil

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

internal data class MathRenderKey(val tex: String, val display: Boolean, val fontSizePx: Int, val dark: Boolean)
internal data class MathRenderedBitmap(val bitmap: Bitmap, val widthPx: Int, val heightPx: Int)

// This process-wide WebView is always constructed with the application context.
@SuppressLint("StaticFieldLeak")
internal object MathRenderEngine {
    private val cache = LruCache<MathRenderKey, MathRenderedBitmap>(64)
    private val mutex = Mutex()
    var disabled by mutableStateOf(false)
        private set
    private var guard: MathCrashGuard? = null
    private var web: WebView? = null
    private var loaded = CompletableDeferred<Unit>()
    private const val origin = "https://math.teleply.invalid/"
    private val asset = Regex("""katex/(?:katex\.min\.(?:js|css)|fonts/[A-Za-z0-9_-]+\.woff2)""")
    private const val html = """<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="katex/katex.min.css"><script src="katex/katex.min.js"></script>
<style>*{box-sizing:border-box}body{margin:0}#box{display:inline-block;white-space:nowrap;padding:2px}.katex-display{display:inline-block;margin:0}#base{display:inline-block;width:0;height:0}</style>
<span id="box"><span id="math"></span><span id="base"></span></span>
<script>
window.renderFormula=function(tex,display,fontSizePx,colorHex){
 const box=document.getElementById('box');
 box.style.fontSize=fontSizePx+'px'; box.style.color=colorHex;
 katex.render(tex,document.getElementById('math'),{displayMode:display,throwOnError:true,trust:false});
 const rect=box.getBoundingClientRect();
 return JSON.stringify({ok:true,width:rect.width,height:rect.height,baseline:document.getElementById('base').getBoundingClientRect().top-rect.top});
}
</script>"""

    private fun disable(safety: MathCrashGuard) {
        disabled = true
        safety.markRuntimeFailed()
        cache.evictAll()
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
        view.setInitialScale(100)
        view.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            setSupportMultipleWindows(false)
            setGeolocationEnabled(false)
            textZoom = 100
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(v: WebView, request: WebResourceRequest): WebResourceResponse {
                val url = request.url.toString()
                val path = url.removePrefix(origin)
                if (url == origin+"math.html") return WebResourceResponse("text/html","utf-8",html.byteInputStream())
                if (url.startsWith(origin) && asset.matches(path)) {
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
                web = null
                v.destroy()
                return true
            }
        }
        view.loadUrl(origin+"math.html")
        ready.await()
        return view
    }

    private suspend fun WebView.eval(script: String): String {
        val result = CompletableDeferred<String>()
        evaluateJavascript(script) { result.complete(it ?: "null") }
        return result.await()
    }

    private suspend fun capture(ctx: Context, safety: MathCrashGuard, key: MathRenderKey): MathRenderedBitmap {
        val view = page(ctx, safety)
        val args = JSONArray().put(key.tex).put(key.display).put(key.fontSizePx).put(if (key.dark) "#eeeeee" else "#222222")
        val render = "window.renderFormula.apply(null,$args)"
        view.eval(render)
        while (view.eval("document.fonts.status === 'loaded'") != "true") delay(16)
        val json = JSONArray("["+view.eval(render)+"]").getString(0)
        val size = JSONObject(json)
        check(size.getBoolean("ok"))
        val width = ceil(size.getDouble("width")).toInt()
        val height = ceil(size.getDouble("height")).toInt()
        val (top,bottom) = if (key.display) 0 to 0 else computeSymmetricMathPadding(height,size.getDouble("baseline").toFloat(),key.fontSizePx.toFloat())
        val totalHeight = height + top + bottom
        require(width in 1..16384 && totalHeight in 1..16384 && width.toLong()*totalHeight <= 4_000_000)
        fun exact(px: Int) = View.MeasureSpec.makeMeasureSpec(px, View.MeasureSpec.EXACTLY)
        view.measure(exact(width),exact(height))
        view.layout(0,0,width,height)
        view.eval("document.body.offsetHeight")
        val bitmap = createBitmap(width,totalHeight,Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.translate(0f,top.toFloat())
        view.draw(canvas)
        return MathRenderedBitmap(bitmap,width,totalHeight)
    }

    suspend fun render(ctx: Context, key: MathRenderKey): MathRenderedBitmap? = withContext(Dispatchers.Main.immediate) {
        mutex.withLock {
            val safety = guard ?: prefsGuard(ctx).also { guard = it }
            if (safety.isDisabled()) return@withLock null
            cache.get(key)?.let { return@withLock it }
            safety.beginRender()
            try {
                withTimeoutOrNull(5000) { capture(ctx.applicationContext,safety,key) }?.also { cache.put(key,it) }
                    ?: run { disable(safety); null }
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
    val key = MathRenderKey(slot.tex,slot.display,with(LocalDensity.current) { style.fontSize.roundToPx() },LocalTeleply.current.dark)
    return key(key) { produceState<MathRenderedBitmap?>(null,key) { value = MathRenderEngine.render(context,key) }.value }
}

@Composable
internal fun MathBlockView(slot: MathSlot, style: TextStyle, modifier: Modifier = Modifier) {
    val result = formula(slot,style)
    if (result == null) Text(slot.raw, modifier, style = style.copy(fontFamily = FontFamily.Monospace))
    else Box(modifier.fillMaxWidth(),contentAlignment = Alignment.Center) {
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            with(LocalDensity.current) {
                Image(result.bitmap.asImageBitmap(),"数学公式",Modifier.size(result.widthPx.toDp(),result.heightPx.toDp()))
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
