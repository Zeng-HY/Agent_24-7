package com.pocketagentdesk.teleply

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class NewPickTest {
    private val key = ChatKey("owner", "device", "@new", "codex")
    private val menu = JSONObject("""{
        "default_model_id":"A","default_effort_id":"medium","teleply_new":{"goal":true,"fast":true},
        "models":[
            {"id":"A","label":"First","default_effort":"high","supports_fast":true,
             "efforts":[{"id":"low"},{"id":"medium"},{"id":"high"},{"id":"xhigh"},{"id":"max"},{"id":"ultra"}]},
            {"id":"B","default_effort":"high","efforts":[{"id":"low"},{"id":"medium"},{"id":"high"}]},
            {"id":"C","default_effort":"high"}
        ]
    }""")
    private var time = 0L
    private val routes = mutableListOf<String>()
    private var answer: suspend () -> JSONObject = { menu }
    private val api = object : ReadApi by FixtureApi() {
        override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
            routes += route
            return when (route) {
                "chat/new/options" -> answer()
                "chat/new/draft" -> JSONObject().put("request_id", "a".repeat(32))
                else -> JSONObject()
            }
        }
    }
    private lateinit var c: WorkspaceController
    private val state get() = c.state.value
    private val draft get() = JSONObject(state.saved)
    private val pick get() = state.newPick(c.catalog())
    private val options get() = state.firstOptions(c.catalog())

    private fun TestScope.bind(load: Boolean = true) {
        c = WorkspaceController(backgroundScope, TestStore()) { time }
        c.bind(key, api, true)
        runCurrent()
        if (load) {
            c.prepareNew()
            runCurrent()
        }
    }

    private fun body(o: NewChatOptions = options) = JSONObject().also { o.applyTo(it) }

    private fun expect(model: String, effort: String?, speed: String? = null, o: NewChatOptions = options) {
        assertEquals(effort.orEmpty(), o.effort)
        val settings = body(o).getJSONObject("settings")
        assertEquals(if (speed == null) 2 else 3, settings.length())
        assertEquals(model, settings.getString("model"))
        assertEquals(effort ?: JSONObject.NULL, settings.get("effort"))
        if (speed != null) assertEquals(speed, settings.getString("speed"))
    }

    @Test fun untouchedShowsDesktopLevelAndOmitsSettings() = runTest {
        bind()
        assertEquals("medium", options.effort)
        assertEquals(1, pick.selected)
        assertFalse(body().has("settings"))
    }

    @Test fun modelAloneCarriesVisibleMedium() = runTest {
        bind()
        c.selectNewModel("B")
        assertEquals(1, pick.selected)
        expect("B", "medium")
    }

    @Test fun unsupportedUltraFallsBackToHighThenReturns() = runTest {
        bind()
        c.selectNewEffort("ultra")
        assertEquals("First", draft.getString("new_model_label"))
        c.selectNewModel("B")
        assertFalse(draft.has("new_effort"))
        assertEquals(2, pick.selected)
        expect("B", "high")
        c.selectNewModel("A")
        assertEquals(5, pick.selected)
        expect("A", "ultra")
    }

    @Test fun modelWithoutLevelsSendsNullThenLowReturns() = runTest {
        bind()
        c.pickNewLevel(0)
        c.selectNewModel("C")
        assertTrue(pick.names.isEmpty())
        assertEquals("", pick.level())
        expect("C", null)
        c.selectNewModel("A")
        expect("A", "low")
    }

    @Test fun automaticClearsAllFiveFieldsAndRestoresDesktop() = runTest {
        bind()
        c.pickNewLevel(5)
        c.toggleNewFast()
        c.selectNewModel("")
        for (field in listOf("new_model", "new_model_label", "new_effort", "new_effort_pick", "new_speed"))
            assertFalse(field, draft.has(field))
        assertEquals("A", options.model?.string("id"))
        assertEquals("medium", options.effort)
        assertFalse(body().has("settings"))
    }

    @Test fun fastPinsMediumWithoutMakingItAHandPick() = runTest {
        bind()
        c.toggleNewFast()
        assertEquals("First", draft.getString("new_model_label"))
        assertFalse(draft.has("new_effort_pick"))
        expect("A", "medium", "fast")
        c.selectNewModel("A")
        assertTrue(pick.fast)
        c.selectNewModel("B")
        assertFalse(draft.has("new_speed"))
    }

    @Test fun lastStopSetsGoalAndMediumClearsIt() = runTest {
        bind()
        c.pickNewLevel(pick.names.lastIndex)
        assertTrue(pick.goal())
        assertEquals("goal", options.mode)
        c.pickNewLevel(1)
        assertFalse(pick.goal())
        assertFalse(draft.has("new_mode"))
        expect("A", "medium")
    }

    @Test fun onlyCurrentCodexWithoutFlagsIsSilent() {
        fun silent(app: String = "codex", current: Boolean = true) =
            NewChatOptions(app, JSONObject().put("models", menu), JSONObject(), AgentCatalogSnapshot.Builtin,
                if (current) setOf("models") else emptySet()).pick().fastSilent
        menu.getJSONObject("teleply_new").put("fast", false)
        assertFalse(silent())
        menu.remove("teleply_new")
        assertTrue(silent())
        assertFalse(silent(current = false))
        assertFalse(silent("claude"))
    }

    @Test fun cachedListShowsLevelsButCannotGrantFeaturesAndAbsentListKeepsPicks() = runTest {
        bind()
        val cached = state.copy(newCurrent = emptySet()).firstOptions(c.catalog())
        assertFalse(cached.offersFast)
        assertFalse(cached.offers("goal"))
        c.selectNewModel("B")
        val old = state.copy(newCurrent = emptySet())
        assertNull(old.firstOptions(c.catalog()).issue)
        assertTrue(old.newPick(c.catalog()).bar)
        val missing = old.copy(newData = """{"models":{"models":[{"id":"A"}]}}""")
        assertNotNull(missing.firstOptions(c.catalog()).issue)
        val unknown = old.copy(newData = "{}").firstOptions(c.catalog())
        assertNull(unknown.issue)
        expect("B", "medium", o = unknown)
        val full = JSONObject("""{"new_permission":"full","permission_confirmed":true}""")
        val stale = NewChatOptions("codex", JSONObject().put("models", firstMenu()), full, firstCatalog(), emptySet())
        assertTrue(stale.permissions.isEmpty())
        assertNotNull(stale.issue)
    }

    @Test fun reopeningUsesRecentListsThenWaitsAndInvalidatesOnFailure() = runTest {
        bind(false)
        c.panel("new")
        runCurrent()
        c.close()
        time += 300_000
        c.panel("new")
        assertTrue("models" in state.newCurrent && "models" in state.newReading)
        assertFalse(state.newOptionsPending)
        runCurrent()
        c.close()
        time += 660_000
        answer = { error("offline") }
        c.panel("new")
        assertTrue(state.newOptionsPending)
        assertTrue(pick.bar)
        runCurrent()
        assertFalse(state.newOptionsPending)
        assertFalse("models" in state.newCurrent)
        assertNotNull(state.newNote)
        assertEquals(3, routes.count { it == "chat/new/options" })
    }

    @Test fun mainPageThrottlesPerAssistantWithoutDraftAndUnbindingClearsTimes() = runTest {
        bind(false)
        repeat(3) { c.prepareNew(); runCurrent() }
        assertEquals(listOf("chat/new/options"), routes)
        time += 61_000
        c.prepareNew()
        runCurrent()
        assertEquals(List(2) { "chat/new/options" }, routes)
        assertNull(state.pane)
        c.bind(key.copy(app = "claude"), api, true)
        runCurrent()
        assertFalse("models" in state.newCurrent)
        c.bind(key, api, true)
        assertTrue("models" in state.newCurrent)
        c.bind(null, null, true)
        c.bind(key, api, true)
        runCurrent()
        assertTrue(state.newCurrent.isEmpty())
        c.prepareNew()
        runCurrent()
        assertEquals(List(3) { "chat/new/options" }, routes)
    }

    @Test fun cancelledReadCannotClearTheNextReadOnReturning() = runTest {
        bind(false)
        val gate = CompletableDeferred<JSONObject>()
        answer = { gate.await() }
        c.loadNewModels()
        runCurrent()
        c.bind(key.copy(app = "claude"), api, true)
        c.bind(key, api, true)
        c.loadNewModels()
        runCurrent()
        assertEquals(2, routes.size)
        assertTrue("models" in state.newReading)
        gate.complete(menu)
        runCurrent()
        assertFalse("models" in state.newReading)
        assertTrue("models" in state.newCurrent)
    }

    @Test fun restoredUltraSurvivesAnotherCapableModelUntilReset() = runTest {
        val models = menu.getJSONArray("models")
        models.put(JSONObject(models.getJSONObject(0).toString()).put("id", "D"))
        bind()
        c.restoreNew(NewJob("r", "codex", "", true, "", "again",
            body = """{"settings":{"model":"A","effort":"ultra"}}""", pending = """{"state":"failed"}"""))
        assertEquals("ultra", draft.getString("new_effort_pick"))
        c.selectNewModel("D")
        expect("D", "ultra")
        c.resetNewChoices()
        assertFalse(draft.has("new_effort_pick"))
    }
}
