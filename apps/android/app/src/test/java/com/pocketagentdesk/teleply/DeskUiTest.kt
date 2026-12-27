package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.compose.viewModel
import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLooper

/**
 * 遥应二代 on the phone, drawn: the list and the conversation as the computer has them. The rest of the demo computer is
 * [FixtureApi]; what runs, waits and can be chosen comes from [DeskDemo]. Pictures go to build/ui-evidence (desk-*.png).
 */
internal class DeskDemo(private val now: Long = t) {
    private var line = Channel<DeskFrame>(Channel.UNLIMITED)
    private val first = Channel<DeskFrame>(Channel.UNLIMITED)
    var old = false; var v = 1
    /** What the computer answers to a message, the record of the conversation, and what 加载更早消息 brings; null: the usual demo's. */
    var onSend: ((JSONObject) -> JSONObject)? = null; var history: List<Message>? = null; var earlier: List<Message> = emptyList()
    val said = mutableListOf<Pair<String, JSONObject>>()
    fun flow(): Flow<DeskFrame> = flow {
        if (old) throw ServiceFailure(404)
        emit(DeskFrame("snapshot", picture()))
        val mine = Channel<DeskFrame>(Channel.UNLIMITED).also { line = it }
        for (frame in mine) emit(frame)
    }
    fun put(vararg records: String, more: String = "") { v++; line.trySend(DeskFrame("change", JSONObject("""{"seq":$v,"now":$now,"put":[${records.joinToString(",") { it.replace("\"v\":0", "\"v\":$v") }}],"gone":[]$more}"""))) }
    suspend fun reply(route: String, body: JSONObject): DeskReply { said += route to body; return DeskReply(200, JSONObject(when (route) {
        "choices" -> Choices
        "thing" -> """{"id":"obj:支付模块","name":"支付模块","count":5,"items":[${item("codex:demo", "删旧订单表", 1)},${item("codex:p2", "退款失败重试", 60, "加了三次重试，都通过了。")},${item("claude:p3", "对账单改版", 1500, "表头合并好了，等你看样子。")},${item("codex:p4", "支付页的错误提示", 3000, "改成了大白话。")},${item("deepseek:p5", "测试数据", 5000, "造了两百条。")}]}"""
        else -> """{"ok":true,"when":"now"}"""
    })) }
    private fun min(n: Int) = now - n * 60_000L
    private fun item(key: String, matter: String, ago: Int, line: String = "") = """{"key":"$key","app":"${key.substringBefore(':')}","title":"$matter","matter":"$matter","at":${min(ago)},"line":"$line"}"""
    private fun row(id: String, name: String, rank: Int, count: Int, vararg items: String) = """{"id":"$id","kind":"object","name":"$name","pinned":${rank == 1},"rank":$rank,"at":$now,"count":$count,"items":[${items.joinToString(",")}]}"""
    var live = listOf(asks, works, over)
    private fun picture() = JSONObject("""{"run":"r","seq":1,"now":$now,"live":[${live.joinToString(",")}],"rows":[
        ${row("obj:支付模块", "支付模块", 0, 5, item("codex:demo", "删旧订单表", 1), item("codex:p2", "退款失败重试", 60, "加了三次重试，都通过了。"), item("claude:p3", "对账单改版", 1500, "表头合并好了，等你看样子。"))},
        ${row("one:claude:w1", "给妈妈的体检报告写一页说明", 1, 1, item("claude:w1", "", 1600, "写好了，一页纸，字号放大了。"))},
        ${row("obj:登录页", "登录页", 2, 2, item("claude:l1", "微信扫码登录", 3), item("codex:l2", "忘记密码", 200, "邮件能发出去了。"))},
        ${row("one:deepseek:n1", "十月的家庭账单", 2, 1, item("deepseek:n1", "", 12))},
        ${row("one:codex:o1", "整理照片文件夹", 2, 1, item("codex:o1", "", 9000, "按年份分好了，重复的 312 张放在一个文件夹里。"))}
      ],"order":["obj:支付模块","one:claude:w1","obj:登录页","one:deepseek:n1","one:codex:o1"],"more":false}""")
    companion object {
        private val t = System.currentTimeMillis()
        val short = listOf(
            Message("u1", "user", "把旧订单表删掉，先看看还有哪里在用。"),
            Message("pl", "plan", "计划 1/4", details = """{"items":[{"text":"把旧订单表的用处找全","status":"completed"},{"text":"改掉三处报表","status":"in_progress"},{"text":"跑一遍全部测试","status":"pending"},{"text":"备份以后删表","status":"pending"}]}"""),
            Message("a1", "assistant", "还有 3 处在用，都是报表：月报、日报和对账单。我先把它们改成读新表，跑一遍测试，再备份、删表。"))
        /** More than one screen: what stood at its end is not on the screen when one reads its beginning. */
        val long = (1..12).map { Message("old$it", if (it % 2 == 1) "user" else "assistant", if (it % 2 == 1) "第 $it 句：这张表现在是谁在用？" else "查过了，是第 $it 处。".repeat(14)) } + short
        fun steps(range: IntRange) = range.map { Message("s$it", "tool", "看了第 $it 个文件", status = "completed", details = """{"title":"看了第 $it 个文件"}""") }
        const val Opt = """[{"key":"1","label":"删掉，备份留着"},{"key":"2","label":"先别删"}]"""
        val asks = """{"key":"codex:demo","app":"codex","id":"demo","v":0,"title":"支付模块 · 删旧订单表","object":"支付模块","matter":"删旧订单表","turn":"t1","state":"waiting","started":${t - 900_000},"can_stop":true,"set":$Set,
            "plan":{"done":1,"total":4,"items":[{"text":"把旧订单表的用处找全","state":"done"},{"text":"改掉三处报表","state":"now"},{"text":"跑一遍全部测试","state":"todo"},{"text":"备份以后删表","state":"todo"}]},
            "cards":[{"id":"p_1","qid":"q1","app":"codex","kind":"question","title":"","body":"旧订单表还有 3 处在用，都是报表。要现在删掉吗？","questions":[{"id":"a","text":"旧订单表还有 3 处在用，都是报表。要现在删掉吗？","options":$Opt}],"nav":[],"answerable":true,"free_text_where":"here","since":${t - 480_000}}]}"""
        val works = """{"key":"claude:l1","app":"claude","id":"l1","v":0,"title":"登录页 · 微信扫码登录","object":"登录页","matter":"微信扫码登录","turn":"t2","state":"running","started":${t - 700_000},"step":"正在跑测试","can_stop":true,
            "plan":{"done":1,"total":3,"items":[{"text":"看代码","state":"done"},{"text":"改代码","state":"now"},{"text":"跑测试","state":"todo"}]}}"""
        val over = """{"key":"deepseek:n1","app":"deepseek","id":"n1","v":0,"title":"十月的家庭账单","turn":"t3","state":"done","started":${t - 900_000},"ended":${t - 720_000},"latest":"算好了，比九月多 412 元，多在交通上。","seen":false}"""
        const val Set = """{"model":{"value":"astra","label":"Astra 6.2"},"effort":{"value":"high","label":"高"},"speed":{"value":"standard","label":"标准"},"permission":{"value":"ask","label":"重要的先问我"}}"""
        fun running(more: String = "", step: String = "正在改 orders.py") = """{"key":"codex:demo","app":"codex","id":"demo","v":0,"title":"支付模块 · 删旧订单表","turn":"t1","state":"running","started":${t - 900_000},"step":"$step","can_stop":true,"set":$Set,
            "plan":{"done":1,"total":4,"items":[{"text":"把旧订单表的用处找全","state":"done"},{"text":"改掉三处报表","state":"now"},{"text":"跑一遍全部测试","state":"todo"},{"text":"备份以后删表","state":"todo"}]}$more}"""
        /** Every kind of step there is. */
        val marks = running().replace(Regex(""""plan":\{.*?\]\}"""), """"plan":{"done":2,"total":5,"items":[{"text":"把旧订单表的用处找全","state":"done"},{"text":"问一下财务还用不用","state":"skipped"},{"text":"改掉日报","state":"failed"},{"text":"改掉月报和对账单","state":"now"},{"text":"跑一遍全部测试","state":"todo"}]}""")
        const val Queue = ""","queue":[{"id":"codex:k1","rid":"","text":"顺便把旧表的备份也留一份","when":"step","can":["drop"]},{"id":"codex:k2","rid":"","text":"都做完以后写一段说明，给不懂代码的同事看","when":"after","can":["now","drop"]}]"""
        const val Choices = """{"app":"codex","steer":"step","when":{"model":"step","permission":"next"},
            "model":{"now":"astra","options":[{"value":"astra","label":"Astra 6.2","hint":"最聪明，适合难的事","efforts":[{"value":"low","label":"低"},{"value":"medium","label":"中"},{"value":"high","label":"高"},{"value":"xhigh","label":"极高"}],"effort":"medium","speeds":[{"value":"standard","label":"标准"},{"value":"fast","label":"快"}]},
              {"value":"mini","label":"Astra mini","hint":"快，适合小改动","efforts":[{"value":"medium","label":"中"}],"effort":"medium"}]},
            "effort":{"now":"high"},"speed":{"now":"standard"},
            "permission":{"now":"ask","options":[{"value":"all","label":"每一步都问我"},{"value":"ask","label":"重要的先问我","hint":"改项目里的文件不问，别的先问"},{"value":"plan","label":"只出计划","when":"now"},{"value":"never","label":"都不用问","danger":true}]}}"""
        val left = asks.replace(""""can_stop":true""", """"can_stop":false,"ended":${t - 60_000},"latest":"先留着备份做完了。"""").replace(""""since":""", """"skip":"不用回答了","since":""")
        val several = """{"key":"codex:demo","app":"codex","id":"demo","v":0,"title":"支付模块 · 删旧订单表","turn":"t1","state":"waiting","started":${t - 900_000},"can_stop":true,"set":$Set,"cards":[{"id":"p_2","qid":"q2","app":"codex","kind":"question","title":"","body":"动手以前有两件事要定",
            "questions":[{"id":"a","text":"报表先改哪一张？","options":[{"key":"1","label":"月报","description":"用的人最多"},{"key":"2","label":"日报"}],"allow_free_text":true},{"id":"b","text":"要给谁发通知？","multi":true,"options":[{"key":"1","label":"财务"},{"key":"2","label":"客服"},{"key":"3","label":"我自己"}]}],"nav":[],"answerable":true,"free_text_where":"here","since":${t - 60_000}}]}"""
        val approval = """{"key":"codex:demo","app":"codex","id":"demo","v":0,"title":"支付模块 · 删旧订单表","turn":"t1","state":"waiting","started":${t - 900_000},"can_stop":true,"set":$Set,"cards":[{"id":"p_3","qid":"q3","app":"codex","kind":"approval","title":"要运行一条命令","body":"删掉旧订单表","detail":"python manage.py drop_table orders_old --keep-backup","cwd":"D:/work/pay",
            "questions":[{"id":"a","options":[{"key":"1","label":"可以"},{"key":"2","label":"以后这种都可以","danger":true},{"key":"3","label":"不行"}]}],"nav":[],"answerable":true,"free_text_where":"none","since":${t - 5_000}},{"id":"p_4","qid":"q4","kind":"question","body":"还有一个","questions":[{"id":"a","text":"还有一个","options":$Opt}]}]}"""
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class DeskUiTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var vm: ReaderViewModel
    private lateinit var view: android.view.View
    private val desk = DeskDemo()

    private class Shown(private val desk: DeskDemo, private val app: String = "codex", private val world: FixtureWorld = FixtureWorld(), private val base: FixtureApi = FixtureApi(app, world)) : ReadApi by base {
        override fun forSource(app: String): ReadApi = Shown(desk, app, world)
        override fun deskFeed(device: String, rows: Int, again: Boolean): Flow<DeskFrame> = desk.flow()
        override suspend fun desk(device: String, route: String, query: Map<String, String?>, body: JSONObject?): DeskReply = desk.reply(route, body ?: JSONObject(query))
        override suspend fun history(device: String, chat: String, before: String?, around: String?, count: Int): Page<Message> =
            if (chat != "demo") base.history(device, chat, before, around, count) else if (before != null) Page(desk.earlier, null, false)
            else Page(desk.history ?: DeskDemo.short, if (desk.earlier.isEmpty()) null else "earlier", desk.earlier.isNotEmpty())
        override suspend fun command(device: String, route: String, body: JSONObject): JSONObject = desk.onSend?.takeIf { route == "send" }?.invoke(body) ?: base.command(device, route, body)
    }
    private fun pass(ms: Long) { compose.waitForIdle(); ShadowLooper.idleMainLooper(ms, TimeUnit.MILLISECONDS); compose.waitForIdle() }
    private fun shot(name: String) { compose.waitForIdle(); compose.runOnIdle {
        val root = view.rootView; val picture = android.graphics.Bitmap.createBitmap(root.width, root.height, android.graphics.Bitmap.Config.ARGB_8888)
        root.draw(android.graphics.Canvas(picture))
        File("build/ui-evidence/desk-$name.png").apply { parentFile?.mkdirs() }.outputStream().use { picture.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
        picture.recycle()
    } }
    private fun start(theme: String = "light") {
        Diagnostics.setForTest(false); val api = Shown(desk)
        compose.setContent {
            view = LocalView.current
            vm = viewModel(factory = object : ViewModelProvider.Factory { @Suppress("UNCHECKED_CAST") override fun <T : ViewModel> create(modelClass: Class<T>): T = ReaderViewModel(UiMemoryStore(), apiFactory = { api }) as T })
            val s by vm.state.collectAsState(); TeleplyTheme(theme) { ReaderApp(s, vm) }
        }
        compose.waitForIdle(); vm.fixtureApi = { api }; vm.jobs.pause = {}
        compose.waitUntil(10000) { vm.state.value.screen == Screen.Login && !vm.state.value.busy }
        compose.onNodeWithContentDescription("设置").performClick(); compose.onNodeWithText("开发者选项").performScrollTo().performClick(); compose.onNodeWithText("本地示例").performScrollTo().performClick()
        compose.waitUntil(10000) { vm.state.value.fixture && vm.state.value.screen == Screen.Login }
        compose.onNodeWithText("进入示例").performClick(); compose.waitUntil(10000) { vm.state.value.screen == Screen.Devices && !vm.state.value.busy }
        compose.onNodeWithText("测试电脑 A").performClick(); compose.waitUntil(10000) { vm.state.value.screen == Screen.Chats && !vm.state.value.busy && (desk.old || vm.desk.state.value.on) }
        compose.waitForIdle()
    }
    private fun open() {
        compose.onNodeWithText("支付模块", useUnmergedTree = true).performClick()  // the name, not the middle of the row, where its answers are
        compose.waitUntil(10000) { vm.state.value.chat?.id == "demo" && vm.composer.state.value.ready && vm.workspace.state.value.ready && !vm.state.value.busy }; compose.waitForIdle()
    }
    private fun said(route: String) = desk.said.filter { it.first == route }.map { it.second }

    @Test fun theListIsTheComputersAndAnswersInTheRow() {
        start(); pass(500)
        compose.onNodeWithText("支付模块").assertIsDisplayed(); compose.onNodeWithText("等了 8 分钟").assertIsDisplayed(); compose.onNodeWithText("2/3").assertIsDisplayed()
        compose.onNodeWithText("微信扫码登录：正在跑测试").assertIsDisplayed()
        shot("list-light")
        compose.onNodeWithTag("home-progress").assertIsDisplayed()
        compose.onNodeWithTag("home-question").assertIsDisplayed()
        compose.onAllNodesWithText("支付模块").assertCountEquals(1)
        compose.onNodeWithContentDescription("展开 5 个对话").performClick(); compose.waitUntil(5000) { said("thing").isNotEmpty() }; compose.waitForIdle()
        compose.onNodeWithText("测试数据：造了两百条。").assertExists(); shot("list-open")
        compose.onNodeWithContentDescription("收起对话").performClick(); compose.waitForIdle()
        compose.onNodeWithText("删掉，备份留着").performClick(); compose.waitUntil(5000) { said("answer").isNotEmpty() }
        val body = said("answer").single(); assertEquals("codex:demo", body.string("key")); assertEquals("q1", body.string("qid")); assertEquals("p_1", body.string("pending_id")); assertEquals("1", body.string("option_key"))
        compose.waitForIdle(); compose.onNodeWithText("先别删").assertDoesNotExist(); compose.onNodeWithText("删旧订单表：收到了，正在做").assertIsDisplayed()
    }
    @Test fun allChatsAndSearchAreReachableFromTheDesk() {
        start()
        compose.onNodeWithContentDescription("全部与搜索").performClick()
        compose.onNodeWithTag("chat-search").performTextInput("C")
        compose.waitUntil(5000) { vm.state.value.query == "C" }
        compose.onNodeWithContentDescription("清除搜索").performClick()
        compose.waitUntil(5000) { vm.state.value.query.isEmpty() }
        compose.onNodeWithContentDescription("返回首页").performClick()
        compose.onNodeWithTag("home-question").assertIsDisplayed()
    }
    @Test fun simultaneousTurnsKeepTheirOwnTargets() {
        val other = DeskDemo.works.replace("claude:l1", "deepseek:n1").replace("claude", "deepseek")
        val first = DeskDemo.works.replace("claude:l1", "claude:w1")
        desk.live = listOf(first, other, DeskDemo.asks)
        start()
        compose.onAllNodesWithTag("home-progress").assertCountEquals(2)
        compose.onNodeWithText("十月的家庭账单").assertIsDisplayed()
        compose.onNodeWithText("给妈妈的体检报告写一页说明").assertIsDisplayed()
        compose.onNodeWithText("十月的家庭账单").performClick()
        compose.waitUntil(5000) { vm.state.value.chat?.id == "n1" }
        assertEquals("deepseek", vm.state.value.chat?.app)
    }
    @Test fun darkList() { start("dark"); pass(500); shot("list-dark") }
    @Test fun anOlderComputerShowsTheListAsBefore() {
        desk.old = true; start()
        compose.onNodeWithText("原生阅读示例").assertExists(); compose.onNodeWithTag("desk-row").assertDoesNotExist(); shot("list-older")
    }
    @Test fun aRunningTurnHasOneCardThatUnfolds() {
        desk.live = listOf(DeskDemo.running(DeskDemo.Queue)); start(); open(); pass(500)
        compose.onNodeWithTag("desk-pill").assertIsDisplayed(); compose.onNodeWithText("正在改 orders.py").assertIsDisplayed(); compose.onNodeWithText("2/4 · 15 分钟").assertIsDisplayed()
        compose.onNodeWithText("共 4 步 · 做完 1 步").assertDoesNotExist()
        compose.onNodeWithText("顺便把旧表的备份也留一份").assertIsDisplayed(); compose.onNodeWithText("它下一步就会看到").assertIsDisplayed(); compose.onNodeWithText("Astra 6.2 · 高").assertIsDisplayed()
        shot("chat-running")
        compose.onNodeWithTag("desk-pill").performClick(); pass(400); compose.onNodeWithText("做完 1 步，正在做第 2 步").assertIsDisplayed(); compose.onNodeWithText("共 4 步 · 15 分钟").assertIsDisplayed(); compose.onNodeWithText("跑一遍全部测试").assertIsDisplayed(); shot("chat-steps")
        compose.onNodeWithContentDescription("现在就给：都做完以后写一段说明，给不懂代码的同事看").performClick(); compose.waitUntil(5000) { said("queue").isNotEmpty() }
        assertEquals("now", said("queue").single().string("do")); assertEquals("codex:k2", said("queue").single().string("id"))
        compose.onNodeWithContentDescription("停下").performClick(); compose.waitUntil(5000) { said("stop").isNotEmpty() }; compose.waitForIdle(); compose.onNodeWithText("正在停下").assertIsDisplayed()
        desk.put(DeskDemo.running(step = "").replace("\"running\"", "\"stopped\"").replace("}}]", "}}]")); compose.waitUntil(5000) { vm.desk.state.value.record("codex:demo")?.active == false }; compose.waitForIdle()
        compose.onNodeWithTag("desk-pill").assertDoesNotExist(); compose.onNodeWithText("共 4 步 · 做完 1 步").assertExists()
    }
    @Test fun aQuestionIsAnsweredInTheConversation() {
        start(); open(); pass(500)
        compose.onNodeWithTag("messages").performScrollToKey("interactions"); compose.onNodeWithTag("desk-card").assertIsDisplayed(); shot("chat-question")
        compose.onNodeWithText("去回答 ›").assertDoesNotExist(); compose.onNodeWithText("Codex 在等你回答").assertIsDisplayed()  // the question is on the screen, not said twice
        compose.onNodeWithTag("desk-pill").assertIsDisplayed(); compose.onNodeWithText("2/4 · 15 分钟").assertIsDisplayed(); compose.onAllNodesWithText("旧订单表还有 3 处在用", substring = true).assertCountEquals(1)
        compose.onNodeWithText("先别删").performClick(); compose.waitUntil(5000) { said("answer").isNotEmpty() }; assertEquals("2", said("answer").single().string("option_key"))
        compose.waitForIdle(); compose.onNodeWithTag("desk-card").assertDoesNotExist()
    }
    @Test fun aQuestionNobodyHasToAnswerIsPutAway() {
        desk.live = listOf(DeskDemo.left, DeskDemo.works); start(); pass(500)
        compose.onNodeWithText("删旧订单表：做完了，问你：旧订单表还有 3 处在用，都是报表。要现在删掉吗？").assertIsDisplayed(); compose.onNodeWithText("不用回答了").assertIsDisplayed(); shot("list-left")
        open(); pass(500); compose.onNodeWithTag("messages").performScrollToKey("interactions"); compose.onNodeWithTag("desk-card").assertIsDisplayed(); shot("chat-left")
        // Its card is on the screen and nothing runs: nothing stands above the input.
        compose.onNodeWithTag("desk-pill").assertDoesNotExist(); compose.onNodeWithText("去回答 ›").assertDoesNotExist(); compose.onNodeWithContentDescription("停下").assertDoesNotExist()
        compose.onNodeWithText("不用回答了").performScrollTo().performClick(); compose.waitUntil(5000) { said("answer").isNotEmpty() }; assertEquals("skip", said("answer").single().string("option_key"))
        compose.waitForIdle(); compose.onNodeWithTag("desk-card").assertDoesNotExist(); compose.onNodeWithTag("desk-pill").assertDoesNotExist()
    }
    @Test fun severalQuestionsGoTogether() {
        desk.live = listOf(DeskDemo.several); start(); open(); pass(500)
        compose.onNodeWithTag("messages").performScrollToKey("interactions"); shot("chat-several")
        compose.onNodeWithText("就这样").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithContentDescription("选择月报").performScrollTo().performClick(); compose.onNodeWithContentDescription("选择财务").performScrollTo().performClick(); compose.onNodeWithContentDescription("选择我自己").performScrollTo().performClick()
        compose.onNodeWithText("就这样").performScrollTo().performClick(); compose.waitUntil(5000) { said("answer").isNotEmpty() }
        val answers = said("answer").single().getJSONObject("answers"); assertEquals("""["1"]""", answers.getJSONObject("a").getJSONArray("keys").toString()); assertEquals("""["1","3"]""", answers.getJSONObject("b").getJSONArray("keys").toString())
    }
    @Test fun aDangerousAnswerAsksTwice() {
        desk.live = listOf(DeskDemo.approval); start("dark"); open(); pass(500)
        compose.onNodeWithTag("messages").performScrollToKey("interactions"); compose.onNodeWithText("后面还有 1 个").assertExists(); shot("chat-approval-dark")
        compose.onNodeWithText("以后这种都可以").performScrollTo().performClick(); compose.waitForIdle(); assertTrue(said("answer").isEmpty())
        compose.onNodeWithText("再点一次，以后这种都可以").performClick()
        assertTrue("an accidental double tap", said("answer").isEmpty())
        pass(400)
        compose.onNodeWithText("再点一次，以后这种都可以").performClick(); compose.waitUntil(5000) { said("answer").isNotEmpty() }; assertEquals("2", said("answer").single().string("option_key"))
    }
    @Test fun approvalOnTheListExpiresAndRefusalKeepsItsOwnKey() {
        desk.live = listOf(DeskDemo.approval.replace("不行", "拒绝"))
        start(); pass(500)
        compose.onNodeWithText("可以").performClick()
        compose.onNodeWithText("再点一次，可以").assertExists()
        compose.mainClock.advanceTimeBy(4100); pass(4100)
        compose.onNodeWithText("可以").performClick()
        assertTrue(said("answer").isEmpty())
        pass(400)
        compose.onNodeWithText("拒绝").performClick()
        compose.waitUntil(5000) { said("answer").isNotEmpty() }
        assertEquals("3", said("answer").single().string("option_key"))
        assertEquals("p_3", said("answer").single().string("pending_id"))
    }
    @Test fun approvalOfOneActionWithDescriptionNeedsConfirmation() {
        desk.live = listOf(DeskDemo.approval.replace("\"label\":\"可以\"", "\"label\":\"允许一次\",\"description\":\"只执行这条命令\""))
        start(); open(); pass(500)
        compose.onNodeWithText("只执行这条命令").performScrollTo().performClick()
        assertTrue(said("answer").isEmpty())
        pass(400)
        compose.onNodeWithText("再点一次，允许一次").performClick()
        compose.waitUntil(5000) { said("answer").isNotEmpty() }
        assertEquals("1", said("answer").single().string("option_key"))
    }
    @Test fun modelAndPermissionCountAtOnce() {
        desk.live = listOf(DeskDemo.running()); start(); open(); pass(500)
        compose.onNodeWithContentDescription("模型：Astra 6.2 · 高").performClick(); compose.waitUntil(5000) { vm.desk.state.value.choices("codex:demo") != null }; pass(400)
        compose.onNodeWithText("模型（从下一步开始用）").assertIsDisplayed(); shot("menu-model")
        compose.onNodeWithText("Astra mini").performClick(); compose.waitUntil(5000) { said("set").isNotEmpty() }
        assertEquals("mini", said("set").single().string("model")); assertEquals("medium", said("set").single().string("effort"))
        compose.waitForIdle(); compose.onNodeWithContentDescription("模型：Astra mini · 中").assertExists(); pass(400)
        compose.onNodeWithContentDescription("哪些事要先问我：重要的先问我").performClick(); pass(400); shot("menu-permission")
        compose.onNodeWithText("都不用问").performClick(); compose.waitForIdle(); assertEquals(1, said("set").size)
        compose.onNodeWithText("再点一次，换成「都不用问」").performClick(); compose.waitUntil(5000) { said("set").size == 2 }
        assertEquals("never", said("set").last().string("permission")); assertTrue(said("set").last().optBoolean("confirmed"))
    }

    // ------------------------------------------------ the nine old complaints, by their numbers (lanes/report-phone.md)

    private fun write(words: String, button: String = "发送") { compose.onNodeWithTag("composer").performTextInput(words); compose.waitForIdle(); compose.onNodeWithContentDescription(button).performClick() }
    private fun taken(body: JSONObject) = JSONObject().put("request_id", body.string("request_id")).put("ok", true).put("accepted", true).put("delivery_state", "accepted").put("accepted_at", System.currentTimeMillis())
    private fun label() = vm.composer.state.value.submissions.firstOrNull { it.label != RemovedLabel }?.label
    private fun once(words: String) = compose.onAllNodesWithText(words, substring = true).assertCountEquals(1)
    /** Every letter of it is on the screen. */
    private fun whole(words: String, lines: Int = 99) {
        val out = mutableListOf<androidx.compose.ui.text.TextLayoutResult>()
        compose.onNodeWithText(words, useUnmergedTree = true).performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.GetTextLayoutResult) { it(out) }
        assertFalse("cut: $words", out.single().hasVisualOverflow); assertTrue("${out.single().lineCount} lines: $words", out.single().lineCount <= lines)
    }

    @Test fun number2WhatIsSentStaysOnThePageUntilTheRecordHasIt() {
        desk.live = listOf(DeskDemo.running()); start(); open(); pass(500); var sent = ""
        desk.onSend = { sent = it.string("request_id"); taken(it) }
        write("顺便把说明也改了", "发送（插话）"); compose.waitUntil(5000) { label() == "已接收" }; pass(1000)
        once("顺便把说明也改了"); once("电脑收到了"); shot("old-2-sent")
        // It waits for the next step: above the input with what becomes of it, and not a second time in the conversation.
        desk.put(DeskDemo.running(""","queue":[{"id":"codex:k9","rid":"$sent","text":"顺便把说明也改了","when":"step","can":["drop"]}]""")); compose.waitUntil(5000) { vm.desk.state.value.record("codex:demo")?.queue?.isNotEmpty() == true }
        once("顺便把说明也改了"); once("它下一步就会看到"); compose.onNodeWithText("电脑收到了").assertDoesNotExist()
        // Read, and the record does not show it yet: this moment is where it used to vanish.
        desk.put(DeskDemo.running()); compose.waitUntil(5000) { vm.desk.state.value.record("codex:demo")?.queue?.isEmpty() == true }
        once("顺便把说明也改了"); once("电脑收到了")
        desk.history = DeskDemo.short + Message("u9", "user", "顺便把说明也改了", request = sent)
        compose.runOnIdle { vm.latest() }; compose.waitUntil(5000) { vm.state.value.messages.any { it.id == "u9" } && !vm.state.value.busy }
        once("顺便把说明也改了"); compose.onNodeWithText("电脑收到了").assertDoesNotExist(); assertEquals("已接收", label())
    }
    @Test fun number3TheBarStandsWhateverIsRead() {
        desk.live = listOf(DeskDemo.running()); desk.history = DeskDemo.long; start(); open(); pass(500)
        compose.onNodeWithTag("messages").performScrollToIndex(0); pass(300)
        compose.onNodeWithText("第 1 句", substring = true).assertIsDisplayed()
        compose.onNodeWithTag("desk-pill").assertIsDisplayed(); compose.onNodeWithText("正在改 orders.py").assertIsDisplayed(); compose.onNodeWithText("2/4 · 15 分钟").assertIsDisplayed(); compose.onNodeWithContentDescription("停下").assertIsDisplayed()
        shot("old-3-bar")
    }
    @Test fun number4TheInputCardIsNeverSeenThrough() {
        val modes = GlassMode.entries; val themes = listOf("light", "dark")
        compose.setContent {
            view = LocalView.current
            androidx.compose.foundation.layout.Column { for (theme in themes) for (mode in modes) TeleplyTheme(theme) { androidx.compose.runtime.CompositionLocalProvider(LocalGlassMode provides mode) {
                androidx.compose.foundation.layout.Box(androidx.compose.ui.Modifier.size(200.dp, 60.dp).background(androidx.compose.ui.graphics.Color.Red).padding(8.dp)) { androidx.compose.foundation.layout.Box(androidx.compose.ui.Modifier.fillMaxSize().composerSurface(1f)) }
            } } }
        }
        compose.waitForIdle(); compose.runOnIdle {
            val root = view.rootView; val picture = android.graphics.Bitmap.createBitmap(root.width, root.height, android.graphics.Bitmap.Config.ARGB_8888); root.draw(android.graphics.Canvas(picture)); val dp = view.resources.displayMetrics.density
            var row = 0
            for (theme in themes) for (mode in modes) { val at = picture.getPixel((100 * dp).toInt(), ((60 * row++ + 30) * dp).toInt()); assertEquals("$theme $mode", if (theme == "dark") 0xFF1E1E1E.toInt() else 0xFFFFFFFF.toInt(), at) }
        }
    }
    @Test fun number7UnfoldedStepsStayUnfolded() {
        desk.live = emptyList(); desk.history = DeskDemo.steps(4..6) + Message("a1", "assistant", "看完了，三处都要改。"); desk.earlier = listOf(Message("u1", "user", "先看看")) + DeskDemo.steps(1..3); start(); open(); pass(500)
        compose.onNodeWithText("处理过程 · 3 步").performClick(); compose.waitForIdle(); compose.onNodeWithText("看了第 5 个文件", substring = true).assertIsDisplayed()
        // Earlier messages come in above, and the run begins with another step now.
        compose.onNodeWithText("加载更早消息").performScrollTo().performClick(); compose.waitUntil(5000) { vm.state.value.messages.size == 8 }; compose.waitForIdle()
        compose.onNodeWithText("处理过程 · 6 步").assertExists(); compose.onNodeWithText("看了第 5 个文件", substring = true).assertExists()
        // Away and back.
        compose.onNodeWithContentDescription("返回").performClick(); compose.waitUntil(5000) { vm.state.value.screen == Screen.Chats }; compose.waitForIdle(); open(); pass(500)
        compose.onNodeWithText("看了第 5 个文件", substring = true).assertExists(); shot("old-7-steps")
    }
    /** 12-23: a background command's end, a helper's report: a line in the steps, not one grey line after the other between the answers. */
    @Test fun whatAProgramPutInIsFoldedWithTheSteps() {
        val note = { n: Int, words: String -> Message("n$n", "event", words, details = """{"note":true}""") }
        desk.live = emptyList(); desk.history = listOf(DeskDemo.short[0]) + DeskDemo.steps(1..2) + note(1, "后台的命令跑完了：npm test") + DeskDemo.steps(3..3) + DeskDemo.short[2] +
            note(2, "小助手做完了：对账单") + Message("a2", "assistant", "对账单也看过了，没有用到旧表。") + Message("e1", "event", "停下了"); start(); open(); pass(500)
        compose.onNodeWithText("后台的命令跑完了", substring = true).assertDoesNotExist(); compose.onNodeWithText("小助手做完了", substring = true).assertDoesNotExist(); compose.onNodeWithText("停下了").assertExists()
        compose.onNodeWithText("处理过程 · 3 步").performScrollTo().performClick(); compose.onNodeWithText("处理过程").performScrollTo().performClick(); compose.waitForIdle()
        compose.onNodeWithText("后台的命令跑完了：npm test").assertExists(); compose.onNodeWithText("小助手做完了：对账单").assertExists(); compose.onNodeWithText("后台的命令跑完了：npm test").performScrollTo(); shot("notes")
    }
    @Test fun number8StepsAreCountedAsTheyAre() {
        desk.live = listOf(DeskDemo.marks); desk.history = listOf(DeskDemo.short[0], DeskDemo.short[2],
            Message("pl", "plan", "计划 1/5", details = """{"items":[{"text":"把旧订单表的用处找全","status":"completed"},{"text":"问一下财务还用不用","status":"skipped"},{"text":"改掉日报","status":"failed"},{"text":"改掉月报和对账单","status":"in_progress"},{"text":"跑一遍全部测试","status":"pending"}]}"""))
        start(); open(); pass(500); compose.onNodeWithText("4/5 · 15 分钟").assertIsDisplayed()
        compose.onNodeWithTag("desk-pill").performClick(); pass(400)
        compose.onNodeWithText("做完 1 步，跳过 1 步，没做成 1 步，正在做第 4 步").assertIsDisplayed(); whole("做完 1 步，跳过 1 步，没做成 1 步，正在做第 4 步", 2)
        compose.onNodeWithText("跳过了").assertIsDisplayed(); compose.onNodeWithText("没做成").assertIsDisplayed()
        for ((word, n) in listOf("做完了" to 1, "跳过了" to 1, "没做成" to 1, "正在做" to 1, "还没做" to 1)) compose.onAllNodesWithContentDescription(word, useUnmergedTree = true).assertCountEquals(n)
        shot("old-8-steps")
        // Over: the conversation's own card says the same, and nothing is said to be going on.
        desk.put(DeskDemo.marks.replace("\"running\"", "\"done\"")); compose.waitUntil(5000) { vm.desk.state.value.record("codex:demo")?.active == false }; pass(400)
        compose.onNodeWithText("共 5 步 · 做完 1 步，跳过 1 步，没做成 1 步").performScrollTo().assertIsDisplayed(); compose.onNodeWithText("跳过了", useUnmergedTree = true).assertIsDisplayed(); compose.onNodeWithText("没做成", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithText("做到一半", useUnmergedTree = true).assertIsDisplayed(); shot("old-8-card")
    }
    @Test fun number9AQuestionIsSaidOnce() {
        desk.history = DeskDemo.long; start(); open(); pass(500)
        compose.onNodeWithTag("messages").performScrollToIndex(0); pass(300); once("旧订单表还有 3 处在用"); compose.onNodeWithText("去回答 ›").assertIsDisplayed(); compose.onNodeWithTag("desk-card").assertDoesNotExist(); shot("old-9-away")
        compose.onNodeWithText("去回答 ›").performClick(); pass(1500)
        compose.onNodeWithTag("desk-card").assertIsDisplayed(); once("旧订单表还有 3 处在用"); compose.onNodeWithText("去回答 ›").assertDoesNotExist(); shot("old-9-there")
    }
    @Test fun number11WhereAMessageStandsIsSaidUnderItOnly() {
        desk.live = emptyList(); start(); open(); pass(500); desk.onSend = { throw java.io.IOException("timeout") }
        write("把周报发给我"); compose.waitUntil(5000) { label() == "送达状态待确认" }; pass(1000)
        once("还不知道电脑收到没有"); compose.onNodeWithTag("unsent").assertDoesNotExist(); compose.onNodeWithText("待确认", substring = true).assertDoesNotExist()
        val bubble = hasAnyAncestor(hasTestTag("sent:" + vm.composer.state.value.submissions.first().request))
        compose.onNode(hasText("还不知道电脑收到没有") and bubble).assertIsDisplayed(); shot("old-11-doubt")
        compose.onNode(hasContentDescription("核对电脑收到这条没有") and bubble).performClick(); compose.waitUntil(5000) { vm.composer.state.value.checkNote.isNotEmpty() }; compose.waitForIdle()
        once(vm.composer.state.value.checkNote); compose.onNode(hasText(vm.composer.state.value.checkNote) and bubble).assertExists()
    }
    @Test fun number12NamesAreWhole() {
        val name = "支付模块 · 把旧订单表删掉以前，先把三张报表都改成读新表"; val file = "十月销售周报_华东区_给总经理看的版本_第三稿（按上次会议的意见改过）.docx"
        desk.live = listOf(DeskDemo.running().replace("支付模块 · 删旧订单表", name)); desk.history = listOf(DeskDemo.short[0], Message("a9", "assistant", "周报写好了。", files = listOf(FileRef("f1", file, via = listOf("presented"), size = 42_000))))
        start(); open(); pass(500); whole(name, 2); whole(file); shot("old-12-names")
    }
    @Test fun number13WhichMessageWasNotSent() {
        desk.live = emptyList(); start(); open(); pass(500); desk.onSend = { throw ServiceFailure(409, detail = "电脑上的 Codex 没打开", notSubmitted = true) }
        write("帮我把周报的第三段改短一点，再加一句下周的安排"); compose.waitUntil(5000) { label() == "未接收" }; pass(1000)
        compose.onNodeWithText("上一条「帮我把周报的第三段改短一…」没发出去：电脑上的 Codex 没打开").assertIsDisplayed(); compose.onNodeWithText("再加一句下周的安排", substring = true).assertDoesNotExist(); shot("old-13-unsent")
        // Something else is said and gets there: the lost one is still named.
        desk.onSend = ::taken; write("另外看一下对账单"); compose.waitUntil(5000) { label() == "已接收" }; pass(500); once("另外看一下对账单"); once("没发出去")
        compose.onNodeWithText("恢复草稿").performClick(); compose.waitUntil(5000) { vm.composer.state.value.draft.isNotEmpty() }; compose.waitForIdle()
        assertEquals("帮我把周报的第三段改短一点，再加一句下周的安排", vm.composer.state.value.draft); compose.onNodeWithTag("unsent").assertDoesNotExist()
    }
}
