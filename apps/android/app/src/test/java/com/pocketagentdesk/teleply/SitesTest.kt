package com.pocketagentdesk.teleply

import java.util.Locale
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import org.junit.*
import org.junit.Assert.*

/** A phone's storage that is [fresh] (nothing ever kept: SettingsStore.untouched) until an address is saved in it. */
private class SiteStore(var fresh: Boolean, val inner: TestStore = TestStore()) : ReaderStore by inner {
    val prefs get() = inner.prefs
    override suspend fun untouched() = fresh
    override suspend fun setOrigin(origin: String) { fresh = false; inner.setOrigin(origin) }
}

/**
 * One site's relay, nobody signed in until it accepts a sign-in. [refuse]: how every sign-in is turned down (null:
 * accepted); [wait]: how long a sign-in takes; [down]: its /account/config does not answer.
 */
private class SiteApi(val refuse: Exception? = null, val wait: Long = 0, val down: Boolean = false) : TestApi() {
    var logins = 0
    init { expired = true }
    override suspend fun accountConfig(): org.json.JSONObject {
        if (down) throw java.io.IOException("no route")
        return org.json.JSONObject().put("version", "test")
    }
    override suspend fun login(name: String, password: String) {
        logins++
        if (wait > 0) delay(wait)
        refuse?.let { throw it }
        expired = false
    }
}

/** 服务所在地 (12-07): a fresh install's site, switching sites, and the sign-in that finds the account on the other site. */
@OptIn(ExperimentalCoroutinesApi::class)
class SitesTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }
    private val home = "https://app.pocketagentdesk.com/"
    private val there = "https://global.pocketagentdesk.com/"
    /** 遥应通知 signed out (ReaderViewModel.pushSignedOut), by every phone of the test. */
    private var pushes = 0
    /** The app on the 中国大陆 relay [china] and the 海外 relay [global], as it opens. */
    private fun TestScope.phone(store: ReaderStore, china: ReadApi, global: ReadApi): ReaderViewModel =
        ReaderViewModel(store) { origin -> if ("global" in origin) global else china }.also { it.pushSignedOut = { pushes++ }; advanceUntilIdle() }

    @Test fun theFirstLanguageAloneChoosesTheSite() {
        assertEquals(TeleplySite.China, firstSite(Locale.forLanguageTag("zh-CN").language))
        assertEquals(TeleplySite.China, firstSite(Locale.forLanguageTag("zh-Hant-TW").language))
        assertEquals(TeleplySite.Global, firstSite(Locale.forLanguageTag("en-US").language))
        assertEquals(TeleplySite.Global, firstSite(Locale.forLanguageTag("ja-JP").language))
        assertEquals(TeleplySite.Global, firstSite(""))
    }

    @Test fun sitesAreKnownByTheirAddress() {
        assertEquals(TeleplySite.China, siteOf(""))                              // empty: the built-in default
        assertEquals(TeleplySite.China, siteOf(home))
        assertEquals(TeleplySite.Global, siteOf(GlobalOrigin))
        assertNull(siteOf("https://example.invalid/"))
        assertNull(siteOf(OldDefaultOrigin))
        assertNull(siteOf("fixture://local"))
        assertEquals("cn", TeleplySite.China.id); assertEquals("global", TeleplySite.Global.id)
        assertEquals(TeleplySite.Global, TeleplySite.China.other); assertEquals(TeleplySite.China, TeleplySite.Global.other)
        assertEquals("example.invalid", customHost("https://example.invalid/"))
        assertEquals("服务所在地：中国大陆", siteLine(""))
        assertEquals("服务所在地：海外", siteLine(there))
        assertEquals("服务所在地：自定义地址 example.invalid", siteLine("https://example.invalid/"))
    }

    @Test fun aWrongPasswordIsKnownInBothForms() {
        assertTrue(isBadLogin(ServiceFailure(400, "bad_login", "账号或密码错误")))
        assertTrue(isBadLogin(ServiceFailure(400, detail = "账号或密码错误")))     // the 中国大陆 relay before its update
        assertTrue(isBadLogin(ServiceFailure(400, "bad_login")))
        assertFalse(isBadLogin(ServiceFailure(400, detail = "请输入账号与密码。")))
        assertFalse(isBadLogin(ServiceFailure(429, detail = "账号或密码错误")))
        assertFalse(isBadLogin(ServiceFailure(401)))
    }

    @Test fun aFreshInstallStartsOnTheSiteOfItsLanguageOnce() = runTest(dispatcher) {
        for ((language, origin) in listOf("zh" to DefaultOrigin, "en" to GlobalOrigin)) {
            val store = SiteStore(fresh = true); val asked = mutableListOf<String>()
            val vm = ReaderViewModel(store, prepare = { chooseFirstSite(store, language) }) { address -> asked += address; SiteApi() }
            advanceUntilIdle()
            assertEquals(origin, store.prefs.origin)                         // saved, not left empty
            assertEquals(listOf(origin), asked)
            assertEquals(origin, vm.state.value.origin)
            assertEquals(Screen.Login, vm.state.value.screen)                 // where a fresh install lands today
            // The next start keeps it, whatever the phone's language is by then.
            ReaderViewModel(store, prepare = { chooseFirstSite(store, if (language == "zh") "en" else "zh") }) { SiteApi() }
            advanceUntilIdle()
            assertEquals(origin, store.prefs.origin)
        }
    }

    @Test fun aPhoneThatStartedBeforeStaysWhereItWas() = runTest(dispatcher) {
        for (language in listOf("zh", "en")) for (saved in listOf("", there, "https://example.invalid/")) {
            val store = SiteStore(fresh = false, TestStore(Preferences(origin = saved))); val asked = mutableListOf<String>()
            val vm = ReaderViewModel(store, prepare = { chooseFirstSite(store, language) }) { address -> asked += address; SiteApi() }
            advanceUntilIdle()
            assertEquals(saved, store.prefs.origin)                          // nothing written over it, an empty address included
            assertEquals(listOf(saved.ifBlank { DefaultOrigin }), asked)
            assertEquals(saved.ifBlank { DefaultOrigin }, vm.state.value.origin)
        }
    }

    @Test fun choosingASiteMovesThereClearsThePlaceAndSignsPushOut() = runTest(dispatcher) {
        val china = SiteApi(); val global = SiteApi(); val store = TestStore()
        val vm = phone(store, china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        vm.select(china.a); advanceUntilIdle()
        assertEquals(china.a.id, store.prefs.device)
        vm.chooseSite(TeleplySite.Global); advanceUntilIdle()
        assertEquals(there, store.prefs.origin)
        assertEquals("", store.prefs.scope); assertEquals("", store.prefs.device)        // the place belonged to the other site
        assertEquals(there, vm.state.value.origin); assertEquals(Screen.Login, vm.state.value.screen); assertNull(vm.state.value.account)
        assertEquals(1, pushes)                                                          // 遥应通知 as at 退出登录
        vm.chooseSite(TeleplySite.Global); advanceUntilIdle()                            // the site in use again: nothing more
        assertEquals(1, pushes); assertEquals(there, store.prefs.origin)
        vm.chooseSite(TeleplySite.China); advanceUntilIdle()                             // back: its own sign-in is still there
        assertEquals(home, store.prefs.origin); assertNotNull(vm.state.value.account); assertEquals(2, pushes)
    }

    @Test fun aSiteChosenOnLoginKeepsLoginOnScreen() = runTest(dispatcher) {
        val gate = CompletableDeferred<Unit>()
        val global = object : TestApi() {
            var configs = 0
            init { expired = true }
            override suspend fun accountConfig(): org.json.JSONObject {
                configs++
                if (configs > 1) gate.await()                                        // the start on 海外 waits here
                return org.json.JSONObject().put("version", "test")
            }
        }
        val vm = phone(TestStore(), SiteApi(), global)
        assertEquals(Screen.Login, vm.state.value.screen)
        vm.chooseSite(TeleplySite.Global); runCurrent()
        assertEquals(Screen.Login, vm.state.value.screen)                              // 登录 stays, not the mark
        assertTrue(vm.state.value.busy); assertEquals(there, vm.state.value.origin)
        gate.complete(Unit); advanceUntilIdle()
        assertEquals(Screen.Login, vm.state.value.screen); assertFalse(vm.state.value.busy)
    }

    @Test fun aSiteOutOfReachKeepsTheOneInUse() = runTest(dispatcher) {
        val store = TestStore()
        val vm = phone(store, SiteApi(), SiteApi(down = true))
        vm.chooseSite(TeleplySite.Global); advanceUntilIdle()
        assertEquals("连不上海外站，请检查网络后重试。", vm.state.value.error)
        assertEquals("", store.prefs.origin); assertEquals(DefaultOrigin, vm.state.value.origin)
        assertEquals(Screen.Login, vm.state.value.screen); assertEquals(0, pushes)
    }

    @Test fun theFirstSignInOnTheNewSiteLeavesPushAsAnySignInDoes() = runTest(dispatcher) {
        val vm = phone(TestStore(), SiteApi(), SiteApi())
        vm.chooseSite(TeleplySite.Global); advanceUntilIdle()
        assertEquals(1, pushes)                                                          // signed out as at 退出登录
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(there, vm.state.value.origin); assertNotNull(vm.state.value.account)
        assertEquals(1, pushes)                                                          // the sign-in itself does nothing to push (SitePushTest)
    }

    @Test fun refusedOnChinaAcceptedOnGlobalMovesThereAndSaysSo() = runTest(dispatcher) {
        val china = SiteApi(refuse = ServiceFailure(400, detail = "账号或密码错误"))   // the 中国大陆 relay before its update: no code
        val global = SiteApi(); val store = TestStore()
        val vm = phone(store, china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(1, china.logins); assertEquals(1, global.logins)
        assertEquals(there, store.prefs.origin); assertEquals(there, vm.state.value.origin)
        assertNotNull(vm.state.value.account); assertEquals(Screen.Devices, vm.state.value.screen); assertNull(vm.state.value.error)
        assertEquals("你的账号在海外站，已经切换过去", vm.state.value.accountNote)
        assertEquals("person@example.invalid", store.remembered(there))
        assertEquals(1, pushes)                                                          // the same way as the manual switch
    }

    @Test fun refusedOnGlobalAcceptedOnChinaMovesThere() = runTest(dispatcher) {
        val global = SiteApi(refuse = ServiceFailure(400, "bad_login", "账号或密码错误"))
        val china = SiteApi().apply { ownerDevices = listOf(a) }                         // one computer: straight to its list
        val store = TestStore(Preferences(origin = there))
        val vm = phone(store, china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(home, store.prefs.origin); assertEquals(Screen.Chats, vm.state.value.screen)
        assertEquals("你的账号在中国大陆站，已经切换过去", vm.state.value.notice)
        assertEquals(1, pushes)
    }

    @Test fun refusedOnBothStaysAndShowsOnlyItsOwnError() = runTest(dispatcher) {
        val china = SiteApi(refuse = ServiceFailure(400, detail = "账号或密码错误"))
        val global = SiteApi(refuse = ServiceFailure(400, "bad_login", "另一个站的话"))
        val store = TestStore(); val vm = phone(store, china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(1, china.logins); assertEquals(1, global.logins)
        assertEquals("", store.prefs.origin); assertEquals(DefaultOrigin, vm.state.value.origin); assertEquals(Screen.Login, vm.state.value.screen)
        assertEquals("账号或密码错误", vm.state.value.error); assertNull(vm.state.value.accountNote); assertNull(vm.state.value.account)
        assertEquals(0, pushes)
    }

    @Test fun theOtherSiteTooSlowOrOutOfReachChangesNothing() = runTest(dispatcher) {
        val failures = listOf(SiteApi(wait = 9_000), SiteApi(refuse = java.io.IOException("offline")), SiteApi(refuse = ServiceFailure(429, detail = "请在 31 秒后重试")))
        for (global in failures) {
            val china = SiteApi(refuse = ServiceFailure(400, "bad_login", "账号或密码错误"))
            val store = TestStore(); val vm = phone(store, china, global)
            val start = currentTime
            vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
            assertTrue(currentTime - start <= OtherSiteSignInMillis)                    // never waits past 8 s
            assertEquals(1, global.logins)
            assertEquals("", store.prefs.origin); assertEquals(DefaultOrigin, vm.state.value.origin); assertEquals(Screen.Login, vm.state.value.screen)
            assertEquals("账号或密码错误", vm.state.value.error); assertNull(vm.state.value.account); assertNull(vm.state.value.accountNote)
            assertEquals(0, pushes)
        }
    }

    @Test fun onlyAWrongAccountOrPasswordLooksElsewhere() = runTest(dispatcher) {
        val china = SiteApi(refuse = ServiceFailure(429, detail = "请在 31 秒后重试")); val global = SiteApi()
        val vm = phone(TestStore(), china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(1, china.logins); assertEquals(0, global.logins)
        assertEquals("请在 31 秒后重试", vm.state.value.error); assertEquals(DefaultOrigin, vm.state.value.origin)
    }

    @Test fun aCustomAddressGetsNoSecondTry() = runTest(dispatcher) {
        val only = SiteApi(refuse = ServiceFailure(400, "bad_login", "账号或密码错误")); val asked = mutableListOf<String>()
        val vm = ReaderViewModel(TestStore(Preferences(origin = "https://example.invalid/"))) { origin -> asked += origin; only }
        advanceUntilIdle()
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(1, only.logins)
        assertEquals(listOf("https://example.invalid/"), asked)
        assertEquals("账号或密码错误", vm.state.value.error); assertEquals("https://example.invalid/", vm.state.value.origin)
    }

    @Test fun eachTapTriesTheOtherSiteAtMostOnce() = runTest(dispatcher) {
        val china = SiteApi(refuse = ServiceFailure(400, "bad_login", "账号或密码错误"))
        val global = SiteApi(refuse = ServiceFailure(400, "bad_login", "账号或密码错误"))
        val vm = phone(TestStore(), china, global)
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(1, china.logins); assertEquals(1, global.logins)                   // and no try back from there
        vm.login("person@example.invalid", "secret-1"); advanceUntilIdle()
        assertEquals(2, china.logins); assertEquals(2, global.logins)
    }
}
