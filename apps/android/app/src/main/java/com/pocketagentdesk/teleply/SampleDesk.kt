package com.pocketagentdesk.teleply

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import org.json.JSONArray
import org.json.JSONObject

/**
 * The app's own sample computer: the fixed world of [FixtureApi], and with it a desk that tells what goes on in its
 * conversations the way a computer of today does. Without that the main page and the list on the left had nothing to show.
 * Nothing in it is anybody's. The tests of the older pages keep [FixtureApi] itself, which has no desk.
 */
internal class SampleApi(private val source: String = "codex", world: FixtureWorld = FixtureWorld(),
                         private val desk: SampleDesk = SampleDesk()) : FixtureApi(source, world) {
    override fun forSource(app: String): ReadApi = SampleApi(app, world, desk)

    // Every answer goes through the parent first: 开发者选项 → 示例网络 delays or cuts it there.
    override suspend fun agents(device: String): List<AgentInfo>? { super.agents(device); return SampleDesk.Agents }

    override fun deskFeed(device: String, rows: Int, again: Boolean): Flow<DeskFrame> = flow {
        var shown: SampleDesk.Picture? = null
        var quiet = 0
        while (true) {
            if (world.network == FixtureNetwork.Offline) throw java.io.IOException("本地示例：网络已断开")
            val now = desk.picture(rows)
            val before = shown
            when {
                before == null -> emit(now.whole())
                before.same(now) -> if (++quiet % 8 == 0) emit(now.beat())
                else -> emit(now.since(before))
            }
            shown = now
            delay(500)
        }
    }

    override suspend fun desk(device: String, route: String, query: Map<String, String?>, body: JSONObject?): DeskReply {
        super.detail(device, "status", emptyMap(), body)
        return desk.reply(route, query, body ?: JSONObject())
    }

    override suspend fun detail(device: String, route: String, query: Map<String, String?>, body: JSONObject?): JSONObject {
        if (route == "chat/new" && body != null) desk.refusal(body)?.let { throw ServiceFailure(400, detail = it, notSubmitted = true) }
        val answer = super.detail(device, route, query, body)
        return when (route) {
            "chat/new/options" -> desk.options(query["app"].orEmpty())
            "chat/folders" -> JSONObject().put("items", desk.folders())
            "chat/new" -> answer.also { desk.asked(body ?: JSONObject()) }
            "chat/new/state" -> answer.also { if (it.string("state") == "accepted") desk.made(it) }
            "chat/files" -> desk.file(source, query["id"].orEmpty()) ?: answer
            // The older sample lists a made-up helper and no Antigravity: here they are the four of [SampleDesk.Agents].
            "chat/projects" -> answer.also { tree ->
                val old = tree.getJSONArray("apps").run { (0 until length()).map(::getJSONObject) }
                tree.put("apps", JSONArray(SampleDesk.Agents.map { info ->
                    old.find { it.string("app") == info.id } ?: JSONObject().put("app", info.id).put("name", info.name.zh).put("projects", JSONArray())
                }))
            }
            "file/meta" -> if (query["file"] == SampleDesk.FileId) SampleDesk.FileRow else answer
            else -> answer
        }
    }

    override suspend fun chatList(device: String, app: String, query: String, cursor: String?, sort: String, status: String, groupDelegated: Boolean): Page<Chat> {
        super.chatList(device, app, "", null, sort, status, groupDelegated)
        return Page(desk.chats(app, query))
    }

    override suspend fun history(device: String, chat: String, before: String?, around: String?, count: Int): Page<Message> {
        val page = super.history(device, chat, before, around, count)
        val said = desk.said(source, chat) ?: return page
        val meta = JSONObject(page.meta).put("title", desk.title(source, chat)).put("folder", desk.folder(source, chat))
        return Page(if (before == null) said else emptyList(), meta = meta.toString())
    }

    /** The desk tells what goes on; the older state only has to let words through. */
    override suspend fun control(device: String, chat: String, fresh: Boolean): Control =
        super.control(device, if (desk.said(source, chat) == null) chat else FixtureWorld.MADE_THREAD, fresh)

    override suspend fun command(device: String, route: String, body: JSONObject): JSONObject {
        val answer = super.command(device, route, body)
        if (route == "send") desk.told(source, body.string("id"), body.string("text"))
        return answer
    }

    // The bytes of the one file the sample's answers point to.
    override suspend fun download(device: String, chat: String, file: String): ByteArray =
        super.download(device, chat, if (file == SampleDesk.FileId) "fixture-docx" else file)
}

/** What the sample computer knows about its conversations. Time passes in it only when somebody looks. */
internal class SampleDesk(private val wall: () -> Long = System::currentTimeMillis) {
    private class Talk(val app: String, val id: String, var title: String, val folder: String, val parent: String = "") {
        val key = "$app:$id"
        var at = 0L
        var started = 0L
        var turn = "sample:$id"
        var state = "done"
        var seen = true
        var version = 1L
        /** One line of the last answer. */
        var line = ""
        var steps = emptyList<String>()
        var finished = 0
        var due = 0L
        /** What it says when the last step is over. */
        var answer = ""
        var card: JSONObject? = null
        var made = ""
        val picks = JSONObject()
        val words = mutableListOf<Message>()
        val active get() = state == "running" || state == "waiting"

        fun say(role: String, text: String) { words += Message("$id-${words.size + 1}", role, text) }
    }

    /** What the phone holds of this computer at one moment. The values are the JSON text, so that two moments can be compared. */
    class Picture(private val now: Long, private val seq: Long, private val live: Map<String, String>, private val rows: Map<String, String>,
                  private val order: List<String>, private val more: Boolean) {
        fun same(other: Picture) = live == other.live && rows == other.rows && order == other.order && more == other.more
        private fun frame() = JSONObject().put("run", "sample").put("seq", seq).put("now", now)
        private fun all(parts: Collection<String>) = JSONArray(parts.map(::JSONObject))
        fun beat() = DeskFrame("beat", frame())
        fun whole() = DeskFrame("snapshot", frame().put("live", all(live.values)).put("rows", all(rows.values)).put("order", JSONArray(order)).put("more", more))
        fun since(old: Picture) = DeskFrame("change", frame().put("order", JSONArray(order)).put("more", more)
            .put("put", all(live.filter { (key, text) -> old.live[key] != text }.values)).put("gone", JSONArray((old.live.keys - live.keys).toList()))
            .put("rows", all(rows.filter { (id, text) -> old.rows[id] != text }.values)).put("rows_gone", JSONArray((old.rows.keys - rows.keys).toList())))
    }

    private val talks = LinkedHashMap<String, Talk>()
    private val pins = mutableListOf("deepseek:rent")
    private val requests = mutableMapOf<String, JSONObject>()
    /** Folders made from the phone. */
    private val added = mutableListOf<String>()
    private var seq = 0L

    init { story() }

    // ------------------------------------------------------------------------------------------------ the story

    private fun ago(minutes: Long) = wall() - minutes * 60_000

    private fun talk(app: String, id: String, folder: String, title: String, minutes: Long, prompt: String, answer: String, line: String = answer,
                     parent: String = "") = Talk(app, id, title, folder, parent).apply {
        at = ago(minutes)
        started = at - 180_000
        this.line = line
        picks.put("model", first(app)).put("effort", JSONObject().put("value", "medium").put("label", "中"))
        say("user", prompt)
        if (answer.isNotEmpty()) say("assistant", answer)
        talks[key] = this
    }

    private fun Talk.run(vararg steps: String, done: Int, minutes: Long, then: String) {
        state = "running"
        this.steps = steps.toList()
        finished = done
        started = ago(minutes)
        due = wall() + 15_000
        answer = then
    }

    private fun Talk.ask(title: String, vararg options: String) {
        state = "waiting"
        started = at - 60_000
        version++
        card = JSONObject().put("id", "p_${id}_$version").put("qid", "$key:q$version").put("kind", "question").put("title", title).put("body", title)
            .put("since", at).put("answerable", true).put("free_text_where", "here")
            .put("questions", JSONArray().put(JSONObject().put("id", "choice").put("text", title).put("allow_free_text", true)
                .put("options", JSONArray(options.mapIndexed { i, label -> JSONObject().put("key", "o$i").put("label", label) }))))
    }

    private fun story() {
        talk("claude", "trip", "出门", "日本行程第三天改奈良", 8, "日本那个行程，第三天改成去奈良吧", "改了。早上 9 点从京都出发，下午 5 点前回大阪。")
            .ask("奈良和大阪城放在同一天，要走两万五千步。", "只留奈良", "都去")
        talk("codex", "cust", "工作", "客户表去重、按城市分", 7, "把这个 Excel 里重复的客户去掉，按城市分好", "", "正在分")
            .run("看一遍有哪些列", "按电话找重复的", "按城市分开", "再核对一遍总数", done = 1, minutes = 4, then = "分好了：1,284 个客户，23 个城市，去掉 97 个重复的。")
        talk("antigravity", "ppt", "工作", "季度汇报第 5 页的图", 13, "季度汇报第 5 页的图换成柱子，颜色和前面统一", "", "正在画")
            .run("看原来的 PPT", "算四个季度的数", "重画第 5 页", "改配色", "整份看一遍", done = 3, minutes = 9, then = "第 5 页换成柱子了，颜色和封面一样。")
        talk("claude", "paper", "学校", "毕业论文参考文献", 25, "帮我把第三章的参考文献格式改成 APA 的",
            "47 条都改好了。\n\n有 3 条原来就缺页码，我标成了黄色，要你自己去查。", "47 条都改好了，有 3 条缺页码。").apply { seen = false; made = "第三章 参考文献.docx" }
        talk("claude", "extension", "学校", "第三章延期的邮件", 180, "给导师写封邮件，说我第三章要晚两天交", "写好了，三句话，没有找借口。", parent = "claude:paper")
        talk("deepseek", "figures", "学校", "第二章图表编号", 2_900, "第二章的图表编号乱了，帮我理一下", "理好了，正文里提到的地方也一起改了。", parent = "claude:paper")
        talk("claude", "eng", "学校", "考研英语作文", 1_420, "考研英语作文帮我改一下，严一点", "按 20 分打 13 分。主要是第二段没有回答题目。", "13 分，第二段没答题目。")
        talk("deepseek", "rent", "家里", "租房合同有没有坑", 1_600, "这份租房合同你帮我看看有没有坑",
            "有 3 处要问房东：押金什么时候退，提前搬走扣多少，空调坏了谁修。", "有 3 处要问房东：押金、提前搬走、空调。")
        talk("codex", "disk", "电脑", "C 盘什么占空间", 3_600, "C 盘满了，看看什么东西占地方，先别删", "聊天文件占了 63 GB，最大。\n\n其次是两个旧游戏，41 GB。什么都没删。",
            "聊天文件占了 63 GB，什么都没删。")
        talk("claude", "cv", "工作", "简历改成投运营岗", 14_800, "把简历改成投运营岗的", "改好了，把社团拉赞助那段提到了最前面。")
        talk("claude", "menu", "出门", "菜单翻译", 16_200, "把这张菜单翻成中文", "译好了，一共 12 道。辣的标了红。")
        talk("antigravity", "web", "工作", "个人主页", 17_700, "帮我做个个人主页，简单点", "首页做好了，三块：作品、经历、联系方式。", "首页做好了，手机上也能看。")
        talk("codex", "bill", "工作", "报销单", 19_100, "把这些发票填进报销单", "填好了，23 张，一共 4,318 元。有 1 张抬头不对，没有算进去。", "23 张发票，一共 4,318 元。")
        talk("codex", "sign", "家里", "店铺招牌", 22_000, "小店招牌画几个样子", "画了三个，橙色那个从马路对面也看得清。")
        talk("deepseek", "five", "", "五公里训练计划", 24_900, "想跑完五公里，给我排个计划", "排了 8 周，每周三次，从走三分钟跑一分钟开始。")
        talk("antigravity", "photo", "家里", "手机照片按地点分", 27_700, "手机照片按地点分一下", "分好了，1,204 张，17 个地方。")
        talk("codex", "party", Gone, "年会抽奖名单", 30_200, "把报名的人排成抽奖名单，不要重复", "排好了，86 个人，去掉 5 个重复的。")
        talk("claude", "toast", "出门", "婚礼致辞", 32_000, "表姐婚礼，帮我写段致辞", "写好了，两分钟，念出来刚好。")
        // One conversation with more under it than a row carries, by all four assistants, and one of them at work.
        talk("codex", "move", "家里", "搬家清单", 23_000, "列一张搬家清单，按日子排", "36 件事，从提前两周排到搬完第二天。")
        listOf(
            Triple("deepseek", "比三家搬家公司", "第二家最划算，楼梯费已经算在里面。"), Triple("claude", "退房交接", "列了 9 样。先拍照，再交钥匙。"),
            Triple("claude", "宽带移机", "提前三天预约，路由器自己带走。"), Triple("codex", "水电燃气过户", "三样都能在手机上办，要用新合同。"),
            Triple("deepseek", "旧沙发卖掉还是扔掉", "二手大约能卖 300，先挂一周试试。"), Triple("claude", "冰箱怎么搬", "提前一天断电，到了先放两小时再插。"),
            Triple("deepseek", "书怎么装箱", "用小箱子，一箱不超过 15 公斤。"), Triple("antigravity", "新家摆放", "书架放得下，卧室的柜子要换一个。"),
            Triple("codex", "改收货地址", "一共 11 处，银行卡排第一。"), Triple("deepseek", "搬一次家要花多少钱", "大概 2,600，押金不算在里面。"),
        ).forEachIndexed { i, (app, title, answer) -> talk(app, "move$i", "家里", title, 23_100L + i * 700, title, answer, parent = "codex:move") }
        talks.getValue("deepseek:move0").run("看三家的报价单", "把楼梯费算进去", "排个先后", done = 1, minutes = 2, then = "第二家最划算，楼梯费已经算在里面。")
    }

    // ------------------------------------------------------------------------------------------------ time

    private fun advance() {
        val now = wall()
        for (talk in talks.values) while (talk.state == "running" && talk.due <= now) with(talk) {
            at = due
            due += StepMs
            finished++
            version++
            if (finished >= steps.size) {
                state = "done"
                seen = false
                line = answer.substringBefore('\n')
                say("assistant", answer)
            }
        }
    }

    private fun begin(talk: Talk, steps: List<String>, answer: String) = with(talk) {
        val now = wall()
        if (state != "running") { turn = "sample:$id:${version + 1}"; started = now }
        at = now
        state = "running"
        card = null
        seen = true
        this.steps = steps
        this.answer = answer
        finished = 0
        due = now + StepMs
        version++
    }

    // ------------------------------------------------------------------------------------------------ what it sends

    private fun Talk.record(): JSONObject {
        val plan = if (steps.isEmpty()) JSONObject.NULL else JSONObject().put("done", finished).put("total", steps.size)
            .put("items", JSONArray(steps.mapIndexed { i, text -> JSONObject().put("text", text)
                .put("state", if (i < finished) "done" else if (i == finished && state == "running") "now" else "todo") }))
        val files = JSONArray()
        if (made.isNotEmpty()) files.put(JSONObject().put("name", made).put("path", FilePath + made).put("kind", "word").put("size", 1_757).put("open", true))
        return JSONObject().put("key", key).put("app", app).put("id", id).put("v", version).put("title", title).put("folder", folder)
            .put("cwd", if (folder.isEmpty()) "" else FilePath + folder).put("turn", turn).put("state", state).put("started", started).put("ended", if (active) 0 else at)
            .put("step", if (state == "running") steps.getOrElse(finished) { "" } else "").put("plan", plan).put("latest", if (active) "" else line)
            .put("cards", JSONArray().apply { card?.let(::put) }).put("made", files).put("can_stop", active).put("stopping", false).put("stop_unconfirmed", false)
            .put("set", picks).put("want", JSONObject()).put("queue", JSONArray()).put("seen", seen)
    }

    private fun Talk.item() = JSONObject().put("key", key).put("app", app).put("title", title).put("at", at).put("line", line).put("folder", folder)
        .put("parent", parent).put("by", if (parent.isEmpty()) "person" else "program").put("kind", if (parent.isEmpty()) "" else "subagent")

    private fun family(root: String) = talks.values.filter { it.key == root || it.parent == root }
        .sortedWith(compareBy<Talk> { if (it.key == root) 0 else if (it.active) 1 else 2 }.thenByDescending { it.at })

    private fun row(root: Talk): JSONObject {
        val all = family(root.key)
        val rank = if (all.any { it.state == "waiting" }) 0 else if (root.key in pins) 1 else 2
        return JSONObject().put("id", Thread + root.key).put("kind", "one").put("name", root.title).put("pinned", root.key in pins).put("rank", rank)
            .put("at", all.maxOf { it.at }).put("count", all.size).put("items", JSONArray(all.take(8).map { it.item() }))
    }

    @Synchronized
    fun picture(limit: Int): Picture {
        advance()
        val rows = talks.values.filter { it.parent.isEmpty() }.map(::row).sortedWith(compareBy<JSONObject> { it.getInt("rank") }.thenByDescending { it.getLong("at") })
        val shown = rows.take(limit)
        return Picture(wall(), ++seq, talks.values.associate { it.key to it.record().toString() }, shown.associate { it.getString("id") to it.toString() },
            shown.map { it.getString("id") }, rows.size > shown.size)
    }

    // ------------------------------------------------------------------------------------------------ what it is asked

    @Synchronized
    fun reply(route: String, query: Map<String, String?>, body: JSONObject): DeskReply {
        advance()
        val ok = JSONObject().put("ok", true)
        val key = (query["key"] ?: body.string("key").ifEmpty { body.string("id") }).removePrefix(Thread)
        val talk = talks[key]
        when (route) {
            "find" -> return DeskReply(200, find(query["q"].orEmpty()))
            "thing" -> return DeskReply(200, JSONObject().put("items", JSONArray(family(query["id"].orEmpty().removePrefix(Thread)).map { it.item() })))
        }
        if (talk == null) return DeskReply(404, JSONObject().put("error", "没找到。"))
        when (route) {
            "choices" -> return DeskReply(200, choices(talk))
            "seen" -> if (!talk.seen) { talk.seen = true; talk.version++ }
            "pin" -> { pins.remove(key); if (body.optBoolean("on")) pins.add(0, key) }
            "name" -> { talk.title = body.string("name"); talk.version++ }
            "stop" -> if (talk.active) with(talk) { state = "stopped"; card = null; line = "停下了"; at = wall(); version++ }
            "set" -> {
                for (field in listOf("model", "effort", "speed", "permission")) body.string(field).takeIf { it.isNotEmpty() }?.let { value ->
                    val label = if (field == "model") models(talk.app).firstOrNull { it.first == value }?.second else effortName(value)
                    talk.picks.put(field, JSONObject().put("value", value).put("label", label ?: value))
                }
                talk.version++
            }
            "answer" -> {
                val option = body.string("option_key").ifEmpty { body.optJSONArray("option_keys")?.optString(0).orEmpty() }
                val label = talk.card?.getJSONArray("questions")?.getJSONObject(0)?.rows("options") { it }?.firstOrNull { it.string("key") == option }?.string("label")
                talk.say("user", label ?: body.string("text"))
                begin(talk, listOf("去掉大阪城", "重排第三天", "更新行程表"), "第三天只留奈良了：上午东大寺，下午春日大社，5 点前回大阪。")
            }
        }
        return DeskReply(200, ok)
    }

    private fun find(text: String): JSONObject {
        val terms = text.trim().split(Regex("\\s+"))
        val hits = talks.values.filter { talk -> terms.all { term -> talk.title.contains(term, true) || talk.words.any { it.text.contains(term, true) } } }
        return JSONObject().put("q", text).put("items", JSONArray(hits.sortedByDescending { it.at }.map { talk ->
            val root = talk.parent.ifEmpty { talk.key }
            talk.item().put("row", Thread + root).put("name", talks[root]?.title.orEmpty())
        }))
    }

    private fun models(app: String): List<Triple<String, String, List<String>>> = when (app) {
        "codex" -> listOf(Triple("standard", "Standard", listOf("low", "medium", "high", "xhigh", "max", "ultra")), Triple("mini", "Mini", listOf("low", "medium", "high")))
        "claude" -> listOf(Triple("sonnet", "Sonnet", listOf("low", "medium", "high")), Triple("opus", "Opus", listOf("low", "medium", "high", "xhigh", "max")))
        "deepseek" -> listOf(Triple("chat", "Chat", listOf("off", "low", "high", "max")), Triple("reasoner", "Reasoner", listOf("low", "high", "max")))
        // In this order the real one names them, too.
        "antigravity" -> listOf(Triple("neon", "Neon", listOf("high", "medium", "low")))
        else -> emptyList()
    }

    private fun first(app: String) = models(app).firstOrNull()?.let { JSONObject().put("value", it.first).put("label", it.second) } ?: JSONObject()

    private fun choices(talk: Talk): JSONObject {
        fun values(ids: List<String>) = JSONArray(ids.map { JSONObject().put("value", it).put("label", effortName(it)) })
        return JSONObject().put("app", talk.app).put("steer", "now").put("when", JSONObject().put("model", "next").put("permission", "next"))
            .put("model", JSONObject().put("now", talk.picks.optJSONObject("model")?.string("value").orEmpty()).put("options", JSONArray(models(talk.app).map { (id, label, levels) ->
                JSONObject().put("value", id).put("label", label).put("efforts", values(levels)).put("effort", if ("medium" in levels) "medium" else "high") })))
            .put("effort", JSONObject().put("now", talk.picks.optJSONObject("effort")?.string("value").orEmpty()))
            .put("permission", JSONObject().put("now", "ask").put("options", JSONArray()
                .put(JSONObject().put("value", "ask").put("label", "先问我")).put(JSONObject().put("value", "workspace").put("label", "只改项目里的文件"))))
    }

    /** The lists of a new conversation, in the shape of today's computers: every model with its own levels, and what only some offer. */
    fun options(app: String): JSONObject {
        val desktop = app == "codex" || app == "claude"
        val codex = app == "codex"
        val answer = JSONObject().put("models", JSONArray(models(app).mapIndexed { i, (id, label, levels) ->
            JSONObject().put("id", id).put("label", label).put("supports_fast", codex && i == 0).put("default_effort", if (codex) "medium" else "high")
                .put("efforts", JSONArray(levels.map { JSONObject().put("id", it).put("label", it) }))
        })).put("default_model_id", models(app).firstOrNull()?.first.orEmpty())
            .put("projects", JSONArray(places().map { (path, name) -> JSONObject().put("id", path).put("name", name).put("folders", JSONArray().put(path)) }))
            .put("teleply_new", JSONObject().put("create_folder", desktop).put("parent_label", Made.trimEnd('/')).put("plan", desktop).put("managed", codex).put("goal", codex).put("fast", codex))
        if (codex) answer.put("default_effort_id", "medium")
        if (app != "deepseek") answer.put("permissions", JSONObject().put("default_label", "跟电脑一样").put("options", JSONArray()
            .put(JSONObject().put("value", "ask").put("name", "先问我")).put(JSONObject().put("value", "workspace").put("name", "只改项目里的文件"))
            .put(JSONObject().put("value", "full").put("name", "完全访问").put("description", "可以修改电脑上的任何文件").put("confirm", true))))
        return answer
    }

    /** Path and name: where its conversations work, then folders nothing was done in lately, two of them with one name. */
    private fun places() = added.map { Made + it to it } +
        talks.values.map { it.folder }.filter { it.isNotEmpty() && it != Gone && it !in added }.distinct().map { FilePath + it to it } +
        listOf("读书笔记", "家庭账本", Leaving, "个人/网站", "工作/网站", "会议录音整理和每周要点汇总").map { FilePath + it to it.substringAfter('/') }

    /** Why a first message is not taken in, in the words of a real computer; null when it is. */
    @Synchronized
    fun refusal(body: JSONObject): String? {
        val folder = body.string("folder")
        val name = body.string("new_folder")
        return when {
            name.isNotEmpty() && name in added -> "同名文件或文件夹已存在，请换一个名称"
            folder.isNotEmpty() && (folder == FilePath + Leaving || places().none { it.first == folder }) -> "文件夹已移除或不存在，请重新选择项目文件夹"
            else -> null
        }
    }

    /** The last one is a conversation's own, which no list of folders shows. */
    @Synchronized
    fun folders() = JSONArray(places().map { (path, name) -> JSONObject().put("path", path).put("name", name) })
        .put(JSONObject().put("path", FilePath + "临时/2026-12-28-1").put("name", "2026-12-28-1").put("own", true))

    // ------------------------------------------------------------------------------------------------ conversations

    /** A first message was sent; the older world decides when the conversation is there. */
    @Synchronized
    fun asked(body: JSONObject) {
        requests[body.string("request_id")] = body
        body.string("new_folder").takeIf { it.isNotEmpty() }?.let { added += it }
    }

    @Synchronized
    fun made(answer: JSONObject) {
        val body = requests[answer.string("request_id")] ?: return
        val app = answer.string("app")
        val talk = Talk(app, answer.string("id"), answer.string("title"), body.string("folder").substringAfterLast('/').ifEmpty { body.string("new_folder") })
        val settings = body.optJSONObject("settings") ?: JSONObject()
        // A real computer says where the conversation works now and with what.
        answer.put("folder", talk.folder).put("settings", settings)
        if (talk.key in talks) return
        val model = settings.string("model")
        talk.picks.put("model", models(app).firstOrNull { it.first == model }?.let { JSONObject().put("value", it.first).put("label", it.second) } ?: first(app))
        settings.string("effort").takeIf { it.isNotEmpty() }?.let { talk.picks.put("effort", JSONObject().put("value", it).put("label", effortName(it))) }
        talk.say("user", body.string("text"))
        talks[talk.key] = talk
        begin(talk, listOf("看一下", "改好", "再检查一遍"), "好了，先做了一版。")
    }

    @Synchronized
    fun told(app: String, id: String, text: String) {
        val talk = talks["$app:$id"] ?: return
        talk.say("user", text)
        begin(talk, listOf("看一下", "改好"), "改好了，你再看一眼。")
    }

    @Synchronized
    fun said(app: String, id: String): List<Message>? { advance(); return talks["$app:$id"]?.words?.toList() }
    @Synchronized
    fun title(app: String, id: String): String = talks["$app:$id"]?.title.orEmpty()
    @Synchronized
    fun folder(app: String, id: String): String = talks["$app:$id"]?.folder.orEmpty()

    @Synchronized
    fun chats(app: String, query: String): List<Chat> {
        advance()
        return talks.values.filter { (app == "all" || it.app in listSourceIDs(app)) && it.parent.isEmpty() && it.title.contains(query, true) }.sortedByDescending { it.at }
            .map { Chat(it.id, it.title, it.folder, it.line, if (it.active) it.state else "idle", it.app, it.at, readable = true) }
    }

    @Synchronized
    fun file(app: String, id: String): JSONObject? {
        val talk = talks["$app:$id"]?.takeIf { it.made.isNotEmpty() } ?: return null
        return JSONObject().put("items", JSONArray().put(JSONObject(FileRow.toString()).put("name", talk.made).put("path", FilePath + talk.made)))
    }

    companion object {
        private const val Thread = "thread:"
        private const val StepMs = 6_000L
        private const val FilePath = "D:/示例/"
        private const val Made = FilePath + "Teleply Projects/"
        /** A project the list still shows, whose folder nobody has any more. */
        const val Gone = "年会"
        /** A folder still offered, which has gone when a message arrives for it. */
        const val Leaving = "旅行照片"
        const val FileId = "sample-docx"
        val FileRow: JSONObject get() = JSONObject().put("id", FileId).put("name", "第三章 参考文献.docx").put("path", FilePath + "第三章 参考文献.docx")
            .put("kind", "download").put("state", "current").put("size", 1_757).put("v", "v1").put("preview", "pdf")
        /** The three every phone knows, and one that only the computer tells about. */
        val Agents: List<AgentInfo> = AgentCatalogSnapshot.BuiltinAgents.map {
            if (it.id == "deepseek") it else it.copy(caps = it.caps.copy(newPermissionOptions = true))
        } + AgentInfo(
            id = "antigravity", name = AgentName("Antigravity", "Antigravity"), order = 40, icon = AgentIcon("builtin", "antigravity"),
            caps = AgentCapabilities(list = true, read = true, search = true, open = true, stop = true, steer = true, approve = true, answer = true,
                new = true, newProjectless = true, newPermissionOptions = true, archive = true, waiting = true, attachments = true, newAttachments = true,
                settings = listOf("model"), sendModes = listOf("send", "steer"), statuses = listOf("running", "waiting", "idle", "unknown")),
        )
    }
}
