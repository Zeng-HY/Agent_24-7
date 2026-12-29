package com.pocketagentdesk.teleply

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@OptIn(ExperimentalCoroutinesApi::class)
class GoldSpeakTest {
    private val dispatcher = StandardTestDispatcher()
    private val item = DeskItem("claude:same:1", "claude", "项目", "图表")
    private val list = ReaderState(screen = Screen.Chats, scope = "owner", origin = "https://test.invalid",
        device = Computer("pc", "工作电脑", true))

    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun reset() { Dispatchers.resetMain() }

    @Test fun exactMemberNotGroupOrCurrentAssistant() {
        val other = DeskRecord("codex:same:1", "codex", "same:1", title = "另一件")
        val t = requireNotNull(item.speakTarget(list, other))
        assertEquals(ChatKey("owner", "pc", "same:1", "claude"), t.key)
        assertEquals(item.key, chatKey(t.chat))
        assertTrue(t.label.endsWith("项目 · 图表"))
        assertFalse(t.canOpen(list.copy(scope = "stranger")))
        assertFalse(t.canOpen(list.copy(origin = "https://another.invalid")))
        assertFalse(t.canOpen(list.copy(device = list.device!!.copy(id = "other"))))
        assertFalse(t.canOpen(list.copy(hidden = setOf(item.key))))
        assertFalse(t.canOpen(list.copy(expired = true)))
        assertTrue(t.canOpen(list.copy(screen = Screen.Reading)))
        assertFalse(t.canOpen(list.copy(screen = Screen.Reading, busy = true)))
        assertTrue(t.canOpen(list.copy(busy = true)))
        assertTrue(t.canOpen(list.copy(busy = true, listRefreshing = true)))
        for (key in listOf("codex:b", "claude:", "grp:a", "claude:new:abc", "noId"))
            assertNull(item.copy(key = key).speakTarget(list, null))
        assertNull(item.speakTarget(list.copy(catalog = AgentCatalogSnapshot.fromServer(listOf(
            AgentInfo("claude", caps = AgentCapabilities(read = true))))), null))
    }

    @Test fun waitsForRealDraftAndAppendsOnceEvenWhenHistoryFails() = runTest(dispatcher) {
        val api = object : TestApi() {
            override suspend fun history(device: String, chat: String, before: String?, around: String?, count: Int): Page<Message> =
                throw ServiceFailure(503)
        }
        val store = TestStore()
        val vm = ReaderViewModel(store) { api }
        advanceUntilIdle()
        vm.connect(list.origin); advanceUntilIdle()
        vm.login("sample", "test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        val target = requireNotNull(item.speakTarget(vm.state.value, null))
        val k = target.key
        val others = listOf(k.copy(app = "codex"), k.copy(scope = "other"), k.copy(device = api.b.id), k.copy(chat = "other"))
        for (other in others) store.draft(other, "不能拼过来")
        store.draft(k, "保留空格  ")
        vm.goldSpeak.review(target, "新的一句")
        advanceUntilIdle()
        assertEquals(Screen.Reading, vm.state.value.screen)
        assertEquals(k.app, vm.state.value.app)
        assertEquals(item.key, chatKey(requireNotNull(vm.state.value.chat)))
        assertNotNull(vm.state.value.error)
        assertEquals("保留空格  ", store.draft(k))
        vm.live(false); advanceUntilIdle()
        assertEquals("保留空格  \n新的一句", vm.composer.state.value.draft)
        vm.live(false); advanceUntilIdle()
        assertEquals("保留空格  \n新的一句", store.draft(k))
        assertTrue(vm.composer.state.value.submissions.isEmpty())
        for (other in others) assertEquals("不能拼过来", store.draft(other))
    }

    private fun TestScope.connected(api: TestApi, store: TestStore = TestStore(), fixture: Boolean = false): ReaderViewModel {
        val vm = ReaderViewModel(store) { api }
        advanceUntilIdle()
        if (fixture) { vm.fixtureApi = { api }; vm.fixture() } else vm.connect(list.origin)
        advanceUntilIdle()
        vm.login("sample", "test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        return vm
    }

    @Test fun reviewInPlaceKeepsDraftAndHistory() = runTest(dispatcher) {
        val api = TestApi()
        val store = TestStore()
        val vm = connected(api, store)
        val target = requireNotNull(item.speakTarget(vm.state.value, null))
        store.draft(target.key, "草稿")
        vm.open(target.chat); advanceUntilIdle()
        vm.live(false); advanceUntilIdle()
        val reads = api.pages.size
        assertTrue(reads > 0)
        vm.goldSpeak.review(target, "补充"); advanceUntilIdle()
        assertEquals(reads, api.pages.size)
        assertEquals("草稿补充", vm.composer.state.value.draft)
        assertTrue(vm.composer.state.value.submissions.isEmpty())
    }

    @Test fun legacyReleaseWithoutVoiceStillOpens() = runTest(dispatcher) {
        val vm = connected(TestApi(), fixture = true)
        val target = requireNotNull(item.speakTarget(vm.state.value, null))
        val session = requireNotNull(vm.goldSpeak.start(RuntimeEnvironment.getApplication(), target, GoldSpeakAnchor()))
        runCurrent()
        assertTrue(session.unavailable)
        assertNull(session.offers)
        assertTrue(session.silent)
        session.release()
        advanceUntilIdle()
        assertEquals(item.key, vm.state.value.chat?.let(::chatKey))
    }

    @Test fun changingConversationOrScreenCancels() = runTest(dispatcher) {
        val vm = connected(TestApi(), fixture = true)
        val target = requireNotNull(item.speakTarget(vm.state.value, null))
        vm.open(target.chat); advanceUntilIdle()
        fun hold() {
            requireNotNull(vm.goldSpeak.start(RuntimeEnvironment.getApplication(), target, GoldSpeakAnchor(), true) { fail() })
            runCurrent()
            assertNotNull(vm.goldSpeak.session)
        }
        hold()
        vm.open(target.chat.copy(id = "other")); advanceUntilIdle()
        assertNull(vm.goldSpeak.session)
        hold()
        vm.settings(); advanceUntilIdle()
        assertNull(vm.goldSpeak.session)
    }
}
