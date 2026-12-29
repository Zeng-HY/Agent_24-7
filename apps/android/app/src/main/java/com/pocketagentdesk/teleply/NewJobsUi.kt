package com.pocketagentdesk.teleply

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay

/**
 * One row above the list per first message under way and not on screen (0.8, web #newJobDock): its source, where it
 * stands and its first words. A tap opens its page, or its conversation once made.
 */
@Composable
fun NewJobDock(s: ReaderState, vm: ReaderViewModel, fill: Color = LocalTeleply.current.panel) {
    val p = LocalTeleply.current
    val jobs by vm.jobs.jobs.collectAsStateWithLifecycle()
    val shown = jobs.filter { it.preview != s.chat?.id }
    if (shown.isEmpty()) return
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        shown.forEach { job ->
            val shape = RoundedCornerShape(14.dp)
            Box(
                Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(shape).background(fill)
                    .clickable(role = Role.Button) { vm.openJob(job) }.padding(horizontal = 14.dp, vertical = 10.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                Text(newJobDock(job, s.catalog), style = MaterialTheme.typography.bodySmall, color = if (job.problem) p.error else p.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** A new conversation's first message on its page, the line under it saying where it stands, until the record has it (web renderFirst). */
@Composable
fun NewFirstMessage(text: String, status: String) {
    val p = LocalTeleply.current
    Column(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalAlignment = Alignment.End) {
        UserBubble(text.ifBlank { newLabel("请查看这些图片或引用。","Please review the attached items.") })
        if (status.isNotBlank()) Text(
            status,
            style = MaterialTheme.typography.bodySmall,
            color = p.muted,
            textAlign = TextAlign.End,
            modifier = Modifier.padding(top = 4.dp, end = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
        )
    }
}

private fun NewAnswer.words(job: NewJob) = when (this) {
    NewAnswer.Make -> newLabel("新建并发送","Create and send")
    NewAnswer.Default -> newLabel("用默认文件夹发送","Send in the default folder")
    NewAnswer.Folder -> newLabel("换个文件夹","Another folder")
    NewAnswer.Rename -> newLabel("改个名字","Another name")
    NewAnswer.Again -> newLabel("再发一次","Send again")
    NewAnswer.Edit -> newLabel("改一改","Edit")
    NewAnswer.Check -> newLabel("查一下","Check")
    NewAnswer.Open -> newLabel("打开对话","Open conversation")
}

/**
 * A first message that did not go out: under it the same card as for every other question, what is wrong and what can be done
 * about it right here. Taking it away takes the words with it, so that asks for a second tap.
 */
@Composable
internal fun NewTroubleCard(job: NewJob, s: ReaderState, vm: ReaderViewModel) {
    val trouble = job.trouble(s.catalog.can(job.app) { it.newProjectless }) ?: return
    var sure by remember(job.request) { mutableStateOf(false) }
    LaunchedEffect(sure) { if (sure) { delay(4000); sure = false } }
    // The computer may need a moment to say what became of it, and may say the same again.
    var asking by remember(job) { mutableStateOf(false) }
    LaunchedEffect(asking) { if (asking) { delay(4000); asking = false } }
    val drop = if (job.state == "failed") newLabel("不发了","Discard") else newLabel("移除","Remove")
    val card = DeskCard(job.request, job.request, job.app, title = trouble.title, answerable = true,
        skip = if (sure) newLabel("再点一次，$drop","Tap again to ${drop.lowercase()}") else drop,
        sending = if (asking) NewAnswer.Check.name else "",
        questions = listOf(DeskQuestion("answer", text = trouble.title, options = trouble.answers.map { DeskOption(it.name, it.words(job)) })))
    Box(Modifier.fillMaxWidth().padding(top = 16.dp).testTag("new-trouble")) {
        DeskCardView(card, 0, "", remember(card.id) { DeskHalf(card) }, { say ->
            if (say.option == "skip") { if (sure) vm.removeJob(job) else sure = true }
            else when (NewAnswer.valueOf(say.option)) {
                NewAnswer.Make -> vm.sendJobInto(job, job.folder.folderTail())
                NewAnswer.Default -> vm.sendJobInto(job, "")
                NewAnswer.Folder -> vm.restoreJob(job, NewEntry.Folders)
                NewAnswer.Rename -> vm.restoreJob(job, NewEntry.Rename)
                NewAnswer.Edit -> vm.restoreJob(job, NewEntry.Write)
                NewAnswer.Again -> vm.sendJobAgain(job)
                NewAnswer.Check -> { asking = true; vm.checkJob(job) }
                NewAnswer.Open -> vm.openJobChat(job)
            }
        }, {}, failed = trouble.failed)
    }
}
