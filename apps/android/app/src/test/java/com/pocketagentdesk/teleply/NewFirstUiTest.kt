package com.pocketagentdesk.teleply

import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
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
@Config(sdk=[35], qualifiers="zh-rCN-w412dp-h892dp-xxhdpi", application=android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NewFirstUiTest {
    @get:Rule val compose=createComposeRule()
    private lateinit var view:android.view.View
    private lateinit var c:WorkspaceController

    private fun show(theme:String) {
        val api=object:ReadApi by FixtureApi() {
            override suspend fun detail(device:String,route:String,query:Map<String,String?>,body:JSONObject?)=when(route) {
                "chat/new/draft" -> JSONObject().put("request_id","b".repeat(32))
                "chat/new/options" -> firstMenu()
                "chat/folders" -> JSONObject("""{"items":[{"name":"Alpha","path":"alpha"},{"name":"Beta","path":"beta"}]}""")
                else -> JSONObject()
            }
        }
        val catalog=AgentCatalogSnapshot.fromServer(firstCatalog().agents+
            AgentCatalogSnapshot.Builtin.agents.filter { it.id!="codex" }+FixtureWorld.TESTING_AGENT.copy(id="antigravity"))
        val reader=ReaderState(fixture=true,device=Computer("device","demo",true),app="codex",catalog=catalog,
            sources=SourceInfo("device",catalog.order))
        compose.setContent {
            view=LocalView.current
            val vm=remember { ReaderViewModel(TestStore()) { api } }
            c=vm.workspace
            val state by c.state.collectAsState()
            LaunchedEffect(Unit) {
                c.catalog={catalog}
                c.bind(ChatKey("demo","device","@new","codex"),api,true)
                c.panel("new")
            }
            TeleplyTheme(theme) {
                CompositionLocalProvider(LocalAgentCatalog provides catalog) {
                    MenuHost { SheetHost { NewChatSheet(vm,state,reader) } }
                }
            }
        }
        compose.waitForIdle()
        checkSend(theme, false)
        compose.onNodeWithTag("new-message").performTextInput("Test")
        compose.onNodeWithTag("new-fast").performClick()
        compose.onNodeWithTag("new-effort").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.SetProgress) { it(2f) }
        compose.waitForIdle()
        checkSend(theme, true)
    }

    private fun checkSend(theme: String, enabled: Boolean) {
        val button = compose.onNodeWithTag("new-send").assertIsDisplayed()
        if (enabled) button.assertIsEnabled() else button.assertIsNotEnabled()
        val bounds = button.fetchSemanticsNode().boundsInWindow
        compose.runOnIdle {
            val root=view.rootView
            val image=android.graphics.Bitmap.createBitmap(root.width,root.height,android.graphics.Bitmap.Config.ARGB_8888)
            root.draw(android.graphics.Canvas(image))
            val disc = if (enabled) 0xFF000000 else if (theme == "dark") 0xFF484848 else 0xFFE5E5E5
            val arrow = if (enabled) 0xFFE7BF43 else if (theme == "dark") 0xFFB8B8B8 else 0xFF777777
            var background = 0
            var glyph = 0
            for (y in bounds.top.toInt() until bounds.bottom.toInt()) {
                for (x in bounds.left.toInt() until bounds.right.toInt()) {
                    when (image.getPixel(x, y)) {
                        disc.toInt() -> background++
                        arrow.toInt() -> glyph++
                    }
                }
            }
            val suffix = if (enabled) "" else "-disabled"
            java.io.File("build/ui-evidence/new-first-$theme$suffix.png").apply { parentFile?.mkdirs() }.outputStream().use {
                image.compress(android.graphics.Bitmap.CompressFormat.PNG,100,it)
            }
            image.recycle()
            assertTrue("Missing send disc $theme$suffix", background > bounds.width * bounds.height / 2)
            assertTrue("Missing arrow $theme$suffix", glyph > 10)
        }
    }

    @Test fun lightConfirmationIsSeparateFromDragging() {
        show("light")
        compose.onNodeWithTag("new-permission").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.SetProgress) { it(2f) }
        compose.onNodeWithTag("new-permission-confirm").assertExists()
        assertFalse(JSONObject(c.state.value.saved).optBoolean("permission_confirmed"))
        compose.onNodeWithTag("new-permission-confirm").performClick()
        compose.waitForIdle()
        assertTrue(JSONObject(c.state.value.saved).getBoolean("permission_confirmed"))
    }

    @Test fun darkModesAndTimedCancellation() {
        show("dark")
        compose.onNodeWithTag("new-permission").performTouchInput { click(centerRight) }
        compose.onNodeWithTag("new-permission-confirm").assertExists()
        compose.mainClock.advanceTimeBy(4300)
        compose.onNodeWithTag("new-permission-confirm").assertDoesNotExist()
        compose.onNodeWithTag("new-plan-mode").performClick()
        compose.onNodeWithTag("new-managed").performClick()
        compose.onNodeWithTag("new-plan").assertExists()
        compose.waitForIdle()
        val saved=JSONObject(c.state.value.saved)
        assertEquals("managed",saved.string("new_mode"))
        assertEquals("ultra",saved.string("new_effort"))
        assertEquals("fast",saved.string("new_speed"))
        assertFalse(saved.has("new_permission"))
    }
}
