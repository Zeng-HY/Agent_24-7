package com.pocketagentdesk.teleply

import android.annotation.SuppressLint
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayInputStream

/** The host the code page's own files are served from: this app's assets and the one text, nothing else. */
const val ViewerHost = "viewer.teleply.invalid"

/**
 * 代码页 (file-preview design §6.2, last paragraph): highlight.js 11.12.0 in this app's `assets/viewer`, with line
 * numbers, wrap, find, copy and the line the answer named. It loads nothing but those assets and the text handed over
 * by this app; no network, no cookie, no bridge. Past 200 KB the text shows without highlighting, and a cut text says
 * what part of it is here.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun CodeView(text: String, file: org.json.JSONObject, dark: Boolean, modifier: Modifier = Modifier, paging: TextPagingState = TextPagingState()) {
    if (!webPreviewReady(modifier)) return
    val lang = codeLanguage(file.string("lang"), file.string("name"))
    val line = file.optInt("line")
    val total = file.optLong("total_size")
    val shown = remember(text) { text.toByteArray().size.toLong() }
    val truncated = file.optBoolean("truncated")
    val query = buildString {
        append("dark=").append(if (dark) "1" else "0")
        append("&lang=").append(java.net.URLEncoder.encode(lang, "UTF-8"))
        append("&line=").append(line)
        if (paging.active) append("&paged=1") else if (truncated) {
            append("&truncated=1")
            append("&size=").append(shown)
            append("&total=").append(if (total > 0) total else shown)
        }
    }
    val viewerKey = if (paging.active) "${file.string("id")}:${file.string("v")}:${paging.sessionId}:$dark" else "$text:$dark"
    key(viewerKey) {
        val latestChunks = remember { java.util.concurrent.atomic.AtomicReference(paging.chunks) }
        latestChunks.set(paging.chunks)
        var pageLoaded by remember { mutableStateOf(false) }
        var pushedChunks by remember { mutableIntStateOf(1) }
        val webView = remember { arrayOfNulls<WebView>(1) }
        LaunchedEffect(pageLoaded, paging.chunks.size) {
            val view = webView[0] ?: return@LaunchedEffect
            if (pageLoaded && paging.active) {
                for (i in pushedChunks until paging.chunks.size) {
                    val chunk = paging.chunks[i]
                    view.evaluateJavascript("window.appendChunk(${chunk.index}, ${chunk.startLine})", null)
                }
                pushedChunks = paging.chunks.size
            }
        }
        // 11-26: leaving the page destroys the web view, so its renderer is not left behind with every code page.
        DisposableEffect(Unit) { onDispose { releasePreview(webView) } }
        // 11-26: a renderer the system ends must not take the app with it; the page then says so in words.
        var gone by remember(text) { mutableStateOf(false) }
        if (gone) {
            WebViewGonePage(file.string("name"), "手机内存不足，代码页已停止。文件本身没有问题，可以返回后用其他应用打开。", modifier)
        } else AndroidView(
            factory = { context ->
                CrashRecord.note("网页视图开始画")
                WebView(context).apply {
                    webView[0] = this
                    settings.apply {
                        javaScriptEnabled = true
                        domStorageEnabled = false
                        allowFileAccess = false
                        allowContentAccess = false
                        javaScriptCanOpenWindowsAutomatically = false
                        setSupportMultipleWindows(false)
                        setGeolocationEnabled(false)
                        builtInZoomControls = true
                        displayZoomControls = false
                        useWideViewPort = true
                        loadWithOverviewMode = false
                    }
                    webViewClient = object : WebViewClient() {
                        override fun onPageFinished(view: WebView, url: String) {
                            pageLoaded = true
                        }
                        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                            CrashRecord.note("CodeViewer 渲染进程退出 didCrash=${detail.didCrash()} priority=${detail.rendererPriorityAtExit()}")
                            gone = true
                            releasePreview(webView, view)
                            return true
                        }
                        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                            val url = request.url
                            if (url.host != ViewerHost) return notFound()
                            return when (val path = url.path.orEmpty().removePrefix("/")) {
                                "text" -> WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(text.toByteArray(Charsets.UTF_8)))
                                "chunk" -> {
                                    val index = url.getQueryParameter("n")?.toIntOrNull()
                                    val chunk = latestChunks.get().firstOrNull { it.index == index } ?: return notFound()
                                    WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(chunk.text.toByteArray(Charsets.UTF_8)))
                                }
                                "code.html" -> asset(view, "viewer/code.html", "text/html")
                                "code.js" -> asset(view, "viewer/code.js", "text/javascript")
                                "highlight.min.js" -> asset(view, "viewer/highlight.min.js", "text/javascript")
                                "highlight.r.min.js" -> asset(view, "viewer/highlight.r.min.js", "text/javascript")
                                "highlight.powershell.min.js" -> asset(view, "viewer/highlight.powershell.min.js", "text/javascript")
                                "highlight.latex.min.js" -> asset(view, "viewer/highlight.latex.min.js", "text/javascript")
                                "highlight.dockerfile.min.js" -> asset(view, "viewer/highlight.dockerfile.min.js", "text/javascript")
                                "code-light.css" -> asset(view, "viewer/code-light.css", "text/css")
                                "code-dark.css" -> asset(view, "viewer/code-dark.css", "text/css")
                                else -> notFound()
                            }
                        }

                        private fun asset(view: WebView, name: String, type: String): WebResourceResponse? =
                            runCatching { view.context.assets.open(name) }.getOrNull()?.let { WebResourceResponse(type, "utf-8", it) } ?: notFound()

                        private fun notFound() = WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                    }
                    loadUrl("https://$ViewerHost/code.html?$query")
                }
            },
            modifier = modifier.semantics { contentDescription = "代码：${file.string("name")}" },
        )
    }
}
