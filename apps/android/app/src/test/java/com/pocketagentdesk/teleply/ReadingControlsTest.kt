package com.pocketagentdesk.teleply

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import android.net.Uri
import org.json.JSONObject
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import androidx.compose.material3.Text
import androidx.compose.runtime.remember
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLooper

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class ReadingControlsTest {
    @get:Rule val compose = createComposeRule()

    private fun pass(ms: Long) {
        compose.waitForIdle()
        ShadowLooper.idleMainLooper(ms, TimeUnit.MILLISECONDS)
        compose.mainClock.advanceTimeBy(ms)
        compose.waitForIdle()
    }

    private val card = DeskCard("v", "q", kind = "approval", title = "测试",
        questions = listOf(DeskQuestion("q", options = listOf(DeskOption("deny", "拒绝"), DeskOption("once", "允许一次")))),
        hand = DeskHand("auto", "自动审查", true, "once"))

    @Test fun detailsFollowLeftDragAndCloseOnReverse() {
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { TestApi() } }
        val sheets = ChatSheets()
        compose.setContent {
            TeleplyTheme("light") {
                ReadingFrame(ReaderState(), vm, DeskRecord("codex:test", "codex", "test", folder = "Folder"), sheets, false) {
                    Box(Modifier.fillMaxSize().testTag("page"))
                }
            }
        }
        compose.onNodeWithTag("page").performTouchInput {
            swipe(Offset(width * .8f, centerY), Offset(width * .2f, centerY))
        }
        compose.waitForIdle()
        compose.onNodeWithText("Folder").assertIsDisplayed()
        compose.onNodeWithTag("reading-details").performTouchInput {
            swipe(Offset(width * .1f, centerY), Offset(width * .85f, centerY))
        }
        compose.waitForIdle()
        compose.onNodeWithTag("reading-details").assertDoesNotExist()
    }

    @Test fun multiPickArrivingOnAnotherPageWaitsForItsOwnerAndSurvivesRefresh() {
        val sent = mutableListOf<String>()
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        var started = 0
        val api = object : TestApi() {
            override suspend fun uploadStream(device: String, chat: String, name: String, size: Long, image: Boolean,
                                              draft: Boolean, open: () -> java.io.InputStream): JSONObject {
                started++
                gate.await()
                sent += chat
                return JSONObject().put("id", "test-" + sent.size)
            }
        }
        val vm = compose.runOnIdle { ReaderViewModel(TestStore()) { api } }
        compose.runOnIdle { vm.fixtureApi = { api }; vm.fixture(); vm.login("demo", "test") }
        compose.waitUntil { vm.state.value.screen == Screen.Devices }
        compose.runOnIdle { vm.select(api.a) }
        compose.waitUntil { vm.state.value.screen == Screen.Chats && !vm.state.value.busy }
        fun open(id: String) {
            compose.runOnIdle { vm.open(Chat(id, id, app = "codex")) }
            compose.waitUntil { vm.state.value.chat?.id == id && !vm.state.value.busy }
            compose.runOnIdle { vm.live(true) }
            compose.waitUntil { vm.workspace.state.value.ready && vm.composer.state.value.key?.chat == id }
        }
        fun rows() = JSONObject(vm.workspace.state.value.saved).rows("uploads") { it }
        open("first")
        val inbox = vm.readingPicks
        assertTrue(inbox.start(vm.workspace.state.value.key))
        open("other")
        val context = RuntimeEnvironment.getApplication()
        val photos = (1..2).map {
            val uri = Uri.parse("content://sample.test/pick/$it")
            shadowOf(context.contentResolver).registerInputStream(uri, byteArrayOf(1, 2, 3).inputStream())
            uri to true
        }
        compose.runOnIdle { inbox.receive(vm, context, inbox.finish()!!, photos) }
        assertTrue(rows().isEmpty() && sent.isEmpty())
        open("first")
        fun awaitUpload(done: () -> Boolean) {
            compose.waitUntil(10000) {
                ShadowLooper.idleMainLooper()
                // On rebind Workspace restores interrupted slots as failed before the owner retries them.
                check(rows().none { it.string("status") == "failed" && it.string("error") != "上传中断，请重新选择文件" })
                done()
            }
        }
        assertTrue(vm.canAttach(vm.workspace.state.value.key))
        awaitUpload { started == 2 }
        open("other")
        assertTrue(rows().isEmpty() && sent.isEmpty())
        for ((uri, _) in photos) shadowOf(context.contentResolver).registerInputStream(uri, byteArrayOf(1, 2, 3).inputStream())
        gate.complete(Unit)
        open("first")
        awaitUpload { rows().size == 2 && rows().all { it.string("status") == "ready" } }
        compose.runOnIdle { vm.live(false); vm.live(true) }
        open("other")
        assertTrue(rows().isEmpty())
        open("first")
        assertEquals(2, rows().size)
        assertTrue(rows().all { it.string("status") == "ready" })
        assertEquals(4, started)
        assertEquals(listOf("first", "first"), sent)
        compose.runOnIdle { vm.live(false) }
    }

    @Test fun confirmationAndExplicitOfferAreBothRequired() {
        val sent = mutableListOf<DeskSay>()
        compose.setContent {
            TeleplyTheme("dark") {
                Column {
                    Text("测试操作")
                    DeskCardView(card, 0, "A", remember { DeskHalf(card) }, { sent += it }, {})
                }
            }
        }
        pass(500)
        compose.onNodeWithTag("desk-hand").performClick()
        assertTrue(sent.isEmpty())
        compose.onNodeWithText("再点一次").assertExists()
        pass(4100)
        compose.onNodeWithText("再点一次").assertDoesNotExist()
        compose.onNodeWithTag("desk-hand").performClick()
        pass(420)
        compose.onNodeWithTag("desk-hand").performClick()
        assertEquals(DeskSay(pendingId = "v", hand = card.hand, confirmed = true), sent.single())
    }

    @Test fun noOfferPreservesOrdinaryAnswers() {
        val sent = mutableListOf<DeskSay>()
        compose.setContent {
            TeleplyTheme("light") {
                DeskCardView(card.copy(hand = null), 0, "A", remember { DeskHalf(card) }, { sent += it }, {})
            }
        }
        pass(500)
        compose.onNodeWithTag("desk-hand").assertDoesNotExist()
        compose.onNodeWithText("拒绝").performClick()
        assertEquals(DeskSay("deny", pendingId = "v"), sent.single())
    }
}
