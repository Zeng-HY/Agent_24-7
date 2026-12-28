package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle

/**
 * One row above the list per first message under way and not on screen (0.8, web #newJobDock): its source, where it
 * stands and its first words. A tap opens its page, its conversation once made, or its sheet when something went wrong.
 */
@Composable
fun NewJobDock(s: ReaderState, vm: ReaderViewModel) {
    val p = LocalTeleply.current
    val jobs by vm.jobs.jobs.collectAsStateWithLifecycle()
    val shown = jobs.filter { it.preview != s.chat?.id }
    if (shown.isEmpty()) return
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        shown.forEach { job ->
            val shape = RoundedCornerShape(14.dp)
            Box(
                Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(shape).background(p.card).border(1.dp, p.line, shape)
                    .clickable(role = Role.Button) { vm.openJob(job) }.padding(horizontal = 14.dp, vertical = 10.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                Text(newJobDock(job, s.catalog), style = MaterialTheme.typography.bodySmall, color = if (job.problem) p.error else p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/**
 * A new conversation's first message on its page, the line under it saying where it stands (web renderFirst). A
 * problem's line opens its sheet. Shown also after the page became the conversation, until the record has it.
 */
@Composable
fun NewFirstMessage(text: String, status: String, problem: Boolean, onStatus: () -> Unit) {
    val p = LocalTeleply.current
    Column(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalAlignment = Alignment.End) {
        UserBubble(text.ifBlank { newLabel("请查看这些图片或引用。","Please review the attached items.") })
        if (status.isNotBlank()) Text(
            status,
            style = MaterialTheme.typography.bodySmall,
            color = if (problem) p.error else p.muted,
            textAlign = TextAlign.End,
            modifier = Modifier.padding(top = 4.dp, end = 4.dp)
                .then(if (problem) Modifier.clickable(role = Role.Button, onClick = onStatus) else Modifier)
                .semantics { liveRegion = LiveRegionMode.Polite; if (problem) contentDescription = newLabel("$status，打开处理","$status, open options") },
        )
    }
}

/** 新建对话的结果 (web #newJobSheet): where a first message stands and what can be done: 核对, 继续发送, 打开, 恢复, 移除. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NewJobSheet(s: ReaderState, vm: ReaderViewModel) {
    val rid = s.jobSheet ?: return
    val p = LocalTeleply.current
    val jobs by vm.jobs.jobs.collectAsStateWithLifecycle()
    val job = jobs.find { it.request == rid }
    var confirm by remember(rid) { mutableStateOf(false) }
    TeleplySheet(newLabel("新建对话的结果","New conversation status"), vm::closeJobSheet) {
        if (job == null) {
            Text(newLabel("这一条已经处理过了。","Already handled."), style = MaterialTheme.typography.bodyMedium, color = p.text)
            return@TeleplySheet
        }
        val place = if (job.projectless) newLabel("无项目","No project") else job.label.ifBlank { job.folder.substringAfterLast('/').substringAfterLast('\\') }
        Text(listOf(sourceName(job.app, s.catalog), place, job.text.replace(Regex("\\s+"), " ").trim().take(40).ifBlank { newLabel("只有图片或引用","Attachments only") }).filter { it.isNotBlank() }.joinToString(" · "),
            style = MaterialTheme.typography.note, color = p.muted)
        Text(newJobProgress(job), style = MaterialTheme.typography.bodyMedium, color = p.text, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        val pending = job.pendingJson()
        val retryable = job.retryable
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (job.state != "accepted") PillButton(newLabel("核对结果","Check status"), { vm.checkJob(job) })
            if (retryable) PillButton(newLabel("继续发送","Continue sending"), { vm.retryJob(job) }, style = PillStyle.Primary)
            if (pending.string("id").isNotBlank()) PillButton(newLabel("打开对话","Open conversation"), { vm.openJobChat(job) })
            if (job.state == "failed") PillButton(newLabel("恢复草稿","Restore draft"), { vm.restoreJob(job) })
            PillButton(newLabel("移除","Remove"), { confirm = true }, style = PillStyle.Text)
        }
    }
    if (confirm && job != null) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text(newLabel("移除这一条？","Remove this item?")) },
        text = { Text(when (job.state) {
            "failed" -> newLabel("这条首条消息没发出去。移除后手机上不再留着它的内容。","The first message was not sent. Removing it deletes this copy from your phone.")
            "accepted" -> newLabel("对话已经建好，在对话列表里能找到。移除的只是这条提示。","This removes the notice. The conversation stays in the list.")
            else -> newLabel("移除只是手机不再跟踪这一条，不会重复发送。电脑上如果已经建好对话，会照常出现在对话列表里。","Stops tracking on this phone without sending again. Any conversation created will still appear in the list.")
        }) },
        confirmButton = { TextButton({ confirm = false; vm.removeJob(job) }) { Text(newLabel("移除","Remove")) } },
        dismissButton = { TextButton({ confirm = false }) { Text(newLabel("取消","Cancel")) } },
    )
}
