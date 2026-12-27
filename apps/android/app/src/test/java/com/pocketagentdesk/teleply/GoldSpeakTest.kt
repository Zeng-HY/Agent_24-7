package com.pocketagentdesk.teleply

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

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
        assertFalse(t.canOpen(list.copy(screen = Screen.Reading)))
        assertFalse(t.canOpen(list.copy(busy = true)))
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
}
