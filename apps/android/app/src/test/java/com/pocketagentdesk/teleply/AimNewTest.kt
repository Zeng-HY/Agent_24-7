package com.pocketagentdesk.teleply

import androidx.compose.ui.test.junit4.createComposeRule
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AimNewTest {
    @get:Rule val compose = createComposeRule()

    @Test fun wordsFollowTheAssistantButReferencesStayPut() {
        val stage = SampleStage(compose)
        stage.open()
        val vm = stage.vm
        val ws = vm.workspace
        fun arrive(app: String, words: String) {
            compose.waitUntil(10_000) {
                val s = ws.state.value
                s.key?.app == app && s.key.chat == "@new" && s.ready && vm.state.value.pendingNew == null
            }
            compose.runOnIdle {
                assertNull(ws.state.value.pane)
                assertEquals(words, JSONObject(ws.state.value.saved).string("first_message"))
            }
        }
        val words = "整理这段文字。"
        compose.runOnIdle { vm.startNew("codex", open = false) }
        arrive("codex", "")
        compose.runOnIdle {
            ws.edit("first_message", words)
            assertTrue(vm.aimNew("claude"))
        }
        arrive("claude", words)
        compose.runOnIdle { assertTrue(vm.aimNew("codex")) }
        arrive("codex", words)
        compose.runOnIdle {
            val before = ws.state.value
            assertFalse(vm.aimNew("missing"))
            assertEquals(before, ws.state.value)
            ws.addReference(JSONObject().put("kind", "chat").put("id", "example"))
        }
        compose.waitUntil(10_000) { JSONObject(ws.state.value.saved).hasNewExtras() }
        compose.runOnIdle {
            val before = ws.state.value
            assertFalse(vm.aimNew("claude"))
            assertTrue(vm.aimNew("codex"))
            assertEquals(before, ws.state.value)
            assertNull(vm.state.value.pendingNew)
            // Visit without carrying anything to inspect the draft left behind.
            vm.startNew("claude", open = false)
        }
        arrive("claude", "")
    }
}
