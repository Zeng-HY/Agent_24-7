package com.pocketagentdesk.teleply

import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.IOException
import java.text.Collator
import java.util.Locale

@Composable
internal fun VoiceTermsSheet(connected: Boolean, call: suspend (String, JSONObject?) -> JSONObject, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    var dictionary by remember { mutableStateOf<VoiceDictionary?>(null) }
    var editing by remember { mutableStateOf<VoiceTerm?>(null) }
    var old by remember { mutableStateOf<String?>(null) }
    var raw by remember { mutableStateOf<String?>(null) }
    var removing by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var offline by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf("") }

    suspend fun load() { dictionary = VoiceDictionary.parse(call("voice/terms", null)) }
    fun request(action: suspend () -> Unit) {
        if (busy || !connected) return
        busy = true
        notice = ""
        scope.launch {
            try { action(); offline = false }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                offline = e is IOException || e is ServiceFailure && (e.status == 503 || e.code == "device_offline")
                notice = if (offline) "电脑未连接，请连接后重试" else e.message ?: "电脑没有回应"
            } finally { busy = false }
        }
    }
    LaunchedEffect(connected) { if (connected) request { load() } }
    val enabled = connected && !offline && !busy
    val status = if (!connected) "电脑未连接，请连接后重试" else notice
    fun edit(term: VoiceTerm, original: String? = null) {
        notice = ""
        old = original
        editing = term
    }
    fun saved(response: JSONObject) {
        dictionary = VoiceDictionary.parse(response)
        raw = null
        editing = null
        notice = "已保存"
    }
    val feedback: @Composable () -> Unit = {
        if (status.isNotEmpty()) InfoNote(status)
        if (connected && (offline || dictionary == null && !busy)) {
            PillButton("重新读取", { request { load() } }, enabled = !busy)
        }
    }
    val data = dictionary
    TeleplySheet("语音词典", onDismiss) {
        if (data == null) {
            if (busy) InfoNote("正在读取词典…")
            feedback()
        } else {
            if (data.structured) {
                PillButton("添加词", { edit(VoiceTerm()) }, Modifier.fillMaxWidth(), PillStyle.Primary, enabled)
                if (data.suggest.isNotEmpty()) {
                    SectionLabel("建议添加")
                    CardSection {
                        data.suggest.forEach { suggestion ->
                            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(suggestion.word + " · 你改过 " + suggestion.count + " 次", Modifier.weight(1f))
                                PillButton("添加", { edit(VoiceTerm(word = suggestion.word)) }, style = PillStyle.Text, enabled = enabled)
                                val pair = data.learned.filter { it.typed == suggestion.word }.maxByOrNull { it.last }
                                PillButton("忽略", {
                                    if (pair != null) request {
                                        call("voice/terms/learn", JSONObject().put("heard", pair.heard).put("typed", pair.typed).put("dismiss", true))
                                        load()
                                    }
                                }, style = PillStyle.Text, enabled = enabled && pair != null)
                            }
                        }
                    }
                }
                if (data.entries.isEmpty()) InfoNote("加上你常说的人名、公司名、术语，转写会更准。不用加同音错字。")
                val groups = remember(data) {
                    val byWord = Collator.getInstance(Locale.CHINA)
                    data.entries.sortedWith { a, b -> byWord.compare(a.word, b.word) }.groupBy { it.category }
                }
                for (category in data.categories + "") {
                    val words = groups[category] ?: continue
                    SectionLabel(category.ifBlank { "未分类" })
                    CardSection {
                        words.forEachIndexed { index, term ->
                            if (index > 0) CardDivider()
                            Box(Modifier.combinedClickable(enabled = enabled, role = Role.Button, onLongClickLabel = "删除",
                                onLongClick = { removing = term.word }, onClick = { edit(term, term.word) })) {
                                val wrong = term.wrong.takeIf { it.isNotEmpty() }?.joinToString("、", prefix = "常错：")
                                CardRow(term.word, null, listOfNotNull(term.note.takeIf { it.isNotEmpty() }, wrong).joinToString(" · "), chevron = true)
                            }
                        }
                    }
                }
            } else InfoNote("电脑端更新后可以用表单添加")
            feedback()
            CardSection { CardRow("编辑原文", { notice = ""; raw = data.text }, chevron = true, enabled = enabled) }
        }
    }
    if (raw != null) TeleplySheet("编辑原文", { if (!busy) raw = null }) {
        TeleplyTextField(raw.orEmpty(), { raw = it }, "每行一个词", singleLine = false, minLines = 8, maxLines = 16, enabled = !busy)
        feedback()
        PillButton("保存", {
            request {
                val answer = call("voice/terms", JSONObject().put("text", raw))
                // Older computers acknowledge a save with just ok/count.
                saved(if (answer.has("text")) answer else call("voice/terms", null))
            }
        }, Modifier.fillMaxWidth(), PillStyle.Primary, enabled)
    }
    editing?.let { initial ->
        if (data != null) TeleplySheet(if (old == null) "添加词" else "编辑词条", { if (!busy) editing = null }) {
            VoiceTermForm(initial, old, data, enabled, feedback, { value ->
                request {
                    saved(call("voice/terms/entry", value.json().put("old", old.orEmpty())))
                }
            }, { removing = old })
        }
    }
    removing?.let { word ->
        AlertDialog(onDismissRequest = { removing = null }, title = { Text("删除「" + word + "」？") },
            confirmButton = { TextButton(onClick = {
                removing = null
                request {
                    dictionary = VoiceDictionary.parse(call("voice/terms/remove", JSONObject().put("word", word)))
                    editing = null
                    notice = "已删除"
                }
            }, enabled = enabled) { Text("删除", color = LocalTeleply.current.error) } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("取消") } })
    }
}

@Composable
private fun VoiceTermForm(initial: VoiceTerm, old: String?, data: VoiceDictionary, enabled: Boolean,
    feedback: @Composable () -> Unit, save: (VoiceTerm) -> Unit, delete: () -> Unit) {
    var term by remember(initial) { mutableStateOf(initial) }
    var expanded by remember { mutableStateOf(false) }
    var advanced by remember { mutableStateOf(false) }
    var pending by remember { mutableStateOf("") }
    val spelling = pending.trim()
    val withPending = if (spelling.isEmpty() || spelling in term.wrong) term else term.copy(wrong = term.wrong + spelling)
    val error = withPending.error(data.entries, old, data.categories)
    fun addWrong() {
        if (withPending.wrong.size <= 10 && spelling.letterCount() <= 30) {
            term = withPending
            pending = ""
        }
    }
    TeleplyTextField(term.word, { term = term.copy(word = it) }, "写法", enabled = enabled)
    Box {
        CardSection { CardRow("类别", { expanded = true }, value = term.category.ifBlank { "未分类" } + " ▾", enabled = enabled) }
        DropdownMenu(expanded, { expanded = false }) {
            (listOf("") + data.categories).forEach { category ->
                DropdownMenuItem({ Text(category.ifBlank { "未分类" }) }, { term = term.copy(category = category); expanded = false })
            }
        }
    }
    TeleplyTextField(term.note, { term = term.copy(note = it) }, "补充说明", placeholder = "比如：同事、合作方、翻译公司", enabled = enabled)
    TeleplyTextField(pending, { pending = it }, "常错写法", placeholder = "输入后按回车添加", enabled = enabled, onDone = ::addWrong)
    if (term.wrong.isNotEmpty()) FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        term.wrong.forEachIndexed { index, wrong ->
            PillButton(wrong + " ×", { term = term.copy(wrong = term.wrong.filterIndexed { i, _ -> i != index }) },
                minHeight = 32.dp, description = "移除常错写法「" + wrong + "」", enabled = enabled)
        }
    }
    InfoNote("只填读音差得远、老是错的写法；同音字不用填")
    CardSection { CardRow("高级", { advanced = !advanced }, value = if (advanced) "收起" else "展开") }
    if (advanced) TeleplyTextField(term.reading, { term = term.copy(reading = it) }, "读音（多音字）", placeholder = "比如 chong qing", enabled = enabled)
    if (error != null) InfoNote(error)
    feedback()
    PillButton("保存", { save(withPending) }, Modifier.fillMaxWidth(), PillStyle.Primary, enabled && error == null)
    if (old != null) PillButton("删除", delete, Modifier.fillMaxWidth(), PillStyle.Danger, enabled)
}
