package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

@OptIn(ExperimentalCoroutinesApi::class)
class DelegationTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { Dispatchers.resetMain() }

    @Test fun parsesNestedRecordsAndResolvesTheirOpenTargets() {
        val root = parseChat(JSONObject("""{"id":"a","app":"codex","children":[{"id":"b","title":"B","app":"deepseek",
          "kind":"delegated","parent_app":"codex","delegated_from":{"title":"A"},"children":[
          {"id":"c","app":"deepseek","kind":"subagent","parent":"b","parent_title":"B","readable":false},
          {"id":"d","app":"deepseek","kind":"subagent","readable":true}]}]}"""))
        val task = root.children.single()
        val (card,record) = task.children
        assertNull(parseChat(JSONObject("""{"id":"string","readable":"true"}""")).readable)
        assertNull(root.readable)
        assertNull(parseChat(JSONObject("""{"id":"null","readable":null}""")).readable)
        assertEquals("codex",task.parentApp)
        assertEquals("A",task.delegatedFromTitle)
        assertEquals(false,card.readable)
        assertSame(record,childTarget(record,task))
        assertSame(task,childTarget(task,root))
        assertSame(task,childTarget(card,task))
        assertEquals(Chat("b","B",app="deepseek"),childTarget(card,root.copy(id="b")))
    }

    @Test fun pollingRemovesNewlyDelegatedRootAndKeepsOlderLoadedRows() = runTest(dispatcher) {
        val parent = Chat("parent","主对话",app="codex",updated=40)
        val task = Chat("task","受派对话",app="claude",updated=30)
        val next = Chat("next","下一条",app="codex",updated=20)
        val older = Chat("older","旧对话",app="claude",updated=10)
        var linked = false
        val api = object : TestApi() {
            override suspend fun chatList(device:String, app:String, query:String, cursor:String?, sort:String, status:String, groupDelegated:Boolean):Page<Chat> {
                if (cursor != null) return Page(listOf(next,older))
                if (linked && groupDelegated) {
                    val child = task.copy(kind="delegated",parent=parent.id,parentApp=parent.app)
                    return Page(listOf(parent.copy(children=listOf(child),childCount=1),next),"page2",true)
                }
                return Page(listOf(parent,task),"page2",true)
            }
        }
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid"); advanceUntilIdle()
        vm.login("fixture","test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        vm.setGroupDelegated(true); advanceUntilIdle()
        vm.moreChats(); advanceUntilIdle()
        assertEquals(listOf(parent,task,next,older),vm.state.value.chats)

        linked = true
        vm.live(true); advanceTimeBy(10_000); runCurrent(); vm.live(false)
        val roots = vm.state.value.chats
        assertEquals(listOf(parent.id,next.id,older.id),roots.map { it.id })
        assertEquals(task.id,roots.first().children.single().id)
        assertFalse(vm.state.value.listMore)
    }

    @Test fun expandedTreeCapsDepthAndPaginatesEachParent() {
        fun node(id:String, child:Chat) = Chat(id,id,children=listOf(child),childCount=2)
        val third = node("3",Chat("4","four"))
        val second = node("2",third)
        val first = node("1",second)
        val root = node("0",first)
        val folds = listOf(root,first,second,third).map(::chatKey).toSet()
        val rows = childRows(root,folds,mapOf(chatKey(first) to listOf(Chat("s","sibling"))))
        assertEquals(listOf("1","2","3","s"),rows.mapNotNull { it.child?.id })
        assertEquals(listOf(1,2,3,2),rows.filter { it.child!=null }.map { it.depth })
        assertEquals(listOf("2","0"),rows.filter { it.remaining>0 }.map { it.parent.id })
    }

    @Test fun lateChildrenCannotRepopulateAfterSwitchingOffAndOn() = runTest(dispatcher) {
        val started = CompletableDeferred<Unit>()
        val reply = CompletableDeferred<JSONObject>()
        val api = object : TestApi() {
            override suspend fun detail(device:String,route:String,query:Map<String,String?>,body:JSONObject?):JSONObject {
                if(route != "chats/children") return JSONObject()
                assertEquals("1",query["group_delegated"])
                started.complete(Unit)
                return reply.await()
            }
        }
        val vm = ReaderViewModel(TestStore()) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid"); advanceUntilIdle()
        vm.login("fixture","test"); advanceUntilIdle()
        vm.select(api.a); advanceUntilIdle()
        vm.setGroupDelegated(true); advanceUntilIdle()
        vm.moreChildren(vm.state.value.chats.first()); runCurrent()
        assertTrue(started.isCompleted)
        vm.setGroupDelegated(false); advanceUntilIdle()
        vm.setGroupDelegated(true); advanceUntilIdle()
        reply.complete(JSONObject("""{"items":[{"id":"late","app":"codex"}]}"""))
        advanceUntilIdle()
        assertTrue(vm.state.value.moreKids.isEmpty())
    }

    @Test fun localPreferenceComputerSettingAndUnlinkAreIndependent() = runTest(dispatcher) {
        val api = FixtureApi()
        val store = TestStore()
        val vm = ReaderViewModel(store) { api }
        advanceUntilIdle()
        vm.connect("https://example.invalid"); advanceUntilIdle()
        vm.login("fixture","test"); advanceUntilIdle()
        vm.select(api.world.devices.first()); advanceUntilIdle()
        fun root() = vm.state.value.chats.first { it.id=="demo" }
        assertFalse(vm.state.value.groupDelegated)
        assertTrue(root().children.isEmpty())
        vm.setGroupDelegated(true); advanceUntilIdle()
        assertTrue(store.prefs.groupDelegated)
        val task = root().children.first { it.kind=="delegated" }
        val deepseek = task.children.single()
        vm.moreChildren(deepseek); advanceUntilIdle()
        assertTrue(vm.state.value.moreKids.getValue(chatKey(deepseek)).isNotEmpty())
        vm.loadDelegationSettings(); advanceUntilIdle()
        assertEquals(false,vm.state.value.delegationInfer)
        vm.setDelegationInfer(true); advanceUntilIdle()
        vm.loadDelegationSettings(); advanceUntilIdle()
        assertEquals(true,vm.state.value.delegationInfer)
        api.world.network=FixtureNetwork.Offline
        vm.setDelegationInfer(false); advanceUntilIdle()
        assertEquals(true,vm.state.value.delegationInfer)
        assertFalse(vm.state.value.delegationInferBusy)
        assertNotNull(vm.state.value.notice)
        api.world.network=FixtureNetwork.Instant
        vm.setGroupDelegated(false); advanceUntilIdle()
        assertTrue(vm.state.value.moreKids.isEmpty())
        assertTrue(root().children.isEmpty())
        vm.setGroupDelegated(true); advanceUntilIdle()
        vm.unlinkDelegated(task); advanceUntilIdle()
        assertEquals("已移出到顶层列表",vm.state.value.notice)
        assertTrue(vm.state.value.chats.any { it.id==task.id })
        assertFalse(root().children.any { it.id==task.id })
    }
}
