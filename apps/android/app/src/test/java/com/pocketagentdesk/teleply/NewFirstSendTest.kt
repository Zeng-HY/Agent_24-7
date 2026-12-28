package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

internal fun firstMenu() = JSONObject("""{
    "teleply_new":{"plan":true,"managed":true,"goal":true,"fast":true,"create_folder":true},
    "models":[{"id":"a","label":"Standard","default_effort":"high","supports_fast":true,
        "efforts":[{"id":"low"},{"id":"high"},{"id":"ultra"},{"id":"persistent"}]}],
    "permissions":{"options":[{"value":"read","name":"Read"},{"value":"plan","name":"Plan"},{"value":"full","name":"Full","danger":true}]}
}""")

internal fun firstCatalog():AgentCatalogSnapshot {
    val codex=AgentCatalogSnapshot.Builtin.info("codex")
    return AgentCatalogSnapshot.fromServer(listOf(codex.copy(caps=codex.caps.copy(newPermissionOptions=true))))
}

@OptIn(ExperimentalCoroutinesApi::class)
class NewFirstSendTest {
    private val key=ChatKey("owner","device","@new","codex")
    private fun options(menu:JSONObject=firstMenu(), draft:JSONObject=JSONObject(), fresh:Boolean=true) =
        NewChatOptions("codex",JSONObject().put("models",menu),draft,firstCatalog(),if(fresh) setOf("models") else emptySet())

    @Test fun noCachedAuthorityOrUnsupportedSpeed() {
        val o=options()
        assertTrue(o.offersFast)
        assertEquals(listOf("low","high","ultra"),o.efforts.map { it.string("id") })
        assertEquals(2,o.permissions.size)
        val m=firstMenu()
        val row=m.getJSONArray("models").getJSONObject(0)
        row.put("label","Opus 5.6")
        assertFalse(options(m).offersFast)
        row.put("label","Other").put("service_tiers",org.json.JSONArray("""["priority"]""")).put("supports_fast",false)
        assertFalse(options(m).offersFast)
        row.remove("supports_fast")
        assertTrue(options(m).offersFast)
        m.getJSONObject("teleply_new").put("fast","true")
        assertFalse(options(m).offersFast)
        val stale=options(draft=JSONObject().put("new_mode","goal"),fresh=false)
        assertFalse(stale.offers("goal"))
        assertTrue(runCatching { stale.applyTo(JSONObject()) }.isFailure)
        assertFalse(JSONObject().also { options(fresh=false).applyTo(it) }.has("settings"))
        assertNotNull(options(draft=JSONObject().put("new_permission","full")).issue)
    }

    @Test fun singleChildAndExistingProjects() {
        for (bad in listOf("",".","..","a/b","a\\b"," a","b.","COM0","con.txt","LPT²","clock$","a:","x".repeat(256)))
            assertNotNull(bad,folderIssue(bad))
        assertNull(folderIssue("项目一"))
        val projects=newProjects(JSONObject("""{"projects":[{"name":"demo","folders":["alpha","beta"]}]}"""))
        assertEquals(listOf("alpha","beta"),projects.rows("items") { it.string("path") })
    }

    @Test fun firstBodyUsesSelectionsOnceAndNeverDowngrades()=runTest {
        val api=object:ReadApi by FixtureApi() {
            override suspend fun detail(device:String,route:String,query:Map<String,String?>,body:JSONObject?):JSONObject =
                when(route) {
                    "chat/new/options" -> firstMenu()
                    "chat/new/draft" -> JSONObject().put("request_id","a".repeat(32))
                    else -> JSONObject()
                }
        }
        val made=mutableListOf<NewJob>()
        val c=WorkspaceController(backgroundScope,TestStore()).apply {
            catalog={firstCatalog()}
            created={ made.add(it) }
        }
        c.bind(key,api,true)
        runCurrent()
        c.panel("new")
        runCurrent()
        c.edit("first_message","Test goal")
        c.chooseNewFolder("demo")
        c.selectNewEffort("ultra")
        c.toggleNewFast()
        c.toggleNewMode("plan")
        c.toggleNewMode("managed")
        c.toggleNewMode("goal")
        val full=c.state.value.firstOptions(firstCatalog()).permissions.last()
        c.setNewPermission(full)
        assertFalse(JSONObject(c.state.value.saved).has("new_permission"))
        c.setNewPermission(full,confirmed=true)
        c.create()
        c.create()
        runCurrent()
        val body=JSONObject(made.single().body)
        assertEquals("Test goal",body.getString("text"))
        assertEquals("",body.getString("folder"))
        assertFalse(body.has("projectless"))
        assertEquals("demo",body.getString("new_folder"))
        assertTrue(body.getBoolean("permission_confirmed"))
        val settings=body.getJSONObject("settings")
        assertTrue(settings.getBoolean("goal"))
        assertFalse(settings.has("mode") || settings.has("managed"))
        assertEquals("fast",settings.string("speed"))
        assertEquals("ultra",settings.string("effort"))
        assertEquals("a",settings.string("model"))
        val fresh=JSONObject(c.state.value.saved)
        for(field in listOf("new_mode","new_speed","new_folder","new_id","new_permission","permission_confirmed"))
            assertFalse(fresh.has(field))
        c.edit("first_message","existing")
        c.restoreNew(made.first().copy(pending="""{"state":"failed"}"""))
        c.edit("new_model","removed")
        c.create()
        runCurrent()
        assertEquals(1,made.size)
        assertEquals("existing",JSONObject(c.state.value.saved).string("first_message"))
        assertNotNull(c.state.value.error)
    }

    private fun job() = NewJob("r","codex","",false,"demo","goal",body=
        """{"settings":{"speed":"fast","goal":true,"model":"a"},"new_folder":"demo"}""",pending="{}")
    private fun accepted() = JSONObject("""{"state":"accepted","app":"codex","request_id":"r","id":"c","folder":"demo"}""")
    private fun live(text:String) = Control(available=true,raw=JSONObject("""{"settings":{"service_tier":"priority"},
        "mobile_actions":{"goal_known":true,"goal":{"objective":"$text"}}}""").toString())

    @Test fun sparseReceiptChecksGoalAndNeverOverridesContradictions() {
        val posted=job().receive(accepted(),false)
        assertFalse(posted.accepted)
        val sparse=posted.receive(JSONObject("""{"state":"accepted"}"""),true)
        assertTrue(sparse.needsLiveSettings)
        assertFalse(sparse.verifyLiveSettings(live("wrong")).accepted)
        assertTrue(sparse.verifyLiveSettings(live("goal")).accepted)
        for (bad in listOf(accepted().put("request_id","other"),accepted().put("app","other"),accepted().put("id","other"),
            accepted().put("folder","other"),accepted().put("first_message","wrong"),accepted().put("settings",JSONObject().put("speed","standard")),
            accepted().put("settings",JSONObject().put("model","other")))) {
            val checked=sparse.receive(bad,true).verifyLiveSettings(live("goal"))
            assertFalse(bad.toString(),checked.accepted)
            assertFalse(checked.retryable)
        }
        assertFalse(sparse.receive(JSONObject("""{"state":"draft"}"""),true).retryable)
        assertTrue(job().receive(JSONObject("""{"state":"draft"}"""),true).retryable)
    }

    @Test fun switchKeepsWholeAttachedDraftAndMovesPlainTextOnlyAfterArrival()=runTest {
        val api=FixtureApi()
        val c=WorkspaceController(backgroundScope,TestStore())
        val other=key.copy(app="claude")
        c.bind(key,api,true)
        runCurrent()
        c.edit("first_message","goal")
        runCurrent()
        val words=c.carryNewWords("claude")
        assertEquals("goal",words)
        c.bind(other,api,true)
        runCurrent()
        c.edit("first_message",words)
        c.addReference(JSONObject().put("kind","chat").put("id","example"))
        runCurrent()
        assertEquals("",c.carryNewWords("codex"))
        c.bind(key,api,true)
        runCurrent()
        assertEquals("",JSONObject(c.state.value.saved).string("first_message"))
        c.bind(other,api,true)
        runCurrent()
        val j=JSONObject(c.state.value.saved)
        assertEquals("goal",j.string("first_message"))
        assertTrue(j.hasNewExtras())
    }

    @Test fun deepSeekNeedsAnExistingWorkspaceAndAntigravityUsesItsProjects()=runTest {
        val api=object:ReadApi by FixtureApi() {
            override suspend fun detail(device:String,route:String,query:Map<String,String?>,body:JSONObject?)=when(route) {
                "chat/new/draft" -> JSONObject().put("request_id","a".repeat(32))
                "chat/folders" -> JSONObject("""{"items":[{"path":"workspace","name":"Work"}]}""")
                "chat/new/options" -> JSONObject("""{"projects":[{"folders":["existing"],"name":"Project"}]}""")
                "deepseek/permissions" -> JSONObject("""{"options":[{"value":"auto","confirm":true}]}""")
                else -> JSONObject()
            }
        }
        val made=mutableListOf<NewJob>()
        val c=WorkspaceController(backgroundScope,TestStore()).apply {
            catalog={AgentCatalogSnapshot.fromServer(AgentCatalogSnapshot.BuiltinAgents+FixtureWorld.TESTING_AGENT.copy(id="antigravity"))}
            created={ made+=it }
        }
        for ((app,path) in listOf("deepseek" to "workspace","antigravity" to "existing")) {
            c.bind(key.copy(app=app),api,true)
            runCurrent()
            c.panel("new")
            runCurrent()
            c.edit("first_message","test")
            c.chooseFolder("missing",false)
            c.create()
            runCurrent()
            assertNotNull(c.state.value.error)
            c.chooseFolder(path,false)
            c.create()
            runCurrent()
            assertEquals(path,made.last().folder)
        }
        assertEquals(2,made.size)
    }

    @Test fun retryRequiresExplicitEvidenceAndTheSameJob() {
        val failed=job().receive(JSONObject("""{"state":"failed","id":"c","not_submitted":true}"""),true)
        assertTrue(failed.retryable)
        assertFalse(failed.receive(JSONObject("""{"state":"failed","id":"c","can_retry":false,"not_submitted":true}"""),true).retryable)
        assertFalse(job().receive(JSONObject("""{"state":"unconfirmed","can_submit":true}"""),true).retryable)
    }

    @Test fun onePostThenStateThenOneControlCheck()=runTest {
        val routes=mutableListOf<String>()
        val api=object:ReadApi by FixtureApi() {
            override fun forSource(app:String)=this
            override suspend fun detail(device:String,route:String,query:Map<String,String?>,body:JSONObject?):JSONObject {
                routes+=route
                return accepted()
            }
            override suspend fun control(device:String,chat:String,fresh:Boolean):Control {
                routes+="control"
                return live("wrong")
            }
        }
        val jobs=NewChatJobs(backgroundScope,TestStore())
        jobs.bind("owner","device",api,true)
        jobs.foreground(true)
        runCurrent()
        jobs.submit(job())
        jobs.submit(job())
        runCurrent()
        val result=jobs.jobs.value.single()
        assertTrue(result.problem)
        jobs.retry(result)
        runCurrent()
        assertEquals(listOf("chat/new","chat/new/state","control"),routes)
    }
}
