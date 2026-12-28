package com.pocketagentdesk.teleply

import android.content.ClipData
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.io.OutputStream
import kotlinx.coroutines.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class PhoneMediaTest {
    private val video = Uri.parse("content://media.test/items/clip.MOV")
    private val audio = Uri.parse("content://media.test/items/note.m4a")
    private val photo = Uri.parse("content://media.test/items/photo.jpg")

    @Test fun mimeAndNamesKeepMediaOutOfTheImagePath() {
        assertEquals(PhoneKind.Video, phoneKind("video/mp4", "misleading.jpg", true))
        assertEquals(PhoneKind.Video, phoneKind("image/jpeg", "clip.MOV", true))
        assertEquals(PhoneKind.Audio, phoneKind("application/octet-stream", "note.M4A", false))
        assertEquals(PhoneKind.Audio, phoneKind("audio/ogg", "recording", true))
        assertEquals(PhoneKind.Image, phoneKind("image/heic", "picture", true))
        assertEquals(PhoneKind.File, phoneKind("image/heic", "picture", false))
        assertTrue(mediaSignature("0000ftypmp42".toByteArray(), 12))
        assertTrue(mediaSignature("RIFF0000WAVE".toByteArray(), 12))
        assertFalse(mediaSignature("0000ftypheic".toByteArray(), 12))
    }

    @Test fun sharesRequireBothTheReadFlagAndPerUriPermission() {
        val send = Intent(Intent.ACTION_SEND).setType("audio/mp4").putExtra(Intent.EXTRA_STREAM, audio)
        assertTrue(send.sharedStreams("reader") { true }.isEmpty())
        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        assertEquals(listOf(audio), send.sharedStreams("reader") { it == audio })
        assertTrue(send.sharedStreams("reader") { false }.isEmpty())
        for (uri in listOf("file:///", "content://reader.files/id", "content://10@reader.files/id",
            "content://reader%2efiles/id", "content://invalid", "https://example.invalid/")) {
            send.putExtra(Intent.EXTRA_STREAM, Uri.parse(uri))
            assertTrue(send.sharedStreams("reader") { fail("grant checked for invalid URI"); true }.isEmpty())
        }
        val multiple = Intent(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(video, audio))
        assertEquals(listOf(video, audio), multiple.sharedStreams("reader") { true })
        assertTrue(multiple.sharedStreams("reader") { it == audio }.isEmpty())
        multiple.clipData = ClipData.newRawUri("unexpected", photo)
        assertTrue(multiple.sharedStreams("reader") { true }.isEmpty())
        multiple.clipData = null
        multiple.putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(List(21) { audio }))
        assertTrue(multiple.sharedStreams("reader") { true }.isEmpty())
        val clip = Intent(Intent.ACTION_SEND).setType("video/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        clip.clipData = ClipData.newRawUri("media", video)
        assertEquals(listOf(video), clip.sharedStreams("reader") { true })
    }

    @Test fun documentsAreAttachmentsOnlyWithGrantedStreamsOrViewData() {
        val pdf = Uri.parse("content://sample.documents/share/report.pdf")
        val doc = Uri.parse("content://sample.documents/share/notes.docx")
        val zip = Uri.parse("content://sample.documents/share/archive.zip")
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(pdf, "application/pdf")
        assertTrue(view.sharedStreams("reader") { true }.isEmpty())
        view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        assertEquals(listOf(pdf), view.sharedStreams("reader") { true })
        assertTrue(view.sharedStreams("reader") { false }.isEmpty())
        view.setDataAndType(Uri.parse("file:///"), "application/pdf")
        assertTrue(view.sharedStreams("reader") { true }.isEmpty())
        val plain = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, pdf.toString())
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        assertTrue(plain.sharedStreams("reader") { true }.isEmpty())
        val files = arrayListOf(doc, zip, photo, audio, video)
        val batch = Intent(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).putParcelableArrayListExtra(Intent.EXTRA_STREAM, files)
        assertEquals(files, batch.sharedStreams("reader") { true })
        val app = RuntimeEnvironment.getApplication()
        assertEquals(listOf(PhoneKind.File, PhoneKind.File, PhoneKind.Image, PhoneKind.Audio, PhoneKind.Video),
            files.map { app.describePhoneFile(it, true).kind })
    }

    @Test fun destinationRequiresAVisibleWritableDraftOnThisComputer() {
        val key = ChatKey("owner", "device", "thread")
        val pc = Computer("device", "Test", true)
        val s = ReaderState(device = pc, account = Account(listOf(pc), ""), scope = key.scope, screen = Screen.Reading,
            chat = Chat(key.chat, "Title", app = key.app))
        val ws = WorkspaceState(key, ready = true)
        val chat = ComposerState(key = key)
        assertEquals(key, shareDestination(s, ws, chat))
        assertNull(shareDestination(s.copy(screen = Screen.Chats), ws, chat))
        assertNull(shareDestination(s.copy(fixture = true), ws, chat))
        assertNull(shareDestination(s.copy(scope = "other"), ws, chat))
        assertNull(shareDestination(s.copy(hidden = setOf("codex:thread")), ws, chat))
        assertNull(shareDestination(s, ws.copy(key = key.copy(device = "second")), chat))
        val fresh = key.copy(chat = "@new")
        val list = s.copy(screen = Screen.Chats, chat = null)
        assertNull(shareDestination(list, ws.copy(key = fresh), chat))
        assertEquals(fresh, shareDestination(list, ws.copy(key = fresh, pane = "new"), chat))
    }

    @Test fun exactLimitsForKnownAndUnknownSizesAndExistingReferences() {
        val max = 64L * 1024 * 1024
        PhoneFile(audio, "memo.m4a", PhoneKind.Audio, max).checkSize(1L)
        assertThrows(IllegalArgumentException::class.java) {
            PhoneFile(video, "clip.mov", PhoneKind.Video, max + 1).checkSize(1L)
        }
        assertThrows(IllegalArgumentException::class.java) {
            PhoneFile(photo, "image.jpg", PhoneKind.Image, 21).checkSize(20)
        }
        // A non-allocating provider with no length. The last byte must never reach the output.
        val source = object : InputStream() {
            var remaining = max + 1
            override fun read() = error("unexpected single-byte read")
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                if (remaining <= 0) return -1
                val n = minOf(remaining, len.toLong()).toInt()
                remaining -= n
                return n
            }
        }
        var written = 0L
        val sink = object : OutputStream() {
            override fun write(b: Int) = error("unexpected single-byte write")
            override fun write(b: ByteArray, off: Int, len: Int) { written += len }
        }
        assertThrows(IllegalArgumentException::class.java) { runBlocking { copyPhoneFile(source, sink, false, 1) } }
        assertEquals(max, written)
        val refs = JSONObject("""{"references":[{"kind":"folder"},{"kind":"file"},{"kind":"chat"},{"kind":"skill"}],"uploads":[{}]}""")
        assertEquals(3, refs.attachmentCount())
        val plan = pickPlan(listOf(video to false, photo to true, audio to false), 1, 17, 5)
        assertEquals(listOf(video to false, photo to true), plan.take)
        assertNotNull(plan.note)
    }

    private class UploadApi : TestApi() {
        val calls = mutableListOf<Triple<String, Boolean, Boolean>>()
        var voices = 0
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            if (route == "chat/new/draft") return JSONObject().put("request_id", "a".repeat(32))
            throw AssertionError("Unexpected request $route")
        }
        override suspend fun voice(device: String, route: String, query: Map<String,String?>, bytes: ByteArray?, type: String): JSONObject {
            voices++
            throw AssertionError("Audio must not go to dictation")
        }
        override suspend fun uploadStream(device: String, chat: String, name: String, size: Long, image: Boolean,
                                          draft: Boolean, open: () -> InputStream): JSONObject {
            calls.add(Triple(chat, image, draft))
            assertEquals(size, open().use { it.readBytes().size.toLong() })
            return JSONObject().put("id", name).put("kind", "file").put("name", name).put("upload", "token")
        }
    }

    @Test fun aKnownOversizeOrRevokedGrantBlocksSendAndKeepsOtherAttachments() = runBlocking {
        val api = UploadApi()
        val c = WorkspaceController(this, TestStore())
        val context = object : ContextWrapper(RuntimeEnvironment.getApplication()) {
            override fun checkUriPermission(uri: Uri, pid: Int, uid: Int, modeFlags: Int) = PackageManager.PERMISSION_DENIED
        }
        c.bind(ChatKey("owner", "pc", "thread"), api, true)
        yield()
        c.addReference(JSONObject().put("kind", "file").put("id", "kept"))
        yield()
        c.importPhoneFile(context, video, false, PhoneFile(video, "clip.mov", PhoneKind.Video, FileUploadLimit + 1))!!.join()
        c.importPhoneFile(context, audio, false, PhoneFile(audio, "note.m4a", PhoneKind.Audio, 20))!!.join()
        val rows = JSONObject(c.state.value.saved).rows("uploads") { it }
        assertEquals(2, rows.size)
        assertTrue(rows.all { it.string("status") == "failed" })
        assertTrue(rows.first().string("error").contains("64 MiB"))
        assertTrue(api.calls.isEmpty())
        assertThrows(IllegalArgumentException::class.java) { c.sendExtras() }
        rows.forEach { c.removeUpload(it.string("local")); yield() }
        assertEquals("kept", c.sendExtras().getJSONArray("references").getJSONObject(0).getString("id"))
    }

    @Test fun videosAndRecordingsUseReferencesForChatAndNewDraftWithoutAnyVoiceOrImageCall() = runBlocking {
        val base = RuntimeEnvironment.getApplication()
        val context = object : ContextWrapper(base) {
            override fun checkUriPermission(uri: Uri, pid: Int, uid: Int, modeFlags: Int) = PackageManager.PERMISSION_GRANTED
        }
        val api = UploadApi()
        val controller = WorkspaceController(this, TestStore())
        val key = ChatKey("scope", "pc", "thread")
        val made = mutableListOf<NewJob>()
        controller.created = { made.add(it) }
        for (draft in listOf(false, true)) {
            controller.bind(if (draft) key.copy(chat = "@new") else key, api, true)
            yield()
            if (draft) controller.edit("folder", "Project")
            val picks = listOf(video, audio, photo).map { context.describePhoneFile(it, true) }
            assertEquals(listOf(PhoneKind.Video, PhoneKind.Audio, PhoneKind.Image), picks.map { it.kind })
            val data = listOf("0000ftypmp42", "0000ftypM4A ", "photo")
            val jobs = picks.mapIndexed { index, file ->
                shadowOf(base.contentResolver).registerInputStream(file.uri, ByteArrayInputStream(data[index].toByteArray()))
                controller.importPhoneFile(context, file.uri, file.image, file)!!
            }
            jobs.joinAll()
            val rows = JSONObject(controller.state.value.saved).rows("uploads") { it }
            assertEquals(listOf("Video", "Audio", "Image"), rows.map { it.string("media") })
            assertTrue(rows.take(2).none { it.optBoolean("image") || it.has("preview") })
            assertTrue(rows.toString(), rows.all { it.string("status") == "ready" })
            assertTrue(made.isEmpty())
            val extras = controller.sendExtras()
            assertEquals(listOf("clip.MOV", "note.m4a"), extras.rows("references") { it.string("name") })
            assertEquals(listOf("photo.jpg"), extras.strings("attachments"))
            if (draft) {
                controller.create()
                yield()
                assertEquals(2, JSONObject(made.single().body).getJSONArray("references").length())
            }
        }
        assertEquals(0, api.voices)
        assertEquals(6, api.calls.size)
        assertEquals(2, api.calls.count { !it.second && it.first == "thread" && !it.third })
        assertEquals(2, api.calls.count { !it.second && it.first == "a".repeat(32) && it.third })
    }
}
