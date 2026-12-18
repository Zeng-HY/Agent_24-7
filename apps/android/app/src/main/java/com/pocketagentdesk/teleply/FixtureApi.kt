package com.pocketagentdesk.teleply

import org.json.JSONArray
import org.json.JSONObject

/**
 * Deliberately synthetic, opt-in demo. Never receives or persists real credentials and never contacts a service.
 * One conversation per source shows that source's inline cards (spec 4.3): a Codex question, a Claude choice and a
 * DeepSeek approval; besides, Claude's next-step box and task card, a Codex plan, DeepSeek's children, archiving,
 * notifications, the computer's voice service and an HTML page with its picture. State lives in [FixtureWorld] so
 * that switching source keeps what was answered.
 */
class FixtureApi(private val source: String = "codex", val world: FixtureWorld = FixtureWorld()) : ReadApi {
    override fun forSource(app: String): ReadApi = FixtureApi(app, world)

    /** 开发者选项 → 示例网络 (0.9.1): the demo computer answers after a while, or cannot be reached at all. */
    private suspend fun net() {
        val network = world.network
        if (network == FixtureNetwork.Offline) throw java.io.IOException("连不上电脑（本地示例：网络已断开）")
        if (network.delay > 0) kotlinx.coroutines.delay(network.delay)
    }

    override suspend fun createSideChat(device: String, body: JSONObject) = net().let { world.createSideChat(body) }

    override suspend fun fork(device: String, app: String, body: JSONObject): JSONObject {
        net()
        return world.fork(app, body)
    }
    override suspend fun control(device: String, chat: String, fresh: Boolean): Control { net(); val control = world.control(source, chat, fresh)
        if (chat != "fixture-btw") return control
        val raw = JSONObject(control.raw).put("capabilities_now", JSONObject().put("fork", false).put("send_modes", JSONArray()))
            .put("capability_notes", JSONObject().put("send", "侧边对话只读，请返回主对话继续提问。"))
        return control.copy(raw = raw.toString()) }

    override suspend fun agents(device: String): List<AgentInfo>? { net(); return world.agentsOf(device) }
    override suspend fun agentsWithFlags(device: String): AgentsAnswer? = agents(device)?.let { AgentsAnswer(it, true) }

    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject { net(); return reply(device, route, query, body).also { if (body != null) lost() } }

    /** 示例网络 回复丢失 (10-27): the demo computer has done what it was asked, and its reply never reaches the phone. */
    private fun lost() { if (world.network == FixtureNetwork.LostReply) throw java.io.IOException("本地示例：电脑做了，回复在路上丢了") }

    private fun reply(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject = when (route) {
        "agent/choices" -> world.agentChoices(query["id"].orEmpty())
        "agent/choose" -> world.choose(requireNotNull(body))
        "chat/new/options" -> if (query["app"] == "testing") world.newOptions() else JSONObject("""{"models":[{"id":"fixture-model","label":"测试模型","efforts":[{"id":"medium","label":"中"}]}]}""")
        "chat/folders" -> world.folders(query["app"].orEmpty())
        "chat/new/draft" -> world.newDraft()
        "chat/new" -> world.createNew(body ?: JSONObject())
        "chat/new/state" -> world.newState(query["request_id"].orEmpty())
        "chat/new/retry" -> world.retryNew(body?.string("request_id").orEmpty())
        "composer/references", "chat/new/references" -> JSONObject().put("items", JSONArray().put(JSONObject().put("kind", query["kind"]).put("id", "fixture-reference").put("app", source).put("name", "固定引用").put("title", "固定引用")))
        "composer/commands" -> world.composerCommands(query["app"].orEmpty().ifBlank { source })
        "files/places" -> JSONObject("""{"items":[{"name":"固定目录","path":"D:/fixture","kind":"conversation"}]}""")
        "files/list" -> JSONObject("""{"path":"D:/fixture","items":[{"kind":"file","app":"pc","id":"fixture-file-ref","download_id":"fixture-download","name":"遥应下载测试-${System.currentTimeMillis()}.txt","path":"D:/fixture/测试.txt"}]}""")
        "chat/files" -> JSONObject().put("items", JSONArray(FixtureWorld.FILES))
        "file/meta" -> if (query["file"] == "fp-biglog") JSONObject("""{"kind":"text","name":"big.log","state":"current","size":5242880,"v":"biglog-v1"}""") else previewMeta(query["file"].orEmpty()) ?: if(query["file"]=="fixture-download") JSONObject().put("kind","download").put("size","固定测试内容".toByteArray().size).put("state","current") else FixtureWorld.FILES.find { it.string("id") == query["file"] }?.let { JSONObject().put("kind", it.string("kind")).put("name", it.string("name")).put("state", "current").put("size", it.optLong("size")).apply { if (it.has("preview")) put("preview", it.string("preview")) } } ?: JSONObject("""{"kind":"text","name":"安全预览.html","state":"current","size":60}""")
        "file/text" -> if (query["file"] == "fp-biglog") world.bigLogChunk(query["offset"]) else JSONObject().put("text", FixtureWorld.previewText(query["file"].orEmpty()) ?: if (query["file"] == "fixture-md") FixtureWorld.MARKDOWN_FILE else FixtureWorld.HTML_FILE)
        "file/zip" -> fixtureZipListing()
        "chat/diff" -> JSONObject("""{"ref":"fixture-diff","path":"测试.txt","hunks":["@@ -1 +1 @@\n-旧内容\n+新内容"],"next":null}""")
        "chat/projects" -> world.tree(query["more"], device)
        "chat/open" -> world.open(body?.string("id").orEmpty())
        "chat/resolve" -> JSONObject().put("items", JSONArray())
        "chat/check" -> world.claudeCheck(body?.optLong("offset") ?: 0)
        "settings/delegation" -> world.delegationSettings(device,body)
        "chats/unlink" -> world.unlink(device,requireNotNull(body))
        "chats/children" -> world.children(device,query["id"].orEmpty(), query["offset"]?.toIntOrNull() ?: 0, query["group_delegated"] == "1")
        "chat/rename" -> world.rename(body?.string("app").orEmpty(), body?.string("id").orEmpty(), body?.string("title").orEmpty())
        "chat/archive" -> world.archive(body?.string("app").orEmpty(), body?.string("id").orEmpty())
        "chat/unarchive" -> world.unarchive(body?.string("app").orEmpty(), body?.string("id").orEmpty())
        "chat/archived" -> world.archived()
        "chat/delete" -> world.delete(body ?: JSONObject())
        "usage" -> world.usage()
        "usage/codex-reset" -> world.usageReset(body ?: JSONObject())
        "claude/choose" -> world.claudeChoose(body?.string("token").orEmpty())
        "claude/next" -> world.claudeNext(body?.string("label").orEmpty())
        "claude/task" -> world.claudeTask(body?.string("title").orEmpty(), body?.string("button").orEmpty())
        "claude/catalog" -> world.claudeCatalog(body?.string("id").orEmpty(), body?.optBoolean("fresh") == true)
        "claude/setting" -> world.claudeSetting(body?.string("id").orEmpty(), body?.string("kind").orEmpty(), body?.string("name").orEmpty())
        "claude/close-menu" -> JSONObject().put("ok", true)
        "deepseek/approval" -> world.deepseekApproval(body?.string("event_id").orEmpty(), body?.string("choice").orEmpty())
        "deepseek/answer" -> JSONObject().put("ok", true)
        "deepseek/models" -> JSONObject("""{"groups":[{"id":"deepseek","name":"DeepSeek","models":[{"id":"deepseek-v4","name":"DeepSeek V4","reasoning":{"efforts":[{"id":"high","name":"高"},{"id":"low","name":"低"}]}}]}]}""")
        "deepseek/permissions" -> JSONObject("""{"options":[{"value":"read","name":"仅可查看","description":"只读文件，不修改"},{"value":"workspace","name":"工作区内修改","description":"只改工作区里的文件"},{"value":"full","name":"完全权限","description":"可以修改电脑上的任何文件","confirm":true}]}""")
        "deepseek/model", "deepseek/permission" -> JSONObject().put("ok", true).put("text", "本地示例：设置已记录")
        "notify" -> world.notifyState()
        "notify/ntfy" -> world.ntfy(body?.optBoolean("on") == true)
        "notify/automations" -> world.automations(body?.string("mode").orEmpty())
        "notify/test" -> world.notifyTest()
        "voice/status" -> JSONObject().put("local", JSONObject().put("ready", true)).put("cloud", JSONObject().put("ready", true))
        "voice/terms", "voice/terms/entry", "voice/terms/remove", "voice/terms/learn" -> world.dictionary.reply(route, body)
        "voice/tidy" -> JSONObject().put("text", FixtureWorld.TIDIED).put("fixes", JSONArray())
        "console/layout" -> if (body == null) world.consoleLayout(device, query["rows"] == "1") else world.applyConsoleLayout(body)
        "status" -> JSONObject().put("ok", true).put("ui_version", "fixture").put("list_revision", world.listRevision).put("layout_revision", world.layoutRevision)
        else -> JSONObject()
    }

    override suspend fun voice(device: String, route: String, query: Map<String, String?>, bytes: ByteArray?, type: String): JSONObject { net(); return world.voice(route) }

    override suspend fun upload(device: String, chat: String, name: String, bytes: ByteArray, image: Boolean, draft: Boolean) =
        net().let { JSONObject() }.put("id", java.util.UUID.randomUUID().toString()).put("kind", "file").put("app", if (image) source else "pc").put("name", name).put("path", "D:/fixture/$name").put("original_size", bytes.size).put("size", bytes.size)

    override suspend fun download(device: String, chat: String, file: String) = net().let {
        when (file) {
            "fixture-png" -> java.util.Base64.getDecoder().decode(FixtureWorld.PNG)
            "fixture-docx" -> java.util.Base64.getDecoder().decode(FixtureWorld.DOCX)
            "fixture-xlsx" -> java.util.Base64.getDecoder().decode(FixtureWorld.XLSX)
            // The file-preview story's own files: pictures are the fixed PNG, the PDF a one-page one, R and text
            // read here, and the spreadsheet the fixed workbook.
            "fp-chart", "fp-logo", "fp-shot-1", "fp-shot-2", "fp-huge" -> java.util.Base64.getDecoder().decode(FixtureWorld.PNG)
            "fp-gif" -> java.util.Base64.getDecoder().decode(FixtureWorld.GIF)
            "fp-contract", "fp-manual" -> java.util.Base64.getDecoder().decode(FixtureWorld.PDF)
            "fp-budget" -> java.util.Base64.getDecoder().decode(FixtureWorld.XLSX)
            "fp-run", "fp-analysis" -> FixtureWorld.R_SOURCE.toByteArray()
            "fp-report" -> FixtureWorld.REPORT_TEXT.toByteArray()
            "fp-audio" -> java.util.Base64.getDecoder().decode(MP3)
            "fp-video" -> java.util.Base64.getDecoder().decode(MP4)
            // 11-26: a Word file too big to draw on the phone, made up here so that nothing real is kept in the tree.
            "fp-bigdoc" -> madeUpBigWord()
            "fp-bigdoc-pdf" -> java.util.Base64.getDecoder().decode(FixtureWorld.PDF)
            "fp-note" -> FixtureWorld.previewText("fp-note")!!.toByteArray()
            else -> "固定测试内容".toByteArray()
        }
    }

    // A picture sent with a message is the fixed picture too, small or whole.
    override suspend fun sentPicture(device: String, id: String, small: Boolean, output: java.io.OutputStream) { net(); world.pictureReads++; output.write(java.util.Base64.getDecoder().decode(FixtureWorld.PNG)) }

    // §5.3's thumbnail: the fixed picture for every file, so both the picture in the text and a card's small copy show.
    override suspend fun thumb(device: String, chat: String, file: String, width: Int, version: String): ByteArray {
        net(); world.thumbReads++
        return java.util.Base64.getDecoder().decode(FixtureWorld.PNG)
    }

    // §5.6: a picture beside the Markdown file comes from the computer, not from the conversation's file list.
    override suspend fun fileResource(device: String, chat: String, file: String, path: String): ByteArray {
        net(); world.resourceReads++
        if (path.endsWith(".png", true) || path.endsWith(".jpg", true)) return java.util.Base64.getDecoder().decode(FixtureWorld.PNG)
        throw ServiceFailure(404, detail = "这个文件旁边没有它")
    }

    override suspend fun fileZip(device: String, chat: String, file: String): JSONObject { net(); world.zipReads++; return fixtureZipListing() }

    // Media streams from an address of the demo computer; tests check the headers.
    override suspend fun mediaSource(device: String, chat: String, file: String, version: String): MediaSource {
        net(); world.mediaReads++
        return MediaSource("https://fixture.invalid/api/file?file=$file", mapOf(
            "X-Teleply-Protocol" to "$TeleplyProtocol", "X-Teleply-Client" to teleplyClientTag(), "Cookie" to "fixture=1",
        ))
    }

    // PowerPoint as the computer's Office turns it into PDF (10-27), after a moment (Office starting); any other file
    // not at all, in the computer's words. Word and Excel are drawn on the phone (10-28) and come here only when the
    // phone cannot draw them.
    override suspend fun filePdf(device: String, chat: String, file: String, limit: Long): ByteArray {
        net()
        world.pdfReads++
        world.pdfGate?.await() ?: run { if (world.pdfDelay > 0) kotlinx.coroutines.delay(world.pdfDelay) }
        if (file != "fixture-pptx") throw ServiceFailure(404, detail = "这个文件不能转成 PDF")
        return java.util.Base64.getDecoder().decode(FixtureWorld.PDF)
    }

    override suspend fun uploadStream(device: String, chat: String, name: String, size: Long, image: Boolean, draft: Boolean, open: () -> java.io.InputStream) =
        net().let { JSONObject() }.put("id", java.util.UUID.randomUUID().toString()).put("kind", "file").put("app", if (image) source else "pc").put("name", name).put("path", "D:/fixture/$name").put("original_size", size).put("size", size)

    // 诊断测速 times these where the network would: the demo's sends show its record too.
    override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
        val timer = if (route == "send") Diagnostics.start("消息提交") else null
        return try {
            net(); world.command(source, route, body).also { answer ->
                val server = if (answer.has("server_ms")) answer.optLong("server_ms", -1).takeIf { it >= 0 } else null
                lost(); Diagnostics.finish(timer, 0, speedOutcome(answer), serverMs = server)
            }
        }
        catch (e: Exception) { Diagnostics.finish(timer, 0, if (e is ServiceFailure) "HTTP ${e.status}" else "网络失败"); throw e }
    }

    override suspend fun receipt(device: String, chat: String, request: String) = net().let {
        world.receipts[request]
            ?: if (request == FixtureSendStory.MISSING_REQUEST) FixtureSendStory.missingReceipt()
            else if (request == FixtureSteerStory.REQUEST) FixtureSteerStory.steerReceipt()
            else JSONObject().put("state", "unknown")
    }

    override suspend fun config() = "fixture"
    override suspend fun accountConfig(): JSONObject = JSONObject().put("version", "fixture").put("email_enabled", false)
    override suspend fun login(name: String, password: String) { world.signedIn = true }
    override suspend fun logout() { world.signedIn = false }
    // The account service itself answers; 示例网络 is about the computer behind it.
    override suspend fun account(): Account { if (!world.signedIn) throw ServiceFailure(401); return Account(world.devices.toList(), "fixture@example.invalid") }
    override suspend fun select(device: String) {
        if (device == "c".repeat(32)) throw ServiceFailure(409, "device_offline")
        if (world.devices.none { it.id == device }) throw ServiceFailure(404)
    }
    override suspend fun renameDevice(device: String, label: String) { world.devices.replaceAll { if (it.id == device) it.copy(label = label) else it } }
    override suspend fun revokeDevice(device: String) { if (!world.devices.removeIf { it.id == device }) throw ServiceFailure(404) }
    // The demo account's password is fixture (进入示例); another is turned down in the service's words.
    override suspend fun deleteAccount(password: String) { if (password != "fixture") throw ServiceFailure(400, detail = "当前密码错误"); world.signedIn = false }
    // 遥应通知 in the demo: fixed answers, no network, no real key (the page is shown, nothing is registered anywhere).
    override suspend fun pushRegister(token: String, label: String, version: String, language: String): JSONObject {
        world.pushRegistered = token; world.pushLabel = label; world.pushLanguage = language
        return JSONObject().put("ok", true).put("platform", "android")
    }
    override suspend fun pushState(token: String): JSONObject = JSONObject().put("ok", true).put("platform", "android").put("registered", world.pushRegistered == token)
    override suspend fun pushUnregister(token: String): JSONObject { if (world.pushRegistered == token) world.pushRegistered = ""; return JSONObject().put("ok", true) }
    override suspend fun pushTest(token: String): JSONObject = JSONObject().put("ok", true).put("text", "本地示例：已请中转发一条")

    override suspend fun chats(device: String, query: String, cursor: String?): Page<Chat> = chatList(device, source, query, cursor)

    override suspend fun chatList(device: String, app: String, query: String, cursor: String?, sort: String, status: String, groupDelegated: Boolean): Page<Chat> {
        net()
        if (query == "performance") return Page(listOf(Chat("performance", "长会话性能示例", "固定数据", "200条消息", "idle", "codex")))
        if (query == "error") throw ServiceFailure(503)
        if (query == "expired") throw ServiceFailure(401)
        // 文件预览示例 is an older row (page 2) so that the demo's first page keeps the rows other examples count on;
        // searching for it finds it on the first page.
        val previewMoved = sort == "updated" && world.sentAt(world.previewChat) != null
        val rows = when {
            cursor != null -> if (previewMoved) emptyList() else listOf(world.previewChat)
            query.isNotBlank() || previewMoved -> world.firstPage() + world.previewChat
            else -> world.firstPage()
        }
        val has = world.appsOf(device)
        val visible = if(groupDelegated) world.grouped(device,rows.filter { it.app in has },app) else rows
        val shown = visible.filter { it.app in has && (app == "all" || it.app in listSourceIDs(app)) && (query.isBlank() || it.title.contains(query) || it.folder.contains(query)) && statusMatches(it.status, status) }
        // The second page is the one finished row above: a list of another state has none.
        val more = !previewMoved && cursor == null && query.isBlank() && statusMatches("idle", status)
        val ordered = if (sort == "updated") shown.sortedByDescending { world.sentAt(it) ?: 0L } else shown
        return Page(ordered.map { it.copy(created = it.updated, updated = world.sentAt(it) ?: it.updated) }, if (more) "page2" else null, more)
    }

    private fun statusMatches(value: String, filter: String) = when (filter) {
        "running" -> value == "running"
        "waiting" -> value == "waiting"
        "idle" -> value in setOf("idle", "stopped", "failed")
        else -> true
    }

    /** A file-preview story's file as the file page reads it; null for every other file. */
    private fun previewMeta(id: String): JSONObject? = FixtureWorld.PREVIEW_FILES.find { it.id == id }?.let { file ->
        JSONObject().put("kind", file.kind).put("name", file.name).put("state", file.state.ifBlank { "current" })
            .put("size", file.size).put("view", file.view)
            .apply { if (file.version.isNotBlank()) put("v", file.version); if (file.preview.isNotBlank()) put("preview", file.preview) }
    }

    override suspend fun history(device: String, chat: String, before: String?, around: String?, count: Int): Page<Message> {
        net()
        if (chat == "performance") return Page((1..200).map { i -> Message("perf-$i", if (i % 4 == 0) "user" else "assistant", "## 固定消息 $i\n" + "这是用于滚动、锚点和字号检查的脱敏测试内容。".repeat(16) + "\n```kotlin\nval fixture = $i\n```", order = i.toDouble()) }, meta = world.meta(source, chat))
        if (before != null) return Page(listOf(Message("m0", "user", "更早的测试消息。")), meta = world.meta(source, chat))
        if (world.isCreated(chat) || chat == FixtureWorld.MADE_THREAD) return Page(world.messages(source, chat), meta = world.meta(source, chat))
        return Page(world.messages(source, chat), "m1", source == "codex", meta = world.meta(source, chat))
    }

    override suspend fun message(device: String, chat: String, message: String) = net().let { Message(message, "assistant", FixtureWorld.EXAMPLE) }
    override suspend fun search(device: String, chat: String, query: String, cursor: String?) = net().let { Page(listOf(Message("m2", "assistant", "…原生阅读示例…"))) }
    override fun close() = Unit

    private companion object {
        val A = "a".repeat(32)
        val B = "b".repeat(32)
    }
}

/**
 * 开发者选项 → 示例网络: how the demo computer answers (0.9.1), to see the app on a slow or broken connection; and since
 * 10-27 回复丢失: it does what is asked (an answer, an approval, a press of Claude's) but the reply never comes back, to
 * see 核对上次操作. Reads are answered as with 立即.
 */
enum class FixtureNetwork(val label: String, val delay: Long) { Instant("立即", 0), Normal("一般", 400), Slow("慢", 2_500), Offline("断开", 0), LostReply("回复丢失", 0) }

/** Shared state of the demo across sources: answered cards, queue, receipts, archive, notifications and voice. */
class FixtureWorld {
    fun bigLogChunk(rawOffset: String?): JSONObject {
        val offset = (rawOffset ?: "0").toLongOrNull()
        val (text, next) = when (offset) {
            0L -> "log 1\nlog 2\n" to 2_097_152L
            2_097_152L -> "log 3\nlog 4\n" to 4_194_304L
            4_194_304L -> "log 5\nlog 6" to null
            else -> throw ServiceFailure(400, detail = "这个位置读不了，请从头重新打开文件")
        }
        return JSONObject().put("text", text).put("offset", offset).put("next_offset", next ?: JSONObject.NULL)
            .put("total_size", 5_242_880L).put("lines", 2).put("truncated", next != null)
    }

    var layoutRevision: Long? = 1L
    private val pinned = mutableListOf("codex:question")
    private val groupItems = mutableListOf("testing:test-waiting", "codex:missing-demo")
    private val layoutMeta = JSONObject().put("codex:missing-demo", JSONObject()
        .put("app", "codex").put("id", "missing-demo").put("title", "已删的旧对话"))

    fun consoleLayout(device: String, withRows: Boolean): JSONObject {
        val group = JSONObject().put("id", "grp_demo").put("name", "常用项目").put("color", "blue")
            .put("items", JSONArray(groupItems)).put("sort", "manual").put("collapsed", true)
        return JSONObject().put("pinned", JSONArray(pinned)).put("pinned_sort", "manual").put("pinned_collapsed", false)
            .put("groups", JSONArray().put(group)).put("meta_cache", layoutMeta).apply {
                if (withRows && layoutRevision != null) {
                    val rows = JSONObject()
                    for (chat in firstPage() + previewChat) {
                        val key = chatKey(chat)
                        if (chat.app in appsOf(device) && (key in pinned || key in groupItems)) rows.put(key, item(chat).put("kind", chat.kind))
                    }
                    put("rows", rows).put("revision", layoutRevision)
                }
            }
    }

    fun applyConsoleLayout(body: JSONObject): JSONObject {
        val key = body.getString("key")
        when (body.getString("action")) {
            "move_item" -> {
                require(body.string("target_kind") == "pinned")
                groupItems.remove(key)
                pinned.remove(key)
                pinned.add(0, key)
                body.optJSONObject("meta")?.let { layoutMeta.put(key, it) }
            }
            "unpin_item" -> pinned.remove(key)
            else -> throw ServiceFailure(400)
        }
        layoutRevision = (layoutRevision ?: 0L) + 1
        return consoleLayout("", false)
    }

    var listRevision: Long? = null
    var choices404 = false
    private val choicesByChat = mutableMapOf<String, JSONObject>()

    fun newOptions() = JSONObject("""{
        "models":[{"id":"fixture-model","label":"示例模型","efforts":[{"id":"medium","label":"中"}],"default_effort":"medium"}],
        "default_model_label":"跟电脑的示例模型设置","note":"","projects":[],"default_project":"",
        "permissions":{"options":[{"value":"auto","name":"示例自动","description":"自动执行示例操作","confirm":true}],
            "default_label":"跟电脑的示例权限设置","note":""}
    }""")

    fun agentChoices(chat: String): JSONObject {
        if (choices404) throw ServiceFailure(404)
        return choicesByChat.getOrPut(chat) {
            val options = newOptions()
            JSONObject().put("applies", "next_message").put("note", "")
                .put("model", JSONObject().put("current", "").put("effort", "").put("current_label", "电脑模型").put("options", options.getJSONArray("models")))
                .put("permission", JSONObject().put("current", "").put("current_label", "电脑权限").put("options", options.getJSONObject("permissions").getJSONArray("options")))
        }
    }

    fun choose(body: JSONObject): JSONObject {
        val choices = agentChoices(body.getString("id"))
        val kind = body.getString("kind")
        val entry = choices.getJSONObject(kind)
        val value = body.getString("value")
        if (value.isEmpty()) {
            entry.put("current", "").put("effort", "").put("current_label", if (kind == "model") "电脑模型" else "电脑权限")
            if (entry.has("overridden")) entry.put("overridden", false)
            return JSONObject().put("ok", true).put("choices", choices)
        }
        val option = entry.rows("options") { it }.firstOrNull { it.string(if (kind == "model") "id" else "value") == value }
            ?: throw ServiceFailure(400)
        if (option.optBoolean("confirm") && !body.optBoolean("confirmed")) throw ServiceFailure(400)
        val label = if (kind == "model") {
            val effort = option.rows("efforts") { it }.firstOrNull { it.string("id") == body.string("effort") } ?: throw ServiceFailure(400)
            entry.put("effort", effort.string("id"))
            option.string("label") + " · " + effort.string("label")
        } else option.string("name")
        entry.put("current", value).put("current_label", label)
        return JSONObject().put("ok", true).put("message", "已换成 $label，下一条消息起生效").put("choices", choices)
    }

    val receipts = mutableMapOf<String, JSONObject>()
    @Volatile var network = FixtureNetwork.Instant
    /** The desktop apps each demo computer has (remote.py machine apps); 测试电脑 B has no Claude, like a tester's (0.9.1). */
    val apps = mutableMapOf("b".repeat(32) to listOf("codex", "deepseek"))
    /** When true, /api/agents returns null (simulating a legacy host returning 404). */
    var legacyAgents404 = false
    fun appsOf(device: String) = apps[device] ?: listOf("codex", "claude", "deepseek", "testing")
    fun agentsOf(device: String): List<AgentInfo>? {
        if (legacyAgents404) return null
        val has = appsOf(device).toSet()
        return (AgentCatalogSnapshot.BuiltinAgents + TESTING_AGENT).filter { it.id in has }.map { it.copy(caps = it.caps.copy(rename = it.id in setOf("codex", "deepseek"), fork = it.id in setOf("codex", "claude"))) }
    }
    /** Signed in to the demo service (登录 with anything, 进入示例); its computers can be renamed or removed. */
    var signedIn = false
    val devices = mutableListOf(Computer("a".repeat(32), "测试电脑 A", true), Computer("b".repeat(32), "测试电脑 B", true), Computer("c".repeat(32), "离线电脑", false))
    /** State reads asked of the demo computer (source, conversation, fresh): polls must not ask for fresh ones. */
    val stateReads = mutableListOf<Triple<String, String, Boolean>>()
    /** Times the demo computer "opened Claude's menus" to read the model list: a fresh read, or none kept yet. */
    var desktopMenuReads = 0
    /** Pictures sent with messages the demo computer was asked for, small or whole: the phone keeps them after once. */
    var pictureReads = 0
    /** Answer thumbnails the demo computer was asked for (§5.3). */
    var thumbReads = 0
    /** C's routes: same-folder resources, zip listings and media sources. */
    var resourceReads = 0
    var zipReads = 0
    var mediaReads = 0
    /** Office files the demo computer was asked to turn into PDF; how long it takes (Office starting), or what it waits for (tests). */
    var pdfReads = 0
    @Volatile var pdfDelay = 1_500L
    @Volatile var pdfGate: kotlinx.coroutines.CompletableDeferred<Unit>? = null
    private var claudeModel = "Opus 4.7"
    private var claudeEffort = "高"
    private var claudeMode = "default"
    private val claudeCatalogs = mutableMapOf<String, JSONObject>()
    /** Effort entries the demo's Claude model list shows in place of its three (tests: the desktop's named levels, a slider). */
    var claudeEfforts: JSONArray? = null
    /**
     * Conversations the demo computer is not showing (10-27): a Codex one not open there, which waits for 电脑上打开, and
     * a Claude one with its settings recorded, which takes a message all the same. 电脑上打开, a Claude message or a pick
     * in its model menu opens them there, as the computer does.
     */
    private val away = mutableSetOf(AWAY_CODEX, AWAY_CLAUDE)
    /** 11-17: 电脑上打开 was asked for the stuck Codex conversation and no Codex window took it. */
    private var codexOpenNotTaken = false
    private val awaySettings = JSONObject().put("model", "claude-opus-5-5").put("effort", "high").put("mode", "auto")
    private val newRequests = mutableMapOf<String, JSONObject>()
    private var drafts = 0
    private val branches = mutableListOf(
        Chat("fixture-btw", "旁问一个问题", app = "claude", parent = "claude-next", kind = "side_chat", readable = true, status = "idle"),
        Chat("fixture-fork", "另一种方案", app = "codex", parent = "plan-demo", kind = "fork", readable = true, status = "running"),
        Chat("fixture-session", "独立子会话", app = "codex", parent = "plan-demo", kind = "side_session", readable = true, status = "idle"),
    )
    private val sideRequests = mutableMapOf<String, Pair<List<Any>, String>>()
    private var sideChatCount = 0

    // JSONObject and JSONArray use reference equality. Compare settings by JSON content.
    private fun sideChatSetting(value: Any): Any = when (value) {
        is JSONObject -> value.keys().asSequence().associateWith { sideChatSetting(value.get(it)) }
        is JSONArray -> (0 until value.length()).map { sideChatSetting(value.get(it)) }
        else -> value
    }

    @Synchronized
    fun createSideChat(body: JSONObject): JSONObject {
        val requestId = body.opt("request_id") as? String ?: ""
        if (!Regex("[0-9a-f]{32}").matches(requestId))
            throw ServiceFailure(400, detail = "请求编号格式不对，尚未创建侧边对话", notSubmitted = true)
        val parent = body.optJSONObject("parent") ?: JSONObject()
        val app = body.string("app")
        val text = body.string("text")
        val settings = body.optJSONObject("settings") ?: JSONObject()
        val signature = listOf(parent.string("app"), parent.string("id"), app, body.string("mode"),
            text, body.string("quote"), sideChatSetting(settings))
        sideRequests[requestId]?.let { (original, response) ->
            if (signature != original) throw ServiceFailure(400, detail = "此请求已经提交，不能用同一编号发送不同内容", notSubmitted = true)
            return JSONObject(response).put("repeated", true)
        }
        if (text.isBlank()) throw ServiceFailure(400, detail = "请输入侧边对话内容", notSubmitted = true)
        val id = "fixture-side-${++sideChatCount}"
        val title = text.replace(Regex("\\s+"), " ").trim().take(50)
        val row = Chat(id, title, app = app, folder = parent.string("folder"), parent = parent.string("id"),
            parentApp = parent.string("app"), parentTitle = parent.string("title"), kind = "side_chat", status = "running")
        created += row to text
        val response = JSONObject().put("ok", true).put("app", app).put("id", id).put("title", title)
            .put("cwd", parent.string("cwd")).put("folder", row.folder).put("kind", row.kind)
            .put("parent", row.parent).put("parent_app", row.parentApp)
        sideRequests[requestId] = signature to response.toString()
        return response
    }

    private val forkRequests = mutableMapOf<Pair<String, String>, JSONObject>()
    private val forkPrompts = mutableMapOf<String, String>()
    fun fork(app: String, body: JSONObject): JSONObject = forkRequests.getOrPut(app to body.getString("request_id")) {
        val parent = body.getString("id")
        val id = java.util.UUID.randomUUID().toString()
        val prompt = body.string("prompt")
        val row = Chat(id, prompt.ifBlank { "新分叉" }, app = app, parent = parent, kind = "fork", readable = true, status = "idle")
        branches.add(row)
        forkPrompts[id] = prompt
        child(row).put("ok", true).put("prompt_sent", prompt.isNotBlank())
    }

    private val sendTimes = mutableMapOf<String, Long>()
    fun sentAt(row: Chat) = sendTimes[chatKey(row)]
    private val created = mutableListOf<Pair<Chat, String>>()
    private val queues = mutableMapOf<String, MutableMap<String, Queued>>()
    private var codexAnswered = false
    /** 第二批 A1/A2：给 Codex 的控制态加一份 capabilities_now（测试停止、模式按钮按此刻能力）。 */
    var codexCapsNow: JSONObject? = null
    /** 第二批 A3：假助手此刻不能批准，带一句中文原因。 */
    var testingApproveBlocked: String? = null
    /** 通用卡片（第二批 A3）：假助手两张卡片中已经答过的，以及答复时发出去的请求体（测试用）。 */
    val testingAnswered = mutableSetOf<String>()
    val testingAnswers = mutableListOf<JSONObject>()
    private var claudeStep = 0
    /** What is ticked in Claude's second question, which takes several: its first option to begin with. */
    private val claudePicked = mutableSetOf("t-choice-3")
    private var deepseekDecided = false
    private var running = mutableMapOf<String, Boolean>()
    /** 11-27: the demo steer story's running command was ended by 结束这条命令. */
    var steerKilled = false
    private var turns = mutableMapOf<String, String>()
    private var turnCount = 0
    private var nextPressed = ""
    private val tasksDone = mutableSetOf<String>()
    private var planDone = false
    private var claudeOffset = 0L
    private val claudeChecks = mutableMapOf<Long, Int>()
    private val archivedKeys = linkedSetOf<String>()
    private val deleted = mutableSetOf<String>()
    private var ntfyOn = false
    private var automationMode = "codex"
    /** The last phone registration the demo saw: fixed data, never a real key (demonstration only). */
    var pushRegistered = ""
    var pushLabel = ""
    var pushLanguage = ""
    private val recent = ArrayDeque<JSONObject>()
    internal val dictionary = FixtureVoiceDictionary()
    private var voiceChunks = 0

    private fun all() = listOf(
        Chat("demo", "原生阅读示例", "测试项目", "Markdown、表格和代码", if (running["codex"] == true) "running" else "idle", "codex", NOW - 60_000),
        Chat("claude-demo", "Claude 选项示例", "测试项目", if (claudeStep < 2) "请选择发布说明的格式" else "已选好格式", if (claudeStep < 2) "waiting" else "idle", "claude", NOW - 600_000),
        Chat("deepseek-demo", "DeepSeek 批准示例", "固定测试项目", if (!deepseekDecided) "批准这一步吗？" else "已处理批准", if (!deepseekDecided) "waiting" else "running", "deepseek", NOW - 1_800_000,
            children = DEEPSEEK_CHILDREN.take(2), childCount = DEEPSEEK_CHILDREN.size, childRunning = 1),
        Chat("test-running", "测试对话 A", "测试项目", "正在跑测试", if (running["testing"] == false) "idle" else "running", "testing", NOW - 2_400_000),
        Chat("test-waiting", "测试对话 B", "", "等你选择", "waiting", "testing", NOW - 3_000_000),
        Chat("question", "只读问题记录", "测试项目", "问题卡在时间线里作答", "waiting", "codex", NOW - 7_200_000),
        Chat("claude-next", "Claude 下一步示例", "测试项目", "下一步按钮和任务卡片", "idle", "claude", NOW - 9_000_000),
        Chat("plan-demo", "Codex 计划示例", "测试项目", if (planDone) "已按计划开始" else "计划待确认", if (planDone && running["codex"] == true) "running" else "idle", "codex", NOW - 10_800_000),
        Chat(AWAY_CODEX, "电脑上没打开的 Codex 对话", "测试项目", "先在电脑上打开才能发", "idle", "codex", NOW - 12_000_000),
        Chat(AWAY_CODEX_STUCK, "电脑上打开也接不上的 Codex 对话", "测试项目", "Codex 没接手", "idle", "codex", NOW - 12_300_000),
        Chat(AWAY_CLAUDE, "电脑上没在显示的 Claude 对话", "测试项目", "照样能发，电脑会先切过去", "idle", "claude", NOW - 12_600_000),
        Chat(UNGROUPED, "未分组的会话", "", "不在 DeepSeek 工作区里，多是脚本或命令行开的一次性会话", "idle", "deepseek", NOW - 14_400_000, group = true,
            children = listOf(Chat("ds-stray-1", "整理下载目录（脚本）", "", "", "idle", "deepseek", NOW - 14_400_000, kind = "script")), childCount = 1),
        FixtureSendStory.chat(),
        FixtureSteerStory.chat(),
    )
    private fun attachBranches(row: Chat): Chat {
        val nested = branches.filter { it.parent == row.id && it.app == row.app }
        if (nested.isEmpty()) return row
        return row.copy(branches = nested, branchCount = nested.size, children = row.children + nested, childCount = row.childCount + nested.size)
    }
    fun firstPage() = (created.map { it.first }.reversed() + all()).map(::withRenamedTitle).map(::attachBranches).filter { "${it.app}:${it.id}" !in archivedKeys && "${it.app}:${it.id}" !in deleted }

    fun control(app: String, chat: String, fresh: Boolean): Control {
        stateReads += Triple(app, chat, fresh)
        return state(app, chat)
    }

    private fun claudeId(name: String) = if (name.startsWith("Sonnet")) "sonnet" else "opus"

    /** Claude's model list as the computer keeps it (claude_control catalog): kept unless [fresh] or the model changed. */
    fun claudeCatalog(id: String, fresh: Boolean): JSONObject {
        if (id == AWAY_CLAUDE) return awayCatalog()
        val model = claudeId(claudeModel)
        val kept = claudeCatalogs[id]
        if (kept != null && !fresh && kept.string("model_id") == model) return JSONObject(kept.toString()).put("cached", true)
        if (!fresh) claudeCatalogs.values.lastOrNull { it.string("model_id") == model }?.let { other ->
            return JSONObject(other.toString()).put("cached", true).put("borrowed", true).apply { rows("effort") { it }.forEach { it.put("selected", false) } }
        }
        desktopMenuReads++
        return catalogNow().also { claudeCatalogs[id] = it }
    }
    private fun catalogNow() = JSONObject().put("model_id", claudeId(claudeModel)).put("updated_at", NOW).put("cached", false)
        .put("model", JSONArray(listOf("Opus 4.7", "Sonnet 4.6").map { JSONObject().put("name", it).put("selected", it == claudeModel) }))
        .put("effort", claudeEfforts?.let { JSONArray(it.toString()) } ?: JSONArray(listOf("高", "中", "低").map { JSONObject().put("name", it).put("selected", it == claudeEffort) }))

    /** The away Claude conversation's list as the desktop names it: its models and six named effort levels. */
    private fun awayCatalog() = JSONObject().put("model_id", awaySettings.string("model")).put("updated_at", NOW).put("cached", true)
        .put("model", JSONArray(AWAY_MODELS.map { (id, name) -> JSONObject().put("name", name).put("selected", id == awaySettings.string("model")) }))
        .put("effort", JSONArray(AWAY_EFFORTS.map { (name, value) -> JSONObject().put("name", name).put("selected", value == awaySettings.string("effort")) }))

    /** A Claude setting applied "on the computer": the state and the list come back, nothing is read again. */
    fun claudeSetting(id: String, kind: String, name: String): JSONObject {
        if (id == AWAY_CLAUDE) {
            // The computer shows the conversation first, then makes the change there.
            away -= id
            when (kind) {
                "model" -> AWAY_MODELS.find { it.second == name }?.let { awaySettings.put("model", it.first) }
                "effort" -> AWAY_EFFORTS.find { it.first == name }?.let { awaySettings.put("effort", it.second) }
                "mode" -> awaySettings.put("mode", name)
            }
            return JSONObject().put("ok", true).put("text", "本地示例：电脑切到这个对话后换好了").put("state", JSONObject(state("claude", id).raw)).apply { if (kind != "mode") put("catalog", awayCatalog()) }
        }
        when (kind) {
            "model" -> { claudeModel = name; claudeEffort = "高" }
            "effort" -> claudeEffort = name
            "mode" -> claudeMode = name
        }
        val result = JSONObject().put("ok", true).put("text", "本地示例：已在电脑上换好").put("state", JSONObject(state("claude", id).raw))
        if (kind != "mode") result.put("catalog", catalogNow().also { claudeCatalogs[id] = it })
        return result
    }

    fun composerCommands(app: String): JSONObject {
        val items = when (app) {
            "codex" -> listOf(
                JSONObject().put("name", "compact").put("text", "/compact").put("title", "压缩上下文").put("detail", "把较早的对话压成摘要，腾出上下文").put("input", "").put("scope", "内置命令"),
                JSONObject().put("name", "plan").put("text", "/plan").put("title", "计划模式").put("detail", "先制定计划，确认后执行").put("input", "任务").put("scope", "内置命令"),
                JSONObject().put("name", "goal").put("text", "/goal").put("title", "长任务目标").put("detail", "支持持续模式的模型会开启 Persistent，其他模型使用原生目标").put("input", "目标").put("scope", "内置命令"),
                JSONObject().put("name", "persistent").put("text", "/persistent").put("title", "持续模式").put("detail", "需要支持 Persistent 的模型，适合长任务").put("input", "任务").put("scope", "内置命令"),
            )
            "claude" -> listOf(
                JSONObject().put("name", "compact").put("text", "/compact").put("title", "压缩上下文").put("detail", "把较早的对话压成摘要；后面可写要保留的重点").put("input", "要保留的重点").put("scope", "内置命令"),
                JSONObject().put("name", "plan").put("text", "/plan").put("title", "计划模式").put("detail", "先出计划、不改文件").put("input", "要计划的事").put("scope", "内置命令"),
            )
            "deepseek" -> listOf(
                JSONObject().put("name", "compact").put("text", "/compact").put("title", "压缩上下文").put("detail", "把较早的对话压成摘要，腾出上下文").put("input", "").put("scope", "内置命令"),
                JSONObject().put("name", "goal").put("text", "/goal").put("title", "长任务目标").put("detail", "设定、查看或暂停一个长任务的目标").put("input", "").put("scope", "内置命令"),
            )
            else -> emptyList()
        }
        return JSONObject().put("items", JSONArray(items))
    }

    fun folders(app: String) = if (app == "deepseek") JSONObject("""{"items":[{"path":"D:/fixture","name":"固定测试项目","sources":["DeepSeek 工作区"]}]}""")
        else JSONObject("""{"items":[{"path":"D:/fixture","name":"固定测试项目","sources":["Codex 项目"]},{"path":"D:/fixture-docs","name":"文档项目","sources":["Claude 项目"]},{"path":"D:/fixture-site","name":"网站项目","sources":["Codex 对话"]}]}""")
    fun newDraft(): JSONObject = JSONObject().put("request_id", (++drafts).toString(16).padStart(32, '0'))

    /**
     * A first message: the demo computer creates it in three looks (opening the app, sending, done). "测试失败" (or
     * "fail", for typing on an emulator) plays one that did not go out, until 继续发送.
     */
    fun createNew(body: JSONObject): JSONObject {
        val rid = body.string("request_id")
        val fail = body.string("text") in setOf("测试失败", "fail")
        newRequests.getOrPut(rid) { JSONObject().put("body", body).put("checks", 0).put("fail", fail) }
        return if (fail) failedNew(rid) else JSONObject().put("request_id", rid).put("state", "creating").put("timing", JSONObject().put("active", JSONObject().put("name", "desktop_open")))
    }
    private fun failedNew(rid: String) = JSONObject().put("request_id", rid).put("state", "failed").put("not_submitted", true).put("can_retry", true).put("message", "本地示例：电脑上的应用没有响应，首条消息没有发出")
    fun newState(rid: String): JSONObject {
        val row = newRequests[rid] ?: return JSONObject().put("request_id", rid).put("state", "draft")
        if (row.optBoolean("fail")) return failedNew(rid)
        val n = row.optInt("checks") + 1
        row.put("checks", n)
        if (n == 1) return JSONObject().put("request_id", rid).put("state", "creating").put("timing", JSONObject().put("active", JSONObject().put("name", "desktop_open")))
        if (n == 2) return JSONObject().put("request_id", rid).put("state", "dispatching").put("timing", JSONObject().put("active", JSONObject().put("name", "send_text")))
        val body = row.getJSONObject("body")
        val made = row.optString("id").ifBlank {
            val id = "fixture-new-${created.size + 1}"
            val title = body.string("text").replace(Regex("\\s+"), " ").trim().take(30).ifBlank { "新对话" }
            created += Chat(id, title, if (body.optBoolean("projectless")) "" else body.string("folder").substringAfterLast('/'), body.string("text").take(40), "idle", body.string("app").ifBlank { "codex" }, NOW) to body.string("text")
            row.put("id", id); id
        }
        val chat = created.first { it.first.id == made }.first
        return JSONObject().put("request_id", rid).put("state", "accepted").put("app", chat.app).put("id", made).put("title", chat.title).put("folder", chat.folder)
    }
    fun retryNew(rid: String): JSONObject {
        newRequests[rid]?.put("fail", false)
        return JSONObject().put("request_id", rid).put("state", "creating").put("timing", JSONObject().put("active", JSONObject().put("name", "desktop_open")))
    }

    /**
     * The away Claude conversation as claude_control reads it: while another one is shown, from its record only (the
     * name kept for its model, no desktop labels, why); once shown, with the desktop's labels.
     */
    private fun awayClaude(shown: Boolean, run: Boolean, turn: String, queued: List<Queued>, turnMap: Map<String, String>): Control {
        val name = AWAY_MODELS.find { it.first == awaySettings.string("model") }?.second
        val raw = JSONObject().put("settings", JSONObject(awaySettings.toString())).put("recorded_label", name).put("mode_options", JSONArray(AWAY_MODES)).put("actions", JSONArray())
        if (!shown) return Control(false, false, "", false, emptyList(), emptyMap(), false, raw.put("available", false).put("on_screen", false)
            .put("model_label", JSONObject.NULL).put("effort_label", JSONObject.NULL).put("mode_label", JSONObject.NULL).put("reason", "电脑上显示的不是此 Claude 会话；请点击「电脑上打开」").toString())
        raw.put("available", true).put("on_screen", true).put("running", run).put("model_label", name).put("effort_label", AWAY_EFFORTS.find { it.second == awaySettings.string("effort") }?.first)
            .put("mode_label", DESKTOP_MODES[awaySettings.string("mode")]).put("queued", JSONArray())
        return Control(true, run, turn, true, queued, turnMap, false, raw.toString())
    }

    private fun state(app: String, chat: String): Control {
        val queued = queues[app].orEmpty().values.toList()
        val run = running[app] == true
        val turn = turns[app].orEmpty()
        val turnMap = if (turn.isBlank()) emptyMap() else mapOf(turn to if (run) "inProgress" else "interrupted")
        // Not open on the demo computer, Codex answers as codex_control does: not available, why, no settings.
        if (chat == AWAY_CODEX) return if (chat in away) Control(false, false, "", false, emptyList(), emptyMap(), false, CODEX_AWAY)
            else Control(true, run, if (run) turn else "", true, queued, turnMap, false, JSONObject(CODEX_STATE).put("questions", JSONArray()).toString())
        // 11-17: 电脑上打开 found no Codex window taking it; the state says why and stays unavailable.
        if (chat == AWAY_CODEX_STUCK) return Control(false, false, "", false, emptyList(), emptyMap(), false,
            if (codexOpenNotTaken) CODEX_NOT_TAKEN else CODEX_AWAY)
        if (chat == AWAY_CLAUDE) return awayClaude(chat !in away, run, turn, queued, turnMap)
        // 11-27: Codex is running a command, and the phone's steer waits for that step to finish. After the demo's
        // 结束这条命令 the command field goes to null (the turn itself keeps going).
        if (chat == FixtureSteerStory.CHAT) {
            val raw = JSONObject(CODEX_STATE)
                .put("questions", JSONArray())
                .put("running", true)
                .put("turn_id", "steer-turn")
                .put("command", if (steerKilled) JSONObject.NULL else JSONObject().put("running", true).put("since_ms", NOW - 8_000).put("can_kill", true))
                .put("capabilities_now", JSONObject().put("kill_command", !steerKilled).put("send_modes", JSONArray(listOf("send", "steer", "queue"))))
            return Control(true, true, "steer-turn", true, queued, mapOf("steer-turn" to "inProgress"), false, raw.toString())
        }
        // A conversation the demo just created, or Codex made from a reply, has nothing waiting in it.
        if (created.any { it.first.id == chat } || chat == MADE_THREAD) return when (app) {
            "claude" -> Control(true, false, "", true, emptyList(), emptyMap(), false, JSONObject(CLAUDE_STATE).apply { remove("prompt") }.toString())
            "deepseek" -> Control(true, false, "", true, emptyList(), emptyMap(), false, JSONObject(DEEPSEEK_STATE).put("interactions", JSONArray()).toString())
            else -> Control(true, false, "", true, emptyList(), emptyMap(), false, JSONObject(CODEX_STATE).put("questions", JSONArray()).toString())
        }
        return when (app) {
            "claude" -> {
                val raw = JSONObject(CLAUDE_STATE)
                raw.getJSONObject("settings").put("model", claudeId(claudeModel)).put("mode", claudeMode).put("effort", mapOf("高" to "high", "中" to "medium", "低" to "low")[claudeEffort] ?: claudeEffort)
                raw.put("model_label", claudeModel).put("effort_label", claudeEffort)
                    .put("mode_label", DESKTOP_MODES[claudeMode] ?: claudeMode)
                raw.put("running", run).put("stop_token", if (run) "t-stop" else "")
                raw.put("queued", JSONArray(queued.map { JSONObject().put("id", it.id).put("text", it.text).put("token", "t-steer-${it.id}") }))
                if (chat == "claude-next") {
                    // The computer shows this conversation; the task card waits there until it is dealt with.
                    raw.remove("prompt")
                    raw.put("on_screen", true).put("tasks", JSONArray(listOf(TASK_TITLE).filter { it !in tasksDone }))
                    return Control(true, run, turn, true, queued, turnMap, false, raw.toString())
                }
                when (claudeStep) {
                    0 -> Unit
                    1 -> raw.put("prompt", claudeSecond())
                    else -> raw.remove("prompt")
                }
                // As computers before Windows dev.23 sent them: the question's buttons again, by their raw names. The app
                // shows only the question (web askParts).
                raw.optJSONObject("prompt")?.let { prompt -> raw.put("actions", JSONArray(prompt.rows("choices") { JSONObject().put("name", it.string("label") + " " + it.string("description")).put("token", it.string("token")) })) }
                Control(true, run, turn, true, queued, turnMap, claudeStep < 2, raw.toString())
            }
            "deepseek" -> {
                val raw = JSONObject(DEEPSEEK_STATE)
                if (deepseekDecided) raw.put("interactions", JSONArray())
                Control(true, run, turn, true, queued, turnMap, !deepseekDecided, raw.toString())
            }
            "testing" -> {
                val testRunning = if (chat == "test-running") running["testing"] != false else run
                // 第二批 A3：测试对话 B 里有一张批准卡和一张提问卡（和 agents/testing.py 一样），答过的不再列出。
                val cards = if (chat == "test-waiting") JSONArray(TESTING_CARDS.filter { it.string("id") !in testingAnswered }.map { it }) else JSONArray()
                val waiting = cards.length() > 0
                val raw = JSONObject().put("available", true).put("running", testRunning)
                    .put("status", if (testRunning) "running" else if (chat == "test-waiting" && waiting) "waiting" else "idle")
                    .put("turn_id", if (testRunning) "turn-1" else "").put("settings", JSONObject()).put("questions", cards)
                    .put("queued", JSONArray()).put("queue_available", true).put("stop_token", "stop-1")
                testingApproveBlocked?.let { reason ->
                    raw.put("capabilities_now", JSONObject().put("approve", false))
                        .put("capability_notes", JSONObject().put("approve", reason))
                }
                Control(true, testRunning, if (testRunning) "turn-1" else "", true, queued, turnMap, waiting, raw.toString())
            }
            else -> {
                val raw = JSONObject(CODEX_STATE)
                // The 11-26 发送 story has no waiting card of its own.
                if (chat == FixtureSendStory.CHAT) {
                    raw.put("questions", JSONArray())
                    return Control(true, run, if (run) turn else "", true, queued, turnMap, false, raw.toString())
                }
                if (chat == "plan-demo") {
                    raw.put("questions", JSONArray()).put("plan", JSONObject().put("id", "plan-item-1").put("turn_id", "plan-turn").put("text", PLAN).put("ready", !planDone && running["codex"] != true))
                        .put("images", JSONArray(PLAN_PICTURES))
                    return Control(true, run, if (run) turn else "", true, queued, turnMap, false, raw.toString())
                }
                if (codexAnswered) raw.getJSONArray("questions").getJSONObject(0).put("status", "answered").put("editable", true)
                codexCapsNow?.let { raw.put("capabilities_now", JSONObject(it.toString())) }
                Control(true, run, if (run) turn else "", true, queued, turnMap, !codexAnswered, raw.toString())
            }
        }
    }

    fun command(app: String, route: String, body: JSONObject): JSONObject {
        // 11-27 S2: 结束这条命令 ends only the demo's running command; there is no turn stop here.
        if (route == "kill-command") return killCommand(body)
        // 通用布局的答复（第二批 A3）：记下请求体，卡片标成答过，回一句中文结果。
        if (app == "testing" && route == "answer") {
            testingAnswers += JSONObject(body.toString())
            testingAnswered += body.string("question_id")
            val card = TESTING_CARDS.firstOrNull { it.string("id") == body.string("question_id") }
            val text = if (card?.string("kind") == "approval") {
                val decision = body.optJSONObject("answers")?.optJSONArray("decision")?.optString(0).orEmpty()
                if ("拒绝" in decision) "已拒绝本次操作" else "已允许本次操作"
            } else "答案已提交"
            return JSONObject().put("request_id", body.string("request_id")).put("ok", true).put("accepted", true).put("text", text)
        }
        val rid = body.string(if (route == "stop") "operation_id" else "request_id")
        val queue = queues.getOrPut(app) { linkedMapOf() }
        if (app == "claude" && route == "send") return claudeSend(body).also { sendTimes[app + ":" + body.string("id")] = System.currentTimeMillis() }
        if (app == "codex" && route == "send") {
            val text = body.string("text").trim()
            if (text == "/compact" || text in setOf("/goal status", "/goal pause", "/goal resume", "/goal clear")) {
                val replyText = when (text) {
                    "/compact" -> "本地示例：已请求原生压缩，等待完成。"
                    "/goal status" -> "本地示例：当前没有目标"
                    "/goal pause" -> "本地示例：已暂停目标"
                    "/goal resume" -> "本地示例：已恢复目标"
                    else -> "本地示例：已清除目标"
                }
                val result = JSONObject().put("ok", true).put("accepted", true).put("delivery_state", "accepted")
                    .put("request_id", rid).put("intent", "command").put("text", replyText).put("server_ms", 20)
                receipts[rid] = JSONObject().put("request_id", rid).put("state", "accepted").put("result", result)
                return result
            }
        }
        if (body.string("plan_id").isNotBlank()) planDone = true
        val state = when {
            route == "answer" -> { codexAnswered = true; "accepted" }
            route == "stop" -> { running[app] = false; "accepted" }
            route == "queue-action" && body.string("action") == "promote" -> { queue.remove(body.string("message_id")); "accepted" }
            route == "queue-action" -> { queue.remove(body.string("message_id")); "cancelled" }
            body.string("intent") == "queue" -> { queue[rid] = Queued(rid, body.string("text"), "queued"); "queued" }
            else -> {
                if (running[app] != true) { turnCount++; turns[app] = "fixture-turn-$turnCount" }
                running[app] = true
                "accepted"
            }
        }
        if (route == "send") sendTimes[app + ":" + body.string("id")] = System.currentTimeMillis()
        val result = JSONObject().put("request_id", rid).put("accepted", true).put("delivery_state", state).put("server_ms", 20)
        receipts[rid] = JSONObject().put("request_id", rid).put("state", state).put("result", result)
        return result
    }

    /**
     * 11-27 S2: the demo computer ends the command in [FixtureSteerStory.CHAT] and leaves the turn running. Asking again,
     * or asking for a conversation that has no command, is refused the way the real computer refuses (409, a reason).
     */
    fun killCommand(body: JSONObject): JSONObject {
        if (body.string("id") != FixtureSteerStory.CHAT) throw ServiceFailure(409, detail = "这个对话里没有正在跑的命令", notSubmitted = true)
        if (steerKilled) throw ServiceFailure(409, detail = "这条命令已经结束了", notSubmitted = true)
        steerKilled = true
        return JSONObject().put("ok", true).put("killed", true).put("killed_pids", JSONArray().put(4242))
            .put("text", "本地示例：已结束那条命令").put("server_ms", 40)
    }

    /**
     * Claude takes a message by Enter in its box (chat/send); whether it read it is then looked for (chat/check).
     * "测试电脑草稿" (or "draft", for typing on an emulator) plays a box on the computer that already holds a letter typed
     * there, until it is replaced.
     */
    private fun claudeSend(body: JSONObject): JSONObject {
        if (body.string("text") in setOf("测试电脑草稿", "draft") && body.string("replace_draft").isBlank())
            throw ServiceFailure(400, "desktop_draft", "电脑上 Claude 的输入框里已经有「e」，没有发出", notSubmitted = true, draft = "e")
        // A conversation it was not showing, the computer opens first (Windows 0.27.0-dev.19).
        away -= body.string("id")
        claudeOffset += 100
        claudeChecks[claudeOffset] = 0
        val run = running["claude"] == true
        return JSONObject().put("ok", true).put("pressed", true).put("offset", claudeOffset).put("running", run).put("text", "已提交，等待 Claude 读取")
    }

    fun claudeCheck(offset: Long): JSONObject {
        val n = (claudeChecks[offset] ?: 0) + 1
        claudeChecks[offset] = n
        val queued = running["claude"] == true && n < 3
        return JSONObject().put("delivered", !queued && n >= 2).put("queued", queued)
    }

    /**
     * 电脑上打开: no window opens, but a conversation the demo computer was not showing now is. 11-17: the stuck Codex
     * one is not taken by any Codex window (codex_not_taken), and its state then says why.
     */
    fun open(id: String): JSONObject {
        if (id == AWAY_CODEX_STUCK) {
            codexOpenNotTaken = true
            throw ServiceFailure(400, "codex_not_taken", CODEX_NOT_TAKEN_REASON)
        }
        away -= id
        return JSONObject().put("ok", true).put("text", "本地示例：没有真的打开电脑上的窗口")
    }

    /**
     * A tap "on the computer". The first question takes one answer, so a pick goes on to the second; the second takes
     * several: a pick ticks or unticks it, and 提交 or 跳过 ends the questions, 上一题 goes back.
     */
    fun claudeChoose(token: String): JSONObject {
        when {
            token == "t-stop" -> running["claude"] = false
            token.startsWith("t-steer-") -> queues["claude"]?.remove(token.removePrefix("t-steer-"))
            claudeStep == 1 && token.startsWith("t-choice-") -> if (!claudePicked.remove(token)) claudePicked += token
            token == "t-nav-back" -> claudeStep = 0
            token.startsWith("t-choice-") || token.startsWith("t-nav-") -> claudeStep = (claudeStep + 1).coerceAtMost(2)
        }
        return JSONObject().put("ok", true).put("text", "本地示例：已在电脑上点选")
    }

    /** The second question with what is ticked: "✓ " before a ticked option's words, and 提交 only once one is. */
    private fun claudeSecond() = JSONObject(CLAUDE_SECOND).apply {
        rows("choices") { it }.forEach { choice ->
            val on = choice.string("token") in claudePicked
            choice.put("pressed", on).put("label", (if (on) "✓ " else "") + choice.string("name"))
        }
        rows("nav") { it }.find { it.string("name") == "Submit" }?.put("token", if (claudePicked.isEmpty()) JSONObject.NULL else "t-nav-submit")
    }

    fun claudeNext(label: String): JSONObject {
        if (nextPressed.isNotBlank()) throw ServiceFailure(409, detail = "这个框已经不在了：回复过了，或者已经是新的一轮。刷新看看")
        nextPressed = label
        return JSONObject().put("ok", true).put("text", "本地示例：已在电脑上点了「$label」")
    }

    fun claudeTask(title: String, button: String): JSONObject {
        if (title in tasksDone) throw ServiceFailure(409, detail = "电脑上这张任务卡片已经处理过了，或者不在了")
        tasksDone += title
        val done = mapOf("start" to "开始了", "here" to "点了「Do it here」", "dismiss" to "关掉了")[button] ?: "处理了"
        return JSONObject().put("ok", true).put("text", "本地示例：已在电脑上$done" + if (button == "start") "，新对话会出现在列表里" else "")
    }

    fun deepseekApproval(event: String, choice: String): JSONObject {
        if (event == "e-approval-1") {
            deepseekDecided = true
            if (choice == "allowed-once") running["deepseek"] = true
        }
        return JSONObject().put("ok", true)
    }

    private val unlinked = mutableMapOf<String,MutableSet<String>>()
    private val delegationParents = mapOf("claude-demo" to "demo", "deepseek-demo" to "claude-demo")
    private val inferDevices = mutableSetOf<String>()

    fun delegationSettings(device:String, body: JSONObject?): JSONObject {
        if(body != null) {
            if(body.getBoolean("delegation_infer")) inferDevices.add(device) else inferDevices.remove(device)
        }
        return JSONObject().put("delegation_infer",device in inferDevices)
    }

    fun unlink(device:String, body: JSONObject): JSONObject {
        val chat = firstPage().first { it.id == body.getString("id") && it.app == body.getString("app") }
        unlinked.getOrPut(device) { mutableSetOf() }.add(chat.id)
        return JSONObject().put("ok",true).put("text","已移出到顶层列表")
    }

    fun grouped(device:String, rows: List<Chat>, app: String): List<Chat> {
        val parents = delegationParents - unlinked[device].orEmpty()
        val byId = rows.associateBy { it.id }
        fun nested(node: Chat): Chat {
            val delegated = rows.filter { parents[it.id] == node.id }.map {
                nested(it).copy(kind="delegated",parent=node.id,parentApp=node.app,parentTitle=node.title)
            }
            val native = if(node.id=="demo") listOfNotNull(byId["question"]?.copy(kind="subagent",parent=node.id,readable=true)) else emptyList()
            val added = delegated + native
            return node.copy(children=node.children + added, childCount=node.childCount + added.size,
                childRunning=node.childRunning + added.count { it.status == "running" })
        }
        return rows.mapNotNull { node ->
            val parent = byId[parents[node.id]]
            when {
                node.id=="question" && "demo" in byId -> null
                parent == null -> nested(node)
                app == "all" || parent.app in listSourceIDs(app) -> null
                else -> nested(node).copy(delegatedFromTitle=parent.title)
            }
        }
    }

    fun children(device:String, id: String, offset: Int, grouped: Boolean = false): JSONObject {
        val kids = when {
            id == "deepseek-demo" -> DEEPSEEK_CHILDREN
            grouped -> {
                fun find(nodes:List<Chat>):Chat? {
                    for(node in nodes) { if(node.id==id) return node; find(node.children)?.let { return it } }
                    return null
                }
                find(grouped(device,firstPage().filter { it.app in appsOf(device) },"all"))?.children.orEmpty()
            }
            branches.any { it.parent == id } -> branches.filter { it.parent == id }
            else -> emptyList()
        }
        return JSONObject().put("items", JSONArray(kids.drop(offset).take(50).map { child(it) })).put("total", kids.size).put("offset", offset)
    }
    private fun child(c: Chat): JSONObject = JSONObject().put("app", c.app).put("id", c.id).put("title", c.title).put("updated", c.updated).put("status", c.status).put("kind", c.kind).put("parent", c.parent)
        .put("parent_title",c.parentTitle).put("parent_app",c.parentApp).put("readable",c.readable).put("child_count",c.childCount)
        .put("children",JSONArray(c.children.map { child(it) }))

    private val renamed = mutableMapOf<Pair<String, String>, String>()

    val previewChat: Chat get() = withRenamedTitle(PREVIEW_CHAT)

    private fun withRenamedTitle(row: Chat) = renamed[row.app to row.id]?.let { row.copy(title = it) } ?: row

    fun rename(app: String, id: String, title: String): JSONObject {
        if ((firstPage() + previewChat).none { it.app == app && it.id == id }) throw ServiceFailure(404)
        renamed[app to id] = title
        return JSONObject().put("ok", true).put("app", app).put("id", id).put("title", title).put("via", "fixture")
    }

    fun archive(app: String, id: String): JSONObject {
        val row = all().find { it.app == app && it.id == id } ?: throw ServiceFailure(404)
        if (row.status == "running") throw ServiceFailure(400, detail = "这个对话正在运行，先停止这一轮再归档")
        archivedKeys += "$app:$id"
        return JSONObject().put("ok", true).put("app", app).put("id", id).put("archived", true)
    }
    fun unarchive(app: String, id: String): JSONObject {
        archivedKeys -= "$app:$id"
        return JSONObject().put("ok", true).put("app", app).put("id", id).put("archived", false)
    }
    fun archived(): JSONObject {
        val rows = all().filter { "${it.app}:${it.id}" in archivedKeys && "${it.app}:${it.id}" !in deleted }.sortedBy { listOf("codex", "deepseek", "claude", "testing").indexOf(it.app) }
        return JSONObject().put("items", JSONArray(rows.map { JSONObject().put("app", it.app).put("id", it.id).put("title", it.title).put("folder", it.folder).put("archived_at", NOW / 1000 - 120).put("can_delete", it.app == "codex" || it.app == "testing") }))
            .put("problems", JSONArray()).put("apps", JSONArray(listOf("codex", "deepseek", "claude", "testing"))).put("deletable", JSONArray(listOf("codex", "testing")))
    }
    fun delete(body: JSONObject): JSONObject {
        require(body.optBoolean("confirmed")) { "删除要先在手机上确认" }
        val results = body.rows("items") { v ->
            val key = v.string("app") + ":" + v.string("id")
            if (v.string("app") in setOf("codex", "testing") && key in archivedKeys) { deleted += key; archivedKeys -= key; JSONObject().put("app", v.string("app")).put("id", v.string("id")).put("ok", true) }
            else JSONObject().put("app", v.string("app")).put("id", v.string("id")).put("ok", false).put("error", "这种对话还不能删除")
        }
        return JSONObject().put("ok", results.all { it.optBoolean("ok") }).put("results", JSONArray(results)).put("deleted", results.count { it.optBoolean("ok") })
    }

    /** 用量 (11-17): Codex read live with one reset credit, Claude's one limit from its window, plus protocol-2 agents map. */
    private var codexResetUsed = false

    fun usage(): JSONObject {
        val now = System.currentTimeMillis()
        val codex = codexUsage(now)
        val claude = JSONObject().put("available", true).put("source", "window").put("as_of", now)
            .put("text", "Usage: 35% of 5-hour limit, Resets at 12:20 PM")
            .put("windows", JSONArray().put(JSONObject().put("kind", "5h").put("label", "5-hour limit")
                .put("name", "5 小时").put("used_percent", 35).put("resets_at", JSONObject.NULL)
                .put("resets_text", "12:20")))
            .put("minimized", false)
        val testing = JSONObject().put("available", true).put("source", "testing").put("as_of", now)
            .put("windows", JSONArray().put(JSONObject().put("label", "测试额度").put("used_percent", 10).put("resets_at", now + 3_600_000L)))
        return JSONObject().put("codex", codex)
            .put("claude", claude)
            .put("agents", JSONObject().put("codex", codex).put("claude", claude).put("testing", testing))
            .put("now", now)
    }

    private fun codexUsage(now: Long = System.currentTimeMillis()): JSONObject = JSONObject()
        .put("available", true).put("source", "live").put("as_of", now).put("plan", "pro")
        .put("windows", JSONArray().put(JSONObject().put("kind", "weekly").put("minutes", 10080)
            .put("name", "每周").put("used_percent", if (codexResetUsed) 0 else 84)
            .put("resets_at", (now + 34 * 3_600_000L) / 1000)))
        .put("reached", JSONObject.NULL)
        .put("resets", JSONObject().put("available", if (codexResetUsed) 0 else 1)
            .put("items", if (codexResetUsed) JSONArray() else JSONArray().put(JSONObject()
                .put("id", "fixture-credit").put("title", "Full reset")
                .put("description", "Thanks for using Codex! You've been granted one free rate limit reset.")
                .put("granted_at", now / 1000 - 86400).put("expires_at", now / 1000 + 30 * 86400))))
        .put("ordinary_usage_allowed", true)

    fun usageReset(body: JSONObject): JSONObject {
        if (!body.optBoolean("confirmed")) throw ServiceFailure(400, "not_confirmed", "要先在手机上确认")
        codexResetUsed = true
        return JSONObject().put("ok", true).put("outcome", "reset")
            .put("text", "已用掉 1 次重置，Codex 用量恢复了").put("usage", codexUsage())
    }

    fun notifyState(): JSONObject = JSONObject().put("configured", false).put("server", "")
        .put("ntfy", JSONObject().put("on", ntfyOn).put("topic", "agent-remote").put("server", "https://test-pc.example.ts.net").put("listening", if (ntfyOn) 1 else 0).put("last_seen", ""))
        .put("automations", automationMode)
        .put("recent", JSONArray(recent.toList()))
    fun ntfy(on: Boolean): JSONObject {
        ntfyOn = on
        if (on) remember("本地示例：试推了一条")
        return JSONObject().put("ok", true).put("text", if (on) "本地示例：已打开，刚推了一条" else "本地示例：已关掉")
    }
    /** 设置 → Codex 定时任务: 跟 Codex 一样 / 只推失败的 / 不推 (the computer's first version sends a plain string). */
    fun automations(mode: String): JSONObject {
        if (mode !in setOf("codex", "failed", "off")) throw ServiceFailure(400, detail = "不认识的定时任务通知方式")
        automationMode = mode
        return JSONObject().put("ok", true).put("automations", mode).put("text", "本地示例：定时任务通知已改为$mode")
    }
    fun notifyTest(): JSONObject { remember("本地示例：试推了一条"); return JSONObject().put("ok", true).put("text", "本地示例：刚推了一条，看看手机") }
    private fun remember(text: String) { recent.addFirst(JSONObject().put("time", "12:00").put("text", text)); while (recent.size > 5) recent.removeLast() }

    /** The computer's recogniser, played: the words come a few at a time, then the whole sentence. */
    fun voice(route: String): JSONObject = when (route) {
        "voice/stream/start" -> { voiceChunks = 0; JSONObject().put("sid", "fixture-voice").put("rate", VoiceRate) }
        "voice/stream/chunk" -> { voiceChunks++; val n = (voiceChunks * 2).coerceAtMost(HEARD.length); JSONObject().put("final", HEARD.take(n)).put("partial", HEARD.drop(n).take(2)) }
        "voice/stream/end" -> JSONObject().put("text", HEARD).put("fixes", JSONArray())
        "voice/stream/cancel" -> JSONObject().put("ok", true)
        "voice", "voice/stream/cloud" -> JSONObject().put("text", HEARD).put("raw", HEARD).put("tidied", false).put("fixes", JSONArray())
        else -> JSONObject()
    }

    fun isCreated(chat: String) = created.any { it.first.id == chat }
    fun meta(app: String, chat: String): String = JSONObject().put("title", firstPage().find { it.id == chat }?.title ?: if (chat == MADE_THREAD) "整理发布清单" else "固定对话").put("folder", if (app == "deepseek") "固定测试项目" else "测试项目").put("runtime", JSONObject(
        when (app) {
            "deepseek" -> """{"model":"deepseek-v4","effort":"high","model_time":${NOW / 1000 - 300},"used_tokens":212000,"context_window":256000,"percent":83,"context_state":"available","usage_time":${NOW / 1000 - 120},"source":"session"}"""
            "claude" -> """{"model":"opus","effort":"high","model_time":${NOW / 1000 - 900},"used_tokens":61000,"context_window":200000,"percent":31,"context_state":"available","usage_time":${NOW / 1000 - 600},"source":"desktop"}"""
            else -> """{"model":"fixture-model","effort":"medium","model_time":${NOW / 1000 - 60},"used_tokens":118000,"context_window":258000,"percent":46,"context_state":"available","usage_time":${NOW / 1000 - 30},"source":"session"}"""
        },
    )).apply {
        branches.find { it.id == chat }?.let { put("kind", it.kind); put("parent", it.parent); put("title", it.title)
            put("parent_title", firstPage().find { row -> row.id == it.parent }?.title ?: it.parent) }
        val nested = branches.filter { it.parent == chat && it.app == app }
        put("branches", JSONArray(nested.map(::child))).put("branch_count", nested.size)
    }.toString()

    fun messages(app: String, chat: String): List<Message> = when {
        chat in forkPrompts -> listOfNotNull(forkPrompts[chat]?.takeIf(String::isNotBlank)?.let { Message("$chat-1", "user", it) })
        chat == FixtureSendStory.CHAT -> FixtureSendStory.messages()
        chat == FixtureSteerStory.CHAT -> FixtureSteerStory.messages()
        created.any { it.first.id == chat } -> created.first { it.first.id == chat }.second.let { text ->
            listOf(Message("$chat-1", "user", text.ifBlank { "请查看这些图片或引用。" }), Message("$chat-2", "assistant", "本地示例：收到，这是固定的回复。"))
        }
        chat == MADE_THREAD -> listOf(Message("made-1", "user", "把发布清单单独放到这个对话里整理。"), Message("made-2", "assistant", "好的，这个对话只整理发布清单。"))
        chat == "file-preview" -> FILE_PREVIEW_MESSAGES
        chat == AWAY_CODEX -> listOf(Message("w1", "user", "把上周的会议记录整理成要点。"), Message("w2", "assistant", AWAY_ANSWER))
        chat == AWAY_CLAUDE -> listOf(Message("w3", "user", "检查一下发布脚本。"), Message("w4", "assistant", "检查完了，脚本没有问题。"))
        app == "claude" && chat == "claude-next" -> listOfNotNull(
            Message("n1", "user", "把发布说明的测试补齐。", details = """{"origin":"other_chat"}"""),
            Message("n2", "assistant", "先列一下要做的几步。", phase = "commentary"),
            Message("n3", "plan", "计划 2/4", details = JSONObject().put("items", JSONArray(listOf("读现有测试" to "completed", "补发布说明的测试" to "completed", "跑一遍全部测试" to "in_progress", "更新说明文档" to "pending").map { (t, s) -> JSONObject().put("text", t).put("status", s) })).toString()),
            Message("n4", "tool", "运行 测试", details = """{"tool":"shell","title":"运行 npm test"}""", status = "completed"),
            Message("n5", "assistant", "测试补好了，全部通过。说明文档还没改。"),
            Message("n6", "next", "这一轮做完了", details = JSONObject().put("tool_id", "wrap-1").put("recap", "补了 3 个测试，全部通过；说明文档还没改。").put("ask", "接下来做什么？")
                .put("actions", JSONArray().put(JSONObject().put("label", "接着改说明文档").put("message", "接着改说明文档")).put(JSONObject().put("label", "先停在这里").put("message", "先停在这里"))).apply { if (nextPressed.isBlank()) put("open", true) }.toString()),
            if (nextPressed.isNotBlank()) Message("n7", "user", nextPressed) else null,
            Message("n8", "task", TASK_TITLE, details = JSONObject().put("tool_id", "task-1").put("title", TASK_TITLE).put("brief", "把这次改动整理成发布清单：列出新增的测试、受影响的页面、需要人工确认的地方，并附上每一项的验证方法。改完发给我看。").put("offer", false).toString()),
        )
        app == "claude" -> listOf(
            // Sent with a picture from the phone: the computer's record of that send is in the state (`images`).
            Message("c1", "user", "[图片] 帮我把这次的发布说明整理一下。", details = """{"time":"2026-10-24T11:50:00.000Z"}"""),
            Message("c2", "assistant", "我先看一下现有的文档和最近的提交。", phase = "commentary"),
            Message("c3", "tool", "读取 docs/release.md", details = """{"tool":"read","title":"读取 docs/release.md"}""", status = "completed"),
            Message("c4", "assistant", "有两种写法，请在下面选一种。", kind = "question"),
        )
        app == "deepseek" -> listOf(
            Message("d1", "user", "清理一下构建缓存。"),
            Message("d2", "assistant", "需要运行一个命令删除构建目录，等你批准。", phase = "commentary"),
            Message("subagent:sa-1", "subagent", "子智能体：检查日志", details = """{"child":"sa-1","label":"检查日志","status":"running"}"""),
        )
        app == "testing" && chat == "test-waiting" -> listOf(
            Message("t3", "user", "选一个方案"),
            Message("t4", "assistant", "请选择 A 或 B", kind = "question"),
        )
        app == "testing" -> listOf(
            Message("t1", "user", "跑一下测试"),
            Message("t2", "assistant", "正在跑"),
        )
        chat == "plan-demo" -> listOf(
            // Sent from the phone with three pictures: Codex keeps the send's request id on the message.
            Message("p1", "user", "先给我一个计划，确认后再改。", request = "fixture-send-plan"),
            Message("p2", "assistant", "我先读一下相关代码。", phase = "commentary"),
            Message("plan-item-1", "assistant", PLAN),
        )
        else -> listOfNotNull(
            Message("m1", "user", "请展示原生 Markdown 阅读。"),
            Message("m1b", "assistant", "先读取示例文件，再整理成阅读示例。", phase = "commentary"),
            Message("m1c", "tool", "修改 测试.txt", details = """{"tool":"edit","title":"修改 测试.txt","changes":[{"path":"测试.txt","ref":"fixture-diff"}]}""", status = "completed"),
            Message("m2", "assistant", EXAMPLE),
            if (chat == "demo") Message("m2b", "assistant", MADE_ANSWER) else null,
            Message("m3", "assistant", "请选择后续方案。", kind = "question"),
        )
    }

    fun tree(more: String?, device: String = "a".repeat(32)): JSONObject {
        val extra = runCatching { JSONArray(more ?: "[]") }.getOrDefault(JSONArray())
        val codexItems = JSONArray()
        firstPage().filter { it.app == "codex" }.forEach { codexItems.put(item(it)) }
        val shownMore = (0 until extra.length()).any { extra.optJSONArray(it)?.optString(1) == "p-test" }
        if (shownMore) codexItems.put(item(Chat("older", "更早的对话", "测试项目", "", "idle", "codex", NOW - 86_400_000L * 3)))
        fun project(key: String, name: String, items: JSONArray, count: Int, projectless: Boolean = false) =
            JSONObject().put("key", key).put("name", name).put("count", count).put("folder", if (projectless) "" else "D:/fixture").put("projectless", projectless).put("updated", NOW).put("items", items)
        fun only(app: String) = JSONArray().apply { firstPage().filter { it.app == app && !it.group }.forEach { put(item(it)) } }
        return JSONObject().put("now", NOW).put(
            "apps",
            JSONArray()
                .put(JSONObject().put("app", "codex").put("name", "Codex").put("count", codexItems.length()).put("projects", JSONArray().put(project("p-test", "测试项目", codexItems, codexItems.length())).put(project("p-none", "其他对话", JSONArray(), 0, true))))
                .put(JSONObject().put("app", "claude").put("name", "Claude").put("count", only("claude").length()).put("projects", JSONArray().put(project("p-claude", "测试项目", only("claude"), only("claude").length()))))
                .put(JSONObject().put("app", "deepseek").put("name", "DeepSeek").put("count", only("deepseek").length()).put("projects", JSONArray().put(project("p-deepseek", "固定测试项目", only("deepseek"), only("deepseek").length()))))
                .put(JSONObject().put("app", "testing").put("name", "测试助手").put("count", only("testing").length()).put("projects", JSONArray().put(project("p-testing", "测试项目", only("testing"), only("testing").length())))),
        ).also { tree ->
            // Only the apps this computer has, even with none of their conversations (remote.py filters the same way).
            val all = tree.getJSONArray("apps"); val has = appsOf(device)
            tree.put("apps", JSONArray((0 until all.length()).map { all.getJSONObject(it) }.filter { it.string("app") in has }))
        }
    }

    private fun item(chat: Chat) = JSONObject().put("app", chat.app).put("id", chat.id).put("title", chat.title).put("folder", chat.folder).put("updated", chat.updated).put("status", chat.status)
        .put("branch_count", chat.branchCount).put("branches", JSONArray(chat.branches.map(::child)))

    companion object {
        /** Fixed clock so the demo reads the same every time (2026-10-24 12:00 UTC). */
        const val NOW = 1_792_843_200_000L
        /** Fake testing helper (plan §6.5 / §7.2, matches agents/testing.py); demo & tests only. */
        val TESTING_AGENT = AgentInfo(
            id = "testing",
            name = AgentName("测试助手", "Test Helper"),
            order = 99,
            color = "#7C3AED",
            colorDark = "#A78BFA",
            badgeColor = "#7C3AED",
            icon = AgentIcon("builtin", "generic"),
            legacy = false,
            minProtocol = 2,
            caps = AgentCapabilities(
                list = true, read = true, search = true, open = true,
                stop = true, queue = true, steer = true, approve = true, answer = true,
                new = true, newProjectless = true, newPermissionOptions = true, newAttachments = true,
                archive = true, restore = true, delete = true, usage = true,
                waiting = true, attachments = true, slashCommands = true,
                settings = listOf("model", "effort", "permission"),
                sendModes = listOf("send", "steer", "queue"),
                statuses = listOf("running", "waiting", "idle", "unknown"),
            ),
            params = AgentParams(stateTimeoutS = 2, sendTimeoutS = 5, refreshMs = 1_000),
            ui = AgentUi(cardLayout = "generic.v1", waitingText = "等待你处理"),
        )
        /** 假助手的两张通用卡片（和 agents/testing.py 一样，第二批 A3）。 */
        val TESTING_CARDS = listOf(
            JSONObject("""{"id":"approval-7","status":"pending","kind":"approval","turn_id":"turn-3","title":"测试助手想运行命令","detail":"npm test\n在 C:\\测试\\项目","questions":[{"id":"decision","header":"","question":"允许运行这条命令吗？","options":[{"label":"允许一次","description":""},{"label":"拒绝","description":""}],"isOther":false,"isSecret":false,"isMultiple":false}],"answer_revision":"","expires_at":0}"""),
            JSONObject("""{"id":"question-8","status":"pending","kind":"question","turn_id":"turn-3","questions":[{"id":"plan","header":"选方案","question":"用哪个方案？","options":[{"label":"方案 A","description":"先改接口"},{"label":"方案 B","description":"先改界面"}],"isOther":true,"isSecret":false,"isMultiple":false},{"id":"files","header":"改哪些文件","question":"这次要改哪些文件？","options":[{"label":"a.py","description":""},{"label":"b.py","description":""}],"isOther":false,"isSecret":false,"isMultiple":true}],"answer_revision":"rev-1","expires_at":0}"""),
        )
        const val UNGROUPED = "ungrouped"
        const val AWAY_CODEX = "codex-away"
        const val AWAY_CODEX_STUCK = "codex-away-stuck"
        const val AWAY_CLAUDE = "claude-away"
        /** The words on the desktop's mode button for the recorded modes (claude_control MODE_BUTTONS). */
        private val DESKTOP_MODES = mapOf("auto" to "Auto", "default" to "Manual", "acceptEdits" to "Accept edits", "plan" to "Plan")
        /** The away Claude conversation's models (id, name) and effort levels (name, as recorded), as the desktop lists them. */
        private val AWAY_MODELS = listOf("claude-opus-5-5" to "Opus 5.5", "claude-sonnet-5" to "Sonnet 5")
        private val AWAY_EFFORTS = listOf("Low" to "low", "Medium Recommended" to "medium", "High" to "high", "Extra" to "xhigh", "Max 3.5× or more usage" to "max", "Ultracode" to "ultra")
        private const val AWAY_MODES = """[{"name":"auto","label":"Auto"},{"name":"default","label":"Manual"},{"name":"plan","label":"Plan"}]"""
        /**
         * An answer as Codex writes them (10-27): links to files on the computer, one of them not among the conversation's
         * files, a file citation, and its memory notes, which the phone does not show.
         */
        val AWAY_ANSWER = """
整理好了，要点在 [说明.md](D:\fixture\说明.md)；原始录音 [会议录音.m4a](D:\fixture\会议录音.m4a) 不在对话文件里。

:codex-file-citation{path="D:\fixture\images\logo.png" purpose="output"}

<oai-mem-citation>
<citation_entries>
MEMORY.md:12-14|note=[meeting notes are kept as bullet points]
</citation_entries>
<rollout_ids>
01a0bef3-b1d0-79d3-b7e4-4251056b2729
</rollout_ids>
</oai-mem-citation>
""".trimIndent()
        /** A conversation Codex made from a reply (10-27): the reply names it on a line of its own. */
        const val MADE_THREAD = "fixture-made-1"
        /**
         * A reply as Codex writes it after making conversations: one made, which opens from its button, and one still
         * being made; a line inside code stays as written.
         */
        val MADE_ANSWER = """
发布清单另开了一个对话来整理；升级步骤的对话还在准备。

::created-thread{threadId="$MADE_THREAD"}
::created-thread{clientThreadId="fixture-making-2"}

```text
::created-thread{threadId="shown-as-code"}
```
""".trimIndent()
        /** codex_control's answer for a conversation no Codex window has open. */
        private const val CODEX_AWAY = """{"available":false,"reason":"电脑端尚未打开这个对话，请从右上角菜单选择「电脑上打开」后重试","settings":null}"""
        /** 11-17: Codex was asked to open it and did not take it; the phone shows this reason and stays unable to send. */
        const val CODEX_NOT_TAKEN_REASON = "Codex 没接手这个对话。请看电脑上这个对话有没有提示，或重启 Codex 再试"
        private const val CODEX_NOT_TAKEN = """{"available":false,"reason":"$CODEX_NOT_TAKEN_REASON","settings":null}"""
        private const val TASK_TITLE = "整理发布清单"
        const val HEARD = "好的帮我把发布说明里的升级步骤补上"
        const val TIDIED = "好的，帮我把发布说明里的升级步骤补上。"

        private val DEEPSEEK_CHILDREN = listOf(
            Chat("sa-1", "检查日志", "", "", "running", "deepseek", NOW - 1_700_000, kind = "subagent", parent = "deepseek-demo", parentTitle = "DeepSeek 批准示例"),
            Chat("ds-run-1", "每日构建（脚本）", "", "", "idle", "deepseek", NOW - 3_600_000, kind = "script", parent = "deepseek-demo", parentTitle = "DeepSeek 批准示例"),
            Chat("ds-run-2", "清理缓存（脚本）", "", "", "idle", "deepseek", NOW - 7_200_000, kind = "script", parent = "deepseek-demo", parentTitle = "DeepSeek 批准示例"),
        )

        val PLAN = """
## 计划：补齐发布说明
1. 读 `docs/release.md` 和最近 10 次提交，列出缺的条目。
2. 按版本分节补写，每条改动一行。
3. 加一节「升级步骤」，写明需要人工确认的地方。
4. 跑一遍文档检查，确认链接都能打开。

改动只在 `docs/` 下，不碰代码。
""".trimIndent()

        /**
         * 文件预览示例 (file-preview design §6.1): names, paths and contents all made up. It has a picture drawn where the
         * answer put it (PNG and SVG), a strip with linked PDF and R source, presented pictures and a spreadsheet, an
         * inline-code path and one in the words, two reasons, a `#` link, a localhost address, and an older computer's
         * answer with no `files` at all.
         */
        private val PREVIEW_FILLER = (1..6).map { n ->
            FileRef(id = "fp-data-$n", name = "数据$n.csv", path = "D:\\fixture\\file-preview\\数据$n.csv", kind = "text", view = "table", size = 900L + n, state = "current", version = "v1", via = listOf("presented"))
        }
        val PREVIEW_FILES: List<FileRef> = listOf(
            FileRef(id = "fp-chart", name = "图表.png", path = "D:\\fixture\\file-preview\\chart.png", kind = "image", view = "image", size = 462, state = "current", version = "v1", width = 1200, height = 800, thumb = true, via = listOf("image")),
            FileRef(id = "fp-logo", name = "标志.svg", path = "D:\\fixture\\file-preview\\logo.svg", kind = "download", view = "svg", size = 300, state = "current", version = "v1", width = 240, height = 120, thumb = true, via = listOf("image")),
            FileRef(id = "fp-contract", name = "合同.pdf", path = "D:\\fixture\\file-preview\\contract.pdf", kind = "pdf", view = "pdf", size = 36_864, state = "current", version = "v1", via = listOf("link")),
            // 11-26: a Word file whose body is ~17 MB (400 tables), so the phone shows its failure page; the same answer
            // also has a PDF of the same name, which that page can open.
            FileRef(id = "fp-bigdoc", name = "大文档.docx", path = "D:\\fixture\\file-preview\\big.docx", kind = "download", view = "download", size = 415_598L, state = "current", version = "v1", via = listOf("link")),
            FileRef(id = "fp-bigdoc-pdf", name = "大文档.pdf", path = "D:\\fixture\\file-preview\\big.pdf", kind = "pdf", view = "pdf", size = 1_022L, state = "current", version = "v1", via = listOf("link")),
            FileRef(id = "fp-analysis", name = "分析.R", path = "D:\\fixture\\file-preview\\analysis.R", kind = "text", view = "code", lang = "r", size = 1_200, state = "current", version = "v1", via = listOf("link")),
            FileRef(id = "fp-budget", name = "预算表.xlsx", path = "D:\\fixture\\file-preview\\budget.xlsx", kind = "download", view = "table", preview = "pdf", size = 2_293, state = "current", version = "v1", via = listOf("link")),
            FileRef(id = "fp-shot-1", name = "截图一.png", path = "D:\\fixture\\file-preview\\shot-1.png", kind = "image", view = "image", size = 462, state = "current", version = "v1", width = 1080, height = 720, thumb = true, via = listOf("presented")),
            FileRef(id = "fp-shot-2", name = "截图二.png", path = "D:\\fixture\\file-preview\\shot-2.png", kind = "image", view = "image", size = 462, state = "updated", version = "v2", width = 1080, height = 720, thumb = true, via = listOf("presented")),
            FileRef(id = "fp-run", name = "run.R", path = "D:\\fixture\\file-preview\\run.R", kind = "text", view = "code", lang = "r", size = 620, state = "current", version = "v1", texts = listOf("D:\\fixture\\file-preview\\run.R"), via = listOf("code")),
            FileRef(id = "fp-run", name = "run.R", path = "D:\\fixture\\file-preview\\run.R", kind = "text", view = "code", lang = "r", size = 620, state = "current", version = "v1", line = 2, texts = listOf("D:\\fixture\\file-preview\\run.R"), via = listOf("code")),
            FileRef(id = "fp-report", name = "报告.txt", path = "D:\\fixture\\file-preview\\report.txt", kind = "text", view = "text", size = 480, state = "current", version = "v1", texts = listOf("D:/fixture/file-preview/report.txt"), via = listOf("path")),
            // C's own pieces: a code page with a line, a log over 200 KB, a GBK CSV the computer decodes, media, a zip,
            // and a Markdown file with a picture beside it.
            FileRef(id = "fp-log", name = "构建日志.log", path = "D:\\fixture\\file-preview\\build.log", kind = "text", view = "text", size = 250_000, state = "current", version = "v1"),
            FileRef(id = "fp-gbk", name = "名单.csv", path = "D:\\fixture\\file-preview\\names.csv", kind = "text", view = "table", size = 800, state = "current", version = "v1"),
            FileRef(id = "fp-note", name = "说明文档.md", path = "D:\\fixture\\file-preview\\note.md", kind = "text", view = "markdown", size = 900, state = "current", version = "v1"),
            FileRef(id = "fp-audio", name = "提示音.mp3", path = "D:\\fixture\\file-preview\\beep.mp3", kind = "download", view = "audio", size = 2_000, state = "current", version = "v1"),
            FileRef(id = "fp-video", name = "示例短片.mp4", path = "D:\\fixture\\file-preview\\clip.mp4", kind = "download", view = "video", size = 6_000, state = "current", version = "v1"),
            FileRef(id = "fp-zip", name = "归档.zip", path = "D:\\fixture\\file-preview\\archive.zip", kind = "download", view = "archive", size = 1_000, state = "current", version = "v1"),
            // B's own pieces: an original over 30 MB (the viewer takes the 2048 thumb), a GIF that moves, and a PDF.
            FileRef(id = "fp-huge", name = "大图.png", path = "D:\\fixture\\file-preview\\huge.png", kind = "image", view = "image", size = 48L * 1024 * 1024, state = "current", version = "v1", width = 6000, height = 4000, thumb = true, via = listOf("image")),
            FileRef(id = "fp-gif", name = "动图.gif", path = "D:\\fixture\\file-preview\\moving.gif", kind = "image", view = "image", size = 308, state = "current", version = "v1", width = 48, height = 32, thumb = true, via = listOf("presented")),
            FileRef(id = "fp-manual", name = "使用说明.pdf", path = "D:\\fixture\\file-preview\\manual.pdf", kind = "pdf", view = "pdf", size = 1_022, state = "current", version = "v1", via = listOf("link")),
        ) + PREVIEW_FILLER

        /** The answer, written the way a newer computer marks it up: pictures in place and links that match `files`. */
        val FILE_PREVIEW_ANSWER = """
文件都在这儿。

![月度图表](D:/fixture/file-preview/chart.png)

![大图](<D:/fixture/file-preview/huge.png>)

![标志](D:/fixture/file-preview/logo.svg)

[合同.pdf](D:/fixture/file-preview/contract.pdf) 和 [分析.R](D:/fixture/file-preview/analysis.R) 也放好了。

生成的脚本是 `D:\fixture\file-preview\run.R`，说明写在 D:/fixture/file-preview/report.txt。

[#本轮记录](#本轮记录) 只是页内文字，[开发服务器](http://localhost:3000) 在电脑上。

没找到的是 [旧图](out/old.png)，网络上的 [共享报表](//nas/share/report.pdf) 看不了。

代码页：[run.R](D:/fixture/file-preview/run.R)。其余：[构建日志](D:/fixture/file-preview/build.log)、[名单](D:/fixture/file-preview/names.csv)、[说明文档](D:/fixture/file-preview/note.md)、[提示音](D:/fixture/file-preview/beep.mp3)、[示例短片](D:/fixture/file-preview/clip.mp4)、[归档](D:/fixture/file-preview/archive.zip)。
""".trimIndent()

        /** A story's own words: an R script, and the note the answer says it wrote. */
        val R_SOURCE = "# 固定示例：按天汇总\ncounts <- table(demo[[\"day\"]])\nprint(counts)\n"
        val REPORT_TEXT = "文件预览示例\n\n这是一段固定的说明文字，用来检查文字页。\n所有名字和路径都是编造的。\n"

        /** The file-preview story's conversation: an older row (page 2), also found by searching its title. */
        val PREVIEW_CHAT = Chat("file-preview", "文件预览示例", "测试项目", "回答里的图片、文件条和原因", "idle", "codex", NOW - 86_400_000L * 3)

        /** The conversation's messages: an answer with files and reasons, and an older computer's answer without them. */
        val FILE_PREVIEW_MESSAGES = listOf(
            Message("fp-1", "user", "看一下这几个文件。"),
            Message("fp-2", "assistant", FILE_PREVIEW_ANSWER, files = PREVIEW_FILES,
                fileNotes = listOf(FileNote("out/old.png", "not_found"), FileNote("//nas/share/report.pdf", "not_local"))),
            Message("fp-3", "assistant", "这是老电脑的回复，没有 files：\n\n[说明.md](D:/fixture/old/说明.md)"),
        )

        /** A text file of the story, for the file page's text view; null for every other file. */
        fun previewText(id: String): String? = when (id) {
            "fp-run" -> "# 固定示例：按天汇总\ncounts <- table(demo[[\"day\"]])\nprint(counts)\n"
            "fp-analysis" -> R_SOURCE
            "fp-report" -> REPORT_TEXT
            "fp-log" -> buildString { repeat(6000) { append("2026-11-25 10:00:00 INFO 第 $it 行：固定的构建日志，用来检查超过 200KB 时只给行号。\n") } }
            "fp-gbk" -> "姓名,城市,备注\n张三,北京,固定数据\n李四,上海,固定数据\n王五,广州,固定数据\n"
            "fp-note" -> "# 说明文档\n\n这是 **Markdown** 示例。\n\n![流程图](diagram.png)\n\n同目录的图片由电脑给。\n"
            else -> null
        }

        /** A zip's listing as §5.7 gives it (made-up names). */
        fun previewZip(): JSONObject = JSONObject()
            .put("entries", JSONArray(listOf(
                JSONObject().put("name", "docs/").put("size", 0).put("packed", 0).put("modified", NOW).put("dir", true),
                JSONObject().put("name", "docs/说明.md").put("size", 812).put("packed", 402).put("modified", NOW).put("dir", false),
                JSONObject().put("name", "data.csv").put("size", 1536).put("packed", 620).put("modified", NOW).put("dir", false),
            )))
            .put("total", 3).put("truncated", false)

        val FILES = listOf(
            JSONObject().put("id", "fixture-html").put("name", "安全预览.html").put("path", "D:\\fixture\\安全预览.html").put("kind", "text").put("state", "current").put("size", 900),
            JSONObject().put("id", "fixture-png").put("name", "logo.png").put("path", "D:\\fixture\\images\\logo.png").put("kind", "image").put("state", "current").put("size", 462),
            JSONObject().put("id", "fixture-md").put("name", "说明.md").put("path", "D:\\fixture\\说明.md").put("kind", "text").put("state", "current").put("size", 200),
            // Office files the computer offers as PDF (10-27): Word and Excel are drawn on the phone (10-28), the
            // PowerPoint one is the computer's PDF.
            JSONObject().put("id", "fixture-docx").put("name", "发布说明.docx").put("path", "D:\\fixture\\发布说明.docx").put("kind", "download").put("state", "current").put("size", 1757).put("v", "v1").put("preview", "pdf"),
            JSONObject().put("id", "fixture-xlsx").put("name", "预算表.xlsx").put("path", "D:\\fixture\\预算表.xlsx").put("kind", "download").put("state", "current").put("size", 2293).put("v", "v1").put("preview", "pdf"),
            JSONObject().put("id", "fixture-pptx").put("name", "季度汇报.pptx").put("path", "D:\\fixture\\季度汇报.pptx").put("kind", "download").put("state", "current").put("size", 36_864).put("v", "v1").put("preview", "pdf"),
            // 11-26: the file preview answer's big Word file and its same-named PDF, as the computer lists them.
            JSONObject().put("id", "fp-bigdoc").put("name", "大文档.docx").put("path", "D:\\fixture\\file-preview\\big.docx").put("kind", "download").put("state", "current").put("size", 415_598L).put("v", "v1"),
            JSONObject().put("id", "fp-bigdoc-pdf").put("name", "大文档.pdf").put("path", "D:\\fixture\\file-preview\\big.pdf").put("kind", "pdf").put("state", "current").put("size", 1_022L).put("v", "v1"),
        )
        /** What the demo computer's Office makes of 季度汇报.pptx: a valid one-page PDF (1,022 bytes). */
        const val PDF = "JVBERi0xLjQKJeLjz9MKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1BhZ2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCA2MDAgNDIwXSAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA1IDAgUiA+PiA+PiAvQ29udGVudHMgNCAwIFIgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL0xlbmd0aCA0NzEgPj4Kc3RyZWFtCjAuOTMgMC45NSAxIHJnIDI0IDI0IDU1MiAzNzIgcmUgZgowLjE1IDAuMzkgMC45MiByZyAyNCAzNDAgNTUyIDU2IHJlIGYKQlQgL0YxIDIyIFRmIDEgMSAxIHJnIDQ0IDM2MCBUZCAoUXVhcnRlcmx5IHJlcG9ydCAtIGRlbW8pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMzAwIFRkIChDb252ZXJ0ZWQgZnJvbSBQb3dlclBvaW50IG9uIHRoZSBjb21wdXRlci4pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMjcwIFRkICgxLiBXb3JkIGFuZCBFeGNlbCBmaWxlcyBzaG93IG9uIHRoZSBwaG9uZS4pIFRqIEVUCkJUIC9GMSAxNSBUZiAwLjEgMC4xIDAuMTIgcmcgNDQgMjQ1IFRkICgyLiBQb3dlclBvaW50IHNob3dzIGFzIHRoZSBjb21wdXRlcidzIFBERi4pIFRqIEVUCkJUIC9GMSAxMSBUZiAwLjQ1IDAuNDcgMC41MiByZyA0NCA2MCBUZCAoVGVsZXBseSBsb2NhbCBkZW1vKSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjUgMCBvYmoKPDwgL1R5cGUgL0ZvbnQgL1N1YnR5cGUgL1R5cGUxIC9CYXNlRm9udCAvSGVsdmV0aWNhID4+CmVuZG9iagp4cmVmCjAgNgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDA2NCAwMDAwMCBuIAowMDAwMDAwMTIxIDAwMDAwIG4gCjAwMDAwMDAyNDcgMDAwMDAgbiAKMDAwMDAwMDc2OSAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDYgL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjgzOQolJUVPRgo="
        /** 发布说明.docx: a real Word file (1,757 bytes) with a heading, a list and a table, drawn on the phone. */
        const val DOCX = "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"
        /** 预算表.xlsx: a real Excel file (2,293 bytes), two sheets, sums as formulas with their values. */
        const val XLSX = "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"

        val HTML_FILE = """
<script>fetch('https://example.invalid/secret').catch(() => {})</script>
<h1>固定 HTML 页面</h1>
<p>这一页在手机上按网页显示：脚本照常运行，网上的资源照常加载。</p>
<p id="script-state">脚本没有运行</p>
<script>document.getElementById('script-state').textContent = '脚本已运行'</script>
<p><img src="images/logo.png" alt="同目录下的图片"></p>
<table border="1" cellpadding="6"><tr><th>项目</th><th>结果</th></tr><tr><td>脚本</td><td>运行</td></tr><tr><td>同目录的图片</td><td>从电脑上取</td></tr></table>
<p><a href="https://developer.android.com/">点链接用浏览器打开</a></p>
""".trimIndent()

        val MARKDOWN_FILE = "# 说明\n\n这是一个 **Markdown** 文件，默认用阅读视图显示。\n\n- 第一条\n- 第二条\n\n> 也可以切到「查看源码」看原文。"

        const val PNG = "iVBORw0KGgoAAAANSUhEUgAAAGAAAAAoCAIAAACO8WhuAAABlUlEQVR42u3QhzICAAAGYM9CyB4hMyF7JDOrsreydyIzhczISNll772P4zjHcRzHOY7jOOcNPIe7/3uETys+6Tcu+Sc25ZuT+sVJ+2Snf7Ay3lmZbzFZr9Hcl2jec1T2U2TOY2TuQ0TePTP/jllwG154E1Z0HVZ8FVpyGVJ6EVx2Hlx+FsQ/ZVScMATHgZVH9KpDuvAgoHrPv2bXv3bbr27Tt37Dt2HNR7Tq3bjsLV7ykix4Ns17NM96tMy4S6dorRpam9qtfdy1Y8y1c8Sla5gqU1G7lc49Coq8n9Lb59Qnd+zvcRyQOSi67Ac77JTtdqpW2yEpebiZPCKxGRVbj4msxxusJupI6lqSptpyUmgxVWkxLTCf4ZvNlpnNlZrOF5ssFBkvFhgv5Rst5xqu5Biu8gzWuMT1TOJGuv5mmt5Wit52su5OImE3gbAXp7Mfq33A1j5kaSEIQQhCEIIQhCAEIQhBCEIQghCEIAQhCEEIQhCCEIQgBCEIQQhCEIIQhCAEIQhBCEIQghCEIAQhCEEI+m9BfzQ+a2t+SvdoAAAAAElFTkSuQmCC"

        /** A two-frame GIF (48 × 32, red then blue), made for the demo, so 动图 moves from Android 9 on. */
        const val GIF = "R0lGODlhMAAgAIEAAMg8PAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAKAAAACwAAAAAMAAgAAAIQQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkyhTqlzJsqXLlzBjypxJs6bNmQEBACH5BAEoAAEALAAAAAAwACAAgTx4yAAAAAAAAAAAAAhBAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWLGDNq3Mixo8ePIEOKHEmypMmTKFOqXMmypcuXMGPKnEmzps2ZAQEAOw=="

        val EXAMPLE = """
# 原生阅读示例
这是一段**固定测试数据**，用于检查阅读与返回。没有连接真实服务。

## 检查项目
- 中文段落与字号
- 局部横向滚动
  - 子列表保持层级
1. 打开对话
2. 返回列表

> 引用内容不会改变复制的原文。

```kotlin
val deviceId = "explicit-device-scope"
val message = "A deliberately long line to verify horizontal scrolling without moving the whole conversation page."
```

| 项目 | 结果 | 说明 |
| --- | --- | --- |
| 身份 | 独立 | 账号 / 电脑 / Codex / 会话 |
| 阅读 | 只读 | 没有发送与批准入口 |

[Android 开发文档](https://developer.android.com/)
""".trimIndent()

        private const val CODEX_STATE = """{"available":true,"settings":{"model":"fixture-model","effort":"medium","mode":"default","service_tier":null},"catalog":{"models":[{"id":"fixture-model","name":"测试模型","efforts":["low","medium"],"default_effort":"medium"}]},"questions":[{"id":"fixture-question","answer_revision":"v1","status":"pending","kind":"native","turn_id":"fixture-question-turn","questions":[{"id":"q1","header":"方案","question":"选择固定测试方案","options":[{"label":"方案A","description":"固定选项"},{"label":"方案B","description":"另一选项"}]}]}]}"""

        /** The computer's record of a send with pictures (state `images`, codex_control.message_images), a picture a name. */
        private fun pictures(request: String, text: String, created: Long, vararg names: String) = JSONObject().put("request_id", request).put("text", text).put("created", created).put("status", "accepted")
            .put("images", JSONArray(names.mapIndexed { i, name -> val id = "fixture-picture-$request-$i"; JSONObject().put("id", id).put("name", name).put("original_size", 462).put("width", 96).put("height", 40).put("url", "/api/codex/image?id=$id").put("thumbnail", "/api/codex/image?thumb=1&id=$id") }))

        /** The Codex plan's first message went with three pictures; Codex keeps the send's request id on it. */
        private val PLAN_PICTURES = JSONArray().put(pictures("fixture-send-plan", "先给我一个计划，确认后再改。", NOW / 1000 - 10_900, "界面草图.png", "现有页面.png", "参考.png")).toString()

        private val CLAUDE_STATE = JSONObject("""{"available":true,"settings":{"model":"opus","effort":"high","mode":"default"},"model_label":"Opus 4.7","effort_label":"高","mode_label":"Manual","mode_options":[{"name":"default","label":"Manual"},{"name":"acceptEdits","label":"Accept edits"},{"name":"plan","label":"Plan"}],"action_revision":"r1","prompt":{"title":"发布说明用哪种格式？","progress":"1 / 2","choices":[{"name":"简洁要点","label":"简洁要点","description":"每条改动一行","token":"t-choice-1","pressed":true},{"name":"完整段落","label":"完整段落","description":"按版本分节，适合对外发布","token":"t-choice-2","pressed":false}],"nav":[{"name":"Skip","label":"跳过","token":"t-nav-skip"}],"other":{"name":"Other"}}}""")
            // The first message went with a picture, 5 s before Claude wrote it down (11:50); Claude keeps no request id.
            .put("images", JSONArray().put(pictures("fixture-send-claude", "帮我把这次的发布说明整理一下。", NOW / 1000 - 605, "发布说明截图.png"))).toString()

        /**
         * Claude's second question as Windows dev.24 lays it out (claude_hooks.py prompt): it takes several, so a ticked
         * option says "✓ " before its words and 提交 has no token until one is ticked ([claudeSecond] fills those in).
         */
        private const val CLAUDE_SECOND = """{"title":"发布说明里还要附上什么？","progress":"2 / 2","choices":[{"name":"升级步骤","label":"升级步骤","description":"在末尾列出升级步骤","token":"t-choice-3","pressed":false},{"name":"已知问题","label":"已知问题","description":"列出还没修好的问题","token":"t-choice-4","pressed":false}],"nav":[{"name":"Show previous question","label":"上一题","token":"t-nav-back"},{"name":"Skip","label":"跳过","token":"t-nav-skip"},{"name":"Submit","label":"提交","token":null}],"other":{"name":"Other"}}"""

        private const val DEEPSEEK_STATE = """{"available":true,"settings":{"provider":"deepseek","model":"deepseek-v4","reasoningEffort":"high"},"permission":"workspace","permission_name":"工作区内修改","interactions":[{"event":"approval/request","eventId":"e-approval-1","request":{"toolName":"shell","reason":"rm -rf build/","displayReason":"删除 build 目录（构建缓存）"}}],"questions":[]}"""
    }
}

        /** Tiny made-up media for the demo: 0.4 s of silence and a 64×48 clip, generated for this fixture. */
        const val MP3 = "SUQzBAAAAAAAI1RTU0UAAAAPAAADTGF2ZjU4LjQ1LjEwMAAAAAAAAAAAAAAA/+PIwAAAAAAAAAAAAEluZm8AAAAPAAAAAAAABIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAExhdmM1OC45MQAAAAAAAAAAAAAAAAAAAAAAAAAAAASAAACkSwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        const val MP4 = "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"
fun fixtureZipListing(): JSONObject = JSONObject().put("entries", JSONArray(listOf(JSONObject().put("name", "docs/").put("size", 0).put("packed", 0).put("dir", true), JSONObject().put("name", "docs/说明.md").put("size", 812).put("packed", 402).put("dir", false), JSONObject().put("name", "data.csv").put("size", 1536).put("packed", 620).put("dir", false)))).put("total", 3).put("truncated", false)

/**
 * 大文档.docx (11-26), for the demo only: 400 invented tables with a page break after each, so `word/document.xml` is
 * about 17 MB and the phone cannot draw it (the failure page says so). It is made here rather than kept as a file:
 * nothing real is in it, and the tree stays small. One copy a run.
 */
fun madeUpBigWord(): ByteArray = bigWordBytes ?: synchronized(bigWordLock) {
    bigWordBytes ?: makeBigWord().also { bigWordBytes = it }
}
private val bigWordLock = Any()
@Volatile private var bigWordBytes: ByteArray? = null

private fun makeBigWord(): ByteArray {
    val xml = StringBuilder(18 * 1024 * 1024)
    xml.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>")
    xml.append("<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>")
    xml.append("<w:p><w:r><w:t>编造的测试文档</w:t></w:r></w:p>")
    for (t in 1..400) {
        xml.append("<w:p><w:r><w:t>第 ").append(t).append(" 张表：编造的数据</w:t></w:r></w:p>")
        xml.append("<w:tbl><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/></w:tblPr>")
        for (r in 1..60) {
            xml.append("<w:tr>")
            for (c in 1..6) xml.append("<w:tc><w:tcPr><w:tcW w:w=\"1500\" w:type=\"dxa\"/></w:tcPr><w:p><w:r><w:t>行").append(r).append("列").append(c).append("的编造内容</w:t></w:r></w:p></w:tc>")
            xml.append("</w:tr>")
        }
        xml.append("</w:tbl><w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>")
    }
    xml.append("<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"0\" w:footer=\"0\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>")
    val out = java.io.ByteArrayOutputStream()
    java.util.zip.ZipOutputStream(out).use { zip ->
        fun put(name: String, text: String) {
            zip.putNextEntry(java.util.zip.ZipEntry(name))
            zip.write(text.toByteArray(Charsets.UTF_8))
            zip.closeEntry()
        }
        put("[Content_Types].xml", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>")
        put("_rels/.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>")
        put("word/document.xml", xml.toString())
    }
    return out.toByteArray()
}
