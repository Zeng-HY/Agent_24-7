package com.pocketagentdesk.teleply

import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

/**
 * 11-29 注册开没开 (handoff-1129-signup-flag §2、§3): not a bare Boolean any more. 还不知道, 开着 and 没开 are told apart,
 * a read that fails leaves the state as it was (so a service out of reach at launch is not 没开), and the read comes
 * again when 登录 shows, when the app comes back to it after ten minutes, after a sign-in that failed, and when
 * 重新检查是否开放注册 is tapped — one at a time, quietly.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SignupFlagTest {
    private val dispatcher=StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }

    /**
     * The service's `/account/config`: [email] is what it says about sign-ups, null is an address that does not answer.
     * [gate], when set, holds a read open so a test can look at the page while it is under way.
     */
    private class SignupApi:TestApi() {
        var email:Boolean?=null
        var gate:CompletableDeferred<Unit>?=null
        var reads=0
        override fun forSource(app:String):ReadApi=this
        override suspend fun accountConfig():JSONObject {
            reads++
            gate?.await()
            val said=email ?: throw IOException("连不上服务器")
            return JSONObject().put("version","test").put("email_enabled",said)
        }
        // A wrong password is the relay's own 400 with its words (relay_accounts.py login, relay_service.py).
        override suspend fun login(name:String,password:String) {
            if(password!="test") throw ServiceFailure(400,detail="账号或密码错误")
            expired=false
        }
    }

    /** A fresh phone on [api], its clock at [clock]: the app starts as it opens. */
    private fun TestScope.phone(api:SignupApi,clock:()->Long):ReaderViewModel =
        ReaderViewModel(TestStore(),now=clock) { api }.also { advanceUntilIdle() }

    private fun signup(vm:ReaderViewModel)=vm.state.value.emailSignup

    @Test fun aFirstReadThatFailedLeavesItUnknownNotClosed() = runTest(dispatcher) {
        // The user's 11-29 screenshot: the relay was restarting, the first read failed, 登录 said 暂未开放注册.
        val api=SignupApi().apply { expired=true }
        val vm=phone(api) { 0L }
        assertEquals(Screen.Login,vm.state.value.screen)
        assertEquals(EmailSignup.Unknown,signup(vm))
        assertFalse(vm.state.value.emailSignupReading)
        assertEquals(1,api.reads)                       // 启动时读了一次
        assertFalse(vm.state.value.busy)                // 读的时候不挡登录
    }

    @Test fun theLoginPageAsksAgainAndThenSaysOpen() = runTest(dispatcher) {
        val api=SignupApi().apply { expired=true }
        val vm=phone(api) { 0L }
        assertEquals(EmailSignup.Unknown,signup(vm))
        // 登录页出现（同一次启动里画了出来），网络又通了：这次服务器说开着。
        api.email=true
        vm.live(true);advanceUntilIdle()
        assertEquals(EmailSignup.Open,signup(vm))
        assertEquals(2,api.reads)
    }

    /**
     * 11-29 复审：启动时那句「连不上服务器…」和后来读通的「创建账号」不能同时挂着。安静的那次读成功时，如果还没有登录、
     * 挂着的正是以「连不上服务器」开头的那句，就把它收掉；登录自己的字（账号或密码错误）说的不是能不能连上服务器，不动。
     */
    @Test fun theQuietReadThatWorksTakesDownTheServersWordsButNotASignInErrors() = runTest(dispatcher) {
        val api=SignupApi().apply { expired=true }
        val vm=phone(api) { 0L }
        assertEquals("连不上服务器，请检查网络后重试。",vm.state.value.error)
        api.email=true
        vm.live(true);advanceUntilIdle()
        assertEquals(EmailSignup.Open,signup(vm))                 // 「创建账号」的那一边
        assertNull(vm.state.value.error)                          // 自相矛盾那句没了
        // 登录失败自己的话留着：它不是「连不上服务器」，读通了也不能替它消失。
        val other=SignupApi().apply { expired=true }
        val second=phone(other) { 0L }
        assertEquals("连不上服务器，请检查网络后重试。",second.state.value.error)
        other.email=true
        second.login("someone@example.invalid","wrong");advanceUntilIdle()
        assertEquals(EmailSignup.Open,signup(second))             // 登录失败之后那次安静读也读通了
        assertEquals("账号或密码错误",second.state.value.error)
    }

    @Test fun aServiceThatSaysNoShowsNotOpenAndIsNotAskedAgainYet() = runTest(dispatcher) {
        val api=SignupApi().apply { email=false;expired=true }
        val vm=phone(api) { 0L }
        assertEquals(EmailSignup.Closed,signup(vm))
        assertEquals(1,api.reads)
        // 十分钟以内再出现登录页、回到前台：答案还新，不再问。
        vm.live(true);advanceUntilIdle();vm.live(false);vm.live(true);advanceUntilIdle()
        assertEquals(EmailSignup.Closed,signup(vm))
        assertEquals(1,api.reads)
    }

    @Test fun comingBackToTheFrontAsksOnceTheAnswerIsTenMinutesOld() = runTest(dispatcher) {
        var clock=0L
        val api=SignupApi().apply { email=true;expired=true }
        val vm=phone(api) { clock }
        assertEquals(EmailSignup.Open,signup(vm))
        vm.live(false);advanceUntilIdle();assertEquals(1,api.reads)       // 后台不问
        clock=5*60*1000L
        vm.live(true);advanceUntilIdle();assertEquals(1,api.reads)        // 还不到十分钟
        clock=11*60*1000L
        api.email=false
        vm.live(true);advanceUntilIdle()                                  // 回到前台、停在登录页，答案老了：再问
        assertEquals(2,api.reads)
        assertEquals(EmailSignup.Closed,signup(vm))
    }

    @Test fun aSignInThatFailedAsksAgainWhileTheQuestionIsOpen() = runTest(dispatcher) {
        val api=SignupApi().apply { expired=true }
        val vm=phone(api) { 0L }
        assertEquals(EmailSignup.Unknown,signup(vm))
        // 密码错也是一次机会：网络已经通了，顺手再问一次。
        api.email=true
        vm.login("someone@example.invalid","wrong");advanceUntilIdle()
        assertEquals(Screen.Login,vm.state.value.screen)
        assertEquals(EmailSignup.Open,signup(vm))
        assertEquals(2,api.reads)
        // 已经知道的答案不会被一次登录失败推翻：不再问。
        vm.login("someone@example.invalid","wrong");advanceUntilIdle()
        assertEquals(2,api.reads)
        assertEquals(EmailSignup.Open,signup(vm))
    }

    @Test fun theRecheckButtonAsksAgainHoweverFreshTheAnswerIs() = runTest(dispatcher) {
        val api=SignupApi().apply { email=true;expired=true }
        val vm=phone(api) { 0L }
        assertEquals(EmailSignup.Open,signup(vm))
        api.email=false
        vm.checkSignup();advanceUntilIdle()
        assertEquals(2,api.reads)
        assertEquals(EmailSignup.Closed,signup(vm))
    }

    @Test fun anAnswerAboutTheOldAddressIsNotTheNewAddresss() = runTest(dispatcher) {
        // 地址 A 的回答挂在那儿，这时换到地址 B：A 的「没开」不算数，B 说开着才作数。
        val a=SignupApi().apply { expired=true }
        val b=SignupApi().apply { email=true;expired=true }
        val vm=ReaderViewModel(TestStore(),now={0L}) { origin -> if("b.example" in origin) b else a }
        advanceUntilIdle()
        assertEquals(EmailSignup.Unknown,signup(vm))
        a.email=false;a.gate=CompletableDeferred()
        vm.checkSignup();advanceUntilIdle()                     // A 读着，还没答
        assertTrue(vm.state.value.emailSignupReading)
        vm.connect("https://b.example");advanceUntilIdle()
        assertEquals("https://b.example/",vm.state.value.origin)
        assertEquals(EmailSignup.Open,signup(vm))
        assertFalse(vm.state.value.emailSignupReading)
        a.gate!!.complete(Unit);advanceUntilIdle()               // A 晚到的回答落不下来
        assertEquals(EmailSignup.Open,signup(vm))
        assertEquals("https://b.example/",vm.state.value.origin)
    }

    @Test fun oneReadAtATimeAndNothingOnThePageChangesWhileItRuns() = runTest(dispatcher) {
        val api=SignupApi().apply { expired=true }
        val vm=phone(api) { 0L }
        assertEquals(EmailSignup.Unknown,signup(vm))
        api.email=true;api.gate=CompletableDeferred()
        val error=vm.state.value.error
        vm.live(true);advanceUntilIdle()
        assertEquals(2,api.reads)
        assertTrue(vm.state.value.emailSignupReading)
        assertFalse(vm.state.value.busy)                         // 读不挡登录按钮
        assertEquals(error,vm.state.value.error)                 // 读的时候不弹错误
        vm.live(true);vm.checkSignup();vm.live(true);advanceUntilIdle()
        assertEquals(2,api.reads)                                // 同一时间只有一次在读
        assertEquals(error,vm.state.value.error)
        api.gate!!.complete(Unit);advanceUntilIdle()
        assertEquals(EmailSignup.Open,signup(vm))
        assertFalse(vm.state.value.emailSignupReading)
        assertEquals(2,api.reads)
    }

    @Test fun aReadThatFailedKeepsTheAnswerItHad() = runTest(dispatcher) {
        var clock=0L
        val api=SignupApi().apply { email=true;expired=true }
        val vm=phone(api) { clock }
        assertEquals(EmailSignup.Open,signup(vm))
        clock=11*60*1000L;api.email=null                         // 十分钟后这次读不到
        val error=vm.state.value.error
        vm.live(true);advanceUntilIdle()
        assertEquals(2,api.reads)
        assertEquals(EmailSignup.Open,signup(vm))                // 「开着」保持「开着」
        assertFalse(vm.state.value.emailSignupReading)
        assertEquals(error,vm.state.value.error)                 // 失败不弹任何错误
    }

    @Test fun theLocalDemoNeverAsks() = runTest(dispatcher) {
        val api=SignupApi().apply { email=true;expired=false }
        val vm=phone(api) { 0L }
        assertEquals(1,api.reads)
        vm.fixture();advanceUntilIdle()
        assertTrue(vm.state.value.fixture)
        vm.live(true);advanceUntilIdle()
        vm.checkSignup();advanceUntilIdle()
        assertEquals(1,api.reads)                                // 示例照旧，不问也不显示
        assertEquals(EmailSignup.Unknown,signup(vm))
        assertFalse(vm.state.value.emailSignupReading)
    }
}
