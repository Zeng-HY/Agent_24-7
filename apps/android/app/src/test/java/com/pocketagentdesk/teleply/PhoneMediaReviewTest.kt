package com.pocketagentdesk.teleply

import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLooper
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp", application = android.app.Application::class)
class PhoneMediaReviewTest {
    @get:Rule val compose = createAndroidComposeRule<androidx.activity.ComponentActivity>()

    @Test fun externalAudioNeedsFreshConfirmationAfterSwitchAndOnlyAddsToDraft() {
        val uploaded = mutableListOf<String>()
        val commands = mutableListOf<String>()
        val api = object : TestApi() {
            override suspend fun uploadStream(device: String, chat: String, name: String, size: Long, image: Boolean,
                                              draft: Boolean, open: () -> java.io.InputStream): JSONObject {
                assertFalse(image)
                assertFalse(draft)
                uploaded += chat
                return JSONObject().put("kind", "file").put("upload", "token").put("name", name).put("id", "file")
            }

            override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
                commands += route
                return JSONObject()
            }
        }
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { api } }
        val uri = Uri.parse("content://sample.media/item/recording.m4a")
        val inbox = IncomingMedia()
        val context = object : ContextWrapper(compose.activity) {
            override fun getApplicationContext() = this
            override fun checkUriPermission(value: Uri, pid: Int, uid: Int, mode: Int): Int =
                if (value == uri) PackageManager.PERMISSION_GRANTED else PackageManager.PERMISSION_DENIED
        }
        compose.setContent {
            val state by vm.state.collectAsState()
            CompositionLocalProvider(LocalContext provides context) {
                TeleplyTheme("dark") { IncomingMediaBar(inbox, state, vm) }
            }
        }
        fun await(test: () -> Boolean) = compose.waitUntil(10000) { ShadowLooper.idleMainLooper(); test() }
        await { !vm.state.value.busy }
        compose.runOnIdle { vm.login("test", "test") }
        await { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        compose.runOnIdle { vm.select(api.a) }
        await { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        fun share() = compose.runOnIdle {
            inbox.review(context, Intent(Intent.ACTION_SEND).setType("audio/mp4")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).putExtra(Intent.EXTRA_STREAM, uri))
        }
        share()
        await { inbox.files.size == 1 }
        compose.onNodeWithTag("review-share").assertDoesNotExist()
        compose.onNodeWithContentDescription("取消分享").performClick()
        assertTrue(inbox.files.isEmpty())
        fun open(id: String) {
            compose.runOnIdle { vm.open(Chat(id, id, app = "codex")) }
            await { vm.state.value.chat?.id == id && !vm.state.value.busy }
            compose.runOnIdle { vm.live(true) }
            await { vm.workspace.state.value.ready && vm.composer.state.value.key?.chat == id }
        }
        open("first")
        share()
        await { inbox.files.size == 1 }
        compose.onNodeWithTag("review-share").performClick()
        compose.onNodeWithTag("confirm-share").assertIsDisplayed()
        open("second")
        compose.onNodeWithTag("confirm-share").assertDoesNotExist()
        compose.onNodeWithTag("review-share").performClick()
        assertTrue(uploaded.isEmpty())
        shadowOf(context.contentResolver).registerInputStream(uri, byteArrayOf(1, 2, 3).inputStream())
        compose.onNodeWithTag("confirm-share").performClick()
        await { uploaded.isNotEmpty() }
        assertEquals(listOf("second"), uploaded)
        assertTrue(inbox.files.isEmpty())
        assertTrue(commands.isEmpty())
        compose.runOnIdle { vm.live(false) }
    }
}
