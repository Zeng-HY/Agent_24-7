package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class NewChatPlanTest {
    private val key = ChatKey("owner", "a".repeat(32), "@new", "testing")
    private val catalog = AgentCatalogSnapshot.fromServer(AgentCatalogSnapshot.BuiltinAgents + FixtureWorld.TESTING_AGENT)
    private val goal = "保留原文\n  第二行"
    private val plan = NewChatPlan.suggestions(true).put(1, 0, PlanStep("核对材料", "claude"))

    @Test fun addMoveRemoveAndValidate() {
        val first = NewChatPlan.suggestions(false)
        val inserted = first.put(3, 1, PlanStep("Read inputs", "claude"))
        val moved = inserted.put(1, 3, inserted.steps[1])
        assertEquals("claude", moved.steps.last().assistant)
        assertEquals(first, moved.remove(3))
        assertFalse(moved.valid(emptyList()))
        assertFalse(first.put(0, 0, PlanStep(" ")).valid(emptyList()))
        assertFalse(NewChatPlan(emptyList()).valid(emptyList()))
        assertTrue(moved.message("Goal", "codex", catalog, false).endsWith("4. [Claude] Read inputs"))
    }

    @Test fun confirmOnceKeepsOriginalExtrasAndPicksOnTheMainJob() = runTest {
        val made = mutableListOf<NewJob>()
        val saved = """{"uploads":[{"image":true,"status":"ready","meta":{"id":"img"}}]}"""
        val store = object : ReaderStore by TestStore() {
            override suspend fun detail(key: ChatKey, kind: String) = if (kind == "workspace") saved else null
        }
        val c = WorkspaceController(backgroundScope, store)
        c.catalog = { catalog }
        c.created = { made += it }
        c.bind(key, FixtureApi("testing"), false)
        runCurrent()
        c.panel("new")
        runCurrent()
        val permission = JSONObject(c.state.value.newData).getJSONObject("permissions").getJSONArray("options").getJSONObject(0)
        c.setNewPermission(permission)
        runCurrent()
        c.edit("new_model", "fixture-model")
        c.edit("new_effort", "medium")
        c.edit("folder", "D:/work")
        c.edit("first_message", goal)
        c.addReference(JSONObject().put("kind", "chat").put("id", "other"))
        runCurrent()
        c.editPlan(key, plan)
        assertTrue(made.isEmpty())
        repeat(2) { c.confirmPlan(key, goal, plan, true) { listOf("testing", "claude") } }
        runCurrent()
        val body = JSONObject(made.single().body)
        assertEquals("testing", body.getString("app"))
        assertEquals("D:/work", body.getString("folder"))
        assertEquals("img", body.getJSONArray("attachments").getString(0))
        assertEquals("other", body.getJSONArray("references").getJSONObject(0).getString("id"))
        assertEquals("auto", body.getString("permission"))
        assertTrue(body.getBoolean("permission_confirmed"))
        assertEquals("fixture-model", body.getJSONObject("settings").getString("model"))
        assertEquals("medium", body.getJSONObject("settings").getString("effort"))
        assertTrue(body.getString("text").contains(goal))
        assertTrue(body.getString("text").contains("1. [Claude] 核对材料\n2. [${catalog.name(key.app)}] 明确需求和交付标准"))
        assertFalse(body.has("plan"))
        assertNull(c.state.value.newPlan)
    }

    @Test fun cancelKeepsStepsAndDirectSendIgnoresThem() = runTest {
        val made = mutableListOf<NewJob>()
        val c = WorkspaceController(backgroundScope, TestStore())
        c.catalog = { catalog }
        c.created = { made += it }
        c.bind(key, FixtureApi("testing"), true)
        runCurrent()
        c.panel("new")
        c.edit("first_message", goal)
        c.edit("folder", "D:/work")
        c.editPlan(key, plan)
        c.close()
        c.panel("new")
        runCurrent()
        assertEquals(plan, c.state.value.newPlan)
        assertTrue(made.isEmpty())
        c.create()
        runCurrent()
        assertEquals(goal, made.single().text)
        assertNull(c.state.value.newPlan)
    }

    @Test fun staleGoalOrAssistantBlocksCreationAndChangingComputerDropsPlan() = runTest {
        val made = mutableListOf<NewJob>()
        val c = WorkspaceController(backgroundScope, TestStore())
        c.catalog = { catalog }
        c.created = { made += it }
        val api = FixtureApi("testing")
        c.bind(key, api, true)
        runCurrent()
        c.panel("new")
        c.edit("first_message", goal)
        c.edit("folder", "D:/work")
        c.editPlan(key, plan)
        c.confirmPlan(key, "old", plan, true) { listOf("testing", "claude") }
        runCurrent()
        assertNotNull(c.state.value.error)
        c.confirmPlan(key, goal, plan, true) { listOf("testing") }
        runCurrent()
        assertNotNull(c.state.value.error)
        assertEquals(plan, c.state.value.newPlan)
        assertEquals(goal, JSONObject(c.state.value.saved).string("first_message"))
        c.bind(key.copy(device = "b".repeat(32)), api, true)
        runCurrent()
        c.panel("new")
        c.editPlan(key, plan)
        c.confirmPlan(key, goal, plan, true) { listOf("testing", "claude") }
        runCurrent()
        assertNull(c.state.value.newPlan)
        assertTrue(made.isEmpty())
    }
}
