package com.pocketagentdesk.teleply

import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A relay that says sign-ups are open, with nobody signed in yet. */
private class OpenSiteApi : TestApi() {
    init { expired = true }
    override suspend fun accountConfig(): org.json.JSONObject = org.json.JSONObject().put("version", "test").put("email_enabled", true)
}

/** 服务所在地 (12-07): the site in use is chosen, only the other one switches, an address set by hand is named by its host. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-xxhdpi", application = android.app.Application::class)
class SiteChoiceUiTest {
    @get:Rule val compose = createComposeRule()
    private fun option(label: String) = compose.onNode(hasText(label) and isSelectable())

    @Test fun theSiteInUseIsChosenAndOnlyTheOtherOneSwitches() {
        val picked = mutableListOf<TeleplySite>()
        compose.setContent { TeleplyTheme { SiteChoice(TeleplySite.China, null, enabled = true) { picked += it } } }
        compose.onNodeWithText("服务所在地").assertExists()
        option("中国大陆").assertIsSelected()
        option("海外").assertIsNotSelected().performClick()
        option("中国大陆").performClick()                                               // the site in use: nothing
        compose.runOnIdle { assertEquals(listOf(TeleplySite.Global), picked) }
    }

    @Test fun anAddressSetByHandChoosesNeitherAndABusyPageCannotSwitch() {
        val picked = mutableListOf<TeleplySite>()
        compose.setContent { TeleplyTheme { SiteChoice(null, "example.invalid", enabled = false) { picked += it } } }
        option("中国大陆").assertIsNotSelected()
        option("海外").assertIsNotSelected().assertIsNotEnabled().performClick()
        compose.onNodeWithText("自定义地址：example.invalid").assertExists()
        compose.runOnIdle { assertTrue(picked.isEmpty()) }
    }

    @Test fun theRegisterFormSwitchesSiteAndStaysOpen() {
        Diagnostics.setForTest(false)                                                // as ReaderUiScenarios.launch
        val china = OpenSiteApi(); val global = OpenSiteApi()
        val vm = ReaderViewModel(TestStore()) { origin -> if ("global" in origin) global else china }
        compose.setContent { TeleplyTheme { val s by vm.state.collectAsState(); ReaderApp(s, vm) } }
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        option("中国大陆").assertIsSelected()                                          // on 登录
        compose.onNodeWithText("创建账号").performClick()
        option("中国大陆").assertIsSelected()                                          // and on 创建账号
        option("海外").performClick()
        compose.waitUntil(10000) { vm.state.value.origin == "https://global.pocketagentdesk.com/" && !vm.state.value.busy }
        option("海外").assertIsSelected()
        compose.onNodeWithText("注册").assertExists()                                    // still 创建账号, now on 海外
        compose.runOnIdle { assertEquals(Screen.Login, vm.state.value.screen) }
    }
}
