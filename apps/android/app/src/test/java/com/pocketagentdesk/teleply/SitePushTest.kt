package com.pocketagentdesk.teleply

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * 12-07: a change of site signs 遥应通知 out as 退出登录 does (ReaderViewModel.switchService → pushSignedOut →
 * PushController.signedOut → PushChannel.signedOut). Nothing turns it on again by itself, as after any sign-in today;
 * turned on in 设置 → 通知 (graph.push.enable(s.origin) → PushController.enable → PushChannel.register), it registers
 * with the new site.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class SitePushTest {
    @Test fun afterASiteChangePushStaysOffUntilTurnedOnAndThenRegistersThere() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.getSharedPreferences("native_push", Context.MODE_PRIVATE).edit().clear().commit()
        val calls = mutableListOf<String>()
        val channel = PushChannel(context, { origin ->
            object : TestApi() {
                override suspend fun pushRegister(token: String, label: String, version: String, language: String): JSONObject { calls += "register $origin"; return JSONObject() }
                override suspend fun pushUnregister(token: String): JSONObject { calls += "unregister $origin"; return JSONObject() }
            }
        }, "test")
        channel.register("https://app.pocketagentdesk.com/")                       // on 中国大陆, turned on in 设置 → 通知
        channel.signedOut()                                                          // the change of site
        assertFalse(channel.enabled.value)
        assertFalse(pushEnabledIn(context))                                          // so neither the boot receiver nor ensureRunning starts it
        channel.register("https://global.pocketagentdesk.com/")                     // turned on again in 设置 → 通知, now on 海外
        assertEquals(listOf("register https://app.pocketagentdesk.com/", "unregister https://app.pocketagentdesk.com/", "register https://global.pocketagentdesk.com/"), calls)
        assertTrue(channel.enabled.value)
        assertEquals("https://global.pocketagentdesk.com/", channel.origin())
        assertEquals("https://global.pocketagentdesk.com/", pushOriginIn(context))
    }
}
