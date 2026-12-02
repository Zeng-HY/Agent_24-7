package com.pocketagentdesk.teleply

import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier

internal enum class FilePreviewBranch(val web: Boolean = false) {
    Inline, Converting, Code(true), Media, Archive, OfficeFailed, Office(true), Pdf, Picture, Html(true)
}

internal fun filePreviewBranch(
    table: Boolean, sheet: Boolean, asSource: Boolean, htmlPage: Boolean,
    converting: Boolean, codeView: Boolean, mediaView: Boolean, archiveView: Boolean,
    officeFailed: Boolean, phoneReady: Boolean, shownPdf: Boolean, shownPicture: Boolean,
): FilePreviewBranch {
    val fill = converting || table || shownPicture || shownPdf || codeView || mediaView || archiveView ||
        (!sheet && phoneReady && !asSource) || officeFailed || htmlPage
    return when {
        !fill -> FilePreviewBranch.Inline
        converting -> FilePreviewBranch.Converting
        codeView -> FilePreviewBranch.Code
        mediaView -> FilePreviewBranch.Media
        archiveView -> FilePreviewBranch.Archive
        officeFailed -> FilePreviewBranch.OfficeFailed
        phoneReady -> FilePreviewBranch.Office
        shownPdf -> FilePreviewBranch.Pdf
        shownPicture -> FilePreviewBranch.Picture
        else -> FilePreviewBranch.Html
    }
}

internal class PreviewCount {
    var value by mutableIntStateOf(0)
        private set
    fun register() { value++ }
    fun unregister() { value = (value - 1).coerceAtLeast(0) }
}

internal val previewCount = PreviewCount()
internal val LocalSheetSettled = compositionLocalOf { true }
internal val LocalBackdropRecording = compositionLocalOf { false }

@Composable
internal fun webPreviewReady(modifier: Modifier): Boolean {
    DisposableEffect(Unit) {
        previewCount.register()
        onDispose { previewCount.unregister() }
    }
    // A preview can arrive while an overlay is already recording. Wait for its host to drop the layer.
    val ready = LocalSheetSettled.current && !LocalBackdropRecording.current
    if (!ready) {
        DisposableEffect(Unit) {
            CrashRecord.note("网页视图等页面停稳")
            onDispose { }
        }
        Box(modifier.background(LocalTeleply.current.page))
    }
    return ready
}

internal fun releasePreview(holder: Array<WebView?>, view: WebView? = holder[0]) {
    if (view == null || holder[0] !== view) return
    holder[0] = null
    runCatching { view.stopLoading() }
    runCatching { (view.parent as? ViewGroup)?.removeView(view) }
    runCatching { view.destroy() }
}
