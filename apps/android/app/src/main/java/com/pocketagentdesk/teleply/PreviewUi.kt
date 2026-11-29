package com.pocketagentdesk.teleply

import android.annotation.SuppressLint
import android.content.Intent
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayInputStream
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** The made-up host a page's own files are asked from: the files beside it on the computer, as this conversation lists them. */
const val PreviewHost = "preview.teleply.invalid"

/** A path written in the page that may name a file beside it (web artifact-preview relative()). */
fun relativeResource(path: String) = path.isNotEmpty() && !path.startsWith("/") && !path.startsWith("\\") && ':' !in path && path.none { it == '?' || it == '#' || it.code < 0x20 }

/** Folds . and .. and the slashes, in lower case, as the web compares a page's resource with the listed files. */
fun normalizePath(path: String): String {
    val parts = ArrayDeque<String>()
    path.replace('\\', '/').split('/').forEach { bit -> when (bit) { "", "." -> Unit; ".." -> parts.removeLastOrNull(); else -> parts.addLast(bit) } }
    return parts.joinToString("/").lowercase()
}

/**
 * A path as [normalizePath] folds it, without a separator before a punctuation mark: the Markdown reader takes a
 * backslash before one for an escape and drops it (an answer's link to D:\a\.claude arrives as D:\a.claude). A file
 * link is matched this way when its exact path is not listed.
 */
fun looseFilePath(path: String) = normalizePath(path).replace(Regex("""/(?=[!-/:-@\[-`{-~])"""), "")

/** The page's base address: its own folder, so that relative paths (with ..) resolve as on the computer. */
fun previewBase(filePath: String): String {
    val folder = filePath.replace('\\', '/').substringBeforeLast('/', "")
    val encoded = folder.split('/').filter { it.isNotEmpty() }.joinToString("/") { android.net.Uri.encode(it, ":") }
    return "https://$PreviewHost/$encoded/"
}

/** The type a file beside the page is handed over as; anything else goes as plain bytes. */
private val ResourceTypes = mapOf(
    "png" to "image/png", "jpg" to "image/jpeg", "jpeg" to "image/jpeg", "webp" to "image/webp", "gif" to "image/gif", "svg" to "image/svg+xml",
    "css" to "text/css", "js" to "text/javascript", "mjs" to "text/javascript", "json" to "application/json", "html" to "text/html", "htm" to "text/html",
    "woff" to "font/woff", "woff2" to "font/woff2", "ttf" to "font/ttf", "otf" to "font/otf", "txt" to "text/plain", "csv" to "text/csv",
)

/**
 * 查看页面 of an HTML file: the page as a browser shows it, scripts and what it loads from the internet included (the
 * user's choice, 2026-10-24: "可以允许加载html文件，不要禁止"). Its own pictures, styles and scripts beside it come from
 * the files this conversation lists, matched exactly by path. What stays apart: the page gets no cookie of this app
 * and no bridge to it, cannot read the phone's files, and a link opens in the phone's browser when tapped. It fills
 * what [modifier] gives it (the whole file page since 10-28).
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun HtmlPreview(source: String, file: JSONObject, vm: ReaderViewModel, modifier: Modifier = Modifier) {
    val count = remember(source) { AtomicInteger(0) }
    val budget = remember(source) { AtomicLong(32L * 1024 * 1024) }
    val base = remember(file) { previewBase(file.string("path")) }
    val page = remember(source) { "<meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" + source }
    val webView = remember { arrayOfNulls<WebView>(1) }
    val context = LocalContext.current
    // 11-26: a heavy page can take the web view's renderer process with it. That must not end the app.
    var gone by remember(source) { mutableStateOf(false) }
    DisposableEffect(Unit) { onDispose { webView[0]?.apply { stopLoading(); destroy() }; webView[0] = null } }
    if (gone) {
        WebViewGonePage(file.string("name"), "手机内存不足，这一页的网页视图已停止。文件本身没有问题。", modifier) {
            if (file.string("id").isNotBlank()) vm.workspace.shareFile(context, file, true)
        }
        return
    }
    AndroidView(
        factory = { context ->
            WebView(context).apply {
                webView[0] = this
                settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    javaScriptCanOpenWindowsAutomatically = false
                    allowFileAccess = false
                    allowContentAccess = false
                    setSupportMultipleWindows(false)
                    setGeolocationEnabled(false)
                    mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                    builtInZoomControls = true
                    displayZoomControls = false
                    useWideViewPort = true
                    loadWithOverviewMode = true
                }
                CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
                webViewClient = object : WebViewClient() {
                    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                        CrashRecord.note("HtmlPreview 渲染进程退出 didCrash=${detail.didCrash()} priority=${detail.rendererPriorityAtExit()}")
                        gone = true
                        runCatching { view.stopLoading() }
                        webView[0] = null
                        runCatching { (view.parent as? android.view.ViewGroup)?.removeView(view) }
                        runCatching { view.destroy() }
                        return true
                    }
                    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                        val url = request.url
                        // A jump within the page stays here; a tapped link opens in the phone's browser; nothing else leaves.
                        if (url.host == PreviewHost) return url.fragment == null
                        if (request.hasGesture() && url.scheme in setOf("http", "https")) runCatching { view.context.startActivity(Intent(Intent.ACTION_VIEW, url).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                        return true
                    }
                    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                        val url = request.url
                        if (url.host != PreviewHost) return null  // the page itself (data) and the internet load as in a browser
                        val path = url.path.orEmpty().removePrefix("/")
                        val type = ResourceTypes[path.substringAfterLast('.', "").lowercase()] ?: "application/octet-stream"
                        if (count.incrementAndGet() <= 64) {
                            val bytes = runCatching { runBlocking { withTimeoutOrNull(30_000) { vm.workspace.previewResource(file, path) } } }.getOrNull()
                            if (bytes != null && budget.addAndGet(-bytes.size.toLong()) >= 0) return WebResourceResponse(type, null, ByteArrayInputStream(bytes))
                        }
                        return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                    }
                }
                loadDataWithBaseURL(base, page, "text/html", "utf-8", null)
            }
        },
        modifier = modifier.semantics { contentDescription = "网页预览：${file.string("name")}" },
    )
}

/** The made-up host Word and Excel files are drawn under: this app's drawing pages (assets/office) and the file itself. */
const val OfficeHost = "office.teleply.invalid"

/** The drawing pages' own files, by their ending; nothing else under [OfficeHost] comes from the assets. */
private val OfficeTypes = mapOf("html" to "text/html", "js" to "text/javascript", "css" to "text/css")

/**
 * The page that draws a file the computer lists as a download on this phone, by its name: Word or Excel (user 10-28:
 * "Word 和 Excel 在手机上直接显示"). Null for the rest; PowerPoint and the old .doc and .ppt stay the computer's PDF.
 * CSV and TSV are tables too since 11-16: the phone reads their text itself, whatever kind the computer gives.
 */
fun phoneOffice(name: String): String? = when (name.substringAfterLast('.', "").lowercase()) {
    "docx", "docm", "dotx" -> "word"
    "xlsx", "xlsm", "xls", "xlsb", "csv", "tsv" -> "sheet"
    else -> null
}

/** "csv" or "tsv" for a file whose text is shown as a table (11-16), by its ending; null for the rest. */
fun sheetKind(name: String): String? = name.substringAfterLast('.', "").lowercase().let { if (it == "csv" || it == "tsv") it else null }

/**
 * A Word or Excel file drawn on this phone from the file itself (10-28): docx-preview or SheetJS in a web view, from this
 * app's own copies of them (assets/office, the way the open-source Gander does it). The page loads nothing but those
 * and the file: no internet, no cookie and no bridge to the app; a tapped link opens in the phone's browser. A file it
 * cannot draw sets the page's title, and [failed] runs. It fills what [modifier] gives it.
 *
 * 11-26: the file itself is no longer held as a [ByteArray] in the page's state. With [path] (the copy kept on this
 * phone) every request for it opens a stream of that file; only a CSV's already-read text still comes as [bytes]. A
 * web view whose renderer process is ended by the system is destroyed here and [failed] runs, instead of taking the
 * whole app down with it.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun OfficePreview(file: JSONObject, bytes: ByteArray?, path: String?, failed: () -> Unit, modifier: Modifier = Modifier) {
    val page = phoneOffice(file.string("name")) ?: return
    // A CSV or TSV is drawn from the UTF-8 text the phone read (11-16); the page is told which separator to use.
    val sheet = sheetKind(file.string("name")) ?: ""
    val dark = LocalTeleply.current.dark
    val onFailed by rememberUpdatedState(failed)
    // The page's own file: a fresh stream of the kept original, or the CSV text already in memory.
    val source: (() -> java.io.InputStream?)? = if (path != null) {
        { runCatching { java.io.FileInputStream(path) }.getOrNull() }
    } else if (bytes != null) {
        { ByteArrayInputStream(bytes) }
    } else {
        null
    }
    var gone by remember(bytes, path) { mutableStateOf(false) }
    key(bytes, path) {
        val webView = remember { arrayOfNulls<WebView>(1) }
        DisposableEffect(Unit) { onDispose { webView[0]?.apply { stopLoading(); destroy() }; webView[0] = null } }
        if (gone) {
            WebViewGonePage(file.string("name"), "手机内存不足，这一页的网页视图已停止。文件本身没有问题。", modifier)
        } else AndroidView(
            factory = { context ->
                CrashRecord.note("OfficePreview 开始绘制")
                WebView(context).apply {
                    webView[0] = this
                    settings.apply {
                        javaScriptEnabled = true
                        javaScriptCanOpenWindowsAutomatically = false
                        allowFileAccess = false
                        allowContentAccess = false
                        setSupportMultipleWindows(false)
                        setGeolocationEnabled(false)
                        builtInZoomControls = true
                        displayZoomControls = false
                        useWideViewPort = true
                        // Word is laid out 980 CSS px wide (no viewport line) and shrunk to the screen; Excel at the screen's width.
                        loadWithOverviewMode = page == "word"
                    }
                    webChromeClient = object : WebChromeClient() {
                        override fun onReceivedTitle(view: WebView, title: String?) { if (title == "teleply:failed") { CrashRecord.note("OfficePreview teleply:failed"); onFailed() } }
                    }
                    webViewClient = object : WebViewClient() {
                        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                            CrashRecord.note("OfficePreview 渲染进程退出 didCrash=${detail.didCrash()} priority=${detail.rendererPriorityAtExit()}")
                            gone = true
                            runCatching { view.stopLoading() }
                            webView[0] = null
                            runCatching { (view.parent as? android.view.ViewGroup)?.removeView(view) }
                            runCatching { view.destroy() }
                            // The page becomes the failure page, with its way to the PDF and to another app.
                            onFailed()
                            return true
                        }
                        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                            val url = request.url
                            if (url.host == OfficeHost) return url.fragment == null
                            if (request.hasGesture() && url.scheme in setOf("http", "https", "mailto")) runCatching { view.context.startActivity(Intent(Intent.ACTION_VIEW, url).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                            return true
                        }
                        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                            val url = request.url
                            val path = url.path.orEmpty().removePrefix("/")
                            if (url.host == OfficeHost) {
                                // The file streams from where this phone keeps it (11-26), not from a ByteArray in the page.
                                if (path == "file") source?.invoke()?.let { return WebResourceResponse("application/octet-stream", null, it) }
                                val type = OfficeTypes[path.substringAfterLast('.', "")]
                                if (type != null && ".." !in path) runCatching { view.context.assets.open("office/$path") }.getOrNull()?.let { return WebResourceResponse(type, "utf-8", it) }
                            }
                            // Nothing else: a document's own links to the internet are not fetched.
                            return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                        }
                    }
                    val query = listOfNotNull("dark=1".takeIf { dark }, "sheet=$sheet".takeIf { sheet.isNotBlank() })
                    loadUrl("https://$OfficeHost/$page.html" + if (query.isEmpty()) "" else "?" + query.joinToString("&"))
                }
            },
            modifier = modifier,
        )
    }
}
