package com.pocketagentdesk.teleply

import org.junit.Assert.assertEquals
import org.junit.Test

class WebPreviewLifecycleTest {
    private fun check(
        expected: FilePreviewBranch, web: Boolean,
        table: Boolean = false, sheet: Boolean = false, asSource: Boolean = false, htmlPage: Boolean = false,
        converting: Boolean = false, codeView: Boolean = false, mediaView: Boolean = false, archiveView: Boolean = false,
        officeFailed: Boolean = false, phoneReady: Boolean = false, shownPdf: Boolean = false, shownPicture: Boolean = false,
    ) {
        val branch = filePreviewBranch(table, sheet, asSource, htmlPage, converting, codeView, mediaView, archiveView,
            officeFailed, phoneReady, shownPdf, shownPicture)
        assertEquals(expected, branch)
        assertEquals(web, branch.web)
    }

    @Test fun word() = check(FilePreviewBranch.Office, true, phoneReady = true)
    @Test fun excel() = check(FilePreviewBranch.Office, true, phoneReady = true)
    @Test fun csvTable() = check(FilePreviewBranch.Office, true, sheet = true, table = true, phoneReady = true)
    @Test fun csvSource() = check(FilePreviewBranch.Inline, false, sheet = true, asSource = true, phoneReady = true)
    @Test fun htmlPage() = check(FilePreviewBranch.Html, true, htmlPage = true)
    @Test fun htmlSource() = check(FilePreviewBranch.Inline, false, htmlPage = false)
    @Test fun code() = check(FilePreviewBranch.Code, true, codeView = true)
    @Test fun pdf() = check(FilePreviewBranch.Pdf, false, shownPdf = true)
    @Test fun picture() = check(FilePreviewBranch.Picture, false, shownPicture = true)
    @Test fun media() = check(FilePreviewBranch.Media, false, mediaView = true)
    @Test fun archive() = check(FilePreviewBranch.Archive, false, archiveView = true)
    @Test fun failedWord() = check(FilePreviewBranch.OfficeFailed, false, officeFailed = true)
    @Test fun convertingWord() = check(FilePreviewBranch.Converting, false, converting = true, phoneReady = true)

    @Test fun previewRegistrationsBalance() {
        val count = PreviewCount()
        count.register()
        count.register()
        assertEquals(2, count.value)
        count.unregister()
        assertEquals(1, count.value)
        count.unregister()
        assertEquals(0, count.value)
        count.unregister()
        assertEquals(0, count.value)
    }
}
