package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

private class Wave102Store : ReaderStore by TestStore() {
    val drafts = mutableMapOf<ChatKey, String>()
    val details = mutableMapOf<Pair<ChatKey, String>, String>()
    val records = mutableMapOf<String, Submission>()
    override suspend fun draft(key: ChatKey) = drafts[key].orEmpty()
    override suspend fun draft(key: ChatKey, text: String) { drafts[key] = text }
    override suspend fun detail(key: ChatKey, kind: String) = details[key to kind]
    override suspend fun detail(key: ChatKey, kind: String, value: String) { details[key to kind] = value }
    override suspend fun submissions(key: ChatKey) =
        records.values.filter { it.scope == key.scope && it.device == key.device && it.chat == key.chat && it.app == key.app }
    override suspend fun submission(value: Submission) { records[value.request] = value }
    override suspend fun begin(value: Submission) {
        submission(value)
        if (value.action == "send") draft(ChatKey(value.scope, value.device, value.chat, value.app), "")
    }
}

private class Wave102Api(
    var controlJson: JSONObject = JSONObject().put("available", true).put("running", false),
) : TestApi() {
    val sentRoutes = mutableListOf<String>()
    val sentBodies = mutableListOf<JSONObject>()
    val receipts = mutableMapOf<String, JSONObject>()
    var commandReply: ((String, JSONObject) -> JSONObject)? = null
    var commandFailure: Exception? = null
    var detailHandler: ((String, Map<String, String?>, JSONObject?) -> JSONObject)? = null
    val liveFrames = MutableSharedFlow<LiveFrame>(extraBufferCapacity = 16)
    var controlReads = 0

    override suspend fun control(device: String, chat: String, fresh: Boolean): Control {
        controlReads++
        return parseControl(JSONObject(controlJson.toString()))
    }

    override fun events(device: String, chat: String) = flow {
        liveFrames.collect { emit(it) }
    }

    override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
        sentRoutes += route
        sentBodies += JSONObject(body.toString())
        commandFailure?.let { throw it }
        commandReply?.let { return it(route, body) }
        return JSONObject()
            .put("ok", true)
            .put("accepted", true)
            .put("delivery_state", "accepted")
            .put("request_id", body.string("request_id"))
            .put("intent", "command")
            .put("text", "命令已执行")
    }

    override suspend fun receipt(device: String, chat: String, request: String): JSONObject =
        receipts[request] ?: JSONObject().put("state", "unknown")

    override suspend fun detail(
        device: String,
        route: String,
        query: Map<String, String?>,
        body: JSONObject?,
    ): JSONObject = detailHandler?.invoke(route, query, body) ?: JSONObject()
}

@OptIn(ExperimentalCoroutinesApi::class)
class Wave102MobileActionsTest {
    private val device = "a".repeat(32)
    private val key = ChatKey("account", device, "chat-1", "codex")
    private val codexCaps = AgentCatalogSnapshot.Builtin.info("codex").caps

    private fun catalogModelsJson() = JSONObject(
        """{
            "models": [
                {"id": "gpt-persistent", "name": "GPT Persistent", "efforts": ["low", "medium", "high", "persistent"], "default_effort": "high"},
                {"id": "gpt-classic", "name": "GPT Classic", "efforts": ["low", "medium"], "default_effort": "medium"},
                {"id": "gpt-no-default", "name": "GPT NoDefault", "efforts": ["low", "persistent"]}
            ]
        }"""
    )

    @Test fun relayApiAllowsComposerCommandsRouteWithQueryAndParsesItems() = runTest {
        val cert = HeldCertificate.Builder()
            .addSubjectAlternativeName("localhost")
            .addSubjectAlternativeName("127.0.0.1")
            .build()
        val tls = HandshakeCertificates.Builder().heldCertificate(cert).build()
        val trust = HandshakeCertificates.Builder().addTrustedCertificate(cert.certificate).build()
        val server = MockWebServer().apply { useHttps(tls.sslSocketFactory(), false); start() }
        val client = OkHttpClient.Builder().sslSocketFactory(trust.sslSocketFactory(), trust.trustManager).build()
        val api = RelayApi(server.url("/").toString(), MemoryCookieVault(), client)
        try {
            server.enqueue(
                MockResponse().setHeader("Content-Type", "application/json").setBody(
                    """{"items":[
                        {"name":"compact","text":"/compact","title":"压缩上下文","detail":"整理较早对话","input":"","scope":"内置命令"},
                        {"name":"plan","text":"/plan","title":"计划模式","detail":"先出计划","input":"任务","scope":"内置命令"}
                    ]}"""
                )
            )
            val reply = api.detail(device, "composer/commands", mapOf("app" to "codex", "id" to "c-102"))
            val req = server.takeRequest()
            assertEquals("GET", req.method)
            assertEquals("/d/$device/api/composer/commands", req.requestUrl!!.encodedPath)
            assertEquals("codex", req.requestUrl!!.queryParameter("app"))
            assertEquals("c-102", req.requestUrl!!.queryParameter("id"))
            val parsed = parseComposerCommands(reply)
            assertEquals(listOf("compact", "plan"), parsed.map { it.name })
            assertEquals("/compact", parsed[0].text)
            assertEquals("任务", parsed[1].input)
        } finally {
            api.close()
            server.shutdown()
        }
    }

    @Test fun parseMobileActionsDistinguishesManagedSupportFromTurnManagedAndOldPcFallback() {
        val dev102 = JSONObject(
            """{
                "available": true,
                "route": "apptools",
                "managed": true,
                "compacting": false,
                "settings": {"model": "gpt-classic", "effort": "medium", "mode": "default"},
                "catalog": ${catalogModelsJson()},
                "mobile_actions": {
                    "commands": ["compact", "plan", "goal", "persistent"],
                    "managed": false,
                    "goal_known": true,
                    "goal": {"objective": "补齐回归测试", "status": "active"}
                }
            }"""
        )
        val parsed = parseMobileActions(dev102)
        assertTrue(parsed.present)
        assertEquals(setOf("compact", "plan", "goal", "persistent"), parsed.commands)
        // Top-level raw.managed=true (current turn hosted) must NOT enable optional managed mode!
        assertFalse(parsed.managedSupported)
        assertTrue(parsed.goalKnown)
        assertEquals(MobileGoal("补齐回归测试", "active"), parsed.goal)

        val caps = resolveCodexMobileCaps(dev102, JSONObject(), emptyList(), codexCaps, hasLiveCaps = false)
        assertFalse(caps.canManaged)
        assertTrue(caps.turnManaged)
        assertTrue(caps.canGoalManager)
        assertTrue(caps.canGoalPause)
        assertFalse(caps.canGoalResume)
        assertTrue(caps.canGoalClear)

        // Old PC without mobile_actions: never force-enables commands or managed; uses fetched composer/commands + capabilities_now only.
        val oldPcRaw = JSONObject(
            """{
                "available": true,
                "managed": true,
                "settings": {"model": "gpt-persistent", "effort": "high", "mode": "default"},
                "catalog": ${catalogModelsJson()},
                "capabilities_now": {"settings": ["model", "effort"], "send_modes": ["send"]}
            }"""
        )
        val liveOld = capsNow(codexCaps, oldPcRaw)
        val oldNoCommands = resolveCodexMobileCaps(oldPcRaw, JSONObject(), emptyList(), liveOld, hasLiveCaps = true)
        assertFalse(oldNoCommands.mobileActions.present)
        assertFalse(oldNoCommands.canCompact)
        assertFalse(oldNoCommands.canPlan)
        assertFalse(oldNoCommands.canGoalManager)
        assertFalse(oldNoCommands.persistentSupported)
        assertFalse(oldNoCommands.canManaged)
        // Persistent effort must be filtered out when commands don't include persistent.
        assertFalse("persistent" in oldNoCommands.visibleEfforts)

        val oldCompactOnly = resolveCodexMobileCaps(
            oldPcRaw,
            JSONObject(),
            listOf(ComposerCommand("compact", "/compact", "压缩上下文")),
            liveOld,
            hasLiveCaps = true,
        )
        assertTrue(oldCompactOnly.canCompact)
        assertFalse(oldCompactOnly.canGoalManager)
        assertFalse(oldCompactOnly.persistentSupported)
        assertFalse(oldCompactOnly.canPlan)
    }

    @Test fun persistentMergesGoalAndHidesSecondGoalManagerWhileOtherModelsShowGoalControls() {
        fun rawFor(modelId: String, running: Boolean = false, goal: String = "null", goalKnown: Boolean = true, managed: Boolean = true) =
            JSONObject(
                """{
                    "available": true,
                    "running": $running,
                    "route": "apptools",
                    "settings": {"model": "$modelId", "effort": "medium", "mode": "default"},
                    "catalog": ${catalogModelsJson()},
                    "mobile_actions": {
                        "commands": ["compact", "plan", "goal", "persistent"],
                        "managed": $managed,
                        "goal_known": $goalKnown,
                        "goal": $goal
                    }
                }"""
            )

        // Persistent-capable model + command has persistent -> merged, no second goal manager.
        val pRaw = rawFor("gpt-persistent")
        val pCaps = resolveCodexMobileCaps(pRaw, JSONObject(), emptyList(), codexCaps, hasLiveCaps = false)
        assertTrue(pCaps.persistentSupported)
        assertFalse(pCaps.canGoalManager)
        assertTrue("persistent" in pCaps.visibleEfforts)
        assertEquals(CodexSlashAction.SelectPersistentMode, classifyCodexSlash("/goal", pCaps, running = false))
        assertEquals(CodexSlashAction.SelectPersistentMode, classifyCodexSlash("/persistent", pCaps, running = false))
        assertEquals(CodexSlashAction.NormalSend, classifyCodexSlash("/goal 做完迁移", pCaps, running = false))
        assertEquals(CodexSlashAction.NormalSend, classifyCodexSlash("/persistent 做完迁移", pCaps, running = false))

        // Browse list hides duplicate /goal on persistent models, but typing /go still finds /goal -> persistent.
        val browse = filterSlashCommands(emptyList(), "", pCaps)
        assertEquals(listOf("compact", "plan", "persistent"), browse.map { it.name })
        val typedGo = filterSlashCommands(emptyList(), "go", pCaps)
        assertEquals(listOf("goal"), typedGo.map { it.name })

        // Classic model without persistent effort -> Goal manager enabled; pause/resume/clear follow goal & running state.
        val cPaused = resolveCodexMobileCaps(
            rawFor("gpt-classic", running = false, goal = """{"objective":"巡检","status":"paused"}"""),
            JSONObject(), emptyList(), codexCaps, hasLiveCaps = false,
        )
        assertFalse(cPaused.persistentSupported)
        assertTrue(cPaused.canGoalManager)
        assertTrue(cPaused.canGoalStatus)
        assertFalse(cPaused.canGoalPause)
        assertTrue(cPaused.canGoalResume)
        assertTrue(cPaused.canGoalClear)

        // While running, pause/resume/clear/status are unavailable.
        val cRunning = resolveCodexMobileCaps(
            rawFor("gpt-classic", running = true, goal = """{"objective":"巡检","status":"active"}"""),
            JSONObject(), emptyList(), codexCaps, hasLiveCaps = false,
        )
        assertFalse(cRunning.canGoalStatus)
        assertFalse(cRunning.canGoalPause)
        assertFalse(cRunning.canGoalClear)

        // When goal_known=false or goal=null, pause/resume/clear are unavailable, status remains available on demand.
        val cUnknown = resolveCodexMobileCaps(
            rawFor("gpt-classic", running = false, goal = "null", goalKnown = false),
            JSONObject(), emptyList(), codexCaps, hasLiveCaps = false,
        )
        assertTrue(cUnknown.canGoalStatus)
        assertFalse(cUnknown.canGoalPause)
        assertFalse(cUnknown.canGoalResume)
        assertFalse(cUnknown.canGoalClear)
        assertEquals(CodexSlashAction.StandaloneCommand("/goal status"), classifyCodexSlash("/goal", cUnknown, running = false))
        assertTrue(classifyCodexSlash("/persistent 任务", cUnknown, running = false) is CodexSlashAction.Refused)
    }

    @Test fun modeAndEffortTransitionsAreMutuallyExclusiveAndReturnLegalDefaultEffort() {
        val models = catalogModelsJson().rows("models") { it }
        val current = JSONObject("""{"model":"gpt-persistent","effort":"high","mode":"default"}""")

        // Select Persistent -> effort="persistent", mode="default", no managed
        val persistent = codexSelectPersistent(current, current)
        assertEquals("persistent", persistent.string("effort"))
        assertEquals("default", persistent.string("mode"))
        assertFalse(persistent.optBoolean("managed"))
        assertEquals("∞", effortName("persistent"))

        // Switch from Persistent to Plan -> mode="plan", exits persistent to model's legal default effort ("high")
        val planFromPersistent = codexSelectPlan(persistent, current, models)
        assertEquals("plan", planFromPersistent.string("mode"))
        assertEquals("high", planFromPersistent.string("effort"))

        // Model with no declared default_effort -> falls back to legal non-persistent effort ("low")
        val noDefChosen = JSONObject("""{"model":"gpt-no-default","effort":"persistent","mode":"default"}""")
        val planNoDef = codexSelectPlan(noDefChosen, noDefChosen, models)
        assertEquals("plan", planNoDef.string("mode"))
        assertEquals("low", planNoDef.string("effort"))

        // Cancel Plan -> back to default, keeping legal effort
        val canceled = codexCancelPlan(planFromPersistent, current)
        assertEquals("default", canceled.string("mode"))
        assertEquals("high", canceled.string("effort"))

        // Select another effort exits persistent cleanly
        val medium = codexSelectEffort(persistent, current, "medium")
        assertEquals("medium", medium.string("effort"))

        // Optional managed execution sets managed=true, mode="default", and exits persistent
        val managed = codexSelectManaged(persistent, current, models, enabled = true)
        assertTrue(managed.optBoolean("managed"))
        assertEquals("default", managed.string("mode"))
        assertEquals("high", managed.string("effort"))

        // Chip labels show ∞ for persistent and keep default/plan unchanged
        val raw = JSONObject().put("settings", current).put("catalog", catalogModelsJson())
        assertEquals(Triple("GPT Persistent · ∞", "普通执行", false), chipLabels("codex", raw, JSONObject().put("settings", persistent)))
        assertEquals(Triple("GPT Persistent · 高", "后台执行", false), chipLabels("codex", raw, JSONObject().put("settings", managed)))
    }

    @Test fun standaloneCommandsUseCleanSendChannelPreserveDraftAndNeverEnterChatBubbles() = runTest {
        val store = Wave102Store()
        val api = Wave102Api(
            JSONObject("""{"available":true,"running":false,"settings":{"model":"gpt-classic","effort":"medium","mode":"default"}}""")
        )
        var extrasCleared = 0
        val controller = ChatController(backgroundScope, store).apply {
            extras = { JSONObject().put("attachments", JSONArray().put("img-1")).put("references", JSONArray().put(JSONObject().put("id", "ref-1"))) }
            sentExtras = { _, _ -> extrasCleared++ }
        }
        controller.bind(key, api, active = true, synthetic = false) {}
        runCurrent()
        controller.edit("保留我的草稿")
        runCurrent()
        assertEquals("保留我的草稿", store.drafts[key])

        // Wrong chat key is refused (不串对话).
        assertFalse(controller.runCodexCommand("/compact", expectedKey = key.copy(chat = "other-chat")))
        assertEquals(0, api.sentBodies.size)

        // Valid /compact sends on legal `send` route with client request_id, id, text, intent="auto" ONLY.
        api.commandReply = { _, body ->
            JSONObject().put("ok", true).put("accepted", true).put("delivery_state", "accepted")
                .put("request_id", body.string("request_id")).put("intent", "command").put("text", "已请求原生压缩，等待完成。")
        }
        assertTrue(controller.runCodexCommand("/compact", expectedKey = key, clearMatchingDraft = false))
        runCurrent()

        assertEquals(listOf("send"), api.sentRoutes)
        val sent = api.sentBodies.single()
        assertEquals(key.chat, sent.string("id"))
        assertTrue(sent.string("request_id").isNotBlank())
        assertEquals("/compact", sent.string("text"))
        assertEquals("auto", sent.string("intent"))
        assertFalse("must not carry attachments", sent.has("attachments"))
        assertFalse("must not carry references", sent.has("references"))
        assertFalse("must not carry draft settings", sent.has("settings"))
        assertFalse("must not carry expected_settings", sent.has("expected_settings"))

        // Draft, attachments/extras untouched; notice shown; settled to RemovedLabel (never enters chat bubbles).
        assertEquals("保留我的草稿", controller.state.value.draft)
        assertEquals("保留我的草稿", store.drafts[key])
        assertEquals(0, extrasCleared)
        assertEquals("已请求原生压缩，等待完成。", controller.state.value.commandNotice)
        assertFalse(controller.state.value.commandNoticeFailed)
        assertEquals(RemovedLabel, controller.state.value.submissions.single().label)
        assertEquals("command", controller.state.value.submissions.single().action)

        // /goal status also uses clean send channel and preserves draft.
        api.commandReply = { _, body ->
            JSONObject().put("ok", true).put("accepted", true).put("delivery_state", "accepted")
                .put("request_id", body.string("request_id")).put("intent", "command").put("text", "当前目标：完成 wave102")
        }
        assertTrue(controller.runCodexCommand("/goal status", expectedKey = key))
        runCurrent()
        assertEquals("/goal status", api.sentBodies.last().string("text"))
        assertNotEquals(api.sentBodies[0].string("request_id"), api.sentBodies[1].string("request_id"))
        assertEquals("当前目标：完成 wave102", controller.state.value.commandNotice)
        assertEquals("保留我的草稿", store.drafts[key])
    }

    @Test fun unconfirmedOrMismatchedRequestIdNeverAutoResendsAndRefusesWhileRunning() = runTest {
        val store = Wave102Store()
        val api = Wave102Api(JSONObject("""{"available":true,"running":false}"""))
        val controller = ChatController(backgroundScope, store)
        controller.bind(key, api, active = true, synthetic = false) {}
        runCurrent()
        controller.edit("草稿仍在")
        runCurrent()

        // Server returning a different request_id is treated as unconfirmed error, NOT accepted.
        api.commandReply = { _, _ ->
            JSONObject().put("ok", true).put("accepted", true).put("request_id", "server-made-wrong-id").put("intent", "command").put("text", "bad")
        }
        assertTrue(controller.runCodexCommand("/compact", expectedKey = key))
        runCurrent()
        assertEquals("送达状态待确认", controller.state.value.submissions.single().label)
        assertTrue(controller.state.value.commandNoticeFailed)
        assertEquals("草稿仍在", store.drafts[key])

        // Duplicate /compact while unconfirmed is blocked (no auto-resend or double submit).
        assertFalse(controller.runCodexCommand("/compact", expectedKey = key))
        assertEquals(1, api.sentBodies.size)

        // Rebinding reconciles via receipt only without resending!
        val origRid = api.sentBodies.single().string("request_id")
        api.receipts[origRid] = JSONObject().put("request_id", origRid).put("state", "accepted")
            .put("result", JSONObject().put("intent", "command").put("text", "已请求原生压缩，等待完成。"))
        val recovered = ChatController(backgroundScope, store)
        recovered.bind(key, api, active = true, synthetic = false) {}
        runCurrent()
        assertEquals(1, api.sentBodies.size)
        assertEquals(RemovedLabel, recovered.state.value.submissions.single().label)
        assertEquals("已请求原生压缩，等待完成。", recovered.state.value.commandNotice)

        // Refuses standalone command while running or compacting.
        api.controlJson = JSONObject("""{"available":true,"running":true,"compacting":true,"active_turn_id":""}""")
        recovered.refreshControl()
        runCurrent()
        assertFalse(recovered.runCodexCommand("/compact", expectedKey = key))
        assertEquals(1, api.sentBodies.size)
    }

    @Test fun compactionLifecycleDeduplicatesNativeNoticeRefreshesMetaAndGuardsStopByTurn() = runTest {
        val store = Wave102Store()
        val api = Wave102Api(
            JSONObject("""{"available":true,"running":true,"compacting":true,"compact_started":1000,"active_turn_id":""}""")
        )
        val endedChats = mutableListOf<ChatKey>()
        val controller = ChatController(backgroundScope, store).apply {
            onCompactionEnded = { endedChats += it }
        }
        controller.bind(key, api, active = true, synthetic = false) {}
        runCurrent()

        // While compacting (empty turn_id), stop must NOT fire.
        controller.stop()
        runCurrent()
        assertEquals(0, api.sentBodies.size)

        // Running with a real turn_id: stop fires ONLY for matching turn_id.
        api.controlJson = JSONObject("""{"available":true,"running":true,"compacting":false,"active_turn_id":"turn-42"}""")
        api.liveFrames.tryEmit(LiveFrame(1, true, emptyList(), parseControl(api.controlJson)))
        runCurrent()
        assertEquals(listOf(key), endedChats)

        controller.stop(expectedTurn = "stale-turn")
        runCurrent()
        assertEquals(0, api.sentBodies.size)

        api.commandReply = { _, body -> JSONObject().put("ok", true).put("accepted", true).put("operation_id", body.string("operation_id")) }
        controller.stop(expectedTurn = "turn-42")
        runCurrent()
        assertEquals(listOf("stop"), api.sentRoutes)
        assertEquals("turn-42", api.sentBodies.single().string("turn_id"))

        // native_notice deduplicated by native_notice_id per chat.
        val doneControl = JSONObject("""{"available":true,"running":false,"compacting":false,"native_notice":"上下文压缩完成","native_notice_id":"n-1","native_failed":false}""")
        api.liveFrames.tryEmit(LiveFrame(2, false, emptyList(), parseControl(doneControl)))
        runCurrent()
        assertEquals("上下文压缩完成", controller.state.value.commandNotice)
        assertFalse(controller.state.value.commandNoticeFailed)
        controller.clearCommandNotice()
        // Same native_notice_id does not re-pop notice.
        api.liveFrames.tryEmit(LiveFrame(3, false, emptyList(), parseControl(doneControl)))
        runCurrent()
        assertEquals("", controller.state.value.commandNotice)
        // New native_notice_id with failure surfaces cleanly.
        val failControl = JSONObject("""{"available":true,"running":false,"compacting":false,"native_notice":"压缩已结束，未确认成功","native_notice_id":"n-2","native_failed":true}""")
        api.liveFrames.tryEmit(LiveFrame(4, false, emptyList(), parseControl(failControl)))
        runCurrent()
        assertEquals("压缩已结束，未确认成功", controller.state.value.commandNotice)
        assertTrue(controller.state.value.commandNoticeFailed)
    }

    @Test fun executePlanAndStartCodexGoalPreservePersistentDraft() = runTest {
        val store = Wave102Store()
        val api = Wave102Api(
            JSONObject("""{"available":true,"running":false,"settings":{"model":"gpt-classic","effort":"medium","mode":"plan"}}""")
        )
        api.commandReply = { _, body ->
            JSONObject().put("ok", true).put("accepted", true).put("delivery_state", "accepted")
                .put("request_id", body.string("request_id")).put("intent", "start")
        }
        val controller = ChatController(backgroundScope, store)
        controller.bind(key, api, active = true, synthetic = false) {}
        runCurrent()
        controller.edit("我的未发送草稿")
        runCurrent()

        controller.executePlan("plan-1")
        runCurrent()
        assertEquals("我的未发送草稿", controller.state.value.draft)
        assertEquals("我的未发送草稿", store.drafts[key])

        assertFalse(controller.startCodexGoal("clear", expectedKey = key))
        controller.boundSettings = { JSONObject("""{"settings":{"model":"gpt-other","effort":"low","mode":"plan"}}""") }
        assertTrue(controller.startCodexGoal("完成全部单元测试", expectedKey = key))
        runCurrent()
        assertEquals("/goal 完成全部单元测试", api.sentBodies.last().string("text"))
        assertEquals("gpt-other",api.sentBodies.last().getJSONObject("settings").string("model"))
        assertEquals("default",api.sentBodies.last().getJSONObject("settings").string("mode"))
        assertEquals("auto", api.sentBodies.last().string("intent"))
        assertEquals("我的未发送草稿", controller.state.value.draft)
        assertEquals("我的未发送草稿", store.drafts[key])
    }

    @Test fun workspaceLoadsCommandsPerConversationAndHandlesLegacy404Quietly() = runTest {
        val store = Wave102Store()
        var mode = "ok"
        val api = Wave102Api().apply {
            detailHandler = { route, query, _ ->
                assertEquals("composer/commands", route)
                when (mode) {
                    "404" -> throw ServiceFailure(404, detail = "没有这个地址")
                    else -> JSONObject().put(
                        "items",
                        JSONArray().put(
                            JSONObject().put("name", "compact").put("text", "/compact")
                                .put("title", "压缩上下文（${query["id"]}）")
                        )
                    )
                }
            }
        }
        val ws = WorkspaceController(backgroundScope, store)
        ws.bind(key, api, synthetic = false)
        runCurrent()
        ws.loadCommands()
        runCurrent()
        assertTrue(ws.state.value.commandsLoaded)
        assertEquals("压缩上下文（chat-1）", ws.state.value.commands.single().title)

        // Switching to another conversation never leaks chat-1's commands; 404 settles quietly to empty list.
        val other = key.copy(chat = "chat-2")
        mode = "404"
        ws.bind(other, api, synthetic = false)
        runCurrent()
        assertTrue(ws.state.value.commands.isEmpty())
        ws.loadCommands()
        runCurrent()
        assertTrue(ws.state.value.commandsLoaded)
        assertTrue(ws.state.value.commands.isEmpty())
        assertNull(ws.state.value.error)
    }

    @Test fun compactFeedbackCoversUsageCompactingSuccessUnconfirmedAndFailed() {
        val runtime = JSONObject("""{"context_state":"available","percent":72.4}""")
        val idle = compactFeedback(JSONObject(), runtime)
        assertEquals(CompactStatus.Idle, idle.status)
        assertEquals(72, idle.percent)
        assertTrue(idle.detail.contains("72%"))

        val active = compactFeedback(JSONObject("""{"compacting":true,"compact_started":1234}"""), runtime)
        assertEquals(CompactStatus.Compacting, active.status)
        assertEquals(1234L, active.startedSeconds)

        val unconfirmed = compactFeedback(JSONObject(), runtime, unconfirmedCompact = true)
        assertEquals(CompactStatus.Unconfirmed, unconfirmed.status)

        val ok = compactFeedback(JSONObject("""{"compacting":false,"native_notice":"上下文压缩完成","native_failed":false}"""), runtime)
        assertEquals(CompactStatus.Succeeded, ok.status)

        val unsureNotice = compactFeedback(JSONObject("""{"compacting":false,"native_notice":"压缩已结束，未确认成功","native_failed":true}"""), runtime)
        assertEquals(CompactStatus.Unconfirmed, unsureNotice.status)

        val errNotice = compactFeedback(JSONObject("""{"compacting":false,"native_notice":"Codex 后台通信中断","native_failed":true}"""), runtime)
        assertEquals(CompactStatus.Failed, errNotice.status)
    }

    @Test fun compactWatchPollsOnlyWhileCompactingAndClearsMatchingTypedSlashPrefix() = runTest {
        val store = Wave102Store()
        val api = Wave102Api(
            JSONObject("""{"available":true,"running":false,"compacting":false}""")
        )
        val controller = ChatController(backgroundScope, store)
        controller.bind(key, api, active = true, synthetic = false) {}
        runCurrent()
        val readsIdle = api.controlReads
        advanceTimeBy(6_000)
        runCurrent()
        assertEquals("idle Codex must not poll control", readsIdle, api.controlReads)

        // Typed partial slash prefix `/co` + confirmed compact clears only the matching trigger text.
        controller.edit("/co")
        runCurrent()
        api.commandReply = { _, body ->
            api.controlJson = JSONObject("""{"available":true,"running":true,"compacting":true,"active_turn_id":""}""")
            JSONObject().put("ok", true).put("accepted", true).put("delivery_state", "accepted")
                .put("request_id", body.string("request_id")).put("intent", "command").put("text", "已请求原生压缩，等待完成。")
        }
        assertTrue(controller.runCodexCommand("/compact", expectedKey = key, clearMatchingDraft = true))
        runCurrent()
        assertEquals("", controller.state.value.draft)
        assertEquals("", store.drafts[key])
        assertTrue(isCompacting(controller.state.value.control.raw))

        val readsWhileCompacting = api.controlReads
        api.controlJson = JSONObject("""{"available":true,"running":false,"compacting":false,"native_notice":"上下文压缩完成","native_notice_id":"n-poll","native_failed":false}""")
        advanceTimeBy(2_501)
        runCurrent()
        assertTrue("compacting Codex polls control promptly", api.controlReads > readsWhileCompacting)
        assertFalse(isCompacting(controller.state.value.control.raw))
        assertEquals("上下文压缩完成", controller.state.value.commandNotice)
    }
}
