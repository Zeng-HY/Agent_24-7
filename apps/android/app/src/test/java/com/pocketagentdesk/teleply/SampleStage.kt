package com.pocketagentdesk.teleply

import android.graphics.Bitmap
import android.view.View
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.compose.viewModel
import java.io.File

/** The whole app on the sample computer, for the tests of the main page, of the list on the left and of the panel. */
internal class SampleStage(private val compose: ComposeContentTestRule, private val theme: String = "light",
                           private val api: () -> ReadApi = { SampleApi() }) {
    lateinit var vm: ReaderViewModel
    private lateinit var view: View

    /** Signed in, the computer chosen, its conversations there. */
    fun open() {
        compose.setContent {
            view = LocalView.current
            vm = viewModel(factory = object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T = ReaderViewModel(UiMemoryStore(), apiFactory = { FixtureApi() }) as T
            })
            val s by vm.state.collectAsState()
            TeleplyTheme(theme) { ReaderApp(s, vm) }
        }
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        compose.runOnIdle { vm.fixtureApi = api; vm.fixture(); vm.login("demo", "test") }
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        compose.onNodeWithText("测试电脑 A").performClick()
        compose.waitUntil(10_000) { vm.state.value.screen == Screen.Chats && !vm.state.value.busy && vm.desk.state.value.on && vm.workspace.state.value.ready }
        compose.waitForIdle()
    }

    /** What stands on the screen now, as build/ui-evidence/[name].png. */
    fun shot(name: String) = compose.runOnIdle {
        val root = view.rootView
        val picture = Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888)
        root.draw(android.graphics.Canvas(picture))
        File("build/ui-evidence/$name.png").apply { parentFile?.mkdirs() }.outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
        picture.recycle()
    }
}
