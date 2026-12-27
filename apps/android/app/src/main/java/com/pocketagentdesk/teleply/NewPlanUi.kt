package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

private val PlanInk = Color(0xFF0B0B0D)

@Composable
internal fun NewPlanPage(
    goal: String, main: String, catalog: AgentCatalogSnapshot, available: List<String>,
    plan: NewChatPlan, zh: Boolean, extras: Int, busy: Boolean, error: String?, canCreate: Boolean,
    onEdit: (NewChatPlan) -> Unit, onBack: () -> Unit, onConfirm: () -> Unit,
) {
    val p = LocalTeleply.current
    val lead = catalog.name(main)
    val others = available.filter { it != main }.distinct()
    var editing by rememberSaveable { mutableStateOf<Int?>(null) }
    val title = if (zh) "策划" else "Plan"
    Dialog(onDismissRequest = { if (editing != null) editing = null else if (!busy) onBack() },
        properties = DialogProperties(usePlatformDefaultWidth = false)) {
        editing?.let { index ->
            PlanStepEditor(plan, index, others, catalog, zh, onCancel = { editing = null }) {
                onEdit(it)
                editing = null
            }
            return@Dialog
        }
        Column(Modifier.fillMaxSize().background(p.page).windowInsetsPadding(WindowInsets.safeDrawing)
            .imePadding().padding(horizontal = 16.dp).semantics { paneTitle = title }) {
            Text(title, style = MaterialTheme.typography.sheetTitle, color = p.text,
                modifier = Modifier.padding(vertical = 16.dp).semantics { heading() })
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                Column(Modifier.fillMaxWidth().background(PlanInk, RoundedCornerShape(22.dp)).padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(goal, color = Color.White, style = MaterialTheme.typography.titleMedium)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SourceMark(catalog.info(main), Modifier.background(if (p.dark) p.card else Color.White, CircleShape).padding(4.dp), 18.dp)
                        Text(if (zh) "主助手 · $lead" else "Main · $lead", Modifier.weight(1f), color = Color.White)
                        val count = plan.steps.size
                        Text(if (zh) "共 $count 步" else if (count == 1) "1 step" else "$count steps", color = Color.White)
                    }
                    if (extras > 0) Text(if (zh) "附件和引用 · $extras" else "Attachments and references · $extras",
                        color = Color.White, style = MaterialTheme.typography.note)
                }
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(if (zh) "执行顺序" else "Steps", Modifier.weight(1f).semantics { heading() }, color = p.muted)
                    TextButton(onClick = { editing = plan.steps.size }, enabled = !busy) {
                        Icon(TeleplyIcons.Plus, null, Modifier.size(18.dp), tint = p.text)
                        Text(if (zh) "加一步" else "Add step", color = p.text)
                    }
                }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(p.card)) {
                    plan.steps.forEachIndexed { index, step ->
                        if (index > 0) HorizontalDivider(Modifier.padding(horizontal = 16.dp), color = p.line)
                        val number = index + 1
                        val assistant = step.assistant ?: main
                        val invalid = step.assistant != null && step.assistant !in others
                        Row(Modifier.fillMaxWidth().testTag("plan-step-$number")
                            .clickable(enabled = !busy, role = Role.Button,
                                onClickLabel = if (zh) "修改第 $number 步" else "Edit step $number") { editing = index }
                            .padding(14.dp), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Box(Modifier.sizeIn(minWidth = 32.dp, minHeight = 32.dp).background(p.page, CircleShape),
                                contentAlignment = Alignment.Center) { Text("$number", color = p.text) }
                            Column(Modifier.weight(1f)) {
                                Text(step.text, color = p.text, style = MaterialTheme.typography.bodyLarge)
                                Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                    SourceMark(catalog.info(assistant), size = 16.dp)
                                    Text(if (invalid) (if (zh) "请重新选择助手" else "Choose an available assistant")
                                        else catalog.name(assistant), Modifier.padding(start = 6.dp),
                                        color = if (invalid) p.error else p.muted, style = MaterialTheme.typography.note)
                                }
                            }
                            Icon(TeleplyIcons.ChevronRight, null, tint = p.muted)
                        }
                    }
                }
            }
            Text(if (zh) "分工建议只发给 $lead，不会自动外派。" else "Only $lead receives the plan. No automatic delegation.",
                Modifier.padding(vertical = 10.dp), color = p.muted, style = MaterialTheme.typography.note)
            error?.let { Text(it, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = p.error) }
            Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(onBack, Modifier.weight(1f).heightIn(min = 52.dp), enabled = !busy,
                    colors = ButtonDefaults.buttonColors(containerColor = p.card, contentColor = p.text)) {
                    Text(if (zh) "改要求" else "Edit goal")
                }
                Button(onConfirm, Modifier.weight(1.5f).heightIn(min = 52.dp).testTag("plan-confirm"),
                    enabled = !busy && canCreate && plan.valid(others),
                    colors = ButtonDefaults.buttonColors(containerColor = PlanInk, contentColor = Color.White)) {
                    Text(if (zh) "确认开始" else "Confirm and start")
                }
            }
        }
    }
}

@Composable
private fun PlanStepEditor(plan: NewChatPlan, index: Int, others: List<String>, catalog: AgentCatalogSnapshot,
                           zh: Boolean, onCancel: () -> Unit, onSave: (NewChatPlan) -> Unit) {
    val p = LocalTeleply.current
    val old = plan.steps.getOrNull(index)
    var text by rememberSaveable { mutableStateOf(old?.text.orEmpty()) }
    var assistant by rememberSaveable { mutableStateOf(old?.assistant) }
    var position by rememberSaveable { mutableIntStateOf(index) }
    val valid = assistant == null || assistant in others
    val title = if (old == null) (if (zh) "增加一步" else "Add step") else (if (zh) "修改步骤" else "Edit step")
    Column(Modifier.fillMaxSize().background(p.page).windowInsetsPadding(WindowInsets.safeDrawing)
        .imePadding().padding(16.dp).semantics { paneTitle = title }) {
        Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.sheetTitle, color = p.text)
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(top = 16.dp)) {
            Column(Modifier.fillMaxWidth().background(p.card, RoundedCornerShape(20.dp)).padding(16.dp)) {
                OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().testTag("plan-step-text"),
                    label = { Text(if (zh) "这一步做什么" else "Step goal") }, minLines = 2, maxLines = 5,
                    colors = OutlinedTextFieldDefaults.colors(focusedBorderColor = p.text, focusedLabelColor = p.text, cursorColor = p.text))
                if (others.isNotEmpty() || !valid) {
                    val names = listOf(if (zh) "主助手" else "Main assistant") + others.map { catalog.name(it) }
                    PlanChoice(if (zh) "建议分工" else "Suggest", names, assistant?.let { others.indexOf(it) + 1 } ?: 0,
                        if (zh) "请重新选择" else "Choose again", valid) { assistant = others.getOrNull(it - 1) }
                }
                val size = plan.steps.size + if (old == null) 1 else 0
                if (size > 1) PlanChoice(if (zh) "位置" else "Position", (1..size).map { it.toString() }, position) { position = it }
                if (old != null && size > 1) TextButton(onClick = { onSave(plan.remove(index)) }) {
                    Text(if (zh) "移除这一步" else "Remove step", color = p.error)
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(onCancel, Modifier.weight(1f).heightIn(min = 52.dp),
                colors = ButtonDefaults.buttonColors(containerColor = p.card, contentColor = p.text)) {
                Text(if (zh) "取消" else "Cancel")
            }
            Button(onClick = { onSave(plan.put(index, position, PlanStep(text.trim(), assistant))) },
                modifier = Modifier.weight(1.5f).heightIn(min = 52.dp), enabled = text.isNotBlank() && valid,
                colors = ButtonDefaults.buttonColors(containerColor = PlanInk, contentColor = Color.White)) {
                Text(if (zh) "完成" else "Done")
            }
        }
    }
}

@Composable
private fun PlanChoice(label: String, names: List<String>, selected: Int, prompt: String = "", valid: Boolean = true, choose: (Int) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) { expanded = true },
            verticalAlignment = Alignment.CenterVertically) {
            Text(label, Modifier.weight(1f))
            Text(if (valid) names[selected] else prompt, Modifier.weight(1f, fill = false))
            Icon(TeleplyIcons.ChevronDown, null)
        }
        DropdownMenu(expanded, onDismissRequest = { expanded = false }) {
            names.forEachIndexed { i, name ->
                DropdownMenuItem(text = { Text(name) }, onClick = { expanded = false; choose(i) },
                    modifier = Modifier.semantics { this.selected = valid && i == selected })
            }
        }
    }
}
