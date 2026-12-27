package com.pocketagentdesk.teleply

import androidx.compose.runtime.collectAsState
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ConsoleLayoutTest {
    private fun chat(id: String, app: String = "codex", status: String = "idle", updated: Long = 0) =
        Chat(id,id,app=app,status=status,updated=updated)
    private val a = chat("a",status="running")
    private val b = chat("b","claude")
    private val c = chat("c",updated=2)
    private val d = chat("d",updated=3)
    private fun group(vararg chats: Chat, sort: String = "manual") = LayoutGroup("g1","g1",chats.map(::chatKey),sort)
    private fun sections(layout: ConsoleLayout, chats: List<Chat> = listOf(a,b,c,d), rows: Map<String,Chat> = emptyMap(),
                         source: String = "all", status: String = "all", more: Boolean = false) =
        mineSections(chats,layout,rows,emptySet(),source,status,more)

    @Test fun parsesGroupsAndFirstChainWithManualFallback() {
        val layout = parseConsoleLayout(JSONObject("""{"pinned":["a"],"pinned_sort":"updated","groups":[{"id":"g1","name":"a","sort":"updated","items":["b"]},{"id":"g2","name":"b","sort":"x"}],"chains":[{"keys":["codex:a","claude:b"],"latest":"claude:b"},{"keys":["codex:a"],"latest":"x"}]}"""))
        assertEquals(listOf("a"),layout.pinned)
        assertEquals("updated",layout.pinnedSort)
        assertEquals(listOf(LayoutGroup("g1","a",listOf("b"),"updated"),LayoutGroup("g2","b",emptyList(),"manual")),layout.groups)
        assertEquals(mapOf("codex:a" to "claude:b","claude:b" to "claude:b"),layout.chainLatest)
        assertTrue(parseConsoleLayout(JSONObject()).chainLatest.isEmpty())
    }
    @Test fun ordersSectionsAndSkipsMissingKeys() {
        val parts = sections(ConsoleLayout(listOf(chatKey(a)),groups=listOf(group(b,chat("x")))))
        assertEquals(listOf("__pinned__","g1","__other__"),parts.map { it.id })
        assertEquals(listOf(listOf(a),listOf(b),listOf(c,d)),parts.map { it.rows })
    }
    @Test fun supplementsMissingPageRowAndSkipsMalformedRow() {
        val rows = parseLayoutRows(JSONObject("""{"rows":{"codex:y":{"id":"y","app":"codex","title":"y"},"bad":{}}}"""))
        assertEquals(setOf("codex:y"),rows.keys)
        val y = rows.getValue("codex:y")
        assertEquals(listOf(y),sections(ConsoleLayout(groups=listOf(group(y))),rows=rows).first().rows)
    }
    @Test fun hidesChainOnlyWhenLatestPlaced() {
        val layout = ConsoleLayout(groups=listOf(group(b)),chainLatest=mapOf(chatKey(c) to chatKey(b)))
        assertFalse(c in sections(layout).last().rows)
        assertTrue(c in sections(layout.copy(groups=emptyList())).last().rows)
    }
    @Test fun filtersPlacedRowsWithoutLeakingThemToOther() {
        val parts = sections(ConsoleLayout(listOf(chatKey(a)),groups=listOf(group(b))),source="codex",status="idle")
        assertEquals(listOf("g1","__other__"),parts.map { it.id })
        assertTrue(parts.first().rows.isEmpty())
        assertEquals(listOf(c,d),parts.last().rows)
    }
    @Test fun sortsByUpdatedOrStoredOrder() {
        fun ordered(sort: String) = sections(ConsoleLayout(groups=listOf(group(c,d,sort=sort)))).first().rows
        assertEquals(listOf(d,c),ordered("updated"))
        assertEquals(listOf(c,d),ordered("manual"))
    }
    @Test fun keepsEmptyGroupAndMoreDestination() {
        val layout = ConsoleLayout(groups=listOf(group()))
        assertEquals(listOf("g1"),sections(layout,emptyList()).map { it.id })
        assertEquals(listOf("g1","__other__"),sections(layout,emptyList(),more=true).map { it.id })
    }
    @Test fun displayOptionsAndUnknownPreference() {
        assertEquals("project",validListGroup("project"))
        assertEquals("mine",validListGroup("x"))
        assertEquals(listOf("mine","none","project","app"),ListGroups.map { it.first })
    }
    @Test fun fixturePinCreateAndMissingDelete() = runBlocking {
        val api = FixtureApi()
        suspend fun write(body: JSONObject) = api.detail("a","console/layout",emptyMap(),body)
        val key = chatKey(api.world.firstPage()[1])
        val pinned = parseConsoleLayout(write(JSONObject().put("action","move_item").put("target_kind","pinned").put("key",key)))
        assertTrue(pinned.isPinned(key))
        assertFalse(key in pinned.groups.single().items)
        val created = write(JSONObject().put("action","create_group").put("name","a"))
        assertEquals(created.getString("created_group_id"),parseConsoleLayout(created).groups.first().id)
        try { write(JSONObject().put("action","delete_group").put("group_id","x")); fail() }
        catch (e: ServiceFailure) { assertEquals("找不到这个分组",e.detail) }
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],qualifiers="w412dp-h892dp-xxhdpi",application=android.app.Application::class)
class ConsoleLayoutMenuTest {
    @get:Rule val compose = createComposeRule()
    @Test fun longPressDemoGroupMemberShowsThreeActions() {
        val vm = ReaderViewModel(UiMemoryStore(),apiFactory={ FixtureApi() })
        compose.setContent { TeleplyTheme("light") { ReaderApp(vm.state.collectAsState().value,vm) } }
        compose.onNodeWithContentDescription("设置").performClick()
        compose.onNodeWithText("开发者选项").performScrollTo().performClick()
        compose.onNodeWithText("本地示例").performScrollTo().performClick()
        compose.onNodeWithText("进入示例").performClick()
        compose.onNodeWithText("测试电脑 A").performClick()
        compose.waitUntil(10000) { vm.state.value.layout?.groups?.isNotEmpty() == true }
        val state = vm.state.value
        val key = state.layout!!.groups.first().items.single()
        val title = state.chats.first { chatKey(it) == key }.title
        compose.onNodeWithTag("chat-list").performScrollToNode(hasText(title))
        compose.onNodeWithText(title).performTouchInput { longClick() }
        for (label in listOf("置顶","移到分组…","移出分组")) compose.onNodeWithText(label).assertIsDisplayed()
    }
}
